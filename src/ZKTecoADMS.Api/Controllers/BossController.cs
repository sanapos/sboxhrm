using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// App SBOX BOSS: «Cần duyệt» gộp mọi việc chờ chủ / quản lý xử lý (nghỉ phép, tăng ca, sửa công, chấm công mobile,
/// đổi ca, ca theo giờ, ứng lương, công tác phí, phiếu phạt, phiếu thu chi chờ duyệt) thành MỘT danh sách — app duyệt
/// bằng đúng endpoint duyệt sẵn có của từng loại (giữ chuỗi duyệt nhiều cấp, phiếu thu phạt, sổ quỹ…).
/// «issues»: vấn đề vận hành hôm nay chưa có trong <see cref="OverviewController"/> (ca thu ngân lệch quỹ).
/// </summary>
[ApiController]
[Route("api/boss")]
[Authorize(Policy = PolicyNames.AtLeastManager)]
public class BossController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    const int PerKind = 100;

    /// <summary>Một việc chờ duyệt. <see cref="Kind"/> quyết định endpoint duyệt phía app.</summary>
    public record InboxItem(
        string Kind, string Id, string Title, string Person, string? Detail, decimal? Amount,
        DateTime? When, DateTime CreatedAt, bool Urgent);

    static string Name(string? last, string? first, string? fallback = null)
    {
        var n = $"{last} {first}".Trim();
        return n.Length > 0 ? n : (fallback ?? "Không rõ");
    }

    static string LeaveLabel(LeaveType t) => t switch
    {
        LeaveType.AnnualLeave => "Nghỉ phép năm",
        LeaveType.Holiday => "Nghỉ lễ",
        LeaveType.PersonalPaid => "Nghỉ việc riêng có lương",
        LeaveType.PersonalUnpaid => "Nghỉ không lương",
        LeaveType.SickLeave => "Nghỉ ốm",
        LeaveType.MaternityLeave => "Nghỉ thai sản",
        LeaveType.CompensatoryLeave => "Nghỉ bù",
        LeaveType.LongTermLeave => "Nghỉ dài hạn",
        _ => "Nghỉ",
    };

    static string PenaltyLabel(PenaltyTicketType t) => t switch
    {
        PenaltyTicketType.Late => "Đi trễ",
        PenaltyTicketType.EarlyLeave => "Về sớm",
        PenaltyTicketType.ForgotCheck => "Quên chấm công",
        PenaltyTicketType.UnauthorizedLeave => "Nghỉ không phép",
        PenaltyTicketType.Violation => "Vi phạm nội quy",
        PenaltyTicketType.Repeat => "Tái phạm",
        _ => "Vi phạm",
    };

    static string Dm(DateTime d) => d.ToString("dd/MM");

    [HttpGet("inbox")]
    public async Task<ActionResult<AppResponse<object>>> Inbox(CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var items = new List<InboxItem>();
        var todayVn = VnTimeHelper.NowVn().Date;

        // Quản lý / Trưởng phòng / Thủ kho: chỉ việc của nhân viên CẤP DƯỚI (chốt 14/12/2026). Trước đây thấy đơn nghỉ,
        // ứng lương, phiếu phạt (kèm số tiền) của cả cửa hàng, bấm duyệt mới bị chặn. Admin / Giám đốc / Kế toán: cả cửa hàng.
        var all = SeesWholeStore;
        var subUsers = new List<Guid>();
        var subEmps = new List<Guid>();
        var subKeys = new List<string>();
        var subCodes = new List<string>();
        if (!all)
        {
            var scope = HttpContext.RequestServices.GetRequiredService<IDataScopeService>();
            subEmps = await scope.GetSubordinateEmployeeIdsAsync(CurrentUserId, storeId);
            var userSet = (await scope.GetSubordinateUserIdsAsync(CurrentUserId, storeId)).ToHashSet();
            var mine = await db.Employees.AsNoTracking().Where(e => e.StoreId == storeId && e.ApplicationUserId == CurrentUserId)
                .Select(e => e.Id).ToListAsync(ct);
            subEmps.RemoveAll(mine.Contains); // đơn của chính mình không tự duyệt được
            userSet.Remove(CurrentUserId);
            // Quản lý chưa được giao cấp dưới: nhân viên chi nhánh mình (không chia chi nhánh = cả cửa hàng), cùng luật với danh
            // sách đơn trên web. Họ nhận thông báo «cần duyệt» mà trước đây mở hộp này thì trống. Trưởng phòng: chỉ phòng mình.
            if (subEmps.Count == 0 && userSet.Count == 0 && !IsDepartmentHead)
            {
                var near = db.Employees.AsNoTracking().Where(e => e.StoreId == storeId && e.Deleted == null && !mine.Contains(e.Id));
                if (await ApprovalVisibleEmployeeIdsAsync() is { } visible) near = near.Where(e => visible.Contains(e.Id));
                subEmps = await near.Select(e => e.Id).ToListAsync(ct);
            }
            var emps = await db.Employees.AsNoTracking().Where(e => subEmps.Contains(e.Id))
                .Select(e => new { e.Id, e.EmployeeCode, e.ApplicationUserId }).ToListAsync(ct);
            var keySet = new HashSet<string>(StringComparer.Ordinal);
            foreach (var emp in emps)
            {
                if (emp.ApplicationUserId is Guid uid) userSet.Add(uid);
                keySet.Add(emp.Id.ToString());
                if (!string.IsNullOrWhiteSpace(emp.EmployeeCode)) keySet.Add(emp.EmployeeCode);
            }
            // Lượt chấm công điện thoại lưu mã NV / Id NV / Id tài khoản dạng chuỗi (OdooEmployeeId).
            foreach (var uid in userSet) keySet.Add(uid.ToString());
            subUsers = userSet.ToList();
            subKeys = keySet.ToList();
            subCodes = emps.Where(e => !string.IsNullOrWhiteSpace(e.EmployeeCode)).Select(e => e.EmployeeCode).ToList();
        }

        // ── Máy POS đang chờ duyệt từ xa (hết hạn sau 3 phút) — luôn xếp đầu ──
        items.AddRange(PosRemoteApprovals.Pending(storeId).Where(r => r.ConcernsUser(CurrentUserId)).Select(r => new InboxItem(
            "posApproval", r.Id.ToString(), "Máy bán hàng xin duyệt", r.RequestedBy,
            r.Reason + (string.IsNullOrWhiteSpace(r.Detail) ? "" : $" · {r.Detail}")
                + $" · còn {Math.Max(0, (int)(r.ExpiresAt - DateTime.UtcNow).TotalSeconds)} giây",
            r.Amount, r.CreatedAt, r.CreatedAt, true)));

        // ── Nhân sự ──
        var leaves = await db.Leaves.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == LeaveStatus.Pending)
            // Đơn tạo hộ người không có tài khoản mang tài khoản của người tạo: chủ đơn là EmployeeId.
            .Where(x => all || (x.EmployeeId != null ? subEmps.Contains(x.EmployeeId.Value) : subUsers.Contains(x.EmployeeUserId)))
            .OrderBy(x => x.StartDate).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.Type, x.StartDate, x.EndDate, x.IsHalfShift, x.Reason, x.CreatedAt,
                Owner = db.Employees.Where(e => e.Id == x.EmployeeId).Select(e => new { e.LastName, e.FirstName }).FirstOrDefault(),
                x.EmployeeUser.LastName, x.EmployeeUser.FirstName, x.EmployeeUser.Email,
            })
            .ToListAsync(ct);
        items.AddRange(leaves.Select(x => new InboxItem(
            "leave", x.Id.ToString(), LeaveLabel(x.Type) + (x.IsHalfShift ? " (nửa ca)" : ""),
            x.Owner != null ? Name(x.Owner.LastName, x.Owner.FirstName) : Name(x.LastName, x.FirstName, x.Email),
            (x.StartDate.Date == x.EndDate.Date ? Dm(x.StartDate) : $"{Dm(x.StartDate)} – {Dm(x.EndDate)}")
                + (string.IsNullOrWhiteSpace(x.Reason) ? "" : $" · {x.Reason}"),
            null, x.StartDate, x.CreatedAt, x.StartDate.Date <= todayVn.AddDays(1))));

        // Đăng ký ca / xin ngày nghỉ của nhân viên (trước không có — chủ quán dùng BOSS không thấy).
        var regs = await db.ScheduleRegistrations.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == ScheduleRegistrationStatus.Pending
                        && x.Date >= todayVn)
            .Where(x => all || subUsers.Contains(x.EmployeeUserId))
            .OrderBy(x => x.Date).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.Date, x.IsDayOff, x.Note, x.CreatedAt,
                ShiftName = x.Shift != null ? x.Shift.Name : null,
                x.Employee.LastName, x.Employee.FirstName,
            })
            .ToListAsync(ct);
        items.AddRange(regs.Select(x => new InboxItem(
            "scheduleReg", x.Id.ToString(), x.IsDayOff ? "Đăng ký nghỉ ngày" : $"Đăng ký {x.ShiftName ?? "ca"}",
            Name(x.LastName, x.FirstName),
            $"{Dm(x.Date)}" + (string.IsNullOrWhiteSpace(x.Note) ? "" : $" · {x.Note}"),
            null, x.Date, x.CreatedAt, x.Date.Date <= todayVn.AddDays(1))));

        var overtimes = await db.Overtimes.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == OvertimeStatus.Pending)
            .Where(x => all || subUsers.Contains(x.EmployeeUserId))
            .OrderBy(x => x.Date).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.Date, x.StartTime, x.EndTime, x.PlannedHours, x.Reason, x.CreatedAt,
                x.EmployeeUser.LastName, x.EmployeeUser.FirstName, x.EmployeeUser.Email,
            })
            .ToListAsync(ct);
        items.AddRange(overtimes.Select(x => new InboxItem(
            "overtime", x.Id.ToString(), $"Tăng ca {x.PlannedHours:0.#} giờ",
            Name(x.LastName, x.FirstName, x.Email),
            $"{Dm(x.Date)} {x.StartTime:hh\\:mm}–{x.EndTime:hh\\:mm}"
                + (string.IsNullOrWhiteSpace(x.Reason) ? "" : $" · {x.Reason}"),
            null, x.Date, x.CreatedAt, x.Date.Date <= todayVn)));

        var corrections = await db.AttendanceCorrectionRequests.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == CorrectionStatus.Pending)
            .Where(x => all || (x.EmployeeCode != null && x.EmployeeCode != "" ? subCodes.Contains(x.EmployeeCode) : subUsers.Contains(x.EmployeeUserId)))
            .OrderByDescending(x => x.CreatedAt).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.Action, x.EmployeeName, x.NewDate, x.NewTime, x.OldDate, x.OldTime, x.Reason, x.CreatedAt,
                x.EmployeeUser.LastName, x.EmployeeUser.FirstName,
            })
            .ToListAsync(ct);
        items.AddRange(corrections.Select(x =>
        {
            var d = x.NewDate ?? x.OldDate;
            var t = x.NewTime ?? x.OldTime;
            var action = x.Action switch { CorrectionAction.Add => "Thêm giờ chấm", CorrectionAction.Edit => "Sửa giờ chấm", _ => "Xóa giờ chấm" };
            return new InboxItem(
                "correction", x.Id.ToString(), action,
                string.IsNullOrWhiteSpace(x.EmployeeName) ? Name(x.LastName, x.FirstName) : x.EmployeeName,
                $"{(d.HasValue ? Dm(d.Value) : "")} {(t.HasValue ? t.Value.ToString("hh\\:mm") : "")}".Trim()
                    + (string.IsNullOrWhiteSpace(x.Reason) ? "" : $" · {x.Reason}"),
                null, d, x.CreatedAt, false);
        }));

        var mobile = await db.MobileAttendanceRecords.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == "pending")
            .Where(x => all || subKeys.Contains(x.OdooEmployeeId))
            .OrderByDescending(x => x.PunchTime).Take(PerKind)
            .Select(x => new { x.Id, x.EmployeeName, x.PunchTime, x.LocationName, x.IsOutside, x.RiskLevel, x.OutsideReason, x.CreatedAt })
            .ToListAsync(ct);
        items.AddRange(mobile.Select(x => new InboxItem(
            "mobileAttendance", x.Id.ToString(), x.IsOutside ? "Chấm công ngoài vị trí" : "Chấm công điện thoại",
            x.EmployeeName,
            $"{x.PunchTime:dd/MM HH:mm}"
                + (string.IsNullOrWhiteSpace(x.LocationName) ? "" : $" · {x.LocationName}")
                + (string.IsNullOrWhiteSpace(x.OutsideReason) ? "" : $" · {x.OutsideReason}"),
            null, x.PunchTime, x.CreatedAt, x.RiskLevel == "high")));

        var swaps = await db.ShiftSwapRequests.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == ShiftSwapStatus.TargetAccepted)
            // Cả hai người trong phạm vi mới duyệt được (cùng luật danh sách chờ duyệt trên web).
            .Where(x => all || (subUsers.Contains(x.RequesterUserId) && subUsers.Contains(x.TargetUserId)))
            .OrderBy(x => x.RequesterDate).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.RequesterDate, x.TargetDate, x.Reason, x.CreatedAt,
                RLast = x.RequesterUser.LastName, RFirst = x.RequesterUser.FirstName,
                TLast = x.TargetUser.LastName, TFirst = x.TargetUser.FirstName,
                RShift = x.RequesterShift.Name, TShift = x.TargetShift.Name,
            })
            .ToListAsync(ct);
        items.AddRange(swaps.Select(x => new InboxItem(
            "shiftSwap", x.Id.ToString(), $"Đổi ca với {Name(x.TLast, x.TFirst)}",
            Name(x.RLast, x.RFirst),
            $"{x.RShift} {Dm(x.RequesterDate)} ⇄ {x.TShift} {Dm(x.TargetDate)}"
                + (string.IsNullOrWhiteSpace(x.Reason) ? "" : $" · {x.Reason}"),
            null, x.RequesterDate, x.CreatedAt, x.RequesterDate.Date <= todayVn.AddDays(1))));

        var shifts = await db.Shifts.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == ShiftStatus.Pending)
            .Where(x => all || subUsers.Contains(x.EmployeeUserId))
            .OrderBy(x => x.StartTime).Take(PerKind)
            .Select(x => new { x.Id, x.StartTime, x.EndTime, x.Description, x.CreatedAt, x.EmployeeUser.LastName, x.EmployeeUser.FirstName, x.EmployeeUser.Email })
            .ToListAsync(ct);
        items.AddRange(shifts.Select(x => new InboxItem(
            "shift", x.Id.ToString(), "Đăng ký ca theo giờ", Name(x.LastName, x.FirstName, x.Email),
            $"{x.StartTime:dd/MM HH:mm}–{x.EndTime:HH:mm}"
                + (string.IsNullOrWhiteSpace(x.Description) ? "" : $" · {x.Description}"),
            null, x.StartTime, x.CreatedAt, x.StartTime.Date <= todayVn)));

        // ── Tiền ──
        var advances = await db.AdvanceRequests.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == AdvanceRequestStatus.Pending)
            .Where(x => all || (x.EmployeeUserId != null && subUsers.Contains(x.EmployeeUserId.Value))
                        || (x.EmployeeId != null && subEmps.Contains(x.EmployeeId.Value)))
            .OrderByDescending(x => x.RequestDate).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.Amount, x.Reason, x.RequestDate, x.CreatedAt,
                ELast = x.Employee != null ? x.Employee.LastName : null, EFirst = x.Employee != null ? x.Employee.FirstName : null,
                ULast = x.EmployeeUser != null ? x.EmployeeUser.LastName : null, UFirst = x.EmployeeUser != null ? x.EmployeeUser.FirstName : null,
            })
            .ToListAsync(ct);
        items.AddRange(advances.Select(x => new InboxItem(
            "advance", x.Id.ToString(), "Ứng lương",
            x.ELast != null || x.EFirst != null ? Name(x.ELast, x.EFirst) : Name(x.ULast, x.UFirst),
            string.IsNullOrWhiteSpace(x.Reason) ? null : x.Reason, x.Amount, x.RequestDate, x.CreatedAt, false)));

        var trips = await db.BusinessTripCases.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null
                && (x.Status == BusinessTripCaseStatus.AdvancePending || x.Status == BusinessTripCaseStatus.SettlementPending))
            .Where(x => all || (x.EmployeeUserId != null && subUsers.Contains(x.EmployeeUserId.Value))
                        || (x.EmployeeId != null && subEmps.Contains(x.EmployeeId.Value)))
            .OrderByDescending(x => x.CreatedAt).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.Status, x.Title, x.Destination, x.AdvanceAmount, x.SettledAmount, x.TripFromDate, x.CreatedAt,
                ELast = x.Employee != null ? x.Employee.LastName : null, EFirst = x.Employee != null ? x.Employee.FirstName : null,
            })
            .ToListAsync(ct);
        items.AddRange(trips.Select(x =>
        {
            var settle = x.Status == BusinessTripCaseStatus.SettlementPending;
            return new InboxItem(
                settle ? "tripSettlement" : "tripAdvance", x.Id.ToString(),
                settle ? "Quyết toán công tác" : "Tạm ứng công tác", Name(x.ELast, x.EFirst),
                x.Title + (string.IsNullOrWhiteSpace(x.Destination) ? "" : $" · {x.Destination}"),
                settle ? x.SettledAmount : x.AdvanceAmount, x.TripFromDate, x.CreatedAt, false);
        }));

        var penalties = await db.PenaltyTickets.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == PenaltyTicketStatus.Pending)
            .Where(x => all || subEmps.Contains(x.EmployeeId))
            .OrderByDescending(x => x.ViolationDate).Take(PerKind)
            .Select(x => new { x.Id, x.TicketCode, x.Type, x.Amount, x.ViolationDate, x.MinutesLateOrEarly, x.Description, x.CreatedAt, x.Employee.LastName, x.Employee.FirstName })
            .ToListAsync(ct);
        items.AddRange(penalties.Select(x => new InboxItem(
            "penalty", x.Id.ToString(),
            $"Phạt {PenaltyLabel(x.Type).ToLowerInvariant()}" + (x.MinutesLateOrEarly is > 0 ? $" {x.MinutesLateOrEarly} phút" : ""),
            Name(x.LastName, x.FirstName),
            $"{Dm(x.ViolationDate)} · {x.TicketCode}" + (string.IsNullOrWhiteSpace(x.Description) ? "" : $" · {x.Description}"),
            x.Amount, x.ViolationDate, x.CreatedAt, false)));

        // Trưởng phòng / chức danh không có quyền Thu chi thì không thấy số tiền ở đây (màn Thu chi vốn đã chặn).
        var seesCash = await HasModuleActionAsync("CashTransaction", ModulePermissionAction.View, ct);
        var cash = await db.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(x => seesCash && x.StoreId == storeId && x.Deleted == null && x.IsActive && x.Status == CashTransactionStatus.Pending)
            .OrderByDescending(x => x.TransactionDate).Take(PerKind)
            .Select(x => new
            {
                x.Id, x.Type, x.Amount, x.Description, x.TransactionCode, x.ContactName, x.TransactionDate, x.CreatedAt,
                CLast = x.CreatedByUser != null ? x.CreatedByUser.LastName : null,
                CFirst = x.CreatedByUser != null ? x.CreatedByUser.FirstName : null,
            })
            .ToListAsync(ct);
        items.AddRange(cash.Select(x => new InboxItem(
            "cash", x.Id.ToString(), x.Type == CashTransactionType.Income ? "Phiếu thu chờ duyệt" : "Phiếu chi chờ duyệt",
            x.CLast != null || x.CFirst != null ? Name(x.CLast, x.CFirst) : (x.ContactName ?? "Không rõ"),
            $"{x.TransactionCode} · {x.Description}" + (string.IsNullOrWhiteSpace(x.ContactName) ? "" : $" · {x.ContactName}"),
            x.Amount, x.TransactionDate, x.CreatedAt, false)));

        var ordered = items
            .OrderByDescending(x => x.Kind == "posApproval")
            .ThenByDescending(x => x.Urgent)
            .ThenByDescending(x => x.CreatedAt)
            .ToList();
        var counts = ordered.GroupBy(x => x.Kind).ToDictionary(g => g.Key, g => g.Count());
        return Ok(AppResponse<object>.Success(new { total = ordered.Count, counts, items = ordered }));
    }

    /// <summary>
    /// Nhân viên hôm nay: giờ chấm đầu / cuối của từng người trong phạm vi được xem (chi nhánh đang chọn; quản lý
    /// thì cấp dưới và nhân viên chi nhánh được phép). Lượt chấm nối qua DeviceUser vì Attendance.EmployeeId là khóa DeviceUser.
    /// </summary>
    [HttpGet("staff-today")]
    [RequireModulePermission("Attendance", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> StaffToday(
        [FromServices] IDataScopeService dataScope, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var bctx = HttpContext.BranchContext();
        var hq = bctx?.HeadquarterBranchId ?? Guid.Empty;
        var employees = db.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null && e.WorkStatus != EmployeeWorkStatus.Resigned);
        if (bctx is { StoreUsesBranches: true, FilterBranchId: Guid selected })
            employees = employees.Where(e => (e.BranchId ?? hq) == selected);
        if (!SeesWholeStore)
        {
            var allowed = !IsDepartmentHead && bctx is { StoreUsesBranches: true, AllowedBranchIds: { } a } ? a.ToList() : [];
            var subordinates = await dataScope.GetSubordinateEmployeeIdsAsync(CurrentUserId, storeId);
            employees = employees.Where(e => subordinates.Contains(e.Id) || allowed.Contains(e.BranchId ?? hq));
        }

        // Đi trễ theo ca trong thiết lập lương (trước đây theo lịch xếp ca, trừ ân hạn) — xem BossStaffTodayBuilder.
        var result = await Reports.BossStaffTodayBuilder.BuildAsync(db, storeId, employees, ct);
        return Ok(AppResponse<object>.Success(new
        {
            hasSchedules = result.HasSchedules,
            now = VnTimeHelper.NowVn(),
            staff = result.Staff.Select(r => new
            {
                id = r.Id,
                code = r.Code,
                name = r.Name,
                firstPunch = r.FirstPunch,
                lastPunch = r.LastPunch,
                hasShift = r.HasShift,
                dayOff = r.DayOff,
                shiftName = r.ShiftName,
                shiftStart = r.ShiftStart,
                shiftEnd = r.ShiftEnd,
                lateMinutes = r.LateMinutes,
                onLeave = r.OnLeave,
                leaveHalf = r.LeaveHalf,
                leaveType = r.LeaveType,
            }),
        }));
    }

    /// <summary>Ca thu ngân đóng trong 2 ngày gần nhất bị lệch quỹ (đếm thực tế ≠ máy tính).</summary>
    [HttpGet("issues")]
    public async Task<ActionResult<AppResponse<object>>> Issues(CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var since = DateTime.UtcNow.AddDays(-2);
        var shifts = await db.PosCashierShifts.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(s => s.StoreId == storeId && s.ClosedAt != null && s.ClosedAt >= since
                && s.Difference != null && s.Difference != 0)
            .OrderByDescending(s => s.ClosedAt)
            .Select(s => new
            {
                s.Id, s.OpenedAt, s.ClosedAt, s.OpenedByName, s.ClosedByName, s.ExpectedCash, s.CountedCash, s.Difference, s.Note,
            })
            .Take(50)
            .ToListAsync(ct);
        var openShifts = await db.PosCashierShifts.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .CountAsync(s => s.StoreId == storeId && s.ClosedAt == null && s.OpenedAt < DateTime.UtcNow.AddHours(-16), ct);
        return Ok(AppResponse<object>.Success(new
        {
            cashierDiffs = shifts,
            cashierDiffTotal = shifts.Sum(s => s.Difference ?? 0),
            staleOpenShifts = openShifts,
        }));
    }
}
