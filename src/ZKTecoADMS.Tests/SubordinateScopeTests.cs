using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Chốt 14/12/2026: Quản lý / Trưởng phòng chỉ thấy phiếu lương và việc chờ duyệt (ứng lương, phạt…) của nhân viên
/// CẤP DƯỚI; Admin / Kế toán thấy cả cửa hàng. Bỏ tick quyền là chặn thật (không suy từ quyền Bán).
/// </summary>
public class SubordinateScopeTests
{
    static readonly Guid Store = Guid.NewGuid();
    static readonly Guid DeptA = Guid.NewGuid(), DeptB = Guid.NewGuid();
    static readonly Guid HeadUser = Guid.NewGuid(), HeadEmp = Guid.NewGuid();
    static readonly Guid AUser = Guid.NewGuid(), AEmp = Guid.NewGuid();
    static readonly Guid BUser = Guid.NewGuid(), BEmp = Guid.NewGuid();

    static async Task<ZKTecoDbContext> SeedAsync()
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);
        db.Departments.AddRange(
            new Department { Id = DeptA, StoreId = Store, Name = "Bếp", Code = "A", ManagerId = HeadEmp, IsActive = true },
            new Department { Id = DeptB, StoreId = Store, Name = "Phục vụ", Code = "B", IsActive = true });
        foreach (var (u, n) in new[] { (HeadUser, "Head"), (AUser, "An"), (BUser, "Binh") })
            db.Users.Add(new ApplicationUser { Id = u, StoreId = Store, UserName = n, Email = n + "@t.vn", FirstName = n, LastName = "" });
        Employee Emp(Guid id, Guid user, Guid dept, string name) => new()
        {
            Id = id, StoreId = Store, ApplicationUserId = user, DepartmentId = dept, FirstName = name, LastName = "",
            EmployeeCode = name, WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
        };
        db.Employees.AddRange(Emp(HeadEmp, HeadUser, DeptA, "Head"), Emp(AEmp, AUser, DeptA, "An"), Emp(BEmp, BUser, DeptB, "Binh"));
        Leave L(Guid user, Guid emp) => new()
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeUserId = user, EmployeeId = emp, ManagerId = Guid.NewGuid(), Reason = "x",
            StartDate = DateTime.UtcNow.Date, EndDate = DateTime.UtcNow.Date, Status = LeaveStatus.Pending, IsActive = true,
        };
        db.Leaves.AddRange(L(AUser, AEmp), L(BUser, BEmp));
        PenaltyTicket P(Guid emp) => new()
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeId = emp, TicketCode = "PP-" + emp.ToString("N")[..6], Amount = 50000,
            ViolationDate = DateTime.UtcNow.Date, Status = PenaltyTicketStatus.Pending, IsActive = true,
        };
        db.PenaltyTickets.AddRange(P(AEmp), P(BEmp));
        await db.SaveChangesAsync();
        return db;
    }

    static T As<T>(T controller, ZKTecoDbContext db, Guid user, string role) where T : ControllerBase
    {
        var services = new ServiceCollection();
        services.AddSingleton<IDataScopeService>(new DataScopeService(db));
        controller.ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                RequestServices = services.BuildServiceProvider(),
                User = new ClaimsPrincipal(new ClaimsIdentity(
                [
                    new Claim(ClaimTypeNames.StoreId, Store.ToString()),
                    new Claim("id", user.ToString()),
                    new Claim(ClaimTypes.Role, role),
                ], "test")),
            },
        };
        return controller;
    }

    static List<string> InboxPeople(ActionResult<AppResponse<object>> r)
    {
        var ok = Assert.IsType<OkObjectResult>(r.Result);
        var json = JsonSerializer.SerializeToElement(((AppResponse<object>)ok.Value!).Data);
        return json.GetProperty("items").EnumerateArray()
            .Select(i => $"{i.GetProperty("Kind").GetString()}:{i.GetProperty("Person").GetString()}")
            .OrderBy(x => x).ToList();
    }

    [Fact]
    public async Task Hop_can_duyet_truong_phong_chi_thay_cap_duoi()
    {
        await using var db = await SeedAsync();
        var head = InboxPeople(await As(new BossController(db), db, HeadUser, "DepartmentHead").Inbox(default));
        Assert.Equal(["leave:An", "penalty:An"], head);

        var admin = InboxPeople(await As(new BossController(db), db, HeadUser, "Admin").Inbox(default));
        Assert.Equal(["leave:An", "leave:Binh", "penalty:An", "penalty:Binh"], admin);
    }

    sealed class Probe : AuthenticatedControllerBase
    {
        public Task<HashSet<Guid>?> Visible() => PayslipVisibleUserIdsAsync();
    }

    [Fact]
    public async Task Phieu_luong_truong_phong_chi_cua_minh_va_cap_duoi()
    {
        await using var db = await SeedAsync();
        var head = await As(new Probe(), db, HeadUser, "DepartmentHead").Visible();
        Assert.NotNull(head);
        Assert.Equal(new[] { HeadUser, AUser }.OrderBy(x => x), head!.OrderBy(x => x));

        Assert.Null(await As(new Probe(), db, HeadUser, "Accountant").Visible());
        Assert.Equal([BUser], (await As(new Probe(), db, BUser, "Cashier").Visible())!);

        // Phiếu lương nhân viên phòng khác → 403 trước khi đọc dữ liệu.
        var ctl = As(new PayslipsController(null!), db, HeadUser, "DepartmentHead");
        Assert.IsType<ForbidResult>((await ctl.GetEmployeePayslips(BUser)).Result);
    }

    static Dictionary<string, ModulePermissionDto> Map(params string[] viewModules) =>
        viewModules.ToDictionary(m => m, m => new ModulePermissionDto
        {
            Module = m, CanView = true, CanCreate = true, CanEdit = true, CanApprove = true,
        });

    [Theory]
    [InlineData("PosCustomers", ModulePermissionAction.View)]
    [InlineData("PosWarranty", ModulePermissionAction.View)]
    [InlineData("PosCashierShift", ModulePermissionAction.View)]
    [InlineData("PosSaleReturns", ModulePermissionAction.View)]
    [InlineData("PosSaleReturns", ModulePermissionAction.Approve)]
    public void Bo_tick_quyen_con_la_chan_that_du_co_quyen_ban(string module, ModulePermissionAction action) =>
        Assert.False(ModulePermissionImplicitGrants.TryGrant(module, action, Map("PosSell")));

    [Fact]
    public void Ban_hang_van_xem_duoc_hang_hoa_va_mau_in()
    {
        Assert.True(ModulePermissionImplicitGrants.TryGrant("PosProducts", ModulePermissionAction.View, Map("PosSell")));
        Assert.True(ModulePermissionImplicitGrants.TryGrant("PosPrintTemplates", ModulePermissionAction.View, Map("PosSell")));
    }
}
