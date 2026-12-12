using System.Collections;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Báo cáo «Công nợ khách hàng» và «Bán theo khách»: tổng ở thẻ khớp tổng các dòng / biểu đồ.</summary>
[Collection("pos-pg")]
public class PosRepB_CustomerCommissionTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static object? V(object o, string k) => o.GetType().GetProperty(k)!.GetValue(o);

    async Task<Guid> NewCustomerAsync(Guid store, string code, DateTime? createdAt = null)
    {
        Guid id;
        await using (var db = Fx.NewDb())
        {
            var c = new PosCustomer { Id = Guid.NewGuid(), StoreId = store, CustomerCode = code, Name = "Khách " + code, IsActive = true };
            db.PosCustomers.Add(c);
            await db.SaveChangesAsync();
            id = c.Id;
        }
        if (createdAt is DateTime at)
        {
            await using var db = Fx.NewDb();
            await db.PosCustomers.Where(x => x.Id == id).ExecuteUpdateAsync(s => s.SetProperty(x => x.CreatedAt, at));
        }
        return id;
    }

    async Task<PosSalesController.SaleOrderDto> SellAsync(Guid store, Guid productId, decimal qty, decimal paid,
        Guid? customerId, string? customerName = null)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(productId, qty, null, 100000, null)], 0, paid, "Tiền mặt",
            customerName, customerId, null)));
    }

    [Fact]
    public async Task Cong_no_giam_ngoai_don_tuoi_no_khong_vuot_tong_no()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Gạo", PosProductType.Goods, 100, 0, 100000);
        var c = await NewCustomerAsync(store, "TN1");
        // Đơn cũ 40 ngày: 300.000 trả 100.000 (nợ 200.000); đơn mới: 100.000 chưa trả.
        var old = await SellAsync(store, p.Id, 3, 100000, c);
        await SellAsync(store, p.Id, 1, 0, c);
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == old.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(o => o.SaleDate, DateTime.UtcNow.AddDays(-40)));
        // Nợ khách giảm ngoài đơn (điều chỉnh): còn 150.000 trong khi các đơn còn 300.000.
        await using (var db = Fx.NewDb())
            await db.PosCustomers.Where(x => x.Id == c)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.CurrentDebt, 150000m));

        await using (var db = Fx.NewDb())
        {
            var d = Data(await Reports(db, store).CustomerDebtReport(null, null, null));
            Assert.Equal(150000m, (decimal)V(d, "sumDebt")!);
            var aging = (decimal)V(d, "sumDebt0To30")! + (decimal)V(d, "sumDebt31To60")! + (decimal)V(d, "sumDebt61To90")!
                        + (decimal)V(d, "sumDebtOver90")! + (decimal)V(d, "sumDebtOther")!;
            Assert.Equal(150000m, aging);
            // Phần giảm trừ vào đơn cũ nhất: đơn mới giữ đủ 100.000 (0–30 ngày), đơn cũ còn 50.000 (31–60 ngày).
            Assert.Equal(100000m, (decimal)V(d, "sumDebt0To30")!);
            Assert.Equal(50000m, (decimal)V(d, "sumDebt31To60")!);
        }

        // Khách trả dư (nợ âm) khi «Gồm khách nợ 0»: không làm giảm tổng nợ phải thu, không đếm là khách còn nợ.
        var c2 = await NewCustomerAsync(store, "TN2");
        await using (var db = Fx.NewDb())
            await db.PosCustomers.Where(x => x.Id == c2)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.CurrentDebt, -70000m));
        await using (var db = Fx.NewDb())
        {
            var d = Data(await Reports(db, store).CustomerDebtReport(null, null, null, includeZeroDebt: true));
            Assert.Equal(150000m, (decimal)V(d, "sumDebt")!);
            Assert.Equal(1, (int)V(d, "debtorCount")!);
            Assert.Equal(70000m, (decimal)V(d, "sumCredit")!);
        }
    }

    [Fact]
    public async Task Ban_theo_khach_khach_le_va_khach_moi_cu_cong_dung_tong()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 100, 0, 100000);
        var oldCust = await NewCustomerAsync(store, "CU1", DateTime.UtcNow.AddDays(-200));
        var newCust = await NewCustomerAsync(store, "MOI1", DateTime.UtcNow.AddHours(-1));
        await SellAsync(store, p.Id, 2, 200000, oldCust);
        await SellAsync(store, p.Id, 1, 100000, newCust);
        // Hai đơn không gắn khách, một đơn có gõ tên tay.
        await SellAsync(store, p.Id, 1, 100000, null, "Anh Tuấn");
        await SellAsync(store, p.Id, 3, 300000, null);

        await using var db = Fx.NewDb();
        var d = Data(await Reports(db, store).GetCustomerSales(null, null, null));
        var total = (decimal)V(d, "totalRevenue")!;
        Assert.Equal(700000m, total);
        Assert.Equal(400000m, (decimal)V(d, "walkInRevenue")!);
        Assert.Equal(100000m, (decimal)V(d, "newCustomerRevenue")!);
        Assert.Equal(200000m, (decimal)V(d, "returningCustomerRevenue")!);
        Assert.Equal(total, (decimal)V(d, "walkInRevenue")! + (decimal)V(d, "newCustomerRevenue")!
                            + (decimal)V(d, "returningCustomerRevenue")!);
        var rows = ((IEnumerable)V(d, "items")!).Cast<object>().ToList();
        var walkIn = rows.Single(r => V(r, "customerId") == null);
        Assert.Equal("Khách lẻ", (string)V(walkIn, "name")!);
        Assert.Equal(2, (int)V(walkIn, "orderCount")!);
        Assert.Equal(3, rows.Count);
        Assert.False((bool)V(d, "truncated")!);
    }
}
