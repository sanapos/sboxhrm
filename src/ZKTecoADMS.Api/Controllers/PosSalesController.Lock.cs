using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosSalesController
{
    public record DraftLockRequestDto(
        string? DeviceId = null,
        string? DeviceName = null,
        bool Force = false,
        // Trả kèm đơn đầy đủ: mở bàn chỉ tốn MỘT lượt gọi thay vì tải đơn → khóa → tải lại → kiểm lại.
        bool WithOrder = false,
        // Người bán đã đọc «bàn đang mở trên máy …» và bấm vào bàn: lấy quyền cả khi máy kia còn đang mở.
        bool TakeOver = false,
        // Gia hạn khóa: máy này đang ở màn thanh toán → máy khác không được lấy bàn giữa lúc thu tiền.
        bool Paying = false);

    public record DraftLockStateDto(
        Guid OrderId,
        string OrderNo,
        int LockVersion,
        bool IsLocked,
        bool IsLockedByMe,
        Guid? LockedByUserId,
        Guid? LockedByEmployeeId,
        string? LockedByDisplayName,
        string? LockedByDeviceId,
        string? LockedByDeviceName,
        DateTime? LockedAt,
        DateTime? LockExpiresAt)
    {
        /// <summary>Đơn đọc lại SAU khi ghi khóa (như GET đơn) — chỉ có khi hỏi <see cref="DraftLockRequestDto.WithOrder"/>.</summary>
        [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
        public SaleOrderDto? Order { get; init; }
    }

    PosDraftLockHelper.LockActor CurrentLockActor(string? deviceId, string? deviceName)
    {
        return new PosDraftLockHelper.LockActor(
            CurrentUserId,
            EmployeeId,
            LockDisplayName,
            deviceId,
            deviceName);
    }

    /// <summary>
    /// Trạng thái khóa, kèm đơn nếu máy bán hỏi. Đơn đọc SAU khi khóa đã ghi nên không thiếu món máy khác vừa lưu.
    /// Đơn ngoài chi nhánh được xem: không kèm (máy bán hỏi lại bằng GET, nhận 404 như trước).
    /// </summary>
    async Task<DraftLockStateDto> LockStateForAsync(
        PosSaleOrder order, PosDraftLockHelper.LockActor actor, int lineCount, DraftLockRequestDto? dto)
    {
        var state = MapLockState(order, actor, lineCount);
        if (dto?.WithOrder != true) return state;
        return state with { Order = await LoadSaleDetailAsync(order.StoreId, order.Id, dto.DeviceId, dto.DeviceName) };
    }

    async Task<int> CountActiveLinesAsync(Guid orderId)
        => await dbContext.PosSaleOrderLines.AsNoTracking()
            .CountAsync(l => l.SaleOrderId == orderId && l.Deleted == null);

    DraftLockStateDto MapLockState(
        Domain.Entities.PosSaleOrder order,
        PosDraftLockHelper.LockActor actor,
        int lineCount)
    {
        var snap = PosDraftLockHelper.Snapshot(order, actor, lineCount);
        return new(
            order.Id, order.OrderNo, snap.LockVersion, snap.IsLocked, snap.IsLockedByMe,
            snap.LockedByUserId, snap.LockedByEmployeeId, snap.LockedByDisplayName,
            snap.LockedByDeviceId, snap.LockedByDeviceName, snap.LockedAt, snap.LockExpiresAt);
    }

    /// <summary>
    /// Ghi khóa có điều kiện: chỉ thành công nếu khóa trong CSDL vẫn đúng như lúc đọc. Trước đây 2 máy cùng mở bàn trống
    /// cùng thấy «chưa ai giữ», cùng ghi khóa, cả hai đều được báo «đang giữ» → cùng sửa một bàn, lưu đè nhau.
    /// </summary>
    async Task<bool> SaveLockAtomicAsync(PosSaleOrder order)
    {
        var e = dbContext.Entry(order);
        var ver = e.Property(x => x.LockVersion).OriginalValue;
        var user = e.Property(x => x.LockedByUserId).OriginalValue;
        var dev = e.Property(x => x.LockedByDeviceId).OriginalValue;
        var exp = e.Property(x => x.LockExpiresAt).OriginalValue;
        var n = await dbContext.PosSaleOrders
            .Where(o => o.Id == order.Id && o.Status == PosSaleOrderStatus.Draft
                && o.LockVersion == ver && o.LockedByUserId == user
                && o.LockedByDeviceId == dev && o.LockExpiresAt == exp)
            .ExecuteUpdateAsync(s => s
                .SetProperty(x => x.LockedByUserId, order.LockedByUserId)
                .SetProperty(x => x.LockedByEmployeeId, order.LockedByEmployeeId)
                .SetProperty(x => x.LockedByDisplayName, order.LockedByDisplayName)
                .SetProperty(x => x.LockedByDeviceId, order.LockedByDeviceId)
                .SetProperty(x => x.LockedByDeviceName, order.LockedByDeviceName)
                .SetProperty(x => x.LockedAt, order.LockedAt)
                .SetProperty(x => x.LockExpiresAt, order.LockExpiresAt)
                .SetProperty(x => x.LockVersion, order.LockVersion)
                .SetProperty(x => x.UpdatedAt, order.UpdatedAt));
        if (n == 0)
        {
            await e.ReloadAsync();
            return false;
        }
        e.OriginalValues.SetValues(e.CurrentValues);
        e.State = EntityState.Unchanged;
        return true;
    }

    static string LockRaceLostMessage(PosSaleOrder order)
    {
        var who = string.IsNullOrWhiteSpace(order.LockedByDisplayName) ? "máy khác" : order.LockedByDisplayName!;
        var device = string.IsNullOrWhiteSpace(order.LockedByDeviceName) ? "" : $" · {order.LockedByDeviceName}";
        return $"Đơn vừa được mở bởi {who}{device}";
    }

    async Task<bool> IsMultiDeviceDraftLockEnabledAsync(Guid storeId)
    {
        // Tôn trọng thiết lập cửa hàng: tắt = nhiều máy cùng sửa draft không claim khóa.
        return await dbContext.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => s.EnableMultiDeviceDraftLock)
            .FirstOrDefaultAsync();
    }

    /// <summary>
    /// Claim / force-take. HĐ trống: nhả chỗ cũ (nếu có) — không chiếm chỗ / không bump version.
    /// </summary>
    [HttpPost("{id:guid}/lock")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<DraftLockStateDto>>> LockDraft(
        Guid id, [FromBody] DraftLockRequestDto? dto = null)
    {
        var storeId = RequiredStoreId;
        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi lock.
        var order = await dbContext.PosSaleOrders.AsTracking()
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<DraftLockStateDto>.Fail("Không tìm thấy đơn hàng"));
        if (order.Status != PosSaleOrderStatus.Draft)
            return BadRequest(AppResponse<DraftLockStateDto>.Fail("Chỉ khóa được đơn tạm"));

        var lineCount = await CountActiveLinesAsync(id);
        var actor = CurrentLockActor(dto?.DeviceId, dto?.DeviceName);

        // 1 máy / tắt khóa đa máy: không chiếm chỗ — luôn cho sửa.
        if (!await IsMultiDeviceDraftLockEnabledAsync(storeId))
        {
            if (PosDraftLockHelper.IsLockActive(order))
            {
                PosDraftLockHelper.Release(order);
                await dbContext.SaveChangesAsync();
            }
            return Ok(AppResponse<DraftLockStateDto>.Success(await LockStateForAsync(order, actor, lineCount, dto)));
        }

        // HĐ trống thường (TMP): không khóa — dọn seat cũ.
        // Đơn gắn bàn (ServiceResourceId): vẫn khóa kể cả Holding chưa có món.
        var tableBound = order.ServiceResourceId.HasValue;
        if (lineCount <= 0 && !tableBound)
        {
            if (PosDraftLockHelper.IsLockActive(order))
            {
                PosDraftLockHelper.Release(order);
                await dbContext.SaveChangesAsync();
            }
            return Ok(AppResponse<DraftLockStateDto>.Success(await LockStateForAsync(order, actor, lineCount, dto)));
        }

        var force = dto?.Force == true || dto?.TakeOver == true;
        // Chỉ bump khi cướp khóa từ máy/user khác — force trên chính mình không đụng LockVersion.
        var stealing = PosDraftLockHelper.IsLockActive(order)
            && !PosDraftLockHelper.IsHeldBy(order, actor);
        // Máy đang mở đơn (heartbeat gần đây): chỉ nhường khi người bán máy này bấm «Vào bàn này» (TakeOver).
        // Máy đã về sơ đồ / tắt ngang (không gia hạn) → LockedAt cũ → ai order được đều vào được. Trước đây khác tài khoản
        // phải có quyền thanh toán: máy của một bạn order chết là các bạn khác không vào được bàn tới 10 phút.
        if (stealing && force)
        {
            // Bắt buộc deviceId khi cướp khóa — chống spoof body trống.
            if (string.IsNullOrWhiteSpace(dto?.DeviceId))
            {
                return BadRequest(AppResponse<DraftLockStateDto>.Fail(
                    "Thiếu deviceId khi lấy quyền khóa đơn."));
            }

            var lockedAt = order.LockedAt ?? order.UpdatedAt ?? DateTime.UtcNow;
            if (DateTime.UtcNow - lockedAt < PosFloorOpGuard.ActiveHoldWindow)
            {
                var paying = PosPayingHold.IsPaying(order.Id, order.LockedByDeviceId);
                if (paying || dto?.TakeOver != true)
                {
                    var holder = PosDraftLockHelper.HolderLabel(order);
                    var conflict = await LockStateForAsync(order, actor, lineCount, dto);
                    return Conflict(AppResponse<DraftLockStateDto>.Create(
                        false,
                        conflict,
                        [paying
                            ? $"{holder} đang thu tiền bàn này — đợi thu xong rồi thử lại"
                            : $"Bàn đang mở trên {holder} — nhờ máy đó thoát về sơ đồ rồi thử lại"]));
                }
            }
        }

        var err = PosDraftLockHelper.TryAcquire(
            order, actor, force, bumpVersion: stealing, lineCount: lineCount);
        if (err != null)
        {
            var conflict = await LockStateForAsync(order, actor, lineCount, dto);
            return Conflict(AppResponse<DraftLockStateDto>.Create(false, conflict, [err]));
        }

        if (!await SaveLockAtomicAsync(order))
            return Conflict(AppResponse<DraftLockStateDto>.Create(
                false, await LockStateForAsync(order, actor, lineCount, dto), [LockRaceLostMessage(order)]));
        PosPayingHold.Set(order.Id, order.LockedByDeviceId, dto?.Paying == true);
        NotifyFloorChanged(storeId, "draftLocked",
            orderId: order.Id, resourceId: order.ServiceResourceId);
        return Ok(AppResponse<DraftLockStateDto>.Success(await LockStateForAsync(order, actor, lineCount, dto)));
    }

    /// <summary>Gia hạn TTL — HĐ trống: no-op (không chiếm chỗ).</summary>
    [HttpPost("{id:guid}/lock/heartbeat")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<DraftLockStateDto>>> HeartbeatDraftLock(
        Guid id, [FromBody] DraftLockRequestDto? dto = null)
    {
        var storeId = RequiredStoreId;
        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi lock.
        var order = await dbContext.PosSaleOrders.AsTracking()
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<DraftLockStateDto>.Fail("Không tìm thấy đơn hàng"));

        var lineCount = await CountActiveLinesAsync(id);
        var actor = CurrentLockActor(dto?.DeviceId, dto?.DeviceName);

        if (!await IsMultiDeviceDraftLockEnabledAsync(storeId))
        {
            if (PosDraftLockHelper.IsLockActive(order))
            {
                PosDraftLockHelper.Release(order);
                await dbContext.SaveChangesAsync();
            }
            return Ok(AppResponse<DraftLockStateDto>.Success(MapLockState(order, actor, lineCount)));
        }

        var tableBound = order.ServiceResourceId.HasValue;
        if (lineCount <= 0 && !tableBound)
        {
            if (PosDraftLockHelper.IsLockActive(order))
            {
                PosDraftLockHelper.Release(order);
                await dbContext.SaveChangesAsync();
            }
            return Ok(AppResponse<DraftLockStateDto>.Success(MapLockState(order, actor, lineCount)));
        }

        // Khóa đã hết hạn / đã nhả và KHÔNG ai giữ → máy đang mở đơn giữ lại luôn. Trước đây trả 409 «Bạn không đang
        // giữ đơn này» kèm isLocked=false → máy bán coi là vẫn giữ, gia hạn mãi (một máy 3.400 lần / ngày cho một đơn)
        // mà khóa không bao giờ được lấy lại: máy khác mở được đơn đang sửa.
        var acquiring = order.Status == PosSaleOrderStatus.Draft && !PosDraftLockHelper.IsLockActive(order);
        var err = acquiring
            ? PosDraftLockHelper.TryAcquire(order, actor, force: false, bumpVersion: false, lineCount: lineCount)
            : PosDraftLockHelper.TryRenew(order, actor, lineCount: lineCount);
        if (err != null)
            return Conflict(AppResponse<DraftLockStateDto>.Create(
                false, MapLockState(order, actor, lineCount), [err]));

        if (acquiring)
        {
            if (!await SaveLockAtomicAsync(order))
                return Conflict(AppResponse<DraftLockStateDto>.Create(
                    false, MapLockState(order, actor, lineCount), [LockRaceLostMessage(order)]));
        }
        else
            await dbContext.SaveChangesAsync();
        PosPayingHold.Set(order.Id, order.LockedByDeviceId, dto?.Paying == true);
        return Ok(AppResponse<DraftLockStateDto>.Success(MapLockState(order, actor, lineCount)));
    }

    /// <summary>Nhả khóa / nhả chỗ ngồi (đổi tab trống, đóng HĐ).</summary>
    [HttpPost("{id:guid}/unlock")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<DraftLockStateDto>>> UnlockDraft(
        Guid id, [FromBody] DraftLockRequestDto? dto = null)
    {
        var storeId = RequiredStoreId;
        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi lock.
        var order = await dbContext.PosSaleOrders.AsTracking()
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<DraftLockStateDto>.Fail("Không tìm thấy đơn hàng"));

        var lineCount = await CountActiveLinesAsync(id);
        var actor = CurrentLockActor(dto?.DeviceId, dto?.DeviceName);

        // Tắt khóa đa máy: luôn nhả được.
        if (!await IsMultiDeviceDraftLockEnabledAsync(storeId))
        {
            PosDraftLockHelper.Release(order);
            await dbContext.SaveChangesAsync();
            NotifyFloorChanged(storeId, "draftUnlocked",
                orderId: order.Id, resourceId: order.ServiceResourceId);
            return Ok(AppResponse<DraftLockStateDto>.Success(MapLockState(order, actor, lineCount)));
        }

        // Chỉ máy đang giữ khóa mới được nhả.
        // Không nhả theo cùng user — điện thoại chỉ xem rồi thoát sẽ xóa «Máy khác» của máy đang sửa.
        if (PosDraftLockHelper.IsLockActive(order)
            && !PosDraftLockHelper.IsHeldBy(order, actor))
        {
            return Conflict(AppResponse<DraftLockStateDto>.Create(
                false, MapLockState(order, actor, lineCount), ["Bạn không đang giữ đơn này"]));
        }

        var resourceId = order.ServiceResourceId;
        PosDraftLockHelper.Release(order);
        await dbContext.SaveChangesAsync();
        NotifyFloorChanged(storeId, "draftUnlocked",
            orderId: order.Id, resourceId: resourceId);
        return Ok(AppResponse<DraftLockStateDto>.Success(MapLockState(order, actor, lineCount)));
    }
}
