using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Đơn online / QR do máy chủ báo bếp: hủy đơn để lại thẻ «Hủy» trên màn bếp; phiếu bếp máy chủ tự gửi có bản sao
/// cho máy «nhận mọi món» (phiếu tổng) như phía app.
/// </summary>
[Collection("pos-pg")]
public class PosQrOnlineKitchenTests(PosPgFixture fx)
{
    static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    bool NoDb => fx.ConnectionString == null;

    static PosPrintDispatchService Dispatch(ZKTecoDbContext db) =>
        new(db, new PosPrintDispatchTests.NullHub(), Microsoft.Extensions.Logging.Abstractions.NullLogger<PosPrintDispatchService>.Instance);

    static PosQrTableOrderController Qr(ZKTecoDbContext db, Guid store, IPosPrintDispatchService? dispatch = null) =>
        PosPgFixture.As(new PosQrTableOrderController(db, dispatch!, null!,
            new MemoryCache(new MemoryCacheOptions()),
            null!, null!, null!, null!, new PosQrMenuService(db), null!, null!), store);

    static JsonElement Data(object? result)
    {
        var obj = result is ObjectResult o ? o.Value : result;
        return JsonDocument.Parse(JsonSerializer.Serialize(obj, Json)).RootElement.GetProperty("data");
    }

    async Task<(Guid Order, Guid Open, Guid Done, Guid NotSent)> OnlineOrderAsync(Guid store,
        params PosProduct[] products)
    {
        var order = Guid.NewGuid();
        var ids = products.Select(_ => Guid.NewGuid()).ToArray();
        await using var db = fx.NewDb();
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = order, StoreId = store, OrderNo = "ON" + order.ToString("N")[..6], Status = PosSaleOrderStatus.Draft,
            SalesChannel = QrOnlineOrderStatuses.Channel, DeliveryStatus = QrOnlineOrderStatuses.Preparing,
            CustomerName = "Chị Hoa", IsActive = true,
        });
        // Dòng 0: đã báo bếp 2, chưa làm. Dòng 1: đã báo 1, bếp làm xong. Dòng 2: chưa báo bếp.
        var shapes = new[] { (Sent: 2m, Done: 0m), (Sent: 1m, Done: 1m), (Sent: 0m, Done: 0m) };
        for (var i = 0; i < products.Length; i++)
        {
            var (sent, done) = shapes[i];
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = ids[i], StoreId = store, SaleOrderId = order, ProductId = products[i].Id,
                ProductName = products[i].Name, Qty = 2, UnitPrice = 10000, LineTotal = 20000,
                KitchenSentQty = sent, KitchenDoneQty = done,
                KitchenSentAt = sent > 0 ? DateTime.UtcNow.AddMinutes(-4) : null,
                KitchenPrepStatus = sent <= 0 ? "none" : done >= sent ? "done" : "queued",
            });
        }
        await db.SaveChangesAsync();
        return (order, ids[0], ids[1], ids[2]);
    }

    [Fact]
    public async Task Cancelling_online_order_leaves_void_card_for_unfinished_kitchen_dishes()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var pho = await fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 0, 10000);
        var tea = await fx.AddProductAsync(store, "Trà đá", PosProductType.Goods, 100, 0, 10000);
        var cake = await fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 100, 0, 10000);
        var o = await OnlineOrderAsync(store, pho, tea, cake);

        await using (var db = fx.NewDb())
        {
            var res = await Qr(db, store).SetOnlineOrderStatus(o.Order,
                new PosQrTableOrderController.QrOnlineStatusDto { Status = QrOnlineOrderStatuses.Cancelled });
            Assert.IsType<OkObjectResult>(res.Result);
        }

        await using (var db = fx.NewDb())
        {
            var slips = await db.PosKitchenVoidSlips.AsNoTracking()
                .Where(v => v.StoreId == store && v.SaleOrderId == o.Order).ToListAsync();
            var slip = Assert.Single(slips);
            Assert.Equal(pho.Id, slip.ProductId);
            Assert.Equal(2, slip.Qty);
            Assert.False(slip.Printed);

            // Màn bếp hiện thẻ «Hủy» của món đó.
            var kds = PosPgFixture.As(new PosKdsController(db, null!, null!), store);
            var voided = Data((await kds.Tickets()).Result).GetProperty("tickets").EnumerateArray()
                .SelectMany(t => t.GetProperty("items").EnumerateArray())
                .Where(i => i.GetProperty("status").GetString() == "voided")
                .Select(i => i.GetProperty("productName").GetString())
                .ToList();
            Assert.Equal(["Phở"], voided);
        }
    }
}
