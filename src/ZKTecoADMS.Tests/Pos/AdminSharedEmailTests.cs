using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Commands.Accounts;
using ZKTecoADMS.Application.DTOs.SystemAdmin;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services.Auth;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// 25/12/2026: Super Admin / đại lý dùng chung email với tài khoản cửa hàng được; chỉ chặn khi trùng một tài khoản quản trị
/// khác; dữ liệu đã trùng email không làm API lỗi 500; họ tên từ 3 chữ trở lên lưu đủ.
/// </summary>
[Collection("pos-pg")]
public class AdminSharedEmailTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Pw = "matkhau123";

    static string NewEmail() => $"chu{Guid.NewGuid():N}@sbox.vn";

    /// <summary>Identity với bộ kiểm tra tài khoản như máy chủ thật (tên đăng nhập duy nhất theo cửa hàng).</summary>
    ServiceProvider Services()
    {
        var s = new ServiceCollection();
        s.AddLogging();
        s.AddScoped(_ => Fx.NewDb());
        s.AddIdentityCore<ApplicationUser>(o =>
            {
                o.Password.RequireDigit = false;
                o.Password.RequiredLength = 6;
                o.Password.RequireNonAlphanumeric = false;
                o.Password.RequireUppercase = false;
                o.Password.RequireLowercase = false;
            })
            .AddRoles<IdentityRole<Guid>>()
            .AddEntityFrameworkStores<ZKTecoDbContext>();
        foreach (var d in s.Where(x => x.ServiceType == typeof(IUserValidator<ApplicationUser>)).ToList()) s.Remove(d);
        s.AddScoped<IUserValidator<ApplicationUser>, StoreScopedUserValidator>();
        return s.BuildServiceProvider();
    }

    async Task<T> Admin<T>(Func<SystemAdminController, Task<T>> work)
    {
        await using var root = Services();
        await using var scope = root.CreateAsyncScope();
        var sp = scope.ServiceProvider;
        var ctl = PosPgFixture.As(new SystemAdminController(
            sp.GetRequiredService<ZKTecoDbContext>(), sp.GetRequiredService<UserManager<ApplicationUser>>(),
            sp.GetRequiredService<RoleManager<IdentityRole<Guid>>>(), NullLogger<SystemAdminController>.Instance,
            new ConfigurationBuilder().Build(), AuthLoginRegisterTests.NullProxy<ICacheService>.Create(),
            AuthLoginRegisterTests.NullProxy<ISystemNotificationService>.Create(),
            AuthLoginRegisterTests.NullProxy<IRenewalNotificationService>.Create(), null!), Guid.NewGuid(), "SuperAdmin");
        return await work(ctl);
    }

    async Task<T> Users<T>(Func<UserManager<ApplicationUser>, Task<T>> work)
    {
        await using var root = Services();
        await using var scope = root.CreateAsyncScope();
        return await work(scope.ServiceProvider.GetRequiredService<UserManager<ApplicationUser>>());
    }

    Task<ApplicationUser> AddStoreUser(Guid store, string email, string? userName = null) => Users(async m =>
    {
        var u = new ApplicationUser
        {
            Id = Guid.NewGuid(), StoreId = store, UserName = userName ?? email, Email = email, FirstName = "Chủ", LastName = "Shop",
            Role = "Admin", IsActive = true, CreatedAt = DateTime.UtcNow,
        };
        var r = await m.CreateAsync(u, Pw);
        Assert.True(r.Succeeded, string.Join("; ", r.Errors.Select(e => e.Description)));
        return u;
    });

    static (int Status, AppResponse<T> Body) Read<T>(ActionResult<AppResponse<T>> r)
    {
        var o = Assert.IsAssignableFrom<ObjectResult>(r.Result);
        return (o.StatusCode ?? 200, Assert.IsType<AppResponse<T>>(o.Value));
    }

    async Task<(int Status, AppResponse<SystemUserDto> Body)> CreateSuper(string email, string name = "Quản Trị") =>
        Read(await Admin(c => c.CreateSuperAdmin(new CreateSuperAdminRequest(email, name, Pw))));

    static CreateAgentRequest Agent(string email) =>
        new("Đại Lý Miền Tây", "D" + Guid.NewGuid().ToString("N")[..8], null, null, null, email, Password: Pw);

    [Fact]
    public async Task Super_admin_can_share_email_with_store_accounts()
    {
        if (NoDb) return;
        var email = NewEmail();
        // Hai cửa hàng đã cùng email sẵn: cách tìm cũ (FindByEmailAsync) ném lỗi → 500.
        await AddStoreUser(await Fx.NewStoreAsync(), email);
        await AddStoreUser(await Fx.NewStoreAsync(), email);

        var (status, body) = await CreateSuper(email.ToUpperInvariant(), "Nguyễn Văn An");

        Assert.True(body.IsSuccess, body.Message);
        Assert.Equal(200, status);
        await using var db = Fx.NewDb();
        var u = await db.Users.SingleAsync(x => x.Id == body.Data!.Id);
        Assert.Null(u.StoreId);
        Assert.Equal("SuperAdmin", u.Role);
        Assert.Equal("Nguyễn Văn An", u.FullName);
        Assert.Equal(3, await db.Users.CountAsync(x => x.NormalizedEmail == email.ToUpperInvariant()));
    }

    [Fact]
    public async Task Second_admin_account_with_same_email_is_refused_in_vietnamese()
    {
        if (NoDb) return;
        var email = NewEmail();
        Assert.True((await CreateSuper(email)).Body.IsSuccess);

        var (status, body) = await CreateSuper(" " + email.ToUpperInvariant() + " ");
        Assert.Equal(400, status);
        Assert.Contains("tài khoản quản trị", body.Message);

        var agent = Read(await Admin(c => c.CreateAgent(Agent(email))));
        Assert.Equal(400, agent.Status);
        Assert.Contains("tài khoản quản trị", agent.Body.Message);
    }

    [Fact]
    public async Task Agent_account_can_share_email_with_store_account()
    {
        if (NoDb) return;
        var email = NewEmail();
        await AddStoreUser(await Fx.NewStoreAsync(), email);

        var (_, body) = Read(await Admin(c => c.CreateAgent(Agent(email))));

        Assert.True(body.IsSuccess, body.Message);
        await using var db = Fx.NewDb();
        var u = await db.Users.SingleAsync(x => x.NormalizedEmail == email.ToUpperInvariant() && x.Role == "Agent");
        Assert.Equal("Đại Lý Miền Tây", u.FullName);
    }

    [Fact]
    public async Task Store_account_can_use_super_admin_email_but_not_another_store_accounts()
    {
        if (NoDb) return;
        var adminEmail = NewEmail();
        var storeEmail = NewEmail();
        Assert.True((await CreateSuper(adminEmail)).Body.IsSuccess);
        await AddStoreUser(await Fx.NewStoreAsync(), storeEmail);

        Assert.False(await Users(m => AccountContactGuard.EmailTakenAsync(m, adminEmail)));
        Assert.True(await Users(m => AccountContactGuard.EmailTakenAsync(m, storeEmail)));
    }

    [Fact]
    public async Task Changing_email_checks_the_accounts_own_group()
    {
        if (NoDb) return;
        var shared = NewEmail();
        var other = NewEmail();
        var store = await Fx.NewStoreAsync();
        var storeUser = await AddStoreUser(store, shared);
        await AddStoreUser(await Fx.NewStoreAsync(), shared, "thungan"); // trùng sẵn từ trước
        var super = (await CreateSuper(NewEmail())).Body.Data!;
        Assert.True((await CreateSuper(other)).Body.IsSuccess);

        async Task<(int Status, AppResponse<SystemUserDto> Body)> Set(Guid id, string email, string? name = null) =>
            Read(await Admin(c => c.UpdateUserCredentials(id, new UpdateUserCredentialsRequest(email, null, name))));

        // Super Admin lấy email của tài khoản cửa hàng: được; lấy email Super Admin khác: không.
        var toStore = await Set(super.Id, shared, "Trần Thị Bích Ngọc");
        Assert.True(toStore.Body.IsSuccess, toStore.Body.Message);
        Assert.Equal("Trần Thị Bích Ngọc", toStore.Body.Data!.FullName);
        Assert.Equal(400, (await Set(super.Id, other)).Status);

        // Tài khoản cửa hàng lấy email Super Admin: được; lấy email tài khoản cửa hàng khác: không.
        Assert.True((await Set(storeUser.Id, other)).Body.IsSuccess);
        Assert.Equal(400, (await Set(storeUser.Id, shared)).Status);
    }

    [Fact]
    public async Task Store_documents_are_recorded_for_the_store_account_not_the_super_admin()
    {
        if (NoDb) return;
        var email = NewEmail();
        Assert.True((await CreateSuper(email)).Body.IsSuccess);
        var store = await Fx.NewStoreAsync();
        var cashier = await AddStoreUser(store, email);

        await using var db = Fx.NewDb();
        Assert.Equal(cashier.Id, await PosOnlineOrderHelper.ResolveActorIdAsync(db, store, email, default));
    }

    [Theory]
    [InlineData("Nguyễn Văn An", "Nguyễn Văn", "An")]
    [InlineData("  Trần   Thị  Bích Ngọc ", "Trần Thị Bích", "Ngọc")]
    [InlineData("An", "", "An")]
    [InlineData(null, "", "")]
    public void Full_name_is_split_without_losing_words(string? full, string last, string first) =>
        Assert.Equal((last, first), PersonNameRules.Split(full));
}
