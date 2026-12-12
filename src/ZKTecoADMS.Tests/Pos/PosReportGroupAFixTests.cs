using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Nhóm báo cáo POS «A» (hàng hóa bán ra, chi phí, sổ quỹ, nhập hàng): số liệu / xuất Excel không được mất dòng.
/// </summary>
[Collection("pos-pg")]
public class PosReportGroupAFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static decimal N(object o, string name) =>
        Convert.ToDecimal(o.GetType().GetProperty(name)?.GetValue(o)
                          ?? throw new Xunit.Sdk.XunitException($"Thiếu trường {name}"));

    static object? P(object o, string name) => o.GetType().GetProperty(name)?.GetValue(o);

    static List<object> Items(object o, string name) =>
        ((System.Collections.IEnumerable)(P(o, name) ?? throw new Xunit.Sdk.XunitException($"Thiếu trường {name}")))
        .Cast<object>().ToList();

    static object D(ActionResult<AppResponse<object>> r) => Data(r);

    static DateTime VnToday => DateTime.UtcNow.AddHours(7).Date;

    async Task<Guid> AdminOfAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    /// <summary>85 phiếu chi «Tiền điện» 1.000đ hôm nay (nhiều hơn 80 phiếu màn hình trả về).</summary>
    async Task AddExpensesAsync(Guid store, int count)
    {
        var admin = await AdminOfAsync(store);
        await using var db = Fx.NewDb();
        var cat = new TransactionCategory
        {
            Id = Guid.NewGuid(), StoreId = store, Name = "Tiền điện", Type = CashTransactionType.Expense, IsActive = true,
        };
        db.TransactionCategories.Add(cat);
        var now = DateTime.UtcNow.AddHours(7);
        for (var i = 0; i < count; i++)
            db.CashTransactions.Add(new CashTransaction
            {
                Id = Guid.NewGuid(), StoreId = store, TransactionCode = $"PC{i:0000}", Type = CashTransactionType.Expense,
                CategoryId = cat.Id, Amount = 1000, TransactionDate = now.AddSeconds(-i), Description = "Điện tháng",
                PaymentMethod = PaymentMethodType.Cash, Status = CashTransactionStatus.Completed, IsPaid = true,
                CreatedByUserId = admin, IsActive = true, CreatedAt = DateTime.UtcNow,
            });
        await db.SaveChangesAsync();
    }

    [Fact]
    public async Task Hang_da_ban_roi_xoa_van_co_trong_hang_hoa_ban_ra()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var keep = await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 100, 5000, 10000);
        var gone = await Fx.AddProductAsync(store, "Bánh cũ", PosProductType.Goods, 100, 5000, 15000);
        await SellAsync(store, (keep.Id, 1, 10000, null), (gone.Id, 2, 15000, null));

        // Xóa hàng như PosProductsController.DeleteProduct: xóa mềm + ngừng kinh doanh.
        await using (var db = Fx.NewDb())
            await db.PosProducts.IgnoreQueryFilters().Where(p => p.Id == gone.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.IsActive, false).SetProperty(p => p.Deleted, DateTime.UtcNow));

        await using var check = Fx.NewDb();
        // Bỏ lọc «Đang kinh doanh» → đủ mọi hàng đã bán trong kỳ, kể cả hàng đã xóa (trước đây mất 30.000 của «Bánh cũ»).
        var all = Items(D(await Reports(check, store).GetGoodsSummary(VnToday, VnToday, limit: 100, activeOnly: false)),
            "topByRevenue");
        Assert.Equal(40000m, all.Sum(x => N(x, "revenue")));
        var row = all.Single(x => (Guid)P(x, "productId")! == gone.Id);
        Assert.Equal(2m, N(row, "qty"));
        Assert.Equal(gone.ProductCode, (string)P(row, "productCode")!);

        // Lọc «Ngừng kinh doanh» cũng thấy hàng đã xóa; «Đang kinh doanh» thì không.
        var inactive = Items(D(await Reports(check, store).GetGoodsSummary(VnToday, VnToday, limit: 100,
            activeOnly: false, inactiveOnly: true)), "topByRevenue");
        Assert.Equal(gone.Id, (Guid)P(inactive.Single(), "productId")!);
        var active = Items(D(await Reports(check, store).GetGoodsSummary(VnToday, VnToday, limit: 100, activeOnly: true)),
            "topByRevenue");
        Assert.Equal(keep.Id, (Guid)P(active.Single(), "productId")!);

        // Mặc định (không truyền lọc) = tất cả hàng, gồm hàng đã ngừng kinh doanh / đã xóa.
        var byDefault = Items(D(await Reports(check, store).GetGoodsSummary(VnToday, VnToday, limit: 100)), "topByRevenue");
        Assert.Equal(40000m, byDefault.Sum(x => N(x, "revenue")));
    }

    [Fact]
    public async Task Bao_cao_chi_phi_bieu_do_ngay_va_xuat_du_phieu()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await AddExpensesAsync(store, 85);

        await using var db = Fx.NewDb();
        var screen = D(await Reports(db, store).GetExpenseSummary(VnToday, VnToday));
        Assert.Equal(85000m, N(screen, "total"));
        Assert.Equal(85m, N(screen, "count"));
        Assert.Equal(80, Items(screen, "items").Count);
        Assert.True((bool)P(screen, "itemsTruncated")!);
        // Biểu đồ theo ngày cộng trên toàn kỳ, không phải 80 phiếu mới nhất.
        var byDay = Items(screen, "byDay");
        Assert.Equal(85000m, byDay.Sum(x => N(x, "total")));
        Assert.Equal("Tiền điện", (string)P(byDay.Single(), "category")!);

        var export = D(await Reports(db, store).GetExpenseSummary(VnToday, VnToday, itemLimit: 20000));
        Assert.Equal(85, Items(export, "items").Count);
        Assert.False((bool)P(export, "itemsTruncated")!);
        Assert.Equal(85000m, Items(export, "items").Sum(x => N(x, "Amount")));
    }

    [Fact]
    public async Task So_quy_xuat_du_phieu_cua_ky()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await AddExpensesAsync(store, 85);

        await using var db = Fx.NewDb();
        var screen = D(await Reports(db, store).GetCashbookSummary(VnToday, VnToday));
        Assert.Equal(80, Items(screen, "items").Count);
        Assert.True((bool)P(screen, "itemsTruncated")!);
        Assert.Equal(85000m, N(screen, "expense"));

        var export = D(await Reports(db, store).GetCashbookSummary(VnToday, VnToday, itemLimit: 20000));
        var items = Items(export, "items");
        Assert.Equal(85, items.Count);
        Assert.False((bool)P(export, "itemsTruncated")!);
        Assert.Equal(N(export, "expense"), items.Sum(x => N(x, "Amount")));
    }

    [Fact]
    public async Task Nhap_hang_ncc_chi_co_phieu_tra_van_co_dong_theo_ncc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var supplier = new PosSupplier { Id = Guid.NewGuid(), StoreId = store, SupplierCode = "NCCTRA", Name = "NCC chỉ trả", IsActive = true };
        await using (var db = Fx.NewDb())
        {
            db.PosSuppliers.Add(supplier);
            db.PosPurchaseReturns.Add(new PosPurchaseReturn
            {
                Id = Guid.NewGuid(), StoreId = store, ReturnNo = "THN-A1", SupplierId = supplier.Id, TotalAmount = 30000,
                DiscountAmount = 5000, Status = PosPurchaseReturnStatus.Completed, ReturnDate = DateTime.UtcNow, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using var check = Fx.NewDb();
        var d = D(await Reports(check, store).GetPurchasesSummary(VnToday.AddDays(-1), VnToday));
        Assert.Equal(25000m, N(d, "returnAmount"));
        var row = Items(d, "bySupplier").Single();
        Assert.Equal(supplier.Id, (Guid?)P(row, "supplierId"));
        Assert.Equal(25000m, N(row, "returnAmount"));
        Assert.Equal(0m, N(row, "amount"));
    }
}
