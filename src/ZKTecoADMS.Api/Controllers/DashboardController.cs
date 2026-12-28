using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Api.Models.Responses;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Dashboard;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.Dashboard.GetManagerDashboard;
using ZKTecoADMS.Application.Queries.Dashboard.GetEmployeeDashboard;
using ZKTecoADMS.Application.Queries.Dashboard.GetTodayShift;
using ZKTecoADMS.Application.Queries.Dashboard.GetNextShift;
using ZKTecoADMS.Application.Queries.Dashboard.GetCurrentAttendance;
using ZKTecoADMS.Application.Queries.Dashboard.GetAttendanceStats;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class DashboardController(
    IMediator mediator,
    ILogger<DashboardController> logger,
    ZKTecoDbContext dbContext
) : AuthenticatedControllerBase
{
    /// <summary>
    /// Get manager dashboard with core information
    /// </summary>
    /// <param name="date">Date for the dashboard data (optional, defaults to today)</param>
    /// <returns>Dashboard data with employees on leave, absent, late, and attendance rate</returns>
    [HttpGet("manager")]
    // Kế toán có quyền Tổng quan cũng xem được số chuyên cần (trước đây 403 → phần nhân sự trống).
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<ManagerDashboardDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    [ProducesResponseType(StatusCodes.Status403Forbidden)]
    public async Task<ActionResult<AppResponse<ManagerDashboardDto>>> GetManagerDashboard(
        [FromQuery] DateTime? date = null)
    {
        try
        {
            // Default to VN-local today (server may run in UTC — DateTime.Today would be wrong).
            var targetDate = date?.Date ?? DateTime.UtcNow.AddHours(7).Date;

            var query = new GetManagerDashboardQuery(
                CurrentUserId,
                targetDate,
                CurrentUserRole,
                CurrentStoreId
            );

            var result = await mediator.Send(query);

            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving manager dashboard data");
            return StatusCode(500, AppResponse<ManagerDashboardDto>.Fail("An error occurred while retrieving manager dashboard data"));
        }
    }

    // Employee Dashboard Endpoints

    /// <summary>
    /// Get complete employee dashboard data
    /// </summary>
    /// <param name="period">Period for attendance stats (week, month, year)</param>
    [HttpGet("employee")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<EmployeeDashboardDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<EmployeeDashboardDto>>> GetEmployeeDashboard([FromQuery] string period = "week")
    {
        try
        {
            var query = new GetEmployeeDashboardQuery(CurrentUserId, period);
            var result = await mediator.Send(query);
            if (result is { IsSuccess: true, Data: { } dashboard } && await MyStatsAsync(period) is { } stats)
                dashboard.AttendanceStats = stats;
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving employee dashboard");
            return StatusCode(500, AppResponse<EmployeeDashboardDto>.Fail("An error occurred while retrieving employee dashboard"));
        }
    }

    /// <summary>
    /// Get Current Shift information
    /// </summary>
    [HttpGet("shifts/today")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<ShiftInfoDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<ShiftInfoDto>>> GetTodayShift()
    {
        try
        {
            var query = new GetTodayShiftQuery(CurrentUserId);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving Current Shift");
            return StatusCode(500, AppResponse<ShiftInfoDto>.Fail("An error occurred while retrieving Current Shift"));
        }
    }

    /// <summary>
    /// Get next upcoming shift
    /// </summary>
    [HttpGet("shifts/next")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<ShiftInfoDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<ShiftInfoDto>>> GetNextShift()
    {
        try
        {
            var query = new GetNextShiftQuery(CurrentUserId);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving next shift");
            return StatusCode(500, AppResponse<ShiftInfoDto>.Fail("An error occurred while retrieving next shift"));
        }
    }

    /// <summary>
    /// Get current day attendance status
    /// </summary>
    [HttpGet("attendance/current")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<AttendanceInfoDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<AttendanceInfoDto>>> GetCurrentAttendance()
    {
        try
        {
            var query = new GetCurrentAttendanceQuery(CurrentUserId);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving current attendance");
            return StatusCode(500, AppResponse<AttendanceInfoDto>.Fail("An error occurred while retrieving current attendance"));
        }
    }

    /// <summary>
    /// Get attendance statistics for a period
    /// </summary>
    /// <param name="period">Period for stats (week, month, year)</param>
    [HttpGet("attendance/stats")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<AttendanceStatsDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<AttendanceStatsDto>>> GetAttendanceStats([FromQuery] string period = "week")
    {
        try
        {
            if (await MyStatsAsync(period) is { } stats) return Ok(AppResponse<AttendanceStatsDto>.Success(stats));
            var query = new GetAttendanceStatsQuery(CurrentUserId, period);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving attendance stats");
            return StatusCode(500, AppResponse<AttendanceStatsDto>.Fail("An error occurred while retrieving attendance stats"));
        }
    }

    /// <summary>Chuyên cần của chính người đang đăng nhập; null = tài khoản không gắn hồ sơ nhân viên.</summary>
    private async Task<AttendanceStatsDto?> MyStatsAsync(string period)
    {
        if (CurrentStoreId is not Guid storeId) return null;
        var employeeId = await dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.ApplicationUserId == CurrentUserId && e.Deleted == null)
            .Select(e => (Guid?)e.Id).FirstOrDefaultAsync();
        return employeeId is Guid id
            ? await OverviewAttendanceBuilder.StatsForAsync(dbContext, storeId, id, VnTimeHelper.NowVn(), period)
            : null;
    }

    /// <summary>
    /// Get attendance trends for the last N days
    /// </summary>
    [HttpGet("attendance-trends")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    public async Task<IActionResult> GetAttendanceTrends(
        [FromQuery] int days = 30,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        try
        {
            var storeId = RequiredStoreId;
            days = Math.Clamp(days, 1, 90);

            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null);
            // Chi nhánh đang xem (như số bán hàng ở Tổng quan): ?branchId= hoặc chi nhánh lọc của request,
            // và chỉ chi nhánh người xem được phép.
            var bctx = HttpContext.BranchContext();
            branchId ??= bctx?.StoreUsesBranches == true ? bctx.FilterBranchId : null;
            employeesQuery = await BranchQueryHelper.ApplyBranchFilterAsync(
                employeesQuery, dbContext, storeId, branchId, includeChildBranches);
            if (bctx is { StoreUsesBranches: true, AllowedBranchIds: { } allowedBranches })
            {
                var allowedList = allowedBranches.ToList();
                var hqForScope = bctx.HeadquarterBranchId ?? Guid.Empty;
                employeesQuery = employeesQuery.Where(e => allowedList.Contains(e.BranchId ?? hqForScope));
            }
            // Quản lý / Trưởng phòng: mình + cấp dưới, như các báo cáo công (Admin / Giám đốc / Kế toán: cả cửa hàng).
            // Trước đây Tổng quan hiện chuyên cần cả cửa hàng, bấm sang báo cáo lại chỉ có người mình quản lý.
            if (await ApprovalVisibleEmployeeIdsAsync() is { } visible)
                employeesQuery = employeesQuery.Where(e => visible.Contains(e.Id));

            if (await DepartmentHeadEmployeeIdsAsync() is { } dept)
                employeesQuery = employeesQuery.Where(e => dept.Contains(e.Id));

            var trends = await OverviewAttendanceBuilder.BuildAsync(
                dbContext, storeId, employeesQuery, VnTimeHelper.NowVn(), days);
            return Ok(AppResponse<object>.Success(trends));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error getting attendance trends");
            return StatusCode(500, AppResponse<object>.Fail("Error getting attendance trends"));
        }
    }
}
