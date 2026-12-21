using System.ComponentModel.DataAnnotations;

using ZKTecoADMS.Domain.Entities.Base;

using ZKTecoADMS.Domain.Enums;



namespace ZKTecoADMS.Domain.Entities;



/// <summary>Phiếu nhập hàng / nhập kho POS (PN).</summary>

public class PosStockReceipt : AuditableEntity<Guid>, IBranchScoped

{
    /// <summary>Chi nhánh (null = cửa hàng chưa dùng chi nhánh). Tự gán khi tạo mới.</summary>
    public Guid? BranchId { get; set; }


    [Required]

    public Guid StoreId { get; set; }

    public virtual Store? Store { get; set; }



    [Required]

    [MaxLength(30)]

    public string ReceiptNo { get; set; } = string.Empty;



    public Guid? SupplierId { get; set; }

    public virtual PosSupplier? Supplier { get; set; }



    [MaxLength(500)]

    public string? Note { get; set; }



    public PosPurchaseReceiptStatus Status { get; set; } = PosPurchaseReceiptStatus.Completed;



    public DateTime? ImportDate { get; set; }



    [MaxLength(200)]

    public string? ImportedBy { get; set; }



    [MaxLength(50)]

    public string? InputInvoiceNo { get; set; }

    /// <summary>Ngày hóa đơn đầu vào (bảng kê VAT mua vào).</summary>
    public DateTime? InputInvoiceDate { get; set; }

    /// <summary>Ký hiệu hóa đơn đầu vào (vd 1C26TAA).</summary>
    [MaxLength(20)]
    public string? InputInvoiceSerial { get; set; }



    [MaxLength(50)]

    public string? PurchaseOrderNo { get; set; }



    public decimal TotalQty { get; set; }

    public decimal TotalCost { get; set; }

    public decimal DiscountAmount { get; set; }

    public decimal PaidAmount { get; set; }
    /// <summary>Hình thức trả NCC chọn lúc lưu (kể cả phiếu tạm) — hoàn tất phiếu tạm ghi lần trả / phiếu chi theo đúng
    /// hình thức này (trước đây luôn «Tiền mặt»: trả trước chuyển khoản thành chi tiền mặt).</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(50)]
    public string? PaymentMethod { get; set; }

    /// <summary>Giảm giá phiếu nhập theo % (true) hoặc số tiền (false).</summary>
    public bool DiscountIsPercent { get; set; }

    /// <summary>Giá trị người dùng nhập (% hoặc tiền tùy DiscountIsPercent).</summary>
    public decimal DiscountInput { get; set; }

    /// <summary>Tổng VAT các dòng.</summary>
    public decimal TotalVat { get; set; }



    public virtual ICollection<PosStockReceiptLine> Lines { get; set; } = [];

    public virtual ICollection<PosSupplierPayment> Payments { get; set; } = [];



    public decimal GrandTotal => TotalCost + TotalVat - DiscountAmount;

    public decimal BalanceDue => GrandTotal - PaidAmount;

}

