using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Quản lý nhận thông báo khi một nhân viên chấm công: quản lý phòng ban (phòng của nhân viên và 2 cấp trên) và quản lý
/// trực tiếp (tối đa 3 cấp).
/// <para>Chỉ đọc đúng những người trên đường đi. Trước đây mỗi lượt chấm nạp TOÀN BỘ hồ sơ nhân viên của cửa hàng (mọi cột)
/// rồi dò lại tài khoản cho mọi nhân viên chưa có tài khoản — công ty 1.000 người vào ca là hàng nghìn lần như vậy trong vài phút.</para>
/// </summary>
internal static class AttendanceNotifyTargets
{
    /// <summary>Số cấp cha đi thêm, tính cả cấp đầu là 3.</summary>
    const int ParentLevels = 2;

    sealed record Person(Guid Id, Guid? BossId, Guid? DepartmentId, Guid? UserId, string? Code, string? Phone);

    /// <summary>Tài khoản quản lý của từng nhân viên trong <paramref name="employeeIds"/> (không gồm chính nhân viên).</summary>
    public static async Task<Dictionary<Guid, HashSet<Guid>>> ManagersAsync(
        ZKTecoDbContext db, Guid? storeId, IReadOnlyCollection<Guid> employeeIds, ILogger logger, CancellationToken ct = default)
    {
        var start = employeeIds.Where(id => id != Guid.Empty).Distinct().ToList();
        var result = start.ToDictionary(id => id, _ => new HashSet<Guid>());
        if (start.Count == 0) return result;

        var people = new Dictionary<Guid, Person>();
        async Task LoadAsync(IEnumerable<Guid> ids, bool anyStore = false)
        {
            var need = ids.Where(id => id != Guid.Empty && !people.ContainsKey(id)).Distinct().ToList();
            if (need.Count == 0) return;
            var q = db.Employees.AsNoTracking().Where(e => need.Contains(e.Id));
            if (!anyStore && storeId.HasValue) q = q.Where(e => e.StoreId == storeId);
            foreach (var p in await q.Select(e => new Person(e.Id, e.DirectManagerEmployeeId, e.DepartmentId,
                         e.ApplicationUserId, e.EmployeeCode, e.PhoneNumber)).ToListAsync(ct))
                people[p.Id] = p;
        }

        // Quản lý trực tiếp: đi lên từng cấp, mỗi cấp một truy vấn cho mọi nhân viên của lô.
        await LoadAsync(start);
        var frontier = start;
        for (var i = 0; i <= ParentLevels && frontier.Count > 0; i++)
        {
            frontier = frontier.Where(people.ContainsKey).Select(id => people[id].BossId ?? Guid.Empty)
                .Where(id => id != Guid.Empty).Distinct().ToList();
            await LoadAsync(frontier);
        }

        // Quản lý phòng ban.
        var departments = new Dictionary<Guid, (Guid? Parent, Guid? Manager)>();
        if (start.Any(id => people.TryGetValue(id, out var p) && p.DepartmentId.HasValue))
        {
            departments = await db.Departments.AsNoTracking()
                .Where(d => !storeId.HasValue || d.StoreId == storeId)
                .Select(d => new { d.Id, d.ParentDepartmentId, d.ManagerId })
                .ToDictionaryAsync(d => d.Id, d => (d.ParentDepartmentId, d.ManagerId), ct);
        }
        var departmentManagers = start.ToDictionary(id => id,
            id => people.TryGetValue(id, out var p) ? DepartmentChain(departments, p.DepartmentId) : []);
        await LoadAsync(departmentManagers.Values.SelectMany(v => v), anyStore: true);

        await LinkMissingAccountsAsync(db, storeId, people, logger, ct);

        foreach (var id in start)
        {
            foreach (var m in departmentManagers[id].Concat(BossChain(people, id)))
                if (people.TryGetValue(m, out var boss) && boss.UserId is Guid u && u != Guid.Empty)
                    result[id].Add(u);
        }
        return result;
    }

    static List<Guid> DepartmentChain(Dictionary<Guid, (Guid? Parent, Guid? Manager)> map, Guid? departmentId)
    {
        var managers = new List<Guid>();
        var visited = new HashSet<Guid>();
        for (var i = 0; i <= ParentLevels && departmentId is Guid id && visited.Add(id) && map.TryGetValue(id, out var d); i++)
        {
            if (d.Manager is Guid m && m != Guid.Empty) managers.Add(m);
            departmentId = d.Parent;
        }
        return managers;
    }

    static IEnumerable<Guid> BossChain(Dictionary<Guid, Person> people, Guid employeeId)
    {
        var visited = new HashSet<Guid> { employeeId };
        var current = people.GetValueOrDefault(employeeId)?.BossId;
        for (var i = 0; i <= ParentLevels && current is Guid id && id != Guid.Empty && visited.Add(id); i++)
        {
            if (!people.TryGetValue(id, out var p)) yield break;
            yield return id;
            current = p.BossId;
        }
    }

    /// <summary>
    /// Hồ sơ chưa gắn tài khoản: tìm tài khoản cùng cửa hàng có tên đăng nhập / số điện thoại trùng mã hoặc số điện thoại
    /// nhân viên rồi gắn vào hồ sơ. Chỉ xét những người trên đường đi (trước đây dò lại cả cửa hàng ở mỗi lượt chấm).
    /// </summary>
    static async Task LinkMissingAccountsAsync(
        ZKTecoDbContext db, Guid? storeId, Dictionary<Guid, Person> people, ILogger logger, CancellationToken ct)
    {
        if (!storeId.HasValue) return;
        var orphans = people.Values.Where(p => p.UserId == null && !string.IsNullOrWhiteSpace(p.Code)).ToList();
        if (orphans.Count == 0) return;
        try
        {
            var codes = orphans.Select(o => o.Code!).Distinct().ToList();
            var phones = orphans.Where(o => !string.IsNullOrWhiteSpace(o.Phone)).Select(o => o.Phone!).Distinct().ToList();
            var users = await db.Users.AsNoTracking()
                .Where(u => u.IsActive && u.StoreId == storeId &&
                            (codes.Contains(u.UserName!) || codes.Contains(u.PhoneNumber!) || phones.Contains(u.PhoneNumber!)))
                .Select(u => new { u.Id, u.UserName, u.PhoneNumber })
                .ToListAsync(ct);
            if (users.Count == 0) return;
            var ids = users.Select(u => u.Id).ToList();
            var taken = (await db.Employees.AsNoTracking()
                    .Where(e => e.ApplicationUserId != null && ids.Contains(e.ApplicationUserId.Value))
                    .Select(e => e.ApplicationUserId!.Value).ToListAsync(ct))
                .ToHashSet();
            foreach (var o in orphans)
            {
                var match = users.FirstOrDefault(u =>
                    u.UserName == o.Code || (u.PhoneNumber != null && u.PhoneNumber == o.Code) ||
                    (!string.IsNullOrEmpty(o.Phone) && u.PhoneNumber == o.Phone));
                if (match == null || !taken.Add(match.Id)) continue;
                // Ghi đúng một cột: trước đây ghi lại cả hồ sơ đã đọc, đè mất phần người khác vừa sửa.
                var row = await db.Employees.AsTracking()
                    .FirstOrDefaultAsync(e => e.Id == o.Id && e.StoreId == storeId && e.ApplicationUserId == null, ct);
                if (row == null) continue;
                row.ApplicationUserId = match.Id;
                try
                {
                    await db.SaveChangesAsync(ct);
                    people[o.Id] = o with { UserId = match.Id };
                    logger.LogInformation("Auto-linked Employee {EmpId} (Code={Code}) to ApplicationUser {UserId}", o.Id, o.Code, match.Id);
                }
                finally
                {
                    db.Entry(row).State = EntityState.Detached;
                }
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Auto-link Employee->ApplicationUser failed for store {StoreId}", storeId);
        }
    }
}
