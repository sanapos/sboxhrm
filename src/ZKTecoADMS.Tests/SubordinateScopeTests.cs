using System.Reflection;
using System.Security.Claims;
using System.Text.Json;
using MediatR;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Employees;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.Employees.GetEmployees;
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
        services.AddSingleton(db);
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

    /// <summary>Giữ lại câu hỏi mà controller gửi đi (không cần chạy phần xử lý phía sau).</summary>
    public class CapturingMediator : DispatchProxy
    {
        public object? Request;
        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            Request = args![0];
            return Task.FromResult(AppResponse<PagedResult<EmployeeDto>>.Success(new PagedResult<EmployeeDto>()));
        }
    }

    /// <summary>
    /// Quản lý chi nhánh có cấp dưới: danh bạ là cả chi nhánh, còn báo cáo công chỉ mình + cấp dưới. Trước đây báo cáo lấy
    /// danh bạ → người ngoài phạm vi (không có lượt chấm trong báo cáo) bị đếm «vắng» cả kỳ.
    /// </summary>
    [Theory]
    [InlineData(false, new[] { "An", "Binh", "Head" })]
    [InlineData(true, new[] { "An", "Head" })]
    public async Task Danh_sach_nhan_vien_cua_bao_cao_cong_theo_pham_vi_quan_ly(bool attendanceScope, string[] expected)
    {
        await using var db = await SeedAsync();
        var hq = Guid.NewGuid();
        var mediator = DispatchProxy.Create<IMediator, CapturingMediator>();
        var ctl = As(new EmployeesController(mediator, new DataScopeService(db), db, null!, null!), db, HeadUser, nameof(Roles.Manager));
        var services = new ServiceCollection();
        services.AddSingleton(db);
        services.AddSingleton<IDataScopeService>(new DataScopeService(db));
        services.AddSingleton<IBranchContext>(new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = hq, AllowedBranchIds = [hq] });
        ctl.HttpContext.RequestServices = services.BuildServiceProvider();

        await ctl.GetEmployees(new PaginationRequest(), null, null, null, null, attendanceScope: attendanceScope);
        var ids = ((GetEmployeesQuery)((CapturingMediator)(object)mediator).Request!).SubordinateEmployeeIds!;
        Assert.Equal(expected, db.Employees.Where(e => ids.Contains(e.Id)).Select(e => e.FirstName).OrderBy(x => x).ToArray());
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

    /// <summary>Đơn / phiếu tạo hộ nhân viên không có tài khoản mang tài khoản người tạo — phải hiện tên nhân viên.</summary>
    [Fact]
    public async Task Viec_tao_ho_hien_dung_nhan_vien_va_dung_pham_vi()
    {
        await using var db = await SeedAsync();
        var emp = new Employee
        {
            Id = Guid.NewGuid(), StoreId = Store, DepartmentId = DeptB, FirstName = "Chi", LastName = "", EmployeeCode = "Chi",
            WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
        };
        db.Employees.Add(emp);
        // Trưởng phòng A tạo hộ người phòng B (không có tài khoản).
        db.Leaves.Add(new Leave
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeUserId = HeadUser, EmployeeId = emp.Id, ManagerId = Guid.NewGuid(), Reason = "x",
            StartDate = DateTime.UtcNow.Date, EndDate = DateTime.UtcNow.Date, Status = LeaveStatus.Pending, IsActive = true,
        });
        db.AttendanceCorrectionRequests.Add(new AttendanceCorrectionRequest
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeUserId = HeadUser, EmployeeCode = "Chi", EmployeeName = "Chi", Reason = "x",
            NewDate = DateTime.UtcNow.Date, NewTime = new TimeSpan(8, 0, 0), IsActive = true,
        });
        AdvanceRequest Adv(Guid empId, Guid user) => new()
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeId = empId, EmployeeUserId = user, Amount = 100000, Reason = "x",
            Status = AdvanceRequestStatus.Pending, IsActive = true,
        };
        db.AdvanceRequests.AddRange(Adv(AEmp, AUser), Adv(BEmp, BUser));
        // Chấm công điện thoại: bản lưu mã nhân viên, bản lưu Id tài khoản.
        MobileAttendanceRecord Mob(string key) => new()
        {
            Id = Guid.NewGuid(), StoreId = Store, OdooEmployeeId = key, EmployeeName = key, PunchTime = DateTime.UtcNow, Status = "pending", IsActive = true,
        };
        db.MobileAttendanceRecords.AddRange(Mob("An"), Mob(AUser.ToString()), Mob("Binh"));
        await db.SaveChangesAsync();

        var admin = InboxPeople(await As(new BossController(db), db, HeadUser, "Admin").Inbox(default));
        Assert.Contains("leave:Chi", admin);
        Assert.Contains("correction:Chi", admin);
        Assert.DoesNotContain(InboxPeople(await As(new BossController(db), db, HeadUser, "DepartmentHead").Inbox(default)), x => x.EndsWith(":Chi"));

        async Task<Dictionary<string, int>> Todo(string role) =>
            ((AppResponse<List<OverviewController.TodoItem>>)((OkObjectResult)(await As(new OverviewController(db), db, HeadUser, role).Todos(default)).Result!).Value!)
            .Data!.ToDictionary(x => x.Key, x => x.Count);
        var (all, head) = (await Todo("Admin"), await Todo("DepartmentHead"));
        Assert.Equal((3, 1), (all["leave"], all["correction"]));
        Assert.Equal((1, 0), (head["leave"], head["correction"])); // chỉ đơn của An
        Assert.Equal((2, 3), (all["advance"], all["mobileAttendance"]));
        Assert.Equal((1, 2), (head["advance"], head["mobileAttendance"]));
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
