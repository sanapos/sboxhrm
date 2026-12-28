using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Hàng đợi in TOÀN CỬA HÀNG — mọi máy (thu ngân, điện thoại phục vụ, máy bếp) cùng thấy lệnh đang chờ / kẹt / lỗi
/// và xử lý được (in lại, chuyển máy in khác, hủy). Trước đây «phiếu treo» chỉ lưu trên đúng máy đã gửi lệnh.
/// </summary>
public partial class PosPrintJobsController
{
    /// <summary>Chờ quá chừng này mà chưa máy nào nhận → coi là treo.</summary>
    const int HungQueuedSeconds = 60;
    /// <summary>Đã nhận / đang in quá chừng này mà chưa xong → coi là treo.</summary>
    const int HungClaimedSeconds = 90;

    public record RetryJobDto(Guid? PrinterId = null);

    /// <param name="Action">retry (in lại / chuyển máy khi có PrinterId) · cancel.</param>
    public record BulkJobsDto(List<Guid> Ids, string Action, Guid? PrinterId = null);

    /// <summary>
    /// Lệnh in theo chi nhánh người dùng được xem. Lệnh không gắn chi nhánh (máy dùng chung / lệnh trước khi có
    /// cột) ai cũng thấy. Trước đây nhân viên chi nhánh này thấy và thao tác được hàng đợi chi nhánh kia.
    /// </summary>
    IQueryable<PosPrintJob> ScopeJobs(IQueryable<PosPrintJob> q)
    {
        if (HttpContext.BranchContext() is not { StoreUsesBranches: true, AllowedBranchIds: { } allowed }) return q;
        var list = allowed.ToList();
        return q.Where(j => j.BranchId == null || list.Contains(j.BranchId.Value));
    }

    bool? canEditPrintersCache;
    async Task<bool> CanEditPrintersAsync() =>
        canEditPrintersCache ??= IsManager || await permissions.HasPermissionAsync(
            CurrentUserId, CurrentUserRole, CurrentStoreId, "PosPrinters", ModulePermissionAction.Edit);

    /// <summary>
    /// Ai được xử lý lệnh in: in lại trên đúng máy cũ — mọi người thấy lệnh (không mất phiếu, hàng đợi dùng chung để
    /// máy khác cứu phiếu treo). Hủy / chuyển sang máy khác lệnh của NGƯỜI KHÁC — cần quyền Sửa «Máy in»; lệnh của
    /// chính mình và lệnh máy chủ tự gửi (đơn QR / online, không có người gửi) vẫn làm được.
    /// Trả null = được phép; «» = không thấy lệnh; còn lại là lý do từ chối.
    /// </summary>
    async Task<string?> DenyJobActionAsync(Guid jobId, bool cancel, Guid? targetPrinterId)
    {
        var job = await ScopeJobs(db.PosPrintJobs.AsNoTracking())
            .Where(j => j.Id == jobId && j.StoreId == RequiredStoreId && j.Deleted == null)
            .Select(j => new { j.PrinterId, j.RequestedByUserId })
            .FirstOrDefaultAsync();
        if (job == null) return "";
        var moving = targetPrinterId is Guid t && t != job.PrinterId;
        if (moving && HttpContext.BranchContext() is { } ctx)
        {
            var targetBranch = await db.PosStorePrinters.AsNoTracking()
                .Where(p => p.Id == targetPrinterId && p.StoreId == RequiredStoreId)
                .Select(p => new { p.BranchId })
                .FirstOrDefaultAsync();
            if (targetBranch?.BranchId is Guid b && !ctx.CanAccess(b))
                return "Máy in này thuộc chi nhánh khác — chọn máy in của chi nhánh bạn.";
        }
        if (!cancel && !moving) return null;
        var me = CurrentUserId.ToString();
        if (string.IsNullOrEmpty(job.RequestedByUserId)
            || string.Equals(job.RequestedByUserId, me, StringComparison.OrdinalIgnoreCase))
            return null;
        if (await CanEditPrintersAsync()) return null;
        return cancel
            ? "Chỉ người gửi lệnh hoặc người có quyền Sửa «Máy in» mới hủy được lệnh in của người khác."
            : "Chỉ người gửi lệnh hoặc người có quyền Sửa «Máy in» mới chuyển được lệnh in của người khác sang máy khác.";
    }

    ActionResult DenyResult(string reason) => reason.Length == 0
        ? NotFound(AppResponse<object>.Fail("Không tìm thấy lệnh in"))
        : StatusCode(403, AppResponse<object>.Fail(reason));

    [HttpGet("queue")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Queue(
        [FromQuery] int hours = 24,
        [FromQuery] bool includeCompleted = false,
        [FromQuery] int limit = 200,
        [FromQuery] bool summaryOnly = false)
    {
        var storeId = RequiredStoreId;
        hours = Math.Clamp(hours, 1, 72);
        limit = Math.Clamp(limit, 1, 500);
        var now = DateTime.UtcNow;
        var since = now.AddHours(-hours);

        var q = ScopeJobs(db.PosPrintJobs.AsNoTracking())
            .Where(j => j.StoreId == storeId && j.Deleted == null && j.CreatedAt >= since);
        if (!includeCompleted)
            q = q.Where(j => j.Status != PosPrintJobStatus.Completed
                && !(j.Status == PosPrintJobStatus.Cancelled && j.ErrorCode == "USER_CANCELLED"));
        // Màn bán hỏi 30 giây/lần chỉ để lấy số «In treo»: chỉ lệnh còn có thể là vấn đề (IN thay vì != Completed —
        // cửa hàng bận có hàng nghìn lệnh đã in trong 24 giờ) và không trả danh sách.
        if (summaryOnly)
            q = q.Where(j => j.Status == PosPrintJobStatus.Queued || j.Status == PosPrintJobStatus.Claimed
                || j.Status == PosPrintJobStatus.Printing || j.Status == PosPrintJobStatus.Failed);

        var jobs = await q
            .OrderByDescending(j => j.CreatedAt)
            .Take(limit)
            .Select(j => new
            {
                j.Id, j.PrinterId, j.AgentId, j.DocumentType, j.ReferenceNo, j.ReferenceId, j.Status,
                j.ErrorCode, j.ErrorMessage, j.RequestedByName, j.CreatedAt, j.ClaimedAt, j.StartedAt,
                j.CompletedAt, j.AttemptCount, j.Copies,
            })
            .ToListAsync();

        var printers = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.StoreId == storeId)
            .Select(p => new
            {
                p.Id, p.Name, ConnectionType = p.ConnectionType.ToString(), p.HealthStatus, p.LastErrorMessage,
                p.IsActive, Deleted = p.Deleted != null, p.RequiresAgent, p.IsDeviceLocal, p.PrinterBrand, p.BranchId,
            })
            .ToDictionaryAsync(p => p.Id);
        var branchCtx = HttpContext.BranchContext();

        // Agent đang online (heartbeat trong 3 phút) và các máy in nó đang phục vụ.
        var agents = await db.PosPrintAgents.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null && a.IsOnline)
            .Select(a => new { a.Id, a.DeviceName, a.EmployeeName, a.LastHeartbeatAt, a.AssignedPrinterIdsJson })
            .ToListAsync();
        var liveAgents = agents
            .Where(a => a.LastHeartbeatAt is { } hb
                && Math.Min(Math.Abs((now - DateTime.SpecifyKind(hb, DateTimeKind.Utc)).TotalSeconds),
                            Math.Abs((now - hb).TotalSeconds)) <= 180)
            .Select(a => new
            {
                a.Id, a.DeviceName, a.EmployeeName,
                PrinterIds = ParseIds(a.AssignedPrinterIdsJson),
            })
            .ToList();
        var agentsByPrinter = liveAgents
            .SelectMany(a => a.PrinterIds.Select(pid => (pid, name: a.DeviceName ?? a.EmployeeName ?? "Agent")))
            .GroupBy(x => x.pid)
            .ToDictionary(g => g.Key, g => g.Select(x => x.name).Distinct().ToList());
        var agentNames = liveAgents.ToDictionary(a => a.Id, a => a.DeviceName ?? a.EmployeeName ?? "Agent");

        string Problem(PosPrintJobStatus st, double age, Guid printerId)
        {
            // Đã hủy (người dùng / hệ thống: máy in bị xóa, quá hạn…) → không cần xử lý, chỉ hiện ở «Tất cả».
            if (st == PosPrintJobStatus.Cancelled) return "cancelled";
            var p = printers.GetValueOrDefault(printerId);
            if (p == null || p.Deleted || !p.IsActive) return "printer_removed";
            if (st == PosPrintJobStatus.Failed) return "failed";
            if (st == PosPrintJobStatus.Queued && p.RequiresAgent && !agentsByPrinter.ContainsKey(printerId)) return "no_agent";
            if (st == PosPrintJobStatus.Queued && age > HungQueuedSeconds) return "hung";
            if ((st == PosPrintJobStatus.Claimed || st == PosPrintJobStatus.Printing) && age > HungClaimedSeconds) return "hung";
            return "";
        }

        var items = jobs.Select(j =>
        {
            var p = printers.GetValueOrDefault(j.PrinterId);
            var refAt = j.Status is PosPrintJobStatus.Claimed or PosPrintJobStatus.Printing
                ? (j.StartedAt ?? j.ClaimedAt ?? j.CreatedAt) : j.CreatedAt;
            var age = (now - DateTime.SpecifyKind(refAt, DateTimeKind.Utc)).TotalSeconds;
            var problem = j.Status == PosPrintJobStatus.Completed ? "" : Problem(j.Status, age, j.PrinterId);
            return new
            {
                id = j.Id,
                printerId = j.PrinterId,
                printerName = p?.Name ?? "(máy in đã xóa)",
                documentType = j.DocumentType.ToString(),
                referenceNo = j.ReferenceNo,
                referenceId = j.ReferenceId,
                status = j.Status.ToString(),
                problem,
                errorCode = j.ErrorCode,
                errorMessage = j.ErrorMessage,
                requestedByName = j.RequestedByName,
                agentName = j.AgentId is Guid aid ? agentNames.GetValueOrDefault(aid) : null,
                createdAt = j.CreatedAt,
                completedAt = j.CompletedAt,
                ageSeconds = (int)Math.Max(0, (now - DateTime.SpecifyKind(j.CreatedAt, DateTimeKind.Utc)).TotalSeconds),
                attemptCount = j.AttemptCount,
                copies = j.Copies,
            };
        }).ToList();

        if (summaryOnly)
            return Ok(AppResponse<object>.Success(new
            {
                generatedAt = now,
                problemCount = items.Count(i => i.problem != "" && i.problem != "cancelled"),
                waitingCount = items.Count(i => i.status is "Queued" or "Claimed" or "Printing"),
            }));

        // Thẻ máy in / danh sách «chuyển sang máy» chỉ gồm máy dùng chung + máy chi nhánh người dùng được xem.
        var printerSummary = printers.Values
            .Where(p => !p.Deleted && p.IsActive && !p.IsDeviceLocal
                && (p.BranchId == null || branchCtx == null || branchCtx.CanAccess(p.BranchId)))
            .Select(p => new
            {
                id = p.Id,
                name = p.Name,
                connectionType = p.ConnectionType,
                health = p.HealthStatus.ToString(),
                lastError = p.LastErrorMessage,
                requiresAgent = p.RequiresAgent,
                isLabel = string.Equals(p.PrinterBrand, "label", StringComparison.OrdinalIgnoreCase),
                agents = agentsByPrinter.GetValueOrDefault(p.Id) ?? [],
                waiting = items.Count(i => i.printerId == p.Id && (i.status == "Queued" || i.status == "Claimed" || i.status == "Printing")),
                // Lệnh đã hủy (quá hạn / máy xóa) không cần xử lý — trước đây vẫn đếm làm thẻ máy báo sai.
                problems = items.Count(i => i.printerId == p.Id && i.problem != "" && i.problem != "cancelled"),
            })
            .OrderByDescending(x => x.problems).ThenBy(x => x.name)
            .ToList();

        return Ok(AppResponse<object>.Success(new
        {
            generatedAt = now,
            hungQueuedSeconds = HungQueuedSeconds,
            problemCount = items.Count(i => i.problem != "" && i.problem != "cancelled"),
            waitingCount = items.Count(i => i.status is "Queued" or "Claimed" or "Printing"),
            printers = printerSummary,
            items,
        }));
    }

    [HttpPost("{id:guid}/retry")]
    [RequireAnyModulePermission(ModulePermissionAction.Create, "PosSell", "PosProducts")]
    public async Task<ActionResult<AppResponse<object>>> Retry(Guid id, [FromBody] RetryJobDto? dto)
    {
        if (await DenyJobActionAsync(id, cancel: false, dto?.PrinterId) is { } deny) return DenyResult(deny);
        try
        {
            var job = await dispatch.RetryJobAsync(RequiredStoreId, id, dto?.PrinterId, CurrentUserEmail);
            if (job == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy lệnh in"));
            return Ok(AppResponse<object>.Success(new { jobId = job.Id, printerId = job.PrinterId, status = job.Status.ToString() }));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
    }

    /// <summary>
    /// Xử lý nhiều lệnh một lần (nút «In lại tất cả» / «Chuyển tất cả» / «Hủy tất cả» trên hàng đợi in).
    /// Từng lệnh độc lập: lệnh lỗi không chặn lệnh khác, trả về số thành công + lý do lỗi.
    /// </summary>
    [HttpPost("bulk")]
    [RequireAnyModulePermission(ModulePermissionAction.Create, "PosSell", "PosProducts")]
    public async Task<ActionResult<AppResponse<object>>> Bulk([FromBody] BulkJobsDto dto)
    {
        var storeId = RequiredStoreId;
        var ids = (dto.Ids ?? []).Distinct().Take(200).ToList();
        if (ids.Count == 0) return BadRequest(AppResponse<object>.Fail("Chưa chọn lệnh in"));
        var action = (dto.Action ?? "").Trim().ToLowerInvariant();
        if (action is not ("retry" or "cancel"))
            return BadRequest(AppResponse<object>.Fail("Thao tác không hợp lệ"));

        var ok = 0;
        var errors = new List<object>();
        foreach (var id in ids)
        {
            if (await DenyJobActionAsync(id, action == "cancel", action == "cancel" ? null : dto.PrinterId) is { } deny)
            {
                errors.Add(new { id, message = deny.Length == 0 ? "Không tìm thấy lệnh in" : deny });
                continue;
            }
            try
            {
                var job = action == "cancel"
                    ? await dispatch.CancelJobAsync(storeId, id, CurrentUserEmail)
                    : await dispatch.RetryJobAsync(storeId, id, dto.PrinterId, CurrentUserEmail);
                if (job == null) errors.Add(new { id, message = "Không tìm thấy lệnh in" });
                else ok++;
            }
            catch (InvalidOperationException ex)
            {
                errors.Add(new { id, message = ex.Message });
            }
        }
        return Ok(AppResponse<object>.Success(new { ok, failed = errors.Count, errors }));
    }

    [HttpPost("{id:guid}/cancel")]
    [RequireAnyModulePermission(ModulePermissionAction.Create, "PosSell", "PosProducts")]
    public async Task<ActionResult<AppResponse<object>>> Cancel(Guid id)
    {
        if (await DenyJobActionAsync(id, cancel: true, null) is { } deny) return DenyResult(deny);
        try
        {
            var job = await dispatch.CancelJobAsync(RequiredStoreId, id, CurrentUserEmail);
            if (job == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy lệnh in"));
            return Ok(AppResponse<object>.Success(new { jobId = job.Id, status = job.Status.ToString() }));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
    }

    static List<Guid> ParseIds(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try { return JsonSerializer.Deserialize<List<Guid>>(json) ?? []; }
        catch { return []; }
    }
}
