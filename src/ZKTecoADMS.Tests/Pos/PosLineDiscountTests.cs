using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Giảm giá theo % của từng dòng món: cách tính và cách gộp giỏ của hai máy (không cần CSDL).</summary>
public class PosLineDiscountRuleTests
{
    const decimal Price = 100000;
    static readonly Guid Dish = Guid.NewGuid();

    [Theory]
    [InlineData(10, 20000, 200000, 300000, 30000)]
    [InlineData(10, 25000, 200000, 300000, 35000)] // 5.000 đ trong đó là khuyến mãi của món
    [InlineData(10, 25000, 200000, 4000, 4000)] // không giảm quá thành tiền
    [InlineData(7.5, 2500, 33333, 66666, 5000)]
    [InlineData(0, 20000, 200000, 300000, 20000)] // số tiền cố định: tăng số lượng vẫn vậy
    public void Percent_follows_the_line_total(decimal percent, decimal amount, decimal oldGross, decimal gross, decimal expected) =>
        Assert.Equal(expected, PosLineDiscountHelper.On(percent > 0 ? percent : null, amount, oldGross, gross));

    /// <summary>Mỗi giỏ ghi «mức giảm %:số lượng» của cùng một món: giỏ lúc đồng bộ, giỏ máy này gửi, đơn trên máy chủ.</summary>
    [Theory]
    [InlineData("10:1", "10:1", "10:1 0:1", "10:1 0:1")] // máy khác (khách quét QR) gọi thêm: không được giảm lây
    [InlineData("10:1", "10:2", "10:1 0:1", "10:2 0:1")] // hai máy cùng gọi thêm một phần
    [InlineData("", "10:1", "0:1", "10:1 0:1")]
    [InlineData("10:1", "10:1", "10:3", "10:3")] // máy khác tăng dòng đang giảm
    [InlineData("10:1 0:2", "10:1 0:2", "10:1 0:1", "10:1 0:1")] // máy khác bớt phần không giảm
    [InlineData("10:1 0:1", "10:1 0:1", "0:1", "0:1")] // ... bỏ phần đang giảm
    [InlineData("10:2", "20:2", "10:2 0:1", "20:2 0:1")] // máy này đổi mức, máy khác gọi thêm
    [InlineData("10:2", "20:2", "10:1", "20:1")] // ... máy khác bớt
    [InlineData("10:2", "20:3", "20:2", "20:3")] // lần đổi mức trước đã vào máy chủ, chỉ mất phản hồi
    [InlineData("?:1", "?:1", "10:1 0:1", "?:2")] // app cũ không gửi %: gộp theo món như trước
    public void Merging_the_carts_of_two_devices(string synced, string mine, string theirs, string expected)
    {
        var merged = PosSalesController.MergeDraftLines(
            [.. Read(mine).Select(x => Cart(x.Percent, x.Qty))],
            [.. Read(synced).Select(x => new PosSalesController.BaseLineDto(null, Dish, null, null, null, x.Qty, DiscountPercent: x.Percent))],
            [.. Read(theirs).Select(x => Row(x.Percent ?? 0, x.Qty))]).Lines;
        Assert.Equal(expected, string.Join(' ', merged.OrderByDescending(l => l.DiscountPercent)
            .Select(l => $"{l.DiscountPercent?.ToString("0") ?? "?"}:{l.Qty:0}")));
        Assert.All(merged, l => Assert.Equal(l.Qty * Price * (l.DiscountPercent ?? 0) / 100, l.DiscountAmount));
    }

    [Fact]
    public void Merging_keeps_the_promotion_of_the_dish()
    {
        var merged = PosSalesController.MergeDraftLines(
            [Cart(10, 1) with { DiscountAmount = 15000 }],
            [new(null, Dish, null, null, null, 1, DiscountPercent: 10)],
            [Row(10, 2)]).Lines;
        var line = Assert.Single(merged);
        Assert.Equal((2m, 25000m), (line.Qty, line.DiscountAmount));
    }

    [Fact]
    public void Merging_never_splits_a_timed_service()
    {
        var opened = DateTime.UtcNow.AddHours(-2);
        var room = Row(0, 2);
        room.ServiceStartedAt = opened;
        var merged = PosSalesController.MergeDraftLines(
            [Cart(10, 1) with { ServiceStartedAt = opened }],
            [new(null, Dish, null, null, null, 1, DiscountPercent: 10)],
            [room]).Lines;
        Assert.Single(merged); // hai dòng cùng mốc giờ là tính tiền phòng hai lần
    }

    static IEnumerable<(decimal? Percent, decimal Qty)> Read(string cart) => cart
        .Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(x => x.Split(':'))
        .Select(x => (x[0] == "?" ? (decimal?)null : decimal.Parse(x[0]), decimal.Parse(x[1])));

    static PosSalesController.SaleLineDto Cart(decimal? percent, decimal qty) => new(Dish, qty, null, Price, null,
        DiscountAmount: qty * Price * (percent ?? 0) / 100, DiscountPercent: percent);

    static PosSaleOrderLine Row(decimal percent, decimal qty) => new()
    {
        Id = Guid.NewGuid(), ProductId = Dish, ProductName = "Lẩu", Qty = qty, UnitPrice = Price,
        DiscountPercent = percent > 0 ? percent : null, DiscountAmount = qty * Price * percent / 100,
        LineTotal = qty * Price * (100 - percent) / 100,
    };
}

/// <summary>
/// Giảm giá % của từng món đi theo đơn: giảm 10% một món rồi rời bàn, vào lại vẫn là 10%, tăng số lượng thì giảm thêm. Trước
/// đây dòng món chỉ nhớ số tiền — vào lại là 20.000 đ cứng.
/// </summary>
[Collection("pos-pg")]
public class PosLineDiscountTests(PosPgFixture fx) : PosDiscountTestBase(fx)
{
    /// <summary>Một dòng máy bán gửi. <paramref name="percent"/> 0 là giảm số tiền cố định, null là app cũ không gửi.</summary>
    static PosSalesController.SaleLineDto Line(Guid product, decimal qty, decimal discount, decimal? percent, decimal price = Price) =>
        new(product, qty, null, price, null, DiscountAmount: discount, DiscountPercent: percent);

    static PosSalesController.UpdateSaleDto Cart(params PosSalesController.SaleLineDto[] lines) =>
        new([.. lines], 0, 0, "Tiền mặt", null, null, null, DeviceId: Dev, DeviceName: Dev, DiscountPercent: 0);

    static PosSalesController.UpdateSaleDto Paid(PosSalesController.UpdateSaleDto cart) =>
        cart with { Complete = true, PaidAmount = cart.Lines.Sum(l => l.Qty * l.UnitPrice!.Value - l.DiscountAmount) };

    async Task<ActionResult<AppResponse<PosSalesController.SaleOrderDto>>> SaveAsync(
        Shop shop, Guid order, PosSalesController.UpdateSaleDto cart, bool mayDiscount = true)
    {
        await using var db = Fx.NewDb();
        return await (mayDiscount ? Sales(db, shop.Store) : Cashier(db, shop.Store)).UpdateSale(order, cart);
    }

    async Task<PosSaleOrder> LoadAsync(Guid order)
    {
        await using var db = Fx.NewDb();
        return await db.PosSaleOrders.Include(o => o.Lines.Where(l => l.Deleted == null)).FirstAsync(o => o.Id == order);
    }

    /// <summary>Đơn trên máy chủ có đúng các dòng này và tổng tiền khớp với chúng. Thứ tự: mức % cao trước, số lượng nhiều trước,
    /// tiền giảm ít trước.</summary>
    async Task HasAsync(Guid order, params (decimal Qty, decimal? Percent, decimal Discount)[] lines)
    {
        var o = await LoadAsync(order);
        Assert.Equal(lines, o.Lines
            .OrderByDescending(l => l.DiscountPercent ?? 0).ThenByDescending(l => l.Qty).ThenBy(l => l.DiscountAmount)
            .Select(l => (l.Qty, l.DiscountPercent, l.DiscountAmount)));
        Assert.All(o.Lines, l => Assert.Equal(l.Qty * l.UnitPrice - l.DiscountAmount, l.LineTotal));
        Assert.Equal(o.Lines.Sum(l => l.Qty * l.UnitPrice), o.SubTotal);
        Assert.Equal(o.Lines.Sum(l => l.LineTotal), o.Total);
    }

    async Task<Guid> LineIdAsync(Guid order, Guid product) => (await LoadAsync(order)).Lines.Single(l => l.ProductId == product).Id;

    [Fact]
    public async Task Rate_survives_reopening_and_follows_the_quantity()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 2, 20000, 10))));
        await using (var db = Fx.NewDb())
        {
            var line = Assert.Single(Data(await Sales(db, shop.Store).GetSale(order)).Lines);
            Assert.Equal((10m, 20000m), (line.DiscountPercent, line.DiscountAmount));
        }

        // Tiền giảm máy bán gửi còn theo số lượng cũ: máy chủ tính lại trên đúng số lượng.
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 1, 20000, 10))));
        await HasAsync(order, (1, 10, 10000));
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 3, 20000, 10))));
        await HasAsync(order, (3, 10, 30000));

        // Lúc thu tiền giữ đúng số khách đã trả.
        Data(await SaveAsync(shop, order, Paid(Cart(Line(shop.Product, 3, 29000, 10)))));
        await HasAsync(order, (3, 10, 29000));
    }

    [Fact]
    public async Task Old_app_without_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 2, 20000, 10))));

        // Giữ nguyên số tiền: vẫn là 10%, tiền chưa tính lại (như giảm giá cả đơn). Dòng thứ hai không được nhận ké.
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 3, 20000, null), Line(shop.Product, 1, 20000, null))));
        await HasAsync(order, (3, 10, 20000), (1, null, 20000));

        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 3, 25000, null))));
        await HasAsync(order, (3, null, 25000));
    }

    [Fact]
    public async Task Fixed_amount_forgets_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 2, 20000, 10))));
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 2, 20000, 0))));
        await HasAsync(order, (2, null, 20000));
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 3, 20000, 0))));
        await HasAsync(order, (3, null, 20000));
    }

    [Fact]
    public async Task Promotion_of_the_dish_is_kept_on_top_of_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var promotion = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosPromotions.Add(new PosPromotion
            {
                Id = promotion, StoreId = shop.Store, Name = "Giờ vàng", Type = "time_discount", IsActive = true,
                ConfigJson = """{"amountPerUnit":5000}""",
            });
            await db.SaveChangesAsync();
        }
        PosSalesController.UpdateSaleDto WithPromotion(decimal qty, decimal discount) =>
            Cart(Line(shop.Product, qty, discount, 10)) with
            {
                PromotionsJson = $$"""{"applied":[{"id":"{{promotion}}","name":"Giờ vàng","amount":{{qty * 5000}}}],"bill":0}""",
            };
        var (order, _) = await OpenAsync(shop, "B1");
        Data(await SaveAsync(shop, order, WithPromotion(2, 30000)));
        await HasAsync(order, (2, 10, 30000));

        // Thu ngân không có quyền giảm giá vẫn bán thêm được, nhưng không khai thêm được tiền giảm ngoài hai phần đó.
        Data(await SaveAsync(shop, order, WithPromotion(3, 45000), mayDiscount: false));
        await HasAsync(order, (3, 10, 45000));
        Assert.Contains(Denied, Error(await SaveAsync(shop, order, WithPromotion(3, 60000), mayDiscount: false)));
    }

    [Fact]
    public async Task Cashier_without_discount_permission_can_sell_more_but_not_raise_the_rate()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        Task<ActionResult<AppResponse<PosSalesController.SaleOrderDto>>> Try(params PosSalesController.SaleLineDto[] lines) =>
            SaveAsync(shop, order, Cart(lines), mayDiscount: false);

        // Quản lý giảm 10% một phần, và giảm hẳn 30.000 đ một phần khác của cùng món.
        var fixedLine = Line(shop.Product, 1, 30000, 0);
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 1, 10000, 10), fixedLine)));
        Data(await Try(Line(shop.Product, 3, 30000, 10), fixedLine));
        await HasAsync(order, (3, 10, 30000), (1, null, 30000));

        Assert.Contains(Denied, Error(await Try(Line(shop.Product, 3, 60000, 20), fixedLine)));
        Assert.Contains(Denied, Error(await Try(Line(shop.Product, 3, 60000, 0), fixedLine)));
        Assert.Contains(Denied, Error(await Try(Line(shop.Product, 3, 30000, 10), fixedLine with { DiscountAmount = 45000 })));
        // Khai mức cao mà ghi tiền giảm 0 đ: xét theo tiền máy chủ tính.
        Assert.Contains(Denied, Error(await Try(Line(shop.Product, 3, 0, 50), fixedLine)));

        // Bớt món rồi khai 20%: tiền chưa vượt mức đã duyệt nhưng mức mới không được ghi lại, kẻo tăng số lượng là vượt.
        Data(await Try(Line(shop.Product, 1, 20000, 20), fixedLine));
        await HasAsync(order, (1, null, 20000), (1, null, 30000));
        Assert.Contains(Denied, Error(await Try(Line(shop.Product, 3, 60000, 20), fixedLine)));
    }

    [Fact]
    public async Task Two_devices_ordering_the_same_dish()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 1, 10000, 10))));
        var synced = (await LoadAsync(order)).Lines
            .Select(l => new PosSalesController.BaseLineDto(l.Id, l.ProductId, null, null, null, l.Qty, DiscountPercent: l.DiscountPercent ?? 0))
            .ToList();
        // Máy khác gọi thêm một phần không giảm; máy này còn giỏ cũ, bấm «+» trên dòng đang giảm.
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 1, 10000, 10), Line(shop.Product, 1, 0, 0))));
        var saved = Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 2, 20000, 10)) with { BaseLines = synced }));
        Assert.Equal(1, saved.MergedRemoteLines);
        await HasAsync(order, (2, 10, 20000), (1, null, 0));
    }

    [Fact]
    public async Task Guest_ordering_more_by_qr_gets_a_line_of_its_own()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var token = Guid.NewGuid().ToString("N");
        var (order, _) = await OpenAsync(shop, "B1", token);
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 2, 20000, 10))));
        await GuestOrdersAsync(shop, token);
        await HasAsync(order, (2, 10, 20000), (1, null, 0));
    }

    [Fact]
    public async Task Splitting_and_merging_tables()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var side = (await Fx.AddProductAsync(shop.Store, "Rau thêm", PosProductType.Goods, 100, 5000, 50000)).Id;
        var a = await OpenAsync(shop, "B1");
        Data(await SaveAsync(shop, a.Order, Cart(Line(shop.Product, 4, 40000, 10), Line(side, 2, 0, 0, 50000))));

        // Tách bill: hai phần cùng 10%, mở phần tách ra tăng số lượng vẫn được giảm thêm.
        var part = await SplitBillAsync(shop, a, await LineIdAsync(a.Order, shop.Product), 1);
        await HasAsync(part, (1, 10, 10000));
        await HasAsync(a.Order, (3, 10, 30000), (2, null, 0));
        Data(await SaveAsync(shop, part, Cart(Line(shop.Product, 2, 10000, 10))));
        await HasAsync(part, (2, 10, 20000));

        // Tách sang bàn khác rồi gộp lại.
        var b = await SplitTableAsync(shop, a.Session, "B2", await LineIdAsync(a.Order, shop.Product));
        await HasAsync(b.Order, (3, 10, 30000));
        await MergeTablesAsync(shop, a.Session, b.Session);
        await HasAsync(a.Order, (3, 10, 30000), (2, null, 0));
    }

    [Fact]
    public async Task Room_time_added_when_the_server_closes_the_bill_is_discounted_too()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var hour = await RoomTimeAsync(shop);
        var (order, _) = await OpenAsync(shop, "Phòng 1");
        Data(await SaveAsync(shop, order, Cart(Line(hour, 1, 12000, 10, 120000))));
        await OpenedAgoAsync(order, 3);
        await using (var db = Fx.NewDb())
            Data(await Sales(db, shop.Store).CompleteSale(order, new PosSalesController.CompleteSaleDto(DeviceId: Dev, DeviceName: Dev)));

        var o = await LoadAsync(order);
        var line = Assert.Single(o.Lines);
        Assert.InRange(o.SubTotal, 355000, 365000);
        Assert.Equal(Math.Round(o.SubTotal / 10, 0, MidpointRounding.AwayFromZero), line.DiscountAmount);
        Assert.Equal((10m, o.SubTotal - line.DiscountAmount, line.LineTotal), (line.DiscountPercent, line.LineTotal, o.Total));
    }

    [Fact]
    public async Task Copied_order_is_still_discounted_by_percent()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var (order, _) = await OpenAsync(shop, "B1");
        // Quản lý bán 90.000 đ thay vì 100.000 đ, rồi giảm 10%.
        Data(await SaveAsync(shop, order, Paid(Cart(Line(shop.Product, 2, 18000, 10, price: 90000)))));
        await using var db = Fx.NewDb();
        await HasAsync(Data(await Sales(db, shop.Store).CopySale(order)).Id, (2, 10, 18000));
        // Người chép không có quyền sửa giá: về giá gốc, vẫn 10%. Không có quyền giảm giá: bỏ cả mức.
        await HasAsync(Data(await Cashier(db, shop.Store, denied: "PosSellPriceEdit").CopySale(order)).Id, (2, 10, 20000));
        await HasAsync(Data(await Cashier(db, shop.Store).CopySale(order)).Id, (2, null, 0));
    }

    [Fact]
    public async Task Bill_paid_during_an_outage()
    {
        if (NoDb) return;
        const string device = "a:dev-giam-gia-mon";
        var shop = await ShopAsync();
        await Fx.IssueOfflineBlockAsync(shop.Store, device);
        var (order, _) = await OpenAsync(shop, "B1");
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 1, 10000, 10))));
        List<PosSalesController.BaseLineDto> synced =
            [new(await LineIdAsync(order, shop.Product), shop.Product, null, null, null, 1, DiscountPercent: 10)];
        // Lúc máy này mất mạng, máy khác gọi thêm một phần không giảm (lưu cả đơn nên các dòng cùng giờ).
        Data(await SaveAsync(shop, order, Cart(Line(shop.Product, 1, 0, 0), Line(shop.Product, 1, 10000, 10))));
        // Khách ở máy này đã trả hai phần giảm 10%.
        Data(await SaveAsync(shop, order, Paid(Cart(Line(shop.Product, 2, 20000, 10))) with
        {
            BaseLines = synced, OfflineNo = "OFF-000001", OfflineAt = DateTime.UtcNow.AddMinutes(-20), OfflineDeviceKey = device,
        }));

        await HasAsync(order, (2, 10, 20000));
        await using var db = Fx.NewDb();
        await HasAsync((await db.PosSaleOrders.SingleAsync(o => o.SplitFromOrderId == order)).Id, (1, null, 0));
    }
}
