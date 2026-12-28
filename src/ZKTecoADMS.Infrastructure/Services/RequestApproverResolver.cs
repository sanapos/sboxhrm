using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Infrastructure.Services;

/// <inheritdoc cref="INotificationTargetResolver"/>
public sealed class RequestApproverResolver(ZKTecoDbContext db, IDataScopeService dataScope) : INotificationTargetResolver
{
    const int MaxHops = 8;

    public async Task<IReadOnlyCollection<Guid>> ResolveManagersAsync(
        Guid? employeeApplicationUserId, Guid? storeId, int hierarchyLevels = 2, CancellationToken cancellationToken = default)
    {
        if (storeId is not Guid sid) return [];
        if (employeeApplicationUserId is not Guid user || user == Guid.Empty)
            return await OwnersAsync(sid, null, null, cancellationToken);
        return (await RouteAsync(new RequestRouteQuery(sid, null, user), hierarchyLevels, cancellationToken)).Everyone;
    }

    public Task<RequestRoute> RouteAsync(RequestRouteQuery query, CancellationToken cancellationToken = default) =>
        RouteAsync(query, 2, cancellationToken);

    public async Task<List<Guid>> NextApproversAsync(Guid? assignedUserId, RequestRouteQuery query, CancellationToken cancellationToken = default)
    {
        if (assignedUserId is Guid id && await db.Users.AsNoTracking()
                .AnyAsync(u => u.Id == id && u.IsActive && u.StoreId == query.StoreId, cancellationToken)) return [id];
        var employee = query.EmployeeId == null ? query.EmployeeUserId : await db.Employees.IgnoreQueryFilters().AsNoTracking()
            .Where(e => e.Id == query.EmployeeId).Select(e => e.ApplicationUserId).FirstOrDefaultAsync(cancellationToken);
        return await OwnersAsync(query.StoreId, employee, query.ApproveModules, cancellationToken);
    }

    async Task<RequestRoute> RouteAsync(RequestRouteQuery q, int upperLevels, CancellationToken ct)
    {
        var levels = Math.Max(1, q.Levels);
        var me = await db.Employees.IgnoreQueryFilters().AsNoTracking()
            .Where(e => e.StoreId == q.StoreId && e.Deleted == null
                && (q.EmployeeId != null ? e.Id == q.EmployeeId : q.EmployeeUserId != null && e.ApplicationUserId == q.EmployeeUserId))
            .Select(e => new Node(e.Id, e.ApplicationUserId, e.DirectManagerEmployeeId, e.DepartmentId, e.BranchId, true))
            .FirstOrDefaultAsync(ct);
        // Có mã nhân viên mà nhân viên chưa có tài khoản: tài khoản trên đơn là của người tạo hộ — người đó vẫn duyệt được.
        var self = me != null && q.EmployeeId != null ? me.UserId : q.EmployeeUserId;

        // 1. Quản lý trực tiếp, lên tới cấp trên; người đã nghỉ / bị khóa tài khoản thì bỏ qua, xét tiếp cấp trên của họ.
        var direct = new List<Approver>();
        var seen = new HashSet<Guid>();
        if (me != null) seen.Add(me.Id);
        for (var next = me?.ManagerId; next is Guid id && seen.Add(id) && seen.Count <= MaxHops;)
        {
            var boss = await NodeAsync(q.StoreId, id, ct);
            if (boss == null) break;
            await AddAsync(direct, boss);
            next = boss.ManagerId;
        }

        // 2. Trưởng phòng của phòng mình, rồi phòng cấp trên.
        var heads = new List<Approver>();
        var depts = new HashSet<Guid>();
        for (var next = me?.DepartmentId; next is Guid id && depts.Add(id) && depts.Count <= upperLevels + 1;)
        {
            var dept = await db.Departments.IgnoreQueryFilters().AsNoTracking().Where(d => d.Id == id && d.StoreId == q.StoreId)
                .Select(d => new { d.ManagerId, d.ParentDepartmentId }).FirstOrDefaultAsync(ct);
            if (dept == null) break;
            if (dept.ManagerId is Guid head && head != me?.Id && await NodeAsync(q.StoreId, head, ct) is { } node)
                await AddAsync(heads, node);
            next = dept.ParentDepartmentId;
        }

        // Người không có quyền duyệt loại đơn này (vd trưởng phòng với ứng lương) chỉ được báo để biết: giao bước cho họ thì đơn kẹt.
        var chain = direct.Where(a => a.CanApprove).ToList();
        foreach (var head in heads.Where(h => h.CanApprove && chain.All(a => a.Id != h.Id)).ToList())
            if (chain.Count < (q.DepartmentFillsLevels ? levels : 1)) chain.Add(head);
        var hasManager = chain.Count > 0;

        // 3. Chưa có ai: quản lý chi nhánh.
        List<Approver> group = [];
        string? groupName = null;
        if (!hasManager)
        {
            if (await BranchManagerAsync(q, me, self, ct) is { } branchManager) chain.Add(branchManager);
            else
            {
                (group, groupName) = await StoreManagersAsync(q, me, self, ct);
                if (group.Count == 1)
                {
                    chain.Add(group[0]);
                    group = [];
                }
            }
        }

        var owners = await OwnersAsync(q.StoreId, self, q.ApproveModules, ct);
        var admin = await FallbackAdminAsync(q.StoreId, self, ct);
        var steps = new List<RequestApprovalStep>();
        for (var level = 1; level <= levels; level++)
        {
            var name = RequestApprovalStep.NameOf(level);
            if (level <= chain.Count) steps.Add(new(level, name, chain[level - 1].Id, chain[level - 1].Name));
            else if (level == 1 && group.Count > 0) steps.Add(new(level, name, null, groupName));
            else steps.Add(new(level, name, admin?.Id, admin?.Name));
        }

        List<Guid> first = group.Count > 0 ? group.Select(g => g.Id).ToList()
            : steps[0].AssignedUserId is Guid one ? [one] : [];
        var upper = direct.Take(upperLevels + 1).Concat(heads).Select(a => a.Id)
            .Concat(steps.Select(s => s.AssignedUserId).OfType<Guid>()).Where(id => !first.Contains(id)).Distinct().ToList();
        return new RequestRoute(steps, first, upper, owners, hasManager);

        async Task AddAsync(List<Approver> list, Node person)
        {
            if (!person.Live || person.UserId is not Guid user || user == self || list.Any(a => a.Id == user)) return;
            if (await UserAsync(q, user, ct) is { } approver) list.Add(approver);
        }
    }

    /// <summary>Người ghi là quản lý của chi nhánh nhân viên làm việc (chưa gán = trụ sở), không có thì chi nhánh cấp trên.</summary>
    async Task<Approver?> BranchManagerAsync(RequestRouteQuery q, Node? me, Guid? self, CancellationToken ct)
    {
        var storeId = q.StoreId;
        var branches = await db.Branches.IgnoreQueryFilters().AsNoTracking()
            .Where(b => b.StoreId == storeId && b.Deleted == null)
            .Select(b => new { b.Id, b.ParentBranchId, b.ManagerId }).ToListAsync(ct);
        if (branches.Count == 0) return null;
        var seen = new HashSet<Guid>();
        for (var next = branches.Any(b => b.Id == me?.BranchId) ? me!.BranchId : await HeadquarterAsync(storeId, ct);
             next is Guid id && seen.Add(id);)
        {
            var branch = branches.FirstOrDefault(b => b.Id == id);
            if (branch == null) break;
            if (branch.ManagerId is Guid manager && manager != me?.Id
                && await NodeAsync(storeId, manager, ct) is { Live: true, UserId: Guid user } && user != self
                && await UserAsync(q, user, ct) is { CanApprove: true } approver)
                return approver;
            next = branch.ParentBranchId;
        }
        return null;
    }

    /// <summary>
    /// Chi nhánh chưa ghi quản lý: các tài khoản vai trò Quản lý trông chi nhánh đó. Người xin đã là quản lý thì để chủ duyệt.
    /// </summary>
    async Task<(List<Approver> People, string? Name)> StoreManagersAsync(RequestRouteQuery q, Node? me, Guid? self, CancellationToken ct)
    {
        if (self is Guid requester)
        {
            var role = await db.Users.AsNoTracking().Where(u => u.Id == requester).Select(u => u.Role).FirstOrDefaultAsync(ct);
            if (role is nameof(Roles.Admin) or nameof(Roles.Director) or nameof(Roles.Manager)) return ([], null);
        }
        var people = await NotifyRecipients.PeopleAsync(db, q.StoreId, [nameof(Roles.Manager)], ct);
        people = people.Where(p => p.Id != self).ToList();
        if (NeedOf(q.ApproveModules) is { } need) people = await NotifyRecipients.WithPermissionAsync(db, q.StoreId, people, need, ct);
        people = await NotifyRecipients.InBranchAsync(db, q.StoreId, me?.BranchId, people, ct);
        // Nhiều quản lý: người đã được giao cấp dưới riêng thì chỉ duyệt đơn của cấp dưới mình (ApprovalScopeGuard).
        if (people.Count > 1 && me != null)
        {
            var free = new List<NotifyRecipients.Person>();
            foreach (var p in people)
            {
                var staff = await dataScope.GetSubordinateEmployeeIdsAsync(p.Id, q.StoreId);
                if (staff.Contains(me.Id) || !await db.Employees.AsNoTracking()
                        .AnyAsync(e => staff.Contains(e.Id) && e.ApplicationUserId != p.Id, ct))
                    free.Add(p);
            }
            people = free.Count > 0 ? free : people.Take(1).ToList();
        }
        var result = new List<Approver>();
        foreach (var p in people)
            if (await UserAsync(q, p.Id, ct) is { CanApprove: true } approver) result.Add(approver);
        var label = await NotifyRecipients.BranchLabelAsync(db, q.StoreId, me?.BranchId, ct);
        return (result, label == null ? "Quản lý cửa hàng" : $"Quản lý {label}");
    }

    /// <summary>Chủ (kể cả đang gắn cửa hàng khác) và giám đốc, trừ chính người xin.</summary>
    async Task<List<Guid>> OwnersAsync(Guid storeId, Guid? self, string[]? approveModules, CancellationToken ct)
    {
        var people = await NotifyRecipients.PeopleAsync(db, storeId, NotifyRecipients.OwnerRoles, ct);
        if (NeedOf(approveModules) is { } need) people = await NotifyRecipients.WithPermissionAsync(db, storeId, people, need, ct);
        var ids = people.Select(p => p.Id).ToList();
        if (await NotifyRecipients.OwnerAsync(db, storeId, anywhere: true, ct) is Guid owner && !ids.Contains(owner)) ids.Add(owner);
        ids.RemoveAll(id => id == self);
        return ids;
    }

    /// <summary>Tài khoản chủ duyệt cấp chưa có ai: người đứng tên cửa hàng, không có thì tài khoản chủ tạo sớm nhất.</summary>
    async Task<Approver?> FallbackAdminAsync(Guid storeId, Guid? self, CancellationToken ct)
    {
        var owner = await NotifyRecipients.OwnerAsync(db, storeId, anywhere: false, ct);
        var admins = await db.Users.AsNoTracking()
            .Where(u => u.IsActive && u.StoreId == storeId && u.Role == nameof(Roles.Admin) && u.Id != self)
            .OrderBy(u => u.Id == owner ? 0 : 1).ThenBy(u => u.CreatedAt)
            .Select(u => new { u.Id, u.LastName, u.FirstName, u.Email }).FirstOrDefaultAsync(ct);
        return admins == null ? null : new Approver(admins.Id, NameOf(admins.LastName, admins.FirstName, admins.Email), true);
    }

    static NotifyRecipients.Need? NeedOf(string[]? modules) => modules is { Length: > 0 }
        ? new NotifyRecipients.Need(modules[0], ModulePermissionAction.Approve, modules.Skip(1).ToArray())
        : null;

    async Task<Guid?> HeadquarterAsync(Guid storeId, CancellationToken ct) =>
        BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId, ct));

    Task<Node?> NodeAsync(Guid storeId, Guid employeeId, CancellationToken ct) =>
        db.Employees.IgnoreQueryFilters().AsNoTracking().Where(e => e.Id == employeeId && e.StoreId == storeId)
            .Select(e => new Node(e.Id, e.ApplicationUserId, e.DirectManagerEmployeeId, e.DepartmentId, e.BranchId, e.Deleted == null))
            .FirstOrDefaultAsync(ct);

    /// <summary>Tài khoản còn hoạt động của cửa hàng, kèm việc có duyệt được loại đơn này không.</summary>
    async Task<Approver?> UserAsync(RequestRouteQuery q, Guid userId, CancellationToken ct)
    {
        var u = await db.Users.AsNoTracking().Where(x => x.Id == userId && x.IsActive && x.StoreId == q.StoreId)
            .Select(x => new { x.LastName, x.FirstName, x.Email, x.Role, x.PermissionRole }).FirstOrDefaultAsync(ct);
        if (u == null) return null;
        var can = NeedOf(q.ApproveModules) is not { } need
            || ((q.ApproveModules is ["BusinessTripExpense"] || NotifyRecipients.ManagerRoles.Contains(u.Role)) // chính sách AtLeastManager
                && (await NotifyRecipients.WithPermissionAsync(db, q.StoreId, [new(userId, u.Role, u.PermissionRole)], need, ct)).Count > 0);
        return new Approver(userId, NameOf(u.LastName, u.FirstName, u.Email), can);
    }

    static string NameOf(string? last, string? first, string? email)
    {
        var name = $"{last} {first}".Trim();
        return name.Length > 0 ? name : email ?? "Quản lý";
    }

    sealed record Node(Guid Id, Guid? UserId, Guid? ManagerId, Guid? DepartmentId, Guid? BranchId, bool Live);
    sealed record Approver(Guid Id, string Name, bool CanApprove);
}
