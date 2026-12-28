using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Ai nhận thông báo chấm công của một lô lượt chấm: chính nhân viên, quản lý phòng ban / trực tiếp của người đó
/// (<see cref="AttendanceNotifyTargets"/>), và chủ, giám đốc, quản lý có quyền xem chấm công, thấy được chi nhánh của nhân viên.
/// </summary>
internal sealed class AttendanceAudience
{
    /// <summary><paramref name="Muted"/>: đã tắt loại chấm công → chỉ lưu, không báo.</summary>
    public sealed record Target(Guid UserId, bool Muted);

    static readonly string[] OverseerRoles = [nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.Manager)];

    readonly Dictionary<Guid, List<Target>> _byEmployee = [];
    List<Target> _unknown = [];

    /// <summary>Người nhận lượt chấm của nhân viên này; null = mã chấm công chưa gắn hồ sơ nào.</summary>
    public IReadOnlyList<Target> For(Employee? employee) =>
        employee == null ? _unknown : _byEmployee.GetValueOrDefault(employee.Id) ?? [];

    public static async Task<AttendanceAudience> LoadAsync(
        ZKTecoDbContext db, Device device, IReadOnlyCollection<Employee?> employees, ILogger logger, CancellationToken ct = default)
    {
        var result = new AttendanceAudience();
        if (device.StoreId is not Guid storeId) return result;
        var known = employees.OfType<Employee>().DistinctBy(e => e.Id).ToList();
        var bosses = await AttendanceNotifyTargets.ManagersAsync(db, storeId, known.Select(e => e.Id).ToList(), logger, ct);

        foreach (var branch in known.GroupBy(e => e.BranchId))
        {
            var overseers = await OverseersAsync(db, storeId, branch.Key, "Attendance", ct);
            var people = branch.ToDictionary(e => e.Id, e =>
            {
                var ids = new HashSet<Guid>(overseers);
                if (bosses.TryGetValue(e.Id, out var chain)) ids.UnionWith(chain);
                if (e.ApplicationUserId is Guid self) ids.Add(self);
                return ids;
            });
            var all = people.Values.SelectMany(v => v).Distinct().ToList();
            var active = (await NotifyRecipients.ActiveAsync(db, all, ct)).ToHashSet();
            var muted = await NotificationMutes.MutedAsync(db, storeId, active, "attendance", branch.Key, ct);
            foreach (var (employeeId, ids) in people)
                result._byEmployee[employeeId] = ids.Where(active.Contains).Select(id => new Target(id, muted.Contains(id))).ToList();
        }

        if (employees.Any(e => e == null))
        {
            // Mã chưa gắn hồ sơ: báo người trông các chi nhánh có nhân viên khai trên máy này.
            var ids = await ForDeviceAsync(db, storeId, device.Id, "Attendance", ct);
            var muted = await NotificationMutes.MutedAsync(db, storeId, ids, "attendance", ct: ct);
            result._unknown = ids.Select(id => new Target(id, muted.Contains(id))).ToList();
        }
        return result;
    }

    /// <summary>Chủ, giám đốc, quản lý xem được <paramref name="module"/> và thấy chi nhánh này.</summary>
    static Task<List<Guid>> OverseersAsync(ZKTecoDbContext db, Guid storeId, Guid? branchId, string module, CancellationToken ct) =>
        NotifyRecipients.PickAsync(db, storeId, branchId, OverseerRoles, new(module), ct: ct);

    /// <summary>
    /// Chủ, giám đốc, quản lý trông máy chấm công này. Máy không ghi chi nhánh → lấy các chi nhánh của nhân viên khai trên máy;
    /// máy chưa khai ai = trụ sở.
    /// </summary>
    public static async Task<List<Guid>> ForDeviceAsync(
        ZKTecoDbContext db, Guid storeId, Guid deviceId, string module, CancellationToken ct = default)
    {
        var branches = await db.DeviceUsers.AsNoTracking()
            .Where(u => u.DeviceId == deviceId && u.Employee != null && u.Employee.StoreId == storeId)
            .Select(u => u.Employee!.BranchId).Distinct().ToListAsync(ct);
        if (branches.Count == 0) branches.Add(null);
        var ids = new List<Guid>();
        foreach (var branch in branches)
            ids.AddRange(await OverseersAsync(db, storeId, branch, module, ct));
        return ids.Distinct().ToList();
    }
}
