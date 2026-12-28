using ZKTecoADMS.Application.Helpers;
using System.Security.Claims;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>Shared task assignment / authorization helpers.</summary>
public static class TaskWorkflowHelper
{
    public static bool IsManagerOrAdmin(ClaimsPrincipal user) =>
        user.IsInRole("Admin") ||
        user.IsInRole("Manager") ||
        user.IsInRole("StoreOwner") ||
        user.IsInRole("SuperAdmin");

    public static async Task<Employee?> GetEmployeeForUserAsync(
        ZKTecoDbContext db, Guid storeId, Guid userId) =>
        await db.Employees
            .AsNoTracking()
            .FirstOrDefaultAsync(e =>
                e.ApplicationUserId == userId && e.StoreId == storeId && e.Deleted == null);

    public static async Task<bool> IsTaskParticipantAsync(
        ZKTecoDbContext db, WorkTask task, Guid employeeId)
    {
        if (task.AssigneeId == employeeId) return true;
        return await db.TaskAssignees
            .AnyAsync(ta => ta.TaskId == task.Id && ta.EmployeeId == employeeId);
    }

    public static async Task<bool> CanModifyTaskAsync(
        ZKTecoDbContext db,
        WorkTask task,
        Guid currentUserId,
        Guid storeId,
        ClaimsPrincipal user,
        List<Guid>? scopeEmployeeIds = null)
    {
        if (IsManagerOrAdmin(user) && scopeEmployeeIds == null) return true;
        if (task.AssignedById == currentUserId) return true;
        if (IsManagerOrAdmin(user))
        {
            if (task.AssigneeId is Guid a && scopeEmployeeIds!.Contains(a)) return true;
            var people = await db.TaskAssignees.Where(ta => ta.TaskId == task.Id).Select(ta => ta.EmployeeId).ToListAsync();
            return people.Count == 0 ? task.AssigneeId == null : people.Any(scopeEmployeeIds!.Contains);
        }

        var employee = await GetEmployeeForUserAsync(db, storeId, currentUserId);
        if (employee == null) return false;
        return await IsTaskParticipantAsync(db, task, employee.Id);
    }

    public static Task<bool> CanViewTaskAsync(
        ZKTecoDbContext db,
        WorkTask task,
        Guid currentUserId,
        Guid storeId,
        ClaimsPrincipal user,
        List<Guid>? scopeEmployeeIds = null) =>
        CanModifyTaskAsync(db, task, currentUserId, storeId, user, scopeEmployeeIds);

    /// <summary>
    /// Quản lý bị giới hạn chi nhánh: việc mình giao, việc chưa giao ai và việc của nhân viên trong phạm vi được xem.
    /// Trước đây quản lý chi nhánh A thấy, sửa, xóa được cả việc của nhân viên chi nhánh B.
    /// [scopeEmployeeIds] = null: không giới hạn (chủ, giám đốc, cửa hàng không dùng chi nhánh).
    /// </summary>
    public static IQueryable<WorkTask> ApplyManagerScope(
        IQueryable<WorkTask> query,
        Guid currentUserId,
        List<Guid>? scopeEmployeeIds) =>
        scopeEmployeeIds == null
            ? query
            : query.Where(t =>
                t.AssignedById == currentUserId ||
                (t.AssigneeId == null && !t.TaskAssignees!.Any()) ||
                (t.AssigneeId != null && scopeEmployeeIds.Contains(t.AssigneeId.Value)) ||
                t.TaskAssignees!.Any(ta => scopeEmployeeIds.Contains(ta.EmployeeId)));

    public static IQueryable<WorkTask> ApplyEmployeeVisibilityFilter(
        IQueryable<WorkTask> query,
        Guid? employeeId,
        Guid currentUserId) =>
        employeeId.HasValue
            ? query.Where(t =>
                t.AssignedById == currentUserId ||
                t.AssigneeId == employeeId.Value ||
                t.TaskAssignees!.Any(ta => ta.EmployeeId == employeeId.Value))
            : query.Where(t => t.AssignedById == currentUserId);

    public static async Task<IQueryable<WorkTask>> ApplyViewerScopeAsync(
        IQueryable<WorkTask> query,
        ZKTecoDbContext db,
        Guid storeId,
        Guid currentUserId,
        ClaimsPrincipal user,
        List<Guid>? scopeEmployeeIds = null)
    {
        if (IsManagerOrAdmin(user)) return ApplyManagerScope(query, currentUserId, scopeEmployeeIds);

        var emp = await GetEmployeeForUserAsync(db, storeId, currentUserId);
        if (emp == null)
            return query.Where(_ => false);

        return ApplyEmployeeVisibilityFilter(query, emp.Id, currentUserId);
    }

    /// <summary>
    /// Keeps TaskAssignees in sync with primary assignee + optional co-assignees.
    /// </summary>
    public static async Task SyncAssigneesAsync(
        ZKTecoDbContext db,
        Guid taskId,
        Guid? primaryAssigneeId,
        IEnumerable<Guid>? assigneeIds,
        bool replaceAll = true)
    {
        var targetIds = new HashSet<Guid>();
        if (primaryAssigneeId.HasValue) targetIds.Add(primaryAssigneeId.Value);
        if (assigneeIds != null)
        {
            foreach (var id in assigneeIds.Where(id => id != Guid.Empty))
                targetIds.Add(id);
        }

        if (!replaceAll && targetIds.Count == 0) return;

        var existing = await db.TaskAssignees
            .Where(ta => ta.TaskId == taskId)
            .ToListAsync();

        if (targetIds.Count == 0)
        {
            db.TaskAssignees.RemoveRange(existing);
            return;
        }

        var existingIds = existing.Select(e => e.EmployeeId).ToHashSet();
        foreach (var row in existing.Where(e => !targetIds.Contains(e.EmployeeId)))
            db.TaskAssignees.Remove(row);

        foreach (var empId in targetIds.Where(id => !existingIds.Contains(id)))
        {
            db.TaskAssignees.Add(new TaskAssignee
            {
                Id = Guid.NewGuid(),
                TaskId = taskId,
                EmployeeId = empId,
                Role = primaryAssigneeId == empId ? "Chính" : "Phụ",
                AssignedAt = VnTimeHelper.NowVnWall()
            });
        }

        foreach (var row in existing.Where(e => targetIds.Contains(e.EmployeeId)))
        {
            row.Role = primaryAssigneeId == row.EmployeeId ? "Chính" : "Phụ";
        }
    }

    /// <summary>
    /// Mã việc TASK-yyyyMMdd-NNNN. Chỉ mục TaskCode là duy nhất TOÀN HỆ THỐNG nên phải đếm
    /// mọi cửa hàng (bỏ bộ lọc tenant) — trước đây đếm theo cửa hàng nên 2 cửa hàng cùng ngày bị trùng mã.
    /// <para>Cấp một lần cho cả lượt lưu (trước đây tạo 30 việc là đọc lại mọi mã trong ngày 30 lần). Nơi gọi phải giữ khóa
    /// «task-code» (PosStoreLock) từ trước khi cấp tới khi lưu xong — hai người tạo cùng lúc mà không khóa thì ra cùng một mã,
    /// người sau nhận «lỗi hệ thống».</para>
    /// </summary>
    public static async Task<List<string>> NextTaskCodesAsync(ZKTecoDbContext db, int count, CancellationToken ct = default)
    {
        if (count <= 0) return [];
        var today = DateTime.UtcNow.AddHours(7).ToString("yyyyMMdd") /* ngày VN */;
        var prefix = $"TASK-{today}-";
        // Mã dài hơn là số lớn hơn (0001…9999, 10000…) → dài nhất rồi lớn nhất đứng đầu.
        var top = await db.WorkTasks.IgnoreQueryFilters()
            .Where(t => t.TaskCode.StartsWith(prefix))
            .OrderByDescending(t => t.TaskCode.Length).ThenByDescending(t => t.TaskCode)
            .Select(t => t.TaskCode)
            .Take(20)
            .ToListAsync(ct);
        var max = DocCodeSeq.Max(top, prefix);
        return Enumerable.Range(1, count).Select(i => $"{prefix}{max + i:D4}").ToList();
    }

    public static IQueryable<WorkTask> ApplyBranchFilter(
        IQueryable<WorkTask> query,
        BranchQueryHelper.BranchEmployeeScope? branchScope)
    {
        if (branchScope == null || branchScope.IsEmpty) return query;
        return query.Where(t =>
            (t.AssigneeId != null && branchScope.EmployeeIds.Contains(t.AssigneeId.Value)) ||
            (t.TaskAssignees != null && t.TaskAssignees.Any(ta =>
                branchScope.EmployeeIds.Contains(ta.EmployeeId))));
    }
}
