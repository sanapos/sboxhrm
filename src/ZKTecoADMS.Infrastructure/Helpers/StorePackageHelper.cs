using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Helpers;

/// <summary>
/// Resolve gói dịch vụ của cửa hàng và enforce giới hạn người dùng / thiết bị.
/// </summary>
public static class StorePackageHelper
{
    private static readonly JsonSerializerOptions JsonOpts = new() { PropertyNameCaseInsensitive = true };

    public static List<string> NormalizeFcmCategories(IEnumerable<string>? categories)
    {
        if (categories == null) return [];
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var raw in categories)
        {
            var n = Application.Constants.NotificationCategoryCodes.Normalize(raw)
                    ?? (raw ?? "").Trim().ToLowerInvariant();
            if (n.Length > 0) set.Add(n);
        }
        return set.ToList();
    }

    /// <summary>Giới hạn riêng của cửa hàng; trường null = theo gói dịch vụ.</summary>
    public sealed record StoreLimitOverrides(
        int? MaxUsers = null, int? MaxDevices = null, int? MaxAccessDevices = null, int? MaxBranches = null,
        bool? AllowFcm = null, List<string>? FcmCategories = null)
    {
        public bool IsEmpty => MaxUsers == null && MaxDevices == null && MaxAccessDevices == null
                               && MaxBranches == null && AllowFcm == null && FcmCategories == null;
    }

    /// <summary>Giới hạn đang áp dụng thật = riêng cửa hàng ?? gói ?? giá trị lưu trên cửa hàng. 0 = không giới hạn.</summary>
    public sealed record EffectiveLimits(
        int MaxUsers, int MaxDevices, int MaxAccessDevices, int MaxBranches, bool AllowFcm, List<string> FcmCategories,
        bool BranchesOverridden, bool UsersOverridden, bool DevicesOverridden, bool FcmOverridden);

    public static StoreLimitOverrides ParseLimitOverrides(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new StoreLimitOverrides();
        try
        {
            return JsonSerializer.Deserialize<StoreLimitOverrides>(json, JsonOpts) ?? new StoreLimitOverrides();
        }
        catch
        {
            return new StoreLimitOverrides();
        }
    }

    /// <summary>null khi không còn giới hạn riêng nào (xóa cột cho gọn).</summary>
    public static string? SerializeLimitOverrides(StoreLimitOverrides o)
    {
        if (o.IsEmpty) return null;
        return JsonSerializer.Serialize(o, new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
        });
    }

    public static EffectiveLimits ResolveLimits(Store store)
    {
        var ov = ParseLimitOverrides(store.LimitOverridesJson);
        var pkg = store.ServicePackage;
        var cats = ov.FcmCategories != null
            ? NormalizeFcmCategories(ov.FcmCategories)
            : DeserializeModules(pkg?.AllowedFcmCategories ?? store.AllowedFcmCategories);
        return new EffectiveLimits(
            Math.Max(0, ov.MaxUsers ?? pkg?.MaxUsers ?? store.MaxUsers),
            Math.Max(0, ov.MaxDevices ?? pkg?.MaxDevices ?? store.MaxDevices),
            Math.Max(0, ov.MaxAccessDevices ?? pkg?.MaxAccessDevices ?? store.MaxAccessDevices),
            Math.Max(0, ov.MaxBranches ?? pkg?.MaxBranches ?? store.MaxBranches),
            ov.AllowFcm ?? pkg?.AllowFcm ?? store.AllowFcm,
            cats,
            ov.MaxBranches != null, ov.MaxUsers != null, ov.MaxDevices != null,
            ov.AllowFcm != null || ov.FcmCategories != null);
    }

    /// <summary>
    /// Đặt số tài khoản / máy chấm công của một cửa hàng (0 = không giới hạn). Cửa hàng có gói thì gói quyết định nên phải
    /// ghi thành giới hạn riêng — trước đây chỉ ghi vào cửa hàng, báo thành công mà không có tác dụng.
    /// Bằng đúng số của gói = bỏ giới hạn riêng. <c>null</c> = không đổi.
    /// </summary>
    public static void SetStoreLimits(Store store, int? maxUsers, int? maxDevices, ServicePackage? package = null)
    {
        var pkg = package ?? store.ServicePackage;
        if (pkg == null && store.ServicePackageId == null)
        {
            if (maxUsers.HasValue) store.MaxUsers = maxUsers.Value;
            if (maxDevices.HasValue) store.MaxDevices = maxDevices.Value;
            return;
        }
        var ov = ParseLimitOverrides(store.LimitOverridesJson);
        if (maxUsers.HasValue) ov = ov with { MaxUsers = maxUsers == pkg?.MaxUsers ? null : maxUsers };
        if (maxDevices.HasValue) ov = ov with { MaxDevices = maxDevices == pkg?.MaxDevices ? null : maxDevices };
        store.LimitOverridesJson = SerializeLimitOverrides(ov);
    }

    /// <summary>
    /// Số tài khoản / máy ghi trên khóa bản quyền: RỘNG hơn gói thì cửa hàng được theo khóa, hẹp hơn thì theo gói
    /// (nhiều khóa cũ mang số mặc định nhỏ hơn gói). <paramref name="oldUsers"/>/<paramref name="oldDevices"/> là số ghi
    /// trên cửa hàng trước lần kích này: giới hạn riêng đang bằng đúng số đó là do khóa trước để lại → bỏ, tính theo khóa mới.
    /// </summary>
    public static void ApplyKeyLimits(Store store, ServicePackage? pkg, int keyUsers, int keyDevices, int oldUsers, int oldDevices)
    {
        if (pkg == null)
        {
            store.MaxUsers = keyUsers;
            store.MaxDevices = keyDevices;
            return;
        }
        static bool Wider(int key, int package) => package > 0 && (key <= 0 || key > package);
        var ov = ParseLimitOverrides(store.LimitOverridesJson);
        if (ov.MaxUsers == oldUsers) ov = ov with { MaxUsers = null };
        if (ov.MaxDevices == oldDevices) ov = ov with { MaxDevices = null };
        if (Wider(keyUsers, pkg.MaxUsers) && (ov.MaxUsers is not { } u || Wider(keyUsers, u)))
        {
            ov = ov with { MaxUsers = keyUsers };
            store.MaxUsers = keyUsers;
        }
        if (Wider(keyDevices, pkg.MaxDevices) && (ov.MaxDevices is not { } d || Wider(keyDevices, d)))
        {
            ov = ov with { MaxDevices = keyDevices };
            store.MaxDevices = keyDevices;
        }
        store.LimitOverridesJson = SerializeLimitOverrides(ov);
    }

    /// <summary>
    /// Máy đang chiếm suất của cửa hàng. Không tính «máy» ảo của Chấm công Mobile (hệ thống tự tạo, seri MOB-…) —
    /// trước đây dùng chấm công điện thoại là mất một suất máy chấm công.
    /// </summary>
    public static IQueryable<Device> CountedDevices(this IQueryable<Device> devices, Guid storeId) =>
        devices.Where(d => d.StoreId == storeId && d.IsActive && d.IsClaimed
                           && d.SerialNumber != "MOBILE" && !d.SerialNumber.StartsWith("MOB-"));

    /// <summary>
    /// Lý do cửa hàng không nhận thêm được máy này; null = được. Máy đang chiếm suất của chính cửa hàng thì không tính lại.
    /// Mọi đường nhận máy (thêm máy, nhận máy đã tự kết nối, bật lại, quản trị / đại lý gán) đều gọi.
    /// </summary>
    public static async Task<string?> DenyTakeDeviceAsync(
        ZKTecoDbContext db, Guid storeId, Device device, CancellationToken cancellationToken = default)
    {
        if (device.StoreId == storeId && device.IsActive && device.IsClaimed) return null;
        var (ok, error) = await CanAddDeviceAsync(db, storeId, cancellationToken);
        return ok ? null : error;
    }

    public sealed record PackageDataRetention(int RunHour, int AttendanceMonths, int SaleOrderMonths);

    public static PackageDataRetention ParseRetention(string? json)
    {
        if (string.IsNullOrWhiteSpace(json))
            return new PackageDataRetention(3, 0, 0);
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var hour = root.TryGetProperty("runHour", out var h) && h.TryGetInt32(out var hv) ? hv : 3;
            var att = root.TryGetProperty("attendanceMonths", out var a) && a.TryGetInt32(out var av) ? av : 0;
            var sales = root.TryGetProperty("saleOrderMonths", out var s) && s.TryGetInt32(out var sv) ? sv : 0;
            return new PackageDataRetention(Math.Clamp(hour, 0, 23), Math.Clamp(att, 0, 120), Math.Clamp(sales, 0, 120));
        }
        catch
        {
            return new PackageDataRetention(3, 0, 0);
        }
    }

    public static string SerializeRetention(int runHour, int attendanceMonths, int saleOrderMonths)
    {
        var payload = new
        {
            runHour = Math.Clamp(runHour, 0, 23),
            attendanceMonths = Math.Clamp(attendanceMonths, 0, 120),
            saleOrderMonths = Math.Clamp(saleOrderMonths, 0, 120),
        };
        return JsonSerializer.Serialize(payload, JsonOpts);
    }

    public static List<string> DeserializeModules(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            return JsonSerializer.Deserialize<List<string>>(json, JsonOpts) ?? [];
        }
        catch
        {
            return [];
        }
    }

    /// <summary>
    /// App cũ chỉ hiện menu Thiết lập Sbox khi gói có mã SettingsHub.
    /// Gói đã tick ca / máy in / mẫu in… thì coi như có SettingsHub khi trả my-modules.
    /// </summary>
    public static readonly string[] SettingsMenuModules =
    [
        "ShiftSetup",
        "Holiday",
        "Device",
        "Allowance",
        "PenaltySetup",
        "Insurance",
        "Tax",
        "ProductSalary",
        "SalarySettings",
        "Branch",
        "Geofence",
        "SystemSettings",
        "NotificationSettings",
        "AIGemini",
        "PosPrintTemplates",
        "PosPrinters",
        "PosStorePrinters",
        "PosEInvoice",
        "PosShipping",
        "PosCustomerDisplay",
    ];

    public static List<string> WithSettingsHubMenu(List<string> modules)
    {
        if (modules.Count == 0) return modules;
        if (modules.Contains("SettingsHub", StringComparer.OrdinalIgnoreCase)) return modules;
        if (!modules.Any(m => SettingsMenuModules.Contains(m, StringComparer.OrdinalIgnoreCase)))
            return modules;
        var copy = new List<string>(modules) { "SettingsHub" };
        return copy;
    }

    /// <summary>Gói + chức năng cấp thêm riêng − chức năng chặn riêng của cửa hàng.</summary>
    public static List<string> ApplyStoreOverrides(Store store, List<string> packageModules)
    {
        var extra = DeserializeModules(store.ExtraModules);
        var blocked = DeserializeModules(store.BlockedModules);
        if (extra.Count == 0 && blocked.Count == 0) return packageModules;
        var set = new List<string>(packageModules);
        foreach (var e in extra)
            if (!set.Contains(e, StringComparer.OrdinalIgnoreCase)) set.Add(e);
        set.RemoveAll(m => blocked.Contains(m, StringComparer.OrdinalIgnoreCase));
        return set;
    }

    public static async Task<List<string>> ResolveAllowedModulesAsync(
        ZKTecoDbContext db,
        Guid storeId,
        CancellationToken cancellationToken = default)
    {
        var store = await db.Stores
            .AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId, cancellationToken);

        if (store == null)
            return FeatureModuleCatalog.SelfServiceModuleCodes.ToList();

        if (store.ServicePackage != null)
        {
            var modules = ApplyStoreOverrides(store, DeserializeModules(store.ServicePackage.AllowedModules));
            return modules.Count > 0
                ? WithSettingsHubMenu(modules)
                : FeatureModuleCatalog.SelfServiceModuleCodes.ToList();
        }

        var trial = await db.ServicePackages
            .AsNoTracking()
            .Where(p => p.IsActive && p.Name == "Dùng thử")
            .OrderByDescending(p => p.CreatedAt)
            .FirstOrDefaultAsync(cancellationToken);

        if (trial != null)
        {
            var trialModules = ApplyStoreOverrides(store, DeserializeModules(trial.AllowedModules));
            if (trialModules.Count > 0) return WithSettingsHubMenu(trialModules);
        }

        return FeatureModuleCatalog.SelfServiceModuleCodes.ToList();
    }

    /// <summary>
    /// Gói có gồm chức năng không — MỘT luật dùng chung cho mọi lớp chặn (middleware theo đường dẫn, thuộc tính quyền).
    /// Tài khoản + Phân quyền luôn có khi gói đã có chức năng để phân: chủ gói bán hàng vẫn phải tạo thu ngân và phân
    /// quyền được (trước đây middleware cho qua nhưng thuộc tính quyền chặn «Gói không bao gồm Role»).
    /// </summary>
    public static bool PackageIncludes(IReadOnlyCollection<string> allowed, string module)
    {
        if (FeatureModuleCatalog.IsSelfService(module)) return true;
        if (allowed.Contains(module, StringComparer.OrdinalIgnoreCase)) return true;
        return FeatureModuleCatalog.IsStoreAdministration(module)
               && allowed.Any(m => !FeatureModuleCatalog.IsSelfService(m));
    }

    public static async Task<bool> IsModuleAllowedAsync(
        ZKTecoDbContext db,
        Guid storeId,
        string moduleCode,
        CancellationToken cancellationToken = default)
    {
        if (FeatureModuleCatalog.IsSelfService(moduleCode)) return true;

        var allowed = await ResolveAllowedModulesAsync(db, storeId, cancellationToken);
        return PackageIncludes(allowed, moduleCode);
    }

    public static async Task<(bool Ok, string? Error)> CanAddUserAsync(
        ZKTecoDbContext db,
        Guid storeId,
        CancellationToken cancellationToken = default)
    {
        var store = await db.Stores.AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId, cancellationToken);
        if (store == null) return (false, "Không tìm thấy cửa hàng.");

        // Prefer the higher of store vs package so a package upgrade is honored even if
        // Store.MaxUsers was not re-synced yet (legacy data after editing ServicePackage).
        var maxUsers = ResolveLimits(store).MaxUsers;
        if (maxUsers <= 0) return (true, null);

        // Only active accounts occupy package seats (deactivated free a slot).
        var current = await db.Users.CountAsync(
            u => u.StoreId == storeId && u.IsActive,
            cancellationToken);

        if (current >= maxUsers)
        {
            return (false,
                $"Cửa hàng đã đạt giới hạn {maxUsers} tài khoản người dùng theo gói dịch vụ. Vui lòng nâng cấp gói hoặc liên hệ quản trị.");
        }

        return (true, null);
    }

    public static async Task<(bool Ok, string? Error)> CanAddDeviceAsync(
        ZKTecoDbContext db,
        Guid storeId,
        CancellationToken cancellationToken = default)
    {
        var storeWithPkg = await db.Stores.AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId, cancellationToken);
        if (storeWithPkg == null) return (false, "Không tìm thấy cửa hàng.");

        var maxDevices = ResolveLimits(storeWithPkg).MaxDevices;
        if (maxDevices <= 0) return (true, null);

        var current = await db.Devices.CountedDevices(storeId).CountAsync(cancellationToken);

        if (current >= maxDevices)
        {
            return (false,
                $"Cửa hàng đã đạt giới hạn {maxDevices} thiết bị chấm công theo gói dịch vụ. Vui lòng nâng cấp gói hoặc liên hệ quản trị.");
        }

        return (true, null);
    }

    public static void ApplyToStore(Store store, ServicePackage package)
    {
        store.MaxUsers = package.MaxUsers;
        store.MaxDevices = package.MaxDevices;
        store.MaxAccessDevices = package.MaxAccessDevices;
        store.AllowWeb = package.AllowWeb;
        store.AllowMobile = package.AllowMobile;
        store.MaxBranches = package.MaxBranches;
        store.AllowFcm = package.AllowFcm;
        store.AllowedFcmCategories = string.IsNullOrWhiteSpace(package.AllowedFcmCategories)
            ? "[]"
            : package.AllowedFcmCategories;
    }

    public static async Task<(bool Ok, string? Error)> CanAddBranchAsync(
        ZKTecoDbContext db,
        Guid storeId,
        CancellationToken cancellationToken = default)
    {
        var store = await db.Stores.AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId, cancellationToken);
        if (store == null) return (false, "Không tìm thấy cửa hàng.");

        var limits = ResolveLimits(store);
        var max = limits.MaxBranches;
        if (max <= 0) return (true, null);

        var current = await db.Branches.CountAsync(
            b => b.StoreId == storeId && b.Deleted == null,
            cancellationToken);
        if (current >= max)
        {
            var source = limits.BranchesOverridden
                ? "do quản trị thiết lập cho cửa hàng"
                : $"theo gói dịch vụ{(store.ServicePackage != null ? $" «{store.ServicePackage.Name}»" : "")}";
            return (false,
                $"Cửa hàng đã dùng hết {max} chi nhánh được phép ({current}/{max}) {source}. Vui lòng nâng cấp gói hoặc liên hệ quản trị để tăng số chi nhánh.");
        }

        return (true, null);
    }

    public static bool IsWebPlatform(string? platform)
    {
        var p = (platform ?? "").Trim().ToLowerInvariant();
        return p is "web" or "browser" or "desktop";
    }

    public static bool IsMobilePlatform(string? platform)
    {
        var p = (platform ?? "").Trim().ToLowerInvariant();
        return p is "android" or "ios" or "pos" or "mobile" or "flutter";
    }

    public static Task<(bool Ok, string? Error)> EnsureAccessAllowedAsync(
        ZKTecoDbContext db,
        Guid storeId,
        Guid userId,
        string? platform,
        string? deviceKey,
        string? deviceName,
        CancellationToken cancellationToken = default) =>
        EnsureAccessAllowedAsync(db, storeId, userId, platform, deviceKey, deviceName, null, cancellationToken);

    /// <summary>Số khóa cũ tối đa nhận trong một lần gộp (một máy có tối đa vài app SBOX).</summary>
    public const int MaxAliasKeys = 10;

    static string NormalizeDeviceKey(string? key)
    {
        var k = (key ?? "").Trim();
        return k.Length > 80 ? k[..80] : k;
    }

    /// <summary>
    /// Kiểm / ghi thiết bị truy cập khi đăng nhập. <paramref name="aliasKeys"/>: khóa cũ của các app SBOX khác trên
    /// CÙNG máy (app gửi kèm sau khi chuyển sang khóa chung) — dòng còn hoạt động của các khóa đó được gộp vào dòng
    /// của <paramref name="deviceKey"/> (không tính suất nữa, app bản cũ còn dùng khóa cũ vẫn chạy như cùng máy).
    /// </summary>
    public static Task<(bool Ok, string? Error)> EnsureAccessAllowedAsync(
        ZKTecoDbContext db,
        Guid storeId,
        Guid userId,
        string? platform,
        string? deviceKey,
        string? deviceName,
        IEnumerable<string>? aliasKeys,
        CancellationToken cancellationToken = default) =>
        EnsureAccessAllowedAsync(db, storeId, userId, platform, deviceKey, deviceName, aliasKeys, false, cancellationToken);

    /// <param name="mergeOnly">
    /// Làm mới phiên: chỉ gộp khi máy đang có dòng còn hiệu lực (dòng khóa chung hoặc một dòng khóa cũ). Không tạo /
    /// mở lại dòng cho máy đã bị gỡ — máy bị gỡ vẫn phải đăng nhập lại (kiểm hạn mức).
    /// </param>
    public static async Task<(bool Ok, string? Error)> EnsureAccessAllowedAsync(
        ZKTecoDbContext db,
        Guid storeId,
        Guid userId,
        string? platform,
        string? deviceKey,
        string? deviceName,
        IEnumerable<string>? aliasKeys,
        bool mergeOnly,
        CancellationToken cancellationToken = default)
    {
        var store = await db.Stores.AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId, cancellationToken);
        if (store == null) return (false, "Không tìm thấy cửa hàng.");

        var allowWeb = store.ServicePackage?.AllowWeb ?? store.AllowWeb;
        var allowMobile = store.ServicePackage?.AllowMobile ?? store.AllowMobile;
        var maxAccess = ResolveLimits(store).MaxAccessDevices;

        var p = (platform ?? "").Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(p))
            return (true, null);

        if (IsWebPlatform(p) && !allowWeb)
            return (false, "Gói dịch vụ không cho phép đăng nhập bằng trình duyệt web.");
        if (IsMobilePlatform(p) && !allowMobile)
            return (false, "Gói dịch vụ không cho phép đăng nhập bằng ứng dụng mobile / POS.");

        var key = NormalizeDeviceKey(deviceKey);
        if (key.Length == 0)
            return (true, null);

        var existing = await db.StoreAccessDevices
            .IgnoreQueryFilters()
            .AsTracking()
            .FirstOrDefaultAsync(d => d.StoreId == storeId && d.DeviceKey == key,
                cancellationToken);
        // Khóa này đã gộp vào khóa chung của máy (app bản cũ đăng nhập lại bằng khóa riêng) → dùng dòng của máy.
        if (existing?.MergedIntoKey is { Length: > 0 } mergedInto && mergedInto != key)
        {
            var canonical = await db.StoreAccessDevices
                .IgnoreQueryFilters()
                .AsTracking()
                .FirstOrDefaultAsync(d => d.StoreId == storeId && d.DeviceKey == mergedInto, cancellationToken);
            if (canonical != null && canonical.MergedIntoKey == null)
            {
                key = canonical.DeviceKey;
                existing = canonical;
            }
        }

        // Làm mới phiên: máy đã bị gỡ (Thiết bị truy cập) phải đăng nhập lại — không mở lại dù client gửi kèm khóa
        // của dòng khác còn hiệu lực (khóa cũ do client tự khai, có thể là khóa của máy khác trong cửa hàng).
        if (mergeOnly && existing != null && (existing.Deleted != null || !existing.IsActive))
            return (false, null);

        // Khóa cũ của các app khác trên cùng máy: dòng còn tính suất sẽ gộp vào dòng của máy.
        var aliases = (aliasKeys ?? [])
            .Select(NormalizeDeviceKey)
            .Where(k => k.Length > 0 && k != key)
            .Distinct(StringComparer.Ordinal)
            .Take(MaxAliasKeys)
            .ToList();
        var aliasRows = aliases.Count == 0
            ? []
            : await db.StoreAccessDevices
                .IgnoreQueryFilters()
                .AsTracking()
                .Where(d => d.StoreId == storeId && aliases.Contains(d.DeviceKey)
                            && d.Deleted == null && d.IsActive && d.MergedIntoKey == null)
                .ToListAsync(cancellationToken);

        if (mergeOnly && aliasRows.Count == 0 && existing == null)
            return (false, null);

        var limitMessage =
            $"Cửa hàng đã đạt giới hạn {maxAccess} thiết bị truy cập theo gói dịch vụ. Vui lòng gỡ thiết bị cũ trong Thiết lập SBOX hoặc nâng cấp gói.";
        var now = DateTime.UtcNow;
        var name = string.IsNullOrWhiteSpace(deviceName) ? null : deviceName.Trim();
        if (name is { Length: > 200 }) name = name[..200];

        if (existing != null)
        {
            var wasReleased = existing.Deleted != null || !existing.IsActive;
            if (wasReleased)
            {
                // Dòng các app khác trên cùng máy sắp gộp vào đây → nhả suất của chúng trước khi so hạn mức.
                var used = await CountActiveAccessDevicesAsync(db, storeId, cancellationToken) - aliasRows.Count;
                if (maxAccess > 0 && used >= maxAccess)
                    return (false, limitMessage);
            }
            existing.UserId = userId;
            existing.Platform = p;
            if (name != null) existing.DeviceName = name;
            existing.LastSeenAt = now;
            existing.IsActive = true;
            existing.Deleted = null;
            existing.DeletedBy = null;
            existing.MergedIntoKey = null;
            existing.Apps = MergeApps(existing.Apps, AppToken(name, p));
            MergeAliasRows(existing, aliasRows, now);
            await SaveAccessDevicesAsync(db, cancellationToken);
            return (true, null);
        }

        var current = await CountActiveAccessDevicesAsync(db, storeId, cancellationToken) - aliasRows.Count;
        if (maxAccess > 0 && current >= maxAccess)
            return (false, limitMessage);

        var row = new StoreAccessDevice
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            UserId = userId,
            DeviceKey = key,
            Platform = p,
            DeviceName = name,
            LastSeenAt = now,
            IsActive = true,
            CreatedBy = userId.ToString(),
            Apps = AppToken(name, p),
        };
        db.StoreAccessDevices.Add(row);
        MergeAliasRows(row, aliasRows, now);
        await SaveAccessDevicesAsync(db, cancellationToken);
        return (true, null);
    }

    /// <summary>
    /// Lưu thay đổi thiết bị truy cập. Hai app trên cùng máy đăng nhập / làm mới cùng lúc có thể cùng tạo dòng khóa
    /// chung (trùng chỉ mục StoreId + DeviceKey): dòng kia đã ghi máy này → bỏ thay đổi của mình, không làm hỏng
    /// đăng nhập (DbContext còn dùng tiếp để tạo token).
    /// </summary>
    static async Task SaveAccessDevicesAsync(ZKTecoDbContext db, CancellationToken ct)
    {
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException)
        {
            foreach (var e in db.ChangeTracker.Entries<StoreAccessDevice>().ToList())
                e.State = EntityState.Detached;
        }
    }

    /// <summary>Gộp dòng khóa cũ (cùng máy) vào dòng của máy: không tính suất, nhớ app đã dùng.</summary>
    static void MergeAliasRows(StoreAccessDevice target, List<StoreAccessDevice> aliasRows, DateTime now)
    {
        foreach (var a in aliasRows)
        {
            target.Apps = MergeApps(target.Apps, a.Apps ?? AppToken(a.DeviceName, a.Platform));
            a.MergedIntoKey = target.DeviceKey;
            a.IsActive = false;
            a.UpdatedAt = now;
            a.UpdatedBy = "merge-device-key";
        }
    }

    /// <summary>Một mục trong <see cref="StoreAccessDevice.Apps"/>: «tên app|nền tảng».</summary>
    public static string AppToken(string? name, string? platform)
    {
        var n = (name ?? "").Replace("|", " ").Replace(";", " ").Trim();
        var p = (platform ?? "").Replace("|", " ").Replace(";", " ").Trim().ToLowerInvariant();
        return n.Length == 0 && p.Length == 0 ? "" : $"{n}|{p}";
    }

    /// <summary>Hợp danh sách app (không trùng, mới nhất cuối), tối đa 400 ký tự.</summary>
    public static string? MergeApps(string? current, string? add)
    {
        var list = ParseApps(current).Select(a => AppToken(a.Name, a.Platform)).ToList();
        foreach (var t in (add ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (t.Length == 0) continue;
            list.RemoveAll(x => string.Equals(x, t, StringComparison.OrdinalIgnoreCase));
            list.Add(t);
        }
        while (list.Count > 0 && string.Join(';', list).Length > 400) list.RemoveAt(0);
        return list.Count == 0 ? null : string.Join(';', list);
    }

    /// <summary>Đọc <see cref="StoreAccessDevice.Apps"/> thành (tên app, nền tảng).</summary>
    public static List<(string Name, string Platform)> ParseApps(string? apps) =>
        (apps ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(t =>
            {
                var i = t.IndexOf('|');
                return i < 0 ? (t, "") : (t[..i].Trim(), t[(i + 1)..].Trim());
            })
            .Where(t => t.Item1.Length > 0 || t.Item2.Length > 0)
            .ToList();

    /// <summary>
    /// Khóa máy có bị gỡ khỏi cửa hàng không. Khóa đã gộp vào khóa chung của máy → theo trạng thái dòng của máy.
    /// </summary>
    public static async Task<bool> IsAccessDeviceReleasedAsync(
        ZKTecoDbContext db, Guid storeId, string? deviceKey, CancellationToken cancellationToken = default)
    {
        var key = NormalizeDeviceKey(deviceKey);
        if (key.Length == 0) return false;
        var row = await db.StoreAccessDevices.IgnoreQueryFilters().AsNoTracking()
            .Where(d => d.StoreId == storeId && d.DeviceKey == key)
            .Select(d => new { d.Deleted, d.IsActive, d.MergedIntoKey })
            .FirstOrDefaultAsync(cancellationToken);
        if (row == null) return false;
        if (row.MergedIntoKey is { Length: > 0 } into && into != key)
        {
            var canonical = await db.StoreAccessDevices.IgnoreQueryFilters().AsNoTracking()
                .Where(d => d.StoreId == storeId && d.DeviceKey == into)
                .Select(d => new { d.Deleted, d.IsActive })
                .FirstOrDefaultAsync(cancellationToken);
            return canonical != null && (canonical.Deleted != null || !canonical.IsActive);
        }
        return row.Deleted != null || !row.IsActive;
    }

    public static Task<int> CountActiveAccessDevicesAsync(
        ZKTecoDbContext db,
        Guid storeId,
        CancellationToken cancellationToken = default) =>
        db.StoreAccessDevices.CountAsync(
            d => d.StoreId == storeId && d.Deleted == null && d.IsActive,
            cancellationToken);

    public static async Task<(int Used, int Max, bool Unlimited)> GetAccessDeviceQuotaAsync(
        ZKTecoDbContext db,
        Guid storeId,
        CancellationToken cancellationToken = default)
    {
        var store = await db.Stores.AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId, cancellationToken);
        var max = store == null ? 0 : ResolveLimits(store).MaxAccessDevices;
        var used = await CountActiveAccessDevicesAsync(db, storeId, cancellationToken);
        return (used, max, max <= 0);
    }

    public static async Task<bool> CanSendFcmAsync(
        ZKTecoDbContext db,
        Guid storeId,
        string? categoryCode,
        CancellationToken cancellationToken = default)
    {
        var store = await db.Stores.AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId, cancellationToken);
        if (store == null) return false;

        var limits = ResolveLimits(store);
        if (!limits.AllowFcm) return false;

        var allowed = limits.FcmCategories;
        if (allowed.Count == 0) return true;

        var code = Application.Constants.NotificationCategoryCodes.Normalize(categoryCode)
                   ?? (categoryCode ?? "").Trim().ToLowerInvariant();
        if (allowed.Contains(code, StringComparer.OrdinalIgnoreCase)) return true;
        // 11/2026 thông báo ca / lịch / đổi ca chuyển từ «attendance» / «approval» sang «shift», phiếu phạt
        // thưởng-phạt từ «payroll» / «transaction» sang «penalty», duyệt tăng ca từ «approval» sang «overtime».
        // Gói đã chọn nhóm cũ vẫn phải nhận các thông báo này như trước.
        return LegacyFcmCategories.TryGetValue(code, out var legacy)
               && legacy.Any(l => allowed.Contains(l, StringComparer.OrdinalIgnoreCase));
    }

    static readonly Dictionary<string, string[]> LegacyFcmCategories = new(StringComparer.OrdinalIgnoreCase)
    {
        ["shift"] = ["attendance", "approval"],
        ["penalty"] = ["payroll", "transaction"],
        ["overtime"] = ["approval"],
    };
}
