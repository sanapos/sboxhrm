using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// App SBOX BOSS / Nhân Viên: so sánh chi nhánh (Tổng quan), sắp xếp menu chỉ cho quản lý / người sửa hàng hóa,
/// «doanh số & hoa hồng của tôi» chỉ trả dữ liệu của chính người gọi.
/// </summary>
[Collection("pos-pg")]
public class BossStaffAppFeatureTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static JsonElement Json(object? o) => JsonSerializer.SerializeToElement(o,
        new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase });

    // ───────────── So sánh chi nhánh (hàm thuần) ─────────────

    [Fact]
    public void Branch_compare_ranks_by_revenue_and_counts_unassigned_orders_to_headquarter()
    {
        var hq = Guid.NewGuid();
        var b2 = Guid.NewGuid();
        var o1 = Guid.NewGuid();
        var o2 = Guid.NewGuid();
        var o3 = Guid.NewGuid();
        var rows = BossBranchCompare.Build(
            [(hq, "Trụ sở"), (b2, "Chi nhánh 2")],
            hq,
            [
                new(o1, null, 100_000), // chưa gắn chi nhánh → trụ sở
                new(o2, hq, 50_000),
                new(o3, b2, 300_000),
            ],
            [new(Guid.Empty, b2, 200_000), new(Guid.Empty, null, 0)],
            new Dictionary<Guid, decimal> { [o1] = 40_000, [o3] = 100_000 });

        Assert.Equal(2, rows.Count);
        Assert.Equal(b2, rows[0].BranchId); // doanh thu cao nhất trước
        Assert.Equal(300_000, rows[0].Revenue);
        Assert.Equal(1, rows[0].OrderCount);
        Assert.Equal(200_000, rows[0].GrossProfit);
        Assert.Equal(50m, rows[0].DeltaPct); // 300k so với 200k cùng giờ hôm qua
        Assert.Equal(66.7m, rows[0].Share);

        Assert.Equal(hq, rows[1].BranchId);
        Assert.Equal(150_000, rows[1].Revenue);
        Assert.Equal(2, rows[1].OrderCount);
        Assert.Equal(110_000, rows[1].GrossProfit);
        Assert.Null(rows[1].DeltaPct); // hôm qua 0 → không so được
    }

    // ───────────── Sắp xếp menu: kiểm quyền ở máy chủ ─────────────

    [Fact]
    public async Task Waiter_cannot_sort_menu_products_or_categories()
    {
        var store = Guid.NewGuid();
        // Phục vụ không có quyền Sửa hàng hóa (không có dịch vụ quyền = không có quyền) → 403 trước khi đụng CSDL.
        var products = PosPgFixture.As(new PosProductsController(null!, null!, null!, null!), store, "Waiter");
        var r1 = await products.SortProducts(new PosProductsController.ProductSortBatchDto
        {
            Items = [new() { Id = Guid.NewGuid(), SortOrder = 1 }],
        });
        Assert.Equal(StatusCodes.Status403Forbidden, (r1.Result as ObjectResult)?.StatusCode);

        var catalog = PosPgFixture.As(new PosProductCatalogController(null!), store, "Cashier");
        var r2 = await catalog.SortCategories(new PosProductCatalogController.CatalogSortBatchDto
        {
            Items = [new() { Id = Guid.NewGuid(), SortOrder = 1 }],
        });
        Assert.Equal(StatusCodes.Status403Forbidden, (r2.Result as ObjectResult)?.StatusCode);
    }

    [Fact]
    public async Task Manager_can_sort_menu_products()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 0, 0, 20_000);
        await using var db = Fx.NewDb();
        var r = await PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store, "Manager")
            .SortProducts(new PosProductsController.ProductSortBatchDto { Items = [new() { Id = a.Id, SortOrder = 7 }] });
        Assert.IsType<OkObjectResult>(r.Result);
        await using var check = Fx.NewDb();
        Assert.Equal(7, (await check.PosProducts.FirstAsync(p => p.Id == a.Id)).SortOrder);
    }

    // ───────────── Doanh số & hoa hồng của tôi ─────────────

    static async Task<(Guid Me, Guid Other, Guid UserId)> SeedEmployeesAsync(PosPgFixture fx, Guid store, bool linkMe = true)
    {
        await using var db = fx.NewDb();
        var userId = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
        Employee E(string name, Guid? user) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, ManagerId = userId, EmployeeCode = name,
            CompanyEmail = name + "@t.vn", FirstName = name, LastName = "NV", ApplicationUserId = user, IsActive = true,
        };
        var me = E("Toi", linkMe ? userId : null);
        var other = E("Khac", null);
        db.Employees.AddRange(me, other);
        await db.SaveChangesAsync();
        return (me.Id, other.Id, userId);
    }

    static async Task<Guid> AddOrderAsync(PosPgFixture fx, Guid store, Guid? soldBy, decimal total,
        PosSaleOrderStatus status = PosSaleOrderStatus.Completed)
    {
        await using var db = fx.NewDb();
        var o = new PosSaleOrder
        {
            Id = Guid.NewGuid(), StoreId = store, OrderNo = "HD" + Guid.NewGuid().ToString("N")[..6],
            Status = status, SubTotal = total, Total = total, PaidAmount = total,
            SaleDate = DateTime.UtcNow.AddMinutes(-5), SoldByEmployeeId = soldBy, IsActive = true,
            CreatedAt = DateTime.UtcNow.AddMinutes(-5),
        };
        db.PosSaleOrders.Add(o);
        await db.SaveChangesAsync();
        return o.Id;
    }

    static async Task AddCommissionAsync(PosPgFixture fx, Guid store, Guid orderId, Guid employeeId, Guid productId,
        decimal revenue, decimal commission)
    {
        await using var db = fx.NewDb();
        db.PosSaleCommissionLines.Add(new PosSaleCommissionLine
        {
            Id = Guid.NewGuid(), StoreId = store, SaleOrderId = orderId, EmployeeId = employeeId, EmployeeName = "NV",
            ProductId = productId, ProductName = "Cắt tóc", Qty = 1, RevenueAmount = revenue,
            CommissionMode = PosCommissionMode.PercentOfLine, CommissionPercent = 10, CommissionAmount = commission,
        });
        await db.SaveChangesAsync();
    }

    [Fact]
    public async Task My_commission_returns_only_callers_sales_and_commission()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var (me, other, _) = await SeedEmployeesAsync(Fx, store);
        var svc = await Fx.AddProductAsync(store, "Cắt tóc", PosProductType.Service, 0, 0, 100_000);

        var mine1 = await AddOrderAsync(Fx, store, me, 100_000);
        var mine2 = await AddOrderAsync(Fx, store, me, 250_000);
        var theirs = await AddOrderAsync(Fx, store, other, 900_000);
        await AddOrderAsync(Fx, store, me, 70_000, PosSaleOrderStatus.Cancelled); // đơn hủy không tính
        await AddCommissionAsync(Fx, store, mine1, me, svc.Id, 100_000, 10_000);
        await AddCommissionAsync(Fx, store, mine2, me, svc.Id, 250_000, 25_000);
        await AddCommissionAsync(Fx, store, theirs, other, svc.Id, 900_000, 90_000);

        var today = DateTime.UtcNow.AddHours(7).Date;
        await using var db = Fx.NewDb();
        // Vai nhân viên (không có quyền báo cáo hoa hồng) vẫn xem được của mình.
        var d = Json(Data(await Reports(db, store).AsRole("Employee")
            .GetMyStaffCommission(today.AddDays(-1), today.AddDays(1))));

        Assert.True(d.GetProperty("linked").GetBoolean());
        Assert.Equal(me, d.GetProperty("employeeId").GetGuid());
        Assert.Equal(2, d.GetProperty("orderCount").GetInt32());
        Assert.Equal(350_000m, d.GetProperty("revenue").GetDecimal());
        Assert.Equal(35_000m, d.GetProperty("commission").GetDecimal());
        var byProduct = d.GetProperty("byProduct");
        Assert.Equal(1, byProduct.GetArrayLength());
        Assert.Equal(35_000m, byProduct[0].GetProperty("commission").GetDecimal());
    }

    [Fact]
    public async Task My_commission_for_account_without_employee_profile_says_not_linked()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var (_, other, _) = await SeedEmployeesAsync(Fx, store, linkMe: false);
        await AddOrderAsync(Fx, store, other, 500_000);

        await using var db = Fx.NewDb();
        var d = Json(Data(await Reports(db, store).AsRole("Employee").GetMyStaffCommission(null, null)));
        Assert.False(d.GetProperty("linked").GetBoolean());
        Assert.Equal(PosReportsController.MyCommissionNotLinkedMessage, d.GetProperty("message").GetString());
    }
}

/// <summary>Đổi vai trò của controller đã gắn người dùng (giữ cửa hàng / mã người dùng).</summary>
internal static class ControllerRoleExtensions
{
    public static T AsRole<T>(this T controller, string role) where T : ControllerBase
    {
        var identity = (System.Security.Claims.ClaimsIdentity)controller.User.Identity!;
        foreach (var c in identity.FindAll(System.Security.Claims.ClaimTypes.Role).ToList()) identity.RemoveClaim(c);
        identity.AddClaim(new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, role));
        return controller;
    }
}

/// <summary>Nhân viên xác nhận / khiếu nại phiếu lương của chính mình (CSDL trong bộ nhớ).</summary>
public class PayslipFeedbackTests
{
    static ZKTecoDbContext NewDb(string name) => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseInMemoryDatabase(name)
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .Options);

    static readonly Guid Store = Guid.NewGuid();

    static async Task<(string Db, Guid Payslip, Guid OtherPayslip, Guid User, Guid Owner, Guid Waiter)> SeedAsync(
        PayslipStatus status = PayslipStatus.Approved)
    {
        var name = Guid.NewGuid().ToString();
        await using var db = NewDb(name);
        var user = Guid.NewGuid();
        var owner = Guid.NewGuid();
        var waiter = Guid.NewGuid();
        ApplicationUser U(Guid id, string role) => new()
        {
            Id = id, StoreId = Store, Role = role, IsActive = true, UserName = id.ToString("N"), Email = id.ToString("N") + "@t.vn",
            FirstName = role, LastName = "Test",
        };
        db.Users.AddRange(U(user, "Employee"), U(owner, "Admin"), U(waiter, "Waiter"));
        var me = new Employee
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeCode = "NV1", FirstName = "An", LastName = "Nguyễn",
            ApplicationUserId = user,
        };
        var other = new Employee { Id = Guid.NewGuid(), StoreId = Store, EmployeeCode = "NV2", FirstName = "Bình", LastName = "Trần" };
        Payslip P(Employee e, Guid? u) => new()
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeId = e.Id, EmployeeUserId = u, SalaryProfileId = Guid.NewGuid(),
            Year = 2026, Month = 11, PeriodStart = new DateTime(2026, 11, 1), PeriodEnd = new DateTime(2026, 11, 30),
            NetSalary = 8_000_000, GrossSalary = 8_000_000, Status = status, Currency = "VND",
        };
        var mine = P(me, user);
        var theirs = P(other, null);
        db.Employees.AddRange(me, other);
        db.Payslips.AddRange(mine, theirs);
        await db.SaveChangesAsync();
        return (name, mine.Id, theirs.Id, user, owner, waiter);
    }

    [Fact]
    public async Task Employee_confirms_own_payslip()
    {
        var s = await SeedAsync();
        await using (var db = NewDb(s.Db))
        {
            var r = await PayslipFeedbackHelper.ApplyAsync(db, Store, s.User, s.Payslip, false, null);
            Assert.True(r.Ok, r.Error);
        }
        await using var check = NewDb(s.Db);
        var p = await check.Payslips.SingleAsync(x => x.Id == s.Payslip);
        Assert.Equal(PayslipFeedbackHelper.Confirmed, p.EmployeeFeedbackStatus);
        Assert.NotNull(p.EmployeeFeedbackAt);
    }

    [Fact]
    public async Task Employee_cannot_touch_someone_elses_payslip()
    {
        var s = await SeedAsync();
        await using var db = NewDb(s.Db);
        var r = await PayslipFeedbackHelper.ApplyAsync(db, Store, s.User, s.OtherPayslip, true, "Thiếu ngày công");
        Assert.False(r.Ok);
        var other = await db.Payslips.SingleAsync(x => x.Id == s.OtherPayslip);
        Assert.Equal(PayslipFeedbackHelper.None, other.EmployeeFeedbackStatus);
        // Cửa hàng khác cũng không thấy.
        Assert.False((await PayslipFeedbackHelper.ApplyAsync(db, Guid.NewGuid(), s.User, s.Payslip, false, null)).Ok);
    }

    [Fact]
    public async Task Dispute_needs_reason_and_only_once_and_notifies_payroll_viewers()
    {
        var s = await SeedAsync();
        await using var db = NewDb(s.Db);
        Assert.False((await PayslipFeedbackHelper.ApplyAsync(db, Store, s.User, s.Payslip, true, "ít")).Ok);

        var r = await PayslipFeedbackHelper.ApplyAsync(db, Store, s.User, s.Payslip, true, "Thiếu 2 ngày công tuần 3");
        Assert.True(r.Ok, r.Error);
        Assert.Equal(PayslipFeedbackHelper.Disputed, r.Payslip!.EmployeeFeedbackStatus);
        Assert.Equal("Thiếu 2 ngày công tuần 3", r.Payslip.EmployeeFeedbackNote);

        Assert.False((await PayslipFeedbackHelper.ApplyAsync(db, Store, s.User, s.Payslip, true, "Khiếu nại lần hai")).Ok);

        // Không có dịch vụ quyền: chỉ chủ / giám đốc nhận; phục vụ và chính người khiếu nại không nhận.
        var to = await PayslipFeedbackHelper.RecipientsAsync(db, null, Store, r.Payslip, s.User);
        Assert.Equal([s.Owner], to);
    }

    [Fact]
    public async Task Draft_payslip_cannot_be_confirmed()
    {
        var s = await SeedAsync(PayslipStatus.Draft);
        await using var db = NewDb(s.Db);
        Assert.False((await PayslipFeedbackHelper.ApplyAsync(db, Store, s.User, s.Payslip, false, null)).Ok);
    }
}
