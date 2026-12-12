using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

public class PosPurchaseReturnLine : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid ReturnId { get; set; }
    public virtual PosPurchaseReturn? Return { get; set; }

    [Required]
    public Guid ProductId { get; set; }
    public virtual PosProduct? Product { get; set; }

    public Guid? VariantId { get; set; }
    public virtual PosProductVariant? Variant { get; set; }

    [Required]
    [MaxLength(500)]
    public string ProductName { get; set; } = string.Empty;

    [MaxLength(50)]
    public string? ProductCode { get; set; }

    [MaxLength(100)]
    public string? UnitName { get; set; }

    /// <summary>Seri máy trả nhà cung cấp (mỗi seri một dòng).</summary>
    public string? SerialNumbersText { get; set; }

    public decimal Qty { get; set; }
    public decimal CostPrice { get; set; }
    public decimal DiscountAmount { get; set; }
    public decimal LineTotal { get; set; }
    /// <summary>Thuế suất VAT đầu vào của hàng trả (theo dòng phiếu nhập gốc).</summary>
    public decimal VatRate { get; set; }
    /// <summary>Tiền VAT đầu vào trả lại (= LineTotal × VatRate / 100).</summary>
    public decimal VatAmount { get; set; }

    [MaxLength(500)]
    public string? LineNote { get; set; }

    /// <summary>Tỷ lệ quy đổi ĐVT dòng → đơn vị tồn lúc hoàn thành phiếu trả. NULL = phiếu cũ.</summary>
    public decimal? ConversionRate { get; set; }

    /// <summary>SL đã trừ tồn (theo đơn vị tồn) lúc hoàn thành phiếu trả. NULL = phiếu cũ.</summary>
    public decimal? BaseQty { get; set; }
}
