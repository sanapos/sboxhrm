using System.Text;
using ZKTecoADMS.Application.Helpers;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Truy vấn bổ sung theo ý định câu hỏi + phân quyền module (không dump vượt quyền).
/// </summary>
public static class AiAssistantQueryTools
{
    public static async Task<string> BuildExtraContextAsync(
        ZKTecoDbContext db,
        Guid userId,
        Guid storeId,
        string role,
        string userQuery,
        IReadOnlyDictionary<string, ModulePermissionDto> perms,
        bool isSuperUser,
        ILogger logger,
        CancellationToken ct,
        AiAssistantScope? scope = null,
        IBranchContext? branch = null)
    {
        scope ??= AiAssistantScope.Whole();
        var q = (userQuery ?? "").ToLowerInvariant();
        var buf = new StringBuilder();
        try
        {
            // Hỏi cách làm / gặp lỗi → nạp các bước hướng dẫn khớp nhất; câu khác chỉ nạp khi khớp rất rõ một chức năng
            // («máy in bếp không ra phiếu», «karaoke tính giờ») — AI trả lời theo đúng tài liệu thay vì tự đoán.
            var help = AiAssistantHelpCorpus.SearchScored(userQuery ?? "", topK: 4);
            var chunks = LooksLikeHowTo(q)
                ? help.Select(h => h.Chunk).ToList()
                : help.Where(h => h.Score >= AiAssistantHelpCorpus.ConfidentScore).Take(2).Select(h => h.Chunk).ToList();
            if (chunks.Count > 0)
                buf.AppendLine(AiAssistantHelpCorpus.FormatForPrompt(chunks));

            if (LooksLikePendingApprovals(q) && CanAnyApprove(perms, isSuperUser) && !scope.SelfOnly)
            {
                await AppendPendingApprovalsAsync(db, storeId, perms, isSuperUser, buf, ct, scope);
            }

            if (LooksLikeBusinessTrip(q) && CanView(perms, "BusinessTripExpense", isSuperUser))
            {
                await AppendBusinessTripAsync(db, userId, storeId, isSuperUser || CanApprove(perms, "BusinessTripExpense"), buf, ct);
            }

            if (LooksLikeCash(q) && CanView(perms, "CashTransaction", isSuperUser))
            {
                await AppendCashSummaryAsync(db, storeId, branch, buf, ct);
            }

            if (LooksLikePenalty(q) && CanView(perms, "PenaltyTickets", isSuperUser))
            {
                await AppendPenaltySummaryAsync(db, storeId, buf, ct, scope);
            }

            if (LooksLikeSales(q) && (CanView(perms, "PosSalesReport", isSuperUser) || CanView(perms, "PosReportRevenue", isSuperUser)))
            {
                await AppendPosSalesAsync(db, storeId, branch, CanView(perms, "PosReportDebt", isSuperUser), buf, ct);
            }

            if (LooksLikeTeamToday(q) && CanTeamSnapshot(perms, isSuperUser, role))
            {
                buf.AppendLine();
                buf.AppendLine("(Xem thêm mục TÌNH HÌNH NHÂN SỰ / AI ĐI TRỄ trong context chính nếu có quyền.)");
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "AiAssistantQueryTools partial failure");
        }

        return buf.ToString().Trim();
    }

    public static bool CanTeamSnapshot(
        IReadOnlyDictionary<string, ModulePermissionDto> perms,
        bool isSuperUser,
        string role)
    {
        if (isSuperUser) return true;
        if (CanView(perms, "Attendance", isSuperUser) || CanView(perms, "Dashboard", isSuperUser))
            return true;
        var r = role.ToLowerInvariant();
        return r is "owner" or "admin" or "director" or "manager" or "departmenthead";
    }

    static readonly string[] HowToKeys =
    [
        "cach", "huong dan", "lam sao", "the nao", "o dau", "cho nao", "menu nao", "mo dau", "dang ky", "thiet lap",
        "cau hinh", "cai dat", "khai bao", "su dung", "dung nhu", "bat dau", "nut nao", "bam vao", "bam gi", "chuc nang",
        "tai sao", "vi sao", "bi loi", "bao loi", "khong duoc", "khong in", "khong hien", "khong thay", "khong ket noi", "bi sai",
        "howto", "help", "how to", "how do",
    ];

    /// <summary>Câu hỏi cách dùng / gặp sự cố — so không dấu (giọng nói, gõ không dấu vẫn nhận).</summary>
    internal static bool LooksLikeHowTo(string q)
    {
        // So theo nguyên từ: «lỗi» không được trúng «lợi nhuận».
        var f = " " + string.Join(' ', VnSearch.FoldText(q).Split([' ', ',', '.', '?', '!'], StringSplitOptions.RemoveEmptyEntries)) + " ";
        // «loi» không dấu lẫn «lợi / lời» → chữ «lỗi» chỉ nhận khi có dấu (hoặc «bị loi», «báo loi»).
        return q.Contains("lỗi") || HowToKeys.Any(k => f.Contains(" " + k + " "));
    }

    // So qua AiAssistantIntent.ContainsAny — câu gõ không dấu («xem phieu phat», «doanh thu hom nay») vẫn nạp đúng khối số liệu.
    private static bool LooksLikePendingApprovals(string q) =>
        AiAssistantIntent.ContainsAny(q, ["chờ duyệt", "pending", "cần duyệt", "phê duyệt", "duyệt đơn"]);

    private static bool LooksLikeBusinessTrip(string q) =>
        AiAssistantIntent.ContainsAny(q, ["công tác", "hạch toán", "hoạch toán", "ứng công tác", "businesstrip", "quyết toán"]);

    private static bool LooksLikeCash(string q) =>
        AiAssistantIntent.ContainsAny(q, ["thu chi", "quỹ", "phiếu chi", "phiếu thu", "cash"]);

    private static bool LooksLikePenalty(string q) =>
        AiAssistantIntent.ContainsAny(q, ["phiếu phạt", "phạt", "penalty"]);

    private static bool LooksLikeSales(string q) =>
        AiAssistantIntent.ContainsAny(q, ["doanh thu", "doanh số", "bán được", "bán hàng", "đơn hàng", "hóa đơn", "bán chạy",
            "công nợ", "khách nợ", "revenue", "bao nhiêu đơn"]);

    /// <summary>Bán hàng: hôm nay / hôm qua / tháng này, top món hôm nay, công nợ khách — đơn đã hoàn thành.</summary>
    private static async Task AppendPosSalesAsync(ZKTecoDbContext db, Guid storeId, IBranchContext? branch, bool canDebt, StringBuilder buf, CancellationToken ct)
    {
        var nowVn = AiAssistantVnTime.NowVn();
        var todayVn = nowVn.Date;
        var monthVn = new DateTime(todayVn.Year, todayVn.Month, 1);
        DateTime U(DateTime vn) => vn.AddHours(-AiAssistantVnTime.OffsetHours);
        var fromUtc = U(monthVn < todayVn.AddDays(-1) ? monthVn : todayVn.AddDays(-1)); // đủ cả hôm qua lẫn đầu tháng
        var orders = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive && o.Status == PosSaleOrderStatus.Completed
                        && (o.SaleDate ?? o.CreatedAt) >= fromUtc)
            // Cùng phạm vi chi nhánh với run_report — quản lý một chi nhánh không thấy số cả cửa hàng.
            .ApplyBranchScope(branch)
            // Phần còn nợ tính như báo cáo Công nợ: tiền hàng + thuế + phụ thu + phí giao − đã trả.
            .Select(o => new
            {
                o.Id, At = o.SaleDate ?? o.CreatedAt, o.Total, o.CustomerName, o.CustomerId,
                Debt = o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee - o.PaidAmount,
            })
            .ToListAsync(ct);
        var withVn = orders.Select(o => new { o.Id, Day = o.At.AddHours(AiAssistantVnTime.OffsetHours).Date, o.Total, o.Debt, o.CustomerName }).ToList();
        string Money(decimal v) => v.ToString("#,##0", System.Globalization.CultureInfo.GetCultureInfo("vi-VN")) + "đ";
        void Line(string label, IEnumerable<decimal> totals)
        {
            var list = totals.ToList();
            buf.AppendLine($"- {label}: {list.Count} đơn · {Money(list.Sum())}" + (list.Count > 0 ? $" · TB {Money(list.Sum() / list.Count)}/đơn" : ""));
        }
        buf.AppendLine();
        buf.AppendLine($"=== BÁN HÀNG (đơn đã hoàn thành, giờ VN — cập nhật {nowVn:HH:mm dd/MM}) ===");
        Line("Hôm nay", withVn.Where(o => o.Day == todayVn).Select(o => o.Total));
        Line("Hôm qua", withVn.Where(o => o.Day == todayVn.AddDays(-1)).Select(o => o.Total));
        Line($"Tháng {todayVn:MM/yyyy}", withVn.Where(o => o.Day >= monthVn).Select(o => o.Total));

        var todayIds = withVn.Where(o => o.Day == todayVn).Select(o => o.Id).ToList();
        if (todayIds.Count > 0)
        {
            var top = await db.PosSaleOrderLines.AsNoTracking()
                .Where(l => todayIds.Contains(l.SaleOrderId))
                .GroupBy(l => l.ProductName)
                .Select(g => new { Name = g.Key, Qty = g.Sum(x => x.Qty), Amount = g.Sum(x => x.LineTotal) })
                .OrderByDescending(x => x.Amount)
                .Take(5)
                .ToListAsync(ct);
            if (top.Count > 0)
                buf.AppendLine("- Bán chạy hôm nay: " + string.Join("; ", top.Select(t => $"{t.Name} ×{t.Qty:0.##} ({Money(t.Amount)})")));
        }

        if (canDebt)
        {
            // Nợ của khách là số dồn từ trước tới nay (nợ đầu kỳ, đơn cũ, điều chỉnh) — trước đây khối này chỉ cộng đơn trong tháng mà ghi
            // «công nợ khách», nên hỏi «khách nợ tổng cộng bao nhiêu» trợ lý trả 20.000đ trong khi báo cáo là 140.000đ.
            var scoped = branch is { StoreUsesBranches: true } && (branch.FilterBranchId != null || branch.AllowedBranchIds != null);
            if (!scoped)
            {
                var owing = await db.PosCustomers.AsNoTracking()
                    .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive && c.CurrentDebt > 0)
                    .OrderByDescending(c => c.CurrentDebt).Select(c => new { c.Name, c.CurrentDebt }).ToListAsync(ct);
                buf.AppendLine(owing.Count == 0
                    ? "- TỔNG khách đang nợ (mọi thời gian): không có"
                    : $"- TỔNG khách đang nợ (mọi thời gian): {owing.Count} khách · {Money(owing.Sum(c => c.CurrentDebt))}"
                      + " (nhiều nhất: " + string.Join(", ", owing.Take(3).Select(c => $"{c.Name} {Money(c.CurrentDebt)}")) + ")");
            }
            var debts = withVn.Where(o => o.Day >= monthVn && o.Debt > 0).ToList();
            buf.AppendLine($"- Riêng đơn bán trong tháng này chưa trả đủ: {debts.Count} đơn · {Money(debts.Sum(d => d.Debt))}"
                           + (scoped ? " (tổng nợ theo chi nhánh: xem báo cáo Công nợ)" : ""));
        }
        buf.AppendLine("- Xem chi tiết: Bán hàng › Báo cáo (Doanh thu, Hàng bán chạy, Công nợ).");
    }

    private static bool LooksLikeTeamToday(string q) =>
        AiAssistantIntent.ContainsAny(q, ["ai vắng", "ai đi trễ", "nhân sự hôm nay", "có mặt", "vắng mặt"]);

    private static bool CanView(IReadOnlyDictionary<string, ModulePermissionDto> perms, string module, bool isSuper) =>
        isSuper || (perms.TryGetValue(module, out var p) && p.CanView);

    private static bool CanApprove(IReadOnlyDictionary<string, ModulePermissionDto> perms, string module) =>
        perms.TryGetValue(module, out var p) && p.CanApprove;

    private static bool CanAnyApprove(IReadOnlyDictionary<string, ModulePermissionDto> perms, bool isSuper) =>
        isSuper || perms.Values.Any(p => p.CanApprove);

    private static async Task AppendPendingApprovalsAsync(
        ZKTecoDbContext db, Guid storeId,
        IReadOnlyDictionary<string, ModulePermissionDto> perms, bool isSuper,
        StringBuilder buf, CancellationToken ct, AiAssistantScope scope)
    {
        var users = scope.UserIds;
        var emps = scope.EmployeeIds;
        buf.AppendLine();
        buf.AppendLine(scope.WholeStore ? "=== CHỜ DUYỆT (theo quyền) ===" : "=== CHỜ DUYỆT (theo quyền, trong phạm vi bạn quản lý) ===");
        if (isSuper || CanApprove(perms, "Leave") || CanView(perms, "Leave", isSuper))
        {
            var n = await db.Leaves.AsNoTracking()
                .Where(scope.LeaveFilter())
                .CountAsync(l => l.StoreId == storeId && l.Status == LeaveStatus.Pending, ct);
            buf.AppendLine($"- Nghỉ phép chờ duyệt: {n}");
        }
        if (isSuper || CanApprove(perms, "AdvanceRequests") || CanView(perms, "AdvanceRequests", isSuper))
        {
            var n = await db.AdvanceRequests.AsNoTracking()
                .Where(a => users == null || (a.EmployeeUserId != null && users.Contains(a.EmployeeUserId.Value))
                            || (emps != null && a.EmployeeId != null && emps.Contains(a.EmployeeId.Value)))
                .CountAsync(a => a.StoreId == storeId && a.Status == AdvanceRequestStatus.Pending, ct);
            buf.AppendLine($"- Ứng lương chờ duyệt: {n}");
        }
        if (isSuper || CanApprove(perms, "Overtime") || CanView(perms, "Overtime", isSuper))
        {
            var n = await db.Overtimes.AsNoTracking()
                .Where(o => users == null || users.Contains(o.EmployeeUserId))
                .CountAsync(o => o.StoreId == storeId && o.Status == OvertimeStatus.Pending, ct);
            buf.AppendLine($"- Tăng ca chờ duyệt: {n}");
        }
        if (isSuper || CanApprove(perms, "BusinessTripExpense") || CanView(perms, "BusinessTripExpense", isSuper))
        {
            var adv = await db.BusinessTripCases.AsNoTracking()
                .CountAsync(c => c.StoreId == storeId && c.Deleted == null
                                 && c.Status == BusinessTripCaseStatus.AdvancePending, ct);
            var set = await db.BusinessTripCases.AsNoTracking()
                .CountAsync(c => c.StoreId == storeId && c.Deleted == null
                                 && c.Status == BusinessTripCaseStatus.SettlementPending, ct);
            buf.AppendLine($"- Công tác chờ duyệt ứng: {adv} | hạch toán: {set}");
        }
    }

    private static async Task AppendBusinessTripAsync(
        ZKTecoDbContext db, Guid userId, Guid storeId, bool teamView,
        StringBuilder buf, CancellationToken ct)
    {
        var q = db.BusinessTripCases.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null
                        && c.Status != BusinessTripCaseStatus.Cancelled);
        if (!teamView)
            q = q.Where(c => c.EmployeeUserId == userId);

        var recent = await q.OrderByDescending(c => c.CreatedAt).Take(8)
            .Select(c => new { c.CaseCode, c.Title, c.Status, c.AdvanceAmount, c.SettledAmount, c.CreatedAt })
            .ToListAsync(ct);

        buf.AppendLine();
        buf.AppendLine(teamView
            ? "=== CÔNG TÁC PHÍ (cửa hàng, gần đây) ==="
            : "=== CÔNG TÁC PHÍ (của bạn) ===");
        if (recent.Count == 0)
            buf.AppendLine("- Chưa có hồ sơ");
        else
        {
            foreach (var c in recent)
                buf.AppendLine($"- {c.CaseCode} | {c.Title} | {c.Status} | ứng {c.AdvanceAmount:N0}đ | HT {c.SettledAmount:N0}đ | {c.CreatedAt:dd/MM}");
        }
    }

    private static async Task AppendCashSummaryAsync(
        ZKTecoDbContext db, Guid storeId, IBranchContext? branch, StringBuilder buf, CancellationToken ct)
    {
        var from = DateTime.UtcNow.AddDays(-30);
        var rows = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.TransactionDate >= from
                        && c.Status != CashTransactionStatus.Cancelled)
            .ApplyBranchScope(branch)
            .Select(c => new { c.Type, c.Amount, c.IsPaid })
            .ToListAsync(ct);

        var income = rows.Where(x => x.Type == CashTransactionType.Income && x.IsPaid).Sum(x => x.Amount);
        var expense = rows.Where(x => x.Type == CashTransactionType.Expense && x.IsPaid).Sum(x => x.Amount);
        var pending = rows.Count(x => !x.IsPaid);

        buf.AppendLine();
        buf.AppendLine("=== THU CHI (30 ngày) ===");
        buf.AppendLine($"- Đã thu: {income:N0}đ | Đã chi: {expense:N0}đ | Chờ TT: {pending} phiếu");
    }

    private static async Task AppendPenaltySummaryAsync(
        ZKTecoDbContext db, Guid storeId, StringBuilder buf, CancellationToken ct, AiAssistantScope scope)
    {
        var from = DateTime.UtcNow.AddDays(-30);
        var emps = scope.EmployeeIds;
        var rows = await db.PenaltyTickets.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.CreatedAt >= from)
            .Where(p => emps == null || emps.Contains(p.EmployeeId))
            .Select(p => new { p.Status, p.Amount })
            .ToListAsync(ct);

        buf.AppendLine();
        buf.AppendLine(scope.WholeStore ? "=== PHIẾU PHẠT (30 ngày) ==="
            : scope.SelfOnly ? "=== PHIẾU PHẠT CỦA BẠN (30 ngày) ===" : "=== PHIẾU PHẠT (30 ngày, trong phạm vi bạn quản lý) ===");
        if (rows.Count == 0)
            buf.AppendLine("- Chưa có phiếu");
        else
        {
            buf.AppendLine($"- Tổng phiếu: {rows.Count} | Tổng tiền: {rows.Sum(x => x.Amount):N0}đ");
            foreach (var g in rows.GroupBy(x => x.Status))
                buf.AppendLine($"  · {g.Key}: {g.Count()}");
        }
    }
}
