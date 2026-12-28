using Microsoft.EntityFrameworkCore;

using ZKTecoADMS.Application.Constants;

using ZKTecoADMS.Application.Interfaces;

using ZKTecoADMS.Domain.Entities;

using ZKTecoADMS.Domain.Enums;



namespace ZKTecoADMS.Infrastructure.Services;



/// <summary>

/// Thông báo phiếu thưởng/phạt (PaymentTransaction) — NV + chủ cửa hàng / QL / người có quyền.

/// </summary>

public static class PaymentTransactionNotificationHelper

{

    private const string EntityType = "BonusPenalty";

    private const string ModuleCode = "BonusPenalty";



    /// <summary>Phiếu phạt vào nhóm «Phiếu phạt» (cùng phiếu phạt chấm công); thưởng / khấu trừ… giữ «Thu chi».</summary>
    public static string CategoryFor(string? type) =>
        string.Equals(type, "Penalty", StringComparison.OrdinalIgnoreCase) ? "penalty" : "transaction";

    public static string TypeLabel(string? type) => type switch

    {

        "Bonus" => "thưởng",

        "Penalty" => "phạt",

        "Deduction" => "khấu trừ",

        "AdvancePayment" => "ứng lương",

        "SalaryPayment" => "chi lương",

        "Allowance" => "phụ cấp",

        _ => "thu chi"

    };



    /// <summary>Tiền kiểu Việt «200.000đ».</summary>

    private static string Vnd(decimal v) => CashTransactionLinkageHelper.Vnd(v);

    /// <summary>Ghép ý bằng « · », bỏ ý trống; mô tả dài cắt 60 ký tự.</summary>

    private static string JoinDot(params string?[] parts) =>

        string.Join(" · ", parts.Where(p => !string.IsNullOrWhiteSpace(p))

            .Select(p => p!.Trim().Length > 60 ? p.Trim()[..60].TrimEnd() + "…" : p.Trim()));

    public static async Task NotifyCreatedAsync(

        ZKTecoDbContext? context,

        ISystemNotificationService notificationService,

        PaymentTransaction tx,

        Guid actorUserId,

        Guid? storeId)

    {

        var label = TypeLabel(tx.Type);

        var amount = Math.Abs(tx.Amount);



        if (TryGetEmployeeUserId(tx, actorUserId, out var empUserId))

        {

            await notificationService.CreateAndSendAsync(

                empUserId,

                NotificationType.Info,

                $"Phiếu {label} mới",

                JoinDot(Vnd(amount), tx.Description),

                relatedEntityType: EntityType,

                relatedEntityId: tx.Id,

                fromUserId: actorUserId,

                categoryCode: CategoryFor(tx.Type),

                storeId: storeId);

        }



        if (context == null || !storeId.HasValue)

            return;



        var adminTargets = await ResolveAdminNotifyTargetsAsync(context, actorUserId, storeId.Value, tx);

        if (adminTargets.Count == 0) return;



        // Người tạo = fromUserId → formatter tự thêm tên (trước đây message ghi tên + formatter lặp lại).

        var empName = await ResolveEmployeeNameAsync(context, tx);



        await notificationService.CreateAndSendToUsersAsync(

            adminTargets,

            NotificationType.Info,

            $"Phiếu {label} cho {empName}",

            JoinDot(Vnd(amount), tx.Description),

            relatedEntityType: EntityType,

            relatedEntityId: tx.Id,

            fromUserId: actorUserId,

            categoryCode: CategoryFor(tx.Type),

            storeId: storeId);

    }



    public static async Task NotifyStatusChangedAsync(

        ISystemNotificationService notificationService,

        PaymentTransaction tx,

        string newStatus,

        Guid actorUserId,

        Guid? storeId)

    {

        if (!TryGetEmployeeUserId(tx, actorUserId, out var userId)) return;



        var label = TypeLabel(tx.Type);

        var (notifType, statusText) = newStatus switch

        {

            "Completed" => (NotificationType.Success, "đã duyệt"),

            "Cancelled" => (NotificationType.Warning, "đã hủy"),

            "Pending" => (NotificationType.Info, "chờ duyệt"),

            "Rejected" => (NotificationType.Warning, "bị từ chối"),

            "Paid" => (NotificationType.Success, "đã thanh toán"),

            _ => (NotificationType.Info, "đã cập nhật")

        };



        await notificationService.CreateAndSendAsync(

            userId,

            notifType,

            $"Phiếu {label} {statusText}",

            JoinDot(Vnd(Math.Abs(tx.Amount)), tx.Description),

            relatedEntityType: EntityType,

            relatedEntityId: tx.Id,

            fromUserId: actorUserId,

            categoryCode: CategoryFor(tx.Type),

            storeId: storeId);

    }



    public static async Task NotifyDeletedAsync(

        ISystemNotificationService notificationService,

        Guid? employeeUserId,

        string type,

        decimal amount,

        Guid actorUserId,

        Guid? storeId)

    {

        if (!employeeUserId.HasValue || employeeUserId.Value == Guid.Empty

            || employeeUserId.Value == actorUserId)

            return;



        var label = TypeLabel(type);

        await notificationService.CreateAndSendAsync(

            employeeUserId.Value,

            NotificationType.Warning,

            $"Phiếu {label} đã xóa",

            Vnd(Math.Abs(amount)),

            relatedEntityType: EntityType,

            fromUserId: actorUserId,

            categoryCode: CategoryFor(type),

            storeId: storeId);

    }



    public static async Task NotifyPaidAsync(

        ISystemNotificationService notificationService,

        PaymentTransaction tx,

        Guid actorUserId,

        Guid? storeId)

    {

        if (!TryGetEmployeeUserId(tx, actorUserId, out var userId)) return;



        var label = TypeLabel(tx.Type);

        var action = tx.Type == "Penalty" ? "đã thu" : "đã thanh toán";

        await notificationService.CreateAndSendAsync(

            userId,

            NotificationType.Success,

            $"Phiếu {label} {action}",

            JoinDot(Vnd(Math.Abs(tx.Amount)), tx.Description),

            relatedEntityType: EntityType,

            relatedEntityId: tx.Id,

            fromUserId: actorUserId,

            categoryCode: CategoryFor(tx.Type),

            storeId: storeId);

    }



    /// <summary>
    /// Người có quyền tạo phiếu thưởng / phạt và thấy chi nhánh của nhân viên, quản lý trực tiếp còn hoạt động, chủ cửa hàng.
    /// Trưởng phòng chỉ nhận phiếu của nhân viên phòng mình.
    /// </summary>
    private static async Task<List<Guid>> ResolveAdminNotifyTargetsAsync(
        ZKTecoDbContext context, Guid actorUserId, Guid storeId, PaymentTransaction tx)
    {
        var branchId = await NotifyRecipients.EmployeeBranchAsync(context, storeId, tx.EmployeeId, tx.EmployeeUserId);
        var targets = await NotifyRecipients.PickAsync(
            context, storeId, branchId, roles: null,
            new(ModuleCode, ModulePermissionAction.Create, ["Transaction"]), ownerAnywhere: true, exclude: actorUserId,
            about: new(tx.EmployeeId, tx.EmployeeUserId, [nameof(Roles.DepartmentHead)]));
        var directManager = await (
            from emp in context.Employees.AsNoTracking()
            join mgr in context.Employees.AsNoTracking() on emp.DirectManagerEmployeeId equals mgr.Id
            join user in context.Users.AsNoTracking() on mgr.ApplicationUserId equals user.Id
            where emp.StoreId == storeId && emp.Deleted == null && user.IsActive
                  && (tx.EmployeeId != null ? emp.Id == tx.EmployeeId : tx.EmployeeUserId != null && emp.ApplicationUserId == tx.EmployeeUserId)
            select (Guid?)user.Id).FirstOrDefaultAsync();
        if (directManager is Guid manager && manager != actorUserId && !targets.Contains(manager)) targets.Add(manager);
        targets.RemoveAll(id => id == tx.EmployeeUserId); // nhân viên đã nhận thông báo riêng
        return targets;
    }

    private static async Task<string> ResolveEmployeeNameAsync(ZKTecoDbContext context, PaymentTransaction tx)

    {

        if (tx.EmployeeId.HasValue)

        {

            var emp = await context.Employees.AsNoTracking()

                .Where(e => e.Id == tx.EmployeeId.Value)

                .Select(e => new { e.LastName, e.FirstName })

                .FirstOrDefaultAsync();

            if (emp != null)

                return $"{emp.LastName} {emp.FirstName}".Trim();

        }



        if (tx.EmployeeUserId.HasValue)

        {

            var user = await context.Users.AsNoTracking()

                .Where(u => u.Id == tx.EmployeeUserId.Value)

                .Select(u => new { u.LastName, u.FirstName })

                .FirstOrDefaultAsync();

            if (user != null)

                return $"{user.LastName} {user.FirstName}".Trim();

        }



        return "nhân viên";

    }



    private static bool TryGetEmployeeUserId(

        PaymentTransaction tx, Guid actorUserId, out Guid userId)

    {

        userId = Guid.Empty;

        if (!tx.EmployeeUserId.HasValue || tx.EmployeeUserId.Value == Guid.Empty)

            return false;

        if (tx.EmployeeUserId.Value == actorUserId)

            return false;

        userId = tx.EmployeeUserId.Value;

        return true;

    }

}

