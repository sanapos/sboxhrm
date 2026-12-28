using System.Reflection;
using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Abstractions;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Routing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Xunit;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Auth;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Bốn app SBOX (13/12/2026): một máy cài nhiều app = một suất thiết bị truy cập (gộp khóa cũ), vai Bếp / Bar chỉ vào
/// màn bếp, ghép máy bếp bằng mã / QR.
/// </summary>
[Collection("pos-pg")]
public class StoreDeviceSharingTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    async Task<Guid> StoreWithLimitAsync(int maxAccess)
    {
        var store = await Fx.NewStoreAsync();
        await using var db = Fx.NewDb();
        await db.Stores.Where(s => s.Id == store)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.MaxAccessDevices, maxAccess));
        return store;
    }

    static Task<(bool Ok, string? Error)> Login(ZKTecoDbContext db, Guid store, string key, string app, string platform,
        params string[] aliases) =>
        StorePackageHelper.EnsureAccessAllowedAsync(db, store, Guid.NewGuid(), platform, key, app,
            aliases.Length == 0 ? null : aliases);

    static async Task<int> Used(ZKTecoDbContext db, Guid store) =>
        await StorePackageHelper.CountActiveAccessDevicesAsync(db, store);

    // ── Một máy nhiều app = một suất ───────────────────────────────────────

    [Fact]
    public async Task Aliases_merge_rows_of_the_same_device_into_one_slot()
    {
        if (NoDb) return;
        var store = await StoreWithLimitAsync(2);
        var (a, b, c) = ("key-a-" + Guid.NewGuid().ToString("N")[..6], "key-b-" + Guid.NewGuid().ToString("N")[..6],
            "key-c-" + Guid.NewGuid().ToString("N")[..6]);

        await using (var db = Fx.NewDb())
        {
            Assert.True((await Login(db, store, a, "SBOX POS", "pos")).Ok);
            Assert.True((await Login(db, store, b, "SBOX BOSS", "android")).Ok); // bản cũ: mỗi app một khóa
            Assert.Equal(2, await Used(db, store));
            var full = await Login(db, store, c, "SBOX KDS", "pos");
            Assert.False(full.Ok);
            Assert.Contains("giới hạn 2 thiết bị", full.Error);
        }

        // App BOSS cập nhật: dùng khóa chung A của máy, gửi khóa cũ B → máy chỉ còn một suất.
        await using (var db = Fx.NewDb())
        {
            Assert.True((await Login(db, store, a, "SBOX BOSS", "android", b)).Ok);
            Assert.Equal(1, await Used(db, store));
            var rows = await db.StoreAccessDevices.IgnoreQueryFilters().Where(d => d.StoreId == store).ToListAsync();
            var rowA = rows.Single(r => r.DeviceKey == a);
            var rowB = rows.Single(r => r.DeviceKey == b);
            Assert.Equal(a, rowB.MergedIntoKey);
            Assert.False(rowB.IsActive);
            Assert.Null(rowB.Deleted); // gộp, không phải gỡ
            var apps = StorePackageHelper.ParseApps(rowA.Apps).Select(x => x.Name).ToList();
            Assert.Contains("SBOX POS", apps);
            Assert.Contains("SBOX BOSS", apps);
        }

        await using (var db = Fx.NewDb())
        {
            // Suất vừa nhả dùng được cho máy khác.
            Assert.True((await Login(db, store, c, "SBOX KDS", "pos")).Ok);
            Assert.Equal(2, await Used(db, store));
            // App bản cũ trên máy đó còn dùng khóa B: không bị coi là gỡ, đăng nhập lại không chiếm thêm suất.
            Assert.False(await StorePackageHelper.IsAccessDeviceReleasedAsync(db, store, b));
            Assert.True((await Login(db, store, b, "SBOX BOSS", "android")).Ok);
            Assert.Equal(2, await Used(db, store));
            Assert.Equal(3, await db.StoreAccessDevices.IgnoreQueryFilters().CountAsync(d => d.StoreId == store));
        }
    }

    [Fact]
    public async Task New_shared_key_reuses_the_slot_of_the_old_key_at_the_limit()
    {
        if (NoDb) return;
        var store = await StoreWithLimitAsync(1);
        var old = "old-" + Guid.NewGuid().ToString("N")[..8];
        var shared = "shr-" + Guid.NewGuid().ToString("N")[..8];
        await using var db = Fx.NewDb();
        Assert.True((await Login(db, store, old, "SBOX POS", "pos")).Ok);
        // Khóa chung lấy từ app anh em chưa từng đăng nhập cửa hàng này: hạn mức 1 vẫn đủ vì khóa cũ được gộp.
        Assert.True((await Login(db, store, shared, "SBOX POS", "pos", old)).Ok);
        Assert.Equal(1, await Used(db, store));
        // Không gửi khóa cũ thì máy khác vẫn bị chặn như trước.
        Assert.False((await Login(db, store, "other-" + Guid.NewGuid().ToString("N")[..6], "SBOX POS", "pos")).Ok);
    }

    [Fact]
    public async Task Device_list_shows_one_row_with_all_apps_and_release_covers_merged_keys()
    {
        if (NoDb) return;
        var store = await StoreWithLimitAsync(5);
        var (a, b) = ("dev-a-" + Guid.NewGuid().ToString("N")[..6], "dev-b-" + Guid.NewGuid().ToString("N")[..6]);
        await using (var db = Fx.NewDb())
        {
            Assert.True((await Login(db, store, a, "SBOX POS", "pos")).Ok);
            Assert.True((await Login(db, store, b, "SBOX Nhân Viên", "android")).Ok);
            Assert.True((await Login(db, store, a, "SBOX Nhân Viên", "android", b)).Ok);
        }

        Guid rowId;
        await using (var db = Fx.NewDb())
        {
            var ctl = PosPgFixture.As(new StoreAccessDevicesController(db), store);
            // Máy gửi khóa cũ (app bản cũ) vẫn nhận ra «máy này».
            var list = Data(await ctl.List(b, default));
            var items = (System.Collections.IEnumerable)list.GetType().GetProperty("items")!.GetValue(list)!;
            var rows = items.Cast<StoreAccessDevicesController.AccessDeviceDto>().ToList();
            var row = Assert.Single(rows);
            Assert.True(row.IsThisDevice);
            Assert.Equal(["SBOX POS", "SBOX Nhân Viên"], row.Apps.Select(x => x.Name).ToList());
            rowId = row.Id;
        }

        await using (var db = Fx.NewDb())
        {
            var ctl = PosPgFixture.As(new StoreAccessDevicesController(db), store);
            Data(await ctl.Release(rowId, default));
            Assert.True(await StorePackageHelper.IsAccessDeviceReleasedAsync(db, store, a));
            Assert.True(await StorePackageHelper.IsAccessDeviceReleasedAsync(db, store, b));
            // Làm mới phiên (chỉ gộp) không mở lại máy đã bị gỡ.
            var shared = "shr-" + Guid.NewGuid().ToString("N")[..6];
            var merge = await StorePackageHelper.EnsureAccessAllowedAsync(db, store, Guid.NewGuid(), "android", a,
                "SBOX Nhân Viên", [b, shared], mergeOnly: true);
            Assert.False(merge.Ok);
            Assert.True(await StorePackageHelper.IsAccessDeviceReleasedAsync(db, store, a));
            Assert.Equal(0, await Used(db, store));
        }
    }

    [Fact]
    public async Task Refresh_cannot_reopen_a_released_device_by_sending_another_devices_key_as_alias()
    {
        if (NoDb) return;
        var store = await StoreWithLimitAsync(5);
        var (lost, other) = ("lost-" + Guid.NewGuid().ToString("N")[..6], "othr-" + Guid.NewGuid().ToString("N")[..6]);
        await using (var db = Fx.NewDb())
        {
            Assert.True((await Login(db, store, lost, "SBOX KDS", "pos")).Ok);
            Assert.True((await Login(db, store, other, "SBOX POS", "pos")).Ok); // máy khác của cửa hàng, còn hoạt động
        }

        await using (var db = Fx.NewDb())
        {
            var rowId = await db.StoreAccessDevices.IgnoreQueryFilters()
                .Where(d => d.StoreId == store && d.DeviceKey == lost).Select(d => d.Id).SingleAsync();
            var ctl = PosPgFixture.As(new StoreAccessDevicesController(db), store);
            Data(await ctl.Release(rowId, default)); // chủ gỡ máy bị mất
        }

        await using (var db = Fx.NewDb())
        {
            // Máy đã gỡ làm mới phiên, khai khóa của máy kia là «khóa cũ trên cùng máy».
            var merge = await StorePackageHelper.EnsureAccessAllowedAsync(db, store, Guid.NewGuid(), "pos", lost,
                "SBOX KDS", [other], mergeOnly: true);
            Assert.False(merge.Ok);
            Assert.True(await StorePackageHelper.IsAccessDeviceReleasedAsync(db, store, lost));
            // Máy kia không bị gộp / gỡ theo.
            var otherRow = await db.StoreAccessDevices.IgnoreQueryFilters().AsNoTracking()
                .SingleAsync(d => d.StoreId == store && d.DeviceKey == other);
            Assert.True(otherRow.IsActive);
            Assert.Null(otherRow.MergedIntoKey);
            Assert.Equal(1, await Used(db, store));
        }
    }

    // ── Vai Bếp / Bar ─────────────────────────────────────────────────────

    [Fact]
    public void Kitchen_presets_only_open_the_kitchen_screen()
    {
        var k = PermissionPresetCatalog.Build("pos.kitchen");
        Assert.True(k["PosKds"].V);
        Assert.True(k["PosKds"].C);
        foreach (var m in new[] { "PosSell", "PosCustomers", "PosProducts", "PosSaleOrders", "PosQrOrder" })
            Assert.False(k.TryGetValue(m, out var f) && f.Any, m);
        Assert.Equal("Kitchen", PermissionPresetCatalog.Find("pos.kitchen")!.RoleName);
        var full = PermissionPresetCatalog.Build("full.kitchen");
        Assert.True(full["PosKds"].C);
        Assert.True(full.ContainsKey("MobileAttendance")); // + tự phục vụ nhân sự
        Assert.False(full.TryGetValue("PosSell", out var s) && s.Any);
        Assert.Equal("pos.kitchen", PermissionPresetCatalog.Defaults(PermissionPresetPackage.Pos)["Kitchen"]);
        Assert.Equal("full.kitchen", PermissionPresetCatalog.Defaults(PermissionPresetPackage.Full)["Kitchen"]);
        Assert.Null(AccountRolePolicy.CanAssign("Manager", false, "Kitchen"));
    }

    static (string Module, ModulePermissionAction Action) Required(Type controller, string method)
    {
        var attr = controller.GetMethods().First(m => m.Name == method)
            .GetCustomAttribute<RequireModulePermissionAttribute>()!;
        return ((string)attr.Arguments![0]!, (ModulePermissionAction)attr.Arguments[1]!);
    }

    [Fact]
    public async Task Kitchen_account_gets_403_on_sales_customers_products_but_reaches_kds()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var userId = Guid.NewGuid();
        var allowed = new HashSet<string>(["PosSell", "PosKds", "PosCustomers", "PosProducts"], StringComparer.OrdinalIgnoreCase);
        var endpoints = new[]
        {
            (Required(typeof(PosSalesController), nameof(PosSalesController.CreateSale)), false),
            (Required(typeof(PosCustomersController), nameof(PosCustomersController.List)), false),
            (Required(typeof(PosProductsController), nameof(PosProductsController.GetProducts)), false),
            (Required(typeof(PosKdsController), nameof(PosKdsController.Tickets)), true),
            (Required(typeof(PosKdsController), nameof(PosKdsController.Bump)), true),
        };

        await using (var db = Fx.NewDb())
        {
            // Dòng quyền của vai Kitchen như MyPermissionsController tạo lần đầu (theo mẫu của gói cửa hàng).
            var modules = endpoints.Select(e => e.Item1.Module).Concat(["Home", "Notification"]).Distinct().ToList();
            var existing = await db.Permissions.Where(p => modules.Contains(p.Module)).ToListAsync();
            foreach (var m in modules.Where(m => existing.All(p => p.Module != m)))
            {
                var p = new Permission { Id = Guid.NewGuid(), Module = m, ModuleDisplayName = m, DisplayOrder = 900 };
                db.Permissions.Add(p);
                existing.Add(p);
            }
            foreach (var p in existing)
            {
                var f = PermissionPresetCatalog.DefaultFlags("Kitchen", p.Module, allowed);
                db.RolePermissions.Add(new RolePermission
                {
                    Id = Guid.NewGuid(), StoreId = store, RoleName = "Kitchen", RoleDisplayName = "Bếp / Bar",
                    PermissionId = p.Id, CanView = f.V, CanCreate = f.C, CanEdit = f.E, CanDelete = f.D,
                    CanExport = f.X, CanApprove = f.A, IsActive = true,
                });
            }
            await db.SaveChangesAsync();
        }

        await using var db2 = Fx.NewDb();
        var perms = new ModulePermissionService(db2, new MemoryCache(new MemoryCacheOptions { SizeLimit = 1000 }));
        foreach (var ((module, action), allowedExpected) in endpoints)
        {
            var http = new DefaultHttpContext
            {
                RequestServices = Microsoft.Extensions.DependencyInjection.ServiceCollectionContainerBuilderExtensions.BuildServiceProvider(new Microsoft.Extensions.DependencyInjection.ServiceCollection()),
                User = new ClaimsPrincipal(new ClaimsIdentity(
                [
                    new Claim("id", userId.ToString()),
                    new Claim(ClaimTypes.Role, "Kitchen"),
                    new Claim("storeId", store.ToString()),
                ], "test")),
            };
            var ctx = new AuthorizationFilterContext(
                new ActionContext(http, new RouteData(), new ActionDescriptor()), new List<IFilterMetadata>());
            await new RequireModulePermissionFilter(module, action, perms).OnAuthorizationAsync(ctx);
            var status = (ctx.Result as ObjectResult)?.StatusCode;
            if (allowedExpected) Assert.True(ctx.Result == null, $"{module}·{action} phải được phép");
            else Assert.True(status == StatusCodes.Status403Forbidden, $"{module}·{action} phải 403");
        }
    }

    // ── Ghép máy bếp bằng mã ──────────────────────────────────────────────

    sealed class FakeAuth : IAuthenticateService
    {
        public Task<AppResponse<AuthenticateResponse>> Authenticate(ApplicationUser user, CancellationToken cancellationToken,
            string? replacingRefreshToken = null) =>
            Task.FromResult(AppResponse<AuthenticateResponse>.Success(new AuthenticateResponse("at:" + user.Id, "rt:" + user.Id)));
    }

    readonly MemoryCache _cache = new(new MemoryCacheOptions { SizeLimit = 1000 });

    PosDevicePairingService Pairing(ZKTecoDbContext db) =>
        new(db, new FakeAuth(), new StoreLicenseLimitService(db), _cache);

    async Task<Guid> KitchenUserAsync(Guid store)
    {
        var id = Guid.NewGuid();
        var name = "bep-" + id.ToString("N")[..8];
        await using var db = Fx.NewDb();
        db.Users.Add(new ApplicationUser
        {
            Id = id, StoreId = store, UserName = name, NormalizedUserName = name.ToUpperInvariant(),
            SecurityStamp = Guid.NewGuid().ToString(), FirstName = "Bếp – Bar", LastName = "",
            Role = nameof(Roles.Kitchen), IsActive = true, EmailConfirmed = true,
        });
        await db.SaveChangesAsync();
        return id;
    }

    static PosDevicePairingService.PairRequest Req(string? code, string? token, string deviceKey) =>
        new(code, token, deviceKey, "SBOX KDS", "pos", null);

    [Fact]
    public async Task Pair_with_code_returns_kitchen_session_once()
    {
        if (NoDb) return;
        var store = await StoreWithLimitAsync(5);
        var kitchen = await KitchenUserAsync(store);
        var ip = "10.1." + Random.Shared.Next(1, 250) + "." + Random.Shared.Next(1, 250);

        PosDevicePairingService.CreateResult created;
        await using (var db = Fx.NewDb())
        {
            var (r, err) = await Pairing(db).CreateAsync(store, Guid.NewGuid(), "Manager", false,
                new(kitchen, false, null, null, null), default);
            Assert.Null(err);
            created = r!;
            Assert.Equal(8, created.Code.Length);
            Assert.True(created.ExpiresAt > DateTime.UtcNow.AddMinutes(9));
        }

        var key = "kds-" + Guid.NewGuid().ToString("N")[..8];
        await using (var db = Fx.NewDb())
        {
            // Mã có dấu cách (người dùng nhập «1234 5678») vẫn nhận.
            var spaced = created.Code[..4] + " " + created.Code[4..];
            var (res, err, status) = await Pairing(db).PairAsync(Req(spaced, null, key), ip, default);
            Assert.Null(err);
            Assert.Equal(200, status);
            Assert.Equal("at:" + kitchen, res!.AccessToken);
            Assert.False(string.IsNullOrEmpty(res.StoreCode));
            Assert.Equal(1, await Used(db, store)); // máy bếp được tính suất như đăng nhập
        }

        await using (var db = Fx.NewDb())
        {
            var (res, err, _) = await Pairing(db).PairAsync(Req(created.Code, null, key), ip, default);
            Assert.Null(res);
            Assert.Contains("đã được dùng", err);
            // Mã QR cùng lượt cũng không dùng lại được.
            var (res2, err2, _) = await Pairing(db).PairAsync(Req(null, "sboxpair:https://sboxpos.com|" + created.Token, key), ip, default);
            Assert.Null(res2);
            Assert.Contains("đã được dùng", err2);
        }
    }

    [Fact]
    public async Task Pair_with_qr_token_works_and_expired_or_wrong_codes_fail()
    {
        if (NoDb) return;
        var store = await StoreWithLimitAsync(5);
        var kitchen = await KitchenUserAsync(store);
        var ip = "10.2." + Random.Shared.Next(1, 250) + "." + Random.Shared.Next(1, 250);

        PosDevicePairingService.CreateResult a, b;
        await using (var db = Fx.NewDb())
        {
            a = (await Pairing(db).CreateAsync(store, Guid.NewGuid(), "Manager", false, new(kitchen, false, null, null, null), default)).Result!;
            b = (await Pairing(db).CreateAsync(store, Guid.NewGuid(), "Manager", false, new(kitchen, false, null, null, null), default)).Result!;
            await db.PosDevicePairings.Where(p => p.Id == b.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.ExpiresAt, DateTime.UtcNow.AddMinutes(-1)));
        }

        await using (var db = Fx.NewDb())
        {
            // Nội dung QR dán / quét bằng máy quét gõ phím vào ô mã.
            var (ok, err, _) = await Pairing(db).PairAsync(Req("sboxpair:https://sboxpos.com|" + a.Token, null, "k1-" + Guid.NewGuid().ToString("N")[..6]), ip, default);
            Assert.Null(err);
            Assert.NotNull(ok);

            var (exp, errExp, _) = await Pairing(db).PairAsync(Req(b.Code, null, "k2"), ip, default);
            Assert.Null(exp);
            Assert.Contains("hết hạn", errExp);
        }
    }

    [Fact]
    public async Task Pair_blocks_after_five_wrong_codes_per_minute()
    {
        if (NoDb) return;
        var ip = "10.3." + Random.Shared.Next(1, 250) + "." + Random.Shared.Next(1, 250);
        await using var db = Fx.NewDb();
        var svc = Pairing(db);
        for (var i = 0; i < PosDevicePairingService.MaxFailuresPerMinute; i++)
        {
            var (r, err, status) = await svc.PairAsync(Req("0000000" + i, null, "x"), ip, default);
            Assert.Null(r);
            Assert.Equal(400, status);
            Assert.Contains("không đúng", err);
        }
        var (_, blocked, code) = await svc.PairAsync(Req("12345678", null, "x"), ip, default);
        Assert.Equal(429, code);
        Assert.Contains("quá nhiều", blocked);
        // IP khác không bị ảnh hưởng.
        var (_, _, other) = await svc.PairAsync(Req("12345678", null, "x"), ip + "9", default);
        Assert.Equal(400, other);
    }

    [Fact]
    public async Task Pair_over_device_limit_fails_clearly_and_keeps_the_code_for_retry()
    {
        if (NoDb) return;
        var store = await StoreWithLimitAsync(1);
        var kitchen = await KitchenUserAsync(store);
        var ip = "10.4." + Random.Shared.Next(1, 250) + "." + Random.Shared.Next(1, 250);
        var pos = "pos-" + Guid.NewGuid().ToString("N")[..6];
        PosDevicePairingService.CreateResult c;
        await using (var db = Fx.NewDb())
        {
            Assert.True((await Login(db, store, pos, "SBOX POS", "pos")).Ok);
            c = (await Pairing(db).CreateAsync(store, Guid.NewGuid(), "Manager", false, new(kitchen, false, null, null, null), default)).Result!;
        }

        await using (var db = Fx.NewDb())
        {
            var (r, err, status) = await Pairing(db).PairAsync(Req(c.Code, null, "kds-" + Guid.NewGuid().ToString("N")[..6]), ip, default);
            Assert.Null(r);
            Assert.Equal(400, status);
            Assert.Contains("giới hạn 1 thiết bị", err);
            Assert.Null((await db.PosDevicePairings.FirstAsync(p => p.Id == c.Id)).UsedAt);
        }

        // Gỡ máy cũ rồi thử lại cùng mã.
        await using (var db = Fx.NewDb())
        {
            var row = await db.StoreAccessDevices.FirstAsync(d => d.StoreId == store && d.DeviceKey == pos);
            Data(await PosPgFixture.As(new StoreAccessDevicesController(db), store).Release(row.Id, default));
            var (r, err, _) = await Pairing(db).PairAsync(Req(c.Code, null, "kds-2"), ip, default);
            Assert.Null(err);
            Assert.NotNull(r);
        }
    }

    [Fact]
    public async Task Pairing_requires_a_kitchen_account_of_the_store()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var other = await Fx.NewStoreAsync();
        var foreignKitchen = await KitchenUserAsync(other);
        await using var db = Fx.NewDb();
        var (r, err) = await Pairing(db).CreateAsync(store, Guid.NewGuid(), "Manager", false,
            new(foreignKitchen, false, null, null, null), default);
        Assert.Null(r);
        Assert.Contains("Không tìm thấy tài khoản bếp", err);
        var (r2, err2) = await Pairing(db).CreateAsync(store, Guid.NewGuid(), "Manager", false,
            new(null, false, null, Guid.NewGuid(), null), default);
        Assert.Null(r2);
        Assert.NotNull(err2);
    }
}
