using ZKTecoADMS.Application.Helpers;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Tasks;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
[Authorize]
public partial class TasksController(
    ZKTecoDbContext dbContext,
    ISystemNotificationService notificationService
) : AuthenticatedControllerBase
{
    private readonly ZKTecoDbContext _dbContext = dbContext;

    // ─── Nội dung thông báo công việc ───
    // Tên người thao tác do bộ định dạng push chèn từ fromUserId — không tự ghi vào message.

    /// <summary>Nhãn trạng thái tiếng Việt (không lộ tên enum).</summary>
    private static string TaskStatusLabel(WorkTaskStatus status) => status switch
    {
        WorkTaskStatus.Todo => "Chưa bắt đầu",
        WorkTaskStatus.InProgress => "Đang thực hiện",
        WorkTaskStatus.InReview => "Chờ duyệt",
        WorkTaskStatus.Completed => "Hoàn thành",
        WorkTaskStatus.Cancelled => "Đã hủy",
        WorkTaskStatus.OnHold => "Tạm hoãn",
        WorkTaskStatus.Assigned => "Chờ xác nhận",
        _ => "Đã cập nhật",
    };

    private static string TaskName(string? text, int max)
    {
        var t = System.Text.RegularExpressions.Regex.Replace(text ?? string.Empty, @"\s+", " ").Trim();
        return t.Length > max ? t[..max].TrimEnd() + "…" : t;
    }

    /// <summary>« · hạn 17:00 15/11» (giờ tường như màn công việc; 00:00 → chỉ ngày).</summary>
    private static string TaskDueSuffix(DateTime? due) =>
        !due.HasValue ? string.Empty
        : due.Value.TimeOfDay == TimeSpan.Zero ? $" · hạn {due.Value:dd/MM}"
        : $" · hạn {due.Value:HH:mm dd/MM}";

    /// <summary>Gửi ngay lúc hoàn thành → giờ VN hiện tại (CompletedDate ghi bằng DateTime.Now, phụ thuộc múi giờ máy chủ).</summary>
    private static string TaskCompletedBody(string? notes)
    {
        var at = $"Xong lúc {ZKTecoADMS.Application.Helpers.VnTimeHelper.NowVn():HH:mm dd/MM}";
        return string.IsNullOrWhiteSpace(notes) ? at : $"{at} · {TaskName(notes, 60)}";
    }

    /// <summary>
    /// Resolve Employee.Id → ApplicationUser.Id for notification targeting
    /// </summary>
    private async Task<Guid?> ResolveUserIdFromEmployeeId(Guid employeeId)
    {
        var emp = await _dbContext.Employees
            .AsNoTracking()
            .Where(e => e.Id == employeeId)
            .Select(e => new
            {
                e.ApplicationUserId,
                e.CompanyEmail,
                e.PersonalEmail,
                e.EmployeeCode
            })
            .FirstOrDefaultAsync();
        if (emp == null) return null;
        if (emp.ApplicationUserId.HasValue && emp.ApplicationUserId.Value != Guid.Empty)
            return emp.ApplicationUserId;

        foreach (var email in new[] { emp.CompanyEmail, emp.PersonalEmail })
        {
            if (string.IsNullOrWhiteSpace(email)) continue;
            var normalized = email.Trim().ToLower();
            var byEmail = await _dbContext.Users
                .Where(u => u.Email != null && u.Email.ToLower() == normalized)
                .Select(u => (Guid?)u.Id)
                .FirstOrDefaultAsync();
            if (byEmail.HasValue) return byEmail;
        }

        if (!string.IsNullOrWhiteSpace(emp.EmployeeCode))
        {
            var code = emp.EmployeeCode.Trim();
            var byCode = await _dbContext.Users
                .Where(u => u.UserName == code || u.NormalizedUserName == code.ToUpper())
                .Select(u => (Guid?)u.Id)
                .FirstOrDefaultAsync();
            if (byCode.HasValue) return byCode;
        }

        return null;
    }

    private async Task<WorkTask?> GetViewableTaskAsync(Guid taskId)
    {
        var task = await _dbContext.WorkTasks
            .AsNoTracking()
            .FirstOrDefaultAsync(t => t.Id == taskId && t.StoreId == RequiredStoreId);
        if (task == null) return null;
        if (!await TaskWorkflowHelper.CanViewTaskAsync(
                _dbContext, task, CurrentUserId, RequiredStoreId, User))
            return null;
        return task;
    }

    #region Task CRUD

    /// <summary>
    /// Lấy danh sách công việc
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<WorkTaskDto>>>> GetTasks(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 20,
        [FromQuery] string? search = null,
        [FromQuery] WorkTaskStatus? status = null,
        [FromQuery] TaskPriority? priority = null,
        [FromQuery] TaskType? taskType = null,
        [FromQuery] Guid? assigneeId = null,
        [FromQuery] Guid? assignedById = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] bool? isOverdue = null,
        [FromQuery] Guid? parentTaskId = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] Guid? departmentId = null,
        [FromQuery] bool? onlyAssignedToMe = null,
        [FromQuery] bool? onlyAssignedByMe = null,
        [FromQuery] string? sortBy = "CreatedAt",
        [FromQuery] bool sortDesc = true,
        [FromQuery] Guid? projectId = null,
        [FromQuery] string? stageKey = null,
        [FromQuery] bool? noProject = null,
        [FromQuery] bool includeSubTasks = false)
    {
        var query = _dbContext.WorkTasks
            .Where(t => t.StoreId == RequiredStoreId && t.IsActive);

        if (projectId.HasValue)
            query = query.Where(t => t.ProjectId == projectId.Value);
        else if (noProject == true)
            query = query.Where(t => t.ProjectId == null);
        if (!string.IsNullOrWhiteSpace(stageKey))
            query = query.Where(t => t.StageKey == stageKey);

        query = await TaskWorkflowHelper.ApplyViewerScopeAsync(
            query, _dbContext, RequiredStoreId, CurrentUserId, User);

        if (onlyAssignedToMe == true)
        {
            var emp = await TaskWorkflowHelper.GetEmployeeForUserAsync(
                _dbContext, RequiredStoreId, CurrentUserId);
            if (emp == null)
                return Ok(AppResponse<PagedResult<WorkTaskDto>>.Success(new PagedResult<WorkTaskDto>()));
            query = query.Where(t =>
                t.AssigneeId == emp.Id ||
                t.TaskAssignees!.Any(ta => ta.EmployeeId == emp.Id));
        }

        if (onlyAssignedByMe == true)
            query = query.Where(t => t.AssignedById == CurrentUserId);

        if (branchId.HasValue)
        {
            var branchScope = await BranchQueryHelper.ResolveEmployeeScopeAsync(
                _dbContext, RequiredStoreId, branchId, true);
            query = TaskWorkflowHelper.ApplyBranchFilter(query, branchScope);
        }

        if (departmentId.HasValue)
            query = query.Where(t => t.DepartmentId == departmentId.Value);

        // Filters
        if (!string.IsNullOrEmpty(search))
        {
            var searchPattern = $"%{search}%";
            query = query.Where(t => 
                EF.Functions.ILike(t.Title, searchPattern) ||
                EF.Functions.ILike(t.TaskCode, searchPattern) ||
                (t.Description != null && EF.Functions.ILike(t.Description, searchPattern)));
        }

        if (status.HasValue)
            query = query.Where(t => t.Status == status.Value);

        if (priority.HasValue)
            query = query.Where(t => t.Priority == priority.Value);

        if (taskType.HasValue)
            query = query.Where(t => t.TaskType == taskType.Value);

        if (assigneeId.HasValue)
            query = query.Where(t => t.AssigneeId == assigneeId.Value || 
                t.TaskAssignees!.Any(ta => ta.EmployeeId == assigneeId.Value));

        if (assignedById.HasValue)
            query = query.Where(t => t.AssignedById == assignedById.Value);

        if (fromDate.HasValue)
            query = query.Where(t => t.DueDate >= fromDate.Value || t.StartDate >= fromDate.Value);

        if (toDate.HasValue)
            query = query.Where(t => t.DueDate <= toDate.Value || t.StartDate <= toDate.Value);

        if (isOverdue == true)
            query = query.Where(t => t.DueDate < VnTimeHelper.NowVnWall() && 
                t.Status != WorkTaskStatus.Completed && 
                t.Status != WorkTaskStatus.Cancelled &&
                t.Status != WorkTaskStatus.Assigned);

        if (parentTaskId.HasValue)
            query = query.Where(t => t.ParentTaskId == parentTaskId.Value);
        else if (!includeSubTasks)
            query = query.Where(t => t.ParentTaskId == null); // Only top-level tasks by default

        // Sorting
        query = sortBy?.ToLower() switch
        {
            "title" => sortDesc ? query.OrderByDescending(t => t.Title) : query.OrderBy(t => t.Title),
            "duedate" => sortDesc ? query.OrderByDescending(t => t.DueDate) : query.OrderBy(t => t.DueDate),
            "priority" => sortDesc ? query.OrderByDescending(t => t.Priority) : query.OrderBy(t => t.Priority),
            "status" => sortDesc ? query.OrderByDescending(t => t.Status) : query.OrderBy(t => t.Status),
            "progress" => sortDesc ? query.OrderByDescending(t => t.Progress) : query.OrderBy(t => t.Progress),
            _ => sortDesc ? query.OrderByDescending(t => t.CreatedAt) : query.OrderBy(t => t.CreatedAt)
        };

        var totalCount = await query.CountAsync();
        var tasks = await query
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(t => new WorkTaskDto
            {
                Id = t.Id,
                TaskCode = t.TaskCode,
                Title = t.Title,
                Description = t.Description,
                TaskType = t.TaskType,
                Priority = t.Priority,
                Status = t.Status,
                Progress = t.Progress,
                StoreId = t.StoreId,
                AssignedById = t.AssignedById,
                AssignedByName = t.AssignedBy != null ? t.AssignedBy.UserName : null,
                AssigneeId = t.AssigneeId,
                AssigneeName = t.Assignee != null ? t.Assignee.LastName + " " + t.Assignee.FirstName : null,
                StartDate = t.StartDate,
                DueDate = t.DueDate,
                ActualStartDate = t.ActualStartDate,
                CompletedDate = t.CompletedDate,
                EstimatedHours = t.EstimatedHours,
                ActualHours = t.ActualHours,
                ParentTaskId = t.ParentTaskId,
                Tags = t.Tags,
                Checklist = t.Checklist,
                CreatedAt = t.CreatedAt,
                CreatedBy = t.CreatedBy,
                UpdatedAt = t.UpdatedAt,
                IsActive = t.IsActive,
                ProjectId = t.ProjectId,
                ProjectName = t.Project != null ? t.Project.Name : null,
                ProjectColor = t.Project != null ? t.Project.Color : null,
                StageKey = t.StageKey,
                ProgressMode = t.ProgressMode,
                Location = t.Location,
                Assignees = t.TaskAssignees != null ? t.TaskAssignees.Select(ta => new TaskAssigneeDto
                {
                    Id = ta.Id,
                    TaskId = ta.TaskId,
                    EmployeeId = ta.EmployeeId,
                    EmployeeName = ta.Employee != null ? ta.Employee.LastName + " " + ta.Employee.FirstName : null,
                    EmployeeCode = ta.Employee != null ? ta.Employee.EmployeeCode : null,
                    Role = ta.Role,
                    AssignedAt = ta.AssignedAt
                }).ToList() : null
            })
            .ToListAsync();

        var taskDtos = tasks;

        // Batch load counts in single queries instead of N+1
        var taskIds = taskDtos.Select(d => d.Id).ToList();
        
        var subTaskCounts = await _dbContext.WorkTasks
            .Where(t => t.ParentTaskId != null && taskIds.Contains(t.ParentTaskId.Value) && t.IsActive)
            .GroupBy(t => t.ParentTaskId!.Value)
            .Select(g => new { ParentId = g.Key, Total = g.Count(), Completed = g.Count(t => t.Status == WorkTaskStatus.Completed) })
            .ToDictionaryAsync(x => x.ParentId, x => new { x.Total, x.Completed });

        var commentCounts = await _dbContext.TaskComments
            .Where(c => taskIds.Contains(c.TaskId))
            .GroupBy(c => c.TaskId)
            .Select(g => new { TaskId = g.Key, Count = g.Count() })
            .ToDictionaryAsync(x => x.TaskId, x => x.Count);

        var attachmentCounts = await _dbContext.TaskAttachments
            .Where(a => taskIds.Contains(a.TaskId))
            .GroupBy(a => a.TaskId)
            .Select(g => new { TaskId = g.Key, Count = g.Count() })
            .ToDictionaryAsync(x => x.TaskId, x => x.Count);

        foreach (var dto in taskDtos)
        {
            if (subTaskCounts.TryGetValue(dto.Id, out var sc))
            {
                dto.SubTaskCount = sc.Total;
                dto.CompletedSubTaskCount = sc.Completed;
            }
            dto.CommentCount = commentCounts.GetValueOrDefault(dto.Id);
            dto.AttachmentCount = attachmentCounts.GetValueOrDefault(dto.Id);
        }

        var result = new PagedResult<WorkTaskDto>
        {
            Items = taskDtos,
            TotalCount = totalCount,
            PageNumber = page,
            PageSize = pageSize
        };

        return Ok(AppResponse<PagedResult<WorkTaskDto>>.Success(result));
    }

    /// <summary>
    /// Lấy công việc của tôi
    /// </summary>
    [HttpGet("my")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<WorkTaskDto>>>> GetMyTasks(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 20,
        [FromQuery] WorkTaskStatus? status = null,
        [FromQuery] TaskPriority? priority = null,
        [FromQuery] bool? isOverdue = null)
    {
        // Get employee ID for current user
        var employee = await _dbContext.Employees
            .FirstOrDefaultAsync(e => e.ApplicationUserId == CurrentUserId && e.StoreId == RequiredStoreId);

        if (employee == null)
            return Ok(AppResponse<PagedResult<WorkTaskDto>>.Error("Employee not found"));

        var query = _dbContext.WorkTasks
            .Where(t => t.StoreId == RequiredStoreId && t.IsActive &&
                (t.AssigneeId == employee.Id || t.TaskAssignees!.Any(ta => ta.EmployeeId == employee.Id)));

        if (status.HasValue)
            query = query.Where(t => t.Status == status.Value);

        if (priority.HasValue)
            query = query.Where(t => t.Priority == priority.Value);

        if (isOverdue == true)
        {
            var now = VnTimeHelper.NowVnWall();
            query = query.Where(t =>
                t.DueDate < now &&
                t.Status != WorkTaskStatus.Completed &&
                t.Status != WorkTaskStatus.Cancelled);
        }

        query = query.OrderByDescending(t => t.Priority).ThenByDescending(t => t.CreatedAt);

        var totalCount = await query.CountAsync();
        var tasks = await query
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(t => new WorkTaskDto
            {
                Id = t.Id,
                TaskCode = t.TaskCode,
                Title = t.Title,
                Description = t.Description,
                TaskType = t.TaskType,
                Priority = t.Priority,
                Status = t.Status,
                Progress = t.Progress,
                StoreId = t.StoreId,
                AssignedById = t.AssignedById,
                AssignedByName = t.AssignedBy != null ? t.AssignedBy.UserName : null,
                AssigneeId = t.AssigneeId,
                AssigneeName = t.Assignee != null ? t.Assignee.LastName + " " + t.Assignee.FirstName : null,
                StartDate = t.StartDate,
                DueDate = t.DueDate,
                ActualStartDate = t.ActualStartDate,
                CompletedDate = t.CompletedDate,
                EstimatedHours = t.EstimatedHours,
                ActualHours = t.ActualHours,
                ParentTaskId = t.ParentTaskId,
                Tags = t.Tags,
                Checklist = t.Checklist,
                CreatedAt = t.CreatedAt,
                CreatedBy = t.CreatedBy,
                UpdatedAt = t.UpdatedAt,
                IsActive = t.IsActive,
                ProjectId = t.ProjectId,
                ProjectName = t.Project != null ? t.Project.Name : null,
                ProjectColor = t.Project != null ? t.Project.Color : null,
                StageKey = t.StageKey,
                ProgressMode = t.ProgressMode,
                Location = t.Location,
                Assignees = t.TaskAssignees != null ? t.TaskAssignees.Select(ta => new TaskAssigneeDto
                {
                    Id = ta.Id,
                    TaskId = ta.TaskId,
                    EmployeeId = ta.EmployeeId,
                    EmployeeName = ta.Employee != null ? ta.Employee.LastName + " " + ta.Employee.FirstName : null,
                    EmployeeCode = ta.Employee != null ? ta.Employee.EmployeeCode : null,
                    Role = ta.Role,
                    AssignedAt = ta.AssignedAt
                }).ToList() : null
            })
            .ToListAsync();

        var taskDtos = tasks;

        var result = new PagedResult<WorkTaskDto>
        {
            Items = taskDtos,
            TotalCount = totalCount,
            PageNumber = page,
            PageSize = pageSize
        };

        return Ok(AppResponse<PagedResult<WorkTaskDto>>.Success(result));
    }

    /// <summary>
    /// Lấy chi tiết công việc
    /// </summary>
    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<WorkTaskDto>>> GetTaskById(Guid id)
    {
        var task = await _dbContext.WorkTasks
            .Include(t => t.Store)
            .Include(t => t.Assignee)
            .Include(t => t.AssignedBy).Include(t => t.Project)
            .Include(t => t.ParentTask)
            .Include(t => t.TaskAssignees!)
                .ThenInclude(ta => ta.Employee)
            .Include(t => t.Comments!)
                .ThenInclude(c => c.User)
            .Include(t => t.Attachments!)
                .ThenInclude(a => a.UploadedBy)
            .Include(t => t.SubTasks!.Where(st => st.IsActive))
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<WorkTaskDto>.Error("Task not found"));

        if (!await TaskWorkflowHelper.CanViewTaskAsync(
                _dbContext, task, CurrentUserId, RequiredStoreId, User))
            return Ok(AppResponse<WorkTaskDto>.Error("Bạn không có quyền xem công việc này"));

        var dto = MapToDto(task, includeDetails: true);
        dto.BlockedByTaskIds = await _dbContext.TaskDependencies
            .Where(d => d.TaskId == id)
            .Select(d => d.DependsOnTaskId)
            .ToListAsync();
        return Ok(AppResponse<WorkTaskDto>.Success(dto));
    }

    /// <summary>
    /// Tạo công việc mới
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<WorkTaskDto>>> CreateTask([FromBody] CreateTaskDto request)
    {
        var assigneeIds = request.AssigneeIds ?? new List<Guid>();
        Guid? primaryAssignee = request.AssigneeId;
        if (!primaryAssignee.HasValue && assigneeIds.Count > 0)
            primaryAssignee = assigneeIds[0];
        var hasAssignee = primaryAssignee.HasValue || assigneeIds.Count > 0;

        var task = new WorkTask
        {
            Id = Guid.NewGuid(),
            TaskCode = "", // cấp ngay trước khi lưu
            Title = request.Title,
            Description = request.Description,
            TaskType = request.TaskType,
            Priority = request.Priority,
            Status = hasAssignee && request.RequireAcceptance
                ? WorkTaskStatus.Assigned
                : WorkTaskStatus.Todo,
            Progress = 0,
            StoreId = RequiredStoreId,
            AssignedById = CurrentUserId,
            AssigneeId = primaryAssignee,
            BranchId = request.BranchId,
            DepartmentId = request.DepartmentId,
            TemplateId = request.TemplateId,
            SlaReminderHours = request.SlaReminderHours ?? 24,
            AssignmentNote = request.AssignmentNote,
            StartDate = request.StartDate,
            DueDate = request.DueDate,
            EstimatedHours = request.EstimatedHours,
            ParentTaskId = request.ParentTaskId,
            Tags = request.Tags,
            Checklist = TaskV2Helper.NormalizeChecklist(request.Checklist),
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            Location = string.IsNullOrWhiteSpace(request.Location) ? null : request.Location.Trim(),
        };

        var v2Error = await ApplyProjectAndStageAsync(task, request.ProjectId, request.StageKey);
        if (v2Error != null)
            return Ok(AppResponse<WorkTaskDto>.Error(v2Error));
        // Tạo từ mẫu (giao nhanh): lấy biểu mẫu / khoán / check-in của mẫu nếu không truyền riêng.
        if (request.TemplateId.HasValue && request.FormSchema == null)
        {
            var tpl = await _dbContext.TaskTemplates.AsNoTracking()
                .FirstOrDefaultAsync(x => x.Id == request.TemplateId && x.StoreId == RequiredStoreId);
            if (tpl != null)
            {
                task.FormSchema = tpl.FormSchema;
                task.PieceRate = tpl.PieceRate;
                task.RequireCheckIn = tpl.RequireCheckIn;
                task.Checklist ??= TaskV2Helper.NormalizeChecklist(tpl.Checklist);
                // Giao nhanh chỉ gửi tên + người + hạn → lấy phần còn lại của mẫu (trước đây việc tạo từ mẫu
                // vẫn là «Công việc / Trung bình / không mô tả», nhìn chung chung dù đã chọn mẫu ngành).
                if (string.IsNullOrWhiteSpace(task.Description)) task.Description = tpl.Description;
                if (task.TaskType == TaskType.Task) task.TaskType = tpl.TaskType;
                if (task.Priority == TaskPriority.Medium) task.Priority = tpl.Priority;
                task.EstimatedHours ??= tpl.EstimatedHours;
                if (!task.DueDate.HasValue && tpl.DueAfterHours is > 0)
                    task.DueDate = VnTimeHelper.NowVnWall().AddHours(tpl.DueAfterHours.Value); // hạn lưu giờ VN
            }
        }
        var multiError = await ApplyMultiIndustryAsync(task, request.FormSchema, request.FormValues,
            request.CustomerId, request.CustomerName, request.CustomerPhone,
            request.RelatedType, request.RelatedId, request.RelatedLabel,
            request.Latitude, request.Longitude, request.RequireCheckIn, request.PieceRate, isUpdate: false);
        if (multiError != null)
            return Ok(AppResponse<WorkTaskDto>.Error(multiError));
        task.ProgressMode = request.ProgressMode
            ?? (task.Checklist != null ? TaskProgressMode.Checklist : TaskProgressMode.Manual);
        task.Progress = TaskV2Helper.AutoProgress(task) ?? 0;

        _dbContext.WorkTasks.Add(task);

        await TaskWorkflowHelper.SyncAssigneesAsync(
            _dbContext, task.Id, primaryAssignee, assigneeIds);

        if (request.BlockedByTaskIds?.Any() == true)
            await SyncTaskDependenciesAsync(task.Id, request.BlockedByTaskIds);

        // Add history
        _dbContext.TaskHistories.Add(new TaskHistory
        {
            Id = Guid.NewGuid(),
            TaskId = task.Id,
            UserId = CurrentUserId,
            ChangeType = "Created",
            NewValue = task.Title,
            Description = $"Task created by {CurrentUserEmail}"
        });

        await using (var tx = await Services.PosStoreLock.BeginAsync(_dbContext, Guid.Empty, Services.PosStoreLock.TaskCode))
        {
            task.TaskCode = (await TaskWorkflowHelper.NextTaskCodesAsync(_dbContext, 1))[0];
            await _dbContext.SaveChangesAsync();
            if (tx != null) await tx.CommitAsync();
        }

        // Reload with includes
        var createdTask = await _dbContext.WorkTasks
            .Include(t => t.Assignee)
            .Include(t => t.AssignedBy).Include(t => t.Project)
            .FirstOrDefaultAsync(t => t.Id == task.Id);

        try
        {
            var notifyEmployeeIds = new HashSet<Guid>();
            if (task.AssigneeId.HasValue) notifyEmployeeIds.Add(task.AssigneeId.Value);
            if (request.AssigneeIds != null)
            {
                foreach (var id in request.AssigneeIds.Where(id => id != Guid.Empty))
                    notifyEmployeeIds.Add(id);
            }

            foreach (var empId in notifyEmployeeIds)
            {
                var userId = await ResolveUserIdFromEmployeeId(empId);
                if (userId.HasValue && userId.Value != CurrentUserId)
                {
                    await notificationService.CreateAndSendAsync(
                        userId.Value, NotificationType.Info,
                        $"Việc mới: {TaskName(task.Title, 30)}",
                        $"Bạn được giao việc{TaskDueSuffix(task.DueDate)}",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return Ok(AppResponse<WorkTaskDto>.Success(MapToDto(createdTask!)));
    }

    /// <summary>
    /// Cập nhật công việc
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<WorkTaskDto>>> UpdateTask(Guid id, [FromBody] UpdateTaskDto request)
    {
        var task = await _dbContext.WorkTasks
            .AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<WorkTaskDto>.Error("Task not found"));

        if (!await TaskWorkflowHelper.CanModifyTaskAsync(
                _dbContext, task, CurrentUserId, RequiredStoreId, User))
            return Ok(AppResponse<WorkTaskDto>.Error("Bạn không có quyền sửa công việc này"));

        var histories = new List<TaskHistory>();

        // Track changes
        if (request.Title != null && request.Title != task.Title)
        {
            histories.Add(CreateHistory(task.Id, "TitleChanged", task.Title, request.Title));
            task.Title = request.Title;
        }

        if (request.Description != null)
            task.Description = request.Description;

        if (request.TaskType.HasValue && request.TaskType.Value != task.TaskType)
        {
            histories.Add(CreateHistory(task.Id, "TypeChanged", task.TaskType.ToString(), request.TaskType.Value.ToString()));
            task.TaskType = request.TaskType.Value;
        }

        if (request.Priority.HasValue && request.Priority.Value != task.Priority)
        {
            histories.Add(CreateHistory(task.Id, "PriorityChanged", task.Priority.ToString(), request.Priority.Value.ToString()));
            task.Priority = request.Priority.Value;
        }

        if (request.Status.HasValue && request.Status.Value != task.Status)
        {
            histories.Add(CreateHistory(task.Id, "StatusChanged", task.Status.ToString(), request.Status.Value.ToString()));
            var statusBefore = task.Status;
            task.Status = request.Status.Value;
            
            if (request.Status.Value == WorkTaskStatus.InProgress && task.ActualStartDate == null)
                task.ActualStartDate = VnTimeHelper.NowVnWall();
            
            if (request.Status.Value == WorkTaskStatus.Completed)
                task.CompletedDate = VnTimeHelper.NowVnWall();
            await OnStatusChangedAsync(task, statusBefore);
        }

        if (request.Progress.HasValue && request.Progress.Value != task.Progress)
        {
            histories.Add(CreateHistory(task.Id, "ProgressUpdated", task.Progress.ToString(), request.Progress.Value.ToString()));
            task.Progress = request.Progress.Value;
        }

        Guid? oldAssigneeId = null;
        if (request.AssigneeId.HasValue && request.AssigneeId != task.AssigneeId)
        {
            oldAssigneeId = task.AssigneeId;
            histories.Add(CreateHistory(task.Id, "AssigneeChanged", task.AssigneeId?.ToString(), request.AssigneeId.Value.ToString()));
            task.AssigneeId = request.AssigneeId;
        }

        task.StartDate = request.StartDate ?? task.StartDate;
        task.DueDate = request.DueDate ?? task.DueDate;
        task.EstimatedHours = request.EstimatedHours ?? task.EstimatedHours;
        task.ActualHours = request.ActualHours ?? task.ActualHours;
        task.Tags = request.Tags ?? task.Tags;
        if (request.Checklist != null)
            task.Checklist = TaskV2Helper.NormalizeChecklist(request.Checklist);
        task.CompletionNotes = request.CompletionNotes ?? task.CompletionNotes;
        if (request.Location != null)
            task.Location = string.IsNullOrWhiteSpace(request.Location) ? null : request.Location.Trim();
        if (request.ProgressMode.HasValue)
            task.ProgressMode = request.ProgressMode.Value;
        if (request.ProjectId.HasValue || request.StageKey != null)
        {
            var projectError = await ApplyProjectAndStageAsync(
                task,
                request.ProjectId.HasValue
                    ? (request.ProjectId == Guid.Empty ? null : request.ProjectId)
                    : task.ProjectId,
                request.StageKey ?? task.StageKey);
            if (projectError != null)
                return Ok(AppResponse<WorkTaskDto>.Error(projectError));
        }
        var multiError = await ApplyMultiIndustryAsync(task, request.FormSchema, request.FormValues,
            request.CustomerId, request.CustomerName, request.CustomerPhone,
            request.RelatedType, request.RelatedId, request.RelatedLabel,
            request.Latitude, request.Longitude, request.RequireCheckIn, request.PieceRate, isUpdate: true);
        if (multiError != null)
            return Ok(AppResponse<WorkTaskDto>.Error(multiError));
        if (task.ProgressMode == TaskProgressMode.Checklist &&
            TaskV2Helper.AutoProgress(task) is int autoProgress)
            task.Progress = autoProgress;
        if (request.BranchId.HasValue) task.BranchId = request.BranchId;
        if (request.DepartmentId.HasValue) task.DepartmentId = request.DepartmentId;
        if (request.SlaReminderHours.HasValue) task.SlaReminderHours = request.SlaReminderHours;
        if (request.AssignmentNote != null) task.AssignmentNote = request.AssignmentNote;

        if (request.AssigneeIds != null || request.AssigneeId.HasValue)
        {
            await TaskWorkflowHelper.SyncAssigneesAsync(
                _dbContext, task.Id, task.AssigneeId, request.AssigneeIds);
        }

        if (request.BlockedByTaskIds != null)
            await SyncTaskDependenciesAsync(task.Id, request.BlockedByTaskIds);

        task.UpdatedAt = DateTime.Now;
        task.UpdatedBy = CurrentUserEmail;

        if (histories.Any())
            _dbContext.TaskHistories.AddRange(histories);

        await _dbContext.SaveChangesAsync();

        // Notify new assignee when task is reassigned
        try
        {
            if (task.AssigneeId.HasValue && task.AssigneeId != oldAssigneeId)
            {
                var newAssigneeUserId = await ResolveUserIdFromEmployeeId(task.AssigneeId.Value);
                if (newAssigneeUserId.HasValue && newAssigneeUserId.Value != CurrentUserId)
                {
                    await notificationService.CreateAndSendAsync(
                        newAssigneeUserId.Value, NotificationType.Info,
                        $"Việc mới: {TaskName(task.Title, 30)}",
                        $"Bạn được giao việc{TaskDueSuffix(task.DueDate)}",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        var updatedTask = await _dbContext.WorkTasks
            .Include(t => t.Assignee)
            .Include(t => t.AssignedBy).Include(t => t.Project)
            .FirstOrDefaultAsync(t => t.Id == task.Id);

        return Ok(AppResponse<WorkTaskDto>.Success(MapToDto(updatedTask!)));
    }

    /// <summary>
    /// Cập nhật trạng thái công việc
    /// </summary>
    [HttpPatch("{id}/status")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<WorkTaskDto>>> UpdateTaskStatus(Guid id, [FromBody] UpdateTaskStatusDto request)
    {
        var task = await _dbContext.WorkTasks
            .AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<WorkTaskDto>.Error("Task not found"));

        if (!await TaskWorkflowHelper.CanModifyTaskAsync(
                _dbContext, task, CurrentUserId, RequiredStoreId, User))
            return Ok(AppResponse<WorkTaskDto>.Error("Bạn không có quyền cập nhật công việc này"));

        if (request.Status == WorkTaskStatus.InProgress || request.Status == WorkTaskStatus.Todo)
        {
            var blocked = await GetIncompleteBlockersAsync(task.Id);
            if (blocked.Count > 0)
                return Ok(AppResponse<WorkTaskDto>.Error(
                    $"Công việc bị chặn bởi: {string.Join(", ", blocked)}"));
        }

        if (request.Status is WorkTaskStatus.InReview or WorkTaskStatus.Completed &&
            task.Status is not (WorkTaskStatus.InReview or WorkTaskStatus.Completed))
        {
            var blocker = await CompletionBlockerAsync(task);
            if (blocker != null) return Ok(AppResponse<WorkTaskDto>.Error(blocker));
        }

        var oldStatus = task.Status;
        task.Status = request.Status;

        if (request.Progress.HasValue)
            task.Progress = request.Progress.Value;

        if (!string.IsNullOrEmpty(request.CompletionNotes))
            task.CompletionNotes = request.CompletionNotes;

        if (request.Status == WorkTaskStatus.InProgress && task.ActualStartDate == null)
            task.ActualStartDate = VnTimeHelper.NowVnWall();

        if (request.Status == WorkTaskStatus.Completed)
        {
            task.CompletedDate = VnTimeHelper.NowVnWall();
            task.Progress = 100;
        }

        await OnStatusChangedAsync(task, oldStatus);
        await SyncStageWithStatusAsync(task);
        task.UpdatedAt = DateTime.Now;
        task.UpdatedBy = CurrentUserEmail;
        await TaskV2Helper.RecalcParentAsync(_dbContext, task.ParentTaskId);

        _dbContext.TaskHistories.Add(CreateHistory(task.Id, "StatusChanged", oldStatus.ToString(), request.Status.ToString()));

        await _dbContext.SaveChangesAsync();

        var updatedTask = await _dbContext.WorkTasks
            .Include(t => t.Assignee)
            .Include(t => t.AssignedBy).Include(t => t.Project)
            .FirstOrDefaultAsync(t => t.Id == task.Id);

        try
        {
            var notifyUserId = task.AssignedById != CurrentUserId
                ? task.AssignedById
                : (task.AssigneeId.HasValue
                    ? await ResolveUserIdFromEmployeeId(task.AssigneeId.Value)
                    : null);
            // Hoàn thành → người giao chỉ nhận «Hoàn thành: …» bên dưới (trước đây nhận thêm «Trạng thái thay đổi»).
            var completedToAssigner = request.Status == WorkTaskStatus.Completed
                && task.AssignedById != Guid.Empty && task.AssignedById != CurrentUserId;
            if (notifyUserId.HasValue && notifyUserId.Value != CurrentUserId
                && !(completedToAssigner && notifyUserId.Value == task.AssignedById))
            {
                await notificationService.CreateAndSendAsync(
                    notifyUserId.Value, NotificationType.Info,
                    $"{TaskName(task.Title, 26)}: {TaskStatusLabel(request.Status).ToLower()}",
                    $"Chuyển từ «{TaskStatusLabel(oldStatus)}» sang «{TaskStatusLabel(request.Status)}»",
                    relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                    fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
            }
            if (completedToAssigner)
            {
                await notificationService.CreateAndSendAsync(
                    task.AssignedById, NotificationType.Success,
                    $"Hoàn thành: {TaskName(task.Title, 30)}",
                    TaskCompletedBody(task.CompletionNotes),
                    relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                    fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return Ok(AppResponse<WorkTaskDto>.Success(MapToDto(updatedTask!)));
    }

    /// <summary>
    /// Cập nhật tiến độ
    /// </summary>
    [HttpPatch("{id}/progress")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<WorkTaskDto>>> UpdateTaskProgress(Guid id, [FromBody] UpdateTaskProgressDto request)
    {
        var task = await _dbContext.WorkTasks
            .AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<WorkTaskDto>.Error("Task not found"));

        if (!await TaskWorkflowHelper.CanModifyTaskAsync(
                _dbContext, task, CurrentUserId, RequiredStoreId, User))
            return Ok(AppResponse<WorkTaskDto>.Error("Bạn không có quyền cập nhật tiến độ"));

        var oldProgress = task.Progress;
        task.Progress = Math.Clamp(request.Progress, 0, 100);

        if (!string.IsNullOrEmpty(request.Notes))
            task.CompletionNotes = request.Notes;

        // Auto-update status based on progress
        if (task.Progress == 100 && task.Status != WorkTaskStatus.Completed)
        {
            task.Status = WorkTaskStatus.Completed;
            task.CompletedDate = VnTimeHelper.NowVnWall();
        }
        else if (task.Progress > 0 && task.Status == WorkTaskStatus.Todo)
        {
            task.Status = WorkTaskStatus.InProgress;
            task.ActualStartDate ??= VnTimeHelper.NowVnWall();
        }

        task.UpdatedAt = DateTime.Now;
        task.UpdatedBy = CurrentUserEmail;

        _dbContext.TaskHistories.Add(CreateHistory(task.Id, "ProgressUpdated", oldProgress.ToString(), task.Progress.ToString()));

        // Auto-create progress update comment
        if (!string.IsNullOrEmpty(request.Notes) || !string.IsNullOrEmpty(request.ImageUrls) || !string.IsNullOrEmpty(request.LinkUrls))
        {
            _dbContext.TaskComments.Add(new TaskComment
            {
                Id = Guid.NewGuid(),
                TaskId = id,
                UserId = CurrentUserId,
                Content = request.Notes ?? $"Cập nhật tiến độ: {oldProgress}% → {task.Progress}%",
                CommentType = 1,
                ImageUrls = request.ImageUrls,
                LinkUrls = request.LinkUrls,
                ProgressSnapshot = task.Progress
            });
        }

        await _dbContext.SaveChangesAsync();

        // Notify task owner about progress
        try
        {
            if (task.AssignedById != Guid.Empty && task.AssignedById != CurrentUserId)
            {
                var progressNote = string.IsNullOrWhiteSpace(request.Notes)
                    ? $"Đạt {task.Progress}%"
                    : $"{task.Progress}% · {TaskName(request.Notes, 70)}";
                await notificationService.CreateAndSendAsync(
                    task.AssignedById, NotificationType.Info,
                    $"Tiến độ: {TaskName(task.Title, 30)}",
                    progressNote,
                    relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                    fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        var updatedTask = await _dbContext.WorkTasks
            .Include(t => t.Assignee)
            .Include(t => t.AssignedBy).Include(t => t.Project)
            .FirstOrDefaultAsync(t => t.Id == task.Id);

        return Ok(AppResponse<WorkTaskDto>.Success(MapToDto(updatedTask!)));
    }

    /// <summary>
    /// Xóa công việc (soft delete)
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteTask(Guid id)
    {
        var task = await _dbContext.WorkTasks
            .AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<bool>.Error("Task not found"));

        task.IsActive = false;
        task.Deleted = DateTime.Now;
        task.DeletedBy = CurrentUserEmail;

        await _dbContext.SaveChangesAsync();

        // Notify assignee about task deletion
        try
        {
            if (task.AssigneeId.HasValue)
            {
                var assigneeUserId = await ResolveUserIdFromEmployeeId(task.AssigneeId.Value);
                if (assigneeUserId.HasValue && assigneeUserId.Value != CurrentUserId)
                {
                    await notificationService.CreateAndSendAsync(
                        assigneeUserId.Value, NotificationType.Warning,
                        $"Đã hủy việc: {TaskName(task.Title, 28)}",
                        "Việc này đã bị xóa khỏi danh sách của bạn",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return Ok(AppResponse<bool>.Success(true));
    }

    #endregion

    #region Batch Operations

    /// <summary>
    /// Cập nhật trạng thái hàng loạt
    /// </summary>
    [HttpPost("batch/status")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<int>>> BatchUpdateStatus([FromBody] BatchUpdateStatusDto request)
    {
        var tasks = await _dbContext.WorkTasks
            .AsTracking()
            .Where(t => request.TaskIds.Contains(t.Id) && t.StoreId == RequiredStoreId && t.IsActive)
            .ToListAsync();


        foreach (var task in tasks)
        {
            var oldStatus = task.Status;
            task.Status = request.Status;
            task.UpdatedAt = DateTime.Now;
            task.UpdatedBy = CurrentUserEmail;

            if (request.Status == WorkTaskStatus.InProgress && task.ActualStartDate == null)
                task.ActualStartDate = VnTimeHelper.NowVnWall();

            if (request.Status == WorkTaskStatus.Completed)
            {
                task.CompletedDate = VnTimeHelper.NowVnWall();
                task.Progress = 100;
            }

            _dbContext.TaskHistories.Add(CreateHistory(task.Id, "StatusChanged", oldStatus.ToString(), request.Status.ToString()));
        }

        await _dbContext.SaveChangesAsync();

        // Notify assignees about batch status change
        try
        {
            foreach (var task in tasks.Where(t => t.AssigneeId.HasValue))
            {
                var assigneeUserId = await ResolveUserIdFromEmployeeId(task.AssigneeId!.Value);
                var completedToAssigner = request.Status == WorkTaskStatus.Completed
                    && task.AssignedById != Guid.Empty && task.AssignedById != CurrentUserId;
                // Người làm cũng là người giao → chỉ gửi «Hoàn thành: …», không gửi thêm «trạng thái thay đổi».
                if (assigneeUserId.HasValue && assigneeUserId.Value != CurrentUserId
                    && !(completedToAssigner && assigneeUserId.Value == task.AssignedById))
                {
                    await notificationService.CreateAndSendAsync(
                        assigneeUserId.Value, NotificationType.Info,
                        $"{TaskName(task.Title, 26)}: {TaskStatusLabel(request.Status).ToLower()}",
                        $"Chuyển sang «{TaskStatusLabel(request.Status)}»",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
                if (completedToAssigner)
                {
                    await notificationService.CreateAndSendAsync(
                        task.AssignedById, NotificationType.Success,
                        $"Hoàn thành: {TaskName(task.Title, 30)}",
                        TaskCompletedBody(task.CompletionNotes),
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return Ok(AppResponse<int>.Success(tasks.Count));
    }

    /// <summary>
    /// Gán công việc hàng loạt
    /// </summary>
    [HttpPost("batch/assign")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<int>>> BatchAssign([FromBody] BatchAssignDto request)
    {
        var tasks = await _dbContext.WorkTasks
            .AsTracking()
            .Where(t => request.TaskIds.Contains(t.Id) && t.StoreId == RequiredStoreId && t.IsActive)
            .ToListAsync();

        var coAssignees = request.AssigneeIds?
            .Where(id => id != request.AssigneeId)
            .ToList();

        foreach (var task in tasks)
        {
            var oldAssignee = task.AssigneeId;
            task.AssigneeId = request.AssigneeId;
            if (request.DueDate.HasValue) task.DueDate = request.DueDate;
            if (!string.IsNullOrWhiteSpace(request.AssignmentNote))
                task.AssignmentNote = request.AssignmentNote;
            task.Status = WorkTaskStatus.Assigned;
            task.AcceptedAt = null;
            task.RejectionReason = null;
            task.UpdatedAt = DateTime.Now;
            task.UpdatedBy = CurrentUserEmail;

            await TaskWorkflowHelper.SyncAssigneesAsync(
                _dbContext, task.Id, request.AssigneeId, coAssignees);

            _dbContext.TaskHistories.Add(CreateHistory(
                task.Id, "AssigneeChanged", oldAssignee?.ToString(), request.AssigneeId.ToString()));
        }

        await _dbContext.SaveChangesAsync();

        // Notify new assignee about batch assignment
        try
        {
            var newAssigneeUserId = await ResolveUserIdFromEmployeeId(request.AssigneeId);
            if (newAssigneeUserId.HasValue && newAssigneeUserId.Value != CurrentUserId)
            {
                foreach (var task in tasks)
                {
                    await notificationService.CreateAndSendAsync(
                        newAssigneeUserId.Value, NotificationType.Info,
                        $"Việc mới: {TaskName(task.Title, 30)}",
                        $"Bạn được giao việc{TaskDueSuffix(task.DueDate)}",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return Ok(AppResponse<int>.Success(tasks.Count));
    }

    /// <summary>
    /// Xóa hàng loạt
    /// </summary>
    [HttpPost("batch/delete")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<int>>> BatchDelete([FromBody] BatchDeleteDto request)
    {
        var tasks = await _dbContext.WorkTasks
            .AsTracking()
            .Where(t => request.TaskIds.Contains(t.Id) && t.StoreId == RequiredStoreId)
            .ToListAsync();

        foreach (var task in tasks)
        {
            task.IsActive = false;
            task.Deleted = DateTime.Now;
            task.DeletedBy = CurrentUserEmail;
        }

        await _dbContext.SaveChangesAsync();

        // Notify assignees about batch deletion
        try
        {
            foreach (var task in tasks.Where(t => t.AssigneeId.HasValue))
            {
                var assigneeUserId = await ResolveUserIdFromEmployeeId(task.AssigneeId!.Value);
                if (assigneeUserId.HasValue && assigneeUserId.Value != CurrentUserId)
                {
                    await notificationService.CreateAndSendAsync(
                        assigneeUserId.Value, NotificationType.Warning,
                        $"Đã hủy việc: {TaskName(task.Title, 28)}",
                        "Việc này đã bị xóa khỏi danh sách của bạn",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return Ok(AppResponse<int>.Success(tasks.Count));
    }

    #endregion

    #region Comments

    /// <summary>
    /// Lấy comments của task
    /// </summary>
    [HttpGet("{taskId}/comments")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TaskCommentDto>>>> GetComments(Guid taskId)
    {
        if (await GetViewableTaskAsync(taskId) == null)
            return Ok(AppResponse<List<TaskCommentDto>>.Error("Bạn không có quyền xem công việc này"));

        var comments = await _dbContext.TaskComments
            .Include(c => c.User)
            .Include(c => c.Replies!)
                .ThenInclude(r => r.User)
            .Where(c => c.TaskId == taskId && c.ParentCommentId == null)
            .OrderByDescending(c => c.CreatedAt)
            .ToListAsync();

        var dtos = comments.Select(MapCommentToDto).ToList();
        return Ok(AppResponse<List<TaskCommentDto>>.Success(dtos));
    }

    /// <summary>
    /// Thêm comment
    /// </summary>
    [HttpPost("{taskId}/comments")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TaskCommentDto>>> AddComment(Guid taskId, [FromBody] CreateCommentDto request)
    {
        // AsTracking: bình luận «cập nhật tiến độ» sửa luôn tiến độ / trạng thái của việc.
        var task = await _dbContext.WorkTasks.AsTracking().FirstOrDefaultAsync(t => t.Id == taskId);
        if (task == null || task.StoreId != RequiredStoreId)
            return Ok(AppResponse<TaskCommentDto>.Error("Task not found"));

        if (!await TaskWorkflowHelper.CanModifyTaskAsync(
                _dbContext, task, CurrentUserId, RequiredStoreId, User))
            return Ok(AppResponse<TaskCommentDto>.Error("Bạn không có quyền bình luận công việc này"));

        var comment = new TaskComment
        {
            Id = Guid.NewGuid(),
            TaskId = taskId,
            UserId = CurrentUserId,
            Content = request.Content,
            ParentCommentId = request.ParentCommentId,
            CommentType = request.CommentType,
            ImageUrls = request.ImageUrls,
            LinkUrls = request.LinkUrls,
            ProgressSnapshot = request.ProgressPercent
        };

        _dbContext.TaskComments.Add(comment);

        // If this is a progress update comment, also update task progress
        if (request.CommentType == 1 && request.ProgressPercent.HasValue)
        {
            var oldProgress = task.Progress;
            task.Progress = Math.Clamp(request.ProgressPercent.Value, 0, 100);
            
            if (task.Progress == 100 && task.Status != WorkTaskStatus.Completed)
            {
                task.Status = WorkTaskStatus.Completed;
                task.CompletedDate = VnTimeHelper.NowVnWall();
            }
            else if (task.Progress > 0 && task.Status == WorkTaskStatus.Todo)
            {
                task.Status = WorkTaskStatus.InProgress;
                task.ActualStartDate ??= VnTimeHelper.NowVnWall();
            }
            
            task.UpdatedAt = DateTime.Now;
            task.UpdatedBy = CurrentUserEmail;
            
            _dbContext.TaskHistories.Add(CreateHistory(task.Id, "ProgressUpdated", oldProgress.ToString(), task.Progress.ToString()));
        }

        _dbContext.TaskHistories.Add(new TaskHistory
        {
            Id = Guid.NewGuid(),
            TaskId = taskId,
            UserId = CurrentUserId,
            ChangeType = "CommentAdded",
            NewValue = request.Content.Length > 100 ? request.Content[..100] + "..." : request.Content,
            Description = $"Comment added by {CurrentUserEmail}"
        });

        await _dbContext.SaveChangesAsync();

        // Notify task assignees and owner about new comment
        try
        {
            var notifiedUserIds = new HashSet<Guid>();

            // Notify primary assignee
            if (task.AssigneeId.HasValue)
            {
                var assigneeUserId = await ResolveUserIdFromEmployeeId(task.AssigneeId.Value);
                if (assigneeUserId.HasValue && assigneeUserId.Value != CurrentUserId)
                    notifiedUserIds.Add(assigneeUserId.Value);
            }

            // Notify additional assignees
            var taskAssignees = await _dbContext.TaskAssignees
                .Where(ta => ta.TaskId == taskId)
                .Select(ta => ta.EmployeeId)
                .ToListAsync();
            foreach (var empId in taskAssignees)
            {
                var uid = await ResolveUserIdFromEmployeeId(empId);
                if (uid.HasValue && uid.Value != CurrentUserId)
                    notifiedUserIds.Add(uid.Value);
            }

            // Notify task owner if not already notified
            if (task.AssignedById != Guid.Empty && task.AssignedById != CurrentUserId)
                notifiedUserIds.Add(task.AssignedById);

            var preview = string.IsNullOrWhiteSpace(request.Content)
                ? "Có cập nhật mới"
                : TaskName(request.Content, 80);
            var notifTitle = request.CommentType == 1
                ? $"Tiến độ: {TaskName(task.Title, 30)}"
                : $"Bình luận: {TaskName(task.Title, 28)}";
            foreach (var userId in notifiedUserIds)
            {
                await notificationService.CreateAndSendAsync(
                    userId, NotificationType.Info,
                    notifTitle,
                    preview,
                    relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                    fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        var createdComment = await _dbContext.TaskComments
            .Include(c => c.User)
            .FirstOrDefaultAsync(c => c.Id == comment.Id);

        return Ok(AppResponse<TaskCommentDto>.Success(MapCommentToDto(createdComment!)));
    }

    /// <summary>
    /// Xóa comment
    /// </summary>
    [HttpDelete("{taskId}/comments/{commentId}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteComment(Guid taskId, Guid commentId)
    {
        // TaskComment không có StoreId → phải kiểm tra công việc thuộc cửa hàng hiện tại.
        if (await GetViewableTaskAsync(taskId) == null)
            return Ok(AppResponse<bool>.Error("Bạn không có quyền xem công việc này"));

        var comment = await _dbContext.TaskComments
            .FirstOrDefaultAsync(c => c.Id == commentId && c.TaskId == taskId);

        if (comment == null)
            return Ok(AppResponse<bool>.Error("Comment not found"));

        // Only allow owner or manager to delete
        if (comment.UserId != CurrentUserId && !User.IsInRole("Admin") && !User.IsInRole("Manager"))
            return Ok(AppResponse<bool>.Error("You can only delete your own comments"));

        _dbContext.TaskComments.Remove(comment);
        await _dbContext.SaveChangesAsync();

        return Ok(AppResponse<bool>.Success(true));
    }

    #endregion

    #region Statistics & Kanban

    /// <summary>
    /// Lấy thống kê công việc
    /// </summary>
    [HttpGet("statistics")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<TaskStatisticsDto>>> GetStatistics(
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        var storeId = RequiredStoreId;
        var query = _dbContext.WorkTasks
            .Where(t => t.StoreId == storeId && t.IsActive);

        query = await TaskWorkflowHelper.ApplyViewerScopeAsync(
            query, _dbContext, storeId, CurrentUserId, User);

        var branchScope = await BranchQueryHelper.ResolveEmployeeScopeAsync(
            _dbContext, storeId, branchId, includeChildBranches);
        if (branchScope != null)
        {
            if (branchScope.IsEmpty)
                return Ok(AppResponse<TaskStatisticsDto>.Success(new TaskStatisticsDto()));
            query = TaskWorkflowHelper.ApplyBranchFilter(query, branchScope);
        }

        if (fromDate.HasValue)
            query = query.Where(t => t.CreatedAt >= fromDate.Value);
        if (toDate.HasValue)
            query = query.Where(t => t.CreatedAt <= toDate.Value);

        // Use server-side aggregation instead of loading all tasks into memory
        var now = VnTimeHelper.NowVnWall();
        var statusCounts = await query
            .GroupBy(t => t.Status)
            .Select(g => new { Status = g.Key, Count = g.Count() })
            .ToListAsync();
        var totalTasks = statusCounts.Sum(x => x.Count);
        var completedCount = statusCounts.FirstOrDefault(x => x.Status == WorkTaskStatus.Completed)?.Count ?? 0;

        var overdueCount = await query
            .CountAsync(t => t.DueDate < now && t.Status != WorkTaskStatus.Completed && t.Status != WorkTaskStatus.Cancelled);
        var avgProgress = totalTasks > 0 ? await query.AverageAsync(t => t.Progress) : 0;

        var byPriority = await query
            .GroupBy(t => t.Priority)
            .Select(g => new TasksByPriorityDto { Priority = g.Key, Count = g.Count() })
            .OrderByDescending(x => x.Priority)
            .ToListAsync();

        var byType = await query
            .GroupBy(t => t.TaskType)
            .Select(g => new TasksByTypeDto { TaskType = g.Key, Count = g.Count() })
            .ToListAsync();

        var stats = new TaskStatisticsDto
        {
            TotalTasks = totalTasks,
            TodoCount = statusCounts.FirstOrDefault(x => x.Status == WorkTaskStatus.Todo)?.Count ?? 0,
            InProgressCount = statusCounts.FirstOrDefault(x => x.Status == WorkTaskStatus.InProgress)?.Count ?? 0,
            InReviewCount = statusCounts.FirstOrDefault(x => x.Status == WorkTaskStatus.InReview)?.Count ?? 0,
            CompletedCount = completedCount,
            CancelledCount = statusCounts.FirstOrDefault(x => x.Status == WorkTaskStatus.Cancelled)?.Count ?? 0,
            OnHoldCount = statusCounts.FirstOrDefault(x => x.Status == WorkTaskStatus.OnHold)?.Count ?? 0,
            AssignedCount = statusCounts.FirstOrDefault(x => x.Status == WorkTaskStatus.Assigned)?.Count ?? 0,
            OverdueCount = overdueCount,
            CompletionRate = totalTasks > 0 ? Math.Round((double)completedCount / totalTasks * 100, 1) : 0,
            AverageProgress = Math.Round(avgProgress, 1),
            ByPriority = byPriority,
            ByType = byType
        };

        if (TaskWorkflowHelper.IsManagerOrAdmin(User))
        {
            var assigneeQuery = _dbContext.WorkTasks
                .Where(t => t.StoreId == storeId && t.IsActive && t.AssigneeId != null);
            if (branchScope != null)
                assigneeQuery = TaskWorkflowHelper.ApplyBranchFilter(assigneeQuery, branchScope);
            if (fromDate.HasValue)
                assigneeQuery = assigneeQuery.Where(t => t.CreatedAt >= fromDate.Value);
            if (toDate.HasValue)
                assigneeQuery = assigneeQuery.Where(t => t.CreatedAt <= toDate.Value);

            stats.ByAssignee = await assigneeQuery
                .GroupBy(t => new { t.AssigneeId, t.Assignee!.FirstName, t.Assignee!.LastName })
                .Select(g => new TasksByAssigneeDto
                {
                    EmployeeId = g.Key.AssigneeId!.Value,
                    EmployeeName = (g.Key.LastName ?? "") + " " + (g.Key.FirstName ?? ""),
                    TotalTasks = g.Count(),
                    CompletedTasks = g.Count(t => t.Status == WorkTaskStatus.Completed),
                    InProgressTasks = g.Count(t => t.Status == WorkTaskStatus.InProgress),
                    OverdueTasks = g.Count(t => t.DueDate < now && t.Status != WorkTaskStatus.Completed && t.Status != WorkTaskStatus.Cancelled)
                })
                .OrderByDescending(x => x.TotalTasks)
                .Take(10)
                .ToListAsync();
        }

        return Ok(AppResponse<TaskStatisticsDto>.Success(stats));
    }

    /// <summary>
    /// Lấy Kanban board view
    /// </summary>
    [HttpGet("kanban")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<KanbanBoardDto>>> GetKanbanBoard(
        [FromQuery] Guid? assigneeId = null,
        [FromQuery] TaskPriority? priority = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool? onlyAssignedToMe = null)
    {
        var query = _dbContext.WorkTasks
            .Include(t => t.Assignee)
            .Include(t => t.AssignedBy).Include(t => t.Project)
            .Include(t => t.TaskAssignees!)
                .ThenInclude(ta => ta.Employee)
            .Where(t => t.StoreId == RequiredStoreId && t.IsActive && t.ParentTaskId == null);

        query = await TaskWorkflowHelper.ApplyViewerScopeAsync(
            query, _dbContext, RequiredStoreId, CurrentUserId, User);

        if (assigneeId.HasValue)
            query = query.Where(t => t.AssigneeId == assigneeId.Value || t.TaskAssignees!.Any(ta => ta.EmployeeId == assigneeId.Value));

        if (priority.HasValue)
            query = query.Where(t => t.Priority == priority.Value);

        if (branchId.HasValue)
        {
            var branchScope = await BranchQueryHelper.ResolveEmployeeScopeAsync(
                _dbContext, RequiredStoreId, branchId, true);
            query = TaskWorkflowHelper.ApplyBranchFilter(query, branchScope);
        }

        if (onlyAssignedToMe == true)
        {
            var emp = await TaskWorkflowHelper.GetEmployeeForUserAsync(
                _dbContext, RequiredStoreId, CurrentUserId);
            if (emp != null)
                query = query.Where(t =>
                    t.AssigneeId == emp.Id ||
                    t.TaskAssignees!.Any(ta => ta.EmployeeId == emp.Id));
        }

        var tasks = await query.OrderByDescending(t => t.Priority).ThenBy(t => t.DueDate).ToListAsync();

        var statuses = new[]
        {
            WorkTaskStatus.Assigned,
            WorkTaskStatus.Todo,
            WorkTaskStatus.InProgress,
            WorkTaskStatus.InReview,
            WorkTaskStatus.OnHold,
            WorkTaskStatus.Completed,
            WorkTaskStatus.Cancelled
        };

        var board = new KanbanBoardDto
        {
            Columns = statuses.Select(status => new KanbanColumnDto
            {
                Status = status,
                TaskCount = tasks.Count(t => t.Status == status),
                Tasks = tasks.Where(t => t.Status == status).Select(t => MapToDto(t)).ToList()
            }).ToList()
        };

        return Ok(AppResponse<KanbanBoardDto>.Success(board));
    }

    /// <summary>
    /// Lấy lịch sử task
    /// </summary>
    [HttpGet("{taskId}/history")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TaskHistoryDto>>>> GetTaskHistory(Guid taskId)
    {
        if (await GetViewableTaskAsync(taskId) == null)
            return Ok(AppResponse<List<TaskHistoryDto>>.Error("Bạn không có quyền xem công việc này"));

        var histories = await _dbContext.TaskHistories
            .Include(h => h.User)
            .Where(h => h.TaskId == taskId)
            .OrderByDescending(h => h.CreatedAt)
            .Take(50)
            .ToListAsync();

        var dtos = histories.Select(h => new TaskHistoryDto
        {
            Id = h.Id,
            TaskId = h.TaskId,
            UserId = h.UserId,
            UserName = h.User?.UserName,
            ChangeType = h.ChangeType,
            OldValue = h.OldValue,
            NewValue = h.NewValue,
            Description = h.Description,
            CreatedAt = h.CreatedAt
        }).ToList();

        return Ok(AppResponse<List<TaskHistoryDto>>.Success(dtos));
    }

    #endregion

    #region Reminders (Đốc thúc)

    /// <summary>
    /// Gửi đốc thúc công việc
    /// </summary>
    [HttpPost("{taskId}/reminders")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<TaskReminderDto>>> SendReminder(Guid taskId, [FromBody] CreateReminderDto request)
    {
        var task = await _dbContext.WorkTasks
            .Include(t => t.Assignee)
            .FirstOrDefaultAsync(t => t.Id == taskId && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<TaskReminderDto>.Error("Task not found"));

        var reminder = new TaskReminder
        {
            Id = Guid.NewGuid(),
            TaskId = taskId,
            SentById = CurrentUserId,
            SentToId = request.SentToId,
            Message = request.Message,
            UrgencyLevel = request.UrgencyLevel
        };

        _dbContext.TaskReminders.Add(reminder);

        _dbContext.TaskHistories.Add(new TaskHistory
        {
            Id = Guid.NewGuid(),
            TaskId = taskId,
            UserId = CurrentUserId,
            ChangeType = "ReminderSent",
            NewValue = request.Message.Length > 100 ? request.Message[..100] + "..." : request.Message,
            Description = $"Đốc thúc gửi bởi {CurrentUserEmail}"
        });

        await _dbContext.SaveChangesAsync();

        // Notify reminder target - resolve Employee.Id → ApplicationUser.Id
        try
        {
            var sentToUserId = await ResolveUserIdFromEmployeeId(request.SentToId);
            if (sentToUserId.HasValue)
            {
                await notificationService.CreateAndSendAsync(
                    sentToUserId.Value, NotificationType.Reminder,
                    $"Nhắc việc: {TaskName(task.Title, 30)}",
                    string.IsNullOrWhiteSpace(request.Message)
                        ? $"Bạn được nhắc làm việc này{TaskDueSuffix(task.DueDate)}"
                        : TaskName(request.Message, 80),
                    relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                    fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        var dto = await _dbContext.TaskReminders
            .Include(r => r.SentBy)
            .Include(r => r.SentTo)
            .Include(r => r.Task)
            .Where(r => r.Id == reminder.Id)
            .Select(r => new TaskReminderDto
            {
                Id = r.Id,
                TaskId = r.TaskId,
                TaskTitle = r.Task!.Title,
                TaskCode = r.Task.TaskCode,
                SentById = r.SentById,
                SentByName = r.SentBy!.UserName,
                SentToId = r.SentToId,
                SentToName = r.SentTo != null ? r.SentTo.LastName + " " + r.SentTo.FirstName : null,
                Message = r.Message,
                UrgencyLevel = r.UrgencyLevel,
                IsRead = r.IsRead,
                ReadAt = r.ReadAt,
                CreatedAt = r.CreatedAt
            })
            .FirstAsync();

        return Ok(AppResponse<TaskReminderDto>.Success(dto));
    }

    /// <summary>
    /// Lấy danh sách đốc thúc của task
    /// </summary>
    [HttpGet("{taskId}/reminders")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TaskReminderDto>>>> GetReminders(Guid taskId)
    {
        if (await GetViewableTaskAsync(taskId) == null)
            return Ok(AppResponse<List<TaskReminderDto>>.Error("Bạn không có quyền xem công việc này"));

        var reminders = await _dbContext.TaskReminders
            .Include(r => r.SentBy)
            .Include(r => r.SentTo)
            .Where(r => r.TaskId == taskId)
            .OrderByDescending(r => r.CreatedAt)
            .Select(r => new TaskReminderDto
            {
                Id = r.Id,
                TaskId = r.TaskId,
                SentById = r.SentById,
                SentByName = r.SentBy!.UserName,
                SentToId = r.SentToId,
                SentToName = r.SentTo != null ? r.SentTo.LastName + " " + r.SentTo.FirstName : null,
                Message = r.Message,
                UrgencyLevel = r.UrgencyLevel,
                IsRead = r.IsRead,
                ReadAt = r.ReadAt,
                CreatedAt = r.CreatedAt
            })
            .ToListAsync();

        return Ok(AppResponse<List<TaskReminderDto>>.Success(reminders));
    }

    /// <summary>
    /// Đánh dấu đốc thúc đã đọc
    /// </summary>
    [HttpPatch("reminders/{reminderId}/read")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> MarkReminderRead(Guid reminderId)
    {
        var reminder = await _dbContext.TaskReminders.AsTracking().FirstOrDefaultAsync(r => r.Id == reminderId);
        if (reminder == null || await GetViewableTaskAsync(reminder.TaskId) == null)
            return Ok(AppResponse<bool>.Error("Reminder not found"));

        reminder.IsRead = true;
        reminder.ReadAt = VnTimeHelper.NowVnWall();
        await _dbContext.SaveChangesAsync();

        return Ok(AppResponse<bool>.Success(true));
    }

    #endregion

    #region Evaluations (Đánh giá)

    /// <summary>
    /// Đánh giá công việc
    /// </summary>
    [HttpPost("{taskId}/evaluations")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<TaskEvaluationDto>>> CreateEvaluation(Guid taskId, [FromBody] CreateEvaluationDto request)
    {
        var task = await _dbContext.WorkTasks
            .FirstOrDefaultAsync(t => t.Id == taskId && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<TaskEvaluationDto>.Error("Task not found"));

        // Check if already evaluated by this user
        var existing = await _dbContext.TaskEvaluations
            .AsTracking()
            .FirstOrDefaultAsync(e => e.TaskId == taskId && e.EvaluatorId == CurrentUserId);

        if (existing != null)
        {
            existing.QualityScore = request.QualityScore;
            existing.TimelinessScore = request.TimelinessScore;
            existing.OverallScore = request.OverallScore;
            existing.Comment = request.Comment;
            existing.UpdatedAt = DateTime.Now;
        }
        else
        {
            existing = new TaskEvaluation
            {
                Id = Guid.NewGuid(),
                TaskId = taskId,
                EvaluatorId = CurrentUserId,
                QualityScore = request.QualityScore,
                TimelinessScore = request.TimelinessScore,
                OverallScore = request.OverallScore,
                Comment = request.Comment
            };
            _dbContext.TaskEvaluations.Add(existing);
        }

        _dbContext.TaskHistories.Add(new TaskHistory
        {
            Id = Guid.NewGuid(),
            TaskId = taskId,
            UserId = CurrentUserId,
            ChangeType = "Evaluated",
            NewValue = $"Chất lượng: {request.QualityScore}/5, Tiến độ: {request.TimelinessScore}/5, Tổng: {request.OverallScore}/5",
            Description = $"Đánh giá bởi {CurrentUserEmail}"
        });

        await _dbContext.SaveChangesAsync();

        // Notify task assignee about evaluation - resolve Employee.Id → ApplicationUser.Id
        try
        {
            if (task.AssigneeId.HasValue)
            {
                var assigneeUserId = await ResolveUserIdFromEmployeeId(task.AssigneeId.Value);
                if (assigneeUserId.HasValue && assigneeUserId.Value != CurrentUserId)
                {
                    await notificationService.CreateAndSendAsync(
                        assigneeUserId.Value, NotificationType.Info,
                        $"{TaskName(task.Title, 26)} được chấm {request.OverallScore}/5",
                        $"Chất lượng {request.QualityScore}/5 · tiến độ {request.TimelinessScore}/5",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return Ok(AppResponse<TaskEvaluationDto>.Success(new TaskEvaluationDto
        {
            Id = existing.Id,
            TaskId = taskId,
            TaskTitle = task.Title,
            EvaluatorId = existing.EvaluatorId,
            QualityScore = existing.QualityScore,
            TimelinessScore = existing.TimelinessScore,
            OverallScore = existing.OverallScore,
            Comment = existing.Comment,
            CreatedAt = existing.CreatedAt
        }));
    }

    /// <summary>
    /// Lấy đánh giá của task
    /// </summary>
    [HttpGet("{taskId}/evaluations")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Task", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TaskEvaluationDto>>>> GetEvaluations(Guid taskId)
    {
        if (await GetViewableTaskAsync(taskId) == null)
            return Ok(AppResponse<List<TaskEvaluationDto>>.Error("Bạn không có quyền xem công việc này"));

        var evaluations = await _dbContext.TaskEvaluations
            .Include(e => e.Evaluator)
            .Include(e => e.Task)
            .Where(e => e.TaskId == taskId)
            .OrderByDescending(e => e.CreatedAt)
            .Select(e => new TaskEvaluationDto
            {
                Id = e.Id,
                TaskId = e.TaskId,
                TaskTitle = e.Task!.Title,
                EvaluatorId = e.EvaluatorId,
                EvaluatorName = e.Evaluator!.UserName,
                QualityScore = e.QualityScore,
                TimelinessScore = e.TimelinessScore,
                OverallScore = e.OverallScore,
                Comment = e.Comment,
                CreatedAt = e.CreatedAt
            })
            .ToListAsync();

        return Ok(AppResponse<List<TaskEvaluationDto>>.Success(evaluations));
    }

    #endregion

    #region Update Task (full update)

    /// <summary>
    /// Cập nhật công việc (dùng trong Flutter)
    /// </summary>
    [HttpPut("{id}/full")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Task", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<WorkTaskDto>>> UpdateTaskFull(Guid id, [FromBody] UpdateTaskDto request)
    {
        var task = await _dbContext.WorkTasks
            .AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == RequiredStoreId);

        if (task == null)
            return Ok(AppResponse<WorkTaskDto>.Error("Task not found"));

        var histories = new List<TaskHistory>();

        if (request.Title != null && request.Title != task.Title)
        {
            histories.Add(CreateHistory(task.Id, "TitleChanged", task.Title, request.Title));
            task.Title = request.Title;
        }
        if (request.Description != null) task.Description = request.Description;
        if (request.TaskType.HasValue && request.TaskType.Value != task.TaskType)
        {
            histories.Add(CreateHistory(task.Id, "TypeChanged", task.TaskType.ToString(), request.TaskType.Value.ToString()));
            task.TaskType = request.TaskType.Value;
        }
        if (request.Priority.HasValue && request.Priority.Value != task.Priority)
        {
            histories.Add(CreateHistory(task.Id, "PriorityChanged", task.Priority.ToString(), request.Priority.Value.ToString()));
            task.Priority = request.Priority.Value;
        }
        if (request.Status.HasValue && request.Status.Value != task.Status)
        {
            histories.Add(CreateHistory(task.Id, "StatusChanged", task.Status.ToString(), request.Status.Value.ToString()));
            task.Status = request.Status.Value;
            if (request.Status.Value == WorkTaskStatus.InProgress && task.ActualStartDate == null) task.ActualStartDate = VnTimeHelper.NowVnWall();
            if (request.Status.Value == WorkTaskStatus.Completed) { task.CompletedDate = VnTimeHelper.NowVnWall(); task.Progress = 100; }
        }
        if (request.Progress.HasValue && request.Progress.Value != task.Progress)
        {
            histories.Add(CreateHistory(task.Id, "ProgressUpdated", task.Progress.ToString(), request.Progress.Value.ToString()));
            task.Progress = request.Progress.Value;
        }
        Guid? oldFullAssigneeId = null;
        if (request.AssigneeId.HasValue && request.AssigneeId != task.AssigneeId)
        {
            oldFullAssigneeId = task.AssigneeId;
            histories.Add(CreateHistory(task.Id, "AssigneeChanged", task.AssigneeId?.ToString(), request.AssigneeId.Value.ToString()));
            task.AssigneeId = request.AssigneeId;
            if (request.AssigneeIds == null &&
                task.Status != WorkTaskStatus.Completed &&
                task.Status != WorkTaskStatus.Cancelled)
            {
                task.Status = WorkTaskStatus.Assigned;
                task.AcceptedAt = null;
            }
        }

        task.StartDate = request.StartDate ?? task.StartDate;
        task.DueDate = request.DueDate ?? task.DueDate;
        task.EstimatedHours = request.EstimatedHours ?? task.EstimatedHours;
        task.ActualHours = request.ActualHours ?? task.ActualHours;
        task.Tags = request.Tags ?? task.Tags;
        if (request.Checklist != null)
            task.Checklist = TaskV2Helper.NormalizeChecklist(request.Checklist);
        task.CompletionNotes = request.CompletionNotes ?? task.CompletionNotes;
        if (request.Location != null)
            task.Location = string.IsNullOrWhiteSpace(request.Location) ? null : request.Location.Trim();
        if (request.ProgressMode.HasValue)
            task.ProgressMode = request.ProgressMode.Value;
        if (request.ProjectId.HasValue || request.StageKey != null)
        {
            var projectError = await ApplyProjectAndStageAsync(
                task,
                request.ProjectId.HasValue
                    ? (request.ProjectId == Guid.Empty ? null : request.ProjectId)
                    : task.ProjectId,
                request.StageKey ?? task.StageKey);
            if (projectError != null)
                return Ok(AppResponse<WorkTaskDto>.Error(projectError));
        }
        if (task.ProgressMode == TaskProgressMode.Checklist &&
            TaskV2Helper.AutoProgress(task) is int autoProgress)
            task.Progress = autoProgress;
        if (request.BranchId.HasValue) task.BranchId = request.BranchId;
        if (request.DepartmentId.HasValue) task.DepartmentId = request.DepartmentId;
        if (request.SlaReminderHours.HasValue) task.SlaReminderHours = request.SlaReminderHours;
        if (request.AssignmentNote != null) task.AssignmentNote = request.AssignmentNote;

        if (request.AssigneeIds != null || request.AssigneeId.HasValue)
            await TaskWorkflowHelper.SyncAssigneesAsync(
                _dbContext, task.Id, task.AssigneeId, request.AssigneeIds);

        if (request.BlockedByTaskIds != null)
            await SyncTaskDependenciesAsync(task.Id, request.BlockedByTaskIds);

        task.UpdatedAt = DateTime.Now;
        task.UpdatedBy = CurrentUserEmail;

        if (histories.Any()) _dbContext.TaskHistories.AddRange(histories);
        await _dbContext.SaveChangesAsync();

        // Notify new assignee when task is reassigned
        try
        {
            if (task.AssigneeId.HasValue && task.AssigneeId != oldFullAssigneeId)
            {
                var newAssigneeUserId = await ResolveUserIdFromEmployeeId(task.AssigneeId.Value);
                if (newAssigneeUserId.HasValue && newAssigneeUserId.Value != CurrentUserId)
                {
                    await notificationService.CreateAndSendAsync(
                        newAssigneeUserId.Value, NotificationType.Info,
                        $"Việc mới: {TaskName(task.Title, 30)}",
                        $"Bạn được giao việc{TaskDueSuffix(task.DueDate)}",
                        relatedEntityId: task.Id, relatedEntityType: "WorkTask",
                        fromUserId: CurrentUserId, categoryCode: "task", storeId: RequiredStoreId);
                }
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        var updatedTask = await _dbContext.WorkTasks.Include(t => t.Assignee).Include(t => t.AssignedBy).Include(t => t.Project).FirstOrDefaultAsync(t => t.Id == task.Id);
        return Ok(AppResponse<WorkTaskDto>.Success(MapToDto(updatedTask!)));
    }

    #endregion

    #region Private Helpers

    private WorkTaskDto MapToDto(WorkTask task, bool includeDetails = false)
    {
        var dto = new WorkTaskDto
        {
            Id = task.Id,
            TaskCode = task.TaskCode,
            Title = task.Title,
            Description = task.Description,
            TaskType = task.TaskType,
            Priority = task.Priority,
            Status = task.Status,
            Progress = task.Progress,
            StoreId = task.StoreId,
            StoreName = task.Store?.Name,
            AssignedById = task.AssignedById,
            AssignedByName = task.AssignedBy?.UserName,
            AssigneeId = task.AssigneeId,
            AssigneeName = task.Assignee != null ? $"{task.Assignee.LastName} {task.Assignee.FirstName}" : null,
            BranchId = task.BranchId,
            DepartmentId = task.DepartmentId,
            TemplateId = task.TemplateId,
            SlaReminderHours = task.SlaReminderHours,
            AcceptedAt = task.AcceptedAt,
            RejectionReason = task.RejectionReason,
            AssignmentNote = task.AssignmentNote,
            StartDate = task.StartDate,
            DueDate = task.DueDate,
            ActualStartDate = task.ActualStartDate,
            CompletedDate = task.CompletedDate,
            EstimatedHours = task.EstimatedHours,
            ActualHours = task.ActualHours,
            ParentTaskId = task.ParentTaskId,
            ParentTaskTitle = task.ParentTask?.Title,
            Tags = task.Tags,
            Checklist = task.Checklist,
            CompletionNotes = task.CompletionNotes,
            ProjectId = task.ProjectId,
            ProjectName = task.Project?.Name,
            ProjectColor = task.Project?.Color,
            StageKey = task.StageKey,
            ProgressMode = task.ProgressMode,
            Location = task.Location,
            CreatedAt = task.CreatedAt,
            CreatedBy = task.CreatedBy,
            UpdatedAt = task.UpdatedAt,
            IsActive = task.IsActive,
            Assignees = task.TaskAssignees?.Select(ta => new TaskAssigneeDto
            {
                Id = ta.Id,
                TaskId = ta.TaskId,
                EmployeeId = ta.EmployeeId,
                EmployeeName = ta.Employee != null ? $"{ta.Employee.LastName} {ta.Employee.FirstName}" : null,
                EmployeeCode = ta.Employee?.EmployeeCode,
                Role = ta.Role,
                AssignedAt = ta.AssignedAt
            }).ToList()
        };
        MapMultiIndustry(task, dto);

        if (includeDetails)
        {
            dto.Comments = task.Comments?.Where(c => c.ParentCommentId == null)
                .Select(MapCommentToDto).ToList();
            var media = Media;
            dto.Attachments = task.Attachments?.OrderByDescending(a => a.CreatedAt).Select(a => ToMediaDto(a, media)).ToList();
            dto.SubTasks = task.SubTasks?.Select(st => MapToDto(st)).ToList();
        }

        return dto;
    }

    private TaskCommentDto MapCommentToDto(TaskComment comment)
    {
        return new TaskCommentDto
        {
            Id = comment.Id,
            TaskId = comment.TaskId,
            UserId = comment.UserId,
            UserName = comment.User?.UserName,
            Content = comment.Content,
            ParentCommentId = comment.ParentCommentId,
            CommentType = comment.CommentType,
            ImageUrls = comment.ImageUrls,
            LinkUrls = comment.LinkUrls,
            ProgressSnapshot = comment.ProgressSnapshot,
            CreatedAt = comment.CreatedAt,
            Replies = comment.Replies?.Select(MapCommentToDto).ToList()
        };
    }

    private TaskHistory CreateHistory(Guid taskId, string changeType, string? oldValue, string? newValue)
    {
        return new TaskHistory
        {
            Id = Guid.NewGuid(),
            TaskId = taskId,
            UserId = CurrentUserId,
            ChangeType = changeType,
            OldValue = oldValue,
            NewValue = newValue,
            Description = FormatHistoryDescription(changeType, oldValue, newValue)
        };
    }

    private static string FormatHistoryDescription(
        string changeType, string? oldValue, string? newValue) =>
        changeType switch
        {
            "StatusChanged" =>
                $"Đổi trạng thái: {LocalizeTaskStatus(oldValue)} → {LocalizeTaskStatus(newValue)}",
            "ProgressUpdated" =>
                $"Cập nhật tiến độ: {oldValue ?? "0"}% → {newValue ?? "0"}%",
            "TitleChanged" => "Đổi tiêu đề công việc",
            "TypeChanged" =>
                $"Đổi loại: {LocalizeTaskType(oldValue)} → {LocalizeTaskType(newValue)}",
            "PriorityChanged" =>
                $"Đổi ưu tiên: {LocalizeTaskPriority(oldValue)} → {LocalizeTaskPriority(newValue)}",
            "AssigneeChanged" => "Đổi người thực hiện",
            _ => $"Cập nhật: {oldValue ?? "—"} → {newValue ?? "—"}"
        };

    private static string LocalizeTaskStatus(string? value) => value switch
    {
        "Todo" => "Chờ làm",
        "InProgress" => "Đang làm",
        "InReview" => "Đang xem xét",
        "Completed" => "Hoàn thành",
        "Cancelled" => "Đã hủy",
        "OnHold" => "Tạm hoãn",
        "Assigned" => "Chờ xác nhận",
        _ => value ?? "—"
    };

    private static string LocalizeTaskType(string? value) => value switch
    {
        "Task" => "Công việc",
        "Bug" => "Lỗi",
        "Feature" => "Tính năng",
        "Improvement" => "Cải tiến",
        "Meeting" => "Cuộc họp",
        "Other" => "Khác",
        _ => value ?? "—"
    };

    private static string LocalizeTaskPriority(string? value) => value switch
    {
        "Low" => "Thấp",
        "Medium" => "Trung bình",
        "High" => "Cao",
        "Urgent" => "Khẩn cấp",
        _ => value ?? "—"
    };

    #endregion
}



