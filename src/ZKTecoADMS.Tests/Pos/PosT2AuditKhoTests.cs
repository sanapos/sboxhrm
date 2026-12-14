using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.DTOs.Hkd;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Lỗi KHO mức Trung bình / Thấp tìm ra khi rà SBOX POS trên Sunmi T2 (13/12/2026): trả combo / món định lượng theo
/// thành phần lúc bán, tiền về tự hoàn tất kiểm tồn chi nhánh, trả NCC theo chi nhánh, lô của biến thể chỉ-ĐVT,
/// S2d lấy giá vốn hàng trả, kiểm kê thừa không sinh lô KK, đối soát giữ chỗ không bỏ nguyên đơn, chỉnh tồn tay.
/// </summary>
[Collection("pos-pg")]
public class PosT2AuditKhoTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed record Shop(Guid Store, Guid Hq, Guid B);

    /// <summary>Cửa hàng có trụ sở + chi nhánh B (B chưa có dòng tồn lưu → tồn B = 0, mọi hàng nằm ở trụ sở).</summary>
    async Task<Shop> ShopAsync()
    {
        var store = await Fx.NewStoreAsync();
        var hq = Guid.NewGuid();
        var b = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.Branches.AddRange(
            new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
            new Branch { Id = b, StoreId = store, Code = "B", Name = "Chi nhánh B", IsActive = true });
        await db.SaveChangesAsync();
        return new Shop(store, hq, b);
    }

    static T WithBranch<T>(T controller, Guid store, IBranchContext ctx) where T : ControllerBase
    {
        PosPgFixture.As(controller, store);
        var services = new ServiceCollection();
        services.AddSingleton(ctx);
        controller.ControllerContext.HttpContext.RequestServices = services.BuildServiceProvider();
        return controller;
    }

    async Task<Guid> UnitOnlyVariantAsync(Guid store, Guid productId, string name, decimal rate)
    {
        var v = new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = productId, SkuCode = "V" + Guid.NewGuid().ToString("N")[..6],
            Name = name, AttributeJson = PosVariantStockHelper.UnitOnlyAttributeJson(name, rate), IsActive = true,
        };
        await using var db = Fx.NewDb();
        db.PosProductVariants.Add(v);
        await db.SaveChangesAsync();
        return v.Id;
    }

    // ── K4: trả combo / món định lượng hoàn theo thành phần đã trừ lúc bán ──────────────────────

    [Fact]
    public async Task Tra_combo_sau_khi_sua_thanh_phan_hoan_dung_phan_da_tru_luc_ban()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = (await Fx.AddProductAsync(store, "Gà rán", PosProductType.Goods, 10, 10000, 20000)).Id;
        var b = (await Fx.AddProductAsync(store, "Pepsi", PosProductType.Goods, 10, 5000, 10000)).Id;
        var combo = (await Fx.AddProductAsync(store, "Combo gà", PosProductType.Combo, 0, 0, 50000)).Id;
        await AddComboLineAsync(store, combo, a, 1);
        await AddComboLineAsync(store, combo, b, 2);

        var order = await SellAsync(store, (combo, 2, 50000, null));
        Assert.Equal(8, await OnHandAsync(a));
        Assert.Equal(6, await OnHandAsync(b));

        // Chủ sửa combo sau khi bán: bỏ Pepsi, gà 1 → 5.
        await using (var db = Fx.NewDb())
        {
            await db.PosProductComboLines.Where(c => c.ComboProductId == combo && c.ComponentProductId == b)
                .ExecuteUpdateAsync(s => s.SetProperty(c => c.Deleted, DateTime.UtcNow));
            await db.PosProductComboLines.Where(c => c.ComboProductId == combo && c.ComponentProductId == a)
                .ExecuteUpdateAsync(s => s.SetProperty(c => c.Qty, 5m));
        }

        var r = await ReturnAsync(store, order.Id, (combo, 1));
        Assert.Null(Error(r));
        // Hoàn đúng 1 gà + 2 Pepsi đã trừ cho 1 combo (trước đây: +5 gà, Pepsi không hoàn).
        Assert.Equal(9, await OnHandAsync(a));
        Assert.Equal(8, await OnHandAsync(b));

        // Trả nốt combo còn lại → về đúng tồn ban đầu.
        Assert.Null(Error(await ReturnAsync(store, order.Id, (combo, 1))));
        Assert.Equal(10, await OnHandAsync(a));
        Assert.Equal(10, await OnHandAsync(b));
    }

    [Fact]
    public async Task Tra_mon_dinh_luong_sau_khi_sua_cong_thuc_hoan_dung_NVL_da_tru()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var bot = (await Fx.AddProductAsync(store, "Bột trà", PosProductType.Material, 1000, 200, 0)).Id;
        var ly = (await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 0, 0, 30000)).Id;
        await AddRecipeLineAsync(store, ly, bot, 25);

        var order = await SellAsync(store, (ly, 2, 30000, null));
        Assert.Equal(950, await OnHandAsync(bot));

        await using (var db = Fx.NewDb())
            await db.PosProductRecipeLines.Where(c => c.ParentProductId == ly)
                .ExecuteUpdateAsync(s => s.SetProperty(c => c.Qty, 40m));

        Assert.Null(Error(await ReturnAsync(store, order.Id, (ly, 1))));
        // Hoàn 25 g đã trừ (trước đây 40 g theo công thức mới).
        Assert.Equal(975, await OnHandAsync(bot));
    }

    // ── K5: tiền về tự hoàn tất kiểm tồn theo chi nhánh của đơn ─────────────────────────────────

    [Fact]
    public async Task Tien_ve_tu_hoan_tat_don_chi_nhanh_het_hang_bi_chan()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        // 10 cái đều ở trụ sở, chi nhánh B = 0.
        var banh = (await Fx.AddProductAsync(s.Store, "Bánh", PosProductType.Goods, 10, 4000, 10000)).Id;
        var id = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = id, StoreId = s.Store, BranchId = s.B, OrderNo = "TMP-" + id.ToString("N")[..6],
                Status = PosSaleOrderStatus.Draft, SubTotal = 20000, Total = 20000, IsActive = true,
            });
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = s.Store, SaleOrderId = id, ProductId = banh, ProductName = "Bánh",
                Qty = 2, UnitPrice = 10000, LineTotal = 20000, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
        {
            var order = await db.PosSaleOrders.AsTracking().Include(o => o.Lines).FirstAsync(o => o.Id == id);
            var (ok, err) = await PosOnlineOrderHelper.TryCompletePaidDraftAsync(
                db, s.Store, order, "tingee-webhook", "Tingee", 20000, closeTableSession: false);
            Assert.False(ok);
            Assert.Contains("Chi nhánh", err);
        }
        Assert.Equal(PosSaleOrderStatus.Draft, (await OrderAsync(id)).Status);
        Assert.Equal(10, await OnHandAsync(banh));
    }

    // ── K6: trả hàng NCC kiểm tồn chi nhánh của phiếu ──────────────────────────────────────────

    [Fact]
    public async Task Tra_hang_NCC_o_chi_nhanh_het_hang_bi_chan()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = (await Fx.AddProductAsync(s.Store, "Nước suối", PosProductType.Goods, 10, 3000, 5000)).Id;
        var ret = new PosPurchaseReturn
        {
            Id = Guid.NewGuid(), StoreId = s.Store, BranchId = s.B, ReturnNo = "TN-K6", IsActive = true,
        };
        var lines = new List<PosPurchaseReturnLine>
        {
            new() { Id = Guid.NewGuid(), StoreId = s.Store, ReturnId = ret.Id, ProductId = p, ProductName = "Nước suối", Qty = 2, CostPrice = 3000, IsActive = true },
        };
        await using (var db = Fx.NewDb())
        {
            var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
                PosPurchaseStockHelper.ApplyReturnStockAsync(db, s.Store, ret, lines, "test"));
            Assert.Contains("Chi nhánh", ex.Message);
        }

        // Phiếu của trụ sở (đang giữ 10) thì trả được.
        ret.BranchId = s.Hq;
        await using (var db = Fx.NewDb())
        {
            await PosPurchaseStockHelper.ApplyReturnStockAsync(db, s.Store, ret, lines, "test");
            // Như PosPurchaseReturnsController: phiếu + dòng lưu cùng lượt với thẻ kho (thẻ kho trỏ PurchaseReturnId).
            db.PosPurchaseReturns.Add(ret);
            db.PosPurchaseReturnLines.AddRange(lines);
            await db.SaveChangesAsync();
        }
        Assert.Equal(8, await OnHandAsync(p));
    }

    // ── K7: lô của biến thể chỉ-ĐVT dùng chung với hàng cha ─────────────────────────────────────

    [Fact]
    public async Task Lo_nhap_theo_thung_ban_le_duoc_theo_FEFO()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var lon = (await Fx.AddProductAsync(store, "Bia lon", PosProductType.Goods, 48, 10000, 15000,
            p => { p.TrackExpiry = true; p.BaseUnitName = "Lon"; })).Id;
        var thung = await UnitOnlyVariantAsync(store, lon, "Thùng", 24);
        // Lô nhập theo Thùng (dữ liệu tạo trước khi sửa: gắn biến thể Thùng, SL theo lon).
        var lotId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosStockLots.Add(new PosStockLot
            {
                Id = lotId, StoreId = store, ProductId = lon, VariantId = thung, LotNo = "L1",
                ExpiryDate = DateTime.UtcNow.AddDays(30), QtyOnHand = 48, UnitCost = 10000,
                Status = PosStockLotStatus.Active, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        // Trước đây: «Không đủ tồn lô/HSD» (bán lẻ không thấy lô gắn Thùng).
        await SellAsync(store, (lon, 5, 15000, null));
        Assert.Equal(43, await OnHandAsync(lon));
        await using var check = Fx.NewDb();
        Assert.Equal(43, (await check.PosStockLots.SingleAsync(l => l.Id == lotId)).QtyOnHand);
        Assert.True(await check.PosStockTransactions.AnyAsync(t => t.ProductId == lon && t.LotId == lotId &&
            t.TransactionType == PosStockTransactionType.Sale && t.QtyChange == -5));
    }

    // ── K8: S2d ghi giá trị hàng khách trả theo giá vốn, không theo tiền hoàn ────────────────────

    [Fact]
    public async Task So_S2d_hang_khach_tra_nhap_theo_gia_von()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Áo thun", PosProductType.Goods, 10, 10000, 30000)).Id;
        var order = await SellAsync(store, (p, 1, 30000, null));
        Assert.Null(Error(await ReturnAsync(store, order.Id, (p, 1))));

        await using var db = Fx.NewDb();
        var today = DateTime.UtcNow.AddHours(7).Date;
        var res = await PosPgFixture.As(new HkdBooksController(db), store)
            .PreviewBook("S2d", today.AddDays(-1), today.AddDays(1));
        var dto = ((AppResponse<HkdBookPreviewDto>)((OkObjectResult)res).Value!).Data!;
        var returnRow = Assert.Single(dto.Rows, r => r.ContainsKey("qtyIn"));
        // Trước đây 30.000đ (tiền hoàn).
        Assert.Equal(10000m, Convert.ToDecimal(returnRow["valIn"]));
    }

    // ── K10: kiểm kê thừa hàng không quản lý lô không sinh lô KK ────────────────────────────────

    [Fact]
    public async Task Kiem_ke_thua_hang_khong_theo_lo_khong_tao_lo()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sp = (await Fx.AddProductAsync(store, "Mì gói", PosProductType.Goods, 10, 3000, 5000)).Id;
        await using (var db = Fx.NewDb())
        {
            var ctl = PosPgFixture.As(new PosStockCountsController(db), store);
            var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null)));
            c = Data(await ctl.AddLines(c.Id, [new PosStockCountsController.AddCountLineInput(sp, null)]));
            Data(await ctl.UpdateLines(c.Id, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(c.Lines[0].Id, 12, true)])));
            Data(await ctl.CompleteCount(c.Id));
        }
        Assert.Equal(12, await OnHandAsync(sp));
        await using var check = Fx.NewDb();
        Assert.False(await check.PosStockLots.AnyAsync(l => l.ProductId == sp));
        var adj = await check.PosStockTransactions.SingleAsync(t => t.ProductId == sp && t.StockCountId != null);
        Assert.Equal(2, adj.QtyChange);
        Assert.Null(adj.LotId);
    }

    [Fact]
    public async Task Kiem_ke_thua_hang_theo_HSD_van_tao_lo_KK()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sp = (await Fx.AddProductAsync(store, "Sữa chua", PosProductType.Goods, 0, 5000, 8000,
            p => p.TrackExpiry = true)).Id;
        await using (var db = Fx.NewDb())
        {
            var ctl = PosPgFixture.As(new PosStockCountsController(db), store);
            var c = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null)));
            c = Data(await ctl.AddLines(c.Id, [new PosStockCountsController.AddCountLineInput(sp, null)]));
            Data(await ctl.UpdateLines(c.Id, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(c.Lines[0].Id, 3, true)])));
            Data(await ctl.CompleteCount(c.Id));
        }
        await using var check = Fx.NewDb();
        Assert.Equal(3, (await check.PosStockLots.SingleAsync(l => l.ProductId == sp)).QtyOnHand);
    }

    // ── K11: đối soát giữ chỗ không bỏ nguyên đơn có món đã xóa ────────────────────────────────

    [Fact]
    public async Task Doi_soat_giu_cho_don_co_mon_da_xoa_van_giu_cac_mon_con_lai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = (await Fx.AddProductAsync(store, "Cơm gà", PosProductType.Goods, 10, 20000, 40000)).Id;
        var b = (await Fx.AddProductAsync(store, "Món cũ", PosProductType.Goods, 10, 20000, 40000)).Id;
        var id = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = id, StoreId = store, OrderNo = "TMP-" + id.ToString("N")[..6],
                Status = PosSaleOrderStatus.Draft, SubTotal = 120000, Total = 120000, IsActive = true,
            });
            db.PosSaleOrderLines.AddRange(
                new PosSaleOrderLine { Id = Guid.NewGuid(), StoreId = store, SaleOrderId = id, ProductId = a, ProductName = "Cơm gà", Qty = 2, UnitPrice = 40000, LineTotal = 80000, IsActive = true },
                new PosSaleOrderLine { Id = Guid.NewGuid(), StoreId = store, SaleOrderId = id, ProductId = b, ProductName = "Món cũ", Qty = 1, UnitPrice = 40000, LineTotal = 40000, IsActive = true });
            await db.SaveChangesAsync();
            await db.PosProducts.Where(p => p.Id == b)
                .ExecuteUpdateAsync(x => x.SetProperty(p => p.Deleted, DateTime.UtcNow));
        }

        await using (var db = Fx.NewDb())
            await PosReservedStockReconciler.RecomputeStoreAsync(db, store);

        await using var check = Fx.NewDb();
        // Trước đây 0 (đơn bị bỏ cả vì «Món cũ» đã xóa).
        Assert.Equal(2, (await check.PosProducts.SingleAsync(p => p.Id == a)).ReservedQty);
    }

    // ── K12: chỉnh tồn tay ──────────────────────────────────────────────────────────────────

    [Fact]
    public async Task Chinh_ton_tay_luon_ghi_loai_dieu_chinh()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Bút bi", PosProductType.Goods, 10, 2000, 5000)).Id;
        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosStockController(db), store).AdjustStock(p,
                new PosStockController.StockAdjustDto(-2, "Hỏng", PosStockTransactionType.Sale, null));
            Assert.Equal("Adjust", Data(r).TransactionType);
        }
        Assert.Equal(8, await OnHandAsync(p));
        await using var check = Fx.NewDb();
        var tx = await check.PosStockTransactions.SingleAsync(t => t.ProductId == p);
        Assert.Equal(PosStockTransactionType.Adjust, tx.TransactionType);
    }

    [Fact]
    public async Task Chinh_ton_tay_theo_bien_the_kiem_ton_chi_nhanh()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var lon = (await Fx.AddProductAsync(s.Store, "Bia lon", PosProductType.Goods, 100, 10000, 15000)).Id;
        var thung = await UnitOnlyVariantAsync(s.Store, lon, "Thùng", 24);
        var atB = new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = s.B };
        await using (var db = Fx.NewDb())
        {
            var r = await WithBranch(new PosStockController(db), s.Store, atB).AdjustStock(lon,
                new PosStockController.StockAdjustDto(-1, "Hỏng", PosStockTransactionType.Adjust, thung));
            Assert.Contains("Chi nhánh", Error(r));
        }
        Assert.Equal(100, await OnHandAsync(lon));
    }
}
