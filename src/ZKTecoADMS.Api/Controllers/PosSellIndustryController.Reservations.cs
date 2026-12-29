using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Đặt bàn trước — khách + món + cọc; nhận bàn khi khách đến.</summary>
public partial class PosSellIndustryController
{
    /// <summary>Phút grace sau ReservedUntil trước khi đánh NoShow.</summary>
    const int ReservationNoShowGraceMinutes = 15;

    public record ReservationPreOrderItemDto(
        Guid ProductId,
        Guid? VariantId = null,
        string? Name = null,
        decimal Qty = 1,
        decimal UnitPrice = 0,
        string? UnitName = null,
        string? Note = null);

    public record CreateReservationDto(
        Guid ResourceId,
        string CustomerName,
        string? Phone = null,
        int GuestCount = 1,
        Guid? CustomerId = null,
        /// <summary>Giờ khách đến (F&amp;B) hoặc bắt đầu slot (salon).</summary>
        DateTime? ReservedUntil = null,
        /// <summary>Bắt đầu khung giờ hẹn (salon). Null = dùng ReservedUntil hoặc now.</summary>
        DateTime? SlotStart = null,
        int? DurationMinutes = null,
        /// <summary>Khách sạn: số đêm. Ghi đè DurationMinutes = StayNights × 24h.</summary>
        int? StayNights = null,
        Guid? ServiceProductId = null,
        Guid? AssignedEmployeeId = null,
        string? Note = null,
        List<ReservationPreOrderItemDto>? PreOrderItems = null,
        decimal DepositAmount = 0,
        decimal DepositPaid = 0,
        string? DepositPaymentMethod = null,
        Guid? DepositBankAccountId = null,
        string? Occasion = null,
        string? SpecialRequest = null,
        /// <summary>Salon: không chọn thợ → server xếp thợ rảnh (thợ quen trước, rồi người ít việc).</summary>
        bool AutoAssignStaff = false);

    public record UpdateReservationDto(
        Guid ResourceId,
        string CustomerName,
        string? Phone = null,
        int GuestCount = 1,
        Guid? CustomerId = null,
        DateTime? ReservedUntil = null,
        DateTime? SlotStart = null,
        int? DurationMinutes = null,
        int? StayNights = null,
        Guid? ServiceProductId = null,
        Guid? AssignedEmployeeId = null,
        string? Note = null,
        string? Occasion = null,
        string? SpecialRequest = null,
        bool AutoAssignStaff = false);

    public record CollectDepositDto(
        decimal Amount,
        string? PaymentMethod = null,
        Guid? BankAccountId = null,
        /// <summary>Số cọc đã thu máy đang thấy. Khác số trên máy chủ → từ chối (bấm 2 lần, gửi lại khi mạng chậm,
        /// máy khác vừa thu) thay vì cộng thêm một phiếu thu nữa.</summary>
        decimal? ExpectedPaid = null);

    public record CancelReservationDto(
        bool ForfeitDeposit = false,
        bool RefundDeposit = false);

    public record ReservationDto(
        Guid Id,
        Guid ResourceId,
        string ResourceCode,
        string ResourceName,
        string? AreaName,
        string CustomerName,
        string? Phone,
        Guid? CustomerId,
        int GuestCount,
        DateTime ReservedAt,
        DateTime? ReservedUntil,
        string Status,
        string? Note,
        int PreOrderCount,
        string? PreOrderJson,
        decimal DepositAmount,
        decimal DepositPaid,
        string DepositStatus,
        string? DepositPaymentMethod,
        DateTime? DepositPaidAt,
        int? DurationMinutes = null,
        Guid? ServiceProductId = null,
        string? ServiceProductName = null,
        Guid? AssignedEmployeeId = null,
        string? AssignedEmployeeName = null,
        bool IsTimedSlot = false,
        decimal PreOrderValue = 0,
        string? ResourceKind = null,
        Guid? SeatedSessionId = null,
        Guid? OrderId = null,
        string? OrderNo = null,
        string? OrderStatus = null,
        decimal OrderTotal = 0,
        decimal OrderPaid = 0,
        int OrderLineCount = 0,
        DateTime? SeatedAt = null,
        DateTime? CreatedAt = null,
        string? Occasion = null,
        string? SpecialRequest = null);

    [HttpGet("resource-reservations")]
    [RequireModulePermission("PosBooking", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ReservationDto>>>> ListReservations(
        [FromQuery] Guid? resourceId = null,
        [FromQuery] DateTime? day = null,
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] bool includeClosed = false)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<ReservationDto>>.Fail("Thiếu cửa hàng"));

        await ExpireOverdueReservationsAsync(storeId);

        var q = db.PosResourceReservations.AsNoTracking()
            .Include(x => x.Resource)!.ThenInclude(r => r!.Area)
            .Include(x => x.ServiceProduct)
            .Include(x => x.AssignedEmployee)
            .Where(x => x.StoreId == storeId);
        if (!includeClosed)
            q = q.Where(x => x.Deleted == null && x.Status == PosResourceReservationStatus.Booked);
        else
            q = q.Where(x => x.Deleted == null || x.Status != PosResourceReservationStatus.Booked);
        if (resourceId.HasValue)
            q = q.Where(x => x.ResourceId == resourceId.Value);
        if (from.HasValue || to.HasValue)
        {
            var fromSrc = from ?? to ?? DateTime.UtcNow;
            var toSrc = to ?? from ?? DateTime.UtcNow;
            var fromD = VnCalendarDate(fromSrc.Kind == DateTimeKind.Unspecified
                ? DateTime.SpecifyKind(fromSrc, DateTimeKind.Utc)
                : fromSrc.ToUniversalTime());
            var toD = VnCalendarDate(toSrc.Kind == DateTimeKind.Unspecified
                ? DateTime.SpecifyKind(toSrc, DateTimeKind.Utc)
                : toSrc.ToUniversalTime());
            if (toD < fromD) (fromD, toD) = (toD, fromD);
            if ((toD - fromD).TotalDays > 62) toD = fromD.AddDays(62);
            var fromUtc = DateTime.SpecifyKind(fromD.AddHours(-7), DateTimeKind.Utc);
            var toUtc = DateTime.SpecifyKind(toD.AddDays(1).AddHours(-7), DateTimeKind.Utc);
            q = q.Where(x => x.DurationMinutes > 0
                ? x.ReservedAt < toUtc && (x.ReservedUntil ?? x.ReservedAt) >= fromUtc
                : (x.ReservedUntil ?? x.ReservedAt) >= fromUtc && (x.ReservedUntil ?? x.ReservedAt) < toUtc);
        }
        else if (day.HasValue)
        {
            // App gửi ngày lịch (00:00 UTC của ngày đó) → cắt theo ngày VN (UTC+7),
            // trước đây cắt theo UTC nên lịch 0h–7h sáng rơi sang ngày hôm trước.
            var cal = day.Value.Date;
            var d = DateTime.SpecifyKind(cal.AddHours(-7), DateTimeKind.Utc);
            var next = d.AddDays(1);
            // Slot giao ngày: bắt đầu trong ngày, hoặc kết thúc trong ngày, hoặc bao trùm cả ngày.
            q = q.Where(x => x.DurationMinutes > 0
                ? x.ReservedAt < next && (x.ReservedUntil ?? x.ReservedAt) >= d
                : (x.ReservedUntil ?? x.ReservedAt) >= d && (x.ReservedUntil ?? x.ReservedAt) < next);
        }

        var list = (await q.ToListAsync())
            .OrderBy(x => IsHoldBooking(x) ? HoldArrival(x) : x.ReservedAt)
            .ToList();
        return Ok(AppResponse<List<ReservationDto>>.Success(
            await MapReservationsWithOrdersAsync(storeId, list)));
    }

    public record ReservationDayPipelineDto(
        string Date,
        int Booked,
        int Seated,
        int Cancelled,
        int NoShow,
        decimal DepositHeld,
        decimal DepositApplied,
        decimal DepositForfeited,
        decimal PreOrderValue,
        decimal ExpectedRevenue);

    /// <summary>
    /// Doanh thu tạm tính theo ngày đặt (VN). ExpectedRevenue = cọc held + giá món đặt trước (booked).
    /// </summary>
    [HttpGet("resource-reservations/pipeline")]
    [RequireModulePermission("PosBooking", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ReservationPipeline(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));

        await ExpireOverdueReservationsAsync(storeId);

        var fromD = VnCalendarDate((from ?? DateTime.UtcNow).ToUniversalTime());
        var toD = VnCalendarDate((to ?? fromD).ToUniversalTime());
        if (toD < fromD) (fromD, toD) = (toD, fromD);
        if ((toD - fromD).TotalDays > 62) toD = fromD.AddDays(62);

        var fromUtc = DateTime.SpecifyKind(fromD.AddHours(-7), DateTimeKind.Utc);
        var toUtc = DateTime.SpecifyKind(toD.AddDays(1).AddHours(-7), DateTimeKind.Utc);

        var rows = await db.PosResourceReservations.AsNoTracking()
            .Where(x => x.StoreId == storeId
                && (x.DurationMinutes > 0
                    ? x.ReservedAt < toUtc && (x.ReservedUntil ?? x.ReservedAt) >= fromUtc
                    : (x.ReservedUntil ?? x.ReservedAt) >= fromUtc && (x.ReservedUntil ?? x.ReservedAt) < toUtc)
                && (x.Deleted == null || x.Status != PosResourceReservationStatus.Booked))
            .Select(x => new
            {
                // Giữ chỗ: tính vào ngày khách đến (như danh sách lịch), không phải ngày bấm đặt.
                ReservedAt = x.DurationMinutes > 0 ? x.ReservedAt : (x.ReservedUntil ?? x.ReservedAt),
                x.Status,
                x.DepositPaid,
                x.DepositStatus,
                x.PreOrderJson,
            })
            .ToListAsync();

        var byDate = new Dictionary<string, ReservationDayPipelineDto>();
        for (var d = fromD; d <= toD; d = d.AddDays(1))
        {
            var key = d.ToString("yyyy-MM-dd");
            byDate[key] = new ReservationDayPipelineDto(key, 0, 0, 0, 0, 0, 0, 0, 0, 0);
        }

        foreach (var x in rows)
        {
            var key = VnCalendarDate(x.ReservedAt).ToString("yyyy-MM-dd");
            if (!byDate.TryGetValue(key, out var cur)) continue;
            var (_, preVal) = ParsePreOrder(x.PreOrderJson);
            var booked = x.Status == PosResourceReservationStatus.Booked;
            byDate[key] = cur with
            {
                Booked = cur.Booked + (booked ? 1 : 0),
                Seated = cur.Seated + (x.Status == PosResourceReservationStatus.Seated ? 1 : 0),
                Cancelled = cur.Cancelled + (x.Status == PosResourceReservationStatus.Cancelled ? 1 : 0),
                NoShow = cur.NoShow + (x.Status == PosResourceReservationStatus.NoShow ? 1 : 0),
                DepositHeld = cur.DepositHeld
                    + (x.DepositStatus == PosReservationDepositStatus.Held ? x.DepositPaid : 0),
                DepositApplied = cur.DepositApplied
                    + (x.DepositStatus == PosReservationDepositStatus.Applied ? x.DepositPaid : 0),
                DepositForfeited = cur.DepositForfeited
                    + (x.DepositStatus == PosReservationDepositStatus.Forfeited ? x.DepositPaid : 0),
                PreOrderValue = cur.PreOrderValue + (booked ? preVal : 0),
                ExpectedRevenue = cur.ExpectedRevenue
                    + (booked ? preVal + (x.DepositStatus == PosReservationDepositStatus.Held ? x.DepositPaid : 0) : 0),
            };
        }

        var days = byDate.Values.OrderBy(x => x.Date).ToList();
        return Ok(AppResponse<object>.Success(new
        {
            from = fromD.ToString("yyyy-MM-dd"),
            to = toD.ToString("yyyy-MM-dd"),
            days,
            totals = new ReservationDayPipelineDto(
                "total",
                days.Sum(x => x.Booked),
                days.Sum(x => x.Seated),
                days.Sum(x => x.Cancelled),
                days.Sum(x => x.NoShow),
                days.Sum(x => x.DepositHeld),
                days.Sum(x => x.DepositApplied),
                days.Sum(x => x.DepositForfeited),
                days.Sum(x => x.PreOrderValue),
                days.Sum(x => x.ExpectedRevenue)),
        }));
    }

    /// <summary>Lịch trống bàn/phòng theo ngày (đặt trước + phiên đang mở).</summary>
    [HttpGet("resource-reservations/availability")]
    [RequireModulePermission("PosBooking", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ReservationAvailability(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? kind = null)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));

        var fromD = VnCalendarDate((from ?? DateTime.UtcNow).ToUniversalTime());
        var toD = VnCalendarDate((to ?? fromD.AddDays(6)).ToUniversalTime());
        if (toD < fromD) (fromD, toD) = (toD, fromD);
        if ((toD - fromD).TotalDays > 31) toD = fromD.AddDays(31);

        PosResourceKind? kindFilter = null;
        if (!string.IsNullOrWhiteSpace(kind))
        {
            kindFilter = kind.Trim().ToLowerInvariant() switch
            {
                "chair" or "ghe" => PosResourceKind.Chair,
                "room" or "phong" => PosResourceKind.Room,
                "table" or "ban" => PosResourceKind.Table,
                _ => null,
            };
        }

        var resources = await db.PosServiceResources.AsNoTracking()
            .Include(r => r.Area)
            .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive
                && (kindFilter == null || r.ResourceKind == kindFilter.Value))
            .OrderBy(r => r.SortOrder).ThenBy(r => r.Name)
            .ToListAsync();

        var fromUtc = DateTime.SpecifyKind(fromD.AddHours(-7), DateTimeKind.Utc);
        var toUtc = DateTime.SpecifyKind(toD.AddDays(1).AddHours(-7), DateTimeKind.Utc);
        // Gồm lịch đã nhận phòng mà khách còn ở (phiên còn mở): đêm còn lại của lượt ở nhiều đêm vẫn bận — trước đây
        // phòng 101 khách ở 20–23/12 hiện «Trống» từ 21/12.
        var bookings = await db.PosResourceReservations.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null
                && (x.Status == PosResourceReservationStatus.Booked
                    || (x.Status == PosResourceReservationStatus.Seated && x.SeatedSessionId != null))
                && x.ReservedAt < toUtc
                && (x.ReservedUntil ?? x.ReservedAt) >= fromUtc)
            .Select(x => new { x.ResourceId, x.ReservedAt, x.ReservedUntil, x.DurationMinutes, x.Status, x.SeatedSessionId })
            .ToListAsync();

        var liveRows = await db.PosResourceSessions.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .Select(s => new { s.Id, s.ResourceId })
            .ToListAsync();
        var liveSet = liveRows.Select(s => s.ResourceId).ToHashSet();
        var liveSessionIds = liveRows.Select(s => s.Id).ToHashSet();
        bookings = bookings
            .Where(b => b.Status == PosResourceReservationStatus.Booked
                || (b.SeatedSessionId is Guid sid && liveSessionIds.Contains(sid) && b.DurationMinutes is > 0))
            .ToList();
        var todayVn = VnCalendarDate(DateTime.UtcNow);

        var days = new List<string>();
        for (var d = fromD; d <= toD; d = d.AddDays(1))
            days.Add(d.ToString("yyyy-MM-dd"));

        var items = resources.Select(r =>
        {
            var dayMap = days.Select(ds =>
            {
                var day = DateTime.Parse(ds);
                var dayStartUtc = DateTime.SpecifyKind(day.AddHours(-7), DateTimeKind.Utc);
                var dayEndUtc = dayStartUtc.AddDays(1);
                var booked = bookings.Any(b =>
                {
                    if (b.ResourceId != r.Id) return false;
                    if (b.DurationMinutes is not > 0)
                    {
                        // Đặt bàn thường: ReservedAt = lúc bấm đặt, giờ đến = ReservedUntil — trước đây bàn hiện «Đã đặt»
                        // mọi ngày từ hôm bấm đặt tới hôm khách đến.
                        var arrive = b.ReservedUntil ?? b.ReservedAt;
                        return arrive < dayEndUtc && arrive.AddHours(4) >= dayStartUtc;
                    }
                    var end = b.ReservedUntil ?? b.ReservedAt.AddMinutes(b.DurationMinutes.Value);
                    return b.ReservedAt < dayEndUtc && end >= dayStartUtc;
                });
                var occupiedToday = liveSet.Contains(r.Id) && day == todayVn;
                var status = occupiedToday ? "Occupied" : booked ? "Booked" : "Free";
                return new { date = ds, status };
            }).ToList();
            return new
            {
                id = r.Id,
                name = r.Name,
                code = r.Code,
                areaName = r.Area?.Name,
                kind = r.ResourceKind.ToString(),
                days = dayMap,
            };
        }).ToList();

        return Ok(AppResponse<object>.Success(new { from = days.FirstOrDefault(), to = days.LastOrDefault(), days, items }));
    }

    [HttpPost("resource-reservations")]
    [RequireModulePermission("PosBooking", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> CreateReservation(
        [FromBody] CreateReservationDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (dto.DepositPaid > 0 && !await CanHandleDepositAsync())
            return DepositDenied();
        if (string.IsNullOrWhiteSpace(dto.CustomerName) && !dto.CustomerId.HasValue)
            return BadRequest(AppResponse<object>.Fail("Nhập tên khách đặt bàn"));

        await ExpireOverdueReservationsAsync(storeId);

        var resource = await db.PosServiceResources
            .FirstOrDefaultAsync(r => r.Id == dto.ResourceId && r.StoreId == storeId
                && r.Deleted == null && r.IsActive);
        if (resource == null)
            return BadRequest(AppResponse<object>.Fail("Bàn/phòng không hợp lệ"));

        var now = DateTime.UtcNow;
        int? duration = dto.DurationMinutes is > 0 ? dto.DurationMinutes : null;
        if (dto.StayNights is > 0)
            duration = dto.StayNights.Value * 24 * 60;
        PosProduct? serviceProduct = null;
        if (dto.ServiceProductId.HasValue)
        {
            serviceProduct = await db.PosProducts.AsNoTracking()
                .FirstOrDefaultAsync(p => p.Id == dto.ServiceProductId && p.StoreId == storeId
                    && p.Deleted == null && p.IsActive
                    && p.ProductType == PosProductType.Service);
            if (serviceProduct == null)
                return BadRequest(AppResponse<object>.Fail("Dịch vụ không hợp lệ"));
            duration ??= serviceProduct.DefaultDurationMinutes is > 0
                ? serviceProduct.DefaultDurationMinutes
                : 60;
        }

        var isTimed = duration is > 0;
        DateTime slotStart;
        DateTime? slotEnd;
        if (isTimed)
        {
            slotStart = ToUtc(dto.SlotStart ?? dto.ReservedUntil) ?? now;
            slotEnd = slotStart.AddMinutes(duration!.Value);
        }
        else
        {
            slotStart = now;
            slotEnd = ToUtc(dto.ReservedUntil);
        }

        // Xếp thợ: «Tự xếp» chọn thợ có ca, không nghỉ, không trùng — thợ quen trước rồi người ít việc.
        // Chọn tay: vẫn chặn thợ đang bận (lịch khác hoặc khách đang ngồi ghế) khung giờ này.
        var assignedEmployeeId = dto.AssignedEmployeeId;
        string? autoAssignReason = null;
        if (isTimed && (dto.AutoAssignStaff || assignedEmployeeId.HasValue))
        {
            var av = await BuildStaffAvailabilityAsync(
                storeId, VnCalendarDate(slotStart), slotStart, slotEnd, dto.CustomerId, null);
            if (!assignedEmployeeId.HasValue)
            {
                if (av.RecommendedEmployeeId == null)
                    return BadRequest(AppResponse<object>.Fail(
                        "Không còn thợ rảnh khung giờ này — chọn giờ khác hoặc chọn thợ"));
                assignedEmployeeId = av.RecommendedEmployeeId;
                autoAssignReason = av.RecommendedReason;
            }
            else if (av.Items.FirstOrDefault(i => i.EmployeeId == assignedEmployeeId) is { Busy: true } busy)
            {
                return BadRequest(AppResponse<object>.Fail($"{busy.Name} đang bận: {busy.UnavailableReason}"));
            }
        }

        if (assignedEmployeeId.HasValue)
        {
            var empOk = await db.Employees.AnyAsync(e =>
                e.Id == assignedEmployeeId && e.Deleted == null
                && e.WorkStatus != EmployeeWorkStatus.Resigned);
            if (!empOk)
                return BadRequest(AppResponse<object>.Fail("Nhân viên không hợp lệ"));
        }

        await using var bookingTx = await BeginBookingLockAsync(dto.ResourceId, assignedEmployeeId);
        var live = await db.PosResourceSessions.AnyAsync(s =>
            s.ResourceId == dto.ResourceId
            && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused)
            && s.Deleted == null);
        var myWin = BookingWindow(isTimed ? duration : null, slotStart, slotEnd);
        // Bàn đang có khách: chỉ chặn khi khung của lịch mới bắt đầu ngay (đặt bàn tối nay khi trưa đang có khách vẫn được).
        if (live && myWin.Start <= now && myWin.End > now)
            return BadRequest(AppResponse<object>.Fail("Bàn đang mở — không đặt trước được"));

        // Gồm lượt đã nhận phòng còn đang ở (nhiều đêm): trước đây khách A nhận phòng 20–23/12 thì vẫn đặt được khách B
        // vào phòng đó ngày 21/12.
        var liveSessionIds = db.PosResourceSessions
            .Where(s => s.ResourceId == dto.ResourceId && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused))
            .Select(s => s.Id);
        var booked = await db.PosResourceReservations.AsNoTracking()
            .Where(x => x.ResourceId == dto.ResourceId && x.StoreId == storeId
                && x.Deleted == null
                && (x.Status == PosResourceReservationStatus.Booked
                    || (x.Status == PosResourceReservationStatus.Seated && x.DurationMinutes > 0
                        && x.SeatedSessionId != null && liveSessionIds.Contains(x.SeatedSessionId.Value))))
            .Select(x => new { x.ReservedAt, x.ReservedUntil, x.DurationMinutes })
            .ToListAsync();

        {
            // Một bàn nhận nhiều lịch miễn khung bận không chồng nhau (giữ chỗ: ±60′/3h quanh giờ đến).
            var overlap = booked.Any(x =>
            {
                var w = BookingWindow(x.DurationMinutes, x.ReservedAt, x.ReservedUntil);
                return myWin.Start < w.End && w.Start < myWin.End;
            });
            if (overlap)
                return BadRequest(AppResponse<object>.Fail(isTimed
                    ? "Khung giờ trùng đặt trước khác trên bàn/ghế này"
                    : $"Bàn đã có lịch đặt gần giờ này — mỗi lịch giữ bàn từ {HoldBeforeMinutes} phút trước giờ đến tới khoảng {HoldDiningMinutes / 60} tiếng sau"));
        }

        if (isTimed && assignedEmployeeId.HasValue)
        {
            var empBooked = await db.PosResourceReservations.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null
                    && x.Status == PosResourceReservationStatus.Booked
                    && x.AssignedEmployeeId == assignedEmployeeId
                    && x.DurationMinutes != null && x.DurationMinutes > 0)
                .Select(x => new { x.ReservedAt, x.ReservedUntil, x.DurationMinutes })
                .ToListAsync();
            var empOverlap = empBooked.Any(x =>
            {
                var oStart = x.ReservedAt;
                var oEnd = x.ReservedUntil ?? oStart.AddMinutes(x.DurationMinutes ?? 60);
                return slotStart < oEnd && oStart < slotEnd!.Value;
            });
            if (empOverlap)
                return BadRequest(AppResponse<object>.Fail(
                    "Nhân viên đã có lịch hẹn trùng khung giờ"));
        }

        string? preJson = null;
        if (dto.PreOrderItems is { Count: > 0 })
        {
            preJson = JsonSerializer.Serialize(dto.PreOrderItems.Select(i => new
            {
                productId = i.ProductId,
                variantId = i.VariantId,
                name = i.Name,
                qty = i.Qty <= 0 ? 1 : i.Qty,
                unitPrice = i.UnitPrice,
                unitName = i.UnitName,
                note = i.Note,
            }));
        }
        else if (serviceProduct != null)
        {
            preJson = JsonSerializer.Serialize(new[]
            {
                new
                {
                    productId = serviceProduct.Id,
                    variantId = (Guid?)null,
                    name = serviceProduct.Name,
                    qty = 1m,
                    unitPrice = serviceProduct.BasePrice,
                    unitName = serviceProduct.BaseUnitName,
                    note = (string?)null,
                }
            });
        }

        var name = (dto.CustomerName ?? "").Trim();
        string? phone = string.IsNullOrWhiteSpace(dto.Phone) ? null : dto.Phone.Trim();
        if (dto.CustomerId.HasValue)
        {
            var cust = await db.PosCustomers.AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == dto.CustomerId && c.StoreId == storeId && c.Deleted == null);
            if (cust == null)
                return BadRequest(AppResponse<object>.Fail("Khách hàng không hợp lệ"));
            if (string.IsNullOrWhiteSpace(name)) name = cust.Name;
            phone ??= string.IsNullOrWhiteSpace(cust.Phone) ? null : cust.Phone.Trim();
        }
        if (string.IsNullOrWhiteSpace(name))
            return BadRequest(AppResponse<object>.Fail("Nhập tên khách đặt bàn"));

        var depositAmount = Math.Max(0, dto.DepositAmount);
        var depositPaid = Math.Max(0, dto.DepositPaid);
        if (depositPaid > 0 && depositAmount <= 0) depositAmount = depositPaid;
        var depositStatus = depositPaid > 0
            ? PosReservationDepositStatus.Held
            : PosReservationDepositStatus.None;

        var entity = new PosResourceReservation
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ResourceId = resource.Id,
            CustomerId = dto.CustomerId,
            CustomerName = name,
            Phone = phone,
            GuestCount = dto.GuestCount < 1 ? 1 : dto.GuestCount,
            ReservedAt = slotStart,
            ReservedUntil = slotEnd,
            DurationMinutes = duration,
            ServiceProductId = serviceProduct?.Id,
            AssignedEmployeeId = assignedEmployeeId,
            Status = PosResourceReservationStatus.Booked,
            PreOrderJson = preJson,
            Note = string.IsNullOrWhiteSpace(dto.Note) ? null : dto.Note.Trim(),
            Occasion = NormalizeOccasion(dto.Occasion),
            SpecialRequest = TrimMax(dto.SpecialRequest, 500),
            DepositAmount = depositAmount,
            DepositPaid = depositPaid,
            DepositStatus = depositStatus,
            DepositPaymentMethod = depositPaid > 0
                ? (string.IsNullOrWhiteSpace(dto.DepositPaymentMethod)
                    ? "Tiền mặt"
                    : dto.DepositPaymentMethod.Trim())
                : null,
            DepositPaidAt = depositPaid > 0 ? now : null,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            CreatedAt = now,
        };
        db.PosResourceReservations.Add(entity);
        if (depositPaid > 0)
        {
            await PosFinanceSyncHelper.SyncReservationDepositCollectedAsync(
                db, entity, depositPaid, CurrentUserId, dto.DepositBankAccountId);
        }
        await db.SaveChangesAsync();
        await bookingTx.CommitAsync();

        NotifyFloorChanged(storeId, "reservationCreate", resourceId: resource.Id);
        await PosNotificationHelper.NotifyReservationCreatedAsync(
            notifications,
            db,
            storeId,
            entity.Id,
            resource.Name,
            entity.CustomerName,
            entity.Phone,
            entity.ReservedAt,
            entity.GuestCount,
            hasPreOrder: preJson != null,
            fromUserId: CurrentUserId,
            HttpContext.RequestAborted);

        return Ok(AppResponse<object>.Success(new
        {
            id = entity.Id,
            resourceId = resource.Id,
            resourceName = resource.Name,
            customerName = entity.CustomerName,
            customerId = entity.CustomerId,
            guestCount = entity.GuestCount,
            preOrderCount = preJson == null ? 0 : 1,
            depositAmount = entity.DepositAmount,
            depositPaid = entity.DepositPaid,
            depositStatus = entity.DepositStatus.ToString(),
            durationMinutes = entity.DurationMinutes,
            slotStart = entity.ReservedAt,
            slotEnd = entity.ReservedUntil,
            isTimedSlot = entity.IsTimedSlot,
            serviceProductId = entity.ServiceProductId,
            assignedEmployeeId = entity.AssignedEmployeeId,
            assignedEmployeeName = entity.AssignedEmployeeId == null ? null
                : await db.Employees.AsNoTracking().Where(e => e.Id == entity.AssignedEmployeeId)
                    .Select(e => (e.LastName + " " + e.FirstName).Trim()).FirstOrDefaultAsync(),
            autoAssignReason,
        }));
    }

    [HttpPut("resource-reservations/{id:guid}")]
    [RequireModulePermission("PosBooking", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> UpdateReservation(
        Guid id, [FromBody] UpdateReservationDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (string.IsNullOrWhiteSpace(dto.CustomerName) && !dto.CustomerId.HasValue)
            return BadRequest(AppResponse<object>.Fail("Nhập tên khách đặt bàn"));

        var entity = await db.PosResourceReservations.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.Deleted == null
                && (x.StoreId == storeId || x.StoreId == Guid.Empty));
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đặt bàn"));
        if (entity.Status != PosResourceReservationStatus.Booked)
            return BadRequest(AppResponse<object>.Fail("Chỉ sửa lịch còn hiệu lực (chưa nhận bàn / chưa hủy)"));

        var resource = await db.PosServiceResources
            .FirstOrDefaultAsync(r => r.Id == dto.ResourceId && r.StoreId == storeId
                && r.Deleted == null && r.IsActive);
        if (resource == null)
            return BadRequest(AppResponse<object>.Fail("Bàn/phòng không hợp lệ"));

        var now = DateTime.UtcNow;
        int? duration = dto.DurationMinutes is > 0 ? dto.DurationMinutes : null;
        if (dto.StayNights is > 0)
            duration = dto.StayNights.Value * 24 * 60;
        PosProduct? serviceProduct = null;
        if (dto.ServiceProductId.HasValue)
        {
            serviceProduct = await db.PosProducts.AsNoTracking()
                .FirstOrDefaultAsync(p => p.Id == dto.ServiceProductId && p.StoreId == storeId
                    && p.Deleted == null && p.IsActive
                    && p.ProductType == PosProductType.Service);
            if (serviceProduct == null)
                return BadRequest(AppResponse<object>.Fail("Dịch vụ không hợp lệ"));
            duration ??= serviceProduct.DefaultDurationMinutes is > 0
                ? serviceProduct.DefaultDurationMinutes
                : 60;
        }
        duration ??= entity.DurationMinutes;

        var isTimed = duration is > 0;
        DateTime slotStart;
        DateTime? slotEnd;
        if (isTimed)
        {
            slotStart = ToUtc(dto.SlotStart ?? dto.ReservedUntil) ?? entity.ReservedAt;
            slotEnd = slotStart.AddMinutes(duration!.Value);
        }
        else
        {
            slotStart = ToUtc(dto.SlotStart) ?? entity.ReservedAt;
            slotEnd = ToUtc(dto.ReservedUntil) ?? entity.ReservedUntil;
        }

        // Xếp thợ: «Tự xếp» chọn thợ có ca, không nghỉ, không trùng — thợ quen trước rồi người ít việc.
        // Chọn tay: vẫn chặn thợ đang bận (lịch khác hoặc khách đang ngồi ghế) khung giờ này.
        var assignedEmployeeId = dto.AssignedEmployeeId;
        string? autoAssignReason = null;
        if (isTimed && (dto.AutoAssignStaff || assignedEmployeeId.HasValue))
        {
            var av = await BuildStaffAvailabilityAsync(
                storeId, VnCalendarDate(slotStart), slotStart, slotEnd, dto.CustomerId, entity.Id);
            if (!assignedEmployeeId.HasValue)
            {
                if (av.RecommendedEmployeeId == null)
                    return BadRequest(AppResponse<object>.Fail(
                        "Không còn thợ rảnh khung giờ này — chọn giờ khác hoặc chọn thợ"));
                assignedEmployeeId = av.RecommendedEmployeeId;
                autoAssignReason = av.RecommendedReason;
            }
            else if (av.Items.FirstOrDefault(i => i.EmployeeId == assignedEmployeeId) is { Busy: true } busy)
            {
                return BadRequest(AppResponse<object>.Fail($"{busy.Name} đang bận: {busy.UnavailableReason}"));
            }
        }

        if (assignedEmployeeId.HasValue)
        {
            var empOk = await db.Employees.AnyAsync(e =>
                e.Id == assignedEmployeeId && e.Deleted == null
                && e.WorkStatus != EmployeeWorkStatus.Resigned);
            if (!empOk)
                return BadRequest(AppResponse<object>.Fail("Nhân viên không hợp lệ"));
        }

        // Khóa bàn ĐÍCH (bàn kiểm trùng lịch): đổi lịch sang bàn B trước đây khóa bàn cũ → cùng lúc tạo lịch mới trên B
        // không chặn nhau, B bị đặt trùng.
        await using var bookingTx = await BeginBookingLockAsync(dto.ResourceId, assignedEmployeeId ?? entity.AssignedEmployeeId);
        var live = await db.PosResourceSessions.AnyAsync(s =>
            s.ResourceId == dto.ResourceId
            && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused)
            && s.Deleted == null);
        var myWin = BookingWindow(isTimed ? duration : null, slotStart, slotEnd);
        // Bàn đang có khách: chỉ chặn khi khung của lịch mới bắt đầu ngay (đặt bàn tối nay khi trưa đang có khách vẫn được).
        if (live && myWin.Start <= now && myWin.End > now)
            return BadRequest(AppResponse<object>.Fail("Bàn đang mở — không đổi sang khung giờ đang diễn ra"));

        var liveSessionIds = db.PosResourceSessions
            .Where(s => s.ResourceId == dto.ResourceId && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused))
            .Select(s => s.Id);
        var booked = await db.PosResourceReservations.AsNoTracking()
            .Where(x => x.ResourceId == dto.ResourceId && x.StoreId == storeId
                && x.Deleted == null
                && (x.Status == PosResourceReservationStatus.Booked
                    || (x.Status == PosResourceReservationStatus.Seated && x.DurationMinutes > 0
                        && x.SeatedSessionId != null && liveSessionIds.Contains(x.SeatedSessionId.Value)))
                && x.Id != id)
            .Select(x => new { x.ReservedAt, x.ReservedUntil, x.DurationMinutes })
            .ToListAsync();

        {
            // Một bàn nhận nhiều lịch miễn khung bận không chồng nhau (giữ chỗ: ±60′/3h quanh giờ đến).
            var overlap = booked.Any(x =>
            {
                var w = BookingWindow(x.DurationMinutes, x.ReservedAt, x.ReservedUntil);
                return myWin.Start < w.End && w.Start < myWin.End;
            });
            if (overlap)
                return BadRequest(AppResponse<object>.Fail(isTimed
                    ? "Khung giờ trùng đặt trước khác trên bàn/ghế này"
                    : $"Bàn đã có lịch đặt gần giờ này — mỗi lịch giữ bàn từ {HoldBeforeMinutes} phút trước giờ đến tới khoảng {HoldDiningMinutes / 60} tiếng sau"));
        }

        if (isTimed && assignedEmployeeId.HasValue)
        {
            var empBooked = await db.PosResourceReservations.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null
                    && x.Status == PosResourceReservationStatus.Booked
                    && x.AssignedEmployeeId == assignedEmployeeId
                    && x.Id != id
                    && x.DurationMinutes != null && x.DurationMinutes > 0)
                .Select(x => new { x.ReservedAt, x.ReservedUntil, x.DurationMinutes })
                .ToListAsync();
            var empOverlap = empBooked.Any(x =>
            {
                var oStart = x.ReservedAt;
                var oEnd = x.ReservedUntil ?? oStart.AddMinutes(x.DurationMinutes ?? 60);
                return slotStart < oEnd && oStart < slotEnd!.Value;
            });
            if (empOverlap)
                return BadRequest(AppResponse<object>.Fail(
                    "Nhân viên đã có lịch hẹn trùng khung giờ"));
        }

        var name = (dto.CustomerName ?? "").Trim();
        string? phone = string.IsNullOrWhiteSpace(dto.Phone) ? null : dto.Phone.Trim();
        if (dto.CustomerId.HasValue)
        {
            var cust = await db.PosCustomers.AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == dto.CustomerId && c.StoreId == storeId && c.Deleted == null);
            if (cust == null)
                return BadRequest(AppResponse<object>.Fail("Khách hàng không hợp lệ"));
            if (string.IsNullOrWhiteSpace(name)) name = cust.Name;
            phone ??= string.IsNullOrWhiteSpace(cust.Phone) ? null : cust.Phone.Trim();
        }
        if (string.IsNullOrWhiteSpace(name))
            return BadRequest(AppResponse<object>.Fail("Nhập tên khách đặt bàn"));

        if (entity.StoreId == Guid.Empty) entity.StoreId = storeId;
        var oldResourceId = entity.ResourceId;
        entity.ResourceId = resource.Id;
        entity.CustomerId = dto.CustomerId;
        entity.CustomerName = name;
        entity.Phone = phone;
        entity.GuestCount = dto.GuestCount < 1 ? 1 : dto.GuestCount;
        entity.ReservedAt = slotStart;
        entity.ReservedUntil = slotEnd;
        entity.DurationMinutes = duration;
        entity.ServiceProductId = serviceProduct?.Id;
        entity.AssignedEmployeeId = assignedEmployeeId;
        entity.Note = string.IsNullOrWhiteSpace(dto.Note) ? null : dto.Note.Trim();
        entity.Occasion = NormalizeOccasion(dto.Occasion);
        entity.SpecialRequest = TrimMax(dto.SpecialRequest, 500);
        entity.UpdatedAt = now;
        entity.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        await bookingTx.CommitAsync();

        NotifyFloorChanged(storeId, "reservationUpdated", resourceId: entity.ResourceId);
        if (oldResourceId != entity.ResourceId)
            NotifyFloorChanged(storeId, "reservationUpdated", resourceId: oldResourceId);

        return Ok(AppResponse<object>.Success(new
        {
            id = entity.Id,
            resourceId = resource.Id,
            resourceName = resource.Name,
            customerName = entity.CustomerName,
            guestCount = entity.GuestCount,
            slotStart = entity.ReservedAt,
            slotEnd = entity.ReservedUntil,
            durationMinutes = entity.DurationMinutes,
        }));
    }

    static DateTime? ToUtc(DateTime? value)
    {
        if (value == null) return null;
        var v = value.Value;
        return v.Kind switch
        {
            DateTimeKind.Utc => v,
            DateTimeKind.Local => v.ToUniversalTime(),
            _ => DateTime.SpecifyKind(v, DateTimeKind.Utc),
        };
    }

    /// <summary>
    /// Đơn tạm mang cọc đặt chỗ bị hủy / xóa / trả bàn trống (khách nhận bàn rồi bỏ về): cọc về «Đang giữ», lịch về
    /// «Đã đặt» để người có quyền thu/hoàn cọc chọn hoàn hay giữ (mất cọc) như hủy lịch thường. Trước đây cọc treo
    /// «Đã trừ vào đơn» trên đơn đã xóa, lịch «Đã nhận bàn» không hủy được nữa → hoàn tiền khách thì két lệch.
    /// Không tạo phiếu thu / chi: tiền cọc vẫn đang giữ. Gọi trước SaveChanges.
    /// </summary>
    internal static async Task ReleaseAppliedDepositsAsync(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid storeId, Guid orderId, string? by)
    {
        var deps = await db.PosResourceReservations.AsTracking()
            .Where(r => (r.StoreId == storeId || r.StoreId == Guid.Empty) && r.Deleted == null
                        && r.DepositAppliedOrderId == orderId
                        && r.DepositStatus == PosReservationDepositStatus.Applied && r.DepositPaid > 0)
            .ToListAsync();
        var now = DateTime.UtcNow;
        foreach (var d in deps)
        {
            if (d.StoreId == Guid.Empty) d.StoreId = storeId;
            d.DepositStatus = PosReservationDepositStatus.Held;
            d.DepositAppliedOrderId = null;
            if (d.Status == PosResourceReservationStatus.Seated)
            {
                // Giữ SeatedSessionId làm dấu «khách đã đến»: lịch về «Đã đặt» với giờ đã qua — trước đây việc tự đánh
                // «Không đến» (10 phút / lần) tịch thu cọc ngay sau khi trả bàn, thu ngân không kịp chọn hoàn cọc.
                d.Status = PosResourceReservationStatus.Booked;
            }
            d.UpdatedAt = now;
            d.UpdatedBy = by;
        }
    }

    [HttpPost("resource-reservations/{id:guid}/deposit")]
    [StoreWriteQueue]
    [RequireModulePermission("PosBooking", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> CollectDeposit(
        Guid id, [FromBody] CollectDepositDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (dto.BankAccountId.HasValue && !await db.BankAccounts.AnyAsync(b =>
                b.Id == dto.BankAccountId.Value && b.StoreId == storeId && b.IsActive))
            return BadRequest(AppResponse<object>.Fail("Tài khoản nhận tiền không hợp lệ — tải lại danh sách tài khoản"));
        if (dto.Amount <= 0)
            return BadRequest(AppResponse<object>.Fail("Số tiền cọc phải > 0"));
        if (!await CanHandleDepositAsync())
            return DepositDenied();
        // Khóa sơ đồ như nhận bàn: 2 yêu cầu cùng lúc trước đây cùng đọc «đã thu 0» rồi cùng cộng → 2 phiếu thu.
        return await RunFloorOpAsync(storeId, () => CollectDepositCore(id, storeId, dto));
    }

    async Task<ActionResult<AppResponse<object>>> CollectDepositCore(Guid id, Guid storeId, CollectDepositDto dto)
    {
        var entity = await db.PosResourceReservations.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.Deleted == null
                && (x.StoreId == storeId || x.StoreId == Guid.Empty));
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đặt bàn"));
        if (entity.Status != PosResourceReservationStatus.Booked)
            return BadRequest(AppResponse<object>.Fail("Đặt bàn không còn hiệu lực"));
        if (entity.DepositStatus is PosReservationDepositStatus.Applied
            or PosReservationDepositStatus.Refunded
            or PosReservationDepositStatus.Forfeited)
            return BadRequest(AppResponse<object>.Fail("Cọc đã xử lý — không thu thêm"));
        if (dto.ExpectedPaid is { } seen && Math.Abs(seen - entity.DepositPaid) > 0.5m)
            return Conflict(AppResponse<object>.Fail(
                $"Lịch này vừa được thu cọc (đã thu {entity.DepositPaid:N0} đ) — tải lại rồi kiểm tra trước khi thu thêm."));

        if (entity.StoreId == Guid.Empty) entity.StoreId = storeId;
        var now = DateTime.UtcNow;
        entity.DepositPaid += dto.Amount;
        if (entity.DepositAmount < entity.DepositPaid)
            entity.DepositAmount = entity.DepositPaid;
        entity.DepositStatus = PosReservationDepositStatus.Held;
        entity.DepositPaymentMethod = string.IsNullOrWhiteSpace(dto.PaymentMethod)
            ? (entity.DepositPaymentMethod ?? "Tiền mặt")
            : dto.PaymentMethod.Trim();
        entity.DepositPaidAt = now;
        entity.UpdatedAt = now;
        entity.UpdatedBy = CurrentUserEmail;
        await PosFinanceSyncHelper.SyncReservationDepositCollectedAsync(
            db, entity, dto.Amount, CurrentUserId, dto.BankAccountId);
        await db.SaveChangesAsync();

        NotifyFloorChanged(storeId, "reservationDeposit", resourceId: entity.ResourceId);

        return Ok(AppResponse<object>.Success(new
        {
            id = entity.Id,
            depositPaid = entity.DepositPaid,
            depositAmount = entity.DepositAmount,
            depositStatus = entity.DepositStatus.ToString(),
        }));
    }

    /// <summary>
    /// Thu / hoàn / giữ cọc đặt bàn là cầm tiền: cần quyền thanh toán (Bán hàng · Duyệt) hoặc Đặt bàn · Duyệt.
    /// Trước đây chỉ cần Đặt bàn · Thêm — tài khoản Order thu được tiền cọc.
    /// </summary>
    async Task<bool> CanHandleDepositAsync(CancellationToken ct = default) =>
        IsAdmin
        || await permissionService.HasPermissionAsync(
            CurrentUserId, CurrentUserRole, CurrentStoreId, "PosSell", ModulePermissionAction.Approve, ct)
        || await permissionService.HasPermissionAsync(
            CurrentUserId, CurrentUserRole, CurrentStoreId, "PosBooking", ModulePermissionAction.Approve, ct);

    ObjectResult DepositDenied() => StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(
        "Tài khoản không có quyền thu / hoàn cọc — cần quyền thanh toán (Bán hàng · Duyệt) hoặc Đặt bàn · Duyệt."));

    [HttpPost("resource-reservations/{id:guid}/cancel")]
    [StoreWriteQueue]
    [RequireModulePermission("PosBooking", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> CancelReservation(
        Guid id, [FromBody] CancelReservationDto? dto = null)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        // Bấm hủy 2 lần / 2 máy: cả hai thấy «Đã đặt» → 2 phiếu chi hoàn cọc. Khóa dòng đặt bàn rồi mới đọc trạng thái.
        await using var cancelTx = db.Database.ProviderName == "Npgsql.EntityFrameworkCore.PostgreSQL"
                                   && db.Database.CurrentTransaction == null
            ? await db.Database.BeginTransactionAsync()
            : null;
        if (cancelTx != null)
            await db.Database.ExecuteSqlRawAsync(
                "SELECT 1 FROM \"PosResourceReservations\" WHERE \"Id\" = {0} FOR UPDATE", id);
        var entity = await db.PosResourceReservations
            .AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.Deleted == null
                && (x.StoreId == storeId || x.StoreId == Guid.Empty));
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đặt bàn"));
        if (entity.Status != PosResourceReservationStatus.Booked)
            return BadRequest(AppResponse<object>.Fail("Đặt bàn không còn hiệu lực"));

        var now = DateTime.UtcNow;
        if (entity.StoreId == Guid.Empty) entity.StoreId = storeId;
        // Đã thu cọc: người dùng phải chọn hoàn hay giữ — không mặc định mất cọc của khách.
        var hasDeposit = entity.DepositStatus == PosReservationDepositStatus.Held && entity.DepositPaid > 0;
        if (hasDeposit && dto?.RefundDeposit != true && dto?.ForfeitDeposit != true)
            return BadRequest(AppResponse<object>.Fail("Đã thu cọc — chọn hoàn cọc hoặc giữ cọc (mất cọc) khi hủy"));
        if (hasDeposit && !await CanHandleDepositAsync())
            return DepositDenied();
        entity.Status = PosResourceReservationStatus.Cancelled;
        if (hasDeposit)
        {
            if (dto?.RefundDeposit == true)
            {
                entity.DepositStatus = PosReservationDepositStatus.Refunded;
                await PosFinanceSyncHelper.SyncReservationDepositRefundAsync(db, entity, CurrentUserId);
            }
            else
            {
                entity.DepositStatus = PosReservationDepositStatus.Forfeited;
                await PosFinanceSyncHelper.ReclassifyDepositOnForfeitAsync(db, entity);
            }
        }
        // Giữ bản ghi (không xóa mềm): báo cáo hủy / không đến / tiền cọc cần lịch sử.
        entity.IsActive = false;
        entity.UpdatedAt = now;
        entity.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        if (cancelTx != null) await cancelTx.CommitAsync();
        NotifyFloorChanged(storeId, "reservationCancel", resourceId: entity.ResourceId);
        return Ok(AppResponse<object>.Success(new
        {
            cancelled = true,
            id = entity.Id,
            depositStatus = entity.DepositStatus.ToString(),
            depositPaid = entity.DepositPaid,
        }));
    }

    [HttpPost("resource-reservations/expire-noshow")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("reservationNoShow")]
    [RequireModulePermission("PosBooking", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> ExpireNoShows()
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var n = await ExpireOverdueReservationsAsync(storeId);
        return Ok(AppResponse<object>.Success(new { expired = n }));
    }

    /// <summary>Khách đến — mở phiên, gắn món đặt trước + trừ cọc vào đơn Draft.</summary>
    [HttpPost("resource-reservations/{id:guid}/seat")]
    [RequireModulePermission("PosBooking", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> SeatReservation(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        // Một transaction + khóa sơ đồ: trước đây 2 máy (hoặc bấm đúp khi mạng chậm) cùng «Nhận bàn» một lịch → 2 phiên
        // + 2 đơn, cọc trừ trên cả hai; đua với mở bàn / QR cùng bàn cũng ra 2 phiên. Trạng thái lịch đọc lại sau khóa.
        return await RunFloorOpAsync(storeId, () => SeatReservationCore(id, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> SeatReservationCore(Guid id, Guid storeId)
    {
        var booking = await db.PosResourceReservations
            .AsTracking()
            .Include(x => x.Resource)
            .FirstOrDefaultAsync(x => x.Id == id && x.Deleted == null
                && (x.StoreId == storeId || x.StoreId == Guid.Empty));
        if (booking == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đặt bàn"));
        if (booking.Status != PosResourceReservationStatus.Booked)
            return BadRequest(AppResponse<object>.Fail("Đặt bàn không còn hiệu lực"));
        if (booking.StoreId == Guid.Empty) booking.StoreId = storeId;

        var resource = booking.Resource
            ?? await db.PosServiceResources.AsTracking().FirstOrDefaultAsync(r =>
                r.Id == booking.ResourceId && r.StoreId == storeId && r.Deleted == null);
        if (resource == null || !resource.IsActive)
            return BadRequest(AppResponse<object>.Fail("Bàn/phòng không hợp lệ"));

        var block = await ReleaseEmptyWalkInOnResourceAsync(storeId, booking.ResourceId);
        if (block != null)
            return BadRequest(AppResponse<object>.Fail(block));

        try
        {
            var now = DateTime.UtcNow;
            var (orderNo, invoiceSlot) = await AllocateTableDraftNoAsync(storeId);

            var depositNote = booking.DepositStatus == PosReservationDepositStatus.Held
                && booking.DepositPaid > 0
                ? $"Cọc đã thu: {booking.DepositPaid.ToString("#,0", System.Globalization.CultureInfo.GetCultureInfo("vi-VN"))}đ"
                : null;
            var noteParts = new[] { booking.Note, depositNote }
                .Where(s => !string.IsNullOrWhiteSpace(s));
            var orderNote = string.Join(" · ", noteParts);

            var order = new PosSaleOrder
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                OrderNo = orderNo,
                InvoiceSlot = invoiceSlot,
                Status = PosSaleOrderStatus.Draft,
                PaymentMethod = booking.DepositPaymentMethod ?? "Tiền mặt",
                CustomerId = booking.CustomerId,
                CustomerName = string.IsNullOrWhiteSpace(booking.CustomerName)
                    ? "Bán cho người tiêu dùng"
                    : booking.CustomerName,
                ServiceResourceId = resource.Id,
                BranchId = resource.BranchId,
                ServiceStartedAt = now,
                SaleDate = now,
                SalesChannel = "Tại chỗ",
                Note = string.IsNullOrWhiteSpace(orderNote) ? null : orderNote,
                PaidAmount = booking.DepositStatus == PosReservationDepositStatus.Held
                    ? Math.Max(0, booking.DepositPaid)
                    : 0,
                IsActive = true,
                CreatedBy = CurrentUserEmail,
                CreatedAt = now,
            };
            // Không gắn khóa: request nhận bàn không mang deviceId, khóa «chưa ghim máy» khiến chính
            // máy vừa nhận bàn mở đơn ở chế độ Chỉ xem (và «Lấy quyền» bị chặn 45s đầu).
            // Máy mở đơn ngay sau đó tự lấy khóa kèm deviceId như mở bàn thường.
            order.LockVersion = 1;

            db.PosSaleOrders.Add(order);
            await db.SaveChangesAsync();

            var preCount = await ApplyPreOrderLinesAsync(
                storeId, order, booking.PreOrderJson, now,
                assignedEmployeeId: booking.AssignedEmployeeId,
                durationMinutes: booking.DurationMinutes);

            var session = new PosResourceSession
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ResourceId = resource.Id,
                SaleOrderId = order.Id,
                CustomerId = booking.CustomerId,
                StartedAt = now,
                Status = PosResourceSessionStatus.Open,
                GuestCount = booking.GuestCount < 1 ? 1 : booking.GuestCount,
                Note = booking.Note,
                IsActive = true,
                CreatedBy = CurrentUserEmail,
                CreatedAt = now,
            };
            db.PosResourceSessions.Add(session);

            order.ResourceSessionId = session.Id;
            order.UpdatedAt = now;

            // Salon timed: đã có SP dịch vụ từ lịch — không auto-add SP giờ.
            if (!booking.IsTimedSlot)
                await TryAutoAddHourlyLineAsync(storeId, resource, order, now);
            PosOrderSurchargeHelper.Seed(order, (await LoadSellSettingsAsync(storeId))?.ExtraJson);

            booking.Status = PosResourceReservationStatus.Seated;
            booking.SeatedSessionId = session.Id;
            if (booking.DepositStatus == PosReservationDepositStatus.Held && booking.DepositPaid > 0)
            {
                booking.DepositStatus = PosReservationDepositStatus.Applied;
                booking.DepositAppliedOrderId = order.Id;
            }
            booking.UpdatedAt = now;
            booking.UpdatedBy = CurrentUserEmail;

            resource.NeedsCleaning = false;
            resource.UpdatedAt = now;

            await db.SaveChangesAsync();

            NotifyFloorChanged(storeId, "reservationSeat",
                orderId: order.Id, resourceId: resource.Id, sessionId: session.Id);

            return Ok(AppResponse<object>.Success(new
            {
                sessionId = session.Id,
                saleOrderId = order.Id,
                orderNo = order.OrderNo,
                resourceId = resource.Id,
                resourceCode = resource.Code,
                resourceName = resource.Name,
                startedAt = session.StartedAt,
                guestCount = session.GuestCount,
                customerName = order.CustomerName,
                customerId = order.CustomerId,
                preOrderLines = preCount,
                reservationId = booking.Id,
                paidAmount = order.PaidAmount,
                depositApplied = booking.DepositStatus == PosReservationDepositStatus.Applied
                    ? booking.DepositPaid
                    : 0m,
                defaultHourlyRate = resource.DefaultHourlyRate,
            }));
        }
        catch (DbUpdateException ex)
        {
            var detail = ex.InnerException?.Message ?? ex.Message;
            var msg = detail.Contains("23505", StringComparison.Ordinal)
                ? "Mã đơn tạm bị trùng — thử lại lần nữa"
                : "Không nhận bàn được. Thử lại.";
            return BadRequest(AppResponse<object>.Fail(msg));
        }
    }


    /// <summary>
    /// Khóa tư vấn theo bàn (và nhân viên) trong giao dịch — hai người đặt cùng lúc không cùng vượt qua bước kiểm tra trùng khung giờ.
    /// </summary>
    async Task<Microsoft.EntityFrameworkCore.Storage.IDbContextTransaction> BeginBookingLockAsync(Guid resourceId, Guid? employeeId)
    {
        var tx = await db.Database.BeginTransactionAsync();
        var keys = new List<string> { "booking:" + resourceId };
        if (employeeId.HasValue) keys.Add("booking-emp:" + employeeId);
        foreach (var k in keys.OrderBy(x => x, StringComparer.Ordinal))
            await db.Database.ExecuteSqlInterpolatedAsync($"SELECT pg_advisory_xact_lock(hashtextextended({k}, 0))");
        return tx;
    }

    /// <summary>Đánh NoShow các Booked quá ReservedUntil + grace; cọc Held → Forfeited.</summary>
    async Task<int> ExpireOverdueReservationsAsync(Guid storeId)
    {
        var n = await ZKTecoADMS.Api.Services.PosQrMaintenanceBackgroundService.ExpireOverdueReservationsAsync(
            db, storeId, CurrentUserEmail ?? "system", ReservationNoShowGraceMinutes);
        if (n > 0)
            NotifyFloorChanged(storeId, "reservationNoShow");
        return n;
    }

    /// <summary>
    /// Đóng phiên walk-in trống trên bàn để nhận khách đặt.
    /// Còn món → chặn (phải TT / trả trống trước).
    /// </summary>
    async Task<string?> ReleaseEmptyWalkInOnResourceAsync(Guid storeId, Guid resourceId)
    {
        var live = await db.PosResourceSessions.AsTracking()
            .Where(s => s.ResourceId == resourceId && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .ToListAsync();
        if (live.Count == 0) return null;

        var orderIds = live.Where(s => s.SaleOrderId.HasValue)
            .Select(s => s.SaleOrderId!.Value)
            .Distinct()
            .ToList();
        var busyIds = orderIds.Count == 0
            ? new List<Guid>()
            : await db.PosSaleOrderLines.AsNoTracking()
                .Where(l => orderIds.Contains(l.SaleOrderId) && l.Deleted == null)
                .Select(l => l.SaleOrderId)
                .Distinct()
                .ToListAsync();
        if (busyIds.Count > 0)
            return "Bàn đang có món — thanh toán hoặc trả trống trước khi nhận khách đặt";

        var orphanBusy = await db.PosSaleOrders.AsNoTracking()
            .AnyAsync(o => o.StoreId == storeId && o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft
                && o.ServiceResourceId == resourceId
                && o.Lines.Any(l => l.Deleted == null));
        if (orphanBusy)
            return "Bàn đang có món — thanh toán hoặc trả trống trước khi nhận khách đặt";

        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        foreach (var s in live)
        {
            s.Status = PosResourceSessionStatus.Closed;
            s.EndedAt = now;
            s.UpdatedAt = now;
            s.UpdatedBy = by;
        }

        var emptyDraftIds = await db.PosSaleOrders
            .Where(o => o.StoreId == storeId && o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft
                && o.ServiceResourceId == resourceId
                && !o.Lines.Any(l => l.Deleted == null))
            .Select(o => o.Id)
            .ToListAsync();
        if (emptyDraftIds.Count > 0)
        {
            // Cọc lịch trước đã trừ vào đơn trống này → về «Đang giữ» (như trả bàn / đóng phiên). Trước đây cọc treo
            // «Đã trừ vào đơn» trên đơn đã xóa: không trừ vào hóa đơn nào, cũng không hoàn được.
            foreach (var draftId in emptyDraftIds)
                await ReleaseAppliedDepositsAsync(db, storeId, draftId, by);
            await db.PosSaleOrders
                .Where(o => emptyDraftIds.Contains(o.Id))
                .ExecuteUpdateAsync(o => o
                    .SetProperty(x => x.Deleted, now)
                    .SetProperty(x => x.DeletedBy, by)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by)
                    .SetProperty(x => x.ServiceEndedAt, now)
                    .SetProperty(x => x.LockedByUserId, (Guid?)null)
                    .SetProperty(x => x.LockedByEmployeeId, (Guid?)null)
                    .SetProperty(x => x.LockedByDeviceId, (string?)null)
                    .SetProperty(x => x.LockedByDeviceName, (string?)null)
                    .SetProperty(x => x.LockedByDisplayName, (string?)null)
                    .SetProperty(x => x.LockedAt, (DateTime?)null)
                    .SetProperty(x => x.LockExpiresAt, (DateTime?)null));
        }

        await db.SaveChangesAsync();
        return null;
    }

    async Task<int> ApplyPreOrderLinesAsync(
        Guid storeId, PosSaleOrder order, string? preOrderJson, DateTime now,
        Guid? assignedEmployeeId = null, int? durationMinutes = null)
    {
        if (string.IsNullOrWhiteSpace(preOrderJson)) return 0;

        List<ReservationPreOrderItemDto>? items;
        try
        {
            items = JsonSerializer.Deserialize<List<ReservationPreOrderItemDto>>(
                preOrderJson,
                new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
        }
        catch
        {
            return 0;
        }

        if (items == null || items.Count == 0) return 0;

        var productIds = items.Select(i => i.ProductId).Distinct().ToList();
        var products = await db.PosProducts.AsNoTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        decimal subTotal = 0;
        var added = 0;
        foreach (var item in items)
        {
            if (!products.TryGetValue(item.ProductId, out var p)) continue;
            var qty = item.Qty <= 0 ? 1 : item.Qty;
            var unitPrice = item.UnitPrice > 0 ? item.UnitPrice : p.BasePrice;
            var name = string.IsNullOrWhiteSpace(item.Name) ? p.Name : item.Name!.Trim();
            var lineTotal = qty * unitPrice;
            subTotal += lineTotal;
            var isService = p.ProductType == PosProductType.Service;
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                SaleOrderId = order.Id,
                ProductId = p.Id,
                VariantId = item.VariantId,
                ProductName = name,
                UnitName = string.IsNullOrWhiteSpace(item.UnitName) ? p.BaseUnitName : item.UnitName,
                Qty = qty,
                UnitPrice = unitPrice,
                DiscountAmount = 0,
                LineTotal = lineTotal,
                LineNote = string.IsNullOrWhiteSpace(item.Note) ? null : item.Note.Trim(),
                DurationMinutes = isService ? durationMinutes : null,
                AssignedEmployeeId = isService ? assignedEmployeeId : null,
                ServiceStartedAt = isService ? now : null,
                IsActive = true,
                CreatedBy = CurrentUserEmail,
                CreatedAt = now,
            });
            added++;
        }

        order.SubTotal += subTotal;
        order.Total = Math.Max(0, order.SubTotal - order.Discount);
        return added;
    }

    async Task<List<ReservationDto>> MapReservationsWithOrdersAsync(
        Guid storeId, List<PosResourceReservation> list)
    {
        if (list.Count == 0) return [];

        var sessionIds = list
            .Where(x => x.SeatedSessionId != null)
            .Select(x => x.SeatedSessionId!.Value)
            .Distinct()
            .ToList();

        var sessRows = await db.PosResourceSessions.AsNoTracking()
            .Where(s => sessionIds.Contains(s.Id))
            .Select(s => new { s.Id, s.SaleOrderId, s.StartedAt })
            .ToListAsync();
        var sessById = sessRows.ToDictionary(s => s.Id);

        var orderIds = new HashSet<Guid>();
        foreach (var s in sessRows)
            if (s.SaleOrderId is Guid sid) orderIds.Add(sid);
        foreach (var x in list)
            if (x.DepositAppliedOrderId is Guid oid) orderIds.Add(oid);

        var orderRows = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && orderIds.Contains(o.Id))
            .Select(o => new
            {
                o.Id,
                o.OrderNo,
                Status = o.Status.ToString(),
                o.Total,
                o.PaidAmount,
                LineCount = o.Lines.Count(l => l.Deleted == null),
            })
            .ToListAsync();
        var orderById = orderRows.ToDictionary(o => o.Id);

        return list.Select(x =>
        {
            Guid? oid = null;
            DateTime? seatedAt = null;
            // Lịch về «Đã đặt» sau khi trả bàn trống vẫn giữ SeatedSessionId (dấu khách đã đến) — đơn cũ đã xóa, không gắn.
            if (x.Status != PosResourceReservationStatus.Booked
                && x.SeatedSessionId is Guid sessId && sessById.TryGetValue(sessId, out var sess))
            {
                oid = sess.SaleOrderId;
                seatedAt = sess.StartedAt;
            }
            oid ??= x.DepositAppliedOrderId;
            var order = oid is Guid foundId && orderById.TryGetValue(foundId, out var row)
                ? row
                : null;
            return ToReservationDto(x) with
            {
                SeatedSessionId = x.SeatedSessionId,
                OrderId = oid,
                OrderNo = order?.OrderNo,
                OrderStatus = order?.Status,
                OrderTotal = order?.Total ?? 0,
                OrderPaid = order?.PaidAmount ?? 0,
                OrderLineCount = order?.LineCount ?? 0,
                SeatedAt = seatedAt,
                CreatedAt = x.CreatedAt,
                Occasion = x.Occasion,
                SpecialRequest = x.SpecialRequest,
            };
        }).ToList();
    }

    static ReservationDto ToReservationDto(PosResourceReservation x)
    {
        var (preCount, preValue) = ParsePreOrder(x.PreOrderJson);

        string? empName = null;
        if (x.AssignedEmployee != null)
        {
            empName = $"{x.AssignedEmployee.LastName} {x.AssignedEmployee.FirstName}".Trim();
            if (string.IsNullOrWhiteSpace(empName))
                empName = x.AssignedEmployee.EmployeeCode;
        }

        return new ReservationDto(
            x.Id,
            x.ResourceId,
            x.Resource?.Code ?? "",
            x.Resource?.Name ?? "",
            x.Resource?.Area?.Name,
            x.CustomerName,
            x.Phone,
            x.CustomerId,
            x.GuestCount,
            // Đặt bàn giữ chỗ (không thời lượng): DB lưu ReservedAt = lúc bấm đặt, ReservedUntil = giờ khách đến.
            // Mọi màn hiểu ReservedAt là giờ đến → trả giờ đến (lúc đặt xem ở CreatedAt).
            IsHoldBooking(x) ? HoldArrival(x) : x.ReservedAt,
            IsHoldBooking(x) ? null : x.ReservedUntil,
            x.Status.ToString(),
            x.Note,
            preCount,
            x.PreOrderJson,
            x.DepositAmount,
            x.DepositPaid,
            x.DepositStatus.ToString(),
            x.DepositPaymentMethod,
            x.DepositPaidAt,
            x.DurationMinutes,
            x.ServiceProductId,
            x.ServiceProduct?.Name,
            x.AssignedEmployeeId,
            empName,
            x.IsTimedSlot,
            preValue,
            x.Resource?.ResourceKind.ToString(),
            x.SeatedSessionId,
            null,
            null,
            null,
            0,
            0,
            0,
            null,
            x.CreatedAt,
            x.Occasion,
            x.SpecialRequest);
    }

    static string? NormalizeOccasion(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var v = raw.Trim().ToLowerInvariant();
        return v switch
        {
            "birthday" or "sinh nhật" or "sinhnhat" => "birthday",
            "party" or "liên hoan" or "lien hoan" or "lienhoan" or "tiệc" => "party",
            "reunion" or "họp lớp" or "hop lop" or "hoplop" => "reunion",
            "partner" or "đối tác" or "doi tac" or "gặp đối tác" => "partner",
            "other" or "khác" or "khac" => "other",
            _ => v.Length <= 40 ? v : v[..40],
        };
    }

    static string? TrimMax(string? raw, int max)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var t = raw.Trim();
        return t.Length <= max ? t : t[..max];
    }

    static (int Count, decimal Value) ParsePreOrder(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return (0, 0);
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array)
                return (0, 0);
            decimal value = 0;
            var n = 0;
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                n++;
                var qty = el.TryGetProperty("qty", out var q) ? q.GetDecimal()
                    : el.TryGetProperty("Qty", out var q2) ? q2.GetDecimal() : 1m;
                var price = el.TryGetProperty("unitPrice", out var p) ? p.GetDecimal()
                    : el.TryGetProperty("UnitPrice", out var p2) ? p2.GetDecimal() : 0m;
                value += qty * price;
            }
            return (n, value);
        }
        catch
        {
            return (0, 0);
        }
    }

    static DateTime VnCalendarDate(DateTime utc)
    {
        var u = utc.Kind == DateTimeKind.Utc ? utc : DateTime.SpecifyKind(utc, DateTimeKind.Utc);
        return u.AddHours(7).Date;
    }

    /// <summary>
    /// Chọn booking hiển thị trên sơ đồ: slot đang diễn ra → slot sắp tới → classic.
    /// </summary>
    internal static PosResourceReservation? PickFloorBooking(
        IEnumerable<PosResourceReservation> bookings, DateTime nowUtc)
    {
        var list = bookings.ToList();
        if (list.Count == 0) return null;

        var timed = list.Where(b => b.DurationMinutes is > 0).ToList();
        var classic = list.Where(b => b.DurationMinutes is null or <= 0).ToList();

        var current = timed
            .Where(b =>
            {
                var end = FloorBookingEnd(b);
                return b.ReservedAt <= nowUtc && nowUtc < end;
            })
            .OrderBy(b => b.ReservedAt)
            .FirstOrDefault();
        if (current != null) return current;

        var upcoming = timed
            .Where(b => b.ReservedAt > nowUtc)
            .OrderBy(b => b.ReservedAt)
            .FirstOrDefault();
        if (upcoming != null) return upcoming;

        // Giữ chỗ: lịch gần nhất trong ngày (đang trong khung giữ / sắp đến hôm nay / quá giờ chưa xử lý).
        // Lịch ngày khác không chiếm ô bàn hôm nay.
        var endOfToday = DateTime.SpecifyKind(nowUtc.AddHours(7).Date.AddDays(1).AddHours(-7), DateTimeKind.Utc);
        // Hoặc khung giữ đã bắt đầu (khách đến 00:15 → 23:15 hôm trước bàn đã phải hiện «đặt trước»).
        var holdToday = classic
            .Where(b => HoldArrival(b) < endOfToday || BookingWindow(b).Start <= nowUtc)
            .OrderBy(b => Math.Abs((HoldArrival(b) - nowUtc).TotalMinutes))
            .FirstOrDefault();
        if (holdToday != null) return holdToday;
        return timed.OrderByDescending(b => b.ReservedAt).FirstOrDefault();
    }

    /// <summary>Đặt bàn nhà hàng giữ bàn từ bao nhiêu phút trước giờ khách đến.</summary>
    internal const int HoldBeforeMinutes = 60;
    /// <summary>Thời gian một lượt ăn ước tính — khoảng cách tối thiểu giữa hai lịch giữ chỗ cùng bàn.</summary>
    internal const int HoldDiningMinutes = 180;

    /// <summary>
    /// Khung bàn bị chiếm bởi một lịch: có thời lượng → [bắt đầu, kết thúc];
    /// giữ chỗ (nhà hàng) → [giờ đến − 60′, giờ đến + 3h] (không còn giữ bàn từ lúc bấm đặt tới lúc đến).
    /// </summary>
    internal static (DateTime Start, DateTime End) BookingWindow(int? durationMinutes, DateTime reservedAt, DateTime? reservedUntil)
    {
        if (durationMinutes is > 0)
        {
            var end = reservedUntil ?? reservedAt.AddMinutes(durationMinutes.Value);
            if (end <= reservedAt) end = reservedAt.AddMinutes(durationMinutes.Value);
            return (reservedAt, end);
        }
        var arrival = reservedUntil ?? reservedAt;
        return (arrival.AddMinutes(-HoldBeforeMinutes), arrival.AddMinutes(HoldDiningMinutes));
    }

    internal static (DateTime Start, DateTime End) BookingWindow(PosResourceReservation b) =>
        BookingWindow(b.DurationMinutes, b.ReservedAt, b.ReservedUntil);

    /// <summary>Đặt bàn giữ chỗ kiểu nhà hàng: không thời lượng, giữ bàn từ lúc đặt tới giờ khách đến.</summary>
    internal static bool IsHoldBooking(PosResourceReservation b) => b.DurationMinutes is null or <= 0;

    internal static DateTime HoldArrival(PosResourceReservation b) => b.ReservedUntil ?? b.ReservedAt;

    internal static DateTime FloorBookingEnd(PosResourceReservation b)
    {
        var minutes = b.DurationMinutes is > 0 ? b.DurationMinutes.Value : 60;
        var end = b.ReservedUntil ?? b.ReservedAt.AddMinutes(minutes);
        // 23:00–00:00 lưu nhầm until cùng ngày (trước start) → cộng duration.
        if (end <= b.ReservedAt) end = b.ReservedAt.AddMinutes(minutes);
        return end;
    }

    /// <summary>
    /// Heal/open bàn chỉ chạm classic hoặc timed đang chồng phiên — không hủy lịch tương lai.
    /// </summary>
    internal static bool ReservationConflictsWithLiveSession(
        PosResourceReservation b, DateTime sessionStartedAt, DateTime? nowUtc = null)
    {
        var now = nowUtc ?? DateTime.UtcNow;
        if (b.DurationMinutes is null or <= 0)
        {
            var w = BookingWindow(b);
            return sessionStartedAt >= w.Start && sessionStartedAt < w.End;
        }

        var end = b.ReservedUntil ?? b.ReservedAt.AddMinutes(b.DurationMinutes.Value);
        // Phiên mở trong khung slot, hoặc slot đang/đã bắt đầu và phiên sau lúc bắt đầu slot.
        return sessionStartedAt < end
            && sessionStartedAt >= b.ReservedAt.AddMinutes(-1)
            && (now >= b.ReservedAt.AddMinutes(-30) || sessionStartedAt >= b.ReservedAt.AddMinutes(-1));
    }
}
