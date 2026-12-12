using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Kiểm kho nhanh (12/12/2026): tạo phiếu theo phạm vi (nhóm hàng có nhóm con / chỉ hàng còn tồn), kiểm mù (nhân viên
/// không thấy tồn sổ, quản lý thấy, cân bằng vẫn đúng), cân bằng với dòng chưa đếm (chặn / coi là 0 / giữ nguyên / bỏ),
/// nhập số đếm từ file (đặt / cộng thêm, ĐVT thùng quy về dòng gốc, giữ mốc tồn sổ «lúc đếm»).
/// </summary>
[Collection("pos-pg")]
public class PosStockCountFeatureTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    PosStockCountsController Counts(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store, string role = "Admin") =>
        PosPgFixture.As(new PosStockCountsController(db), store, role);

    async Task<Guid> CategoryAsync(Guid store, string name, Guid? parent = null)
    {
        var c = new PosProductCategory { Id = Guid.NewGuid(), StoreId = store, Name = name, ParentId = parent, IsActive = true };
        await using var db = Fx.NewDb();
        db.PosProductCategories.Add(c);
        await db.SaveChangesAsync();
        return c.Id;
    }

    [Fact]
    public async Task Tao_phieu_theo_nhom_hang_gom_ca_nhom_con()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var drinks = await CategoryAsync(store, "Đồ uống");
        var beer = await CategoryAsync(store, "Bia", drinks);
        var snacks = await CategoryAsync(store, "Bánh kẹo");
        var cola = await Fx.AddProductAsync(store, "Cola", PosProductType.Goods, 10, 5000, 8000, p => p.CategoryId = drinks);
        var tiger = await Fx.AddProductAsync(store, "Tiger", PosProductType.Goods, 0, 15000, 20000, p => p.CategoryId = beer);
        await Fx.AddProductAsync(store, "Bánh quy", PosProductType.Goods, 5, 5000, 8000, p => p.CategoryId = snacks);
        await Fx.AddProductAsync(store, "Rửa ly", PosProductType.Service, 0, 0, 5000, p => p.CategoryId = drinks);

        await using var db = Fx.NewDb();
        var c = Data(await Counts(db, store).CreateCount(new PosStockCountsController.CreateStockCountDto(
            "KK đồ uống", null, Scope: "categories", CategoryIds: [drinks])));
        Assert.Equal(new[] { cola.Id, tiger.Id }.OrderBy(x => x), c.Lines.Select(l => l.ProductId).OrderBy(x => x));

        // Nhóm trống chọn → báo lỗi, không tạo phiếu rỗng.
        var bad = await Counts(db, store).CreateCount(new PosStockCountsController.CreateStockCountDto(
            "KK", null, Scope: "categories", CategoryIds: []));
        Assert.NotNull(Error(bad));
    }

    [Fact]
    public async Task Tao_phieu_chi_hang_con_ton()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Còn hàng", PosProductType.Goods, 7, 1000, 2000);
        await Fx.AddProductAsync(store, "Hết hàng", PosProductType.Goods, 0, 1000, 2000);
        var neg = await Fx.AddProductAsync(store, "Tồn âm", PosProductType.Goods, -2, 1000, 2000);

        await using var db = Fx.NewDb();
        var c = Data(await Counts(db, store).CreateCount(new PosStockCountsController.CreateStockCountDto(
            "KK còn tồn", null, Scope: "in-stock")));
        Assert.Equal(new[] { a.Id, neg.Id }.OrderBy(x => x), c.Lines.Select(l => l.ProductId).OrderBy(x => x));

        // Phạm vi danh sách hàng + chỉ còn tồn.
        var c2 = Data(await Counts(db, store).CreateCount(new PosStockCountsController.CreateStockCountDto(
            "KK", null, Scope: "products", ProductIds: [a.Id], OnlyInStock: true)));
        Assert.Equal(a.Id, Assert.Single(c2.Lines).ProductId);
    }

    [Fact]
    public async Task Kiem_mu_nhan_vien_khong_thay_ton_so_quan_ly_thay_can_bang_dung()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sp = await Fx.AddProductAsync(store, "Nước ngọt", PosProductType.Goods, 30, 5000, 8000);

        Guid countId, lineId;
        await using (var db = Fx.NewDb())
        {
            var c = Data(await Counts(db, store).CreateCount(new PosStockCountsController.CreateStockCountDto(
                "KK mù", null, Scope: "products", ProductIds: [sp.Id], IsBlind: true)));
            Assert.True(c.IsBlind);
            Assert.False(c.SystemHidden); // chủ cửa hàng vẫn thấy
            Assert.Equal(30, Assert.Single(c.Lines).SystemQty);
            countId = c.Id;
            lineId = c.Lines[0].Id;
        }

        await using (var db = Fx.NewDb())
        {
            var staff = Counts(db, store, "Employee");
            var c = Data(await staff.GetCount(countId));
            Assert.True(c.SystemHidden);
            var line = Assert.Single(c.Lines);
            Assert.Null(line.SystemQty);
            Assert.Null(line.DiffQty);
            Assert.Null(line.DiffValue);
            Assert.Null(c.TotalDiffQty);

            // «Đánh dấu khớp» không kèm số = chép tồn sổ → bị chặn.
            Assert.NotNull(Error(await staff.UpdateLines(countId, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(lineId, null, true)]))));
            // Nhân viên không tắt được kiểm mù.
            Assert.NotNull(Error(await staff.UpdateCount(countId, new PosStockCountsController.UpdateStockCountDto(null, false))));

            c = Data(await staff.UpdateLines(countId, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(lineId, 27, null)])));
            Assert.Equal(27, c.Lines[0].CountedQty);
            Assert.Null(c.Lines[0].SystemQty);

            var list = await staff.ListCounts(null, null, null, null, null, null, null);
            Assert.NotNull(list.Result);
        }

        await using (var db = Fx.NewDb())
        {
            var manager = Counts(db, store);
            var c = Data(await manager.GetCount(countId));
            Assert.False(c.SystemHidden);
            Assert.Equal(30, c.Lines[0].SystemQty);
            Assert.Equal(-3, c.Lines[0].DiffQty);
            Data(await manager.CompleteCount(countId));
        }
        Assert.Equal(27, await OnHandAsync(sp.Id));
    }

    async Task<(Guid Store, Guid CountId, Guid Counted, Guid A, Guid B)> TwoUncountedAsync()
    {
        var store = await Fx.NewStoreAsync();
        var counted = await Fx.AddProductAsync(store, "Đã đếm", PosProductType.Goods, 10, 1000, 2000);
        var a = await Fx.AddProductAsync(store, "Chưa đếm A", PosProductType.Goods, 8, 1000, 2000, p => p.IsDirectSale = true);
        var b = await Fx.AddProductAsync(store, "Chưa đếm B", PosProductType.Goods, 4, 1000, 2000);
        await using var db = Fx.NewDb();
        var ctl = Counts(db, store);
        var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null, SeedAllProducts: true)));
        var line = c.Lines.Single(l => l.ProductId == counted.Id);
        Data(await ctl.UpdateLines(c.Id, new PosStockCountsController.UpdateCountLinesDto(
            [new PosStockCountsController.UpdateCountLineDto(line.Id, 9, null)])));
        return (store, c.Id, counted.Id, a.Id, b.Id);
    }

    [Fact]
    public async Task Dong_chua_dem_mac_dinh_bi_chan()
    {
        if (NoDb) return;
        var (store, countId, _, _, _) = await TwoUncountedAsync();
        await using var db = Fx.NewDb();
        var err = Error(await Counts(db, store).CompleteCount(countId));
        Assert.Contains("2 dòng chưa", err);
        var err2 = Error(await Counts(db, store).CompleteCount(countId, new PosStockCountsController.CompleteCountDto("lung tung")));
        Assert.NotNull(err2);
    }

    [Fact]
    public async Task Dong_chua_dem_coi_la_0()
    {
        if (NoDb) return;
        var (store, countId, counted, a, b) = await TwoUncountedAsync();
        // Bán 1 «A» sau khi tạo phiếu: mốc tồn sổ của dòng chưa đếm = tồn LÚC CÂN BẰNG (7) → về 0, không âm.
        await SellAsync(store, (a, 1, 2000, null));
        await using (var db = Fx.NewDb())
        {
            var done = Data(await Counts(db, store).CompleteCount(countId, new PosStockCountsController.CompleteCountDto("zero")));
            Assert.Equal(3, done.Lines.Count);
            Assert.All(done.Lines, l => Assert.NotNull(l.CountedQty));
        }
        Assert.Equal(9, await OnHandAsync(counted));
        Assert.Equal(0, await OnHandAsync(a));
        Assert.Equal(0, await OnHandAsync(b));
    }

    [Fact]
    public async Task Dong_chua_dem_giu_nguyen_ton()
    {
        if (NoDb) return;
        var (store, countId, counted, a, b) = await TwoUncountedAsync();
        await SellAsync(store, (a, 1, 2000, null));
        await using (var db = Fx.NewDb())
        {
            var done = Data(await Counts(db, store).CompleteCount(countId, new PosStockCountsController.CompleteCountDto("keep")));
            var la = done.Lines.Single(l => l.ProductId == a);
            Assert.Equal(7, la.SystemQty);
            Assert.Equal(7, la.CountedQty);
        }
        Assert.Equal(9, await OnHandAsync(counted));
        Assert.Equal(7, await OnHandAsync(a));
        Assert.Equal(4, await OnHandAsync(b));
    }

    [Fact]
    public async Task Dong_chua_dem_bo_khoi_phieu()
    {
        if (NoDb) return;
        var (store, countId, counted, a, b) = await TwoUncountedAsync();
        await using (var db = Fx.NewDb())
        {
            var done = Data(await Counts(db, store).CompleteCount(countId, new PosStockCountsController.CompleteCountDto("remove")));
            Assert.Equal(counted, Assert.Single(done.Lines).ProductId);
            Assert.Equal("Completed", done.Status);
        }
        Assert.Equal(9, await OnHandAsync(counted));
        Assert.Equal(8, await OnHandAsync(a));
        Assert.Equal(4, await OnHandAsync(b));
    }

    [Fact]
    public async Task Nhap_file_dat_so_va_cong_them_thung_quy_ve_dong_goc_giu_moc_ton_so()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var lon = await Fx.AddProductAsync(store, "Bia lon", PosProductType.Goods, 100, 10000, 15000, p =>
        {
            p.BaseUnitName = "Lon";
            p.IsDirectSale = true;
        });
        var thung = await AddUnitAsync(store, lon.Id, "Thùng", 24);
        var moi = await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, 12, 3000, 5000);
        var dv = await Fx.AddProductAsync(store, "Giữ xe", PosProductType.Service, 0, 0, 5000);
        // Biến thể ĐVT quy đổi «Lốc» = 6 lon (SKU riêng) → cũng đếm vào dòng gốc.
        var loc = new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = lon.Id, SkuCode = "LOC" + Guid.NewGuid().ToString("N")[..6],
            Name = "Lốc", AttributeJson = PosVariantStockHelper.UnitOnlyAttributeJson("Lốc", 6), IsActive = true,
        };
        await using (var db = Fx.NewDb())
        {
            db.PosProductVariants.Add(loc);
            await db.SaveChangesAsync();
        }

        Guid countId;
        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto(
                "KK", null, Scope: "products", ProductIds: [lon.Id])));
            var line = Assert.Single(c.Lines);
            Assert.Null(line.VariantId);
            // Đếm lần đầu → chốt tồn sổ 100.
            Data(await ctl.UpdateLines(c.Id, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(line.Id, 1, null)])));
            countId = c.Id;
        }

        // Bán 5 lon sau khi đếm: mốc «lúc đếm» phải giữ 100.
        await SellAsync(store, (lon.Id, 5, 15000, null));

        await using (var db = Fx.NewDb())
        {
            var ctl = Counts(db, store);
            // Đặt số: 10 lon + 2 thùng (24) = 58; thêm hàng mới chưa có trong phiếu; dịch vụ bị bỏ qua.
            var r = Data(await ctl.ImportLines(countId, new PosStockCountsController.ImportCountLinesDto("set",
            [
                new PosStockCountsController.ImportCountLineInput(lon.Id, null, null, null, 10),
                new PosStockCountsController.ImportCountLineInput(lon.Id, null, thung, 24, 2),
                new PosStockCountsController.ImportCountLineInput(moi.Id, null, null, null, 11),
                new PosStockCountsController.ImportCountLineInput(dv.Id, null, null, null, 1),
            ])));
            Assert.Equal(1, r.Updated);
            Assert.Equal(1, r.Created);
            Assert.Single(r.Errors);
            var l = r.Count.Lines.Single(x => x.ProductId == lon.Id);
            Assert.Equal(58, l.CountedQty);
            Assert.Equal(100, l.SystemQty);
            var ln = r.Count.Lines.Single(x => x.ProductId == moi.Id);
            Assert.Equal(11, ln.CountedQty);
            Assert.Equal(12, ln.SystemQty);
            Assert.Equal(2, r.Count.Lines.Count);

            // Cộng thêm: 1 thùng + 1 lốc (biến thể ĐVT, hệ số 6) = 30 → 88 trên dòng gốc.
            r = Data(await ctl.ImportLines(countId, new PosStockCountsController.ImportCountLinesDto("add",
            [
                new PosStockCountsController.ImportCountLineInput(lon.Id, null, thung, null, 1),
                new PosStockCountsController.ImportCountLineInput(lon.Id, loc.Id, null, null, 1),
            ])));
            Assert.Equal(1, r.Updated);
            Assert.Equal(0, r.Created);
            l = Assert.Single(r.Count.Lines, x => x.ProductId == lon.Id);
            Assert.Null(l.VariantId);
            Assert.Equal(88, l.CountedQty);
            Assert.Equal(100, l.SystemQty);

            // Cách nhập lạ → lỗi.
            Assert.NotNull(Error(await ctl.ImportLines(countId, new PosStockCountsController.ImportCountLinesDto("xyz",
                [new PosStockCountsController.ImportCountLineInput(lon.Id, null, null, null, 1)]))));

            db.ChangeTracker.Clear();
            Data(await ctl.CompleteCount(countId));
        }
        // 95 hiện tại + (88 − 100) = 83; nước suối 12 + (11 − 12) = 11.
        Assert.Equal(83, await OnHandAsync(lon.Id));
        Assert.Equal(11, await OnHandAsync(moi.Id));
    }
}
