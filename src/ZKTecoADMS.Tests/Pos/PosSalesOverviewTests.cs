using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Trang Tổng quan: số bán hàng một lần gọi (kỳ, cùng giờ, chưa thu), «hàng đã hết» và trang tổng của đại lý.</summary>
[Collection("pos-pg")]
public class PosSalesOverviewTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static DateTime D(string s) => DateTime.Parse(s);

    [Theory]
    [InlineData("today", "2026-12-27", "2026-12-27", "2026-12-27", "2026-12-26", "2026-12-26", true)]
    [InlineData(null, "2026-12-27", "2026-12-27", "2026-12-27", "2026-12-26", "2026-12-26", true)]
    [InlineData("yesterday", "2026-12-27", "2026-12-26", "2026-12-26", "2026-12-25", "2026-12-25", false)]
    [InlineData("last7", "2026-12-27", "2026-12-21", "2026-12-27", "2026-12-14", "2026-12-20", true)]
    [InlineData("last30", "2026-12-27", "2026-11-28", "2026-12-27", "2026-10-29", "2026-11-27", true)]
    [InlineData("thisMonth", "2026-12-27", "2026-12-01", "2026-12-27", "2026-11-01", "2026-11-27", true)]
    [InlineData("thisMonth", "2026-03-31", "2026-03-01", "2026-03-31", "2026-02-01", "2026-02-28", false)] // tháng trước ngắn hơn
    [InlineData("lastMonth", "2026-01-15", "2025-12-01", "2025-12-31", "2025-11-01", "2025-11-30", false)]
    public void Ky_va_ky_so_sanh(string? period, string today, string from, string to, string prevFrom, string prevTo, bool sameTime) =>
        Assert.Equal(new PosReportsController.OverviewRange(D(from), D(to), D(prevFrom), D(prevTo), sameTime),
            PosReportsController.ResolveOverviewRange(period, D(today)));

    static JsonElement Json(ActionResult<AppResponse<object>> r) =>
        JsonSerializer.SerializeToElement(Data(r), new JsonSerializerOptions(JsonSerializerDefaults.Web));

    [Fact]
    public async Task Chua_thu_tinh_tung_don_va_so_cung_gio_hom_qua()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 1000, 40000, 100000);
        var now = DateTime.UtcNow;
        PosSaleOrder O(DateTime at, decimal total, decimal paid, decimal ship = 0) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, OrderNo = "OV" + Guid.NewGuid().ToString("N")[..8], Status = PosSaleOrderStatus.Completed,
            SaleDate = at, SubTotal = total, Total = total, PaidAmount = paid, DeliveryFee = ship, PaymentMethod = "Tiền mặt", IsActive = true,
        };
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrders.AddRange(
                O(now, 300000, 300000),
                O(now, 100000, 0),             // nợ 100.000
                O(now, 50000, 50000, ship: 20000), // còn thiếu phí giao 20.000
                O(now, 200000, 300000),        // đơn đã trả bớt hàng: tiền thu nhiều hơn, KHÔNG được bù cho đơn nợ
                O(now.AddDays(-1).AddMinutes(-2), 80000, 80000), // hôm qua, trước giờ này
                O(now.AddDays(-1).AddMinutes(2), 900000, 900000)); // hôm qua, sau giờ này
            await db.SaveChangesAsync();
        }
        await using var db2 = Fx.NewDb();
        var d = Json(await Reports(db2, store).GetSalesOverview("today"));
        var cur = d.GetProperty("current");
        Assert.Equal(650000, cur.GetProperty("totalRevenue").GetDecimal());
        Assert.Equal(4, cur.GetProperty("orderCount").GetInt32());
        Assert.Equal((120000m, 2), (cur.GetProperty("unpaid").GetDecimal(), cur.GetProperty("unpaidCount").GetInt32()));
        Assert.True(d.GetProperty("sameTime").GetBoolean());

        // Trong 2 phút quanh 0 giờ VN đơn «hôm qua» rơi sang ngày khác — bỏ phần so sánh, không làm test hỏng theo giờ.
        var vn = VnTimeHelper.UtcToVn(now);
        if (vn.TimeOfDay > TimeSpan.FromMinutes(3) && vn.TimeOfDay < new TimeSpan(23, 57, 0))
            Assert.Equal((80000m, 1), (d.GetProperty("previous").GetProperty("totalRevenue").GetDecimal(),
                d.GetProperty("previous").GetProperty("orderCount").GetInt32()));

        var days = d.GetProperty("days").EnumerateArray().ToList();
        Assert.Equal(7, days.Count); // ngày không bán vẫn có dòng 0
        Assert.Equal(d.GetProperty("businessDate").GetString(), days[^1].GetProperty("date").GetString());
        Assert.Equal(650000, days[^1].GetProperty("revenue").GetDecimal());

        // Kỳ 7 ngày: tổng các cột đúng bằng doanh thu của kỳ.
        await using var db3 = Fx.NewDb();
        var week = Json(await Reports(db3, store).GetSalesOverview("last7"));
        Assert.Equal(week.GetProperty("current").GetProperty("totalRevenue").GetDecimal(),
            week.GetProperty("days").EnumerateArray().Sum(x => x.GetProperty("revenue").GetDecimal()));
        _ = p;
    }

    [Fact]
    public async Task Hang_het_khong_dem_mon_dinh_luong_dich_vu_topping_tat_ton()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var beef = await Fx.AddProductAsync(store, "Thịt bò", PosProductType.Material, 5, 0, 0);
        var pho = await Fx.AddProductAsync(store, "Phở bò", PosProductType.Goods, 0, 0, 50000);
        await AddRecipeLineAsync(store, pho.Id, beef.Id, 0.1m);
        await Fx.AddProductAsync(store, "Phí giữ xe", PosProductType.Service, 0, 0, 5000);
        await Fx.AddProductAsync(store, "Thêm hành", PosProductType.Topping, 0, 0, 5000, x => x.ToppingTrackStock = false);
        await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, 0, 0, 10000);           // hết thật
        await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 3, 0, 20000, x => x.MinStockQty = 3); // dưới tối thiểu
        await using var db = Fx.NewDb();
        var q = db.PosProducts.Where(x => x.StoreId == store && x.Deleted == null);
        Assert.Equal(["Nước suối"], await PosStockAlertHelper.OutOfStock(db, q).Select(x => x.Name).ToListAsync());
        Assert.Equal(["Bia"], await PosStockAlertHelper.LowStock(db, q).Select(x => x.Name).ToListAsync());

        // Số ở Tổng quan = số ở trang tổng của đại lý.
        var todos = Data(await PosPgFixture.As(new OverviewController(db), store).Todos(default)).ToDictionary(x => x.Key, x => x.Count);
        Assert.Equal((1, 1), (todos["outOfStock"], todos["lowStock"]));
    }

    [Fact]
    public async Task Trang_dai_ly_dem_don_som_vao_dung_ngay_viet_nam()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        PosSaleOrder O(DateTime atUtc, decimal total) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, OrderNo = "DL" + Guid.NewGuid().ToString("N")[..8], Status = PosSaleOrderStatus.Completed,
            SaleDate = atUtc, SubTotal = total, Total = total, PaidAmount = total, PaymentMethod = "Tiền mặt", IsActive = true,
        };
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrders.AddRange(
                O(DateTime.SpecifyKind(D("2026-12-26T23:30:00"), DateTimeKind.Utc), 100000), // 6 giờ 30 sáng 27/12
                O(DateTime.SpecifyKind(D("2026-12-26T16:30:00"), DateTimeKind.Utc), 70000));  // 23 giờ 30 ngày 26/12
            await db.SaveChangesAsync();
        }
        await using var db2 = Fx.NewDb();
        // Xem lúc 6 giờ 45 sáng 27/12.
        var r = await PosOverviewQuery.BuildAsync(db2, DateTime.SpecifyKind(D("2026-12-26T23:45:00"), DateTimeKind.Utc),
            DateTime.SpecifyKind(D("2026-12-26"), DateTimeKind.Utc), DateTime.SpecifyKind(D("2026-12-27"), DateTimeKind.Utc), [store]);
        var j = JsonSerializer.SerializeToElement(r, new JsonSerializerOptions(JsonSerializerDefaults.Web));
        Assert.Contains("100000", j.GetRawText());
        Assert.Equal((100000m, 70000m), (r.TodayRevenue, r.PeriodRevenue));
    }
}
