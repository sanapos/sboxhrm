using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Identity.EntityFrameworkCore;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Commands.Accounts;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Infrastructure.Services.Auth;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà soát tài khoản / phân quyền (12/2026): quyền phòng ban, xóa tài khoản còn dữ liệu, mã chức danh trùng hoa thường,
/// thu ngân không tự có lại quyền thanh toán, chống trùng email / SĐT / tên đăng nhập, quản lý theo bảng quyền bán hàng,
/// không tự đặt lại mật khẩu của mình.
/// </summary>
[Collection("pos-pg")]
public class AccountSecurityFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed class Perms(params (string Module, ModulePermissionAction Action)[] grants) : IModulePermissionService
    {
        readonly HashSet<(string, ModulePermissionAction)> _g = [.. grants];

        public Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(
            Guid userId, string role, Guid? storeId, CancellationToken cancellationToken = default)
        {
            var map = new Dictionary<string, ModulePermissionDto>(StringComparer.OrdinalIgnoreCase);
            foreach (var (module, action) in _g)
            {
                if (!map.TryGetValue(module, out var d)) map[module] = d = new ModulePermissionDto { Module = module };
                switch (action)
                {
                    case ModulePermissionAction.View: d.CanView = true; break;
                    case ModulePermissionAction.Create: d.CanCreate = true; break;
                    case ModulePermissionAction.Edit: d.CanEdit = true; break;
                    case ModulePermissionAction.Delete: d.CanDelete = true; break;
                    case ModulePermissionAction.Export: d.CanExport = true; break;
                    case ModulePermissionAction.Approve: d.CanApprove = true; break;
                }
            }
            return Task.FromResult<IReadOnlyDictionary<string, ModulePermissionDto>>(map);
        }

        public Task<bool> HasPermissionAsync(Guid userId, string role, Guid? storeId, string module,
            ModulePermissionAction action, CancellationToken cancellationToken = default) =>
            Task.FromResult(_g.Contains((module, action)));
    }

    static T WithPerms<T>(T c, Guid store, string role, IModulePermissionService perms) where T : ControllerBase
    {
        PosPgFixture.As(c, store, role);
        var sc = new ServiceCollection();
        sc.AddSingleton(perms);
        c.HttpContext.RequestServices = sc.BuildServiceProvider();
        return c;
    }

    /// <summary>Đổi tài khoản đăng nhập giả (claim «id») sang người dùng khác.</summary>
    static T ActingAs<T>(T c, Guid store, string role, Guid userId) where T : ControllerBase
    {
        PosPgFixture.As(c, store, role);
        var claims = c.HttpContext.User.Claims.Where(x => x.Type != "id")
            .Append(new System.Security.Claims.Claim("id", userId.ToString()));
        c.HttpContext.User = new System.Security.Claims.ClaimsPrincipal(
            new System.Security.Claims.ClaimsIdentity(claims, "test"));
        return c;
    }

    static int? Status<T>(ActionResult<T> r) => (r.Result as ObjectResult)?.StatusCode;

    static bool Ok<T>(ActionResult<AppResponse<T>> r) => Status(r) is null or < 400 && Body(r)?.IsSuccess == true;

    static AppResponse<T>? Body<T>(ActionResult<AppResponse<T>> r) =>
        (r.Result as ObjectResult)?.Value as AppResponse<T> ?? r.Value;

    static UserManager<ApplicationUser> Users(ZKTecoDbContext db) => new(
        new UserStore<ApplicationUser, IdentityRole<Guid>, ZKTecoDbContext, Guid>(db),
        null!, new PasswordHasher<ApplicationUser>(), [], [], new UpperInvariantLookupNormalizer(),
        new IdentityErrorDescriber(), null!, NullLogger<UserManager<ApplicationUser>>.Instance);

    async Task<Guid> AdminOf(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store && u.Role == null).Select(u => u.Id).FirstAsync(); // Admin của NewStoreAsync
    }

    async Task<Guid> AddUserAsync(Guid store, string role, string? email = null, string? phone = null,
        string? userName = null)
    {
        var id = Guid.NewGuid();
        email ??= $"u{id:N}@sbox.vn";
        userName ??= email;
        await using var db = Fx.NewDb();
        db.Users.Add(new ApplicationUser
        {
            Id = id, StoreId = store, UserName = userName, NormalizedUserName = userName.ToUpperInvariant(),
            Email = email, NormalizedEmail = email.ToUpperInvariant(), PhoneNumber = phone, Role = role,
            SecurityStamp = Guid.NewGuid().ToString(), FirstName = "NV", LastName = role, IsActive = true,
            CreatedAt = DateTime.UtcNow,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<Permission> PermissionAsync(string module)
    {
        await using var db = Fx.NewDb();
        var p = await db.Permissions.FirstOrDefaultAsync(x => x.Module == module);
        if (p != null) return p;
        p = new Permission { Id = Guid.NewGuid(), Module = module, ModuleDisplayName = module, DisplayOrder = 999 };
        db.Permissions.Add(p);
        await db.SaveChangesAsync();
        return p;
    }

    // ── 1. Quyền phòng ban ─────────────────────────────────────────────────

    [Fact]
    public async Task Department_permissions_cannot_be_self_granted_cross_store_or_above_own_rights()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var other = await Fx.NewStoreAsync();
        var manager = await AddUserAsync(store, "Manager");
        var employee = await AddUserAsync(store, "Employee");
        var director = await AddUserAsync(store, "Director");
        var foreign = await AddUserAsync(other, "Employee");
        var payroll = await PermissionAsync("Payroll");
        var managerPerms = new Perms(("Payroll", ModulePermissionAction.View));

        DepartmentPermissionsController Ctl(ZKTecoDbContext db) =>
            ActingAs(WithPerms(new DepartmentPermissionsController(db, null!, managerPerms), store, "Manager", managerPerms),
                store, "Manager", manager);
        CreateDepartmentPermissionRequest Req(Guid user, bool approve) => new()
        {
            UserId = user,
            Permissions = [new ModulePermissionRequest { PermissionId = payroll.Id, CanView = true, CanApprove = approve }],
        };

        await using (var db = Fx.NewDb()) // tự cấp cho mình
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Ctl(db).AssignPermissions(Req(manager, false))));
        await using (var db = Fx.NewDb()) // tài khoản cửa hàng khác
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Ctl(db).AssignPermissions(Req(foreign, false))));
        await using (var db = Fx.NewDb()) // cấp trên (Giám đốc) — quản lý không quản được
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Ctl(db).AssignPermissions(Req(director, false))));
        await using (var db = Fx.NewDb()) // quyền Duyệt lương mà bản thân không có
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Ctl(db).AssignPermissions(Req(employee, true))));
        await using (var db = Fx.NewDb()) // thu hồi của chính mình
            Assert.Equal(StatusCodes.Status403Forbidden,
                Status(await Ctl(db).RevokePermissions(manager, Guid.NewGuid())));

        await using (var db = Fx.NewDb()) // quyền mình có, cho nhân viên dưới quyền → được
            Assert.True(Ok(await Ctl(db).AssignPermissions(Req(employee, false))));
        await using (var db = Fx.NewDb())
            Assert.True(await db.DepartmentPermissions.AnyAsync(d => d.UserId == employee));
    }

    // ── 2. Xóa tài khoản còn dữ liệu nghiệp vụ ─────────────────────────────

    [Fact]
    public async Task Delete_account_is_refused_while_business_rows_exist_and_works_for_clean_accounts()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var withDebt = await AddUserAsync(store, "Employee");
        var clean = await AddUserAsync(store, "Employee");
        await using (var db = Fx.NewDb())
        {
            db.MealDebts.Add(new MealDebt
            {
                Id = Guid.NewGuid(), StoreId = store, EmployeeUserId = withDebt, EmployeeName = "NV", Amount = 30_000,
                Date = DateTime.Today,
            });
            db.NotificationPreferences.Add(new NotificationPreference
            {
                Id = Guid.NewGuid(), UserId = clean, CategoryCode = "leave", IsEnabled = false, StoreId = store,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
        {
            var blocking = await UserAccountDeleteHelper.FindBlockingDataAsync(db, withDebt, default);
            Assert.Contains("công nợ suất ăn", blocking);
            Assert.Empty(await UserAccountDeleteHelper.FindBlockingDataAsync(db, clean, default));
        }

        await using (var db = Fx.NewDb())
        {
            var res = Body(await PosPgFixture.As(new AccountsController(null!, Users(db), null!, db), store)
                .DeleteAccount(withDebt, default));
            Assert.False(res!.IsSuccess);
            Assert.Contains("Khóa tài khoản", res.Message);
        }
        await using (var db = Fx.NewDb())
        {
            Assert.True(await db.Users.AnyAsync(u => u.Id == withDebt));
            Assert.Equal(1, await db.MealDebts.CountAsync(m => m.EmployeeUserId == withDebt)); // dữ liệu còn nguyên
        }

        await using (var db = Fx.NewDb())
        {
            var res = Body(await PosPgFixture.As(new AccountsController(null!, Users(db), null!, db), store)
                .DeleteAccount(clean, default));
            Assert.True(res!.IsSuccess, res.Message);
        }
        await using (var db = Fx.NewDb())
        {
            Assert.False(await db.Users.AnyAsync(u => u.Id == clean));
            Assert.False(await db.NotificationPreferences.AnyAsync(p => p.UserId == clean));
        }
    }

    // ── 4. Mã chức danh trùng hoa / thường ─────────────────────────────────

    [Fact]
    public async Task Role_codes_differing_only_by_case_are_rejected_and_old_duplicates_do_not_break_listing()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var perm = await PermissionAsync("Attendance");
        List<ModulePermissionRequest> Body1() => [new() { PermissionId = perm.Id, CanView = true }];
        PermissionManagementController Ctl(ZKTecoDbContext db) =>
            PosPgFixture.As(new PermissionManagementController(db, NullLogger<PermissionManagementController>.Instance), store);

        await using (var db = Fx.NewDb())
            Assert.True(Ok(await Ctl(db).UpdateRolePermissions("ThuNganCa2", Body1(), "Thu ngân ca 2")));
        await using (var db = Fx.NewDb())
        {
            var rows = await db.RolePermissions.Where(r => r.StoreId == store && r.RoleName == "ThuNganCa2").ToListAsync();
            Assert.Single(rows);
            Assert.Equal("Thu ngân ca 2", rows[0].RoleDisplayName); // tên hiển thị lưu lên máy chủ
        }

        await using (var db = Fx.NewDb()) // trùng khác hoa thường với chức danh đã có
            Assert.Equal(StatusCodes.Status400BadRequest, Status(await Ctl(db).UpdateRolePermissions("thunganca2", Body1())));
        await using (var db = Fx.NewDb()) // mã có dấu cách / dấu
            Assert.Equal(StatusCodes.Status400BadRequest, Status(await Ctl(db).UpdateRolePermissions("Thu ngân", Body1())));
        await using (var db = Fx.NewDb()) // «manager» = sửa chức danh hệ thống Manager, không tạo chức danh mới
            Assert.True(Ok(await Ctl(db).UpdateRolePermissions("manager", Body1())));
        await using (var db = Fx.NewDb())
        {
            Assert.False(await db.RolePermissions.AnyAsync(r => r.StoreId == store && r.RoleName == "manager"));
            Assert.True(await db.RolePermissions.AnyAsync(r => r.StoreId == store && r.RoleName == "Manager"));
        }

        // Dữ liệu cũ: «waiter» cạnh «Waiter» — màn danh sách trước đây lỗi 500.
        await using (var db = Fx.NewDb())
        {
            db.RolePermissions.AddRange(
                new RolePermission { Id = Guid.NewGuid(), StoreId = store, RoleName = "Waiter", RoleDisplayName = "Phục vụ", PermissionId = perm.Id, CanView = true, IsActive = true },
                new RolePermission { Id = Guid.NewGuid(), StoreId = store, RoleName = "waiter", RoleDisplayName = "waiter", PermissionId = perm.Id, IsActive = true });
            await db.SaveChangesAsync();
        }
        await using (var db = Fx.NewDb())
        {
            var list = Body(await Ctl(db).GetAllPermissions());
            Assert.True(list!.IsSuccess, list.Message);
            Assert.Single(list.Data!, g => g.RoleName.Equals("Waiter", StringComparison.OrdinalIgnoreCase));
        }
    }

    // ── 5. Thu ngân không tự có lại quyền thanh toán ───────────────────────

    [Fact]
    public async Task Cashier_without_sell_approve_keeps_it_off_after_loading_permissions()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sell = await PermissionAsync("PosSell");
        var rowId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.RolePermissions.Add(new RolePermission
            {
                Id = rowId, StoreId = store, RoleName = "Cashier", RoleDisplayName = "Thu ngân", PermissionId = sell.Id,
                CanView = true, CanCreate = true, CanEdit = true, CanApprove = false, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var cashier = await AddUserAsync(store, "Cashier");
        await using (var db = Fx.NewDb())
            await ActingAs(new MyPermissionsController(db, NullLogger<MyPermissionsController>.Instance), store, "Cashier", cashier)
                .GetMyEffectivePermissions();
        await using (var db = Fx.NewDb())
            Assert.False((await db.RolePermissions.SingleAsync(r => r.Id == rowId)).CanApprove);
    }

    // ── 6. Trùng email / SĐT / tên đăng nhập ───────────────────────────────

    [Fact]
    public async Task Duplicate_contacts_are_rejected_and_legacy_duplicate_emails_do_not_throw()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var other = await Fx.NewStoreAsync();
        var tag = Guid.NewGuid().ToString("N")[..8];
        var email = $"dup{tag}@sbox.vn";
        var phone = "09" + Random.Shared.Next(10_000_000, 99_999_999);
        var userName = "nv" + tag;
        var a = await AddUserAsync(store, "Employee", email, phone, userName);
        // Dữ liệu cũ: 2 tài khoản cùng email ở 2 cửa hàng — FindByEmailAsync ném lỗi, Any không.
        await AddUserAsync(other, "Employee", email.ToUpperInvariant(), null, "x" + tag);

        await using var db = Fx.NewDb();
        var users = Users(db);
        Assert.True(await AccountContactGuard.EmailTakenAsync(users, email));
        Assert.NotNull(await AccountContactGuard.DenyDuplicateAsync(users, store, null, null, email, null));
        Assert.NotNull(await AccountContactGuard.DenyDuplicateAsync(users, store, null, null, null, phone));
        Assert.NotNull(await AccountContactGuard.DenyDuplicateAsync(users, store, null, userName.ToUpperInvariant(), null, null));
        // SĐT dùng làm tên đăng nhập của người khác
        Assert.NotNull(await AccountContactGuard.DenyDuplicateAsync(users, store, null, phone, null, null));
        // Chính tài khoản đó sửa (loại trừ bản thân) — SĐT / tên đăng nhập của mình không tính trùng
        Assert.Null(await AccountContactGuard.DenyDuplicateAsync(users, store, a, userName, null, phone));
        // Cửa hàng khác dùng cùng SĐT / tên đăng nhập được (đăng nhập theo mã cửa hàng)
        Assert.Null(await AccountContactGuard.DenyDuplicateAsync(users, other, null, userName, null, phone));
        Assert.Null(await AccountContactGuard.DenyDuplicateAsync(users, store, null, "moi" + tag, $"moi{tag}@sbox.vn",
            "08" + Random.Shared.Next(10_000_000, 99_999_999)));
    }

    // ── 6b. Tên đăng nhập duy nhất theo cửa hàng (CSDL + bộ kiểm tra Identity) ─────────────────────────

    static UserManager<ApplicationUser> ValidatingUsers(ZKTecoDbContext db) => new(
        new UserStore<ApplicationUser, IdentityRole<Guid>, ZKTecoDbContext, Guid>(db),
        null!, new PasswordHasher<ApplicationUser>(),
        [new StoreScopedUserValidator(new IdentityErrorDescriber())], [], new UpperInvariantLookupNormalizer(),
        new IdentityErrorDescriber(), null!, NullLogger<UserManager<ApplicationUser>>.Instance);

    ZKTecoDbContext ScopedDb(Guid? store) => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseNpgsql(Fx.ConnectionString!)
        .Options, store == null ? null : new StoreTenant(store.Value));

    static ApplicationUser NewUser(Guid store, string userName) => new()
    {
        StoreId = store, UserName = userName, Email = $"{Guid.NewGuid():N}@sbox.vn", FirstName = "Thu", LastName = "Ngân",
        Role = "Cashier", IsActive = true, CreatedAt = DateTime.UtcNow,
    };

    [Fact]
    public async Task Same_user_name_is_allowed_in_different_stores_but_not_within_one_store()
    {
        if (NoDb) return;
        var storeA = await Fx.NewStoreAsync();
        var storeB = await Fx.NewStoreAsync();
        var name = "thungan" + Guid.NewGuid().ToString("N")[..6];

        // Mỗi cửa hàng tạo trong ngữ cảnh của mình (có bộ lọc cửa hàng) — như màn «Thêm tài khoản».
        await using (var dbA = ScopedDb(storeA))
            Assert.True((await ValidatingUsers(dbA).CreateAsync(NewUser(storeA, name), "123456a@")).Succeeded);
        ApplicationUser userB;
        await using (var dbB = ScopedDb(storeB))
        {
            // Màn «Thêm tài khoản» kiểm trước (AccountContactGuard) rồi mới tạo.
            Assert.Null(await AccountContactGuard.DenyDuplicateAsync(ValidatingUsers(dbB), storeB, null, name, null, null));
            userB = NewUser(storeB, name);
            var created = await ValidatingUsers(dbB).CreateAsync(userB, "123456a@");
            Assert.True(created.Succeeded, string.Join("; ", created.Errors.Select(e => e.Description)));
        }

        // Trùng trong cùng cửa hàng: Identity báo lỗi (không tới CSDL)…
        await using (var dbA = ScopedDb(storeA))
        {
            var dup = await ValidatingUsers(dbA).CreateAsync(NewUser(storeA, name.ToUpperInvariant()), "123456a@");
            Assert.False(dup.Succeeded);
            Assert.Contains(dup.Errors, e => e.Code == nameof(IdentityErrorDescriber.DuplicateUserName));
        }
        // …và CSDL cũng chặn nếu có đường ghi bỏ qua Identity.
        await using (var raw = Fx.NewDb())
        {
            var bypass = NewUser(storeA, name);
            bypass.Id = Guid.NewGuid();
            bypass.NormalizedUserName = name.ToUpperInvariant();
            raw.Users.Add(bypass);
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => raw.SaveChangesAsync());
            Assert.Contains("UX_AspNetUsers_Store_UserName", ex.InnerException?.Message ?? "");
        }

        // Không có bộ lọc cửa hàng (đăng nhập sai mật khẩu, quên mật khẩu, Super Admin): cập nhật tài khoản của
        // cửa hàng B không bị coi là trùng với «thungan» của cửa hàng A.
        await using (var anon = ScopedDb(null))
        {
            var mgr = ValidatingUsers(anon);
            var b = await anon.Users.FirstAsync(u => u.Id == userB.Id);
            b.FirstName = "Đổi";
            var updated = await mgr.UpdateAsync(b);
            Assert.True(updated.Succeeded, string.Join("; ", updated.Errors.Select(e => e.Description)));
        }
    }

    sealed class StoreTenant(Guid storeId) : ITenantProvider
    {
        public Guid? StoreId => storeId;
        public bool IsSuperAccess => false;
    }

    // ── 10. Quản lý theo bảng quyền bán hàng ───────────────────────────────

    [Fact]
    public async Task Manager_without_sell_approve_in_matrix_cannot_complete_a_sale()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 50, 5_000, 20_000);
        var perms = new Perms(("PosSell", ModulePermissionAction.View), ("PosSell", ModulePermissionAction.Create),
            ("PosSell", ModulePermissionAction.Edit));
        var lines = new List<PosSalesController.SaleLineDto> { new(p.Id, 1, null, 20_000, null) };
        foreach (var role in new[] { "Manager", "Director", "DepartmentHead" })
        {
            await using var db = Fx.NewDb();
            var r = await WithPerms(new PosSalesController(db, null!, perms, null!, null!), store, role, perms)
                .CreateSale(new PosSalesController.CreateSaleDto(lines, 0, 20_000, "Tiền mặt", null, null, null, Complete: true));
            Assert.Equal(StatusCodes.Status403Forbidden, Status(r));
        }
    }

    // ── 14. Không tự đặt lại mật khẩu của mình ─────────────────────────────

    [Fact]
    public async Task Admin_reset_password_cannot_target_own_account()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var me = await AdminOf(store);
        await using var db = Fx.NewDb();
        var res = Body(await PosPgFixture.As(new AccountsController(null!, Users(db), null!, db), store)
            .ResetUserPassword(me, new ResetUserPasswordRequest { Password = "Moi@123456" }, default));
        Assert.False(res!.IsSuccess);
        Assert.Contains("Đổi mật khẩu", res.Message);
    }

    // ── Không cần CSDL ────────────────────────────────────────────────────

    [Fact]
    public void Security_stamp_check_accepts_old_tokens_and_rejects_changed_stamp()
    {
        Assert.True(AuthSessionCache.StampMatches(null, "abc")); // token cũ chưa có claim
        Assert.True(AuthSessionCache.StampMatches("abc", "abc"));
        Assert.False(AuthSessionCache.StampMatches("abc", "xyz"));
    }

    [Fact]
    public void Disabled_account_message_has_no_minutes()
    {
        var u = new ApplicationUser { IsActive = false, LockoutEnd = DateTimeOffset.UtcNow.AddYears(100) };
        Assert.Equal(LockoutMessageHelper.DisabledMessage, LockoutMessageHelper.GetLockedMessage(u));
        var locked = new ApplicationUser { IsActive = true, LockoutEnd = DateTimeOffset.UtcNow.AddYears(50) };
        Assert.DoesNotContain("phút", LockoutMessageHelper.GetLockedMessage(locked));
    }

    [Fact]
    public void Notification_preferences_pick_one_row_per_code_preferring_store_row()
    {
        var store = Guid.NewGuid();
        var rows = new[]
        {
            new NotificationPreference { Id = Guid.NewGuid(), CategoryCode = "leave", StoreId = null, IsEnabled = true, CreatedAt = DateTime.UtcNow },
            new NotificationPreference { Id = Guid.NewGuid(), CategoryCode = "leave", StoreId = store, IsEnabled = false, CreatedAt = DateTime.UtcNow.AddDays(-5) },
        };
        var map = NotificationPreferencesController.PickPrimary(rows, store); // trước đây ToDictionary ném lỗi
        Assert.Single(map);
        Assert.False(map.Values.Single().IsEnabled);
    }

    [Fact]
    public void Zalo_webhook_base_ignores_untrusted_forwarded_host()
    {
        var ctx = new DefaultHttpContext();
        ctx.Request.Scheme = "https";
        ctx.Request.Host = new HostString("evil.example");
        ctx.Request.Headers["X-Forwarded-Host"] = "evil.example";
        Assert.Null(ZaloBotController.ResolveWebhookBaseUrl(null, ctx.Request));
        Assert.Equal("https://cfg.example", ZaloBotController.ResolveWebhookBaseUrl("https://cfg.example/", ctx.Request));
        ctx.Request.Host = new HostString("sboxpos.com");
        Assert.Equal("https://sboxpos.com", ZaloBotController.ResolveWebhookBaseUrl(null, ctx.Request));
    }
}
