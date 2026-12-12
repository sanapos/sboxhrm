using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà soát báo cáo Nguyên vật liệu / Topping (nhóm B): kỳ đang diễn ra, tồn theo chi nhánh, ngày kinh doanh qua đêm,
/// giá vốn topping khi topping cũng bán thành món riêng.
/// </summary>
public class PosRepB_MaterialToppingTests
{
    static readonly Guid StoreId = Guid.NewGuid();

    static ZKTecoDbContext NewDb() => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseInMemoryDatabase(Guid.NewGuid().ToString())
        .Options);

    static PosProduct P(string name, PosProductType type, decimal onHand = 0, decimal price = 0, decimal cost = 0,
        bool allowToppings = false) => new()
    {
        Id = Guid.NewGuid(), StoreId = StoreId, ProductCode = "SP" + Guid.NewGuid().ToString("N")[..6],
        Name = name, ProductType = type, OnHandQty = onHand, BasePrice = price, CostPrice = cost, IsActive = true,
        IsTopping = type == PosProductType.Topping, AllowToppings = allowToppings,
    };

    static PosStockTransaction SaleTx(PosProduct p, Guid orderId, decimal qty, decimal amount, string note, DateTime at) => new()
    {
        Id = Guid.NewGuid(), StoreId = StoreId, ProductId = p.Id, TransactionType = PosStockTransactionType.Sale,
        QtyChange = qty, LineAmount = amount, UnitCost = qty == 0 ? 0 : amount / -qty, SaleOrderId = orderId, Note = note,
        IsActive = true, CreatedAt = at,
    };

    async Task<(ZKTecoDbContext Db, PosProduct Milk, Guid OrderId, DateTime Now)> SeedMaterialAsync(decimal storeOnHand)
    {
        var db = NewDb();
        var now = new DateTime(2026, 12, 12, 5, 0, 0, DateTimeKind.Utc);
        var milk = P("Sữa tươi", PosProductType.Material, onHand: storeOnHand, cost: 100);
        var tea = P("Trà sữa", PosProductType.Goods);
        var order = new PosSaleOrder { Id = Guid.NewGuid(), StoreId = StoreId, OrderNo = "HDB1", IsActive = true };
        db.AddRange(milk, tea, order,
            new PosProductRecipeLine { Id = Guid.NewGuid(), StoreId = StoreId, ParentProductId = tea.Id, ComponentProductId = milk.Id, Qty = 10, IsActive = true },
            SaleTx(milk, order.Id, -30, 3000, "Định lượng: Trà sữa", now.AddHours(-20)));
        await db.SaveChangesAsync();
        return (db, milk, order.Id, now);
    }

    [Fact]
    public async Task Material_running_period_divides_usage_by_days_elapsed_not_whole_period()
    {
        var (db, _, orderId, now) = await SeedMaterialAsync(storeOnHand: 30);
        using var _db = db;
        // «Tháng này» xem lúc đã qua 2 ngày: kỳ kéo tới cuối tháng (tương lai).
        var from = now.AddDays(-2);
        var r = await PosMaterialReport.BuildAsync(db, StoreId, db.PosStockTransactions, from, now.AddDays(28), [orderId],
            utcNow: now);

        Assert.Equal(2, r.Days); // trước đây 30
        var m = Assert.Single(r.Materials);
        Assert.Equal(15m, m.AvgPerDay); // 30 ÷ 2 ngày (trước đây 30 ÷ 30 = 1)
        Assert.Equal(2m, m.DaysLeft);
        Assert.Equal("yellow", m.Level); // trước đây «đủ dùng 30 ngày» → xanh
    }

    [Fact]
    public async Task Material_uses_branch_stock_when_viewing_one_branch()
    {
        var (db, milk, orderId, now) = await SeedMaterialAsync(storeOnHand: 500);
        using var _db = db;
        var branchQty = new Dictionary<(Guid, Guid?), decimal> { [(milk.Id, null)] = 0m };
        var r = await PosMaterialReport.BuildAsync(db, StoreId, db.PosStockTransactions, now.AddDays(-7), now, [orderId],
            branchQty: branchQty, utcNow: now);

        var m = Assert.Single(r.Materials);
        Assert.Equal(0m, m.OnHand); // trước đây 500 (tồn cả cửa hàng)
        Assert.Equal("red", m.Level);
        Assert.Equal("red", r.Verdict);

        var whole = await PosMaterialReport.BuildAsync(db, StoreId, db.PosStockTransactions, now.AddDays(-7), now, [orderId],
            utcNow: now);
        Assert.Equal(500m, Assert.Single(whole.Materials).OnHand);
    }

    [Fact]
    public async Task Material_daily_groups_by_business_day_with_overnight_cutoff()
    {
        using var db = NewDb();
        var milk = P("Sữa tươi", PosProductType.Material, onHand: 1000, cost: 100);
        var order = new PosSaleOrder { Id = Guid.NewGuid(), StoreId = StoreId, OrderNo = "HDB2", IsActive = true };
        // 20:00 UTC ngày 10 = 03:00 sáng 11/12 giờ VN → ngày kinh doanh 10/12 khi cắt ngày lúc 6 giờ.
        var at = new DateTime(2026, 12, 10, 20, 0, 0, DateTimeKind.Utc);
        db.AddRange(milk, order, SaleTx(milk, order.Id, -10, 1000, "Định lượng: Trà sữa", at));
        await db.SaveChangesAsync();

        var from = new DateTime(2026, 12, 9, 0, 0, 0, DateTimeKind.Utc);
        var to = new DateTime(2026, 12, 12, 0, 0, 0, DateTimeKind.Utc);
        var overnight = await PosMaterialReport.BuildAsync(db, StoreId, db.PosStockTransactions, from, to, [order.Id],
            dayStartHour: 6, utcNow: to);
        Assert.Equal("2026-12-10", Assert.Single(overnight.Daily).Day);
        var midnight = await PosMaterialReport.BuildAsync(db, StoreId, db.PosStockTransactions, from, to, [order.Id], utcNow: to);
        Assert.Equal("2026-12-11", Assert.Single(midnight.Daily).Day);
    }

    [Fact]
    public async Task Topping_cost_excludes_cost_of_the_same_item_sold_on_its_own()
    {
        using var db = NewDb();
        var tea = P("Trà sữa", PosProductType.Goods, price: 30000, allowToppings: true);
        var flan = P("Bánh flan", PosProductType.Topping, onHand: 50, price: 5000, cost: 1000);
        var order = new PosSaleOrder
        {
            Id = Guid.NewGuid(), StoreId = StoreId, OrderNo = "HDB3", IsActive = true, Total = 115000,
            Status = PosSaleOrderStatus.Completed, CreatedAt = DateTime.UtcNow,
        };
        db.AddRange(tea, flan, order,
            new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = StoreId, SaleOrderId = order.Id, ProductId = tea.Id, ProductName = "Trà sữa", Qty = 3,
                LineTotal = 105000, IsActive = true,
                ToppingsJson = $$"""[{"id":"{{flan.Id}}","name":"Bánh flan","price":5000,"qty":1}]""",
            },
            // Bánh flan bán lẻ 2 cái (không phải topping).
            new PosSaleOrderLine { Id = Guid.NewGuid(), StoreId = StoreId, SaleOrderId = order.Id, ProductId = flan.Id, ProductName = "Bánh flan", Qty = 2, LineTotal = 10000, IsActive = true },
            SaleTx(flan, order.Id, -3, 3000, "Topping — Trà sữa", DateTime.UtcNow),
            SaleTx(flan, order.Id, -2, 2000, "Bán hàng POS", DateTime.UtcNow));
        await db.SaveChangesAsync();

        var r = await PosToppingReport.BuildAsync(db, StoreId, [order.Id]);

        var t = Assert.Single(r.Toppings);
        Assert.Equal(3m, t.Qty);
        Assert.Equal(15000m, t.Revenue);
        Assert.Equal(3000m, t.Cost); // trước đây 5.000 (gồm 2 cái bán lẻ)
        Assert.Equal(12000m, t.Profit);
    }

    [Fact]
    public async Task Topping_daily_uses_business_day_and_branch_stock()
    {
        using var db = NewDb();
        var tea = P("Trà sữa", PosProductType.Goods, price: 30000, allowToppings: true);
        var pearl = P("Trân châu", PosProductType.Topping, onHand: 50, price: 5000, cost: 1000);
        var order = new PosSaleOrder
        {
            Id = Guid.NewGuid(), StoreId = StoreId, OrderNo = "HDB4", IsActive = true, Total = 35000,
            Status = PosSaleOrderStatus.Completed,
            CreatedAt = new DateTime(2026, 12, 10, 20, 0, 0, DateTimeKind.Utc),
            SaleDate = new DateTime(2026, 12, 10, 20, 0, 0, DateTimeKind.Utc),
        };
        db.AddRange(tea, pearl, order,
            new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = StoreId, SaleOrderId = order.Id, ProductId = tea.Id, ProductName = "Trà sữa", Qty = 1,
                LineTotal = 35000, IsActive = true,
                ToppingsJson = $$"""[{"id":"{{pearl.Id}}","name":"Trân châu","price":5000,"qty":1}]""",
            },
            SaleTx(pearl, order.Id, -1, 1000, "Topping — Trà sữa", DateTime.UtcNow));
        await db.SaveChangesAsync();

        var branchQty = new Dictionary<(Guid, Guid?), decimal> { [(pearl.Id, null)] = 0m };
        var r = await PosToppingReport.BuildAsync(db, StoreId, [order.Id], default, branchQty, dayStartHour: 6);

        Assert.Equal("2026-12-10", Assert.Single(r.Daily).Day);
        var t = Assert.Single(r.Toppings);
        Assert.Equal(0m, t.OnHand); // tồn chi nhánh đang xem, không phải 50 của cả cửa hàng
        Assert.Equal("Hết hàng trong kho", t.Note);
    }
}
