using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Attributes;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Controller để quản lý phân quyền theo role
/// </summary>
[ApiController]
[Route("api/permission-management")]
[Authorize(Policy = PolicyNames.AtLeastAdmin)]
public class PermissionManagementController(
    ZKTecoDbContext context,
    ILogger<PermissionManagementController> logger) : AuthenticatedControllerBase
{
    Task<bool> IsStoreOwnerAsync() =>
        context.Stores.AnyAsync(s => s.Id == CurrentStoreId && s.OwnerId == CurrentUserId);

    /// <summary>null = được sửa quyền của vai trò này (không tự nâng quyền mình / vai trò cao hơn).</summary>
    async Task<string?> DenyRoleEditAsync(string roleName)
    {
        var owner = await IsStoreOwnerAsync();
        return AccountRolePolicy.CanEditRole(CurrentUserRole, owner, roleName)
               ?? await StoreTitleHelper.DenyEditAsync(context, CurrentStoreId, CurrentUserId, CurrentUserRole, owner, roleName);
    }

    private static readonly string[] SystemRoles =
        ["Admin", "Director", "Accountant", "DepartmentHead", "Manager", "Cashier", "Waiter", "Kitchen", "Employee", "User"];

    /// <summary>Mã chức danh tự đặt: chữ cái đầu, sau đó chữ / số / gạch dưới, 2–40 ký tự (nằm trong URL).</summary>
    static readonly System.Text.RegularExpressions.Regex RoleCodePattern =
        new("^[A-Za-z][A-Za-z0-9_]{1,39}$", System.Text.RegularExpressions.RegexOptions.CultureInvariant);

    /// <summary>
    /// Mã chức danh mới hợp lệ không: đúng mẫu, không trùng (không phân biệt hoa thường) chức danh hệ thống / vai trò nền
    /// tảng / chức danh đã có của cửa hàng. «manager» bên cạnh «Manager» từng làm cả màn phân quyền lỗi 500.
    /// </summary>
    async Task<string?> DenyNewRoleCodeAsync(string roleName)
    {
        if (!RoleCodePattern.IsMatch(roleName))
            return "Mã chức danh chỉ gồm chữ không dấu, số và dấu gạch dưới, bắt đầu bằng chữ, 2–40 ký tự.";
        if (SystemRoles.Contains(roleName, StringComparer.OrdinalIgnoreCase)
            || Enum.GetNames<ZKTecoADMS.Domain.Enums.Roles>().Contains(roleName, StringComparer.OrdinalIgnoreCase))
            return $"Mã chức danh «{roleName}» trùng chức danh hệ thống.";
        var lower = roleName.ToLower();
        var clash = await context.RolePermissions.AsNoTracking()
            .AnyAsync(p => p.StoreId == RequiredStoreId && p.RoleName != roleName && p.RoleName.ToLower() == lower);
        return clash ? $"Mã chức danh «{roleName}» đã tồn tại (khác chữ hoa / thường)." : null;
    }

    /// <summary>Tên hiển thị đã lưu của chức danh (bỏ qua dòng chỉ lưu mã).</summary>
    static string? StoredDisplayName(IEnumerable<RolePermission> rows, string roleName) =>
        rows.Select(p => p.RoleDisplayName)
            .FirstOrDefault(d => !string.IsNullOrWhiteSpace(d) && !d.Equals(roleName, StringComparison.OrdinalIgnoreCase));

    #region Get Permissions

    /// <summary>
    /// Lấy tất cả permissions của một role
    /// </summary>
    [HttpGet("by-role")]
    [RequirePermission("Role", PermissionAction.View)]
    [RequireModulePermission("Role", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<RolePermissionGroupDto>>> GetPermissionsByRole([FromQuery] string roleName)
    {
        var permissions = await context.RolePermissions
            .Include(p => p.Permission)
            .Where(p => p.StoreId == RequiredStoreId && p.RoleName == roleName)
            .OrderBy(p => p.Permission.DisplayOrder)
            .ToListAsync();

        var allModules = await context.Permissions.OrderBy(p => p.DisplayOrder).ToListAsync();
        allModules = await FilterPermissionEntitiesByStorePackageAsync(allModules);

        if (permissions.Count == 0)
        {
            // Tạo permissions mặc định nếu chưa có
            permissions = await CreateDefaultPermissionsForRole(roleName, allModules);
        }
        else
        {
            // Kiểm tra module mới được thêm sau khi role đã có permissions
            var existingPermissionIds = permissions.Select(p => p.PermissionId).ToHashSet();
            var missingModules = allModules.Where(m => !existingPermissionIds.Contains(m.Id)).ToList();
            if (missingModules.Count > 0)
            {
                var newEntries = new List<RolePermission>();
                var allowedSet = await ResolveStorePackageModuleSetAsync();
                foreach (var module in missingModules)
                {
                    var f = PermissionPresetCatalog.DefaultFlags(roleName, module.Module, allowedSet);
                    var (canView, canCreate, canEdit, canDelete, canExport, canApprove) = (f.V, f.C, f.E, f.D, f.X, f.A);
                    newEntries.Add(new RolePermission
                    {
                        Id = Guid.NewGuid(),
                        StoreId = RequiredStoreId,
                        RoleName = roleName,
                        RoleDisplayName = GetRoleDisplayName(roleName),
                        PermissionId = module.Id,
                        CanView = canView,
                        CanCreate = canCreate,
                        CanEdit = canEdit,
                        CanDelete = canDelete,
                        CanExport = canExport,
                        CanApprove = canApprove
                    });
                }
                context.RolePermissions.AddRange(newEntries);
                await context.SaveChangesAsync();
                // Reload để có đầy đủ navigation props
                permissions = await context.RolePermissions
                    .Include(p => p.Permission)
                    .Where(p => p.StoreId == RequiredStoreId && p.RoleName == roleName)
                    .OrderBy(p => p.Permission.DisplayOrder)
                    .ToListAsync();
            }
        }

        var modulePermissions = permissions.Select(p => new ModulePermissionDto
        {
            PermissionId = p.PermissionId,
            Module = p.Permission.Module,
            ModuleDisplayName = p.Permission.ModuleDisplayName,
            DisplayOrder = p.Permission.DisplayOrder,
            CanView = p.CanView,
            CanCreate = p.CanCreate,
            CanEdit = p.CanEdit,
            CanDelete = p.CanDelete,
            CanExport = p.CanExport,
            CanApprove = p.CanApprove
        }).ToList();

        // Chỉ trả về module thuộc gói — quyền ngoài gói giữ nguyên trong DB, không hiện UI.
        modulePermissions = await FilterModulesByStorePackageAsync(modulePermissions);

        var result = new RolePermissionGroupDto
        {
            RoleName = roleName,
            RoleDisplayName = StoredDisplayName(permissions, roleName) ?? GetRoleDisplayName(roleName),
            StoreId = RequiredStoreId,
            Permissions = modulePermissions,
            GrantedModuleCount = CountGrantedModules(modulePermissions)
        };

        return Ok(AppResponse<RolePermissionGroupDto>.Success(result));
    }

    /// <summary>
    /// Lấy tất cả permissions của store theo tất cả roles
    /// </summary>
    [HttpGet("all")]
    [RequirePermission("Role", PermissionAction.View)]
    [RequireModulePermission("Role", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<RolePermissionGroupDto>>>> GetAllPermissions()
    {
        var allModules = await context.Permissions.OrderBy(p => p.DisplayOrder).ToListAsync();
        allModules = await FilterPermissionEntitiesByStorePackageAsync(allModules);

        // Pre-load all role permissions for the store in one query
        var allPermissions = await context.RolePermissions
            .Include(p => p.Permission)
            .Where(p => p.StoreId == RequiredStoreId)
            .ToListAsync();
        // Gom không phân biệt hoa thường: dữ liệu cũ có «manager» cạnh «Manager» → ToDictionary từng ném lỗi (500 cả màn).
        // Mỗi module giữ một dòng, ưu tiên dòng đúng chữ hoa / thường của chức danh.
        var permissionsByRole = allPermissions
            .GroupBy(p => p.RoleName, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(
                g => SystemRoles.FirstOrDefault(r => r.Equals(g.Key, StringComparison.OrdinalIgnoreCase)) ?? g.Key,
                g =>
                {
                    var name = SystemRoles.FirstOrDefault(r => r.Equals(g.Key, StringComparison.OrdinalIgnoreCase)) ?? g.Key;
                    return g.GroupBy(p => p.PermissionId)
                        .Select(m => m.OrderBy(p => p.RoleName == name ? 0 : 1).First())
                        .ToList();
                },
                StringComparer.OrdinalIgnoreCase);

        var storeRoleNames = permissionsByRole.Keys.ToList();
        var roleOrder = SystemRoles
            .Select((name, index) => (name, index))
            .ToDictionary(x => x.name, x => x.index, StringComparer.OrdinalIgnoreCase);
        var allRoles = SystemRoles
            .Union(storeRoleNames, StringComparer.OrdinalIgnoreCase)
            .OrderBy(r => roleOrder.GetValueOrDefault(r, 900))
            .ThenBy(r => r, StringComparer.OrdinalIgnoreCase)
            .ToList();

        var result = new List<RolePermissionGroupDto>();

        foreach (var roleName in allRoles)
        {
            if (!permissionsByRole.TryGetValue(roleName, out var permissions) || permissions.Count == 0)
            {
                permissions = await CreateDefaultPermissionsForRole(roleName, allModules);
            }
            else
            {
                var existingPermissionIds = permissions.Select(p => p.PermissionId).ToHashSet();
                var missingModules = allModules.Where(m => !existingPermissionIds.Contains(m.Id)).ToList();
                if (missingModules.Count > 0)
                {
                    var newEntries = new List<RolePermission>();
                    var allowedSet = await ResolveStorePackageModuleSetAsync();
                    foreach (var module in missingModules)
                    {
                        // Chức năng mới: theo mẫu của gói (như lúc tạo cửa hàng), không theo bảng mặc định cũ.
                        var f = PermissionPresetCatalog.DefaultFlags(roleName, module.Module, allowedSet);
                        var (canView, canCreate, canEdit, canDelete, canExport, canApprove) = (f.V, f.C, f.E, f.D, f.X, f.A);
                        newEntries.Add(new RolePermission
                        {
                            Id = Guid.NewGuid(),
                            StoreId = RequiredStoreId,
                            RoleName = roleName,
                            RoleDisplayName = GetRoleDisplayName(roleName),
                            PermissionId = module.Id,
                            CanView = canView,
                            CanCreate = canCreate,
                            CanEdit = canEdit,
                            CanDelete = canDelete,
                            CanExport = canExport,
                            CanApprove = canApprove
                        });
                    }
                    context.RolePermissions.AddRange(newEntries);
                    await context.SaveChangesAsync();
                    permissions = (await context.RolePermissions
                        .Include(p => p.Permission)
                        .Where(p => p.StoreId == RequiredStoreId && p.RoleName == roleName)
                        .ToListAsync());
                    permissionsByRole[roleName] = permissions;
                }
            }

            var modulePermissions = permissions.Select(p => new ModulePermissionDto
            {
                PermissionId = p.PermissionId,
                Module = p.Permission.Module,
                ModuleDisplayName = p.Permission.ModuleDisplayName,
                DisplayOrder = p.Permission.DisplayOrder,
                CanView = p.CanView,
                CanCreate = p.CanCreate,
                CanEdit = p.CanEdit,
                CanDelete = p.CanDelete,
                CanExport = p.CanExport,
                CanApprove = p.CanApprove
            }).OrderBy(p => p.DisplayOrder).ToList();

            modulePermissions = await FilterModulesByStorePackageAsync(modulePermissions);

            var displayName = StoredDisplayName(permissions, roleName) ?? GetRoleDisplayName(roleName);

            result.Add(new RolePermissionGroupDto
            {
                RoleName = roleName,
                RoleDisplayName = displayName,
                StoreId = RequiredStoreId,
                Permissions = modulePermissions,
                GrantedModuleCount = CountGrantedModules(modulePermissions)
            });
        }

        return Ok(AppResponse<List<RolePermissionGroupDto>>.Success(result));
    }

    /// <summary>
    /// Xóa hoàn toàn một chức danh tùy chỉnh (không phải chức danh hệ thống).
    /// </summary>
    [HttpDelete("role/{roleName}")]
    [RequirePermission("Role", PermissionAction.Delete)]
    [RequireModulePermission("Role", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteRole(string roleName)
    {
        if (await DenyRoleEditAsync(roleName) is { } denyDel)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Error(denyDel));
        if (SystemRoles.Contains(roleName, StringComparer.OrdinalIgnoreCase))
        {
            return BadRequest(AppResponse<bool>.Error("Không thể xóa chức danh mặc định của hệ thống"));
        }

        var existingPermissions = await context.RolePermissions
            .Where(p => p.StoreId == RequiredStoreId && p.RoleName == roleName)
            .ToListAsync();

        if (existingPermissions.Count == 0)
        {
            return NotFound(AppResponse<bool>.Error("Không tìm thấy chức danh"));
        }

        if (await StoreTitleHelper.DenyDeleteAsync(context, RequiredStoreId, roleName) is { } inUse)
            return BadRequest(AppResponse<bool>.Error(inUse));

        context.RolePermissions.RemoveRange(existingPermissions);
        await context.SaveChangesAsync();

        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Lấy danh sách modules có thể phân quyền (theo gói dịch vụ cửa hàng)
    /// </summary>
    [HttpGet("modules")]
    [RequireModulePermission("Role", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<PermissionDto>>>> GetAvailableModules()
    {
        var all = await context.Permissions
            .OrderBy(p => p.DisplayOrder)
            .Select(p => new PermissionDto
            {
                Id = p.Id,
                Module = p.Module,
                ModuleDisplayName = p.ModuleDisplayName,
                Description = p.Description,
                DisplayOrder = p.DisplayOrder
            })
            .ToListAsync();

        var modules = await FilterModulesByStorePackageAsync(all);

        return Ok(AppResponse<List<PermissionDto>>.Success(modules));
    }

    #endregion

    #region Update Permission

    /// <summary>
    /// Cập nhật permissions của một role
    /// </summary>
    [HttpPut("role/{roleName}")]
    [RequirePermission("Role", PermissionAction.Edit)]
    [RequireModulePermission("Role", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> UpdateRolePermissions(
        string roleName,
        [FromBody] List<ModulePermissionRequest> request,
        [FromQuery] string? displayName = null)
    {
        if (await DenyRoleEditAsync(roleName) is { } denyEdit)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Error(denyEdit));
        if (roleName.Equals("Admin", StringComparison.OrdinalIgnoreCase))
        {
            return BadRequest(AppResponse<bool>.Error("Không thể chỉnh sửa quyền của Admin"));
        }

        if (request == null || request.Count == 0)
        {
            return BadRequest(AppResponse<bool>.Error("Danh sách quyền trống"));
        }

        // Chức danh hệ thống: dùng đúng mã chuẩn (sửa «manager» là sửa «Manager», không tạo chức danh trùng).
        var systemName = SystemRoles.FirstOrDefault(r => r.Equals(roleName, StringComparison.OrdinalIgnoreCase));
        if (systemName != null) roleName = systemName;
        displayName = string.IsNullOrWhiteSpace(displayName) ? null : displayName.Trim();
        if (displayName?.Length > 100)
            return BadRequest(AppResponse<bool>.Error("Tên hiển thị tối đa 100 ký tự."));

        // Chức danh mới (chưa có dòng nào): kiểm mã trước khi tạo.
        var isNewRole = systemName == null && !await context.RolePermissions.AsNoTracking()
            .AnyAsync(p => p.StoreId == RequiredStoreId && p.RoleName == roleName);
        if (isNewRole && await DenyNewRoleCodeAsync(roleName) is { } badCode)
            return BadRequest(AppResponse<bool>.Error(badCode));

        var permissionDefs = await context.Permissions.AsNoTracking().ToListAsync();
        var defById = permissionDefs.ToDictionary(p => p.Id);
        if (await RoleGrantGuard.DenyAsync(context, HttpContext.RequestServices, CurrentUserId, CurrentUserRole,
                await IsStoreOwnerAsync(), RequiredStoreId, roleName,
                RoleGrantGuard.FromRequests(request, permissionDefs.ToDictionary(p => p.Id, p => p.Module))) is { } overGrant)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Error(overGrant));
        var defByModule = permissionDefs
            .GroupBy(p => p.Module, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

        // Load all rows for this role/store scope (including inactive) to avoid unique-index violations on insert.
        var existingPermissions = await context.RolePermissions
            .Include(p => p.Permission)
            .AsTracking()
            .Where(p => p.StoreId == RequiredStoreId && p.RoleName == roleName)
            .ToListAsync();

        // Tên hiển thị: tham số mới > tên đã lưu > tên mặc định theo mã.
        var roleDisplayName = displayName ?? StoredDisplayName(existingPermissions, roleName) ?? GetRoleDisplayName(roleName);
        if (displayName != null && systemName == null)
        {
            foreach (var row in existingPermissions) row.RoleDisplayName = displayName;
        }

        var updated = 0;
        foreach (var moduleRequest in request)
        {
            Guid permissionId = moduleRequest.PermissionId;
            if (!defById.ContainsKey(permissionId)
                && !string.IsNullOrWhiteSpace(moduleRequest.Module)
                && defByModule.TryGetValue(moduleRequest.Module.Trim(), out var byModule))
            {
                permissionId = byModule.Id;
            }

            if (!defById.ContainsKey(permissionId))
                continue;

            var moduleCode = defById[permissionId].Module;
            var matches = existingPermissions
                .Where(p => p.PermissionId == permissionId
                            || (p.Permission != null
                                && string.Equals(p.Permission.Module, moduleCode,
                                    StringComparison.OrdinalIgnoreCase)))
                .ToList();

            if (matches.Count > 0)
            {
                var primary = matches[0];
                primary.PermissionId = permissionId;
                primary.StoreId = RequiredStoreId;
                primary.IsActive = true;
                primary.CanView = moduleRequest.CanView;
                primary.CanCreate = moduleRequest.CanCreate;
                primary.CanEdit = moduleRequest.CanEdit;
                primary.CanDelete = moduleRequest.CanDelete;
                primary.CanExport = moduleRequest.CanExport;
                primary.CanApprove = moduleRequest.CanApprove;

                foreach (var duplicate in matches.Skip(1))
                {
                    context.RolePermissions.Remove(duplicate);
                    existingPermissions.Remove(duplicate);
                }

                updated++;
            }
            else
            {
                var newPermission = new RolePermission
                {
                    Id = Guid.NewGuid(),
                    StoreId = RequiredStoreId,
                    RoleName = roleName,
                    RoleDisplayName = roleDisplayName,
                    PermissionId = permissionId,
                    CanView = moduleRequest.CanView,
                    CanCreate = moduleRequest.CanCreate,
                    CanEdit = moduleRequest.CanEdit,
                    CanDelete = moduleRequest.CanDelete,
                    CanExport = moduleRequest.CanExport,
                    CanApprove = moduleRequest.CanApprove,
                    IsActive = true
                };
                context.RolePermissions.Add(newPermission);
                existingPermissions.Add(newPermission);
                updated++;
            }
        }

        if (updated == 0)
        {
            return BadRequest(AppResponse<bool>.Error(
                "Không cập nhật được quyền — PermissionId không hợp lệ hoặc không khớp module"));
        }

        try
        {
            await context.SaveChangesAsync();
        }
        catch (DbUpdateException ex)
        {
            logger.LogWarning(ex, "Failed to save role permissions for {RoleName}", roleName);
            var inner = ex.InnerException?.Message ?? ex.Message;
            if (inner.Contains("duplicate", StringComparison.OrdinalIgnoreCase)
                || inner.Contains("UNIQUE", StringComparison.OrdinalIgnoreCase)
                || inner.Contains("unique", StringComparison.OrdinalIgnoreCase))
            {
                return BadRequest(AppResponse<bool>.Error(
                    "Trùng bản ghi phân quyền trong cơ sở dữ liệu. Vui lòng thử lại hoặc liên hệ quản trị."));
            }

            return BadRequest(AppResponse<bool>.Error($"Không lưu được phân quyền: {inner}"));
        }

        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Reset permissions của một role về mặc định
    /// </summary>
    [HttpPost("reset/{roleName}")]
    [RequirePermission("Role", PermissionAction.Edit)]
    [RequireModulePermission("Role", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> ResetPermissions(string roleName)
    {
        if (await DenyRoleEditAsync(roleName) is { } denyReset)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Error(denyReset));
        if (roleName.Equals("Admin", StringComparison.OrdinalIgnoreCase))
        {
            return BadRequest(AppResponse<bool>.Error("Không thể reset quyền của Admin"));
        }

        var existingPermissions = await context.RolePermissions
            .Where(p => p.StoreId == RequiredStoreId && p.RoleName == roleName)
            .ToListAsync();

        context.RolePermissions.RemoveRange(existingPermissions);

        // Tạo permissions mặc định theo gói dịch vụ (giữ tên hiển thị của chức danh tự đặt)
        var allModules = await context.Permissions.OrderBy(p => p.DisplayOrder).ToListAsync();
        allModules = await FilterPermissionEntitiesByStorePackageAsync(allModules);
        await CreateDefaultPermissionsForRole(roleName, allModules, StoredDisplayName(existingPermissions, roleName));

        return Ok(AppResponse<bool>.Success(true));
    }

    #endregion

    #region Helper Methods

    private async Task<HashSet<string>> ResolveStorePackageModuleSetAsync()
    {
        var allowed = await StorePackageHelper.ResolveAllowedModulesAsync(context, RequiredStoreId);
        return allowed.ToHashSet(StringComparer.OrdinalIgnoreCase);
    }

    private static bool IsModuleInStorePackage(string? module, HashSet<string> allowed)
    {
        if (string.IsNullOrWhiteSpace(module)) return false;
        if (FeatureModuleCatalog.IsSelfService(module)) return true;
        // Luôn cho phép cấu hình phân quyền / tài khoản trên UI quản trị
        if (module.Equals("Role", StringComparison.OrdinalIgnoreCase)) return true;
        if (module.Equals("UserManagement", StringComparison.OrdinalIgnoreCase)) return true;
        // Không hiện trên ma trận chức danh — dùng cho gán phạm vi CN/PB.
        if (module.Equals("DataScope", StringComparison.OrdinalIgnoreCase)) return false;
        // Quyền theo gói (khóa AI chung), không phân cho vai trò.
        if (module.Equals(FeatureModuleCatalog.SharedAiModule, StringComparison.OrdinalIgnoreCase)) return false;
        return allowed.Contains(module) || PermissionPresetCatalog.IsSubModuleAllowed(module, allowed);
    }

    private async Task<List<Permission>> FilterPermissionEntitiesByStorePackageAsync(List<Permission> modules)
    {
        var allowed = await ResolveStorePackageModuleSetAsync();
        return modules.Where(m => IsModuleInStorePackage(m.Module, allowed)).ToList();
    }

    private async Task<List<PermissionDto>> FilterModulesByStorePackageAsync(List<PermissionDto> modules)
    {
        var allowed = await ResolveStorePackageModuleSetAsync();
        return modules.Where(m => IsModuleInStorePackage(m.Module, allowed)).ToList();
    }

    private async Task<List<ModulePermissionDto>> FilterModulesByStorePackageAsync(List<ModulePermissionDto> modules)
    {
        var allowed = await ResolveStorePackageModuleSetAsync();
        return modules.Where(m => IsModuleInStorePackage(m.Module, allowed)).ToList();
    }

    private async Task<List<RolePermission>> CreateDefaultPermissionsForRole(string roleName, List<Permission> modules,
        string? displayName = null)
    {
        var newPermissions = new List<RolePermission>();
        // Mặc định theo gói cửa hàng (HRM / POS / HRM + POS) — cùng bộ mẫu với lúc tạo cửa hàng.
        var allowed = await ResolveStorePackageModuleSetAsync();

        foreach (var module in modules)
        {
            var f = PermissionPresetCatalog.DefaultFlags(roleName, module.Module, allowed);
            var (canView, canCreate, canEdit, canDelete, canExport, canApprove) = (f.V, f.C, f.E, f.D, f.X, f.A);

            var newPermission = new RolePermission
            {
                Id = Guid.NewGuid(),
                StoreId = RequiredStoreId,
                RoleName = roleName,
                RoleDisplayName = displayName ?? GetRoleDisplayName(roleName),
                PermissionId = module.Id,
                CanView = canView,
                CanCreate = canCreate,
                CanEdit = canEdit,
                CanDelete = canDelete,
                CanExport = canExport,
                CanApprove = canApprove
            };
            newPermissions.Add(newPermission);
        }

        context.RolePermissions.AddRange(newPermissions);
        await context.SaveChangesAsync();

        // Reload with Permission included
        return await context.RolePermissions
            .Include(p => p.Permission)
            .Where(p => p.StoreId == RequiredStoreId && p.RoleName == roleName)
            .ToListAsync();
    }

    private static int CountGrantedModules(IEnumerable<ModulePermissionDto> permissions) =>
        permissions.Count(p =>
            p.CanView || p.CanCreate || p.CanEdit || p.CanDelete || p.CanExport || p.CanApprove);

    private static string GetRoleDisplayName(string roleName) => roleName.ToLower() switch
    {
        "admin" => "Quản trị viên",
        "director" => "Giám đốc",
        "accountant" => "Kế toán",
        "departmenthead" => "Trưởng phòng",
        "manager" => "Quản lý",
        "cashier" => "Thu ngân",
        "waiter" => "Order",
        "kitchen" => "Bếp / Bar",
        "employee" => "Nhân viên",
        "user" => "Người dùng",
        _ => roleName
    };

    #endregion
}





