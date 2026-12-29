using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>Chi tiết dòng đơn bán hàng POS.</summary>
public class PosSaleOrderLine : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid SaleOrderId { get; set; }
    public virtual PosSaleOrder? SaleOrder { get; set; }

    [Required]
    public Guid ProductId { get; set; }
    public virtual PosProduct? Product { get; set; }

    /// <summary>Biến thể hàng cùng loại (nếu bán theo SKU).</summary>
    public Guid? VariantId { get; set; }
    public virtual PosProductVariant? Variant { get; set; }

    [Required]
    [MaxLength(500)]
    public string ProductName { get; set; } = string.Empty;

    [MaxLength(100)]
    public string? UnitName { get; set; }

    /// <summary>ĐVT bán (PosProductUnit) — dùng quy đổi tồn về đơn vị cơ bản.</summary>
    public Guid? UnitId { get; set; }

    public decimal Qty { get; set; }
    public decimal UnitPrice { get; set; }
    /// <summary>Chiết khấu dòng (VNĐ).</summary>
    public decimal DiscountAmount { get; set; }
    /// <summary>Dòng giảm theo % thành tiền trước giảm; null = số tiền cố định hoặc không giảm. Số tiền vẫn ở DiscountAmount
    /// (gồm cả khuyến mãi của món — xem PosLineDiscountHelper).</summary>
    public decimal? DiscountPercent { get; set; }
    public decimal LineTotal { get; set; }

    [MaxLength(500)]
    public string? LineNote { get; set; }

    /// <summary>Thời lượng khai báo / đã dùng (phút).</summary>
    public int? DurationMinutes { get; set; }

    /// <summary>Phút tính tiền sau làm tròn / tối thiểu.</summary>
    public int? BillableMinutes { get; set; }

    public DateTime? ServiceStartedAt { get; set; }
    public DateTime? ServiceEndedAt { get; set; }

    /// <summary>Dòng đang tạm dừng đếm giờ từ lúc này (đếm giờ riêng từng dòng).</summary>
    public DateTime? ServicePausedAt { get; set; }

    /// <summary>Tổng phút đã tạm dừng riêng của dòng (cộng dồn).</summary>
    public int ServicePauseMinutes { get; set; }

    /// <summary>NV phụ trách dòng (stylist / PT) — dòng đơn hoặc fallback combo.</summary>
    public Guid? AssignedEmployeeId { get; set; }

    /// <summary>JSON gán NV từng thành phần combo: [{componentProductId, assignedEmployeeId, assignedEmployeeName}].</summary>
    public string? StaffAssignmentsJson { get; set; }

    /// <summary>Số lượng đã báo chế biến / gửi bếp.</summary>
    public decimal KitchenSentQty { get; set; }

    /// <summary>Lần gửi bếp gần nhất.</summary>
    public DateTime? KitchenSentAt { get; set; }

    /// <summary>Phiên order (lượt báo chế biến) của dòng: 1 = lần báo đầu, 2 = khách gọi thêm…; 0 = chưa báo
    /// hoặc dòng cũ chưa có số phiên. Máy bán gán khi báo bếp — giỏ hiển thị gom theo phiên.</summary>
    public int KitchenRound { get; set; }

    /// <summary>Số lượng bếp đã bump / xong trên KDS.</summary>
    public decimal KitchenDoneQty { get; set; }

    /// <summary>Số phần bếp đã LÀM XONG, gồm cả phần đã mang ra (≥ <see cref="KitchenDoneQty"/>, ≤ số đã báo bếp).
    /// Phần chênh với KitchenDoneQty đang chờ mang ra (bước «Ra món»); phần chênh với số đã báo là phần còn phải làm.
    /// Dòng cũ (trước khi có cột) = 0 — luôn đọc qua PosKitchenKdsHelper.CookedQty.</summary>
    public decimal KitchenCookedQty { get; set; }

    /// <summary>Lúc bếp bấm xong (Làm xong / Ra món) trên KDS — tính thời gian chế biến. Null = chưa xong, hoặc
    /// đóng do thanh toán / dòng cũ.</summary>
    public DateTime? KitchenDoneAt { get; set; }

    /// <summary>none | queued | cooking | ready | done — trạng thái KDS.</summary>
    [MaxLength(20)]
    public string KitchenPrepStatus { get; set; } = "none";

    /// <summary>Topping + ghi chú lúc báo bếp gần nhất (JSON <c>{t,n}</c>); null = chưa báo / dòng cũ.</summary>
    public string? KitchenSentContent { get; set; }

    /// <summary>Đã đổi topping / ghi chú sau lần báo bếp, chưa báo phần bổ sung cho bếp.</summary>
    public bool KitchenContentPending { get; set; }

    /// <summary>Phần bổ sung lần báo gần nhất — KDS hiện lên đầu món.</summary>
    public string? KitchenAddOnNote { get; set; }

    /// <summary>JSON topping: [{id,name,price}].</summary>
    public string? ToppingsJson { get; set; }
}
