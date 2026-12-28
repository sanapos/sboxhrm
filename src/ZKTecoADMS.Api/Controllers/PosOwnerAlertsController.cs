using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Thiết lập «Cảnh báo cho chủ» của cửa hàng (Thiết lập SBOX › Thông báo): hủy đơn đã thu tiền, hủy món đã báo bếp,
/// giảm giá lớn, đóng ca lệch tiền. Có phần chung và phần riêng từng chi nhánh (<c>?branchId=</c>). Chỉ chủ đổi được — trước đây
/// quản lý tự tắt được cảnh báo về chính mình; tắt một cảnh báo thì các chủ khác được báo.
/// </summary>
[ApiController]
[Route("api/pos/owner-alerts")]
[Authorize]
public sealed class PosOwnerAlertsController(ZKTecoDbContext db, ISystemNotificationService notifications) : AuthenticatedControllerBase
{
    public sealed record BranchChoice(Guid Id, string Name, bool IsHeadquarter, bool Own);

    /// <summary>Thiết lập ở cấp ngoài như trước (app cũ đọc được), kèm thông tin chi nhánh.</summary>
    public sealed record AlertView : PosOwnerAlertConfig
    {
        public AlertView(PosOwnerAlertConfig config) : base(config) { }

        public bool CanEdit { get; init; }
        public Guid? BranchId { get; init; }

        /// <summary>Chi nhánh đang xem chưa đặt riêng, theo phần chung.</summary>
        public bool Inherited { get; init; }

        /// <summary>Chi nhánh để chọn; rỗng khi cửa hàng có không quá một chi nhánh.</summary>
        public List<BranchChoice> Branches { get; init; } = [];
    }

    [HttpGet]
    [RequireAnyModulePermission(ModulePermissionAction.View, "SettingsHub", "NotificationSettings")]
    public async Task<ActionResult<AppResponse<AlertView>>> Get([FromQuery] Guid? branchId, CancellationToken ct) =>
        Ok(AppResponse<AlertView>.Success(await ViewAsync(branchId, ct)));

    [HttpPut]
    [RequireModulePermission("SettingsHub", ModulePermissionAction.Edit)]
    public Task<ActionResult<AppResponse<AlertView>>> Save(
        [FromQuery] Guid? branchId, [FromBody] PosOwnerAlertConfig? dto, CancellationToken ct) =>
        dto == null ? Task.FromResult<ActionResult<AppResponse<AlertView>>>(Bad("Thiếu dữ liệu")) : ChangeAsync(branchId, dto, ct);

    /// <summary>Bỏ phần đặt riêng của một chi nhánh, quay về theo phần chung.</summary>
    [HttpDelete]
    [RequireModulePermission("SettingsHub", ModulePermissionAction.Edit)]
    public Task<ActionResult<AppResponse<AlertView>>> Reset([FromQuery] Guid branchId, CancellationToken ct) =>
        ChangeAsync(branchId, null, ct);

    async Task<ActionResult<AppResponse<AlertView>>> ChangeAsync(Guid? branchId, PosOwnerAlertConfig? config, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        if (!await NotifyRecipients.IsOwnerAsync(db, storeId, CurrentUserId, CurrentUserRole, ct))
            return StatusCode(403, AppResponse<AlertView>.Fail("Chỉ chủ cửa hàng đổi được cảnh báo dành cho chủ."));
        var branch = (await BranchStockService.GetStoreBranchesAsync(db, storeId, ct)).FirstOrDefault(b => b.Id == branchId);
        if (branchId != null && branch == null) return Bad("Không tìm thấy chi nhánh.");

        PosOwnerAlertSettings.Forget(storeId);
        var before = (await PosOwnerAlertSettings.GetSetAsync(db, storeId, ct)).For(branchId);
        var after = (await PosOwnerAlertSettings.SaveAsync(db, storeId, branchId, config, CurrentUserEmail, ct)).For(branchId);
        var off = new[]
        {
            (before.CancelPaid && !after.CancelPaid, "Hủy đơn đã thu tiền"),
            (before.KitchenVoid && !after.KitchenVoid, "Hủy món đã báo bếp"),
            (before.BigDiscount && !after.BigDiscount, "Giảm giá lớn"),
            (before.ShiftDiff && !after.ShiftDiff, "Đóng ca lệch tiền"),
        }.Where(x => x.Item1).Select(x => x.Item2).ToList();
        if (off.Count > 0)
            await StoreOwnerNotifier.NotifyAsync(db, notifications, storeId, "Đã tắt cảnh báo cho chủ",
                string.Join(", ", off) + (branch == null ? "" : $" · {branch.Name.Trim()}"), "NotificationSettings", CurrentUserId);
        return Ok(AppResponse<AlertView>.Success(await ViewAsync(branchId, ct)));
    }

    ActionResult Bad(string message) => BadRequest(AppResponse<AlertView>.Fail(message));

    async Task<AlertView> ViewAsync(Guid? branchId, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var set = await PosOwnerAlertSettings.GetSetAsync(db, storeId, ct);
        var branches = (await BranchStockService.GetStoreBranchesAsync(db, storeId, ct)).Where(b => b.IsActive).ToList();
        var canEdit = await NotifyRecipients.IsOwnerAsync(db, storeId, CurrentUserId, CurrentUserRole, ct);
        // Người chỉ xem và chỉ làm ở vài chi nhánh: không liệt kê chi nhánh khác. Quản lý một chi nhánh thì thấy
        // luôn mức đang áp dụng ở chi nhánh mình (trước đây hiện phần chung, có khi khác hẳn).
        if (!canEdit && HttpContext.BranchContext() is { StoreUsesBranches: true, AllowedBranchIds: { } allowed })
        {
            branches = branches.Where(b => allowed.Contains(b.Id)).ToList();
            if (branches.Count == 1) branchId = branches[0].Id;
        }
        return new AlertView(set.For(branchId))
        {
            CanEdit = canEdit,
            BranchId = branchId,
            Inherited = branchId is Guid id && !set.Branches.ContainsKey(id),
            Branches = branches.Count < 2 ? [] : branches
                .Select(b => new BranchChoice(b.Id, b.Name, b.IsHeadquarter, set.Branches.ContainsKey(b.Id))).ToList(),
        };
    }
}
