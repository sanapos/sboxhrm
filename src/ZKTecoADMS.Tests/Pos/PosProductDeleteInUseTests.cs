using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Lỗi thật (karaoke, 11/12/2026): chủ quán xóa hàng «DỊCH VỤ (NAM)» khi món còn trên 2 phòng đang mở →
/// máy bán không dựng được món («Thiếu món trên giỏ»), lưu / thanh toán báo «Hàng hóa không hợp lệ: {guid}».
/// Nay: không cho xóa hàng còn trên đơn chưa thanh toán; dữ liệu cũ thì câu báo nêu tên món.
/// </summary>
[Collection("pos-pg")]
public class PosProductDeleteInUseTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Fact]
    public async Task Khong_xoa_duoc_hang_con_tren_phong_dang_mo()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var svc = await Fx.AddProductAsync(store, "DỊCH VỤ (NAM)", PosProductType.Service, 0, 0, 150000);
        var order = await SeedDraftAsync(store, svc, "Phòng GIA ĐÌNH 2");

        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store).DeleteProduct(svc.Id);
            var conflict = Assert.IsType<ConflictObjectResult>(r.Result);
            var msg = Assert.IsType<ZKTecoADMS.Application.Models.AppResponse<object>>(conflict.Value).Message;
            Assert.Contains("Phòng GIA ĐÌNH 2", msg);
            Assert.Contains("1 đơn chưa thanh toán", msg);
        }
        await using (var db = Fx.NewDb())
        {
            var p = await db.PosProducts.IgnoreQueryFilters().SingleAsync(x => x.Id == svc.Id);
            Assert.Null(p.Deleted);
            Assert.True(p.IsActive);
        }

        // Đơn đã thanh toán → xóa được (đơn cũ giữ tên món trên dòng).
        await using (var db = Fx.NewDb())
        {
            await db.PosSaleOrders.Where(o => o.Id == order).ExecuteUpdateAsync(s => s.SetProperty(o => o.Status, PosSaleOrderStatus.Completed));
        }
        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store).DeleteProduct(svc.Id);
            Assert.IsType<OkObjectResult>(r.Result);
        }
    }

    [Fact]
    public async Task Dong_tro_toi_hang_da_xoa_bao_ten_mon()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var svc = await Fx.AddProductAsync(store, "DỊCH VỤ (NAM)", PosProductType.Service, 0, 0, 150000);
        await using (var db = Fx.NewDb())
        {
            await db.PosProducts.Where(p => p.Id == svc.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.Deleted, DateTime.UtcNow).SetProperty(p => p.IsActive, false));
        }
        await using (var db = Fx.NewDb())
        {
            var msg = await PosSaleStockHelper.InvalidLineProductMessageAsync(db, store, svc.Id);
            Assert.Contains("«DỊCH VỤ (NAM)» đã bị xóa", msg);
            Assert.DoesNotContain(svc.Id.ToString(), msg);
            // Hàng của cửa hàng khác: không lộ tên.
            var other = await PosSaleStockHelper.InvalidLineProductMessageAsync(db, Guid.NewGuid(), svc.Id);
            Assert.DoesNotContain("DỊCH VỤ", other);
        }
    }

    [Fact]
    public async Task Khong_xoa_bien_the_don_vi_bang_gia_dang_tren_don_mo()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tea = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 0, 0, 30000);
        var variant = new PosProductVariant { Id = Guid.NewGuid(), StoreId = store, ProductId = tea.Id, SkuCode = "TS-L" + Guid.NewGuid().ToString("N")[..4], Name = "Size L", BasePrice = 35000, IsActive = true };
        var box = new PosProductUnit { Id = Guid.NewGuid(), StoreId = store, ProductId = tea.Id, UnitName = "Thùng", ConversionRate = 24, BasePrice = 700000, IsActive = true };
        var pl = new PosPriceList { Id = Guid.NewGuid(), StoreId = store, Name = "Giá khách sỉ", IsActive = true };
        await using (var db = Fx.NewDb())
        {
            db.PosProductVariants.Add(variant);
            db.PosProductUnits.Add(box);
            db.PosPriceLists.Add(pl);
            await db.SaveChangesAsync();
        }
        var order = await SeedDraftAsync(store, tea, "Bàn 5", l => { l.VariantId = variant.Id; l.UnitId = box.Id; l.UnitName = "Thùng"; });
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == order).ExecuteUpdateAsync(s => s.SetProperty(o => o.PriceListId, pl.Id));

        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosProductVariantsController(db, NullLogger<PosProductVariantsController>.Instance), store).Delete(tea.Id, variant.Id);
            Assert.Contains("Bàn 5", Msg(Assert.IsType<ConflictObjectResult>(r.Result).Value));
        }
        await using (var db = Fx.NewDb())
        {
            // Lưu danh sách biến thể bỏ mất «Size L» → cũng chặn.
            var r = await PosPgFixture.As(new PosProductVariantsController(db, NullLogger<PosProductVariantsController>.Instance), store)
                .Sync(tea.Id, new PosProductVariantsController.SyncVariantsDto([]));
            var bad = Assert.IsType<BadRequestObjectResult>(r.Result);
            Assert.Contains("«Size L»", Assert.IsType<ZKTecoADMS.Application.Models.AppResponse<List<PosProductVariantsController.VariantDto>>>(bad.Value).Message);
        }
        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosProductUnitsController(db), store).DeleteUnit(tea.Id, box.Id);
            Assert.Contains("«Thùng»", Msg(Assert.IsType<ConflictObjectResult>(r.Result).Value));
        }
        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosPriceListsController(db), store).Delete(pl.Id);
            Assert.Contains("«Giá khách sỉ»", Msg(Assert.IsType<ConflictObjectResult>(r.Result).Value));
        }
        await using (var db = Fx.NewDb())
        {
            Assert.Null((await db.PosProductVariants.IgnoreQueryFilters().SingleAsync(x => x.Id == variant.Id)).Deleted);
            Assert.Null((await db.PosProductUnits.IgnoreQueryFilters().SingleAsync(x => x.Id == box.Id)).Deleted);
            Assert.Null((await db.PosPriceLists.IgnoreQueryFilters().SingleAsync(x => x.Id == pl.Id)).Deleted);
        }

        // Đơn đã thanh toán → xóa được cả ba.
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == order).ExecuteUpdateAsync(s => s.SetProperty(o => o.Status, PosSaleOrderStatus.Completed));
        await using (var db = Fx.NewDb())
            Assert.IsType<OkObjectResult>((await PosPgFixture.As(new PosProductVariantsController(db, NullLogger<PosProductVariantsController>.Instance), store).Delete(tea.Id, variant.Id)).Result);
        await using (var db = Fx.NewDb())
            Assert.IsType<OkObjectResult>((await PosPgFixture.As(new PosProductUnitsController(db), store).DeleteUnit(tea.Id, box.Id)).Result);
        await using (var db = Fx.NewDb())
            Assert.IsType<OkObjectResult>((await PosPgFixture.As(new PosPriceListsController(db), store).Delete(pl.Id)).Result);
    }

    [Fact]
    public async Task Don_vi_da_xoa_van_quy_doi_dung_he_so()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var beer = await Fx.AddProductAsync(store, "Bia lon", PosProductType.Goods, 0, 100, 15000);
        var box = new PosProductUnit { Id = Guid.NewGuid(), StoreId = store, ProductId = beer.Id, UnitName = "Thùng", ConversionRate = 24, BasePrice = 330000, IsActive = false, Deleted = DateTime.UtcNow };
        await using (var db = Fx.NewDb())
        {
            db.PosProductUnits.Add(box);
            await db.SaveChangesAsync();
        }
        await using (var db = Fx.NewDb())
        {
            var rates = await PosSaleStockHelper.LoadUnitConversionRatesAsync(db, [box.Id]);
            // Trước đây ĐVT đã xóa bị bỏ qua → 2 thùng trừ kho thành 2 lon.
            Assert.Equal(48m, PosSaleStockHelper.QtyInBase(2, box.Id, rates));
        }
    }

    [Fact]
    public async Task Don_co_san_mon_cua_hang_da_xoa_van_luu_va_thanh_toan_duoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var svc = await Fx.AddProductAsync(store, "DỊCH VỤ (NAM)", PosProductType.Service, 0, 0, 150000);
        var beer = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 50, 10000, 20000);
        var order = await SeedDraftAsync(store, svc, "Phòng GIA ĐÌNH 5");
        // Dữ liệu cũ (trước khi chặn xóa): hàng bị xóa lúc món còn trên phòng.
        await using (var db = Fx.NewDb())
            await db.PosProducts.Where(p => p.Id == svc.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.Deleted, DateTime.UtcNow).SetProperty(p => p.IsActive, false));

        // Lưu phòng (giữ dòng cũ + gọi thêm bia): trước đây 400 «Hàng hóa không hợp lệ» mỗi lần lưu.
        await using (var db = Fx.NewDb())
        {
            var r = await Sales(db, store).UpdateSale(order, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(svc.Id, 1, null, 150000, null), new PosSalesController.SaleLineDto(beer.Id, 2, null, 20000, null)],
                0, 0, "Tiền mặt", null, null, null));
            Assert.Null(Error(r));
        }
        // Món MỚI của hàng đã xóa (đơn khác chưa có dòng đó) vẫn bị chặn.
        var other = await SeedDraftAsync(store, beer, "Phòng 6");
        await using (var db = Fx.NewDb())
        {
            var r = await Sales(db, store).UpdateSale(other, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(beer.Id, 1, null, 20000, null), new PosSalesController.SaleLineDto(svc.Id, 1, null, 150000, null)],
                0, 0, "Tiền mặt", null, null, null));
            Assert.Contains("đã bị xóa", Error(r) ?? "");
        }
        // Thanh toán phòng có dòng cũ: được, tiền đủ 190.000.
        await using (var db = Fx.NewDb())
        {
            var r = Data(await Sales(db, store).UpdateSale(order, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(svc.Id, 1, null, 150000, null), new PosSalesController.SaleLineDto(beer.Id, 2, null, 20000, null)],
                0, 190000, "Tiền mặt", null, null, null, Complete: true)));
            Assert.Equal("Completed", r.Status);
            Assert.Equal(190000m, r.Total);
        }
        Assert.Equal(48, await OnHandAsync(beer.Id));
    }

    /// <summary>
    /// Phòng còn món của hàng đã xóa (dữ liệu cũ): thu ngân bỏ món đó khỏi giỏ rồi lưu / thanh toán phải được —
    /// kể cả món đã báo bếp (quản lý) và khi máy gửi kèm nền gộp 3 chiều như app thật.
    /// </summary>
    [Fact]
    public async Task Bo_mon_cua_hang_da_xoa_khoi_phong_dang_mo_duoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var svc = await Fx.AddProductAsync(store, "DỊCH VỤ (NAM)", PosProductType.Service, 0, 0, 150000);
        var beer = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 50, 10000, 20000);
        var order = await SeedDraftAsync(store, svc, "Phòng GIA ĐÌNH 7", l => { l.KitchenSentQty = 1; l.KitchenSentAt = DateTime.UtcNow; });
        await using (var db = Fx.NewDb())
            await db.PosProducts.Where(p => p.Id == svc.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.Deleted, DateTime.UtcNow).SetProperty(p => p.IsActive, false));
        // App bản cũ tải hàng theo id để dựng món: hàng đã xóa còn trên phòng mở vẫn trả về (ngừng bán).
        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store).GetProduct(svc.Id);
            var got = Assert.IsType<ZKTecoADMS.Application.Models.AppResponse<PosProductsController.PosProductDto>>(
                Assert.IsType<OkObjectResult>(r.Result).Value).Data!;
            Assert.Equal("DỊCH VỤ (NAM)", got.Name);
            Assert.False(got.IsActive);
        }
        Guid svcLine;
        await using (var db = Fx.NewDb())
            svcLine = await db.PosSaleOrderLines.Where(l => l.SaleOrderId == order).Select(l => l.Id).SingleAsync();

        // Bỏ món đã xóa, gọi thêm bia — gửi nền như app (dòng server lúc đồng bộ).
        var baseLines = new List<PosSalesController.BaseLineDto> { new(svcLine, svc.Id, null, null, null, 1, KitchenSentQty: 1) };
        await using (var db = Fx.NewDb())
        {
            var r = await Sales(db, store).UpdateSale(order, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(beer.Id, 2, null, 20000, null)],
                0, 0, "Tiền mặt", null, null, null, BaseLines: baseLines));
            Assert.Null(Error(r));
        }
        await using (var db = Fx.NewDb())
        {
            var live = await db.PosSaleOrderLines.Where(l => l.SaleOrderId == order && l.Deleted == null).ToListAsync();
            Assert.DoesNotContain(live, l => l.ProductId == svc.Id);
            Assert.Single(live);
        }

        // Thanh toán phần còn lại: 40.000.
        await using (var db = Fx.NewDb())
        {
            var r = Data(await Sales(db, store).UpdateSale(order, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(beer.Id, 2, null, 20000, null)],
                0, 40000, "Tiền mặt", null, null, null, Complete: true)));
            Assert.Equal("Completed", r.Status);
            Assert.Equal(40000m, r.Total);
        }

        // Phòng chỉ còn đúng món đã xóa: bỏ hết (giỏ trống) cũng phải được.
        var only = await SeedDraftAsync(store, beer, "Phòng 8");
        await using (var db = Fx.NewDb())
            await db.PosSaleOrderLines.Where(l => l.SaleOrderId == only)
                .ExecuteUpdateAsync(s => s.SetProperty(l => l.ProductId, svc.Id).SetProperty(l => l.ProductName, "DỊCH VỤ (NAM)"));
        await using (var db = Fx.NewDb())
        {
            var r = await Sales(db, store).UpdateSale(only, new PosSalesController.UpdateSaleDto(
                [], 0, 0, "Tiền mặt", null, null, null));
            Assert.Null(Error(r));
        }
        await using (var db = Fx.NewDb())
            Assert.False(await db.PosSaleOrderLines.AnyAsync(l => l.SaleOrderId == only && l.Deleted == null));

        // Không còn đơn mở nào có món đó → hàng đã xóa không trả về nữa.
        await using (var db = Fx.NewDb())
        {
            var r = await PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store).GetProduct(svc.Id);
            Assert.IsType<NotFoundObjectResult>(r.Result);
        }
    }

    static string Msg(object? v) => Assert.IsType<ZKTecoADMS.Application.Models.AppResponse<object>>(v).Message ?? "";

    async Task<Guid> SeedDraftAsync(Guid store, PosProduct p, string room, Action<PosSaleOrderLine>? line = null)
    {
        await using var db = Fx.NewDb();
        var area = new PosServiceArea { Id = Guid.NewGuid(), StoreId = store, Name = "PHÒNG GIA ĐÌNH" };
        db.PosServiceAreas.Add(area);
        var res = new PosServiceResource { Id = Guid.NewGuid(), StoreId = store, AreaId = area.Id, Code = "R" + Guid.NewGuid().ToString("N")[..5], Name = room, IsActive = true };
        var order = new PosSaleOrder
        {
            Id = Guid.NewGuid(), StoreId = store, OrderNo = "BAN" + Guid.NewGuid().ToString("N")[..6],
            Status = PosSaleOrderStatus.Draft, ServiceResourceId = res.Id, SubTotal = p.BasePrice, Total = p.BasePrice,
        };
        db.PosServiceResources.Add(res);
        db.PosSaleOrders.Add(order);
        var l = new PosSaleOrderLine
        {
            Id = Guid.NewGuid(), StoreId = store, SaleOrderId = order.Id, ProductId = p.Id, ProductName = p.Name,
            Qty = 1, UnitPrice = p.BasePrice, LineTotal = p.BasePrice, IsActive = true,
        };
        line?.Invoke(l);
        db.PosSaleOrderLines.Add(l);
        await db.SaveChangesAsync();
        return order.Id;
    }
}
