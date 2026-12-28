using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Chọn người nhận thông báo của một việc trong cửa hàng: tài khoản còn hoạt động, thấy được chi nhánh của việc đó, có
/// quyền xem việc đó. Trước đây mỗi nơi tự lọc theo vai trò trong CẢ cửa hàng nên quản lý chi nhánh A nhận đơn bán, chấm
/// công, lệch ca của chi nhánh B (bấm vào thì «Không tìm thấy đơn hàng»), trưởng phòng không có quyền bán hàng vẫn thấy tiền.
/// <para>Phạm vi chi nhánh phải khớp <c>BranchContextMiddleware</c> (dữ liệu người đó xem được trên app): chủ, giám đốc, kế toán
/// xem mọi chi nhánh; người khác xem chi nhánh mình quản lý / được phân quyền / đang làm việc, kèm chi nhánh con; chưa gán
/// chi nhánh nào = trụ sở. Việc chưa gắn chi nhánh cũng thuộc trụ sở. Cửa hàng không dùng chi nhánh thì không lọc.</para>
/// </summary>
public static class NotifyRecipients
{
    /// <summary>Chủ cửa hàng, giám đốc.</summary>
    public static readonly string[] OwnerRoles = [nameof(Roles.Admin), nameof(Roles.Director)];

    /// <summary>Chủ, giám đốc, quản lý, trưởng phòng.</summary>
    public static readonly string[] ManagerRoles =
        [nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.Manager), nameof(Roles.DepartmentHead)];

    /// <summary>Vai trò xem mọi chi nhánh (cùng danh sách với BranchContextMiddleware — có kiểm thử so hai bên).</summary>
    public static readonly IReadOnlySet<string> AllBranchRoles = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.SuperAdmin), nameof(Roles.Agent), nameof(Roles.Accountant),
    };

    /// <summary>Tài khoản đang xét. <paramref name="Title"/> = chức danh riêng (PermissionRole), null = theo vai trò.</summary>
    public sealed record Person(Guid Id, string? Role, string? Title);

    /// <summary>Quyền cần có để nhận thông báo; có quyền ở một trong các chức năng <paramref name="Or"/> cũng được.</summary>
    public readonly record struct Need(string Module, ModulePermissionAction Action = ModulePermissionAction.View, string[]? Or = null);

    /// <summary>
    /// Việc riêng của một nhân viên (thưởng phạt, lương): người có vai trò trong <paramref name="SuperiorRoles"/> chỉ nhận khi nhân viên
    /// đó là cấp dưới hoặc thuộc phòng mình, cùng phạm vi với danh sách trong app. Danh sách đã chặn mà thông báo vẫn gửi thì trưởng
    /// phòng đọc được tên và số tiền của nhân viên phòng khác ngay trên màn hình khóa.
    /// </summary>
    /// <param name="ByAccount">Tính cả người quản lý ghi ở tài khoản (luật xem phiếu lương).</param>
    public sealed record Subject(Guid? EmployeeId, Guid? UserId, string[] SuperiorRoles, bool ByAccount = false);

    /// <summary>
    /// Tài khoản có vai trò trong <paramref name="roles"/> (null = mọi vai trò), thấy chi nhánh <paramref name="branchId"/> (null = trụ sở) và có
    /// quyền <paramref name="need"/>; cộng chủ cửa hàng.
    /// </summary>
    /// <param name="ownerAnywhere">
    /// true: chủ đứng tên cửa hàng vẫn nhận dù tài khoản đang gắn cửa hàng khác (việc cần chủ biết: đơn từ, thu chi, cảnh báo).
    /// false: chỉ khi chủ gắn đúng cửa hàng này (từng đơn bán — chủ nhiều cửa hàng không bị dội).
    /// </param>
    /// <param name="about">Việc riêng của một nhân viên: xem <see cref="Subject"/>.</param>
    public static async Task<List<Guid>> PickAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, IReadOnlyCollection<string>? roles, Need? need = null,
        bool ownerAnywhere = false, Guid? exclude = null, CancellationToken ct = default, Subject? about = null)
    {
        var people = await PeopleAsync(db, storeId, roles, ct);
        if (need is { } n) people = await WithPermissionAsync(db, storeId, people, n, ct);
        people = await InBranchAsync(db, storeId, branchId, people, ct);
        if (about != null) people = await SuperiorsAsync(db, storeId, about, need, people, ct);
        var ids = people.Select(p => p.Id).ToList();
        if (await OwnerAsync(db, storeId, ownerAnywhere, ct) is Guid owner && !ids.Contains(owner)) ids.Add(owner);
        if (exclude.HasValue) ids.Remove(exclude.Value);
        return ids;
    }

    static async Task<List<Person>> SuperiorsAsync(
        ZKTecoDbContext db, Guid storeId, Subject about, Need? need, List<Person> people, CancellationToken ct)
    {
        bool Limited(Person p) => about.SuperiorRoles.Contains(p.Role ?? "", StringComparer.OrdinalIgnoreCase);
        if (!people.Any(Limited)) return people;
        var who = await db.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId
                && (about.EmployeeId != null ? e.Id == about.EmployeeId : about.UserId != null && e.ApplicationUserId == about.UserId))
            .Select(e => new { e.Id, UserId = e.ApplicationUserId }).FirstOrDefaultAsync(ct);
        var account = about.UserId ?? who?.UserId;
        // Quyền phòng ban cấp cho đúng chức năng của việc này cũng mở phạm vi, như lúc mở màn đó trong app.
        var modules = new RequestModuleScope();
        if (need is { } n) modules.Add([n.Module, .. n.Or ?? []]);
        var scope = new DataScopeService(db, modules);
        async Task<bool> AboveAsync(Guid user) =>
            (who != null && (await scope.GetSubordinateEmployeeIdsAsync(user, storeId)).Contains(who.Id))
            || (about.ByAccount && account is Guid a
                && await db.Users.AsNoTracking().AnyAsync(u => u.Id == a && u.ManagerId == user && u.StoreId == storeId, ct));

        var kept = new List<Person>();
        foreach (var p in people)
            if (!Limited(p) || await AboveAsync(p.Id)) kept.Add(p);
        return kept;
    }

    /// <summary>Tài khoản đang hoạt động của cửa hàng theo vai trò; <paramref name="roles"/> null = mọi vai trò.</summary>
    public static Task<List<Person>> PeopleAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<string>? roles = null, CancellationToken ct = default)
    {
        var q = db.Users.AsNoTracking().Where(u => u.IsActive && u.StoreId == storeId);
        if (roles != null) q = q.Where(u => u.Role != null && roles.Contains(u.Role));
        return q.OrderBy(u => u.CreatedAt).Select(u => new Person(u.Id, u.Role, u.PermissionRole)).ToListAsync(ct);
    }

    /// <summary>Chủ đứng tên cửa hàng (còn hoạt động).</summary>
    public static async Task<Guid?> OwnerAsync(ZKTecoDbContext db, Guid storeId, bool anywhere, CancellationToken ct = default)
    {
        var owner = await db.Stores.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.Id == storeId).Select(s => s.OwnerId).FirstOrDefaultAsync(ct);
        if (owner is not Guid id || id == Guid.Empty) return null;
        return await db.Users.AsNoTracking()
            .AnyAsync(u => u.Id == id && u.IsActive && (anywhere || u.StoreId == storeId), ct) ? id : null;
    }

    /// <summary>Người đang thao tác có phải chủ: vai trò Admin (hoặc quản trị hệ thống), hoặc đứng tên cửa hàng.</summary>
    public static async Task<bool> IsOwnerAsync(
        ZKTecoDbContext db, Guid storeId, Guid userId, string? role, CancellationToken ct = default) =>
        ModulePermissionDefaults.IsSuperRole(role)
        || await db.Stores.IgnoreQueryFilters().AsNoTracking().AnyAsync(s => s.Id == storeId && s.OwnerId == userId, ct);

    /// <summary>Giữ lại tài khoản còn hoạt động trong danh sách (giữ thứ tự).</summary>
    public static async Task<List<Guid>> ActiveAsync(ZKTecoDbContext db, IReadOnlyCollection<Guid> ids, CancellationToken ct = default)
    {
        if (ids.Count == 0) return [];
        var live = (await db.Users.AsNoTracking().Where(u => ids.Contains(u.Id) && u.IsActive).Select(u => u.Id).ToListAsync(ct))
            .ToHashSet();
        return ids.Where(live.Contains).Distinct().ToList();
    }

    /// <summary>Lọc danh sách tài khoản theo chi nhánh của việc.</summary>
    public static async Task<List<Guid>> InBranchAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, IReadOnlyCollection<Guid> userIds, CancellationToken ct = default)
    {
        if (userIds.Count == 0) return [];
        var people = await db.Users.AsNoTracking().Where(u => userIds.Contains(u.Id))
            .Select(u => new Person(u.Id, u.Role, u.PermissionRole)).ToListAsync(ct);
        return (await InBranchAsync(db, storeId, branchId, people, ct)).Select(p => p.Id).ToList();
    }

    /// <inheritdoc cref="InBranchAsync(ZKTecoDbContext, Guid, Guid?, IReadOnlyCollection{Guid}, CancellationToken)"/>
    public static async Task<List<Person>> InBranchAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, IReadOnlyCollection<Person> people, CancellationToken ct = default)
    {
        var limited = people.Where(p => !AllBranchRoles.Contains(p.Role ?? "")).ToList();
        if (limited.Count == 0) return people.ToList();
        var branches = await db.Branches.IgnoreQueryFilters().AsNoTracking()
            .Where(b => b.StoreId == storeId && b.Deleted == null)
            .OrderByDescending(b => b.IsHeadquarter).ThenBy(b => b.SortOrder).ThenBy(b => b.CreatedAt)
            .Select(b => new BranchRow(b.Id, b.ParentBranchId, b.ManagerId, b.IsHeadquarter, b.IsActive))
            .ToListAsync(ct);
        if (branches.Count == 0) return people.ToList(); // cửa hàng chưa dùng chi nhánh

        var hq = Headquarter(branches);
        var target = branchId is Guid b0 && branches.Any(b => b.Id == b0) ? b0 : hq;
        var covering = SelfAndParents(branches, target); // thấy một trong các chi nhánh này = thấy chi nhánh của việc

        var ids = limited.Select(p => p.Id).ToList();
        var employees = await db.Employees.IgnoreQueryFilters().AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null && e.ApplicationUserId != null && ids.Contains(e.ApplicationUserId.Value))
            .Select(e => new { e.Id, UserId = e.ApplicationUserId!.Value, e.BranchId })
            .ToListAsync(ct);
        var perms = await db.BranchPermissions.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.IsActive && p.CanView && ids.Contains(p.UserId) && (p.StoreId == storeId || p.StoreId == null))
            .Select(p => new { p.UserId, p.BranchId, p.IncludeChildren })
            .ToListAsync(ct);

        var live = branches.Select(b => b.Id).ToHashSet();
        bool Sees(Person person)
        {
            var mine = employees.Where(e => e.UserId == person.Id).ToList();
            var own = mine.Where(e => e.BranchId is Guid id && live.Contains(id)).Select(e => e.BranchId!.Value).ToList();
            var managed = branches.Where(b => b.ManagerId is Guid m && mine.Any(e => e.Id == m)).Select(b => b.Id).ToList();
            var granted = perms.Where(p => p.UserId == person.Id && (p.BranchId == null || live.Contains(p.BranchId.Value))).ToList();
            if (own.Count == 0 && managed.Count == 0 && granted.Count == 0) return target == hq;
            return own.Any(covering.Contains) || managed.Any(covering.Contains)
                || granted.Any(p => p.BranchId == null || p.BranchId == target
                    || (p.IncludeChildren && covering.Contains(p.BranchId.Value)));
        }
        return people.Where(p => AllBranchRoles.Contains(p.Role ?? "") || Sees(p)).ToList();
    }

    /// <summary>
    /// Lọc theo quyền chức năng, một lần cho cả danh sách: chức danh riêng, dòng của cửa hàng thắng dòng chung, quyền cấp theo phòng
    /// ban như <see cref="ModulePermissionService"/>. Không bao giờ rộng hơn quyền thật. Quyền duyệt đơn, bán hàng, thu chi thì khớp
    /// đúng; các quyền xem suy ra từ module khác (PosProducts, Attendance, Employee, Department, Device, SalarySettings) cố ý bỏ qua:
    /// người chỉ xem ké danh mục để làm việc khác không cần được báo.
    /// </summary>
    public static async Task<List<Person>> WithPermissionAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Person> people, Need need, CancellationToken ct = default)
    {
        var rest = people.Where(p => !ModulePermissionDefaults.IsSuperRole(p.Role)).ToList();
        if (rest.Count == 0) return people.ToList();

        string[] wanted = [need.Module, .. need.Or ?? []];
        var modules = wanted.SelectMany(RelatedModules).Distinct().ToArray();
        var titles = rest.Select(p => p.Title).OfType<string>().Where(t => t.Length > 0).Distinct().ToList();
        // Chức danh đã xóa (không còn bảng quyền) → dùng lại vai trò, như StoreTitleHelper.
        HashSet<string> liveTitles = titles.Count == 0
            ? []
            : (await db.RolePermissions.IgnoreQueryFilters().AsNoTracking()
                .Where(r => r.StoreId == storeId && r.IsActive && titles.Contains(r.RoleName))
                .Select(r => r.RoleName).Distinct().ToListAsync(ct)).ToHashSet();
        string KeyOf(Person p) => p.Title is { Length: > 0 } t && liveTitles.Contains(t) ? t : p.Role ?? "";

        var keys = rest.Select(KeyOf).Distinct().ToList();
        var ids = rest.Select(p => p.Id).ToList();
        var roleRows = await (
            from r in db.RolePermissions.IgnoreQueryFilters().AsNoTracking()
            join m in db.Permissions.IgnoreQueryFilters().AsNoTracking() on r.PermissionId equals m.Id
            where r.IsActive && keys.Contains(r.RoleName) && modules.Contains(m.Module)
                  && (r.StoreId == storeId || r.StoreId == null)
            select new Row(r.RoleName, null, r.StoreId, m.Module, r.CanView, r.CanCreate, r.CanEdit, r.CanDelete, r.CanExport, r.CanApprove)
        ).ToListAsync(ct);
        var deptRows = await (
            from d in db.DepartmentPermissions.IgnoreQueryFilters().AsNoTracking()
            join m in db.Permissions.IgnoreQueryFilters().AsNoTracking() on d.PermissionId equals m.Id
            where d.IsActive && ids.Contains(d.UserId) && modules.Contains(m.Module)
                  && (d.StoreId == storeId || d.StoreId == null)
            select new Row(null, d.UserId, d.StoreId, m.Module, d.CanView, d.CanCreate, d.CanEdit, d.CanDelete, d.CanExport, d.CanApprove)
        ).ToListAsync(ct);

        bool Allowed(Person p)
        {
            var key = KeyOf(p);
            var map = modules.ToDictionary(m => m, m =>
            {
                var role = roleRows.Where(r => r.RoleName == key && r.Module == m).OrderBy(r => r.StoreId == null ? 1 : 0).FirstOrDefault();
                var all = deptRows.Where(d => d.UserId == p.Id && d.Module == m).ToList();
                if (role != null) all.Add(role);
                return new ModulePermissionDto
                {
                    Module = m,
                    CanView = all.Any(x => x.View), CanCreate = all.Any(x => x.Create), CanEdit = all.Any(x => x.Edit),
                    CanDelete = all.Any(x => x.Delete), CanExport = all.Any(x => x.Export), CanApprove = all.Any(x => x.Approve),
                };
            }, StringComparer.Ordinal);
            return wanted.Any(m => Has(map[m], need.Action) || ModulePermissionImplicitGrants.TryGrant(m, need.Action, map));
        }
        static bool Has(ModulePermissionDto own, ModulePermissionAction action) => action switch
        {
            ModulePermissionAction.View => own.CanView,
            ModulePermissionAction.Create => own.CanCreate,
            ModulePermissionAction.Edit => own.CanEdit,
            ModulePermissionAction.Delete => own.CanDelete,
            ModulePermissionAction.Export => own.CanExport,
            ModulePermissionAction.Approve => own.CanApprove,
            _ => false,
        };
        return people.Where(p => ModulePermissionDefaults.IsSuperRole(p.Role) || Allowed(p)).ToList();
    }

    /// <summary>Tên chi nhánh để ghi vào thông báo; null khi cửa hàng có không quá một chi nhánh.</summary>
    public static async Task<string?> BranchLabelAsync(ZKTecoDbContext db, Guid storeId, Guid? branchId, CancellationToken ct = default)
    {
        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId, ct);
        if (branches.Count(b => b.IsActive) < 2) return null;
        var id = branches.Any(b => b.Id == branchId) ? branchId : BranchStockService.ResolveHeadquarter(branches);
        var name = branches.FirstOrDefault(b => b.Id == id)?.Name.Trim();
        return string.IsNullOrEmpty(name) ? null : name;
    }

    /// <summary>
    /// Chi nhánh của nhân viên (null = trụ sở / cửa hàng không dùng chi nhánh). Nhận id nhân viên, không có thì theo tài khoản.
    /// </summary>
    public static Task<Guid?> EmployeeBranchAsync(
        ZKTecoDbContext db, Guid storeId, Guid? employeeId, Guid? userId, CancellationToken ct = default) =>
        db.Employees.IgnoreQueryFilters().AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null
                && (employeeId != null ? e.Id == employeeId : userId != null && e.ApplicationUserId == userId))
            .Select(e => e.BranchId).FirstOrDefaultAsync(ct);

    sealed record BranchRow(Guid Id, Guid? ParentBranchId, Guid? ManagerId, bool IsHeadquarter, bool IsActive);

    sealed record Row(string? RoleName, Guid? UserId, Guid? StoreId, string Module,
        bool View, bool Create, bool Edit, bool Delete, bool Export, bool Approve);

    static Guid Headquarter(List<BranchRow> branches) =>
        (branches.FirstOrDefault(b => b.IsHeadquarter && b.IsActive)
         ?? branches.FirstOrDefault(b => b.IsHeadquarter)
         ?? branches.FirstOrDefault(b => b.ParentBranchId == null && b.IsActive)
         ?? branches[0]).Id;

    static HashSet<Guid> SelfAndParents(List<BranchRow> branches, Guid id)
    {
        var chain = new HashSet<Guid>();
        for (Guid? cur = id; cur is Guid c && chain.Add(c); cur = branches.FirstOrDefault(b => b.Id == c)?.ParentBranchId) { }
        return chain;
    }

    /// <summary>
    /// Chức năng cần đọc để xét quyền suy ra của <paramref name="module"/>; những quyền suy ra cố ý bỏ qua: xem
    /// <see cref="WithPermissionAsync"/>.
    /// </summary>
    internal static string[] RelatedModules(string module) => module switch
    {
        "CashTransaction" => ["CashTransaction", "BankAccount"],
        "AttendanceCorrection" or "AttendanceApproval" => ["AttendanceCorrection", "AttendanceApproval"],
        "WorkSchedule" or "ScheduleApproval" => ["WorkSchedule", "ScheduleApproval"],
        "MobileAttendance" or "MobileAttendanceApproval" or "MobileDeviceRegistration" =>
            ["MobileAttendance", "MobileAttendanceApproval", "MobileDeviceRegistration"],
        _ when module.StartsWith("Pos", StringComparison.Ordinal) && module != "PosProducts" => [module, "PosProducts"],
        _ => [module],
    };
}
