using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Options;
using Xunit;
using ZKTecoADMS.Application.Commands.Auth.AdminLogin;
using ZKTecoADMS.Application.Commands.Auth.Login;
using ZKTecoADMS.Application.Commands.Auth.Register;
using ZKTecoADMS.Application.DTOs.Auth;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Settings;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Đăng nhập / đăng ký (12/12/2026): email không phân biệt hoa thường, SĐT mọi dạng, đăng ký lỗi giữa chừng không để
/// lại cửa hàng / tài khoản mồ côi, email chào mừng chạy nền, cổng quản trị không khóa được tài khoản cửa hàng,
/// tài khoản bị vô hiệu hóa không dò mật khẩu vô hạn. InMemory + NoTracking như production.
/// </summary>
public class AuthLoginRegisterTests
{
    const string Password = "matkhau123";
    const string InvalidStore = "Tên đăng nhập hoặc mật khẩu không đúng.";
    const string InvalidAdmin = "Email hoặc mật khẩu không đúng.";

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    sealed class OkAuthenticate : IAuthenticateService
    {
        public Task<AppResponse<AuthenticateResponse>> Authenticate(ApplicationUser user, CancellationToken cancellationToken,
            string? replacingRefreshToken = null) =>
            Task.FromResult(AppResponse<AuthenticateResponse>.Success(new AuthenticateResponse("at:" + user.Id, "rt")));
    }

    sealed class OkLicense : IStoreLicenseLimitService
    {
        public Task<(bool Ok, string? Error)> CanAddUserAsync(Guid storeId, CancellationToken cancellationToken = default) => Task.FromResult((true, (string?)null));
        public Task<(bool Ok, string? Error)> CanAddDeviceAsync(Guid storeId, CancellationToken cancellationToken = default) => Task.FromResult((true, (string?)null));
        public Task<(bool Ok, string? Error)> CanAddBranchAsync(Guid storeId, CancellationToken cancellationToken = default) => Task.FromResult((true, (string?)null));
        public Task<(bool Ok, string? Error)> EnsureAccessAllowedAsync(Guid storeId, Guid userId, string? platform, string? deviceKey,
            string? deviceName, CancellationToken cancellationToken = default) => Task.FromResult((true, (string?)null));
        public Task<bool> IsAccessDeviceReleasedAsync(Guid storeId, string? deviceKey, CancellationToken cancellationToken = default) => Task.FromResult(false);
        public Task<bool> CanSendFcmAsync(Guid storeId, string? categoryCode, CancellationToken cancellationToken = default) => Task.FromResult(true);
    }

    sealed class NoAgentLink : IStoreAgentLinkService
    {
        public Task<(bool Ok, string? Error)> LinkStoreToAgentAsync(Guid storeId, Guid agentId, string updatedBy, CancellationToken cancellationToken = default) =>
            Task.FromResult((true, (string?)null));
        public Task<(bool Ok, string? Error)> UnlinkStoreFromAgentAsync(Guid storeId, Guid agentId, string updatedBy, CancellationToken cancellationToken = default) =>
            Task.FromResult((true, (string?)null));
    }

    /// <summary>Thông báo hệ thống không làm gì (mọi phương thức trả Task hoàn tất / giá trị mặc định).</summary>
    public class NullProxy<T> : System.Reflection.DispatchProxy
    {
        public static T Create() => Create<T, NullProxy<T>>();

        protected override object? Invoke(System.Reflection.MethodInfo? method, object?[]? args)
        {
            var rt = method!.ReturnType;
            if (rt == typeof(Task)) return Task.CompletedTask;
            if (rt.IsGenericType && rt.GetGenericTypeDefinition() == typeof(Task<>))
            {
                var arg = rt.GetGenericArguments()[0];
                var value = arg.IsValueType ? Activator.CreateInstance(arg) : null;
                return typeof(Task).GetMethod(nameof(Task.FromResult))!.MakeGenericMethod(arg).Invoke(null, [value]);
            }
            return rt.IsValueType && rt != typeof(void) ? Activator.CreateInstance(rt) : null;
        }
    }

    /// <summary>Email chào mừng chờ <see cref="Gate"/> — mô phỏng SMTP chậm.</summary>
    sealed class SlowEmail : IEmailService
    {
        public readonly TaskCompletionSource Gate = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public readonly TaskCompletionSource<string> Sent = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public Task<bool> SendPasswordResetEmailAsync(string email, string resetToken, string userName) => Task.FromResult(true);
        public async Task<bool> SendWelcomeEmailAsync(string email, string storeName, string storeCode, string loginUrl)
        {
            await Gate.Task;
            Sent.TrySetResult(email);
            return true;
        }
        public Task<bool> SendOtpEmailAsync(string email, string otpCode, string userName) => Task.FromResult(true);
        public Task<bool> SendEmailAsync(string to, string subject, string body, bool isHtml = true) => Task.FromResult(true);
    }

    sealed class Env : IAsyncDisposable
    {
        public ServiceProvider Root = null!;
        public SlowEmail Email = new();

        public static Env Create()
        {
            var env = new Env();
            var dbName = Guid.NewGuid().ToString();
            var services = new ServiceCollection();
            services.AddLogging();
            services.AddDbContext<ZKTecoDbContext>(o => o
                .UseInMemoryDatabase(dbName)
                .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
            services.AddScoped<DbContext>(sp => sp.GetRequiredService<ZKTecoDbContext>());
            services.AddSingleton<ITenantProvider, NoTenant>();
            services.AddScoped(typeof(IRepository<>), typeof(EfRepository<>));
            services.AddIdentityCore<ApplicationUser>(o =>
                {
                    o.Password.RequireDigit = false;
                    o.Password.RequiredLength = 6;
                    o.Password.RequireNonAlphanumeric = false;
                    o.Password.RequireUppercase = false;
                    o.Password.RequireLowercase = false;
                    o.Lockout.MaxFailedAccessAttempts = 5;
                    o.Lockout.DefaultLockoutTimeSpan = TimeSpan.FromMinutes(15);
                    o.Lockout.AllowedForNewUsers = true;
                })
                .AddRoles<IdentityRole<Guid>>()
                .AddEntityFrameworkStores<ZKTecoDbContext>();
            services.AddSingleton<IAuthenticateService, OkAuthenticate>();
            services.AddSingleton<IStoreLicenseLimitService, OkLicense>();
            services.AddSingleton<IStoreAgentLinkService, NoAgentLink>();
            services.AddSingleton<IEmailService>(env.Email);
            services.AddSingleton(NullProxy<ISystemNotificationService>.Create());
            services.AddSingleton(Options.Create(new EmailSettings()));
            env.Root = services.BuildServiceProvider();
            return env;
        }

        public async Task<T> Run<T>(Func<IServiceProvider, Task<T>> work)
        {
            await using var scope = Root.CreateAsyncScope();
            return await work(scope.ServiceProvider);
        }

        public Task<AppResponse<AuthenticateResponse>> Login(string store, string user, string pw) =>
            Run(sp => ActivatorUtilities.CreateInstance<LoginCommandHandler>(sp)
                .Handle(new LoginCommand(store, user, pw), default));

        public Task<AppResponse<AuthenticateResponse>> AdminLogin(string user, string pw) =>
            Run(sp => ActivatorUtilities.CreateInstance<AdminLoginCommandHandler>(sp)
                .Handle(new AdminLoginCommand(user, pw), default));

        public Task<AppResponse<string>> Register(string email, string phone, string storeCode = "shopabc") =>
            Run(sp => ActivatorUtilities.CreateInstance<RegisterCommandHandler>(sp)
                .Handle(new RegisterCommand(new RegisterRequest("Shop ABC", email, Password, phone, "Hà Nội", storeCode)), default));

        public Task<bool> EnsureRole(string role) => Run(async sp =>
        {
            var roles = sp.GetRequiredService<RoleManager<IdentityRole<Guid>>>();
            if (!await roles.RoleExistsAsync(role))
                await roles.CreateAsync(new IdentityRole<Guid> { Id = Guid.NewGuid(), Name = role });
            return true;
        });

        public Task<Store> AddStore(string code) => Run(async sp =>
        {
            var db = sp.GetRequiredService<ZKTecoDbContext>();
            var store = new Store { Id = Guid.NewGuid(), Name = code, Code = code, Province = "HN", Phone = "", IsActive = true, CreatedAt = DateTime.UtcNow };
            db.Add(store);
            await db.SaveChangesAsync();
            return store;
        });

        public Task<ApplicationUser> AddUser(Guid? storeId, string userName, string? email, string? phone,
            string? role = null, bool active = true) => Run(async sp =>
        {
            var users = sp.GetRequiredService<UserManager<ApplicationUser>>();
            var u = new ApplicationUser
            {
                Id = Guid.NewGuid(), UserName = userName, Email = email, PhoneNumber = phone, FirstName = "A", LastName = "B",
                StoreId = storeId, EmailConfirmed = true, IsActive = active, Role = role, CreatedAt = DateTime.UtcNow,
            };
            var created = await users.CreateAsync(u, Password);
            Assert.True(created.Succeeded, string.Join("; ", created.Errors.Select(e => e.Description)));
            if (role != null)
            {
                var added = await users.AddToRoleAsync(u, role);
                Assert.True(added.Succeeded);
            }
            if (!active)
                await users.SetLockoutEndDateAsync(u, DateTimeOffset.UtcNow.AddYears(100));
            return u;
        });

        public Task<ApplicationUser> Reload(Guid id) => Run(async sp =>
            (await sp.GetRequiredService<UserManager<ApplicationUser>>().FindByIdAsync(id.ToString()))!);

        public ValueTask DisposeAsync()
        {
            Email.Gate.TrySetResult();
            return Root.DisposeAsync();
        }
    }

    // ===== 1. Email / tên đăng nhập không phân biệt hoa thường, mã cửa hàng có khoảng trắng =====

    [Fact]
    public async Task Login_email_is_case_insensitive_and_store_code_trimmed()
    {
        await using var env = Env.Create();
        var store = await env.AddStore("shopa");
        var user = await env.AddUser(store.Id, "Shop@Gmail.com", "Shop@Gmail.com", null);

        var res = await env.Login(" ShopA ", "  shop@gmail.COM ", Password);

        Assert.True(res.IsSuccess, res.Message);
        Assert.Equal("at:" + user.Id, res.Data!.AccessToken);
    }

    [Fact]
    public async Task Login_stays_within_store_scope()
    {
        await using var env = Env.Create();
        var a = await env.AddStore("shopa");
        var b = await env.AddStore("shopb");
        await env.AddUser(a.Id, "chu@x.test", "chu@x.test", null);

        var res = await env.Login("shopb", "CHU@x.test", Password);

        Assert.False(res.IsSuccess);
        Assert.Equal(InvalidStore, res.Message);
    }

    [Fact]
    public async Task Shared_email_logs_into_the_right_account_on_each_portal()
    {
        await using var env = Env.Create();
        await env.EnsureRole("SuperAdmin");
        var store = await env.AddStore("shopa");
        var admin = await env.AddUser(null, "chu@x.test", "chu@x.test", null, "SuperAdmin");
        var owner = await env.AddUser(store.Id, "chushop", "chu@x.test", null);

        var atStore = await env.Login("shopa", "chu@x.test", Password);
        var atAdmin = await env.AdminLogin("chu@x.test", Password);

        Assert.True(atStore.IsSuccess, atStore.Message);
        Assert.Equal("at:" + owner.Id, atStore.Data!.AccessToken);
        Assert.True(atAdmin.IsSuccess, atAdmin.Message);
        Assert.Equal("at:" + admin.Id, atAdmin.Data!.AccessToken);
    }

    // ===== 2. Đăng nhập bằng SĐT mọi dạng =====

    [Theory]
    [InlineData("+84973024042", "0973024042")]
    [InlineData("+84973024042", "84973024042")]
    [InlineData("0973024042", "+84973024042")]
    [InlineData("0973024042", "0973 024 042")]
    [InlineData("0973024042", "0973.024-042")]
    [InlineData("0973 024 042", "+84973024042")]   // SĐT lưu kèm dấu cách — nhánh lọc thô theo số cuối
    [InlineData("84973024042", "0973024042")]
    public async Task Login_by_phone_accepts_any_format(string stored, string typed)
    {
        await using var env = Env.Create();
        var store = await env.AddStore("shopa");
        var user = await env.AddUser(store.Id, "thungan1", "tn1@x.test", stored);

        var res = await env.Login("shopa", typed, Password);

        Assert.True(res.IsSuccess, res.Message);
        Assert.Equal("at:" + user.Id, res.Data!.AccessToken);
    }

    [Fact]
    public async Task Login_prefers_username_match_over_phone_match()
    {
        await using var env = Env.Create();
        var store = await env.AddStore("shopa");
        // Người A có tên đăng nhập là SĐT dạng 0…, người B có SĐT đó dạng +84 → gõ đúng tên đăng nhập phải ra A.
        var a = await env.AddUser(store.Id, "0973024042", "a@x.test", null);
        await env.AddUser(store.Id, "nguoib", "b@x.test", "+84973024042");

        var res = await env.Login("shopa", "0973024042", Password);

        Assert.True(res.IsSuccess, res.Message);
        Assert.Equal("at:" + a.Id, res.Data!.AccessToken);
    }

    [Fact]
    public void Phone_rules()
    {
        Assert.Equal("0973024042", PhoneNumberRules.ToStorageForm("+84973024042"));
        Assert.Equal("0973024042", PhoneNumberRules.ToStorageForm("84973024042"));
        Assert.Equal("0973024042", PhoneNumberRules.ToStorageForm(" 0973024042 "));
        Assert.Equal("+12025550123", PhoneNumberRules.ToStorageForm("+12025550123")); // số nước ngoài giữ nguyên
        Assert.Equal("973024042", PhoneNumberRules.ToStorageForm("973024042"));       // thiếu 0 đầu: không đoán
        Assert.True(PhoneNumberRules.LooksLikePhone("0973 024 042"));
        Assert.False(PhoneNumberRules.LooksLikePhone("shop@gmail.com"));
        Assert.False(PhoneNumberRules.LooksLikePhone("12345"));
        Assert.True(PhoneNumberRules.SameNumber("+84 973 024 042", "0973024042"));
        Assert.False(PhoneNumberRules.SameNumber("0973024042", "0973024043"));
    }

    // ===== 2 + 4. Đăng ký: SĐT lưu dạng chuẩn, email chào mừng không chặn request =====

    [Fact]
    public async Task Register_stores_normalized_phone_and_does_not_wait_for_welcome_email()
    {
        await using var env = Env.Create();
        await env.EnsureRole(nameof(Roles.Admin));

        // Email «treo» (Gate chưa mở) — đăng ký vẫn phải trả về ngay.
        var registerTask = env.Register("Chu@Shop.test", "+84973024042");
        var finished = await Task.WhenAny(registerTask, Task.Delay(TimeSpan.FromSeconds(10)));
        Assert.Same(registerTask, finished);
        var res = await registerTask;
        Assert.True(res.IsSuccess, res.Message);
        Assert.False(env.Email.Sent.Task.IsCompleted);

        env.Email.Gate.SetResult();
        Assert.Equal("Chu@Shop.test", await env.Email.Sent.Task.WaitAsync(TimeSpan.FromSeconds(10)));

        var (userPhone, storePhone) = await env.Run(async sp =>
        {
            var db = sp.GetRequiredService<ZKTecoDbContext>();
            var u = await db.Users.SingleAsync(x => x.NormalizedEmail == "CHU@SHOP.TEST");
            var s = await db.Stores.SingleAsync(x => x.Code == "shopabc");
            Assert.Equal(u.Id, s.OwnerId);
            return (u.PhoneNumber, s.Phone);
        });
        Assert.Equal("0973024042", userPhone);
        Assert.Equal("0973024042", storePhone);

        // Đăng nhập lại bằng email khác hoa thường và SĐT dạng +84 / 84.
        Assert.True((await env.Login("shopabc", "chu@shop.test", Password)).IsSuccess);
        Assert.True((await env.Login("shopabc", "+84973024042", Password)).IsSuccess);
        Assert.True((await env.Login("shopabc", "84973024042", Password)).IsSuccess);
    }

    [Fact]
    public async Task Register_rejects_same_phone_in_other_format()
    {
        await using var env = Env.Create();
        await env.EnsureRole(nameof(Roles.Admin));
        env.Email.Gate.SetResult();
        Assert.True((await env.Register("a@shop.test", "0973024042", "shopa")).IsSuccess);

        var res = await env.Register("b@shop.test", "+84973024042", "shopb");

        Assert.False(res.IsSuccess);
        Assert.Equal("Số điện thoại này đã được sử dụng.", res.Message);
    }

    // ===== 3. Đăng ký lỗi giữa chừng không để lại dữ liệu mồ côi =====

    [Fact]
    public async Task Register_failure_after_user_created_removes_user_store_and_seed_data()
    {
        await using var env = Env.Create();
        env.Email.Gate.SetResult();
        // Chưa có vai trò Admin → AddToRoleAsync NÉM lỗi sau khi CreateAsync đã tạo tài khoản.

        var failed = await env.Register("chu@shop.test", "0973024042");

        Assert.False(failed.IsSuccess);
        await env.Run(async sp =>
        {
            var db = sp.GetRequiredService<ZKTecoDbContext>();
            Assert.Equal(0, await db.Users.CountAsync());
            Assert.Equal(0, await db.Stores.CountAsync());
            Assert.Equal(0, await db.Set<Department>().CountAsync());
            Assert.Equal(0, await db.Set<Branch>().CountAsync());
            Assert.Equal(0, await db.Set<PosStoreSellSettings>().CountAsync());
            return true;
        });

        // Lần sau cùng email / SĐT / mã cửa hàng phải đăng ký được (trước đây: «Email này đã được sử dụng»).
        await env.EnsureRole(nameof(Roles.Admin));
        var ok = await env.Register("chu@shop.test", "0973024042");
        Assert.True(ok.IsSuccess, ok.Message);
        Assert.Contains("shopabc", ok.Data);
    }

    // ===== 5. Cổng quản trị không khóa / dò được tài khoản cửa hàng =====

    [Fact]
    public async Task AdminLogin_ignores_non_admin_accounts_and_does_not_count_failures()
    {
        await using var env = Env.Create();
        await env.EnsureRole(nameof(Roles.Admin));
        var store = await env.AddStore("shopa");
        var cashier = await env.AddUser(store.Id, "thungan@shop.test", "thungan@shop.test", null, nameof(Roles.Admin));

        for (var i = 0; i < 7; i++)
        {
            var res = await env.AdminLogin("thungan@shop.test", "sai-mat-khau");
            Assert.False(res.IsSuccess);
            Assert.Equal(InvalidAdmin, res.Message);
        }
        // Đúng mật khẩu cũng chỉ nhận câu chung — không lộ tài khoản tồn tại.
        Assert.Equal(InvalidAdmin, (await env.AdminLogin("thungan@shop.test", Password)).Message);

        var reloaded = await env.Reload(cashier.Id);
        Assert.Equal(0, reloaded.AccessFailedCount);
        Assert.Null(reloaded.LockoutEnd);
        // Vẫn đăng nhập cửa hàng bình thường.
        Assert.True((await env.Login("shopa", "thungan@shop.test", Password)).IsSuccess);
    }

    [Fact]
    public async Task AdminLogin_admin_case_insensitive_and_wrong_password_counts()
    {
        await using var env = Env.Create();
        await env.EnsureRole(nameof(Roles.SuperAdmin));
        var admin = await env.AddUser(null, "Admin@Sbox.test", "Admin@Sbox.test", null, nameof(Roles.SuperAdmin));

        Assert.Equal(InvalidAdmin, (await env.AdminLogin("admin@sbox.test", "sai")).Message);
        Assert.Equal(1, (await env.Reload(admin.Id)).AccessFailedCount);

        var ok = await env.AdminLogin(" ADMIN@sbox.test ", Password);
        Assert.True(ok.IsSuccess, ok.Message);
        Assert.Equal("at:" + admin.Id, ok.Data!.AccessToken);
    }

    [Fact]
    public async Task AdminLogin_picks_admin_when_store_account_shares_email()
    {
        await using var env = Env.Create();
        await env.EnsureRole(nameof(Roles.Agent));
        var store = await env.AddStore("shopa");
        // Tài khoản cửa hàng tạo trước, cùng email với đại lý (dữ liệu cũ) — cổng quản trị phải ra đại lý.
        await env.AddUser(store.Id, "nv-dai-ly", "daily@sbox.test", null);
        var agent = await env.AddUser(null, "daily@sbox.test", "daily@sbox.test", null, nameof(Roles.Agent));

        var ok = await env.AdminLogin("daily@sbox.test", Password);

        Assert.True(ok.IsSuccess, ok.Message);
        Assert.Equal("at:" + agent.Id, ok.Data!.AccessToken);
    }

    // ===== 6. Tài khoản bị vô hiệu hóa: đếm sai, không dò mật khẩu vô hạn, giữ khóa 100 năm =====

    [Fact]
    public async Task Disabled_account_counts_failures_and_stops_checking_password()
    {
        await using var env = Env.Create();
        var store = await env.AddStore("shopa");
        var user = await env.AddUser(store.Id, "nv@shop.test", "nv@shop.test", null, active: false);
        var lockoutEnd = (await env.Reload(user.Id)).LockoutEnd;

        // Đúng mật khẩu (chưa quá ngưỡng) → báo đã bị khóa.
        Assert.Equal(LockoutMessageHelper.DisabledMessage, (await env.Login("shopa", "nv@shop.test", Password)).Message);

        for (var i = 0; i < 5; i++)
            Assert.Equal(InvalidStore, (await env.Login("shopa", "nv@shop.test", "sai" + i)).Message);

        var reloaded = await env.Reload(user.Id);
        Assert.Equal(5, reloaded.AccessFailedCount);
        Assert.Equal(lockoutEnd, reloaded.LockoutEnd); // không bị đè thành khóa 15 phút

        // Quá ngưỡng: không kiểm mật khẩu nữa — đúng mật khẩu cũng chỉ nhận câu chung.
        Assert.Equal(InvalidStore, (await env.Login("shopa", "nv@shop.test", Password)).Message);
    }
}
