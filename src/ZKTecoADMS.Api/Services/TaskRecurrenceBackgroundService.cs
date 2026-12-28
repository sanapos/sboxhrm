using ZKTecoADMS.Application.Helpers;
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
    /// Lưu luôn trong hàm (cùng <c>LastRunAt</c> / <c>NextRunAt</c> của mẫu đang theo dõi): việc và mốc chạy vào cùng một lượt
    /// ghi, thông báo chỉ gửi SAU khi việc đã lưu — trước đây báo «việc mới» rồi mới lưu, lưu lỗi là có thông báo mà không có việc.
    /// Trả về số việc tạo.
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
        var takers = shared ? valid.Take(1).ToList() : valid;
        var tasks = new List<(WorkTask Task, Guid EmployeeId)>();
        foreach (var emp in takers)
        {
            var task = new WorkTask
            {
                Id = Guid.NewGuid(),
                TaskCode = "", // cấp ngay trước khi lưu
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
            tasks.Add((task, emp.Id));
        }
        template.LastRunAt = runAt;

        await using (var tx = await PosStoreLock.BeginAsync(db, Guid.Empty, PosStoreLock.TaskCode, ct))
        {
            var codes = await TaskWorkflowHelper.NextTaskCodesAsync(db, tasks.Count, ct);
            for (var i = 0; i < tasks.Count; i++) tasks[i].Task.TaskCode = codes[i];
            await db.SaveChangesAsync(ct);
            if (tx != null) await tx.CommitAsync(ct);
        }

        if (notifications == null) return tasks.Count;
        foreach (var (task, employeeId) in tasks)
        {
            foreach (var target in shared ? valid : valid.Where(v => v.Id == employeeId))
            {
                if (target.ApplicationUserId is not Guid uid || uid == Guid.Empty) continue;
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
        return tasks.Count;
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

    /// <summary>Số cửa hàng tạo việc cùng lúc (đa số mẫu đặt đầu giờ sáng: cả nghìn cửa hàng đến hạn trong một phút).</summary>
    const int StoreParallelism = 4;

    private async Task RunRecurrenceAsync(CancellationToken ct)
    {
        var now = VnTimeHelper.NowVn(); // giờ lặp «08:00» là giờ VN — máy chủ chạy UTC
        List<(Guid Id, Guid StoreId)> due;
        using (var scope = sp.CreateScope())
            due = await DueTemplatesAsync(scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>(), now, ct);
        if (due.Count == 0) return;
        // Mỗi cửa hàng một luồng: cửa hàng có mẫu giao cho 200 người không bắt cửa hàng khác chờ.
        await Parallel.ForEachAsync(due.GroupBy(d => d.StoreId),
            new ParallelOptions { MaxDegreeOfParallelism = StoreParallelism, CancellationToken = ct },
            async (store, token) =>
            {
                using var scope = sp.CreateScope();
                var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
                var notify = scope.ServiceProvider.GetService<ISystemNotificationService>();
                foreach (var (id, _) in store)
                    await RunTemplateAsync(db, notify, id, now, logger, token);
            });
    }

    /// <summary>
    /// MỌI mẫu đã đến giờ. Trước đây mỗi 5 phút chỉ lấy 50 mẫu của toàn hệ thống: 1.000 cửa hàng cùng đặt 08:00 thì cửa hàng
    /// cuối nhận việc sau hơn một tiếng rưỡi, chậm quá 12 giờ là bỏ hẳn lần đó.
    /// </summary>
    internal static async Task<List<(Guid Id, Guid StoreId)>> DueTemplatesAsync(ZKTecoDbContext db, DateTime now, CancellationToken ct)
    {
        var rows = await db.TaskTemplates.IgnoreQueryFilters().AsNoTracking()
            .Where(t => t.IsActive && t.Deleted == null &&
                        t.RecurrenceType != TaskRecurrenceType.None &&
                        t.NextRunAt != null && t.NextRunAt <= now &&
                        (t.DefaultAssigneeIds != null || t.AssignOnShift))
            .OrderBy(t => t.NextRunAt).ThenBy(t => t.Id)
            .Select(t => new { t.Id, t.StoreId })
            .ToListAsync(ct);
        return rows.Select(r => (r.Id, r.StoreId)).ToList();
    }

    /// <summary>Tạo việc của một mẫu đến hạn; trả về số việc. Lỗi thì giữ nguyên mốc để lượt sau (5 phút) làm lại.</summary>
    internal static async Task<int> RunTemplateAsync(
        ZKTecoDbContext db, ISystemNotificationService? notify, Guid templateId, DateTime now, ILogger logger, CancellationToken ct)
    {
        try
        {
            var template = await db.TaskTemplates.IgnoreQueryFilters().AsTracking()
                .FirstOrDefaultAsync(t => t.Id == templateId, ct);
            // Quản lý có thể vừa xóa / đổi lịch trong lúc chờ tới lượt.
            if (template is not { IsActive: true, Deleted: null, NextRunAt: { } runAt } ||
                template.RecurrenceType == TaskRecurrenceType.None || runAt > now)
                return 0;
            // Máy chủ tắt lâu: bỏ các lần đã lỡ quá 12 giờ, chỉ tạo lần gần nhất.
            if (now - runAt > TimeSpan.FromHours(12))
            {
                template.NextRunAt = TaskV2Helper.NextRun(template.RecurrenceType, template.RecurrenceDays, template.RecurrenceTime, now);
                await db.SaveChangesAsync(ct);
                return 0;
            }
            var assignedBy = await db.Stores.IgnoreQueryFilters().AsNoTracking()
                .Where(s => s.Id == template.StoreId).Select(s => s.OwnerId).FirstOrDefaultAsync(ct)
                ?? await db.Users.AsNoTracking()
                    .Where(u => u.StoreId == template.StoreId)
                    .OrderBy(u => u.Role == "Admin" ? 0 : u.Role == "Manager" ? 1 : 2)
                    .Select(u => (Guid?)u.Id).FirstOrDefaultAsync(ct);
            template.NextRunAt = TaskV2Helper.NextRun(template.RecurrenceType, template.RecurrenceDays, template.RecurrenceTime, runAt);
            var n = assignedBy == null
                ? 0
                : await TaskRecurrenceRunner.CreateTasksFromTemplateAsync(db, template, runAt, assignedBy.Value, notify, ct);
            await db.SaveChangesAsync(ct); // không có ai nhận việc thì vẫn phải lưu mốc kế tiếp
            logger.LogInformation("Recurring template {Id} created {N} tasks", templateId, n);
            return n;
        }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            // Trước đây lỗi một lần (mất kết nối, trùng mã) là nhảy luôn sang lần sau → mất việc của cả ngày.
            logger.LogError(ex, "Recurring template {Id} failed — retry next round", templateId);
            return 0;
        }
        finally
        {
            db.ChangeTracker.Clear();
        }
    }

    /// <summary>Nhắc trước hạn (theo SlaReminderHours) và báo quá hạn — mỗi việc một lần/mốc (ghi dấu ở TaskHistory).</summary>
    private async Task RunRemindersAsync(CancellationToken ct)
    {
        using var scope = sp.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        var notify = scope.ServiceProvider.GetService<ISystemNotificationService>();
        if (notify == null) return;
        await SendRemindersAsync(db, notify, VnTimeHelper.NowVnWall(), logger, ct);
    }

    internal const int MaxRemindersPerRun = 500;
    const string OverdueMark = "OverdueAlerted", SlaMark = "SlaReminded";

    /// <summary>
    /// Việc phải nhắc ngay bây giờ và CHƯA nhắc. Lọc «chưa nhắc» ngay trong câu truy vấn: trước đây lấy 500 việc gần hạn nhất
    /// rồi mới bỏ việc đã nhắc — cả hệ thống có 500 việc quá hạn trong 2 ngày là không việc nào khác được nhắc nữa.
    /// </summary>
    internal static IQueryable<WorkTask> DueForReminder(ZKTecoDbContext db, DateTime now)
    {
        var from = now.AddDays(-2);
        var to = now.AddHours(72);
        return db.WorkTasks.IgnoreQueryFilters().AsNoTracking()
            .Where(t => t.IsActive && t.Deleted == null && t.DueDate != null && t.AssigneeId != null &&
                        t.DueDate > from && t.DueDate < to &&
                        t.Status != WorkTaskStatus.Completed && t.Status != WorkTaskStatus.Cancelled)
            .Where(t => t.DueDate < now
                ? !db.TaskHistories.Any(h => h.TaskId == t.Id && h.ChangeType == OverdueMark)
                : t.DueDate.Value.AddHours(-(t.SlaReminderHours ?? 24)) <= now &&
                  !db.TaskHistories.Any(h => h.TaskId == t.Id && h.ChangeType == SlaMark));
    }

    internal static async Task<int> SendRemindersAsync(
        ZKTecoDbContext db, ISystemNotificationService notify, DateTime now, ILogger logger, CancellationToken ct)
    {
        var due = await DueForReminder(db, now)
            .OrderBy(t => t.DueDate).ThenBy(t => t.Id)
            .Select(t => new { t.Id, t.Title, t.DueDate, t.AssigneeId, t.AssignedById, t.StoreId })
            .Take(MaxRemindersPerRun) // còn nữa thì lượt sau (5 phút) nhắc tiếp
            .ToListAsync(ct);
        var sent = 0;

        foreach (var t in due)
        {
            var overdue = t.DueDate < now;
            // Ghi dấu từng việc TRƯỚC khi gửi: trước đây lưu một lần ở cuối, một dòng lỗi là mất hết dấu → 5 phút sau
            // gửi lại toàn bộ thông báo cho mọi người.
            db.TaskHistories.Add(new TaskHistory
            {
                Id = Guid.NewGuid(),
                TaskId = t.Id,
                UserId = t.AssignedById,
                ChangeType = overdue ? OverdueMark : SlaMark,
                Description = overdue ? "Tự động báo quá hạn" : "Tự động nhắc trước hạn",
            });
            try
            {
                await db.SaveChangesAsync(ct);
            }
            catch (DbUpdateException ex)
            {
                db.ChangeTracker.Clear();
                logger.LogWarning(ex, "Task reminder mark failed {Id}", t.Id);
                continue;
            }
            sent++;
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
        }
        return sent;
    }
}
