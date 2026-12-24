using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// API Controller quản lý chi nhánh
/// </summary>
[ApiController]
[Route("api/branches")]
[Authorize]
public class BranchController(
    ZKTecoDbContext dbContext,
    IDataScopeService dataScopeService,
    IStoreLicenseLimitService storeLicenseLimitService,
    Microsoft.Extensions.Caching.Memory.IMemoryCache memoryCache,
    ILogger<BranchController> logger)
    : AuthenticatedControllerBase
{
    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
    // LẤY DANH SÁCH
    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

    /// <summary>
    /// Lấy danh sách chi nhánh (flat list)
    /// </summary>
    [HttpGet]
    [RequireModulePermission("Branch", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<BranchDto>>>> GetBranches(
        [FromQuery] string? search,
        [FromQuery] bool? isActive)
    {
        var storeId = CurrentStoreId;

        // Phân quyền: Admin / kế toán thấy tất cả; Manager/Manager chi nhánh chỉ thấy CN quản lý
        List<Guid>? allowedBranchIds = null;
        if (!SeesWholeStore && storeId.HasValue)
            allowedBranchIds = await dataScopeService.GetManagedBranchIdsAsync(CurrentUserId, storeId.Value);

        var query = dbContext.Branches
            .Include(b => b.Manager)
            .Include(b => b.ParentBranch)
            .Where(b => b.Deleted == null);

        if (storeId.HasValue)
            query = query.Where(b => b.StoreId == storeId.Value);

        if (allowedBranchIds != null)
            query = query.Where(b => allowedBranchIds.Contains(b.Id));

        if (!string.IsNullOrWhiteSpace(search))
            query = query.Where(b =>
                b.Name.Contains(search) ||
                b.Code.Contains(search) ||
                (b.Address != null && b.Address.Contains(search)) ||
                (b.City != null && b.City.Contains(search)));

        if (isActive.HasValue)
            query = query.Where(b => b.IsActive == isActive.Value);

        // NV chưa gắn chi nhánh = trụ sở — đếm vào trụ sở (cùng quy ước BranchQueryHelper).
        var hq = storeId.HasValue ? await BranchQueryHelper.HeadquarterIdAsync(dbContext, storeId.Value) : null;

        var branches = await query
            .OrderBy(b => b.SortOrder).ThenBy(b => b.Name)
            .Select(b => new BranchDto
            {
                Id = b.Id,
                Code = b.Code,
                Name = b.Name,
                Description = b.Description,
                Phone = b.Phone,
                Email = b.Email,
                Address = b.Address,
                City = b.City,
                District = b.District,
                Ward = b.Ward,
                Latitude = b.Latitude,
                Longitude = b.Longitude,
                ParentBranchId = b.ParentBranchId,
                ParentBranchName = b.ParentBranch != null ? b.ParentBranch.Name : null,
                ManagerId = b.ManagerId,
                ManagerName = b.Manager != null ? b.Manager.LastName + " " + b.Manager.FirstName : null,
                ManagerPhoto = b.Manager != null ? b.Manager.PhotoUrl : null,
                IsHeadquarter = b.IsHeadquarter,
                SortOrder = b.SortOrder,
                TaxCode = b.TaxCode,
                OpenTime = b.OpenTime,
                CloseTime = b.CloseTime,
                WeeklyHoursJson = b.WeeklyHoursJson,
                MaxEmployees = b.MaxEmployees,
                IsActive = b.IsActive,
                EmployeeCount = dbContext.Set<Employee>()
                    .Count(e => e.Deleted == null && (e.BranchId == b.Id
                        || (hq == b.Id && e.BranchId == null && e.StoreId == b.StoreId))),
                CreatedAt = b.CreatedAt,
            })
            .ToListAsync();

        return Ok(AppResponse<List<BranchDto>>.Success(branches));
    }

    /// <summary>
    /// Lấy cây chi nhánh (hierarchical)
    /// </summary>
    [HttpGet("tree")]
    [RequireModulePermission("Branch", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<BranchTreeNodeDto>>>> GetBranchTree()
    {
        var storeId = CurrentStoreId;

        // Phân quyền: Admin / kế toán thấy tất cả, Manager chỉ thấy sub-tree của CN mình
        List<Guid>? allowedBranchIds = null;
        if (!SeesWholeStore && storeId.HasValue)
            allowedBranchIds = await dataScopeService.GetManagedBranchIdsAsync(CurrentUserId, storeId.Value);

        var branches = await dbContext.Branches
            .Include(b => b.Manager)
            .Where(b => b.Deleted == null)
            .Where(b => !storeId.HasValue || b.StoreId == storeId.Value)
            .Where(b => allowedBranchIds == null || allowedBranchIds.Contains(b.Id))
            .OrderBy(b => b.SortOrder).ThenBy(b => b.Name)
            .ToListAsync();

        // Count employees per branch via BranchId
        var employeeCounts = await dbContext.Set<Employee>()
            .Where(e => e.Deleted == null && e.BranchId.HasValue && (!storeId.HasValue || e.StoreId == storeId.Value))
            .GroupBy(e => e.BranchId!.Value)
            .Select(g => new { BranchId = g.Key, Count = g.Count() })
            .ToDictionaryAsync(g => g.BranchId, g => g.Count);

        // NV chưa gắn chi nhánh = trụ sở (cùng quy ước danh sách / báo cáo) — trước đây cây đếm thiếu.
        if (storeId.HasValue && await BranchQueryHelper.HeadquarterIdAsync(dbContext, storeId.Value) is Guid hqId)
        {
            var unassigned = await dbContext.Set<Employee>()
                .CountAsync(e => e.Deleted == null && e.BranchId == null && e.StoreId == storeId.Value);
            employeeCounts[hqId] = employeeCounts.GetValueOrDefault(hqId) + unassigned;
        }

        var rootBranches = branches.Where(b => b.ParentBranchId == null).ToList();
        var tree = rootBranches.Select(b => BuildTreeNode(b, branches, employeeCounts)).ToList();

        return Ok(AppResponse<List<BranchTreeNodeDto>>.Success(tree));
    }

    private static BranchTreeNodeDto BuildTreeNode(
        Branch branch,
        List<Branch> allBranches,
        Dictionary<Guid, int> employeeCounts)
    {
        var childNodes = allBranches
            .Where(b => b.ParentBranchId == branch.Id)
            .Select(b => BuildTreeNode(b, allBranches, employeeCounts))
            .ToList();

        var directCount = employeeCounts.GetValueOrDefault(branch.Id, 0);
        var rolledCount = directCount + childNodes.Sum(c => c.EmployeeCount);

        return new BranchTreeNodeDto
        {
            Id = branch.Id,
            Code = branch.Code,
            Name = branch.Name,
            Address = branch.Address,
            City = branch.City,
            Phone = branch.Phone,
            ManagerName = branch.Manager != null
                ? branch.Manager.LastName + " " + branch.Manager.FirstName
                : null,
            ManagerPhoto = branch.Manager?.PhotoUrl,
            IsHeadquarter = branch.IsHeadquarter,
            IsActive = branch.IsActive,
            EmployeeCount = rolledCount,
            DirectEmployeeCount = directCount,
            Children = childNodes,
        };
    }

    /// <summary>
    /// Lấy thống kê chi nhánh
    /// </summary>
    [HttpGet("stats")]
    [RequireModulePermission("Branch", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<BranchStatsDto>>> GetStats()
    {
        var storeId = CurrentStoreId;
        var query = dbContext.Branches.Where(b => b.Deleted == null);
        if (storeId.HasValue)
            query = query.Where(b => b.StoreId == storeId.Value);

        var totalBranches = await query.CountAsync();
        var activeBranches = await query.CountAsync(b => b.IsActive);
        var headquarterCount = await query.CountAsync(b => b.IsHeadquarter);

        var employeeBase = dbContext.Set<Employee>()
            .Where(e => e.Deleted == null && (!storeId.HasValue || e.StoreId == storeId.Value));

        var totalEmployees = await employeeBase.CountAsync();
        var assignedEmployees = await employeeBase.CountAsync(e => e.BranchId != null);
        var unassignedEmployees = totalEmployees - assignedEmployees;

        return Ok(AppResponse<BranchStatsDto>.Success(new BranchStatsDto
        {
            TotalBranches = totalBranches,
            ActiveBranches = activeBranches,
            InactiveBranches = totalBranches - activeBranches,
            HeadquarterCount = headquarterCount,
            TotalEmployees = totalEmployees,
            AssignedEmployees = assignedEmployees,
            UnassignedEmployees = unassignedEmployees,
        }));
    }

    /// <summary>
    /// Lấy chi tiết 1 chi nhánh
    /// </summary>
    [HttpGet("{id}")]
    [RequireModulePermission("Branch", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<BranchDto>>> GetBranch(Guid id)
    {
        var branch = await dbContext.Branches
            .Include(b => b.Manager)
            .Include(b => b.ParentBranch)
            .FirstOrDefaultAsync(b => b.Id == id && b.Deleted == null);

        if (branch == null)
            return NotFound(AppResponse<BranchDto>.Fail("Không tìm thấy chi nhánh"));

        var dto = MapToDto(branch);
        var hqId = branch.StoreId.HasValue ? await BranchQueryHelper.HeadquarterIdAsync(dbContext, branch.StoreId.Value) : null;
        dto.EmployeeCount = await dbContext.Set<Employee>()
            .CountAsync(e => e.Deleted == null && (e.BranchId == id
                || (hqId == id && e.BranchId == null && e.StoreId == branch.StoreId)));
        return Ok(AppResponse<BranchDto>.Success(dto));
    }

    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
    // TẠO MỚI
    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

    /// <summary>
    /// Tạo chi nhánh mới
    /// </summary>
    /// <summary>Hạn mức chi nhánh của cửa hàng (để app báo trước khi bấm tạo): tối đa, đang dùng, còn lại.</summary>
    [HttpGet("limits")]
    public async Task<ActionResult<AppResponse<object>>> GetLimits()
    {
        var storeId = CurrentStoreId;
        if (!storeId.HasValue) return Ok(AppResponse<object>.Fail("Chưa xác định cửa hàng"));
        var store = await dbContext.Stores.AsNoTracking().Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == storeId.Value);
        if (store == null) return Ok(AppResponse<object>.Fail("Không tìm thấy cửa hàng"));
        var limits = ZKTecoADMS.Infrastructure.Helpers.StorePackageHelper.ResolveLimits(store);
        var used = await dbContext.Branches.CountAsync(b => b.StoreId == storeId && b.Deleted == null);
        return Ok(AppResponse<object>.Success(new
        {
            max = limits.MaxBranches,
            used,
            remaining = limits.MaxBranches <= 0 ? (int?)null : Math.Max(0, limits.MaxBranches - used),
            canAdd = limits.MaxBranches <= 0 || used < limits.MaxBranches,
            overridden = limits.BranchesOverridden,
            packageName = store.ServicePackage?.Name,
        }));
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<BranchDto>>> CreateBranch([FromBody] CreateBranchRequest request)
    {
        var storeId = CurrentStoreId;
        // Chi nhánh phải thuộc một cửa hàng (production có 2 chi nhánh mồ côi tạo khi chưa chọn cửa hàng).
        if (!storeId.HasValue)
            return BadRequest(AppResponse<BranchDto>.Fail("Chưa xác định cửa hàng — hãy đăng nhập vào cửa hàng để tạo chi nhánh."));
        if (storeId.HasValue)
        {
            var limitCheck = await storeLicenseLimitService.CanAddBranchAsync(storeId.Value);
            if (!limitCheck.Ok)
                return BadRequest(AppResponse<BranchDto>.Fail(
                    limitCheck.Error ?? "Đã đạt giới hạn chi nhánh theo gói dịch vụ."));
        }

        if (string.IsNullOrWhiteSpace(request.Code) || string.IsNullOrWhiteSpace(request.Name))
            return BadRequest(AppResponse<BranchDto>.Fail("Nhập mã và tên chi nhánh"));

        // Check duplicate code (so sau khi bỏ khoảng trắng, không phân biệt hoa thường: «cn01» trùng «CN01 »)
        var codeKey = request.Code.Trim().ToLower();
        var existingCode = await dbContext.Branches
            .AnyAsync(b => b.Code.Trim().ToLower() == codeKey
                && b.Deleted == null
                && (!storeId.HasValue || b.StoreId == storeId.Value));
        if (existingCode)
            return BadRequest(AppResponse<BranchDto>.Fail($"Mã chi nhánh '{request.Code.Trim()}' đã tồn tại"));
        await FreeDeletedBranchCodeAsync(storeId, codeKey);

        var (weekly, weeklyErr) = BranchWeeklyHours.Normalize(request.WeeklyHoursJson);
        if (weeklyErr != null) return BadRequest(AppResponse<BranchDto>.Fail(weeklyErr));
        var parentErr = await ValidateParentAsync(storeId, null, request.ParentBranchId)
                        ?? await ValidateManagerAsync(request.ManagerId);
        if (parentErr != null)
            return BadRequest(AppResponse<BranchDto>.Fail(parentErr));

        // Trụ sở luôn cố định: chi nhánh đầu tiên tự thành trụ sở; đổi trụ sở → chuyển tồn cho đúng.
        Guid? oldHqId = null;
        if (storeId.HasValue)
            oldHqId = BranchStockService.ResolveHeadquarter(
                await BranchStockService.GetStoreBranchesAsync(dbContext, storeId.Value));

        // Quản lý chi nhánh (không phải chủ / quản trị): chỉ tạo chi nhánh con trong phạm vi mình quản lý,
        // không được đổi trụ sở (đổi trụ sở chuyển tồn kho cả cửa hàng). Cửa hàng chưa có chi nhánh nào thì
        // chi nhánh đầu tiên tự thành trụ sở — không có gì để chuyển.
        if (!IsAdmin && oldHqId != null)
        {
            if (request.IsHeadquarter)
                return StatusCode(StatusCodes.Status403Forbidden,
                    AppResponse<BranchDto>.Fail("Chỉ chủ cửa hàng / quản trị được đổi trụ sở."));
            if (!request.ParentBranchId.HasValue || await DenyBranchWriteAsync(request.ParentBranchId, BranchAction.Create) != null)
                return StatusCode(StatusCodes.Status403Forbidden,
                    AppResponse<BranchDto>.Fail("Chỉ tạo được chi nhánh con của chi nhánh bạn quản lý — hãy chọn chi nhánh cha."));
        }
        var makeHq = request.IsHeadquarter || oldHqId == null;
        var newId = Guid.NewGuid();
        if (makeHq)
        {
            var hqs = await dbContext.Branches                .AsTracking()                .Where(b => b.IsHeadquarter && b.Deleted == null
                    && (!storeId.HasValue || b.StoreId == storeId.Value))
                .ToListAsync();
            foreach (var hq in hqs) hq.IsHeadquarter = false;
            if (oldHqId.HasValue && storeId.HasValue)
                await BranchStockService.RebaseHeadquarterAsync(dbContext, storeId.Value, oldHqId.Value, newId);
        }

        var branch = new Branch
        {
            Id = newId,
            Code = request.Code.Trim(),
            Name = request.Name.Trim(),
            Description = request.Description?.Trim(),
            Phone = request.Phone?.Trim(),
            Email = request.Email?.Trim(),
            Address = request.Address?.Trim(),
            City = request.City?.Trim(),
            District = request.District?.Trim(),
            Ward = request.Ward?.Trim(),
            Latitude = request.Latitude,
            Longitude = request.Longitude,
            ParentBranchId = request.ParentBranchId,
            ManagerId = request.ManagerId,
            IsHeadquarter = makeHq,
            SortOrder = request.SortOrder,
            TaxCode = request.TaxCode?.Trim(),
            OpenTime = request.OpenTime,
            CloseTime = request.CloseTime,
            WeeklyHoursJson = weekly,
            MaxEmployees = request.MaxEmployees,
            StoreId = storeId,
            IsActive = true,
        };

        dbContext.Branches.Add(branch);
        await dbContext.SaveChangesAsync();
        await AfterBranchesChangedAsync(storeId);

        // Reload with navigation
        var saved = await dbContext.Branches
            .Include(b => b.Manager)
            .Include(b => b.ParentBranch)
            .FirstAsync(b => b.Id == branch.Id);

        return Ok(AppResponse<BranchDto>.Success(MapToDto(saved)));
    }

    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
    // CẬP NHẬT
    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

    /// <summary>
    /// Cập nhật chi nhánh
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<BranchDto>>> UpdateBranch(Guid id, [FromBody] UpdateBranchRequest request)
    {
        var storeId = CurrentStoreId;
        var branch = await dbContext.Branches
            .AsTracking()
            .FirstOrDefaultAsync(b => b.Id == id && b.Deleted == null);

        if (branch == null)
            return NotFound(AppResponse<BranchDto>.Fail("Không tìm thấy chi nhánh"));
        if (await DenyBranchWriteAsync(id) is { } denyUpd)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<BranchDto>.Fail(denyUpd));
        if (string.IsNullOrWhiteSpace(request.Code) || string.IsNullOrWhiteSpace(request.Name))
            return BadRequest(AppResponse<BranchDto>.Fail("Nhập mã và tên chi nhánh"));
        if (await ValidateManagerAsync(request.ManagerId) is { } mgrErr)
            return BadRequest(AppResponse<BranchDto>.Fail(mgrErr));
        // Không gửi IsActive (app cũ / form không có công tắc) = giữ nguyên trạng thái — trước đây mặc định true
        // nên sửa tên chi nhánh đang ngừng hoạt động làm nó tự hoạt động lại.
        var willBeActive = request.IsActive ?? branch.IsActive;
        // Như nút «Tạm ngưng»: trụ sở không được ngưng hoạt động.
        if (!willBeActive && branch.IsHeadquarter)
            return BadRequest(AppResponse<BranchDto>.Fail("Không thể tạm ngưng trụ sở. Hãy chọn chi nhánh khác làm trụ sở trước."));
        if (!willBeActive && request.IsHeadquarter)
            return BadRequest(AppResponse<BranchDto>.Fail("Chi nhánh đang ngừng hoạt động không thể làm trụ sở. Hãy kích hoạt lại trước."));
        // Đổi trụ sở chuyển tồn kho cả cửa hàng — chỉ chủ cửa hàng / quản trị.
        if (request.IsHeadquarter != branch.IsHeadquarter && !IsAdmin)
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<BranchDto>.Fail("Chỉ chủ cửa hàng / quản trị được đổi trụ sở."));

        // Check duplicate code (exclude self) — so sau khi bỏ khoảng trắng, không phân biệt hoa thường.
        var codeKey = request.Code.Trim().ToLower();
        var existingCode = await dbContext.Branches
            .AnyAsync(b => b.Code.Trim().ToLower() == codeKey && b.Id != id
                && b.Deleted == null
                && (!storeId.HasValue || b.StoreId == storeId.Value));
        if (existingCode)
            return BadRequest(AppResponse<BranchDto>.Fail($"Mã chi nhánh '{request.Code.Trim()}' đã tồn tại"));
        await FreeDeletedBranchCodeAsync(storeId, codeKey);

        // Prevent circular parent (cả vòng nhiều cấp A → B → A)
        var parentErr = await ValidateParentAsync(storeId, id, request.ParentBranchId);
        if (parentErr != null)
            return BadRequest(AppResponse<BranchDto>.Fail(parentErr));

        // Bỏ cờ trụ sở mà không chọn trụ sở khác → tồn trụ sở không còn chỗ tính.
        if (!request.IsHeadquarter && branch.IsHeadquarter)
            return BadRequest(AppResponse<BranchDto>.Fail(
                "Cửa hàng cần 1 trụ sở. Hãy mở chi nhánh khác và đánh dấu «Trụ sở» để chuyển."));

        // If set as headquarter, unset others (và chuyển tồn trụ sở cũ thành số lưu)
        if (request.IsHeadquarter && !branch.IsHeadquarter)
        {
            var hqs = await dbContext.Branches
                .AsTracking()
                .Where(b => b.IsHeadquarter && b.Id != id && b.Deleted == null
                    && (!storeId.HasValue || b.StoreId == storeId.Value))
                .ToListAsync();
            if (storeId.HasValue)
            {
                var oldHq = BranchStockService.ResolveHeadquarter(
                    await BranchStockService.GetStoreBranchesAsync(dbContext, storeId.Value));
                if (oldHq.HasValue)
                    await BranchStockService.RebaseHeadquarterAsync(dbContext, storeId.Value, oldHq.Value, id);
            }
            foreach (var hq in hqs) hq.IsHeadquarter = false;
        }

        branch.Code = request.Code.Trim();
        branch.Name = request.Name.Trim();
        branch.Description = request.Description?.Trim();
        branch.Phone = request.Phone?.Trim();
        branch.Email = request.Email?.Trim();
        branch.Address = request.Address?.Trim();
        branch.City = request.City?.Trim();
        branch.District = request.District?.Trim();
        branch.Ward = request.Ward?.Trim();
        branch.Latitude = request.Latitude;
        branch.Longitude = request.Longitude;
        branch.ParentBranchId = request.ParentBranchId;
        branch.ManagerId = request.ManagerId;
        branch.IsHeadquarter = request.IsHeadquarter;
        branch.SortOrder = request.SortOrder;
        branch.TaxCode = request.TaxCode?.Trim();
        branch.OpenTime = request.OpenTime;
        branch.CloseTime = request.CloseTime;
        // App cũ không gửi trường này (null) → giữ nguyên; gửi "" = xóa giờ theo thứ.
        if (request.WeeklyHoursJson != null)
        {
            var (weekly, weeklyErr) = BranchWeeklyHours.Normalize(request.WeeklyHoursJson);
            if (weeklyErr != null) return BadRequest(AppResponse<BranchDto>.Fail(weeklyErr));
            branch.WeeklyHoursJson = weekly;
        }
        branch.MaxEmployees = request.MaxEmployees;
        branch.IsActive = willBeActive;

        await dbContext.SaveChangesAsync();
        await AfterBranchesChangedAsync(storeId);

        var updated = await dbContext.Branches
            .Include(b => b.Manager)
            .Include(b => b.ParentBranch)
            .FirstAsync(b => b.Id == id);

        return Ok(AppResponse<BranchDto>.Success(MapToDto(updated)));
    }

    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
    // XÓA
    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

    /// <summary>
    /// Xóa chi nhánh (soft delete)
    /// </summary>
    /// <summary>Dữ liệu đang gắn với chi nhánh — màn Chi nhánh hiện trước khi xóa / tạm ngưng.</summary>
    [HttpGet("{id}/usage")]
    [RequireModulePermission("Branch", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetUsage(Guid id)
    {
        var branch = await dbContext.Branches.AsNoTracking().FirstOrDefaultAsync(b => b.Id == id && b.Deleted == null);
        if (branch == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy chi nhánh"));

        var employees = await dbContext.Set<Employee>().CountAsync(e => e.BranchId == id && e.Deleted == null);
        var children = await dbContext.Branches.CountAsync(b => b.ParentBranchId == id && b.Deleted == null);
        var accounts = await dbContext.BranchPermissions.CountAsync(p => p.BranchId == id && p.IsActive);
        var saleOrders = await dbContext.PosSaleOrders.CountAsync(o => o.BranchId == id);
        var stockItems = await dbContext.PosBranchStocks.CountAsync(s => s.BranchId == id && s.Qty != 0);
        var openTransfers = await dbContext.PosStockTransfers.CountAsync(t =>
            (t.FromBranchId == id || t.ToBranchId == id) &&
            (t.Status == PosStockTransferStatus.Draft || t.Status == PosStockTransferStatus.Sent));

        string? blocker = branch.IsHeadquarter ? "Đây là trụ sở — chọn chi nhánh khác làm trụ sở trước."
            : children > 0 ? $"Còn {children} chi nhánh con — xóa hoặc chuyển chi nhánh con trước."
            : openTransfers > 0 ? $"Còn {openTransfers} phiếu chuyển kho chưa hoàn tất."
            : saleOrders > 0 ? $"Chi nhánh đã có {saleOrders} đơn bán — không thể xóa (doanh thu sẽ biến mất khỏi báo cáo). Hãy dùng «Ngừng hoạt động»."
            : null;

        return Ok(AppResponse<object>.Success(new
        {
            employees, children, accounts, saleOrders, stockItems, openTransfers,
            isHeadquarter = branch.IsHeadquarter,
            canDelete = blocker == null,
            blocker,
        }));
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteBranch(Guid id)
    {
        var branch = await dbContext.Branches
            .AsTracking()
            .FirstOrDefaultAsync(b => b.Id == id && b.Deleted == null);

        if (branch == null)
            return NotFound(AppResponse<bool>.Fail("Không tìm thấy chi nhánh"));
        if (await DenyBranchWriteAsync(id, BranchAction.Delete) is { } denyDel)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(denyDel));

        // Check children
        var hasChildren = await dbContext.Branches
            .AnyAsync(b => b.ParentBranchId == id && b.Deleted == null);
        if (hasChildren)
            return BadRequest(AppResponse<bool>.Fail("Không thể xóa chi nhánh có chi nhánh con. Hãy xóa chi nhánh con trước."));

        if (branch.IsHeadquarter)
            return BadRequest(AppResponse<bool>.Fail("Không thể xóa trụ sở. Hãy chọn chi nhánh khác làm trụ sở trước."));
        var pendingTransfers = await dbContext.PosStockTransfers
            .AnyAsync(t => (t.FromBranchId == id || t.ToBranchId == id) &&
                           (t.Status == PosStockTransferStatus.Draft || t.Status == PosStockTransferStatus.Sent));
        if (pendingTransfers)
            return BadRequest(AppResponse<bool>.Fail("Chi nhánh còn phiếu chuyển kho chưa hoàn tất — hãy nhận hoặc hủy phiếu trước."));
        // Đơn bán gắn chi nhánh là lịch sử doanh thu: xóa chi nhánh làm đơn rơi khỏi báo cáo so sánh.
        if (await dbContext.PosSaleOrders.AnyAsync(o => o.BranchId == id))
            return BadRequest(AppResponse<bool>.Fail("Chi nhánh đã có đơn bán nên không thể xóa — hãy chuyển sang «Ngừng hoạt động» để giữ lịch sử doanh thu."));
        // Hàng còn ở chi nhánh này quay về trụ sở.
        if (branch.StoreId.HasValue)
            await BranchStockService.ReleaseBranchStockAsync(dbContext, branch.StoreId.Value, id);

        var linkedEmployees = await dbContext.Set<Employee>()
            .AsTracking()
            .Where(e => e.BranchId == id && e.Deleted == null)
            .ToListAsync();
        foreach (var emp in linkedEmployees)
        {
            emp.BranchId = null;
            memoryCache.Remove($"emp-branch:{emp.Id}");
        }

        // Quyền xem chi nhánh đã xóa không còn ý nghĩa.
        var perms = await dbContext.BranchPermissions.AsTracking()
            .Where(p => p.BranchId == id)
            .ToListAsync();
        dbContext.BranchPermissions.RemoveRange(perms);

        branch.Deleted = DateTime.UtcNow;
        branch.DeletedBy = CurrentUserId.ToString();
        // Nhả mã để tạo lại chi nhánh cùng mã (chỉ mục duy nhất StoreId + Code tính cả chi nhánh đã xóa → lỗi 500).
        branch.Code = DeletedCode(branch.Id);
        await dbContext.SaveChangesAsync();
        await AfterBranchesChangedAsync(branch.StoreId);

        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Chuyển đổi trạng thái hoạt động
    /// </summary>
    // App gọi PUT (bản cũ) hoặc PATCH — nhận cả hai, trước đây chỉ PATCH nên nút «Ngừng hoạt động» luôn 405.
    [HttpPut("{id}/toggle-active")]
    [HttpPatch("{id}/toggle-active")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<BranchDto>>> ToggleActive(Guid id)
    {
        var branch = await dbContext.Branches
            .AsTracking()
            .Include(b => b.Manager)
            .Include(b => b.ParentBranch)
            .FirstOrDefaultAsync(b => b.Id == id && b.Deleted == null);

        if (branch == null)
            return NotFound(AppResponse<BranchDto>.Fail("Không tìm thấy chi nhánh"));
        if (await DenyBranchWriteAsync(id) is { } denyTog)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<BranchDto>.Fail(denyTog));
        if (branch.IsHeadquarter && branch.IsActive)
            return BadRequest(AppResponse<BranchDto>.Fail("Không thể tạm ngưng trụ sở. Hãy chọn chi nhánh khác làm trụ sở trước."));

        branch.IsActive = !branch.IsActive;
        await dbContext.SaveChangesAsync();
        await AfterBranchesChangedAsync(branch.StoreId);

        return Ok(AppResponse<BranchDto>.Success(MapToDto(branch)));
    }

    /// <summary>
    /// Lấy danh sách chi nhánh cho dropdown select
    /// </summary>
    [HttpGet("select")]
    public async Task<ActionResult<AppResponse<List<BranchSelectDto>>>> GetBranchesForSelect()
    {
        var storeId = CurrentStoreId;

        // Cùng phạm vi với middleware (chi nhánh quản lý + chi nhánh của mình + chi nhánh con; chưa gán = trụ sở) —
        // trước đây người chưa được gán chi nhánh thấy mọi chi nhánh trong ô chọn chi nhánh của form nhân viên.
        List<Guid>? allowedBranchIds = null;
        if (!IsAdmin && HttpContext.BranchContext() is { StoreUsesBranches: true, AllowedBranchIds: { } ctxAllowed })
            allowedBranchIds = ctxAllowed.ToList();

        var branches = await dbContext.Branches
            .Where(b => b.Deleted == null)
            .Where(b => !storeId.HasValue || b.StoreId == storeId.Value)
            .Where(b => allowedBranchIds == null || allowedBranchIds.Contains(b.Id))
            .OrderBy(b => b.SortOrder).ThenBy(b => b.Name)
            .Select(b => new BranchSelectDto
            {
                Id = b.Id,
                Code = b.Code,
                Name = b.Name,
                IsHeadquarter = b.IsHeadquarter,
                ParentBranchId = b.ParentBranchId,
            })
            .ToListAsync();

        return Ok(AppResponse<List<BranchSelectDto>>.Success(branches));
    }

    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
    // PHÂN QUYỀN CHI NHÁNH (BranchPermission)
    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

    /// <summary>
    /// Lấy danh sách phân quyền của 1 chi nhánh
    /// </summary>
    [HttpGet("{branchId}/permissions")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<BranchPermissionDto>>>> GetBranchPermissions(Guid branchId)
    {
        // Quản lý chỉ xem danh sách quyền của chi nhánh mình quản lý (trước đây xem được mọi chi nhánh).
        if (await DenyBranchWriteAsync(branchId, action: null) is { } denyView)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<List<BranchPermissionDto>>.Fail(denyView));
        var perms = await dbContext.BranchPermissions
            .Include(p => p.User)
            .Where(p => p.BranchId == branchId && p.IsActive)
            .Select(p => new BranchPermissionDto
            {
                Id = p.Id,
                UserId = p.UserId,
                UserName = p.User != null ? p.User.FullName ?? p.User.UserName ?? "" : "",
                UserEmail = p.User != null ? p.User.Email ?? "" : "",
                BranchId = p.BranchId,
                IncludeChildren = p.IncludeChildren,
                CanView = p.CanView,
                CanCreate = p.CanCreate,
                CanEdit = p.CanEdit,
                CanDelete = p.CanDelete,
                IsActive = p.IsActive,
                GrantedBy = p.GrantedBy,
                Note = p.Note,
                CreatedAt = p.CreatedAt,
            })
            .ToListAsync();

        return Ok(AppResponse<List<BranchPermissionDto>>.Success(perms));
    }

    /// <summary>
    /// Thêm phân quyền cho user ở chi nhánh
    /// </summary>
    [HttpPost("{branchId}/permissions")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<BranchPermissionDto>>> CreateBranchPermission(
        Guid branchId, [FromBody] CreateBranchPermissionRequest request)
    {
        var storeId = CurrentStoreId;

        var branch = await dbContext.Branches
            .FirstOrDefaultAsync(b => b.Id == branchId && b.Deleted == null && (storeId == null || b.StoreId == storeId));
        if (branch == null)
            return NotFound(AppResponse<BranchPermissionDto>.Fail("Không tìm thấy chi nhánh"));

        if (await DenyBranchWriteAsync(branchId) is { } denyPerm)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<BranchPermissionDto>.Fail(denyPerm));
        if (await DenyGrantBeyondOwnAsync(branchId, request.CanCreate, request.CanEdit, request.CanDelete) is { } denyGrant)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<BranchPermissionDto>.Fail(denyGrant));
        // Không tự cấp phạm vi chi nhánh cho chính mình (tự nới rộng dữ liệu được xem).
        if (request.UserId == CurrentUserId && !IsAdmin)
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<BranchPermissionDto>.Fail("Không thể tự cấp quyền chi nhánh cho chính mình"));

        var targetUser = await dbContext.Users
            .FirstOrDefaultAsync(u => u.Id == request.UserId && (!storeId.HasValue || u.StoreId == storeId.Value));
        if (targetUser == null)
            return NotFound(AppResponse<BranchPermissionDto>.Fail("Không tìm thấy user"));
        // Như cấp quyền phòng ban: không cấp / sửa phạm vi chi nhánh cho tài khoản ngang hoặc trên hạng mình, hay chủ.
        if (targetUser.StoreId is Guid tStore)
        {
            var ownerId = await dbContext.Stores.AsNoTracking().Where(s => s.Id == tStore)
                .Select(s => s.OwnerId).FirstOrDefaultAsync();
            if (ZKTecoADMS.Application.Authorization.AccountRolePolicy.CanManage(CurrentUserRole, ownerId == CurrentUserId,
                    targetUser.Role, ownerId == targetUser.Id) is { } denyRank)
                return StatusCode(StatusCodes.Status403Forbidden, AppResponse<BranchPermissionDto>.Fail(denyRank));
        }

        // Upsert: nếu đã có thì update, không thì tạo mới
        var existing = await dbContext.BranchPermissions
            .AsTracking()
            .FirstOrDefaultAsync(p => p.UserId == request.UserId && p.BranchId == branchId);

        if (existing != null)
        {
            existing.IncludeChildren = request.IncludeChildren;
            existing.CanView = request.CanView;
            existing.CanCreate = request.CanCreate;
            existing.CanEdit = request.CanEdit;
            existing.CanDelete = request.CanDelete;
            existing.IsActive = true;
            existing.Note = request.Note;
            existing.GrantedBy = CurrentUserId.ToString();
        }
        else
        {
            existing = new BranchPermission
            {
                Id = Guid.NewGuid(),
                UserId = request.UserId,
                BranchId = branchId,
                StoreId = storeId,
                IncludeChildren = request.IncludeChildren,
                CanView = request.CanView,
                CanCreate = request.CanCreate,
                CanEdit = request.CanEdit,
                CanDelete = request.CanDelete,
                IsActive = true,
                Note = request.Note,
                GrantedBy = CurrentUserId.ToString(),
            };
            dbContext.BranchPermissions.Add(existing);
        }

        await dbContext.SaveChangesAsync();
        ForgetBranchScope(request.UserId);

        var result = new BranchPermissionDto
        {
            Id = existing.Id,
            UserId = existing.UserId,
            UserName = targetUser.FullName ?? targetUser.UserName ?? "",
            UserEmail = targetUser.Email ?? "",
            BranchId = existing.BranchId,
            IncludeChildren = existing.IncludeChildren,
            CanView = existing.CanView,
            CanCreate = existing.CanCreate,
            CanEdit = existing.CanEdit,
            CanDelete = existing.CanDelete,
            IsActive = existing.IsActive,
            GrantedBy = existing.GrantedBy,
            Note = existing.Note,
            CreatedAt = existing.CreatedAt,
        };
        return Ok(AppResponse<BranchPermissionDto>.Success(result));
    }

    /// <summary>
    /// Cập nhật phân quyền chi nhánh
    /// </summary>
    [HttpPut("permissions/{permId}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> UpdateBranchPermission(
        Guid permId, [FromBody] UpdateBranchPermissionRequest request)
    {
        var perm = await dbContext.BranchPermissions
            .AsTracking()
            .FirstOrDefaultAsync(p => p.Id == permId);
        if (perm == null)
            return NotFound(AppResponse<bool>.Fail("Không tìm thấy phân quyền"));
        if (await DenyBranchWriteAsync(perm.BranchId) is { } denyUp)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(denyUp));
        if (perm.UserId == CurrentUserId && !IsAdmin)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail("Không thể tự sửa quyền chi nhánh của chính mình"));
        if (perm.BranchId is Guid permBranch
            && await DenyGrantBeyondOwnAsync(permBranch, request.CanCreate, request.CanEdit, request.CanDelete) is { } denyGrantUp)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(denyGrantUp));

        perm.IncludeChildren = request.IncludeChildren;
        perm.CanView = request.CanView;
        perm.CanCreate = request.CanCreate;
        perm.CanEdit = request.CanEdit;
        perm.CanDelete = request.CanDelete;
        perm.IsActive = request.IsActive;
        perm.Note = request.Note;
        await dbContext.SaveChangesAsync();
        ForgetBranchScope(perm.UserId);

        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Xóa phân quyền chi nhánh
    /// </summary>
    [HttpDelete("permissions/{permId}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Branch", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteBranchPermission(Guid permId)
    {
        var perm = await dbContext.BranchPermissions
            .AsTracking()
            .FirstOrDefaultAsync(p => p.Id == permId);
        if (perm == null)
            return NotFound(AppResponse<bool>.Fail("Không tìm thấy phân quyền"));
        if (await DenyBranchWriteAsync(perm.BranchId) is { } denyRm)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(denyRm));

        dbContext.BranchPermissions.Remove(perm);
        await dbContext.SaveChangesAsync();
        ForgetBranchScope(perm.UserId);

        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Lấy danh sách chi nhánh mà user hiện tại quản lý (dùng cho UI)
    /// </summary>
    [HttpGet("my-branches")]
    public async Task<ActionResult<AppResponse<List<BranchSelectDto>>>> GetMyBranches()
    {
        var storeId = CurrentStoreId;
        if (!storeId.HasValue)
            return Ok(AppResponse<List<BranchSelectDto>>.Success([]));

        // Cùng phạm vi middleware (chi nhánh quản lý + chi nhánh của mình + con; Giám đốc / Kế toán: mọi chi nhánh) —
        // trước đây người không phải Admin chỉ thấy chi nhánh được phân quyền, thiếu chi nhánh của chính mình, và
        // thấy cả chi nhánh đã ngừng hoạt động.
        List<Guid>? managedIds = null;
        if (!IsAdmin)
        {
            managedIds = HttpContext.BranchContext() is { AllowedBranchIds: { } allowed }
                ? allowed.ToList()
                : HttpContext.BranchContext() is null
                    ? await dataScopeService.GetManagedBranchIdsAsync(CurrentUserId, storeId.Value)
                    : null;
            if (managedIds is { Count: 0 })
                return Ok(AppResponse<List<BranchSelectDto>>.Success([]));
        }

        var branches = await dbContext.Branches
            .Where(b => b.StoreId == storeId.Value && b.Deleted == null && b.IsActive)
            .Where(b => managedIds == null || managedIds.Contains(b.Id))
            .OrderBy(b => b.SortOrder).ThenBy(b => b.Name)
            .Select(b => new BranchSelectDto
            {
                Id = b.Id,
                Code = b.Code,
                Name = b.Name,
                IsHeadquarter = b.IsHeadquarter,
                ParentBranchId = b.ParentBranchId,
            })
            .ToListAsync();

        return Ok(AppResponse<List<BranchSelectDto>>.Success(branches));
    }

    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
    // HELPERS
    // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

    static string DeletedCode(Guid id) => "~" + id.ToString("N")[..19];

    /// <summary>
    /// Chi nhánh đã xóa (trước bản sửa) còn giữ mã → đổi sang mã «~…» để mã dùng lại được, tránh lỗi trùng chỉ mục.
    /// </summary>
    private async Task FreeDeletedBranchCodeAsync(Guid? storeId, string codeKey)
    {
        if (!storeId.HasValue) return;
        var sid = storeId.Value;
        // Bộ lọc chung ẩn bản ghi đã xóa → bỏ bộ lọc, tự khóa theo cửa hàng.
        var ids = await dbContext.Branches.IgnoreQueryFilters().AsNoTracking()
            .Where(b => b.StoreId == sid && b.Deleted != null && b.Code.Trim().ToLower() == codeKey)
            .Select(b => b.Id).ToListAsync();
        foreach (var bid in ids)
        {
            var code = DeletedCode(bid);
            await dbContext.Branches.IgnoreQueryFilters().Where(b => b.Id == bid && b.StoreId == sid)
                .ExecuteUpdateAsync(s => s.SetProperty(b => b.Code, code));
        }
    }

    /// <summary>Sau khi đổi danh sách chi nhánh: gán chứng từ cũ về trụ sở + xóa cache ngữ cảnh chi nhánh.</summary>
    /// <summary>Chi nhánh cha phải tồn tại trong cùng cửa hàng và không được là chính nó hay con cháu của nó.</summary>
    /// <summary>
    /// null = được sửa / xóa / phân quyền chi nhánh này. Chủ cửa hàng / giám đốc: mọi chi nhánh;
    /// quản lý khác: chỉ chi nhánh mình quản lý (trước đây sửa / xóa được cả chi nhánh ngoài phạm vi).
    /// </summary>
    private async Task<string?> DenyBranchWriteAsync(Guid? branchId, BranchAction? action = BranchAction.Edit)
    {
        if (IsAdmin || CurrentStoreId is not Guid sid) return null;
        var managed = await dataScopeService.GetManagedBranchIdsAsync(CurrentUserId, sid);
        if (!branchId.HasValue || !managed.Contains(branchId.Value)) return "Chi nhánh này không thuộc phạm vi bạn quản lý";
        // Phạm vi xem chưa đủ để sửa / xóa / phân quyền: cần cờ tương ứng (trưởng chi nhánh luôn có).
        if (action is { } a && !await dataScopeService.CanActOnBranchAsync(CurrentUserId, sid, branchId, a))
            return a == BranchAction.Delete
                ? "Bạn không có quyền Xóa ở chi nhánh này (Phân quyền chi nhánh)"
                : "Bạn không có quyền Sửa ở chi nhánh này (Phân quyền chi nhánh)";
        return null;
    }

    /// <summary>Không cấp cho người khác quyền Thêm/Sửa/Xóa mà chính mình không có ở chi nhánh này.</summary>
    private async Task<string?> DenyGrantBeyondOwnAsync(Guid branchId, bool create, bool edit, bool delete)
    {
        if (IsAdmin || CurrentStoreId is not Guid sid) return null;
        foreach (var (want, act) in new[] { (create, BranchAction.Create), (edit, BranchAction.Edit), (delete, BranchAction.Delete) })
            if (want && !await dataScopeService.CanActOnBranchAsync(CurrentUserId, sid, branchId, act))
                return "Không thể cấp quyền Thêm / Sửa / Xóa mà chính bạn không có ở chi nhánh này";
        return null;
    }

    /// <summary>Quản lý chi nhánh phải là nhân viên của cửa hàng.</summary>
    private async Task<string?> ValidateManagerAsync(Guid? managerId)
    {
        if (!managerId.HasValue) return null;
        var ok = await dbContext.Set<Employee>().AnyAsync(e => e.Id == managerId.Value && e.Deleted == null
            && (!CurrentStoreId.HasValue || e.StoreId == CurrentStoreId.Value));
        return ok ? null : "Người quản lý không phải nhân viên của cửa hàng";
    }

    private async Task<string?> ValidateParentAsync(Guid? storeId, Guid? selfId, Guid? parentId)
    {
        if (!parentId.HasValue) return null;
        if (selfId.HasValue && parentId.Value == selfId.Value)
            return "Chi nhánh không thể là cha của chính nó";
        var all = await dbContext.Branches.AsNoTracking()
            .Where(b => b.Deleted == null && (!storeId.HasValue || b.StoreId == storeId.Value))
            .Select(b => new { b.Id, b.ParentBranchId })
            .ToDictionaryAsync(b => b.Id, b => b.ParentBranchId);
        if (!all.ContainsKey(parentId.Value))
            return "Chi nhánh cha không tồn tại trong cửa hàng này";
        if (selfId.HasValue)
        {
            // Đi lên từ cha mới: gặp chính nó nghĩa là sẽ tạo vòng.
            var seen = new HashSet<Guid>();
            for (Guid? cur = parentId; cur.HasValue && seen.Add(cur.Value); cur = all.GetValueOrDefault(cur.Value))
                if (cur.Value == selfId.Value)
                    return "Không thể chọn chi nhánh con (hoặc cháu) làm chi nhánh cha — sẽ tạo vòng lặp";
        }
        return null;
    }

    /// <summary>Phạm vi chi nhánh của user được middleware giữ 60 giây — xóa để quyền mới / bị thu hồi có hiệu lực ngay.</summary>
    private void ForgetBranchScope(Guid userId)
    {
        if (CurrentStoreId is Guid sid) memoryCache.Remove($"branch-scope:{sid}:{userId}");
    }

    private async Task AfterBranchesChangedAsync(Guid? storeId)
    {
        if (!storeId.HasValue) return;
        memoryCache.Remove($"branches:{storeId.Value}");
        try
        {
            await BranchStockService.BackfillStoreAsync(dbContext, storeId.Value);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Backfill branch for store {StoreId} failed", storeId);
        }
    }

    private static BranchDto MapToDto(Branch b)
    {
        return new BranchDto
        {
            Id = b.Id,
            Code = b.Code,
            Name = b.Name,
            Description = b.Description,
            Phone = b.Phone,
            Email = b.Email,
            Address = b.Address,
            City = b.City,
            District = b.District,
            Ward = b.Ward,
            Latitude = b.Latitude,
            Longitude = b.Longitude,
            ParentBranchId = b.ParentBranchId,
            ParentBranchName = b.ParentBranch?.Name,
            ManagerId = b.ManagerId,
            ManagerName = b.Manager != null ? b.Manager.LastName + " " + b.Manager.FirstName : null,
            ManagerPhoto = b.Manager?.PhotoUrl,
            IsHeadquarter = b.IsHeadquarter,
            SortOrder = b.SortOrder,
            TaxCode = b.TaxCode,
            OpenTime = b.OpenTime,
            CloseTime = b.CloseTime,
            WeeklyHoursJson = b.WeeklyHoursJson,
            MaxEmployees = b.MaxEmployees,
            IsActive = b.IsActive,
            CreatedAt = b.CreatedAt,
        };
    }
}

// â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
// DTOs
// â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

public class BranchDto
{
    public Guid Id { get; set; }
    public string Code { get; set; } = string.Empty;
    public string Name { get; set; } = string.Empty;
    public string? Description { get; set; }
    public string? Phone { get; set; }
    public string? Email { get; set; }
    public string? Address { get; set; }
    public string? City { get; set; }
    public string? District { get; set; }
    public string? Ward { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
    public Guid? ParentBranchId { get; set; }
    public string? ParentBranchName { get; set; }
    public Guid? ManagerId { get; set; }
    public string? ManagerName { get; set; }
    public string? ManagerPhoto { get; set; }
    public bool IsHeadquarter { get; set; }
    public int SortOrder { get; set; }
    public string? TaxCode { get; set; }
    public TimeSpan? OpenTime { get; set; }
    public TimeSpan? CloseTime { get; set; }
    /// <summary>Giờ mở cửa theo thứ (JSON — BranchWeeklyHours). Sửa: null = giữ nguyên, "" = xóa.</summary>
    public string? WeeklyHoursJson { get; set; }
    public int? MaxEmployees { get; set; }
    public bool IsActive { get; set; }
    public int EmployeeCount { get; set; }
    public DateTime CreatedAt { get; set; }
}

public class CreateBranchRequest
{
    public string Code { get; set; } = string.Empty;
    public string Name { get; set; } = string.Empty;
    public string? Description { get; set; }
    public string? Phone { get; set; }
    public string? Email { get; set; }
    public string? Address { get; set; }
    public string? City { get; set; }
    public string? District { get; set; }
    public string? Ward { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
    public Guid? ParentBranchId { get; set; }
    public Guid? ManagerId { get; set; }
    public bool IsHeadquarter { get; set; }
    public int SortOrder { get; set; }
    public string? TaxCode { get; set; }
    public TimeSpan? OpenTime { get; set; }
    public TimeSpan? CloseTime { get; set; }
    /// <summary>Giờ mở cửa theo thứ (JSON — BranchWeeklyHours). Sửa: null = giữ nguyên, "" = xóa.</summary>
    public string? WeeklyHoursJson { get; set; }
    public int? MaxEmployees { get; set; }
}

public class UpdateBranchRequest
{
    public string Code { get; set; } = string.Empty;
    public string Name { get; set; } = string.Empty;
    public string? Description { get; set; }
    public string? Phone { get; set; }
    public string? Email { get; set; }
    public string? Address { get; set; }
    public string? City { get; set; }
    public string? District { get; set; }
    public string? Ward { get; set; }
    public double? Latitude { get; set; }
    public double? Longitude { get; set; }
    public Guid? ParentBranchId { get; set; }
    public Guid? ManagerId { get; set; }
    public bool IsHeadquarter { get; set; }
    public int SortOrder { get; set; }
    public string? TaxCode { get; set; }
    public TimeSpan? OpenTime { get; set; }
    public TimeSpan? CloseTime { get; set; }
    /// <summary>Giờ mở cửa theo thứ (JSON — BranchWeeklyHours). Sửa: null = giữ nguyên, "" = xóa.</summary>
    public string? WeeklyHoursJson { get; set; }
    public int? MaxEmployees { get; set; }
    /// <summary>null (không gửi) = giữ trạng thái hiện tại.</summary>
    public bool? IsActive { get; set; }
}

public class BranchTreeNodeDto
{
    public Guid Id { get; set; }
    public string Code { get; set; } = string.Empty;
    public string Name { get; set; } = string.Empty;
    public string? Address { get; set; }
    public string? City { get; set; }
    public string? Phone { get; set; }
    public string? ManagerName { get; set; }
    public string? ManagerPhoto { get; set; }
    public bool IsHeadquarter { get; set; }
    public bool IsActive { get; set; }
    /// <summary>Direct + all descendant employees.</summary>
    public int EmployeeCount { get; set; }
    /// <summary>Employees assigned only to this branch.</summary>
    public int DirectEmployeeCount { get; set; }
    public List<BranchTreeNodeDto> Children { get; set; } = [];
}

public class BranchStatsDto
{
    public int TotalBranches { get; set; }
    public int ActiveBranches { get; set; }
    public int InactiveBranches { get; set; }
    public int HeadquarterCount { get; set; }
    public int TotalEmployees { get; set; }
    public int AssignedEmployees { get; set; }
    public int UnassignedEmployees { get; set; }
}

public class BranchSelectDto
{
    public Guid Id { get; set; }
    public string Code { get; set; } = string.Empty;
    public string Name { get; set; } = string.Empty;
    public bool IsHeadquarter { get; set; }
    public Guid? ParentBranchId { get; set; }
}

public class BranchPermissionDto
{
    public Guid Id { get; set; }
    public Guid UserId { get; set; }
    public string UserName { get; set; } = string.Empty;
    public string UserEmail { get; set; } = string.Empty;
    public Guid? BranchId { get; set; }
    public bool IncludeChildren { get; set; }
    public bool CanView { get; set; }
    public bool CanCreate { get; set; }
    public bool CanEdit { get; set; }
    public bool CanDelete { get; set; }
    public bool IsActive { get; set; }
    public string? GrantedBy { get; set; }
    public string? Note { get; set; }
    public DateTime CreatedAt { get; set; }
}

public class CreateBranchPermissionRequest
{
    public Guid UserId { get; set; }
    public bool IncludeChildren { get; set; } = true;
    public bool CanView { get; set; } = true;
    public bool CanCreate { get; set; }
    public bool CanEdit { get; set; }
    public bool CanDelete { get; set; }
    public string? Note { get; set; }
}

public class UpdateBranchPermissionRequest
{
    public bool IncludeChildren { get; set; } = true;
    public bool CanView { get; set; } = true;
    public bool CanCreate { get; set; }
    public bool CanEdit { get; set; }
    public bool CanDelete { get; set; }
    public bool IsActive { get; set; } = true;
    public string? Note { get; set; }
}

