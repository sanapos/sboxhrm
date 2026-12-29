using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Đọc mức phụ thu của cửa hàng và cách đơn nhớ phí theo % (không cần CSDL).</summary>
public class PosOrderSurchargeRuleTests
{
    static string Fees(string body) => "{\"sellTax\":{\"mode\":\"included\"},\"fees\":{" + body + "}}";

    [Theory]
    [InlineData("""{"enableSurcharge":true,"surchargeIsPercent":true,"surchargeDefault":5}""", true, 5)]
    [InlineData("""{"EnableSurcharge":1,"SurchargeIsPercent":"true","SurchargeDefault":"7.5"}""", true, 7.5)]
    [InlineData("""{"enableSurcharge":true,"surchargeIsPercent":false,"surchargeDefault":10000}""", false, 10000)]
    public void Reads_the_store_level(string fees, bool isPercent, decimal value)
    {
        var d = PosOrderSurchargeHelper.ReadDefault($$"""{"fees":{{fees}}}""");
        Assert.Equal(new PosOrderSurchargeHelper.StoreDefault(isPercent, value), d);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("{hỏng")]
    [InlineData("[]")]
    [InlineData("""{"fees":null}""")]
    [InlineData("""{"fees":{"enableSurcharge":false,"surchargeIsPercent":true,"surchargeDefault":5}}""")]
    [InlineData("""{"fees":{"enableSurcharge":true,"surchargeIsPercent":true,"surchargeDefault":0}}""")]
    public void No_level_when_off_empty_or_unreadable(string? extra) =>
        Assert.Null(PosOrderSurchargeHelper.ReadDefault(extra));

    [Fact]
    public void Fixed_fee_waits_for_the_first_dish()
    {
        var fees = Fees("\"enableSurcharge\":true,\"surchargeDefault\":10000");
        var empty = new PosSaleOrder();
        PosOrderSurchargeHelper.Seed(empty, fees);
        Assert.Equal((null, 0m), (empty.SurchargePercent, empty.SurchargeAmount));

        var served = new PosSaleOrder { Total = 50000 };
        PosOrderSurchargeHelper.Seed(served, fees);
        Assert.Equal((0m, 10000m), (served.SurchargePercent!.Value, served.SurchargeAmount));
    }

    [Fact]
    public void Percent_is_taken_before_voucher_and_points()
    {
        var o = new PosSaleOrder { SurchargePercent = 5, Total = 70000, VoucherDiscount = 20000, PointsDiscount = 10000 };
        PosOrderSurchargeHelper.Rescale(o);
        Assert.Equal(5000, o.SurchargeAmount);
    }

    [Fact]
    public void Old_app_keeps_the_rate_until_it_changes_the_amount()
    {
        var o = new PosSaleOrder { SurchargePercent = 5, SurchargeAmount = 5000 };
        PosOrderSurchargeHelper.ApplyFromClient(o, 5000, null);
        Assert.Equal((5m, 5000m), (o.SurchargePercent!.Value, o.SurchargeAmount));
        PosOrderSurchargeHelper.ApplyFromClient(o, 8000, null);
        Assert.Null(o.SurchargePercent);
        Assert.Equal(8000, o.SurchargeAmount);
    }

    [Fact]
    public void Removed_fee_is_remembered_but_an_emptied_cart_starts_over()
    {
        var removed = new PosSaleOrder { SurchargePercent = 5, SurchargeAmount = 5000 };
        PosOrderSurchargeHelper.ApplyFromClient(removed, 0, 0);
        PosOrderSurchargeHelper.Seed(removed, Fees("\"enableSurcharge\":true,\"surchargeIsPercent\":true,\"surchargeDefault\":5"));
        PosOrderSurchargeHelper.ClearForEmptyCart(removed);
        Assert.Equal((0m, 0m), (removed.SurchargePercent!.Value, removed.SurchargeAmount));

        var fixedFee = new PosSaleOrder { SurchargePercent = 0, SurchargeAmount = 10000 };
        PosOrderSurchargeHelper.ClearForEmptyCart(fixedFee);
        Assert.Equal((null, 0m), (fixedFee.SurchargePercent, fixedFee.SurchargeAmount));

        var rate = new PosSaleOrder { SurchargePercent = 5, SurchargeAmount = 5000 };
        PosOrderSurchargeHelper.ClearForEmptyCart(rate);
        Assert.Equal((5m, 0m), (rate.SurchargePercent!.Value, rate.SurchargeAmount));
    }
}

/// <summary>
/// Phụ thu / phí dịch vụ đi theo đơn: chủ quán bật 5% thì bàn nào mở ra cũng có, mở ở máy khác vẫn là 5%, gọi thêm món thì
/// tính thêm. Trước đây đơn chỉ nhớ số tiền — bàn vừa mở về 0, phí 5% vào lại thành số cứng.
/// </summary>
[Collection("pos-pg")]
public class PosOrderSurchargeTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Dev = "may-thu-ngan";
    const string FivePercent = """{"fees":{"enableSurcharge":true,"surchargeLabel":"Phí dịch vụ","surchargeIsPercent":true,"surchargeDefault":5}}""";
    const string TenThousand = """{"fees":{"enableSurcharge":true,"surchargeIsPercent":false,"surchargeDefault":10000}}""";

    static PosSellIndustryController Floor(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosSellIndustryController(db, null!, null!, null!), store);

    record Shop(Guid Store, Guid Product, Guid Area);

    async Task<Shop> ShopAsync(string? extra)
    {
        var store = await Fx.NewStoreAsync();
        var product = (await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 100, 20000, 100000)).Id;
        var area = Guid.NewGuid();
        await using var db = Fx.NewDb();
        var s = await db.PosStoreSellSettings.AsTracking().FirstOrDefaultAsync(x => x.StoreId == store);
        if (s == null) db.PosStoreSellSettings.Add(s = new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, IsActive = true });
        s.SellProfile = PosSellProfile.Restaurant;
        s.EnableResources = true;
        s.ExtraJson = extra;
        db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1" });
        await db.SaveChangesAsync();
        return new Shop(store, product, area);
    }

    async Task<Guid> TableAsync(Shop shop, string name, string? token = null)
    {
        var id = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosServiceResources.Add(new PosServiceResource
        {
            Id = id, StoreId = shop.Store, AreaId = shop.Area, Code = name, Name = name, IsActive = true, QrOrderToken = token,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<(Guid Order, Guid Session)> OpenAsync(Shop shop, string name)
    {
        var table = await TableAsync(shop, name);
        await using var db = Fx.NewDb();
        Data(await Floor(db, shop.Store).OpenSession(new PosSellIndustryController.OpenSessionDto(table, DeviceId: Dev, DeviceName: Dev)));
        var s = await db.PosResourceSessions.FirstAsync(x => x.ResourceId == table && x.Status == PosResourceSessionStatus.Open);
        return (s.SaleOrderId!.Value, s.Id);
    }

    async Task<PosSalesController.SaleOrderDto> SaveAsync(Shop shop, Guid order, decimal qty, decimal amount, decimal? percent,
        bool complete = false)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, shop.Store).UpdateSale(order, new PosSalesController.UpdateSaleDto(
            qty <= 0 ? [] : [new PosSalesController.SaleLineDto(shop.Product, qty, null, 100000, null)],
            0, complete ? qty * 100000 + amount : 0, "Tiền mặt", null, null, null, Complete: complete,
            DeviceId: Dev, DeviceName: Dev, SurchargeAmount: amount, SurchargePercent: percent)));
    }

    [Fact]
    public async Task Newly_opened_table_carries_the_store_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync(FivePercent);
        var (order, _) = await OpenAsync(shop, "B1");
        var o = await OrderAsync(order);
        Assert.Equal((5m, 0m), (o.SurchargePercent!.Value, o.SurchargeAmount));

        await using var db = Fx.NewDb();
        Assert.Equal(5m, Data(await Sales(db, shop.Store).GetSale(order)).SurchargePercent);
    }

    [Fact]
    public async Task Opening_a_table_does_not_invent_a_fee()
    {
        if (NoDb) return;
        foreach (var extra in new[] { null, TenThousand })
        {
            var shop = await ShopAsync(extra);
            var o = await OrderAsync((await OpenAsync(shop, "B1")).Order);
            Assert.Equal((null, 0m), (o.SurchargePercent, o.SurchargeAmount));
        }
    }

    [Fact]
    public async Task Rate_survives_saving_reopening_and_paying()
    {
        if (NoDb) return;
        var shop = await ShopAsync(FivePercent);
        var (order, _) = await OpenAsync(shop, "B1");
        var saved = await SaveAsync(shop, order, 1, 5000, 5);
        Assert.Equal((5m, 5000m), (saved.SurchargePercent!.Value, saved.SurchargeAmount));

        // App cũ (không gửi %) lưu lại đúng số tiền đang có: vẫn là phí 5%.
        saved = await SaveAsync(shop, order, 1, 5000, null);
        Assert.Equal(5m, saved.SurchargePercent);

        // Máy tính phí trên giỏ thiếu món của mình (vừa gộp món máy khác) → đơn tạm tính lại theo đủ món.
        saved = await SaveAsync(shop, order, 3, 5000, 5);
        Assert.Equal(15000m, saved.SurchargeAmount);

        // Lúc thu tiền giữ đúng số khách đã trả.
        saved = await SaveAsync(shop, order, 3, 14000, 5, complete: true);
        Assert.Equal((14000m, 0m), (saved.SurchargeAmount, saved.BalanceDue));
    }

    [Fact]
    public async Task Cashier_removing_the_fee_is_not_undone()
    {
        if (NoDb) return;
        var shop = await ShopAsync(FivePercent);
        var (order, _) = await OpenAsync(shop, "B1");
        await SaveAsync(shop, order, 1, 5000, 5);
        Assert.Equal((0m, 0m), Fee(await SaveAsync(shop, order, 1, 0, 0)));
        Assert.Equal((0m, 0m), Fee(await SaveAsync(shop, order, 0, 0, null)));
        Assert.Equal((0m, 0m), Fee(await SaveAsync(shop, order, 2, 0, null)));

        static (decimal?, decimal) Fee(PosSalesController.SaleOrderDto o) => (o.SurchargePercent, o.SurchargeAmount);
    }

    [Fact]
    public async Task Split_and_merge_keep_charging_the_same_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync(FivePercent);
        var a = await OpenAsync(shop, "B1");
        await SaveAsync(shop, a.Order, 4, 20000, 5);
        await using (var db = Fx.NewDb())
        {
            var line = (await db.PosSaleOrderLines.FirstAsync(l => l.SaleOrderId == a.Order && l.Deleted == null)).Id;
            Assert.Null(Error(await Floor(db, shop.Store).SplitBill(a.Session, new PosSellIndustryController.SplitBillDto
            {
                Items = [new() { LineId = line, Qty = 1 }], DeviceId = Dev, DeviceName = Dev,
            })));
        }
        await using (var db = Fx.NewDb())
        {
            var part = await db.PosSaleOrders.FirstAsync(o => o.SplitFromOrderId == a.Order);
            Assert.Equal((5m, 5000m), (part.SurchargePercent!.Value, part.SurchargeAmount));
        }
        Assert.Equal(15000, (await OrderAsync(a.Order)).SurchargeAmount);

        // Bàn 2 mở trước khi quán bật phí (chưa ai đặt) nhận món của bàn 1 → nhận luôn mức phí.
        var b = await OpenAsync(shop, "B2");
        await SaveAsync(shop, b.Order, 1, 0, null);
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == b.Order).ExecuteUpdateAsync(s => s.SetProperty(o => o.SurchargePercent, (decimal?)null));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Floor(db, shop.Store).MergeSession(b.Session,
                new PosSellIndustryController.MergeSessionDto(a.Session, Dev, Dev))));
        var merged = await OrderAsync(b.Order);
        Assert.Equal((5m, merged.Total * 0.05m), (merged.SurchargePercent!.Value, merged.SurchargeAmount));
    }

    [Fact]
    public async Task Fixed_fee_is_not_multiplied_when_tables_merge()
    {
        if (NoDb) return;
        var shop = await ShopAsync(TenThousand);
        var a = await OpenAsync(shop, "B1");
        var b = await OpenAsync(shop, "B2");
        await SaveAsync(shop, a.Order, 1, 10000, 0);
        await SaveAsync(shop, b.Order, 1, 10000, 0);
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Floor(db, shop.Store).MergeSession(b.Session,
                new PosSellIndustryController.MergeSessionDto(a.Session, Dev, Dev))));
        var merged = await OrderAsync(b.Order);
        Assert.Equal((200000m, 10000m), (merged.Total, merged.SurchargeAmount));
    }

    [Theory]
    [InlineData(FivePercent, 5000, 15000)]
    [InlineData(TenThousand, 10000, 10000)]
    public async Task Guest_ordering_by_qr_is_charged_the_store_fee(string extra, int first, int afterMore)
    {
        if (NoDb) return;
        var shop = await ShopAsync(extra);
        await using (var db = Fx.NewDb())
            await db.PosStoreSellSettings.Where(x => x.StoreId == shop.Store)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.EnableQrTableOrder, true).SetProperty(x => x.EnableQrOrderAutoPrint, false));
        var token = Guid.NewGuid().ToString("N");
        var table = await TableAsync(shop, "B1", token);
        PosQrTableOrderController Guest(ZKTecoDbContext db) =>
            PosPgFixture.As(new PosQrTableOrderController(db, null!, null!, new MemoryCache(new MemoryCacheOptions()),
                null!, null!, null!, null!, new PosQrMenuService(db), null!, null!), shop.Store);
        async Task<decimal> Order(int qty)
        {
            await using var db = Fx.NewDb();
            var qr = Guest(db);
            Assert.Null(Error(await qr.Submit(token, new PosQrTableOrderController.QrOrderSubmitDto
            {
                ClientRequestId = Guid.NewGuid().ToString("N"),
                Items = [new PosQrTableOrderController.QrOrderItemDto { ProductId = shop.Product, Qty = qty }],
            })));
            return (await db.PosSaleOrders.FirstAsync(o => o.ServiceResourceId == table && o.Status == PosSaleOrderStatus.Draft)).SurchargeAmount;
        }
        Assert.Equal(first, await Order(1));
        Assert.Equal(afterMore, await Order(2));

        // «Tôi đã chuyển khoản»: thu ngân được báo đúng số khách thấy trên hóa đơn, không phải tiền món.
        await using var last = Fx.NewDb();
        var told = Data(await Guest(last).ConfirmQrPaid(token, null));
        Assert.Equal(300000m + afterMore, System.Text.Json.JsonSerializer.SerializeToElement(told).GetProperty("total").GetDecimal());
    }
}
