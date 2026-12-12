using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>Phiếu kiểm kê tồn POS.</summary>
public class PosStockCount : AuditableEntity<Guid>, IBranchScoped
{
    /// <summary>Chi nhánh (null = cửa hàng chưa dùng chi nhánh). Tự gán khi tạo mới.</summary>
    public Guid? BranchId { get; set; }

    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    [MaxLength(30)]
    public string CountNo { get; set; } = string.Empty;

    [Required]
    [MaxLength(200)]
    public string Name { get; set; } = string.Empty;

    [MaxLength(500)]
    public string? Note { get; set; }

    public PosStockCountStatus Status { get; set; } = PosStockCountStatus.InProgress;

    public DateTime? CompletedAt { get; set; }

    /// <summary>Người cân bằng kho khi hoàn thành.</summary>
    public string? BalancedBy { get; set; }

    /// <summary>
    /// Mã lô quét (batchId do máy gửi) đã cộng vào phiếu — gần nhất ở cuối, cách nhau bởi xuống dòng, giữ tối đa 200.
    /// Máy mất mạng gửi lại cùng lô → bỏ qua, không cộng đôi số đếm.
    /// </summary>
    public string? ScanBatchIds { get; set; }

    /// <summary>
    /// Kiểm mù: người đếm không có quyền xem (nhân viên) không thấy tồn sổ / chênh lệch / giá trị lệch — chỉ nhập số đếm.
    /// Cân bằng kho vẫn tính như phiếu thường.
    /// </summary>
    public bool IsBlind { get; set; }

    public virtual ICollection<PosStockCountLine> Lines { get; set; } = [];
}
