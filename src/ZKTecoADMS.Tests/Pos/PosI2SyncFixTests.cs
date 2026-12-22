using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services.Shipping;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Thử 2 máy (T2 + V2s) cùng cửa hàng: thanh toán thủ công không đổi mốc báo bếp, ô hóa đơn từng giao qua hãng thanh
/// toán như đơn thường không giữ mã vận đơn cũ, đơn offline của ô hóa đơn dựng sẵn không có CreatedAt sớm hơn giờ bán,
/// «Gửi thu ngân» không gửi trùng, khóa bàn ghi tên nhân viên.
/// </summary>
[Collection("pos-pg")]
public class PosI2SyncFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    // ── Không cần CSDL ──────────────────────────────────────────────────────

    static PosSaleOrderLine Line(Guid product, decimal sent, DateTime? at, string? note = null) => new()
    {
        Id = Guid.NewGuid(), ProductId = product, ProductName = "Phở", Qty = 2, UnitPrice = 10000, LineTotal = 20000,
        KitchenSentQty = sent, KitchenSentAt = at, LineNote = note,
    };

    [Fact]
    public void Rebuilt_lines_keep_the_original_kitchen_send_time()
    {
        var p = Guid.NewGuid();
        var sentAt = new DateTime(2026, 12, 15, 3, 0, 0, DateTimeKind.Utc);
        var payAt = sentAt.AddMinutes(40);
        var built = new[] { Line(p, 2, payAt), Line(Guid.NewGuid(), 1, payAt) };
        PosSalesController.KeepKitchenSentAt([Line(p, 2, sentAt)], built);
        Assert.Equal(sentAt, built[0].KitchenSentAt);
        // Món chưa từng báo bếp trước đó (báo lúc thanh toán) giữ mốc mới.
        Assert.Equal(payAt, built[1].KitchenSentAt);
    }

    [Fact]
    public void Kitchen_send_time_moves_only_when_more_was_sent_at_payment()
    {
        var p = Guid.NewGuid();
        var sentAt = new DateTime(2026, 12, 15, 3, 0, 0, DateTimeKind.Utc);
        var payAt = sentAt.AddMinutes(40);
        var built = new[] { Line(p, 2, payAt) };
        PosSalesController.KeepKitchenSentAt([Line(p, 1, sentAt)], built);
        Assert.Equal(payAt, built[0].KitchenSentAt);
    }

    static PosSaleOrder Shipped(string? status) => new()
    {
        Id = Guid.NewGuid(), OrderNo = "TMP1",
        DeliveryCarrierCode = "Ahamove", DeliveryTrackingCode = "AHA123", DeliveryCarrierOrderId = "AHA123",
        DeliveryStatusCode = status, DeliveryCarrierFee = 25000, DeliveryFeePayer = "shop",
        DeliveryShippedAt = DateTime.UtcNow,
    };

    [Fact]
    public void Cancelled_carrier_booking_is_cleared_when_paid_as_a_normal_sale()
    {
        var o = Shipped(ShipmentStatus.Cancelled);
        Assert.True(PosSalesController.ClearStaleCarrierFields(o));
        Assert.Null(o.DeliveryCarrierCode);
        Assert.Null(o.DeliveryTrackingCode);
        Assert.Null(o.DeliveryCarrierOrderId);
        Assert.Null(o.DeliveryStatusCode);
        Assert.Null(o.DeliveryCarrierFee);
        Assert.Null(o.DeliveryShippedAt);
    }

    [Theory]
    [InlineData(null)] // vừa tạo vận đơn (máy chủ để trống mã trạng thái)
    [InlineData(ShipmentStatus.Picking)]
    [InlineData(ShipmentStatus.Delivering)]
    public void Live_carrier_booking_is_kept(string? status)
    {
        var o = Shipped(status);
        Assert.False(PosSalesController.ClearStaleCarrierFields(o));
        Assert.Equal("Ahamove", o.DeliveryCarrierCode);
        Assert.Equal("AHA123", o.DeliveryTrackingCode);
    }

    [Fact]
    public void Carrier_chosen_without_booking_is_cleared()
    {
        var o = new PosSaleOrder { Id = Guid.NewGuid(), DeliveryCarrierCode = "Ahamove" };
        Assert.True(PosSalesController.ClearStaleCarrierFields(o));
        Assert.Null(o.DeliveryCarrierCode);
    }

    [Fact]
    public void Payment_request_is_sent_once_per_order_and_total_within_the_window()
    {
        var order = Guid.NewGuid();
        var t0 = new DateTime(2026, 12, 15, 5, 0, 0, DateTimeKind.Utc);
        Assert.True(PosSalesController.PaymentRequestGate.TryEnter(order, 120000, t0));
        Assert.False(PosSalesController.PaymentRequestGate.TryEnter(order, 120000, t0.AddSeconds(3)));
        // Gọi thêm món (tổng đổi) là yêu cầu mới.
        Assert.True(PosSalesController.PaymentRequestGate.TryEnter(order, 150000, t0.AddSeconds(5)));
        Assert.True(PosSalesController.PaymentRequestGate.TryEnter(order, 120000,
            t0.Add(PosSalesController.PaymentRequestGate.Window).AddSeconds(1)));
    }

    [Fact]
    public void Lock_label_is_the_staff_name_not_the_login_email()
    {
        var id = Guid.Parse("db017c00-0000-0000-0000-000000000000");
        Assert.Equal("Vụ QA Phục", AuthenticatedControllerBase.LockDisplayNameOf(" Vụ QA  Phục ", "qa.cashier.db017c@sbox-qa.test", id));
        Assert.Equal("qa.cashier.db017c@sbox-qa.test", AuthenticatedControllerBase.LockDisplayNameOf(" ", "qa.cashier.db017c@sbox-qa.test", id));
        Assert.Equal("db017c00", AuthenticatedControllerBase.LockDisplayNameOf(null, null, id));
    }

    // ── PostgreSQL ──────────────────────────────────────────────────────────

    async Task<PosSalesController.SaleOrderDto> DraftAsync(Guid store, Guid product, decimal qty)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(product, qty, null, 10000, null)], 0, 0, "Tiền mặt", null, null, null,
            Complete: false)));
    }

    [Fact]
    public async Task Manual_payment_does_not_rewrite_kitchen_sent_at()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pho = (await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 4000, 10000)).Id;
        var draft = await DraftAsync(store, pho, 2);
        var sentAt = DateTime.SpecifyKind(DateTime.UtcNow.AddMinutes(-35), DateTimeKind.Utc);
        await using (var db = Fx.NewDb())
            await db.PosSaleOrderLines.Where(l => l.SaleOrderId == draft.Id).ExecuteUpdateAsync(x => x
                .SetProperty(l => l.KitchenSentQty, 2m)
                .SetProperty(l => l.KitchenSentAt, sentAt));

        await using (var db = Fx.NewDb())
            Assert.Equal("Completed", Data(await Sales(db, store).UpdateSale(draft.Id, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(pho, 2, null, 10000, null, KitchenSentQty: 2)], 0, 20000, "Tiền mặt",
                null, null, null, Complete: true))).Status);

        await using var check = Fx.NewDb();
        var line = await check.PosSaleOrderLines.SingleAsync(l => l.SaleOrderId == draft.Id && l.Deleted == null);
        Assert.Equal(2, line.KitchenSentQty);
        Assert.NotNull(line.KitchenSentAt);
        Assert.True(Math.Abs((line.KitchenSentAt!.Value - sentAt).TotalSeconds) < 1,
            $"mốc báo bếp bị đổi: {line.KitchenSentAt:O} ≠ {sentAt:O}");
    }

    [Fact]
    public async Task Paying_a_former_delivery_slot_as_normal_sale_drops_the_old_carrier_code()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pho = (await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 4000, 10000)).Id;
        var draft = await DraftAsync(store, pho, 1);
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == draft.Id).ExecuteUpdateAsync(x => x
                .SetProperty(o => o.IsDelivery, true)
                .SetProperty(o => o.DeliveryCarrierCode, "Ahamove")
                .SetProperty(o => o.DeliveryTrackingCode, "AHA-OLD")
                .SetProperty(o => o.DeliveryCarrierOrderId, "AHA-OLD")
                .SetProperty(o => o.DeliveryStatusCode, ShipmentStatus.Cancelled));

        await using (var db = Fx.NewDb())
            Assert.Equal("Completed", Data(await Sales(db, store).UpdateSale(draft.Id, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(pho, 1, null, 10000, null)], 0, 10000, "Tiền mặt",
                null, null, null, Complete: true, IsDelivery: false))).Status);

        var o = await OrderAsync(draft.Id);
        Assert.False(o.IsDelivery);
        Assert.Null(o.DeliveryCarrierCode);
        Assert.Null(o.DeliveryTrackingCode);
        Assert.Null(o.DeliveryCarrierOrderId);
    }

    [Fact]
    public async Task Offline_sale_on_a_prebuilt_invoice_slot_is_not_created_before_it_was_sold()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await Fx.IssueOfflineBlockAsync(store, "a:dev-t2");
        var pho = (await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 4000, 10000)).Id;
        // Ô hóa đơn trống dựng sẵn từ hôm qua (sau đơn trước).
        var slot = Guid.NewGuid();
        var builtAt = DateTime.UtcNow.AddHours(-30);
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = slot, StoreId = store, OrderNo = "TMP1", InvoiceSlot = 1, Status = PosSaleOrderStatus.Draft,
                IsActive = true, CustomerName = "Bán cho người tiêu dùng", PaymentMethod = "Tiền mặt", LockVersion = 1,
                CreatedAt = builtAt, SaleDate = builtAt,
            });
            await db.SaveChangesAsync();
        }

        var soldAt = DateTime.UtcNow.AddMinutes(-20);
        await using (var db = Fx.NewDb())
            Assert.Equal("Completed", Data(await Sales(db, store).UpdateSale(slot, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(pho, 1, null, 10000, null)], 0, 10000, "Tiền mặt",
                null, null, null, Complete: true,
                OfflineNo: "OFF-000671", OfflineAt: soldAt, OfflineDeviceKey: "a:dev-t2"))).Status);

        var o = await OrderAsync(slot);
        Assert.NotNull(o.SaleDate);
        Assert.True(o.CreatedAt <= o.SaleDate!.Value.AddSeconds(1), $"CreatedAt {o.CreatedAt:O} > SaleDate {o.SaleDate:O}");
        Assert.True((o.SaleDate.Value - o.CreatedAt).TotalHours < 1,
            $"CreatedAt {o.CreatedAt:O} sớm hơn giờ bán {o.SaleDate:O} quá xa (giờ dựng ô hóa đơn)");
    }

    [Fact]
    public async Task Draft_that_already_had_lines_keeps_its_created_time()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pho = (await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 4000, 10000)).Id;
        var draft = await DraftAsync(store, pho, 1);
        var openedAt = DateTime.UtcNow.AddHours(-2);
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == draft.Id).ExecuteUpdateAsync(x => x
                .SetProperty(o => o.CreatedAt, openedAt));
        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).UpdateSale(draft.Id, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(pho, 3, null, 10000, null)], 0, 0, "Tiền mặt", null, null, null)));
        // Giỏ đã có món từ trước → không phải giỏ mới: giữ giờ tạo.
        Assert.True(Math.Abs(((await OrderAsync(draft.Id)).CreatedAt - openedAt).TotalSeconds) < 1);
    }
}
