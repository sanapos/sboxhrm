using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using System.Data;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Api.Services.EInvoice;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Transactions;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/sales")]
[Authorize]
[MaskCostData]
public partial class PosSalesController(
    ZKTecoDbContext dbContext,
    ISystemNotificationService notificationService,
    IModulePermissionService modulePermissionService,
    IHubContext<AttendanceHub> hubContext,
    PosEInvoiceService eInvoiceService) : AuthenticatedControllerBase
{
    /// <summary>Tự lưu HĐ quầy gõ liên tục → tối đa 1 sự kiện / 2 giây / đơn.</summary>
    static class SlotEventThrottle
    {
        static readonly System.Collections.Concurrent.ConcurrentDictionary<Guid, DateTime> Last = new();

        public static bool Allow(Guid orderId)
        {
            var now = DateTime.UtcNow;
            if (Last.TryGetValue(orderId, out var t) && now - t < TimeSpan.FromSeconds(2)) return false;
            Last[orderId] = now;
            if (Last.Count > 5000)
                foreach (var k in Last.Where(kv => now - kv.Value > TimeSpan.FromMinutes(5)).Select(kv => kv.Key).ToList())
                    Last.TryRemove(k, out _);
            return true;
        }
    }

    void NotifyFloorChanged(
        Guid storeId,
        string reason,
        Guid? orderId = null,
        Guid? resourceId = null)
        => PosFloorRealtimeHelper.Notify(hubContext, storeId, reason, orderId, resourceId);

    /// <summary>
    /// Thanh toán (Complete) bắt buộc PosSell Approve — tránh Waiter/Order
    /// bypass bằng CreateSale/UpdateSale với complete=true.
    /// </summary>
    async Task<ActionResult?> DenyIfCannotCompleteSaleAsync(
        CancellationToken ct = default, bool offlineSync = false, Guid? orderId = null, Guid? tableId = null)
    {
        if (!await HasPosSellApproveAsync(ct))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<SaleOrderDto>.Fail(
                    "Tài khoản không có quyền duyệt module PosSell (thanh toán)."));
        // Đơn bán lúc mất mạng: tiền đã thu, ca lúc đó có thể đã đóng → không chặn khi đồng bộ.
        if (offlineSync) return null;
        // Chi nhánh của ĐƠN (đơn bàn ghi về chi nhánh của bàn), không phải chi nhánh máy đang chọn: chủ đang xem «Tất cả
        // chi nhánh» có ca ở trụ sở thu được bàn của chi nhánh B → tiền vào B, không thuộc ca nào.
        var saleBranch = WorkBranchId;
        if (saleBranch != null)
        {
            var doc = orderId is Guid oid && CurrentStoreId is Guid sid
                ? await dbContext.PosSaleOrders.AsNoTracking()
                    .Where(o => o.Id == oid && o.StoreId == sid)
                    .Select(o => new { o.BranchId, o.ServiceResourceId }).FirstOrDefaultAsync(ct)
                : null;
            saleBranch = (await SaleBranchForAsync(doc?.BranchId, doc?.ServiceResourceId ?? tableId, ct)).Branch;
        }
        return await DenyIfCashierShiftClosedAsync(saleBranch, ct);
    }

    /// <summary>
    /// Khi bật ca thu ngân: chặn thanh toán nếu chưa mở ca.
    /// </summary>
    async Task<ActionResult?> DenyIfCashierShiftClosedAsync(Guid? saleBranch, CancellationToken ct = default)
    {
        var storeId = CurrentStoreId;
        if (storeId is not Guid sid || sid == Guid.Empty) return null;
        var enabled = await dbContext.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == sid && s.Deleted == null)
            .Select(s => s.EnableCashierShift)
            .FirstOrDefaultAsync(ct);
        if (!enabled) return null;
        var userId = CurrentUserId;
        var myOpen = dbContext.PosCashierShifts.AsNoTracking()
            .Where(s => s.StoreId == sid && s.Deleted == null && s.Status == "Open" && s.OpenedByUserId == userId);
        // Ca tính tiền theo chi nhánh của ca (PosShiftCashHelper): trước đây ca mở ở chi nhánh A vẫn thanh toán được
        // ở chi nhánh B → phiếu thu rơi ra ngoài ca, ca A báo thiếu / két B không ai đối chiếu.
        if (await myOpen.AnyAsync(s => s.BranchId == null || saleBranch == null || s.BranchId == saleBranch, ct)) return null;
        if (await myOpen.AnyAsync(ct))
            return BadRequest(AppResponse<SaleOrderDto>.Fail(
                "Ca thu ngân đang mở ở chi nhánh khác với đơn này — chọn đúng chi nhánh của đơn rồi mở ca ở đó trước khi thanh toán"));
        return BadRequest(AppResponse<SaleOrderDto>.Fail(
            "Chưa mở ca thu ngân — vào Menu ⋮ trên màn bán hàng → Ca thu ngân để mở ca trước khi thanh toán"));
    }

    /// <summary>
    /// Chỉ chủ cửa hàng / quản trị nền tảng bỏ qua bảng quyền. Giám đốc / quản lý / trưởng phòng theo đúng ô đã tick
    /// (trước đây luôn được thanh toán dù chủ đã bỏ tick). Mẫu quyền Quản lý / Giám đốc mặc định có «Bán hàng · Duyệt».
    /// </summary>
    async Task<bool> HasPosSellApproveAsync(CancellationToken ct = default)
    {
        if (ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole)) return true;
        return await modulePermissionService.HasPermissionAsync(
            CurrentUserId,
            CurrentUserRole,
            CurrentStoreId,
            "PosSell",
            ModulePermissionAction.Approve,
            ct);
    }

    /// <summary>Quyền con bán hàng: Sửa giá khi bán / Giảm giá khi bán / Hủy hóa đơn đã thu.</summary>
    async Task<bool> HasPosSellSubAsync(string module, ModulePermissionAction action, CancellationToken ct = default)
    {
        if (ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole)) return true;
        return await modulePermissionService.HasPermissionAsync(
            CurrentUserId, CurrentUserRole, CurrentStoreId, module, action, ct);
    }

    Task<bool> CanEditSellPriceAsync(CancellationToken ct = default) =>
        HasPosSellSubAsync("PosSellPriceEdit", ModulePermissionAction.Edit, ct);

    Task<bool> CanGiveSellDiscountAsync(CancellationToken ct = default) =>
        HasPosSellSubAsync("PosSellDiscount", ModulePermissionAction.Edit, ct);

    /// <summary>
    /// Bớt / xóa món đã báo bếp (bếp đã làm) cần quyền con «Hủy món đã gửi bếp» (PosSellVoidSent · Duyệt) hoặc mã
    /// quản lý duyệt (<see cref="PosAfterBillApproval.Header"/>). Câu lỗi mở đầu «Cần quản lý duyệt» → app mở hộp để
    /// chủ / quản lý nhập mật khẩu rồi gửi lại. So theo món + biến thể (đổi ghi chú / topping không tính là hủy).
    /// </summary>
    /// <summary>Giỏ mới có ít hơn số đã báo bếp của một món (theo món + biến thể) — tức là hủy món bếp đã làm.</summary>
    public static bool CutsKitchenSent(IEnumerable<PosSaleOrderLine> prior, IEnumerable<SaleLineDto> next)
    {
        var sent = prior
            .Where(l => l.Deleted == null && l.KitchenSentQty > 0)
            .GroupBy(l => (l.ProductId, l.VariantId))
            .ToDictionary(g => g.Key, g => g.Sum(x => x.KitchenSentQty));
        if (sent.Count == 0) return false;
        var qty = next
            .GroupBy(l => (l.ProductId, l.VariantId))
            .ToDictionary(g => g.Key, g => g.Sum(x => x.Qty));
        return sent.Any(kv => qty.GetValueOrDefault(kv.Key) < kv.Value - 0.0001m);
    }

    async Task<string?> DenyVoidKitchenSentAsync(
        Guid storeId, IEnumerable<PosSaleOrderLine> prior, IEnumerable<SaleLineDto> next)
    {
        if (!CutsKitchenSent(prior, next)) return null;
        // Quản lý / giám đốc theo quyền con «Hủy món đã gửi bếp» (mẫu quyền của họ có sẵn); chỉ chủ cửa hàng bỏ qua.
        if (await HasPosSellSubAsync("PosSellVoidSent", ModulePermissionAction.Approve)) return null;
        var approver = PosAfterBillApproval.Validate(
            HttpContext.RequestServices, storeId, Request.Headers[PosAfterBillApproval.Header].ToString());
        if (approver != null)
        {
            HttpContext.Items[PosAfterBillApproval.ApproverItemKey] = approver;
            return null;
        }
        return $"{PosAfterBillApproval.DeniedPrefix}: hủy món đã gửi bếp — tài khoản chưa có quyền «Hủy món đã gửi bếp». "
            + "Gọi chủ / quản lý nhập mật khẩu để duyệt.";
    }

    /// <summary>Lỗi dựng đơn do thiếu quyền đổi giá / chiết khấu → 403 kèm tên quyền cần tick.</summary>
    ActionResult? PricingDenied(string? err) => err switch
    {
        PriceOverrideDeniedMessage => StatusCode(StatusCodes.Status403Forbidden,
            AppResponse<SaleOrderDto>.Fail("Tài khoản không có quyền «Sửa giá khi bán» — nhờ quản lý tick trong Phân quyền.")),
        DiscountDeniedMessage => StatusCode(StatusCodes.Status403Forbidden,
            AppResponse<SaleOrderDto>.Fail("Tài khoản không có quyền «Giảm giá khi bán» — nhờ quản lý tick trong Phân quyền.")),
        _ => null,
    };

    public record SaleLineDto(
        Guid ProductId, decimal Qty, Guid? UnitId, decimal? UnitPrice, Guid? VariantId,
        decimal DiscountAmount = 0, string? LineNote = null,
        List<string>? SerialNumbers = null, List<string>? SerialImeis = null,
        int? DurationMinutes = null, int? BillableMinutes = null,
        DateTime? ServiceStartedAt = null, DateTime? ServiceEndedAt = null,
        Guid? AssignedEmployeeId = null,
        decimal? KitchenSentQty = null,
        string? ToppingsJson = null,
        List<PosStaffCommissionHelper.StaffAssignDto>? StaffAssignments = null,
        DateTime? ServicePausedAt = null,
        int ServicePauseMinutes = 0,
        int? KitchenRound = null,
        // Số tháng bảo hành chỉnh lúc bán (gia hạn / khuyến mãi) — null = theo hàng hóa.
        int? WarrantyMonths = null,
        // Topping + ghi chú lúc báo bếp gần nhất (xem PosKitchenContent) — null = app cũ / chưa báo.
        string? KitchenSentContent = null,
        // Dòng giảm theo % (xem PosLineDiscountHelper); 0 = số tiền cố định, null = app cũ. DiscountAmount luôn là số tiền.
        decimal? DiscountPercent = null);

    public record SalePaymentInputDto(
        decimal Amount,
        string PaymentMethod,
        Guid? BankAccountId = null);

    public record CreateSaleDto(
        List<SaleLineDto> Lines,
        decimal Discount,
        decimal PaidAmount,
        string PaymentMethod,
        string? CustomerName,
        Guid? CustomerId,
        string? Note,
        bool Complete = true,
        bool IsDelivery = false,
        string? DeliveryAddress = null,
        string? DeliveryPhone = null,
        string? DeliveryPartner = null,
        string? DeliveryProvince = null,
        string? DeliveryDistrict = null,
        string? DeliveryWard = null,
        string? DeliveryStatus = null,
        DateTime? DeliveryDate = null,
        string? SoldBy = null,
        Guid? SoldByEmployeeId = null,
        string? SalesChannel = null,
        string? PriceListName = null,
        Guid? PriceListId = null,
        List<SalePaymentInputDto>? Payments = null,
        string? VoucherCode = null,
        decimal PointsToRedeem = 0,
        Guid? ServiceResourceId = null,
        Guid? ResourceSessionId = null,
        DateTime? ServiceStartedAt = null,
        DateTime? ServiceEndedAt = null,
        int? ExpectedLockVersion = null,
        string? DeviceId = null,
        string? DeviceName = null,
        int? InvoiceSlot = null,
        decimal VatAmount = 0,
        bool? IssueEInvoice = null,
        EInvoiceBuyerDto? EInvoiceBuyer = null,
        decimal SurchargeAmount = 0,
        decimal DeliveryFee = 0,
        DateTime? SaleDate = null,
        /// <summary>Mã chống trùng do máy bán sinh; gửi lại cùng mã → trả đơn đã tạo.</summary>
        string? ClientRequestId = null,
        /// <summary>Khuyến mãi máy bán đã áp (tiền giảm đã nằm trong giảm dòng / Discount).</summary>
        string? PromotionsJson = null,
        /// <summary>Đơn bán offline (mất mạng) đồng bộ lại: số HĐ offline cấp trước, giờ bán thật, thiết bị.</summary>
        string? OfflineNo = null,
        DateTime? OfflineAt = null,
        string? OfflineDeviceKey = null,
        /// <summary>Giỏ mở offline mà bàn đã có hóa đơn ở máy khác: lưu thành hóa đơn tách của hóa đơn đang mở
        /// trên bàn (thanh toán riêng không trả bàn / không xóa hóa đơn kia).</summary>
        bool SplitOfTableBill = false,
        /// <summary>Thu luôn nợ cũ: khách đưa vượt số phải trả → phần vượt (tối đa bằng nợ) ghi phiếu thu nợ.</summary>
        bool CollectOldDebt = false,
        /// <summary>Lựa chọn thuế của đơn trên màn bán (thuế trên tổng đơn): «Không VAT» / thuế suất riêng. null = app cũ.</summary>
        bool? OrderVatExempt = null,
        decimal? OrderVatRate = null,
        /// <summary>Đơn offline: người bán lúc mất mạng (máy gửi lên có thể là tài khoản khác đăng nhập sau) — phiếu thu
        /// ghi tên người bán để tiền vào đúng ca.</summary>
        Guid? OfflineSellerUserId = null,
        /// <summary>Đơn / giỏ giữ lúc mất mạng: chi nhánh máy đang chọn lúc bán (xem UseOfflineBranchAsync). Để chuỗi —
        /// giá trị lạ từ máy bán không được làm hỏng cả đơn đã thu tiền.</summary>
        string? OfflineBranchId = null,
        /// <summary>Phụ thu theo % (xem PosSaleOrder.SurchargePercent). null = app cũ, hoặc chưa ai đặt phí cho đơn.</summary>
        decimal? SurchargePercent = null,
        /// <summary>Giảm giá đơn theo % (xem PosSaleOrder.DiscountPercent); 0 = số tiền cố định, null = app cũ. Discount luôn là
        /// số tiền.</summary>
        decimal? DiscountPercent = null);

    public record EInvoiceBuyerDto(
        string? Name = null,
        string? TaxCode = null,
        string? CompanyName = null,
        string? Address = null,
        string? Email = null,
        string? Phone = null);

    public record UpdateSaleDto(
        List<SaleLineDto> Lines,
        decimal Discount,
        decimal PaidAmount,
        string PaymentMethod,
        string? CustomerName,
        Guid? CustomerId,
        string? Note,
        bool Complete = false,
        bool IsDelivery = false,
        string? DeliveryAddress = null,
        string? DeliveryPhone = null,
        string? DeliveryPartner = null,
        string? DeliveryProvince = null,
        string? DeliveryDistrict = null,
        string? DeliveryWard = null,
        string? DeliveryStatus = null,
        DateTime? DeliveryDate = null,
        string? SoldBy = null,
        Guid? SoldByEmployeeId = null,
        string? SalesChannel = null,
        string? PriceListName = null,
        Guid? PriceListId = null,
        List<SalePaymentInputDto>? Payments = null,
        string? VoucherCode = null,
        decimal PointsToRedeem = 0,
        Guid? ServiceResourceId = null,
        Guid? ResourceSessionId = null,
        DateTime? ServiceStartedAt = null,
        DateTime? ServiceEndedAt = null,
        int? ExpectedLockVersion = null,
        string? DeviceId = null,
        string? DeviceName = null,
        int? InvoiceSlot = null,
        decimal VatAmount = 0,
        bool? IssueEInvoice = null,
        EInvoiceBuyerDto? EInvoiceBuyer = null,
        decimal SurchargeAmount = 0,
        decimal DeliveryFee = 0,
        DateTime? SaleDate = null,
        string? PromotionsJson = null,
        /// <summary>Đơn bán offline (mất mạng) đồng bộ lại: số HĐ offline cấp trước, giờ bán thật, thiết bị.</summary>
        string? OfflineNo = null,
        DateTime? OfflineAt = null,
        string? OfflineDeviceKey = null,
        bool CollectOldDebt = false,
        /// <summary>Giỏ máy bán nhận từ server lần đồng bộ gần nhất — server gộp 3 chiều (xem MergeDraftLines).
        /// null = app cũ, lưu đè như trước.</summary>
        List<BaseLineDto>? BaseLines = null,
        bool? OrderVatExempt = null,
        decimal? OrderVatRate = null,
        /// <summary>Đơn offline: người bán lúc mất mạng (máy gửi lên có thể là tài khoản khác đăng nhập sau) — phiếu thu
        /// ghi tên người bán để tiền vào đúng ca.</summary>
        Guid? OfflineSellerUserId = null,
        /// <summary>Đơn / giỏ giữ lúc mất mạng: chi nhánh máy đang chọn lúc bán (xem UseOfflineBranchAsync). Để chuỗi —
        /// giá trị lạ từ máy bán không được làm hỏng cả đơn đã thu tiền.</summary>
        string? OfflineBranchId = null,
        /// <summary>Phụ thu theo % (xem PosSaleOrder.SurchargePercent). null = app cũ, hoặc chưa ai đặt phí cho đơn.</summary>
        decimal? SurchargePercent = null,
        /// <summary>Giảm giá đơn theo % (xem PosSaleOrder.DiscountPercent); 0 = số tiền cố định, null = app cũ. Discount luôn là
        /// số tiền.</summary>
        decimal? DiscountPercent = null);

    public record SaleOrderDto(
        Guid Id,
        string OrderNo,
        string Status,
        string? ReturnStatus,
        decimal SubTotal,
        decimal Discount,
        decimal Total,
        decimal PaidAmount,
        decimal BalanceDue,
        decimal ReturnedAmount,
        string PaymentMethod,
        string? CustomerName,
        Guid? CustomerId,
        string? CustomerCode,
        string? CustomerPhone,
        bool IsDelivery,
        string? DeliveryAddress,
        string? DeliveryPhone,
        string? DeliveryPartner,
        string? DeliveryProvince,
        string? DeliveryDistrict,
        string? DeliveryWard,
        string? DeliveryStatus,
        DateTime? DeliveryDate,
        string? Note,
        DateTime? SaleDate,
        string? SoldBy,
        Guid? SoldByEmployeeId,
        string? SalesChannel,
        string? PriceListName,
        Guid? PriceListId,
        string? VoucherCode,
        decimal VoucherDiscount,
        decimal PointsRedeemed,
        decimal PointsDiscount,
        decimal PointsEarned,
        DateTime CreatedAt,
        string? CreatedBy,
        int PrintCount,
        int DailyOrderIndex,
        decimal DailySalesTotal,
        List<SaleOrderLineDto> Lines,
        Guid? ServiceResourceId = null,
        Guid? ResourceSessionId = null,
        DateTime? ServiceStartedAt = null,
        DateTime? ServiceEndedAt = null,
        string? ServiceResourceCode = null,
        string? ServiceResourceName = null,
        string? ServiceAreaName = null,
        int LockVersion = 0,
        bool IsLocked = false,
        bool IsLockedByMe = false,
        Guid? LockedByUserId = null,
        Guid? LockedByEmployeeId = null,
        string? LockedByDisplayName = null,
        string? LockedByDeviceId = null,
        string? LockedByDeviceName = null,
        DateTime? LockedAt = null,
        DateTime? LockExpiresAt = null,
        int? InvoiceSlot = null,
        decimal VatAmount = 0,
        string? EInvoiceStatus = null,
        string? EInvoiceProvider = null,
        string? EInvoiceNo = null,
        string? EInvoiceSeries = null,
        string? EInvoiceReservationCode = null,
        string? EInvoiceCode = null,
        DateTime? EInvoiceIssuedAt = null,
        string? EInvoiceError = null,
        string? EInvoiceBuyerName = null,
        string? EInvoiceBuyerTaxCode = null,
        string? EInvoiceBuyerEmail = null,
        DateTime? EInvoiceEmailSentAt = null,
        string? EInvoiceKind = null,
        string? EInvoiceOriginalNo = null,
        DateTime? EInvoiceCancelledAt = null,
        string? EInvoiceCancelReason = null,
        Guid? SplitFromOrderId = null,
        decimal SurchargeAmount = 0,
        decimal DeliveryFee = 0,
        string? DeliveryTrackingCode = null,
        string? DeliveryCarrierOrderId = null,
        string? DeliveryCarrierCode = null,
        string? DeliveryLabelUrl = null,
        string? EInvoiceLookupUrl = null,
        string? EInvoiceSellerTaxCode = null,
        bool EInvoicePrintOnReceipt = false,
        string? PromotionsJson = null,
        Guid? PrintTemplateId = null,
        string? PrintNote = null,
        // Thẻ tập / gói buổi cấp từ đơn (chỉ trả ở chi tiết đơn) — vd «The Tap 1 Thang · hạn 21/03/2027».
        List<string>? SessionGrants = null)
    {
        /// <summary>Đơn đã hoàn tất TRƯỚC yêu cầu này (máy khác / webhook / lần gửi trước) — máy bán
        /// báo «đã thanh toán», không coi là vừa thu tiền và không in như đơn mới.</summary>
        public bool AlreadyCompleted { get; init; }

        /// <summary>Số nhóm món server đã gộp từ máy khác vào giỏ gửi lên — máy bán tải lại giỏ theo đơn trả về.</summary>
        public int MergedRemoteLines { get; init; }

        /// <summary>Họ tên người bán / người tạo (chi tiết đơn) — SoldBy/CreatedBy có thể là email tài khoản.</summary>
        public string? SoldByName { get; init; }
        public string? CreatedByName { get; init; }

        /// <summary>Lựa chọn thuế của đơn (màn bán máy khác mở lại đơn giữ «Không VAT» / thuế suất riêng).</summary>
        public bool OrderVatExempt { get; init; }
        public decimal? OrderVatRate { get; init; }

        /// <summary>Phụ thu theo %: null = chưa ai đặt phí, 0 = số tiền cố định, lớn hơn 0 = % tiền hàng.</summary>
        public decimal? SurchargePercent { get; init; }

        /// <summary>Giảm giá đơn theo % tiền hàng; null = số tiền cố định (Discount).</summary>
        public decimal? DiscountPercent { get; init; }

        /// <summary>Phiên của bàn đang mở (chỉ chi tiết đơn tạm có bàn). Máy mở lại bàn từ hóa đơn (rời màn bán rồi quay lại,
        /// bấm thông báo) không qua sơ đồ bàn: thiếu phần này thì phiếu bếp mất số khách, tiền giờ không trừ lúc tạm dừng.</summary>
        public TableSessionDto? TableSession { get; init; }
    }

    /// <summary>Tên trường giống dữ liệu bàn trên sơ đồ để máy bán đọc chung một cách.</summary>
    public record TableSessionDto(
        int GuestCount, int AccumulatedPauseMinutes, string? PauseLog, DateTime? PausedAt, bool IsPaused,
        decimal? DefaultHourlyRate);

    public record SaleOrderSummaryDto(
        Guid Id,
        string OrderNo,
        string Status,
        string? ReturnStatus,
        decimal SubTotal,
        decimal Discount,
        decimal Total,
        decimal PaidAmount,
        decimal BalanceDue,
        decimal ReturnedAmount,
        string PaymentMethod,
        string? CustomerName,
        Guid? CustomerId,
        bool IsDelivery,
        string? DeliveryStatus,
        DateTime? SaleDate,
        DateTime CreatedAt,
        string? CreatedBy,
        string? SoldBy,
        string? SalesChannel,
        int LineCount,
        int PrintCount,
        int LockVersion = 0,
        bool IsLocked = false,
        bool IsLockedByMe = false,
        string? LockedByDisplayName = null,
        string? LockedByDeviceName = null,
        DateTime? LockExpiresAt = null,
        int? InvoiceSlot = null,
        string? LockedByDeviceId = null,
        decimal VatAmount = 0,
        string? EInvoiceStatus = null,
        string? EInvoiceProvider = null,
        string? EInvoiceNo = null,
        string? EInvoiceError = null,
        DateTime? EInvoiceEmailSentAt = null,
        string? EInvoiceKind = null)
    {
        /// <summary>Họ tên người bán khi SoldBy là email tài khoản (chủ cửa hàng…); null nếu SoldBy đã là tên.</summary>
        public string? SoldByName { get; init; }
        /// <summary>Tên bàn / phòng của đơn F&amp;B (danh sách hóa đơn hiện cạnh tên khách); null nếu không gắn bàn.</summary>
        public string? ServiceResourceName { get; init; }
        /// <summary>Phụ thu / phí giao — app cộng vào cột «Tổng» (số khách phải trả) của danh sách hóa đơn.</summary>
        public decimal SurchargeAmount { get; init; }
        public decimal DeliveryFee { get; init; }
    }

    /// <param name="Kind">sale = thu khi bán · deposit = cọc đặt chỗ trừ vào đơn · debt = thu nợ sau.</param>
    public record SalePaymentDto(
        string PaymentNo, decimal Amount, string PaymentMethod,
        DateTime PaidAt, string? Note, string? CreatedBy, string Kind = "sale");

    public record SaleReturnSummaryDto(
        string ReturnNo, decimal RefundAmount, DateTime CreatedAt, string? Note, string? CreatedBy,
        string? RefundPaymentMethod, bool IsVoided = false);

    public record SaleReturnListItemDto(
        string ReturnNo,
        Guid OrderId,
        string OrderNo,
        decimal RefundAmount,
        string? RefundPaymentMethod,
        DateTime CreatedAt,
        string? Note,
        string? CreatedBy,
        string? CustomerName,
        bool IsVoided = false);

    public record CancelSaleReturnDto(string ReturnNo);

    public record SaleOrderLineDto(
        Guid Id,
        Guid ProductId,
        Guid? VariantId,
        string ProductName,
        string? UnitName,
        decimal Qty,
        decimal UnitPrice,
        decimal DiscountAmount,
        decimal LineTotal,
        string? LineNote,
        decimal ReturnedQty = 0,
        List<string>? SerialNumbers = null,
        int? DurationMinutes = null,
        int? BillableMinutes = null,
        DateTime? ServiceStartedAt = null,
        DateTime? ServiceEndedAt = null,
        decimal KitchenSentQty = 0,
        DateTime? KitchenSentAt = null,
        string? ToppingsJson = null,
        Guid? AssignedEmployeeId = null,
        string? StaffAssignmentsJson = null,
        DateTime? ServicePausedAt = null,
        int ServicePauseMinutes = 0,
        int KitchenRound = 0,
        string? ProductCode = null,
        int? WarrantyMonths = null,
        DateTime? WarrantyExpiry = null,
        string? KitchenSentContent = null,
        bool KitchenContentPending = false,
        // Trạng thái bếp (KDS) để màn bán hiện «Đang làm / Xong / Đã ra» trên dòng món. Số xong gồm cả phần đang chờ
        // mang ra («Xong 1/2» khi khách gọi thêm 1).
        decimal KitchenDoneQty = 0,
        string? KitchenPrepStatus = null,
        // Dòng giảm theo % thành tiền trước giảm; null = số tiền cố định (DiscountAmount).
        decimal? DiscountPercent = null);

    [HttpGet("return-history")]
    [RequireModulePermission("PosSaleReturns", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListReturnHistory(
        [FromQuery] string? search,
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 10, 200);

        var baseFilter = dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.Deleted == null &&
                        t.TransactionType == PosStockTransactionType.Return &&
                        t.SaleOrderId != null &&
                        t.ReferenceNo != null &&
                        (t.Note == null || !t.Note.StartsWith("Hủy đơn")))
            .ApplyBranchScope(HttpContext.BranchContext());

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            baseFilter = baseFilter.Where(t =>
                VnSearch.Has(t.ReferenceNo, s) ||
                (t.SaleOrder != null && VnSearch.Has(t.SaleOrder.OrderNo, s)) ||
                (t.SaleOrder != null && t.SaleOrder.CustomerName != null &&
                 VnSearch.Has(t.SaleOrder.CustomerName, s)));
        }
        if (from.HasValue || to.HasValue)
        {
            // Lọc theo ngày trả (UTC+7, theo giờ cắt ngày của cửa hàng) — như danh sách hóa đơn.
            var dayStart = await dbContext.PosStoreSellSettings.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null)
                .Select(x => (int?)x.ReportDayStartHour)
                .FirstOrDefaultAsync() ?? 0;
            var (fromUtc, toUtc, _, _) = Reports.ReportHelpers.PosBusinessRange(from, to, Math.Clamp(dayStart, 0, 23));
            baseFilter = baseFilter.Where(t => t.CreatedAt >= fromUtc && t.CreatedAt < toUtc);
        }

        var groupQuery = baseFilter
            .GroupBy(t => new { t.ReferenceNo, t.SaleOrderId })
            .Select(g => new
            {
                g.Key.ReferenceNo,
                g.Key.SaleOrderId,
                MaxCreatedAt = g.Max(x => x.CreatedAt),
                HasActive = g.Any(x => x.IsActive),
            });

        var total = await groupQuery.CountAsync();
        var pageKeys = await groupQuery
            .OrderByDescending(x => x.MaxCreatedAt)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .ToListAsync();

        if (pageKeys.Count == 0)
            return Ok(AppResponse<object>.Success(new { total, page, pageSize, items = Array.Empty<SaleReturnListItemDto>() }));

        var refNos = pageKeys.Select(k => k.ReferenceNo!).Distinct().ToList();
        var pageTxs = await baseFilter
            .Include(t => t.SaleOrder)
            .Where(t => refNos.Contains(t.ReferenceNo!))
            .ToListAsync();

        var keySet = pageKeys
            .Select(k => (k.ReferenceNo!, k.SaleOrderId!.Value))
            .ToHashSet();
        pageTxs = pageTxs
            .Where(t => keySet.Contains((t.ReferenceNo!, t.SaleOrderId!.Value)))
            .ToList();

        // Phiếu đã hủy (thẻ kho «Hủy trả hàng: …» ghi kèm đơn) — chỉ hỏi các đơn của trang; trước đây quét mọi thẻ kho
        // của cửa hàng theo ghi chú (không có chỉ mục) ở mỗi lần mở danh sách.
        var pageOrderIds = pageKeys.Select(k => k.SaleOrderId!.Value).Distinct().ToList();
        var voidedSet = (await dbContext.PosStockTransactions.AsNoTracking()
                .Where(t => t.StoreId == storeId && t.Deleted == null &&
                            t.SaleOrderId != null && pageOrderIds.Contains(t.SaleOrderId.Value) &&
                            t.Note != null && t.Note.StartsWith("Hủy trả hàng") && t.ReferenceNo != null)
                .Select(t => t.ReferenceNo!)
                .Distinct()
                .ToListAsync())
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        var ledgerAmounts = await ReturnSlipAmountsAsync(storeId, pageOrderIds);
        var items = pageKeys.Select(k =>
        {
            var g = pageTxs
                .Where(t => t.ReferenceNo == k.ReferenceNo && t.SaleOrderId == k.SaleOrderId)
                .ToList();
            var returnNo = k.ReferenceNo!;
            var isVoided = !k.HasActive || voidedSet.Contains(returnNo);
            var first = g.OrderByDescending(x => x.CreatedAt).First();
            ParseReturnNote(first.Note, out var pm, out var cleanNote);
            var amount = ledgerAmounts.TryGetValue((k.SaleOrderId!.Value, returnNo), out var la)
                ? la
                : PosSaleReturnLedger.LegacySlipRefund(isVoided ? g : g.Where(x => x.IsActive));
            return new SaleReturnListItemDto(
                returnNo,
                k.SaleOrderId!.Value,
                first.SaleOrder?.OrderNo ?? "",
                amount,
                pm,
                // Max() trong GROUP BY trả DateTime không có Kind → JSON thiếu «Z», máy khách hiển thị lệch 7 giờ.
                DateTime.SpecifyKind(k.MaxCreatedAt, DateTimeKind.Utc),
                cleanNote,
                first.CreatedBy,
                first.SaleOrder?.CustomerName,
                isVoided);
        }).ToList();

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, items }));
    }

    [HttpGet("products")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetSellProducts(
        [FromQuery] string? search,
        [FromQuery] Guid? categoryId,
        [FromQuery] bool categoryIncludeChildren = true,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 48,
        [FromQuery] DateTime? updatedSince = null,
        [FromQuery] string? ids = null,
        [FromQuery] bool componentStocks = false)
    {
        var storeId = RequiredStoreId;
        var serverTime = DateTime.UtcNow;
        page = Math.Max(1, page);
        // Đồng bộ phần thay đổi (updatedSince): thường vài món → cho trang lớn hơn.
        pageSize = Math.Clamp(pageSize, 1, updatedSince.HasValue ? 500 : 100);

        var query = dbContext.PosProducts
            .AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive
                        && p.IsDirectSale && !p.IsTopping);

        // Mở bàn mà máy chưa có các món này trong danh mục: lấy đúng các món đó một lượt, kèm đủ ĐVT + biến thể.
        if (!string.IsNullOrWhiteSpace(ids))
        {
            var wanted = ids.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(x => Guid.TryParse(x, out var g) ? g : Guid.Empty)
                .Where(g => g != Guid.Empty).Distinct().Take(100).ToList();
            query = query.Where(p => wanted.Contains(p.Id));
            page = 1;
            pageSize = 100;
        }

        // Máy bán đã có danh mục đầy đủ: chỉ trả món đổi sau mốc này + id món đã xóa / ngừng bán
        // + tổng số món đang bán (máy tự kiểm tra lệch → tải lại toàn bộ).
        int? sellableTotal = null;
        List<Guid>? removedIds = null;
        Dictionary<Guid, decimal> changedComponents = [];
        if (updatedSince is DateTime since)
        {
            var sinceUtc = DateTime.SpecifyKind(since.ToUniversalTime(), DateTimeKind.Unspecified);
            sellableTotal = await query.CountAsync();
            removedIds = await dbContext.PosProducts.IgnoreQueryFilters().AsNoTracking()
                .Where(p => p.StoreId == storeId
                            && ((p.UpdatedAt ?? p.CreatedAt) > sinceUtc || (p.Deleted != null && p.Deleted > sinceUtc))
                            && !(p.Deleted == null && p.IsActive && p.IsDirectSale && !p.IsTopping))
                .Select(p => p.Id)
                .Take(5000)
                .ToListAsync();
            // Thành phần combo / nguyên liệu đổi tồn: combo và món định lượng dùng nó không có UpdatedAt mới nên trước đây
            // không được trả — kho nhập lại rồi mà combo vẫn «Hết hàng» tới lần tải toàn bộ (6 giờ).
            changedComponents = await dbContext.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && (p.UpdatedAt ?? p.CreatedAt) > sinceUtc
                            && (dbContext.PosProductComboLines.Any(x => x.ComponentProductId == p.Id && x.Deleted == null)
                                || dbContext.PosProductRecipeLines.Any(x => x.ComponentProductId == p.Id && x.Deleted == null)))
                .Select(p => new { p.Id, p.OnHandQty })
                .ToDictionaryAsync(p => p.Id, p => p.OnHandQty);
            // Máy bán bản mới (componentStocks): chỉ cần tồn mới của thành phần, tự tính lại món dùng nó — đường / ly nhựa
            // dùng chung vài trăm món thì mỗi lần bán không phải tải lại vài trăm món. Bản cũ: trả cả món, có chặn trên.
            List<Guid> parentIds = [];
            if (!componentStocks && changedComponents.Count > 0)
            {
                var changedIds = changedComponents.Keys.ToList();
                var recipeParents = await dbContext.PosProductRecipeLines.AsNoTracking()
                    .Where(x => x.StoreId == storeId && x.Deleted == null && changedIds.Contains(x.ComponentProductId))
                    .Select(x => x.ParentProductId).Distinct().ToListAsync();
                parentIds = await dbContext.PosProductComboLines.AsNoTracking()
                    .Where(x => x.StoreId == storeId && x.Deleted == null
                                && (changedIds.Contains(x.ComponentProductId) || recipeParents.Contains(x.ComponentProductId)))
                    .Select(x => x.ComboProductId).Distinct().ToListAsync();
                parentIds = parentIds.Concat(recipeParents).Distinct().Take(100).ToList();
            }
            query = query.Where(p => (p.UpdatedAt ?? p.CreatedAt) > sinceUtc || parentIds.Contains(p.Id));
        }

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            query = query.Where(p =>
                VnSearch.Has(p.Name, s) ||
                VnSearch.Has(p.ProductCode, s) ||
                (p.Barcode != null && VnSearch.Has(p.Barcode, s)));
        }

        if (categoryId.HasValue)
        {
            if (categoryIncludeChildren)
            {
                var catIds = await GetSellCategoryDescendantIdsAsync(storeId, categoryId.Value);
                query = query.Where(p => p.CategoryId != null && catIds.Contains(p.CategoryId.Value));
            }
            else
            {
                query = query.Where(p => p.CategoryId == categoryId);
            }
        }

        // Một query lấy total + catalogVersion (tránh 2 scan filter).
        var stats = await query
            .GroupBy(_ => 1)
            .Select(g => new
            {
                Total = g.Count(),
                CatalogVersion = g.Max(p => p.UpdatedAt ?? p.CreatedAt),
            })
            .FirstOrDefaultAsync();
        var total = stats?.Total ?? 0;
        var catalogVersion = stats?.CatalogVersion;

        // Thứ tự thực đơn: NHÓM trước, món trong nhóm sau. SortOrder của món được đánh
        // lại từ 0 ở TỪNG nhóm (NextProductSortOrderAsync), nên xếp theo SortOrder suông
        // thì xem «Tất cả» sẽ xen món của các nhóm vào nhau.
        var products = await query
            .OrderBy(p => p.CategoryId == null)
            .ThenBy(p => p.Category!.SortOrder)
            .ThenBy(p => p.Category!.Name)
            .ThenBy(p => p.SortOrder)
            .ThenByDescending(p => p.IsFavorite)
            .ThenBy(p => p.Name)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(p => new
            {
                p.Id,
                p.ProductCode,
                p.Barcode,
                p.Name,
                p.CategoryId,
                CategoryName = p.Category != null ? p.Category.Name : null,
                ProductType = p.ProductType.ToString(),
                p.CostPrice,
                p.BasePrice,
                p.VatRate,
                p.VatExempt,
                p.OnHandQty,
                p.ReservedQty,
                p.ImageUrl,
                p.BaseUnitName,
                p.IsDirectSale,
                p.IsFavorite,
                p.SortOrder,
                SaleQuickNotesJson = p.SaleQuickNotesJson,
                p.UpdatedAt,
                p.WarrantyMonths,
                p.RequiresSerial,
                p.AllowDecimalQty,
                p.AllowAreaQty,
                p.AllowAreaLength,
                p.AllowAreaWidth,
                p.AllowAreaHeight,
                p.AreaQuickSizes,
                p.IsMadeToOrder,
                p.PriceByArea,
                p.MinPricePerSet,
                p.IsTopping,
                p.AllowToppings,
                p.AutoOpenToppingPopup,
                p.ShowComboComponentsOnSell,
                p.ComboTrackStock,
                CommissionMode = p.CommissionMode.ToString(),
                p.CommissionPercent,
                p.CommissionFixed,
                p.CommissionPerSession,
                p.SellerCommissionPercent,
                VariantCount = p.Variants.Count(v => v.Deleted == null && v.IsActive),
                p.DailySoldOutOn,
                // Dịch vụ tính giờ / gói giờ — thiếu các trường này món thêm từ lưới bán bị coi là hàng thường
                // (không đồng hồ, SL không tự tăng) → đồng hồ «lúc chạy lúc không».
                ServiceBillingMode = p.ServiceBillingMode.ToString(),
                p.MinBillMinutes,
                p.BillRoundMinutes,
                p.GraceMinutes,
                p.RoundAfterMinutes,
                p.DefaultDurationMinutes,
                p.SessionPackCount,
                p.SessionPackValidDays,
                p.OpeningFee,
                p.OpeningMinutes,
                p.TimeSurchargesJson,
                p.TimePackageMinutes,
                p.OvertimeProductId,
                p.TimeAlertBeforeMinutes,
                p.ScalePlu,
            })
            .ToListAsync();

        var productIds = products.Select(p => p.Id).ToList();
        var units = productIds.Count == 0
            ? []
            : await dbContext.PosProductUnits.AsNoTracking()
                .Where(u => u.StoreId == storeId && u.Deleted == null &&
                            productIds.Contains(u.ProductId))
                .Select(u => new
                {
                    u.Id,
                    u.ProductId,
                    u.UnitName,
                    u.ConversionRate,
                    u.BasePrice,
                    u.IsDirectSale,
                    u.IsBaseUnit,
                    u.Barcode, // máy bán lưu lại để quét mã thùng / lốc lúc mất mạng
                })
                .ToListAsync();

        var variants = productIds.Count == 0
            ? []
            : await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => v.StoreId == storeId && v.Deleted == null && v.IsActive &&
                            productIds.Contains(v.ProductId))
                .Select(v => new
                {
                    v.Id,
                    v.ProductId,
                    v.SkuCode,
                    v.Barcode,
                    v.Name,
                    v.AttributeJson,
                    v.CostPrice,
                    v.BasePrice,
                    v.OnHandQty,
                    v.IsActive,
                })
                .ToListAsync();

        // Tồn hiển thị = tồn của chi nhánh đang bán (khớp kiểm tồn lúc thanh toán), không phải tổng cả cửa hàng.
        var (sellBranch, sellHq) = SaleBranchScope();
        var branchQty = sellBranch is Guid sellBranchId && productIds.Count > 0
            ? await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetBranchQtyAsync(
                dbContext, storeId, sellBranchId, sellHq, productIds)
            : null;
        decimal ShownQty(Guid productId, Guid? variantId, decimal total) =>
            branchQty == null ? total : branchQty.GetValueOrDefault((productId, variantId));

        var unitsByProduct = units.GroupBy(u => u.ProductId)
            .ToDictionary(g => g.Key, g => g.ToList());
        var variantsByProduct = variants
            .Select(v => new
            {
                v.Id, v.ProductId, v.SkuCode, v.Barcode, v.Name, v.AttributeJson, v.CostPrice, v.BasePrice,
                OnHandQty = ShownQty(v.ProductId, v.Id, v.OnHandQty), v.IsActive,
            })
            .GroupBy(v => v.ProductId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var comboIds = products
            .Where(p => p.ProductType == nameof(PosProductType.Combo))
            .Select(p => p.Id)
            .ToList();
        var comboLinesFlat = comboIds.Count == 0
            ? []
            : await dbContext.PosProductComboLines.AsNoTracking()
                .Include(x => x.ComponentProduct)
                .Where(x => comboIds.Contains(x.ComboProductId) && x.Deleted == null)
                .Select(x => new
                {
                    x.ComboProductId,
                    x.ComponentProductId,
                    ComponentProductCode = x.ComponentProduct != null ? x.ComponentProduct.ProductCode : "",
                    ComponentProductName = x.ComponentProduct != null ? x.ComponentProduct.Name : "",
                    x.Qty,
                    ComponentOnHandQty = x.ComponentProduct != null ? x.ComponentProduct.OnHandQty : 0m,
                    ComponentBasePrice = x.ComponentProduct != null ? x.ComponentProduct.BasePrice : 0m,
                    ComponentProductType = x.ComponentProduct != null ? x.ComponentProduct.ProductType.ToString() : "",
                    CommissionMode = x.ComponentProduct != null ? x.ComponentProduct.CommissionMode.ToString() : "None",
                    CommissionPercent = x.ComponentProduct != null ? x.ComponentProduct.CommissionPercent : 0m,
                    CommissionFixed = x.ComponentProduct != null ? x.ComponentProduct.CommissionFixed : 0m,
                    // Tính lại theo thành phần hiện tại (cờ lưu trên dòng combo chỉ chụp lúc lưu combo).
                    // Thành phần có định lượng «mọi size» trừ NVL chứ không trừ tồn riêng → không giới hạn combo theo
                    // tồn của nó (hàng chế biến tồn 0 làm combo hiện «hết hàng»).
                    TrackStock = x.ComponentProduct != null
                        && (x.ComponentProduct.ProductType == PosProductType.Goods
                            || x.ComponentProduct.ProductType == PosProductType.Material
                            || (x.ComponentProduct.ProductType == PosProductType.Topping && x.ComponentProduct.ToppingTrackStock))
                        && !dbContext.PosProductRecipeLines.Any(r => r.ParentProductId == x.ComponentProductId
                            && r.Deleted == null && r.VariantId == null && r.UnitId == null),
                })
                .ToListAsync();
        var comboLinesByProduct = comboLinesFlat
            .GroupBy(x => x.ComboProductId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var recipeParentIds = products
            .Where(p => p.ProductType != nameof(PosProductType.Combo))
            .Select(p => p.Id)
            .ToList();
        var recipeLinesFlat = recipeParentIds.Count == 0
            ? []
            : await dbContext.PosProductRecipeLines.AsNoTracking()
                .Include(x => x.ComponentProduct)
                .Where(x => recipeParentIds.Contains(x.ParentProductId) && x.Deleted == null)
                .Select(x => new
                {
                    x.ParentProductId,
                    x.ComponentProductId,
                    ComponentProductCode = x.ComponentProduct != null ? x.ComponentProduct.ProductCode : "",
                    ComponentProductName = x.ComponentProduct != null ? x.ComponentProduct.Name : "",
                    x.Qty,
                    ComponentOnHandQty = x.ComponentProduct != null ? x.ComponentProduct.OnHandQty : 0m,
                    ComponentBasePrice = x.ComponentProduct != null ? x.ComponentProduct.BasePrice : 0m,
                    ComponentUnitName = x.ComponentProduct != null ? x.ComponentProduct.BaseUnitName : "",
                    x.VariantId,
                    x.UnitId,
                })
                .ToListAsync();
        var recipeLinesByProduct = recipeLinesFlat
            .GroupBy(x => x.ParentProductId)
            .ToDictionary(g => g.Key, g => g.ToList());

        // Thành phần combo / NVL định lượng: «còn bán được» tính theo tồn chi nhánh đang bán như lúc thanh toán kiểm
        // (trước đây theo tổng cả cửa hàng → màn bán báo còn mà thanh toán bị chặn ở chi nhánh hết hàng).
        var comboNeeds = await PosSaleStockHelper.ComboStockNeedsAsync(dbContext, comboIds);
        var componentIds = comboLinesFlat.Select(x => x.ComponentProductId)
            .Concat(recipeLinesFlat.Select(x => x.ComponentProductId))
            .Concat(comboNeeds.Values.SelectMany(x => x).Select(x => x.ProductId))
            .Concat(changedComponents.Keys)
            .Where(id => branchQty == null || !productIds.Contains(id))
            .Distinct().ToList();
        var componentBranchQty = sellBranch is Guid compBranchId && componentIds.Count > 0
            ? await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetBranchQtyAsync(
                dbContext, storeId, compBranchId, sellHq, componentIds)
            : null;
        decimal CompQty(Guid componentId, decimal total) =>
            sellBranch == null ? total
            : componentBranchQty != null && componentIds.Contains(componentId)
                ? componentBranchQty.GetValueOrDefault((componentId, null))
                : ShownQty(componentId, null, total);

        var toppingRows = productIds.Count == 0
            ? []
            : await dbContext.PosProductToppingOptions.AsNoTracking()
                .Include(t => t.ToppingProduct)
                .Where(t => productIds.Contains(t.ProductId) && t.StoreId == storeId
                            && t.Deleted == null && t.IsActive)
                .OrderBy(t => t.SortOrder)
                .ToListAsync();
        var toppingMap = toppingRows
            .GroupBy(t => t.ProductId)
            .ToDictionary(
                g => g.Key,
                g => g.Select(t => new
                {
                    t.Id,
                    t.ToppingProductId,
                    ToppingName = t.ToppingProduct != null ? t.ToppingProduct.Name : "",
                    ExtraPrice = t.ExtraPrice ?? (t.ToppingProduct != null ? t.ToppingProduct.BasePrice : 0),
                    t.SortOrder,
                }).ToList());

        var toppingLinks = productIds.Count == 0
            ? []
            : await dbContext.PosProductToppingGroupLinks.AsNoTracking()
                .Where(l => productIds.Contains(l.ProductId) && l.StoreId == storeId
                            && l.Deleted == null && l.IsActive)
                .OrderBy(l => l.SortOrder)
                .ToListAsync();
        var toppingGroupIds = toppingLinks.Select(l => l.GroupId).Distinct().ToList();
        var toppingGroups = toppingGroupIds.Count == 0
            ? new Dictionary<Guid, PosToppingGroup>()
            : await dbContext.PosToppingGroups.AsNoTracking()
                .Where(g => toppingGroupIds.Contains(g.Id) && g.StoreId == storeId
                            && g.Deleted == null && g.IsActive)
                .ToDictionaryAsync(g => g.Id);
        var toppingGroupItems = toppingGroupIds.Count == 0
            ? []
            : await dbContext.PosToppingGroupItems.AsNoTracking()
                .Include(i => i.ToppingProduct)
                .Where(i => toppingGroupIds.Contains(i.GroupId) && i.StoreId == storeId
                            && i.Deleted == null && i.IsActive)
                .OrderBy(i => i.SortOrder)
                .ToListAsync();
        var toppingItemsByGroup = toppingGroupItems
            .GroupBy(i => i.GroupId)
            .ToDictionary(g => g.Key, g => g.ToList());
        var toppingGroupIdsByProduct = toppingLinks
            .GroupBy(l => l.ProductId)
            .ToDictionary(g => g.Key, g => g.Select(x => x.GroupId).Distinct().ToList());
        var toppingGroupsByProduct = toppingLinks
            .GroupBy(l => l.ProductId)
            .ToDictionary(
                g => g.Key,
                g => g.Select(link =>
                {
                    toppingGroups.TryGetValue(link.GroupId, out var grp);
                    toppingItemsByGroup.TryGetValue(link.GroupId, out var gItems);
                    gItems ??= [];
                    return new
                    {
                        Id = grp?.Id ?? link.GroupId,
                        Name = grp?.Name ?? "",
                        SortOrder = grp?.SortOrder ?? link.SortOrder,
                        Items = gItems.Select(i => new
                        {
                            i.Id,
                            i.ToppingProductId,
                            ToppingName = i.ToppingProduct != null ? i.ToppingProduct.Name : "",
                            ExtraPrice = i.ExtraPrice ?? i.ToppingProduct?.BasePrice ?? 0,
                            i.SortOrder,
                        }).ToList(),
                    };
                }).ToList());

        var sellBizDate = PosDailySoldOutHelper.BusinessDate(
            await dbContext.PosStoreSellSettings.AsNoTracking()
                .Where(s => s.StoreId == storeId && s.Deleted == null)
                .Select(s => (int?)s.ReportDayStartHour)
                .FirstOrDefaultAsync() ?? 0);

        var items = products.Select(p =>
        {
            var comboLines = comboLinesByProduct.GetValueOrDefault(p.Id, []);
            var recipeLines = recipeLinesByProduct.GetValueOrDefault(p.Id, []);
            var stockNeeds = comboNeeds.GetValueOrDefault(p.Id, []);
            decimal? sellableQty = null;
            if (p.ProductType == nameof(PosProductType.Combo))
            {
                var fromComponents = stockNeeds.Count == 0
                    ? 999999999m
                    : stockNeeds.Min(n =>
                        PosQtyRules.CanMake(CompQty(n.ProductId, n.OnHandQty), n.Qty, p.AllowDecimalQty || p.AllowAreaQty));
                sellableQty = PosProductTypeRules.ComboSellableQty(
                    fromComponents, ShownQty(p.Id, null, p.OnHandQty), p.ComboTrackStock);
            }
            else if (recipeLines.Any(cl => cl.VariantId == null && cl.UnitId == null))
            {
                // Theo định lượng «mọi size» (size khai riêng kiểm tra lúc thêm vào giỏ).
                sellableQty = recipeLines.Where(cl => cl.VariantId == null && cl.UnitId == null).Min(cl =>
                    PosQtyRules.CanMake(CompQty(cl.ComponentProductId, cl.ComponentOnHandQty), cl.Qty, p.AllowDecimalQty || p.AllowAreaQty));
            }

            return new
            {
                p.Id,
                p.ProductCode,
                p.Barcode,
                p.Name,
                p.CategoryId,
                p.CategoryName,
                p.ProductType,
                p.CostPrice,
                p.BasePrice,
                p.VatRate,
                p.VatExempt,
                // Topping có tồn cũng kiểm theo chi nhánh lúc thanh toán → hiện tồn chi nhánh (trước đây hiện tổng cửa
                // hàng: màn bán thấy còn mà thanh toán bị chặn).
                OnHandQty = p.ProductType == nameof(PosProductType.Goods) || p.ProductType == nameof(PosProductType.Material)
                    || p.ProductType == nameof(PosProductType.Topping)
                    ? ShownQty(p.Id, null, p.OnHandQty) : p.OnHandQty,
                p.ReservedQty,
                p.ImageUrl,
                p.BaseUnitName,
                p.IsDirectSale,
                p.IsFavorite,
                p.SortOrder,
                SaleQuickNotes = PosSaleQuickNotesHelper.Parse(p.SaleQuickNotesJson),
                p.UpdatedAt,
                p.WarrantyMonths,
                p.RequiresSerial,
                p.AllowDecimalQty,
                p.AllowAreaQty,
                p.AllowAreaLength,
                p.AllowAreaWidth,
                p.AllowAreaHeight,
                p.AreaQuickSizes,
                p.IsMadeToOrder,
                p.PriceByArea,
                p.MinPricePerSet,
                p.IsTopping,
                p.AllowToppings,
                p.AutoOpenToppingPopup,
                p.ShowComboComponentsOnSell,
                p.ComboTrackStock,
                p.CommissionMode,
                p.CommissionPercent,
                p.CommissionFixed,
                p.CommissionPerSession,
                p.SellerCommissionPercent,
                p.VariantCount,
                p.ServiceBillingMode,
                p.MinBillMinutes,
                p.BillRoundMinutes,
                p.GraceMinutes,
                p.RoundAfterMinutes,
                p.DefaultDurationMinutes,
                p.SessionPackCount,
                p.SessionPackValidDays,
                p.OpeningFee,
                p.OpeningMinutes,
                p.TimeSurchargesJson,
                p.TimePackageMinutes,
                p.OvertimeProductId,
                p.TimeAlertBeforeMinutes,
                p.ScalePlu,
                IsDailySoldOut = PosDailySoldOutHelper.IsLockedToday(p.DailySoldOutOn, sellBizDate),
                ToppingOptions = toppingMap.GetValueOrDefault(p.Id),
                ToppingGroupIds = toppingGroupIdsByProduct.GetValueOrDefault(p.Id),
                ToppingGroups = toppingGroupsByProduct.GetValueOrDefault(p.Id),
                SellableQty = sellableQty,
                ComboLines = comboLines.Select(cl => new
                {
                    cl.ComponentProductId,
                    cl.ComponentProductCode,
                    cl.ComponentProductName,
                    cl.Qty,
                    ComponentOnHandQty = CompQty(cl.ComponentProductId, cl.ComponentOnHandQty),
                    cl.ComponentBasePrice,
                    cl.ComponentProductType,
                    cl.CommissionMode,
                    cl.CommissionPercent,
                    cl.CommissionFixed,
                    cl.TrackStock,
                }).ToList(),
                // Combo có món chế biến: máy bán kiểm / trừ theo nguyên liệu. Combo thường: ComboLines đã đủ.
                StockNeeds = !stockNeeds.Any(n => n.FromRecipe) ? null : stockNeeds.Select(n => new
                {
                    ComponentProductId = n.ProductId,
                    ComponentProductName = n.Name,
                    ComponentProductType = n.Type.ToString(),
                    n.Qty,
                    ComponentOnHandQty = CompQty(n.ProductId, n.OnHandQty),
                }).ToList(),
                RecipeLines = recipeLines.Select(cl => new
                {
                    cl.ComponentProductId,
                    cl.ComponentProductCode,
                    cl.ComponentProductName,
                    cl.Qty,
                    ComponentOnHandQty = CompQty(cl.ComponentProductId, cl.ComponentOnHandQty),
                    cl.ComponentBasePrice,
                    cl.ComponentUnitName,
                    cl.VariantId,
                    cl.UnitId,
                }).ToList(),
                Units = unitsByProduct.GetValueOrDefault(p.Id, []),
                Variants = variantsByProduct.GetValueOrDefault(p.Id, []),
            };
        }).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            total,
            page,
            pageSize,
            catalogVersion,
            items,
            serverTime = DateTime.SpecifyKind(serverTime, DateTimeKind.Utc),
            sellableTotal,
            removedIds,
            componentStocks = componentStocks
                ? changedComponents.Select(x => new { id = x.Key, qty = CompQty(x.Key, x.Value) }).ToList()
                : null,
        }));
    }

    async Task<List<Guid>> GetSellCategoryDescendantIdsAsync(Guid storeId, Guid categoryId)
    {
        var all = await dbContext.PosProductCategories.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null)
            .Select(c => new { c.Id, c.ParentId })
            .ToListAsync();

        var result = new List<Guid> { categoryId };
        void Walk(Guid pid)
        {
            foreach (var c in all.Where(x => x.ParentId == pid))
            {
                result.Add(c.Id);
                Walk(c.Id);
            }
        }
        Walk(categoryId);
        return result;
    }

    /// <summary>Quét mã vạch / SKU — ưu tiên biến thể, sau đó hàng cha.</summary>
    [HttpGet("lookup")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Lookup([FromQuery] string code)
    {
        var storeId = RequiredStoreId;
        if (string.IsNullOrWhiteSpace(code))
            return BadRequest(AppResponse<object>.Fail("Mã không hợp lệ"));

        var c = code.Trim();
        var cLower = c.ToLower();
        var gtin = PosGtin.Variants(c);
        // Mã PLU tem cân: chỉ số, so khớp không tính số 0 đầu.
        var pluKey = PosProductsController.NormalizePlu(c);

        var variant = await dbContext.PosProductVariants
            .AsNoTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null && v.IsActive)
            .Where(v => v.SkuCode.ToLower() == cLower ||
                        (v.Barcode != null && gtin.Contains(v.Barcode.ToLower())))
            .Select(v => new
            {
                v.Id,
                v.ProductId,
                v.SkuCode,
                v.Barcode,
                v.Name,
                v.BasePrice,
                v.OnHandQty,
                v.AttributeJson,
                ProductName = v.Product!.Name,
                ProductCode = v.Product.ProductCode,
                ProductType = v.Product.ProductType.ToString(),
                ProductImageUrl = v.Product.ImageUrl,
            })
            .FirstOrDefaultAsync();

        if (variant != null)
        {
            var variantShown = await SellShownQtyAsync(storeId, variant.ProductId, variant.Id, variant.OnHandQty, variant.ProductType);
            return Ok(AppResponse<object>.Success(new
            {
                matchType = "variant",
                productId = variant.ProductId,
                variant = variant with { OnHandQty = variantShown },
            }));
        }

        // Mã vạch đơn vị bán (thùng / lốc / hộp) → bán đúng đơn vị đó (giá + quy đổi tồn theo đơn vị).
        var unit = await dbContext.PosProductUnits
            .AsNoTracking()
            .Where(u => u.StoreId == storeId && u.Deleted == null && u.Barcode != null &&
                        gtin.Contains(u.Barcode.ToLower()))
            .Select(u => new
            {
                UnitId = u.Id,
                u.UnitName,
                u.ConversionRate,
                UnitPrice = u.BasePrice,
                u.ProductId,
            })
            .FirstOrDefaultAsync();
        if (unit != null)
        {
            var unitProduct = await dbContext.PosProducts.AsNoTracking()
                .Where(p => p.Id == unit.ProductId && p.StoreId == storeId && p.Deleted == null && p.IsActive)
                .Select(p => new
                {
                    p.Id,
                    p.ProductCode,
                    p.Barcode,
                    p.Name,
                    ProductType = p.ProductType.ToString(),
                    p.BasePrice,
                    p.OnHandQty,
                    p.ImageUrl,
                    p.BaseUnitName,
                    VariantCount = p.Variants.Count(v => v.Deleted == null && v.IsActive),
                })
                .FirstOrDefaultAsync();
            if (unitProduct != null)
            {
                var shown = await SellShownQtyAsync(storeId, unitProduct.Id, null, unitProduct.OnHandQty, unitProduct.ProductType);
                return Ok(AppResponse<object>.Success(new { matchType = "unit", product = unitProduct with { OnHandQty = shown }, unit }));
            }
        }

        var product = await dbContext.PosProducts
            .AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && p.IsDirectSale)
            .Where(p => p.ProductCode.ToLower() == cLower ||
                        (p.Barcode != null && gtin.Contains(p.Barcode.ToLower())) ||
                        (pluKey != null && p.ScalePlu == pluKey))
            // Khớp mã hàng / mã vạch trước, PLU tem cân sau.
            .OrderBy(p => p.ProductCode.ToLower() == cLower || (p.Barcode != null && gtin.Contains(p.Barcode.ToLower())) ? 0 : 1)
            .Select(p => new
            {
                p.Id,
                p.ProductCode,
                p.Barcode,
                p.Name,
                ProductType = p.ProductType.ToString(),
                p.BasePrice,
                p.OnHandQty,
                p.ImageUrl,
                p.BaseUnitName,
                VariantCount = p.Variants.Count(v => v.Deleted == null && v.IsActive),
            })
            .FirstOrDefaultAsync();

        if (product == null)
        {
            var catalog = await dbContext.PosBarcodeCatalog.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive &&
                            x.Barcode.ToLower() == cLower)
                .Select(x => new
                {
                    x.Barcode,
                    x.Name,
                    x.UnitName,
                    x.BrandName,
                    x.CategoryName,
                    x.ImageUrl,
                    description = (string?)null,
                    sampleCatalogId = (Guid?)null,
                    kind = (string?)null,
                    productType = (string?)null,
                    defaultPrice = (decimal?)null,
                    defaultCostPrice = (decimal?)null,
                    vatRate = (decimal?)null,
                    vatExempt = (bool?)null,
                })
                .FirstOrDefaultAsync();

            if (catalog == null)
            {
                var sample = await dbContext.PosProductSampleCatalog.AsNoTracking()
                    .Where(x => x.Deleted == null && x.IsActive &&
                                x.Barcode != null && x.Barcode.ToLower() == cLower)
                    .Select(x => new
                    {
                        Barcode = x.Barcode!,
                        x.Name,
                        x.UnitName,
                        x.BrandName,
                        x.CategoryName,
                        x.ImageUrl,
                        description = (string?)x.Description,
                        sampleCatalogId = (Guid?)x.Id,
                        kind = (string?)x.Kind.ToString(),
                        productType = (string?)x.ProductType.ToString(),
                        defaultPrice = x.DefaultPrice,
                        defaultCostPrice = x.DefaultCostPrice,
                        vatRate = (decimal?)x.VatRate,
                        vatExempt = (bool?)x.VatExempt,
                    })
                    .FirstOrDefaultAsync();
                catalog = sample;
            }

            return Ok(AppResponse<object>.Success(new
            {
                matchType = catalog != null ? "catalog" : "none",
                barcode = c,
                catalog,
            }));
        }

        var shownQty = await SellShownQtyAsync(storeId, product.Id, null, product.OnHandQty, product.ProductType);
        return Ok(AppResponse<object>.Success(new { matchType = "product", product = product with { OnHandQty = shownQty } }));
    }

    /// <summary>Tồn hiển thị cho hàng có tồn kho = tồn chi nhánh đang bán (khớp kiểm tồn lúc thanh toán); loại khác giữ nguyên.</summary>
    private async Task<decimal> SellShownQtyAsync(Guid storeId, Guid productId, Guid? variantId, decimal total, string? productType)
    {
        if (productType is not (nameof(PosProductType.Goods) or nameof(PosProductType.Material)
            or nameof(PosProductType.Topping)))
            return total;
        var (branch, hq) = SaleBranchScope();
        if (branch is not Guid b) return total;
        var qty = await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetBranchQtyAsync(
            dbContext, storeId, b, hq, [productId]);
        return qty.GetValueOrDefault((productId, variantId));
    }

    /// <summary>Chuỗi phương thức gộp của thanh toán nhiều khoản (màn bán nối bằng « + »).</summary>
    internal static bool IsSplitPaymentMethod(string? method) =>
        !string.IsNullOrWhiteSpace(method) && method.Contains(" + ", StringComparison.Ordinal);

    /// <summary>Dò chuỗi InnerException tìm lỗi Postgres 40001/40P01 (serialization/deadlock) —
    /// Npgsql/EF có thể bọc lại thành InvalidOperationException khi có transaction tự mở.</summary>
    private static bool IsSerializationFailure(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is Npgsql.PostgresException { SqlState: "40001" or "40P01" })
                return true;
            // Token xmin trên hàng hóa: tồn đổi bởi giao dịch khác sau khi đọc → build lại đơn.
            if (e is DbUpdateConcurrencyException)
                return true;
        }
        return false;
    }

    private static bool IsUniqueOrderNoConflict(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e.Message.Contains("IX_PosSaleOrders_StoreId_OrderNo", StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    private static bool IsUniqueCashCodeConflict(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e.Message.Contains("IX_CashTransactions_StoreId_TransactionCode", StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    /// <summary>Đơn đã tạo với mã chống trùng này (null nếu chưa có).</summary>
    private async Task<SaleOrderDto?> FindOrderByClientRequestAsync(Guid storeId, string clientRequestId)
    {
        var existing = await dbContext.PosSaleOrders.AsNoTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.StoreId == storeId
                && o.ClientRequestId == clientRequestId
                && o.Deleted == null);
        if (existing == null) return null;
        try
        {
            return await MapOrderAsync(storeId, existing);
        }
        catch
        {
            return MapOrder(existing, existing.Lines?.ToList() ?? [], viewerUserId: CurrentUserId);
        }
    }

    /// <summary>SaveChanges với regenerate OrderNo / mã phiếu thu khi trùng unique index.</summary>
    private async Task SaveSaleChangesWithUniqueRetriesAsync(
        PosSaleOrder order, Guid storeId, int maxAttempts = 6, CancellationToken ct = default)
    {
        for (var attempt = 0; attempt < maxAttempts; attempt++)
        {
            try
            {
                await dbContext.SaveChangesAsync(ct);
                return;
            }
            catch (DbUpdateException ex) when (attempt < maxAttempts - 1 && IsUniqueOrderNoConflict(ex))
            {
                order.OrderNo = await PosSaleStockHelper.NextOrderNoAsync(
                    dbContext, storeId, order.SaleDate ?? order.CreatedAt);
            }
            catch (DbUpdateException ex) when (attempt < maxAttempts - 1 && IsUniqueCashCodeConflict(ex))
            {
                await PosFinanceSyncHelper.RegenerateDuplicateCodesAsync(dbContext, storeId);
            }
        }

        await dbContext.SaveChangesAsync(ct);
    }

    [HttpPost]
    [StoreWriteQueue(DraftMaxWaitMs = 1500)]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> CreateSale([FromBody] CreateSaleDto dto)
    {
        var offlineNo = PosOfflineSaleRules.NormalizeNo(dto.OfflineNo);
        // Số offline phải do máy chủ cấp cho chính máy này (xem PosOfflineNoGuard) — kiểm trước khi trả đơn đã có
        // cùng số: số tự đặt trùng số máy khác không được «nhận» đơn của máy đó.
        if (offlineNo != null
            && await PosOfflineNoGuard.RejectReasonAsync(dbContext, RequiredStoreId, offlineNo, dto.OfflineDeviceKey)
                is { } offlineRejected)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(offlineRejected));
        if (dto.Complete)
        {
            var denied = await DenyIfCannotCompleteSaleAsync(
                offlineSync: offlineNo != null, tableId: dto.ServiceResourceId);
            if (denied != null) return denied;
        }

        var storeId = RequiredStoreId;
        dto = dto with { Lines = await CleanQtyAsync(storeId, dto.Lines) };

        // Đơn offline gửi lại (lần trước đã tới server nhưng máy mất mạng lúc nhận kết quả) → trả đơn đã tạo.
        if (offlineNo != null
            && await dbContext.PosSaleOrders.AsNoTracking()
                .Where(o => o.StoreId == storeId && o.OfflineNo == offlineNo && o.Deleted == null)
                .Select(o => (Guid?)o.Id).FirstOrDefaultAsync() is { } offlineExistingId)
        {
            var ex = await dbContext.PosSaleOrders.AsNoTracking().Include(o => o.Lines)
                .FirstAsync(o => o.Id == offlineExistingId);
            SaleOrderDto exDto;
            try { exDto = await MapOrderAsync(storeId, ex); }
            catch { exDto = MapOrder(ex, ex.Lines?.Where(l => l.Deleted == null).ToList() ?? [], viewerUserId: CurrentUserId); }
            return Ok(AppResponse<SaleOrderDto>.Success(exDto));
        }

        // Chống trùng: máy bán gửi lại (mất mạng lúc trả kết quả, bấm Thanh toán lần 2)
        // cùng mã → trả đơn đã tạo, không tạo đơn / trừ kho / thu tiền lần hai.
        var clientRequestId = PosIdempotency.Normalize(dto.ClientRequestId);
        if (clientRequestId != null
            && await FindOrderByClientRequestAsync(storeId, clientRequestId) is { } existingOrder)
        {
            // Cùng mã nhưng đơn còn là nháp (lần tự lưu trước đã tạo, mất phản hồi) mà giờ bấm thanh toán
            // → hoàn tất chính đơn đó. Trước đây trả nháp như «đã thanh toán»: máy bán in hóa đơn, reset
            // giỏ trong khi tiền chưa ghi, bàn vẫn còn món.
            if (dto.Complete && existingOrder.Status == nameof(PosSaleOrderStatus.Draft))
            {
                return await UpdateSale(existingOrder.Id, new UpdateSaleDto(
                    dto.Lines, dto.Discount, dto.PaidAmount, dto.PaymentMethod,
                    dto.CustomerName, dto.CustomerId, dto.Note, Complete: true,
                    IsDelivery: dto.IsDelivery, DeliveryAddress: dto.DeliveryAddress,
                    DeliveryPhone: dto.DeliveryPhone, DeliveryPartner: dto.DeliveryPartner,
                    DeliveryProvince: dto.DeliveryProvince, DeliveryDistrict: dto.DeliveryDistrict,
                    DeliveryWard: dto.DeliveryWard, DeliveryStatus: dto.DeliveryStatus,
                    DeliveryDate: dto.DeliveryDate, SoldBy: dto.SoldBy,
                    SoldByEmployeeId: dto.SoldByEmployeeId, SalesChannel: dto.SalesChannel,
                    PriceListName: dto.PriceListName, PriceListId: dto.PriceListId,
                    Payments: dto.Payments, VoucherCode: dto.VoucherCode,
                    PointsToRedeem: dto.PointsToRedeem, ServiceResourceId: dto.ServiceResourceId,
                    ResourceSessionId: dto.ResourceSessionId, ServiceStartedAt: dto.ServiceStartedAt,
                    ServiceEndedAt: dto.ServiceEndedAt, ExpectedLockVersion: null,
                    DeviceId: dto.DeviceId, DeviceName: dto.DeviceName, InvoiceSlot: dto.InvoiceSlot,
                    VatAmount: dto.VatAmount, IssueEInvoice: dto.IssueEInvoice,
                    EInvoiceBuyer: dto.EInvoiceBuyer, SurchargeAmount: dto.SurchargeAmount,
                    DeliveryFee: dto.DeliveryFee, SaleDate: dto.SaleDate,
                    PromotionsJson: dto.PromotionsJson, OfflineNo: dto.OfflineNo,
                    OfflineAt: dto.OfflineAt, OfflineDeviceKey: dto.OfflineDeviceKey,
                    CollectOldDebt: dto.CollectOldDebt,
                    OrderVatExempt: dto.OrderVatExempt, OrderVatRate: dto.OrderVatRate,
                    OfflineSellerUserId: dto.OfflineSellerUserId, OfflineBranchId: dto.OfflineBranchId,
                    SurchargePercent: dto.SurchargePercent, DiscountPercent: dto.DiscountPercent));
            }
            // Thanh toán online hết giờ chờ (máy chủ đã ghi, máy không nhận phản hồi) → máy chuyển sang thu offline cùng mã
            // yêu cầu và in hóa đơn số OFF-…. Gắn số đó vào đơn đã có: trước đây số offline bị bỏ, báo cáo kiểm soát báo
            // «nhảy cóc» (đã in cho khách mà không có đơn) dù tiền đã vào đơn.
            if (offlineNo != null && dto.Complete
                && existingOrder.Status == nameof(PosSaleOrderStatus.Completed))
                await StampOfflineNoOnExistingAsync(storeId, existingOrder.Id, offlineNo, dto.OfflineAt, dto.OfflineDeviceKey);
            return Ok(AppResponse<SaleOrderDto>.Success(existingOrder with
            {
                AlreadyCompleted = dto.Complete && existingOrder.Status == nameof(PosSaleOrderStatus.Completed),
            }));
        }

        // Sau hai bước trả đơn đã có: đơn đã lên máy chủ thì gửi lại vẫn nhận kết quả, không kẹt ở máy.
        if (await UseOfflineBranchAsync(dto.OfflineBranchId, null, dto.ServiceResourceId,
                dto.Complete ? offlineNo : null, dto.OfflineDeviceKey,
                dto.OfflineSellerUserId) is { } wrongBranch)
            return wrongBranch;

        // Bán nhanh (không qua draft) không có transaction cách ly trước đây → 2 đơn bán cùng
        // SP gần như đồng thời (2 quầy/2 thiết bị) đọc "OnHandQty" cùng lúc rồi cùng ghi đè,
        // làm MẤT lượt trừ tồn (lost update) mà không báo lỗi gì. Bọc RepeatableRead: Postgres
        // sẽ tự phát hiện xung đột ghi trên cùng dòng SP (SqlState 40001) và bắt buộc phía thua
        // đọc lại tồn mới nhất rồi build lại đơn từ đầu, thay vì âm thầm sai lệch tồn kho.
        PosSaleOrder? order = null;
        List<PosSaleOrderLine>? lines = null;
        var saved = false;

        for (var outerAttempt = 0; outerAttempt < 5 && !saved; outerAttempt++)
        {
            if (outerAttempt > 0)
            {
                dbContext.ChangeTracker.Clear();
                await Task.Delay(Random.Shared.Next(10, 50) * outerAttempt);
            }

            await using var tx = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);

            string? err;
            var allowPrice = await CanEditSellPriceAsync();
            var allowDiscount = await CanGiveSellDiscountAsync();
            try
            {
                (order, lines, err) = await BuildSaleAsync(
                    storeId, null, dto, dto.Complete,
                    allowManualPriceOverride: allowPrice,
                    allowManualDiscount: allowDiscount);
            }
            catch (Exception ex) when (outerAttempt < 4 && IsSerializationFailure(ex))
            {
                // Lô/tồn bị giao dịch khác ghi trong lúc trừ kho → build lại đơn.
                await tx.RollbackAsync();
                continue;
            }
            catch (InvalidOperationException ex) when (!IsSerializationFailure(ex))
            {
                // Lỗi nghiệp vụ kho (thiếu lô/HSD, lô vừa đổi…) → báo rõ thay vì lỗi hệ thống.
                await tx.RollbackAsync();
                return BadRequest(AppResponse<SaleOrderDto>.Fail(ex.Message));
            }
            if (PricingDenied(err) is { } pricingDenied)
            {
                await tx.RollbackAsync();
                return pricingDenied;
            }
            if (err != null) return BadRequest(AppResponse<SaleOrderDto>.Fail(err));
            if (order == null || lines == null)
                return BadRequest(AppResponse<SaleOrderDto>.Fail("Không tạo được đơn hàng"));

            if (!dto.Complete && order.Status == PosSaleOrderStatus.Draft)
            {
                PosDraftLockHelper.BumpAfterSuccessfulSave(
                    order,
                    new PosDraftLockHelper.LockActor(
                        CurrentUserId, EmployeeId, LockDisplayName, dto.DeviceId, dto.DeviceName),
                    lines.Count);
            }

            if (dto.Complete)
                PosKitchenKdsHelper.OnOrderPaid(order, lines, offlineSync: offlineNo != null);

            order.ClientRequestId = clientRequestId;
            PosOfflineSaleRules.Stamp(order, offlineNo, dto.OfflineAt, dto.OfflineDeviceKey);
            if (dto.SplitOfTableBill && !dto.Complete && order.ServiceResourceId is Guid splitTable)
            {
                var mainBill = await dbContext.PosResourceSessions.AsNoTracking()
                    .Where(x => x.StoreId == storeId && x.ResourceId == splitTable && x.Deleted == null
                        && x.SaleOrderId != null
                        && (x.Status == PosResourceSessionStatus.Open || x.Status == PosResourceSessionStatus.Paused)
                        && dbContext.PosSaleOrders.Any(o => o.Id == x.SaleOrderId && o.Deleted == null
                            && o.Status == PosSaleOrderStatus.Draft))
                    .OrderByDescending(x => x.StartedAt)
                    .Select(x => x.SaleOrderId)
                    .FirstOrDefaultAsync();
                if (mainBill.HasValue)
                {
                    order.SplitFromOrderId = mainBill;
                    order.ResourceSessionId = null;
                }
            }
            dbContext.PosSaleOrders.Add(order);
            dbContext.PosSaleOrderLines.AddRange(lines);

            try
            {
                await SaveSaleChangesWithUniqueRetriesAsync(order!, storeId);
                await tx.CommitAsync();
                saved = true;
                // Đã lưu xong: nhả hàng chờ cho máy khác trước khi gửi hóa đơn điện tử / thông báo / dựng dữ liệu trả về.
                ZKTecoADMS.Api.Services.StoreWriteQueue.ReleaseCurrent();
            }
            catch (Exception ex) when (clientRequestId != null
                && PosIdempotency.IsUniqueViolation(ex, PosIdempotency.SaleOrderIndex))
            {
                // Hai yêu cầu cùng mã đến cùng lúc: yêu cầu kia đã lưu xong → trả đơn đó.
                await tx.RollbackAsync();
                dbContext.ChangeTracker.Clear();
                var winner = await FindOrderByClientRequestAsync(storeId, clientRequestId);
                if (winner != null) return Ok(AppResponse<SaleOrderDto>.Success(winner));
                throw;
            }
            catch (Exception ex) when (offlineNo != null
                && PosIdempotency.IsUniqueViolation(ex, "IX_PosSaleOrders_Store_OfflineNo"))
            {
                // Máy gửi lại cùng hóa đơn offline hai lần gần như cùng lúc (mạng chập chờn): lần kia đã lưu xong → trả
                // đơn đó. Trước đây lần sau nổ 500, máy bán giữ đơn trong hàng chờ và gửi lại mãi.
                await tx.RollbackAsync();
                dbContext.ChangeTracker.Clear();
                var dupe = await dbContext.PosSaleOrders.AsNoTracking().Include(o => o.Lines)
                    .FirstOrDefaultAsync(o => o.StoreId == storeId && o.OfflineNo == offlineNo && o.Deleted == null);
                if (dupe == null) throw;
                SaleOrderDto dupeDto;
                try { dupeDto = await MapOrderAsync(storeId, dupe); }
                catch { dupeDto = MapOrder(dupe, dupe.Lines?.Where(l => l.Deleted == null).ToList() ?? [], viewerUserId: CurrentUserId); }
                return Ok(AppResponse<SaleOrderDto>.Success(dupeDto));
            }
            catch (DbUpdateException ex) when (outerAttempt < 4
                && (IsUniqueOrderNoConflict(ex) || IsUniqueCashCodeConflict(ex)))
            {
                // Trùng số hóa đơn / mã phiếu thu vì quầy khác vừa lưu cùng số. Cấp lại số ngay trong giao dịch này
                // (RepeatableRead) luôn ra đúng số cũ vì không thấy đơn vừa lưu → làm lại cả giao dịch để đọc số mới.
                // Trước đây thu ngân nhận «lỗi hệ thống» / «bấm lại».
                await tx.RollbackAsync();
                saved = false;
            }
            catch (Exception ex) when (outerAttempt < 4 && IsSerializationFailure(ex))
            {
                // Npgsql/EF bọc lỗi transient (40001) thành InvalidOperationException khi đang ở
                // trong transaction do mình tự mở (BeginTransactionAsync) — không còn nguyên là
                // DbUpdateException nữa nên phải dò cả chuỗi InnerException mới bắt được.
                await tx.RollbackAsync();
                saved = false;
            }
        }

        if (order == null || lines == null)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Không tạo được đơn hàng"));

        order.Lines = lines;

        // Đơn đã commit: không để MapOrder/Notify ném exception → client thấy "lỗi hệ thống"
        // trong khi SignalR vẫn báo bán thành công và giỏ hàng không reset.
        SaleOrderDto mapped;
        try
        {
            mapped = await MapOrderAsync(storeId, order, lines);
        }
        catch
        {
            mapped = MapOrder(order, lines);
        }

        if (dto.Complete && order.Status == PosSaleOrderStatus.Completed)
        {
            await TryApplyEInvoiceAfterCompleteAsync(order, dto.IssueEInvoice, dto.EInvoiceBuyer);
            try
            {
                mapped = await MapOrderAsync(storeId, order, lines);
            }
            catch
            {
                mapped = MapOrder(order, lines);
            }
            await FlushPendingLowStockAsync(storeId);
            try
            {
                await PosNotificationHelper.NotifySaleCompletedAsync(
                    notificationService, dbContext, storeId, order.Id, order.OrderNo,
                    order.Total, order.SoldBy, CurrentUserId);
            }
            catch
            {
                // Không fail HTTP sau khi đơn đã lưu.
            }
            NotifyFloorChanged(storeId, "saleCompleted",
                orderId: order.Id, resourceId: order.ServiceResourceId);
        }
        else if (order.ServiceResourceId.HasValue)
        {
            // Chỉ đẩy sơ đồ khi đơn gắn bàn — tránh bão reload khi autosave quầy lẻ.
            NotifyFloorChanged(storeId, "draftSaved",
                orderId: order.Id, resourceId: order.ServiceResourceId);
        }
        else if (order.InvoiceSlot.HasValue && SlotEventThrottle.Allow(order.Id))
        {
            NotifyFloorChanged(storeId, "slotSaved", orderId: order.Id);
        }

        return Ok(AppResponse<SaleOrderDto>.Success(mapped));
    }

    public record CompleteSaleDto(
        List<SaleLineDto>? Lines = null,
        int? ExpectedLockVersion = null,
        string? DeviceId = null,
        string? DeviceName = null,
        bool? IssueEInvoice = null,
        EInvoiceBuyerDto? EInvoiceBuyer = null,
        DateTime? SaleDate = null);

    /// <summary>Danh sách nhân viên có thể chọn làm người bán trên màn hình thu ngân.</summary>
    [HttpGet("sellers")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetSellers()
    {
        var storeId = RequiredStoreId;
        var employees = await dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null &&
                        e.WorkStatus != EmployeeWorkStatus.Resigned)
            .OrderBy(e => e.LastName).ThenBy(e => e.FirstName)
            .Select(e => new
            {
                e.Id,
                Name = (e.LastName + " " + e.FirstName).Trim(),
                e.CompanyEmail,
                e.PhoneNumber,
                e.EmployeeCode,
            })
            .ToListAsync();

        var selfId = EmployeeId;
        var items = employees.Select(e => new
        {
            employeeId = e.Id,
            displayName = string.IsNullOrWhiteSpace(e.Name)
                ? (e.CompanyEmail ?? e.EmployeeCode ?? e.PhoneNumber ?? "NV")
                : e.Name,
            email = e.CompanyEmail,
            phone = e.PhoneNumber,
            isSelf = selfId.HasValue && e.Id == selfId.Value,
        }).ToList();

        return Ok(AppResponse<object>.Success(items));
    }

    /// <summary>Tài khoản ngân hàng cho VietQR trên màn bán hàng (thu ngân PosSell).</summary>
    [HttpGet("bank-accounts")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<BankAccountDto>>>> GetPosBankAccounts()
    {
        var storeId = RequiredStoreId;
        var bankAccounts = await dbContext.BankAccounts
            .AsNoTracking()
            .Where(x => x.StoreId == storeId && x.IsActive)
            .OrderByDescending(x => x.IsDefault)
            .ThenBy(x => x.BankName)
            .Select(x => new BankAccountDto
            {
                Id = x.Id,
                AccountName = x.AccountName,
                AccountNumber = x.AccountNumber,
                BankCode = x.BankCode,
                BankName = x.BankName,
                BankShortName = x.BankShortName,
                BranchName = x.BranchName,
                BankLogoUrl = x.BankLogoUrl,
                IsDefault = x.IsDefault,
                Note = x.Note,
                VietQRTemplate = x.VietQRTemplate,
                IsActive = x.IsActive,
                TransactionCount = x.Transactions.Count(t => t.IsActive),
            })
            .ToListAsync();

        return Ok(AppResponse<List<BankAccountDto>>.Success(bankAccounts));
    }

    [HttpGet]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetSales(
        [FromQuery] string? search,
        [FromQuery] string? status,
        [FromQuery] string? statuses,
        [FromQuery] string? paymentMethod,
        [FromQuery] string? customerName,
        [FromQuery] string? createdBy,
        [FromQuery] string? soldBy,
        [FromQuery] Guid? soldByEmployeeId,
        [FromQuery] bool? isDelivery,
        [FromQuery] string? deliveryStatus,
        [FromQuery] Guid? customerId,
        [FromQuery] Guid? productId,
        [FromQuery] string? voucherCode,
        [FromQuery] bool? hasVoucher,
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? sort,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);

        var query = dbContext.PosSaleOrders
            .AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive)
            .ApplyBranchScope(HttpContext.BranchContext()); // chỉ đơn của chi nhánh được xem

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            query = query.Where(o => VnSearch.Has(o.OrderNo, s) ||
                                     (o.CustomerName != null && VnSearch.Has(o.CustomerName, s)) ||
                                     (o.VoucherCode != null && VnSearch.Has(o.VoucherCode, s)));
        }
        if (!string.IsNullOrWhiteSpace(statuses))
        {
            var statusList = statuses.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(s => Enum.TryParse<PosSaleOrderStatus>(s, true, out var x) ? x : (PosSaleOrderStatus?)null)
                .Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();
            if (statusList.Count > 0)
                query = query.Where(o => statusList.Contains(o.Status));
        }
        else if (Enum.TryParse<PosSaleOrderStatus>(status, true, out var st))
            query = query.Where(o => o.Status == st);
        // «Công nợ» không phải phương thức lưu trên đơn — lọc đơn còn nợ (thu chưa đủ).
        if (string.Equals(paymentMethod?.Trim(), "Công nợ", StringComparison.OrdinalIgnoreCase))
            query = query.Where(o => o.Status == PosSaleOrderStatus.Completed &&
                                     o.PaidAmount + 0.5m < o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee);
        else if (!string.IsNullOrWhiteSpace(paymentMethod))
            query = query.Where(o => o.PaymentMethod.Contains(paymentMethod.Trim()));
        if (!string.IsNullOrWhiteSpace(customerName))
            query = query.Where(o => o.CustomerName != null && o.CustomerName.Contains(customerName.Trim()));
        if (!string.IsNullOrWhiteSpace(createdBy))
            query = query.Where(o => o.CreatedBy != null && o.CreatedBy.Contains(createdBy.Trim()));
        if (!string.IsNullOrWhiteSpace(soldBy))
            query = query.Where(o => o.SoldBy != null && o.SoldBy.Contains(soldBy.Trim()));
        if (soldByEmployeeId.HasValue)
            query = query.Where(o => o.SoldByEmployeeId == soldByEmployeeId);
        if (isDelivery.HasValue)
            query = query.Where(o => o.IsDelivery == isDelivery.Value);
        if (!string.IsNullOrWhiteSpace(deliveryStatus))
            query = query.Where(o => o.DeliveryStatus != null && o.DeliveryStatus.Contains(deliveryStatus.Trim()));
        if (customerId.HasValue)
            query = query.Where(o => o.CustomerId == customerId);
        if (productId.HasValue)
        {
            var saleIds = dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.StoreId == storeId && l.Deleted == null &&
                            l.ProductId == productId.Value)
                .Select(l => l.SaleOrderId);
            query = query.Where(o => saleIds.Contains(o.Id));
        }
        if (!string.IsNullOrWhiteSpace(voucherCode))
            query = query.Where(o => o.VoucherCode != null &&
                                     o.VoucherCode.Contains(voucherCode.Trim()));
        if (hasVoucher == true)
            query = query.Where(o => o.VoucherCode != null && o.VoucherCode != "");
        if (from.HasValue || to.HasValue)
        {
            // UTC+7 (+ giờ cắt ngày qua đêm từ sell-settings).
            var dayStart = await dbContext.PosStoreSellSettings.AsNoTracking()
                .Where(s => s.StoreId == storeId && s.Deleted == null)
                .Select(s => (int?)s.ReportDayStartHour)
                .FirstOrDefaultAsync() ?? 0;
            dayStart = Math.Clamp(dayStart, 0, 23);
            var (fromUtc, toUtc, _, _) = Reports.ReportHelpers.PosBusinessRange(from, to, dayStart);
            query = query.Where(o => (o.SaleDate ?? o.CreatedAt) >= fromUtc &&
                                     (o.SaleDate ?? o.CreatedAt) < toUtc);
        }

        // Phiếu tạm slot (TMP01… / Hóa đơn N trên màn Bán) không thuộc danh sách HĐ.
        query = query.Where(o =>
            o.Status != PosSaleOrderStatus.Draft
            || (o.InvoiceSlot == null
                && !o.OrderNo.ToUpper().StartsWith("TMP")));

        var total = await query.CountAsync();
        // Tổng số khách phải trả (hàng + VAT + phụ thu + phí giao, như PayableTotal) của HĐ hoàn thành theo đúng
        // bộ lọc đang xem (thẻ tóm tắt danh sách) — khớp cột «Tổng» từng hóa đơn trên app.
        var completedTotal = await query.Where(o => o.Status == PosSaleOrderStatus.Completed)
            .SumAsync(o => (decimal?)(o.Total
                + (o.VatAmount > 0 ? o.VatAmount : 0m)
                + (o.SurchargeAmount > 0 ? o.SurchargeAmount : 0m)
                + (o.DeliveryFee > 0 ? o.DeliveryFee : 0m))) ?? 0m;
        // sort: time_desc (mặc định) | time_asc | total_desc | total_asc.
        var ordered = sort switch
        {
            "time_asc" => query.OrderBy(o => o.SaleDate ?? o.CreatedAt).ThenBy(o => o.OrderNo),
            "total_desc" => query.OrderByDescending(o => o.Total
                    + (o.VatAmount > 0 ? o.VatAmount : 0m) + (o.SurchargeAmount > 0 ? o.SurchargeAmount : 0m)
                    + (o.DeliveryFee > 0 ? o.DeliveryFee : 0m))
                .ThenByDescending(o => o.SaleDate ?? o.CreatedAt),
            "total_asc" => query.OrderBy(o => o.Total
                    + (o.VatAmount > 0 ? o.VatAmount : 0m) + (o.SurchargeAmount > 0 ? o.SurchargeAmount : 0m)
                    + (o.DeliveryFee > 0 ? o.DeliveryFee : 0m))
                .ThenByDescending(o => o.SaleDate ?? o.CreatedAt),
            _ => query.OrderByDescending(o => o.SaleDate ?? o.CreatedAt).ThenByDescending(o => o.OrderNo),
        };
        var rows = await ordered
            .Include(o => o.Lines)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .ToListAsync();

        var orderIds = rows.Select(o => o.Id).ToList();
        var returnedMap = await GetReturnedAmountsAsync(storeId, orderIds);
        var returnedQtyByOrder = await GetReturnedQtyByOrdersAsync(storeId, orderIds);

        // Đơn của tài khoản không gắn nhân viên ghi SoldBy = email → kèm họ tên để danh sách không hiện email.
        var soldByEmails = rows.Select(o => o.SoldBy?.Trim())
            .Where(s => !string.IsNullOrEmpty(s) && s.Contains('@'))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        var userNames = soldByEmails.Count == 0
            ? new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            : (await dbContext.Users.AsNoTracking()
                    .Where(u => u.Email != null && soldByEmails.Contains(u.Email))
                    .Select(u => new { u.Email, Name = ((u.LastName ?? "") + " " + (u.FirstName ?? "")).Trim() })
                    .ToListAsync())
                .Where(u => u.Name.Length > 0)
                .GroupBy(u => u.Email!, StringComparer.OrdinalIgnoreCase)
                .ToDictionary(g => g.Key, g => g.First().Name, StringComparer.OrdinalIgnoreCase);

        // Tên bàn cho đơn F&B — danh sách trước đây chỉ có «Bán cho người tiêu dùng», không biết đơn bàn nào.
        var resourceIds = rows.Where(o => o.ServiceResourceId.HasValue)
            .Select(o => o.ServiceResourceId!.Value).Distinct().ToList();
        var resourceNames = resourceIds.Count == 0
            ? new Dictionary<Guid, string>()
            : await dbContext.PosServiceResources.AsNoTracking()
                .Where(r => resourceIds.Contains(r.Id) && (r.StoreId == storeId || r.StoreId == Guid.Empty))
                .Select(r => new { r.Id, r.Name })
                .ToDictionaryAsync(r => r.Id, r => r.Name ?? "");

        var items = rows.Select(o =>
        {
            var returned = returnedMap.GetValueOrDefault(o.Id);
            returnedQtyByOrder.TryGetValue(o.Id, out var qtyByLine);
            var dto = MapSummary(o, returned, o.Lines.Count, qtyByLine, CurrentUserId);
            if (o.ServiceResourceId is Guid rid && resourceNames.TryGetValue(rid, out var resName)
                && !string.IsNullOrWhiteSpace(resName))
                dto = dto with { ServiceResourceName = resName };
            return userNames.TryGetValue(o.SoldBy?.Trim() ?? "", out var name) ? dto with { SoldByName = name } : dto;
        }).ToList();

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, completedTotal, items }));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> GetSale(
        Guid id,
        [FromQuery] string? deviceId = null,
        [FromQuery] string? deviceName = null)
    {
        var dto = await LoadSaleDetailAsync(RequiredStoreId, id, deviceId, deviceName);
        return dto == null
            ? NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"))
            : Ok(AppResponse<SaleOrderDto>.Success(dto));
    }

    /// <summary>Đơn đầy đủ cho màn bán / chi tiết đơn; null = không có hoặc ngoài chi nhánh được xem.</summary>
    async Task<SaleOrderDto?> LoadSaleDetailAsync(Guid storeId, Guid id, string? deviceId, string? deviceName)
    {
        // Người bị giới hạn chi nhánh không mở được đơn của chi nhánh khác (danh sách đã lọc, chi tiết theo id cũng phải lọc).
        var order = await dbContext.PosSaleOrders.AsNoTracking()
            .Include(o => o.Lines)
            .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null)
            .ApplyBranchScope(HttpContext.BranchContext())
            .FirstOrDefaultAsync();
        if (order == null) return null;

        var lines = order.Lines?.ToList() ?? [];
        var dtoOut = await MapOrderAsync(storeId, order, lines, deviceId, deviceName);
        var soldBy = await PersonDisplayNameAsync(order.SoldByEmployeeId, order.SoldBy);
        dtoOut = dtoOut with
        {
            SoldByName = soldBy,
            CreatedByName = order.SoldByEmployeeId == null && order.CreatedBy == order.SoldBy
                ? soldBy
                : await PersonDisplayNameAsync(null, order.CreatedBy),
        };
        // Gói buổi chỉ cộng lúc thu tiền — đơn tạm chưa có.
        if (order.Status == PosSaleOrderStatus.Draft)
        {
            if (order.ResourceSessionId is not Guid sessionId) return dtoOut;
            return dtoOut with
            {
                TableSession = await dbContext.PosResourceSessions.AsNoTracking()
                    .Where(s => s.Id == sessionId && s.StoreId == storeId && s.Deleted == null)
                    .Select(s => new TableSessionDto(
                        s.GuestCount, s.AccumulatedPauseMinutes, s.PauseLogJson,
                        s.Status == PosResourceSessionStatus.Paused ? s.PausedAt : null,
                        s.Status == PosResourceSessionStatus.Paused,
                        s.Resource!.DefaultHourlyRate))
                    .FirstOrDefaultAsync(),
            };
        }
        var grants = await dbContext.PosCustomerSessionTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.SaleOrderId == id && t.TransactionType == PosSessionTxnType.Purchase
                && t.Deleted == null && t.Balance != null)
            .Select(t => new { t.Balance!.PackageName, t.Balance.TotalSessions, t.Balance.ExpiresAt, Revoked = t.Balance.Deleted != null })
            .ToListAsync();
        if (grants.Count > 0)
            dtoOut = dtoOut with
            {
                SessionGrants = grants.Select(g =>
                    (PosCustomerSessionBalance.IsUnlimitedCount(g.TotalSessions)
                        ? $"{g.PackageName} · hạn {(g.ExpiresAt is DateTime e ? e.AddHours(7).ToString("dd/MM/yyyy") : "—")}"
                        : $"{g.PackageName} · {g.TotalSessions} buổi"
                            + (g.ExpiresAt is DateTime e2 ? $" · hạn {e2.AddHours(7):dd/MM/yyyy}" : ""))
                    + (g.Revoked ? " · đã thu hồi (hủy đơn)" : "")).ToList(),
            };
        return dtoOut;
    }

    /// <summary>Họ tên hiển thị: nhân viên theo Id, hoặc tài khoản khi chuỗi là email; không thấy thì trả nguyên chuỗi.</summary>
    private async Task<string?> PersonDisplayNameAsync(Guid? employeeId, string? who)
    {
        if (employeeId is Guid eid)
        {
            var en = await dbContext.Employees.AsNoTracking()
                .Where(e => e.Id == eid)
                .Select(e => ((e.LastName ?? "") + " " + (e.FirstName ?? "")).Trim())
                .FirstOrDefaultAsync();
            if (!string.IsNullOrEmpty(en)) return en;
        }
        var s = who?.Trim();
        if (string.IsNullOrEmpty(s) || !s.Contains('@')) return s;
        var un = await dbContext.Users.AsNoTracking()
            .Where(u => u.Email == s)
            .Select(u => ((u.LastName ?? "") + " " + (u.FirstName ?? "")).Trim())
            .FirstOrDefaultAsync();
        return string.IsNullOrEmpty(un) ? s : un;
    }

    /// <summary>Ghi nhận lần in hóa đơn — tăng PrintCount và trả context in (in lại, tổng ngày).</summary>
    [HttpPost("{id:guid}/record-print")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> RecordPrint(Guid id)
    {
        var storeId = RequiredStoreId;
        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi PrintCount.
        var order = await dbContext.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));

        order.PrintCount++;
        order.LastPrintedAt = DateTime.UtcNow;
        await dbContext.SaveChangesAsync();

        return Ok(AppResponse<SaleOrderDto>.Success(await MapOrderAsync(storeId, order)));
    }

    public record SalePrintContextDto(
        int PrintCount, int DailyOrderIndex, decimal DailySalesTotal, Guid? PrintTemplateId, string? PrintNote);

    /// <summary>
    /// Bản nhẹ của record-print cho in ngay sau thanh toán (app đã có đủ dòng hàng):
    /// tăng PrintCount nguyên tử, chỉ trả context in — không dựng lại cả đơn (~6 truy vấn).
    /// </summary>
    [HttpPost("{id:guid}/record-print-lite")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<SalePrintContextDto>>> RecordPrintLite(Guid id)
    {
        var storeId = RequiredStoreId;
        var now = DateTime.UtcNow;
        var updated = await dbContext.PosSaleOrders
            .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null)
            .ApplyAllowedBranches(HttpContext.BranchContext())
            .ExecuteUpdateAsync(u => u
                .SetProperty(o => o.PrintCount, o => o.PrintCount + 1)
                .SetProperty(o => o.LastPrintedAt, now));
        if (updated == 0)
            return NotFound(AppResponse<SalePrintContextDto>.Fail("Không tìm thấy đơn hàng"));

        var order = await dbContext.PosSaleOrders.AsNoTracking()
            .FirstAsync(o => o.Id == id && o.StoreId == storeId);
        int dailyIndex = 0;
        decimal dailyTotal = 0;
        try
        {
            (dailyIndex, dailyTotal) =
                await PosSaleStockHelper.GetDailyPrintContextAsync(dbContext, storeId, order);
        }
        catch
        {
            // Context in không bắt buộc — vẫn in được.
        }
        return Ok(AppResponse<SalePrintContextDto>.Success(new SalePrintContextDto(
            order.PrintCount, dailyIndex, dailyTotal, order.PrintTemplateId, order.PrintNote)));
    }

    /// <param name="PrintTemplateId">Mẫu nhớ riêng cho hóa đơn (null + ClearTemplate = bỏ, dùng thiết lập máy in).</param>
    public record SalePrintSettingsDto(Guid? PrintTemplateId, string? PrintNote, bool ClearTemplate = false);

    /// <summary>
    /// Mẫu in nhớ riêng + ghi chú in cho MỘT hóa đơn. Không đổi số liệu bán, không đụng mẫu chung.
    /// </summary>
    [HttpPut("{id:guid}/print-settings")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> SetPrintSettings(Guid id, [FromBody] SalePrintSettingsDto dto)
    {
        var storeId = RequiredStoreId;
        var order = await dbContext.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
        if (dto.PrintTemplateId is Guid tid)
        {
            var ok = await dbContext.PosPrintTemplates.AsNoTracking()
                .AnyAsync(t => t.Id == tid && t.StoreId == storeId && t.Deleted == null);
            if (!ok) return BadRequest(AppResponse<SaleOrderDto>.Fail("Mẫu in không tồn tại"));
            order.PrintTemplateId = tid;
        }
        else if (dto.ClearTemplate)
        {
            order.PrintTemplateId = null;
        }
        if (dto.PrintNote != null)
        {
            var note = dto.PrintNote.Trim();
            order.PrintNote = note.Length == 0 ? null : (note.Length > 1000 ? note[..1000] : note);
        }
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<SaleOrderDto>.Success(await MapOrderAsync(storeId, order)));
    }

    public record CancelSaleDto(string? Reason = null, string? DetailNote = null, string? DeviceName = null);

    [HttpPost("{id:guid}/cancel")]
    [StoreWriteQueue]
    [RequireModulePermission("PosSellCancelPaid", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> CancelSale(
        Guid id, [FromBody] CancelSaleDto? dto = null)
    {
        var storeId = RequiredStoreId;
        var order = await dbContext.PosSaleOrders
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
        // Giành trạng thái bằng ExecuteUpdate → bộ chặn chi nhánh của interceptor không chạy.
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, order.BranchId, BranchAction.Delete) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<SaleOrderDto>.Fail(branchDenied));
        if (order.Status == PosSaleOrderStatus.Cancelled)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn đã hủy"));
        if (order.Status != PosSaleOrderStatus.Completed)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Chỉ hủy được đơn đã hoàn thành"));
        // HĐĐT là chứng từ pháp lý đã gửi cơ quan thuế: hủy đơn mà để HĐĐT còn hiệu lực → doanh thu thuế ghi nhận
        // mà sổ bán không có, khách cầm hóa đơn hợp lệ của đơn đã hủy. Hủy HĐĐT trước (như xóa đơn).
        if (order.EInvoiceStatus is "Issued")
            return BadRequest(AppResponse<SaleOrderDto>.Fail(
                $"Đơn đã xuất hóa đơn điện tử{(string.IsNullOrWhiteSpace(order.EInvoiceNo) ? "" : " số " + order.EInvoiceNo)} — " +
                "hủy hóa đơn điện tử trước rồi mới hủy đơn"));
        if (order.EInvoiceStatus is "Pending")
            return BadRequest(AppResponse<SaleOrderDto>.Fail(
                "Hóa đơn điện tử của đơn đang được phát hành — chờ có kết quả rồi mới hủy đơn"));
        if (await PosCancelReasonPolicy.RequireReasonAsync(dbContext, storeId, dto?.Reason, "hủy hóa đơn") is { } needReason)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(needReason));
        if (await PosAfterBillApproval.DenyAsync(dbContext, HttpContext, storeId, order.ResourceSessionId,
                CurrentUserRole, "hủy hóa đơn") is { } needApproval)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(needApproval));

        Task<bool> HasReturnsAsync() => dbContext.PosStockTransactions.AnyAsync(t =>
            t.SaleOrderId == id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
            t.TransactionType == PosStockTransactionType.Return &&
            (t.Note == null || (!t.Note.StartsWith("Hủy đơn") && !t.Note.StartsWith("Hủy trả hàng"))));
        var hasReturns = await HasReturnsAsync();
        if (hasReturns)
        {
            var returnedMap = await GetReturnedAmountsAsync(storeId, [id]);
            var returnedQtyMap = await GetReturnedQtyByLineAsync(storeId, id);
            var returnedAmount = returnedMap.GetValueOrDefault(id);
            if (ComputeReturnStatus(order, returnedAmount, order.Lines?.ToList(), returnedQtyMap) == "Full")
                return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn đã trả hết — dùng «Xóa khỏi danh sách»"));
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn đã có trả hàng — không thể hủy"));
        }

        // Gói buổi cấp từ đơn đã dùng dở: hủy sẽ hoàn đủ tiền và xóa luôn buổi khách đã làm (+ hoa hồng buổi đó).
        var usedPacks = await PosSellIndustryController.UsedSessionPacksOnOrderAsync(dbContext, storeId, id);
        if (usedPacks.Count > 0)
        {
            var detail = string.Join(", ", usedPacks.Select(p =>
                PosCustomerSessionBalance.IsUnlimitedCount(p.Total)
                    ? $"«{p.PackageName}» đã dùng {p.Used} lượt"
                    : $"«{p.PackageName}» đã dùng {p.Used}/{p.Total} buổi"));
            return BadRequest(AppResponse<SaleOrderDto>.Fail(
                $"Không hủy được đơn: khách đã dùng gói — {detail}. Hủy sẽ hoàn đủ tiền và xóa cả buổi đã làm. " +
                "Muốn hoàn phần chưa dùng: điều chỉnh gói ở hồ sơ khách rồi lập phiếu chi trả khách."));
        }

        // Khách đã trả nợ cho đơn qua «Thu nợ»: hủy chỉ trừ phần còn nợ, khoản đã thu vẫn ghi thu và không hoàn
        // → lệch công nợ / quỹ. «Trả hàng» toàn bộ đơn thì trừ nợ còn lại trước rồi hoàn tiền phần đã trả → đúng sổ.
        // Trước đây dò mã đơn trong ghi chú phiếu thu (chỉ giữ 20 mã đầu, cắt ở 500 ký tự) → đơn thứ 21 trở đi của một
        // lần thu nợ hủy được, khách mất tiền đã trả. Nay đọc sổ phân bổ phiếu thu → đơn; phiếu cũ: so «đã trả» với tiền thu lúc bán.
        if (await PosDebtPaymentAlloc.DebtPaymentNoOnOrderAsync(dbContext, storeId, order) is { } debtPayNo)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(
                $"Khách đã trả nợ cho đơn này (phiếu thu {debtPayNo}) — dùng «Trả hàng» toàn bộ đơn để hoàn tiền đúng sổ, không hủy đơn"));

        // Ca thu ngân: hủy đơn đã thu tiền mặt = trả tiền khách từ két. Trước đây không cần mở ca → phiếu chi hoàn tiền
        // không thuộc ca nào, ca đang giữ két báo thừa đúng số đã trả khách.
        if (await CancelRefundsCashAsync(storeId, order)
            && await DenyCashRefundWithoutShiftAsync(order.BranchId) is { } shiftErr)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(shiftErr));

        // Repeatable Read: hủy đơn đọc rồi ghi lại công nợ / điểm khách, lượt voucher — đơn bán ghi nợ cùng lúc commit
        // giữa chừng thì lệnh hủy ghi đè số cũ. Nay xung đột → 409, thu ngân bấm hủy lại.
        await using var tx = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
        try
        {
            // Khóa dòng đơn rồi đọc lại: trước đây kiểm «đã có trả hàng» ngoài transaction → hủy và trả hàng cùng lúc
            // đều qua → hoàn tiền 2 lần, cộng kho 2 lần. Lệnh trả hàng cũng khóa dòng đơn này nên hai lệnh chạy lần lượt.
            await PosFloorOpGuard.LockOrderRowsAsync(dbContext, [id]);
            var locked = await dbContext.PosSaleOrders.AsNoTracking()
                .Include(o => o.Lines)
                .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
            if (locked == null || locked.Status != PosSaleOrderStatus.Completed)
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<SaleOrderDto>.Fail(
                    locked?.Status == PosSaleOrderStatus.Cancelled ? "Đơn đã hủy" : "Chỉ hủy được đơn đã hoàn thành"));
            }
            if (await HasReturnsAsync())
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn vừa có trả hàng ở lệnh khác — không thể hủy"));
            }
            if (await PosDebtPaymentAlloc.DebtPaymentNoOnOrderAsync(dbContext, storeId, locked) is { } lockedPayNo)
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<SaleOrderDto>.Fail(
                    $"Khách đã trả nợ cho đơn này (phiếu thu {lockedPayNo}) — dùng «Trả hàng» toàn bộ đơn để hoàn tiền đúng sổ, không hủy đơn"));
            }
            order = locked;

            // Giành trạng thái trước (khóa dòng đơn tới khi commit): 2 lần bấm hủy cùng lúc / 2 máy —
            // yêu cầu sau chờ rồi thấy đơn đã hủy → dừng, không hoàn kho / tiền / điểm lần hai.
            var claimed = await dbContext.PosSaleOrders
                .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null &&
                            o.Status == PosSaleOrderStatus.Completed)
                .ExecuteUpdateAsync(setters => setters
                    .SetProperty(o => o.Status, PosSaleOrderStatus.Cancelled)
                    .SetProperty(o => o.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(o => o.UpdatedBy, CurrentUserEmail));
            if (claimed == 0)
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn đã hủy"));
            }

            var stockFullyReversed =
                await PosSaleStockHelper.IsSaleStockFullyReversedAsync(dbContext, storeId, order);
            if (!stockFullyReversed)
            {
                var reversed =
                    await PosSaleStockHelper.ReverseSaleOrderAsync(dbContext, storeId, order, CurrentUserEmail);
                if (!reversed)
                {
                    stockFullyReversed =
                        await PosSaleStockHelper.IsSaleStockFullyReversedAsync(dbContext, storeId, order);
                    if (!stockFullyReversed)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn không có giao dịch kho để hủy"));
                    }
                }
            }

            // Luôn hoàn khách / điểm / voucher / tài chính / bảo hành khi hủy thành công.
            // (Trước đây gán nhầm cờ khi hoàn kho thành công → bỏ qua reverse finance.)
            await PosSaleStockHelper.ReverseCustomerOnSaleCancelAsync(dbContext, storeId, order);
            await PosCustomerFinanceHelper.ReversePointsOnSaleCancelAsync(dbContext, storeId, order, CurrentUserEmail);
            if (order.VoucherId.HasValue)
            {
                var vch = await dbContext.PosVouchers.AsTracking()
                    .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId);
                if (vch != null && vch.UsedCount > 0)
                {
                    vch.UsedCount -= 1;
                    vch.UpdatedAt = DateTime.UtcNow;
                }
            }
            await PosFinanceSyncHelper.ReverseSaleOnCancelAsync(dbContext, order, CurrentUserId);
            // Cọc đặt chỗ đã trừ vào đơn: PaidAmount gồm cọc nhưng phiếu thu cọc ghi riêng lúc đặt → hủy đơn trước đây chỉ
            // đảo phiếu thu bán hàng, phiếu thu cọc vẫn hiệu lực, lịch đặt vẫn «Đã trừ vào đơn» đã hủy: két thiếu đúng
            // số cọc (trả khách đủ tiền đơn mà không có phiếu chi hoàn cọc). Hủy đơn = hoàn cả cọc.
            var appliedDeposits = await dbContext.PosResourceReservations.AsTracking()
                .Where(r => (r.StoreId == storeId || r.StoreId == Guid.Empty) && r.DepositAppliedOrderId == order.Id
                    && r.DepositStatus == PosReservationDepositStatus.Applied && r.DepositPaid > 0)
                .ToListAsync();
            foreach (var dep in appliedDeposits)
            {
                if (dep.StoreId == Guid.Empty) dep.StoreId = storeId;
                dep.DepositStatus = PosReservationDepositStatus.Refunded;
                dep.UpdatedAt = DateTime.UtcNow;
                dep.UpdatedBy = CurrentUserEmail;
                await PosFinanceSyncHelper.SyncReservationDepositRefundAsync(dbContext, dep, CurrentUserId);
            }
            await PosSaleWarrantyHelper.VoidOrderAsync(dbContext, storeId, order.Id, CurrentUserEmail);
            await PosSellIndustryController.RevokeSessionPacksOnSaleCancelAsync(
                dbContext, storeId, order.Id, CurrentUserEmail);

            await dbContext.SaveChangesAsync();


            // Audit hủy đơn (lý do / trước-sau tạm tính / ai hủy).
            var afterProv = false;
            if (order.ResourceSessionId.HasValue)
            {
                afterProv = await dbContext.PosResourceSessions.AsNoTracking()
                    .AnyAsync(s => s.Id == order.ResourceSessionId && s.StoreId == storeId
                        && s.Deleted == null && s.BillRequested);
            }
            var cancelledLines = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
            PosCancelAuditHelper.Add(dbContext, new PosCancelReturnAudit
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ActionType = PosCancelAuditHelper.SaleCancel,
                Reason = dto?.Reason?.Trim(),
                DetailNote = PosAfterBillApproval.ApproverNote(HttpContext, dto?.DetailNote?.Trim()),
                AfterProvisionalBill = afterProv,
                SaleOrderId = order.Id,
                OrderNo = order.OrderNo,
                ResourceSessionId = order.ResourceSessionId,
                ServiceResourceId = order.ServiceResourceId,
                ResourceName = await PosCancelAuditHelper.ResourceNameAsync(dbContext, storeId, order.ServiceResourceId),
                ProductName = PosCancelAuditHelper.ProductSummary(cancelledLines.Select(l => l.ProductName).ToList()),
                Amount = order.Total,
                Qty = cancelledLines.Sum(l => l.Qty),
                OccurredAt = DateTime.UtcNow,
                Actor = CurrentUserEmail,
                DeviceName = dto?.DeviceName?.Trim(),
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = CurrentUserEmail,
            });
            // Món đã báo bếp mà bếp chưa làm xong → thẻ «Hủy» trên màn bếp (như hủy đơn tạm / đơn online). Trước đây đơn
            // mang về đã thu tiền bị hủy thì món biến mất im lặng khỏi KDS, không in phiếu hủy — bếp vẫn nấu.
            dbContext.PosKitchenVoidSlips.AddRange(PosCancelAuditHelper.CancelledOrderKitchenVoids(storeId, order,
                cancelledLines, ZKTecoADMS.Api.Services.PosKitchenKdsHelper.OpenQty,
                await PosCancelAuditHelper.ResourceNameAsync(dbContext, storeId, order.ServiceResourceId),
                "Hủy đơn đã thanh toán", CurrentUserEmail, dto?.DeviceName, DateTime.UtcNow));
            await dbContext.SaveChangesAsync();

            await tx.CommitAsync();
            ZKTecoADMS.Api.Services.StoreWriteQueue.ReleaseCurrent();
        }
        catch (Exception ex) when (IsSerializationFailure(ex))
        {
            await tx.RollbackAsync();
            return Conflict(AppResponse<SaleOrderDto>.Fail(
                "Xung đột dữ liệu khi hủy đơn — vui lòng bấm hủy lại"));
        }
        catch
        {
            await tx.RollbackAsync();
            throw;
        }

        dbContext.ChangeTracker.Clear();
        var fresh = await dbContext.PosSaleOrders.AsNoTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (fresh == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));

        NotifyFloorChanged(storeId, "saleCancelled",
            orderId: fresh.Id, resourceId: fresh.ServiceResourceId);
        // Cảnh báo chủ / quản lý (SBOX BOSS): đơn đã thu tiền bị hủy.
        await PosNotificationHelper.NotifyPaidOrderCancelledAsync(notificationService, dbContext, storeId,
            fresh.Id, fresh.OrderNo, fresh.PaidAmount > 0 ? fresh.PaidAmount : fresh.PayableTotal,
            dto?.Reason, CurrentUserId);
        return Ok(AppResponse<SaleOrderDto>.Success(await MapOrderAsync(storeId, fresh)));
    }

    [HttpDelete("{id:guid}")]
    [StoreWriteQueue]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("saleDeleted", "order")]
    [RequireAnyActionOnModule("PosSaleOrders", ModulePermissionAction.Delete, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> DeleteSale(
        Guid id,
        [FromQuery] string? deviceId = null,
        [FromQuery] string? deviceName = null,
        [FromQuery] int? expectedLockVersion = null)
    {
        var storeId = RequiredStoreId;
        // Khóa hàng đơn rồi mới đọc + xóa trong 1 transaction: trước đây máy khác vừa thanh toán / thêm món
        // giữa lúc đọc và lúc xóa → xóa luôn đơn đã trả / món vừa gọi.
        await using var tx = PosFloorOpGuard.IsPostgres(dbContext)
            ? await dbContext.Database.BeginTransactionAsync()
            : null;
        await PosFloorOpGuard.LockOrderRowsAsync(dbContext, [id]);
        var order = await dbContext.PosSaleOrders
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        // Xóa mềm bằng ExecuteUpdate → bộ chặn chi nhánh của interceptor không chạy.
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, order.BranchId, BranchAction.Delete) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(branchDenied));
        if (order.Status == PosSaleOrderStatus.Draft
            && PosFloorOpGuard.Check(order, CurrentLockActor(deviceId, deviceName), expectedLockVersion) is { } lockErr)
            return Conflict(AppResponse<object>.Fail(lockErr));
        if (order.Status == PosSaleOrderStatus.Completed)
        {
            var returnedMap = await GetReturnedAmountsAsync(storeId, [id]);
            var returnedQtyMap = await GetReturnedQtyByLineAsync(storeId, id);
            var returnedAmount = returnedMap.GetValueOrDefault(id);
            if (ComputeReturnStatus(order, returnedAmount, order.Lines?.ToList(), returnedQtyMap) != "Full")
                return BadRequest(AppResponse<object>.Fail(
                    "Đơn đã hoàn thành — hãy Hủy đơn trước, hoặc trả hết 100% rồi mới xóa"));
        }

        // Sau tạm tính (cửa hàng bật «cần quản lý duyệt»): nhân viên không tự xóa / hủy đơn đang có món.
        if (order.Status == PosSaleOrderStatus.Draft && order.Total > 0
            && await PosAfterBillApproval.DenyAsync(dbContext, HttpContext, storeId, order.ResourceSessionId,
                CurrentUserRole, "xóa đơn") is { } needApproval)
            return BadRequest(AppResponse<object>.Fail(needApproval));
        // «Trả về bàn trống» / xóa hóa đơn tách trên sơ đồ đi đường này (không qua cancel-draft): trước đây món đã báo
        // bếp biến mất khỏi màn bếp không một thẻ «Hủy», và bỏ qua quyền «Hủy món đã gửi bếp».
        var sentRows = order.Status == PosSaleOrderStatus.Draft
            ? (order.Lines ?? []).Where(l => l.Deleted == null && l.KitchenSentQty > 0).ToList()
            : [];
        if (sentRows.Count > 0 && await DenyVoidKitchenSentAsync(storeId, sentRows, []) is { } voidDenied)
            return BadRequest(AppResponse<object>.Fail(voidDenied));
        if (order.Status == PosSaleOrderStatus.Draft)
        {
            var priorLines = (order.Lines ?? [])
                .Where(l => l.Deleted == null)
                .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                .ToList();
            if (priorLines.Count > 0)
            {
                var releaseErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                    dbContext, storeId, priorLines, [], allowNegativeStock: true);
                if (releaseErr != null)
                    return BadRequest(AppResponse<object>.Fail(releaseErr));
            }
        }

        await PosCancelAuditHelper.AddOrderRemovalAsync(dbContext, HttpContext, storeId, order,
            PosCancelAuditHelper.OrderDelete, CurrentUserEmail);
        if (order.Status == PosSaleOrderStatus.Draft)
        {
            await PosSellIndustryController.ReleaseAppliedDepositsAsync(dbContext, storeId, order.Id, CurrentUserEmail);
            await PosSellIndustryController.RestoreSessionRedeemsOnOrderAsync(dbContext, storeId, order.Id, CurrentUserEmail);
        }
        if (sentRows.Count > 0)
            await AddKitchenVoidsForCancelledDraftAsync(storeId, order, sentRows, deviceName, DateTime.UtcNow);
        var loadedStatus = order.Status;
        var deleted = await dbContext.PosSaleOrders
            .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null && o.Status == loadedStatus)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(o => o.Deleted, DateTime.UtcNow)
                .SetProperty(o => o.UpdatedAt, DateTime.UtcNow)
                .SetProperty(o => o.UpdatedBy, CurrentUserEmail));

        if (deleted == 0)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng hoặc đã xóa"));

        // Đảm bảo ReservedQty đã nhả được ghi (nếu có thay đổi trước ExecuteUpdate).
        try
        {
            await dbContext.SaveChangesAsync();
            if (tx != null) await tx.CommitAsync();
        }
        catch (Exception ex) when (PosFloorOpGuard.IsRace(ex))
        {
            // Tồn giữ chỗ đổi cùng lúc: hoàn tác cả xóa đơn (trước đây đơn đã mất mà tồn chưa nhả, không nhật ký).
            if (tx != null) await tx.RollbackAsync();
            return Conflict(AppResponse<object>.Fail(PosFloorOpGuard.ChangedMessage));
        }

        return Ok(AppResponse<object>.Success(new { deleted = true }));
    }

    /// <summary>
    /// Hủy đơn tạm (trả bàn về trống, xóa hóa đơn tách…) còn món đã báo bếp: lập phiếu hủy bếp cho phần đã gửi —
    /// màn bếp hiện thẻ «Hủy» thay vì vé biến mất im lặng (bếp không biết món bị hủy hay đã ra). Phiếu chưa in
    /// (Printed = false); giá trị hủy đã ghi ở nhật ký hủy đơn nên không ghi thêm nhật ký hủy món.
    /// </summary>
    async Task AddKitchenVoidsForCancelledDraftAsync(Guid storeId, PosSaleOrder order,
        IReadOnlyCollection<PosSaleOrderLine> sentRows, string? deviceName, DateTime now)
    {
        var rows = sentRows.Where(l => l.KitchenSentQty > 0 && !string.IsNullOrWhiteSpace(l.ProductName)).ToList();
        if (rows.Count == 0) return;
        var resourceName = order.ServiceResourceId is Guid rid
            ? await dbContext.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == rid && r.StoreId == storeId)
                .Select(r => r.Name)
                .FirstOrDefaultAsync()
            : null;
        dbContext.PosKitchenVoidSlips.AddRange(PosCancelAuditHelper.CancelledOrderKitchenVoids(storeId, order, rows,
            l => l.KitchenSentQty, resourceName,
            order.SplitFromOrderId.HasValue ? "Xóa hóa đơn tách" : "Hủy đơn / trả bàn",
            CurrentUserEmail, deviceName, now));
    }

    /// <summary>
    /// Thu ngân hủy đơn tạm (HĐ tách trống / trả bàn) — PosSell Create|Edit, không cần PosSaleOrders.
    /// </summary>
    [HttpPost("{id:guid}/cancel-draft")]
    [StoreWriteQueue]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("draftCancelled", "order")]
    [RequireAnyActionOnModule("PosSell", ModulePermissionAction.Create, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> CancelDraftSale(
        Guid id,
        [FromQuery] string? deviceId = null,
        [FromQuery] string? deviceName = null,
        [FromQuery] int? expectedLockVersion = null)
    {
        var storeId = RequiredStoreId;
        await using var tx = PosFloorOpGuard.IsPostgres(dbContext)
            ? await dbContext.Database.BeginTransactionAsync()
            : null;
        await PosFloorOpGuard.LockOrderRowsAsync(dbContext, [id]);
        var order = await dbContext.PosSaleOrders
            .AsNoTracking()
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, order.BranchId, BranchAction.Delete) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(branchDenied));
        if (order.Status != PosSaleOrderStatus.Draft)
            return BadRequest(AppResponse<object>.Fail("Chỉ hủy được đơn tạm"));
        if (PosFloorOpGuard.Check(order, CurrentLockActor(deviceId, deviceName), expectedLockVersion) is { } lockErr)
            return Conflict(AppResponse<object>.Fail(lockErr));

        // Sau tạm tính (cửa hàng bật «cần quản lý duyệt»): nhân viên không tự xóa / hủy đơn đang có món.
        if (order.Status == PosSaleOrderStatus.Draft && order.Total > 0
            && await PosAfterBillApproval.DenyAsync(dbContext, HttpContext, storeId, order.ResourceSessionId,
                CurrentUserRole, "hủy đơn") is { } needApproval)
            return BadRequest(AppResponse<object>.Fail(needApproval));

        // Đơn còn món đã báo bếp: hủy đơn = hủy món bếp đã làm.
        var sentRows = await dbContext.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == id && l.Deleted == null && l.KitchenSentQty > 0)
            .ToListAsync();
        if (await DenyVoidKitchenSentAsync(storeId, sentRows, []) is { } voidDenied)
            return BadRequest(AppResponse<object>.Fail(voidDenied));

        var priorLines = await dbContext.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == id && l.Deleted == null)
            .Select(l => new ValueTuple<Guid, decimal, Guid?, Guid?, string?>(
                l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
            .ToListAsync();
        if (priorLines.Count > 0)
        {
            var releaseErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                dbContext, storeId, priorLines, [], allowNegativeStock: true);
            if (releaseErr != null)
                return BadRequest(AppResponse<object>.Fail(releaseErr));
        }

        // Trước đây không để lại dấu vết: bàn đã gọi món (kể cả sau tạm tính) bị hủy mà quản lý không biết.
        await PosCancelAuditHelper.AddOrderRemovalAsync(dbContext, HttpContext, storeId, order,
            PosCancelAuditHelper.DraftCancel, CurrentUserEmail);
        await PosSellIndustryController.ReleaseAppliedDepositsAsync(dbContext, storeId, order.Id, CurrentUserEmail);
        await PosSellIndustryController.RestoreSessionRedeemsOnOrderAsync(dbContext, storeId, order.Id, CurrentUserEmail);
        var now = DateTime.UtcNow;
        await AddKitchenVoidsForCancelledDraftAsync(storeId, order, sentRows, deviceName, now);
        var deleted = await dbContext.PosSaleOrders
            .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(o => o.Deleted, now)
                .SetProperty(o => o.UpdatedAt, now)
                .SetProperty(o => o.UpdatedBy, CurrentUserEmail)
                .SetProperty(o => o.LockedByUserId, (Guid?)null)
                .SetProperty(o => o.LockedByEmployeeId, (Guid?)null)
                .SetProperty(o => o.LockedByDisplayName, (string?)null)
                .SetProperty(o => o.LockedByDeviceId, (string?)null)
                .SetProperty(o => o.LockedByDeviceName, (string?)null)
                .SetProperty(o => o.LockedAt, (DateTime?)null)
                .SetProperty(o => o.LockExpiresAt, (DateTime?)null));

        if (deleted == 0)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn tạm hoặc đã xóa"));

        try
        {
            await dbContext.SaveChangesAsync();
            if (tx != null) await tx.CommitAsync();
        }
        catch (Exception ex) when (PosFloorOpGuard.IsRace(ex))
        {
            if (tx != null) await tx.RollbackAsync();
            return Conflict(AppResponse<object>.Fail(PosFloorOpGuard.ChangedMessage));
        }
        return Ok(AppResponse<object>.Success(new { deleted = true, split = order.SplitFromOrderId.HasValue }));
    }

    [HttpPost("{id:guid}/copy")]
    [StoreWriteQueue]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> CopySale(Guid id)
    {
        var storeId = RequiredStoreId;
        var src = await dbContext.PosSaleOrders.AsNoTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (src == null || PosBranchDocGuard.ReadDenied(HttpContext, src.BranchId))
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));

        var orderNo = await PosSaleStockHelper.NextOrderNoAsync(dbContext, storeId, DateTime.UtcNow);
        var copy = new PosSaleOrder
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            OrderNo = orderNo,
            Status = PosSaleOrderStatus.Draft,
            // Tổng tính lại từ các dòng chép (bên dưới). Trước đây chép SubTotal/Total của đơn gốc — đã trừ voucher, điểm,
            // hàng trả — trong khi voucher / điểm không chép và dòng giữ số lượng gốc: «Hoàn thành nhanh» chốt bán 300k
            // hàng với giá 100k.
            Discount = src.Discount,
            DiscountPercent = src.DiscountPercent,
            PaidAmount = 0,
            PaymentMethod = src.PaymentMethod,
            CustomerName = src.CustomerName,
            CustomerId = src.CustomerId,
            IsDelivery = src.IsDelivery,
            DeliveryAddress = src.DeliveryAddress,
            DeliveryPhone = src.DeliveryPhone,
            DeliveryPartner = src.DeliveryPartner,
            DeliveryProvince = src.DeliveryProvince,
            DeliveryDistrict = src.DeliveryDistrict,
            DeliveryWard = src.DeliveryWard,
            DeliveryStatus = src.DeliveryStatus,
            DeliveryDate = src.DeliveryDate,
            Note = src.Note,
            SalesChannel = src.SalesChannel,
            PriceListId = src.PriceListId,
            PriceListName = src.PriceListName,
            SaleDate = DateTime.UtcNow,
            SoldBy = CurrentUserEmail,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };

        var lines = src.Lines.Where(l => l.Deleted == null).InEntryOrder().Select(l => new PosSaleOrderLine
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SaleOrderId = copy.Id,
            ProductId = l.ProductId,
            VariantId = l.VariantId,
            ProductName = l.ProductName,
            UnitName = l.UnitName,
            UnitId = l.UnitId,
            Qty = l.Qty,
            UnitPrice = l.UnitPrice,
            DiscountAmount = l.DiscountAmount,
            DiscountPercent = l.DiscountPercent,
            LineTotal = l.LineTotal,
            ToppingsJson = l.ToppingsJson,
            LineNote = l.LineNote,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        }).ToList();
        // Đơn chép thành đơn tạm → giá / mức giảm trên đó thành «đã duyệt» (PriorPricing) ở lần lưu sau. Người chép không có
        // quyền thì không được mang theo giá sửa tay, mức giảm của quản lý hay bảng giá đã hết hạn của đơn gốc.
        if (!await CanGiveSellDiscountAsync())
        {
            foreach (var l in lines) { l.LineTotal += l.DiscountAmount; l.DiscountAmount = 0; l.DiscountPercent = null; }
            copy.Discount = 0;
            copy.DiscountPercent = null;
        }
        if (copy.PriceListId.HasValue)
        {
            var pl = await dbContext.PosPriceLists.AsNoTracking()
                .FirstOrDefaultAsync(x => x.Id == copy.PriceListId && x.StoreId == storeId && x.Deleted == null);
            if (pl == null || !pl.IsActive || !PosPriceListResolver.IsApplicableOn(pl, DateTime.UtcNow.AddHours(7).Date))
            {
                copy.PriceListId = null;
                copy.PriceListName = null;
            }
        }
        if (!await CanEditSellPriceAsync())
        {
            var pids = lines.Select(l => l.ProductId).Distinct().ToList();
            var vids = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
            var uids = lines.Where(l => l.UnitId.HasValue).Select(l => l.UnitId!.Value).Distinct().ToList();
            var prodPrice = await dbContext.PosProducts.AsNoTracking().Where(x => pids.Contains(x.Id) && x.StoreId == storeId)
                .ToDictionaryAsync(x => x.Id, x => new { x.BasePrice, x.ServiceBillingMode });
            var varPrice = await dbContext.PosProductVariants.AsNoTracking().Where(x => vids.Contains(x.Id) && x.StoreId == storeId)
                .ToDictionaryAsync(x => x.Id, x => x.BasePrice);
            var unitPrice = await dbContext.PosProductUnits.AsNoTracking().Where(x => uids.Contains(x.Id))
                .ToDictionaryAsync(x => x.Id, x => new { x.ProductId, x.BasePrice });
            foreach (var l in lines)
            {
                if (!prodPrice.TryGetValue(l.ProductId, out var pp) || PosServiceBillingHelper.IsTimed(pp.ServiceBillingMode)) continue;
                decimal price = l.VariantId.HasValue && varPrice.TryGetValue(l.VariantId.Value, out var vp) && vp is decimal vpd ? vpd : pp.BasePrice;
                if (l.UnitId.HasValue && unitPrice.TryGetValue(l.UnitId.Value, out var up) && up.ProductId == l.ProductId)
                    price = up.BasePrice;
                if (Math.Abs(price - l.UnitPrice) <= 0.009m) continue;
                PosLineDiscountHelper.Rescale(l, PosLineDiscountHelper.Gross(l) + (price - l.UnitPrice) * l.Qty);
                l.UnitPrice = price;
            }
        }
        copy.SubTotal = lines.Sum(l => l.LineTotal + l.DiscountAmount);
        var goods = lines.Sum(l => l.LineTotal);
        copy.Discount = Math.Min(Math.Max(0, PosOrderDiscountHelper.On(copy, goods)), goods);
        copy.Total = Math.Max(0, goods - copy.Discount);

        dbContext.PosSaleOrders.Add(copy);
        dbContext.PosSaleOrderLines.AddRange(lines);
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<SaleOrderDto>.Success(MapOrder(copy, lines)));
    }

    [HttpGet("{id:guid}/payments")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<SalePaymentDto>>>> GetPayments(Guid id)
    {
        var storeId = RequiredStoreId;
        var order = await dbContext.PosSaleOrders.AsNoTracking()
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        // Mở theo id: chỉ chặn chi nhánh ngoài phạm vi (không lọc theo chi nhánh đang chọn trên app).
        if (order == null || PosBranchDocGuard.ReadDenied(HttpContext, order.BranchId))
            return NotFound(AppResponse<List<SalePaymentDto>>.Fail("Không tìm thấy đơn hàng"));

        var items = new List<SalePaymentDto>();
        // Thu nợ sau bán (khách trả dần) — kể cả đơn chưa hoàn tất thanh toán.
        // Phiếu thu nợ chung trả nhiều đơn (không gắn đơn) cũng hiện ở đơn được trừ, đúng số trừ vào đơn (sổ phân bổ).
        var allocToOrder = (await PosDebtPaymentAlloc.Active(dbContext, storeId)
                .Where(a => a.OrderId == order.Id)
                .ToListAsync())
            .GroupBy(a => a.PaymentId)
            .ToDictionary(g => g.Key, g => g.Sum(a => a.Amount));
        var allocPayIds = allocToOrder.Keys.ToList();
        var debts = (await dbContext.PosCustomerPayments.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null
                            && (p.SaleOrderId == order.Id || allocPayIds.Contains(p.Id)))
                .OrderBy(p => p.PaidAt)
                .Select(p => new { p.Id, p.PaymentNo, p.Amount, p.PaymentMethod, p.PaidAt, p.Note, p.CreatedBy })
                .ToListAsync())
            .Select(p => new
            {
                p.PaymentNo,
                Amount = allocToOrder.TryGetValue(p.Id, out var onOrder) ? onOrder : p.Amount,
                p.PaymentMethod, p.PaidAt, p.Note, p.CreatedBy,
            })
            .ToList();
        if (order.Status == PosSaleOrderStatus.Completed)
        {
            var prefix = $"{PosFinanceSyncHelper.SaleMarker}{order.Id}";
            var cashRows = await dbContext.CashTransactions.AsNoTracking()
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                    && c.InternalNote != null && c.InternalNote.StartsWith(prefix))
                .OrderBy(c => c.InternalNote)
                .ToListAsync();
            if (cashRows.Count > 0)
            {
                items.AddRange(cashRows.Select(c => new SalePaymentDto(
                    c.TransactionCode,
                    c.Amount,
                    PaymentMethodLabel(c.PaymentMethod),
                    // Phiếu thu lưu giờ VN; các dòng khác (thu nợ, cọc, ngày bán) là UTC → đưa về UTC
                    // để app không cộng thêm 7 giờ (trước đây «Thu khi bán» lệch 7h so với giờ bán).
                    VnTimeHelper.VnLocalToUtcWall(c.TransactionDate),
                    c.Description,
                    order.CreatedBy)));
            }
            else if (order.PaidAmount - debts.Sum(d => d.Amount) > 0.5m)
            {
                // Không có phiếu thu lúc bán: PaidAmount gồm cả tiền thu nợ về sau — trừ phần phiếu thu nợ của đơn
                // (trước đây «Thu khi bán» = cả PaidAmount + dòng thu nợ → «Đã thu» gấp đôi).
                items.Add(new SalePaymentDto(
                    order.OrderNo, order.PaidAmount - debts.Sum(d => d.Amount), order.PaymentMethod,
                    order.SaleDate ?? order.CreatedAt,
                    $"Thanh toán đơn {order.OrderNo}", order.CreatedBy));
            }

            var deposits = await dbContext.PosResourceReservations.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.DepositAppliedOrderId == order.Id && r.DepositPaid > 0)
                .Select(r => new { r.DepositPaid, r.DepositPaymentMethod, r.DepositPaidAt, r.CreatedAt })
                .ToListAsync();
            items.AddRange(deposits.Select(r => new SalePaymentDto(
                "Cọc", r.DepositPaid, r.DepositPaymentMethod ?? "Tiền mặt", r.DepositPaidAt ?? r.CreatedAt,
                "Tiền cọc đặt chỗ trừ vào đơn", null, "deposit")));
        }

        items.AddRange(debts.Select(p => new SalePaymentDto(
            p.PaymentNo, p.Amount, p.PaymentMethod, p.PaidAt, p.Note ?? "Thu nợ", p.CreatedBy, "debt")));

        return Ok(AppResponse<List<SalePaymentDto>>.Success(items.OrderBy(i => i.PaidAt).ToList()));
    }

    [HttpGet("{id:guid}/returns")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<SaleReturnSummaryDto>>>> GetReturns(Guid id)
    {
        var storeId = RequiredStoreId;
        var order = await dbContext.PosSaleOrders.AsNoTracking()
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        // Mở theo id: chỉ chặn chi nhánh ngoài phạm vi (không lọc theo chi nhánh đang chọn trên app).
        if (order == null || PosBranchDocGuard.ReadDenied(HttpContext, order.BranchId))
            return NotFound(AppResponse<List<SaleReturnSummaryDto>>.Fail("Không tìm thấy đơn hàng"));

        var txs = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == id && t.StoreId == storeId && t.Deleted == null &&
                        t.TransactionType == PosStockTransactionType.Return &&
                        (t.Note == null || !t.Note.StartsWith("Hủy đơn")))
            .OrderByDescending(t => t.CreatedAt)
            .ToListAsync();

        var voidedReturnNos = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == id && t.StoreId == storeId && t.Deleted == null &&
                        t.Note != null && t.Note.StartsWith("Hủy trả hàng"))
            .Select(t => t.ReferenceNo)
            .Where(r => r != null)
            .Distinct()
            .ToListAsync();
        var voidedSet = voidedReturnNos.ToHashSet(StringComparer.OrdinalIgnoreCase);

        var ledgerAmounts = await ReturnSlipAmountsAsync(storeId, [id]);
        var groups = txs.GroupBy(t => t.ReferenceNo ?? t.Id.ToString());
        var items = groups.Select(g =>
        {
            var first = g.OrderByDescending(x => x.CreatedAt).First();
            var returnNo = g.Key;
            var isVoided = !g.Any(x => x.IsActive) || voidedSet.Contains(returnNo);
            ParseReturnNote(first.Note, out var pm, out var cleanNote);
            return new SaleReturnSummaryDto(
                returnNo,
                ledgerAmounts.TryGetValue((id, returnNo), out var la)
                    ? la
                    : PosSaleReturnLedger.LegacySlipRefund(isVoided ? g : g.Where(x => x.IsActive)),
                first.CreatedAt,
                cleanNote,
                first.CreatedBy,
                pm,
                isVoided);
        }).ToList();

        return Ok(AppResponse<List<SaleReturnSummaryDto>>.Success(items));
    }

    /// <param name="SaleOrderLineId">Dòng hóa đơn đang trả (SL theo ĐVT của dòng đó). Bỏ trống = chia vào các dòng cùng
    /// hàng theo thứ tự (app cũ) — đơn có 1 thùng + 2 chai mà trả «2 chai» sẽ rơi vào dòng thùng.</param>
    public record ReturnLineDto(Guid ProductId, decimal Qty, Guid? VariantId, List<string>? SerialNumbers = null,
        Guid? SaleOrderLineId = null);

    public record ReturnSaleDto(
        List<ReturnLineDto> Lines,
        string? Note,
        string? RefundPaymentMethod,
        string? Reason = null,
        string? DetailNote = null,
        string? DeviceName = null,
        string? ClientRequestId = null);

    // Chống trùng trả hàng theo mã máy gửi: lần trả đầu đã ghi mà máy nhận 504 / mất mạng rồi bấm lại → trả lại đúng
    // kết quả lần đầu (trước đây ghi thêm phiếu trả: hoàn tiền, cộng kho, trừ nợ / điểm lần hai). Một tiến trình API
    // → giữ trong bộ nhớ 30 phút là đủ cho lượt bấm lại; lần gửi trùng đến lúc lần đầu còn chạy thì chờ lần đầu xong.
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, SemaphoreSlim> ReturnGates = new();
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, (DateTime At, ActionResult<AppResponse<object>> Result)> ReturnDone = new();

    [HttpPost("{id:guid}/return")]
    [StoreWriteQueue]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("saleReturned", "order")]
    [RequireModulePermission("PosSaleReturns", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> ReturnSale(Guid id, [FromBody] ReturnSaleDto dto)
    {
        var rid = dto?.ClientRequestId?.Trim();
        if (dto == null || string.IsNullOrEmpty(rid) || rid.Length > 80)
            return await ReturnSaleCoreAsync(id, dto!);
        var key = $"{RequiredStoreId}|{id}|{rid}";
        var now = DateTime.UtcNow;
        if (ReturnDone.Count > 2000)
        {
            foreach (var kv in ReturnDone)
                if (now - kv.Value.At > TimeSpan.FromMinutes(30)) ReturnDone.TryRemove(kv.Key, out _);
            foreach (var kv in ReturnGates)
                if (kv.Value.CurrentCount == 1 && !ReturnDone.ContainsKey(kv.Key)) ReturnGates.TryRemove(kv.Key, out _);
        }
        var gate = ReturnGates.GetOrAdd(key, _ => new SemaphoreSlim(1, 1));
        await gate.WaitAsync();
        try
        {
            if (ReturnDone.TryGetValue(key, out var done) && now - done.At < TimeSpan.FromMinutes(30))
                return done.Result;
            var result = await ReturnSaleCoreAsync(id, dto);
            if (result.Result is OkObjectResult)
                ReturnDone[key] = (DateTime.UtcNow, result);
            return result;
        }
        finally
        {
            gate.Release();
        }
    }

    private async Task<ActionResult<AppResponse<object>>> ReturnSaleCoreAsync(Guid id, ReturnSaleDto dto)
    {
        if (dto == null) return BadRequest(AppResponse<object>.Fail("Chọn hàng cần trả"));
        var storeId = RequiredStoreId;
        if (dto.Lines == null || dto.Lines.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chọn hàng cần trả"));

        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi trả hàng.
        var order = await dbContext.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        if (order.Status == PosSaleOrderStatus.Cancelled)
            return BadRequest(AppResponse<object>.Fail("Đơn đã hủy"));
        if (order.Status != PosSaleOrderStatus.Completed)
            return BadRequest(AppResponse<object>.Fail("Chỉ trả hàng trên đơn đã hoàn thành"));
        if (await PosCancelReasonPolicy.RequireReasonAsync(dbContext, storeId, dto.Reason, "trả hàng") is { } needReason)
            return BadRequest(AppResponse<object>.Fail(needReason));

        // «Đã trả» theo từng dòng hóa đơn (đơn vị bán) — sổ trả hàng, đủ mọi loại hàng
        // (hàng hóa, dịch vụ, combo, món định lượng); phiếu cũ suy từ thẻ kho.
        var orderLines = order.Lines.Where(l => l.Deleted == null).OrderBy(l => l.CreatedAt).ToList();
        var returnedByLine = await PosSaleReturnLedger.ReturnedQtyByLineAsync(dbContext, storeId, [id]);
        var refundFactor = PosSaleReturnLedger.RefundFactor(order, orderLines);
        var unitRates = await PosSaleStockHelper.LoadUnitConversionRatesAsync(dbContext, orderLines.Select(l => l.UnitId));

        var productIds = dto.Lines.Select(l => l.ProductId).Distinct().ToList();
        // Hàng đã xóa khỏi danh mục sau khi bán vẫn trả được (khách mang hàng lại) — chỉ hàng có trên đơn này.
        var orderProductIds = orderLines.Select(l => l.ProductId).ToHashSet();
        var products = await dbContext.PosProducts.IgnoreQueryFilters()
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId
                && (p.Deleted == null || orderProductIds.Contains(p.Id)))
            .ToDictionaryAsync(p => p.Id);

        var variantIds = dto.Lines.Where(l => l.VariantId.HasValue)
            .Select(l => l.VariantId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await dbContext.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        var comboProductIds = products.Values
            .Where(p => p.ProductType == PosProductType.Combo)
            .Select(p => p.Id).ToList();
        var comboLinesMap = comboProductIds.Count == 0
            ? new Dictionary<Guid, List<PosProductComboLine>>()
            : await dbContext.PosProductComboLines.AsNoTracking()
                .Where(c => comboProductIds.Contains(c.ComboProductId) && c.Deleted == null)
                .GroupBy(c => c.ComboProductId)
                .ToDictionaryAsync(g => g.Key, g => g.ToList());

        // Định lượng của món bán lẻ + của thành phần combo (combo «trà sữa + bánh»: trà sữa trừ NVL khi bán).
        var recipeParentIds = products.Values
            .Where(p => p.ProductType != PosProductType.Combo)
            .Select(p => p.Id)
            .Concat(comboLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId)))
            .Distinct().ToList();
        var recipeLinesMap = recipeParentIds.Count == 0
            ? new Dictionary<Guid, List<PosProductRecipeLine>>()
            : await dbContext.PosProductRecipeLines.AsNoTracking()
                .Where(c => recipeParentIds.Contains(c.ParentProductId) && c.Deleted == null)
                .GroupBy(c => c.ParentProductId)
                .ToDictionaryAsync(g => g.Key, g => g.ToList());

        var comboComponentIds = comboLinesMap.Values
            .SelectMany(v => v.Select(x => x.ComponentProductId))
            .Concat(recipeLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId)))
            .Distinct()
            .Where(cid => !products.ContainsKey(cid)).ToList();
        if (comboComponentIds.Count > 0)
        {
            var extra = await dbContext.PosProducts.AsTracking()
                .Where(p => comboComponentIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ToListAsync();
            foreach (var p in extra) products[p.Id] = p;
        }

        // Phân bổ SL trả vào các dòng cùng hàng (đơn có thể có 2 dòng cùng món, giá khác nhau).
        var allocations = new List<(PosSaleOrderLine Line, decimal Qty)>();
        var allocatedByLine = new Dictionary<Guid, decimal>();
        foreach (var line in dto.Lines)
        {
            if (line.Qty <= 0)
                return BadRequest(AppResponse<object>.Fail("Số lượng trả phải > 0"));
            if (!products.TryGetValue(line.ProductId, out var p))
                return BadRequest(AppResponse<object>.Fail("Hàng hóa không hợp lệ"));
            if (line.VariantId.HasValue &&
                (!variants.TryGetValue(line.VariantId.Value, out var variant) || variant.ProductId != p.Id))
                return BadRequest(AppResponse<object>.Fail("Biến thể không hợp lệ"));

            var candidates = orderLines.Where(l => l.ProductId == line.ProductId && l.VariantId == line.VariantId).ToList();
            if (line.SaleOrderLineId.HasValue)
            {
                // Trả đúng dòng app chọn (đúng ĐVT / giá của dòng) — không chia sang dòng khác cùng hàng.
                candidates = candidates.Where(l => l.Id == line.SaleOrderLineId.Value).ToList();
                if (candidates.Count == 0)
                    return BadRequest(AppResponse<object>.Fail($"Dòng hàng không thuộc đơn: {p.Name}"));
            }
            if (candidates.Count == 0)
                return BadRequest(AppResponse<object>.Fail($"Hàng không có trong đơn: {p.Name}"));

            decimal Room(PosSaleOrderLine l) =>
                l.Qty - returnedByLine.GetValueOrDefault(l.Id) - allocatedByLine.GetValueOrDefault(l.Id);
            var sold = candidates.Sum(l => l.Qty);
            var available = candidates.Sum(Room);
            if (line.Qty > available + 0.0001m)
                return BadRequest(AppResponse<object>.Fail(
                    $"Trả vượt số đã bán: {candidates[0].ProductName} (đã bán {sold:0.##}, đã trả {sold - available - candidates.Sum(l => allocatedByLine.GetValueOrDefault(l.Id)):0.##})"));

            var remaining = line.Qty;
            foreach (var l in candidates)
            {
                if (remaining <= 0) break;
                var take = Math.Min(Room(l), remaining);
                if (take <= 0) continue;
                allocations.Add((l, take));
                allocatedByLine[l.Id] = allocatedByLine.GetValueOrDefault(l.Id) + take;
                remaining -= take;
            }
        }

        // Trả dòng gói buổi: kiểm khách chưa dùng vào phần buổi đang trả (thu hồi trong transaction bên dưới).
        var returnedProducts = allocations.Select(a => (a.Line.ProductId, a.Qty)).ToList();
        var packErr = await PosSellIndustryController.RevokeSessionPacksOnReturnAsync(
            dbContext, storeId, order.Id, returnedProducts, CurrentUserEmail, apply: false);
        if (packErr != null)
            return BadRequest(AppResponse<object>.Fail(packErr));

        // Số phiếu trả không trùng phiếu trả khác của CÙNG đơn: mọi sổ (tiền hoàn, dòng trả, hủy phiếu, gói buổi) khóa
        // theo (đơn, số phiếu) — trùng (≈ 1/9.000 mỗi cặp phiếu cùng ngày) thì phiếu sau mất phiếu chi hoàn, hủy một
        // phiếu hủy luôn cả hai.
        var returnNo = PosStockDocumentNo.NewReturn();
        for (var attempt = 0; attempt < 20; attempt++)
        {
            var candidate = returnNo;
            var taken = await dbContext.PosSaleReturnLines.AsNoTracking().IgnoreQueryFilters()
                            .AnyAsync(r => r.StoreId == storeId && r.SaleOrderId == id && r.ReturnNo == candidate)
                        || await dbContext.PosStockTransactions.AsNoTracking().IgnoreQueryFilters()
                            .AnyAsync(t => t.StoreId == storeId && t.SaleOrderId == id && t.ReferenceNo == candidate);
            if (!taken) break;
            returnNo = PosStockDocumentNo.NewReturn();
        }
        var refundMethod = string.IsNullOrWhiteSpace(dto.RefundPaymentMethod)
            ? DefaultRefundMethod(order.PaymentMethod)
            : dto.RefundPaymentMethod.Trim();
        decimal refundTotal = 0;
        decimal debtOffset = 0, cashRefund = 0;
        var newReturnLines = new List<PosSaleReturnLine>();
        var touchedProducts = new HashSet<Guid>();
        var warrantyReturns = new List<(Guid ProductId, Guid? VariantId, decimal Qty)>();

        await using var tx = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
        try
        {
        // Khóa dòng đơn (lệnh đầu tiên của transaction) rồi đọc lại đơn: trước đây đơn đọc TRƯỚC transaction, không kiểm
        // lại trạng thái → hủy đơn + trả hàng cùng lúc đều qua (hoàn tiền 2 lần, cộng kho 2 lần); 2 lệnh trả 2 dòng dịch
        // vụ cùng lúc ghi đè Total / PaidAmount của nhau. Lệnh kia đã ghi đơn sau ảnh chụp này → PostgreSQL báo lỗi tuần
        // tự → trả 409 «bấm trả lại».
        await PosFloorOpGuard.LockOrderRowsAsync(dbContext, [id]);
        await dbContext.Entry(order).ReloadAsync();
        // Gửi lại cùng mã yêu cầu (mất phản hồi, API vừa khởi động lại): phiếu trả đã ghi → trả lại kết quả cũ, không ghi
        // phiếu thứ hai (trả 1/3 món 30.000 thành hoàn 60.000, cộng kho 2 lần).
        var clientRid = dto.ClientRequestId?.Trim();
        if (!string.IsNullOrEmpty(clientRid) && clientRid.Length <= 80)
        {
            var prior = await dbContext.PosSaleReturnLines.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.SaleOrderId == id && r.ClientRequestId == clientRid && r.Deleted == null)
                .Select(r => new { r.ReturnNo, r.RefundAmount })
                .ToListAsync();
            if (prior.Count > 0)
            {
                await tx.RollbackAsync();
                var priorTotal = prior.Sum(r => r.RefundAmount);
                return Ok(AppResponse<object>.Success(new
                {
                    returnNo = prior[0].ReturnNo,
                    refundTotal = priorTotal,
                    debtOffset = 0m,
                    cashRefund = priorTotal,
                    replayed = true,
                    orderId = order.Id,
                    orderNo = order.OrderNo,
                    newTotal = order.Total,
                    returnedAmount = (await GetReturnedAmountsAsync(storeId, [order.Id])).GetValueOrDefault(order.Id),
                    order = await MapOrderAsync(storeId, order),
                }));
            }
        }
        if (order.Deleted != null || order.Status != PosSaleOrderStatus.Completed)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<object>.Fail(order.Status == PosSaleOrderStatus.Cancelled
                ? "Đơn vừa bị hủy ở lệnh khác"
                : "Chỉ trả hàng trên đơn đã hoàn thành"));
        }
        // Số đã trả đọc lại TRONG transaction: lệnh trả khác vừa xong (bấm 2 lần) sau lần đọc phía trên → dòng dịch vụ
        // (không đụng tồn kho nên không vướng xmin) bị trả 2 lần, ghi 2 phiếu chi.
        var returnedNow = await PosSaleReturnLedger.ReturnedQtyByLineAsync(dbContext, storeId, [id]);
        foreach (var (saleLine, qty) in allocations.GroupBy(a => a.Line).Select(g => (g.Key, g.Sum(x => x.Qty))))
        {
            if (returnedNow.GetValueOrDefault(saleLine.Id) + qty > saleLine.Qty + 0.0001m)
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<object>.Fail(
                    $"«{saleLine.ProductName}» vừa được trả ở lệnh khác — tải lại đơn rồi thử lại"));
            }
        }
        // Giá vốn dịch vụ đã ghi lúc bán (đơn cũ chưa ghi → giá vốn hiện tại, cùng cách báo cáo ước tính).
        var serviceUnitCost = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId && t.Deleted == null &&
                        t.TransactionType == PosStockTransactionType.Sale && t.Note == PosSaleStockHelper.ServiceCostNote)
            .GroupBy(t => t.ProductId)
            .Select(g => new { ProductId = g.Key, Unit = g.Max(x => x.UnitCost ?? 0) })
            .ToDictionaryAsync(x => x.ProductId, x => x.Unit);

        // Thành phần combo / NVL định lượng đã trừ lúc bán (thẻ kho Sale «Bán combo: X» / «Định lượng: X» của đơn).
        // Trước đây trả combo / món định lượng hoàn kho theo công thức HIỆN TẠI → chủ sửa combo / định lượng sau khi bán
        // thì hoàn sai (cộng NVL chưa từng trừ, bỏ sót NVL đã trừ) → giờ hoàn đúng phần đã trừ, theo tỷ lệ SL trả / SL bán.
        const string comboSalePrefix = "Bán combo: ", recipeSalePrefix = "Định lượng: ";
        var soldPartRows = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.Sale && t.QtyChange < 0 && t.Note != null &&
                        (t.Note.StartsWith(comboSalePrefix) || t.Note.StartsWith(recipeSalePrefix)))
            .GroupBy(t => new { t.Note, t.ProductId })
            .Select(g => new { Note = g.Key.Note!, g.Key.ProductId, Qty = g.Sum(x => -x.QtyChange) })
            .ToListAsync();
        var soldPartMissing = soldPartRows.Select(r => r.ProductId).Distinct()
            .Where(pid => !products.ContainsKey(pid)).ToList();
        if (soldPartMissing.Count > 0)
        {
            foreach (var extraPart in await dbContext.PosProducts.AsTracking()
                         .Where(x => soldPartMissing.Contains(x.Id) && x.StoreId == storeId && x.Deleted == null)
                         .ToListAsync())
                products[extraPart.Id] = extraPart;
        }
        var orderToppingPicks = orderLines.SelectMany(l => PosSaleStockHelper.ParseToppingPicks(l.ToppingsJson)).ToList();
        // null = không tách được thẻ kho lúc bán (đơn cũ, món đổi tên, trùng tên món / topping khác trong đơn, món bán
        // nhiều size / ĐVT trong cùng đơn) → giữ cách cũ (công thức hiện tại).
        (List<(Guid ProductId, decimal Qty)> Parts, bool IsCombo)? SoldParts(PosProduct p, PosSaleOrderLine saleLine, decimal qty)
        {
            var sameProduct = orderLines.Where(l => l.ProductId == p.Id).ToList();
            if (sameProduct.Any(l => l.VariantId != saleLine.VariantId || l.UnitId != saleLine.UnitId)) return null;
            var soldQty = sameProduct.Sum(l => l.Qty);
            if (soldQty <= 0 || orderToppingPicks.Any(t => t.ProductId == p.Id)) return null;
            foreach (var name in new[] { p.Name, saleLine.ProductName }.Where(n => !string.IsNullOrWhiteSpace(n)).Distinct())
            {
                if (orderLines.Any(l => l.ProductId != p.Id &&
                                        (l.ProductName == name || (products.TryGetValue(l.ProductId, out var op) && op.Name == name)))
                    || orderToppingPicks.Any(t => t.Name == name))
                    return null;
                foreach (var (prefix, isCombo) in new[] { (comboSalePrefix, true), (recipeSalePrefix, false) })
                {
                    // Combo có thành phần theo định lượng ghi «Bán combo: X — định lượng Y» trên thẻ kho NVL.
                    var rows = soldPartRows.Where(r => r.Note == prefix + name
                        || (isCombo && r.Note.StartsWith(prefix + name + " — định lượng "))).ToList();
                    if (rows.Count > 0)
                        return (rows.Select(r => (r.ProductId, r.Qty * qty / soldQty)).ToList(), isCombo);
                }
            }
            return null;
        }

        // Tiền đã hoàn theo từng dòng (sổ trả hàng) — lần trả làm dòng về hết hoàn đúng phần còn lại của dòng.
        var ledgerByLine = (await dbContext.PosSaleReturnLines.AsNoTracking()
                .Where(r => r.SaleOrderId == order.Id && r.StoreId == storeId && r.Deleted == null && !r.IsVoided)
                .GroupBy(r => r.SaleOrderLineId)
                .Select(g => new { LineId = g.Key, Qty = g.Sum(x => x.Qty), Refund = g.Sum(x => x.RefundAmount) })
                .ToListAsync())
            .ToDictionary(x => x.LineId, x => (x.Qty, x.Refund));
        var thisReturnQty = new Dictionary<Guid, decimal>();
        var thisReturnRefund = new Dictionary<Guid, decimal>();

        foreach (var (saleLine, qty) in allocations)
        {
            var p = products[saleLine.ProductId];
            PosProductVariant? variant = null;
            if (saleLine.VariantId.HasValue)
                variants.TryGetValue(saleLine.VariantId.Value, out variant);

            var lineRefund = Math.Round(PosSaleReturnLedger.LineUnitRefund(saleLine, refundFactor) * qty, 0,
                MidpointRounding.AwayFromZero);
            // Làm tròn theo từng lần trả cộng dồn vượt tiền dòng (dòng 5.000đ × 3 trả từng cái: 1.667 × 3 = 5.001đ).
            // Lần trả làm dòng về hết: hoàn = tiền dòng (đã phân bổ giảm giá) − đã hoàn trước đó của dòng. Chỉ khi mọi
            // lần trả trước của dòng nằm trong sổ trả hàng (phiếu cũ chỉ có thẻ kho → giữ cách tính cũ).
            var priorLedger = ledgerByLine.GetValueOrDefault(saleLine.Id);
            var priorQty = returnedNow.GetValueOrDefault(saleLine.Id) + thisReturnQty.GetValueOrDefault(saleLine.Id);
            if (priorQty + qty >= saleLine.Qty - 0.0001m
                && Math.Abs(priorLedger.Qty - returnedNow.GetValueOrDefault(saleLine.Id)) < 0.0001m)
            {
                var lineFull = Math.Round(PosSaleReturnLedger.LineUnitRefund(saleLine, refundFactor) * saleLine.Qty, 0,
                    MidpointRounding.AwayFromZero);
                lineRefund = Math.Max(0, lineFull - priorLedger.Refund - thisReturnRefund.GetValueOrDefault(saleLine.Id));
            }
            thisReturnQty[saleLine.Id] = thisReturnQty.GetValueOrDefault(saleLine.Id) + qty;
            thisReturnRefund[saleLine.Id] = thisReturnRefund.GetValueOrDefault(saleLine.Id) + lineRefund;
            // SL cơ bản để cộng kho (bán theo Thùng / Lốc → quy đổi như lúc trừ kho khi bán).
            var baseQty = variant != null ? qty : PosSaleStockHelper.QtyInBase(qty, saleLine.UnitId, unitRates);
            var baseNote = BuildReturnNote(dto.Note, refundMethod, order.OrderNo);
            decimal cost = 0;

            // Định lượng đúng size đã bán (ly L hoàn NVL của ly L).
            var recipeLines = PosSaleStockHelper.RecipeFor(recipeLinesMap, p.Id, saleLine.VariantId, saleLine.UnitId);
            if (SoldParts(p, saleLine, qty) is { } soldParts)
            {
                var partNote = $"{baseNote} — {(soldParts.IsCombo ? PosSaleReturnLedger.ComboReturnMarker : PosSaleReturnLedger.RecipeReturnMarker)} {p.Name}";
                var first = true;
                foreach (var (partId, partQty) in soldParts.Parts)
                {
                    if (!products.TryGetValue(partId, out var comp)) continue;
                    cost += await PosSaleStockHelper.ApplyComboReturnComponentAsync(
                        dbContext, storeId, order, comp, partQty, first ? lineRefund : 0,
                        returnNo, partNote, CurrentUserEmail);
                    first = false;
                }
            }
            else if (recipeLines.Count > 0)
            {
                var recipeNote = $"{baseNote} — {PosSaleReturnLedger.RecipeReturnMarker} {p.Name}";
                var first = true;
                foreach (var cl in recipeLines)
                {
                    if (!products.TryGetValue(cl.ComponentProductId, out var comp)) continue;
                    // Tiền hoàn chỉ ghi trên thẻ kho của thành phần đầu tiên (không nhân theo số thành phần).
                    cost += await PosSaleStockHelper.ApplyComboReturnComponentAsync(
                        dbContext, storeId, order, comp, cl.Qty * (cl.UnitId != null ? qty : baseQty), first ? lineRefund : 0,
                        returnNo, recipeNote, CurrentUserEmail);
                    first = false;
                }
            }
            else if (p.ProductType == PosProductType.Service)
            {
                var unitCost = serviceUnitCost.TryGetValue(p.Id, out var unit) ? unit : p.CostPrice;
                cost = qty * unitCost;
                // Dòng thẻ kho SL 0 — để phiếu trả chỉ có dịch vụ vẫn hiện trong danh sách / hủy được.
                dbContext.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = p.Id,
                    TransactionType = PosStockTransactionType.Return,
                    QtyChange = 0,
                    QtyAfter = p.OnHandQty,
                    UnitCost = unitCost,
                    LineAmount = lineRefund,
                    ReferenceNo = returnNo,
                    SaleOrderId = order.Id,
                    Note = baseNote,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                });
                warrantyReturns.Add((saleLine.ProductId, saleLine.VariantId, qty));
            }
            else if (p.ProductType == PosProductType.Combo &&
                     comboLinesMap.TryGetValue(p.Id, out var comboLines))
            {
                var comboNote = $"{baseNote} — {PosSaleReturnLedger.ComboReturnMarker} {p.Name}";
                var first = true;
                foreach (var cl in comboLines)
                {
                    if (!products.TryGetValue(cl.ComponentProductId, out var comp)) continue;
                    // Thành phần theo định lượng: lúc bán trừ NVL → hoàn NVL (như ApplySaleStockAsync).
                    var compRecipe = PosSaleStockHelper.ComboComponentRecipe(recipeLinesMap, comp);
                    if (compRecipe.Count > 0)
                    {
                        foreach (var rl in compRecipe)
                        {
                            if (!products.TryGetValue(rl.ComponentProductId, out var nvl)) continue;
                            cost += await PosSaleStockHelper.ApplyComboReturnComponentAsync(
                                dbContext, storeId, order, nvl, rl.Qty * cl.Qty * baseQty, first ? lineRefund : 0,
                                returnNo, comboNote, CurrentUserEmail);
                            first = false;
                        }
                        continue;
                    }
                    if (!comp.TracksOwnStock()) continue;
                    cost += await PosSaleStockHelper.ApplyComboReturnComponentAsync(
                        dbContext, storeId, order, comp, cl.Qty * baseQty, first ? lineRefund : 0,
                        returnNo, comboNote, CurrentUserEmail);
                    first = false;
                }
                if (p.ComboTrackStock)
                {
                    cost += await PosSaleStockHelper.ApplyComboReturnComponentAsync(
                        dbContext, storeId, order, p, baseQty, first ? lineRefund : 0,
                        returnNo, comboNote, CurrentUserEmail);
                }
            }
            else if (p.SkipsOwnSaleStock())
            {
                // Topping tắt «Quản lý tồn kho» bán thành dòng riêng: lúc bán không trừ kho → trả không cộng kho (trước
                // đây cộng tồn ảo). Dòng thẻ kho SL 0 để phiếu trả vẫn hiện / hủy được.
                dbContext.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = p.Id,
                    TransactionType = PosStockTransactionType.Return,
                    QtyChange = 0,
                    QtyAfter = p.OnHandQty,
                    UnitCost = 0,
                    LineAmount = lineRefund,
                    ReferenceNo = returnNo,
                    SaleOrderId = order.Id,
                    Note = baseNote,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                });
            }
            else
            {
                cost = await PosSaleStockHelper.ApplySaleReturnLineAsync(
                    dbContext, storeId, order, p, variant, baseQty, lineRefund,
                    returnNo, baseNote, CurrentUserEmail, touchedProducts);
                warrantyReturns.Add((saleLine.ProductId, saleLine.VariantId, qty));
            }

            // Topping gắn món: cộng lại kho theo SL trả; giá vốn từng topping ghi riêng cho báo cáo lãi theo hàng.
            var toppingCost = new Dictionary<Guid, decimal>();
            cost += await PosSaleStockHelper.ApplyToppingReturnAsync(
                dbContext, storeId, order, saleLine, qty, returnNo, baseNote, CurrentUserEmail, toppingCost);

            var returnLine = new PosSaleReturnLine
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                SaleOrderId = order.Id,
                SaleOrderLineId = saleLine.Id,
                ReturnNo = returnNo,
                ProductId = saleLine.ProductId,
                VariantId = saleLine.VariantId,
                Qty = qty,
                RefundAmount = lineRefund,
                CostAmount = cost,
                ToppingCostJson = PosSaleReturnLedger.SerializeToppingCost(toppingCost),
                ClientRequestId = string.IsNullOrEmpty(clientRid) || clientRid.Length > 80 ? null : clientRid,
                IsActive = true,
                CreatedBy = CurrentUserEmail,
            };
            dbContext.PosSaleReturnLines.Add(returnLine);
            newReturnLines.Add(returnLine);
            refundTotal += lineRefund;
        }

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(dbContext, products[pid]);

        var totalBeforeRefund = order.Total;
        var balanceBefore = Math.Max(0, order.PayableTotal - order.PaidAmount);
        // VAT cộng thêm vào phải trả (PayableTotal) → trả hàng bỏ phần VAT tương ứng thì khách cũng được hoàn /
        // trừ nợ phần đó; trước đây chỉ tính tiền hàng nên đơn về 0 mà khách còn nợ VAT (hoặc mất VAT đã trả).
        decimal vatReturned = 0;
        if (order.VatAmount > 0 && totalBeforeRefund > 0)
        {
            var vatRatio = Math.Min(1m, refundTotal / totalBeforeRefund);
            var vatAfter = Math.Max(0, Math.Round(order.VatAmount * (1m - vatRatio), 0, MidpointRounding.AwayFromZero));
            vatReturned = order.VatAmount - vatAfter;
            order.VatAmount = vatAfter;
            // Ghi VAT hoàn theo dòng (chia theo tiền hoàn, dòng cuối nhận phần lẻ) để hủy phiếu trả cộng lại đúng.
            var left = vatReturned;
            for (var k = 0; k < newReturnLines.Count; k++)
            {
                var rl = newReturnLines[k];
                var share = k == newReturnLines.Count - 1 || refundTotal <= 0
                    ? left
                    : Math.Round(vatReturned * rl.RefundAmount / refundTotal, 0, MidpointRounding.AwayFromZero);
                share = Math.Min(share, left);
                rl.VatRefund = share;
                left -= share;
            }
        }
        // Phụ thu dịch vụ (phí phục vụ 5%…) tính theo tiền hàng như VAT → trả hàng hoàn phần phụ thu tương ứng;
        // trước đây giữ nguyên: trả hết đơn 1.000.000 + phụ thu 50.000 thì 50.000 vẫn thu / vẫn nợ.
        decimal surchargeReturned = 0;
        if (order.SurchargeAmount > 0 && totalBeforeRefund > 0)
        {
            var ratio = Math.Min(1m, refundTotal / totalBeforeRefund);
            var after = Math.Max(0, Math.Round(order.SurchargeAmount * (1m - ratio), 0, MidpointRounding.AwayFromZero));
            surchargeReturned = order.SurchargeAmount - after;
            order.SurchargeAmount = after;
            var left = surchargeReturned;
            for (var k = 0; k < newReturnLines.Count; k++)
            {
                var rl = newReturnLines[k];
                var share = k == newReturnLines.Count - 1 || refundTotal <= 0
                    ? left
                    : Math.Round(surchargeReturned * rl.RefundAmount / refundTotal, 0, MidpointRounding.AwayFromZero);
                share = Math.Min(share, left);
                rl.SurchargeRefund = share;
                left -= share;
            }
        }
        var refundGross = refundTotal + vatReturned + surchargeReturned;
        // Đơn còn nợ: tiền hàng trả trừ vào phần còn nợ của chính đơn trước, phần dư mới hoàn tiền.
        // Trước đây vừa ghi phiếu chi đủ số hoàn vừa trừ nợ khách (kể cả đơn đã trả đủ) → khách lợi gấp đôi.
        debtOffset = Math.Min(refundGross, balanceBefore);
        cashRefund = refundGross - debtOffset;
        // Hoàn tiền mặt từ két cần ca thu ngân đang mở (như thanh toán) — xem DenyCashRefundWithoutShiftAsync.
        if (cashRefund > 0
            && PosFinanceSyncHelper.ParsePaymentMethod(refundMethod) == PaymentMethodType.Cash
            && await DenyCashRefundWithoutShiftAsync(order.BranchId) is { } shiftErr)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<object>.Fail(shiftErr));
        }
        order.Total = Math.Max(0, order.Total - refundTotal);
        order.PaidAmount = Math.Max(0, order.PaidAmount - cashRefund);
        order.SubTotal = Math.Max(0, order.SubTotal - refundTotal);
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = CurrentUserEmail;

        await PosSaleStockHelper.UpdateCustomerOnReturnAsync(dbContext, storeId, order, refundTotal, debtOffset);
        await PosCustomerFinanceHelper.AdjustPointsOnReturnAsync(
            dbContext, storeId, order, refundTotal, totalBeforeRefund, CurrentUserEmail, returnNo);
        await PosFinanceSyncHelper.SyncCustomerReturnAsync(
            dbContext, order, returnNo, cashRefund, refundMethod, CurrentUserId);
        var serialsByKey = new Dictionary<(Guid ProductId, Guid? VariantId), List<string>>();
        foreach (var rl in dto.Lines.Where(l => l.SerialNumbers is { Count: > 0 }))
        {
            if (!serialsByKey.TryGetValue((rl.ProductId, rl.VariantId), out var bucket))
                serialsByKey[(rl.ProductId, rl.VariantId)] = bucket = [];
            bucket.AddRange(rl.SerialNumbers!);
        }
        var warrantyErr = await PosSaleWarrantyHelper.MarkReturnedAsync(
            dbContext, storeId, order.Id, warrantyReturns, serialsByKey, CurrentUserEmail);
        if (warrantyErr != null)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<object>.Fail(warrantyErr));
        }
        packErr = await PosSellIndustryController.RevokeSessionPacksOnReturnAsync(
            dbContext, storeId, order.Id, returnedProducts, CurrentUserEmail, apply: true, returnNo: returnNo);
        if (packErr != null)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<object>.Fail(packErr));
        }

        // Trả hết đơn = như hủy đơn → trả lại lượt dùng voucher (trước đây chỉ hủy đơn mới trả, trả hết thì voucher
        // giới hạn lượt bị mất một lượt). Ghi dấu vào nhật ký phiếu trả để hủy phiếu trả cộng lại đúng một lần.
        var detailNote = string.IsNullOrWhiteSpace(dto.DetailNote) ? dto.Note?.Trim() : dto.DetailNote.Trim();
        if (order.VoucherId.HasValue
            && orderLines.Where(l => l.Qty > 0).All(l =>
                returnedNow.GetValueOrDefault(l.Id) + thisReturnQty.GetValueOrDefault(l.Id) >= l.Qty - 0.0001m))
        {
            var vch = await dbContext.PosVouchers.AsTracking()
                .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId);
            if (vch != null && vch.UsedCount > 0)
            {
                vch.UsedCount -= 1;
                vch.UpdatedAt = DateTime.UtcNow;
                var tag = VoucherReleaseNote(returnNo);
                // Dấu đặt đầu ghi chú (nhật ký cắt ở 500 ký tự).
                detailNote = string.IsNullOrWhiteSpace(detailNote) ? tag : $"{tag} · {detailNote}";
            }
        }

        PosCancelAuditHelper.Add(dbContext, new PosCancelReturnAudit
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ActionType = PosCancelAuditHelper.SaleReturn,
            Reason = dto.Reason?.Trim(),
            DetailNote = detailNote,
            AfterProvisionalBill = true, // trả hàng luôn trên đơn đã hoàn thành
            SaleOrderId = order.Id,
            OrderNo = order.OrderNo,
            ResourceSessionId = order.ResourceSessionId,
            ServiceResourceId = order.ServiceResourceId,
            ProductName = PosCancelAuditHelper.ProductSummary(
                dto.Lines.Select(l => products.TryGetValue(l.ProductId, out var p) ? p.Name : "").ToList()),
            Qty = dto.Lines.Sum(l => l.Qty),
            Amount = refundTotal,
            OccurredAt = DateTime.UtcNow,
            Actor = CurrentUserEmail,
            DeviceName = dto.DeviceName?.Trim(),
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = CurrentUserEmail,
        });

        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();
        }
        catch (Exception ex) when (IsSerializationFailure(ex))
        {
            await tx.RollbackAsync();
            return Conflict(AppResponse<object>.Fail(
                "Xung đột dữ liệu khi trả hàng — vui lòng bấm trả lại"));
        }
        catch
        {
            await tx.RollbackAsync();
            throw;
        }

        return Ok(AppResponse<object>.Success(new
        {
            returnNo,
            refundTotal,
            debtOffset,
            cashRefund,
            refundPaymentMethod = refundMethod,
            orderId = order.Id,
            orderNo = order.OrderNo,
            newTotal = order.Total,
            returnedAmount = (await GetReturnedAmountsAsync(storeId, [order.Id])).GetValueOrDefault(order.Id),
            order = await MapOrderAsync(storeId, order),
        }));
    }

    [HttpPost("{id:guid}/returns/cancel")]
    [StoreWriteQueue]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("returnCancelled", "order")]
    [RequireModulePermission("PosSaleReturns", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> CancelReturn(Guid id, [FromBody] CancelSaleReturnDto dto)
    {
        var storeId = RequiredStoreId;
        if (string.IsNullOrWhiteSpace(dto.ReturnNo))
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Thiếu mã phiếu trả"));

        var returnNo = dto.ReturnNo.Trim();
        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi hủy trả.
        var order = await dbContext.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
        if (order.Status == PosSaleOrderStatus.Cancelled)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn đã hủy"));
        if (order.Status != PosSaleOrderStatus.Completed)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Chỉ hủy trả trên đơn đã hoàn thành"));

        await using var tx = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
        try
        {
        // Khóa dòng đơn + đọc lại như trả hàng / hủy đơn: đơn đọc trước transaction có thể đã bị hủy / đổi tiền bởi lệnh
        // khác → ghi đè Total / PaidAmount cũ.
        await PosFloorOpGuard.LockOrderRowsAsync(dbContext, [id]);
        await dbContext.Entry(order).ReloadAsync();
        if (order.Deleted != null || order.Status != PosSaleOrderStatus.Completed)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<SaleOrderDto>.Fail(order.Status == PosSaleOrderStatus.Cancelled
                ? "Đơn đã hủy"
                : "Chỉ hủy trả trên đơn đã hoàn thành"));
        }
        // Phiếu trả này đã trả lại lượt voucher (trả hết đơn) → hủy phiếu thì đơn lại dùng voucher: cộng lại một lượt.
        if (order.VoucherId.HasValue)
        {
            var releaseTag = VoucherReleaseNote(returnNo);
            var released = await dbContext.PosCancelReturnAudits.AsNoTracking().AnyAsync(a =>
                a.StoreId == storeId && a.SaleOrderId == order.Id && a.ActionType == PosCancelAuditHelper.SaleReturn
                && a.DetailNote != null && a.DetailNote.StartsWith(releaseTag));
            if (released)
            {
                var vch = await dbContext.PosVouchers.AsTracking()
                    .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId);
                if (vch != null)
                {
                    vch.UsedCount += 1;
                    vch.UpdatedAt = DateTime.UtcNow;
                }
            }
        }
        // VAT đã hoàn ghi theo dòng trả (phiếu mới) — đọc trước khi dòng bị đánh dấu hủy.
        var vatRefunded = await dbContext.PosSaleReturnLines.AsNoTracking()
            .Where(r => r.SaleOrderId == order.Id && r.StoreId == storeId && r.Deleted == null
                        && r.ReturnNo == returnNo && !r.IsVoided)
            .SumAsync(r => (decimal?)r.VatRefund) ?? 0m;
        var surchargeRefunded = await dbContext.PosSaleReturnLines.AsNoTracking()
            .Where(r => r.SaleOrderId == order.Id && r.StoreId == storeId && r.Deleted == null
                        && r.ReturnNo == returnNo && !r.IsVoided)
            .SumAsync(r => (decimal?)r.SurchargeRefund) ?? 0m;
        var (refundReversed, warrantyLines, err) =
            await PosSaleStockHelper.ReverseCustomerSaleReturnAsync(
                dbContext, storeId, order, returnNo, CurrentUserEmail);
        if (err != null)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<SaleOrderDto>.Fail(err));
        }

        var vatBeforeVoid = order.VatAmount;
        if (vatRefunded > 0)
            order.VatAmount += vatRefunded;   // đúng số đã hoàn, kể cả khi trả hết đơn (VAT đơn đã về 0)
        else if (refundReversed > 0 && order.VatAmount > 0)
        {
            var totalNow = order.Total;
            var totalBeforeVoid = totalNow - refundReversed;
            if (totalBeforeVoid > 0)
            {
                order.VatAmount = Math.Round(
                    order.VatAmount * totalNow / totalBeforeVoid, 0, MidpointRounding.AwayFromZero);
            }
        }

        if (surchargeRefunded > 0) order.SurchargeAmount += surchargeRefunded;
        // Nợ cộng lại gồm cả VAT + phụ thu khôi phục (lúc trả, các phần này cũng đã trừ vào nợ).
        await PosSaleStockHelper.ReverseCustomerOnReturnVoidAsync(
            dbContext, storeId, order, refundReversed,
            refundReversed + (order.VatAmount - vatBeforeVoid) + Math.Max(0, surchargeRefunded));
        await PosCustomerFinanceHelper.RestorePointsOnReturnVoidAsync(
            dbContext, storeId, order, refundReversed, order.Total, CurrentUserEmail, returnNo);
        await PosFinanceSyncHelper.ReverseCustomerReturnAsync(dbContext, order, returnNo, CurrentUserId);
        await PosSellIndustryController.RestoreSessionPacksOnReturnCancelAsync(
            dbContext, storeId, order.Id, returnNo, CurrentUserEmail);
        var unmarkErr = await PosSaleWarrantyHelper.UnmarkReturnedAsync(
            dbContext, storeId, order.Id, warrantyLines, CurrentUserEmail);
        if (unmarkErr != null)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<SaleOrderDto>.Fail(unmarkErr));
        }
        PosCancelAuditHelper.Add(dbContext, new PosCancelReturnAudit
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ActionType = PosCancelAuditHelper.ReturnCancel,
            DetailNote = $"Hủy phiếu trả {returnNo}",
            AfterProvisionalBill = true,
            SaleOrderId = order.Id,
            OrderNo = order.OrderNo,
            ResourceSessionId = order.ResourceSessionId,
            ServiceResourceId = order.ServiceResourceId,
            Amount = refundReversed,
            OccurredAt = DateTime.UtcNow,
            Actor = CurrentUserEmail,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = CurrentUserEmail,
        });
        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();
        }
        catch (Exception ex) when (IsSerializationFailure(ex))
        {
            await tx.RollbackAsync();
            return Conflict(AppResponse<SaleOrderDto>.Fail(
                "Xung đột dữ liệu khi hủy trả — vui lòng bấm lại"));
        }
        catch
        {
            await tx.RollbackAsync();
            throw;
        }

        return Ok(AppResponse<SaleOrderDto>.Success(await MapOrderAsync(storeId, order)));
    }

    /// <summary>
    /// Cửa hàng bật ca thu ngân: hoàn tiền MẶT cho khách (hủy đơn / trả hàng) là lấy tiền từ két → cần ca đang mở.
    /// Như thanh toán: người thao tác có ca mở. Quản lý / chủ không mở ca riêng được hoàn khi chi nhánh của đơn đang
    /// có ca mở — phiếu chi tính vào ca đó (xem <see cref="PosShiftCashHelper"/>). Trước đây không chặn: phiếu chi
    /// không thuộc ca nào, ca đang giữ két báo thừa đúng số tiền đã trả khách.
    /// </summary>
    async Task<string?> DenyCashRefundWithoutShiftAsync(Guid? orderBranchId)
    {
        if (CurrentStoreId is not Guid sid || sid == Guid.Empty) return null;
        var enabled = await dbContext.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == sid && s.Deleted == null)
            .Select(s => s.EnableCashierShift)
            .FirstOrDefaultAsync();
        if (!enabled) return null;
        var userId = CurrentUserId;
        var open = dbContext.PosCashierShifts.AsNoTracking()
            .Where(s => s.StoreId == sid && s.Deleted == null && s.Status == "Open");
        // Ca của chính mình phải cùng chi nhánh với đơn (ca tính phiếu chi theo chi nhánh của ca).
        if (await open.AnyAsync(s => s.OpenedByUserId == userId
                && (s.BranchId == null || orderBranchId == null || s.BranchId == orderBranchId))) return null;
        if ((IsAdmin || IsManager)
            && await open.AnyAsync(s => s.BranchId == null || orderBranchId == null || s.BranchId == orderBranchId))
            return null;
        return "Chưa mở ca thu ngân — hoàn tiền mặt cho khách là lấy tiền từ két: vào Menu ⋮ trên màn bán hàng → Ca thu ngân để mở ca trước khi hủy đơn / trả hàng";
    }

    /// <summary>Dấu trong nhật ký phiếu trả: phiếu trả này đã trả lại lượt voucher của đơn (trả hết đơn).</summary>
    internal static string VoucherReleaseNote(string returnNo) => $"Trả lại lượt voucher (phiếu {returnNo})";

    /// <summary>Hủy đơn có trả lại tiền mặt cho khách không (phiếu thu bán hàng tiền mặt / cọc tiền mặt đã trừ vào đơn).</summary>
    async Task<bool> CancelRefundsCashAsync(Guid storeId, PosSaleOrder order)
    {
        var prefix = $"{PosFinanceSyncHelper.SaleMarker}{order.Id}";
        if (await dbContext.CashTransactions.AsNoTracking().AnyAsync(c =>
                c.StoreId == storeId && c.Deleted == null && c.IsActive && c.Status == CashTransactionStatus.Completed
                && c.Type == CashTransactionType.Income && c.PaymentMethod == PaymentMethodType.Cash
                && c.InternalNote != null && c.InternalNote.StartsWith(prefix)))
            return true;
        var depositMethods = await dbContext.PosResourceReservations.AsNoTracking()
            .Where(r => r.DepositAppliedOrderId == order.Id && r.DepositStatus == PosReservationDepositStatus.Applied
                        && r.DepositPaid > 0)
            .Select(r => r.DepositPaymentMethod)
            .ToListAsync();
        return depositMethods.Any(m => PosFinanceSyncHelper.ParsePaymentMethod(m) == PaymentMethodType.Cash);
    }

    /// <summary>
    /// Hình thức hoàn tiền mặc định khi app không gửi: theo hình thức của đơn, nhưng đơn trả gộp nhiều hình thức
    /// («Tiền mặt + Chuyển khoản») hoặc không rõ / ghi nợ → Tiền mặt (hoàn tại quầy). Trước đây lấy nguyên chuỗi gộp →
    /// nhận ra «chuyển khoản» → phiếu chi rút tài khoản ngân hàng, két không giảm dù thu ngân đưa tiền mặt.
    /// </summary>
    internal static string DefaultRefundMethod(string? orderMethod)
    {
        if (string.IsNullOrWhiteSpace(orderMethod) || IsSplitPaymentMethod(orderMethod) || orderMethod.Contains('+'))
            return "Tiền mặt";
        var m = orderMethod.Trim();
        var lower = m.ToLowerInvariant();
        if (lower.Contains("nợ") || lower.Contains("debt") || lower.Contains("credit")
            || lower.Contains("điểm") || lower.Contains("voucher") || lower is "khác" or "khac" or "other")
            return "Tiền mặt";
        return m;
    }

    private static string BuildReturnNote(string? note, string paymentMethod, string orderNo)
    {
        var pm = $"[HT:{paymentMethod}]";
        var body = note?.Trim();
        if (string.IsNullOrEmpty(body))
            return $"{pm} Trả hàng đơn {orderNo}";
        return $"{pm} {body}";
    }

    private static void ParseReturnNote(string? note, out string? paymentMethod, out string? cleanNote)
    {
        paymentMethod = null;
        cleanNote = note?.Trim();
        if (string.IsNullOrEmpty(cleanNote)) return;

        const string prefix = "[HT:";
        if (!cleanNote.StartsWith(prefix, StringComparison.Ordinal)) return;

        var end = cleanNote.IndexOf(']', prefix.Length);
        if (end <= prefix.Length) return;

        paymentMethod = cleanNote[prefix.Length..end].Trim();
        cleanNote = cleanNote[(end + 1)..].Trim();
        if (cleanNote.StartsWith("Trả hàng đơn ", StringComparison.Ordinal))
            cleanNote = null;
    }

    /// <summary>Tiền hoàn từng phiếu (sổ trả hàng, kể cả phiếu đã hủy — để hiển thị số tiền gốc).</summary>
    private async Task<Dictionary<(Guid OrderId, string ReturnNo), decimal>> ReturnSlipAmountsAsync(
        Guid storeId, List<Guid> orderIds)
    {
        if (orderIds.Count == 0) return new();
        var rows = await dbContext.PosSaleReturnLines.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null && orderIds.Contains(r.SaleOrderId))
            .GroupBy(r => new { r.SaleOrderId, r.ReturnNo })
            .Select(g => new { g.Key.SaleOrderId, g.Key.ReturnNo, Amount = g.Sum(x => x.RefundAmount) })
            .ToListAsync();
        return rows.ToDictionary(x => (x.SaleOrderId, x.ReturnNo), x => x.Amount);
    }

    /// <summary>Tiền đã hoàn theo đơn (sổ trả hàng; phiếu cũ suy từ thẻ kho, combo không cộng trùng).</summary>
    private async Task<Dictionary<Guid, decimal>> GetReturnedAmountsAsync(Guid storeId, List<Guid> orderIds) =>
        (await PosSaleReturnLedger.ReturnedByOrderAsync(dbContext, storeId, orderIds))
            .ToDictionary(x => x.Key, x => x.Value.Refund);

    /// <summary>Đã trả theo (hàng, biến thể) của đơn — đơn vị bán, mọi loại hàng (kể cả dịch vụ / combo).</summary>
    private async Task<Dictionary<(Guid ProductId, Guid? VariantId), decimal>> GetReturnedQtyByLineAsync(
        Guid storeId, Guid orderId) =>
        (await GetReturnedQtyByOrdersAsync(storeId, [orderId])).GetValueOrDefault(orderId) ?? new();

    private async Task<Dictionary<Guid, Dictionary<(Guid ProductId, Guid? VariantId), decimal>>>
        GetReturnedQtyByOrdersAsync(Guid storeId, List<Guid> orderIds)
    {
        var byLine = await PosSaleReturnLedger.ReturnedQtyByLineAsync(dbContext, storeId, orderIds);
        if (byLine.Count == 0)
            return new Dictionary<Guid, Dictionary<(Guid ProductId, Guid? VariantId), decimal>>();
        var lineIds = byLine.Keys.ToList();
        var lines = await dbContext.PosSaleOrderLines.AsNoTracking()
            .Where(l => lineIds.Contains(l.Id))
            .Select(l => new { l.Id, l.SaleOrderId, l.ProductId, l.VariantId })
            .ToListAsync();
        return lines.GroupBy(l => l.SaleOrderId)
            .ToDictionary(
                g => g.Key,
                g => g.GroupBy(l => (l.ProductId, l.VariantId))
                    .ToDictionary(gg => gg.Key, gg => gg.Sum(l => byLine.GetValueOrDefault(l.Id))));
    }

    /// <summary>
    /// Lấy AttributeJson (chứa hệ số quy đổi ĐVT) của các VariantId xuất hiện trong danh sách giao
    /// dịch — dùng để quy đổi QtyChange (lưu ở đơn vị cơ bản) trở lại đơn vị bán khi tính "đã trả".
    /// </summary>
    private async Task<Dictionary<Guid, string?>> GetVariantAttributeJsonMapAsync(IEnumerable<Guid> variantIds)
    {
        var ids = variantIds.Distinct().ToList();
        if (ids.Count == 0) return new Dictionary<Guid, string?>();
        return await dbContext.PosProductVariants.AsNoTracking()
            .IgnoreQueryFilters()
            .Where(v => ids.Contains(v.Id))
            .ToDictionaryAsync(v => v.Id, v => v.AttributeJson);
    }

    private static string PaymentMethodLabel(PaymentMethodType method) => method switch
    {
        PaymentMethodType.Cash => "Tiền mặt",
        PaymentMethodType.BankTransfer => "Chuyển khoản",
        PaymentMethodType.VietQR => "VietQR",
        PaymentMethodType.Card => "Thẻ",
        PaymentMethodType.EWallet => "Ví điện tử",
        _ => "Khác",
    };

    private async Task<SaleOrderDto> MapOrderAsync(Guid storeId, PosSaleOrder order)
    {
        var lines = order.Lines?.ToList() ?? [];
        return await MapOrderAsync(storeId, order, lines);
    }

    private async Task<SaleOrderDto> MapOrderAsync(
        Guid storeId, PosSaleOrder order, List<PosSaleOrderLine> lines)
        => await MapOrderAsync(storeId, order, lines, viewerDeviceId: null);

    private async Task<SaleOrderDto> MapOrderAsync(
        Guid storeId, PosSaleOrder order, List<PosSaleOrderLine> lines,
        string? viewerDeviceId, string? viewerDeviceName = null)
    {
        // Đơn tạm chưa thu tiền: không thể có hàng trả, serial, bảo hành — bỏ các truy vấn đó, mở bàn / tự lưu nhẹ hơn.
        var draft = order.Status == PosSaleOrderStatus.Draft;
        var returned = draft ? 0 : (await GetReturnedAmountsAsync(storeId, [order.Id])).GetValueOrDefault(order.Id);
        var returnedQtyMap = draft ? null : await GetReturnedQtyByLineAsync(storeId, order.Id);
        int dailyIndex = 0;
        decimal dailyTotal = 0;
        try
        {
            (dailyIndex, dailyTotal) =
                await PosSaleStockHelper.GetDailyPrintContextAsync(dbContext, storeId, order);
        }
        catch
        {
            // Không để context in làm fail cả GetSale (mất dòng hàng / không hủy được).
            dailyIndex = 0;
            dailyTotal = 0;
        }
        var serialMap = draft ? null : await PosSaleWarrantyHelper.GetSerialsByLineAsync(
            dbContext, storeId, lines.Select(l => l.Id));
        var warrantyMap = draft ? null : await PosSaleWarrantyHelper.GetWarrantyByLineAsync(
            dbContext, storeId, lines.Select(l => l.Id));
        string? customerCode = null;
        string? customerPhone = null;
        if (order.CustomerId.HasValue)
        {
            var customer = await dbContext.PosCustomers.AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
            customerCode = customer?.CustomerCode;
            customerPhone = customer?.Phone;
        }
        string? resourceCode = null;
        string? resourceName = null;
        string? areaName = null;
        if (order.ServiceResourceId.HasValue)
        {
            // Không phụ thuộc Include Area (tránh null navigation) — join tách.
            var resource = await dbContext.PosServiceResources.AsNoTracking()
                .FirstOrDefaultAsync(r => r.Id == order.ServiceResourceId
                    && (r.StoreId == storeId || r.StoreId == Guid.Empty)
                    && r.Deleted == null);
            resourceCode = resource?.Code;
            resourceName = resource?.Name;
            if (resource != null)
            {
                areaName = await dbContext.PosServiceAreas.AsNoTracking()
                    .Where(a => a.Id == resource.AreaId && a.Deleted == null)
                    .Select(a => a.Name)
                    .FirstOrDefaultAsync();
            }
        }
        // Mã hàng cho cột «Mã hàng» của mẫu A4/A5.
        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var productCodes = await dbContext.PosProducts.AsNoTracking()
            .Where(p => productIds.Contains(p.Id))
            .Select(p => new { p.Id, p.ProductCode })
            .ToDictionaryAsync(p => p.Id, p => p.ProductCode);
        var dto = MapOrder(
            order, lines, returned,
            returnedQtyMap, dailyIndex, dailyTotal, serialMap, customerCode, customerPhone,
            resourceCode, resourceName, areaName, CurrentUserId,
            viewerDeviceId: viewerDeviceId,
            viewerDeviceName: viewerDeviceName,
            productCodes: productCodes,
            warrantyByLine: warrantyMap);
        try
        {
            // In bill: link tra cứu + MST người bán cho khối mã QR HĐĐT.
            var (lookup, sellerTax, printOnReceipt) = await eInvoiceService.PrintInfoAsync(order);
            if (lookup != null || sellerTax != null)
                dto = dto with
                {
                    EInvoiceLookupUrl = lookup,
                    EInvoiceSellerTaxCode = sellerTax,
                    EInvoicePrintOnReceipt = printOnReceipt,
                };
        }
        catch
        {
            // Không để thông tin HĐĐT làm fail GetSale.
        }
        // Phiếu in sau thanh toán dùng response này: chủ cửa hàng (SoldBy = email) → in họ tên, không in email.
        if (order.SoldBy?.Contains('@') == true)
            dto = dto with { SoldByName = await PersonDisplayNameAsync(null, order.SoldBy) };
        return dto;
    }

    private static string? ComputeReturnStatus(
        PosSaleOrder order,
        decimal returnedAmount,
        List<PosSaleOrderLine>? lines = null,
        Dictionary<(Guid ProductId, Guid? VariantId), decimal>? returnedQtyByLine = null)
    {
        if (order.Status != PosSaleOrderStatus.Completed || returnedAmount <= 0)
            return null;
        lines ??= order.Lines?.ToList() ?? [];
        if (lines.Count > 0 && returnedQtyByLine != null)
        {
            // Dòng SL 0 vẫn có tiền (phí mở phòng karaoke, tính giờ chưa đủ phút): «0 ≥ 0» trước đây coi là đã trả →
            // trả hết đồ uống là đơn «Đã trả hết», xóa được dù vẫn còn 50.000đ tiền phòng. Chỉ coi đã trả khi đơn về 0.
            if (lines.Any(l => l.Qty <= 0 && l.LineTotal > 0) && order.Total > 0.01m)
                return "Partial";
            // Đã trả cộng theo (hàng, biến thể) → so với TỔNG SL bán của (hàng, biến thể) đó, không với từng dòng:
            // 2 dòng «Trà sữa» ×2 (topping) + ×3, trả 3 ly dòng sau trước đây «3 ≥ 2 và 3 ≥ 3» = đã trả hết → đơn
            // xóa được, 2 ly còn bán / đã thu tiền biến mất khỏi doanh thu.
            var allFull = lines
                .Where(l => l.Qty > 0)
                .GroupBy(l => (l.ProductId, l.VariantId))
                .All(g => returnedQtyByLine.GetValueOrDefault(g.Key) >= g.Sum(l => l.Qty) - 0.0001m);
            return allFull ? "Full" : "Partial";
        }
        var gross = order.Total + returnedAmount;
        if (gross > 0 && returnedAmount >= gross - 0.01m)
            return "Full";
        return "Partial";
    }

    private static SaleOrderDto MapOrder(
        PosSaleOrder order, List<PosSaleOrderLine> lines, decimal returnedAmount = 0,
        Dictionary<(Guid ProductId, Guid? VariantId), decimal>? returnedQtyByLine = null,
        int dailyOrderIndex = 0, decimal dailySalesTotal = 0,
        Dictionary<Guid, List<string>>? serialsByLine = null,
        string? customerCode = null, string? customerPhone = null,
        string? serviceResourceCode = null, string? serviceResourceName = null,
        string? serviceAreaName = null,
        Guid? viewerUserId = null,
        string? viewerDeviceId = null,
        string? viewerDeviceName = null,
        Dictionary<Guid, string>? productCodes = null,
        Dictionary<Guid, (int Months, DateTime Expiry)>? warrantyByLine = null)
    {
        returnedQtyByLine ??= new Dictionary<(Guid, Guid?), decimal>();
        serialsByLine ??= new Dictionary<Guid, List<string>>();
        PosDraftLockHelper.LockActor? viewer = null;
        if (viewerUserId is Guid uid)
        {
            viewer = new PosDraftLockHelper.LockActor(
                uid, null, "", viewerDeviceId, viewerDeviceName);
        }
        var lockSnap = PosDraftLockHelper.Snapshot(
            order,
            viewer,
            lines.Count);
        return new(
            order.Id, order.OrderNo, order.Status.ToString(),
            ComputeReturnStatus(order, returnedAmount, lines, returnedQtyByLine),
            order.SubTotal, order.Discount, order.Total, order.PaidAmount,
            order.PayableTotal - order.PaidAmount, returnedAmount,
            order.PaymentMethod, order.CustomerName, order.CustomerId,
            customerCode, customerPhone,
            order.IsDelivery, order.DeliveryAddress, order.DeliveryPhone,
            order.DeliveryPartner,
            order.DeliveryProvince, order.DeliveryDistrict, order.DeliveryWard,
            order.DeliveryStatus, order.DeliveryDate,
            order.Note,
            order.SaleDate, order.SoldBy, order.SoldByEmployeeId, order.SalesChannel, order.PriceListName,
            order.PriceListId,
            order.VoucherCode, order.VoucherDiscount, order.PointsRedeemed, order.PointsDiscount, order.PointsEarned,
            order.CreatedAt, order.CreatedBy,
            order.PrintCount, dailyOrderIndex, dailySalesTotal,
            lines.InEntryOrder().Select(l => new SaleOrderLineDto(
                l.Id, l.ProductId, l.VariantId, l.ProductName, l.UnitName,
                l.Qty, l.UnitPrice, l.DiscountAmount, l.LineTotal, l.LineNote,
                returnedQtyByLine.GetValueOrDefault((l.ProductId, l.VariantId)),
                serialsByLine.GetValueOrDefault(l.Id),
                l.DurationMinutes, l.BillableMinutes, l.ServiceStartedAt, l.ServiceEndedAt,
                l.KitchenSentQty, l.KitchenSentAt, l.ToppingsJson,
                l.AssignedEmployeeId, l.StaffAssignmentsJson,
                l.ServicePausedAt, l.ServicePauseMinutes, l.KitchenRound,
                productCodes?.GetValueOrDefault(l.ProductId),
                warrantyByLine != null && warrantyByLine.TryGetValue(l.Id, out var wl) ? wl.Months : null,
                warrantyByLine != null && warrantyByLine.TryGetValue(l.Id, out var we) ? we.Expiry : null,
                l.KitchenSentContent, l.KitchenContentPending,
                PosKitchenKdsHelper.CookedQty(l), l.KitchenPrepStatus, l.DiscountPercent)).ToList(),
            order.ServiceResourceId, order.ResourceSessionId,
            order.ServiceStartedAt, order.ServiceEndedAt,
            serviceResourceCode, serviceResourceName, serviceAreaName,
            lockSnap.LockVersion, lockSnap.IsLocked, lockSnap.IsLockedByMe,
            lockSnap.LockedByUserId, lockSnap.LockedByEmployeeId, lockSnap.LockedByDisplayName,
            lockSnap.LockedByDeviceId, lockSnap.LockedByDeviceName,
            lockSnap.LockedAt, lockSnap.LockExpiresAt,
            order.InvoiceSlot,
            order.VatAmount,
            order.EInvoiceStatus,
            order.EInvoiceProvider,
            order.EInvoiceNo,
            order.EInvoiceSeries,
            order.EInvoiceReservationCode,
            order.EInvoiceCode,
            order.EInvoiceIssuedAt,
            order.EInvoiceError,
            order.EInvoiceBuyerName,
            order.EInvoiceBuyerTaxCode,
            order.EInvoiceBuyerEmail,
            order.EInvoiceEmailSentAt,
            order.EInvoiceKind,
            order.EInvoiceOriginalNo,
            order.EInvoiceCancelledAt,
            order.EInvoiceCancelReason,
            order.SplitFromOrderId,
            order.SurchargeAmount,
            order.DeliveryFee,
            order.DeliveryTrackingCode,
            order.DeliveryCarrierOrderId,
            order.DeliveryCarrierCode,
            order.DeliveryLabelUrl)
        {
            PromotionsJson = order.PromotionsJson,
            PrintTemplateId = order.PrintTemplateId,
            PrintNote = order.PrintNote,
            OrderVatExempt = order.OrderVatExempt,
            OrderVatRate = order.OrderVatRate,
            SurchargePercent = order.SurchargePercent,
            DiscountPercent = order.DiscountPercent,
        };
    }

    private static SaleOrderSummaryDto MapSummary(
        PosSaleOrder o, decimal returnedAmount, int lineCount,
        Dictionary<(Guid ProductId, Guid? VariantId), decimal>? returnedQtyByLine = null,
        Guid? viewerUserId = null)
    {
        var lockSnap = PosDraftLockHelper.Snapshot(
            o,
            viewerUserId is Guid uid
                ? new PosDraftLockHelper.LockActor(uid, null, "", null, null)
                : null,
            lineCount);
        return new(
            o.Id, o.OrderNo, o.Status.ToString(),
            ComputeReturnStatus(o, returnedAmount, o.Lines?.ToList(), returnedQtyByLine),
            o.SubTotal, o.Discount, o.Total, o.PaidAmount,
            o.PayableTotal - o.PaidAmount, returnedAmount,
            o.PaymentMethod, o.CustomerName, o.CustomerId,
            o.IsDelivery, o.DeliveryStatus,
            o.SaleDate, o.CreatedAt, o.CreatedBy, o.SoldBy, o.SalesChannel, lineCount,
            o.PrintCount,
            lockSnap.LockVersion, lockSnap.IsLocked, lockSnap.IsLockedByMe,
            lockSnap.LockedByDisplayName, lockSnap.LockedByDeviceName, lockSnap.LockExpiresAt,
            o.InvoiceSlot, lockSnap.LockedByDeviceId,
            o.VatAmount,
            o.EInvoiceStatus,
            o.EInvoiceProvider,
            o.EInvoiceNo,
            o.EInvoiceError,
            o.EInvoiceEmailSentAt,
            o.EInvoiceKind)
        {
            SurchargeAmount = o.SurchargeAmount,
            DeliveryFee = o.DeliveryFee,
        };
    }

    static EInvoiceBuyerInput? ToEInvoiceBuyer(EInvoiceBuyerDto? dto)
    {
        if (dto == null) return null;
        if (string.IsNullOrWhiteSpace(dto.Name) &&
            string.IsNullOrWhiteSpace(dto.TaxCode) &&
            string.IsNullOrWhiteSpace(dto.CompanyName) &&
            string.IsNullOrWhiteSpace(dto.Address) &&
            string.IsNullOrWhiteSpace(dto.Email) &&
            string.IsNullOrWhiteSpace(dto.Phone))
            return null;
        return new EInvoiceBuyerInput(
            dto.Name, dto.TaxCode, dto.CompanyName, dto.Address, dto.Email, dto.Phone);
    }

    async Task TryApplyEInvoiceAfterCompleteAsync(
        PosSaleOrder order, bool? issueFlag, EInvoiceBuyerDto? buyer)
    {
        try
        {
            await eInvoiceService.HandleAfterCompleteAsync(order, issueFlag, ToEInvoiceBuyer(buyer));
        }
        catch
        {
            // Không fail HTTP sau khi đơn đã lưu.
        }
    }
}
