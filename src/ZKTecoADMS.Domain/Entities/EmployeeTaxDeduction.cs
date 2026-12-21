using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>
/// Thiết lập giảm trừ thuế TNCN cho từng nhân viên
/// </summary>
public class EmployeeTaxDeduction : Entity<Guid>
{
    /// <summary>
    /// FK tới Employee
    /// </summary>
    public Guid EmployeeId { get; set; }

    /// <summary>
    /// Số người phụ thuộc
    /// </summary>
    public int NumberOfDependents { get; set; }

    /// <summary>
    /// Bảo hiểm bắt buộc (VNĐ/tháng)
    /// </summary>
    [Column(TypeName = "decimal(18,2)")]
    public decimal MandatoryInsurance { get; set; }

    /// <summary>
    /// Các khoản miễn thuế khác (VNĐ/tháng)
    /// </summary>
    [Column(TypeName = "decimal(18,2)")]
    public decimal OtherExemptions { get; set; }

    /// <summary>
    /// Cách tính thuế TNCN: null / "progressive" = biểu lũy tiến sau giảm trừ (cư trú, HĐLĐ ≥ 3 tháng);
    /// "flat10" = khấu trừ 10% trên thu nhập từ 2 triệu/lần trả (không ký HĐLĐ hoặc HĐ dưới 3 tháng — TT 111/2013
    /// Điều 25.1.i); "nonresident20" = 20% thu nhập chịu thuế, không giảm trừ (cá nhân không cư trú — Luật TNCN Điều 26).
    /// </summary>
    [MaxLength(20)]
    public string? TaxMethod { get; set; }

    /// <summary>
    /// URL phiếu đăng ký người phụ thuộc (PDF/ảnh).
    /// </summary>
    [MaxLength(1000)]
    public string? DependentRegistrationFormUrl { get; set; }

    /// <summary>
    /// JSON danh sách hồ sơ giấy tờ NPT:
    /// [{ "fileName", "url", "note", "uploadedAt" }]
    /// </summary>
    public string? DependentDocumentsJson { get; set; }

    /// <summary>
    /// Cửa hàng
    /// </summary>
    public Guid? StoreId { get; set; }
    public virtual Store? Store { get; set; }

    /// <summary>
    /// Navigation property
    /// </summary>
    [ForeignKey(nameof(EmployeeId))]
    public virtual Employee? Employee { get; set; }
}
