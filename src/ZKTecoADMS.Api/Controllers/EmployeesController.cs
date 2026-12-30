using ClosedXML.Excel;
using MediatR;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Commands.Employees.CreateEmployee;
using ZKTecoADMS.Application.Commands.Employees.UpdateEmployee;
using ZKTecoADMS.Application.Commands.Employees.DeleteEmployee;
using ZKTecoADMS.Application.Queries.Employees.GetEmployees;
using ZKTecoADMS.Application.Queries.Employees.GetEmployeeById;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Employees;
using Mapster;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class EmployeesController(
    IMediator mediator,
    IDataScopeService dataScopeService,
    ZKTecoDbContext dbContext,
    IEmployeeDeleteGuard employeeDeleteGuard,
    ILogger<EmployeesController> logger) : AuthenticatedControllerBase
{
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Employee", ModulePermissionAction.View)]
    public async Task<IActionResult> GetEmployees(
        [FromQuery] PaginationRequest request,
        [FromQuery] string? searchTerm,
        [FromQuery] string? employmentType,
        [FromQuery] string? workStatus,
        [FromQuery] Guid? branchId,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] bool excludeResigned = false,
        // NV đã xóa khỏi hồ sơ: mặc định ẩn; «only» = xem để khôi phục; «all» = tính lại lương kỳ cũ.
        [FromQuery] string? archived = null,
        // Báo cáo công: chỉ người mà quản lý được xem công (mình + cấp dưới). Danh sách theo chi nhánh rộng hơn → người
        // ngoài phạm vi không có lượt chấm trong báo cáo và bị đếm «vắng» cả kỳ.
        [FromQuery] bool attendanceScope = false)
    {
        // Admin: tất cả. Manager: phạm vi quản lý. Employee: chỉ hồ sơ của mình.
        List<Guid>? subordinateIds = null;
        if (!SeesWholeStore)
        {
            if (IsEmployee && !IsManager)
            {
                subordinateIds = EmployeeId.HasValue ? [EmployeeId.Value] : [];
            }
            else
            {
                subordinateIds = await dataScopeService.GetSubordinateEmployeeIdsAsync(CurrentUserId, RequiredStoreId);
                // Quản lý chi nhánh thấy cả nhân viên thuộc chi nhánh mình được phép (không cần là cấp dưới trực tiếp).
                subordinateIds = subordinateIds.Union(await BranchEmployeeIdsAsync()).ToList();
                if (EmployeeId is Guid me && !subordinateIds.Contains(me)) subordinateIds.Add(me);
                if (attendanceScope && await ApprovalVisibleEmployeeIdsAsync() is { } seen)
                    subordinateIds = subordinateIds.Where(seen.Contains).ToList();
            }
        }

        List<Guid>? branchIds = null;
        var includeUnassigned = true;
        if (branchId.HasValue)
        {
            var set = await BranchQueryHelper.GetBranchIdsIncludingChildrenAsync(
                dbContext, RequiredStoreId, branchId.Value, includeChildBranches);
            branchIds = set.ToList();
            // NV chưa gán chi nhánh thuộc trụ sở — trước đây hiện ở mọi chi nhánh khi lọc.
            var hq = await BranchQueryHelper.HeadquarterIdAsync(dbContext, RequiredStoreId);
            includeUnassigned = hq.HasValue && branchIds.Contains(hq.Value);
        }

        var query = new GetEmployeesQuery
        {
            StoreId = RequiredStoreId,
            PaginationRequest = request,
            SearchTerm = searchTerm,
            EmploymentType = employmentType,
            WorkStatus = workStatus,
            ManagerId = CurrentUserId,
            SubordinateEmployeeIds = subordinateIds,
            BranchId = branchId,
            BranchIds = branchIds,
            IncludeUnassigned = includeUnassigned,
            ExcludeResigned = excludeResigned,
            Archived = archived,
        };
        
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>
    /// Get current user's own employee profile
    /// </summary>
    [HttpGet("me")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    public async Task<IActionResult> GetMyEmployee()
    {
        var employeeId = EmployeeId;
        if (!employeeId.HasValue)
        {
            return Ok(AppResponse<EmployeeDto>.Error("Tài khoản chưa liên kết với nhân viên"));
        }
        var result = await mediator.Send(new GetEmployeeByIdQuery { StoreId = RequiredStoreId, Id = employeeId.Value });
        return Ok(result);
    }

    /// <summary>
    /// Birthday list for the whole company (toàn store, KHÔNG bị giới hạn
    /// theo phân quyền phòng ban). Trả về dữ liệu nhẹ để dashboard hiển thị
    /// "Sinh nhật hôm nay" và "Sinh nhật trong tháng".
    /// </summary>
    [HttpGet("birthdays")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    public async Task<IActionResult> GetBirthdays()
    {
        var items = await dbContext.Employees
            .AsNoTracking()
            .Where(e => e.StoreId == RequiredStoreId
                && e.DateOfBirth != null
                && e.ResignationDate == null)
            .Select(e => new
            {
                id = e.Id,
                employeeCode = e.EmployeeCode,
                firstName = e.FirstName,
                lastName = e.LastName,
                department = e.Department,
                departmentId = e.DepartmentId,
                dateOfBirth = e.DateOfBirth,
                photoUrl = e.PhotoUrl,
            })
            .ToListAsync();
        return Ok(AppResponse<object>.Success(items));
    }

    [HttpGet("expiring-contracts")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    public async Task<IActionResult> GetExpiringContracts([FromQuery] int daysAhead = 30)
    {
        // Hạn hợp đồng là thông tin nhân sự — nhân viên thường không xem của người khác.
        if (!IsManager && !IsAccountant)
            return Ok(AppResponse<object>.Success(new { expiring = Array.Empty<object>(), expired = Array.Empty<object>() }));
        var today = DateTime.UtcNow.Date;
        var futureDate = today.AddDays(daysAhead);
        // QL / Trưởng phòng: chỉ hợp đồng của mình + cấp dưới (luật hồ sơ nhân sự); Admin / Kế toán cả cửa hàng.
        var visible = (await VisibleEmployeeIdsAsync())?.ToList();
        var items = await dbContext.Employees
            .AsNoTracking()
            .Where(e => e.StoreId == RequiredStoreId
                && e.ResignationDate == null
                && e.ContractEndDate.HasValue
                && (visible == null || visible.Contains(e.Id)))
            .OrderBy(e => e.ContractEndDate)
            .Select(e => new
            {
                id = e.Id,
                employeeCode = e.EmployeeCode,
                firstName = e.FirstName,
                lastName = e.LastName,
                department = e.Department,
                departmentId = e.DepartmentId,
                photoUrl = e.PhotoUrl,
                contractEndDate = e.ContractEndDate,
                daysUntilExpiry = (int)(e.ContractEndDate!.Value.Date - today).TotalDays,
            })
            .ToListAsync();
        // Split: expiring (within daysAhead) vs already expired
        var expiring = items.Where(x => x.daysUntilExpiry >= 0 && x.daysUntilExpiry <= daysAhead).ToList();
        var expired  = items.Where(x => x.daysUntilExpiry < 0).ToList();
        return Ok(AppResponse<object>.Success(new { expiring, expired }));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("Employee", ModulePermissionAction.View)]
    public async Task<IActionResult> GetEmployeeById(Guid id)
    {
        // Quản lý chỉ xem hồ sơ trong phạm vi mình quản lý (cùng phạm vi với danh sách nhân viên); hồ sơ của chính mình luôn xem được.
        if (!SeesWholeStore && id != EmployeeId && !await CanAccessEmployeeAsync(id))
            return Ok(AppResponse<bool>.Error("Nhân viên này không thuộc phạm vi bạn quản lý"));
        var result = await mediator.Send(new GetEmployeeByIdQuery { StoreId = RequiredStoreId, Id = id });
        return Ok(result);
    }

    [HttpPost("delete-eligibility")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Delete)]
    public async Task<IActionResult> GetDeleteEligibility([FromBody] EmployeeDeleteEligibilityRequest request)
    {
        var ids = (request.EmployeeIds ?? [])
            .Where(id => id != Guid.Empty)
            .Distinct()
            .Take(200)
            .ToList();

        var evaluations = await employeeDeleteGuard.EvaluateBatchAsync(ids);
        // NV đã nghỉ việc còn dữ liệu: vẫn «xóa» được = xóa khỏi hồ sơ, giữ lịch sử (xem DeleteEmployee).
        var storeId = RequiredStoreId;
        var resigned = (await dbContext.Employees.AsNoTracking()
                .Where(e => e.StoreId == storeId && ids.Contains(e.Id) && e.WorkStatus == EmployeeWorkStatus.Resigned)
                .Select(e => e.Id).ToListAsync())
            .ToHashSet();
        var payload = evaluations.ToDictionary(
            kvp => kvp.Key.ToString(),
            kvp => kvp.Value.CanDelete || !resigned.Contains(kvp.Key)
                ? new { canDelete = kvp.Value.CanDelete, message = kvp.Value.BlockedReason, archiveOnly = false }
                : new { canDelete = true, message = (string?)ArchiveNote, archiveOnly = true });

        return Ok(AppResponse<object>.Success(payload));
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Create)]
    public async Task<IActionResult> CreateEmployee([FromBody] CreateEmployeeRequest request)
    {
        try
        {
            if (await DenyCreateInBranchAsync(request.BranchId) is { } denyCreate)
                return Ok(AppResponse<Guid>.Error(denyCreate));

            var command = request.Adapt<CreateEmployeeCommand>();
            command.StoreId = RequiredStoreId;
            command.ManagerId = CurrentUserId;

            var result = await mediator.Send(command);
            return Ok(result);
        }
        catch (Microsoft.EntityFrameworkCore.DbUpdateException dbEx)
        {
            var innerMsg = dbEx.InnerException?.Message ?? dbEx.Message;
            if (innerMsg.Contains("IX_Employees_", StringComparison.OrdinalIgnoreCase)
                || innerMsg.Contains("duplicate key", StringComparison.OrdinalIgnoreCase))
            {
                if (innerMsg.Contains("CompanyEmail", StringComparison.OrdinalIgnoreCase))
                {
                    return Ok(AppResponse<Guid>.Error(
                        "Email cong ty da ton tai. Vui long nhap email khac."));
                }
                if (innerMsg.Contains("EmployeeCode", StringComparison.OrdinalIgnoreCase))
                {
                    return Ok(AppResponse<Guid>.Error(
                        "Ma nhan vien da ton tai trong cua hang."));
                }
                return Ok(AppResponse<Guid>.Error(
                    "Ma nhan vien hoac email cong ty da ton tai."));
            }
            return Ok(AppResponse<Guid>.Error($"Loi luu du lieu: {innerMsg}"));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Create employee failed for store {StoreId}", CurrentStoreId);
            return Ok(AppResponse<Guid>.Error(UserErrorText.For(ex, "Máy chủ chưa thêm xong nhân viên. Tải lại danh sách, chưa thấy người này thì thêm lại.")));
        }
    }

    [HttpPut("{id:guid}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Edit)]
    public async Task<IActionResult> UpdateEmployee(Guid id, [FromBody] UpdateEmployeeCommand command)
    {
        var deny = await DenyOutOfScopeAsync(id, BranchAction.Edit, command.BranchId);
        if (deny != null) return Ok(AppResponse<bool>.Error(deny));
        command.StoreId = RequiredStoreId;
        command.Id = id;
        var before = await dbContext.Employees.AsNoTracking()
            .Where(e => e.Id == id && e.StoreId == command.StoreId)
            .Select(e => new { e.WorkStatus, e.ApplicationUserId })
            .FirstOrDefaultAsync();
        var result = await mediator.Send(command);
        // Chuyển sang «Đã nghỉ việc» (ngày nghỉ đã tới): khóa tài khoản đăng nhập — trước đây chỉ khóa khi xóa khỏi hồ
        // sơ, quản lý / thu ngân đã nghỉ vẫn đăng nhập, làm mới phiên được với đủ quyền cũ.
        var resignedNow = command.WorkStatus == EmployeeWorkStatus.Resigned
                          && before is { } b && b.WorkStatus != EmployeeWorkStatus.Resigned
                          && (command.ResignationDate == null
                              || command.ResignationDate.Value.Date <= ZKTecoADMS.Application.Helpers.VnTimeHelper.NowVn().Date);
        if (resignedNow && result.IsSuccess && before!.ApplicationUserId is Guid lockUid)
            await LockResignedAccountAsync(lockUid, command.StoreId);
        return Ok(result);
    }

    [HttpDelete("{id:guid}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Delete)]
    public async Task<IActionResult> DeleteEmployee(Guid id)
    {
        var deny = await DenyOutOfScopeAsync(id, BranchAction.Delete, null);
        if (deny != null) return Ok(AppResponse<bool>.Error(deny));

        // NV đã nghỉ việc còn phiếu lương / chấm công / lịch ca…: không xóa hẳn (mất chứng từ phải lưu giữ, chấm công
        // xóa dây chuyền) mà xóa khỏi hồ sơ nhân sự — trước đây báo «nên chuyển sang Đã nghỉ việc» dù NV đã nghỉ.
        var storeId = RequiredStoreId;
        var emp = await dbContext.Employees.AsNoTracking()
            .Where(e => e.Id == id && e.StoreId == storeId)
            .Select(e => new { e.WorkStatus, e.ApplicationUserId, e.ArchivedAt })
            .FirstOrDefaultAsync();
        if (emp is { WorkStatus: EmployeeWorkStatus.Resigned }
            && !(await employeeDeleteGuard.EvaluateAsync(id)).CanDelete)
        {
            if (emp.ArchivedAt == null)
            {
                var now = DateTime.UtcNow;
                var by = CurrentUserEmail;
                await dbContext.Employees.Where(e => e.Id == id && e.StoreId == storeId)
                    .ExecuteUpdateAsync(s => s.SetProperty(e => e.ArchivedAt, now).SetProperty(e => e.ArchivedBy, by));
                if (emp.ApplicationUserId is Guid uid) await LockResignedAccountAsync(uid, storeId);
            }
            return Ok(AppResponse<bool>.Success(true));
        }

        var result = await mediator.Send(new DeleteEmployeeCommand { StoreId = storeId, Id = id });
        // Xóa hồ sơ: tài khoản gắn hồ sơ đó không còn ai quản — khóa luôn (trước đây vẫn đăng nhập được).
        if (result.IsSuccess && emp?.ApplicationUserId is Guid delUid)
            await LockResignedAccountAsync(delUid, storeId);
        return Ok(result);
    }

    private const string ArchiveNote =
        "Nhân viên đã nghỉ việc: xóa khỏi hồ sơ nhân sự, vẫn giữ phiếu lương, chấm công và lịch sử (khôi phục được).";

    /// <summary>Khôi phục NV đã xóa khỏi hồ sơ (tài khoản đăng nhập vẫn khóa — mở lại ở màn Tài khoản nếu cần).</summary>
    [HttpPost("{id:guid}/restore")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Edit)]
    public async Task<IActionResult> RestoreEmployee(Guid id)
    {
        var deny = await DenyOutOfScopeAsync(id, BranchAction.Edit, null);
        if (deny != null) return Ok(AppResponse<bool>.Error(deny));
        var storeId = RequiredStoreId;
        var n = await dbContext.Employees.Where(e => e.Id == id && e.StoreId == storeId && e.ArchivedAt != null)
            .ExecuteUpdateAsync(s => s.SetProperty(e => e.ArchivedAt, (DateTime?)null).SetProperty(e => e.ArchivedBy, (string?)null));
        return Ok(n > 0 ? AppResponse<bool>.Success(true) : AppResponse<bool>.Error("Không tìm thấy nhân viên"));
    }

    /// <summary>
    /// Khóa tài khoản đăng nhập của NV nghỉ việc vừa xóa khỏi hồ sơ (trả lại suất tài khoản của gói, chặn đăng nhập /
    /// làm mới phiên ngay). Chỉ tài khoản thuộc cửa hàng này và không phải chủ / quản trị.
    /// </summary>
    private async Task LockResignedAccountAsync(Guid userId, Guid storeId)
    {
        var user = await dbContext.Users.AsNoTracking()
            .Where(u => u.Id == userId && u.StoreId == storeId)
            .Select(u => new { u.Id, u.Role })
            .FirstOrDefaultAsync();
        string[] keep = [nameof(Roles.SuperAdmin), nameof(Roles.Admin), nameof(Roles.Agent)];
        if (user == null || keep.Contains(user.Role)) return;
        await dbContext.Users.Where(u => u.Id == userId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(u => u.IsActive, false)
                .SetProperty(u => u.LockoutEnabled, true)
                .SetProperty(u => u.LockoutEnd, DateTimeOffset.UtcNow.AddYears(100))
                .SetProperty(u => u.SecurityStamp, Guid.NewGuid().ToString()));
        await dbContext.UserRefreshTokens.Where(rt => rt.ApplicationUserId == userId).ExecuteDeleteAsync();
        await ZKTecoADMS.Api.Services.DeviceTokenRegistry.RemoveUserAsync(dbContext, userId);
        ZKTecoADMS.Infrastructure.Services.Auth.AuthSessionCache.Evict(
            HttpContext.RequestServices.GetService<Microsoft.Extensions.Caching.Memory.IMemoryCache>(), userId);
    }

    /// <summary>
    /// Quản lý (không phải chủ / quản trị) chỉ sửa / xóa NV trong phạm vi mình quản lý và
    /// phải có cờ Sửa / Xóa của chi nhánh (nếu quyền đến từ phân quyền chi nhánh).
    /// Chuyển NV sang chi nhánh khác cần quyền Tạo ở chi nhánh đích.
    /// </summary>
    /// <summary>Nhân viên thuộc chi nhánh người xem được phép (chưa gán chi nhánh = trụ sở). Rỗng nếu không bị giới hạn chi nhánh.</summary>
    private async Task<List<Guid>> BranchEmployeeIdsAsync()
    {
        if (!IsManager || IsDepartmentHead || HttpContext.BranchContext() is not { StoreUsesBranches: true, AllowedBranchIds: { } allowed } bctx)
            return [];
        var list = allowed.ToList();
        var hq = bctx.HeadquarterBranchId ?? Guid.Empty;
        return await dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == RequiredStoreId && e.Deleted == null && list.Contains(e.BranchId ?? hq))
            .Select(e => e.Id).ToListAsync();
    }

    private async Task<bool> CanAccessEmployeeAsync(Guid employeeId) =>
        await dataScopeService.CanAccessEmployeeDataAsync(CurrentUserId, employeeId, RequiredStoreId)
        || (await BranchEmployeeIdsAsync()).Contains(employeeId);

    /// <summary>Thêm nhân viên vào chi nhánh (null = trụ sở): cần quyền Tạo ở chi nhánh và chi nhánh nằm trong phạm vi.</summary>
    private async Task<string?> DenyCreateInBranchAsync(Guid? branchId)
    {
        if (IsAdmin) return null;
        if (!await dataScopeService.CanActOnBranchAsync(CurrentUserId, RequiredStoreId, branchId, BranchAction.Create))
            return "Bạn không có quyền thêm nhân viên vào chi nhánh này";
        // Người bị giới hạn chi nhánh chỉ thêm nhân viên vào chi nhánh mình được phép (không gán = trụ sở).
        if (HttpContext.BranchContext() is { StoreUsesBranches: true, AllowedBranchIds: { } allowedBranches } bctx)
        {
            var target = branchId ?? bctx.HeadquarterBranchId;
            if (target == null || !allowedBranches.Contains(target.Value))
                return "Bạn chỉ được thêm nhân viên vào chi nhánh mình quản lý";
        }
        return null;
    }

    private async Task<string?> DenyOutOfScopeAsync(Guid employeeId, BranchAction action, Guid? newBranchId)
    {
        if (IsAdmin) return null;
        var storeId = RequiredStoreId;
        if (!await CanAccessEmployeeAsync(employeeId))
            return "Nhân viên này không thuộc phạm vi bạn quản lý";
        var curBranch = await dbContext.Employees.AsNoTracking()
            .Where(e => e.Id == employeeId && e.StoreId == storeId)
            .Select(e => e.BranchId)
            .FirstOrDefaultAsync();
        if (!await dataScopeService.CanActOnBranchAsync(CurrentUserId, storeId, curBranch, action))
            return action == BranchAction.Delete
                ? "Bạn không có quyền xóa nhân viên của chi nhánh này"
                : "Bạn không có quyền sửa nhân viên của chi nhánh này";
        if (action == BranchAction.Edit && newBranchId != null && newBranchId != curBranch &&
            !await dataScopeService.CanActOnBranchAsync(CurrentUserId, storeId, newBranchId, BranchAction.Create))
            return "Bạn không có quyền chuyển nhân viên sang chi nhánh đó";
        // Người bị giới hạn chi nhánh không chuyển nhân viên sang chi nhánh ngoài phạm vi (bỏ chi nhánh = về trụ sở).
        // CanActOnBranchAsync trả true khi không có dòng phân quyền nào và bỏ qua khi chi nhánh mới = null.
        if (action == BranchAction.Edit
            && HttpContext.BranchContext() is { StoreUsesBranches: true, AllowedBranchIds: { } allowed } bctx)
        {
            var hq = bctx.HeadquarterBranchId;
            var target = newBranchId ?? hq;
            if (target != (curBranch ?? hq) && (target == null || !allowed.Contains(target.Value)))
                return "Bạn chỉ được chuyển nhân viên sang chi nhánh mình quản lý";
        }
        return null;
    }

    // ─── Export Excel ────────────────────────────────────────────────────────
    [HttpGet("export/excel")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportEmployeesExcel()
    {
        try
        {
            var query = new GetEmployeesQuery
            {
                StoreId = RequiredStoreId,
                ManagerId = CurrentUserId,
                SubordinateEmployeeIds = SeesWholeStore ? null : await dataScopeService.GetSubordinateEmployeeIdsAsync(CurrentUserId, RequiredStoreId),
                PaginationRequest = new PaginationRequest { PageNumber = 1, PageSize = 10000 }
            };
            var result = await mediator.Send(query);
            var employees = (result.Data?.Items ?? []).ToList();

            using var workbook = new XLWorkbook();
            var ws = workbook.Worksheets.Add("Nhân viên");

            var headers = new[]
            {
                "STT", "Mã NV", "Họ và tên", "Giới tính", "Ngày sinh",
                "CCCD/CMND", "Quê quán", "Trình độ học vấn",
                "Số điện thoại", "Email công ty",
                "Phòng ban", "Chức vụ", "Loại HĐ", "Ngày vào làm",
                "Trạng thái", "Ngân hàng", "Số tài khoản"
            };

            var meta = ReportExcelMeta.FromUser(
                User, "DANH SÁCH NHÂN VIÊN", null, null,
                new[] { $"Tổng nhân viên: {employees.Count}" }, employees.Count);
            var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
            ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

            int row = dataStartRow;
            int stt = 1;
            foreach (var e in employees)
            {
                ws.Cell(row, 1).Value = stt++;
                ws.Cell(row, 2).Value = e.EmployeeCode;
                ws.Cell(row, 3).Value = e.FullName;
                ws.Cell(row, 4).Value = e.Gender ?? "";
                ws.Cell(row, 5).Value = e.DateOfBirth?.ToString("dd/MM/yyyy") ?? "";
                ws.Cell(row, 6).Value = e.NationalIdNumber ?? "";
                ws.Cell(row, 7).Value = e.Hometown ?? "";
                ws.Cell(row, 8).Value = e.EducationLevel ?? "";
                ws.Cell(row, 9).Value = e.PhoneNumber ?? "";
                ws.Cell(row, 10).Value = e.CompanyEmail ?? "";
                ws.Cell(row, 11).Value = e.Department ?? "";
                ws.Cell(row, 12).Value = e.Position ?? "";
                ws.Cell(row, 13).Value = FormatEmploymentType(e.EmploymentType);
                ws.Cell(row, 14).Value = e.JoinDate?.ToString("dd/MM/yyyy") ?? "";
                ws.Cell(row, 15).Value = FormatWorkStatus(e.WorkStatus);
                ws.Cell(row, 16).Value = e.BankName ?? "";
                ws.Cell(row, 17).Value = e.BankAccountNumber ?? "";

                if (row % 2 == 0)
                    ws.Range(row, 1, row, headers.Length).Style.Fill.SetBackgroundColor(XLColor.FromHtml("#F5F5FF"));

                row++;
            }

            ReportExcelLayout.FinishSheet(ws, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var bytes = stream.ToArray();

            return File(bytes,
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                $"nhan_vien_{DateTime.Now:yyyyMMdd_HHmmss}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Export employees failed for store {StoreId}", CurrentStoreId);
            return BadRequest(new { isSuccess = false, message = UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút.") });
        }
    }

    static string FormatWorkStatus(EmployeeWorkStatus status) => status switch
    {
        EmployeeWorkStatus.Resigned => "Đã nghỉ việc",
        EmployeeWorkStatus.OnLeave => "Nghỉ phép",
        EmployeeWorkStatus.Probation => "Đang thử việc",
        _ => "Đang làm việc",
    };

    static string FormatEmploymentType(EmploymentType type) => type switch
    {
        EmploymentType.Hourly => "Theo giờ",
        _ => "Theo tháng",
    };

    // ─── Import Excel ────────────────────────────────────────────────────────
    [HttpPost("import/excel")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Create)]
    public Task<IActionResult> ImportEmployeesExcel([FromBody] List<CreateEmployeeRequest> records)
        => ImportEmployeesInternalAsync(records);

    /// <summary>Upload file .xlsx — server parse bằng ClosedXML (khớp file Export SBOX).</summary>
    [HttpPost("import/excel/file")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Employee", ModulePermissionAction.Create)]
    [RequestSizeLimit(20_000_000)]
    public async Task<IActionResult> ImportEmployeesExcelFile(IFormFile file)
    {
        if (file == null || file.Length == 0)
            return BadRequest(new { isSuccess = false, message = "Chưa chọn file Excel." });

        List<CreateEmployeeRequest> records;
        try
        {
            await using var stream = file.OpenReadStream();
            records = EmployeeExcelImportParser.Parse(stream);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Read employee Excel failed for store {StoreId}", CurrentStoreId);
            return BadRequest(new { isSuccess = false, message = UserErrorText.For(ex, "Chưa đọc được tệp Excel này. Mở tệp bằng Excel, lưu lại dạng .xlsx rồi tải lên lần nữa.") });
        }

        if (records.Count == 0)
            return BadRequest(new
            {
                isSuccess = false,
                message = "Không tìm thấy dữ liệu hợp lệ. Kiểm tra cột Mã NV, Họ và tên và dòng tiêu đề."
            });

        return await ImportEmployeesInternalAsync(records);
    }

    async Task<IActionResult> ImportEmployeesInternalAsync(List<CreateEmployeeRequest>? records)
    {
        if (records == null || records.Count == 0)
            return BadRequest(new { isSuccess = false, message = "Không có dữ liệu để import." });

        int imported = 0, updated = 0, failed = 0;
        var withDepartment = records.Count(r => !string.IsNullOrWhiteSpace(r.Department));
        var errors = new List<string>();
        var storeId = RequiredStoreId;

        foreach (var (req, idx) in records.Select((r, i) => (r, i + 1)))
        {
            try
            {
                var existing = await dbContext.Employees
                    .AsNoTracking()
                    .FirstOrDefaultAsync(e => e.StoreId == storeId && e.EmployeeCode == req.EmployeeCode);

                if (existing != null)
                {
                    var updateCmd = req.Adapt<UpdateEmployeeCommand>();
                    updateCmd.Id = existing.Id;
                    updateCmd.StoreId = storeId;
                    updateCmd.ManagerId = CurrentUserId;
                    ApplyImportMergeForUpdate(existing, updateCmd, req);
                    // Cùng kiểm tra như sửa tay: không cập nhật nhân viên / chuyển chi nhánh ngoài phạm vi.
                    if (await DenyOutOfScopeAsync(existing.Id, BranchAction.Edit, updateCmd.BranchId) is { } denyRow)
                    {
                        failed++;
                        errors.Add($"Hàng {idx} ({req.EmployeeCode}): {denyRow}");
                        continue;
                    }
                    var updateResult = await mediator.Send(updateCmd);
                    if (updateResult.IsSuccess) updated++;
                    else
                    {
                        failed++;
                        errors.Add($"Hàng {idx} ({req.EmployeeCode}): {updateResult.Message}");
                    }
                }
                else
                {
                    if (await DenyCreateInBranchAsync(req.BranchId) is { } denyNew)
                    {
                        failed++;
                        errors.Add($"Hàng {idx} ({req.EmployeeCode}): {denyNew}");
                        continue;
                    }
                    var command = req.Adapt<CreateEmployeeCommand>();
                    command.StoreId = storeId;
                    command.ManagerId = CurrentUserId;
                    command.WorkStatus = req.ImportWorkStatus ?? EmployeeWorkStatus.Active;
                    var result = await mediator.Send(command);
                    if (result.IsSuccess) imported++;
                    else { failed++; errors.Add($"Hàng {idx} ({req.EmployeeCode}): {result.Message}"); }
                }
            }
            catch (Exception ex)
            {
                if (failed < 20) logger.LogWarning(ex, "Employee import row {Row} failed for store {StoreId}", idx, storeId);
                failed++;
                errors.Add($"Hàng {idx} ({req.EmployeeCode}): {UserErrorText.For(ex, "máy chủ chưa lưu được người này")}");
            }
        }

        return Ok(new
        {
            isSuccess = true,
            data = new { imported, updated, failed, withDepartment, errors },
            message = withDepartment > 0
                ? $"Import hoàn tất: {imported} mới, {updated} cập nhật, {failed} lỗi ({withDepartment} dòng có phòng ban)."
                : $"Import hoàn tất: {imported} mới, {updated} cập nhật, {failed} lỗi. Cảnh báo: không đọc được cột Phòng ban — kiểm tra file Excel."
        });
    }

    static bool IsPlaceholderImportEmail(string employeeCode, string? companyEmail)
    {
        if (string.IsNullOrWhiteSpace(companyEmail)) return true;
        return string.Equals(
            companyEmail.Trim(),
            $"{employeeCode.Trim()}@company.com",
            StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Import cập nhật — chỉ ghi đè field có dữ liệu trong Excel, tránh xóa hồ sơ cũ.</summary>
    static void ApplyImportMergeForUpdate(
        Employee existing,
        UpdateEmployeeCommand cmd,
        CreateEmployeeRequest req)
    {
        if (!Enum.IsDefined(typeof(EmployeeWorkStatus), cmd.WorkStatus))
            cmd.WorkStatus = existing.WorkStatus;
        else
            cmd.WorkStatus = req.ImportWorkStatus ?? existing.WorkStatus;

        if (IsPlaceholderImportEmail(req.EmployeeCode, req.CompanyEmail))
            cmd.CompanyEmail = existing.CompanyEmail;

        if (string.IsNullOrWhiteSpace(req.Gender))
            cmd.Gender = existing.Gender;
        if (!req.DateOfBirth.HasValue)
            cmd.DateOfBirth = existing.DateOfBirth;
        if (string.IsNullOrWhiteSpace(req.NationalIdNumber))
            cmd.NationalIdNumber = existing.NationalIdNumber;
        if (string.IsNullOrWhiteSpace(req.Hometown))
            cmd.Hometown = existing.Hometown;
        if (string.IsNullOrWhiteSpace(req.EducationLevel))
            cmd.EducationLevel = existing.EducationLevel;
        if (string.IsNullOrWhiteSpace(req.MaritalStatus))
            cmd.MaritalStatus = existing.MaritalStatus;
        if (string.IsNullOrWhiteSpace(req.PhoneNumber))
            cmd.PhoneNumber = existing.PhoneNumber;
        if (string.IsNullOrWhiteSpace(req.PersonalEmail))
            cmd.PersonalEmail = existing.PersonalEmail;
        if (string.IsNullOrWhiteSpace(req.PermanentAddress))
            cmd.PermanentAddress = existing.PermanentAddress;
        if (string.IsNullOrWhiteSpace(req.Department))
            cmd.Department = existing.Department;
        if (string.IsNullOrWhiteSpace(req.Position))
            cmd.Position = existing.Position;
        if (string.IsNullOrWhiteSpace(req.Level))
            cmd.Level = existing.Level;
        if (!req.JoinDate.HasValue)
            cmd.JoinDate = existing.JoinDate;
        if (string.IsNullOrWhiteSpace(req.BankName))
            cmd.BankName = existing.BankName;
        if (string.IsNullOrWhiteSpace(req.BankAccountNumber))
            cmd.BankAccountNumber = existing.BankAccountNumber;
        if (string.IsNullOrWhiteSpace(req.BankAccountName))
            cmd.BankAccountName = existing.BankAccountName;
    }
}

public class EmployeeDeleteEligibilityRequest
{
    public List<Guid> EmployeeIds { get; set; } = [];
}
