using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Thiết lập «Cảnh báo cho chủ» của cửa hàng (Thiết lập SBOX › Thông báo): hủy đơn đã thu tiền, hủy món đã báo bếp,
/// giảm giá lớn, đóng ca lệch tiền. Chỉ người sửa được Trung tâm thiết lập mới đổi được.
/// </summary>
[ApiController]
[Route("api/pos/owner-alerts")]
[Authorize]
public sealed class PosOwnerAlertsController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    [HttpGet]
    [RequireAnyModulePermission(ModulePermissionAction.View, "SettingsHub", "NotificationSettings")]
    public async Task<ActionResult<AppResponse<PosOwnerAlertConfig>>> Get(CancellationToken ct) =>
        Ok(AppResponse<PosOwnerAlertConfig>.Success(await PosOwnerAlertSettings.GetAsync(db, RequiredStoreId, ct)));

    [HttpPut]
    [RequireModulePermission("SettingsHub", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<PosOwnerAlertConfig>>> Save(
        [FromBody] PosOwnerAlertConfig? dto, CancellationToken ct)
    {
        if (dto == null) return BadRequest(AppResponse<PosOwnerAlertConfig>.Fail("Thiếu dữ liệu"));
        var saved = await PosOwnerAlertSettings.SaveAsync(db, RequiredStoreId, dto, CurrentUserEmail, ct);
        return Ok(AppResponse<PosOwnerAlertConfig>.Success(saved));
    }
}
