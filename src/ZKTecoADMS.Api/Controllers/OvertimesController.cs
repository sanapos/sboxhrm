using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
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
public class OvertimesController(
    ZKTecoDbContext dbContext,
    ILogger<OvertimesController> logger,
    ISystemNotificationService notificationService
) : AuthenticatedControllerBase
{
    #region Employee Endpoints

    /// <summary>
    /// Lấy danh sách đơn tăng ca của nhân viên hiện tại
    /// </summary>
    [HttpGet("my-overtimes")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Overtime", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<OvertimeDto>>>> GetMyOvertimes(
        [FromQuery] int? month = null,
        [FromQuery] int? year = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var query = dbContext.Overtimes
                .Include(o => o.EmployeeUser)
                .Include(o => o.Manager)
                .Where(o => o.StoreId == storeId && o.EmployeeUserId == userId);

            if (month.HasValue && year.HasValue)
            {
                query = query.Where(o => o.Date.Month == month.Value && o.Date.Year == year.Value);
            }
            else
            {
                // Default: last 3 months
                var startDate = DateTime.Today.AddMonths(-3);
                query = query.Where(o => o.Date >= startDate);
            }

            var overtimes = await query
                .OrderByDescending(o => o.Date)
                .Select(o => MapToDto(o))
                .ToListAsync();
            await FillLimitWarningsAsync(overtimes, storeId);

            return Ok(AppResponse<List<OvertimeDto>>.Success(overtimes));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error getting my overtimes");
            return StatusCode(500, AppResponse<List<OvertimeDto>>.Fail("Không tải được danh sách tăng ca"));
        }
    }

    /// <summary>
    /// Tạo đơn đăng ký tăng ca
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Overtime", ModulePermissionAction.Create)]
    public Task<ActionResult<AppResponse<OvertimeDto>>> CreateOvertime([FromBody] CreateOvertimeRequest request) =>
        SerializedAsync("overtime", () => CreateOvertimeCoreAsync(request), r => r.Result is OkObjectResult);

    private async Task<ActionResult<AppResponse<OvertimeDto>>> CreateOvertimeCoreAsync(CreateOvertimeRequest request)
    {
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;
            // Nhân viên chỉ đăng ký tăng ca cho chính mình (không tự đứng «quản lý» đơn của đồng nghiệp).
            if (!IsManager && !IsAccountant && request.EmployeeUserId.HasValue && request.EmployeeUserId != userId)
                request.EmployeeUserId = null;
            // QL / Trưởng phòng chỉ tạo đơn cho mình + cấp dưới (Admin / Kế toán: cả cửa hàng).
            if (request.EmployeeUserId is Guid targetUser && targetUser != userId
                && await ApprovalVisibleUserIdsAsync() is { } visUsers && !visUsers.Contains(targetUser))
                return StatusCode(StatusCodes.Status403Forbidden,
                    AppResponse<OvertimeDto>.Fail(ApprovalScopeGuard.OutOfScopeMessage));
            if (request.EmployeeUserId.HasValue && !await dbContext.Users.AsNoTracking()
                    .AnyAsync(u => u.Id == request.EmployeeUserId && u.StoreId == storeId))
                return BadRequest(AppResponse<OvertimeDto>.Fail("Nhân viên không thuộc cửa hàng"));
            var managerId = request.EmployeeUserId.HasValue ? userId : ManagerId ?? userId;
            var employeeUserId = request.EmployeeUserId ?? userId;

            // Calculate planned hours
            var plannedHours = PlannedHours(request.StartTime, request.EndTime);
            if (HoursError(request.StartTime, request.EndTime) is { } badHours)
                return BadRequest(AppResponse<OvertimeDto>.Fail(badHours));

            if (await OverlapMessageAsync(storeId, employeeUserId, request.Date, request.StartTime, request.EndTime, null) is { } overlap)
                return BadRequest(AppResponse<OvertimeDto>.Fail(overlap));

            var type = request.Type ?? await TypeForDayAsync(storeId, employeeUserId, request.Date);
            var multiplier = await ResolveMultiplierAsync(storeId, type);

            var overtime = new Overtime
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                EmployeeUserId = employeeUserId,
                ManagerId = managerId,
                Type = type,
                Date = request.Date,
                StartTime = request.StartTime,
                EndTime = request.EndTime,
                PlannedHours = plannedHours,
                Multiplier = multiplier,
                Reason = request.Reason,
                WorkContent = request.WorkContent,
                Status = OvertimeStatus.Pending,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = userId.ToString()
            };

            dbContext.Overtimes.Add(overtime);
            await dbContext.SaveChangesAsync();

            // Reload with includes
            var result = await dbContext.Overtimes
                .Include(o => o.EmployeeUser)
                .Include(o => o.Manager)
                .FirstOrDefaultAsync(o => o.Id == overtime.Id);

            try
            {
                // If managerId is the employee themselves (ManagerId was null/fallback), notify all store managers
                if (managerId == employeeUserId)
                {
                    var storeManagers = await dbContext.Users
                        .Where(u => u.StoreId == storeId && u.Id != employeeUserId)
                        .Join(dbContext.UserRoles, u => u.Id, ur => ur.UserId, (u, ur) => new { u, ur })
                        .Join(dbContext.Roles, x => x.ur.RoleId, r => r.Id, (x, r) => new { x.u, Role = r.Name })
                        .Where(x => x.Role == nameof(Roles.Manager) || x.Role == nameof(Roles.Admin))
                        .Select(x => x.u.Id)
                        .Distinct()
                        .ToListAsync();
                    if (storeManagers.Count > 0)
                    {
                        var employeeName = result?.EmployeeUser != null
                            ? $"{result.EmployeeUser.LastName} {result.EmployeeUser.FirstName}".Trim()
                            : "Nhân viên";
                        if (string.IsNullOrWhiteSpace(employeeName))
                            employeeName = result?.EmployeeUser?.UserName ?? "Nhân viên";

                        await notificationService.CreateAndSendToUsersAsync(
                            storeManagers, NotificationType.ApprovalRequired,
                            "Cần duyệt tăng ca",
                            $"{employeeName} · {OtWhen(overtime)}",
                            relatedEntityId: overtime.Id, relatedEntityType: "Overtime",
                            fromUserId: employeeUserId, categoryCode: "overtime", storeId: RequiredStoreId);
                    }
                }
                else
                {
                    var employeeName = result?.EmployeeUser != null
                        ? $"{result.EmployeeUser.LastName} {result.EmployeeUser.FirstName}".Trim()
                        : "Nhân viên";
                    if (string.IsNullOrWhiteSpace(employeeName))
                        employeeName = result?.EmployeeUser?.UserName ?? "Nhân viên";

                    await notificationService.CreateAndSendAsync(
                        managerId, NotificationType.ApprovalRequired,
                        "Cần duyệt tăng ca",
                        $"{employeeName} · {OtWhen(overtime)}",
                        relatedEntityId: overtime.Id, relatedEntityType: "Overtime",
                        fromUserId: employeeUserId, categoryCode: "overtime", storeId: RequiredStoreId);
                }
            }
            catch { /* Notification failure should not affect main operation */ }

            var createdDto = MapToDto(result!);
            await FillLimitWarningsAsync([createdDto], storeId);
            return Ok(AppResponse<OvertimeDto>.Success(createdDto));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error creating overtime");
            return StatusCode(500, AppResponse<OvertimeDto>.Fail("Không gửi được đơn tăng ca, vui lòng thử lại"));
        }
    }

    /// <summary>
    /// Cập nhật đơn tăng ca (chỉ khi còn Pending)
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Overtime", ModulePermissionAction.Edit)]
    public Task<ActionResult<AppResponse<OvertimeDto>>> UpdateOvertime(
        Guid id,
        [FromBody] UpdateOvertimeRequest request) =>
        SerializedAsync("overtime", () => UpdateOvertimeCoreAsync(id, request), r => r.Result is OkObjectResult);

    private async Task<ActionResult<AppResponse<OvertimeDto>>> UpdateOvertimeCoreAsync(
        Guid id,
        UpdateOvertimeRequest request)
    {
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var overtime = await dbContext.Overtimes
                .AsTracking()
                .Include(o => o.EmployeeUser)
                .Include(o => o.Manager)
                .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId);

            if (overtime == null)
            {
                return NotFound(AppResponse<OvertimeDto>.Fail("Không tìm thấy đơn tăng ca"));
            }

            // Only owner or manager can update
            if (overtime.EmployeeUserId != userId && !IsManager)
            {
                return Forbid();
            }

            // Sửa đơn của người khác: chỉ khi NV thuộc phạm vi quản lý hoặc đơn giao cho mình duyệt.
            if (overtime.EmployeeUserId != userId && overtime.ManagerId != userId
                && await ApprovalVisibleUserIdsAsync() is { } visUsers && !visUsers.Contains(overtime.EmployeeUserId))
                return StatusCode(StatusCodes.Status403Forbidden,
                    AppResponse<OvertimeDto>.Fail(ApprovalScopeGuard.OutOfScopeMessage));

            // Can only update pending requests
            if (overtime.Status != OvertimeStatus.Pending && !IsManager)
            {
                return BadRequest(AppResponse<OvertimeDto>.Fail("Đơn đã xử lý nên không sửa được"));
            }
            // Quản lý không tự sửa đơn tăng ca ĐÃ xử lý của chính mình (kéo 2 giờ đã duyệt thành 6 giờ mà vẫn «đã duyệt»).
            if (overtime.Status != OvertimeStatus.Pending && overtime.EmployeeUserId == userId
                && !ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole))
                return BadRequest(AppResponse<OvertimeDto>.Fail("Đơn của chính bạn đã xử lý — nhờ quản lý khác sửa"));

            // Update fields
            if (request.Date.HasValue) overtime.Date = request.Date.Value;
            if (request.StartTime.HasValue) overtime.StartTime = request.StartTime.Value;
            if (request.EndTime.HasValue) overtime.EndTime = request.EndTime.Value;
            if (request.Type.HasValue || request.Date.HasValue)
            {
                overtime.Type = request.Type ?? await TypeForDayAsync(storeId, overtime.EmployeeUserId, overtime.Date);
                overtime.Multiplier = await ResolveMultiplierAsync(storeId, overtime.Type);
            }
            if (!string.IsNullOrEmpty(request.Reason)) overtime.Reason = request.Reason;
            if (request.WorkContent != null) overtime.WorkContent = request.WorkContent;
            if (!string.IsNullOrEmpty(request.Note)) overtime.Note = request.Note;

            // Recalculate planned hours
            overtime.PlannedHours = PlannedHours(overtime.StartTime, overtime.EndTime);
            if (HoursError(overtime.StartTime, overtime.EndTime) is { } badHours)
                return BadRequest(AppResponse<OvertimeDto>.Fail(badHours));
            if (await OverlapMessageAsync(storeId, overtime.EmployeeUserId, overtime.Date, overtime.StartTime, overtime.EndTime, overtime.Id) is { } overlap)
                return BadRequest(AppResponse<OvertimeDto>.Fail(overlap));

            overtime.UpdatedAt = DateTime.UtcNow;
            overtime.UpdatedBy = userId.ToString();

            await dbContext.SaveChangesAsync();

            return Ok(AppResponse<OvertimeDto>.Success(MapToDto(overtime)));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error updating overtime");
            return StatusCode(500, AppResponse<OvertimeDto>.Fail("Không lưu được đơn tăng ca, vui lòng thử lại"));
        }
    }

    /// <summary>
    /// Hủy đơn tăng ca
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Overtime", ModulePermissionAction.Delete)]
    public Task<ActionResult<AppResponse<bool>>> CancelOvertime(Guid id) =>
        SerializedAsync("overtime", () => CancelOvertimeCoreAsync(id), r => r.Result is OkObjectResult);

    private async Task<ActionResult<AppResponse<bool>>> CancelOvertimeCoreAsync(Guid id)
    {
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var overtime = await dbContext.Overtimes
                .AsTracking()
                .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId);

            if (overtime == null)
            {
                return NotFound(AppResponse<bool>.Fail("Không tìm thấy đơn tăng ca"));
            }

            // Only owner can cancel, and only if pending
            if (overtime.EmployeeUserId != userId)
            {
                return Forbid();
            }

            if (overtime.Status != OvertimeStatus.Pending)
            {
                return BadRequest(AppResponse<bool>.Fail("Đơn đã xử lý nên không hủy được"));
            }

            overtime.Status = OvertimeStatus.Cancelled;
            overtime.UpdatedAt = DateTime.UtcNow;
            overtime.UpdatedBy = userId.ToString();

            await dbContext.SaveChangesAsync();

            return Ok(AppResponse<bool>.Success(true));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error cancelling overtime");
            return StatusCode(500, AppResponse<bool>.Fail("Không hủy được đơn tăng ca, vui lòng thử lại"));
        }
    }

    #endregion

    #region Manager Endpoints

    /// <summary>
    /// Lấy danh sách đơn tăng ca chờ duyệt
    /// </summary>
    [HttpGet("pending")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Overtime", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<OvertimeDto>>>> GetPendingOvertimes()
    {
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var query = dbContext.Overtimes
                .Include(o => o.EmployeeUser)
                .Include(o => o.Manager)
                .Where(o => o.StoreId == storeId && o.Status == OvertimeStatus.Pending);

            // If not manager/admin, only see own requests assigned to them
            if (!IsManager)
            {
                query = query.Where(o => o.ManagerId == userId);
            }
            // QL / Trưởng phòng: mình + cấp dưới + đơn giao cho mình (Admin / Kế toán: cả cửa hàng).
            else if (await ApprovalVisibleUserIdsAsync() is { } vis)
            {
                query = query.Where(o => vis.Contains(o.EmployeeUserId) || o.ManagerId == userId);
            }

            var overtimes = await query
                .OrderBy(o => o.Date)
                .Select(o => MapToDto(o))
                .ToListAsync();
            await FillLimitWarningsAsync(overtimes, storeId);

            return Ok(AppResponse<List<OvertimeDto>>.Success(overtimes));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error getting pending overtimes");
            return StatusCode(500, AppResponse<List<OvertimeDto>>.Fail("Không tải được đơn tăng ca chờ duyệt"));
        }
    }

    /// <summary>
    /// Lấy tất cả đơn tăng ca
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Overtime", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<OvertimeDto>>>> GetAllOvertimes(
        [FromQuery] PaginationRequest request,
        [FromQuery] int? month = null,
        [FromQuery] int? year = null,
        [FromQuery] OvertimeStatus? status = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var query = dbContext.Overtimes
                .Include(o => o.EmployeeUser)
                .Include(o => o.Manager)
                .Where(o => o.StoreId == storeId);

            // If not manager/admin, only see own requests or assigned requests
            if (!IsManager)
            {
                query = query.Where(o => o.EmployeeUserId == userId || o.ManagerId == userId);
            }
            // QL / Trưởng phòng: mình + cấp dưới + đơn giao cho mình (Admin / Kế toán: cả cửa hàng).
            else if (await ApprovalVisibleUserIdsAsync() is { } vis)
            {
                query = query.Where(o => vis.Contains(o.EmployeeUserId) || o.ManagerId == userId);
            }

            if (month.HasValue && year.HasValue)
            {
                query = query.Where(o => o.Date.Month == month.Value && o.Date.Year == year.Value);
            }

            if (status.HasValue)
            {
                query = query.Where(o => o.Status == status.Value);
            }

            var totalCount = await query.CountAsync();

            var overtimes = await query
                .OrderByDescending(o => o.Date)
                .Skip((request.PageNumber - 1) * request.PageSize)
                .Take(request.PageSize)
                .Select(o => MapToDto(o))
                .ToListAsync();
            await FillLimitWarningsAsync(overtimes, storeId);

            var result = new PagedResult<OvertimeDto>
            {
                Items = overtimes,
                TotalCount = totalCount,
                PageNumber = request.PageNumber,
                PageSize = request.PageSize
            };

            return Ok(AppResponse<PagedResult<OvertimeDto>>.Success(result));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error getting all overtimes");
            return StatusCode(500, AppResponse<PagedResult<OvertimeDto>>.Fail("Không tải được danh sách tăng ca"));
        }
    }

    /// <summary>
    /// Duyệt đơn tăng ca
    /// </summary>
    [HttpPost("{id}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Overtime", ModulePermissionAction.Approve)]
    public Task<ActionResult<AppResponse<bool>>> ApproveOvertime(Guid id) =>
        SerializedAsync("overtime", () => ApproveOvertimeCoreAsync(id), r => r.Result is OkObjectResult);

    private async Task<ActionResult<AppResponse<bool>>> ApproveOvertimeCoreAsync(Guid id)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Overtime, id) is { } denied)
            return BadRequest(AppResponse<bool>.Fail(denied));
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var overtime = await dbContext.Overtimes
                .AsTracking()
                .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId);

            if (overtime == null)
            {
                return NotFound(AppResponse<bool>.Fail("Không tìm thấy đơn tăng ca"));
            }

            if (overtime.Status != OvertimeStatus.Pending)
            {
                return BadRequest(AppResponse<bool>.Fail("Đơn này đã được xử lý trước đó"));
            }

            overtime.Status = OvertimeStatus.Approved;
            overtime.ApprovedAt = DateTime.UtcNow;
            overtime.UpdatedAt = DateTime.UtcNow;
            overtime.UpdatedBy = userId.ToString();

            await dbContext.SaveChangesAsync();

            try
            {
                await notificationService.CreateAndSendAsync(
                    overtime.EmployeeUserId, NotificationType.Success,
                    $"Tăng ca {overtime.Date:dd/MM} đã duyệt",
                    $"Khung giờ {OtRange(overtime)}",
                    relatedEntityId: overtime.Id, relatedEntityType: "Overtime",
                    fromUserId: userId, categoryCode: "overtime", storeId: RequiredStoreId);
            }
            catch { /* Notification failure should not affect main operation */ }

            return Ok(AppResponse<bool>.Success(true));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error approving overtime");
            return StatusCode(500, AppResponse<bool>.Fail("Không duyệt được đơn tăng ca, vui lòng thử lại"));
        }
    }

    /// <summary>
    /// Từ chối đơn tăng ca
    /// </summary>
    [HttpPost("{id}/reject")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Overtime", ModulePermissionAction.Approve)]
    public Task<ActionResult<AppResponse<bool>>> RejectOvertime(
        Guid id,
        [FromBody] RejectOvertimeRequest request) =>
        SerializedAsync("overtime", () => RejectOvertimeCoreAsync(id, request), r => r.Result is OkObjectResult);

    private async Task<ActionResult<AppResponse<bool>>> RejectOvertimeCoreAsync(
        Guid id,
        RejectOvertimeRequest request)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Overtime, id) is { } denied)
            return BadRequest(AppResponse<bool>.Fail(denied));
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var overtime = await dbContext.Overtimes
                .AsTracking()
                .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId);

            if (overtime == null)
            {
                return NotFound(AppResponse<bool>.Fail("Không tìm thấy đơn tăng ca"));
            }

            if (overtime.Status != OvertimeStatus.Pending)
            {
                return BadRequest(AppResponse<bool>.Fail("Đơn này đã được xử lý trước đó"));
            }

            overtime.Status = OvertimeStatus.Rejected;
            overtime.RejectionReason = request.RejectionReason;
            overtime.UpdatedAt = DateTime.UtcNow;
            overtime.UpdatedBy = userId.ToString();

            await dbContext.SaveChangesAsync();

            try
            {
                await notificationService.CreateAndSendAsync(
                    overtime.EmployeeUserId, NotificationType.Warning,
                    $"Tăng ca {overtime.Date:dd/MM} bị từ chối",
                    string.IsNullOrWhiteSpace(request.RejectionReason)
                        ? $"Khung giờ {OtRange(overtime)}"
                        : $"Lý do: {request.RejectionReason.Trim()}",
                    relatedEntityId: overtime.Id, relatedEntityType: "Overtime",
                    fromUserId: userId, categoryCode: "overtime", storeId: RequiredStoreId);
            }
            catch { /* Notification failure should not affect main operation */ }

            return Ok(AppResponse<bool>.Success(true));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error rejecting overtime");
            return StatusCode(500, AppResponse<bool>.Fail("Không từ chối được đơn tăng ca, vui lòng thử lại"));
        }
    }

    /// <summary>
    /// Cập nhật số giờ tăng ca thực tế
    /// </summary>
    [HttpPost("{id}/complete")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Overtime", ModulePermissionAction.Edit)]
    public Task<ActionResult<AppResponse<bool>>> CompleteOvertime(
        Guid id,
        [FromBody] CompleteOvertimeRequest request) =>
        SerializedAsync("overtime", () => CompleteOvertimeCoreAsync(id, request), r => r.Result is OkObjectResult);

    private async Task<ActionResult<AppResponse<bool>>> CompleteOvertimeCoreAsync(
        Guid id,
        CompleteOvertimeRequest request)
    {
        // Ghi giờ thực tế = thao tác duyệt: cùng luật phạm vi với duyệt / từ chối.
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Overtime, id) is { } denied)
            return BadRequest(AppResponse<bool>.Fail(denied));
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;

            var overtime = await dbContext.Overtimes
                .AsTracking()
                .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId);

            if (overtime == null)
            {
                return NotFound(AppResponse<bool>.Fail("Không tìm thấy đơn tăng ca"));
            }

            if (overtime.Status != OvertimeStatus.Approved)
            {
                return BadRequest(AppResponse<bool>.Fail("Chỉ ghi giờ thực tế cho đơn đã duyệt"));
            }

            if (request.ActualHours is < 0 or > 24)
                return BadRequest(AppResponse<bool>.Fail("Số giờ thực tế phải từ 0 đến 24"));

            overtime.Status = OvertimeStatus.Completed;
            overtime.ActualHours = request.ActualHours;
            overtime.Note = request.Note;
            overtime.UpdatedAt = DateTime.UtcNow;
            overtime.UpdatedBy = userId.ToString();

            await dbContext.SaveChangesAsync();

            try
            {
                await notificationService.CreateAndSendAsync(
                    overtime.EmployeeUserId, NotificationType.Info,
                    overtime.ActualHours.HasValue
                        ? $"Tăng ca {overtime.Date:dd/MM}: ghi nhận {OtHours(overtime.ActualHours.Value)} giờ"
                        : $"Tăng ca {overtime.Date:dd/MM} đã hoàn thành",
                    $"Khung giờ đăng ký {OtRange(overtime)}",
                    relatedEntityId: overtime.Id, relatedEntityType: "Overtime",
                    fromUserId: userId, categoryCode: "overtime", storeId: RequiredStoreId);
            }
            catch { /* Notification failure should not affect main operation */ }

            return Ok(AppResponse<bool>.Success(true));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error completing overtime");
            return StatusCode(500, AppResponse<bool>.Fail("Không ghi được giờ thực tế, vui lòng thử lại"));
        }
    }

    #endregion

    #region Statistics

    /// <summary>
    /// Thống kê tăng ca theo tháng
    /// </summary>
    [HttpGet("statistics")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Overtime", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<OvertimeStatisticsDto>>> GetOvertimeStatistics(
        [FromQuery] int? month = null,
        [FromQuery] int? year = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        try
        {
            var storeId = RequiredStoreId;
            var userId = CurrentUserId;
            // VN-local current month/year — server may run in UTC.
            var nowVn = DateTime.UtcNow.AddHours(7);
            var targetMonth = month ?? nowVn.Month;
            var targetYear = year ?? nowVn.Year;

            var query = dbContext.Overtimes
                .Where(o => o.StoreId == storeId
                    && o.Date.Month == targetMonth
                    && o.Date.Year == targetYear);

            // If not manager/admin, only own statistics
            if (!IsManager)
            {
                query = query.Where(o => o.EmployeeUserId == userId);
            }
            else
            {
                var branchScope = await BranchQueryHelper.ResolveEmployeeScopeAsync(
                    dbContext, storeId, branchId, includeChildBranches);
                if (branchScope != null)
                {
                    if (branchScope.ApplicationUserIds.Count == 0)
                    {
                        return Ok(AppResponse<OvertimeStatisticsDto>.Success(new OvertimeStatisticsDto
                        {
                            Month = targetMonth,
                            Year = targetYear
                        }));
                    }
                    query = query.Where(o => branchScope.ApplicationUserIds.Contains(o.EmployeeUserId));
                }
                // QL / Trưởng phòng: chỉ thống kê mình + cấp dưới + đơn giao cho mình.
                if (await ApprovalVisibleUserIdsAsync() is { } vis)
                    query = query.Where(o => vis.Contains(o.EmployeeUserId) || o.ManagerId == userId);
            }

            // Server-side aggregation: avoid loading all records into memory
            var statusCounts = await query
                .GroupBy(o => o.Status)
                .Select(g => new { Status = g.Key, Count = g.Count() })
                .ToListAsync();

            var totalPlannedHours = await query
                .Where(o => o.Status == OvertimeStatus.Approved || o.Status == OvertimeStatus.Completed)
                .SumAsync(o => o.PlannedHours);

            var totalActualHours = await query
                .Where(o => o.Status == OvertimeStatus.Completed && o.ActualHours.HasValue)
                .SumAsync(o => o.ActualHours!.Value);

            var stats = new OvertimeStatisticsDto
            {
                Month = targetMonth,
                Year = targetYear,
                TotalRequests = statusCounts.Sum(x => x.Count),
                PendingCount = statusCounts.FirstOrDefault(x => x.Status == OvertimeStatus.Pending)?.Count ?? 0,
                ApprovedCount = statusCounts.FirstOrDefault(x => x.Status == OvertimeStatus.Approved)?.Count ?? 0,
                RejectedCount = statusCounts.FirstOrDefault(x => x.Status == OvertimeStatus.Rejected)?.Count ?? 0,
                CompletedCount = statusCounts.FirstOrDefault(x => x.Status == OvertimeStatus.Completed)?.Count ?? 0,
                TotalPlannedHours = totalPlannedHours,
                TotalActualHours = totalActualHours
            };

            return Ok(AppResponse<OvertimeStatisticsDto>.Success(stats));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error getting overtime statistics");
            return StatusCode(500, AppResponse<OvertimeStatisticsDto>.Fail("Không tải được thống kê tăng ca"));
        }
    }

    #endregion

    #region Helpers

    // ─── Nội dung thông báo tăng ca (tên người duyệt / người xin do bộ định dạng push chèn từ fromUserId) ───

    private static string OtHours(decimal hours) =>
        hours.ToString("0.#", System.Globalization.CultureInfo.GetCultureInfo("vi-VN"));

    /// <summary>«18:00–21:00».</summary>
    private static string OtRange(Overtime o) =>
        $"{o.StartTime:hh\\:mm}–{o.EndTime:hh\\:mm}" + (o.EndTime < o.StartTime ? " hôm sau" : "");

    /// <summary>Tăng ca qua đêm (22:00–02:00) tính sang ngày hôm sau.</summary>
    internal static decimal PlannedHours(TimeSpan start, TimeSpan end) =>
        (decimal)(end - start + (end < start ? TimeSpan.FromDays(1) : TimeSpan.Zero)).TotalHours;

    /// <summary>Đơn dài quá mức này gần như chắc chắn là gõ nhầm giờ (vd 20:00–19:00).</summary>
    private const int MaxHoursPerRequest = 16;

    internal static string? HoursError(TimeSpan start, TimeSpan end)
    {
        var day = TimeSpan.FromDays(1);
        if (start < TimeSpan.Zero || end < TimeSpan.Zero || start >= day || end > day) return "Giờ tăng ca không hợp lệ";
        return PlannedHours(start, end) switch
        {
            0 => "Giờ kết thúc phải khác giờ bắt đầu",
            > MaxHoursPerRequest => $"Giờ kết thúc trước giờ bắt đầu nên đơn thành {OtHours(PlannedHours(start, end))} giờ qua đêm — kiểm tra lại giờ (tối đa {MaxHoursPerRequest} giờ một đơn)",
            _ => null
        };
    }

    /// <summary>«12/11 · 18:00–21:00 (3 giờ)».</summary>
    private static string OtWhen(Overtime o) =>
        $"{o.Date:dd/MM} · {OtRange(o)}" + (o.PlannedHours > 0 ? $" ({OtHours(o.PlannedHours)} giờ)" : "");

    /// <summary>
    /// Cảnh báo vượt giới hạn làm thêm (BLLĐ 2019 Điều 107; NĐ 145/2020 Điều 60, 62): ngày thường ≤ 50% giờ làm bình
    /// thường (4 giờ/ngày với ngày 8 giờ), ngày nghỉ / lễ tổng ≤ 12 giờ, ≤ 40 giờ/tháng, ≤ 200 giờ/năm (300 giờ với
    /// ngành được phép — AppSettings «overtime_year_limit_hours» = 300). Chỉ cảnh báo, không chặn: người duyệt quyết.
    /// Tính trên các đơn chưa bị từ chối / hủy của cùng nhân viên.
    /// </summary>
    private async Task FillLimitWarningsAsync(List<OvertimeDto> dtos, Guid storeId)
    {
        var open = dtos.Where(d => d.Status is OvertimeStatus.Pending or OvertimeStatus.Approved or OvertimeStatus.Completed).ToList();
        if (open.Count == 0) return;
        try
        {
            var users = open.Select(d => d.EmployeeUserId).Distinct().ToList();
            var years = open.Select(d => d.Date.Year).Distinct().ToList();
            var all = await dbContext.Overtimes.AsNoTracking()
                .Where(o => o.StoreId == storeId && users.Contains(o.EmployeeUserId) && years.Contains(o.Date.Year)
                            && o.Status != OvertimeStatus.Rejected && o.Status != OvertimeStatus.Cancelled)
                .Select(o => new { o.EmployeeUserId, o.Date, o.Type, Hours = o.ActualHours ?? o.PlannedHours })
                .ToListAsync();
            var yearSetting = await dbContext.Set<AppSettings>().AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Key == "overtime_year_limit_hours")
                .Select(x => x.Value).FirstOrDefaultAsync();
            var yearLimit = decimal.TryParse(yearSetting, System.Globalization.NumberStyles.Number,
                System.Globalization.CultureInfo.InvariantCulture, out var yl) && yl is >= 200 and <= 300 ? yl : 200m;

            foreach (var d in open)
            {
                var mine = all.Where(o => o.EmployeeUserId == d.EmployeeUserId).ToList();
                var day = mine.Where(o => o.Date.Date == d.Date.Date).Sum(o => o.Hours);
                var month = mine.Where(o => o.Date.Year == d.Date.Year && o.Date.Month == d.Date.Month).Sum(o => o.Hours);
                var year = mine.Sum(o => o.Date.Year == d.Date.Year ? o.Hours : 0);
                var restDay = mine.Any(o => o.Date.Date == d.Date.Date && o.Type != OvertimeType.Weekday)
                              || d.Type != OvertimeType.Weekday;
                var parts = new List<string>();
                var flags = new List<OvertimeLimitFlag>();
                if (!restDay && day > 4)
                {
                    parts.Add($"ngày {d.Date:dd/MM} làm thêm {day:0.#} giờ (tối đa 4 giờ — 50% giờ làm bình thường)");
                    flags.Add(new OvertimeLimitFlag("day", $"{d.Date:dd/MM}", day, 4));
                }
                if (restDay && day > 12)
                {
                    parts.Add($"ngày {d.Date:dd/MM} làm {day:0.#} giờ (ngày nghỉ / lễ tối đa 12 giờ)");
                    flags.Add(new OvertimeLimitFlag("restDay", $"{d.Date:dd/MM}", day, 12));
                }
                if (month > 40)
                {
                    parts.Add($"tháng {d.Date:MM/yyyy} đã {month:0.#} giờ (tối đa 40 giờ)");
                    flags.Add(new OvertimeLimitFlag("month", $"{d.Date:MM/yyyy}", month, 40));
                }
                if (year > yearLimit)
                {
                    parts.Add($"năm {d.Date:yyyy} đã {year:0.#} giờ (tối đa {yearLimit:0} giờ)");
                    flags.Add(new OvertimeLimitFlag("year", $"{d.Date:yyyy}", year, yearLimit));
                }
                if (parts.Count > 0)
                {
                    d.LimitWarning = "Vượt giới hạn làm thêm: " + string.Join("; ", parts) + ".";
                    d.LimitFlags = flags;
                }
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Không tính được cảnh báo giới hạn tăng ca");
        }
    }

    private static OvertimeDto MapToDto(Overtime o) => new()
    {
        Id = o.Id,
        EmployeeUserId = o.EmployeeUserId,
        EmployeeName = o.EmployeeUser != null ? $"{o.EmployeeUser.LastName} {o.EmployeeUser.FirstName}".Trim() : "N/A",
        ManagerId = o.ManagerId,
        ManagerName = o.Manager != null ? $"{o.Manager.LastName} {o.Manager.FirstName}".Trim() : "N/A",
        Type = o.Type,
        TypeName = GetTypeName(o.Type),
        Date = o.Date,
        StartTime = o.StartTime,
        EndTime = o.EndTime,
        PlannedHours = o.PlannedHours,
        ActualHours = o.ActualHours,
        Multiplier = o.Multiplier,
        Reason = o.Reason,
        WorkContent = o.WorkContent,
        Status = o.Status,
        StatusName = GetStatusName(o.Status),
        RejectionReason = o.RejectionReason,
        ApprovedAt = o.ApprovedAt,
        Note = o.Note,
        CreatedAt = o.CreatedAt,
        UpdatedAt = o.UpdatedAt
    };

    private static string GetTypeName(OvertimeType type) => type switch
    {
        OvertimeType.Weekday => "Tăng ca ngày thường",
        OvertimeType.Weekend => "Tăng ca cuối tuần",
        OvertimeType.Holiday => "Tăng ca ngày lễ",
        OvertimeType.Night => "Tăng ca ban đêm",
        _ => "Không xác định"
    };

    /// <summary>Hệ số OT từ AppSettings cửa hàng (overtime/weekend/holiday_rate); night mặc định 1.3.</summary>

    /// <summary>Trùng giờ với đơn tăng ca khác (chưa từ chối / hủy) cùng nhân viên cùng ngày → câu báo lỗi; null = không trùng.</summary>
    private async Task<string?> OverlapMessageAsync(
        Guid storeId, Guid employeeUserId, DateTime date, TimeSpan start, TimeSpan end, Guid? excludeId)
    {
        // Đơn qua đêm lấn sang ngày hôm sau nên phải so cả ngày kề, theo mốc giờ thật.
        static (DateTime From, DateTime To) Span(DateTime d, TimeSpan s, TimeSpan e) =>
            (d.Date + s, d.Date + e + (e < s ? TimeSpan.FromDays(1) : TimeSpan.Zero));
        var mine = Span(date, start, end);
        var from = date.Date.AddDays(-1);
        var to = date.Date.AddDays(2);
        var near = await dbContext.Overtimes.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.EmployeeUserId == employeeUserId
                        && o.Date >= from && o.Date < to && o.Id != excludeId
                        && o.Status != OvertimeStatus.Rejected && o.Status != OvertimeStatus.Cancelled)
            .Select(o => new { o.Date, o.StartTime, o.EndTime })
            .ToListAsync();
        var clash = near.FirstOrDefault(o =>
        {
            var other = Span(o.Date, o.StartTime, o.EndTime);
            return other.From < mine.To && other.To > mine.From;
        });
        return clash == null ? null
            : $"Trùng giờ với đơn tăng ca {clash.StartTime:hh\\:mm}–{clash.EndTime:hh\\:mm} ngày {clash.Date:dd/MM}";
    }

    /// <summary>
    /// Client không gửi loại (app chỉ hỏi ngày + giờ) → tự nhận theo ngày: lễ, ngày nghỉ của nhân viên, ngày thường.
    /// Trước đây mọi đơn đều thành «ngày thường» nên làm Chủ nhật vẫn hệ số 1.5 và bị cảnh báo quá 4 giờ.
    /// </summary>
    private async Task<OvertimeType> TypeForDayAsync(Guid storeId, Guid employeeUserId, DateTime day)
    {
        var emp = await dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.ApplicationUserId == employeeUserId && e.Deleted == null)
            .Select(e => new { e.Id, e.EmployeeCode }).FirstOrDefaultAsync();
        var person = new Reports.WorkDayCalendar.Person(emp?.Id ?? Guid.Empty, emp?.EmployeeCode, employeeUserId);
        var calendar = await Reports.WorkDayCalendar.LoadAsync(dbContext, storeId, [person], day, day);
        return calendar.IsHoliday(person.Id, day) ? OvertimeType.Holiday
            : calendar.IsDayOff(person.Id, day) ? OvertimeType.Weekend
            : OvertimeType.Weekday;
    }

    private async Task<decimal> ResolveMultiplierAsync(Guid storeId, OvertimeType type)
    {
        if (type == OvertimeType.Night) return 1.3m;

        var keys = new[] { "overtime_rate", "weekend_rate", "holiday_rate" };
        var settings = await dbContext.Set<AppSettings>()
            .AsNoTracking()
            .Where(s => s.StoreId == storeId && keys.Contains(s.Key))
            .Select(s => new { s.Key, s.Value })
            .ToListAsync();
        var map = settings.ToDictionary(s => s.Key, s => s.Value, StringComparer.OrdinalIgnoreCase);

        static decimal? ParseDec(Dictionary<string, string?> m, string key)
        {
            if (!m.TryGetValue(key, out var raw) || string.IsNullOrWhiteSpace(raw)) return null;
            return decimal.TryParse(raw, System.Globalization.NumberStyles.Any,
                System.Globalization.CultureInfo.InvariantCulture, out var d) && d > 0
                ? d
                : null;
        }

        var rates = OvertimeCalcHelper.OtRates.Resolve(
            null, null, null,
            ParseDec(map, "overtime_rate"),
            ParseDec(map, "weekend_rate"),
            ParseDec(map, "holiday_rate"));

        return type switch
        {
            OvertimeType.Weekday => rates.Weekday,
            OvertimeType.Weekend => rates.Weekend,
            OvertimeType.Holiday => rates.Holiday,
            _ => rates.Weekday
        };
    }

    private static string GetStatusName(OvertimeStatus status) => status switch
    {
        OvertimeStatus.Pending => "Chờ duyệt",
        OvertimeStatus.Approved => "Đã duyệt",
        OvertimeStatus.Rejected => "Từ chối",
        OvertimeStatus.Cancelled => "Đã hủy",
        OvertimeStatus.Completed => "Hoàn thành",
        _ => "Không xác định"
    };

    #endregion
}

#region DTOs

public class OvertimeDto
{
    public Guid Id { get; set; }
    public Guid EmployeeUserId { get; set; }
    public string EmployeeName { get; set; } = string.Empty;
    public Guid ManagerId { get; set; }
    public string ManagerName { get; set; } = string.Empty;
    public OvertimeType Type { get; set; }
    public string TypeName { get; set; } = string.Empty;
    public DateTime Date { get; set; }
    public TimeSpan StartTime { get; set; }
    public TimeSpan EndTime { get; set; }
    public decimal PlannedHours { get; set; }
    public decimal? ActualHours { get; set; }
    public decimal Multiplier { get; set; }
    public string Reason { get; set; } = string.Empty;
    public string? WorkContent { get; set; }
    public OvertimeStatus Status { get; set; }
    public string StatusName { get; set; } = string.Empty;
    public string? RejectionReason { get; set; }
    public DateTime? ApprovedAt { get; set; }
    public string? Note { get; set; }
    public DateTime CreatedAt { get; set; }
    public DateTime? UpdatedAt { get; set; }
    /// <summary>Vượt giới hạn làm thêm theo luật (ngày / tháng / năm) — chỉ cảnh báo.</summary>
    public string? LimitWarning { get; set; }
    /// <summary>Same limits as <see cref="LimitWarning"/>, structured so clients can localize them.</summary>
    public List<OvertimeLimitFlag>? LimitFlags { get; set; }
}

public class CreateOvertimeRequest
{
    public Guid? EmployeeUserId { get; set; }
    /// <summary>Bỏ trống = tự nhận theo ngày (lễ / ngày nghỉ / ngày thường).</summary>
    public OvertimeType? Type { get; set; }
    public DateTime Date { get; set; }
    public TimeSpan StartTime { get; set; }
    public TimeSpan EndTime { get; set; }
    public string Reason { get; set; } = string.Empty;
    public string? WorkContent { get; set; }
}

public class UpdateOvertimeRequest
{
    public DateTime? Date { get; set; }
    public TimeSpan? StartTime { get; set; }
    public TimeSpan? EndTime { get; set; }
    public OvertimeType? Type { get; set; }
    public string? Reason { get; set; }
    public string? WorkContent { get; set; }
    public string? Note { get; set; }
}

public class RejectOvertimeRequest
{
    public string RejectionReason { get; set; } = string.Empty;
}

public class CompleteOvertimeRequest
{
    public decimal ActualHours { get; set; }
    public string? Note { get; set; }
}

public class OvertimeStatisticsDto
{
    public int Month { get; set; }
    public int Year { get; set; }
    public int TotalRequests { get; set; }
    public int PendingCount { get; set; }
    public int ApprovedCount { get; set; }
    public int RejectedCount { get; set; }
    public int CompletedCount { get; set; }
    public decimal TotalPlannedHours { get; set; }
    public decimal TotalActualHours { get; set; }
}

#endregion

/// <summary>kind: day | restDay | month | year; period: dd/MM, MM/yyyy or yyyy.</summary>
public record OvertimeLimitFlag(string Kind, string Period, decimal Hours, decimal Limit);
