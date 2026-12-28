using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.DTOs.Tasks;

// =========== Task DTOs ===========

public class WorkTaskDto
{
    public Guid Id { get; set; }
    public string TaskCode { get; set; } = string.Empty;
    public string Title { get; set; } = string.Empty;
    public string? Description { get; set; }
    public TaskType TaskType { get; set; }
    public string TaskTypeName => TaskType.ToString();
    public TaskPriority Priority { get; set; }
    public string PriorityName => Priority.ToString();
    public WorkTaskStatus Status { get; set; }
    public string StatusName => Status.ToString();
    public int Progress { get; set; }
    
    public Guid StoreId { get; set; }
    public string? StoreName { get; set; }
    
    public Guid AssignedById { get; set; }
    public string? AssignedByName { get; set; }
    
    public Guid? AssigneeId { get; set; }
    public string? AssigneeName { get; set; }

    public Guid? BranchId { get; set; }
    public Guid? DepartmentId { get; set; }
    public Guid? TemplateId { get; set; }
    public int? SlaReminderHours { get; set; }
    public DateTime? AcceptedAt { get; set; }
    public string? RejectionReason { get; set; }
    public string? AssignmentNote { get; set; }
    public List<Guid>? BlockedByTaskIds { get; set; }
    
    public DateTime? StartDate { get; set; }
    public DateTime? DueDate { get; set; }
    public DateTime? ActualStartDate { get; set; }
    public DateTime? CompletedDate { get; set; }
    
    public decimal? EstimatedHours { get; set; }
    public decimal? ActualHours { get; set; }
    
    public Guid? ParentTaskId { get; set; }
    public string? ParentTaskTitle { get; set; }
    
    public string? Tags { get; set; }
    public string? Checklist { get; set; }
    public string? CompletionNotes { get; set; }

    public Guid? ProjectId { get; set; }
    public string? ProjectName { get; set; }
    public string? ProjectColor { get; set; }
    public string? StageKey { get; set; }
    public TaskProgressMode ProgressMode { get; set; }
    public string? Location { get; set; }
    
    // ─── Đa ngành ───
    public string? FormSchema { get; set; }
    public string? FormValues { get; set; }
    public Guid? CustomerId { get; set; }
    public string? CustomerName { get; set; }
    public string? CustomerPhone { get; set; }
    public string? RelatedType { get; set; }
    public Guid? RelatedId { get; set; }
    public string? RelatedLabel { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
    public bool RequireCheckIn { get; set; }
    public decimal? PieceRate { get; set; }
    public bool PieceRatePaid { get; set; }
    public int ReworkCount { get; set; }

    public bool IsOverdue => DueDate.HasValue && DueDate.Value < VnTimeHelper.NowVnWall() && Status != WorkTaskStatus.Completed && Status != WorkTaskStatus.Cancelled;
    
    public int SubTaskCount { get; set; }
    public int CompletedSubTaskCount { get; set; }
    public int CommentCount { get; set; }
    public int AttachmentCount { get; set; }
    
    public List<TaskAssigneeDto>? Assignees { get; set; }
    public List<TaskCommentDto>? Comments { get; set; }
    public List<TaskAttachmentDto>? Attachments { get; set; }
    public List<WorkTaskDto>? SubTasks { get; set; }
    
    public DateTime CreatedAt { get; set; }
    public string? CreatedBy { get; set; }
    public DateTime? UpdatedAt { get; set; }
    public bool IsActive { get; set; }
}

public class TaskCommentDto
{
    public Guid Id { get; set; }
    public Guid TaskId { get; set; }
    public Guid UserId { get; set; }
    public string? UserName { get; set; }
    public string? UserAvatar { get; set; }
    public string Content { get; set; } = string.Empty;
    public Guid? ParentCommentId { get; set; }
    public int CommentType { get; set; }
    public string? ImageUrls { get; set; }
    public string? LinkUrls { get; set; }
    public int? ProgressSnapshot { get; set; }
    public DateTime CreatedAt { get; set; }
    public List<TaskCommentDto>? Replies { get; set; }
}

public class TaskAttachmentDto
{
    public Guid Id { get; set; }
    public Guid TaskId { get; set; }
    public Guid UploadedById { get; set; }
    public string? UploadedByName { get; set; }
    public string FileName { get; set; } = string.Empty;
    public string FilePath { get; set; } = string.Empty;
    public string? ContentType { get; set; }
    public long FileSize { get; set; }
    public DateTime CreatedAt { get; set; }
    public string? Category { get; set; }
    public string? ChecklistItemId { get; set; }
    public string? Caption { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
    public string? StorageKind { get; set; }
    /// <summary>Đường dẫn xem ảnh (máy chủ hoặc proxy có chữ ký cho ảnh trên Google Drive).</summary>
    public string? Url { get; set; }
    /// <summary>Cảnh báo khi lưu (vd Google Drive lỗi → đã lưu máy chủ).</summary>
    public string? Warning { get; set; }
}

public class TaskAssigneeDto
{
    public Guid Id { get; set; }
    public Guid TaskId { get; set; }
    public Guid EmployeeId { get; set; }
    public string? EmployeeName { get; set; }
    public string? EmployeeCode { get; set; }
    public string? EmployeeAvatar { get; set; }
    public string? Role { get; set; }
    public DateTime AssignedAt { get; set; }
}

public class TaskHistoryDto
{
    public Guid Id { get; set; }
    public Guid TaskId { get; set; }
    public Guid UserId { get; set; }
    public string? UserName { get; set; }
    public string ChangeType { get; set; } = string.Empty;
    public string? OldValue { get; set; }
    public string? NewValue { get; set; }
    public string? Description { get; set; }
    public DateTime CreatedAt { get; set; }
}

// =========== Create/Update DTOs ===========

public class CreateTaskDto
{
    public string Title { get; set; } = string.Empty;
    public string? Description { get; set; }
    public TaskType TaskType { get; set; } = TaskType.Task;
    public TaskPriority Priority { get; set; } = TaskPriority.Medium;
    public Guid? AssigneeId { get; set; }
    public List<Guid>? AssigneeIds { get; set; }
    public Guid? BranchId { get; set; }
    public Guid? DepartmentId { get; set; }
    public Guid? TemplateId { get; set; }
    public int? SlaReminderHours { get; set; }
    public string? AssignmentNote { get; set; }
    public List<Guid>? BlockedByTaskIds { get; set; }
    public DateTime? StartDate { get; set; }
    public DateTime? DueDate { get; set; }
    public decimal? EstimatedHours { get; set; }
    public Guid? ParentTaskId { get; set; }
    public string? Tags { get; set; }
    public string? Checklist { get; set; }
    public bool RequireAcceptance { get; set; } = true;
    public Guid? ProjectId { get; set; }
    public string? StageKey { get; set; }
    public TaskProgressMode? ProgressMode { get; set; }
    public string? Location { get; set; }
    // ─── Đa ngành ───
    /// <summary>Biểu mẫu riêng (JSON mảng trường).</summary>
    public string? FormSchema { get; set; }
    public Guid? CustomerId { get; set; }
    public string? CustomerName { get; set; }
    public string? CustomerPhone { get; set; }
    public string? RelatedType { get; set; }
    public Guid? RelatedId { get; set; }
    public string? RelatedLabel { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
    public bool? RequireCheckIn { get; set; }
    public decimal? PieceRate { get; set; }
    /// <summary>Giá trị biểu mẫu cần gộp (khoá → giá trị; chuỗi rỗng = xoá).</summary>
    public Dictionary<string, string?>? FormValues { get; set; }
}

public class UpdateTaskDto
{
    public string? Title { get; set; }
    public string? Description { get; set; }
    public TaskType? TaskType { get; set; }
    public TaskPriority? Priority { get; set; }
    public WorkTaskStatus? Status { get; set; }
    public int? Progress { get; set; }
    public Guid? AssigneeId { get; set; }
    public List<Guid>? AssigneeIds { get; set; }
    public Guid? BranchId { get; set; }
    public Guid? DepartmentId { get; set; }
    public int? SlaReminderHours { get; set; }
    public string? AssignmentNote { get; set; }
    public List<Guid>? BlockedByTaskIds { get; set; }
    public DateTime? StartDate { get; set; }
    public DateTime? DueDate { get; set; }
    public decimal? EstimatedHours { get; set; }
    public decimal? ActualHours { get; set; }
    public string? Tags { get; set; }
    public string? Checklist { get; set; }
    public string? CompletionNotes { get; set; }
    public Guid? ProjectId { get; set; }
    public string? StageKey { get; set; }
    public TaskProgressMode? ProgressMode { get; set; }
    public string? Location { get; set; }
    // ─── Đa ngành ───
    /// <summary>Biểu mẫu riêng (JSON mảng trường).</summary>
    public string? FormSchema { get; set; }
    public Guid? CustomerId { get; set; }
    public string? CustomerName { get; set; }
    public string? CustomerPhone { get; set; }
    public string? RelatedType { get; set; }
    public Guid? RelatedId { get; set; }
    public string? RelatedLabel { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
    public bool? RequireCheckIn { get; set; }
    public decimal? PieceRate { get; set; }
    /// <summary>Giá trị biểu mẫu cần gộp (khoá → giá trị; chuỗi rỗng = xoá).</summary>
    public Dictionary<string, string?>? FormValues { get; set; }
}

public class AcceptTaskDto
{
    public bool StartImmediately { get; set; }
}

public class RejectTaskDto
{
    public string Reason { get; set; } = string.Empty;
}

public class TaskAssignmentDashboardDto
{
    public int AssignedByMeCount { get; set; }
    public int PendingAcceptanceCount { get; set; }
    public int OverdueAssignedCount { get; set; }
    public int MyActiveCount { get; set; }
    public List<WorkTaskDto> PendingAcceptance { get; set; } = new();
    public List<WorkTaskDto> RecentlyAssigned { get; set; } = new();
    public List<TasksByAssigneeDto>? WorkloadByAssignee { get; set; }
}

public class TaskTemplateDto
{
    public Guid Id { get; set; }
    public string Name { get; set; } = string.Empty;
    public string Title { get; set; } = string.Empty;
    public string? Description { get; set; }
    public TaskType TaskType { get; set; }
    public TaskPriority Priority { get; set; }
    public decimal? EstimatedHours { get; set; }
    public int? DefaultSlaReminderHours { get; set; }
    public string? Tags { get; set; }
    public string? Checklist { get; set; }
    public bool IsActive { get; set; }
    public string? IndustryKey { get; set; }
    public string? StageKey { get; set; }
    public TaskProgressMode ProgressMode { get; set; }
    public Guid? ProjectId { get; set; }
    public TaskRecurrenceType RecurrenceType { get; set; }
    public string? RecurrenceDays { get; set; }
    public string? RecurrenceTime { get; set; }
    public int? DueAfterHours { get; set; }
    public string? FormSchema { get; set; }
    public decimal? PieceRate { get; set; }
    public bool AssignOnShift { get; set; }
    public bool RequireCheckIn { get; set; }
    public List<Guid>? DefaultAssigneeIds { get; set; }
    [System.Text.Json.Serialization.JsonIgnore]
    public string? DefaultAssigneeIdsRaw { get; set; }
    public DateTime? NextRunAt { get; set; }
    public DateTime? LastRunAt { get; set; }
}

public class CreateTaskTemplateDto
{
    public string Name { get; set; } = string.Empty;
    public string Title { get; set; } = string.Empty;
    public string? Description { get; set; }
    public TaskType TaskType { get; set; } = TaskType.Task;
    public TaskPriority Priority { get; set; } = TaskPriority.Medium;
    public decimal? EstimatedHours { get; set; }
    public int? DefaultSlaReminderHours { get; set; }
    public string? Tags { get; set; }
    public string? Checklist { get; set; }
    public string? StageKey { get; set; }
    public TaskProgressMode ProgressMode { get; set; } = TaskProgressMode.Checklist;
    public Guid? ProjectId { get; set; }
    public TaskRecurrenceType RecurrenceType { get; set; }
    public string? RecurrenceDays { get; set; }
    public string? RecurrenceTime { get; set; }
    public int? DueAfterHours { get; set; }
    public string? FormSchema { get; set; }
    public decimal? PieceRate { get; set; }
    public bool AssignOnShift { get; set; }
    public bool RequireCheckIn { get; set; }
    public List<Guid>? DefaultAssigneeIds { get; set; }
}

public class CreateTaskFromTemplateDto
{
    public Guid TemplateId { get; set; }
    public Guid? AssigneeId { get; set; }
    public List<Guid>? AssigneeIds { get; set; }
    public DateTime? StartDate { get; set; }
    public DateTime? DueDate { get; set; }
    public Guid? BranchId { get; set; }
    public Guid? DepartmentId { get; set; }
    public Guid? ProjectId { get; set; }
    public string? StageKey { get; set; }
    public string? Location { get; set; }
    public Guid? CustomerId { get; set; }
    public string? CustomerName { get; set; }
    public string? CustomerPhone { get; set; }
    public string? RelatedType { get; set; }
    public Guid? RelatedId { get; set; }
    public string? RelatedLabel { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
}

public class TaskDependencyDto
{
    public Guid Id { get; set; }
    public Guid TaskId { get; set; }
    public Guid DependsOnTaskId { get; set; }
    public string? DependsOnTaskTitle { get; set; }
    public WorkTaskStatus? DependsOnStatus { get; set; }
}

public class AddTaskDependencyDto
{
    public Guid DependsOnTaskId { get; set; }
}

public class UpdateTaskStatusDto
{
    public WorkTaskStatus Status { get; set; }
    public int? Progress { get; set; }
    public string? CompletionNotes { get; set; }
}

public class UpdateTaskProgressDto
{
    public int Progress { get; set; }
    public string? Notes { get; set; }
    public string? ImageUrls { get; set; }
    public string? LinkUrls { get; set; }
}

public class AssignTaskDto
{
    public List<Guid> EmployeeIds { get; set; } = new();
    public string? Role { get; set; }
}

public class CreateCommentDto
{
    public string Content { get; set; } = string.Empty;
    public Guid? ParentCommentId { get; set; }
    public int CommentType { get; set; }
    public string? ImageUrls { get; set; }
    public string? LinkUrls { get; set; }
    public int? ProgressPercent { get; set; }
}

// =========== Query DTOs ===========

public class TaskQueryParams
{
    public int Page { get; set; } = 1;
    public int PageSize { get; set; } = 20;
    public string? Search { get; set; }
    public WorkTaskStatus? Status { get; set; }
    public TaskPriority? Priority { get; set; }
    public TaskType? TaskType { get; set; }
    public Guid? AssigneeId { get; set; }
    public Guid? AssignedById { get; set; }
    public DateTime? FromDate { get; set; }
    public DateTime? ToDate { get; set; }
    public bool? IsOverdue { get; set; }
    public Guid? ParentTaskId { get; set; }
    public string? SortBy { get; set; }
    public bool SortDesc { get; set; } = true;
}

// =========== Statistics DTOs ===========

public class TaskStatisticsDto
{
    public int TotalTasks { get; set; }
    public int TodoCount { get; set; }
    public int InProgressCount { get; set; }
    public int InReviewCount { get; set; }
    public int CompletedCount { get; set; }
    public int CancelledCount { get; set; }
    public int OnHoldCount { get; set; }
    public int AssignedCount { get; set; }
    public int OverdueCount { get; set; }
    public double CompletionRate { get; set; }
    public double AverageProgress { get; set; }
    
    public List<TasksByPriorityDto>? ByPriority { get; set; }
    public List<TasksByTypeDto>? ByType { get; set; }
    public List<TasksByAssigneeDto>? ByAssignee { get; set; }
}

public class TasksByPriorityDto
{
    public TaskPriority Priority { get; set; }
    public string PriorityName => Priority.ToString();
    public int Count { get; set; }
}

public class TasksByTypeDto
{
    public TaskType TaskType { get; set; }
    public string TypeName => TaskType.ToString();
    public int Count { get; set; }
}

public class TasksByAssigneeDto
{
    public Guid EmployeeId { get; set; }
    public string? EmployeeName { get; set; }
    public int TotalTasks { get; set; }
    public int CompletedTasks { get; set; }
    public int InProgressTasks { get; set; }
    public int OverdueTasks { get; set; }
}

// =========== Kanban Board DTOs ===========

public class KanbanBoardDto
{
    public List<KanbanColumnDto> Columns { get; set; } = new();
}

public class KanbanColumnDto
{
    public WorkTaskStatus Status { get; set; }
    public string StatusName => Status.ToString();
    public int TaskCount { get; set; }
    public List<WorkTaskDto> Tasks { get; set; } = new();
}

// =========== Batch Operation DTOs ===========

public class BatchUpdateStatusDto
{
    public List<Guid> TaskIds { get; set; } = new();
    public WorkTaskStatus Status { get; set; }
}

public class BatchAssignDto
{
    public List<Guid> TaskIds { get; set; } = new();
    public Guid AssigneeId { get; set; }
    public List<Guid>? AssigneeIds { get; set; }
    public DateTime? DueDate { get; set; }
    public string? AssignmentNote { get; set; }
}

public class BatchDeleteDto
{
    public List<Guid> TaskIds { get; set; } = new();
}

// =========== Reminder DTOs ===========

public class TaskReminderDto
{
    public Guid Id { get; set; }
    public Guid TaskId { get; set; }
    public string? TaskTitle { get; set; }
    public string? TaskCode { get; set; }
    public Guid SentById { get; set; }
    public string? SentByName { get; set; }
    public Guid SentToId { get; set; }
    public string? SentToName { get; set; }
    public string Message { get; set; } = string.Empty;
    public int UrgencyLevel { get; set; }
    public bool IsRead { get; set; }
    public DateTime? ReadAt { get; set; }
    public DateTime CreatedAt { get; set; }
}

public class CreateReminderDto
{
    public Guid TaskId { get; set; }
    public Guid SentToId { get; set; }
    public string Message { get; set; } = string.Empty;
    public int UrgencyLevel { get; set; }
}

// =========== Evaluation DTOs ===========

public class TaskEvaluationDto
{
    public Guid Id { get; set; }
    public Guid TaskId { get; set; }
    public string? TaskTitle { get; set; }
    public Guid EvaluatorId { get; set; }
    public string? EvaluatorName { get; set; }
    public int QualityScore { get; set; }
    public int TimelinessScore { get; set; }
    public int OverallScore { get; set; }
    public string? Comment { get; set; }
    public DateTime CreatedAt { get; set; }
}

public class CreateEvaluationDto
{
    public int QualityScore { get; set; }
    public int TimelinessScore { get; set; }
    public int OverallScore { get; set; }
    public string? Comment { get; set; }
}
