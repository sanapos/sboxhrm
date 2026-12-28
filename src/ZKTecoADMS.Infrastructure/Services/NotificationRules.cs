using System.Collections.Concurrent;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Chủ cửa hàng bật / tắt một loại thông báo cho mọi nhân viên, một vai trò hoặc một nhân viên, ở mọi chi nhánh hoặc riêng một chi
/// nhánh. <paramref name="BranchId"/> null = mọi chi nhánh. Có <paramref name="UserId"/> thì là quy tắc riêng của người đó, không thì
/// theo <paramref name="Role"/> (vai trò hệ thống, chức danh riêng của cửa hàng, hoặc <see cref="NotificationRuleSet.Everyone"/>).
/// </summary>
public sealed record NotificationRule(Guid? BranchId, string? Role, Guid? UserId, string Category, bool Enabled);

/// <summary>Bộ quy tắc của một cửa hàng.</summary>
public sealed class NotificationRuleSet(IReadOnlyList<NotificationRule> rules)
{
    public static readonly NotificationRuleSet Empty = new([]);

    /// <summary>«Vai trò» của quy tắc áp cho mọi nhân viên (trừ chủ).</summary>
    public const string Everyone = "*";

    public IReadOnlyList<NotificationRule> Rules => rules;

    /// <summary>Có quy tắc riêng cho chi nhánh → phải biết chi nhánh của việc / của người nhận.</summary>
    public bool UsesBranches => rules.Any(r => r.BranchId != null);

    /// <summary>
    /// Chủ đã đặt gì cho người này; null = chưa đặt (nhận bình thường, nhân viên tự bật tắt). Cụ thể hơn thì thắng: người, rồi vai
    /// trò, rồi mọi nhân viên; ở mỗi bậc, phần riêng của chi nhánh thắng phần của mọi chi nhánh.
    /// </summary>
    public bool? For(Guid? userId, string? roleKey, Guid? branchId, string category) =>
        First(Levels(userId, roleKey, branchId), category);

    /// <summary>Đặt riêng đúng cho đối tượng này; null = không đặt riêng.</summary>
    public bool? Own(Guid? userId, string? roleKey, Guid? branchId, string category) =>
        First(Levels(userId, roleKey, branchId).Take(1), category);

    /// <summary>Giá trị đối tượng này nhận từ các mức chung hơn khi không đặt riêng.</summary>
    public bool Inherited(Guid? userId, string? roleKey, Guid? branchId, string category) =>
        First(Levels(userId, roleKey, branchId).Skip(1), category) ?? true;

    bool? First(IEnumerable<(Guid? User, string? Role, Guid? Branch)> levels, string category)
    {
        foreach (var (user, role, branch) in levels)
            if (Find(user, role, branch, category) is bool set) return set;
        return null;
    }

    static IEnumerable<(Guid? User, string? Role, Guid? Branch)> Levels(Guid? userId, string? roleKey, Guid? branchId)
    {
        if (userId != null)
        {
            if (branchId != null) yield return (userId, null, branchId);
            yield return (userId, null, null);
        }
        if (!string.IsNullOrEmpty(roleKey) && roleKey != Everyone)
        {
            if (branchId != null) yield return (null, roleKey, branchId);
            yield return (null, roleKey, null);
        }
        if (branchId != null) yield return (null, Everyone, branchId);
        yield return (null, Everyone, null);
    }

    bool? Find(Guid? userId, string? role, Guid? branchId, string category)
    {
        foreach (var r in rules)
            if (r.BranchId == branchId && r.UserId == userId
                && (userId != null || string.Equals(r.Role, role, StringComparison.OrdinalIgnoreCase))
                && string.Equals(r.Category, category, StringComparison.OrdinalIgnoreCase))
                return r.Enabled;
        return null;
    }
}

/// <summary>
/// Đọc / ghi quy tắc thông báo của cửa hàng — một dòng AppSettings (StoreId, khóa <see cref="Key"/>) dạng JSON, cùng cách với
/// «Cảnh báo cho chủ»: không thêm bảng, một cửa hàng chỉ có vài chục quy tắc.
/// </summary>
public static class NotificationRuleSettings
{
    public const string Key = "notification_rules";

    static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    /// <summary>Bộ nhớ 60 giây: mỗi thông báo đều đọc. Không dùng IMemoryCache (SizeLimit).</summary>
    static readonly ConcurrentDictionary<Guid, (NotificationRuleSet Set, DateTime At)> Cache = new();
    static readonly TimeSpan CacheFor = TimeSpan.FromSeconds(60);

    /// <summary>Cả bộ quy tắc nằm trong một dòng: hai lần lưu sát nhau phải nối tiếp, không thì lần sau ghi đè mất lần trước.</summary>
    static readonly SemaphoreSlim Gate = new(1, 1);

    public static NotificationRuleSet Parse(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return NotificationRuleSet.Empty;
        try
        {
            var rules = JsonSerializer.Deserialize<List<NotificationRule>>(json, Json);
            return rules is { Count: > 0 }
                ? new NotificationRuleSet(rules.Where(r => !string.IsNullOrWhiteSpace(r.Category)).ToList())
                : NotificationRuleSet.Empty;
        }
        catch (JsonException)
        {
            return NotificationRuleSet.Empty;
        }
    }

    public static async Task<NotificationRuleSet> GetAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        if (Cache.TryGetValue(storeId, out var hit) && DateTime.UtcNow - hit.At < CacheFor) return hit.Set;
        var raw = await db.AppSettings.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Key == Key)
            .Select(s => s.Value)
            .FirstOrDefaultAsync(ct);
        var set = Parse(raw);
        Cache[storeId] = (set, DateTime.UtcNow);
        return set;
    }

    /// <summary>
    /// Thay toàn bộ quy tắc của MỘT đối tượng (một vai trò hoặc một nhân viên) ở một chi nhánh / mọi chi nhánh.
    /// </summary>
    public static async Task<NotificationRuleSet> ReplaceAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, string? role, Guid? userId,
        IReadOnlyDictionary<string, bool> values, string? by, CancellationToken ct = default)
    {
        await Gate.WaitAsync(ct);
        try { return await ReplaceCoreAsync(db, storeId, branchId, role, userId, values, by, ct); }
        finally { Gate.Release(); }
    }

    static async Task<NotificationRuleSet> ReplaceCoreAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, string? role, Guid? userId,
        IReadOnlyDictionary<string, bool> values, string? by, CancellationToken ct)
    {
        // AsTracking: DbContext mặc định NoTracking — thiếu thì sửa dòng có sẵn không được lưu.
        var row = await db.AppSettings.IgnoreQueryFilters().AsTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Key == Key, ct);
        var kept = Parse(row?.Value).Rules
            .Where(r => !(r.BranchId == branchId && r.UserId == userId
                          && (userId != null || string.Equals(r.Role, role, StringComparison.OrdinalIgnoreCase))))
            .ToList();
        kept.AddRange(values.Select(v => new NotificationRule(branchId, userId == null ? role : null, userId, v.Key, v.Value)));
        var json = JsonSerializer.Serialize(kept, Json);
        var now = DateTime.UtcNow;
        if (row != null)
        {
            row.Value = json;
            row.IsActive = true;
            row.Deleted = null;
            row.UpdatedAt = now;
            row.UpdatedBy = by;
        }
        else
        {
            db.AppSettings.Add(new AppSettings
            {
                Id = Guid.NewGuid(), StoreId = storeId, Key = Key, Value = json, Group = "Notifications", DataType = "json",
                Description = "Loại thông báo chủ cửa hàng bật / tắt cho từng vai trò, nhân viên, chi nhánh",
                IsPublic = false, IsActive = true, CreatedAt = now, CreatedBy = by,
            });
        }
        await db.SaveChangesAsync(ct);
        var set = new NotificationRuleSet(kept);
        Cache[storeId] = (set, DateTime.UtcNow);
        return set;
    }

    /// <summary>Cho test: bỏ bộ nhớ đệm.</summary>
    public static void Forget(Guid storeId) => Cache.TryRemove(storeId, out _);
}

/// <summary>
/// Ai không được báo (đổ chuông, popup, Zalo) một loại thông báo: chủ đã tắt loại đó cho vai trò / nhân viên / chi nhánh, hoặc
/// chính người đó tự tắt. Thông báo vẫn được lưu để xem lại trong mục Thông báo.
/// </summary>
public static class NotificationMutes
{
    /// <param name="branchId">Chi nhánh của việc; null = lấy chi nhánh của từng người nhận.</param>
    public static async Task<HashSet<Guid>> MutedAsync(
        ZKTecoDbContext db, Guid? storeId, IReadOnlyCollection<Guid> userIds, string? categoryCode, Guid? branchId = null,
        CancellationToken ct = default)
    {
        var topic = NotificationCategoryCodes.Topic(categoryCode);
        if (topic == null || userIds.Count == 0) return [];

        var muted = await SelfMutedAsync(db, storeId, userIds, topic, ct);
        if (storeId is not Guid sid) return muted;
        var rules = await NotificationRuleSettings.GetAsync(db, sid, ct);
        if (rules.Rules.Count == 0) return muted;

        var people = await db.Users.AsNoTracking().Where(u => userIds.Contains(u.Id))
            .Select(u => new { u.Id, u.Role, u.PermissionRole }).ToListAsync(ct);
        var home = rules.UsesBranches && branchId == null ? await HomeBranchAsync(db, sid, userIds, ct) : null;
        foreach (var p in people)
            if (!ModulePermissionDefaults.IsSuperRole(p.Role) // quy tắc không áp cho chủ
                && rules.For(p.Id, RoleKey(p.Role, p.PermissionRole), branchId ?? home?.Invoke(p.Id), topic) == false)
                muted.Add(p.Id);
        return muted;
    }

    /// <summary>Trong <paramref name="topics"/>, loại nào chủ đã tắt cho người này (xét theo chi nhánh họ làm việc).</summary>
    public static async Task<HashSet<string>> OwnerOffAsync(
        ZKTecoDbContext db, Guid? storeId, Guid userId, IEnumerable<string> topics, CancellationToken ct = default)
    {
        if (storeId is not Guid sid) return [];
        var rules = await NotificationRuleSettings.GetAsync(db, sid, ct);
        if (rules.Rules.Count == 0) return [];
        var me = await db.Users.AsNoTracking().Where(u => u.Id == userId)
            .Select(u => new { u.Role, u.PermissionRole }).FirstOrDefaultAsync(ct);
        if (me == null || ModulePermissionDefaults.IsSuperRole(me.Role)) return [];
        var branch = rules.UsesBranches ? (await HomeBranchAsync(db, sid, [userId], ct))(userId) : null;
        return topics.Where(t => rules.For(userId, RoleKey(me.Role, me.PermissionRole), branch, t) == false)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>Chi nhánh đang làm việc của từng tài khoản; chưa gán = trụ sở.</summary>
    static async Task<Func<Guid, Guid?>> HomeBranchAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Guid> userIds, CancellationToken ct)
    {
        var headquarter = BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId, ct));
        var homes = new Dictionary<Guid, Guid?>();
        foreach (var e in await db.Employees.IgnoreQueryFilters().AsNoTracking()
                     .Where(e => e.StoreId == storeId && e.Deleted == null && e.ApplicationUserId != null
                                 && userIds.Contains(e.ApplicationUserId.Value))
                     .Select(e => new { UserId = e.ApplicationUserId!.Value, e.BranchId }).ToListAsync(ct))
            homes[e.UserId] = e.BranchId;
        return id => homes.GetValueOrDefault(id) ?? headquarter;
    }

    /// <summary>Chức danh riêng thắng vai trò (cùng cách xét bảng quyền).</summary>
    public static string? RoleKey(string? role, string? title) => string.IsNullOrWhiteSpace(title) ? role : title;

    static async Task<HashSet<Guid>> SelfMutedAsync(
        ZKTecoDbContext db, Guid? storeId, IReadOnlyCollection<Guid> userIds, string topic, CancellationToken ct)
    {
        var parent = NotificationCategoryCodes.ParentTopic(topic);
        var rows = await db.NotificationPreferences.IgnoreQueryFilters().AsNoTracking()
            .Where(p => userIds.Contains(p.UserId) && (p.CategoryCode == topic || p.CategoryCode == parent)
                        && (p.StoreId == null || p.StoreId == storeId))
            .Select(p => new { p.UserId, p.CategoryCode, p.IsEnabled, p.StoreId, At = p.UpdatedAt ?? p.CreatedAt })
            .ToListAsync(ct);
        // Nhóm con thắng công tắc «Bán hàng» cũ; dòng của cửa hàng thắng dòng chung; rồi dòng sửa gần nhất.
        return rows.GroupBy(r => r.UserId)
            .Where(g => !g.OrderBy(r => r.CategoryCode == topic ? 0 : 1).ThenBy(r => r.StoreId == null ? 1 : 0)
                .ThenByDescending(r => r.At).First().IsEnabled)
            .Select(g => g.Key).ToHashSet();
    }
}
