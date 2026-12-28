using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Kiểm kho / xuất hủy (12/12/2026): đếm lon + thùng không trừ hai lần, bán giữa hai lần quét không thổi phồng tồn,
/// dòng trùng được gộp, lô quét gửi lại không cộng đôi, xuất hủy theo tồn chi nhánh, món có định lượng trừ NVL,
/// dịch vụ bị từ chối, phiếu xuất kho chung hủy được.
/// </summary>
[Collection("pos-pg")]
public class PosStockCountIssueFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    PosStockCountsController Counts(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosStockCountsController(db), store);

    PosStockIssueKiotController Issues(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosStockIssueKiotController(db), store);

    /// <summary>Bia lon tồn 100, có biến thể ĐVT «Thùng» = 24 lon (SKU riêng).</summary>
    async Task<(Guid Lon, Guid Thung)> BeerAsync(Guid store, decimal onHand = 100)
    {
        var lon = await Fx.AddProductAsync(store, "Bia lon", PosProductType.Goods, onHand, 10000, 15000, p =>
        {
            p.Barcode = "893" + Guid.NewGuid().ToString("N")[..9];
            p.BaseUnitName = "Lon";
            p.IsDirectSale = true;
        });
        var thung = new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = lon.Id, SkuCode = "TH" + Guid.NewGuid().ToString("N")[..6],
            Name = "Thùng", AttributeJson = PosVariantStockHelper.UnitOnlyAttributeJson("Thùng", 24),
            IsActive = true,
        };
        await using var db = Fx.NewDb();
        db.PosProductVariants.Add(thung);
        await db.SaveChangesAsync();
        return (lon.Id, thung.Id);
    }

    [Fact]
    public async Task Dem_10_lon_va_2_thung_ra_58_lon()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var (lon, thung) = await BeerAsync(store);
        string thungSku, lonCode;
        await using (var db = Fx.NewDb())
        {
            thungSku = await db.PosProductVariants.Where(v => v.Id == thung).Select(v => v.SkuCode).FirstAsync();
            lonCode = await db.PosProducts.Where(p => p.Id == lon).Select(p => p.Barcode!).FirstAsync();
        }

        await using var db2 = Fx.NewDb();
        var ctl = Counts(db2, store);
        var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK bia", null)));
        // Thêm dòng hàng gốc + dòng «Thùng» → chỉ MỘT dòng (thùng dùng chung tồn lon).
        c = Data(await ctl.AddLines(c.Id,
        [
            new PosStockCountsController.AddCountLineInput(lon, null),
            new PosStockCountsController.AddCountLineInput(lon, thung),
        ]));
        var line = Assert.Single(c.Lines);
        Assert.Null(line.VariantId);

        // Quét 10 lon + 2 mã SKU thùng → 10 + 48 = 58 lon trên dòng gốc.
        var codes = Enumerable.Repeat(lonCode, 10).Concat([thungSku, thungSku]).ToList();
        var r = Data(await ctl.ScanCodes(c.Id, new PosStockCountsController.ScanCountCodesDto(codes, "T1")));
        line = Assert.Single(r.Count.Lines);
        Assert.Equal(58, line.CountedQty);
        Assert.Equal(100, line.SystemQty);

        Data(await ctl.CompleteCount(c.Id));
        Assert.Equal(58, await OnHandAsync(lon));
    }

    [Fact]
    public async Task Phieu_cu_co_dong_lon_va_dong_thung_gop_khi_can_bang()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var (lon, thung) = await BeerAsync(store);

        Guid countId;
        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK cũ", null)));
            c = Data(await ctl.AddLines(c.Id, [new PosStockCountsController.AddCountLineInput(lon, null)]));
            Data(await ctl.UpdateLines(c.Id, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(c.Lines[0].Id, 10, true)])));
            countId = c.Id;
        }
        // Dữ liệu trước bản sửa: dòng «Thùng» riêng, tồn sổ 100/24 thùng, đếm 2 thùng.
        await using (var db = Fx.NewDb())
        {
            db.PosStockCountLines.Add(new PosStockCountLine
            {
                Id = Guid.NewGuid(), StoreId = store, CountId = countId, ProductId = lon, VariantId = thung,
                ProductName = "Bia lon", UnitName = "Thùng", SystemQty = 100m / 24m, CountedQty = 2,
                IsChecked = true, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
        {
            var done = Data(await Counts(db, store).CompleteCount(countId));
            var merged = Assert.Single(done.Lines);
            Assert.Equal(58, merged.CountedQty);
        }
        // Trước đây: −90 (dòng lon) + −52 (dòng thùng) → tồn −42.
        Assert.Equal(58, await OnHandAsync(lon));
    }

    [Fact]
    public async Task Ban_giua_hai_lan_quet_khong_thoi_phong_ton()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var code = "894" + Guid.NewGuid().ToString("N")[..9];
        var sp = await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, 50, 3000, 5000, p =>
        {
            p.Barcode = code;
            p.IsDirectSale = true;
        });

        Guid countId;
        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null)));
            var r = Data(await ctl.ScanCodes(c.Id, new PosStockCountsController.ScanCountCodesDto(
                Enumerable.Repeat(code, 10).ToList(), "T1")));
            Assert.Equal(50, Assert.Single(r.Count.Lines).SystemQty);
            countId = c.Id;
        }

        // Bán 5 chai (trong số đã đếm) rồi mới quét tiếp 5 chai còn lại trên kệ.
        await SellAsync(store, (sp.Id, 5, 5000, null));
        Assert.Equal(45, await OnHandAsync(sp.Id));

        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            var r = Data(await ctl.ScanCodes(countId, new PosStockCountsController.ScanCountCodesDto(
                Enumerable.Repeat(code, 5).ToList(), "T1")));
            var line = Assert.Single(r.Count.Lines);
            Assert.Equal(15, line.CountedQty);
            Assert.Equal(50, line.SystemQty); // mốc «lúc đếm» không bị chốt lại

            // Sửa tay số đếm sau đó cũng giữ mốc cũ.
            Data(await ctl.UpdateLines(countId, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(line.Id, 15, null)])));
            Data(await ctl.CompleteCount(countId));
        }
        // 15 thực tế lúc đếm − 5 đã bán = 10 (trước đây mốc bị chốt lại 45 → còn 15, thừa 5).
        Assert.Equal(10, await OnHandAsync(sp.Id));
    }

    [Fact]
    public async Task Dong_trung_duoc_gop_khi_can_bang()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sp = await Fx.AddProductAsync(store, "Mì gói", PosProductType.Goods, 20, 3000, 5000);

        Guid countId;
        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null)));
            c = Data(await ctl.AddLines(c.Id, [new PosStockCountsController.AddCountLineInput(sp.Id, null)]));
            // Thêm lại cùng hàng: không tạo dòng mới.
            var again = Data(await ctl.AddLines(c.Id, [new PosStockCountsController.AddCountLineInput(sp.Id, null)]));
            Assert.Single(again.Lines);
            Data(await ctl.UpdateLines(c.Id, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(c.Lines[0].Id, 3, true)])));
            countId = c.Id;
        }
        // Dòng trùng do 2 máy thêm cùng lúc (trước khi có khóa): máy thứ hai đếm 4.
        await using (var db = Fx.NewDb())
        {
            db.PosStockCountLines.Add(new PosStockCountLine
            {
                Id = Guid.NewGuid(), StoreId = store, CountId = countId, ProductId = sp.Id,
                ProductName = "Mì gói", SystemQty = 20, CountedQty = 4, IsChecked = true, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
        {
            var done = Data(await Counts(db, store).CompleteCount(countId));
            Assert.Equal(7, Assert.Single(done.Lines).CountedQty);
        }
        Assert.Equal(7, await OnHandAsync(sp.Id));
    }

    [Fact]
    public async Task Lo_quet_gui_lai_khong_cong_doi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var code = "895" + Guid.NewGuid().ToString("N")[..9];
        await Fx.AddProductAsync(store, "Kẹo", PosProductType.Goods, 30, 1000, 2000, p => p.Barcode = code);

        await using var db = Fx.NewDb();
        var ctl = Counts(db, store);
        var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null)));
        var batch = new List<string> { code, code, code };
        var r1 = Data(await ctl.ScanCodes(c.Id, new PosStockCountsController.ScanCountCodesDto(batch, "T1", "lo-1")));
        Assert.Equal(3, Assert.Single(r1.Count.Lines).CountedQty);
        Assert.False(r1.AlreadyApplied);

        // Mất mạng sau khi máy chủ đã cộng → máy gửi lại đúng lô cũ.
        var r2 = Data(await ctl.ScanCodes(c.Id, new PosStockCountsController.ScanCountCodesDto(batch, "T1", "lo-1")));
        Assert.True(r2.AlreadyApplied);
        Assert.Equal(3, Assert.Single(r2.Count.Lines).CountedQty);

        var r3 = Data(await ctl.ScanCodes(c.Id, new PosStockCountsController.ScanCountCodesDto([code], "T1", "lo-2")));
        Assert.Equal(4, Assert.Single(r3.Count.Lines).CountedQty);
    }

    [Fact]
    public async Task Xuat_huy_o_chi_nhanh_het_hang_bi_tu_choi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var hq = Guid.NewGuid();
        var b = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.Branches.AddRange(
                new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
                new Branch { Id = b, StoreId = store, Code = "B", Name = "Chi nhánh B", IsActive = true });
            await db.SaveChangesAsync();
        }
        // 10 cái đều ở trụ sở (chi nhánh B không có dòng tồn).
        var sp = await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 10, 5000, 8000);

        async Task<(PosStockIssueKiotController.StockIssueKiotDto Issue, string? Error)> DamageAt(Guid branch)
        {
            await using var db = Fx.NewDb();
            var ctl = Issues(db, store);
            var issue = Data(await ctl.CreateIssue("damage"));
            issue = Data(await ctl.AddLines("damage", issue.Id, [new PosStockIssueKiotController.AddIssueLineInput(sp.Id, null)]));
            Data(await ctl.UpdateLines("damage", issue.Id, new PosStockIssueKiotController.UpdateIssueLinesDto(
                [new PosStockIssueKiotController.UpdateIssueLineDto(issue.Lines[0].Id, 2, null, null)])));
            await db.PosStockIssues.Where(i => i.Id == issue.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(i => i.BranchId, (Guid?)branch));
            // Phiếu đang được theo dõi từ AddLines / UpdateLines vẫn mang BranchId cũ → bỏ để CompleteIssue đọc lại.
            db.ChangeTracker.Clear();
            return (issue, Error(await ctl.CompleteIssue("damage", issue.Id)));
        }

        var (_, err) = await DamageAt(b);
        Assert.NotNull(err);
        Assert.Contains("Chi nhánh", err);
        Assert.Equal(10, await OnHandAsync(sp.Id));

        var (_, okErr) = await DamageAt(hq);
        Assert.Null(okErr);
        Assert.Equal(8, await OnHandAsync(sp.Id));
    }

    [Fact]
    public async Task Xuat_huy_mon_co_dinh_luong_tru_nvl_va_huy_phieu_tra_lai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var bot = await Fx.AddProductAsync(store, "Cà phê bột", PosProductType.Material, 1000, 200, 0);
        var sua = await Fx.AddProductAsync(store, "Sữa đặc", PosProductType.Material, 1000, 100, 0);
        var ly = await Fx.AddProductAsync(store, "Cà phê sữa", PosProductType.Service, 0, 0, 25000);
        await using (var db = Fx.NewDb())
        {
            db.PosProductRecipeLines.AddRange(
                new PosProductRecipeLine { Id = Guid.NewGuid(), StoreId = store, ParentProductId = ly.Id, ComponentProductId = bot.Id, Qty = 20 },
                new PosProductRecipeLine { Id = Guid.NewGuid(), StoreId = store, ParentProductId = ly.Id, ComponentProductId = sua.Id, Qty = 30 });
            await db.SaveChangesAsync();
        }

        Guid issueId;
        await using (var db = Fx.NewDb())
        {
            var ctl = Issues(db, store);
            var issue = Data(await ctl.CreateIssue("damage"));
            issue = Data(await ctl.AddLines("damage", issue.Id, [new PosStockIssueKiotController.AddIssueLineInput(ly.Id, null)]));
            Data(await ctl.UpdateLines("damage", issue.Id, new PosStockIssueKiotController.UpdateIssueLinesDto(
                [new PosStockIssueKiotController.UpdateIssueLineDto(issue.Lines[0].Id, 2, null, null)])));
            Data(await ctl.CompleteIssue("damage", issue.Id));
            issueId = issue.Id;
        }
        Assert.Equal(960, await OnHandAsync(bot.Id));
        Assert.Equal(940, await OnHandAsync(sua.Id));
        Assert.Equal(0, await OnHandAsync(ly.Id));

        await using (var db = Fx.NewDb())
            Data(await Issues(db, store).CancelIssue("damage", issueId));
        Assert.Equal(1000, await OnHandAsync(bot.Id));
        Assert.Equal(1000, await OnHandAsync(sua.Id));
    }

    [Fact]
    public async Task Dich_vu_bi_tu_choi_khi_xuat_va_khi_kiem()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var dv = await Fx.AddProductAsync(store, "Rửa xe", PosProductType.Service, 0, 0, 50000);

        await using var db = Fx.NewDb();
        var ictl = Issues(db, store);
        var issue = Data(await ictl.CreateIssue("internal-use"));
        var err = Error(await ictl.AddLines("internal-use", issue.Id, [new PosStockIssueKiotController.AddIssueLineInput(dv.Id, null)]));
        Assert.NotNull(err);
        Assert.Contains("dịch vụ", err);

        var cctl = Counts(db, store);
        var c = Data(await cctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null)));
        var cerr = Error(await cctl.AddLines(c.Id, [new PosStockCountsController.AddCountLineInput(dv.Id, null)]));
        Assert.NotNull(cerr);
        Assert.Contains("không quản lý tồn kho", cerr);
    }

    [Fact]
    public async Task Phieu_xuat_kho_chung_huy_duoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sp = await Fx.AddProductAsync(store, "Giấy A4", PosProductType.Goods, 10, 50000, 70000);

        Guid issueId;
        await using (var db = Fx.NewDb())
        {
            var legacy = PosPgFixture.As(new PosStockIssuesController(db), store);
            var created = Data(await legacy.CreateIssue(new PosStockIssuesController.CreateStockIssueDto(
                "Dùng văn phòng", null, [new PosStockIssuesController.StockIssueLineInput(sp.Id, null, 2)])));
            issueId = created.Id;
        }
        Assert.Equal(8, await OnHandAsync(sp.Id));

        await using (var db = Fx.NewDb())
            Data(await Issues(db, store).CancelIssue("issues", issueId));
        Assert.Equal(10, await OnHandAsync(sp.Id));
    }

    /// <summary>
    /// Số gõ tay nằm trong app tới lúc bấm «Cân bằng kho»: đếm 46 / sổ 48, máy khác bán 3 rồi mới lưu. Trước đây tồn sổ
    /// chốt lúc lưu (45) → lệch +1, cân bằng ra 46 dù trên kệ chỉ còn 43.
    /// </summary>
    [Theory]
    [InlineData(60, 48, 43)]  // bán SAU lúc đếm → mốc 48, còn 43
    [InlineData(400, 53, 38)] // đếm trước cả lần bán đầu (5 cái, 5 phút trước) → mốc 53
    [InlineData(null, 45, 46)] // app cũ không gửi lúc đếm: giữ cách tính cũ
    [InlineData(-5, 45, 46)]  // giá trị vô lý → như app cũ
    public async Task So_go_tay_luu_muon_van_chot_ton_so_luc_dem(int? secondsAgo, int system, int onHand)
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sp = await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, 53, 3000, 5000, p => p.IsDirectSale = true);
        Guid countId, lineId;
        await using (var db = Fx.NewDb())
        {
            var c = Data(await Counts(db, store).CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null, Scope: "products", ProductIds: [sp.Id])));
            (countId, lineId) = (c.Id, Assert.Single(c.Lines).Id);
        }
        await SellAsync(store, (sp.Id, 5, 5000, null));
        await using (var db = Fx.NewDb())
            await db.PosStockTransactions.Where(t => t.ProductId == sp.Id && t.QtyChange == -5)
                .ExecuteUpdateAsync(u => u.SetProperty(t => t.CreatedAt, DateTime.UtcNow.AddMinutes(-5)));
        await SellAsync(store, (sp.Id, 3, 5000, null));
        Assert.Equal(45, await OnHandAsync(sp.Id));

        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            var c = Data(await ctl.UpdateLines(countId, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(lineId, 46, null, CountedSecondsAgo: secondsAgo)])));
            Assert.Equal(system, Assert.Single(c.Lines).SystemQty);
            Data(await ctl.CompleteCount(countId));
        }
        Assert.Equal(onHand, await OnHandAsync(sp.Id));
    }

    /// <summary>
    /// Mã quét nằm chờ vì mất mạng: tồn sổ chốt theo giờ quét của TỪNG mã, kể cả dòng mới sinh từ mã quét và mã thùng
    /// (thẻ kho ghi theo lon). 5 lon bán trước khi quét không được tính là bán sau.
    /// </summary>
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Ma_quet_nam_cho_mat_mang_chot_ton_luc_quet(bool lineExists)
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var (lon, thung) = await BeerAsync(store, 100);
        string code, box;
        await using (var db = Fx.NewDb())
        {
            code = await db.PosProducts.Where(p => p.Id == lon).Select(p => p.Barcode!).FirstAsync();
            box = await db.PosProductVariants.Where(v => v.Id == thung).Select(v => v.SkuCode).FirstAsync();
        }
        Guid countId;
        await using (var db = Fx.NewDb())
            countId = Data(await Counts(db, store).CreateCount(lineExists
                ? new PosStockCountsController.CreateStockCountDto("KK", null, Scope: "products", ProductIds: [lon])
                : new PosStockCountsController.CreateStockCountDto("KK", null))).Id;
        await SellAsync(store, (lon, 5, 15000, null));
        await using (var db = Fx.NewDb())
            await db.PosStockTransactions.Where(t => t.ProductId == lon && t.QtyChange == -5)
                .ExecuteUpdateAsync(u => u.SetProperty(t => t.CreatedAt, DateTime.UtcNow.AddMinutes(-5)));
        await SellAsync(store, (lon, 4, 15000, null));

        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            // Kệ còn 94 lon lúc quét (sổ 95): 1 thùng quét cách đây 120 giây, 70 lon quét dần sau đó.
            var r = Data(await ctl.ScanCodes(countId, new PosStockCountsController.ScanCountCodesDto(
                [box, .. Enumerable.Repeat(code, 70)], "V2s", "lo-1",
                [120, .. Enumerable.Range(0, 70).Select(i => 110d - i)])));
            var line = Assert.Single(r.Count.Lines);
            Assert.Equal(94, line.CountedQty);
            Assert.Equal(95, line.SystemQty);
            Data(await ctl.CompleteCount(countId));
        }
        Assert.Equal(90, await OnHandAsync(lon)); // 94 lúc quét − 4 bán sau đó
    }

    /// <summary>Rớt mạng lúc lưu số đếm rồi lưu lại: cùng số thì nhận, khác số (máy khác đếm) mới từ chối.</summary>
    [Fact]
    public async Task Luu_lai_so_dem_sau_rot_mang_khong_bao_may_khac_dem()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sp = await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, 48, 3000, 5000, p => p.IsDirectSale = true);
        await using var db = Fx.NewDb();
        var ctl = Counts(db, store);
        var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null, Scope: "products", ProductIds: [sp.Id])));
        var line = Assert.Single(c.Lines).Id;
        PosStockCountsController.UpdateCountLinesDto Send(decimal qty) =>
            new([new PosStockCountsController.UpdateCountLineDto(line, qty, null, CheckBase: true, BaseCountedQty: null)]);
        Data(await ctl.UpdateLines(c.Id, Send(46)));
        Assert.Equal(46, Assert.Single(Data(await ctl.UpdateLines(c.Id, Send(46))).Lines).CountedQty);
        Assert.IsType<Microsoft.AspNetCore.Mvc.ConflictObjectResult>((await ctl.UpdateLines(c.Id, Send(40))).Result);
    }
}
