using System.Reflection;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Routing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.DTOs.SystemAdmin;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Thiết lập cửa hàng / chi nhánh / hệ thống: bật-tắt chi nhánh (PUT lẫn PATCH), sửa chi nhánh đang ngừng không tự
/// bật lại, chỉ chủ đổi trụ sở, mã trùng không phân biệt hoa thường; thông tin công ty null = giữ, chỉ «Trung tâm
/// thiết lập» được sửa; receiptStore rỗng là cố ý, màn khác gửi lại mặc định không bị 403; quyền «Thiết lập lương»
/// chỉ ghi khóa lương.
/// </summary>
[Collection("pos-pg")]
public class StoreBranchSettingsFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed class Perms(params (string Module, ModulePermissionAction Action)[] grants) : IModulePermissionService
    {
        readonly HashSet<(string, ModulePermissionAction)> _g = [.. grants];

        public Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(
            Guid userId, string role, Guid? storeId, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyDictionary<string, ModulePermissionDto>>(new Dictionary<string, ModulePermissionDto>());

        public Task<bool> HasPermissionAsync(Guid userId, string role, Guid? storeId, string module,
            ModulePermissionAction action, CancellationToken cancellationToken = default) =>
            Task.FromResult(_g.Contains((module, action)));
    }

    sealed class NoLimits : IStoreLicenseLimitService
    {
        static readonly Task<(bool Ok, string? Error)> Ok = Task.FromResult<(bool, string?)>((true, null));
        public Task<(bool Ok, string? Error)> CanAddUserAsync(Guid storeId, CancellationToken ct = default) => Ok;
        public Task<(bool Ok, string? Error)> CanAddDeviceAsync(Guid storeId, CancellationToken ct = default) => Ok;
        public Task<(bool Ok, string? Error)> CanAddBranchAsync(Guid storeId, CancellationToken ct = default) => Ok;
        public Task<(bool Ok, string? Error)> EnsureAccessAllowedAsync(Guid storeId, Guid userId, string? platform,
            string? deviceKey, string? deviceName, CancellationToken ct = default) => Ok;
        public Task<bool> IsAccessDeviceReleasedAsync(Guid storeId, string? deviceKey, CancellationToken ct = default) =>
            Task.FromResult(false);
        public Task<bool> CanSendFcmAsync(Guid storeId, string? categoryCode, CancellationToken ct = default) =>
            Task.FromResult(true);
    }

    static T WithPerms<T>(T c, Guid store, string role, IModulePermissionService? perms = null) where T : ControllerBase
    {
        PosPgFixture.As(c, store, role);
        var sc = new ServiceCollection();
        if (perms != null) sc.AddSingleton(perms);
        c.HttpContext.RequestServices = sc.BuildServiceProvider();
        return c;
    }

    static int? Status<T>(ActionResult<T> r) => (r.Result as ObjectResult)?.StatusCode;

    readonly MemoryCache _cache = new(new MemoryCacheOptions { SizeLimit = 1000 });

    BranchController Branches(ZKTecoDbContext db, Guid store, string role = "Admin") =>
        WithPerms(new BranchController(db, new DataScopeService(db), new NoLimits(), _cache,
            NullLogger<BranchController>.Instance), store, role);

    async Task<(Guid Store, Guid Hq, Guid B)> StoreWithBranchesAsync(bool bActive = true)
    {
        var store = await Fx.NewStoreAsync();
        var hq = Guid.NewGuid();
        var b = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.Branches.AddRange(
            new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
            new Branch { Id = b, StoreId = store, Code = "CN1", Name = "Chi nhánh 1", IsActive = bActive });
        await db.SaveChangesAsync();
        return (store, hq, b);
    }

    async Task<Guid> UserOfStoreAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    static UpdateBranchRequest EditOf(Branch b) => new()
    {
        Code = b.Code, Name = b.Name, ParentBranchId = b.ParentBranchId, ManagerId = b.ManagerId,
        IsHeadquarter = b.IsHeadquarter, SortOrder = b.SortOrder,
    };

    // ── 1. Bật / tắt chi nhánh ──────────────────────────────────────────────

    [Fact]
    public void Toggle_active_accepts_put_and_patch()
    {
        var m = typeof(BranchController).GetMethod(nameof(BranchController.ToggleActive))!;
        var verbs = m.GetCustomAttributes<HttpMethodAttribute>()
            .Where(a => a.Template == "{id}/toggle-active")
            .SelectMany(a => a.HttpMethods)
            .ToHashSet();
        Assert.Contains("PUT", verbs);
        Assert.Contains("PATCH", verbs);
    }

    [Fact]
    public async Task Toggle_active_flips_state_and_clears_branch_cache()
    {
        if (NoDb) return;
        var t = await StoreWithBranchesAsync();
        _cache.Set($"branches:{t.Store}", new object(), new MemoryCacheEntryOptions { Size = 1 });
        await using (var db = Fx.NewDb())
            Assert.False(Data(await Branches(db, t.Store).ToggleActive(t.B)).IsActive);
        Assert.False(_cache.TryGetValue($"branches:{t.Store}", out _));
        await using var check = Fx.NewDb();
        Assert.False((await check.Branches.FirstAsync(x => x.Id == t.B)).IsActive);
    }

    // ── 2. Sửa chi nhánh đang ngừng không tự bật lại ──────────────────────

    [Fact]
    public async Task Editing_inactive_branch_keeps_it_inactive()
    {
        if (NoDb) return;
        var t = await StoreWithBranchesAsync(bActive: false);
        await using var db = Fx.NewDb();
        var b = await db.Branches.AsNoTracking().FirstAsync(x => x.Id == t.B);
        var req = EditOf(b);
        req.Name = "Chi nhánh 1 (đổi tên)";
        var dto = Data(await Branches(db, t.Store).UpdateBranch(t.B, req));
        Assert.False(dto.IsActive);
        Assert.Equal("Chi nhánh 1 (đổi tên)", dto.Name);

        // Gửi rõ IsActive = true thì vẫn kích hoạt được.
        req.IsActive = true;
        Assert.True(Data(await Branches(db, t.Store).UpdateBranch(t.B, req)).IsActive);
    }

    [Fact]
    public async Task Inactive_branch_cannot_become_headquarter()
    {
        if (NoDb) return;
        var t = await StoreWithBranchesAsync(bActive: false);
        await using var db = Fx.NewDb();
        var req = EditOf(await db.Branches.AsNoTracking().FirstAsync(x => x.Id == t.B));
        req.IsHeadquarter = true;
        Assert.Equal(400, Status(await Branches(db, t.Store).UpdateBranch(t.B, req)));
        Assert.True((await db.Branches.AsNoTracking().FirstAsync(x => x.Id == t.Hq)).IsHeadquarter);
    }

    // ── 10. Chỉ chủ / quản trị đổi trụ sở; quản lý chi nhánh tạo trong phạm vi ──

    [Fact]
    public async Task Branch_manager_cannot_change_headquarter_and_creates_only_inside_scope()
    {
        if (NoDb) return;
        var t = await StoreWithBranchesAsync();
        var user = await UserOfStoreAsync(t.Store);
        await using (var seed = Fx.NewDb())
        {
            seed.BranchPermissions.Add(new BranchPermission
            {
                Id = Guid.NewGuid(), UserId = user, BranchId = t.B, StoreId = t.Store,
                CanView = true, CanCreate = true, CanEdit = true, IsActive = true, IncludeChildren = true,
            });
            await seed.SaveChangesAsync();
        }

        await using var db = Fx.NewDb();
        var req = EditOf(await db.Branches.AsNoTracking().FirstAsync(x => x.Id == t.B));
        req.IsHeadquarter = true;
        Assert.Equal(403, Status(await Branches(db, t.Store, "Manager").UpdateBranch(t.B, req)));
        Assert.True((await db.Branches.AsNoTracking().FirstAsync(x => x.Id == t.Hq)).IsHeadquarter);

        // Sửa bình thường (không đụng trụ sở) vẫn được.
        req.IsHeadquarter = false;
        req.Name = "CN1 mới";
        Assert.Equal("CN1 mới", Data(await Branches(db, t.Store, "Manager").UpdateBranch(t.B, req)).Name);

        Assert.Equal(403, Status(await Branches(db, t.Store, "Manager").CreateBranch(
            new CreateBranchRequest { Code = "CN2", Name = "CN2", IsHeadquarter = true, ParentBranchId = t.B })));
        Assert.Equal(403, Status(await Branches(db, t.Store, "Manager").CreateBranch(
            new CreateBranchRequest { Code = "CN3", Name = "CN3" })));
        Assert.Equal(403, Status(await Branches(db, t.Store, "Manager").CreateBranch(
            new CreateBranchRequest { Code = "CN4", Name = "CN4", ParentBranchId = t.Hq })));
        var child = Data(await Branches(db, t.Store, "Manager").CreateBranch(
            new CreateBranchRequest { Code = "CN5", Name = "CN5", ParentBranchId = t.B }));
        Assert.False(child.IsHeadquarter);

        // Chủ cửa hàng đổi trụ sở được.
        var adminReq = EditOf(await db.Branches.AsNoTracking().FirstAsync(x => x.Id == t.B));
        adminReq.IsHeadquarter = true;
        Assert.True(Data(await Branches(db, t.Store).UpdateBranch(t.B, adminReq)).IsHeadquarter);
    }

    // ── 23. Mã trùng (bỏ khoảng trắng, không phân biệt hoa thường), thiếu mã / tên ──

    [Fact]
    public async Task Branch_code_duplicate_ignores_case_and_spaces_and_missing_fields_are_400()
    {
        if (NoDb) return;
        var t = await StoreWithBranchesAsync();
        await using var db = Fx.NewDb();
        Assert.Equal(400, Status(await Branches(db, t.Store).CreateBranch(new CreateBranchRequest { Code = " hq ", Name = "X" })));
        Assert.Equal(400, Status(await Branches(db, t.Store).CreateBranch(new CreateBranchRequest { Code = null!, Name = "X" })));
        Assert.Equal(400, Status(await Branches(db, t.Store).CreateBranch(new CreateBranchRequest { Code = "CN9", Name = null! })));

        var req = EditOf(await db.Branches.AsNoTracking().FirstAsync(x => x.Id == t.B));
        req.Code = "Hq";
        Assert.Equal(400, Status(await Branches(db, t.Store).UpdateBranch(t.B, req)));
        req.Code = null!;
        Assert.Equal(400, Status(await Branches(db, t.Store).UpdateBranch(t.B, req)));
    }

    // ── 4 + 9. Thông tin công ty ───────────────────────────────────────────

    [Fact]
    public void Commercial_profile_put_requires_settings_hub_edit_only()
    {
        var save = typeof(PosCommercialProfileController).GetMethod(nameof(PosCommercialProfileController.Save))!;
        Assert.Null(save.GetCustomAttribute<RequireAnyModulePermissionAttribute>());
        var attr = Assert.Single(save.GetCustomAttributes<RequireModulePermissionAttribute>());
        Assert.Equal("SettingsHub", attr.Arguments![0]);
        Assert.Equal(ModulePermissionAction.Edit, attr.Arguments[1]);
    }

    [Fact]
    public async Task Commercial_profile_null_keeps_and_empty_clears()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var logo = Convert.ToBase64String(Enumerable.Range(0, 64).Select(i => (byte)i).ToArray());
        await using (var seed = Fx.NewDb())
        {
            seed.PosStoreCommercialProfiles.Add(new PosStoreCommercialProfile
            {
                Id = Guid.NewGuid(), StoreId = store, CompanyName = "Cty A", TaxCode = "0101",
                BankAccountNumber = "123456", LegalTitle = "Giám đốc", LogoPngBase64 = logo, StampPngBase64 = logo,
                DefaultTerms = "Điều khoản", IsActive = true, UpdatedAt = DateTime.UtcNow,
            });
            await seed.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
        {
            var ctl = PosPgFixture.As(new PosCommercialProfileController(db), store);
            // App cũ / lỗi tải: không gửi trường nào ngoài số ĐT → mọi thứ khác giữ nguyên.
            var dto = Data(await ctl.Save(new PosCommercialProfileController.CommercialProfileDto(
                null, null, null, "0909", null, null, null, null, null, null)));
            Assert.Equal("Cty A", dto.CompanyName);
            Assert.Equal("0101", dto.TaxCode);
            Assert.Equal("123456", dto.BankAccountNumber);
            Assert.Equal("Giám đốc", dto.LegalTitle);
            Assert.Equal(logo, dto.LogoPngBase64);
            Assert.Equal(logo, dto.StampPngBase64);
            Assert.Equal("0909", dto.Phone);
        }

        await using (var db = Fx.NewDb())
        {
            var ctl = PosPgFixture.As(new PosCommercialProfileController(db), store);
            // Chuỗi rỗng = người dùng xóa (gỡ logo / xóa số tài khoản).
            var dto = Data(await ctl.Save(new PosCommercialProfileController.CommercialProfileDto(
                "Cty A", "0101", null, null, null, "", null, null, null, null, LogoPngBase64: "")));
            Assert.Equal("", dto.BankAccountNumber ?? "");
            Assert.Null(dto.LogoPngBase64);
            Assert.Equal(logo, dto.StampPngBase64);
        }
    }

    // ── 5. GET thiết lập bán hàng cùng nhóm quyền với PUT ────────────────

    [Fact]
    public void Get_sell_settings_accepts_settings_hub_like_put()
    {
        static (string[] Modules, ModulePermissionAction Action) Of(string name)
        {
            var a = typeof(PosSellIndustryController).GetMethod(name)!.GetCustomAttribute<RequireAnyModulePermissionAttribute>()!;
            return ((string[])a.Arguments![0], (ModulePermissionAction)a.Arguments[1]);
        }
        var get = Of(nameof(PosSellIndustryController.GetSellSettings));
        var put = Of(nameof(PosSellIndustryController.SaveSellSettings));
        Assert.Equal(ModulePermissionAction.View, get.Action);
        Assert.Equal(put.Modules.Order(), get.Modules.Order());
        Assert.Contains("SettingsHub", get.Modules);
    }

    // ── 7 + 8. receiptStore ─────────────────────────────────────────────────

    async Task<Guid> SellStoreAsync(string? extraJson)
    {
        var store = await Fx.NewStoreAsync();
        await using var db = Fx.NewDb();
        await db.Stores.Where(s => s.Id == store)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Address, "12 Bạch Đằng").SetProperty(x => x.Phone, "0905123456"));
        var s = PosServiceBillingHelper.CreateDefault(store, "test@sbox.vn");
        s.ExtraJson = extraJson;
        db.PosStoreSellSettings.Add(s);
        await db.SaveChangesAsync();
        return store;
    }

    PosSellIndustryController Sell(ZKTecoDbContext db, Guid store, string role, IModulePermissionService perms) =>
        WithPerms(new PosSellIndustryController(db, null!, null!, perms), store, role, perms);

    static readonly Perms Cashier = new(
        ("PosSell", ModulePermissionAction.View), ("PosSell", ModulePermissionAction.Create),
        ("PosSell", ModulePermissionAction.Edit), ("PosCustomerDisplay", ModulePermissionAction.Edit));

    static JsonElement ReceiptStore(string? extraJson) =>
        JsonDocument.Parse(extraJson!).RootElement.GetProperty("receiptStore");

    [Fact]
    public async Task Receipt_address_and_phone_cleared_by_owner_stay_empty()
    {
        if (NoDb) return;
        var store = await SellStoreAsync("""{"receiptStore":{"name":"Quán Mây","address":"","phone":""}}""");
        await using var db = Fx.NewDb();
        var dto = Data(await Sell(db, store, "Admin", Cashier).GetSellSettings());
        var rs = ReceiptStore(dto.ExtraJson);
        Assert.Equal("Quán Mây", rs.GetProperty("name").GetString());
        Assert.Equal("", rs.GetProperty("address").GetString());
        Assert.Equal("", rs.GetProperty("phone").GetString());
    }

    [Fact]
    public async Task Cashier_saving_customer_display_with_echoed_receipt_default_is_allowed()
    {
        if (NoDb) return;
        var store = await SellStoreAsync("""{"customerDisplay":{"viewerCode":"abc"}}""");
        await using (var db = Fx.NewDb())
        {
            var ctl = Sell(db, store, "Cashier", Cashier);
            var got = Data(await ctl.GetSellSettings());
            // GET điền mặc định tên / địa chỉ / SĐT in bill (không lưu DB).
            Assert.Equal("12 Bạch Đằng", ReceiptStore(got.ExtraJson).GetProperty("address").GetString());

            // Màn hình phụ gửi lại nguyên ExtraJson, chỉ đổi mã xem.
            var extra = got.ExtraJson!.Replace("\"abc\"", "\"xyz1234567\"");
            var saved = await ctl.SaveSellSettings(new PosSellIndustryController.SellSettingsSaveDto(
                SellProfile: got.SellProfile, ExtraJson: extra, ApplyProfileDefaults: false));
            Assert.Null(Error(saved));
        }
        await using (var check = Fx.NewDb())
        {
            var raw = (await check.PosStoreSellSettings.AsNoTracking().FirstAsync(x => x.StoreId == store)).ExtraJson!;
            var root = JsonDocument.Parse(raw).RootElement;
            Assert.Equal("xyz1234567", root.GetProperty("customerDisplay").GetProperty("viewerCode").GetString());
            // Mặc định không bị «đóng băng» xuống DB.
            Assert.False(root.TryGetProperty("receiptStore", out _));
        }

        // Thu ngân đổi tên in hóa đơn thật sự → vẫn bị chặn.
        await using (var db = Fx.NewDb())
        {
            var ctl = Sell(db, store, "Cashier", Cashier);
            var got = Data(await ctl.GetSellSettings());
            var node = System.Text.Json.Nodes.JsonNode.Parse(got.ExtraJson!)!;
            node["receiptStore"]!["address"] = "Địa chỉ khác";
            var extra = node.ToJsonString();
            var saved = await ctl.SaveSellSettings(new PosSellIndustryController.SellSettingsSaveDto(
                SellProfile: got.SellProfile, ExtraJson: extra, ApplyProfileDefaults: false));
            Assert.Equal(403, Status(saved));
        }
    }

    // ── 16. Quyền «Thiết lập lương» chỉ ghi khóa lương ────────────────────

    [Fact]
    public async Task Salary_only_user_writes_only_salary_keys()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var salaryOnly = new Perms(("SalarySettings", ModulePermissionAction.Edit), ("SalarySettings", ModulePermissionAction.View));
        var system = new Perms(("SystemSettings", ModulePermissionAction.Edit));
        static UpsertAppSettingRequest Req(string key, string value) => new(key, value, null, "system", "string", 0, false);

        await using var db = Fx.NewDb();
        var salaryCtl = WithPerms(new SettingsController(null!, db), store, "Manager", salaryOnly);
        Assert.Equal(403, Status(await salaryCtl.UpsertAppSetting(Req("leave_approval_levels", "3"))));
        Assert.Equal(403, Status(await salaryCtl.UpsertAppSetting(Req("settings_hub_sidebar_layout", "{}"))));
        Assert.IsType<OkObjectResult>((await salaryCtl.UpsertAppSetting(Req("overtime_rate", "2"))).Result);
        Assert.IsType<OkObjectResult>((await salaryCtl.UpsertAppSetting(Req("attendance_shift_punch_slots", "{}"))).Result);

        var systemCtl = WithPerms(new SettingsController(null!, db), store, "Manager", system);
        Assert.IsType<OkObjectResult>((await systemCtl.UpsertAppSetting(Req("leave_approval_levels", "3"))).Result);

        Assert.Equal("2", Assert.Single(await db.AppSettings.AsNoTracking()
            .Where(s => s.StoreId == store && s.Key == "overtime_rate").Select(s => s.Value).ToListAsync()));
        Assert.Equal("3", Assert.Single(await db.AppSettings.AsNoTracking()
            .Where(s => s.StoreId == store && s.Key == "leave_approval_levels").Select(s => s.Value).ToListAsync()));
    }
}
