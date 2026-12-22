using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Đồng bộ đơn offline đã thu tiền: điều kiện đổi lúc mất mạng không làm đơn kẹt «lỗi»; thanh toán online hết giờ chờ
/// rồi thu offline không báo nhảy số; món máy khác gọi thêm cho bàn không bị xóa.
/// </summary>
[Collection("pos-pg")]
public class PosOfflineSyncFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Dev = "a:dev-sync";

    static PosSalesController.CreateSaleDto Offline(Guid product, string no, decimal qty = 1,
        Guid? customerId = null, Guid? priceListId = null) =>
        new([new PosSalesController.SaleLineDto(product, qty, null, 10000, null)],
            0, 10000 * qty, "Tiền mặt", "Chị Hoa", customerId, null,
            ClientRequestId: "cr-" + no, PriceListId: priceListId, PriceListName: priceListId == null ? null : "Giá sỉ",
            OfflineNo: no, OfflineAt: DateTime.UtcNow.AddHours(-1), OfflineDeviceKey: Dev);

    async Task<(Guid Store, Guid Product)> SetupAsync()
    {
        var store = await Fx.NewStoreAsync();
        await Fx.IssueOfflineBlockAsync(store, Dev);
        var p = (await Fx.AddProductAsync(store, "Bánh bao", PosProductType.Goods, 50, 4000, 10000)).Id;
        return (store, p);
    }

    [Fact]
    public async Task Deleted_customer_and_product_do_not_reject_paid_offline_sale()
    {
        if (NoDb) return;
        var (store, p) = await SetupAsync();
        var customer = new PosCustomer
        {
            Id = Guid.NewGuid(), StoreId = store, CustomerCode = "KHOFF1", Name = "Chị Hoa", IsActive = true,
        };
        await using (var db = Fx.NewDb())
        {
            db.PosCustomers.Add(customer);
            await db.SaveChangesAsync();
            // Trong lúc máy mất mạng: quản lý xóa khách và ngừng bán món.
            await db.PosCustomers.Where(c => c.Id == customer.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(c => c.Deleted, DateTime.UtcNow));
            await db.PosProducts.Where(x => x.Id == p)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, DateTime.UtcNow));
        }

        PosSalesController.SaleOrderDto r;
        await using (var db = Fx.NewDb())
            r = Data(await Sales(db, store).CreateSale(Offline(p, "OFF-000011", customerId: customer.Id)));
        var order = await OrderAsync(r.Id);
        Assert.Equal(PosSaleOrderStatus.Completed, order.Status);
        Assert.Equal("OFF-000011", order.OfflineNo);
        Assert.Null(order.CustomerId);
        Assert.Equal(10000, order.Total);
        Assert.Contains(PosOfflineSaleRules.IssuePrefix, order.Note);
        Assert.Contains("đã bị xóa", order.Note);
    }

    [Fact]
    public async Task Online_sale_still_rejects_deleted_customer()
    {
        if (NoDb) return;
        var (store, p) = await SetupAsync();
        await using var db = Fx.NewDb();
        var dto = Offline(p, "OFF-000012", customerId: Guid.NewGuid()) with { OfflineNo = null, OfflineAt = null };
        Assert.Equal("Khách hàng không hợp lệ", Error(await Sales(db, store).CreateSale(dto)));
    }

    [Fact]
    public async Task Sold_out_today_and_deleted_price_list_do_not_reject_paid_offline_sale()
    {
        if (NoDb) return;
        var (store, p) = await SetupAsync();
        var pl = new PosPriceList { Id = Guid.NewGuid(), StoreId = store, Name = "Giá sỉ", IsActive = true };
        await using (var db = Fx.NewDb())
        {
            db.PosPriceLists.Add(pl);
            await db.SaveChangesAsync();
            await db.PosPriceLists.Where(x => x.Id == pl.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, DateTime.UtcNow));
            var today = PosDailySoldOutHelper.BusinessDate(0);
            await db.PosProducts.Where(x => x.Id == p)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.DailySoldOutOn, today));
        }

        PosSalesController.SaleOrderDto r;
        await using (var db = Fx.NewDb())
            r = Data(await Sales(db, store).CreateSale(Offline(p, "OFF-000013", priceListId: pl.Id)));
        var order = await OrderAsync(r.Id);
        Assert.Equal(PosSaleOrderStatus.Completed, order.Status);
        Assert.Null(order.PriceListId);
        Assert.Contains("bảng giá", order.Note);
    }

    [Fact]
    public async Task Accepted_with_issues_shows_in_audit()
    {
        if (NoDb) return;
        var (store, p) = await SetupAsync();
        await using (var db = Fx.NewDb())
            await db.PosProducts.Where(x => x.Id == p)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, DateTime.UtcNow));
        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).CreateSale(Offline(p, "OFF-000001")));

        await using var db2 = Fx.NewDb();
        var orders = await db2.PosSaleOrders.Where(o => o.StoreId == store && o.OfflineNo != null)
            .Select(o => new PosOfflineAuditBuilder.OrderRow(o.Id, o.OrderNo, o.OfflineNo, o.OfflineAt,
                o.OfflineDeviceKey, o.CreatedAt, o.UpdatedAt, o.CreatedBy, o.Total, o.Status, o.Note))
            .ToListAsync();
        Assert.Single(orders);
        Assert.Contains(PosOfflineSaleRules.IssuePrefix, orders[0].Note);
    }

    /// <summary>Thanh toán online hết giờ chờ (máy chủ đã ghi) → máy thu offline cùng mã yêu cầu: đơn cũ nhận số offline.</summary>
    [Fact]
    public async Task Timed_out_online_pay_then_offline_retry_stamps_offline_no()
    {
        if (NoDb) return;
        var (store, p) = await SetupAsync();
        var online = Offline(p, "OFF-000021") with
        {
            ClientRequestId = "cr-pay-1", OfflineNo = null, OfflineAt = null, OfflineDeviceKey = null,
        };
        PosSalesController.SaleOrderDto first;
        await using (var db = Fx.NewDb())
            first = Data(await Sales(db, store).CreateSale(online));
        Assert.Null((await OrderAsync(first.Id)).OfflineNo);

        PosSalesController.SaleOrderDto again;
        await using (var db = Fx.NewDb())
            again = Data(await Sales(db, store).CreateSale(Offline(p, "OFF-000021") with { ClientRequestId = "cr-pay-1" }));
        Assert.Equal(first.Id, again.Id);
        var order = await OrderAsync(first.Id);
        Assert.Equal("OFF-000021", order.OfflineNo);
        Assert.Equal(Dev, order.OfflineDeviceKey);
        await using (var db = Fx.NewDb())
            Assert.Equal(1, await db.PosSaleOrders.CountAsync(o => o.StoreId == store && o.Status == PosSaleOrderStatus.Completed));
    }

    /// <summary>
    /// Bàn mở trên máy chủ; máy A mất mạng, thu tiền 1 món theo giỏ của mình; trong lúc đó máy B gọi thêm 2 món (đã báo bếp).
    /// Đồng bộ: hóa đơn A đúng 1 món, 2 món máy B chuyển sang bill tách chưa trả (giữ «đã báo bếp»), không bị xóa.
    /// </summary>
    [Fact]
    public async Task Offline_table_sync_moves_other_device_lines_to_unpaid_split()
    {
        if (NoDb) return;
        var (store, p) = await SetupAsync();
        var com = (await Fx.AddProductAsync(store, "Cơm", PosProductType.Goods, 50, 4000, 10000)).Id;
        PosSalesController.SaleOrderDto draft;
        await using (var db = Fx.NewDb())
            draft = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(p, 1, null, 10000, null)], 0, 0, "Tiền mặt", null, null, null,
                Complete: false)));
        var baseLines = draft.Lines
            .Select(l => new PosSalesController.BaseLineDto(l.Id, l.ProductId, l.VariantId, null, null, l.Qty)).ToList();

        // Máy B gọi thêm 2 cơm, đã báo bếp.
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = store, SaleOrderId = draft.Id, ProductId = com, ProductName = "Cơm",
                Qty = 2, UnitPrice = 10000, LineTotal = 20000, KitchenSentQty = 2, KitchenSentAt = DateTime.UtcNow,
                KitchenPrepStatus = "queued", CreatedAt = DateTime.UtcNow,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).UpdateSale(draft.Id, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(p, 1, null, 10000, null)], 0, 10000, "Tiền mặt", null, null, null,
                Complete: true, BaseLines: baseLines,
                OfflineNo: "OFF-000031", OfflineAt: DateTime.UtcNow.AddMinutes(-20), OfflineDeviceKey: Dev)));

        var paid = await OrderAsync(draft.Id);
        Assert.Equal(PosSaleOrderStatus.Completed, paid.Status);
        Assert.Equal(10000, paid.Total);
        Assert.Contains("đã tách sang", paid.Note);
        await using (var db = Fx.NewDb())
        {
            var split = await db.PosSaleOrders.Include(o => o.Lines)
                .SingleAsync(o => o.StoreId == store && o.SplitFromOrderId == draft.Id);
            Assert.Equal(PosSaleOrderStatus.Draft, split.Status);
            var line = Assert.Single(split.Lines.Where(l => l.Deleted == null));
            Assert.Equal(com, line.ProductId);
            Assert.Equal(2, line.Qty);
            Assert.Equal(2, line.KitchenSentQty);
            Assert.Equal(20000, split.Total);
            Assert.Contains(split.OrderNo, paid.Note);
        }
    }
}
