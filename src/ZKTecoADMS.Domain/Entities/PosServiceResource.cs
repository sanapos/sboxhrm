using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>Khu vực phục vụ (tầng / khu bàn / khu ghế).</summary>
public class PosServiceArea : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    [MaxLength(100)]
    public string Name { get; set; } = string.Empty;

    [MaxLength(50)]
    public string? Code { get; set; }

    public int SortOrder { get; set; }

    [MaxLength(50)]
    public string? AreaType { get; set; }

    public virtual ICollection<PosServiceResource> Resources { get; set; } = [];
}

/// <summary>Ghế / bàn / phòng.</summary>
public class PosServiceResource : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }

    /// <summary>Chi nhánh quản lý bàn / phòng — đơn QR của khách (ẩn danh) ghi về chi nhánh này. Null = trụ sở.</summary>
    public Guid? BranchId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid AreaId { get; set; }
    public virtual PosServiceArea? Area { get; set; }

    [Required]
    [MaxLength(50)]
    public string Code { get; set; } = string.Empty;

    [Required]
    [MaxLength(100)]
    public string Name { get; set; } = string.Empty;

    public PosResourceKind ResourceKind { get; set; } = PosResourceKind.Table;

    public int Capacity { get; set; } = 1;
    public int SortOrder { get; set; }

    /// <summary>Giá mặc định theo giờ (RoomHourly) — có thể ghi đè bằng SP dịch vụ.</summary>
    public decimal? DefaultHourlyRate { get; set; }

    /// <summary>SP dịch vụ tính giờ tự thêm khi mở bàn/phòng (ưu tiên hơn settings cửa hàng).</summary>
    public Guid? DefaultServiceProductId { get; set; }
    public virtual PosProduct? DefaultServiceProduct { get; set; }

    /// <summary>Vị trí trên sơ đồ (px logic, 0 = auto grid).</summary>
    public double? LayoutX { get; set; }
    public double? LayoutY { get; set; }
    public double LayoutW { get; set; } = 120;
    public double LayoutH { get; set; } = 100;

    /// <summary>Cần dọn sau khi khách ra (F&B).</summary>
    public bool NeedsCleaning { get; set; }

    /// <summary>Token công khai cho QR order tại bàn (URL /o/{token}).</summary>
    [MaxLength(32)]
    public string? QrOrderToken { get; set; }

    public virtual ICollection<PosResourceSession> Sessions { get; set; } = [];
}

/// <summary>Phiên mở bàn/phòng/ghế gắn đơn Draft.</summary>
public class PosResourceSession : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid ResourceId { get; set; }
    public virtual PosServiceResource? Resource { get; set; }

    public Guid? SaleOrderId { get; set; }
    public virtual PosSaleOrder? SaleOrder { get; set; }

    public Guid? CustomerId { get; set; }
    public virtual PosCustomer? Customer { get; set; }

    public DateTime StartedAt { get; set; }
    public DateTime? EndedAt { get; set; }
    public DateTime? PausedAt { get; set; }

    /// <summary>Tổng phút đã tạm dừng (cộng dồn).</summary>
    public int AccumulatedPauseMinutes { get; set; }

    /// <summary>
    /// Các khoảng tạm dừng đã kết thúc «giâyUnixBắtĐầu-giâyUnixKếtThúc;…» — tính tiền chỉ trừ phần dừng trùng thời gian
    /// từng dòng giờ. Tổng không khớp <see cref="AccumulatedPauseMinutes"/> (phiên cũ, gộp bàn) thì dùng tổng như trước.
    /// </summary>
    public string? PauseLogJson { get; set; }

    /// <summary>Đã chốt tiền giờ lúc này (đồng hồ dừng, tiền giờ đứng yên) — mở chốt thì tính tiếp.</summary>
    public DateTime? BillingLockedAt { get; set; }
    public string? BillingLockedBy { get; set; }

    public int GuestCount { get; set; } = 1;

    /// <summary>Khách xin thanh toán — tô màu ô trên sơ đồ.</summary>
    public bool BillRequested { get; set; }

    /// <summary>Lần đầu in tạm tính (UTC).</summary>
    public DateTime? BillRequestedAt { get; set; }

    /// <summary>Số tiền lớn nhất đã in tạm tính cho khách — thanh toán thấp hơn = giảm sau tạm tính (cần soát).</summary>
    public decimal? BillRequestedTotal { get; set; }

    [MaxLength(200)]
    public string? BillRequestedBy { get; set; }

    /// <summary>Số lần in tạm tính.</summary>
    public int BillRequestCount { get; set; }

    public PosResourceSessionStatus Status { get; set; } = PosResourceSessionStatus.Open;

    [MaxLength(500)]
    public string? Note { get; set; }

    /// <summary>Phiên vừa chuyển / gộp từ bàn này sang (khách quét QR bàn cũ → món đi theo sang bàn mới).</summary>
    public Guid? MovedFromResourceId { get; set; }

    public DateTime? MovedFromAt { get; set; }
}

/// <summary>Đặt bàn trước — lưu khách + món đặt trước; khi đến mới mở phiên.</summary>
public class PosResourceReservation : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid ResourceId { get; set; }
    public virtual PosServiceResource? Resource { get; set; }

    public Guid? CustomerId { get; set; }
    public virtual PosCustomer? Customer { get; set; }

    [MaxLength(200)]
    public string CustomerName { get; set; } = string.Empty;

    [MaxLength(30)]
    public string? Phone { get; set; }

    public int GuestCount { get; set; } = 1;

    public DateTime ReservedAt { get; set; }

    public DateTime? ReservedUntil { get; set; }

    public PosResourceReservationStatus Status { get; set; } = PosResourceReservationStatus.Booked;

    /// <summary>JSON món đặt trước: [{productId,variantId,name,qty,unitPrice,note}].</summary>
    public string? PreOrderJson { get; set; }

    [MaxLength(500)]
    public string? Note { get; set; }

    public Guid? SeatedSessionId { get; set; }

    /// <summary>Số tiền cọc yêu cầu / dự kiến.</summary>
    public decimal DepositAmount { get; set; }

    /// <summary>Số tiền cọc đã thu.</summary>
    public decimal DepositPaid { get; set; }

    public PosReservationDepositStatus DepositStatus { get; set; } =
        PosReservationDepositStatus.None;

    [MaxLength(50)]
    public string? DepositPaymentMethod { get; set; }

    public DateTime? DepositPaidAt { get; set; }

    /// <summary>Đơn Draft/Completed đã trừ cọc (khi seat).</summary>
    public Guid? DepositAppliedOrderId { get; set; }

    /// <summary>
    /// Lịch hẹn có khung giờ (salon): ReservedAt = bắt đầu, ReservedUntil = kết thúc.
    /// Null/0 = đặt bàn cổ điển (1 Booked / resource).
    /// </summary>
    public int? DurationMinutes { get; set; }

    /// <summary>SP dịch vụ gắn lịch hẹn (cắt tóc, nail…).</summary>
    public Guid? ServiceProductId { get; set; }
    public virtual PosProduct? ServiceProduct { get; set; }

    /// <summary>NV phụ trách (stylist / kỹ thuật viên).</summary>
    public Guid? AssignedEmployeeId { get; set; }
    public virtual Employee? AssignedEmployee { get; set; }

    public bool IsTimedSlot => DurationMinutes is > 0;

    /// <summary>Loại tổ chức: birthday, party, reunion, partner, other.</summary>
    [MaxLength(40)]
    public string? Occasion { get; set; }

    /// <summary>Yêu cầu thêm: bánh kem, trang trí, phòng riêng…</summary>
    [MaxLength(500)]
    public string? SpecialRequest { get; set; }
}
