using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>Tạo việc từ mẫu lặp lại — dùng chung cho dịch vụ nền và nút «Tạo ngay».</summary>
public static class TaskRecurrenceRunner
{
    /// <summary>
    /// Mỗi nhân viên nhận một việc riêng (checklist riêng, tiến độ riêng).
    /// Không lưu — người gọi SaveChanges. Trả về số việc tạo.
    /// </summary>
    public static async Task<int> CreateTasksFromTemplateAsync(
        ZKTecoDbContext db,
        TaskTemplate template,
        DateTime runAt,
        Guid assignedById,
        ISystemNotificationService? notifications,
        CancellationToken ct = default)
    {
        // Giao theo ca: người có ca làm bao trùm giờ tạo việc (ca bắt đầu ≤ giờ tạo + 1h, kết thúc ≥ giờ tạo).
        List<Guid> onShift = [];
        if (template.AssignOnShift)
        {
            var day = runAt.Date;
            var at = runAt.TimeOfDay;
            var schedules = await db.WorkSchedules.AsNoTracking()
                .Where(w => w.Date >= day && w.Date < day.AddDays(1) && !w.IsDayOff &&
                            (w.StoreId == template.StoreId || w.StoreId == null))
                .Select(w => new { w.EmployeeUserId, w.StartTime, w.EndTime, ShiftStart = (TimeSpan?)w.Shift!.StartTime, ShiftEnd = (TimeSpan?)w.Shift!.EndTime })
                .ToListAsync(ct);
            foreach (var w in schedules)
            {
                var start = w.StartTime ?? w.ShiftStart;
                var end = w.EndTime ?? w.ShiftEnd;
                if (start == null || end == null) continue;
                var e = end.Value <= start.Value ? end.Value + TimeSpan.FromDays(1) : end.Value;
                if (start.Value <= at + TimeSpan.FromHours(1) && e >= at) onShift.Add(w.EmployeeUserId);
            }
        }
        var assignees = onShift.Count > 0 ? onShift.Distinct().ToList() : TaskV2Helper.ParseGuidList(template.DefaultAssigneeIds);
        if (assignees.Count == 0) return 0;
        var valid = await db.Employees.AsNoTracking()
            .Where(e => assignees.Contains(e.Id) && e.StoreId == template.StoreId && e.Deleted == null)
            .Select(e => new { e.Id, e.ApplicationUserId })
            .ToListAsync(ct);
        if (valid.Count == 0) return 0;
        // Việc theo ca: một việc chung cho cả ca (mọi người cùng thấy, ai làm cũng được).
        var shared = template.AssignOnShift && onShift.Count > 0;

        // Dự án của mẫu phải còn hoạt động; giai đoạn phải thuộc quy trình dự án.
        Guid? projectId = null;
        string? stageKey = null;
        if (template.ProjectId.HasValue)
        {
            var project = await db.TaskProjects.AsNoTracking()
                .FirstOrDefaultAsync(p => p.Id == template.ProjectId && p.StoreId == template.StoreId &&
                                          p.Status == TaskProjectStatus.Active, ct);
            if (project != null)
            {
                projectId = project.Id;
                var stages = TaskV2Helper.ParseStages(project.Stages);
                stageKey = stages.FirstOrDefault(s => s.Key == template.StageKey)?.Key ?? stages.FirstOrDefault()?.Key;
            }
        }

        var due = template.DueAfterHours is > 0 ? runAt.AddHours(template.DueAfterHours.Value) : runAt.Date.AddDays(1).AddMinutes(-1);
        var created = 0;
        foreach (var emp in shared ? valid.Take(1) : valid)
        {
            var task = new WorkTask
            {
                Id = Guid.NewGuid(),
                TaskCode = await TaskWorkflowHelper.GenerateTaskCodeAsync(db, template.StoreId, created),
                Title = $"{template.Title} · {runAt:dd/MM}",
                Description = template.Description,
                TaskType = template.TaskType,
                Priority = template.Priority,
                Status = WorkTaskStatus.Todo,
                StoreId = template.StoreId,
                AssignedById = assignedById,
                AssigneeId = emp.Id,
                TemplateId = template.Id,
                StartDate = runAt,
                DueDate = due,
                EstimatedHours = template.EstimatedHours,
                Tags = template.Tags,
                Checklist = TaskV2Helper.NormalizeChecklist(template.Checklist),
                ProgressMode = template.ProgressMode,
                ProjectId = projectId,
                StageKey = stageKey,
                SlaReminderHours = template.DefaultSlaReminderHours ?? Math.Max(1, (template.DueAfterHours ?? 24) / 4),
                FormSchema = template.FormSchema,
                PieceRate = template.PieceRate,
                RequireCheckIn = template.RequireCheckIn,
                IsActive = true,
                CreatedBy = "Lặp tự động",
            };
            task.Progress = TaskV2Helper.AutoProgress(task) ?? 0;
            db.WorkTasks.Add(task);
            await TaskWorkflowHelper.SyncAssigneesAsync(db, task.Id, emp.Id,
                shared ? valid.Select(v => v.Id).ToList() : new List<Guid> { emp.Id });
            db.TaskHistories.Add(new TaskHistory
            {
                Id = Guid.NewGuid(),
                TaskId = task.Id,
                UserId = assignedById,
                ChangeType = "Created",
                NewValue = task.Title,
                Description = $"Tạo tự động từ mẫu lặp «{template.Name}»",
            });
            created++;

            foreach (var target in shared ? valid : [emp])
            {
                if (notifications == null || target.ApplicationUserId is not Guid uid || uid == Guid.Empty) continue;
                try
                {
                    // Title = loại việc + tên mẫu (không lặp ngày: task.Title đã có « · dd/MM»); body = hạn.
                    await notifications.CreateAndSendAsync(
                        uid, NotificationType.Info,
                        $"{(shared ? "Việc của ca" : "Việc định kỳ")}: {template.Title}",
                        $"Hạn {due:HH:mm dd/MM}",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        categoryCode: "task", storeId: template.StoreId);
                }
                catch { /* thông báo lỗi không chặn tạo việc */ }
            }
        }
        template.LastRunAt = runAt;
        return created;
    }
}

/// <summary>
/// Mỗi 5 phút: (1) tạo việc từ mẫu lặp đến hạn; (2) nhắc SLA trước hạn chót; (3) báo việc quá hạn một lần.
/// Trước đây nhắc SLA chỉ chạy khi quản lý bấm nút.
/// </summary>
public class TaskRecurrenceBackgroundService(IServiceProvider sp, ILogger<TaskRecurrenceBackgroundService> logger)
    : BackgroundService
{
    private static readonly TimeSpan Interval = TimeSpan.FromMinutes(5);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Task.Delay(TimeSpan.FromSeconds(45), stoppingToken);
        while (!stoppingToken.IsCancellationRequested)
        {
            try { await RunRecurrenceAsync(stoppingToken); }
            catch (Exception ex) { logger.LogError(ex, "Task recurrence run failed"); }
            try { await RunRemindersAsync(stoppingToken); }
            catch (Exception ex) { logger.LogError(ex, "Task SLA reminder run failed"); }
            await Task.Delay(Interval, stoppingToken);
        }
    }

    private async Task RunRecurrenceAsync(CancellationToken ct)
    {
        using var scope = sp.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        var notify = scope.ServiceProvider.GetService<ISystemNotificationService>();
        var now = ZKTecoADMS.Application.Helpers.VnTimeHelper.NowVn(); // giờ lặp «08:00» là giờ VN — máy chủ chạy UTC
        var due = await db.TaskTemplates.IgnoreQueryFilters().AsTracking()
            .Where(t => t.IsActive && t.Deleted == null &&
                        t.RecurrenceType != TaskRecurrenceType.None &&
                        t.NextRunAt != null && t.NextRunAt <= now &&
                        (t.DefaultAssigneeIds != null || t.AssignOnShift))
            .OrderBy(t => t.NextRunAt)
            .Take(50)
            .ToListAsync(ct);
        foreach (var template in due)
        {
            var runAt = template.NextRunAt!.Value;
            // Máy chủ tắt lâu: bỏ các lần đã lỡ quá 12 giờ, chỉ tạo lần gần nhất.
            if (now - runAt > TimeSpan.FromHours(12))
            {
                template.NextRunAt = TaskV2Helper.NextRun(template.RecurrenceType, template.RecurrenceDays, template.RecurrenceTime, now);
                await db.SaveChangesAsync(ct);
                continue;
            }
            var assignedBy = await db.Stores.IgnoreQueryFilters().AsNoTracking()
                .Where(s => s.Id == template.StoreId).Select(s => s.OwnerId).FirstOrDefaultAsync(ct)
                ?? await db.Users.AsNoTracking()
                    .Where(u => u.StoreId == template.StoreId)
                    .OrderBy(u => u.Role == "Admin" ? 0 : u.Role == "Manager" ? 1 : 2)
                    .Select(u => (Guid?)u.Id).FirstOrDefaultAsync(ct);
            template.NextRunAt = TaskV2Helper.NextRun(template.RecurrenceType, template.RecurrenceDays, template.RecurrenceTime, runAt);
            if (assignedBy == null)
            {
                await db.SaveChangesAsync(ct);
                continue;
            }
            try
            {
                var n = await TaskRecurrenceRunner.CreateTasksFromTemplateAsync(db, template, runAt, assignedBy.Value, notify, ct);
                await db.SaveChangesAsync(ct);
                logger.LogInformation("Recurring template {Id} created {N} tasks", template.Id, n);
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "Recurring template {Id} failed", template.Id);
                db.ChangeTracker.Clear();
                var fresh = await db.TaskTemplates.IgnoreQueryFilters().AsTracking().FirstAsync(t => t.Id == template.Id, ct);
                fresh.NextRunAt = template.NextRunAt;
                await db.SaveChangesAsync(ct);
            }
        }
    }

    /// <summary>Nhắc trước hạn (theo SlaReminderHours) và báo quá hạn — mỗi việc một lần/mốc (ghi dấu ở TaskHistory).</summary>
    private async Task RunRemindersAsync(CancellationToken ct)
    {
        using var scope = sp.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        var notify = scope.ServiceProvider.GetService<ISystemNotificationService>();
        if (notify == null) return;
        // Hạn công việc lưu giờ VN; máy chủ chạy UTC nên DateTime.Now nhắc chậm 7 tiếng.
        var now = DateTime.SpecifyKind(ZKTecoADMS.Application.Helpers.VnTimeHelper.NowVn(), DateTimeKind.Unspecified);
        var horizon = now.AddHours(72);
        var candidates = await db.WorkTasks.IgnoreQueryFilters().AsNoTracking()
            .Where(t => t.IsActive && t.Deleted == null && t.DueDate != null && t.AssigneeId != null &&
                        t.DueDate < horizon && t.DueDate > now.AddDays(-2) &&
                        t.Status != WorkTaskStatus.Completed && t.Status != WorkTaskStatus.Cancelled)
            .Select(t => new { t.Id, t.Title, t.DueDate, t.SlaReminderHours, t.AssigneeId, t.AssignedById, t.StoreId })
            .OrderBy(t => t.DueDate) // quá 500 việc: trước đây lấy bừa, việc gần hạn có thể không bao giờ được nhắc
            .Take(500)
            .ToListAsync(ct);
        if (candidates.Count == 0) return;
        var ids = candidates.Select(c => c.Id).ToList();
        var marks = await db.TaskHistories.AsNoTracking()
            .Where(h => ids.Contains(h.TaskId) && (h.ChangeType == "SlaReminded" || h.ChangeType == "OverdueAlerted"))
            .Select(h => new { h.TaskId, h.ChangeType })
            .ToListAsync(ct);
        var done = marks.Select(m => (m.TaskId, m.ChangeType)).ToHashSet();

        foreach (var t in candidates)
        {
            var overdue = t.DueDate < now;
            var kind = overdue ? "OverdueAlerted" : "SlaReminded";
            if (!overdue && now < t.DueDate!.Value.AddHours(-(t.SlaReminderHours ?? 24))) continue;
            if (done.Contains((t.Id, kind))) continue;
            var assignee = await db.Employees.IgnoreQueryFilters().AsNoTracking()
                .Where(e => e.Id == t.AssigneeId)
                .Select(e => new { e.ApplicationUserId, Name = (e.LastName + " " + e.FirstName).Trim() })
                .FirstOrDefaultAsync(ct);
            var userId = assignee?.ApplicationUserId;
            try
            {
                if (userId is Guid uid && uid != Guid.Empty)
                    await notify.CreateAndSendAsync(
                        uid, overdue ? NotificationType.Warning : NotificationType.Reminder,
                        overdue ? $"Quá hạn: {t.Title}" : $"Sắp đến hạn: {t.Title}",
                        overdue
                            ? $"Hạn {t.DueDate:HH:mm dd/MM} — chưa hoàn thành"
                            : $"Hạn {t.DueDate:HH:mm dd/MM}",
                        relatedEntityId: t.Id, relatedEntityType: "WorkTask", categoryCode: "task", storeId: t.StoreId);
                if (overdue && t.AssignedById != Guid.Empty && t.AssignedById != userId)
                    await notify.CreateAndSendAsync(
                        t.AssignedById, NotificationType.Warning, $"Việc giao quá hạn: {t.Title}",
                        string.IsNullOrWhiteSpace(assignee?.Name)
                            ? $"Chưa hoàn thành · hạn {t.DueDate:HH:mm dd/MM}"
                            : $"{assignee!.Name} chưa hoàn thành · hạn {t.DueDate:HH:mm dd/MM}",
                        relatedEntityId: t.Id, relatedEntityType: "WorkTask", categoryCode: "task", storeId: t.StoreId);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Task reminder notify failed {Id}", t.Id);
            }
            db.TaskHistories.Add(new TaskHistory
            {
                Id = Guid.NewGuid(),
                TaskId = t.Id,
                UserId = t.AssignedById,
                ChangeType = kind,
                Description = overdue ? "Tự động báo quá hạn" : "Tự động nhắc trước hạn",
            });
        }
        await db.SaveChangesAsync(ct);
    }
}
