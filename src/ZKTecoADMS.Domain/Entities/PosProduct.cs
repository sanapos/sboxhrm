using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>Hàng hóa / dịch vụ bán POS (khác ProductItem lương sản phẩm).</summary>
public class PosProduct : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    [MaxLength(50)]
    public string ProductCode { get; set; } = string.Empty;

    [MaxLength(50)]
    public string? Barcode { get; set; }

    [Required]
    [MaxLength(500)]
    public string Name { get; set; } = string.Empty;

    public Guid? CategoryId { get; set; }
    public virtual PosProductCategory? Category { get; set; }

    public Guid? BrandId { get; set; }
    public virtual PosProductBrand? Brand { get; set; }

    public Guid? StorageLocationId { get; set; }
    public virtual PosStorageLocation? StorageLocation { get; set; }

    public Guid? SupplierId { get; set; }
    public virtual PosSupplier? Supplier { get; set; }

    public PosProductType ProductType { get; set; } = PosProductType.Goods;

    [MaxLength(2000)]
    public string? Description { get; set; }

    [MaxLength(500)]
    public string? ImageUrl { get; set; }

    public decimal CostPrice { get; set; }
    public decimal BasePrice { get; set; }

    /// <summary>% VAT bán hàng (áp dụng khi cửa hàng chọn thuế theo từng mặt hàng).</summary>
    public decimal VatRate { get; set; } = 8;

    /// <summary>Không chịu thuế GTGT (KCT).</summary>
    public bool VatExempt { get; set; }

    public decimal OnHandQty { get; set; }
    public decimal ReservedQty { get; set; }
    public decimal MinStockQty { get; set; }
    public decimal MaxStockQty { get; set; }

    public decimal? Weight { get; set; }

    [MaxLength(20)]
    public string WeightUnit { get; set; } = "g";

    /// <summary>Chiều dài kiện SP (cm) — dùng ước tính cước vận chuyển.</summary>
    public decimal? LengthCm { get; set; }

    /// <summary>Chiều rộng kiện SP (cm).</summary>
    public decimal? WidthCm { get; set; }

    /// <summary>Chiều cao kiện SP (cm).</summary>
    public decimal? HeightCm { get; set; }

    [MaxLength(100)]
    public string BaseUnitName { get; set; } = "Cái";

    /// <summary>Hiển thị trên màn hình bán hàng POS.</summary>
    public bool IsDirectSale { get; set; } = true;

    /// <summary>
    /// Ngày kinh doanh VN khi thu ngân báo hết / tạm khóa món.
    /// Khớp ngày KD hôm nay = đang khóa; ngày khác / null = bán lại (tự mở khi qua ngày).
    /// </summary>
    public DateTime? DailySoldOutOn { get; set; }

    /// <summary>Ghi chú nhanh khi bán — JSON array chuỗi.</summary>
    [MaxLength(4000)]
    public string? SaleQuickNotesJson { get; set; }

    public bool IsFavorite { get; set; }

    /// <summary>Thứ tự hiển thị trên menu bán hàng (nhỏ hơn = trước).</summary>
    public int SortOrder { get; set; }

    /// <summary>Máy in mặc định cho mặt hàng (phiếu bếp/chế biến/kho). Null = dùng máy in nhóm hàng.</summary>
    public Guid? DefaultPrinterId { get; set; }
    public virtual PosStorePrinter? DefaultPrinter { get; set; }

    /// <summary>Máy in tem mặc định (tem bếp/tem ly). Tách khỏi DefaultPrinterId để gán tem không đè gán phiếu bếp.</summary>
    public Guid? DefaultLabelPrinterId { get; set; }
    public virtual PosStorePrinter? DefaultLabelPrinter { get; set; }

    /// <summary>Mã máy in nhập từ Excel (vd «KitchenA,BartenderD»): đặt mã cho máy in thật thì món tự gán vào máy đó.</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(100)]
    public string? PrinterSlotCodes { get; set; }

    /// <summary>Thời hạn bảo hành (tháng) tính từ ngày bán. Null = không bảo hành.</summary>
    public int? WarrantyMonths { get; set; }

    /// <summary>Bắt buộc nhập seri máy khi bán.</summary>
    public bool RequiresSerial { get; set; }

    /// <summary>
    /// Cho phép số lượng thập phân khi bán / nhập / tồn kho (vd 0.5 kg).
    /// Tắt = chỉ số nguyên. Không dùng cùng RequiresSerial.
    /// </summary>
    public bool AllowDecimalQty { get; set; }

    /// <summary>
    /// Bán theo kích thước: bấm số lượng là nhập các chiều đã chọn.
    /// Bật thì cũng cho số lượng thập phân.
    /// </summary>
    public bool AllowAreaQty { get; set; }

    /// <summary>Hiện ô chiều dài khi nhập số lượng theo kích thước.</summary>
    public bool AllowAreaLength { get; set; } = true;

    /// <summary>Hiện ô chiều rộng khi nhập số lượng theo kích thước.</summary>
    public bool AllowAreaWidth { get; set; } = true;

    /// <summary>Hiện ô chiều cao khi nhập số lượng theo kích thước.</summary>
    public bool AllowAreaHeight { get; set; } = true;

    /// <summary>Kích thước chọn nhanh khi nhập Dài·Rộng·Cao, vd. "0.2;0.4;0.6" (dấu chấm thập phân, cách nhau «;»).</summary>
    public string? AreaQuickSizes { get; set; }

    /// <summary>Hàng gia công / sản xuất theo đơn (cửa nhôm kính, nội thất…): đo kích thước khi báo giá.</summary>
    public bool IsMadeToOrder { get; set; }

    /// <summary>Hàng gia công tính giá theo m²: giá bán = đơn giá / m²; mỗi bộ = rộng × cao (mm).</summary>
    public bool PriceByArea { get; set; }

    /// <summary>Giá tối thiểu mỗi bộ khi tính theo m² (bộ nhỏ vẫn tính tối thiểu).</summary>
    public decimal? MinPricePerSet { get; set; }

    /// <summary>Theo dõi lô / HSD khi nhập hàng.</summary>
    public bool TrackExpiry { get; set; }

    /// <summary>Số ngày cảnh báo trước HSD (mặc định 30).</summary>
    public int ExpiryWarningDays { get; set; } = 30;

    /// <summary>Mã PLU in trong tem cân (EAN-13 đầu 20–29), lưu không có số 0 đầu. Null = chưa gán.</summary>
    [MaxLength(10)]
    public string? ScalePlu { get; set; }

    /// <summary>Hàng cân / đóng gói tại quầy: số ngày dùng được kể từ ngày đóng gói (in HSD trên tem).</summary>
    public int? PackShelfLifeDays { get; set; }

    /// <summary>Gym: khung giờ được vào tập của thẻ / gói khi bán (giờ VN «HH:mm-HH:mm», vd thẻ sáng «05:00-16:00»). Null = mọi giờ.</summary>
    [MaxLength(40)]
    public string? GymAccessHours { get; set; }

    /// <summary>
    /// Tích điểm theo % giá trị dòng hàng (sau giảm giá đơn): VD 20 → mua 100.000đ được tích 20.000đ (quy ra điểm theo
    /// giá trị 1 điểm của cửa hàng). Null / 0 = dùng mức tích chung của cửa hàng.
    /// </summary>
    public decimal? LoyaltyPercent { get; set; }

    /// <summary>Cách tính tiền dịch vụ (chỉ áp dụng ProductType = Service).</summary>
    public PosServiceBillingMode ServiceBillingMode { get; set; } = PosServiceBillingMode.Flat;

    /// <summary>Phút tối thiểu khi tính giờ (vd 60).</summary>
    public int? MinBillMinutes { get; set; }

    /// <summary>Làm tròn phút (vd 15 → mỗi 15 phút). PerBlock = độ dài 1 block.</summary>
    public int? BillRoundMinutes { get; set; }

    /// <summary>Phút đầu miễn / không tính (vd 5–10 bi-a).</summary>
    public int? GraceMinutes { get; set; }

    /// <summary>
    /// Chỉ áp BillRoundMinutes khi thời lượng thực (trước grace) vượt ngưỡng này.
    /// Null/0 = luôn làm tròn khi có BillRoundMinutes.
    /// </summary>
    public int? RoundAfterMinutes { get; set; }

    /// <summary>Phí mở phòng/bàn — cộng ngay khi bắt đầu (karaoke, bi-a).</summary>
    public decimal OpeningFee { get; set; }

    /// <summary>Phút đã gồm trong phí mở. Phần vượt tính theo block/giờ.</summary>
    public int? OpeningMinutes { get; set; }

    /// <summary>
    /// Khung giờ đặc biệt (giờ VN) cộng / trừ giá dịch vụ tính giờ — JSON
    /// <c>[{"from":"18:00","to":"23:00","kind":"percent|amount","value":20}]</c>; value âm = giảm.
    /// «amount» tính theo đơn vị giá (1 giờ / 1 block / 1 phút). Null = không có.
    /// </summary>
    [MaxLength(2000)]
    public string? TimeSurchargesJson { get; set; }

    /// <summary>Thời lượng mặc định khi thêm vào giỏ (phút).</summary>
    public int? DefaultDurationMinutes { get; set; }

    /// <summary>Số buổi trong gói khi bán (gym / liệu trình). 0 = không phải gói buổi.</summary>
    public int SessionPackCount { get; set; }

    /// <summary>Hạn sử dụng gói buổi (ngày) kể từ ngày bán. 0 = không hạn.</summary>
    public int SessionPackValidDays { get; set; }

    /// <summary>
    /// Gói thời gian (phút) bán trước — vd 60 = gói 1 giờ. &gt; 0: dòng có nút Bắt đầu, đếm ngược;
    /// hết giờ báo và tự thêm dòng quá giờ (<see cref="OvertimeProductId"/>). SL 2 = 2 gói.
    /// </summary>
    public int TimePackageMinutes { get; set; }

    /// <summary>Dịch vụ tính giờ dùng cho phần quá giờ (giá / làm tròn theo dịch vụ đó).</summary>
    public Guid? OvertimeProductId { get; set; }

    /// <summary>Báo trước khi hết gói (phút). 0 = chỉ báo lúc hết.</summary>
    public int TimeAlertBeforeMinutes { get; set; } = 5;

    /// <summary>
    /// Gói nhiều buổi (liệu trình spa / salon): hoa hồng tính cho NV làm TỪNG BUỔI lúc trừ buổi,
    /// không tính 1 lần lúc bán gói. false = tính 1 lần khi bán.
    /// </summary>
    public bool CommissionPerSession { get; set; }

    /// <summary>
    /// Gói tính hoa hồng mỗi buổi (gói PT): thêm % doanh thu cho NV BÁN gói lúc bán (0 = không).
    /// PT vẫn nhận hoa hồng theo buổi khi trừ buổi.
    /// </summary>
    public decimal SellerCommissionPercent { get; set; }

    /// <summary>SP này là topping (trân châu, thạch…).</summary>
    public bool IsTopping { get; set; }

    /// <summary>Cho phép chọn topping khi bán.</summary>
    public bool AllowToppings { get; set; }

    /// <summary>Tự mở popup chọn topping ngay khi thêm món vào giỏ.</summary>
    public bool AutoOpenToppingPopup { get; set; } = true;

    /// <summary>Khi bán combo: hiện danh sách thành phần dưới tên (kiểu topping). Tắt = chỉ hiện tên combo.</summary>
    public bool ShowComboComponentsOnSell { get; set; }

    /// <summary>
    /// Bật: nhập/trừ số lượng gói combo khi bán.
    /// Tắt: không tồn gói combo — bán như dịch vụ; thành phần có kho vẫn trừ.
    /// </summary>
    public bool ComboTrackStock { get; set; }

    /// <summary>
    /// Topping (loại hàng Topping): bật = quản lý tồn như hàng hóa (phụ kiện bán kèm — bán lẻ);
    /// tắt = bán không giữ / không trừ tồn chính topping, như dịch vụ (trân châu, thạch quán nước tự làm).
    /// Topping có định lượng vẫn trừ NVL dù tắt. Mặc định bật để topping cũ giữ nguyên hành vi.
    /// </summary>
    public bool ToppingTrackStock { get; set; } = true;

    /// <summary>
    /// Bán hàng này KHÔNG giữ chỗ / kiểm tra / trừ tồn của chính nó: dịch vụ, topping tắt «Quản lý tồn kho».
    /// (Phương thức — EF không ánh xạ.)
    /// </summary>
    public bool SkipsOwnSaleStock() =>
        ProductType == PosProductType.Service
        || (ProductType == PosProductType.Topping && !ToppingTrackStock);

    /// <summary>
    /// Hàng này có tồn kho riêng để trừ khi làm thành phần combo: hàng hóa / NVL / topping bật «Quản lý tồn kho».
    /// Khác <see cref="PosProductTypeRules.TracksInventory"/> ở topping tắt tồn (combo «trà sữa + trân châu»
    /// trước đây báo hết vì trân châu tồn 0 dù trân châu không quản lý kho).
    /// </summary>
    public bool TracksOwnStock() =>
        PosProductTypeRules.TracksInventory(ProductType)
        && !(ProductType == PosProductType.Topping && !ToppingTrackStock);

    /// <summary>Cách tính hoa hồng khi gán nhân viên làm / bán mặt hàng này.</summary>
    public PosCommissionMode CommissionMode { get; set; } = PosCommissionMode.None;

    /// <summary>% hoa hồng (PercentOfLine / PercentOfCatalog).</summary>
    public decimal CommissionPercent { get; set; }

    /// <summary>Hoa hồng cố định / 1 đơn vị (FixedPerUnit).</summary>
    public decimal CommissionFixed { get; set; }

    public virtual ICollection<PosProductUnit> Units { get; set; } = [];
    public virtual ICollection<PosProductAttributeValue> AttributeValues { get; set; } = [];
    public virtual ICollection<PosStockTransaction> StockTransactions { get; set; } = [];
    public virtual ICollection<PosProductComboLine> ComboLines { get; set; } = [];
    /// <summary>Định lượng NVL (hàng hóa / dịch vụ). Combo dùng ComboLines.</summary>
    public virtual ICollection<PosProductRecipeLine> RecipeLines { get; set; } = [];
    public virtual ICollection<PosProductVariant> Variants { get; set; } = [];
    /// <summary>Tùy chọn thêm gắn trực tiếp vào món (giống ghi chú nhanh nhưng có giá / SP).</summary>
    public virtual ICollection<PosProductToppingOption> ToppingOptions { get; set; } = [];
    /// <summary>Nhóm topping chung gán vào món.</summary>
    public virtual ICollection<PosProductToppingGroupLink> ToppingGroupLinks { get; set; } = [];
}

/// <summary>Tùy chọn thêm được phép gắn vào một món (vd trà sữa ← trân châu). Không phải nhóm topping chung.</summary>
public class PosProductToppingOption : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid ProductId { get; set; }
    public virtual PosProduct? Product { get; set; }

    [Required]
    public Guid ToppingProductId { get; set; }
    public virtual PosProduct? ToppingProduct { get; set; }

    /// <summary>Null = dùng giá bán của SP topping.</summary>
    public decimal? ExtraPrice { get; set; }

    public int SortOrder { get; set; }
}

/// <summary>Nhóm topping dùng chung (vd: Topping trà sữa).</summary>
public class PosToppingGroup : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    [MaxLength(200)]
    public string Name { get; set; } = string.Empty;

    public int SortOrder { get; set; }

    public virtual ICollection<PosToppingGroupItem> Items { get; set; } = [];
    public virtual ICollection<PosProductToppingGroupLink> ProductLinks { get; set; } = [];
}

/// <summary>SP trong một nhóm topping (có giá phụ thu).</summary>
public class PosToppingGroupItem : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid GroupId { get; set; }
    public virtual PosToppingGroup? Group { get; set; }

    [Required]
    public Guid ToppingProductId { get; set; }
    public virtual PosProduct? ToppingProduct { get; set; }

    /// <summary>Null = dùng BasePrice của SP topping.</summary>
    public decimal? ExtraPrice { get; set; }

    public int SortOrder { get; set; }
}

/// <summary>Gán nhóm topping chung vào hàng hóa.</summary>
public class PosProductToppingGroupLink : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    [Required]
    public Guid ProductId { get; set; }
    public virtual PosProduct? Product { get; set; }

    [Required]
    public Guid GroupId { get; set; }
    public virtual PosToppingGroup? Group { get; set; }

    public int SortOrder { get; set; }
}
