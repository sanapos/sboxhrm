using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/cashier-shifts")]
[Authorize]
public class PosCashierShiftsController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public class OpenShiftDto
    {
        public decimal OpeningCash { get; set; }
        public string? Note { get; set; }
    }
    public class CloseShiftDto
    {
        public decimal CountedCash { get; set; }
        public string? Note { get; set; }
    }

    public record ShiftDto(
        Guid Id,
        DateTime OpenedAt,
        string? OpenedByName,
        decimal OpeningCash,
        DateTime? ClosedAt,
        string? ClosedByName,
        decimal? CountedCash,
        decimal? ExpectedCash,
        decimal? Difference,
        string Status,
        string? Note,
        bool Enabled,
        string? BranchName = null);

    /// <summary>
    /// Danh sách ca trong khoảng ngày (phục vụ tổng kết cuối ngày / đối chiếu két).
    /// Không thay thế EOD: EOD vẫn cộng đơn bán theo ngày; mỗi ca là phiếu đếm két riêng.
    /// </summary>
    [HttpGet]
    [RequireModulePermission("PosCashierShift", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> List(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? openedBy,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] Guid? openedByEmployeeId = null)
    {
        var storeId = RequiredStoreId;
        var hour = dayStartHour;
        if (hour == null)
        {
            hour = await db.PosStoreSellSettings.AsNoTracking()
                .Where(s => s.StoreId == storeId && s.Deleted == null)
                .Select(s => (int?)s.ReportDayStartHour)
                .FirstOrDefaultAsync() ?? 0;
        }
        var (fromUtc, toUtc, _, _) = VnTimeHelper.ResolvePosBusinessRange(from, to, hour.Value);

        // Ca giao với kỳ: mở trước khi kỳ kết thúc và (chưa đóng hoặc đóng sau khi kỳ bắt đầu).
        // Trước đây chỉ lấy ca MỞ trong kỳ → ca mở từ hôm trước còn chạy bị «Ca thu ngân trong kỳ (0)».
        var q = OverlappingRange(db.PosCashierShifts.AsNoTracking()
                .Where(s => s.StoreId == storeId && s.Deleted == null), fromUtc, toUtc)
            .ApplyBranchScope(HttpContext.BranchContext());

        // Thu ngân thường chỉ xem ca của mình; quản lý/admin xem cả cửa hàng (hoặc lọc openedBy).
        if (!IsAdmin && !IsManager)
        {
            q = q.Where(s => s.OpenedByUserId == CurrentUserId);
        }
        else if (openedByEmployeeId is Guid empId && empId != Guid.Empty)
        {
            var uid = await db.Employees.AsNoTracking()
                .Where(e => e.Id == empId && e.StoreId == storeId)
                .Select(e => e.ApplicationUserId)
                .FirstOrDefaultAsync();
            var email = openedBy?.Trim();
            q = q.Where(s => (uid != null && s.OpenedByUserId == uid) ||
                             (email != null && email != "" && (s.OpenedByName == email || s.CreatedBy == email)));
        }
        else if (!string.IsNullOrWhiteSpace(openedBy))
        {
            var by = openedBy.Trim();
            q = q.Where(s => s.OpenedByName == by || s.CreatedBy == by);
        }

        var rows = await q.OrderBy(s => s.OpenedAt).ToListAsync();
        var branchNames = await BranchNamesAsync(storeId);
        var list = new List<object>(rows.Count);
        foreach (var s in rows)
        {
            var expected = s.ExpectedCash ?? await ExpectedCashAsync(storeId, s);
            list.Add(Map(s, expected, BranchNameOf(branchNames, s.BranchId)));
        }

        return Ok(AppResponse<object>.Success(new
        {
            enabled = await IsEnabledAsync(storeId),
            items = list,
            count = list.Count,
        }));
    }

    [HttpGet("current")]
    // Ca đang mở của CHÍNH người gọi — màn bán cần để biết có được thanh toán không, nên quyền Bán cũng đủ
    // (không mở danh sách ca / két của người khác; bỏ tick «Ca thu ngân» vẫn chặn màn Ca thu ngân).
    [RequireAnyModulePermission(ModulePermissionAction.View, "PosCashierShift", "PosSell")]
    public async Task<ActionResult<AppResponse<object>>> Current()
    {
        var storeId = RequiredStoreId;
        var userId = CurrentUserId;
        var enabled = await IsEnabledAsync(storeId);
        // Mỗi thu ngân (tài khoản) một ca mở — nhiều máy/nhiều người cùng cửa hàng được.
        var open = await db.PosCashierShifts.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null && s.Status == "Open"
                && s.OpenedByUserId == userId)
            .OrderByDescending(s => s.OpenedAt)
            .FirstOrDefaultAsync();
        if (open == null)
        {
            return Ok(AppResponse<object>.Success(new
            {
                enabled,
                open = false,
                shift = (object?)null,
            }));
        }
        var b = await PosShiftCashHelper.ComputeAsync(db, open, HttpContext.BranchContext()?.HeadquarterBranchId);
        return Ok(AppResponse<object>.Success(new
        {
            enabled,
            open = true,
            shift = Map(open, b.ExpectedCash, BranchNameOf(await BranchNamesAsync(storeId), open.BranchId)),
            // Thành phần «tiền mặt kỳ vọng» để thu ngân đối chiếu từng nguồn khi đếm két.
            cashBreakdown = new
            {
                openingCash = b.OpeningCash,
                saleCash = b.SaleCash,
                debtCash = b.DebtCash,
                depositCash = b.DepositCash,
                otherCashIn = b.OtherCashIn,
                refundCash = b.RefundCash,
                depositRefundCash = b.DepositRefundCash,
                otherCashOut = b.OtherCashOut,
                expectedCash = b.ExpectedCash,
            },
        }));
    }

    [HttpPost("open")]
    [RequireModulePermission("PosCashierShift", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> Open([FromBody] OpenShiftDto? dto)
    {
        var storeId = RequiredStoreId;
        var userId = CurrentUserId;
        if (!await IsEnabledAsync(storeId))
            return BadRequest(AppResponse<object>.Fail("Chưa bật ca thu ngân trong thiết lập POS"));
        var exists = await db.PosCashierShifts.AsNoTracking()
            .AnyAsync(s => s.StoreId == storeId && s.Deleted == null && s.Status == "Open"
                && s.OpenedByUserId == userId);
        if (exists)
            return BadRequest(AppResponse<object>.Fail("Bạn đang có ca mở — đóng ca trước khi mở ca mới"));

        var now = DateTime.UtcNow;
        var shift = new PosCashierShift
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            OpenedAt = now,
            OpenedByUserId = userId,
            OpenedByName = CurrentUserEmail,
            OpeningCash = Math.Max(0, dto?.OpeningCash ?? 0),
            Note = dto?.Note?.Trim(),
            Status = "Open",
            IsActive = true,
            CreatedAt = now,
            CreatedBy = CurrentUserEmail,
        };
        db.PosCashierShifts.Add(shift);
        try
        {
            await db.SaveChangesAsync();
        }
        catch (DbUpdateException ex) when (IsOpenShiftConflict(ex))
        {
            return BadRequest(AppResponse<object>.Fail("Bạn đang có ca mở — đóng ca trước khi mở ca mới"));
        }
        return Ok(AppResponse<object>.Success(new
        {
            enabled = true,
            open = true,
            shift = Map(shift, shift.OpeningCash),
        }));
    }

    [HttpPost("{id:guid}/close")]
    [RequireModulePermission("PosCashierShift", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> Close(Guid id, [FromBody] CloseShiftDto? dto,
        [FromServices] ZKTecoADMS.Application.Interfaces.ISystemNotificationService? notifications = null)
    {
        var storeId = RequiredStoreId;
        var shift = await db.PosCashierShifts.AsTracking()
            .FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        // Chỉ chặn theo chi nhánh được phép (không theo chi nhánh đang chọn xem) — người chuyển chi nhánh vẫn đóng được ca của mình.
        if (shift != null && HttpContext.BranchContext() is { StoreUsesBranches: true, AllowedBranchIds: { } allowedShiftBranches }
            && shift.BranchId is Guid shiftBranchId && !allowedShiftBranches.Contains(shiftBranchId))
            shift = null;
        if (shift == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy ca"));
        if (shift.Status != "Open")
            return BadRequest(AppResponse<object>.Fail("Ca đã đóng"));
        // Chỉ đóng ca của chính mình (trừ admin cửa hàng).
        if (shift.OpenedByUserId != CurrentUserId && !IsAdmin && !IsManager)
            return BadRequest(AppResponse<object>.Fail("Chỉ đóng được ca của chính bạn"));

        var counted = Math.Max(0, dto?.CountedCash ?? 0);
        var now = DateTime.UtcNow;
        // Tính «tiền mặt phải có» theo giờ đóng (now) TRƯỚC, rồi ghi MỘT lệnh có điều kiện (còn «Open») gồm cả trạng
        // thái, giờ đóng, số đếm, số phải có, chênh lệch. Trước đây đóng ca bằng một lệnh, tính và ghi số đếm ở lệnh sau:
        // lỗi giữa hai bước (mất kết nối, timeout) → ca «Đã đóng» không có số, bấm đóng lại báo «Ca đã đóng».
        // Phiếu ghi sau giờ đóng (CreatedAt > now) thuộc ca sau — như cũ; hai máy cùng bấm đóng: một lệnh thắng.
        var closingUserId = CurrentUserId;
        var closingBy = CurrentUserEmail;
        var shiftId = shift.Id;
        db.Entry(shift).State = EntityState.Detached;
        shift.ClosedAt = now;
        var expected = await ExpectedCashAsync(storeId, shift);
        var note = string.IsNullOrWhiteSpace(dto?.Note) ? shift.Note : dto!.Note.Trim();
        var claimedClose = await db.PosCashierShifts
            .Where(s => s.Id == shiftId && s.StoreId == storeId && s.Status == "Open")
            .ExecuteUpdateAsync(s => s
                .SetProperty(x => x.Status, "Closed")
                .SetProperty(x => x.ClosedAt, (DateTime?)now)
                .SetProperty(x => x.ClosedByUserId, (Guid?)closingUserId)
                .SetProperty(x => x.ClosedByName, closingBy)
                .SetProperty(x => x.CountedCash, (decimal?)counted)
                .SetProperty(x => x.ExpectedCash, (decimal?)expected)
                .SetProperty(x => x.Difference, (decimal?)(counted - expected))
                .SetProperty(x => x.Note, note)
                .SetProperty(x => x.UpdatedAt, now)
                .SetProperty(x => x.UpdatedBy, closingBy));
        if (claimedClose == 0)
            return BadRequest(AppResponse<object>.Fail("Ca đã đóng"));
        shift.ClosedByUserId = closingUserId;
        shift.ClosedByName = closingBy;
        shift.CountedCash = counted;
        shift.ExpectedCash = expected;
        shift.Difference = counted - expected;
        shift.Status = "Closed";
        shift.Note = note;
        shift.UpdatedAt = now;
        shift.UpdatedBy = closingBy;
        // Cảnh báo chủ / quản lý (SBOX BOSS): đóng ca lệch tiền vượt ngưỡng thiết lập.
        if (notifications != null)
            await ZKTecoADMS.Api.Services.PosNotificationHelper.NotifyCashierShiftDifferenceAsync(notifications, db,
                storeId, shiftId, shift.OpenedByName, expected, counted, closingUserId);
        return Ok(AppResponse<object>.Success(new
        {
            enabled = true,
            open = false,
            shift = Map(shift, expected),
        }));
    }

    async Task<bool> IsEnabledAsync(Guid storeId) =>
        await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => s.EnableCashierShift)
            .FirstOrDefaultAsync();

    /// <summary>Kỳ vọng = đầu ca + phiếu thu tiền mặt − phiếu chi tiền mặt của chính người mở ca trong giờ ca.</summary>
    async Task<decimal> ExpectedCashAsync(Guid storeId, PosCashierShift shift) =>
        (await PosShiftCashHelper.ComputeAsync(db, shift, HttpContext.BranchContext()?.HeadquarterBranchId)).ExpectedCash;

    /// <summary>Ca có giờ làm giao với [fromUtc, toUtc): mở trước khi kỳ hết, chưa đóng hoặc đóng từ đầu kỳ trở đi.</summary>
    internal static IQueryable<PosCashierShift> OverlappingRange(IQueryable<PosCashierShift> q, DateTime fromUtc, DateTime toUtc) =>
        q.Where(s => s.OpenedAt < toUtc && (s.ClosedAt == null || s.ClosedAt >= fromUtc));

    static bool IsOpenShiftConflict(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is Npgsql.PostgresException { SqlState: "23505" })
                return true;
            if (e.Message.Contains("IX_PosCashierShifts_Store_OneOpen", StringComparison.Ordinal)
                || e.Message.Contains("IX_PosCashierShifts_Store_User_OneOpen", StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    /// <summary>Tên chi nhánh để hiện trên ca — chỉ khi cửa hàng có từ 2 chi nhánh (1 chi nhánh thì không cần).</summary>
    async Task<Dictionary<Guid, string>> BranchNamesAsync(Guid storeId)
    {
        var list = await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetStoreBranchesAsync(db, storeId);
        return list.Count > 1 ? list.ToDictionary(b => b.Id, b => b.Name) : [];
    }

    static string? BranchNameOf(Dictionary<Guid, string> names, Guid? branchId) =>
        branchId.HasValue && names.TryGetValue(branchId.Value, out var n) ? n : null;

    static ShiftDto Map(PosCashierShift s, decimal expected, string? branchName = null) => new(
        s.Id, s.OpenedAt, s.OpenedByName, s.OpeningCash,
        s.ClosedAt, s.ClosedByName, s.CountedCash, expected,
        s.CountedCash.HasValue ? s.CountedCash.Value - expected : null,
        s.Status, s.Note, true, branchName);
}
