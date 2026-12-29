using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>Đơn bán hàng POS.</summary>
public class PosSaleOrder : AuditableEntity<Guid>, IBranchScoped
{
    /// <summary>Chi nhánh (null = cửa hàng chưa dùng chi nhánh). Tự gán khi tạo mới.</summary>
    public Guid? BranchId { get; set; }

    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    [MaxLength(30)]
    public string OrderNo { get; set; } = string.Empty;

    public PosSaleOrderStatus Status { get; set; } = PosSaleOrderStatus.Completed;

    public decimal SubTotal { get; set; }
    public decimal Discount { get; set; }
    /// <summary>Giảm giá đơn đặt theo % tiền hàng (sau giảm giá từng dòng); null = số tiền cố định hoặc không giảm. Số tiền
    /// vẫn ở Discount. Trước đây chỉ nhớ số tiền: đặt 10% rồi rời bàn, vào lại thành số cứng.</summary>
    public decimal? DiscountPercent { get; set; }
    public decimal Total { get; set; }
    /// <summary>Tiền VAT của đơn (tính theo cấu hình POS lúc tạo/hoàn tất).</summary>
    public decimal VatAmount { get; set; }
    /// <summary>Thu ngân chọn «Không VAT» cho đơn (chế độ thuế trên tổng đơn). Hoàn tất ở nơi khác (danh sách đơn,
    /// Tingee) không tự cộng thuế cửa hàng nữa.</summary>
    public bool OrderVatExempt { get; set; }
    /// <summary>Thuế suất riêng của đơn (chế độ thuế trên tổng đơn); null = thuế suất mặc định cửa hàng.</summary>
    public decimal? OrderVatRate { get; set; }
    /// <summary>Phụ thu (tiền hoặc % trên màn thanh toán — chỉ khi cửa hàng bật).</summary>
    public decimal SurchargeAmount { get; set; }
    /// <summary>Phụ thu tính theo % tiền hàng (sau giảm giá đơn). null = chưa ai đặt phí cho đơn, máy bán tự điền mức của
    /// cửa hàng; 0 = số tiền cố định, kể cả thu ngân đã xóa phí. Trước đây chỉ nhớ số tiền: 5% mở lại thành số cứng.</summary>
    public decimal? SurchargePercent { get; set; }
    /// <summary>Phí giao hàng (số tiền — chỉ khi cửa hàng bật).</summary>
    public decimal DeliveryFee { get; set; }
    /// <summary>Số tiền khách phải trả = hàng + VAT + phụ thu + phí GH.</summary>
    public decimal PayableTotal => Math.Max(0m,
        Total + Math.Max(0m, VatAmount) + Math.Max(0m, SurchargeAmount) + Math.Max(0m, DeliveryFee));
    public decimal PaidAmount { get; set; }

    [MaxLength(50)]
    public string PaymentMethod { get; set; } = "Tiền mặt";

    [MaxLength(200)]
    public string? CustomerName { get; set; }

    public Guid? CustomerId { get; set; }
    public virtual PosCustomer? Customer { get; set; }

    public bool IsDelivery { get; set; }

    [MaxLength(500)]
    public string? DeliveryAddress { get; set; }

    [MaxLength(50)]
    public string? DeliveryPhone { get; set; }

    [MaxLength(100)]
    public string? DeliveryPartner { get; set; }

    [MaxLength(100)]
    public string? DeliveryProvince { get; set; }

    [MaxLength(100)]
    public string? DeliveryDistrict { get; set; }

    [MaxLength(100)]
    public string? DeliveryWard { get; set; }

    [MaxLength(50)]
    public string? DeliveryStatus { get; set; }

    public DateTime? DeliveryDate { get; set; }

    /// <summary>Mã vận đơn / tracking (GHN order_code, GHTK label_id…).</summary>
    [MaxLength(80)]
    public string? DeliveryTrackingCode { get; set; }

    /// <summary>Id đơn phía hãng (AhaMove order_id…).</summary>
    [MaxLength(120)]
    public string? DeliveryCarrierOrderId { get; set; }

    /// <summary>Ghn | Ghtk | ViettelPost | Ahamove — mã kỹ thuật đã đẩy API.</summary>
    [MaxLength(30)]
    public string? DeliveryCarrierCode { get; set; }

    [MaxLength(500)]
    public string? DeliveryLabelUrl { get; set; }

    /// <summary>Mẫu in nhớ riêng cho hóa đơn này (in lại dùng mẫu này) — null = theo thiết lập máy in.</summary>
    public Guid? PrintTemplateId { get; set; }

    /// <summary>Ghi chú in riêng trên hóa đơn này (lời cảm ơn, điều kiện đổi trả…) — không đổi số liệu bán.</summary>
    [MaxLength(1000)]
    public string? PrintNote { get; set; }

    // ── Vận chuyển chuẩn hóa (mọi hãng) ──
    /// <summary>Mã trạng thái chuẩn ShipmentStatus (created, delivering, delivery_failed, returned…).</summary>
    [MaxLength(30)] public string? DeliveryStatusCode { get; set; }
    public DateTime? DeliveryStatusAt { get; set; }
    /// <summary>Lúc tạo vận đơn với hãng.</summary>
    public DateTime? DeliveryShippedAt { get; set; }
    public DateTime? DeliveryPickedAt { get; set; }
    public DateTime? DeliveryDeliveredAt { get; set; }
    /// <summary>Số lần giao thất bại.</summary>
    public int DeliveryFailCount { get; set; }
    [MaxLength(500)] public string? DeliveryLastReason { get; set; }
    /// <summary>Hãng báo đã hoàn về shop.</summary>
    public DateTime? DeliveryReturnedAt { get; set; }
    /// <summary>Shop xác nhận đã nhận hàng hoàn (nhập kho lại).</summary>
    public DateTime? DeliveryReturnReceivedAt { get; set; }
    [MaxLength(200)] public string? DeliveryReturnReceivedBy { get; set; }
    public DateTime? DeliveryCancelledAt { get; set; }
    /// <summary>Cước hãng tính cho shop (khác DeliveryFee = phí thu khách).</summary>
    public decimal? DeliveryCarrierFee { get; set; }
    /// <summary>Tiền thu hộ (COD) gửi hãng.</summary>
    public decimal? DeliveryCodAmount { get; set; }
    /// <summary>shop | customer | fixed</summary>
    [MaxLength(20)] public string? DeliveryFeePayer { get; set; }
    [MaxLength(120)] public string? DeliveryServiceName { get; set; }
    /// <summary>Hãng đã chuyển tiền COD cho shop (đối soát).</summary>
    public DateTime? DeliveryCodSettledAt { get; set; }
    /// <summary>Số tiền COD đã ghi vào sổ quỹ / đơn lúc đối soát (để hoàn tác đúng số).</summary>
    public decimal? DeliveryCodReceivedAmount { get; set; }
    /// <summary>Phần cước khách trả thẳng cho hãng được ghi vào «đã trả» lúc đối soát (không có tiền về quỹ).</summary>
    public decimal? DeliveryCodDirectAmount { get; set; }
    /// <summary>Cước hoàn hàng hãng thu thêm khi đơn bị hoàn về shop.</summary>
    public decimal? DeliveryReturnFee { get; set; }

    [MaxLength(500)]
    public string? Note { get; set; }

    public DateTime? SaleDate { get; set; }

    [MaxLength(200)]
    public string? SoldBy { get; set; }

    public Guid? SoldByEmployeeId { get; set; }

    [MaxLength(100)]
    public string? SalesChannel { get; set; }

    [MaxLength(100)]
    public string? PriceListName { get; set; }

    /// <summary>Số lần đã in hóa đơn (lần 1 = in mới, >1 = in lại).</summary>
    public int PrintCount { get; set; }

    public DateTime? LastPrintedAt { get; set; }

    public Guid? PriceListId { get; set; }
    public virtual PosPriceList? PriceList { get; set; }

    public Guid? VoucherId { get; set; }
    public virtual PosVoucher? Voucher { get; set; }

    [MaxLength(50)]
    public string? VoucherCode { get; set; }

    public decimal VoucherDiscount { get; set; }

    /// <summary>Khuyến mãi tự áp ở màn bán: {"applied":[{id,name,amount}],"lines":{khóa dòng: tiền},"bill":tiền}.</summary>
    public string? PromotionsJson { get; set; }

    /// <summary>Tổng tiền giảm do khuyến mãi (đã nằm trong giảm dòng / giảm hóa đơn).</summary>
    public decimal PromotionDiscount { get; set; }

    public decimal PointsRedeemed { get; set; }

    public decimal PointsDiscount { get; set; }

    public decimal PointsEarned { get; set; }

    /// <summary>Bàn / phòng / ghế gắn đơn (F&amp;B, karaoke, salon).</summary>
    public Guid? ServiceResourceId { get; set; }
    public virtual PosServiceResource? ServiceResource { get; set; }

    public Guid? ResourceSessionId { get; set; }
    public virtual PosResourceSession? ResourceSession { get; set; }

    /// <summary>
    /// Đơn tách bill từ đơn bàn này. Thanh toán không đóng phiên / không xóa draft còn lại trên bàn.
    /// </summary>
    public Guid? SplitFromOrderId { get; set; }

    public DateTime? ServiceStartedAt { get; set; }
    public DateTime? ServiceEndedAt { get; set; }

    /// <summary>Mã chống trùng do máy bán sinh khi tạo đơn — gửi lại do lỗi mạng trả về đúng đơn này.</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(64)]
    public string? ClientRequestId { get; set; }

    /// <summary>Số hóa đơn bán offline (OFF-000123) — cấp trước theo dải cho thiết bị; đồng bộ lại không tạo đơn đôi.</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(40)]
    public string? OfflineNo { get; set; }

    /// <summary>Giờ bán thật trên máy lúc mất mạng.</summary>
    public DateTime? OfflineAt { get; set; }

    [System.ComponentModel.DataAnnotations.MaxLength(128)]
    public string? OfflineDeviceKey { get; set; }

    /// <summary>Mã lần báo bếp gần nhất + nội dung đã báo — báo lại cùng mã (mất mạng lúc trả kết quả) được trả lại để in phiếu.</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(64)]
    public string? KitchenSendRequestId { get; set; }
    public string? KitchenSendReplayJson { get; set; }

    /// <summary>Optimistic concurrency cho Draft — tăng mỗi claim/save/complete.</summary>
    public int LockVersion { get; set; }

    public Guid? LockedByUserId { get; set; }
    public Guid? LockedByEmployeeId { get; set; }

    [MaxLength(200)]
    public string? LockedByDisplayName { get; set; }

    [MaxLength(80)]
    public string? LockedByDeviceId { get; set; }

    [MaxLength(120)]
    public string? LockedByDeviceName { get; set; }

    public DateTime? LockedAt { get; set; }
    public DateTime? LockExpiresAt { get; set; }

    /// <summary>
    /// Slot hóa đơn cố định trên POS (1..N). Chỉ gắn Draft.
    /// Null khi đã thanh toán — mã OrderNo thật (HDxxxx) gán lúc Complete.
    /// </summary>
    public int? InvoiceSlot { get; set; }

    /// <summary>None | Skipped | Pending | Draft | Issued | Failed | Cancelled</summary>
    [MaxLength(20)]
    public string EInvoiceStatus { get; set; } = "None";

    [MaxLength(20)]
    public string? EInvoiceProvider { get; set; }

    [MaxLength(36)]
    public string? EInvoiceTransactionUuid { get; set; }

    [MaxLength(30)]
    public string? EInvoiceNo { get; set; }

    [MaxLength(25)]
    public string? EInvoiceSeries { get; set; }

    [MaxLength(50)]
    public string? EInvoiceReservationCode { get; set; }

    [MaxLength(50)]
    public string? EInvoiceCode { get; set; }

    public DateTime? EInvoiceIssuedAt { get; set; }

    [MaxLength(1000)]
    public string? EInvoiceError { get; set; }

    [MaxLength(200)]
    public string? EInvoiceBuyerName { get; set; }

    /// <summary>Tên doanh nghiệp / đơn vị mua (Easy CusName) — khác Tên người mua hàng.</summary>
    [MaxLength(200)]
    public string? EInvoiceBuyerCompanyName { get; set; }

    [MaxLength(50)]
    public string? EInvoiceBuyerTaxCode { get; set; }

    [MaxLength(500)]
    public string? EInvoiceBuyerAddress { get; set; }

    [MaxLength(200)]
    public string? EInvoiceBuyerEmail { get; set; }

    [MaxLength(50)]
    public string? EInvoiceBuyerPhone { get; set; }

    /// <summary>Original | Replacement</summary>
    [MaxLength(20)]
    public string? EInvoiceKind { get; set; }

    /// <summary>Số HĐ gốc khi hóa đơn hiện tại là hóa đơn thay thế.</summary>
    [MaxLength(30)]
    public string? EInvoiceOriginalNo { get; set; }

    public DateTime? EInvoiceCancelledAt { get; set; }

    [MaxLength(400)]
    public string? EInvoiceCancelReason { get; set; }

    public DateTime? EInvoiceEmailSentAt { get; set; }

    [MaxLength(200)]
    public string? EInvoiceEmailTo { get; set; }

    public virtual ICollection<PosSaleOrderLine> Lines { get; set; } = [];
}
