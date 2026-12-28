using System.Globalization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Thông báo của phần bán hàng. Việc của chi nhánh nào báo người trông chi nhánh đó và có quyền xem việc đó
/// (<see cref="NotifyRecipients"/>); cửa hàng từ hai chi nhánh thì nội dung ghi thêm tên chi nhánh.
/// </summary>
internal static class PosNotificationHelper
{
    /// <summary>Tiêu đề cũ của cảnh báo tồn thấp theo đơn — nay dùng chung «Hàng cần nhập thêm».</summary>
    private const string LegacyLowStockTitle = "Tồn kho thấp";

    /// <summary>Tiền kiểu Việt: 250000 → «250.000đ».</summary>
    internal static string Vnd(decimal v) =>
        Math.Round(v, 0).ToString("#,0", CultureInfo.InvariantCulture).Replace(',', '.') + "đ";

    /// <summary>Số lượng kiểu Việt: 1200 → «1.200», 0.4 → «0,4».</summary>
    internal static string Qty(decimal v)
    {
        var s = v.ToString("#,0.##", CultureInfo.InvariantCulture);
        return string.Concat(s.Select(c => c == ',' ? '.' : c == '.' ? ',' : c));
    }

    /// <summary>«Đường hết» / «Sữa tươi còn 3 (tối thiểu 10)».</summary>
    internal static string LowStockText(string name, decimal onHand, decimal minStock) =>
        onHand <= 0
            ? $"{name.Trim()} hết"
            : $"{name.Trim()} còn {Qty(onHand)} (tối thiểu {Qty(minStock)})";

    /// <summary>
    /// Quyền xem đơn bán: đúng quyền API mở đơn đòi (<c>GET api/pos/sales/{id}</c>). Trước đó xét «PosSaleOrders»: trưởng phòng
    /// mặc định có quyền này mà không có «PosSell», nhận thông báo từng đơn rồi bấm vào thì bị từ chối.
    /// </summary>
    static readonly NotifyRecipients.Need SeeOrders = new("PosSell");

    /// <summary>«nội dung · Chi nhánh 2»; cửa hàng một chi nhánh giữ nguyên.</summary>
    static async Task<string> WithBranchAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, string message, CancellationToken ct)
    {
        var label = await NotifyRecipients.BranchLabelAsync(db, storeId, branchId, ct);
        return label == null ? message : message.Length == 0 ? label : $"{message} · {label}";
    }

    static Task<Guid?> OrderBranchAsync(ZKTecoDbContext db, Guid storeId, Guid orderId, CancellationToken ct) =>
        db.PosSaleOrders.AsNoTracking().Where(o => o.Id == orderId && o.StoreId == storeId)
            .Select(o => o.BranchId).FirstOrDefaultAsync(ct);

    public static async Task NotifySaleCompletedAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid orderId,
        string orderNo,
        decimal total,
        string? soldBy,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        // Đơn giảm giá lớn: ai đã nhận cảnh báo (có số tiền đơn) thì không nhận thêm dòng đơn bán của chính đơn đó.
        var alerted = await NotifyBigDiscountAsync(notifications, db, storeId, orderId, orderNo, fromUserId, cancellationToken);
        try
        {
            // Chỉ quản lý xem được đơn bán của chi nhánh này (+ chủ nếu đúng cửa hàng): số tiền từng đơn là doanh số,
            // thu ngân / phục vụ không cần thấy đơn của người khác (họ xem đơn mình trên màn bán hàng).
            // Người vừa bán đã thấy kết quả ngay trên màn hình — không đẩy lại popup cho chính họ.
            var branchId = await OrderBranchAsync(db, storeId, orderId, cancellationToken);
            var userIds = await NotifyRecipients.PickAsync(db, storeId, branchId, NotifyRecipients.ManagerRoles, SeeOrders,
                exclude: fromUserId, ct: cancellationToken);
            userIds.RemoveAll(alerted.Contains);
            if (userIds.Count == 0) return;

            // Title = đơn + số tiền (điều chính); body = ai bán · bàn. SoldBy có thể là email (chủ bán) —
            // không in email: formatter tự thêm tên người gửi (fromUserId) vào body.
            var seller = soldBy?.Trim();
            string sellerPart;
            if (string.Equals(seller, "Tingee", StringComparison.OrdinalIgnoreCase))
                sellerPart = "Khách chuyển khoản qua Tingee";
            else if (string.Equals(seller, "MoMo", StringComparison.OrdinalIgnoreCase))
                sellerPart = "Khách chuyển khoản qua loa MoMo";
            else if (string.IsNullOrEmpty(seller) || seller.Contains('@'))
                sellerPart = "Đã thanh toán";
            else
                sellerPart = $"{seller} bán";
            var table = await db.PosSaleOrders.AsNoTracking()
                .Where(o => o.Id == orderId && o.ServiceResourceId != null)
                .Join(db.PosServiceResources.AsNoTracking(), o => o.ServiceResourceId, r => (Guid?)r.Id, (o, r) => r.Name)
                .FirstOrDefaultAsync(cancellationToken);
            var title = $"Đơn {orderNo} · {Vnd(total)}";
            var message = await WithBranchAsync(db, storeId, branchId,
                string.IsNullOrWhiteSpace(table) ? sellerPart : $"{sellerPart} · {table.Trim()}", cancellationToken);

            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Info,
                title,
                message,
                relatedEntityId: orderId,
                relatedEntityType: "PosSaleOrder",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosSale,
                storeId: storeId);
        }
        catch
        {
            // Notification failure must not affect POS checkout.
        }
    }

    /// <summary>
    /// Cảnh báo chủ: đơn vừa bán có giảm tay (giảm dòng + giảm hóa đơn, KHÔNG tính khuyến mãi tự áp / voucher / điểm)
    /// vượt ngưỡng thiết lập (mặc định ≥ 30 % tiền hàng hoặc ≥ 500.000 đ).
    /// </summary>
    /// <returns>Người đã được cảnh báo (bỏ người tắt loại «Cảnh báo bán hàng» — họ vẫn nhận dòng đơn bán thường).</returns>
    public static async Task<IReadOnlyCollection<Guid>> NotifyBigDiscountAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid orderId,
        string orderNo,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var order = await db.PosSaleOrders.AsNoTracking()
                .Where(o => o.Id == orderId && o.StoreId == storeId)
                .Select(o => new { o.SubTotal, o.Discount, o.PromotionDiscount, o.Total, o.ServiceResourceId, o.BranchId })
                .FirstOrDefaultAsync(cancellationToken);
            if (order == null) return [];
            var cfg = await PosOwnerAlertSettings.GetAsync(db, storeId, order.BranchId, cancellationToken);
            if (!cfg.BigDiscount) return [];
            var lineDiscount = await db.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.SaleOrderId == orderId && l.StoreId == storeId && l.Deleted == null)
                .SumAsync(l => (decimal?)l.DiscountAmount, cancellationToken) ?? 0;
            var manual = Math.Max(0, lineDiscount + Math.Max(0, order.Discount) - Math.Max(0, order.PromotionDiscount));
            if (!cfg.IsBigDiscount(manual, order.SubTotal)) return [];

            var userIds = await OwnerAlertRecipientsAsync(db, storeId, order.BranchId, SeeOrders, fromUserId, cancellationToken);
            var muted = await NotificationMutes.MutedAsync(
                db, storeId, userIds, NotificationCategoryCodes.PosAlert, order.BranchId, cancellationToken);
            userIds.RemoveAll(muted.Contains);
            if (userIds.Count == 0) return [];
            var pct = order.SubTotal > 0 ? Math.Round(manual * 100m / order.SubTotal, 0) : 0;
            var table = await TableNameAsync(db, storeId, order.ServiceResourceId, cancellationToken);
            var parts = new List<string?>
            {
                pct > 0 ? $"Giảm {Vnd(manual)} ({pct:0}%) trên {Vnd(order.SubTotal)}" : $"Giảm {Vnd(manual)}",
                $"thu {Vnd(order.Total)}",
                table,
                await NotifyRecipients.BranchLabelAsync(db, storeId, order.BranchId, cancellationToken),
            };
            await notifications.CreateAndSendToBranchAsync(
                order.BranchId,
                userIds,
                NotificationType.Warning,
                $"Giảm giá lớn · Đơn {orderNo}",
                string.Join(" · ", parts.Where(p => !string.IsNullOrWhiteSpace(p))),
                relatedEntityId: orderId,
                relatedEntityType: "PosSaleOrder",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosAlert,
                storeId: storeId);
            return userIds;
        }
        catch
        {
            // Cảnh báo lỗi không ảnh hưởng thanh toán.
            return [];
        }
    }

    /// <summary>Cảnh báo chủ: đơn đã thanh toán bị hủy (hoàn tiền / hoàn kho).</summary>
    public static async Task NotifyPaidOrderCancelledAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid orderId,
        string orderNo,
        decimal amount,
        string? reason,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var order = await db.PosSaleOrders.AsNoTracking()
                .Where(o => o.Id == orderId && o.StoreId == storeId)
                .Select(o => new { o.ServiceResourceId, o.BranchId })
                .FirstOrDefaultAsync(cancellationToken);
            var cfg = await PosOwnerAlertSettings.GetAsync(db, storeId, order?.BranchId, cancellationToken);
            if (!cfg.CancelPaid) return;
            var userIds = await OwnerAlertRecipientsAsync(db, storeId, order?.BranchId, SeeOrders, fromUserId, cancellationToken);
            if (userIds.Count == 0) return;
            var table = await TableNameAsync(db, storeId, order?.ServiceResourceId, cancellationToken);
            var why = reason?.Trim();
            var message = string.Join(" · ", new[]
                {
                    table,
                    string.IsNullOrEmpty(why) ? null : $"Lý do: {why}",
                }
                .Where(p => !string.IsNullOrWhiteSpace(p)));
            message = await WithBranchAsync(db, storeId, order?.BranchId,
                message.Length > 0 ? message : "Đơn đã thanh toán vừa bị hủy", cancellationToken);
            await notifications.CreateAndSendToBranchAsync(
                order?.BranchId,
                userIds,
                NotificationType.Warning,
                $"Hủy đơn đã thu tiền · {orderNo} · {Vnd(amount)}",
                message,
                relatedEntityId: orderId,
                relatedEntityType: "PosSaleOrder",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosAlert,
                storeId: storeId);
        }
        catch
        {
            // Cảnh báo lỗi không ảnh hưởng thao tác hủy đơn.
        }
    }

    /// <summary>Cảnh báo chủ: hủy món đã báo bếp (phiếu hủy món). Một thông báo cho cả lượt hủy.</summary>
    public static async Task NotifyKitchenVoidAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid? orderId,
        string? orderNo,
        string? tableName,
        IReadOnlyCollection<(string ProductName, decimal Qty, decimal Amount)> lines,
        string? reason,
        bool afterBill,
        Guid? fromUserId,
        CancellationToken cancellationToken = default,
        Guid? branchId = null)
    {
        try
        {
            if (lines.Count == 0) return;
            if (orderId is Guid oid) branchId = await OrderBranchAsync(db, storeId, oid, cancellationToken) ?? branchId;
            var cfg = await PosOwnerAlertSettings.GetAsync(db, storeId, branchId, cancellationToken);
            if (!cfg.KitchenVoid) return;
            var userIds = await OwnerAlertRecipientsAsync(db, storeId, branchId, SeeOrders, fromUserId, cancellationToken);
            if (userIds.Count == 0) return;

            var place = !string.IsNullOrWhiteSpace(tableName) ? tableName.Trim()
                : !string.IsNullOrWhiteSpace(orderNo) ? $"Đơn {orderNo.Trim()}" : null;
            var items = string.Join(", ", lines
                .GroupBy(l => l.ProductName.Trim())
                .Select(g => $"{g.Key} ×{Qty(g.Sum(x => x.Qty))}"));
            var amount = lines.Sum(l => l.Amount);
            var why = reason?.Trim();
            var parts = new List<string?>
            {
                items,
                amount > 0 ? Vnd(amount) : null,
                afterBill ? "sau tạm tính" : null,
                string.IsNullOrEmpty(why) ? null : $"Lý do: {why}",
                await NotifyRecipients.BranchLabelAsync(db, storeId, branchId, cancellationToken),
            };
            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Warning,
                place == null ? "Hủy món đã báo bếp" : $"Hủy món đã báo bếp · {place}",
                string.Join(" · ", parts.Where(p => !string.IsNullOrWhiteSpace(p))),
                relatedEntityId: orderId,
                relatedEntityType: orderId.HasValue ? "PosSaleOrder" : "PosOwnerAlert",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosAlert,
                storeId: storeId);
        }
        catch
        {
            // Cảnh báo lỗi không ảnh hưởng phiếu hủy món.
        }
    }

    /// <summary>Cảnh báo chủ: đóng ca thu ngân lệch tiền (thừa / thiếu) vượt ngưỡng (mặc định 50.000 đ).</summary>
    public static async Task NotifyCashierShiftDifferenceAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid shiftId,
        string? openedByName,
        decimal expected,
        decimal counted,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var diff = counted - expected;
            var branchId = await db.PosCashierShifts.IgnoreQueryFilters().AsNoTracking()
                .Where(x => x.Id == shiftId && x.StoreId == storeId).Select(x => x.BranchId).FirstOrDefaultAsync(cancellationToken);
            var cfg = await PosOwnerAlertSettings.GetAsync(db, storeId, branchId, cancellationToken);
            if (!cfg.IsShiftDiffAlert(diff)) return;
            var userIds = await OwnerAlertRecipientsAsync(db, storeId, branchId, new("PosCashierShift"), fromUserId, cancellationToken);
            if (userIds.Count == 0) return;
            var who = openedByName?.Trim();
            if (who != null && who.Contains('@')) who = null; // email không in lên thông báo
            var title = diff < 0 ? $"Đóng ca thiếu {Vnd(-diff)}" : $"Đóng ca thừa {Vnd(diff)}";
            var parts = new List<string?>
            {
                string.IsNullOrEmpty(who) ? null : $"Ca của {who}",
                $"phải có {Vnd(expected)}",
                $"đếm được {Vnd(counted)}",
                await NotifyRecipients.BranchLabelAsync(db, storeId, branchId, cancellationToken),
            };
            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Warning,
                title,
                string.Join(" · ", parts.Where(p => !string.IsNullOrWhiteSpace(p))),
                relatedEntityId: shiftId,
                relatedEntityType: "PosCashierShift",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosAlert,
                storeId: storeId);
        }
        catch
        {
            // Cảnh báo lỗi không ảnh hưởng đóng ca.
        }
    }

    /// <summary>
    /// Người nhận cảnh báo cho chủ: quản lý của chi nhánh có quyền xem việc đó + chủ (kể cả khi tài khoản chủ đang gắn cửa hàng
    /// khác — trước đây chủ nhiều cửa hàng không nhận được cảnh báo nào của cửa hàng còn lại), bỏ người vừa thao tác.
    /// </summary>
    internal static Task<List<Guid>> OwnerAlertRecipientsAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, NotifyRecipients.Need need, Guid? exclude,
        CancellationToken cancellationToken) =>
        NotifyRecipients.PickAsync(db, storeId, branchId, NotifyRecipients.ManagerRoles, need, ownerAnywhere: true,
            exclude: exclude, ct: cancellationToken);

    static async Task<string?> TableNameAsync(
        ZKTecoDbContext db, Guid storeId, Guid? resourceId, CancellationToken cancellationToken)
    {
        if (resourceId is not Guid rid) return null;
        var name = await db.PosServiceResources.AsNoTracking()
            .Where(r => r.Id == rid && r.StoreId == storeId)
            .Select(r => r.Name)
            .FirstOrDefaultAsync(cancellationToken);
        return string.IsNullOrWhiteSpace(name) ? null : name.Trim();
    }

    /// <summary>
    /// Đơn bàn đã được thanh toán ở nơi khác (máy khác / chuyển khoản tự hoàn tất) mà máy mất mạng cũng đã thu
    /// tiền và in hóa đơn offline cho chính bàn đó → báo quản lý + chủ để kiểm tra có thu hai lần không.
    /// </summary>
    public static async Task NotifyOfflineDoublePaymentAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid orderId,
        string title,
        string message,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var branchId = await OrderBranchAsync(db, storeId, orderId, cancellationToken);
            var userIds = await OwnerAlertRecipientsAsync(db, storeId, branchId, SeeOrders, null, cancellationToken);
            if (userIds.Count == 0) return;
            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Warning,
                title,
                await WithBranchAsync(db, storeId, branchId, message, cancellationToken),
                relatedEntityId: orderId,
                relatedEntityType: "PosSaleOrder",
                categoryCode: NotificationCategoryCodes.PosAlert,
                storeId: storeId);
        }
        catch
        {
            // Lỗi gửi thông báo không làm hỏng việc đồng bộ đơn offline.
        }
    }

    public static async Task NotifyPurchaseReceiptCompletedAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid receiptId,
        string receiptNo,
        decimal grandTotal,
        string? supplierName,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var branchId = await db.PosStockReceipts.AsNoTracking()
                .Where(r => r.Id == receiptId && r.StoreId == storeId).Select(r => r.BranchId).FirstOrDefaultAsync(cancellationToken);
            // Người vừa bấm hoàn thành phiếu đã thấy kết quả trên màn hình.
            var userIds = await NotifyRecipients.PickAsync(db, storeId, branchId, NotifyRecipients.ManagerRoles,
                new("PosPurchaseReceipts"), exclude: fromUserId, ct: cancellationToken);
            if (userIds.Count == 0) return;

            var title = $"Nhập hàng {receiptNo} · {Vnd(grandTotal)}";
            // Không có NCC thì không in «NCC: —»; formatter thêm tên người nhập (fromUserId).
            var message = string.IsNullOrWhiteSpace(supplierName)
                ? "Đã nhập kho"
                : $"NCC {supplierName.Trim()}";

            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Info,
                title,
                await WithBranchAsync(db, storeId, branchId, message, cancellationToken),
                relatedEntityId: receiptId,
                relatedEntityType: "PosPurchaseReceipt",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosStock,
                storeId: storeId);
        }
        catch
        {
            // Notification failure must not affect receipt completion.
        }
    }

    /// <summary>
    /// Bán / xuất xong mà hàng chạm mức tối thiểu ở KHO CHI NHÁNH vừa bán. Trước đây so tổng tồn cả cửa hàng: trụ sở còn 2
    /// (tối thiểu 5) mà chi nhánh khác còn 4 thì không ai được báo, tới lúc báo lại ghi «còn 4».
    /// </summary>
    public static async Task NotifyLowStockAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid? branchId,
        IEnumerable<(Guid ProductId, string ProductName, decimal OnHand, decimal MinStock)> items,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var watched = items.Where(i => i.MinStock > 0).ToList();
            if (watched.Count == 0) return;
            var label = await NotifyRecipients.BranchLabelAsync(db, storeId, branchId, cancellationToken);
            if (label != null)
            {
                var qty = await PosLowStock.BranchQtyAsync(
                    db, storeId, branchId, watched.Select(i => i.ProductId).ToList(), cancellationToken);
                watched = watched.Select(i => i with { OnHand = qty.GetValueOrDefault(i.ProductId) }).ToList();
            }
            var lowAll = watched.Where(i => i.OnHand <= i.MinStock).ToList();
            if (lowAll.Count == 0) return;

            // Chỉ báo mặt hàng chưa được báo trong ngày ở kho này — cả báo theo đơn lẫn bản tổng hợp sáng
            // (PosStockAlertBackgroundService) dùng chung tiêu đề «Hàng cần nhập thêm» → không còn 2 thông báo
            // khác tên cho cùng một món. «Tồn kho thấp» = tiêu đề cũ, giữ để không báo lại trong ngày chuyển bản.
            var dayStartUtc = (DateTime.UtcNow + TimeSpan.FromHours(7)).Date - TimeSpan.FromHours(7);
            var todayMsgs = await db.Notifications.AsNoTracking()
                .Where(n => n.StoreId == storeId && n.Timestamp >= dayStartUtc &&
                            (n.Title == PosStockAlertBackgroundService.LowStockTitle || n.Title == LegacyLowStockTitle))
                .Select(n => n.Message)
                .Distinct()
                .ToListAsync(cancellationToken);
            var lowItems = lowAll
                .Where(i => !todayMsgs.Any(m => PosLowStock.Mentions(m, label, i.ProductName)))
                .Take(2)
                .ToList();
            if (lowItems.Count == 0) return;

            var userIds = await NotifyRecipients.PickAsync(db, storeId, branchId, NotifyRecipients.ManagerRoles,
                new("PosProducts"), exclude: fromUserId, ct: cancellationToken);
            if (userIds.Count == 0) return;

            var parts = lowItems.Select(i => LowStockText(i.ProductName, i.OnHand, i.MinStock)).ToList();
            if (lowAll.Count > lowItems.Count)
                parts.Add($"+{lowAll.Count - lowItems.Count} món");

            // Không gắn người bán (fromUserId) — tồn thấp không phải việc của người vừa bán; vẫn bỏ họ khỏi người nhận.
            // Loại «Nhắc việc» chứ không phải «Cảnh báo»: hết đường lúc 22 giờ không đáng đổ chuông trong giờ yên lặng.
            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Reminder,
                PosStockAlertBackgroundService.LowStockTitle,
                PosLowStock.WithLabel(label, string.Join(" · ", parts)),
                relatedEntityId: lowItems[0].ProductId,
                relatedEntityType: "PosProduct",
                fromUserId: null,
                categoryCode: NotificationCategoryCodes.PosStock,
                storeId: storeId);
        }
        catch
        {
            // Notification failure must not affect stock updates.
        }
    }

    public static async Task NotifyQrOnlineOrderAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid orderId,
        string orderNo,
        string customerName,
        string phone,
        decimal total,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var branchId = await OrderBranchAsync(db, storeId, orderId, cancellationToken);
            var userIds = await NotifyRecipients.PickAsync(db, storeId, branchId, null, QrOrderStaff, ct: cancellationToken);
            if (userIds.Count == 0) return;

            // Việc cần làm + số tiền lên title; body = khách · SĐT · mã đơn.
            var title = $"Đơn online {Vnd(total)} — gọi xác nhận";
            var message = string.Join(" · ", new[] { customerName, phone, orderNo }
                .Where(s => !string.IsNullOrWhiteSpace(s))
                .Select(s => s.Trim()));
            message = await WithBranchAsync(db, storeId, branchId, message, cancellationToken);

            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Info,
                title,
                message,
                relatedEntityId: orderId,
                relatedEntityType: "PosQrOnlineOrder",
                fromUserId: null,
                categoryCode: NotificationCategoryCodes.PosTable,
                storeId: storeId);
        }
        catch
        {
            // Notification failure must not affect QR online submit.
        }
    }

    public static async Task NotifyQrTableOrderAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid orderId,
        string orderNo,
        string tableName,
        string itemPreview,
        bool needsConfirm,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var branchId = await OrderBranchAsync(db, storeId, orderId, cancellationToken);
            var userIds = await NotifyRecipients.PickAsync(db, storeId, branchId, null, QrOrderStaff, ct: cancellationToken);
            if (userIds.Count == 0) return;

            var title = needsConfirm ? "Đơn QR chờ xác nhận" : "Đơn QR bàn";
            var preview = string.IsNullOrWhiteSpace(itemPreview) ? "có món mới" : itemPreview.Trim();
            // Bàn + món trước, mã đơn ở cuối (ít quan trọng nhất).
            var message = await WithBranchAsync(db, storeId, branchId, $"{tableName} · {preview} · {orderNo}", cancellationToken);

            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Info,
                title,
                message,
                relatedEntityId: orderId,
                relatedEntityType: "PosQrTableOrder",
                fromUserId: null,
                categoryCode: NotificationCategoryCodes.PosTable,
                storeId: storeId);
        }
        catch
        {
            // Notification failure must not affect QR table submit.
        }
    }

    public static async Task NotifyReservationCreatedAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid reservationId,
        string resourceName,
        string customerName,
        string? phone,
        DateTime reservedAt,
        int guestCount,
        bool hasPreOrder,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var branchId = await (
                from r in db.PosResourceReservations.AsNoTracking()
                join t in db.PosServiceResources.AsNoTracking() on r.ResourceId equals t.Id
                where r.Id == reservationId
                select t.BranchId).FirstOrDefaultAsync(cancellationToken);
            // Người vừa đặt không cần báo lại cho chính mình.
            var userIds = await NotifyRecipients.PickAsync(db, storeId, branchId, null, new("PosBooking", Or: ["PosSell"]),
                exclude: fromUserId, ct: cancellationToken);
            if (userIds.Count == 0) return;

            // Giờ khách đến: lịch có thời lượng → ReservedAt (giờ bắt đầu slot); giữ bàn không thời lượng →
            // ReservedAt = lúc bấm đặt, giờ khách đến nằm ở ReservedUntil. Cả hai lưu UTC → đổi giờ VN.
            DateTime? arrivalUtc = reservedAt;
            var saved = await db.PosResourceReservations.AsNoTracking()
                .Where(r => r.Id == reservationId)
                .Select(r => new { r.ReservedAt, r.ReservedUntil, r.DurationMinutes })
                .FirstOrDefaultAsync(cancellationToken);
            if (saved != null)
                arrivalUtc = saved.DurationMinutes is > 0 ? saved.ReservedAt : saved.ReservedUntil;
            var when = arrivalUtc.HasValue
                ? ZKTecoADMS.Application.Helpers.VnTimeHelper.UtcToVn(arrivalUtc.Value)
                    .ToString("HH:mm dd/MM", CultureInfo.InvariantCulture)
                : null;

            var guests = guestCount < 1 ? 1 : guestCount;
            var title = string.Join(" · ", new[] { $"Đặt lịch {resourceName.Trim()}", when }
                .Where(s => !string.IsNullOrWhiteSpace(s)));
            var message = string.Join(" · ", new[]
                {
                    customerName?.Trim(),
                    string.IsNullOrWhiteSpace(phone) ? null : phone.Trim(),
                    $"{guests} khách",
                    hasPreOrder ? "có đặt món" : null,
                }
                .Where(s => !string.IsNullOrWhiteSpace(s)));
            message = await WithBranchAsync(db, storeId, branchId, message, cancellationToken);

            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Info,
                title,
                message,
                relatedEntityId: reservationId,
                relatedEntityType: "PosResourceReservation",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosTable,
                storeId: storeId);
        }
        catch
        {
            // Notification failure must not affect reservation create.
        }
    }

    /// <summary>«Gửi thu ngân» từ tài khoản Order → người có quyền thanh toán (PosSell · Duyệt), chủ / quản lý.</summary>
    public static async Task NotifyPaymentRequestedAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid orderId,
        string message,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var branchId = await OrderBranchAsync(db, storeId, orderId, cancellationToken);
            var userIds = await NotifyRecipients.PickAsync(db, storeId, branchId, null,
                new("PosSell", ModulePermissionAction.Approve), exclude: fromUserId, ct: cancellationToken);
            if (userIds.Count == 0) return;

            await notifications.CreateAndSendToBranchAsync(
                branchId,
                userIds,
                NotificationType.Info,
                "Gửi thu ngân",
                await WithBranchAsync(db, storeId, branchId, message, cancellationToken),
                relatedEntityId: orderId,
                // «PosPaymentRequest» (id = đơn): app mở đúng bàn để thu tiền; thu ngân đang ở màn bán vẫn thấy ngay
                // (thông báo loại đơn bán bị ẩn khi đang thu ngân).
                relatedEntityType: "PosPaymentRequest",
                fromUserId: fromUserId,
                categoryCode: NotificationCategoryCodes.PosTable,
                storeId: storeId);
        }
        catch
        {
            // Lỗi gửi thông báo không làm hỏng thao tác gửi thu ngân (sơ đồ bàn đã báo realtime).
        }
    }

    /// <summary>
    /// Bếp bấm «Ra món» / «Xong»: báo người đã gọi món (người tạo dòng món) + nhân viên được gán khu bàn đó
    /// (Tài khoản › khu phục vụ); khu chưa gán ai thì báo thu ngân đang mở ca. Mỗi đơn một thông báo, không trùng
    /// người; bỏ qua người vừa bấm ở bếp và tài khoản không thuộc cửa hàng. Bấm thông báo mở đúng bàn ở màn bán.
    /// </summary>
    public static async Task NotifyKitchenReadyAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        IReadOnlyCollection<(Guid OrderId, string ProductName, decimal Qty, string? OrderedBy)> lines,
        Guid? fromUserId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            if (lines.Count == 0) return;
            // Người gọi món ghi trên dòng món là email, hoặc tên đăng nhập với tài khoản không có email.
            var names = lines
                .Select(l => l.OrderedBy?.Trim())
                .Where(e => !string.IsNullOrEmpty(e))
                .Select(e => e!.ToLowerInvariant())
                .Distinct()
                .ToList();
            var users = await db.Users.AsNoTracking()
                .Where(u => u.IsActive && u.StoreId == storeId
                    && ((u.Email != null && names.Contains(u.Email.ToLower()))
                        || (u.UserName != null && names.Contains(u.UserName.ToLower())))
                    && (fromUserId == null || u.Id != fromUserId))
                .Select(u => new { u.Id, Email = (u.Email ?? "").ToLower(), UserName = (u.UserName ?? "").ToLower() })
                .ToListAsync(cancellationToken);

            var orderIds = lines.Select(l => l.OrderId).Distinct().ToList();
            var orders = await (
                from o in db.PosSaleOrders.AsNoTracking()
                where orderIds.Contains(o.Id)
                join r in db.PosServiceResources.AsNoTracking() on o.ServiceResourceId equals r.Id into rj
                from r in rj.DefaultIfEmpty()
                select new { o.Id, o.OrderNo, o.BranchId, Table = r != null ? r.Name : null, AreaId = r != null ? (Guid?)r.AreaId : null }
            ).ToListAsync(cancellationToken);

            foreach (var group in lines.GroupBy(l => l.OrderId))
            {
                var order = orders.FirstOrDefault(o => o.Id == group.Key);
                var place = !string.IsNullOrWhiteSpace(order?.Table)
                    ? order!.Table!.Trim()
                    : $"Đơn {order?.OrderNo}".Trim();
                var items = string.Join(", ", group
                    .GroupBy(l => l.ProductName.Trim())
                    .Select(g => $"{g.Key} ×{g.Sum(x => x.Qty):0.##}"));
                var orderedBy = group.Select(l => l.OrderedBy?.Trim().ToLowerInvariant()).Where(e => !string.IsNullOrEmpty(e)).ToHashSet();
                var to = users
                    .Where(u => orderedBy.Contains(u.Email) || orderedBy.Contains(u.UserName))
                    .Select(u => u.Id)
                    .ToList();
                // Đơn tại bàn: thêm người phục vụ khu bàn (khu chưa gán ai → thu ngân đang mở ca).
                if (order?.AreaId is Guid areaId)
                {
                    foreach (var id in await TableServerUserIdsAsync(
                                 db, storeId, areaId, order.BranchId, fromUserId, cancellationToken))
                        if (!to.Contains(id)) to.Add(id);
                }
                if (to.Count == 0) continue;
                // Không gắn tên người ở bếp (fromUserId) — người nhận chỉ cần biết bàn nào, món gì.
                // Loại «PosKitchenReady» (id = đơn): app mở đúng bàn; không bị lọc như thông báo đơn bán khi đang ở màn thu ngân.
                await notifications.CreateAndSendToBranchAsync(
                    order?.BranchId,
                    to,
                    NotificationType.Success,
                    $"{place}: món đã xong",
                    $"{items} — mang ra cho khách",
                    relatedEntityId: group.Key,
                    relatedEntityType: "PosKitchenReady",
                    fromUserId: null,
                    categoryCode: NotificationCategoryCodes.PosTable,
                    storeId: storeId);
            }
        }
        catch
        {
            // Lỗi gửi thông báo không làm hỏng thao tác ở bếp (màn bếp / sơ đồ bàn đã cập nhật realtime).
        }
    }

    /// <summary>
    /// Khách quét QR bàn bấm «Gọi nhân viên» / «Gọi thanh toán»: báo phục vụ khu bàn + thu ngân đang mở ca
    /// (không ai thì mọi thu ngân / phục vụ). Cùng bàn, cùng loại gọi trong <see cref="TableCallCooldown"/> chỉ báo một lần.
    /// </summary>
    public static async Task NotifyTableCallAsync(
        ISystemNotificationService notifications,
        ZKTecoDbContext db,
        Guid storeId,
        Guid resourceId,
        string tableName,
        bool payment,
        CancellationToken cancellationToken = default)
    {
        try
        {
            if (!TableCallAllowed(storeId, resourceId, payment, DateTime.UtcNow)) return;
            var table = await db.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == resourceId && r.StoreId == storeId)
                .Select(r => new { r.AreaId, r.BranchId })
                .FirstOrDefaultAsync(cancellationToken);
            var to = new List<Guid>();
            if (table != null)
                to.AddRange(await TableServerUserIdsAsync(db, storeId, table.AreaId, table.BranchId, null, cancellationToken));
            var cashiers = await OpenShiftCashierIdsAsync(db, storeId, table?.BranchId, null, cancellationToken);
            foreach (var id in cashiers)
                if (!to.Contains(id)) to.Add(id);
            if (to.Count == 0)
            {
                // Quán không gán khu, không dùng ca thu ngân: báo thu ngân / phục vụ của chi nhánh có bàn đó.
                var staff = await NotifyRecipients.PeopleAsync(
                    db, storeId, [nameof(Roles.Cashier), nameof(Roles.Waiter)], cancellationToken);
                to = (await NotifyRecipients.InBranchAsync(db, storeId, table?.BranchId, staff, cancellationToken))
                    .Select(u => u.Id).ToList();
            }
            if (to.Count == 0) return;
            var place = string.IsNullOrWhiteSpace(tableName) ? "Khách" : tableName.Trim();
            await notifications.CreateAndSendToBranchAsync(
                table?.BranchId,
                to,
                payment ? NotificationType.Warning : NotificationType.Info,
                payment ? $"{place} gọi thanh toán" : $"{place} gọi nhân viên",
                payment ? "Khách bấm «Gọi thanh toán» trên QR bàn" : "Khách bấm «Gọi nhân viên» trên QR bàn",
                relatedEntityId: resourceId,
                relatedEntityType: "PosTableCall",
                fromUserId: null,
                categoryCode: NotificationCategoryCodes.PosTable,
                storeId: storeId);
        }
        catch
        {
            // Gọi nhân viên vẫn phát realtime trên sơ đồ bàn dù thông báo lỗi.
        }
    }

    /// <summary>Chống spam gọi nhân viên: cùng bàn + cùng loại chỉ một thông báo mỗi 30 giây.</summary>
    internal static readonly TimeSpan TableCallCooldown = TimeSpan.FromSeconds(30);
    static readonly System.Collections.Concurrent.ConcurrentDictionary<(Guid, Guid, bool), DateTime> LastTableCall = new();

    internal static bool TableCallAllowed(Guid storeId, Guid resourceId, bool payment, DateTime nowUtc)
    {
        var key = (storeId, resourceId, payment);
        while (true)
        {
            if (LastTableCall.TryGetValue(key, out var last))
            {
                if (nowUtc - last < TableCallCooldown) return false;
                if (LastTableCall.TryUpdate(key, nowUtc, last)) break;
            }
            else if (LastTableCall.TryAdd(key, nowUtc)) break;
        }
        // Dọn khóa cũ thỉnh thoảng (bộ nhớ tĩnh).
        if (LastTableCall.Count > 2000)
            foreach (var kv in LastTableCall)
                if (nowUtc - kv.Value > TableCallCooldown) LastTableCall.TryRemove(kv.Key, out _);
        return true;
    }

    /// <summary>
    /// Người phục vụ một bàn: tài khoản được gán khu của bàn (đang hoạt động, đúng cửa hàng); khu chưa gán ai →
    /// thu ngân đang mở ca (đúng chi nhánh). Bỏ <paramref name="exclude"/>.
    /// </summary>
    internal static async Task<List<Guid>> TableServerUserIdsAsync(
        ZKTecoDbContext db, Guid storeId, Guid areaId, Guid? branchId, Guid? exclude,
        CancellationToken cancellationToken)
    {
        var assigned = await (
            from a in db.PosServiceAreaAssignments.IgnoreQueryFilters().AsNoTracking()
            join u in db.Users.AsNoTracking() on a.UserId equals u.Id
            where a.StoreId == storeId && a.AreaId == areaId && a.IsActive && a.CanView
                && u.IsActive && u.StoreId == storeId
                && (exclude == null || u.Id != exclude)
            select u.Id
        ).Distinct().ToListAsync(cancellationToken);
        if (assigned.Count > 0) return assigned;
        return await OpenShiftCashierIdsAsync(db, storeId, branchId, exclude, cancellationToken);
    }

    /// <summary>
    /// Người đang mở ca thu ngân của chi nhánh, còn hoạt động trong cửa hàng. Bàn / ca chưa gắn chi nhánh = trụ sở (trước đây
    /// «chưa gắn» khớp mọi chi nhánh: bàn trụ sở báo cả thu ngân chi nhánh khác).
    /// </summary>
    internal static async Task<List<Guid>> OpenShiftCashierIdsAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, Guid? exclude, CancellationToken cancellationToken)
    {
        if (BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId, cancellationToken))
            is Guid hq)
            branchId ??= hq;
        else
            hq = Guid.Empty;
        var openers = await db.PosCashierShifts.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Status == "Open" && s.Deleted == null && s.OpenedByUserId != null
                && (branchId == null || s.BranchId == branchId || (s.BranchId == null && (hq == Guid.Empty || branchId == hq))))
            .Select(s => s.OpenedByUserId!.Value)
            .Distinct()
            .ToListAsync(cancellationToken);
        if (openers.Count == 0) return openers;
        return await db.Users.AsNoTracking()
            .Where(u => openers.Contains(u.Id) && u.IsActive && u.StoreId == storeId
                && (exclude == null || u.Id != exclude))
            .Select(u => u.Id)
            .ToListAsync(cancellationToken);
    }

    /// <summary>Người làm được đơn QR / đơn online: màn đơn QR, màn bán hàng hoặc màn bếp.</summary>
    static readonly NotifyRecipients.Need QrOrderStaff = new("PosQrOrder", Or: ["PosSell", "PosKds"]);
}
