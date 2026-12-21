using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>Số dư buổi / session pack của khách (gym).</summary>
public class PosCustomerSessionBalance : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid CustomerId { get; set; }
    public virtual PosCustomer? Customer { get; set; }

    /// <summary>Sản phẩm gói buổi nguồn (có thể null nếu adjust tay).</summary>
    public Guid? ProductId { get; set; }
    public virtual PosProduct? Product { get; set; }

    [MaxLength(200)]
    public string PackageName { get; set; } = string.Empty;

    public int TotalSessions { get; set; }
    public int RemainingSessions { get; set; }

    public DateTime? ExpiresAt { get; set; }

    /// <summary>Bảo lưu thẻ (UTC): từ lúc này không check-in được; mở bảo lưu → cộng số ngày đã bảo lưu vào hạn.</summary>
    public DateTime? FrozenAt { get; set; }
    /// <summary>Hết bảo lưu dự kiến (UTC) — quá mốc này tự mở bảo lưu, cộng đủ số ngày đã đăng ký.</summary>
    public DateTime? FrozenUntil { get; set; }

    /// <summary>Khung giờ được vào tập (giờ Việt Nam) «HH:mm-HH:mm», vd «06:00-16:00». Null = mọi giờ.</summary>
    [MaxLength(40)]
    public string? AccessHours { get; set; }

    public virtual ICollection<PosCustomerSessionTransaction> Transactions { get; set; } = [];

    /// <summary>
    /// Số buổi quy ước cho thẻ tập theo thời gian (tháng/quý/năm — không giới hạn buổi).
    /// Mỗi lần check-in vẫn trừ 1 để đếm lượt tập; hạn dùng quyết định bởi ExpiresAt.
    /// </summary>
    public const int UnlimitedSessions = 9999;

    public static bool IsUnlimitedCount(int sessions) => sessions >= UnlimitedSessions;
}

/// <summary>Sổ cái mua / trừ buổi.</summary>
public class PosCustomerSessionTransaction : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid BalanceId { get; set; }
    public virtual PosCustomerSessionBalance? Balance { get; set; }

    public Guid? CustomerId { get; set; }
    public Guid? SaleOrderId { get; set; }

    public PosSessionTxnType TransactionType { get; set; }

    /// <summary>Dương = cộng, âm = trừ.</summary>
    public int SessionDelta { get; set; }

    public int RemainingAfter { get; set; }

    /// <summary>Ngày giờ sử dụng buổi (trừ buổi). Mua gói thì null.</summary>
    public DateTime? UsedAt { get; set; }

    public Guid? EmployeeId { get; set; }
    public virtual Employee? Employee { get; set; }

    [MaxLength(200)]
    public string? EmployeeName { get; set; }

    [MaxLength(500)]
    public string? Note { get; set; }

    /// <summary>Mã yêu cầu trừ buổi (bấm lại sau khi mất phản hồi dùng lại mã) — chống trừ 2 buổi cho 1 lần.
    /// Chỉ mục duy nhất (StoreId, ClientRequestId) khi khác null.</summary>
    [MaxLength(80)]
    public string? ClientRequestId { get; set; }
}
