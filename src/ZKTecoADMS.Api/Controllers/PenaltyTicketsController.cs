using ZKTecoADMS.Application.Helpers;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
[Authorize]
public class PenaltyTicketsController(
    ZKTecoDbContext dbContext,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService) : AuthenticatedControllerBase
{
    #region DTOs

    public class PenaltyTicketDto
    {
        public Guid Id { get; set; }
        public string TicketCode { get; set; } = string.Empty;
        public Guid EmployeeId { get; set; }
        public string EmployeeName { get; set; } = string.Empty;
        public string? EmployeeCode { get; set; }
        public string Type { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public decimal Amount { get; set; }
        public DateTime ViolationDate { get; set; }
        public int? MinutesLateOrEarly { get; set; }
        public string? ShiftStartTime { get; set; }
        public string? ShiftEndTime { get; set; }
        public DateTime? ActualPunchTime { get; set; }
        public int PenaltyTier { get; set; }
        public int? RepeatCountInMonth { get; set; }
        public string? Description { get; set; }
        public string? CancellationReason { get; set; }
        public Guid? ProcessedById { get; set; }
        public string? ProcessedByName { get; set; }
        public DateTime? ProcessedDate { get; set; }
        public Guid? CashTransactionId { get; set; }
        public string? CashTransactionCode { get; set; }
        /// <summary>Salary = trừ vào lương; Cash = thu tiền mặt (có phiếu thu); null = chưa duyệt.</summary>
        public string? CollectionMethod { get; set; }
        public DateTime CreatedAt { get; set; }
    }

    public class PenaltyTicketListResponse
    {
        public List<PenaltyTicketDto> Items { get; set; } = [];
        public int TotalCount { get; set; }
        public int Page { get; set; }
        public int PageSize { get; set; }
        public decimal TotalPendingAmount { get; set; }
        public decimal TotalApprovedAmount { get; set; }
    }

    public class CancelPenaltyRequest
    {
        public string? Reason { get; set; }
    }

    public class ApprovePenaltyRequest
    {
        public string? Note { get; set; }
    }

    public class CreatePenaltyTicketRequest
    {
        public Guid EmployeeId { get; set; }
        public string Type { get; set; } = "Violation";
        public decimal Amount { get; set; }
        public DateTime ViolationDate { get; set; }
        public int? MinutesLateOrEarly { get; set; }
        public string? Description { get; set; }
    }

    public class UpdatePenaltyTicketRequest
    {
        public string? Type { get; set; }
        public decimal? Amount { get; set; }
        public string? Description { get; set; }
    }

    public class PenaltyStatsSummary
    {
        public int TotalPending { get; set; }
        public int TotalApproved { get; set; }
        public int TotalAutoApproved { get; set; }
        public int TotalCancelled { get; set; }
        public decimal PendingAmount { get; set; }
        public decimal ApprovedAmount { get; set; }
    }

    #endregion

    /// <summary>
    /// Lấy danh sách phiếu phạt (có phân trang, lọc)
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "PenaltyTickets", "PenaltyReport")]
    public async Task<ActionResult<AppResponse<PenaltyTicketListResponse>>> GetPenaltyTickets(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 20,
        [FromQuery] Guid? employeeId = null,
        [FromQuery] PenaltyTicketStatus? status = null,
        [FromQuery] PenaltyTicketType? type = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] bool includeManual = false)
    {
        var storeId = RequiredStoreId;

        // Nhân viên chỉ xem phiếu phạt của mình (kể cả khi có quyền PenaltyReport).
        if (IsEmployee && !IsManager)
        {
            if (!EmployeeId.HasValue)
            {
                return Ok(AppResponse<PenaltyTicketListResponse>.Success(new PenaltyTicketListResponse
                {
                    Page = page,
                    PageSize = pageSize
                }));
            }
            employeeId = EmployeeId.Value;
        }

        var query = dbContext.PenaltyTickets
            .Include(pt => pt.Employee)
            .Include(pt => pt.ProcessedBy)
            .Include(pt => pt.CashTransaction)
            .Where(pt => pt.StoreId == storeId && pt.Deleted == null)
            .AsQueryable();

        var branchScope = await BranchQueryHelper.ResolveEmployeeScopeAsync(
            dbContext, storeId, branchId, includeChildBranches);
        if (await DepartmentHeadEmployeeIdsAsync() is { } dept)
            branchScope = new BranchQueryHelper.BranchEmployeeScope
            {
                EmployeeIds = branchScope == null ? [.. dept] : [.. dept.Where(branchScope.EmployeeIds.Contains)],
            };
        if (branchScope != null)
        {
            if (branchScope.IsEmpty)
            {
                return Ok(AppResponse<PenaltyTicketListResponse>.Success(new PenaltyTicketListResponse
                {
                    Page = page,
                    PageSize = pageSize
                }));
            }
            query = query.Where(pt => branchScope.EmployeeIds.Contains(pt.EmployeeId));
        }

        if (employeeId.HasValue)
            query = query.Where(pt => pt.EmployeeId == employeeId.Value);
        if (status.HasValue)
            query = query.Where(pt => pt.Status == status.Value);
        if (type.HasValue)
            query = query.Where(pt => pt.Type == type.Value);
        if (fromDate.HasValue)
            query = query.Where(pt => pt.ViolationDate >= fromDate.Value.Date);
        if (toDate.HasValue)
            query = query.Where(pt => pt.ViolationDate <= toDate.Value.Date);

        // Báo cáo phạt: gộp phạt thủ công (Thưởng / phạt → PaymentTransaction Type = Penalty) với phiếu
        // phạt chấm công — trước đây báo cáo chỉ có phiếu chấm công nên phạt thủ công không hiện.
        // Màn quản lý phiếu phạt (duyệt / hủy theo mã phiếu) không bật cờ này.
        var manual = includeManual && !type.HasValue
            ? await ManualPenaltyRowsAsync(storeId, branchScope?.EmployeeIds, employeeId, status, fromDate, toDate)
            : new List<PenaltyTicketDto>();

        var totalCount = await query.CountAsync() + manual.Count;

        var totalPending = await query.Where(pt => pt.Status == PenaltyTicketStatus.Pending).SumAsync(pt => pt.Amount)
            + manual.Where(m => m.Status == nameof(PenaltyTicketStatus.Pending)).Sum(m => m.Amount);
        var totalApproved = await query.Where(pt => pt.Status == PenaltyTicketStatus.Approved || pt.Status == PenaltyTicketStatus.AutoApproved).SumAsync(pt => pt.Amount)
            + manual.Where(m => m.Status == nameof(PenaltyTicketStatus.Approved)).Sum(m => m.Amount);

        var ordered = query
            .OrderByDescending(pt => pt.ViolationDate)
            .ThenByDescending(pt => pt.CreatedAt)
            .ThenBy(pt => pt.Id); // bảng lương ghép nhiều trang
        // Có phạt thủ công thì phải trộn hai nguồn trước khi chia trang (lấy đủ phiếu tới hết trang này).
        var paged = manual.Count == 0
            ? ordered.Skip((page - 1) * pageSize).Take(pageSize)
            : ordered.Take(page * pageSize);
        var items = await paged
            .Select(pt => new PenaltyTicketDto
            {
                Id = pt.Id,
                TicketCode = pt.TicketCode,
                EmployeeId = pt.EmployeeId,
                EmployeeName = pt.Employee != null ? (pt.Employee.LastName + " " + pt.Employee.FirstName).Trim() : "N/A",
                EmployeeCode = pt.Employee != null ? pt.Employee.EmployeeCode : null,
                Type = pt.Type.ToString(),
                Status = pt.Status.ToString(),
                Amount = pt.Amount,
                ViolationDate = pt.ViolationDate,
                MinutesLateOrEarly = pt.MinutesLateOrEarly,
                ShiftStartTime = pt.ShiftStartTime.HasValue ? pt.ShiftStartTime.Value.ToString(@"hh\:mm") : null,
                ShiftEndTime = pt.ShiftEndTime.HasValue ? pt.ShiftEndTime.Value.ToString(@"hh\:mm") : null,
                ActualPunchTime = pt.ActualPunchTime,
                PenaltyTier = pt.PenaltyTier,
                RepeatCountInMonth = pt.RepeatCountInMonth,
                Description = pt.Description,
                CancellationReason = pt.CancellationReason,
                ProcessedById = pt.ProcessedById,
                ProcessedByName = pt.ProcessedBy != null ? (pt.ProcessedBy.LastName + " " + pt.ProcessedBy.FirstName) : null,
                ProcessedDate = pt.ProcessedDate,
                CashTransactionId = pt.CashTransactionId,
                CashTransactionCode = pt.CashTransaction != null ? pt.CashTransaction.TransactionCode : null,
                CollectionMethod = pt.CollectionMethod,
                CreatedAt = pt.CreatedAt
            })
            .ToListAsync();
        if (manual.Count > 0)
        {
            items = items.Concat(manual)
                .OrderByDescending(i => i.ViolationDate)
                .ThenByDescending(i => i.CreatedAt)
                .Skip((page - 1) * pageSize)
                .Take(pageSize)
                .ToList();
        }

        var response = new PenaltyTicketListResponse
        {
            Items = items,
            TotalCount = totalCount,
            Page = page,
            PageSize = pageSize,
            TotalPendingAmount = totalPending,
            TotalApprovedAmount = totalApproved
        };

        return Ok(AppResponse<PenaltyTicketListResponse>.Success(response));
    }

    /// <summary>Phạt thủ công (Thưởng / phạt) dạng dòng phiếu phạt cho báo cáo — Type = «Manual».</summary>
    private async Task<List<PenaltyTicketDto>> ManualPenaltyRowsAsync(
        Guid storeId, IEnumerable<Guid>? scopeEmployeeIds, Guid? employeeId,
        PenaltyTicketStatus? status, DateTime? fromDate, DateTime? toDate)
    {
        var q = dbContext.PaymentTransactions.AsNoTracking()
            .Where(t => t.Type == "Penalty" && t.Deleted == null
                && t.EmployeeId != null && t.Employee != null && t.Employee.StoreId == storeId);
        if (scopeEmployeeIds != null) q = q.Where(t => scopeEmployeeIds.Contains(t.EmployeeId!.Value));
        if (employeeId.HasValue) q = q.Where(t => t.EmployeeId == employeeId.Value);
        if (fromDate.HasValue) q = q.Where(t => t.TransactionDate >= fromDate.Value.Date);
        if (toDate.HasValue) q = q.Where(t => t.TransactionDate < toDate.Value.Date.AddDays(1));
        var rows = await q
            .Select(t => new
            {
                t.Id, t.EmployeeId, t.Amount, t.TransactionDate, t.Description, t.Note, t.Status,
                t.Settlement, t.PaymentMethod, t.CashTransactionId, t.CreatedAt,
                EmpName = (t.Employee!.LastName + " " + t.Employee.FirstName).Trim(),
                EmpCode = t.Employee.EmployeeCode,
            })
            .ToListAsync();
        static string MapStatus(string? s) => (s ?? "").ToLowerInvariant() switch
        {
            "pending" => nameof(PenaltyTicketStatus.Pending),
            "cancelled" or "canceled" or "rejected" => nameof(PenaltyTicketStatus.Cancelled),
            _ => nameof(PenaltyTicketStatus.Approved),
        };
        var list = rows.Select(t => new PenaltyTicketDto
        {
            Id = t.Id,
            TicketCode = string.Empty,
            EmployeeId = t.EmployeeId!.Value,
            EmployeeName = t.EmpName,
            EmployeeCode = t.EmpCode,
            Type = "Manual",
            Status = MapStatus(t.Status),
            Amount = Math.Abs(t.Amount),
            ViolationDate = t.TransactionDate,
            Description = string.IsNullOrWhiteSpace(t.Note) ? t.Description : $"{t.Description} — {t.Note}",
            CashTransactionId = t.CashTransactionId,
            CollectionMethod = t.Settlement == "cash" ? "Cash" : null,
            CreatedAt = t.CreatedAt,
        }).ToList();
        if (status.HasValue)
        {
            var want = status.Value == PenaltyTicketStatus.AutoApproved ? PenaltyTicketStatus.Approved : status.Value;
            list = list.Where(m => m.Status == want.ToString()).ToList();
        }
        return list;
    }

    /// <summary>
    /// Lấy chi tiết phiếu phạt
    /// </summary>
    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PenaltyTicketDto>>> GetPenaltyTicket(Guid id)
    {
        var storeId = RequiredStoreId;
        var ticket = await dbContext.PenaltyTickets
            .Include(pt => pt.Employee)
            .Include(pt => pt.ProcessedBy)
            .Include(pt => pt.CashTransaction)
            .FirstOrDefaultAsync(pt => pt.Id == id && pt.StoreId == storeId && pt.Deleted == null);

        if (ticket == null)
            return NotFound(AppResponse<PenaltyTicketDto>.Fail("Phiếu phạt không tồn tại"));
        if (await DepartmentHeadEmployeeIdsAsync() is { } dept && !dept.Contains(ticket.EmployeeId))
            return Ok(AppResponse<PenaltyTicketDto>.Fail(ZKTecoADMS.Api.Services.ApprovalScopeGuard.OutOfScopeMessage));

        var dto = new PenaltyTicketDto
        {
            Id = ticket.Id,
            TicketCode = ticket.TicketCode,
            EmployeeId = ticket.EmployeeId,
            EmployeeName = ticket.Employee != null ? $"{ticket.Employee.LastName} {ticket.Employee.FirstName}".Trim() : "N/A",
            EmployeeCode = ticket.Employee?.EmployeeCode,
            Type = ticket.Type.ToString(),
            Status = ticket.Status.ToString(),
            Amount = ticket.Amount,
            ViolationDate = ticket.ViolationDate,
            MinutesLateOrEarly = ticket.MinutesLateOrEarly,
            ShiftStartTime = ticket.ShiftStartTime?.ToString(@"hh\:mm"),
            ShiftEndTime = ticket.ShiftEndTime?.ToString(@"hh\:mm"),
            ActualPunchTime = ticket.ActualPunchTime,
            PenaltyTier = ticket.PenaltyTier,
            RepeatCountInMonth = ticket.RepeatCountInMonth,
            Description = ticket.Description,
            CancellationReason = ticket.CancellationReason,
            ProcessedById = ticket.ProcessedById,
            ProcessedByName = ticket.ProcessedBy != null ? $"{ticket.ProcessedBy.LastName} {ticket.ProcessedBy.FirstName}".Trim() : null,
            ProcessedDate = ticket.ProcessedDate,
            CashTransactionId = ticket.CashTransactionId,
            CashTransactionCode = ticket.CashTransaction?.TransactionCode,
            CollectionMethod = ticket.CollectionMethod,
            CreatedAt = ticket.CreatedAt
        };

        return Ok(AppResponse<PenaltyTicketDto>.Success(dto));
    }

    /// <summary>
    /// Hủy phiếu phạt (Pending / Approved / AutoApproved). Nếu có phiếu thu liên kết → hủy luôn phiếu thu.
    /// </summary>
    [HttpPost("{id}/cancel")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<PenaltyTicketDto>>> CancelPenaltyTicket(Guid id, [FromBody] CancelPenaltyRequest request)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Penalty, id) is { } denied)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail(denied));
        var storeId = RequiredStoreId;
        var ticket = await dbContext.PenaltyTickets
            .Include(pt => pt.Employee)
            .Include(pt => pt.CashTransaction)
            .FirstOrDefaultAsync(pt => pt.Id == id && pt.StoreId == storeId && pt.Deleted == null);

        if (ticket == null)
            return NotFound(AppResponse<PenaltyTicketDto>.Fail("Phiếu phạt không tồn tại"));

        if (ticket.Status == PenaltyTicketStatus.Cancelled)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail("Phiếu phạt đã bị hủy"));

        if (ticket.Status != PenaltyTicketStatus.Pending
            && ticket.Status != PenaltyTicketStatus.Approved
            && ticket.Status != PenaltyTicketStatus.AutoApproved)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail("Không thể hủy phiếu phạt ở trạng thái hiện tại"));

        ticket.Status = PenaltyTicketStatus.Cancelled;
        ticket.CancellationReason = request.Reason;
        ticket.ProcessedById = CurrentUserId;
        ticket.ProcessedDate = DateTime.UtcNow;
        ticket.UpdatedAt = DateTime.UtcNow;

        var linkedCash = ticket.CashTransaction
            ?? await PenaltyTicketFinanceHelper.ResolveLinkedCashTransactionAsync(dbContext, ticket);
        if (PenaltyTicketFinanceHelper.CancelLinkedCashTransaction(linkedCash, request.Reason))
            dbContext.Update(linkedCash!);

        await CancelLinkedAttendancePenaltyTransactionsAsync(ticket);

        UpdateTicketOnly(ticket);
        await dbContext.SaveChangesAsync();

        // Notify employee
        await NotifyTicketEmployeeAsync(ticket.EmployeeId, ticket.Employee?.ApplicationUserId, NotificationType.Warning,
            $"Đã hủy phạt {PenaltyMoney(ticket.Amount)}",
            $"{PenaltyWhat(ticket)} · không trừ lương · {ticket.TicketCode}",
            ticket.Id);

        return Ok(AppResponse<PenaltyTicketDto>.Success(new PenaltyTicketDto
        {
            Id = ticket.Id,
            TicketCode = ticket.TicketCode,
            Status = ticket.Status.ToString(),
            CancellationReason = ticket.CancellationReason
        }));
    }

    /// <summary>
    /// Duyệt phiếu phạt thủ công → tạo phiếu thu ngay
    /// </summary>
    [HttpPost("{id}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<PenaltyTicketDto>>> ApprovePenaltyTicket(Guid id, [FromBody] ApprovePenaltyRequest? request)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Penalty, id) is { } denied)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail(denied));
        var storeId = RequiredStoreId;
        var ticket = await dbContext.PenaltyTickets
            .Include(pt => pt.Employee)
            .FirstOrDefaultAsync(pt => pt.Id == id && pt.StoreId == storeId && pt.Deleted == null);

        if (ticket == null)
            return NotFound(AppResponse<PenaltyTicketDto>.Fail("Phiếu phạt không tồn tại"));

        if (ticket.Status != PenaltyTicketStatus.Pending)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail("Chỉ có thể duyệt phiếu phạt đang chờ duyệt"));

        ticket.Status = PenaltyTicketStatus.Approved;
        ticket.ProcessedById = CurrentUserId;
        ticket.ProcessedDate = DateTime.UtcNow;
        ticket.UpdatedAt = DateTime.UtcNow;

        // Thu tiền mặt → phiếu thu; trừ vào lương → không tạo phiếu thu.
        var cashTransaction = await PenaltyTicketFinanceHelper.ApplyCollectionAsync(
            dbContext, ticket, CurrentUserId);

        UpdateTicketOnly(ticket);
        await dbContext.SaveChangesAsync();

        // Notify employee
        await NotifyTicketEmployeeAsync(ticket.EmployeeId, ticket.Employee?.ApplicationUserId, NotificationType.Info,
            $"Phạt {PenaltyMoney(ticket.Amount)} đã duyệt",
            $"{PenaltyWhat(ticket)} · {ticket.TicketCode}",
            ticket.Id);

        return Ok(AppResponse<PenaltyTicketDto>.Success(new PenaltyTicketDto
        {
            Id = ticket.Id,
            TicketCode = ticket.TicketCode,
            Status = ticket.Status.ToString(),
            CashTransactionId = cashTransaction?.Id,
            CashTransactionCode = cashTransaction?.TransactionCode,
            CollectionMethod = ticket.CollectionMethod,
        }));
    }

    /// <summary>
    /// Thống kê phiếu phạt theo tháng hoặc theo khoảng ngày
    /// </summary>
    [HttpGet("stats")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "PenaltyTickets", "PenaltyReport")]
    public async Task<ActionResult<AppResponse<PenaltyStatsSummary>>> GetPenaltyStats(
        [FromQuery] int? month = null,
        [FromQuery] int? year = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        var storeId = RequiredStoreId;
        // Use VN-local "now" instead of DateTime.Now: Linux containers run in UTC, and at
        // 00:00–07:00 VN that would point at the wrong month/year.
        var now = DateTime.UtcNow.AddHours(7);

        // Base query — todos os filtros comuns
        var query = dbContext.PenaltyTickets
            .Where(pt => pt.StoreId == storeId && pt.Deleted == null)
            .AsQueryable();

        if (fromDate.HasValue || toDate.HasValue)
        {
            // Lọc theo khoảng ngày tường minh (fromDate/toDate) khi được cung cấp.
            if (fromDate.HasValue)
                query = query.Where(pt => pt.ViolationDate >= fromDate.Value.Date);
            if (toDate.HasValue)
                query = query.Where(pt => pt.ViolationDate <= toDate.Value.Date);
        }
        else
        {
            // Fallback: lọc theo tháng/năm
            var targetMonth = month ?? now.Month;
            var targetYear = year ?? now.Year;
            var monthStart = new DateTime(targetYear, targetMonth, 1);
            var monthEnd = monthStart.AddMonths(1);
            query = query.Where(pt => pt.ViolationDate >= monthStart && pt.ViolationDate < monthEnd);
        }

        if (IsEmployee && !IsManager)
        {
            if (!EmployeeId.HasValue)
                return Ok(AppResponse<PenaltyStatsSummary>.Success(new PenaltyStatsSummary()));
            query = query.Where(pt => pt.EmployeeId == EmployeeId.Value);
        }
        if (await DepartmentHeadEmployeeIdsAsync() is { } dept)
            query = query.Where(pt => dept.Contains(pt.EmployeeId));
        else
        {
            var branchScope = await BranchQueryHelper.ResolveEmployeeScopeAsync(
                dbContext, storeId, branchId, includeChildBranches);
            if (branchScope != null)
            {
                if (branchScope.IsEmpty)
                    return Ok(AppResponse<PenaltyStatsSummary>.Success(new PenaltyStatsSummary()));
                query = query.Where(pt => branchScope.EmployeeIds.Contains(pt.EmployeeId));
            }
        }

        var stats = new PenaltyStatsSummary
        {
            TotalPending = await query.CountAsync(pt => pt.Status == PenaltyTicketStatus.Pending),
            TotalApproved = await query.CountAsync(pt => pt.Status == PenaltyTicketStatus.Approved),
            TotalAutoApproved = await query.CountAsync(pt => pt.Status == PenaltyTicketStatus.AutoApproved),
            TotalCancelled = await query.CountAsync(pt => pt.Status == PenaltyTicketStatus.Cancelled),
            PendingAmount = await query.Where(pt => pt.Status == PenaltyTicketStatus.Pending).SumAsync(pt => pt.Amount),
            ApprovedAmount = await query.Where(pt => pt.Status == PenaltyTicketStatus.Approved || pt.Status == PenaltyTicketStatus.AutoApproved).SumAsync(pt => pt.Amount),
        };

        return Ok(AppResponse<PenaltyStatsSummary>.Success(stats));
    }

    /// <summary>
    /// Lấy danh sách phiếu phạt của nhân viên đang đăng nhập
    /// </summary>
    [HttpGet("my")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "PenaltyTickets", "PenaltyReport")]
    public async Task<ActionResult<AppResponse<PenaltyTicketListResponse>>> GetMyPenaltyTickets(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 20,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null)
    {
        var storeId = RequiredStoreId;
        var userId = CurrentUserId;

        // Tìm Employee từ ApplicationUserId
        var employee = await dbContext.Employees
            .FirstOrDefaultAsync(e => e.ApplicationUserId == userId && e.StoreId == storeId);

        if (employee == null)
            return Ok(AppResponse<PenaltyTicketListResponse>.Success(new PenaltyTicketListResponse()));

        var query = dbContext.PenaltyTickets
            .Where(pt => pt.EmployeeId == employee.Id && pt.StoreId == storeId && pt.Deleted == null);

        if (fromDate.HasValue)
            query = query.Where(pt => pt.ViolationDate >= fromDate.Value.Date);
        if (toDate.HasValue)
            query = query.Where(pt => pt.ViolationDate <= toDate.Value.Date);

        var totalCount = await query.CountAsync();
        var items = await query
            .OrderByDescending(pt => pt.ViolationDate).ThenBy(pt => pt.Id)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(pt => new PenaltyTicketDto
            {
                Id = pt.Id,
                TicketCode = pt.TicketCode,
                EmployeeId = pt.EmployeeId,
                Type = pt.Type.ToString(),
                Status = pt.Status.ToString(),
                Amount = pt.Amount,
                ViolationDate = pt.ViolationDate,
                MinutesLateOrEarly = pt.MinutesLateOrEarly,
                ShiftStartTime = pt.ShiftStartTime.HasValue ? pt.ShiftStartTime.Value.ToString(@"hh\:mm") : null,
                ShiftEndTime = pt.ShiftEndTime.HasValue ? pt.ShiftEndTime.Value.ToString(@"hh\:mm") : null,
                ActualPunchTime = pt.ActualPunchTime,
                PenaltyTier = pt.PenaltyTier,
                Description = pt.Description,
                CancellationReason = pt.CancellationReason,
                ProcessedDate = pt.ProcessedDate,
                CreatedAt = pt.CreatedAt
            })
            .ToListAsync();

        return Ok(AppResponse<PenaltyTicketListResponse>.Success(new PenaltyTicketListResponse
        {
            Items = items,
            TotalCount = totalCount,
            Page = page,
            PageSize = pageSize
        }));
    }

    /// <summary>
    /// Tạo phiếu phạt thủ công
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<PenaltyTicketDto>>> CreatePenaltyTicket([FromBody] CreatePenaltyTicketRequest request)
    {
        var storeId = RequiredStoreId;
        // Phạt âm khi duyệt thành phiếu thu âm / trừ lương âm = thưởng trá hình.
        if (request.Amount < 0)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail("Số tiền phạt không được âm"));

        var employee = await dbContext.Employees
            .FirstOrDefaultAsync(e => e.Id == request.EmployeeId && e.StoreId == storeId);
        if (employee == null)
            return NotFound(AppResponse<PenaltyTicketDto>.Fail("Nhân viên không tồn tại"));

        if (!Enum.TryParse<PenaltyTicketType>(request.Type, out var ticketType))
            ticketType = PenaltyTicketType.Violation;

        var dateStr = request.ViolationDate.ToString("yyyyMMdd");
        var prefix = $"PP-{dateStr}-";
        // Số lớn nhất đã cấp trong ngày (cả phiếu đã xóa) + 1 — đếm + 1 trùng mã phiếu còn hiệu lực khi đã xóa
        // một phiếu chờ duyệt ở giữa ngày (chỉ mục duy nhất → lỗi lưu).
        var usedCodes = await dbContext.PenaltyTickets.IgnoreQueryFilters().AsNoTracking()
            .Where(pt => pt.TicketCode.StartsWith(prefix) && pt.StoreId == storeId)
            .Select(pt => pt.TicketCode)
            .ToListAsync();
        var count = DocCodeSeq.Max(usedCodes, prefix);

        var ticket = new Domain.Entities.PenaltyTicket
        {
            Id = Guid.NewGuid(),
            TicketCode = $"{prefix}{(count + 1):D4}",
            EmployeeId = request.EmployeeId,
            Type = ticketType,
            Status = PenaltyTicketStatus.Pending,
            Amount = request.Amount,
            ViolationDate = request.ViolationDate.Date,
            MinutesLateOrEarly = request.MinutesLateOrEarly,
            PenaltyTier = 1,
            Description = request.Description ?? $"Phạt thủ công - {employee.LastName} {employee.FirstName}".Trim(),
            StoreId = storeId,
            CreatedAt = DateTime.UtcNow,
            UpdatedAt = DateTime.UtcNow
        };

        dbContext.PenaltyTickets.Add(ticket);
        await dbContext.SaveChangesAsync();

        // Notify employee
        await NotifyTicketEmployeeAsync(employee.Id, employee.ApplicationUserId, NotificationType.Warning,
            $"Phạt {PenaltyMoney(ticket.Amount)} — {TicketTypeText(ticket.Type)} {ticket.ViolationDate:dd/MM}",
            (string.IsNullOrWhiteSpace(ticket.Description) ? "" : $"Lý do: {PenaltyShort(ticket.Description, 60)} · ")
                + ticket.TicketCode,
            ticket.Id);

        var dto = new PenaltyTicketDto
        {
            Id = ticket.Id,
            TicketCode = ticket.TicketCode,
            EmployeeId = ticket.EmployeeId,
            EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim(),
            EmployeeCode = employee.EmployeeCode,
            Type = ticket.Type.ToString(),
            Status = ticket.Status.ToString(),
            Amount = ticket.Amount,
            ViolationDate = ticket.ViolationDate,
            MinutesLateOrEarly = ticket.MinutesLateOrEarly,
            Description = ticket.Description,
            PenaltyTier = ticket.PenaltyTier,
            CreatedAt = ticket.CreatedAt
        };

        return Ok(AppResponse<PenaltyTicketDto>.Success(dto));
    }

    /// <summary>
    /// Sửa phiếu phạt (chỉ khi Pending)
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<PenaltyTicketDto>>> UpdatePenaltyTicket(Guid id, [FromBody] UpdatePenaltyTicketRequest request)
    {
        var storeId = RequiredStoreId;
        var ticket = await dbContext.PenaltyTickets
            .Include(pt => pt.Employee)
            .FirstOrDefaultAsync(pt => pt.Id == id && pt.StoreId == storeId && pt.Deleted == null);

        if (ticket == null)
            return NotFound(AppResponse<PenaltyTicketDto>.Fail("Phiếu phạt không tồn tại"));

        if (ticket.Status != PenaltyTicketStatus.Pending)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail("Chỉ có thể sửa phiếu phạt đang chờ duyệt"));

        if (request.Type != null && Enum.TryParse<PenaltyTicketType>(request.Type, out var newType))
            ticket.Type = newType;
        if (request.Amount is < 0)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail("Số tiền phạt không được âm"));
        if (request.Amount.HasValue)
            ticket.Amount = request.Amount.Value;
        if (request.Description != null)
            ticket.Description = request.Description;

        ticket.UpdatedAt = DateTime.UtcNow;
        UpdateTicketOnly(ticket);
        await dbContext.SaveChangesAsync();

        // Notify employee
        await NotifyTicketEmployeeAsync(ticket.EmployeeId, ticket.Employee?.ApplicationUserId, NotificationType.Info,
            $"Phiếu phạt {ticket.TicketCode} đã sửa",
            $"Còn {PenaltyMoney(ticket.Amount)} · {PenaltyWhat(ticket)}",
            ticket.Id);

        return Ok(AppResponse<PenaltyTicketDto>.Success(new PenaltyTicketDto
        {
            Id = ticket.Id,
            TicketCode = ticket.TicketCode,
            EmployeeId = ticket.EmployeeId,
            EmployeeName = ticket.Employee != null ? $"{ticket.Employee.LastName} {ticket.Employee.FirstName}".Trim() : "N/A",
            Type = ticket.Type.ToString(),
            Status = ticket.Status.ToString(),
            Amount = ticket.Amount,
            Description = ticket.Description,
            ViolationDate = ticket.ViolationDate,
            CreatedAt = ticket.CreatedAt
        }));
    }

    /// <summary>
    /// Xóa phiếu phạt (soft delete, chỉ khi Pending). Xóa mềm phiếu thu liên kết nếu có.
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<string>>> DeletePenaltyTicket(Guid id)
    {
        var storeId = RequiredStoreId;
        var ticket = await dbContext.PenaltyTickets
            .Include(pt => pt.Employee)
            .Include(pt => pt.CashTransaction)
            .FirstOrDefaultAsync(pt => pt.Id == id && pt.StoreId == storeId && pt.Deleted == null);

        if (ticket == null)
            return NotFound(AppResponse<string>.Fail("Phiếu phạt không tồn tại"));

        if (ticket.Status != PenaltyTicketStatus.Pending)
            return BadRequest(AppResponse<string>.Fail("Chỉ có thể xóa phiếu phạt đang chờ duyệt"));

        var ticketCode = ticket.TicketCode;
        var employeeUserId = ticket.Employee?.ApplicationUserId;

        var linkedCash = ticket.CashTransaction
            ?? await PenaltyTicketFinanceHelper.ResolveLinkedCashTransactionAsync(dbContext, ticket);
        if (PenaltyTicketFinanceHelper.SoftDeleteLinkedCashTransaction(linkedCash))
        {
            dbContext.Update(linkedCash!);
            ticket.CashTransactionId = null;
        }

        await CancelLinkedAttendancePenaltyTransactionsAsync(ticket);

        ticket.Deleted = DateTime.UtcNow;
        ticket.UpdatedAt = DateTime.UtcNow;
        UpdateTicketOnly(ticket);
        await dbContext.SaveChangesAsync();

        // Notify employee
        await NotifyTicketEmployeeAsync(ticket.EmployeeId, employeeUserId, NotificationType.Warning,
            $"Đã xóa phạt {PenaltyMoney(ticket.Amount)}",
            $"{PenaltyWhat(ticket)} · không trừ lương · {ticketCode}",
            id);

        return Ok(AppResponse<string>.Success("Đã xóa phiếu phạt"));
    }

    /// <summary>
    /// Hoàn duyệt phiếu phạt (Approved/AutoApproved → Pending, xóa phiếu thu liên quan)
    /// </summary>
    [HttpPost("{id}/unapprove")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<PenaltyTicketDto>>> UnapprovePenaltyTicket(Guid id)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Penalty, id) is { } denied)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail(denied));
        var storeId = RequiredStoreId;
        var ticket = await dbContext.PenaltyTickets
            .Include(pt => pt.Employee)
            .Include(pt => pt.CashTransaction)
            .FirstOrDefaultAsync(pt => pt.Id == id && pt.StoreId == storeId && pt.Deleted == null);

        if (ticket == null)
            return NotFound(AppResponse<PenaltyTicketDto>.Fail("Phiếu phạt không tồn tại"));

        if (ticket.Status != PenaltyTicketStatus.Approved && ticket.Status != PenaltyTicketStatus.AutoApproved)
            return BadRequest(AppResponse<PenaltyTicketDto>.Fail("Chỉ có thể hoàn duyệt phiếu phạt đã duyệt"));

        var linkedCash = ticket.CashTransaction
            ?? await PenaltyTicketFinanceHelper.ResolveLinkedCashTransactionAsync(dbContext, ticket);
        if (PenaltyTicketFinanceHelper.SoftDeleteLinkedCashTransaction(linkedCash))
            dbContext.Update(linkedCash!);

        ticket.Status = PenaltyTicketStatus.Pending;
        ticket.CashTransactionId = null;
        ticket.ProcessedById = null;
        ticket.ProcessedDate = null;
        ticket.UpdatedAt = DateTime.UtcNow;
        UpdateTicketOnly(ticket);
        await dbContext.SaveChangesAsync();

        // Notify employee
        await NotifyTicketEmployeeAsync(ticket.EmployeeId, ticket.Employee?.ApplicationUserId, NotificationType.Info,
            $"Phạt {PenaltyMoney(ticket.Amount)} quay lại chờ duyệt",
            $"{PenaltyWhat(ticket)} · {ticket.TicketCode}",
            ticket.Id);

        return Ok(AppResponse<PenaltyTicketDto>.Success(new PenaltyTicketDto
        {
            Id = ticket.Id,
            TicketCode = ticket.TicketCode,
            Status = ticket.Status.ToString(),
            EmployeeName = ticket.Employee != null ? $"{ticket.Employee.LastName} {ticket.Employee.FirstName}".Trim() : "N/A"
        }));
    }

    /// <summary>
    /// Quét lại chấm công và tạo phiếu phạt đi trễ/về sớm/tái phạm còn thiếu trong khoảng ngày.
    /// </summary>
    [HttpPost("backfill-from-attendance")]
    [RequireModulePermission("PenaltyTickets", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> BackfillFromAttendance(
        [FromQuery] DateTime from,
        [FromQuery] DateTime to,
        CancellationToken cancellationToken = default)
    {
        var storeId = RequiredStoreId;
        if (to.Date < from.Date)
            return BadRequest(AppResponse<object>.Fail("Ngày kết thúc phải sau ngày bắt đầu"));

        var maxDays = 62;
        if ((to.Date - from.Date).TotalDays > maxDays)
            return BadRequest(AppResponse<object>.Fail($"Khoảng ngày tối đa {maxDays} ngày"));

        var processed = await attendanceService.BackfillPenaltyTicketsAsync(
            storeId, from.Date, to.Date, cancellationToken);

        return Ok(AppResponse<object>.Success(new
        {
            processedPunches = processed,
            from = from.Date.ToString("yyyy-MM-dd"),
            to = to.Date.ToString("yyyy-MM-dd"),
            message = $"Đã quét {processed} lần chấm công và tạo phiếu phạt còn thiếu (nếu có).",
        }));
    }

    #region Private Methods

    /// <summary>
    /// Update(ticket) đánh dấu cả đồ thị đã Include — Employee bị ghi đè toàn bộ cột bằng bản tải lúc đầu
    /// (mất thay đổi hồ sơ nhân viên làm song song). Chỉ ghi phiếu (+ phiếu chi đã Update riêng).
    /// </summary>
    private void UpdateTicketOnly(Domain.Entities.PenaltyTicket ticket)
    {
        dbContext.Update(ticket);
        if (ticket.Employee != null)
            dbContext.Entry(ticket.Employee).State = EntityState.Unchanged;
    }

    /// <summary>
    /// Hủy PaymentTransaction phạt tự động từ chấm công (tạo song song với PenaltyTicket).
    /// </summary>
    private async Task CancelLinkedAttendancePenaltyTransactionsAsync(Domain.Entities.PenaltyTicket ticket)
    {
        var prefix = ticket.Type switch
        {
            PenaltyTicketType.Late => "Đi trễ",
            PenaltyTicketType.EarlyLeave => "Về sớm",
            _ => null
        };
        if (prefix == null) return;

        // AsTracking: DbContext mặc định NoTracking — trước đây đổi Status ở dưới không được lưu (huỷ phiếu phạt
        // nhưng khoản trừ lương tự động vẫn «Pending» và vẫn bị trừ).
        var pending = await dbContext.PaymentTransactions.AsTracking()
            .Where(pt => pt.EmployeeId == ticket.EmployeeId
                && pt.TransactionDate.Date == ticket.ViolationDate.Date
                && pt.Type == "Penalty"
                && pt.Status == "Pending"
                && pt.Note != null
                && pt.Note.Contains("Tự động tạo từ chấm công")
                && pt.Description != null
                && pt.Description.StartsWith(prefix))
            .ToListAsync();

        foreach (var pt in pending)
        {
            pt.Status = "Cancelled";
            pt.UpdatedAt = DateTime.UtcNow;
        }
    }

    #endregion

    // ─── Nội dung thông báo phiếu phạt: số tiền + loại + ngày trước, mã phiếu sau ───

    private static string PenaltyMoney(decimal amount) =>
        amount.ToString("N0", System.Globalization.CultureInfo.GetCultureInfo("vi-VN")) + "đ";

    private static string PenaltyShort(string? text, int max)
    {
        var t = (text ?? "").Trim();
        return t.Length > max ? t[..max].TrimEnd() + "…" : t;
    }

    /// <summary>«Đi trễ 10/11».</summary>
    private static string PenaltyWhat(ZKTecoADMS.Domain.Entities.PenaltyTicket ticket) => $"{TicketTypeText(ticket.Type)} {ticket.ViolationDate:dd/MM}";

    private static string TicketTypeText(PenaltyTicketType t) => t switch
    {
        PenaltyTicketType.Late => "Đi trễ",
        PenaltyTicketType.EarlyLeave => "Về sớm",
        PenaltyTicketType.ForgotCheck => "Quên chấm công",
        PenaltyTicketType.UnauthorizedLeave => "Nghỉ không phép",
        PenaltyTicketType.Violation => "Vi phạm nội quy",
        PenaltyTicketType.Repeat => "Tái phạm",
        _ => "Vi phạm",
    };

    /// <summary>
    /// Báo nhân viên của phiếu phạt: có tài khoản → thông báo trong app (kèm Zalo nếu đã liên kết), trừ khi chính họ thao tác;
    /// chưa có tài khoản → chỉ gửi Zalo (nếu đã liên kết bằng bảng mã). Lỗi gửi không chặn thao tác chính.
    /// </summary>
    private async Task NotifyTicketEmployeeAsync(Guid employeeId, Guid? employeeUserId, NotificationType type,
        string title, string message, Guid ticketId)
    {
        try
        {
            if (employeeUserId != null)
            {
                if (employeeUserId != CurrentUserId)
                    await notificationService.CreateAndSendAsync(employeeUserId, type, title, message,
                        relatedEntityType: "PenaltyTicket", relatedEntityId: ticketId,
                        fromUserId: CurrentUserId, categoryCode: "penalty", storeId: RequiredStoreId);
            }
            else
            {
                await notificationService.NotifyEmployeesWithoutAccountAsync(RequiredStoreId, [employeeId], title, message, "penalty");
            }
        }
        catch { /* Notification failure should not affect main operation */ }
    }
}

