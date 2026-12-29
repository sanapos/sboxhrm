using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Cách đơn nhớ giảm giá theo % (không cần CSDL).</summary>
public class PosOrderDiscountRuleTests
{
    static PosSaleOrder Order(decimal percent, decimal discount, decimal billPromo = 0) => new()
    {
        DiscountPercent = percent > 0 ? percent : null,
        Discount = discount,
        PromotionDiscount = billPromo,
        PromotionsJson = billPromo > 0 ? $$"""{"applied":[{"id":"km","amount":{{billPromo}}}],"bill":{{billPromo}}}""" : null,
    };

    [Theory]
    [InlineData(10, 300000, 30000)]
    [InlineData(7.5, 33333, 2500)]
    [InlineData(5, 50, 3)] // 2,5 đ → 3 đ như máy bán
    [InlineData(100, 70000, 70000)]
    [InlineData(10, 0, 0)]
    [InlineData(0, 300000, 20000)] // số tiền cố định: gọi thêm món vẫn vậy
    public void Percent_follows_the_goods(decimal percent, decimal goods, decimal expected) =>
        Assert.Equal(expected, PosOrderDiscountHelper.On(Order(percent, 20000), goods));

    [Fact]
    public void Bill_promotion_is_added_on_top_but_never_below_zero()
    {
        Assert.Equal(35000, PosOrderDiscountHelper.On(Order(10, 0, billPromo: 5000), 300000));
        Assert.Equal(3000, PosOrderDiscountHelper.On(Order(10, 0, billPromo: 5000), 3000));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("{hỏng")]
    [InlineData("[5000]")]
    [InlineData("""{"bill":"năm nghìn"}""")]
    [InlineData("""{"bill":-5000}""")]
    public void Unreadable_promotion_counts_as_none(string? json)
    {
        var o = Order(10, 0, billPromo: 5000);
        o.PromotionsJson = json;
        Assert.Equal(30000, PosOrderDiscountHelper.On(o, 300000));
    }

    [Fact]
    public void Old_app_keeps_the_rate_until_it_changes_the_amount()
    {
        var o = Order(10, 20000);
        PosOrderDiscountHelper.ApplyFromClient(o, 20000, null);
        Assert.Equal((10m, 20000m), (o.DiscountPercent, o.Discount));
        PosOrderDiscountHelper.ApplyFromClient(o, 25000, null);
        Assert.Equal((null, 25000m), (o.DiscountPercent, o.Discount));
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(-5, 0)]
    [InlineData(12.34567, 12.3457)]
    [InlineData(150, 100)]
    public void App_sends_the_rate(decimal sent, decimal stored)
    {
        var o = Order(10, 20000);
        PosOrderDiscountHelper.ApplyFromClient(o, 20000, sent);
        Assert.Equal(stored > 0 ? stored : null, o.DiscountPercent);
    }

    /// <summary>Mỗi bàn 100.000 đ tiền hàng, gộp thành 200.000 đ. % bằng 0 là giảm số tiền cố định.</summary>
    [Theory]
    [InlineData(10, 10000, 0, 0, 10, 20000)] // món chuyển sang bàn đang giảm 10%: cũng được giảm, như gọi thêm
    [InlineData(10, 10000, 10, 10000, 10, 20000)]
    [InlineData(10, 10000, 20, 20000, 0, 30000)] // hai mức khác nhau: giữ đúng số tiền giảm của mỗi bàn
    [InlineData(10, 10000, 0, 5000, 0, 15000)]
    [InlineData(0, 0, 10, 10000, 0, 10000)] // món của bàn đích trước giờ không giảm thì vẫn không giảm
    public void Merging_two_tables(decimal targetPercent, decimal targetMoney, decimal sourcePercent, decimal sourceMoney,
        decimal percent, decimal money)
    {
        var target = Order(targetPercent, targetMoney);
        var source = Order(sourcePercent, sourceMoney);
        PosOrderDiscountHelper.Merge(target, source, targetWasEmpty: false);
        Assert.Equal((percent > 0 ? percent : null, money), (target.DiscountPercent, PosOrderDiscountHelper.On(target, 200000)));
        Assert.Equal((null, 0m), (source.DiscountPercent, source.Discount));
    }

    [Fact]
    public void Merging_into_an_empty_table_brings_the_rate_along()
    {
        var target = Order(0, 0);
        PosOrderDiscountHelper.Merge(target, Order(10, 10000), targetWasEmpty: true);
        Assert.Equal((10m, 10000m), (target.DiscountPercent, PosOrderDiscountHelper.On(target, 100000)));
    }

    [Fact]
    public void Merging_keeps_the_bill_promotions_of_both_tables()
    {
        var target = Order(10, 15000, billPromo: 5000);
        PosOrderDiscountHelper.Merge(target, Order(0, 4000, billPromo: 4000), targetWasEmpty: false);
        Assert.Equal((10m, 29000m), (target.DiscountPercent, PosOrderDiscountHelper.On(target, 200000)));
        Assert.Contains("\"km\"", target.PromotionsJson);
    }
}

/// <summary>
/// Giảm giá đơn theo % đi theo đơn: đặt 10% rồi rời bàn, vào lại vẫn là 10%, gọi thêm món thì giảm thêm. Trước đây đơn chỉ nhớ
/// số tiền — vào lại là 20.000 đ cứng.
/// </summary>
[Collection("pos-pg")]
public class PosOrderDiscountTests(PosPgFixture fx) : PosDiscountTestBase(fx)
{
    async Task<ActionResult<AppResponse<PosSalesController.SaleOrderDto>>> TrySaveAsync(Shop shop, Guid order, decimal qty,
        decimal discount, decimal? percent, bool complete = false, bool mayDiscount = true, decimal surchargePercent = 0)
    {
        await using var db = Fx.NewDb();
        return await (mayDiscount ? Sales(db, shop.Store) : Cashier(db, shop.Store)).UpdateSale(order, new PosSalesController.UpdateSaleDto(
            qty <= 0 ? [] : [new PosSalesController.SaleLineDto(shop.Product, qty, null, Price, null)],
            discount, complete ? qty * Price - discount : 0, "Tiền mặt", null, null, null, Complete: complete,
            DeviceId: Dev, DeviceName: Dev, SurchargePercent: surchargePercent > 0 ? surchargePercent : null,
            DiscountPercent: percent));
    }

    async Task<(decimal? Percent, decimal Money)> SaveAsync(Shop shop, Guid order, decimal qty, decimal discount, decimal? percent,
        bool mayDiscount = true)
    {
        var o = Data(await TrySaveAsync(shop, order, qty, discount, percent, mayDiscount: mayDiscount));
        Assert.Equal(qty * Price - o.Discount, o.Total);
        return (o.DiscountPercent, o.Discount);
    }

    async Task<(decimal? Percent, decimal Money)> StoredAsync(Guid order)
    {
        var o = await OrderAsync(order);
        return (o.DiscountPercent, o.Discount);
    }

    async Task<Guid> LineAsync(Guid order, Guid product)
    {
        await using var db = Fx.NewDb();
        return (await db.PosSaleOrderLines.SingleAsync(l => l.SaleOrderId == order && l.ProductId == product && l.Deleted == null)).Id;
    }

    [Fact]
    public async Task Rate_survives_reopening_and_covers_dishes_ordered_later()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        await SaveAsync(shop, order, 2, 20000, 10);
        await using (var db = Fx.NewDb())
        {
            var reopened = Data(await Sales(db, shop.Store).GetSale(order));
            Assert.Equal((10m, 20000m), (reopened.DiscountPercent, reopened.Discount));
        }

        // Máy tính tiền giảm trên giỏ của mình, máy chủ vừa gộp thêm món máy khác gọi → giảm trên đủ món.
        Assert.Equal((10m, 30000m), await SaveAsync(shop, order, 3, 20000, 10));

        // Lúc thu tiền giữ đúng số khách đã trả.
        var paid = Data(await TrySaveAsync(shop, order, 3, 29000, 10, complete: true));
        Assert.Equal((10m, 29000m, 0m), (paid.DiscountPercent, paid.Discount, paid.BalanceDue));
    }

    [Fact]
    public async Task Old_app_without_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        await SaveAsync(shop, order, 2, 20000, 10);
        // Giữ nguyên số tiền: vẫn là 10%. Tiền chưa tính lại — máy đó gửi lại số cũ ở lần lưu sau sẽ bị hiểu là vừa sửa.
        Assert.Equal((10m, 20000m), await SaveAsync(shop, order, 3, 20000, null));
        Assert.Equal((null, 25000m), await SaveAsync(shop, order, 3, 25000, null));
    }

    [Fact]
    public async Task Fixed_amount_and_emptied_cart_forget_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        await SaveAsync(shop, order, 2, 20000, 10);
        Assert.Equal((null, 20000m), await SaveAsync(shop, order, 2, 20000, 0));
        Assert.Equal((null, 20000m), await SaveAsync(shop, order, 3, 20000, 0));

        await SaveAsync(shop, order, 2, 20000, 10);
        Assert.Equal((null, 0m), await SaveAsync(shop, order, 0, 0, 10));
    }

    [Fact]
    public async Task Guest_ordering_more_by_qr_is_discounted_before_the_service_fee()
    {
        if (NoDb) return;
        var shop = await ShopAsync("""{"fees":{"enableSurcharge":true,"surchargeIsPercent":true,"surchargeDefault":5}}""");
        var token = Guid.NewGuid().ToString("N");
        var (order, _) = await OpenAsync(shop, "B1", token);
        Data(await TrySaveAsync(shop, order, 2, 20000, 10, surchargePercent: 5));
        await GuestOrdersAsync(shop, token);
        var o = await OrderAsync(order);
        Assert.Equal((10m, 30000m, 270000m, 13500m), (o.DiscountPercent, o.Discount, o.Total, o.SurchargeAmount));
    }

    [Fact]
    public async Task Splitting_and_merging_tables()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var a = await OpenAsync(shop, "B1");
        await SaveAsync(shop, a.Order, 4, 40000, 10);

        // Tách bill: hai phần cùng 10%.
        var part = await SplitBillAsync(shop, a, await LineAsync(a.Order, shop.Product), 1);
        Assert.Equal((10m, 10000m), await StoredAsync(part));
        Assert.Equal((10m, 30000m), await StoredAsync(a.Order));

        // Tách sang bàn khác: cần hai dòng món, chuyển một dòng đi.
        var side = (await Fx.AddProductAsync(shop.Store, "Rau thêm", PosProductType.Goods, 100, 5000, 50000)).Id;
        await using (var db = Fx.NewDb())
            Data(await Sales(db, shop.Store).UpdateSale(a.Order, new PosSalesController.UpdateSaleDto(
                [new(shop.Product, 3, null, Price, null), new(side, 2, null, 50000, null)],
                40000, 0, "Tiền mặt", null, null, null, DeviceId: Dev, DeviceName: Dev, DiscountPercent: 10)));
        var b = await SplitTableAsync(shop, a.Session, "B2", await LineAsync(a.Order, side));
        Assert.Equal((10m, 10000m), await StoredAsync(b.Order));
        Assert.Equal((10m, 30000m), await StoredAsync(a.Order));

        // Gộp lại: cùng 10% nên bàn đích vẫn là 10%, tính trên đủ món.
        await MergeTablesAsync(shop, a.Session, b.Session);
        Assert.Equal((10m, 40000m), await StoredAsync(a.Order));
    }

    [Fact]
    public async Task Moving_to_another_table_keeps_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, session) = await OpenAsync(shop, "B1");
        await SaveAsync(shop, order, 2, 20000, 10);
        var table2 = await TableAsync(shop, "B2");
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Floor(db, shop.Store).TransferSession(session,
                new PosSellIndustryController.TransferSessionDto(table2, Dev, Dev))));
        Assert.Equal((10m, 20000m), await StoredAsync(order));
        Assert.Equal((10m, 30000m), await SaveAsync(shop, order, 3, 30000, 10));
    }

    [Fact]
    public async Task Discounted_table_merged_into_an_empty_one_keeps_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var a = await OpenAsync(shop, "B1");
        var b = await OpenAsync(shop, "B2");
        await SaveAsync(shop, a.Order, 2, 20000, 10);
        await MergeTablesAsync(shop, b.Session, a.Session);
        Assert.Equal((10m, 20000m), await StoredAsync(b.Order));
    }

    [Fact]
    public async Task Dishes_added_elsewhere_during_an_outage_keep_the_rate_on_their_own_bill()
    {
        if (NoDb) return;
        const string device = "a:dev-giam-gia";
        var shop = await ShopAsync();
        await Fx.IssueOfflineBlockAsync(shop.Store, device);
        var (order, _) = await OpenAsync(shop, "B1");
        await SaveAsync(shop, order, 1, 10000, 10);
        List<PosSalesController.BaseLineDto> baseLines;
        await using (var db = Fx.NewDb())
        {
            baseLines = (await db.PosSaleOrderLines.Where(l => l.SaleOrderId == order && l.Deleted == null).ToListAsync())
                .Select(l => new PosSalesController.BaseLineDto(l.Id, l.ProductId, l.VariantId, null, null, l.Qty)).ToList();
            var side = (await Fx.AddProductAsync(shop.Store, "Rau thêm", PosProductType.Goods, 100, 5000, 50000)).Id;
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = shop.Store, SaleOrderId = order, ProductId = side, ProductName = "Rau thêm",
                Qty = 2, UnitPrice = 50000, LineTotal = 100000, CreatedAt = DateTime.UtcNow,
            });
            await db.SaveChangesAsync();
        }
        await using (var db = Fx.NewDb())
            Data(await Sales(db, shop.Store).UpdateSale(order, new PosSalesController.UpdateSaleDto(
                [new(shop.Product, 1, null, Price, null)], 10000, 90000, "Tiền mặt", null, null, null, Complete: true,
                BaseLines: baseLines, OfflineNo: "OFF-000001", OfflineAt: DateTime.UtcNow.AddMinutes(-20),
                OfflineDeviceKey: device, DiscountPercent: 10)));

        Assert.Equal((10m, 10000m), await StoredAsync(order));
        await using var last = Fx.NewDb();
        var split = await last.PosSaleOrders.SingleAsync(o => o.SplitFromOrderId == order);
        Assert.Equal((10m, 10000m, 90000m), (split.DiscountPercent, split.Discount, split.Total));
    }

    [Fact]
    public async Task Cashier_without_discount_permission_can_add_dishes_but_not_raise_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        await SaveAsync(shop, order, 1, 10000, 10); // quản lý giảm 10%

        Assert.Equal((10m, 30000m), await SaveAsync(shop, order, 3, 30000, 10, mayDiscount: false));
        Assert.Contains(Denied, Error(await TrySaveAsync(shop, order, 3, 60000, 20, mayDiscount: false)));
        Assert.Contains(Denied, Error(await TrySaveAsync(shop, order, 3, 60000, 0, mayDiscount: false)));

        // Bớt món rồi khai 20%: tiền chưa vượt mức đã duyệt nhưng mức mới không được ghi lại, kẻo gọi thêm là vượt.
        Assert.Equal((null, 20000m), await SaveAsync(shop, order, 1, 20000, 20, mayDiscount: false));
        Assert.Contains(Denied, Error(await TrySaveAsync(shop, order, 3, 60000, 20, mayDiscount: false)));
    }

    [Fact]
    public async Task Room_time_added_when_the_server_closes_the_bill_is_discounted_too()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var hour = await RoomTimeAsync(shop);
        var (order, _) = await OpenAsync(shop, "Phòng 1");
        await using (var db = Fx.NewDb())
            Data(await Sales(db, shop.Store).UpdateSale(order, new PosSalesController.UpdateSaleDto(
                [new(hour, 1, null, 120000, null)], 12000, 0, "Tiền mặt", null, null, null,
                DeviceId: Dev, DeviceName: Dev, DiscountPercent: 10)));
        await OpenedAgoAsync(order, 3);
        await using (var db = Fx.NewDb())
            Data(await Sales(db, shop.Store).CompleteSale(order, new PosSalesController.CompleteSaleDto(DeviceId: Dev, DeviceName: Dev)));

        await using var last = Fx.NewDb();
        var o = await last.PosSaleOrders.Include(x => x.Lines).FirstAsync(x => x.Id == order);
        var goods = o.Lines.Sum(l => l.LineTotal);
        Assert.InRange(goods, 355000, 365000);
        Assert.Equal(Math.Round(goods / 10, 0, MidpointRounding.AwayFromZero), o.Discount);
        Assert.Equal(goods - o.Discount, o.Total);
    }

    [Fact]
    public async Task Copied_order_is_still_discounted_by_percent()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        Data(await TrySaveAsync(shop, order, 2, 20000, 10, complete: true));
        await using var db = Fx.NewDb();
        var copy = Data(await Sales(db, shop.Store).CopySale(order));
        Assert.Equal((10m, 20000m, 180000m), (copy.DiscountPercent, copy.Discount, copy.Total));

        await using var db2 = Fx.NewDb();
        var plain = Data(await Cashier(db2, shop.Store).CopySale(order));
        Assert.Equal((null, 0m, 200000m), (plain.DiscountPercent, plain.Discount, plain.Total));
    }
}
