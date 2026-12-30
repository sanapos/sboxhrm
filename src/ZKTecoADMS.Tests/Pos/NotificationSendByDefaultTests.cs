using System.Reflection;
using MediatR;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Commands.Notifications;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Notifications;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Quản lý và Giám đốc gửi được thông báo cho nhân viên mà không phải chờ chủ cửa hàng đánh dấu: cửa hàng mới, vai trò chưa có
/// dòng quyền, và cửa hàng đang dùng (bật một lần). Vai trò khác giữ nguyên; chủ bỏ đánh dấu thì không tự bật lại.
/// </summary>
[Collection("pos-pg")]
public class NotificationSendByDefaultTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static readonly string[] StoreRoles =
        ["Director", "Manager", "DepartmentHead", "Accountant", "Cashier", "Waiter", "Kitchen", "Employee", "User"];

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    static EfRepository<T> Repo<T>(ZKTecoDbContext db) where T : Entity<Guid> =>
        new(db, NullLogger<EfRepository<T>>.Instance, new NoTenant());

    async Task<bool> MayAsync(Guid store, string role, string module, ModulePermissionAction action)
    {
        await using var db = Fx.NewDb();
        return await new ModulePermissionService(db, new MemoryCache(new MemoryCacheOptions()))
            .HasPermissionAsync(Guid.NewGuid(), role, store, module, action);
    }

    /// <summary>Vai trò của cửa hàng được máy chủ cho gửi thông báo.</summary>
    async Task<List<string>> SendersAsync(Guid store, params string[] titles)
    {
        var senders = new List<string>();
        foreach (var role in StoreRoles.Concat(titles))
            if (await MayAsync(store, role, "Notification", ModulePermissionAction.Create)) senders.Add(role);
        return senders;
    }

    /// <summary>Dòng quyền Thông báo như cửa hàng đang dùng: chỉ xem (hoặc chủ đã bỏ cả xem).</summary>
    async Task AddRowsAsync(Guid? store, bool canView, params string[] roles)
    {
        await using var db = Fx.NewDb();
        foreach (var module in new[] { "Notification", "Communication" })
        {
            var id = await db.Permissions.Where(p => p.Module == module).Select(p => p.Id).SingleAsync();
            db.RolePermissions.AddRange(roles.Select(r => new RolePermission
            {
                Id = Guid.NewGuid(), StoreId = store, RoleName = r, RoleDisplayName = r, PermissionId = id, CanView = canView, IsActive = true,
            }));
        }
        await db.SaveChangesAsync();
    }

    /// <summary>Đưa về lúc máy chủ chưa chạy lần bổ sung nào.</summary>
    async Task ForgetRunAsync()
    {
        await RunAsync();
        await using var db = Fx.NewDb();
        await db.Database.ExecuteSqlRawAsync(@"DELETE FROM ""SboxDataMigrations"" WHERE ""Id"" = {0}", NotificationSendBackfill.MigrationId);
    }

    async Task<int> RunAsync()
    {
        await using var db = Fx.NewDb();
        return await NotificationSendBackfill.RunAsync(db, NullLogger.Instance);
    }

    [Theory]
    [InlineData("Attendance", "Leave")] // gói nhân sự
    [InlineData("PosSell", "PosProducts")] // gói bán hàng
    [InlineData("Attendance", "PosSell")] // cả hai
    public async Task Cua_hang_moi_quan_ly_va_giam_doc_gui_duoc_ngay(string first, string second)
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await using (var db = Fx.NewDb())
            Assert.True(await StoreDefaultSetupSeeder.SeedRolePermissionsIfEmptyAsync(
                Repo<Permission>(db), Repo<RolePermission>(db), store, allowedModules: [first, second]));

        Assert.Equal(["Director", "Manager"], await SendersAsync(store));
        Assert.True(await MayAsync(store, "Cashier", "Notification", ModulePermissionAction.View)); // vẫn đọc được thông báo của mình
    }

    [Theory]
    [InlineData("Manager", true)]
    [InlineData("Director", true)]
    [InlineData("DepartmentHead", false)]
    [InlineData("Cashier", false)]
    public async Task Vai_tro_chua_co_dong_quyen_lay_theo_mau_moi(string role, bool maySend)
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await using (var db = Fx.NewDb())
        {
            var mine = Data(await DepartmentHeadScopePgTests.As(
                new MyPermissionsController(db, NullLogger<MyPermissionsController>.Instance), db, store, Guid.NewGuid(), role).GetMyEffectivePermissions());
            Assert.Equal(maySend, mine.Single(p => p.Module == "Notification").CanCreate); // app hiện / ẩn nút theo đây
        }
        Assert.Equal(maySend, await MayAsync(store, role, "Notification", ModulePermissionAction.Create)); // máy chủ chặn theo đây
    }

    [Fact]
    public async Task Cua_hang_dang_dung_bat_cho_quan_ly_va_giam_doc_thoi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var hidden = await Fx.NewStoreAsync();
        await AddRowsAsync(store, canView: true, [.. StoreRoles, "ThuQuy"]); // «ThuQuy» = chức danh cửa hàng tự đặt
        await AddRowsAsync(hidden, canView: false, "Manager", "Director"); // chủ đã bỏ cả «Xem»
        await ForgetRunAsync();
        await using (var db = Fx.NewDb()) // ForgetRunAsync vừa chạy một lượt — trả hai cửa hàng về như cũ
            await db.RolePermissions.Where(r => r.StoreId == store || r.StoreId == hidden)
                .ExecuteUpdateAsync(s => s.SetProperty(r => r.CanCreate, false));
        Assert.Empty(await SendersAsync(store, "ThuQuy"));

        Assert.True(await RunAsync() >= 2);

        Assert.Equal(["Director", "Manager"], await SendersAsync(store, "ThuQuy"));
        Assert.Empty(await SendersAsync(hidden));
        // Chức năng khác của Quản lý không đổi, quyền khác của dòng Thông báo cũng không.
        Assert.False(await MayAsync(store, "Manager", "Communication", ModulePermissionAction.Create));
        Assert.False(await MayAsync(store, "Manager", "Notification", ModulePermissionAction.Edit));
        Assert.False(await MayAsync(store, "Manager", "Notification", ModulePermissionAction.Approve));
    }

    /// <summary>Cửa hàng không có dòng riêng thì dùng dòng chung của hệ thống (StoreId trống) — cũng phải bật.</summary>
    [Fact]
    public async Task Dong_quyen_dung_chung_cung_duoc_bat()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await ForgetRunAsync();
        await AddRowsAsync(null, canView: true, "Manager", "Cashier");
        try
        {
            Assert.Empty(await SendersAsync(store));
            await RunAsync();
            Assert.Equal(["Manager"], await SendersAsync(store));
        }
        finally
        {
            await using var db = Fx.NewDb();
            await db.RolePermissions.Where(r => r.StoreId == null).ExecuteDeleteAsync(); // bài khác dùng chung CSDL này
        }
    }

    [Fact]
    public async Task Chu_bo_danh_dau_thi_may_chu_khoi_dong_lai_khong_bat_len()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await ForgetRunAsync();
        await AddRowsAsync(store, canView: true, "Manager", "Director");
        await RunAsync();
        Assert.Equal(["Director", "Manager"], await SendersAsync(store));

        await using (var db = Fx.NewDb())
            await db.RolePermissions.Where(r => r.StoreId == store && r.RoleName == "Manager" && r.Permission.Module == "Notification")
                .ExecuteUpdateAsync(s => s.SetProperty(r => r.CanCreate, false));

        Assert.Equal(0, await RunAsync());
        Assert.Equal(["Director"], await SendersAsync(store));
    }

    /// <summary>Nhiều máy chủ cùng khởi động: chỉ một máy bật, không máy nào báo lỗi.</summary>
    [Fact]
    public async Task Nhieu_may_chu_khoi_dong_cung_luc_chi_mot_may_bat()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await ForgetRunAsync();
        await AddRowsAsync(store, canView: true, "Manager");

        var runs = await Task.WhenAll(Enumerable.Range(0, 6).Select(_ => RunAsync()));

        Assert.Single(runs, n => n > 0);
        Assert.Equal(["Manager"], await SendersAsync(store));
    }

    // ── Quản lý chi nhánh không gửi ra ngoài chi nhánh mình ────────────────

    public class CapturingMediator : DispatchProxy
    {
        public readonly List<object> Sent = [];

        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            Sent.Add(args![0]!);
            return args[0] is BulkCreateNotificationsCommand
                ? Task.FromResult(AppResponse<List<NotificationDto>>.Success([]))
                : Task.FromResult(AppResponse<NotificationDto>.Success(new NotificationDto()));
        }
    }

    sealed record Branches(Guid Store, Guid Hq, Guid A, Guid InA, Guid InB, Guid Unassigned);

    async Task<Branches> TwoBranchesAsync()
    {
        var store = await Fx.NewStoreAsync();
        Guid hq = Guid.NewGuid(), a = Guid.NewGuid(), b = Guid.NewGuid();
        await using var db = Fx.NewDb();
        var owner = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
        Branch Br(Guid id, string code, bool main = false) =>
            new() { Id = id, StoreId = store, Code = code, Name = code, IsHeadquarter = main, IsActive = true };
        db.AddRange(Br(hq, "HQ", true), Br(a, "CNA"), Br(b, "CNB"));
        async Task<Guid> StaffAsync(string code, Guid? branch)
        {
            var user = Guid.NewGuid();
            db.Users.Add(new ApplicationUser
            {
                Id = user, StoreId = store, UserName = user.ToString("N")[..12], Email = user.ToString("N")[..12] + "@t.vn", FirstName = code, LastName = "",
            });
            db.Employees.Add(new Employee
            {
                Id = Guid.NewGuid(), StoreId = store, BranchId = branch, ApplicationUserId = user, ManagerId = owner, FirstName = code, LastName = "",
                EmployeeCode = code, CompanyEmail = code + "@t.vn", WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
            });
            await db.SaveChangesAsync();
            return user;
        }
        return new Branches(store, hq, a, await StaffAsync("NVA", a), await StaffAsync("NVB", b), await StaffAsync("NVTS", null));
    }

    async Task<(bool Ok, string? Message, List<object> Sent)> CallAsync<T>(
        Branches w, Guid[]? allowed, Func<NotificationsController, Task<ActionResult<AppResponse<T>>>> call)
    {
        await using var db = Fx.NewDb();
        var mediator = DispatchProxy.Create<IMediator, CapturingMediator>();
        var controller = DepartmentHeadScopePgTests.As(
            new NotificationsController(mediator, db, null!, null!, NullLogger<NotificationsController>.Instance), db, w.Store, Guid.NewGuid(),
            allowed == null ? "Admin" : "Manager",
            new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = w.Hq, AllowedBranchIds = allowed });
        var res = (AppResponse<T>)((ObjectResult)(await call(controller)).Result!).Value!;
        return (res.IsSuccess, res.Message, ((CapturingMediator)(object)mediator).Sent);
    }

    [Fact]
    public async Task Quan_ly_chi_nhanh_chi_gui_cho_nhan_vien_chi_nhanh_minh()
    {
        if (NoDb) return;
        var w = await TwoBranchesAsync();
        Task<(bool Ok, string? Message, List<object> Sent)> One(Guid[]? allowed, Guid to) => CallAsync(
            w, allowed, c => c.CreateNotification(new CreateNotificationDto { TargetUserId = to, Title = "T", Message = "M" }));
        Task<(bool Ok, string? Message, List<object> Sent)> Many(Guid[]? allowed, params Guid[] to) => CallAsync(
            w, allowed, c => c.BulkCreateNotifications(new BulkCreateNotificationDto { TargetUserIds = [.. to], Title = "T", Message = "M" }));
        static List<Guid> To((bool Ok, string? Message, List<object> Sent) r) =>
            [.. ((BulkCreateNotificationsCommand)Assert.Single(r.Sent)).TargetUserIds.OrderBy(x => x)];

        var mine = await One([w.A], w.InA);
        Assert.True(mine.Ok);
        Assert.Equal(w.InA, ((CreateNotificationCommand)Assert.Single(mine.Sent)).TargetUserId);

        var other = await One([w.A], w.InB);
        Assert.False(other.Ok);
        Assert.Contains("chi nhánh", other.Message);
        Assert.Empty(other.Sent);

        Assert.Equal([w.InA], To(await Many([w.A], w.InA, w.InB, w.Unassigned)));
        Assert.Equal([w.Unassigned], To(await Many([w.Hq], w.InA, w.InB, w.Unassigned))); // chưa gán chi nhánh = của trụ sở
        var none = await Many([w.A], w.InB);
        Assert.False(none.Ok);
        Assert.Empty(none.Sent);

        // Chủ cửa hàng không bị giới hạn.
        Assert.True((await One(null, w.InB)).Ok);
        Assert.Equal(new[] { w.InA, w.InB, w.Unassigned }.OrderBy(x => x), To(await Many(null, w.InA, w.InB, w.Unassigned)));
    }
}
