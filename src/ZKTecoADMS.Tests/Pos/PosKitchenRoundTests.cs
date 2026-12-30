using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Phiên order (Phiên 1, Phiên 2 gọi thêm…): máy chủ gán số phiên lúc báo bếp, giữ qua lưu nháp của máy cầm giỏ cũ,
/// giữ khi tách bill, nối tiếp khi gộp bàn, không gộp món gọi thêm vào dòng phiên cũ.
/// </summary>
[Collection("pos-pg")]
public class PosKitchenRoundTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Me = "dev-round";

    static PosSellIndustryController Floor(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosSellIndustryController(db, null!, null!, null!), store);

    record Shop(Guid Store, Guid Lau, Guid Com, Guid Area);
    record Tbl(Guid Resource, Guid Session, Guid Order, Guid Line);

    async Task<Shop> ShopAsync()
    {
        var store = await Fx.NewStoreAsync();
        var lau = (await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 100, 20000, 50000)).Id;
        var com = (await Fx.AddProductAsync(store, "Cơm", PosProductType.Goods, 100, 4000, 10000)).Id;
        var area = Guid.NewGuid();
        await using var db = Fx.NewDb();
        var s = await db.PosStoreSellSettings.AsTracking().FirstOrDefaultAsync(x => x.StoreId == store);
        if (s == null)
        {
            s = new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, IsActive = true };
            db.PosStoreSellSettings.Add(s);
        }
        s.SellProfile = PosSellProfile.Restaurant;
        db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1" });
        await db.SaveChangesAsync();
        return new Shop(store, lau, com, area);
    }

    /// <summary>Bàn có khách, đơn tạm 1 dòng Lẩu.</summary>
    async Task<Tbl> OpenAsync(Shop shop, string name, decimal qty, decimal sent, int round)
    {
        var table = Guid.NewGuid();
        var session = Guid.NewGuid();
        var order = Guid.NewGuid();
        var line = Guid.NewGuid();
        var now = DateTime.UtcNow;
        await using var db = Fx.NewDb();
        db.PosServiceResources.Add(new PosServiceResource
        {
            Id = table, StoreId = shop.Store, AreaId = shop.Area, Code = name, Name = name, IsActive = true,
        });
        db.PosResourceSessions.Add(new PosResourceSession
        {
            Id = session, StoreId = shop.Store, ResourceId = table, StartedAt = now.AddMinutes(-30),
            Status = PosResourceSessionStatus.Open, GuestCount = 2, IsActive = true,
        });
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = order, StoreId = shop.Store, OrderNo = "HD" + order.ToString("N")[..8], Status = PosSaleOrderStatus.Draft,
            SubTotal = qty * 50000, Total = qty * 50000, ServiceResourceId = table, ResourceSessionId = session,
            LockVersion = 1, IsActive = true,
            Lines = [new PosSaleOrderLine
            {
                Id = line, StoreId = shop.Store, ProductId = shop.Lau, ProductName = "Lẩu", Qty = qty,
                UnitPrice = 50000, LineTotal = qty * 50000, KitchenSentQty = sent, KitchenRound = round,
                KitchenSentAt = sent > 0 ? now.AddMinutes(-20) : null, KitchenPrepStatus = sent > 0 ? "queued" : "none",
            }],
        });
        await db.SaveChangesAsync();
        await db.PosResourceSessions.Where(s => s.Id == session)
            .ExecuteUpdateAsync(x => x.SetProperty(s => s.SaleOrderId, order));
        return new Tbl(table, session, order, line);
    }

    async Task<Guid> AddLineAsync(Shop shop, Guid order, Guid product, decimal qty, decimal sent = 0, int round = 0)
    {
        var id = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosSaleOrderLines.Add(new PosSaleOrderLine
        {
            Id = id, StoreId = shop.Store, SaleOrderId = order, ProductId = product,
            ProductName = product == shop.Lau ? "Lẩu" : "Cơm", Qty = qty, UnitPrice = 10000, LineTotal = qty * 10000,
            KitchenSentQty = sent, KitchenRound = round, KitchenSentAt = sent > 0 ? DateTime.UtcNow.AddMinutes(-5) : null,
            KitchenPrepStatus = sent > 0 ? "queued" : "none", CreatedAt = DateTime.UtcNow,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<JsonElement> SendAsync(Shop shop, Tbl t)
    {
        await using var db = Fx.NewDb();
        var r = await Floor(db, shop.Store).KitchenSend(t.Session,
            new PosSellIndustryController.KitchenSendDto(DeviceId: Me, RequestId: Guid.NewGuid().ToString("N")));
        return JsonSerializer.SerializeToElement(((AppResponse<object>)((OkObjectResult)r.Result!).Value!).Data);
    }

    async Task<PosSaleOrderLine> LineAsync(Guid id)
    {
        await using var db = Fx.NewDb();
        return await db.PosSaleOrderLines.SingleAsync(l => l.Id == id);
    }

    [Fact]
    public async Task Server_numbers_each_kitchen_send_as_the_next_round()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var t = await OpenAsync(shop, "B1", qty: 2, sent: 0, round: 0);

        var first = await SendAsync(shop, t);
        Assert.Equal(1, first.GetProperty("kitchenRound").GetInt32());
        Assert.Equal(1, (await LineAsync(t.Line)).KitchenRound);

        // Gọi thêm (vd khách gọi qua QR / sơ đồ bàn — không qua màn bán) rồi báo: phiên 2, phiên 1 giữ nguyên.
        var com = await AddLineAsync(shop, t.Order, shop.Com, 1);
        var second = await SendAsync(shop, t);
        Assert.Equal(2, second.GetProperty("kitchenRound").GetInt32());
        Assert.Equal(2, (await LineAsync(com)).KitchenRound);
        Assert.Equal(1, (await LineAsync(t.Line)).KitchenRound);
    }

    /// <summary>Báo bếp từ sơ đồ bàn: máy bán không giữ giỏ, ghi chú đơn và số khách in trên phiếu lấy ở kết quả này.</summary>
    [Fact]
    public async Task Floor_send_returns_the_order_note_and_guest_count_for_the_slip()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var t = await OpenAsync(shop, "B1", qty: 2, sent: 0, round: 0);
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == t.Order)
                .ExecuteUpdateAsync(x => x.SetProperty(o => o.Note, "Ít cay · Cọc đã thu: 200.000đ"));
        var sent = await SendAsync(shop, t);
        Assert.Equal("Ít cay", sent.GetProperty("orderNote").GetString());
        Assert.Equal(2, sent.GetProperty("guestCount").GetInt32());
    }

    [Fact]
    public async Task Stale_cart_save_keeps_the_rounds_stored_on_the_server()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var t = await OpenAsync(shop, "B1", qty: 2, sent: 2, round: 1);
        await AddLineAsync(shop, t.Order, shop.Com, 1, sent: 1, round: 2);

        // Máy cầm giỏ cũ (chưa có số phiên) lưu lại đúng số lượng: trước đây mọi dòng về phiên 0.
        await using (var db = Fx.NewDb())
            Data(await Sales(db, shop.Store).UpdateSale(t.Order, new PosSalesController.UpdateSaleDto(
                [
                    new PosSalesController.SaleLineDto(shop.Lau, 2, null, 50000, null, KitchenSentQty: 2),
                    new PosSalesController.SaleLineDto(shop.Com, 1, null, 10000, null, KitchenSentQty: 1),
                ],
                0, 0, "Tiền mặt", null, null, null, ServiceResourceId: t.Resource, ResourceSessionId: t.Session)));

        await using var check = Fx.NewDb();
        var lines = await check.PosSaleOrderLines.Where(l => l.SaleOrderId == t.Order && l.Deleted == null).ToListAsync();
        Assert.Equal(1, lines.Single(l => l.ProductId == shop.Lau).KitchenRound);
        Assert.Equal(2, lines.Single(l => l.ProductId == shop.Com).KitchenRound);
    }

    [Fact]
    public async Task Partial_split_bill_keeps_the_round_of_the_moved_part()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var t = await OpenAsync(shop, "B1", qty: 4, sent: 4, round: 3);
        Guid newOrder;
        await using (var db = Fx.NewDb())
        {
            var r = await Floor(db, shop.Store).SplitBill(t.Session, new PosSellIndustryController.SplitBillDto
            {
                Items = [new PosSellIndustryController.SplitBillItemDto { LineId = t.Line, Qty = 2 }],
                DeviceId = Me,
            });
            newOrder = JsonSerializer.SerializeToElement(((AppResponse<object>)((OkObjectResult)r.Result!).Value!).Data)
                .GetProperty("newSaleOrderId").GetGuid();
        }
        await using var check = Fx.NewDb();
        var moved = await check.PosSaleOrderLines.SingleAsync(l => l.SaleOrderId == newOrder);
        Assert.Equal(3, moved.KitchenRound);
        Assert.Equal(3, (await check.PosSaleOrderLines.SingleAsync(l => l.Id == t.Line)).KitchenRound);
    }

    [Fact]
    public async Task Merging_tables_puts_the_source_rounds_after_the_target_rounds()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var target = await OpenAsync(shop, "B1", qty: 1, sent: 1, round: 1);
        await AddLineAsync(shop, target.Order, shop.Com, 1, sent: 1, round: 2);
        var source = await OpenAsync(shop, "B2", qty: 1, sent: 1, round: 1);
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Floor(db, shop.Store).MergeSession(target.Session,
                new PosSellIndustryController.MergeSessionDto(source.Session, Me))));
        var moved = await LineAsync(source.Line);
        Assert.Equal(target.Order, moved.SaleOrderId);
        // Phiên 1 của bàn B2 thành phiên 3 của bàn gộp — không trùng nhóm «Phiên 1» với bàn B1.
        Assert.Equal(3, moved.KitchenRound);
        Assert.Equal(1, (await LineAsync(target.Line)).KitchenRound);
    }

    [Fact]
    public void Merge_of_another_device_extra_goes_to_a_new_line_not_into_a_sent_round()
    {
        var store = Guid.NewGuid();
        var lau = Guid.NewGuid();
        var order = Guid.NewGuid();
        // Máy này: 2 Lẩu đã báo (phiên 1). Máy khác gọi thêm 1 Lẩu, đã báo (phiên 2).
        var client = new List<PosSalesController.SaleLineDto>
        {
            new(lau, 2, null, 50000, null, KitchenSentQty: 2, KitchenRound: 1),
        };
        var baseLines = new List<PosSalesController.BaseLineDto> { new(null, lau, null, null, null, 2, 2) };
        var server = new List<PosSaleOrderLine>
        {
            new() { Id = Guid.NewGuid(), StoreId = store, SaleOrderId = order, ProductId = lau, Qty = 2, KitchenSentQty = 2, KitchenRound = 1 },
            new() { Id = Guid.NewGuid(), StoreId = store, SaleOrderId = order, ProductId = lau, Qty = 1, KitchenSentQty = 1, KitchenRound = 2 },
        };
        var merged = PosSalesController.MergeDraftLines(client, baseLines, server).Lines;
        Assert.Equal(2, merged.Count);
        Assert.Equal((2m, 1), (merged[0].Qty, merged[0].KitchenRound ?? 0));
        Assert.Equal((1m, 2), (merged[1].Qty, merged[1].KitchenRound ?? 0));
        Assert.Equal(1m, merged[1].KitchenSentQty);
    }
}
