using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>
/// Một dòng của phiếu trả hàng bán (theo dòng hóa đơn gốc). Nguồn duy nhất cho «đã trả bao nhiêu»,
/// tiền hoàn và giá vốn hoàn — áp dụng cả hàng hóa, dịch vụ, combo, món định lượng (không phụ thuộc thẻ kho).
/// </summary>
public class PosSaleReturnLine : AuditableEntity<Guid>
{
    public Guid StoreId { get; set; }

    public Guid SaleOrderId { get; set; }

    /// <summary>Dòng hóa đơn gốc được trả.</summary>
    public Guid SaleOrderLineId { get; set; }

    /// <summary>Số phiếu trả (TH…) — trùng ReferenceNo trên thẻ kho.</summary>
    [MaxLength(50)]
    public string ReturnNo { get; set; } = string.Empty;
    /// <summary>Mã yêu cầu của máy gửi lệnh trả (gửi lại khi mất phản hồi dùng lại mã) — chống ghi phiếu trả lần hai sau
    /// khi API khởi động lại (bộ nhớ chống trùng cũ chỉ nằm trong tiến trình).</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(80)]
    public string? ClientRequestId { get; set; }

    public Guid ProductId { get; set; }

    public Guid? VariantId { get; set; }

    /// <summary>Số lượng trả theo đơn vị bán của dòng gốc.</summary>
    public decimal Qty { get; set; }

    /// <summary>Tiền hoàn (đã phân bổ giảm giá / voucher / điểm của đơn, chưa gồm VAT).</summary>
    public decimal RefundAmount { get; set; }

    /// <summary>Phần VAT của đơn hoàn lại / trừ nợ theo dòng này (ngoài <see cref="RefundAmount"/>) — hủy phiếu trả cộng lại đúng số này.</summary>
    public decimal VatRefund { get; set; }

    /// <summary>Phụ thu dịch vụ (phí phục vụ % trên đơn) hoàn theo dòng — hủy phiếu trả cộng lại đúng số này.</summary>
    public decimal SurchargeRefund { get; set; }

    /// <summary>Giá vốn hàng trả (cộng lại kho) — trừ khỏi giá vốn hàng bán. Gồm cả topping gắn dòng.</summary>
    public decimal CostAmount { get; set; }

    /// <summary>
    /// Phần giá vốn của topping trong <see cref="CostAmount"/>, theo từng topping: {"toppingProductId": tiền}.
    /// Báo cáo lãi theo hàng trừ phần này vào topping thay vì dồn hết vào món.
    /// </summary>
    public string? ToppingCostJson { get; set; }

    public bool IsVoided { get; set; }

    public DateTime? VoidedAt { get; set; }
}
