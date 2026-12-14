using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Filters;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Xóa sạch dữ liệu một cửa hàng nhưng giữ cửa hàng + tài khoản quản trị + license (SuperAdmin).
/// Bước 1 xem trước (chạy rồi hoàn tác), bước 2 thực hiện — phải gõ đúng mã cửa hàng.
/// Cả hai chạy nền (cửa hàng lớn quá 60 giây của nginx); giao diện hỏi lại <c>jobs/{jobId}</c>.
/// </summary>
[Authorize(Roles = nameof(Roles.SuperAdmin))]
[ServiceFilter(typeof(SystemAdminAgentScopeFilter))]
[Route("api/system-admin/stores/{id:guid}/reset-data")]
public class SystemAdminStoreResetController(
    ZKTecoDbContext dbContext,
    StoreDataResetJobs jobs,
    ILogger<SystemAdminStoreResetController> logger) : AuthenticatedControllerBase
{
    public sealed class ResetRequest
    {
        /// <summary>Phải trùng mã cửa hàng (không phân biệt hoa thường). Không cần khi xem trước.</summary>
        public string? ConfirmStoreCode { get; set; }

        /// <summary>true: giữ chi nhánh, phòng ban, phân quyền, ca mẫu, máy in, thanh toán, sơ đồ bàn...</summary>
        public bool KeepSettings { get; set; } = true;
    }

    [HttpPost("preview")]
    public async Task<ActionResult<AppResponse<StoreDataResetJobs.Job>>> Preview(
        Guid id, [FromBody] ResetRequest request, CancellationToken ct)
    {
        if (!await dbContext.Stores.IgnoreQueryFilters().AnyAsync(s => s.Id == id, ct))
            return NotFound(AppResponse<StoreDataResetJobs.Job>.Fail("Không tìm thấy cửa hàng"));
        var job = jobs.Start(id, request.KeepSettings, dryRun: true, Actor, afterCommit: null, out _);
        return Ok(AppResponse<StoreDataResetJobs.Job>.Success(job));
    }

    [HttpPost]
    public async Task<ActionResult<AppResponse<StoreDataResetJobs.Job>>> Reset(
        Guid id, [FromBody] ResetRequest request, CancellationToken ct)
    {
        var store = await dbContext.Stores.IgnoreQueryFilters().AsNoTracking()
            .Include(s => s.ServicePackage)
            .FirstOrDefaultAsync(s => s.Id == id, ct);
        if (store == null)
            return NotFound(AppResponse<StoreDataResetJobs.Job>.Fail("Không tìm thấy cửa hàng"));
        if (!string.Equals(request.ConfirmStoreCode?.Trim(), store.Code, StringComparison.OrdinalIgnoreCase))
            return BadRequest(AppResponse<StoreDataResetJobs.Job>.Fail("Mã cửa hàng xác nhận không đúng — chưa xóa gì."));

        // Giữ loại hình bán hàng để dựng lại thiết lập bán mặc định khi xóa cả thiết lập.
        var sellProfile = await dbContext.PosStoreSellSettings.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.StoreId == id)
            .Select(s => (PosSellProfile?)s.SellProfile)
            .FirstOrDefaultAsync(ct) ?? PosSellProfile.Retail;
        var modules = store.ServicePackage?.AllowedModules is { Length: > 0 } json
            ? System.Text.Json.JsonSerializer.Deserialize<List<string>>(json)
            : null;
        var keepSettings = request.KeepSettings;

        logger.LogWarning("SuperAdmin {Actor} starts RESET DATA of store {StoreId} ({Code}), keepSettings={Keep}",
            Actor, id, store.Code, keepSettings);

        var job = jobs.Start(id, keepSettings, dryRun: false, Actor, async sp =>
        {
            sp.GetService<IMemoryCache>()?.Remove(StoreLicenseHelper.AccessCacheKey(id));
            if (keepSettings || store.OwnerId is not { } ownerId) return;

            // Xóa cả thiết lập → dựng lại mẫu như lúc đăng ký.
            await StoreDefaultSetupSeeder.SeedAllIfEmptyAsync(
                id, ownerId,
                sp.GetRequiredService<IRepository<Department>>(),
                sp.GetRequiredService<IRepository<ShiftTemplate>>(),
                sp.GetRequiredService<IRepository<Holiday>>(),
                sp.GetRequiredService<IRepository<PenaltySetting>>(),
                sp.GetRequiredService<IRepository<Allowance>>(),
                permissionRepository: null, rolePermissionRepository: null,
                branchRepository: sp.GetRequiredService<IRepository<Branch>>(),
                storeName: store.Name, city: store.Province, phone: store.Phone,
                createdBy: "Register");
            await StoreDefaultSetupSeeder.SeedRolePermissionsIfEmptyAsync(
                sp.GetRequiredService<IRepository<Permission>>(),
                sp.GetRequiredService<IRepository<RolePermission>>(),
                id, CancellationToken.None, modules);

            var db = sp.GetRequiredService<ZKTecoDbContext>();
            if (!await db.PosStoreSellSettings.IgnoreQueryFilters().AnyAsync(s => s.StoreId == id))
            {
                db.PosStoreSellSettings.Add(PosSellProfileDefaults.Create(id, "Register", sellProfile));
                await db.SaveChangesAsync();
            }
        }, out var started);

        if (!started)
            return Conflict(AppResponse<StoreDataResetJobs.Job>.Fail("Cửa hàng này đang có một lượt xem trước / xóa chạy, chờ xong rồi thử lại."));
        return Ok(AppResponse<StoreDataResetJobs.Job>.Success(job));
    }

    [HttpGet("jobs/{jobId:guid}")]
    public ActionResult<AppResponse<StoreDataResetJobs.Job>> GetJob(Guid id, Guid jobId)
    {
        var job = jobs.Get(jobId);
        if (job == null || job.StoreId != id)
            return NotFound(AppResponse<StoreDataResetJobs.Job>.Fail("Không tìm thấy lượt chạy (máy chủ có thể đã khởi động lại)."));
        return Ok(AppResponse<StoreDataResetJobs.Job>.Success(job));
    }

    private string Actor => CurrentUserEmail ?? CurrentUserId.ToString();
}
