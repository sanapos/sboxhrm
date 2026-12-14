using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// «Thêm máy bếp (KDS)» trong Thiết bị truy cập: tạo mã ghép (mã số + QR, 10 phút, dùng một lần) gắn tài khoản vai
/// Bếp, chi nhánh và trạm. Máy bếp đổi mã lấy phiên ở <c>POST api/auth/pair</c>. Quyền như quản lý thiết bị truy cập.
/// </summary>
[ApiController]
[Route("api/store/device-pairings")]
[Authorize]
public class StoreDevicePairingsController(ZKTecoDbContext db, PosDevicePairingService pairing) : AuthenticatedControllerBase
{
    public sealed record CreateDto(
        Guid? KitchenUserId,
        bool CreateKitchenAccount,
        string? AccountName,
        Guid? BranchId,
        Guid? StationPrinterId);

    /// <summary>Dữ liệu cho hộp «Thêm máy bếp»: tài khoản Bếp, chi nhánh, trạm (máy in có vai Báo bếp / Tem).</summary>
    [HttpGet("options")]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "SettingsHub", "SystemSettings", "UserManagement")]
    public async Task<ActionResult<AppResponse<object>>> Options(CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var accounts = await pairing.KitchenAccountsAsync(storeId, ct);
        var branches = await db.Branches.AsNoTracking()
            .Where(b => b.StoreId == storeId && b.IsActive)
            .OrderByDescending(b => b.IsHeadquarter).ThenBy(b => b.Name)
            .Select(b => new { id = b.Id, name = b.Name, isHeadquarter = b.IsHeadquarter })
            .ToListAsync(ct);
        var kitchenTypes = new[] { PosPrintDocumentType.KitchenSlip, PosPrintDocumentType.KitchenLabel };
        var printerIds = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null && kitchenTypes.Contains(r.DocumentType))
            .Select(r => r.PrinterId)
            .Distinct()
            .ToListAsync(ct);
        // Cùng cách gom trạm như GET api/pos/kds/stations: máy in cloud + nội bộ cùng tên = một trạm.
        var printers = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && printerIds.Contains(p.Id))
            .Select(p => new { p.Id, p.Name, p.IsDeviceLocal, p.SortOrder })
            .ToListAsync(ct);
        var stations = printers
            .Where(p => !string.IsNullOrWhiteSpace(p.Name))
            .GroupBy(p => p.Name!.Trim(), StringComparer.OrdinalIgnoreCase)
            .Select(g => g.OrderBy(x => x.IsDeviceLocal).ThenBy(x => x.SortOrder).First())
            .OrderBy(p => p.Name)
            .Select(p => new { id = p.Id, name = p.Name })
            .ToList();
        return Ok(AppResponse<object>.Success(new
        {
            kitchenAccounts = accounts,
            branches,
            stations,
            expiresInSeconds = (int)PosDevicePairingService.Lifetime.TotalSeconds,
        }));
    }

    [HttpPost]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "SettingsHub", "SystemSettings", "UserManagement")]
    public async Task<ActionResult<AppResponse<object>>> Create([FromBody] CreateDto dto, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        // Tạo nhanh tài khoản cần thêm quyền tạo tài khoản; chọn tài khoản có sẵn thì không.
        if (dto.CreateKitchenAccount && !await HasModuleActionAsync("UserManagement", ModulePermissionAction.Create, ct)
            && !ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<object>.Fail("Tài khoản không có quyền tạo tài khoản mới. Chọn tài khoản bếp có sẵn."));
        var isOwner = await db.Stores.AsNoTracking().AnyAsync(s => s.Id == storeId && s.OwnerId == CurrentUserId, ct);
        var (result, error) = await pairing.CreateAsync(storeId, CurrentUserId, CurrentUserRole, isOwner,
            new PosDevicePairingService.CreateRequest(dto.KitchenUserId, dto.CreateKitchenAccount, dto.AccountName,
                dto.BranchId, dto.StationPrinterId), ct);
        if (result == null)
            return BadRequest(AppResponse<object>.Fail(error ?? "Không tạo được mã ghép."));
        return Ok(AppResponse<object>.Success(result));
    }

    [HttpDelete("{id:guid}")]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "SettingsHub", "SystemSettings", "UserManagement")]
    public async Task<ActionResult<AppResponse<object>>> Cancel(Guid id, CancellationToken ct)
    {
        var ok = await pairing.CancelAsync(RequiredStoreId, id, ct);
        return Ok(AppResponse<object>.Success(new { cancelled = ok }));
    }
}
