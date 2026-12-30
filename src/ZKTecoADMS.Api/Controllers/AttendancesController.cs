using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Commands.DeviceCommands.CreateDeviceCmd;
using ZKTecoADMS.Application.Queries.Attendances.GetAttendancesByDevices;
using ZKTecoADMS.Application.Queries.Attendances.GetMonthlyAttendanceSummary;
using ZKTecoADMS.Application.DTOs.Attendances;
using ZKTecoADMS.Application.DTOs.Devices;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.API.Controllers;


[ApiController]
[Route("api/[controller]")]
[Authorize]
public class AttendancesController(
    IMediator bus,
    ZKTecoDbContext dbContext,
    IRepository<Attendance> attendanceRepository,
    IRepository<Employee> employeeRepository,
    IRepository<DeviceUser> deviceUserRepository,
    IRepository<Device> deviceRepository,
    IAttendanceDeletePreparer attendanceDeletePreparer,
    IDataScopeService dataScopeService,
    ILogger<AttendancesController> logger
    )
    : AuthenticatedControllerBase
{
    [HttpPost("devices")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Attendance", "AttendanceSummary", "AttendanceByShift", "AttendanceReport")]
    public async Task<ActionResult<AppResponse<PagedResult<AttendanceDto>>>> GetAttendanceByDevice(
        [FromQuery] PaginationRequest paginationRequest, [FromBody] GetAttendancesByDeviceRequest filter)
    {
        logger.LogWarning($"[AttendancesController] GetAttendanceByDevice: DeviceIds={string.Join(",", filter.DeviceIds)}, From={filter.FromDate}, To={filter.ToDate}, PageNumber={paginationRequest.PageNumber}, PageSize={paginationRequest.PageSize}");
        
        // Luôn khóa theo cửa hàng hiện tại. Cửa hàng chưa có máy thì trả rỗng,
        // không được bỏ lọc rồi lấy công của mọi cửa hàng.
        var storeIdForDevices = GetCurrentStoreId();
        if (!storeIdForDevices.HasValue)
        {
            return Ok(AppResponse<PagedResult<AttendanceDto>>.Success(
                new PagedResult<AttendanceDto>([], 0, paginationRequest.PageNumber, paginationRequest.PageSize)));
        }

        var storeDeviceIds = await dbContext.Devices.AsNoTracking()
            .Where(d => d.StoreId == storeIdForDevices)
            .Select(d => d.Id)
            .ToListAsync();
        if (filter.DeviceIds.Count == 0)
            filter.DeviceIds = storeDeviceIds;
        else
            filter.DeviceIds = filter.DeviceIds.Where(storeDeviceIds.Contains).ToList();

        if (filter.DeviceIds.Count == 0)
        {
            return Ok(AppResponse<PagedResult<AttendanceDto>>.Success(
                new PagedResult<AttendanceDto>([], 0, paginationRequest.PageNumber, paginationRequest.PageSize)));
        }

        // Employee: chỉ xem chấm công của chính mình
        // Manager: xem chấm công của NV thuộc phạm vi quản lý; kế toán xem cả cửa hàng
        AttendanceViewScope? viewScope = null;
        if (!SeesWholeStore)
        {
            viewScope = await GetAttendanceViewScopeAsync(filter.DeviceIds);
            if (viewScope != null)
            {
                logger.LogInformation("[AttendancesController] Scope filter applied: {Count} device users for role {Role}",
                    viewScope.DeviceUserIds.Count, CurrentUserRole);
            }
        }

        // Gồm cả hội viên đã gỡ khỏi máy: lịch sử quét của khách không lẫn vào nhật ký chấm công nhân viên.
        filter.ExcludedPins = await dbContext.PosGymMemberDevices.IgnoreQueryFilters().AsNoTracking()
            .Where(m => m.StoreId == storeIdForDevices)
            .Select(m => m.Pin).Distinct().ToListAsync();

        var command = new GetAttsByDevicesQuery(paginationRequest, filter, viewScope);

        var result = await bus.Send(command);
        if (result.IsSuccess && result.Data?.Items != null)
            result = await EnrichMobileSitePhotosFromDbAsync(result, RequiredStoreId);

        logger.LogWarning(
            "[AttendancesController] Result: IsSuccess={IsSuccess}, ItemCount={ItemCount}, Total={Total}",
            result.IsSuccess,
            result.Data?.Items?.Count() ?? 0,
            result.Data?.TotalCount ?? 0);
        return Ok(result);
    }

    /// <summary>Bổ sung GPS/ảnh hiện trường từ MobileAttendanceRecords (ảnh thường upload sau khi chấm).</summary>
    private async Task<AppResponse<PagedResult<AttendanceDto>>> EnrichMobileSitePhotosFromDbAsync(
        AppResponse<PagedResult<AttendanceDto>> result,
        Guid storeId)
    {
        var list = result.Data!.Items.ToList();
        var mobileIds = list
            .Where(d => d.MobileAttendanceRecordId.HasValue)
            .Select(d => d.MobileAttendanceRecordId!.Value)
            .Distinct()
            .ToList();
        if (mobileIds.Count == 0)
            return result;

        var rows = await dbContext.MobileAttendanceRecords
            .AsNoTracking()
            .Where(r => mobileIds.Contains(r.Id) && r.StoreId == storeId && r.Deleted == null)
            .Select(r => new { r.Id, r.Latitude, r.Longitude, r.LocationName, r.SitePhotoUrl, r.Status })
            .ToListAsync();
        var byId = rows.ToDictionary(r => r.Id);

        for (var i = 0; i < list.Count; i++)
        {
            var dto = list[i];
            if (!dto.MobileAttendanceRecordId.HasValue
                || !byId.TryGetValue(dto.MobileAttendanceRecordId.Value, out var mob))
                continue;

            list[i] = dto with
            {
                Latitude = mob.Latitude ?? dto.Latitude,
                Longitude = mob.Longitude ?? dto.Longitude,
                LocationName = dto.LocationName ?? mob.LocationName,
                SitePhotoUrl = string.Equals(mob.Status, "pending", StringComparison.OrdinalIgnoreCase)
                    ? NormalizeSitePhotoPath(mob.SitePhotoUrl) ?? dto.SitePhotoUrl
                    : null,
            };
        }

        return AppResponse<PagedResult<AttendanceDto>>.Success(
            new PagedResult<AttendanceDto>(list, result.Data));
    }

    private static string? NormalizeSitePhotoPath(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        var p = path.Trim();
        if (p.StartsWith('/')) return p;
        if (p.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || p.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            try { return new Uri(p).AbsolutePath; }
            catch { return p; }
        }
        return "/" + p.TrimStart('/');
    }

    /// <summary>Đếm nhanh log chấm công trên server (không tải danh sách) — dùng khi theo dõi đồng bộ.</summary>
    [HttpGet("devices/{deviceId}/count")]
    [RequireModulePermission("Attendance", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<int>>> GetDeviceAttendanceCount(
        Guid deviceId,
        [FromQuery] DateTime? fromDate,
        [FromQuery] DateTime? toDate,
        CancellationToken cancellationToken)
    {
        var device = await deviceRepository.GetByIdAsync(deviceId);
        if (device == null)
        {
            return Ok(AppResponse<int>.Fail("Không tìm thấy thiết bị"));
        }

        var storeId = GetCurrentStoreId();
        if (!storeId.HasValue || device.StoreId != storeId)
        {
            return Ok(AppResponse<int>.Fail("Bạn không có quyền xem thiết bị này"));
        }

        var fromInclusive = fromDate?.Date ?? DateTime.UtcNow.AddHours(7).AddYears(-5).Date;
        var toExclusive = (toDate?.Date ?? DateTime.UtcNow.AddHours(7).Date).AddDays(1);

        var count = await dbContext.AttendanceLogs
            .AsNoTracking()
            .CountAsync(
                a => a.DeviceId == deviceId
                     && a.AttendanceTime >= fromInclusive
                     && a.AttendanceTime < toExclusive,
                cancellationToken);

        return Ok(AppResponse<int>.Success(count));
    }

    [HttpGet("devices/{deviceId}/users/{CurrentUserId}")]
    [RequireModulePermission("Attendance", ModulePermissionAction.View)]
    public async Task<ActionResult<IEnumerable<Attendance>>> GetAttendanceByUser(
        Guid deviceId,
        Guid CurrentUserId, 
        [FromQuery] DateTime? startDate, 
        [FromQuery] DateTime? endDate)
    {
        return Ok(null);
    }

    [HttpPost("monthly-summary")]
    [RequireModulePermission("Attendance", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<MonthlyAttendanceSummaryDto>>> GetMonthlyAttendanceSummary(
        [FromQuery] int year,
        [FromQuery] int month,
        [FromBody] GetMonthlyAttendanceSummaryRequest request)
    {
        // Employee: chỉ xem bảng tổng hợp của chính mình
        if (IsEmployee)
        {
            var employeeId = EmployeeId;
            if (!employeeId.HasValue)
            {
                return Ok(AppResponse<MonthlyAttendanceSummaryDto>.Error("Tài khoản chưa liên kết với nhân viên"));
            }
            // Override: chỉ cho xem data của chính mình
            request.EmployeeIds = [employeeId.Value];
        }
        
        var storeId = GetCurrentStoreId();
        if (!storeId.HasValue)
        {
            return Ok(AppResponse<MonthlyAttendanceSummaryDto>.Error("Cửa hàng không xác định"));
        }

        if (request.EmployeeIds.Any())
        {
            var employees = await employeeRepository.GetAllAsync(e => request.EmployeeIds.Contains(e.Id));
            if (employees.Any(e => e.StoreId != storeId))
            {
                return Ok(AppResponse<MonthlyAttendanceSummaryDto>.Error("Bạn không có quyền xem dữ liệu của nhân viên này"));
            }

            // Cùng phạm vi màn nhật ký chấm công: Admin / Kế toán cả cửa hàng; QL theo cấp dưới / chi nhánh được giao;
            // vai trò tự tạo và còn lại chỉ của mình (trước đây vai trò tự tạo không bị kiểm, xem được cả cửa hàng).
            if (!IsEmployee && await ApprovalVisibleEmployeeIdsAsync() is { } visible)
            {
                if (EmployeeId is { } selfId) visible.Add(selfId);
                var unauthorizedIds = request.EmployeeIds.Except(visible).ToList();
                if (unauthorizedIds.Any())
                {
                    return Ok(AppResponse<MonthlyAttendanceSummaryDto>.Error("Bạn không có quyền xem dữ liệu của nhân viên ngoài phạm vi quản lý"));
                }
            }
        }

        var query = new GetMonthlyAttendanceSummaryQuery(request.EmployeeIds, year, month);
        return Ok(await bus.Send(query));
    }

    /// <summary>
    /// Xóa chấm công thô theo điều kiện (cửa hàng hiện tại).
    /// </summary>
    [HttpPost("bulk-delete")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<BulkDeleteAttendancesResult>>> BulkDeleteAttendances(
        [FromBody] BulkDeleteAttendancesRequest request,
        CancellationToken cancellationToken)
    {
        try
        {
            var deleted = await ExecuteBulkDeleteAsync(request, cancellationToken);
            return Ok(AppResponse<BulkDeleteAttendancesResult>.Success(
                new BulkDeleteAttendancesResult(deleted)));
        }
        catch (UnauthorizedAccessException ex)
        {
            return Ok(AppResponse<BulkDeleteAttendancesResult>.Fail(ex.Message));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Bulk delete attendances failed");
            return Ok(AppResponse<BulkDeleteAttendancesResult>.Fail(UserErrorText.For(ex, "Máy chủ chưa xóa hết lần chấm công đã chọn. Tải lại bảng chấm công rồi xóa tiếp phần còn lại.")));
        }
    }

    /// <summary>
    /// Xóa chấm công thô của một máy (tùy chọn khoảng ngày).
    /// </summary>
    [HttpDelete("devices/{deviceId}")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<BulkDeleteAttendancesResult>>> DeleteAttendancesByDevice(
        Guid deviceId,
        [FromQuery] DateTime? fromDate,
        [FromQuery] DateTime? toDate,
        CancellationToken cancellationToken)
    {
        try
        {
            var deleted = await ExecuteBulkDeleteAsync(
                new BulkDeleteAttendancesRequest
                {
                    DeviceIds = [deviceId],
                    FromDate = fromDate,
                    ToDate = toDate,
                    DeleteAll = fromDate == null && toDate == null,
                },
                cancellationToken);
            return Ok(AppResponse<BulkDeleteAttendancesResult>.Success(
                new BulkDeleteAttendancesResult(deleted)));
        }
        catch (UnauthorizedAccessException ex)
        {
            return Ok(AppResponse<BulkDeleteAttendancesResult>.Fail(ex.Message));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Delete attendances by device failed for {DeviceId}", deviceId);
            return Ok(AppResponse<BulkDeleteAttendancesResult>.Fail(UserErrorText.For(ex, "Máy chủ chưa xóa hết lần chấm công của máy này. Tải lại bảng chấm công rồi xóa tiếp phần còn lại.")));
        }
    }

    private async Task<int> ExecuteBulkDeleteAsync(
        BulkDeleteAttendancesRequest request,
        CancellationToken cancellationToken)
    {
        var storeId = GetCurrentStoreId();
        if (!IsAdmin && !storeId.HasValue)
        {
            throw new UnauthorizedAccessException("Không xác định được cửa hàng");
        }

        // Ngoài Admin / Kế toán: không «xóa hết» / xóa cả máy; chỉ xóa công của NV trong phạm vi (mình + cấp dưới).
        HashSet<Guid>? scopeEmployeeIds = null;
        if (!SeesWholeStore)
        {
            var hasPersonFilter = request.DeviceUserIds is { Count: > 0 }
                                  || request.EmployeeIds is { Count: > 0 }
                                  || request.BranchIds is { Count: > 0 };
            if (request.DeleteAll || !hasPersonFilter)
            {
                throw new UnauthorizedAccessException(
                    "Chỉ chủ cửa hàng / kế toán được xóa toàn bộ chấm công của máy. Hãy chọn nhân viên cần xóa.");
            }

            // null = QL chưa khai cấp dưới ở cửa hàng không giới hạn chi nhánh → như trước, xóa theo người đã chọn.
            scopeEmployeeIds = await ApprovalVisibleEmployeeIdsAsync();
            if (scopeEmployeeIds is { Count: 0 })
            {
                return 0;
            }
        }

        var deviceQuery = dbContext.Devices.AsQueryable();
        // Admin cửa hàng cũng chỉ xóa trên máy của cửa hàng đang đăng nhập (trước đây bỏ lọc khi là Admin).
        if (storeId.HasValue)
        {
            deviceQuery = deviceQuery.Where(d => d.StoreId == storeId);
        }

        if (request.DeviceIds is { Count: > 0 })
        {
            deviceQuery = deviceQuery.Where(d => request.DeviceIds.Contains(d.Id));
        }

        var allowedDeviceIds = await deviceQuery.Select(d => d.Id).ToListAsync(cancellationToken);
        if (allowedDeviceIds.Count == 0)
        {
            return 0;
        }

        var attendanceQuery = dbContext.AttendanceLogs
            .Where(a => allowedDeviceIds.Contains(a.DeviceId));

        // Cùng quy ước ngày với GetAttendancesByDevices (theo ngày lịch, không lệch giờ).
        if (request.FromDate.HasValue)
        {
            var fromInclusive = request.FromDate.Value.Date;
            attendanceQuery = attendanceQuery.Where(a => a.AttendanceTime >= fromInclusive);
        }

        if (request.ToDate.HasValue)
        {
            var toExclusive = request.ToDate.Value.Date.AddDays(1);
            attendanceQuery = attendanceQuery.Where(a => a.AttendanceTime < toExclusive);
        }

        List<Guid> attendanceIds;

        if (!request.DeleteAll && request.DeviceUserIds is { Count: > 0 })
        {
            var devicePins = await dbContext.DeviceUsers
                .Where(du => request.DeviceUserIds.Contains(du.Id)
                             && allowedDeviceIds.Contains(du.DeviceId))
                .Select(du => new { du.DeviceId, du.Pin })
                .Distinct()
                .ToListAsync(cancellationToken);

            if (devicePins.Count == 0)
            {
                return 0;
            }

            var pinKeys = devicePins
                .Select(dp => $"{dp.DeviceId}|{dp.Pin.Trim().ToUpperInvariant()}")
                .ToHashSet(StringComparer.Ordinal);

            var candidates = await attendanceQuery
                .Select(a => new { a.Id, a.DeviceId, a.PIN })
                .ToListAsync(cancellationToken);

            attendanceIds = candidates
                .Where(a => pinKeys.Contains($"{a.DeviceId}|{(a.PIN ?? "").Trim().ToUpperInvariant()}"))
                .Select(a => a.Id)
                .ToList();
        }
        else
        {
        if (!request.DeleteAll)
        {
            var pins = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            if (request.EmployeeIds is { Count: > 0 })
            {
                var employeePins = await dbContext.DeviceUsers
                    .Where(du => du.EmployeeId != null
                                 && request.EmployeeIds.Contains(du.EmployeeId.Value)
                                 && allowedDeviceIds.Contains(du.DeviceId))
                    .Select(du => du.Pin)
                    .ToListAsync(cancellationToken);

                foreach (var p in employeePins)
                {
                    pins.Add(p);
                }

                var codes = await dbContext.Employees
                    .Where(e => request.EmployeeIds.Contains(e.Id)
                                && (!storeId.HasValue || e.StoreId == storeId))
                    .Select(e => e.EmployeeCode)
                    .ToListAsync(cancellationToken);

                foreach (var code in codes.Where(c => !string.IsNullOrWhiteSpace(c)))
                {
                    pins.Add(code!);
                }
            }

            if (request.BranchIds is { Count: > 0 })
            {
                var branchEmployeeIds = await dbContext.Employees
                    .Where(e => e.BranchId != null
                                && request.BranchIds.Contains(e.BranchId.Value)
                                && (!storeId.HasValue || e.StoreId == storeId))
                    .Select(e => e.Id)
                    .ToListAsync(cancellationToken);

                if (branchEmployeeIds.Count > 0)
                {
                    var branchPins = await dbContext.DeviceUsers
                        .Where(du => du.EmployeeId != null
                                     && branchEmployeeIds.Contains(du.EmployeeId.Value)
                                     && allowedDeviceIds.Contains(du.DeviceId))
                        .Select(du => du.Pin)
                        .ToListAsync(cancellationToken);

                    foreach (var p in branchPins)
                    {
                        pins.Add(p);
                    }

                    var branchCodes = await dbContext.Employees
                        .Where(e => branchEmployeeIds.Contains(e.Id))
                        .Select(e => e.EmployeeCode)
                        .ToListAsync(cancellationToken);

                    foreach (var code in branchCodes.Where(c => !string.IsNullOrWhiteSpace(c)))
                    {
                        pins.Add(code!);
                    }
                }
            }

            if (request.EmployeeIds is { Count: > 0 } || request.BranchIds is { Count: > 0 })
            {
                if (pins.Count == 0)
                {
                    return 0;
                }

                var pinUpper = pins.Select(p => p.Trim().ToUpperInvariant()).ToList();
                attendanceQuery = attendanceQuery.Where(a => pinUpper.Contains(a.PIN.ToUpper()));
            }
        }

            attendanceIds = await attendanceQuery.Select(a => a.Id).ToListAsync(cancellationToken);
        }

        // Giới hạn theo phạm vi: chỉ lần chấm gắn DeviceUser của NV được xem (PIN trùng giữa các máy không lọt).
        if (scopeEmployeeIds != null && attendanceIds.Count > 0)
        {
            var scopeList = scopeEmployeeIds.ToList();
            var candidateIds = attendanceIds;
            attendanceIds = await dbContext.AttendanceLogs.AsNoTracking()
                .Where(a => candidateIds.Contains(a.Id)
                            && a.Employee != null
                            && a.Employee.EmployeeId != null
                            && scopeList.Contains(a.Employee.EmployeeId.Value))
                .Select(a => a.Id)
                .ToListAsync(cancellationToken);
        }

        if (attendanceIds.Count == 0)
        {
            return 0;
        }

        var deletedDeviceIds = await dbContext.AttendanceLogs
            .Where(a => attendanceIds.Contains(a.Id))
            .Select(a => a.DeviceId)
            .Distinct()
            .ToListAsync(cancellationToken);
        if (deletedDeviceIds.Count > 0)
        {
            AttendanceBulkDeleteGuard.SuppressAutoSync(deletedDeviceIds, TimeSpan.FromMinutes(20));
        }

        var notifDeleted = await dbContext.Notifications
            .Where(n => n.RelatedEntityType == "Attendance"
                        && n.RelatedEntityId != null
                        && attendanceIds.Contains(n.RelatedEntityId.Value))
            .ExecuteDeleteAsync(cancellationToken);

        if (notifDeleted > 0)
        {
            logger.LogInformation(
                "Removed {NotifCount} attendance notifications for {AttCount} deleted attendance rows",
                notifDeleted, attendanceIds.Count);
        }

        foreach (var attId in attendanceIds)
        {
            await attendanceDeletePreparer.PrepareForDeleteAsync(attId, cancellationToken);
        }

        var removed = await dbContext.AttendanceLogs
            .Where(a => attendanceIds.Contains(a.Id))
            .ExecuteDeleteAsync(cancellationToken);
        // Xóa thẳng DB → bộ ghi tự động không thấy: ghi bù vào Lịch sử thao tác (ai xóa, bao nhiêu dòng, khoảng ngày).
        if (removed > 0)
        {
            var range = request.FromDate.HasValue || request.ToDate.HasValue
                ? $"{request.FromDate:dd/MM/yyyy} – {request.ToDate:dd/MM/yyyy}"
                : "toàn bộ";
            ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Deleted(HttpContext, "Attendance", null, $"Chấm công {range}", removed);
        }
        return removed;
    }

    /// <summary>
    /// Queue SyncAttendances command for a device (optional date range).
    /// Returns created command id for status polling via GET /api/devicecommands/{id}.
    /// </summary>
    [HttpPost("sync/{deviceId}")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<DeviceCmdDto>>> SyncAttendancesFromDevice(
        Guid deviceId,
        [FromBody] SyncAttendancesFromDeviceRequest? request)
    {
        var device = await deviceRepository.GetByIdAsync(deviceId);
        if (device == null)
        {
            return Ok(AppResponse<DeviceCmdDto>.Fail("Không tìm thấy thiết bị"));
        }

        if (!device.StoreId.HasValue)
        {
            return Ok(AppResponse<DeviceCmdDto>.Fail("Thiết bị chưa được gán cửa hàng — không thể đồng bộ"));
        }

        if (!IsAdmin && device.StoreId != GetCurrentStoreId())
        {
            return Ok(AppResponse<DeviceCmdDto>.Fail("Bạn không có quyền đồng bộ thiết bị này"));
        }

        var start = request?.FromTime ?? DateTime.UtcNow.AddHours(7).AddYears(-5);
        var end = request?.ToTime ?? ClockCommandBuilder.VietnamEndOfToday();
        if (end < start)
        {
            (start, end) = (end, start);
        }

        AttendanceBulkDeleteGuard.ClearAutoSyncSuppress(deviceId);
        AttendanceBulkSyncTracker.ClearUploadActivity(deviceId);

        var commandText = ClockCommandBuilder.BuildGetAttendanceCommand(start, end);
        var cmd = new CreateDeviceCmdCommand(
            deviceId,
            (int)DeviceCommandTypes.SyncAttendances,
            10,
            commandText);

        var result = await bus.Send(cmd);
        logger.LogInformation(
            "[AttendancesController] SyncAttendances queued for device {DeviceId}: {From} — {To}, Success={Success}",
            deviceId, start, end, result.IsSuccess);

        return Ok(result);
    }

    /// <summary>
    /// Create a manual attendance record
    /// </summary>
    [HttpPost("manual")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> CreateManualAttendance(
        [FromBody] CreateManualAttendanceRequest request)
    {
        try
        {
            // Validate EmployeeId
            if (request.EmployeeId == Guid.Empty)
            {
                return Ok(AppResponse<object>.Fail("EmployeeId is required"));
            }
            
            var employeeId = request.EmployeeId;
            Guid deviceId;
            if (request.DeviceId.HasValue && request.DeviceId != Guid.Empty)
            {
                deviceId = request.DeviceId.Value;
            }
            else
            {
                var storeId = GetCurrentStoreId();
                var fallbackDevice = storeId.HasValue
                    ? await deviceRepository.GetSingleAsync(d => d.StoreId == storeId.Value)
                    : await deviceRepository.GetSingleAsync(d => true);
                if (fallbackDevice == null)
                    return Ok(AppResponse<object>.Fail("Không tìm thấy thiết bị chấm công. Vui lòng cấu hình máy hoặc chọn thiết bị."));
                deviceId = fallbackDevice.Id;
            }
            
            // Validate device belongs to user's store
            if (!IsAdmin)
            {
                var device = await deviceRepository.GetByIdAsync(deviceId);
                if (device == null || device.StoreId != GetCurrentStoreId())
                {
                    return Ok(AppResponse<object>.Fail("Bạn không có quyền tạo chấm công cho thiết bị này"));
                }
            }

            // Get employee to get PIN
            var employee = await employeeRepository.GetByIdAsync(employeeId);
            if (employee == null || employee.StoreId != GetCurrentStoreId())
            {
                return Ok(AppResponse<object>.Fail("Employee not found"));
            }

            // Ngoài Admin / Kế toán: chỉ tạo chấm công cho NV trong phạm vi (cấp dưới / chi nhánh được giao) —
            // trước đây vai trò tự tạo không bị kiểm.
            if (!SeesWholeStore)
            {
                // Không tự thêm công cho chính mình (như không tự duyệt đơn).
                if (employeeId == EmployeeId
                    || (await ApprovalVisibleEmployeeIdsAsync() is { } visible && !visible.Contains(employeeId)))
                {
                    return Ok(AppResponse<object>.Fail("Bạn không có quyền tạo chấm công cho nhân viên này"));
                }
            }

            // DeviceUser phải thuộc đúng máy ghi chấm — không lấy DU máy khác (FK lẫn DeviceId).
            var deviceUser = await deviceUserRepository.GetSingleAsync(
                du => du.EmployeeId == employeeId && du.DeviceId == deviceId);

            var employeeName = $"{employee.LastName} {employee.FirstName}".Trim();
            if (string.IsNullOrWhiteSpace(employeeName))
                employeeName = employee.EmployeeCode ?? "NV";

            if (deviceUser == null)
            {
                var preferredPin = (employee.EmployeeCode ?? string.Empty).Trim();
                if (preferredPin.Length > 20)
                    preferredPin = preferredPin[..20];
                if (string.IsNullOrWhiteSpace(preferredPin))
                    preferredPin = employeeId.ToString("N")[..8];

                // PIN đã có trên máy: gắn Employee nếu trống, hoặc cấp PIN mới nếu đang thuộc NV khác.
                var pinOwner = await deviceUserRepository.GetSingleAsync(
                    du => du.DeviceId == deviceId && du.Pin == preferredPin);
                if (pinOwner != null && pinOwner.EmployeeId == null)
                {
                    pinOwner.EmployeeId = employeeId;
                    if (string.IsNullOrWhiteSpace(pinOwner.Name))
                        pinOwner.Name = employeeName;
                    await deviceUserRepository.UpdateAsync(pinOwner);
                    deviceUser = pinOwner;
                }
                else if (pinOwner == null)
                {
                    deviceUser = new DeviceUser
                    {
                        Id = Guid.NewGuid(),
                        Pin = preferredPin,
                        Name = employeeName.Length > 200 ? employeeName[..200] : employeeName,
                        DeviceId = deviceId,
                        EmployeeId = employeeId,
                        IsActive = true,
                        GroupId = 1,
                        Privilege = 0,
                        VerifyMode = 0,
                        CreatedAt = DateTime.UtcNow
                    };
                    await deviceUserRepository.AddAsync(deviceUser);
                }
                else
                {
                    // preferredPin đã thuộc NV khác — tạo DU với PIN tuần tự ngắn.
                    var onDevice = await deviceUserRepository.GetAllAsync(du => du.DeviceId == deviceId);
                    var used = onDevice.Select(u => u.Pin).ToHashSet(StringComparer.Ordinal);
                    var allocated = DeviceUserPinAllocator.AllocateSequential(used);
                    deviceUser = new DeviceUser
                    {
                        Id = Guid.NewGuid(),
                        Pin = allocated,
                        Name = employeeName.Length > 200 ? employeeName[..200] : employeeName,
                        DeviceId = deviceId,
                        EmployeeId = employeeId,
                        IsActive = true,
                        GroupId = 1,
                        Privilege = 0,
                        VerifyMode = 0,
                        CreatedAt = DateTime.UtcNow
                    };
                    await deviceUserRepository.AddAsync(deviceUser);
                }
            }

            // Auto-calculate AttendanceState based on the order of attendances in the day
            // Odd = Check-in (0), Even = Check-out (1)
            var dateOnly = request.PunchTime.Date;
            var pin = deviceUser.Pin;
            var dailyAttendances = await attendanceRepository
                .GetAllAsync(a => a.DeviceId == deviceId
                               && a.PIN == pin
                               && a.AttendanceTime.Date == dateOnly);

            var sortedAttendances = dailyAttendances
                .OrderBy(a => a.AttendanceTime)
                .ToList();

            // Find the position of this new attendance in the timeline
            int position = sortedAttendances.Count(a => a.AttendanceTime < request.PunchTime) + 1;

            // Odd position = Check-in (0), Even position = Check-out (1)
            var attendanceState = (position % 2 == 1) ? AttendanceStates.CheckIn : AttendanceStates.CheckOut;

            // WorkCode: Store employee name for manual attendance display (max 10 chars as per DB constraint)
            var workCode = employeeName.Length > 10
                ? employeeName.Substring(0, 10)
                : employeeName;

            if (await attendanceRepository.ExistsAsync(a =>
                    a.DeviceId == deviceId
                    && a.PIN == pin
                    && a.AttendanceTime == request.PunchTime))
            {
                return Ok(AppResponse<object>.Fail(
                    "Bản ghi chấm công đã tồn tại (trùng máy, mã PIN và thời gian)"));
            }

            var attendance = new Attendance
            {
                Id = Guid.NewGuid(),
                EmployeeId = deviceUser.Id, // FK DeviceUser trên đúng máy
                DeviceId = deviceId,
                PIN = pin,
                AttendanceTime = request.PunchTime,
                VerifyMode = VerifyModes.Manual, // Manual attendance = 100
                AttendanceState = attendanceState,
                WorkCode = workCode,
                Note = request.Note, // Full note
                CreatedAt = DateTime.UtcNow
            };

            await attendanceRepository.AddAsync(attendance);

            return Ok(AppResponse<object>.Success(new
            {
                Id = attendance.Id,
                EmployeeId = attendance.EmployeeId,
                DeviceId = attendance.DeviceId,
                AttendanceTime = attendance.AttendanceTime,
                VerifyMode = (int)attendance.VerifyMode,
                AttendanceState = (int)attendance.AttendanceState,
                WorkCode = attendance.WorkCode,
                EmployeeName = employeeName, // Return full name
                EmployeeCode = employee.EmployeeCode,
                Note = request.Note, // Return original note
                CreatedAt = attendance.CreatedAt
            }));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Create manual attendance failed for employee {EmployeeId}", request.EmployeeId);
            return Ok(AppResponse<object>.Fail(UserErrorText.For(ex, "Máy chủ chưa lưu được lần chấm công này. Tải lại bảng chấm công, chưa thấy thì thêm lại.")));
        }
    }

    /// <summary>
    /// Import hàng loạt chấm công từ Excel (mỗi bản ghi = 1 lần chấm).
    /// Client gửi employeeCode + punchTime; backend tự gắn máy / DeviceUser / CheckIn-Out.
    /// </summary>
    [HttpPost("import")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> ImportAttendances(
        [FromBody] ImportAttendancesRequest request)
    {
        if (request.Records == null || request.Records.Count == 0)
            return Ok(AppResponse<object>.Fail("Không có dữ liệu import"));

        var storeId = GetCurrentStoreId();
        if (!IsAdmin && !storeId.HasValue)
            return Ok(AppResponse<object>.Fail("Không xác định được cửa hàng"));

        // Trước đây chỉ lấy 5.000 dòng đầu mà vẫn báo thành công → phần sau tệp mất im lặng. Nay ghi theo lô nên nhận được
        // tệp lớn; quá mức thì từ chối cả tệp, không nhập nửa chừng.
        if (request.Records.Count > MaxImportRecords)
            return Ok(AppResponse<object>.Fail(
                $"Tệp có {request.Records.Count} lượt chấm, tối đa {MaxImportRecords} lượt mỗi lần. Chia nhỏ tệp rồi nhập lại (chưa nhập dòng nào)."));

        var imported = 0;
        var failed = 0;
        var skipped = 0;
        var errors = new List<string>();
        void Error(int row, string? code, string reason)
        {
            failed++;
            if (errors.Count < 50) errors.Add(code == null ? $"Hàng {row}: {reason}" : $"Hàng {row} ({code}): {reason}");
        }

        // Cache employees by code trong store
        var employees = storeId.HasValue
            ? await employeeRepository.GetAllAsync(e => e.StoreId == storeId.Value)
            : await employeeRepository.GetAllAsync(_ => true);
        var byCode = employees
            .Where(e => !string.IsNullOrWhiteSpace(e.EmployeeCode))
            .GroupBy(e => e.EmployeeCode!.Trim(), StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

        Device? fallbackDevice = null;
        if (storeId.HasValue)
            fallbackDevice = await deviceRepository.GetSingleAsync(d => d.StoreId == storeId.Value);
        fallbackDevice ??= await deviceRepository.GetSingleAsync(d => true);
        if (fallbackDevice == null)
            return Ok(AppResponse<object>.Fail("Không tìm thấy thiết bị chấm công. Vui lòng cấu hình máy trước."));

        var deviceId = fallbackDevice.Id;
        var seesAll = SeesWholeStore;
        var visible = seesAll ? null : await ApprovalVisibleEmployeeIdsAsync();

        // 1. Đọc và kiểm từng dòng (không gọi CSDL).
        var rows = new List<(int Row, Employee Employee, DateTime PunchTime, string? Note)>(request.Records.Count);
        for (var i = 0; i < request.Records.Count; i++)
        {
            var rec = request.Records[i];
            var code = (rec.EmployeeCode ?? string.Empty).Trim();
            if (code.Length == 0) Error(i + 1, null, "thiếu Mã NV");
            else if (!byCode.TryGetValue(code, out var employee)) Error(i + 1, code, "không tìm thấy nhân viên");
            else if (!seesAll && (employee.Id == EmployeeId || (visible != null && !visible.Contains(employee.Id))))
                Error(i + 1, code, "không có quyền");
            else
            {
                // Lưu giờ tường VN như chấm tay; app gửi kèm Z (UTC) thì đổi sang giờ VN, không theo múi giờ máy chủ.
                var time = rec.PunchTime.Kind == DateTimeKind.Utc ? VnTimeHelper.UtcToVn(rec.PunchTime) : rec.PunchTime;
                rows.Add((i + 1, employee, DateTime.SpecifyKind(time, DateTimeKind.Unspecified), rec.Note));
            }
        }

        // 2. Người dùng trên máy của từng nhân viên có mặt trong tệp.
        var onDevice = await deviceUserRepository.GetAllAsync(du => du.DeviceId == deviceId);
        var userByEmployee = onDevice.Where(u => u.EmployeeId != null)
            .GroupBy(u => u.EmployeeId!.Value).ToDictionary(g => g.Key, g => g.First());
        foreach (var group in rows.GroupBy(r => r.Employee.Id).Where(g => !userByEmployee.ContainsKey(g.Key)).ToList())
        {
            try
            {
                var user = await EnsureDeviceUserAsync(group.First().Employee, deviceId, onDevice);
                userByEmployee[group.Key] = user;
            }
            catch (Exception ex)
            {
                dbContext.ChangeTracker.Clear(); // bản ghi hỏng còn được theo dõi thì mọi lần lưu sau đều hỏng theo
                logger.LogWarning(ex, "Attendance import: create device user failed for employee {EmployeeId}", group.Key);
                var reason = UserErrorText.For(ex, "chưa tạo được người này trên máy chấm công");
                foreach (var r in group) Error(r.Row, r.Employee.EmployeeCode, reason);
            }
        }

        // 3. Lượt chấm đã có trên máy trong khoảng ngày của tệp → bỏ dòng trùng, tính vào / ra theo thứ tự trong ngày.
        var timesByDay = new Dictionary<(string Pin, DateTime Day), List<DateTime>>();
        var known = new HashSet<(string Pin, DateTime Time)>();
        void Remember(string pin, DateTime time)
        {
            known.Add((pin, time));
            if (!timesByDay.TryGetValue((pin, time.Date), out var list)) timesByDay[(pin, time.Date)] = list = [];
            list.Add(time);
        }
        if (rows.Count > 0)
        {
            var from = rows.Min(r => r.PunchTime).Date;
            var to = rows.Max(r => r.PunchTime).Date.AddDays(1);
            var pins = rows.Select(r => userByEmployee.GetValueOrDefault(r.Employee.Id)?.Pin)
                .OfType<string>().Distinct().ToList();
            var existing = await dbContext.AttendanceLogs.AsNoTracking()
                .Where(a => a.DeviceId == deviceId && a.AttendanceTime >= from && a.AttendanceTime < to && pins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime })
                .ToListAsync();
            foreach (var a in existing) Remember(a.PIN, a.AttendanceTime);
        }

        var fresh = new List<(int Row, Employee Employee, DeviceUser User, DateTime PunchTime, string? Note)>(rows.Count);
        foreach (var r in rows)
        {
            if (!userByEmployee.TryGetValue(r.Employee.Id, out var user)) continue; // đã báo lỗi ở bước 2
            if (known.Contains((user.Pin, r.PunchTime)))
            {
                skipped++;
                continue;
            }
            Remember(user.Pin, r.PunchTime);
            fresh.Add((r.Row, r.Employee, user, r.PunchTime, r.Note));
        }
        foreach (var list in timesByDay.Values) list.Sort();

        // 4. Ghi theo lô.
        foreach (var chunk in fresh.Chunk(1000))
        {
            Attendance Build((int Row, Employee Employee, DeviceUser User, DateTime PunchTime, string? Note) r)
            {
                var name = PersonName(r.Employee);
                var earlier = timesByDay[(r.User.Pin, r.PunchTime.Date)].BinarySearch(r.PunchTime);
                return new Attendance
                {
                    Id = Guid.NewGuid(),
                    EmployeeId = r.User.Id,
                    DeviceId = deviceId,
                    PIN = r.User.Pin,
                    AttendanceTime = r.PunchTime,
                    VerifyMode = VerifyModes.Manual,
                    AttendanceState = earlier % 2 == 0 ? AttendanceStates.CheckIn : AttendanceStates.CheckOut,
                    WorkCode = name.Length > 10 ? name[..10] : name,
                    Note = string.IsNullOrWhiteSpace(r.Note) ? "Import từ Excel" : r.Note.Trim(),
                    CreatedAt = DateTime.UtcNow,
                };
            }

            try
            {
                await attendanceRepository.AddRangeAsync(chunk.Select(Build).ToList());
                imported += chunk.Length;
            }
            catch (Exception ex)
            {
                // Một dòng hỏng (vd. máy vừa đẩy đúng lượt đó lên) không được kéo cả lô theo → ghi lại từng dòng.
                logger.LogWarning(ex, "Attendance import chunk failed, retrying row by row");
                foreach (var r in chunk)
                {
                    dbContext.ChangeTracker.Clear();
                    try
                    {
                        await attendanceRepository.AddAsync(Build(r));
                        imported++;
                    }
                    catch (Exception rowEx)
                    {
                        if (errors.Count < 20) logger.LogWarning(rowEx, "Attendance import row {Row} failed", r.Row);
                        Error(r.Row, r.Employee.EmployeeCode, UserErrorText.For(rowEx, "máy chủ chưa lưu được lượt chấm này"));
                    }
                }
            }
            dbContext.ChangeTracker.Clear();
        }

        return Ok(AppResponse<object>.Success(new
        {
            imported,
            failed,
            skipped,
            errors
        }));
    }

    public const int MaxImportRecords = 50_000;

    static string PersonName(Employee e)
    {
        var name = $"{e.LastName} {e.FirstName}".Trim();
        return name.Length > 0 ? name : e.EmployeeCode ?? "NV";
    }

    /// <summary>Gắn nhân viên với người dùng cùng mã trên máy (chưa ai nhận) hoặc tạo người dùng mới. <paramref name="onDevice"/> được cập nhật theo.</summary>
    async Task<DeviceUser> EnsureDeviceUserAsync(Employee employee, Guid deviceId, List<DeviceUser> onDevice)
    {
        var name = PersonName(employee);
        var pin = (employee.EmployeeCode ?? string.Empty).Trim();
        if (pin.Length > 20) pin = pin[..20];
        if (pin.Length == 0) pin = employee.Id.ToString("N")[..8];

        var owner = onDevice.FirstOrDefault(u => u.Pin == pin);
        if (owner is { EmployeeId: null })
        {
            owner.EmployeeId = employee.Id;
            if (string.IsNullOrWhiteSpace(owner.Name)) owner.Name = name;
            await deviceUserRepository.UpdateAsync(owner);
            return owner;
        }
        if (owner != null)
            pin = DeviceUserPinAllocator.AllocateSequential(onDevice.Select(u => u.Pin).ToHashSet(StringComparer.Ordinal));

        var user = new DeviceUser
        {
            Id = Guid.NewGuid(),
            Pin = pin,
            Name = name.Length > 200 ? name[..200] : name,
            DeviceId = deviceId,
            EmployeeId = employee.Id,
            IsActive = true,
            GroupId = 1,
            Privilege = 0,
            VerifyMode = 0,
            CreatedAt = DateTime.UtcNow
        };
        await deviceUserRepository.AddAsync(user);
        onDevice.Add(user);
        return user;
    }

    /// <summary>
    /// Update an attendance record
    /// </summary>
    [HttpPut("{id}")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> UpdateAttendance(
        Guid id, [FromBody] UpdateAttendanceRequest request)
    {
        try
        {
            var attendance = await attendanceRepository.GetByIdAsync(id);
            // Attendance không có StoreId — thuộc cửa hàng qua máy chấm công; id của cửa hàng khác coi như không có.
            if (attendance == null || !await dbContext.Devices.AsNoTracking()
                    .AnyAsync(d => d.Id == attendance.DeviceId && d.StoreId == RequiredStoreId))
            {
                return Ok(AppResponse<bool>.Fail("Không tìm thấy bản ghi chấm công"));
            }

            if (await DenyAttendanceScopeAsync(attendance) is { } denied)
            {
                return StatusCode(403, AppResponse<bool>.Fail(denied));
            }

            attendance.AttendanceTime = request.AttendanceTime;
            
            // Auto-calculate AttendanceState based on the order of attendances in the day
            // Odd = Check-in (0), Even = Check-out (1)
            var dateOnly = request.AttendanceTime.Date;
            var employeeId = attendance.EmployeeId;
            
            // Get all attendances for this employee on this date, sorted by time
            var dailyAttendances = await attendanceRepository
                .GetAllAsync(a => a.EmployeeId == employeeId && 
                               a.AttendanceTime.Date == dateOnly &&
                               a.Id != id);
            
            var sortedAttendances = dailyAttendances
                .OrderBy(a => a.AttendanceTime)
                .ToList();
            
            // Find the position of this attendance in the timeline
            int position = sortedAttendances.Count(a => a.AttendanceTime < request.AttendanceTime) + 1;
            
            // Odd position = Check-in (0), Even position = Check-out (1)
            attendance.AttendanceState = (position % 2 == 1) ? AttendanceStates.CheckIn : AttendanceStates.CheckOut;

            await attendanceRepository.UpdateAsync(attendance);

            return Ok(AppResponse<bool>.Success(true));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Update attendance {Id} failed", id);
            return Ok(AppResponse<bool>.Fail(UserErrorText.For(ex, "Máy chủ chưa sửa được lần chấm công này. Tải lại bảng chấm công rồi thử lại.")));
        }
    }

    /// <summary>
    /// Delete an attendance record
    /// </summary>
    [HttpDelete("{id}")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteAttendance(Guid id)
    {
        try
        {
            var attendance = await attendanceRepository.GetByIdAsync(id);
            // Attendance không có StoreId — thuộc cửa hàng qua máy chấm công; id của cửa hàng khác coi như không có.
            if (attendance == null || !await dbContext.Devices.AsNoTracking()
                    .AnyAsync(d => d.Id == attendance.DeviceId && d.StoreId == RequiredStoreId))
            {
                return Ok(AppResponse<bool>.Fail("Không tìm thấy bản ghi chấm công"));
            }

            if (await DenyAttendanceScopeAsync(attendance) is { } denied)
            {
                return StatusCode(403, AppResponse<bool>.Fail(denied));
            }

            await attendanceDeletePreparer.PrepareForDeleteAsync(id);
            await attendanceRepository.DeleteAsync(attendance);
            AttendanceBulkDeleteGuard.SuppressAutoSync(
                new[] { attendance.DeviceId },
                TimeSpan.FromMinutes(20));

            return Ok(AppResponse<bool>.Success(true));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Delete attendance {Id} failed", id);
            return Ok(AppResponse<bool>.Fail(UserErrorText.For(ex, "Máy chủ chưa xóa được lần chấm công này. Tải lại bảng chấm công rồi thử lại.")));
        }
    }

    /// <summary>
    /// Phạm vi xem nhật ký chấm công theo DeviceUser — không lọc theo PIN vì PIN trùng giữa các máy / chi nhánh.
    /// null = cả cửa hàng (Admin / Kế toán); NV = của mình; QL = mình + cấp dưới; vai trò tùy chỉnh cũng theo
    /// <see cref="AuthenticatedControllerBase.VisibleEmployeeIdsAsync"/> (trước đây rơi về «không lọc»).
    /// </summary>
    private async Task<AttendanceViewScope?> GetAttendanceViewScopeAsync(List<Guid> storeDeviceIds)
    {
        var visible = await ApprovalVisibleEmployeeIdsAsync();
        if (visible == null) return null;

        // Hồ sơ gắn trong token (NV cũ chưa gắn ApplicationUserId) vẫn được xem công của chính mình.
        if (EmployeeId is { } selfEmployeeId) visible.Add(selfEmployeeId);
        if (visible.Count == 0) return new AttendanceViewScope([], []);

        var employeeIds = visible.ToList();
        var deviceUsers = await dbContext.DeviceUsers.AsNoTracking()
            .Where(du => du.EmployeeId != null
                         && employeeIds.Contains(du.EmployeeId.Value)
                         && storeDeviceIds.Contains(du.DeviceId))
            .Select(du => new { du.Id, du.DeviceId, du.Pin })
            .ToListAsync();

        return new AttendanceViewScope(
            deviceUsers.Select(du => du.Id).Distinct().ToList(),
            deviceUsers.Select(du => AttendanceViewScope.DevicePinKey(du.DeviceId, du.Pin)).Distinct().ToList());
    }

    /// <summary>
    /// Lý do chặn sửa / xóa một lần chấm (null = được): Admin / Kế toán cả cửa hàng; còn lại chỉ lần chấm gắn
    /// DeviceUser của NV trong <see cref="AuthenticatedControllerBase.VisibleEmployeeIdsAsync"/>.
    /// </summary>
    private async Task<string?> DenyAttendanceScopeAsync(Attendance attendance)
    {
        var visible = await ApprovalVisibleEmployeeIdsAsync();
        if (visible == null) return null;

        var deviceUserId = attendance.EmployeeId;
        Guid? employeeId = deviceUserId.HasValue
            ? await dbContext.DeviceUsers.AsNoTracking()
                .Where(du => du.Id == deviceUserId.Value)
                .Select(du => du.EmployeeId)
                .FirstOrDefaultAsync()
            : null;

        // Phạm vi luôn gồm chính mình: quản lý dời giờ ra của mình 17:00 → 21:00 = 4 giờ tăng ca không ai duyệt.
        // Chặn như khi tạo công (không tự thêm / sửa / xóa công của mình).
        if (employeeId.HasValue && employeeId == EmployeeId)
            return "Không tự sửa / xóa chấm công của chính mình — nhờ quản lý khác hoặc gửi yêu cầu bổ sung công";
        return employeeId.HasValue && visible.Contains(employeeId.Value)
            ? null
            : "Bạn không có quyền sửa / xóa chấm công của nhân viên ngoài phạm vi quản lý";
    }

    /// <summary>
    /// Dọn bản ghi chấm công trùng (cùng DeviceId + PIN + AttendanceTime), giữ bản CreatedAt sớm nhất.
    /// </summary>
    [HttpPost("dedupe-duplicates")]
    [RequireModulePermission("Attendance", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<DedupeAttendancesResult>>> DedupeDuplicateAttendances(
        CancellationToken cancellationToken)
    {
        try
        {
            // CHỈ máy của cửa hàng đang đăng nhập — trước đây câu DELETE quét AttendanceLogs của mọi cửa hàng.
            var storeId = RequiredStoreId;
            const string sql = """
                DELETE FROM "AttendanceLogs" a
                WHERE a."Id" IN (
                    SELECT al."Id"
                    FROM (
                        SELECT "Id",
                               ROW_NUMBER() OVER (
                                   PARTITION BY "DeviceId", "PIN", "AttendanceTime"
                                   ORDER BY "CreatedAt" ASC, "Id" ASC
                               ) AS rn
                        FROM "AttendanceLogs"
                        WHERE "DeviceId" IN (SELECT "Id" FROM "Devices" WHERE "StoreId" = {0})
                    ) al
                    WHERE al.rn > 1
                );
                """;

            var deleted = await dbContext.Database.ExecuteSqlRawAsync(sql, [storeId], cancellationToken);
            logger.LogWarning(
                "DedupeDuplicateAttendances by user {UserId}: removed {Count} duplicate rows",
                CurrentUserId, deleted);

            return Ok(AppResponse<DedupeAttendancesResult>.Success(new DedupeAttendancesResult(deleted)));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Dedupe duplicate attendances failed");
            return Ok(AppResponse<DedupeAttendancesResult>.Fail(UserErrorText.For(ex, "Máy chủ chưa dọn xong lần chấm công bị lặp. Tải lại bảng chấm công rồi chạy lại.")));
        }
    }
}

public record DedupeAttendancesResult(int DeletedCount);

public class CreateManualAttendanceRequest
{
    public Guid EmployeeId { get; set; }
    public Guid? DeviceId { get; set; }
    public DateTime PunchTime { get; set; }
    public int VerifyType { get; set; } = 100;
    public string? Note { get; set; }
    public bool IsManual { get; set; } = true;
}

public class ImportAttendancesRequest
{
    public List<ImportAttendanceRecord> Records { get; set; } = [];
}

public class ImportAttendanceRecord
{
    public string? EmployeeCode { get; set; }
    public DateTime PunchTime { get; set; }
    public string? Note { get; set; }
    public int VerifyType { get; set; } = 100;
    public bool IsManual { get; set; } = true;
}

public class UpdateAttendanceRequest
{
    public DateTime AttendanceTime { get; set; }
    // AttendanceState is auto-calculated based on order of attendances in the day
    // Odd position = Check-in (0), Even position = Check-out (1)
}

public class GetMonthlyAttendanceSummaryRequest
{
    public List<Guid> EmployeeIds { get; set; } = [];
}

public class SyncAttendancesFromDeviceRequest
{
    public DateTime? FromTime { get; set; }
    public DateTime? ToTime { get; set; }
}

public class BulkDeleteAttendancesRequest
{
    public DateTime? FromDate { get; set; }
    public DateTime? ToDate { get; set; }
    public bool DeleteAll { get; set; }
    public List<Guid>? EmployeeIds { get; set; }
    public List<Guid>? BranchIds { get; set; }
    public List<Guid>? DeviceIds { get; set; }
    /// <summary>Nhân viên đã đăng ký trên máy chấm công (DeviceUser) — xóa đúng theo máy + PIN.</summary>
    public List<Guid>? DeviceUserIds { get; set; }
}

public record BulkDeleteAttendancesResult(int DeletedCount);
