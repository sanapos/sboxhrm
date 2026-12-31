using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Chuyển/tách/gộp bàn, pause, báo bếp, layout sơ đồ.</summary>
public partial class PosSellIndustryController
{
    public record TransferSessionDto(
        Guid TargetResourceId, string? DeviceId = null, string? DeviceName = null, int? ExpectedLockVersion = null);
    public record SplitSessionDto(
        Guid TargetResourceId, List<Guid> LineIds, string? DeviceId = null, string? DeviceName = null,
        int? ExpectedLockVersion = null);
    public class SplitBillItemDto
    {
        public Guid LineId { get; set; }
        public decimal Qty { get; set; }
    }
    public class SplitBillDto
    {
        public List<SplitBillItemDto> Items { get; set; } = [];
        public string? DeviceId { get; set; }
        public string? DeviceName { get; set; }
        public int? ExpectedLockVersion { get; set; }
    }
    public record MergeSessionDto(Guid SourceSessionId, string? DeviceId = null, string? DeviceName = null);
    public record GuestCountDto(int GuestCount, string? DeviceId = null, string? DeviceName = null);
    public record KitchenSendDto(
        List<Guid>? LineIds = null,
        string? DeviceId = null,
        string? DeviceName = null,
        /// <summary>Mã chống mất phiếu: báo lại cùng mã → trả lại đúng các món lần trước để in.</summary>
        string? RequestId = null);

    /// <summary>DTO class (không dùng positional record) — tránh JSON bind sai layoutX/Y.</summary>
    public class LayoutItemDto
    {
        public Guid Id { get; set; }
        public double LayoutX { get; set; }
        public double LayoutY { get; set; }
        public double? LayoutW { get; set; }
        public double? LayoutH { get; set; }
    }

    public class LayoutBatchDto
    {
        public List<LayoutItemDto> Items { get; set; } = [];
    }

    static bool IsSessionLive(PosResourceSessionStatus status) =>
        status is PosResourceSessionStatus.Open or PosResourceSessionStatus.Paused;

    [HttpPost("resource-sessions/{id:guid}/pause")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> PauseSession(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (session == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (session.Status != PosResourceSessionStatus.Open)
            return BadRequest(AppResponse<object>.Fail("Chỉ tạm dừng phiên đang mở"));
        if (!await CanOperateResourceAsync(storeId, session.ResourceId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép thao tác bàn ở khu vực này"));

        session.Status = PosResourceSessionStatus.Paused;
        session.PausedAt = DateTime.UtcNow;
        session.UpdatedAt = DateTime.UtcNow;
        session.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        NotifyFloorChanged(storeId, "pauseSession",
            resourceId: session.ResourceId, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new { sessionId = session.Id, status = "Paused" }));
    }

    /// <summary>
    /// Chốt tiền giờ: đồng hồ dừng tại lúc chốt, tiền giờ không tăng (khách xin tính tiền, trả sau).
    /// Mở chốt → đồng hồ chạy tiếp, không tính khoảng đã chốt.
    /// </summary>
    [HttpPost("resource-sessions/{id:guid}/lock-billing")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> LockBilling(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (session == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (!IsSessionLive(session.Status))
            return BadRequest(AppResponse<object>.Fail("Phiên đã đóng"));
        if (session.BillingLockedAt.HasValue)
            return Ok(AppResponse<object>.Success(new { sessionId = session.Id, billingLockedAt = session.BillingLockedAt }));
        if (!await CanOperateResourceAsync(storeId, session.ResourceId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép thao tác bàn ở khu vực này"));

        var now = DateTime.UtcNow;
        // Dừng đồng hồ như tạm dừng (dùng chung cách trừ phút) + đánh dấu chốt.
        if (session.Status == PosResourceSessionStatus.Open)
        {
            session.Status = PosResourceSessionStatus.Paused;
            session.PausedAt = now;
        }
        session.BillingLockedAt = now;
        session.BillingLockedBy = CurrentUserEmail;
        session.UpdatedAt = now;
        session.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        NotifyFloorChanged(storeId, "lockBilling", resourceId: session.ResourceId, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new { sessionId = session.Id, billingLockedAt = now }));
    }

    [HttpPost("resource-sessions/{id:guid}/unlock-billing")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> UnlockBilling(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (session == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (!session.BillingLockedAt.HasValue)
            return BadRequest(AppResponse<object>.Fail("Phiên chưa chốt giờ"));
        if (!await CanOperateResourceAsync(storeId, session.ResourceId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép thao tác bàn ở khu vực này"));

        var now = DateTime.UtcNow;
        if (session.Status == PosResourceSessionStatus.Paused && session.PausedAt.HasValue)
        {
            PosServiceBillingHelper.FinalizeOpenPause(session, now);
            session.Status = PosResourceSessionStatus.Open;
        }
        session.BillingLockedAt = null;
        session.BillingLockedBy = null;
        session.UpdatedAt = now;
        session.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        NotifyFloorChanged(storeId, "unlockBilling", resourceId: session.ResourceId, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new
        {
            sessionId = session.Id,
            accumulatedPauseMinutes = session.AccumulatedPauseMinutes,
        }));
    }

    [HttpPost("resource-sessions/{id:guid}/resume")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> ResumeSession(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (session == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (session.Status != PosResourceSessionStatus.Paused)
            return BadRequest(AppResponse<object>.Fail("Phiên không ở trạng thái tạm dừng"));
        if (!await CanOperateResourceAsync(storeId, session.ResourceId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép thao tác bàn ở khu vực này"));

        // Chốt khoảng dừng (cộng phút + ghi nhật ký khoảng dừng để tính riêng từng dòng giờ).
        PosServiceBillingHelper.FinalizeOpenPause(session, DateTime.UtcNow);
        session.Status = PosResourceSessionStatus.Open;
        session.BillingLockedAt = null;
        session.BillingLockedBy = null;
        session.UpdatedAt = DateTime.UtcNow;
        session.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        NotifyFloorChanged(storeId, "resumeSession",
            resourceId: session.ResourceId, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new
        {
            sessionId = session.Id,
            status = "Open",
            accumulatedPauseMinutes = session.AccumulatedPauseMinutes,
        }));
    }

    /// <summary>Đóng phiên Open/Paused mà đơn không còn Draft — tránh bàn «trống» trên UI nhưng API báo đang có khách.</summary>
    async Task<int> CloseOrphanLiveSessionsOnResourceAsync(Guid storeId, Guid resourceId)
    {
        var live = await db.PosResourceSessions
            .AsTracking().Where(s => s.ResourceId == resourceId && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty)
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .ToListAsync();
        if (live.Count == 0) return 0;

        var orderIds = live.Where(s => s.SaleOrderId.HasValue)
            .Select(s => s.SaleOrderId!.Value).Distinct().ToList();
        var draftIds = orderIds.Count == 0
            ? new HashSet<Guid>()
            : (await db.PosSaleOrders.AsNoTracking()
                .Where(o => orderIds.Contains(o.Id)
                    && (o.StoreId == storeId || o.StoreId == Guid.Empty)
                    && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft)
                .Select(o => o.Id)
                .ToListAsync()).ToHashSet();

        var now = DateTime.UtcNow;
        var closed = 0;
        foreach (var s in live)
        {
            if (s.SaleOrderId.HasValue && draftIds.Contains(s.SaleOrderId.Value))
                continue;
            s.Status = PosResourceSessionStatus.Closed;
            s.EndedAt = now;
            s.UpdatedAt = now;
            s.UpdatedBy = CurrentUserEmail;
            if (s.StoreId == Guid.Empty) s.StoreId = storeId;
            closed++;
        }
        if (closed > 0) await db.SaveChangesAsync();
        return closed;
    }

    [HttpPost("resource-sessions/{id:guid}/transfer")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> TransferSession(Guid id, [FromBody] TransferSessionDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        return await RunFloorOpAsync(storeId, () => TransferSessionCore(id, dto, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> TransferSessionCore(Guid id, TransferSessionDto? dto, Guid storeId)
    {
        if (dto == null || dto.TargetResourceId == Guid.Empty)
            return BadRequest(AppResponse<object>.Fail("Thiếu bàn đích"));

        // Cho phép StoreId rỗng (phiên cũ) — giống request-bill.
        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty));
        // Fallback: id có thể là resourceId (client gửi nhầm) → lấy phiên live của bàn.
        if (session == null || !IsSessionLive(session.Status))
        {
            session = await db.PosResourceSessions
                .AsTracking().Where(s => s.ResourceId == id && s.Deleted == null
                    && (s.StoreId == storeId || s.StoreId == Guid.Empty)
                    && (s.Status == PosResourceSessionStatus.Open
                        || s.Status == PosResourceSessionStatus.Paused))
                .OrderByDescending(s => s.StartedAt)
                .FirstOrDefaultAsync();
        }
        if (session == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (!IsSessionLive(session.Status))
            return BadRequest(AppResponse<object>.Fail("Phiên đã đóng"));
        if (session.StoreId == Guid.Empty)
            session.StoreId = storeId;

        var target = await db.PosServiceResources
            .AsTracking().FirstOrDefaultAsync(r => r.Id == dto.TargetResourceId && r.StoreId == storeId
                && r.Deleted == null && r.IsActive);
        if (target == null) return BadRequest(AppResponse<object>.Fail("Bàn đích không hợp lệ"));
        if (target.Id == session.ResourceId)
            return BadRequest(AppResponse<object>.Fail("Bàn đích trùng bàn hiện tại"));
        if (!await CanOperateResourceAsync(storeId, session.ResourceId)
            || !await CanOperateAreaAsync(storeId, target.AreaId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép chuyển bàn ngoài khu vực được gán"));

        // Khóa hàng đơn rồi mới đọc: thanh toán / lưu nháp máy khác đang ghi đơn này phải xong trước.
        await PosFloorOpGuard.LockOrderRowsAsync(db, [session.SaleOrderId]);
        PosSaleOrder? order = null;
        if (session.SaleOrderId.HasValue)
        {
            order = await db.PosSaleOrders
                .AsTracking().FirstOrDefaultAsync(o => o.Id == session.SaleOrderId
                    && (o.StoreId == storeId || o.StoreId == Guid.Empty));
            if (order != null && PosFloorOpGuard.Check(
                    order, FloorActor(dto.DeviceId, dto.DeviceName), dto.ExpectedLockVersion) is { } lockErr)
                return Conflict(AppResponse<object>.Fail(lockErr));
        }

        await CloseOrphanLiveSessionsOnResourceAsync(storeId, target.Id);

        var busy = await db.PosResourceSessions.AnyAsync(s =>
            s.ResourceId == target.Id && s.Deleted == null
            && (s.Status == PosResourceSessionStatus.Open
                || s.Status == PosResourceSessionStatus.Paused));
        if (busy) return BadRequest(AppResponse<object>.Fail("Bàn đích đang có khách"));

        // Hủy đặt trước còn sót trên bàn đích (lịch đã thu cọc → chặn, không để mất dấu tiền cọc).
        if (await ClearBookedReservationsOnResourceAsync(storeId, target.Id, asSeated: false) is { } bookedErr)
            return BadRequest(AppResponse<object>.Fail(bookedErr));

        var fromId = session.ResourceId;
        session.ResourceId = target.Id;
        session.MovedFromResourceId = fromId;
        session.MovedFromAt = DateTime.UtcNow;
        session.UpdatedAt = DateTime.UtcNow;
        session.UpdatedBy = CurrentUserEmail;

        if (session.SaleOrderId.HasValue)
        {
            if (order != null)
            {
                if (order.StoreId == Guid.Empty)
                    order.StoreId = storeId;
                order.ServiceResourceId = target.Id;
                // Bàn đích thuộc chi nhánh khác: doanh thu / tồn kho / ca đi theo bàn khách đang ngồi.
                order.BranchId = target.BranchId ?? order.BranchId;
                order.LockVersion = Math.Max(1, order.LockVersion) + 1;
                order.UpdatedAt = DateTime.UtcNow;
                order.UpdatedBy = CurrentUserEmail;
            }
        }

        var from = await db.PosServiceResources
            .AsTracking().FirstOrDefaultAsync(r => r.Id == fromId && r.StoreId == storeId);
        if (from != null)
        {
            from.NeedsCleaning = false;
            from.UpdatedAt = DateTime.UtcNow;
        }
        target.NeedsCleaning = false;

        // Không đụng lịch đặt của bàn nguồn: khách vừa chuyển đi không phải khách đặt (khách đặt đến lúc mở bàn đã được
        // «Nhận bàn» khi mở). Trước đây lịch 19:00 (có món đặt trước) của bàn nguồn bị đánh «Đã ngồi» khi chuyển khách
        // vãng lai đi lúc 18:40 — khách đặt đến thì «Nhận bàn» báo lịch không còn hiệu lực, mất món đặt trước.

        await db.SaveChangesAsync();
        var areaName = await db.PosServiceAreas.AsNoTracking()
            .Where(a => a.Id == target.AreaId)
            .Select(a => a.Name)
            .FirstOrDefaultAsync();
        NotifyFloorChanged(storeId, "transfer",
            orderId: session.SaleOrderId, resourceId: target.Id, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new
        {
            sessionId = session.Id,
            saleOrderId = session.SaleOrderId,
            fromResourceId = fromId,
            toResourceId = target.Id,
            toResourceName = target.Name,
            toAreaName = areaName,
        }));
    }

    /// <summary>Chuyển bàn theo resourceId nguồn (tin cậy hơn sessionId trên sơ đồ).</summary>
    [HttpPost("service-resources/{id:guid}/transfer")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("transfer", "resource")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> TransferByResource(
        Guid id, [FromBody] TransferSessionDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var live = await db.PosResourceSessions
            .AsTracking().Where(s => s.ResourceId == id && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty)
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .OrderByDescending(s => s.StartedAt)
            .FirstOrDefaultAsync();
        if (live == null)
            return NotFound(AppResponse<object>.Fail("Bàn nguồn không có phiên đang mở"));
        return await TransferSession(live.Id, dto);
    }

    /// <returns>
    /// Lý do chặn (bàn đích có lịch đến giờ đã thu cọc), null = đã xử lý. Trước đây lịch bị hủy + xóa mềm kể cả khi
    /// đã thu cọc: tiền cọc còn «đang giữ» nhưng lịch biến mất khỏi mọi danh sách → không ai hoàn / trừ được.
    /// </returns>
    async Task<string?> ClearBookedReservationsOnResourceAsync(Guid storeId, Guid resourceId, bool asSeated)
    {
        var now = DateTime.UtcNow;
        var status = asSeated
            ? PosResourceReservationStatus.Seated
            : PosResourceReservationStatus.Cancelled;

        // Chỉ lịch đã / sắp tới giờ (≤ 30 phút nữa). Trước đây đặt bàn kiểu thường (không thời lượng) luôn bị xóa:
        // chuyển khách sang bàn trống lúc trưa làm mất lịch đặt bàn tối nay của bàn đó.
        // Timed tương lai giữ nguyên để salon multi-slot không mất lịch.
        var candidates = await db.PosResourceReservations
            .Where(x => x.ResourceId == resourceId && x.Deleted == null
                && (x.StoreId == storeId || x.StoreId == Guid.Empty)
                && x.Status == PosResourceReservationStatus.Booked)
            .Select(x => new
            {
                x.Id, x.ReservedAt, x.ReservedUntil, x.DurationMinutes, x.CustomerName,
                HeldDeposit = x.DepositStatus == PosReservationDepositStatus.Held && x.DepositPaid > 0,
            })
            .ToListAsync();

        // Đặt bàn thường: ReservedAt = lúc bấm đặt, giờ đến = ReservedUntil → trước đây so ReservedAt nên lịch tối nay
        // (đặt từ sáng) vẫn bị xóa khi chuyển khách sang bàn đó lúc trưa. Dùng chung quy tắc với lúc thanh toán bàn.
        var due = candidates
            .Where(x => PosSalesController.IsReservationDueNow(x.ReservedAt, x.ReservedUntil, x.DurationMinutes, now))
            .ToList();
        if (!asSeated && due.FirstOrDefault(x => x.HeldDeposit) is { } held)
            return $"Bàn đích có lịch đặt đã thu cọc ({held.CustomerName ?? "khách đặt"}) — «Nhận bàn» cho lịch đó, "
                + "đổi lịch sang bàn khác hoặc hoàn cọc trước";
        // Bàn nguồn: lịch đã thu cọc giữ nguyên «Đã đặt» để thu ngân trừ / hoàn cọc, không tự đánh dấu đã ngồi.
        var clearIds = due.Where(x => !x.HeldDeposit).Select(x => x.Id).ToList();

        if (clearIds.Count == 0) return null;

        // Không xóa mềm: lịch hủy / đã ngồi vẫn còn trong lịch sử đặt bàn.
        await db.PosResourceReservations
            .Where(x => clearIds.Contains(x.Id))
            .ExecuteUpdateAsync(s => s
                .SetProperty(x => x.Status, status)
                .SetProperty(x => x.UpdatedAt, now)
                .SetProperty(x => x.UpdatedBy, CurrentUserEmail));
        return null;
    }

    [HttpPost("resource-sessions/{id:guid}/split")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> SplitSession(Guid id, [FromBody] SplitSessionDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        return await RunFloorOpAsync(storeId, () => SplitSessionCore(id, dto, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> SplitSessionCore(Guid id, SplitSessionDto dto, Guid storeId)
    {
        if (dto.LineIds == null || dto.LineIds.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chọn ít nhất một dòng để tách"));

        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty));
        if (session == null || !session.SaleOrderId.HasValue)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên/đơn"));
        if (!IsSessionLive(session.Status))
            return BadRequest(AppResponse<object>.Fail("Phiên đã đóng"));
        if (session.StoreId == Guid.Empty)
            session.StoreId = storeId;

        var target = await db.PosServiceResources
            .AsTracking().FirstOrDefaultAsync(r => r.Id == dto.TargetResourceId && r.StoreId == storeId
                && r.Deleted == null && r.IsActive);
        if (target == null) return BadRequest(AppResponse<object>.Fail("Bàn đích không hợp lệ"));

        if (!await CanOperateResourceAsync(storeId, session.ResourceId)
            || !await CanOperateAreaAsync(storeId, target.AreaId))
            return BadRequest(AppResponse<object>.Fail(
                "Bạn không được phép tách bàn ngoài khu vực được gán"));

        await CloseOrphanLiveSessionsOnResourceAsync(storeId, target.Id);

        var busy = await db.PosResourceSessions.AnyAsync(s =>
            s.ResourceId == target.Id && s.Deleted == null
            && (s.Status == PosResourceSessionStatus.Open
                || s.Status == PosResourceSessionStatus.Paused));
        if (busy) return BadRequest(AppResponse<object>.Fail("Bàn đích đang có khách"));

        if (await ClearBookedReservationsOnResourceAsync(storeId, target.Id, asSeated: false) is { } splitBookedErr)
            return BadRequest(AppResponse<object>.Fail(splitBookedErr));

        await PosFloorOpGuard.LockOrderRowsAsync(db, [session.SaleOrderId]);
        var sourceOrder = await db.PosSaleOrders
            .AsTracking().Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == session.SaleOrderId
                && (o.StoreId == storeId || o.StoreId == Guid.Empty));
        if (sourceOrder == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn"));
        if (PosFloorOpGuard.Check(sourceOrder, FloorActor(dto.DeviceId, dto.DeviceName), dto.ExpectedLockVersion)
            is { } lockErr)
            return Conflict(AppResponse<object>.Fail(lockErr));
        if (sourceOrder.StoreId == Guid.Empty)
            sourceOrder.StoreId = storeId;

        var moveLines = sourceOrder.Lines
            .Where(l => l.Deleted == null && dto.LineIds.Contains(l.Id))
            .ToList();
        if (moveLines.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Không có dòng hợp lệ để tách"));
        if (moveLines.Count >= sourceOrder.Lines.Count(l => l.Deleted == null))
            return BadRequest(AppResponse<object>.Fail("Không tách hết món — dùng chuyển bàn"));

        // Mở phiên + đơn mới trên bàn đích (tách FK: đơn trước → phiên → gắn lại).
        var (orderNo, invoiceSlot) = await AllocateTableDraftNoAsync(storeId);
        var now = DateTime.UtcNow;
        var newOrder = new PosSaleOrder
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            OrderNo = orderNo,
            InvoiceSlot = invoiceSlot,
            Status = PosSaleOrderStatus.Draft,
            PaymentMethod = sourceOrder.PaymentMethod,
            CustomerId = sourceOrder.CustomerId,
            CustomerName = sourceOrder.CustomerName,
            ServiceResourceId = target.Id,
            ServiceStartedAt = sourceOrder.ServiceStartedAt ?? session.StartedAt,
            SaleDate = now,
            SalesChannel = sourceOrder.SalesChannel ?? "Tại chỗ",
            // Chi nhánh, nhân viên bán, chế độ thuế theo đơn gốc — trước đây bị rơi: doanh thu / hoa hồng ghi sai chỗ,
            // bàn miễn thuế tách ra lại bị tính thuế.
            BranchId = target.BranchId ?? sourceOrder.BranchId,
            SoldBy = sourceOrder.SoldBy,
            SoldByEmployeeId = sourceOrder.SoldByEmployeeId,
            OrderVatExempt = sourceOrder.OrderVatExempt,
            OrderVatRate = sourceOrder.OrderVatRate,
            DiscountPercent = sourceOrder.DiscountPercent,
            SurchargePercent = sourceOrder.SurchargePercent,
            PriceListId = sourceOrder.PriceListId,
            PriceListName = sourceOrder.PriceListName,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            CreatedAt = now,
        };
        var lockDisplay = LockDisplayName;
        // Phải ghi mã máy: khóa có người mà không có máy thì không máy nào nhận là của mình — thu ngân vừa tách
        // xong đã bị «Đang mở trên máy khác», bàn mới kẹt chế độ chỉ xem 10 phút trên mọi máy.
        PosDraftLockHelper.AssignOnCreate(
            newOrder,
            new PosDraftLockHelper.LockActor(
                CurrentUserId, EmployeeId, lockDisplay!, dto.DeviceId, dto.DeviceName));

        db.PosSaleOrders.Add(newOrder);
        await db.SaveChangesAsync();

        var newSession = new PosResourceSession
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ResourceId = target.Id,
            SaleOrderId = newOrder.Id,
            CustomerId = sourceOrder.CustomerId,
            StartedAt = session.StartedAt,
            Status = session.Status == PosResourceSessionStatus.Paused
                ? PosResourceSessionStatus.Paused
                : PosResourceSessionStatus.Open,
            PausedAt = session.PausedAt,
            AccumulatedPauseMinutes = session.AccumulatedPauseMinutes,
            GuestCount = 1,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            CreatedAt = now,
        };
        db.PosResourceSessions.Add(newSession);
        await db.SaveChangesAsync();

        newOrder.ResourceSessionId = newSession.Id;

        foreach (var line in moveLines)
        {
            // Bắt buộc Remove khỏi collection nguồn — nếu không EF vẫn tính dòng vào đơn cũ
            // và autosave client có thể ghi đè trả món về bàn nguồn.
            sourceOrder.Lines.Remove(line);
            line.SaleOrderId = newOrder.Id;
            line.ServiceStartedAt ??= session.StartedAt;
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
            newOrder.Lines.Add(line);
        }

        var splitRates = TaxRates(sourceOrder); // trước khi tính lại đơn nguồn
        RecalcOrderTotals(sourceOrder);
        RecalcOrderTotals(newOrder, splitRates);

        // Bump lockVersion đơn nguồn — client cũ đang giữ giỏ full sẽ conflict thay vì ghi đè.
        sourceOrder.LockVersion = Math.Max(1, sourceOrder.LockVersion) + 1;
        sourceOrder.UpdatedAt = now;
        sourceOrder.UpdatedBy = CurrentUserEmail;

        target.NeedsCleaning = false;
        await db.SaveChangesAsync();

        NotifyFloorChanged(storeId, "split",
            orderId: sourceOrder.Id, resourceId: target.Id, sessionId: newSession.Id);
        return Ok(AppResponse<object>.Success(new
        {
            sourceSessionId = session.Id,
            sourceOrderId = sourceOrder.Id,
            sourceLockVersion = sourceOrder.LockVersion,
            newSessionId = newSession.Id,
            newSaleOrderId = newOrder.Id,
            newOrderNo = newOrder.OrderNo,
            movedLines = moveLines.Count,
        }));
    }

    /// <summary>
    /// Tách bill trên cùng bàn: món chọn thành đơn tạm mới để thanh toán,
    /// phần còn lại giữ phiên bàn. Không cần bàn trống.
    /// </summary>
    [HttpPost("resource-sessions/{id:guid}/split-bill")]
    [RequireAnyActionOnModule("PosSell", ModulePermissionAction.Create, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SplitBill(Guid id, [FromBody] SplitBillDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        return await RunFloorOpAsync(storeId, () => SplitBillCore(id, dto, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> SplitBillCore(Guid id, SplitBillDto? dto, Guid storeId)
    {
        var items = dto?.Items?
            .Where(x => x.LineId != Guid.Empty && x.Qty > 0)
            .GroupBy(x => x.LineId)
            // Máy bán gửi 0,29999999999999993 của dòng 0,3: không làm tròn thì dòng gốc còn 7e-17, ghi xuống thành dòng số 0.
            .Select(g => new SplitBillItemDto { LineId = g.Key, Qty = PosQtyRules.Stored(g.Sum(x => x.Qty)) })
            .Where(x => x.Qty > 0)
            .ToList() ?? [];
        if (items.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chọn ít nhất một món để tách bill"));

        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty));
        if (session == null || !session.SaleOrderId.HasValue)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên/đơn"));
        if (!IsSessionLive(session.Status))
            return BadRequest(AppResponse<object>.Fail("Phiên đã đóng"));
        if (session.StoreId == Guid.Empty)
            session.StoreId = storeId;
        if (!await CanOperateResourceAsync(storeId, session.ResourceId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép tách bill bàn này"));

        await PosFloorOpGuard.LockOrderRowsAsync(db, [session.SaleOrderId]);
        var sourceOrder = await db.PosSaleOrders
            .AsTracking().Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == session.SaleOrderId
                && (o.StoreId == storeId || o.StoreId == Guid.Empty));
        if (sourceOrder == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn"));
        if (sourceOrder.Status != PosSaleOrderStatus.Draft)
            return BadRequest(AppResponse<object>.Fail("Chỉ tách bill đơn tạm"));
        // Máy khác đang mở bàn (đang thu tiền / gọi món) → không tách sau lưng máy đó.
        if (PosFloorOpGuard.Check(sourceOrder, FloorActor(dto?.DeviceId, dto?.DeviceName), dto?.ExpectedLockVersion)
            is { } lockErr)
            return Conflict(AppResponse<object>.Fail(lockErr));
        if (sourceOrder.StoreId == Guid.Empty)
            sourceOrder.StoreId = storeId;

        var liveLines = sourceOrder.Lines.Where(l => l.Deleted == null).ToList();
        var byId = liveLines.ToDictionary(l => l.Id);
        decimal sourceQty = liveLines.Sum(l => l.Qty);
        decimal takeQtyTotal = 0;
        foreach (var item in items)
        {
            if (!byId.TryGetValue(item.LineId, out var line))
                return BadRequest(AppResponse<object>.Fail("Có dòng không thuộc đơn này"));
            if (item.Qty > line.Qty)
                return BadRequest(AppResponse<object>.Fail(
                    $"SL tách vượt quá {line.ProductName} (còn {line.Qty:0.###})"));
            takeQtyTotal += item.Qty;
        }
        if (takeQtyTotal <= 0)
            return BadRequest(AppResponse<object>.Fail("Chọn số lượng để tách bill"));
        if (takeQtyTotal >= sourceQty)
            return BadRequest(AppResponse<object>.Fail(
                "Không tách hết món — dùng Thanh toán cho cả bàn"));

        var now = DateTime.UtcNow;
        var (orderNo, invoiceSlot) = await AllocateTableDraftNoAsync(storeId);
        var newOrder = new PosSaleOrder
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            OrderNo = orderNo,
            InvoiceSlot = invoiceSlot,
            Status = PosSaleOrderStatus.Draft,
            PaymentMethod = sourceOrder.PaymentMethod,
            CustomerId = sourceOrder.CustomerId,
            CustomerName = sourceOrder.CustomerName,
            ServiceResourceId = sourceOrder.ServiceResourceId,
            ResourceSessionId = null,
            SplitFromOrderId = sourceOrder.Id,
            ServiceStartedAt = sourceOrder.ServiceStartedAt ?? session.StartedAt,
            SaleDate = now,
            // Giữ kênh của bàn gốc — «Tách bill» không phải kênh bán (báo cáo theo kênh bị tách một dòng
            // riêng). Đơn tách đã ghi SplitFromOrderId + «Tách từ …» và vẫn gắn bàn (ServiceResourceId).
            SalesChannel = string.IsNullOrWhiteSpace(sourceOrder.SalesChannel)
                           || sourceOrder.SalesChannel == "Tách bill"
                ? "Bán thường"
                : sourceOrder.SalesChannel,
            // Chi nhánh, nhân viên bán, chế độ thuế theo đơn gốc — trước đây bị rơi: doanh thu / hoa hồng ghi sai chỗ,
            // bàn miễn thuế tách ra lại bị tính thuế.
            BranchId = sourceOrder.BranchId,
            SoldBy = sourceOrder.SoldBy,
            SoldByEmployeeId = sourceOrder.SoldByEmployeeId,
            OrderVatExempt = sourceOrder.OrderVatExempt,
            OrderVatRate = sourceOrder.OrderVatRate,
            DiscountPercent = sourceOrder.DiscountPercent,
            SurchargePercent = sourceOrder.SurchargePercent,
            PriceListId = sourceOrder.PriceListId,
            PriceListName = sourceOrder.PriceListName,
            Note = string.IsNullOrWhiteSpace(sourceOrder.Note)
                ? $"Tách từ {sourceOrder.OrderNo}"
                : sourceOrder.Note,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            CreatedAt = now,
        };
        var lockDisplay = LockDisplayName;
        PosDraftLockHelper.AssignOnCreate(
            newOrder,
            new PosDraftLockHelper.LockActor(
                CurrentUserId, EmployeeId, lockDisplay!, dto?.DeviceId, dto?.DeviceName));
        db.PosSaleOrders.Add(newOrder);
        await db.SaveChangesAsync();

        foreach (var item in items)
        {
            var line = byId[item.LineId];
            var take = item.Qty;
            if (take >= line.Qty)
            {
                sourceOrder.Lines.Remove(line);
                line.SaleOrderId = newOrder.Id;
                line.UpdatedAt = now;
                line.UpdatedBy = CurrentUserEmail;
                newOrder.Lines.Add(line);
                continue;
            }

            var oldQty = line.Qty;
            var (takeDisc, takeTotal) = ScaleLineMoney(line.DiscountAmount, line.LineTotal, take, oldQty);
            var remainDisc = line.DiscountAmount - takeDisc;
            var remainTotal = line.LineTotal - takeTotal;
            var takeKitchen = Math.Min(take, line.KitchenSentQty);

            var moved = TakeSplitLine(
                line, newOrder.Id, storeId, take, takeKitchen, takeDisc, takeTotal,
                CurrentUserEmail, now);
            newOrder.Lines.Add(moved);
            db.PosSaleOrderLines.Add(moved);

            line.Qty = oldQty - take;
            line.DiscountAmount = remainDisc;
            line.LineTotal = remainTotal;
            if (line.KitchenSentQty <= 0)
            {
                line.KitchenSentAt = null;
                line.KitchenRound = 0;
            }
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
        }

        var splitRates = TaxRates(sourceOrder); // trước khi tính lại đơn nguồn
        RecalcOrderTotals(sourceOrder);
        RecalcOrderTotals(newOrder, splitRates);
        sourceOrder.LockVersion = Math.Max(1, sourceOrder.LockVersion) + 1;
        sourceOrder.UpdatedAt = now;
        sourceOrder.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();

        NotifyFloorChanged(storeId, "splitBill",
            orderId: sourceOrder.Id, resourceId: session.ResourceId, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new
        {
            sourceSessionId = session.Id,
            sourceOrderId = sourceOrder.Id,
            sourceLockVersion = sourceOrder.LockVersion,
            newSaleOrderId = newOrder.Id,
            newOrderNo = newOrder.OrderNo,
            splitFromOrderId = sourceOrder.Id,
            tableResourceId = session.ResourceId,
        }));
    }

    static (decimal Discount, decimal LineTotal) ScaleLineMoney(
        decimal discount, decimal lineTotal, decimal newQty, decimal oldQty)
    {
        if (oldQty <= 0) return (0, 0);
        var r = newQty / oldQty;
        return (
            Math.Round(discount * r, 0, MidpointRounding.AwayFromZero),
            Math.Round(lineTotal * r, 0, MidpointRounding.AwayFromZero));
    }

    /// <summary>
    /// Dòng mới cho phần [qty] tách khỏi [src] sang đơn khác. Trạng thái bếp của [kitchenSent] phần đã báo chuyển hẳn
    /// sang dòng mới (trừ khỏi [src]); số lượng và tiền của [src] do nơi gọi trừ.
    /// </summary>
    internal static PosSaleOrderLine TakeSplitLine(
        PosSaleOrderLine src,
        Guid newOrderId,
        Guid storeId,
        decimal qty,
        decimal kitchenSent,
        decimal discount,
        decimal lineTotal,
        string? by,
        DateTime now)
    {
        var moved = new PosSaleOrderLine
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SaleOrderId = newOrderId,
            ProductId = src.ProductId,
            VariantId = src.VariantId,
            ProductName = src.ProductName,
            UnitName = src.UnitName,
            UnitId = src.UnitId,
            Qty = qty,
            UnitPrice = src.UnitPrice,
            DiscountAmount = discount,
            DiscountPercent = src.DiscountPercent,
            LineTotal = lineTotal,
            LineNote = src.LineNote,
            DurationMinutes = src.DurationMinutes,
            BillableMinutes = src.BillableMinutes,
            ServiceStartedAt = src.ServiceStartedAt,
            ServiceEndedAt = src.ServiceEndedAt,
            ServicePausedAt = src.ServicePausedAt,
            ServicePauseMinutes = src.ServicePauseMinutes,
            AssignedEmployeeId = src.AssignedEmployeeId,
            StaffAssignmentsJson = src.StaffAssignmentsJson,
            KitchenSentAt = kitchenSent > 0 ? src.KitchenSentAt ?? now : null,
            KitchenSentContent = kitchenSent > 0 ? src.KitchenSentContent : null,
            // Phần đã báo đi theo bill tách giữ nguyên phiên order — trước đây về 0, bill tách đánh số phiên lại.
            KitchenRound = kitchenSent > 0 ? src.KitchenRound : 0,
            KitchenContentPending = kitchenSent > 0 && src.KitchenContentPending,
            KitchenAddOnNote = kitchenSent > 0 ? src.KitchenAddOnNote : null,
            ToppingsJson = src.ToppingsJson,
            IsActive = true,
            CreatedAt = now,
            CreatedBy = by,
        };
        if (kitchenSent > 0) PosKitchenKdsHelper.MoveSent(src, moved, kitchenSent);
        return moved;
    }

    [HttpPost("resource-sessions/{id:guid}/merge")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> MergeSession(Guid id, [FromBody] MergeSessionDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        return await RunFloorOpAsync(storeId, () => MergeSessionCore(id, dto, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> MergeSessionCore(Guid id, MergeSessionDto? dto, Guid storeId)
    {
        if (dto == null || dto.SourceSessionId == Guid.Empty)
            return BadRequest(AppResponse<object>.Fail("Thiếu bàn nguồn để gộp"));
        if (dto.SourceSessionId == id)
            return BadRequest(AppResponse<object>.Fail("Không gộp cùng một phiên"));

        var targetSession = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty));
        var sourceSession = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == dto.SourceSessionId && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty));
        if (targetSession == null || sourceSession == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (!IsSessionLive(targetSession.Status) || !IsSessionLive(sourceSession.Status))
            return BadRequest(AppResponse<object>.Fail("Cả hai phiên phải đang mở"));
        if (!targetSession.SaleOrderId.HasValue || !sourceSession.SaleOrderId.HasValue)
            return BadRequest(AppResponse<object>.Fail("Phiên thiếu đơn Draft"));
        if (!await CanOperateResourceAsync(storeId, targetSession.ResourceId)
            || !await CanOperateResourceAsync(storeId, sourceSession.ResourceId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép gộp bàn ngoài khu vực được gán"));
        if (targetSession.StoreId == Guid.Empty) targetSession.StoreId = storeId;
        if (sourceSession.StoreId == Guid.Empty) sourceSession.StoreId = storeId;

        await PosFloorOpGuard.LockOrderRowsAsync(db, [targetSession.SaleOrderId, sourceSession.SaleOrderId]);
        var targetOrder = await db.PosSaleOrders.AsTracking().Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == targetSession.SaleOrderId
                && (o.StoreId == storeId || o.StoreId == Guid.Empty));
        var sourceOrder = await db.PosSaleOrders.AsTracking().Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == sourceSession.SaleOrderId
                && (o.StoreId == storeId || o.StoreId == Guid.Empty));
        if (targetOrder == null || sourceOrder == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn"));
        if (targetOrder.StoreId == Guid.Empty) targetOrder.StoreId = storeId;
        if (sourceOrder.StoreId == Guid.Empty) sourceOrder.StoreId = storeId;
        // Trước đây chỉ xét phiên còn mở: đơn vừa thanh toán (phiên chưa kịp đóng) bị ghi đè thành Hủy, món
        // chuyển sang bàn kia → thu 2 lần.
        var mergeActor = FloorActor(dto.DeviceId, dto.DeviceName);
        if ((PosFloorOpGuard.Check(targetOrder, mergeActor, null)
                ?? PosFloorOpGuard.Check(sourceOrder, mergeActor, null)) is { } lockErr)
            return Conflict(AppResponse<object>.Fail(lockErr));

        var now = DateTime.UtcNow;
        // Chốt pause bàn nguồn (đang đóng); bàn đích giữ pause hiện tại nếu đang tạm dừng.
        PosServiceBillingHelper.FinalizeOpenPause(sourceSession, now);
        // Tiền giờ tính theo giờ bắt đầu của dòng (thiếu thì theo đơn) trừ thời gian dừng của phiên + của dòng.
        // Chốt giờ bắt đầu của món bàn đích trước khi lùi giờ mở bàn — trước đây món giờ bàn đích bị tính từ giờ
        // mở bàn nguồn (thừa tiền); cộng pause bàn nguồn vào phiên đích trừ luôn vào món bàn đích (thiếu tiền).
        foreach (var l in targetOrder.Lines.Where(l => l.Deleted == null))
            l.ServiceStartedAt ??= targetOrder.ServiceStartedAt ?? targetSession.StartedAt;
        if (sourceSession.StartedAt < targetSession.StartedAt)
        {
            targetSession.StartedAt = sourceSession.StartedAt;
            targetOrder.ServiceStartedAt =
                sourceOrder.ServiceStartedAt ?? sourceSession.StartedAt;
        }
        // Pause bàn nguồn chỉ thuộc món bàn nguồn (pause bàn đích sẽ trừ thêm vào món đó — bù lại phần trùng).
        var movedPause = Math.Max(0, sourceSession.AccumulatedPauseMinutes - targetSession.AccumulatedPauseMinutes);
        targetSession.MovedFromResourceId = sourceSession.ResourceId;
        targetSession.MovedFromAt = now;

        var moveLines = sourceOrder.Lines.Where(l => l.Deleted == null).ToList();
        // Phiên order bàn nguồn xếp sau các phiên bàn đích — trước đây «Phiên 1» hai bàn gộp thành một nhóm.
        var roundBase = targetOrder.Lines.Where(l => l.Deleted == null)
            .Select(l => l.KitchenRound).DefaultIfEmpty(0).Max();
        foreach (var line in moveLines)
        {
            if (line.KitchenRound > 0) line.KitchenRound += roundBase;
            sourceOrder.Lines.Remove(line);
            line.SaleOrderId = targetOrder.Id;
            line.ServiceStartedAt ??= sourceOrder.ServiceStartedAt ?? sourceSession.StartedAt;
            line.ServicePauseMinutes = Math.Max(0, line.ServicePauseMinutes) + movedPause;
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
            targetOrder.Lines.Add(line);
        }

        sourceSession.Status = PosResourceSessionStatus.Closed;
        sourceSession.EndedAt = now;
        sourceSession.UpdatedAt = now;
        sourceSession.UpdatedBy = CurrentUserEmail;

        sourceOrder.Status = PosSaleOrderStatus.Cancelled;
        sourceOrder.ServiceResourceId = null;
        sourceOrder.ResourceSessionId = null;
        sourceOrder.ServiceEndedAt = now;
        sourceOrder.LockVersion = Math.Max(1, sourceOrder.LockVersion) + 1;
        sourceOrder.UpdatedAt = now;
        // Lời dặn của bàn nguồn («dị ứng tôm») đi theo món sang bàn đích — trước đây nằm lại ở đơn đã hủy.
        var sourceNote = sourceOrder.Note?.Trim();
        if (!string.IsNullOrEmpty(sourceNote) && targetOrder.Note?.Contains(sourceNote) != true)
            targetOrder.Note = Cut(string.IsNullOrWhiteSpace(targetOrder.Note)
                ? sourceNote : $"{targetOrder.Note.Trim()} · {sourceNote}", 500);
        var mergedInto = $"Gộp vào {targetOrder.OrderNo}";
        sourceOrder.Note = string.IsNullOrEmpty(sourceNote)
            ? mergedInto : $"{Cut(sourceNote, 500 - mergedInto.Length - 3)} · {mergedInto}";

        targetOrder.LockVersion = Math.Max(1, targetOrder.LockVersion) + 1;
        targetOrder.UpdatedAt = now;
        // Giảm giá cả đơn + tiền cọc đặt bàn của bàn nguồn đi theo sang (trước đây mất: đơn nguồn đã hủy).
        PosOrderDiscountHelper.Merge(targetOrder, sourceOrder, targetWasEmpty: targetOrder.SubTotal <= 0);
        // Khách / voucher / đổi điểm của bàn nguồn: trước đây bị bỏ (đơn nguồn hủy, tính lại về 0) → khách bị thu thiếu
        // giảm giá đã áp. Bàn đích chưa có thì mang sang; đã có (khác) thì giữ của bàn đích.
        if (targetOrder.CustomerId == null && sourceOrder.CustomerId != null)
        {
            targetOrder.CustomerId = sourceOrder.CustomerId;
            targetOrder.CustomerName ??= sourceOrder.CustomerName;
        }
        if (targetOrder.VoucherId == null && sourceOrder.VoucherId != null && sourceOrder.VoucherDiscount > 0)
        {
            targetOrder.VoucherId = sourceOrder.VoucherId;
            targetOrder.VoucherCode = sourceOrder.VoucherCode;
            targetOrder.VoucherDiscount = sourceOrder.VoucherDiscount;
        }
        if (targetOrder.PointsRedeemed <= 0 && sourceOrder.PointsRedeemed > 0
            && targetOrder.CustomerId == sourceOrder.CustomerId)
        {
            targetOrder.PointsRedeemed = sourceOrder.PointsRedeemed;
            targetOrder.PointsDiscount = sourceOrder.PointsDiscount;
        }
        // Bàn đích chưa ai đặt phụ thu mà bàn nguồn có → mang sang (như khách / voucher ở trên).
        if (targetOrder.SurchargePercent == null && targetOrder.SurchargeAmount <= 0)
        {
            targetOrder.SurchargePercent = sourceOrder.SurchargePercent;
            targetOrder.SurchargeAmount = sourceOrder.SurchargeAmount;
        }
        sourceOrder.VoucherId = null;
        sourceOrder.VoucherCode = null;
        sourceOrder.VoucherDiscount = 0;
        sourceOrder.PointsRedeemed = 0;
        sourceOrder.PointsDiscount = 0;
        await db.PosResourceReservations
            .Where(r => r.DepositAppliedOrderId == sourceOrder.Id
                && r.DepositStatus == PosReservationDepositStatus.Applied)
            .ExecuteUpdateAsync(s => s
                .SetProperty(r => r.DepositAppliedOrderId, targetOrder.Id)
                .SetProperty(r => r.UpdatedAt, now));

        var fromResource = await db.PosServiceResources
            .AsTracking().FirstOrDefaultAsync(r => r.Id == sourceSession.ResourceId && r.StoreId == storeId);
        if (fromResource != null)
        {
            fromResource.NeedsCleaning = false;
            fromResource.UpdatedAt = now;
        }

        targetSession.GuestCount = Math.Max(1, targetSession.GuestCount + Math.Max(1, sourceSession.GuestCount));
        RecalcOrderTotals(sourceOrder);
        RecalcOrderTotals(targetOrder);
        // Lịch đặt sắp tới của bàn nguồn giữ nguyên (xem chuyển bàn).
        await db.SaveChangesAsync();

        NotifyFloorChanged(storeId, "merge",
            orderId: targetOrder.Id, resourceId: targetSession.ResourceId, sessionId: targetSession.Id);
        return Ok(AppResponse<object>.Success(new
        {
            targetSessionId = targetSession.Id,
            targetOrderId = targetOrder.Id,
            mergedLines = moveLines.Count,
            guestCount = targetSession.GuestCount,
            targetLockVersion = targetOrder.LockVersion,
        }));
    }

    [HttpPut("resource-sessions/{id:guid}/guests")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("guests", "session")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> SetGuestCount(Guid id, [FromBody] GuestCountDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (session == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (!IsSessionLive(session.Status))
            return BadRequest(AppResponse<object>.Fail("Phiên đã đóng"));
        if (session.SaleOrderId.HasValue)
        {
            var guestOrder = await db.PosSaleOrders.AsNoTracking()
                .FirstOrDefaultAsync(o => o.Id == session.SaleOrderId && o.StoreId == storeId && o.Deleted == null);
            if (guestOrder != null
                && PosFloorOpGuard.Check(guestOrder, FloorActor(dto.DeviceId, dto.DeviceName), null) is { } lockErr)
                return Conflict(AppResponse<object>.Fail(lockErr));
        }
        session.GuestCount = Math.Max(1, dto.GuestCount);
        session.UpdatedAt = DateTime.UtcNow;
        session.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { guestCount = session.GuestCount }));
    }

    [HttpPost("resource-sessions/{id:guid}/request-bill")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> RequestBill(Guid id, [FromQuery] bool requested = true)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (requested && await RequireProvisionalBillAsync(storeId) is { } denied)
            return denied;

        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.Deleted == null);
        if (session == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));

        // Nếu phiên đã đóng / lệch store → chuyển sang phiên Open/Paused đang sống của bàn.
        var live = session;
        var isLive = (live.Status == PosResourceSessionStatus.Open
                      || live.Status == PosResourceSessionStatus.Paused)
                     && (live.StoreId == storeId || live.StoreId == Guid.Empty);
        if (!isLive)
        {
            live = await db.PosResourceSessions
                .AsTracking().Where(s => s.ResourceId == session.ResourceId && s.Deleted == null
                    && (s.StoreId == storeId || s.StoreId == Guid.Empty)
                    && (s.Status == PosResourceSessionStatus.Open
                        || s.Status == PosResourceSessionStatus.Paused))
                .OrderByDescending(s => s.StartedAt)
                .FirstOrDefaultAsync();
            if (live == null)
                return BadRequest(AppResponse<object>.Fail(
                    "Phiên bàn đã đóng — mở lại bàn rồi in tạm tính"));
        }

        if (live.StoreId == Guid.Empty)
            live.StoreId = storeId;
        live.BillRequested = requested;
        live.UpdatedAt = DateTime.UtcNow;
        live.UpdatedBy = CurrentUserEmail;
        if (requested) await SnapshotProvisionalBillAsync(storeId, live);
        await db.SaveChangesAsync();
        NotifyFloorChanged(storeId, "requestBill",
            resourceId: live.ResourceId, sessionId: live.Id);
        return Ok(AppResponse<object>.Success(new
        {
            billRequested = live.BillRequested,
            sessionId = live.Id,
            resourceId = live.ResourceId,
        }));
    }

    /// <summary>
    /// Ghi lại lần in tạm tính: lần đầu lúc nào, ai in, số lần, và SỐ TIỀN LỚN NHẤT đã in cho khách
    /// (tổng các đơn tạm của bàn — app lưu đơn trước khi in). Thanh toán thấp hơn số này = giảm sau tạm tính.
    /// </summary>
    async Task SnapshotProvisionalBillAsync(Guid storeId, PosResourceSession live)
    {
        var total = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft
                && (o.ResourceSessionId == live.Id || o.Id == live.SaleOrderId))
            .SumAsync(o => (decimal?)o.Total) ?? 0m;
        live.BillRequestedAt ??= DateTime.UtcNow;
        live.BillRequestedBy = PosCancelAuditHelper.Clip(CurrentUserEmail, 200);
        live.BillRequestCount++;
        if (total > (live.BillRequestedTotal ?? 0m)) live.BillRequestedTotal = total;
    }

    /// Đánh dấu tạm tính theo bàn (lấy phiên Open đang sống) — đường tin cậy cho sơ đồ.
    [HttpPost("service-resources/{id:guid}/request-bill")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> RequestBillByResource(
        Guid id, [FromQuery] bool requested = true)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (requested && await RequireProvisionalBillAsync(storeId) is { } denied)
            return denied;

        var live = await db.PosResourceSessions
            .AsTracking().Where(s => s.ResourceId == id && s.Deleted == null
                && (s.StoreId == storeId || s.StoreId == Guid.Empty)
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .OrderByDescending(s => s.StartedAt)
            .FirstOrDefaultAsync();
        if (live == null)
            return NotFound(AppResponse<object>.Fail("Bàn không có phiên đang mở"));

        if (live.StoreId == Guid.Empty)
            live.StoreId = storeId;
        live.BillRequested = requested;
        live.UpdatedAt = DateTime.UtcNow;
        live.UpdatedBy = CurrentUserEmail;
        if (requested) await SnapshotProvisionalBillAsync(storeId, live);
        await db.SaveChangesAsync();
        NotifyFloorChanged(storeId, "requestBill",
            resourceId: live.ResourceId, sessionId: live.Id);
        return Ok(AppResponse<object>.Success(new
        {
            billRequested = live.BillRequested,
            sessionId = live.Id,
            resourceId = live.ResourceId,
        }));
    }

    [HttpPost("service-resources/{id:guid}/clean")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("clean", "resource")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> MarkCleaned(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var resource = await db.PosServiceResources
            .AsTracking().FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (resource == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy"));

        var now = DateTime.UtcNow;
        resource.NeedsCleaning = false;
        resource.UpdatedAt = now;
        resource.UpdatedBy = CurrentUserEmail;

        // Đóng luôn phiên orphan còn sót (đơn đã TT) — tránh bàn kẹt «cần dọn».
        var live = await db.PosResourceSessions
            .AsTracking().Where(s => s.ResourceId == id && s.StoreId == storeId && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .ToListAsync();
        foreach (var s in live)
        {
            var orderOk = false;
            if (s.SaleOrderId.HasValue)
            {
                orderOk = await db.PosSaleOrders.AsNoTracking().AnyAsync(o =>
                    o.Id == s.SaleOrderId && o.StoreId == storeId
                    && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft);
            }
            if (orderOk) continue; // còn đơn tạm thật — không đóng khi chỉ «đã dọn»
            s.Status = PosResourceSessionStatus.Closed;
            s.EndedAt = now;
            s.UpdatedAt = now;
            s.UpdatedBy = CurrentUserEmail;
        }

        await db.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new
        {
            cleaned = true,
            needsCleaning = false,
            closedOrphans = live.Count(s => s.Status == PosResourceSessionStatus.Closed),
        }));
    }

    /// <summary>
    /// Ghi chú in bếp = tên topping nối bằng dấu phẩy, rồi tới ghi chú dòng —
    /// giữ đúng định dạng «noteWithToppings» của app để phiếu in từ sơ đồ bàn
    /// và phiếu in từ màn bán hàng nhìn giống nhau.
    /// </summary>
    static string? KitchenNoteText(string? toppingsJson, string? lineNote) =>
        PosSaleStockHelper.FormatToppingKitchenNote(toppingsJson, lineNote);

    /// <summary>Đánh dấu món đã báo chế biến / gửi bếp (theo dòng hoặc tất cả chưa gửi).</summary>
    [HttpPost("resource-sessions/{id:guid}/kitchen-send")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> KitchenSend(Guid id, [FromBody] KitchenSendDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (await RequireRestaurantKitchenAsync(storeId) is { } denied)
            return denied;
        // 2 máy cùng báo bếp 1 bàn: trước đây cả hai đọc thấy phần chưa gửi → 2 phiếu bếp.
        return await RunFloorOpAsync(storeId, () => KitchenSendCore(id, dto, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> KitchenSendCore(Guid id, KitchenSendDto? dto, Guid storeId)
    {
        var session = await db.PosResourceSessions
            .AsTracking().FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (session == null || !session.SaleOrderId.HasValue)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên/đơn"));

        await PosFloorOpGuard.LockOrderRowsAsync(db, [session.SaleOrderId]);
        var order = await db.PosSaleOrders
            .AsTracking().FirstOrDefaultAsync(o => o.Id == session.SaleOrderId && o.StoreId == storeId
                && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn"));

        var lockDisplay = LockDisplayName;
        var actor = new PosDraftLockHelper.LockActor(
            CurrentUserId, EmployeeId, lockDisplay, dto?.DeviceId, dto?.DeviceName);
        var lockErr = PosDraftLockHelper.EnsureCanMutate(order, actor, expectedLockVersion: null);
        if (lockErr != null)
            return Conflict(AppResponse<object>.Fail(lockErr));

        // Báo lại cùng mã (mất mạng lúc trả kết quả lần trước): server đã đánh dấu
        // «đã gửi» nhưng máy chưa nhận được danh sách để in → trả lại đúng lần đó.
        // Không trả lại thì máy nhận «đã gửi hết» và phiếu bếp mất hẳn.
        var kitchenRequestId = PosIdempotency.Normalize(dto?.RequestId);
        if (kitchenRequestId != null
            && kitchenRequestId == order.KitchenSendRequestId
            && PosKitchenSendReplay.TryRead(order.KitchenSendReplayJson) is { } replay)
        {
            return Ok(AppResponse<object>.Success(new
            {
                sentLines = replay.SentLines,
                sentQty = replay.SentQty,
                sentItems = replay.SentItems,
                orderNo = order.OrderNo,
                orderNote = PosOrderNoteText.ForLabel(order.Note),
                guestCount = session.GuestCount,
                alreadyAllSent = false,
                replayed = true,
                saleOrderId = session.SaleOrderId,
                kitchenSentAt = replay.KitchenSentAt,
                lockVersion = order.LockVersion,
                message = "Đã báo bếp (gửi lại lần trước)",
            }));
        }

        // Ghim máy nếu khóa cũ thiếu device (client mới).
        PosDraftLockHelper.StampDeviceIfMissing(order, actor);

        // Hết TTL / chưa khóa → chiếm quyền máy đang báo bếp.
        if (!PosDraftLockHelper.IsHeldBy(order, actor))
        {
            var acquireErr = PosDraftLockHelper.TryAcquire(
                order, actor, force: false, bumpVersion: true);
            if (acquireErr != null)
                return Conflict(AppResponse<object>.Fail(acquireErr));
        }

        var lines = await db.PosSaleOrderLines
            .AsTracking().Where(l => l.SaleOrderId == session.SaleOrderId && l.StoreId == storeId && l.Deleted == null)
            .ToListAsync();

        var now = DateTime.UtcNow;
        var sent = 0;
        decimal sentQty = 0;
        // Màn sơ đồ bàn không giữ giỏ hàng nên không tự dựng được phiếu bếp.
        // Trả đúng phần vừa báo để client in — trước đây server đánh dấu đã gửi
        // mà không phiếu nào ra giấy, và vì đã gửi nên mở bàn ra cũng không in lại.
        var sentItems = new List<object>();
        var newlySent = new List<PosSaleOrderLine>();
        // Combo: phiếu in phải có món con — trước chỉ tên combo.
        var comboParts = await PosKdsController.ComboPartsAsync(db, storeId, lines.Select(l => (Guid?)l.ProductId));
        foreach (var line in lines)
        {
            if (dto?.LineIds is { Count: > 0 } && !dto.LineIds.Contains(line.Id))
                continue;
            // Chỉ báo phần chưa gửi — tránh in trùng bill cùng món/qty.
            var pending = line.Qty - line.KitchenSentQty;
            // Món đã báo vừa đổi topping / ghi chú: phiếu chỉ ghi phần chênh lệch, không tính là món mới.
            var addOn = line.KitchenSentQty > 0
                ? PosKitchenContent.ChangeNote(line.KitchenSentContent, line.ToppingsJson, line.LineNote)
                : null;
            if (pending <= 0 && addOn == null)
            {
                line.KitchenContentPending = false;
                continue;
            }
            var sentBefore = line.KitchenSentQty;
            if (addOn != null)
            {
                sentItems.Add(new
                {
                    productId = line.ProductId,
                    productName = PosKitchenContent.AddOnPrefix + line.ProductName,
                    qty = sentBefore,
                    unitName = line.UnitName,
                    note = addOn,
                    sentBefore,
                    // Hai lần bổ sung khác nhau cho cùng dòng là hai phiếu — mã chống trùng gồm cả nội dung.
                    lineId = $"{line.Id}+{Convert.ToHexString(System.Security.Cryptography.MD5.HashData(System.Text.Encoding.UTF8.GetBytes(addOn)))[..8]}",
                });
                line.KitchenAddOnNote = addOn;
                PosKitchenKdsHelper.OnAddOn(line);
            }
            line.KitchenSentContent = PosKitchenContent.Serialize(line.ToppingsJson, line.LineNote);
            line.KitchenContentPending = false;
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
            sent++;
            if (pending <= 0) continue;
            line.KitchenSentQty = line.Qty;
            line.KitchenSentAt = now;
            PosKitchenKdsHelper.OnSent(line, sentBefore);
            newlySent.Add(line);
            sentQty += pending;
            sentItems.Add(new
            {
                productId = line.ProductId,
                productName = line.ProductName,
                qty = pending,
                unitName = line.UnitName,
                note = PosKdsController.KitchenNoteWithCombo(
                    PosKdsController.ComboComponents(comboParts, line.ProductId, pending),
                    KitchenNoteText(line.ToppingsJson, line.LineNote)),
                // Mốc phần đã báo trước đó + id dòng — client ghép vào mã chống
                // trùng. Thêm phần mới sinh dòng mới nên hai lần báo cùng «1
                // phần»; thiếu hai khóa này thì phiếu sau bị nuốt.
                sentBefore,
                lineId = line.Id,
            });
        }

        var kitchenRound = PosKitchenKdsHelper.StampRound(lines, newlySent);
        if (sent > 0)
        {
            PosDraftLockHelper.BumpVersionOnly(order, now);
            if (kitchenRequestId != null)
            {
                order.KitchenSendRequestId = kitchenRequestId;
                order.KitchenSendReplayJson = PosKitchenSendReplay.Serialize(sent, sentQty, sentItems, now);
            }
        }

        await db.SaveChangesAsync();
        NotifyFloorChanged(storeId, "kitchenSend",
            orderId: session.SaleOrderId, resourceId: session.ResourceId, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new
        {
            sentLines = sent,
            sentQty,
            sentItems,
            orderNo = order.OrderNo,
            // Sơ đồ bàn không giữ giỏ: ghi chú đơn và số khách in trên phiếu bếp lấy ở đây.
            orderNote = PosOrderNoteText.ForLabel(order.Note),
            guestCount = session.GuestCount,
            alreadyAllSent = sent == 0,
            saleOrderId = session.SaleOrderId,
            kitchenSentAt = now,
            // Số phiên máy chủ vừa gán — máy bán dùng số này, không tự đoán «lớn nhất trong giỏ + 1».
            kitchenRound,
            lockVersion = order.LockVersion,
            message = sent == 0
                ? "Không có món mới — các món đã báo bếp rồi"
                : $"Đã báo {sent} dòng ({sentQty:0.###} phần) lên bếp",
        }));
    }

    // Thiết lập sơ đồ (khu / bàn / vị trí) = quyền Sửa «Thiết lập SBOX»; thu ngân / phục vụ chỉ thao tác bán.
    // Chỉ cập nhật các bàn có trong danh sách — bàn không gửi lên giữ nguyên vị trí.
    [HttpPut("service-resources/layout")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SaveLayout([FromBody] LayoutBatchDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (dto?.Items == null || dto.Items.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Không có vị trí"));

        var saved = 0;
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        foreach (var item in dto.Items)
        {
            if (item.Id == Guid.Empty) continue;
            // ExecuteUpdate ghi thẳng DB — không phụ thuộc change-tracker.
            var n = await db.PosServiceResources
                .AsTracking().Where(r => r.Id == item.Id && r.StoreId == storeId && r.Deleted == null)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(r => r.LayoutX, item.LayoutX)
                    .SetProperty(r => r.LayoutY, item.LayoutY)
                    .SetProperty(r => r.LayoutW, item.LayoutW ?? 120)
                    .SetProperty(r => r.LayoutH, item.LayoutH ?? 100)
                    .SetProperty(r => r.UpdatedAt, now)
                    .SetProperty(r => r.UpdatedBy, by));
            saved += n;
        }

        if (saved == 0)
            return BadRequest(AppResponse<object>.Fail(
                "Không khớp bàn nào — kiểm tra id / cửa hàng"));

        return Ok(AppResponse<object>.Success(new { saved }));
    }

    public record KitchenVoidLineDto(
        Guid? ProductId,
        string ProductName,
        decimal Qty,
        string? UnitName = null,
        string? LineNote = null,
        decimal? UnitPrice = null);

    public record KitchenVoidBatchDto(
        List<KitchenVoidLineDto> Lines,
        Guid? SaleOrderId = null,
        string? OrderNo = null,
        Guid? ResourceSessionId = null,
        Guid? ServiceResourceId = null,
        string? ResourceName = null,
        bool Printed = true,
        string? DeviceName = null,
        string? Reason = null,
        string? DetailNote = null,
        // Máy gửi lúc mất mạng (không chờ kết quả): món đã hủy trên máy → không từ chối vì thiếu lý do, ghi «Không ghi lý do».
        bool Replay = false,
        // Giờ hủy thật trên máy (gửi lại sau khi có mạng) — báo cáo ghi đúng giờ, gửi lại lần 2 không ra phiếu đôi.
        DateTime? VoidedAt = null);

    /// <summary>Ghi phiếu hủy món đã báo bếp (đối soát / chống gian lận sau tạm tính).</summary>
    [HttpPost("kitchen-voids")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> CreateKitchenVoids([FromBody] KitchenVoidBatchDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (dto.Lines == null || dto.Lines.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Không có dòng hủy"));
        var reason = dto.Reason?.Trim();
        if (dto.Replay)
            reason = await PosCancelReasonPolicy.ReasonForReplayAsync(db, storeId, reason);
        else if (await PosCancelReasonPolicy.RequireReasonAsync(db, storeId, reason, "hủy món") is { } needReason)
            return BadRequest(AppResponse<object>.Fail(needReason));

        var afterBill = false;
        if (dto.ResourceSessionId.HasValue)
        {
            var sess = await db.PosResourceSessions.AsNoTracking()
                .FirstOrDefaultAsync(s => s.Id == dto.ResourceSessionId && s.StoreId == storeId
                    && s.Deleted == null);
            afterBill = sess?.BillRequested == true;
        }
        var now = DateTime.UtcNow;
        var replayAt = dto.Replay ? PosKitchenVoidReplay.ClampVoidedAt(dto.VoidedAt, now) : null;
        string? replayNote = null;
        if (await PosAfterBillApproval.DenyAsync(db, HttpContext, storeId, dto.ResourceSessionId, CurrentUserRole,
                "hủy món") is { } needApproval)
        {
            // Gửi lại sau khi mất mạng: món ĐÃ bỏ khỏi đơn trên máy, từ chối chỉ làm mất dấu vết → ghi kèm cảnh báo cho chủ.
            if (!dto.Replay) return BadRequest(AppResponse<object>.Fail(needApproval));
            replayNote = PosKitchenVoidReplay.NoApprovalNote;
        }
        if (dto.Replay)
            replayNote = string.Join(" · ", new[] { PosKitchenVoidReplay.OfflineNote, replayNote }.Where(x => x != null));

        // Giá trị món hủy: trước đây luôn 0đ → báo cáo «Hủy món bếp» không biết thất thoát bao nhiêu.
        // Ưu tiên giá máy bán gửi lên → đơn giá dòng trong đơn → giá bán của hàng hóa.
        var productIds = dto.Lines.Where(l => l.ProductId.HasValue).Select(l => l.ProductId!.Value).Distinct().ToList();
        var orderPrices = dto.SaleOrderId is Guid soId && productIds.Count > 0
            ? (await db.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.SaleOrderId == soId && l.StoreId == storeId && productIds.Contains(l.ProductId))
                .Select(l => new { l.ProductId, l.UnitPrice, l.Qty, l.LineTotal })
                .ToListAsync())
                .GroupBy(l => l.ProductId)
                .ToDictionary(g => g.Key, g => g.Max(l => l.Qty > 0 ? l.LineTotal / l.Qty : l.UnitPrice))
            : new Dictionary<Guid, decimal>();
        var basePrices = productIds.Count > 0
            ? await db.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && productIds.Contains(p.Id))
                .Select(p => new { p.Id, p.BasePrice })
                .ToDictionaryAsync(p => p.Id, p => p.BasePrice)
            : new Dictionary<Guid, decimal>();
        decimal PriceOf(KitchenVoidLineDto l) =>
            l.UnitPrice is > 0 ? l.UnitPrice.Value
            : l.ProductId is Guid pid && orderPrices.TryGetValue(pid, out var op) && op > 0 ? op
            : l.ProductId is Guid pid2 ? basePrices.GetValueOrDefault(pid2) : 0;
        var amounts = new Dictionary<PosKitchenVoidSlip, decimal>();

        var who = CurrentUserEmail;
        var deviceName = dto.DeviceName?.Trim();
        if (deviceName is { Length: > 120 }) deviceName = deviceName[..120];
        // Gửi lại cùng giờ hủy (lần trước tới máy chủ nhưng máy mất mạng lúc nhận kết quả) → bỏ dòng đã ghi.
        var already = replayAt is DateTime at
            ? (await db.PosKitchenVoidSlips.AsNoTracking()
                .Where(v => v.StoreId == storeId && v.VoidedAt == at && v.DeviceName == deviceName && v.Deleted == null)
                .Select(v => new { v.ProductName, v.Qty })
                .ToListAsync())
                .Select(v => PosKitchenVoidReplay.Key(v.ProductName, v.Qty))
                .ToList()
            : [];
        var rows = new List<PosKitchenVoidSlip>();
        foreach (var line in dto.Lines.Where(l => l.Qty > 0 && !string.IsNullOrWhiteSpace(l.ProductName)))
        {
            if (already.Remove(PosKitchenVoidReplay.Key(line.ProductName.Trim(), line.Qty))) continue;
            var slip = new PosKitchenVoidSlip
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                SaleOrderId = dto.SaleOrderId,
                OrderNo = dto.OrderNo?.Trim(),
                ResourceSessionId = dto.ResourceSessionId,
                ServiceResourceId = dto.ServiceResourceId,
                ResourceName = dto.ResourceName?.Trim(),
                ProductId = line.ProductId,
                ProductName = line.ProductName.Trim(),
                UnitName = line.UnitName?.Trim(),
                Qty = line.Qty,
                LineNote = line.LineNote?.Trim(),
                Reason = reason,
                DetailNote = PosKitchenVoidReplay.Note(
                    PosAfterBillApproval.ApproverNote(HttpContext, dto.DetailNote?.Trim()), replayNote),
                AfterBillRequested = afterBill,
                Printed = dto.Printed,
                VoidedAt = replayAt ?? now,
                VoidedBy = who,
                DeviceName = deviceName,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = who,
            };
            PosCancelAuditHelper.ClipSlip(slip);
            amounts[slip] = Math.Round(PriceOf(line) * line.Qty, 0, MidpointRounding.AwayFromZero);
            rows.Add(slip);
        }
        if (rows.Count == 0)
        {
            if (replayAt != null && dto.Lines.Any(l => l.Qty > 0 && !string.IsNullOrWhiteSpace(l.ProductName)))
                return Ok(AppResponse<object>.Success(new { created = 0, duplicate = true, afterBillRequested = afterBill }));
            return BadRequest(AppResponse<object>.Fail("Không có dòng hủy hợp lệ"));
        }

        db.PosKitchenVoidSlips.AddRange(rows);
        foreach (var r in rows)
        {
            PosCancelAuditHelper.Add(db, new PosCancelReturnAudit
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ActionType = PosCancelAuditHelper.KitchenVoid,
                Reason = r.Reason,
                DetailNote = r.DetailNote,
                AfterProvisionalBill = afterBill,
                SaleOrderId = r.SaleOrderId,
                OrderNo = r.OrderNo,
                ResourceSessionId = r.ResourceSessionId,
                ServiceResourceId = r.ServiceResourceId,
                ResourceName = r.ResourceName,
                ProductId = r.ProductId,
                ProductName = r.ProductName,
                UnitName = r.UnitName,
                Qty = r.Qty,
                Amount = amounts.GetValueOrDefault(r),
                OccurredAt = r.VoidedAt,
                Actor = who,
                DeviceName = r.DeviceName,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = who,
            });
        }
        await db.SaveChangesAsync();
        var tableLabel = (dto.ResourceName ?? "").Trim();
        var voice = string.Join(". ", rows.Select(r =>
        {
            var q = r.Qty == decimal.Truncate(r.Qty)
                ? ((long)r.Qty).ToString()
                : r.Qty.ToString("0.###");
            return $"Thông báo hủy {q} món {tableLabel} {r.ProductName}".Trim();
        }));
        NotifyFloorChanged(storeId, "kitchenVoid",
            orderId: dto.SaleOrderId,
            resourceId: dto.ServiceResourceId,
            sessionId: dto.ResourceSessionId,
            tableName: tableLabel,
            message: voice);
        // Phiếu hủy gửi lại sau khi có mạng: máy có thể đang chọn chi nhánh khác → báo theo chi nhánh của bàn.
        var tableBranch = dto.ServiceResourceId is Guid voidTable
            ? await db.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == voidTable && r.StoreId == storeId).Select(r => r.BranchId).FirstOrDefaultAsync()
            : null;
        // Cảnh báo chủ / quản lý (SBOX BOSS): hủy món đã báo bếp — một thông báo cho cả lượt hủy.
        await PosNotificationHelper.NotifyKitchenVoidAsync(notifications, db, storeId,
            dto.SaleOrderId, dto.OrderNo, tableLabel,
            rows.Select(r => (r.ProductName, r.Qty, amounts.GetValueOrDefault(r))).ToList(),
            reason, afterBill, CurrentUserId, branchId: tableBranch ?? HttpContext.BranchContext()?.CurrentBranchId);
        return Ok(AppResponse<object>.Success(new
        {
            created = rows.Count,
            afterBillRequested = afterBill,
            ids = rows.Select(r => r.Id).ToList(),
        }));
    }

    [HttpGet("kitchen-voids")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListKitchenVoids(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] bool? afterBillOnly = null,
        [FromQuery] bool? beforeBillOnly = null,
        [FromQuery] Guid? resourceId = null,
        [FromQuery] string? resourceName = null,
        [FromQuery] string? voidedBy = null,
        [FromQuery] int take = 200)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));

        var q = db.PosKitchenVoidSlips.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null);
        if (from.HasValue) q = q.Where(x => x.VoidedAt >= from.Value.ToUniversalTime());
        if (to.HasValue) q = q.Where(x => x.VoidedAt <= to.Value.ToUniversalTime());
        if (afterBillOnly == true) q = q.Where(x => x.AfterBillRequested);
        if (beforeBillOnly == true) q = q.Where(x => !x.AfterBillRequested);
        if (resourceId.HasValue) q = q.Where(x => x.ServiceResourceId == resourceId);
        if (!string.IsNullOrWhiteSpace(resourceName))
        {
            var rn = resourceName.Trim().ToLower();
            q = q.Where(x => x.ResourceName != null && x.ResourceName.ToLower().Contains(rn));
        }
        if (!string.IsNullOrWhiteSpace(voidedBy))
        {
            var vb = voidedBy.Trim().ToLower();
            q = q.Where(x => x.VoidedBy != null && x.VoidedBy.ToLower().Contains(vb));
        }

        take = Math.Clamp(take, 1, 500);
        var list = await q.OrderByDescending(x => x.VoidedAt).Take(take)
            .Select(x => new
            {
                x.Id,
                x.OrderNo,
                x.SaleOrderId,
                x.ServiceResourceId,
                x.ResourceName,
                x.ProductName,
                x.UnitName,
                x.Qty,
                x.LineNote,
                x.Reason,
                x.DetailNote,
                x.AfterBillRequested,
                x.Printed,
                x.VoidedAt,
                x.VoidedBy,
                x.DeviceName,
            })
            .ToListAsync();

        return Ok(AppResponse<object>.Success(new
        {
            items = list,
            afterBillCount = list.Count(x => x.AfterBillRequested),
            beforeBillCount = list.Count(x => !x.AfterBillRequested),
        }));
    }

    /// <summary>
    /// Lịch sử hủy món / hủy đơn / hủy đơn tạm / xóa đơn / trả hàng / hủy phiếu trả (lọc thao tác + trước/sau tạm tính).
    /// Thu ngân chỉ có quyền Bán hàng: chỉ thấy lượt của chính mình; quản lý / người xem hóa đơn, trả hàng: cả cửa hàng.
    /// Tổng số lượt / tiền tính trên TOÀN BỘ kết quả lọc (trước đây tính trên 400 dòng tải về → kỳ dài bị thiếu).
    /// </summary>
    [HttpGet("cancel-return-audits")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListCancelReturnAudits(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? actionType = null,
        [FromQuery] bool? afterBillOnly = null,
        [FromQuery] bool? beforeBillOnly = null,
        [FromQuery] string? actor = null,
        [FromQuery] string? search = null,
        [FromQuery] int take = 300)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));

        var seeAll = await CanSeeAllCancelAuditsAsync(storeId);
        var q = PosCancelAuditHelper.InBranches(db.PosCancelReturnAudits.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null), db, HttpContext.BranchContext());
        if (!seeAll)
        {
            var me = CurrentUserEmail ?? "";
            q = q.Where(x => x.Actor == me);
        }
        if (from.HasValue) q = q.Where(x => x.OccurredAt >= from.Value.ToUniversalTime());
        if (to.HasValue) q = q.Where(x => x.OccurredAt <= to.Value.ToUniversalTime());
        if (afterBillOnly == true) q = q.Where(x => x.AfterProvisionalBill);
        if (beforeBillOnly == true) q = q.Where(x => !x.AfterProvisionalBill);
        if (!string.IsNullOrWhiteSpace(actor))
        {
            // Lọc theo tên hoặc email: nhật ký chỉ lưu email → đổi tên ra email.
            var a = actor.Trim().ToLower();
            var emails = await db.Users.AsNoTracking()
                .Where(u => u.Email != null && ((u.LastName + " " + u.FirstName).ToLower().Contains(a)
                    || (u.FirstName + " " + u.LastName).ToLower().Contains(a)))
                .Select(u => u.Email!.ToLower())
                .Take(200)
                .ToListAsync();
            q = q.Where(x => x.Actor != null && (x.Actor.ToLower().Contains(a) || emails.Contains(x.Actor.ToLower())));
        }
        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = search.Trim().ToLower();
            q = q.Where(x =>
                (x.OrderNo != null && x.OrderNo.ToLower().Contains(s)) ||
                (x.ResourceName != null && x.ResourceName.ToLower().Contains(s)) ||
                (x.ProductName != null && x.ProductName.ToLower().Contains(s)) ||
                (x.Reason != null && x.Reason.ToLower().Contains(s)) ||
                (x.DetailNote != null && x.DetailNote.ToLower().Contains(s)));
        }

        // Tổng theo loại, tính trước khi lọc loại — thẻ KPI luôn đủ các loại.
        var byType = await q.GroupBy(x => new { x.ActionType, x.AfterProvisionalBill })
            .Select(g => new { g.Key.ActionType, g.Key.AfterProvisionalBill, Count = g.Count(), Amount = g.Sum(x => x.Amount) })
            .ToListAsync();

        var at = string.IsNullOrWhiteSpace(actionType) ? null : actionType.Trim();
        if (at != null) q = q.Where(x => x.ActionType == at);

        take = Math.Clamp(take, 1, 500);
        var total = await q.CountAsync();
        var list = await q.OrderByDescending(x => x.OccurredAt).Take(take).ToListAsync();

        // Tên nhân viên thay cho email.
        var actorEmails = list.Where(x => !string.IsNullOrWhiteSpace(x.Actor)).Select(x => x.Actor!.ToLower()).Distinct().ToList();
        var names = actorEmails.Count == 0
            ? new Dictionary<string, string>()
            : (await db.Users.AsNoTracking()
                .Where(u => u.Email != null && actorEmails.Contains(u.Email.ToLower()))
                .Select(u => new { u.Email, u.LastName, u.FirstName })
                .ToListAsync())
                .GroupBy(u => u.Email!.ToLower())
                .ToDictionary(g => g.Key, g => $"{g.First().LastName} {g.First().FirstName}".Trim());
        string? NameOf(string? email) =>
            email != null && names.TryGetValue(email.ToLower(), out var n) && n.Length > 0 ? n : null;

        var types = PosCancelAuditHelper.All.Select(t => new
        {
            actionType = t,
            count = byType.Where(b => b.ActionType == t).Sum(b => b.Count),
            amount = byType.Where(b => b.ActionType == t).Sum(b => b.Amount),
        }).ToList();
        var inType = at == null ? byType : byType.Where(b => b.ActionType == at).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            items = list.Select(x => new
            {
                x.Id,
                x.ActionType,
                x.Reason,
                x.DetailNote,
                x.AfterProvisionalBill,
                x.SaleOrderId,
                x.OrderNo,
                x.ServiceResourceId,
                x.ResourceName,
                x.ProductName,
                x.UnitName,
                x.Qty,
                x.Amount,
                x.OccurredAt,
                x.Actor,
                actorName = NameOf(x.Actor),
                x.DeviceName,
            }),
            total,
            truncated = total > list.Count,
            scope = seeAll ? "store" : "mine",
            totalCount = inType.Sum(b => b.Count),
            totalAmount = inType.Sum(b => b.Amount),
            types,
            kitchenVoidCount = types.First(t => t.actionType == PosCancelAuditHelper.KitchenVoid).count,
            saleCancelCount = types.First(t => t.actionType == PosCancelAuditHelper.SaleCancel).count,
            saleReturnCount = types.First(t => t.actionType == PosCancelAuditHelper.SaleReturn).count,
            afterBillCount = inType.Where(b => b.AfterProvisionalBill).Sum(b => b.Count),
            afterBillAmount = inType.Where(b => b.AfterProvisionalBill).Sum(b => b.Amount),
            beforeBillCount = inType.Where(b => !b.AfterProvisionalBill).Sum(b => b.Count),
        }));
    }

    /// <summary>Xem lịch sử hủy / trả của cả cửa hàng: quản lý, hoặc có quyền xem Hóa đơn / Trả hàng bán.</summary>
    async Task<bool> CanSeeAllCancelAuditsAsync(Guid storeId)
    {
        if (IsManager) return true;
        var svc = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Application.Interfaces.IModulePermissionService>();
        foreach (var module in new[] { "PosSaleOrders", "PosSaleReturns" })
        {
            if (await svc.HasPermissionAsync(CurrentUserId, CurrentUserRole, storeId, module, ModulePermissionAction.View))
                return true;
        }
        return false;
    }

    /// <summary>
    /// Tính lại tổng sau tách bàn / tách bill / gộp — CÙNG công thức lưu đơn (BuildSaleAsync): SubTotal = Σ tiền hàng
    /// trước giảm dòng; Total = Σ thành tiền dòng − giảm đơn − voucher − đổi điểm; VAT / phụ thu tách riêng chia theo tỷ
    /// lệ phần hàng còn lại. Trước đây Total = Σ dòng − giảm đơn (bỏ voucher, điểm, VAT, phụ thu): đơn sau khi tách / gộp
    /// mà chốt bằng «Hoàn tất» ở màn Đơn hàng hoặc tiền về tự hoàn tất thì thu thừa tiền, trong khi điểm vẫn bị trừ.
    /// </summary>
    /// <summary>Tỷ lệ VAT / phụ thu tách riêng trên tiền hàng của đơn (để chia cho hóa đơn tách).</summary>
    /// <summary>Ghi chú đơn chỉ chứa 500 ký tự — dài hơn thì máy chủ báo lỗi, không gộp được bàn.</summary>
    static string Cut(string s, int max) => s.Length > max ? s[..max] : s;

    internal static (decimal Vat, decimal Surcharge) TaxRates(PosSaleOrder order) =>
        order.Total > 0
            ? (Math.Max(0, order.VatAmount) / order.Total, Math.Max(0, order.SurchargeAmount) / order.Total)
            : (0m, 0m);

    internal static void RecalcOrderTotals(PosSaleOrder order, (decimal Vat, decimal Surcharge)? rates = null)
    {
        var lines = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
        var oldBase = order.Total;
        var net = lines.Sum(l => l.LineTotal);
        order.SubTotal = net + lines.Sum(l => Math.Max(0, l.DiscountAmount));
        order.Discount = Math.Min(Math.Max(0, PosOrderDiscountHelper.On(order, net)), net);
        var merchandise = net - order.Discount;
        order.VoucherDiscount = Math.Min(Math.Max(0, order.VoucherDiscount), merchandise);
        if (order.VoucherDiscount <= 0) { order.VoucherId = null; order.VoucherCode = null; order.VoucherDiscount = 0; }
        var afterVoucher = merchandise - order.VoucherDiscount;
        if (order.PointsDiscount > afterVoucher)
        {
            // Phần hàng còn lại nhỏ hơn số tiền đổi điểm → giảm điểm đổi theo tỷ lệ (không trừ điểm cho tiền không dùng).
            var ratio = order.PointsDiscount > 0 ? afterVoucher / order.PointsDiscount : 0;
            order.PointsRedeemed = Math.Floor(order.PointsRedeemed * ratio);
            order.PointsDiscount = afterVoucher;
        }
        order.Total = Math.Max(0, afterVoucher - Math.Max(0, order.PointsDiscount));
        if (rates is { } r)
        {
            order.VatAmount = Math.Round(order.Total * r.Vat, 0, MidpointRounding.AwayFromZero);
            order.SurchargeAmount = Math.Round(order.Total * r.Surcharge, 0, MidpointRounding.AwayFromZero);
        }
        else if (oldBase > 0 && order.Total != oldBase)
        {
            var k = order.Total / oldBase;
            order.VatAmount = Math.Round(Math.Max(0, order.VatAmount) * k, 0, MidpointRounding.AwayFromZero);
            // Phí là số tiền cố định mỗi đơn: tách thì chia theo phần hàng, gộp thêm bàn thì không nhân lên.
            var feeRatio = order.SurchargePercent == 0 ? Math.Min(1m, k) : k;
            order.SurchargeAmount = Math.Round(Math.Max(0, order.SurchargeAmount) * feeRatio, 0, MidpointRounding.AwayFromZero);
        }
        else if (order.Total <= 0)
        {
            order.VatAmount = 0;
            order.SurchargeAmount = 0;
        }
        PosOrderSurchargeHelper.Rescale(order);
        order.UpdatedAt = DateTime.UtcNow;
    }

    /// <param name="ViewerCode">Mã cửa hàng (link chung).</param>
    /// <param name="DeviceCode">Mã máy thu ngân (3–12 chữ/số) — có thì ghi vào link riêng «mã cửa hàng-mã máy»,
    /// link chung chỉ ghi khi máy này giữ link chung. POS bản cũ không gửi → ghi link chung như trước.</param>
    /// <param name="ClaimShared">Máy này giành link chung.</param>
    public record CustomerDisplayStateDto(
        string StateJson, string? ViewerCode = null, string? DeviceCode = null, bool ClaimShared = false);

    /// <summary>POS đẩy trạng thái màn phụ lên server (máy khác mở link vẫn xem được).</summary>
    /// Dùng PosSell Create — thu ngân luôn đẩy được (PosCustomerDisplay kế thừa qua implicit grant).
    [HttpPut("customer-display/state")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> PutCustomerDisplayState(
        [FromBody] CustomerDisplayStateDto dto,
        [FromServices] Microsoft.Extensions.Caching.Distributed.IDistributedCache? dist)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (string.IsNullOrWhiteSpace(dto.StateJson))
            return BadRequest(AppResponse<object>.Fail("Thiếu state"));

        var code = (dto.ViewerCode ?? "").Trim();
        if (code.Length < 4)
            return BadRequest(AppResponse<object>.Fail("Thiếu mã xem màn phụ (viewerCode)"));

        // Mã xem phải là mã của chính cửa hàng (ExtraJson.customerDisplay.viewerCode). Cửa hàng chưa lưu mã (thiết lập
        // cũ, máy tự sinh mã) → vẫn nhận, nhưng không ghi đè mã đang thuộc cửa hàng khác.
        var configured = await ConfiguredViewerCodeAsync(storeId);
        if (configured != null && !string.Equals(configured, code, StringComparison.OrdinalIgnoreCase))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(
                "Mã xem màn phụ không khớp thiết lập cửa hàng — tải lại thiết lập màn hình phụ"));
        var device = (dto.DeviceCode ?? "").Trim();
        if (device.Length > 0)
        {
            if (!ZKTecoADMS.Api.Services.PosCustomerDisplayStateStore.IsValidDeviceCode(device))
                return BadRequest(AppResponse<object>.Fail("Mã máy màn phụ không hợp lệ"));
            var r = await ZKTecoADMS.Api.Services.PosCustomerDisplayStateStore.PublishFromDeviceAsync(
                storeId, code, device, dto.StateJson.Trim(), dto.ClaimShared, dist);
            if (r == null)
                return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(
                    "Mã xem màn phụ đang dùng ở cửa hàng khác — tạo mã mới trong thiết lập màn hình phụ"));
            return Ok(AppResponse<object>.Success(new { ok = true, sharedOwned = r.Value.SharedOwned }));
        }
        if (!ZKTecoADMS.Api.Services.PosCustomerDisplayStateStore.Publish(storeId, code, dto.StateJson.Trim(), dist))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(
                "Mã xem màn phụ đang dùng ở cửa hàng khác — tạo mã mới trong thiết lập màn hình phụ"));
        return Ok(AppResponse<object>.Success(new { ok = true, sharedOwned = true }));
    }

    internal static string CustomerDisplayCodeCacheKey(Guid storeId) => $"pos-cd-viewer-code:{storeId:N}";

    /// <summary>Mã xem màn phụ đã lưu trong thiết lập (null = chưa có). Máy đẩy state liên tục → nhớ 30 giây.</summary>
    async Task<string?> ConfiguredViewerCodeAsync(Guid storeId)
    {
        var cache = HttpContext.RequestServices.GetService<Microsoft.Extensions.Caching.Memory.IMemoryCache>();
        if (cache != null && cache.TryGetValue(CustomerDisplayCodeCacheKey(storeId), out string? hit))
            return hit == "" ? null : hit;
        var extra = await db.PosStoreSellSettings.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .Select(x => x.ExtraJson)
            .FirstOrDefaultAsync();
        var code = ReadViewerCode(extra);
        cache?.Set(CustomerDisplayCodeCacheKey(storeId), code ?? "", new Microsoft.Extensions.Caching.Memory.MemoryCacheEntryOptions
        {
            AbsoluteExpirationRelativeToNow = TimeSpan.FromSeconds(30),
            Size = 1,
        });
        return code;
    }

    internal static string? ReadViewerCode(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return null;
        try
        {
            using var doc = System.Text.Json.JsonDocument.Parse(extraJson);
            if (doc.RootElement.ValueKind != System.Text.Json.JsonValueKind.Object) return null;
            foreach (var p in doc.RootElement.EnumerateObject())
            {
                if (!string.Equals(p.Name, "customerDisplay", StringComparison.OrdinalIgnoreCase)
                    || p.Value.ValueKind != System.Text.Json.JsonValueKind.Object) continue;
                foreach (var f in p.Value.EnumerateObject())
                {
                    if (!string.Equals(f.Name, "viewerCode", StringComparison.OrdinalIgnoreCase)
                        || f.Value.ValueKind != System.Text.Json.JsonValueKind.String) continue;
                    var code = f.Value.GetString()?.Trim();
                    return code is { Length: >= 4 } ? code : null;
                }
            }
        }
        catch (System.Text.Json.JsonException)
        {
        }
        return null;
    }

    /// <summary>Máy đã đăng nhập — đọc state mới nhất của cửa hàng.</summary>
    [HttpGet("customer-display/state")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public ActionResult<AppResponse<object>> GetCustomerDisplayState()
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var json = ZKTecoADMS.Api.Services.PosCustomerDisplayStateStore.GetByStore(storeId);
        return Ok(AppResponse<object>.Success(new { stateJson = json }));
    }

    /// <summary>Máy khác mở link công khai ?v=CODE — không cần đăng nhập.</summary>
    [HttpGet("customer-display/public-state")]
    [Microsoft.AspNetCore.Authorization.AllowAnonymous]
    public async Task<ActionResult<object>> GetCustomerDisplayPublicState(
        [FromQuery] string? code,
        [FromServices] Microsoft.Extensions.Caching.Distributed.IDistributedCache? dist)
    {
        var snap = await ZKTecoADMS.Api.Services.PosCustomerDisplayStateStore.GetSnapshotAsync(code, dist);
        if (snap == null || string.IsNullOrWhiteSpace(snap.Json))
            return NotFound(new { isSuccess = false, message = "Chưa có dữ liệu màn phụ — mở bán hàng trên máy thu ngân trước" });
        // ageSeconds: máy thu ngân đẩy lại 45 giây/lần — màn xem quá 2,5 phút không có bản mới thì che QR / hóa đơn cũ.
        var age = (int)Math.Max(0, (DateTime.UtcNow - snap.UpdatedUtc).TotalSeconds);
        return Ok(new { isSuccess = true, data = new { stateJson = snap.Json, ageSeconds = age } });
    }
}
