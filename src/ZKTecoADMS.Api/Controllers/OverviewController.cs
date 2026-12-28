using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Api.Services.Shipping;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Trang Tổng quan: gom «việc cần xử lý» của HRM + POS trong MỘT lần gọi
/// (trước đây màn tổng quan gọi hơn 30 API lẻ).
/// </summary>
[ApiController]
[Route("api/overview")]
[Authorize(Policy = PolicyNames.AtLeastManager)]
public class OverviewController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public record TodoItem(string Key, string Group, string Label, int Count, string Severity, string? ModuleCode);

    /// <summary>
    /// Đếm việc chờ xử lý. Khối HRM / POS trả về khi gói có module tương ứng
    /// (client lọc tiếp theo quyền người xem).
    /// </summary>
    [HttpGet("todos")]
    public async Task<ActionResult<AppResponse<List<TodoItem>>>> Todos(CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var items = new List<TodoItem>();
        var nowUtc = DateTime.UtcNow;

        // ── HRM ──
        // Quản lý / Trưởng phòng: chỉ đếm việc của người mình quản lý (cùng danh sách ở màn duyệt) — trước đây đếm cả
        // cửa hàng: báo có đơn chờ nhưng mở ra không thấy.
        var visEmps = (await ApprovalVisibleEmployeeIdsAsync())?.ToList();
        var visUsers = (await ApprovalVisibleUserIdsAsync())?.ToList();
        var whole = visEmps == null || visUsers == null;
        List<Guid> emps = visEmps ?? [], users = visUsers ?? [];
        var codes = whole ? [] : await db.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && emps.Contains(e.Id) && e.EmployeeCode != "").Select(e => e.EmployeeCode).ToListAsync(ct);
        var leaves = await db.Leaves.AsNoTracking()
            .Where(x => whole || (x.EmployeeId != null ? emps.Contains(x.EmployeeId.Value) : users.Contains(x.EmployeeUserId)))
            .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.Status == LeaveStatus.Pending, ct);
        // Lượt chấm công điện thoại lưu mã NV / Id hồ sơ / Id tài khoản dạng chuỗi.
        var keys = whole ? [] : codes.Concat(emps.Select(x => x.ToString())).Concat(users.Select(x => x.ToString())).ToList();
        var mobile = await db.MobileAttendanceRecords.AsNoTracking()
            .Where(x => whole || keys.Contains(x.OdooEmployeeId))
            .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.Status == "pending", ct);
        var corrections = await db.AttendanceCorrectionRequests.AsNoTracking()
            .Where(x => whole || (x.EmployeeCode != null && x.EmployeeCode != "" ? codes.Contains(x.EmployeeCode) : users.Contains(x.EmployeeUserId)))
            .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.Status == CorrectionStatus.Pending, ct);
        var swaps = await db.ShiftSwapRequests.AsNoTracking()
            .Where(x => whole || (users.Contains(x.RequesterUserId) && users.Contains(x.TargetUserId)))
            .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.Status == ShiftSwapStatus.TargetAccepted, ct);
        var advances = await db.AdvanceRequests.AsNoTracking()
            .Where(x => whole || (x.EmployeeId != null && emps.Contains(x.EmployeeId.Value))
                        || (x.EmployeeUserId != null && users.Contains(x.EmployeeUserId.Value)))
            .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.Status == AdvanceRequestStatus.Pending, ct);
        var todayVn = VnTimeHelper.NowVn().Date;
        var regs = await db.ScheduleRegistrations.AsNoTracking()
            .Where(x => whole || emps.Contains(x.EmployeeUserId))
            .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.Status == ScheduleRegistrationStatus.Pending
                             && x.Date >= todayVn, ct);
        items.Add(new("scheduleReg", "hrm", "Đăng ký ca chờ duyệt", regs, "warning", "WorkSchedule"));
        items.Add(new("leave", "hrm", "Đơn nghỉ phép chờ duyệt", leaves, "warning", "Leave"));
        items.Add(new("mobileAttendance", "hrm", "Chấm công mobile chờ duyệt", mobile, "warning", "MobileAttendance"));
        items.Add(new("correction", "hrm", "Yêu cầu sửa công chờ duyệt", corrections, "warning", "AttendanceCorrection"));
        items.Add(new("shiftSwap", "hrm", "Đổi ca chờ quản lý duyệt", swaps, "info", "ShiftSwap"));
        items.Add(new("advance", "hrm", "Ứng lương chờ duyệt", advances, "warning", "Advance"));

        // ── POS ──
        var branch = HttpContext.BranchContext();
        var products = db.PosProducts.AsNoTracking().Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive);
        var outOfStock = await PosStockAlertHelper.OutOfStock(db, products).CountAsync(ct);
        var lowStock = await PosStockAlertHelper.LowStock(db, products).CountAsync(ct);
        // Theo «số ngày cảnh báo HSD» của từng hàng; lô đã hết hạn tách riêng (trước: cứng 30 ngày, gộp cả lô hết hạn).
        var expiryLots = await PosStockAlertHelper.ExpiryLotsAsync(db, storeId, ct, branch);
        var expiredLots = expiryLots.Count(l => l.Expired);
        var nearExpiry = expiryLots.Count - expiredLots;
        // Cùng cửa sổ 45 ngày với danh sách đơn online — không quét đơn nhiều năm mỗi lần mở Tổng quan.
        var onlineSince = DateTime.UtcNow.AddDays(-45);
        // Đơn, vận đơn, COD: chỉ chi nhánh đang xem / được giao — như danh sách mở ra khi bấm.
        var orders = db.PosSaleOrders.AsNoTracking().ApplyBranchScope(branch);
        var onlinePending = await orders
            .CountAsync(o => o.StoreId == storeId && o.Deleted == null
                             && o.CreatedAt >= onlineSince
                             && o.SalesChannel == QrOnlineOrderStatuses.Channel
                             && o.DeliveryStatus == QrOnlineOrderStatuses.Pending
                             && o.Status != PosSaleOrderStatus.Cancelled, ct);
        var shipIssues = await orders
            .CountAsync(o => o.StoreId == storeId && o.Deleted == null && o.IsDelivery
                             && (o.DeliveryStatusCode == ShipmentStatus.DeliveryFailed
                                 || o.DeliveryStatusCode == ShipmentStatus.Returning
                                 || (o.DeliveryStatusCode == ShipmentStatus.Returned && o.DeliveryReturnReceivedAt == null)), ct);
        var codPending = await orders
            .CountAsync(o => o.StoreId == storeId && o.Deleted == null && o.IsDelivery
                             && o.DeliveryStatusCode == ShipmentStatus.Delivered
                             && o.DeliveryCodAmount > 0 && o.DeliveryCodSettledAt == null, ct);
        items.Add(new("outOfStock", "pos", "Hàng đã hết", outOfStock, "danger", "PosProducts"));
        items.Add(new("lowStock", "pos", "Hàng dưới tồn tối thiểu", lowStock, "warning", "PosProducts"));
        items.Add(new("expiredLots", "pos", "Lô hàng đã hết hạn (cần xuất hủy)", expiredLots, "danger", "PosReportExpiry"));
        items.Add(new("nearExpiry", "pos", "Lô hàng sắp hết hạn", nearExpiry, "warning", "PosReportExpiry"));
        items.Add(new("onlinePending", "pos", "Đơn online chờ xác nhận", onlinePending, "danger", "PosQrOrder"));
        items.Add(new("shippingIssue", "pos", "Vận đơn giao thất bại / hoàn hàng", shipIssues, "danger", "PosShipping"));
        items.Add(new("codPending", "pos", "Đơn COD chưa đối soát", codPending, "info", "PosShipping"));

        return Ok(AppResponse<List<TodoItem>>.Success(items));
    }

    public record HighlightItem(string Id, string Title, string? Detail, DateTime? When);

    /// <summary>
    /// Tin mới cho Tổng quan: truyền thông nội bộ, công việc, KPI, phản ánh, sản lượng.
    /// Mỗi khối có <c>hasNews</c> — client chỉ hiện khối có tin mới (và người xem có quyền module).
    /// </summary>
    [HttpGet("highlights")]
    public async Task<ActionResult<AppResponse<object>>> Highlights(CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var nowUtc = DateTime.UtcNow;
        var todayVn = VnTimeHelper.NowVn().Date;
        var todayStartUtc = todayVn.AddHours(-7);
        var since3dUtc = nowUtc.AddDays(-3);
        // Nhân viên / Trưởng phòng: chỉ việc, KPI, sản lượng của mình và phòng mình (null = cả cửa hàng). Trước đây ai mở
        // Tổng quan cũng nhận tên, điểm KPI và tiêu đề phản ánh của mọi người.
        var seen = IsDepartmentHead || (IsEmployee && !IsManager) ? await VisibleEmployeeIdsAsync() ?? [] : null;
        var me = CurrentUserId;
        // Mỗi khối chỉ trả khi người xem có quyền mở màn đó — trước đây trả hết rồi để app tự ẩn, ai gọi thẳng API vẫn đọc
        // được tiêu đề phản ánh, công việc, kết quả KPI của cả cửa hàng.
        Task<bool> Sees(string module) => HasModuleActionAsync(module, ModulePermissionAction.View, ct);
        var (seesComm, seesTask, seesKpi, seesFeedback, seesProduction) = (await Sees("Communication"), await Sees("Task"),
            await Sees("KPI"), await Sees("Feedback"), await Sees("Production"));

        // ── Truyền thông nội bộ: bài đăng 3 ngày gần đây ──
        var commQ = db.InternalCommunications.AsNoTracking()
            .Where(x => seesComm && x.StoreId == storeId && x.Status == CommunicationStatus.Published
                        && x.PublishedAt != null && x.PublishedAt >= since3dUtc && x.PublishedAt <= nowUtc);
        var commCount = await commQ.CountAsync(ct);
        var commItems = await commQ.OrderByDescending(x => x.PublishedAt).Take(3)
            .Select(x => new HighlightItem(x.Id.ToString(), x.Title, x.AuthorName, x.PublishedAt))
            .ToListAsync(ct);

        // ── Công việc ──
        var openStatuses = new[] { WorkTaskStatus.Completed, WorkTaskStatus.Cancelled };
        var taskBase = await TaskWorkflowHelper.ApplyViewerScopeAsync(
            db.WorkTasks.AsNoTracking().Where(x => seesTask && x.StoreId == storeId && x.Deleted == null && x.IsActive),
            db, storeId, CurrentUserId, User, await ScopedEmployeeIdsAsync());
        // Trưởng phòng / nhân viên: chỉ việc của mình và phòng mình.
        taskBase = taskBase.Where(x => seen == null || x.AssignedById == me
            || (x.AssigneeId != null && seen.Contains(x.AssigneeId.Value))
            || x.TaskAssignees!.Any(a => seen.Contains(a.EmployeeId)));
        var tasksNewToday = await taskBase.CountAsync(x => x.CreatedAt >= todayStartUtc, ct);
        var tasksOverdue = await taskBase.CountAsync(x => !openStatuses.Contains(x.Status)
            && x.DueDate != null && x.DueDate < todayStartUtc, ct);
        var tasksDueToday = await taskBase.CountAsync(x => !openStatuses.Contains(x.Status)
            && x.DueDate != null && x.DueDate >= todayStartUtc && x.DueDate < todayStartUtc.AddDays(1), ct);
        var tasksDoneToday = await taskBase.CountAsync(x => x.Status == WorkTaskStatus.Completed
            && x.CompletedDate != null && x.CompletedDate >= todayStartUtc, ct);
        var taskItems = await taskBase
            .Where(x => (x.CreatedAt >= todayStartUtc)
                        || (!openStatuses.Contains(x.Status) && x.DueDate != null && x.DueDate < todayStartUtc.AddDays(1)))
            .OrderBy(x => x.DueDate == null).ThenBy(x => x.DueDate).Take(3)
            .Select(x => new HighlightItem(x.Id.ToString(), x.Title,
                x.DueDate != null && x.DueDate < todayStartUtc ? "Quá hạn" : x.CreatedAt >= todayStartUtc ? "Mới giao" : "Hạn hôm nay",
                x.DueDate))
            .ToListAsync(ct);

        // ── KPI: kết quả cập nhật trong 24 giờ + kỳ đang chạy ──
        var since1dUtc = nowUtc.AddDays(-1);
        var kpiNew = await db.KpiResults.AsNoTracking()
            .CountAsync(x => seesKpi && x.StoreId == storeId && x.Deleted == null && (seen == null || seen.Contains(x.EmployeeId))
                             && (x.CreatedAt >= since1dUtc || (x.LastModified != null && x.LastModified >= since1dUtc)), ct);
        var period = await db.KpiPeriods.AsNoTracking()
            .Where(p => seesKpi && p.StoreId == storeId && p.Deleted == null && p.PeriodStart <= todayVn && p.PeriodEnd >= todayVn)
            .OrderByDescending(p => p.PeriodStart)
            .Select(p => new { p.Id, p.Name })
            .FirstOrDefaultAsync(ct);
        double? kpiAvg = null;
        var kpiItems = new List<HighlightItem>();
        var kpiTargets = 0;
        if (period != null)
        {
            var targets = await db.KpiEmployeeTargets.AsNoTracking()
                .Where(t => t.KpiPeriodId == period.Id && t.Deleted == null && (seen == null || seen.Contains(t.EmployeeId)))
                .Select(t => new { t.EmployeeId, t.CompletionRate, t.Employee.LastName, t.Employee.FirstName })
                .ToListAsync(ct);
            kpiTargets = targets.Count;
            if (targets.Count > 0)
            {
                kpiAvg = Math.Round((double)targets.Average(t => t.CompletionRate), 1);
                kpiItems = targets.GroupBy(t => t.EmployeeId)
                    .Select(g => new { g.First().LastName, g.First().FirstName, Rate = g.Average(x => x.CompletionRate) })
                    .OrderByDescending(x => x.Rate).Take(3)
                    .Select(x => new HighlightItem("", $"{x.LastName} {x.FirstName}".Trim(), $"{x.Rate:0.#}%", null))
                    .ToList();
            }
        }

        // ── Phản ánh / ý kiến ──
        var myEmployeeId = EmployeeId ?? await db.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.ApplicationUserId == CurrentUserId && e.Deleted == null)
            .Select(e => (Guid?)e.Id).FirstOrDefaultAsync(ct);
        var fbBase = FeedbackController.VisibleTo(
            db.Feedbacks.AsNoTracking().Where(x => seesFeedback && x.StoreId == storeId && x.Deleted == null),
            myEmployeeId, CurrentUserId.ToString(), IsAdmin, IsManager || IsAccountant);
        var fbPending = await fbBase.CountAsync(x => x.Status == "Pending" || x.Status == "InProgress", ct);
        var fbNew = await fbBase.CountAsync(x => x.CreatedAt >= since3dUtc, ct);
        var fbItems = await fbBase.Where(x => x.Status == "Pending" || x.Status == "InProgress" || x.CreatedAt >= since3dUtc)
            .OrderByDescending(x => x.CreatedAt).Take(3)
            .Select(x => new HighlightItem(x.Id.ToString(), x.Title,
                x.IsAnonymous || x.SenderEmployee == null ? "Ẩn danh" : (x.SenderEmployee.LastName + " " + x.SenderEmployee.FirstName),
                x.CreatedAt))
            .ToListAsync(ct);

        // ── Sản lượng hôm nay ──
        var prodToday = db.ProductionEntries.AsNoTracking()
            .Where(x => seesProduction && x.StoreId == storeId && x.Deleted == null && x.WorkDate >= todayVn && x.WorkDate < todayVn.AddDays(1))
            .Where(x => seen == null || seen.Contains(x.EmployeeId));
        var prodRows = await prodToday
            .Select(x => new { x.EmployeeId, x.Quantity, x.Amount, Product = x.ProductItem.Name })
            .ToListAsync(ct);
        var prodItems = prodRows.GroupBy(x => x.Product)
            .OrderByDescending(g => g.Sum(x => x.Quantity)).Take(3)
            .Select(g => new HighlightItem("", g.Key, $"SL {g.Sum(x => x.Quantity):0.##}", null))
            .ToList();

        // Giờ trong DB là UTC nhưng đọc ra Kind=Unspecified → JSON thiếu «Z», app hiểu thành giờ máy (lệch 7 giờ).
        static List<HighlightItem> Utc(List<HighlightItem> xs) =>
            xs.Select(i => i with { When = i.When is DateTime w ? DateTime.SpecifyKind(w, DateTimeKind.Utc) : null }).ToList();
        commItems = Utc(commItems);
        taskItems = Utc(taskItems);
        fbItems = Utc(fbItems);

        return Ok(AppResponse<object>.Success(new
        {
            communication = new { hasNews = commCount > 0, count = commCount, items = commItems },
            tasks = new
            {
                hasNews = tasksNewToday + tasksOverdue + tasksDueToday + tasksDoneToday > 0,
                newToday = tasksNewToday, overdue = tasksOverdue, dueToday = tasksDueToday, doneToday = tasksDoneToday,
                items = taskItems,
            },
            kpi = new { hasNews = kpiNew > 0, updated = kpiNew, periodName = period?.Name, targets = kpiTargets, avgCompletion = kpiAvg, items = kpiItems },
            feedback = new { hasNews = fbPending + fbNew > 0, pending = fbPending, newCount = fbNew, items = fbItems },
            production = new
            {
                hasNews = prodRows.Count > 0,
                entries = prodRows.Count,
                employees = prodRows.Select(x => x.EmployeeId).Distinct().Count(),
                quantity = prodRows.Sum(x => x.Quantity),
                amount = prodRows.Sum(x => x.Amount ?? 0),
                items = prodItems,
            },
        }));
    }
}
