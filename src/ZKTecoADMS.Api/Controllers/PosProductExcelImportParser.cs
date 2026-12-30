using ZKTecoADMS.Api.Services;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using ClosedXML.Excel;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Cột thực sự CÓ trong sheet — nhập chỉ ghi những cột này, cột thiếu giữ nguyên dữ liệu cũ.</summary>
[Flags]
internal enum PosImportCols
{
    None = 0,
    Code = 1 << 0,
    Barcode = 1 << 1,
    Name = 1 << 2,
    Category = 1 << 3,
    Brand = 1 << 4,
    Supplier = 1 << 5,
    Cost = 1 << 6,
    Price = 1 << 7,
    Stock = 1 << 8,
    MinStock = 1 << 9,
    MaxStock = 1 << 10,
    Unit = 1 << 11,
    Type = 1 << 12,
    DirectSale = 1 << 13,
    Weight = 1 << 14,
    Location = 1 << 15,
    Desc = 1 << 16,
    Printer = 1 << 17,
    IsActive = 1 << 18,
    Image = 1 << 19,
    NewCode = 1 << 20,

    /// <summary>
    /// Loại hàng suy từ TÊN SHEET (file không có cột «Loại hàng»). Chỉ dùng cho hàng tạo mới —
    /// không đổi loại của hàng đã có, vì tên sheet có thể không khớp nội dung.
    /// </summary>
    TypeFromSheet = 1 << 21,

    /// <summary>Cột «Bán số lẻ» (Có/Không) — bán / nhập 1,5 kg, 2,5 giờ.</summary>
    DecimalQty = 1 << 22,

    /// <summary>Cột «Size khác» (L=35000; XL=40000) — size F&amp;B ngoài size mặc định (cột «Đơn vị»).</summary>
    OtherSizes = 1 << 23,

    /// <summary>Cột «VAT (%)» — 0 / 5 / 8 / 10 hoặc «KCT».</summary>
    Vat = 1 << 24,

    /// <summary>Cột «Cách tính tiền» của dịch vụ: theo giờ / block / đêm / gói buổi (xem PosServiceBillingText).</summary>
    Billing = 1 << 25,

    /// <summary>Cột «Nhóm topping» (xem PosToppingGroupExcel).</summary>
    Topping = 1 << 26,

    /// <summary>Mọi cột — dùng cho luồng cũ / test không quan tâm cột nào có mặt.</summary>
    All = ~None,
}

internal static partial class PosProductExcelImportParser
{
    sealed class ColumnMap
    {
        public int CodeCol = -1;
        public int NewCodeCol = -1;
        public int BarcodeCol = -1;
        public int NameCol = -1;
        public int CategoryCol = -1;
        public int BrandCol = -1;
        public int SupplierCol = -1;
        public int CostCol = -1;
        public int PriceCol = -1;
        public int StockCol = -1;
        public int MinStockCol = -1;
        public int MaxStockCol = -1;
        public int UnitCol = -1;
        public int TypeCol = -1;
        public int DirectSaleCol = -1;
        public int WeightCol = -1;
        public int LocationCol = -1;
        public int DescCol = -1;
        public int PrinterCol = -1;
        public int IsActiveCol = -1;
        public int ImageCol = -1;
        public int DecimalQtyCol = -1;
        public int BillingCol = -1;
        public int ToppingCol = -1;
        public int OtherSizesCol = -1;
        public int VatCol = -1;

        // Cột chỉ có ở tệp của phần mềm khác — xem PosProductExcelImportParser.Vendor.cs.
        public int TypeOrCategoryCol = -1;
        public int RelatedCol = -1;
        public int BaseUnitCodeCol = -1;
        public int RateCol = -1;
        public int AttributesCol = -1;
        public int ComponentsCol = -1;
        public int BigUnitCol = -1;
        public int BigUnitCodeCol = -1;
        public int BigUnitPriceCol = -1;
        public int SerialCol = -1;
        public bool SupplierIsCode;
        /// <summary>Cặp cột «Thuộc tính 1» / «Giá trị thuộc tính 1» (Sapo): số thứ tự → cột.</summary>
        public readonly Dictionary<char, int> AttrNameCols = [];
        public readonly Dictionary<char, int> AttrValueCols = [];
        /// <summary>Điểm của cột giá đang giữ: «Giá bán» / «Giá bán lẻ» hơn «Đơn giá», hơn hẳn giá sỉ.</summary>
        public int PriceScore;

        /// <summary>Cờ các cột tìm được trên dòng tiêu đề.</summary>
        public PosImportCols Present()
        {
            var f = PosImportCols.None;
            void Add(int col, PosImportCols flag) { if (col > 0) f |= flag; }
            Add(CodeCol, PosImportCols.Code);
            Add(NewCodeCol, PosImportCols.NewCode);
            Add(BarcodeCol, PosImportCols.Barcode);
            Add(NameCol, PosImportCols.Name);
            Add(CategoryCol, PosImportCols.Category);
            Add(BrandCol, PosImportCols.Brand);
            Add(SupplierCol, PosImportCols.Supplier);
            Add(CostCol, PosImportCols.Cost);
            Add(PriceCol, PosImportCols.Price);
            Add(StockCol, PosImportCols.Stock);
            Add(MinStockCol, PosImportCols.MinStock);
            Add(MaxStockCol, PosImportCols.MaxStock);
            Add(UnitCol, PosImportCols.Unit);
            Add(TypeCol, PosImportCols.Type);
            Add(DirectSaleCol, PosImportCols.DirectSale);
            Add(WeightCol, PosImportCols.Weight);
            Add(LocationCol, PosImportCols.Location);
            Add(DescCol, PosImportCols.Desc);
            Add(PrinterCol, PosImportCols.Printer);
            Add(IsActiveCol, PosImportCols.IsActive);
            Add(ImageCol, PosImportCols.Image);
            Add(DecimalQtyCol, PosImportCols.DecimalQty);
            Add(OtherSizesCol, PosImportCols.OtherSizes);
            Add(VatCol, PosImportCols.Vat);
            Add(BillingCol, PosImportCols.Billing);
            Add(ToppingCol, PosImportCols.Topping);
            return f;
        }
    }

    sealed class ComboColumnMap
    {
        public int ComboCodeCol = -1;
        public int ComponentCodeCol = -1;
        public int QtyCol = -1;
    }

    public record ImportRow(
        string? ProductCode,
        string? Barcode,
        string Name,
        string? CategoryName,
        string? BrandName,
        string? SupplierName,
        decimal CostPrice,
        decimal BasePrice,
        decimal OnHandQty,
        decimal MinStockQty,
        decimal MaxStockQty,
        string BaseUnitName,
        PosProductType ProductType,
        bool IsDirectSale,
        decimal? Weight,
        string? LocationName,
        string? Description,
        string? PrinterName,
        bool? IsActive = null,
        string? ImageUrl = null,
        string? NewProductCode = null,
        PosImportCols Present = PosImportCols.All,
        string? SheetName = null,
        bool? AllowDecimalQty = null,
        string? OtherSizes = null,
        // Số dòng trong Excel — báo lỗi đúng dòng người dùng đang nhìn thấy (trước đây đếm từ dòng hàng đầu tiên).
        int Line = 0,
        string? RowKey = null,
        decimal? VatRate = null,
        bool VatExempt = false,
        string? Billing = null,
        string? ToppingGroups = null)
    {
        public bool Has(PosImportCols col) => (Present & col) != 0;
    }

    public record ComboLineImportRow(
        string ComboProductCode,
        string ComponentProductCode,
        decimal Qty);

    /// <summary>Một dòng sheet «BienThe» — biến thể (size / màu) của hàng hóa.</summary>
    public record VariantImportRow(
        string ProductCode,
        string Name,
        string? SkuCode,
        string? Barcode,
        decimal CostPrice,
        decimal BasePrice,
        decimal OnHandQty,
        bool? IsActive,
        PosImportCols Present,
        string? Origin = null,
        List<(string Name, string Value)>? Attributes = null)
    {
        public bool Has(PosImportCols col) => (Present & col) != 0;
    }

    /// <summary>Một dòng sheet «DonVi» — đơn vị bán quy đổi (thùng / lốc / hộp).</summary>
    public record UnitImportRow(
        string ProductCode,
        string UnitName,
        decimal ConversionRate,
        decimal BasePrice,
        bool? IsDirectSale,
        string? Barcode,
        PosImportCols Present,
        string? Origin = null)
    {
        public bool Has(PosImportCols col) => (Present & col) != 0;
    }

    /// <summary>Sheet bị bỏ qua và vì sao — báo lại cho người dùng để không «mất hàng mà không biết».</summary>
    public record SkippedSheet(string SheetName, string Reason);

    /// <summary>
    /// Mã của dòng mẫu trong tệp mẫu (MAU-HH, MAU-CB…). Bộ nhập luôn bỏ qua dòng có mã này — trước đây dòng mẫu
    /// mang mã thật HH00001 / CB00001: cửa hàng đã có hàng mã đó mà giữ dòng mẫu khi nhập thì hàng thật bị đổi tên
    /// «Tên … mẫu», giá về 0, bị thêm «Size L» / «Thùng» giá 0, combo CB00001 bị thay thành phần.
    /// </summary>
    public const string SampleCodePrefix = "MAU-";

    public static bool IsSampleCode(string? code) =>
        !string.IsNullOrWhiteSpace(code) && code.Trim().StartsWith(SampleCodePrefix, StringComparison.OrdinalIgnoreCase);

    /// <summary>Tên dòng mẫu của tệp mẫu bản cũ (mã HH00001…) — nhận ra để không ghi đè hàng thật.</summary>
    static readonly HashSet<string> LegacySampleNames = new(
        Enum.GetValues<PosProductType>()
            .Select(t => $"Tên {PosProductTypeRules.DisplayName(t).ToLowerInvariant()} mẫu")
            .Append("Trà sữa mẫu (size M / L / XL)"),
        StringComparer.OrdinalIgnoreCase);

    static readonly Regex LegacySampleCode = new(@"^(HH|DV|CB|NVL|TP)00001$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>
    /// Bỏ dòng mẫu của tệp mẫu: mã MAU-… ở mọi sheet. Tệp mẫu bản cũ (mã thật HH00001…): dòng «Tên … mẫu» mã XX00001,
    /// và các dòng mẫu ở Combo / BienThe / DonVi đúng y nội dung mẫu («Size L» giá 0, «Thùng» quy đổi 24 giá 0,
    /// CB00001 → HH00001 SL 1) khi file không ghi hàng mã đó như hàng thật. Dòng «Tên hàng hóa mẫu» / «Tên dịch vụ mẫu»
    /// bị bộ đọc coi là tiêu đề lặp nên không tới đây — vì vậy nhận dòng mẫu ở sheet phụ theo nội dung.
    /// </summary>
    public static (ParseResult Result, int SampleRows) StripTemplateSamples(ParseResult p)
    {
        var legacyCodes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var products = new List<ImportRow>(p.Products.Count);
        foreach (var r in p.Products)
        {
            var code = r.ProductCode?.Trim();
            if (IsSampleCode(code)) continue;
            if (code != null && LegacySampleCode.IsMatch(code) && LegacySampleNames.Contains(r.Name.Trim()))
            {
                legacyCodes.Add(code);
                continue;
            }
            products.Add(r);
        }
        var realCodes = new HashSet<string>(
            products.Select(r => r.ProductCode?.Trim()).OfType<string>().Where(c => c.Length > 0),
            StringComparer.OrdinalIgnoreCase);
        bool LegacyRef(string? code)
        {
            var c = code?.Trim();
            return !string.IsNullOrEmpty(c)
                   && (legacyCodes.Contains(c) || (LegacySampleCode.IsMatch(c) && !realCodes.Contains(c)));
        }
        static bool Is(string? a, string b) => string.Equals(a?.Trim(), b, StringComparison.OrdinalIgnoreCase);

        var combos = p.ComboLines.Where(c =>
                !IsSampleCode(c.ComboProductCode) && !IsSampleCode(c.ComponentProductCode)
                && !(Is(c.ComboProductCode, "CB00001") && Is(c.ComponentProductCode, "HH00001") && c.Qty == 1
                     && LegacyRef(c.ComboProductCode) && LegacyRef(c.ComponentProductCode)))
            .ToList();
        var variants = p.VariantRows.Where(v =>
                !IsSampleCode(v.ProductCode)
                && !(LegacyRef(v.ProductCode) && Is(v.Name, "Size L") && string.IsNullOrWhiteSpace(v.SkuCode)
                     && string.IsNullOrWhiteSpace(v.Barcode) && v.BasePrice == 0 && v.OnHandQty == 0))
            .ToList();
        var units = p.UnitRows.Where(u =>
                !IsSampleCode(u.ProductCode)
                && !(LegacyRef(u.ProductCode) && Is(u.UnitName, "Thùng") && u.ConversionRate == 24 && u.BasePrice == 0))
            .ToList();
        var removed = p.Products.Count - products.Count + p.ComboLines.Count - combos.Count
                      + p.VariantRows.Count - variants.Count + p.UnitRows.Count - units.Count;
        return removed == 0
            ? (p, 0)
            : (p with { Products = products, ComboLines = combos, Variants = variants, Units = units }, removed);
    }

    public record ParseResult(
        List<ImportRow> Products,
        List<ComboLineImportRow> ComboLines,
        List<VariantImportRow>? Variants = null,
        List<UnitImportRow>? Units = null,
        List<SkippedSheet>? SkippedSheets = null,
        List<string>? Warnings = null)
    {
        public List<string> Notes => Warnings ?? [];
        public List<VariantImportRow> VariantRows => Variants ?? [];
        public List<UnitImportRow> UnitRows => Units ?? [];
        public List<SkippedSheet> Skipped => SkippedSheets ?? [];
    }

    public static ParseResult ParseAll(Stream stream)
    {
        using var workbook = new XLWorkbook(stream);
        workbook.EnsureFormulaResults();
        var skipped = new List<SkippedSheet>();
        var extras = new SheetExtras();
        var products = ParseProductsWorkbook(workbook, skipped, extras);
        var comboLines = ParseComboWorkbook(workbook);
        var variants = ParseVariantWorkbook(workbook);
        var units = ParseUnitWorkbook(workbook);
        return new ParseResult(products, [.. extras.Combos, .. comboLines], [.. extras.Variants, .. variants],
            [.. extras.Units, .. units], skipped, extras.Warnings);
    }

    /// <summary>File .xls (Excel 97-2003) — ClosedXML không đọc được.</summary>
    public static bool IsLegacyXls(byte[] head, string? fileName) =>
        string.Equals(Path.GetExtension(fileName ?? ""), ".xls", StringComparison.OrdinalIgnoreCase)
        || (head.Length >= 4 && head[0] == 0xD0 && head[1] == 0xCF && head[2] == 0x11 && head[3] == 0xE0);

    static bool IsCsv(byte[] bytes, string? fileName)
    {
        var ext = Path.GetExtension(fileName ?? "").ToLowerInvariant();
        var isZip = bytes.Length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04;
        return !isZip && ext is ".csv" or ".tsv" or ".txt";
    }

    /// <summary>Đọc .xlsx hoặc CSV (CSV dựng thành một sheet tạm rồi đọc như Excel).</summary>
    public static ParseResult ParseAll(byte[] bytes, string? fileName)
    {
        if (!IsCsv(bytes, fileName))
        {
            using var ms = new MemoryStream(bytes);
            return ParseAll(ms);
        }
        using var workbook = new XLWorkbook();
        var ws = workbook.Worksheets.Add("HangHoa");
        var r = 1;
        foreach (var cells in ZKTecoADMS.Api.Services.PosMenuSheetReader.ReadCsvCells(bytes))
        {
            for (var c = 0; c < cells.Count; c++)
                if (cells[c].Length > 0) ws.Cell(r, c + 1).SetValue(cells[c]);
            r++;
        }
        // CSV chỉ chứa được MỘT sheet → không có thành phần combo / biến thể / đơn vị trong file.
        var extras = new SheetExtras();
        var products = ParseProductSheet(ws, extras);
        return new ParseResult(
            products,
            extras.Combos,
            extras.Variants,
            extras.Units,
            [new SkippedSheet("(CSV)",
                "File CSV chỉ giữ được 1 sheet: thành phần combo, biến thể và đơn vị quy đổi không nằm trong file. "
                + "Lưu lại dạng .xlsx nếu cần các phần đó.")],
            extras.Warnings);
    }

    public static List<ImportRow> Parse(Stream stream) => ParseAll(stream).Products;

    // ===== Sheet hàng hóa =====

    /// <summary>Tên sheet hệ thống tự sinh / tự đọc riêng — không đọc như sheet hàng hóa.</summary>
    static bool IsHelpSheet(string n) =>
        n.Equals("HuongDan", StringComparison.OrdinalIgnoreCase) ||
        n.Equals(PosProductsController.PickListSheetName, StringComparison.OrdinalIgnoreCase) ||
        n.StartsWith("Hướng", StringComparison.OrdinalIgnoreCase) ||
        n.StartsWith("Huong dan", StringComparison.OrdinalIgnoreCase);

    static bool IsComboSheetName(string n) => n.Equals("Combo", StringComparison.OrdinalIgnoreCase);

    static bool IsVariantSheetName(string n) =>
        n.Equals("BienThe", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Biến thể", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Bien the", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Variant", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Variants", StringComparison.OrdinalIgnoreCase);

    static bool IsUnitSheetName(string n) =>
        n.Equals("DonVi", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Đơn vị", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Don vi", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Unit", StringComparison.OrdinalIgnoreCase) ||
        n.Equals("Units", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Sheet tên «Combo» có thật là sheet THÀNH PHẦN combo không (có cột «Mã thành phần»)?
    /// Người dùng hay đặt tên sheet là «Combo» cho chính hàng combo — trước đây sheet đó bị bỏ im lặng.
    /// </summary>
    static bool LooksLikeComboComponentSheet(IXLWorksheet ws)
    {
        var lastRow = Math.Min(ws.LastRowUsed()?.RowNumber() ?? 20, 20);
        for (var r = 1; r <= lastRow; r++)
        {
            for (var c = 1; c <= 10; c++)
            {
                var h = Norm(HeaderText(ws, r, c));
                if (h.Length == 0) continue;
                if (h.Contains("mathanhphan", StringComparison.Ordinal) ||
                    h.Contains("thanhphan", StringComparison.Ordinal) ||
                    h.Contains("component", StringComparison.Ordinal))
                    return true;
            }
        }
        return false;
    }

    static List<ImportRow> ParseProductsWorkbook(XLWorkbook workbook, List<SkippedSheet> skipped, SheetExtras extras)
    {
        var rows = new List<ImportRow>();
        foreach (var ws in workbook.Worksheets)
        {
            var n = (ws.Name ?? "").Trim();
            if (IsHelpSheet(n)) continue;
            if (IsVariantSheetName(n) || IsUnitSheetName(n)) continue;
            if (IsComboSheetName(n) && LooksLikeComboComponentSheet(ws)) continue;

            var sheetRows = ParseProductSheet(ws, extras);
            if (sheetRows.Count == 0)
            {
                // Sheet có chữ nhưng không dò được cột tên hàng → dữ liệu của nó bị bỏ, phải báo.
                // Sheet trống hoặc chỉ có tiêu đề (bản xuất luôn ghi đủ 5 sheet loại) thì im lặng.
                var used = ws.LastRowUsed()?.RowNumber() ?? 0;
                if (used > 0 && FindHeaderRow(ws) <= 0)
                    skipped.Add(new SkippedSheet(n,
                        "không dò được cột tên hàng («Tên hàng» / «Tên món» / «Tên sản phẩm»…) nên không nhập dòng nào"));
                continue;
            }
            rows.AddRange(sheetRows);
        }
        return rows;
    }

    static List<ImportRow> ParseProductSheet(IXLWorksheet ws, SheetExtras extras)
    {
        var headerRow = FindHeaderRow(ws);
        if (headerRow <= 0) return [];
        var cols = BuildColumnMap(ws, headerRow);
        if (cols.NameCol <= 0) return [];
        var sheetName = (ws.Name ?? "").Trim();
        var lastRow = ws.LastRowUsed()?.RowNumber() ?? headerRow;
        var lastCol = Math.Min(ws.LastColumnUsed()?.ColumnNumber() ?? HeaderScanCols, HeaderScanCols);
        var firstRow = DataStartRow(ws, headerRow);
        ResolveTypeOrCategory(ws, cols, firstRow, lastRow);
        var present = cols.Present();
        // Không có cột «Loại hàng» → suy loại từ TÊN SHEET («DichVu», «Nguyên vật liệu», «NVL»…).
        // Trước đây mọi sheet đều về Hàng hóa, nên chia file theo sheet là đổi loại cả danh mục.
        var sheetType = cols.TypeCol > 0 ? (PosProductType?)null : SheetNameType(sheetName);

        // Bảng giá tự gõ không có cột nhóm: dòng «I. NƯỚC NGỌT» là nhóm của các dòng dưới, không phải hàng.
        var hasNumbers = cols.PriceCol > 0 || cols.CostCol > 0 || cols.StockCol > 0;
        var readHeadings = hasNumbers && cols.CategoryCol <= 0;
        var (mostlyUpper, mostlyBold) = readHeadings ? NameStyle(ws, cols, firstRow, lastRow) : (true, true);
        string? heading = null;

        var metas = new List<RowMeta>();
        var headings = new List<string>();
        var footers = new List<string>();
        var noName = new List<string>();
        var badPrices = new List<string>();
        var lostCodes = new List<string>();
        var badTypes = new List<string>();
        var serials = 0;
        var numericTypes = false;
        for (var r = firstRow; r <= lastRow; r++)
        {
            var name = Cell(ws, r, cols.NameCol);
            var codeRaw = Cell(ws, r, cols.CodeCol);
            var attributes = ReadAttributes(ws, r, cols);
            if (string.IsNullOrWhiteSpace(name))
            {
                var filled = FilledCells(ws, r, lastCol);
                if (filled.Count == 0) continue;
                // Tiêu đề nhóm gộp ô từ cột STT: chữ nằm ngoài cột tên hàng.
                if (readHeadings && filled.Count == 1 && filled[0].DataType == XLDataType.Text
                    && !FooterName.IsMatch(Norm(filled[0].GetFormattedString())) && !TotalNames.Contains(Norm(filled[0].GetFormattedString()))
                    && LooksLikeHeading(ws, filled[0], mostlyUpper, mostlyBold))
                {
                    heading = HeadingText(filled[0].GetFormattedString());
                    headings.Add($"«{heading}»");
                    continue;
                }
                // Phiên bản tiếp theo của hàng phía trên (Sapo để trống tên từ phiên bản thứ hai).
                if (attributes.Count > 0 && metas.Count > 0 && metas[^1].Attributes.Count > 0) name = metas[^1].Row.Name;
                else
                {
                    if (codeRaw.Length > 0 || Cell(ws, r, cols.BarcodeCol).Length > 0 || NumCell(ws, r, cols.PriceCol, price: true) > 0)
                        noName.Add($"dòng {r}");
                    continue;
                }
            }
            // Dòng tiêu đề lặp lại giữa bảng (in nhiều trang) → bỏ.
            var nameKey = Norm(name);
            if (IsNameHeader(nameKey)) continue;
            if (codeRaw.Length == 0 && TotalNames.Contains(nameKey))
            {
                footers.Add($"dòng {r} «{name.Trim()}»");
                continue;
            }
            if (hasNumbers && codeRaw.Length == 0 && FilledCells(ws, r, lastCol) is { Count: 1 } single)
            {
                if (FooterName.IsMatch(nameKey))
                {
                    footers.Add($"dòng {r} «{name.Trim()}»");
                    continue;
                }
                if (readHeadings && LooksLikeHeading(ws, single[0], mostlyUpper, mostlyBold))
                {
                    heading = HeadingText(name);
                    headings.Add($"«{heading}»");
                    continue;
                }
            }

            var typeRaw = Cell(ws, r, cols.TypeCol);
            PosProductType productType;
            if (typeRaw.Length > 0 && typeRaw.All(char.IsDigit))
            {
                numericTypes = true;
                var t = TypeFromNumber(typeRaw);
                if (t == null) badTypes.Add($"dòng {r} «{typeRaw}»");
                productType = t ?? PosProductType.Goods;
            }
            else productType = TypeFromText(typeRaw) ?? PosProductTypeRules.Parse(typeRaw, sheetType ?? PosProductType.Goods);
            var rowPresent = present;
            if (sheetType.HasValue) rowPresent |= PosImportCols.TypeFromSheet;
            // Ô «Loại hàng» trống = không nói gì về loại: trước đây hàng đã có là dịch vụ / combo bị đổi thành hàng hóa.
            if (typeRaw.Length == 0) rowPresent &= ~PosImportCols.Type;
            // Ô «Đơn vị» trống cũng vậy: trước đây món đang là «Ly» bị đổi về «Cái» sau mỗi lần nhập.
            var unit = Cell(ws, r, cols.UnitCol).Trim();
            if (unit.Length == 0) rowPresent &= ~PosImportCols.Unit;

            var (code, secondCode, lost) = SplitCodes(codeRaw);
            var barcode = NullIfEmpty(Cell(ws, r, cols.BarcodeCol));
            if (secondCode != null)
            {
                if (barcode == null) { barcode = secondCode; rowPresent |= PosImportCols.Barcode; }
                else lost++;
            }
            if (lost > 0) lostCodes.Add($"dòng {r} «{codeRaw}»");
            var cost = PriceCell(ws, r, cols.CostCol, out var badCost);
            var price = PriceCell(ws, r, cols.PriceCol, out var badPrice);
            if (badPrice != null) badPrices.Add($"dòng {r} «{name.Trim()}»: «{badPrice}»");
            else if (badCost != null) badPrices.Add($"dòng {r} «{name.Trim()}»: giá vốn «{badCost}»");
            var category = NullIfEmpty(Cell(ws, r, cols.CategoryCol));
            if (category == null && heading != null)
            {
                category = heading;
                rowPresent |= PosImportCols.Category;
            }
            var supplier = NullIfEmpty(Cell(ws, r, cols.SupplierCol));
            // «Mã nhà cung cấp» có thể ghi nhiều mã («unilever,NCC-0009») — mỗi hàng giữ một nhà cung cấp.
            if (cols.SupplierIsCode && supplier != null) supplier = NullIfEmpty(supplier.Split(',')[0]);
            var (vat, exempt) = cols.VatCol > 0 ? ParseVat(ws.Cell(r, cols.VatCol)) : (null, false);
            if (cols.SerialCol > 0 && ParseActive(Cell(ws, r, cols.SerialCol)) == true) serials++;

            var row = new ImportRow(
                NullIfEmpty(code ?? ""),
                barcode,
                name.Trim(),
                category,
                NullIfEmpty(Cell(ws, r, cols.BrandCol)),
                supplier,
                cost,
                price,
                NumCell(ws, r, cols.StockCol),
                NumCell(ws, r, cols.MinStockCol),
                // KiotViet ghi 999999999 khi không đặt mức tồn cao nhất.
                NumCell(ws, r, cols.MaxStockCol) is var max && max < 99_999_999 ? max : 0,
                unit.Length == 0 ? "Cái" : unit,
                productType,
                // Chữ lạ («Đang bán», «ok»…) coi là bán được: trước đây chỉ nhận đúng chữ «Có» nên hàng ghi «x», «Đúng» bị ẩn khỏi màn bán.
                ParseActive(Cell(ws, r, cols.DirectSaleCol)) != false,
                string.IsNullOrWhiteSpace(Cell(ws, r, cols.WeightCol)) ? null : NumCell(ws, r, cols.WeightCol),
                NullIfEmpty(Cell(ws, r, cols.LocationCol)),
                NullIfEmpty(Cell(ws, r, cols.DescCol)),
                NullIfEmpty(Cell(ws, r, cols.PrinterCol)),
                ParseActive(Cell(ws, r, cols.IsActiveCol)),
                NullIfEmpty(ImageCell(ws, r, cols.ImageCol)),
                NullIfEmpty(Cell(ws, r, cols.NewCodeCol)),
                rowPresent,
                sheetName.Length == 0 ? null : sheetName,
                ParseActive(Cell(ws, r, cols.DecimalQtyCol)),
                NullIfEmpty(Cell(ws, r, cols.OtherSizesCol)),
                r,
                $"{RowRefPrefix}{sheetName}!{r}",
                vat,
                exempt,
                NullIfEmpty(Cell(ws, r, cols.BillingCol)),
                NullIfEmpty(Cell(ws, r, cols.ToppingCol)));
            metas.Add(new RowMeta
            {
                Row = row,
                RelatedCode = NullIfEmpty(Cell(ws, r, cols.RelatedCol)),
                BaseUnitCode = NullIfEmpty(Cell(ws, r, cols.BaseUnitCodeCol)),
                Rate = NumCell(ws, r, cols.RateCol),
                Attributes = attributes,
                Components = NullIfEmpty(Cell(ws, r, cols.ComponentsCol)),
                BigUnitName = NullIfEmpty(Cell(ws, r, cols.BigUnitCol)),
                BigUnitCode = NullIfEmpty(Cell(ws, r, cols.BigUnitCodeCol)),
                BigUnitPrice = NumCell(ws, r, cols.BigUnitPriceCol, price: true),
            });
        }

        if (numericTypes)
            extras.Warnings.Add("Cột «Loại hàng» ghi bằng số — đã hiểu 1 = Hàng hóa, 2 = Dịch vụ, 3 = Combo.");
        if (badTypes.Count > 0) extras.Warnings.Add($"Loại hàng không rõ, tạm để Hàng hóa: {Sample(badTypes)}");
        if (headings.Count > 0)
            extras.Warnings.Add($"{headings.Count} dòng tiêu đề trong bảng được dùng làm nhóm hàng cho các dòng bên dưới: {Sample(headings, 10)}");
        if (footers.Count > 0) extras.Warnings.Add($"Bỏ qua {footers.Count} dòng tổng cộng / ghi chú cuối bảng: {Sample(footers)}");
        if (noName.Count > 0) extras.Warnings.Add($"Bỏ qua {noName.Count} dòng có mã hoặc giá nhưng thiếu tên hàng: {Sample(noName, 12)}");
        if (badPrices.Count > 0) extras.Warnings.Add($"{badPrices.Count} ô giá không đọc được, đang để 0 — sửa lại giá: {Sample(badPrices)}");
        if (lostCodes.Count > 0)
            extras.Warnings.Add($"{lostCodes.Count} hàng ghi nhiều mã trong một ô — giữ mã đầu làm mã hàng, mã thứ hai làm mã vạch, các mã sau không lưu: {Sample(lostCodes)}");
        if (serials > 0)
            extras.Warnings.Add($"{serials} hàng quản lý theo seri / IMEI ở phần mềm cũ — bật «Quản lý seri» trên app rồi nhập seri bằng phiếu nhập hàng.");
        LinkVendorRows(metas, extras);
        return metas.Where(m => !m.Dropped).Select(m => m.Row).ToList();
    }

    static List<(string Name, string Value)> ReadAttributes(IXLWorksheet ws, int r, ColumnMap cols)
    {
        if (cols.AttributesCol > 0) return ParseAttributes(Cell(ws, r, cols.AttributesCol));
        var list = new List<(string Name, string Value)>();
        foreach (var (no, col) in cols.AttrValueCols.OrderBy(kv => kv.Key))
        {
            var value = Cell(ws, r, col);
            if (value.Length == 0) continue;
            var name = cols.AttrNameCols.TryGetValue(no, out var nc) ? Cell(ws, r, nc) : "";
            list.Add((name.Length > 0 ? name : $"Thuộc tính {no}", value));
        }
        return list;
    }

    /// <summary>Phần lớn tên hàng trong bảng viết in hoa / in đậm? Khi đó in hoa / in đậm không còn là dấu hiệu tiêu đề nhóm.</summary>
    static (bool Upper, bool Bold) NameStyle(IXLWorksheet ws, ColumnMap cols, int firstRow, int lastRow)
    {
        var (n, upper, bold) = (0, 0, 0);
        for (var r = firstRow; r <= lastRow && n < 200; r++)
        {
            var cell = ws.Cell(r, cols.NameCol);
            var text = cell.GetFormattedString().Trim();
            if (text.Length == 0 || (cols.PriceCol > 0 ? Cell(ws, r, cols.PriceCol) : Cell(ws, r, cols.UnitCol)).Length == 0) continue;
            n++;
            if (IsAllUpper(text)) upper++;
            if (cell.Style.Font.Bold) bold++;
        }
        return (n > 0 && upper * 10 > n * 3, n > 0 && bold * 10 > n * 3);
    }

    /// <summary>Loại hàng suy từ tên sheet; null nếu tên sheet không nói gì về loại.</summary>
    internal static PosProductType? SheetNameType(string? sheetName)
    {
        var n = Norm(sheetName ?? "");
        if (n.Length == 0) return null;
        if (n.Contains("topping", StringComparison.Ordinal)) return PosProductType.Topping;
        if (n is "tp") return PosProductType.Topping;
        if (n.Contains("nvl", StringComparison.Ordinal) ||
            n.Contains("nguyenvatlieu", StringComparison.Ordinal) ||
            n.Contains("nguyenlieu", StringComparison.Ordinal) ||
            n.Contains("material", StringComparison.Ordinal))
            return PosProductType.Material;
        if (n.Contains("combo", StringComparison.Ordinal)) return PosProductType.Combo;
        if (n.Contains("dichvu", StringComparison.Ordinal) ||
            n.Contains("service", StringComparison.Ordinal))
            return PosProductType.Service;
        if (n.Contains("hanghoa", StringComparison.Ordinal) ||
            n.Contains("goods", StringComparison.Ordinal))
            return PosProductType.Goods;
        return null;
    }

    // ===== Sheet thành phần combo =====

    static List<ComboLineImportRow> ParseComboWorkbook(XLWorkbook workbook)
    {
        var ws = workbook.Worksheets.FirstOrDefault(w =>
            IsComboSheetName((w.Name ?? "").Trim()) && LooksLikeComboComponentSheet(w));
        if (ws == null) return [];

        var headerRow = FindComboHeaderRow(ws);
        if (headerRow <= 0) return [];

        var cols = BuildComboColumnMap(ws, headerRow);
        if (cols.ComboCodeCol <= 0 || cols.ComponentCodeCol <= 0) return [];

        var lastRow = ws.LastRowUsed()?.RowNumber() ?? headerRow;
        var rows = new List<ComboLineImportRow>();

        for (var r = headerRow + 1; r <= lastRow; r++)
        {
            var comboCode = Cell(ws, r, cols.ComboCodeCol);
            var componentCode = Cell(ws, r, cols.ComponentCodeCol);
            if (string.IsNullOrWhiteSpace(comboCode) || string.IsNullOrWhiteSpace(componentCode))
                continue;
            // Dòng tiêu đề lặp lại → bỏ.
            if (Norm(comboCode).Contains("macombo", StringComparison.Ordinal)) continue;

            var qty = cols.QtyCol > 0 ? NumCell(ws, r, cols.QtyCol) : 1m;
            if (qty <= 0) qty = 1;

            rows.Add(new ComboLineImportRow(comboCode.Trim(), componentCode.Trim(), qty));
        }

        return rows;
    }

    // ===== Sheet biến thể =====

    static List<VariantImportRow> ParseVariantWorkbook(XLWorkbook workbook)
    {
        var ws = workbook.Worksheets.FirstOrDefault(w => IsVariantSheetName((w.Name ?? "").Trim()));
        if (ws == null) return [];
        var headerRow = FindRowWithHeader(ws, h =>
            h.Contains("mahang", StringComparison.Ordinal) || h.Contains("masanpham", StringComparison.Ordinal));
        if (headerRow <= 0) return [];

        var codeCol = -1; var nameCol = -1; var skuCol = -1; var barcodeCol = -1;
        var costCol = -1; var priceCol = -1; var stockCol = -1; var activeCol = -1;
        for (var c = 1; c <= HeaderScanCols; c++)
        {
            var h = Norm(HeaderText(ws, headerRow, c));
            if (h.Length == 0) continue;
            if (skuCol <= 0 && (h is "sku" || h.Contains("masku", StringComparison.Ordinal) ||
                                h.Contains("skucode", StringComparison.Ordinal) ||
                                h.Contains("mabienthe", StringComparison.Ordinal))) skuCol = c;
            else if (codeCol <= 0 && (h.Contains("mahang", StringComparison.Ordinal) ||
                                      h.Contains("masanpham", StringComparison.Ordinal) ||
                                      h.Contains("productcode", StringComparison.Ordinal))) codeCol = c;
            else if (barcodeCol <= 0 && (h.Contains("mavach", StringComparison.Ordinal) ||
                                         h.Contains("barcode", StringComparison.Ordinal))) barcodeCol = c;
            else if (nameCol <= 0 && (h.Contains("tenbienthe", StringComparison.Ordinal) ||
                                      h.Contains("bienthe", StringComparison.Ordinal) ||
                                      h.Contains("variantname", StringComparison.Ordinal) ||
                                      h.Contains("tenhang", StringComparison.Ordinal) ||
                                      h is "ten" or "name")) nameCol = c;
            else if (costCol <= 0 && IsCostHeader(h)) costCol = c;
            else if (priceCol <= 0 && IsPriceHeader(h)) priceCol = c;
            else if (stockCol <= 0 && (h.Contains("tonkho", StringComparison.Ordinal) ||
                                       h.Contains("stock", StringComparison.Ordinal) ||
                                       h is "ton" or "soluong" or "sl" or "qty")) stockCol = c;
            else if (activeCol <= 0 && (h.Contains("dangkd", StringComparison.Ordinal) ||
                                        h.Contains("trangthai", StringComparison.Ordinal) ||
                                        h.Contains("active", StringComparison.Ordinal))) activeCol = c;
        }
        if (codeCol <= 0 || nameCol <= 0) return [];

        var present = PosImportCols.Code | PosImportCols.Name;
        if (barcodeCol > 0) present |= PosImportCols.Barcode;
        if (costCol > 0) present |= PosImportCols.Cost;
        if (priceCol > 0) present |= PosImportCols.Price;
        if (stockCol > 0) present |= PosImportCols.Stock;
        if (activeCol > 0) present |= PosImportCols.IsActive;

        var lastRow = ws.LastRowUsed()?.RowNumber() ?? headerRow;
        var rows = new List<VariantImportRow>();
        for (var r = headerRow + 1; r <= lastRow; r++)
        {
            var code = Cell(ws, r, codeCol);
            var name = Cell(ws, r, nameCol);
            if (string.IsNullOrWhiteSpace(code) || string.IsNullOrWhiteSpace(name)) continue;
            if (Norm(code).Contains("mahang", StringComparison.Ordinal)) continue;
            rows.Add(new VariantImportRow(
                code.Trim(),
                name.Trim(),
                NullIfEmpty(Cell(ws, r, skuCol)),
                NullIfEmpty(Cell(ws, r, barcodeCol)),
                NumCell(ws, r, costCol, price: true),
                NumCell(ws, r, priceCol, price: true),
                NumCell(ws, r, stockCol),
                ParseActive(Cell(ws, r, activeCol)),
                present));
        }
        return rows;
    }

    // ===== Sheet đơn vị quy đổi =====

    static List<UnitImportRow> ParseUnitWorkbook(XLWorkbook workbook)
    {
        var ws = workbook.Worksheets.FirstOrDefault(w => IsUnitSheetName((w.Name ?? "").Trim()));
        if (ws == null) return [];
        var headerRow = FindRowWithHeader(ws, h =>
            h.Contains("mahang", StringComparison.Ordinal) || h.Contains("masanpham", StringComparison.Ordinal));
        if (headerRow <= 0) return [];

        var codeCol = -1; var unitCol = -1; var rateCol = -1;
        var priceCol = -1; var directCol = -1; var barcodeCol = -1;
        for (var c = 1; c <= HeaderScanCols; c++)
        {
            var h = Norm(HeaderText(ws, headerRow, c));
            if (h.Length == 0) continue;
            if (codeCol <= 0 && (h.Contains("mahang", StringComparison.Ordinal) ||
                                 h.Contains("masanpham", StringComparison.Ordinal) ||
                                 h.Contains("productcode", StringComparison.Ordinal))) codeCol = c;
            else if (barcodeCol <= 0 && (h.Contains("mavach", StringComparison.Ordinal) ||
                                         h.Contains("barcode", StringComparison.Ordinal))) barcodeCol = c;
            else if (rateCol <= 0 && (h.Contains("quydoi", StringComparison.Ordinal) ||
                                      h.Contains("tyle", StringComparison.Ordinal) ||
                                      h.Contains("conversion", StringComparison.Ordinal) ||
                                      h is "rate")) rateCol = c;
            else if (unitCol <= 0 && (h.Contains("tendonvi", StringComparison.Ordinal) ||
                                      h.Contains("donvi", StringComparison.Ordinal) ||
                                      h.Contains("unitname", StringComparison.Ordinal) ||
                                      h is "dvt" or "uom" or "unit")) unitCol = c;
            else if (priceCol <= 0 && IsPriceHeader(h)) priceCol = c;
            else if (directCol <= 0 && (h.Contains("bantructiep", StringComparison.Ordinal) ||
                                        h.Contains("direct", StringComparison.Ordinal))) directCol = c;
        }
        if (codeCol <= 0 || unitCol <= 0) return [];

        var present = PosImportCols.Code | PosImportCols.Unit;
        if (priceCol > 0) present |= PosImportCols.Price;
        if (directCol > 0) present |= PosImportCols.DirectSale;
        if (barcodeCol > 0) present |= PosImportCols.Barcode;

        var lastRow = ws.LastRowUsed()?.RowNumber() ?? headerRow;
        var rows = new List<UnitImportRow>();
        for (var r = headerRow + 1; r <= lastRow; r++)
        {
            var code = Cell(ws, r, codeCol);
            var unit = Cell(ws, r, unitCol);
            if (string.IsNullOrWhiteSpace(code) || string.IsNullOrWhiteSpace(unit)) continue;
            if (Norm(code).Contains("mahang", StringComparison.Ordinal)) continue;
            var rate = rateCol > 0 ? NumCell(ws, r, rateCol) : 0m;
            rows.Add(new UnitImportRow(
                code.Trim(),
                unit.Trim(),
                rate,
                NumCell(ws, r, priceCol, price: true),
                ParseActive(Cell(ws, r, directCol)),
                NullIfEmpty(Cell(ws, r, barcodeCol)),
                present));
        }
        return rows;
    }

    // ===== Dò tiêu đề =====

    const int HeaderScanRows = 15;
    const int HeaderScanCols = 60;

    /// <summary>Cột tên hàng: «Tên hàng», «Tên món», «Tên sản phẩm», «Mặt hàng», «Sản phẩm», «Món», «Product», «Item»…</summary>
    internal static bool IsNameHeader(string h) =>
        h.Length > 0 &&
        (h.Contains("tenhang", StringComparison.Ordinal) ||
         h.Contains("tenmon", StringComparison.Ordinal) ||
         h.Contains("tensanpham", StringComparison.Ordinal) ||
         h.Contains("tenmathang", StringComparison.Ordinal) ||
         h.Contains("tendichvu", StringComparison.Ordinal) ||
         h.Contains("productname", StringComparison.Ordinal) ||
         h.Contains("itemname", StringComparison.Ordinal) ||
         h is "name" or "ten" or "tensp" or "mon" or "monan" or "mathang" or "sanpham" or "hanghoa" or "product"
             or "item" or "items" or "products" or "menu" or "dichvu");

    internal static bool IsPriceHeader(string h) =>
        h.Length > 0 && !IsCostHeader(h) &&
        (h.StartsWith("giaban", StringComparison.Ordinal) ||
         h.StartsWith("dongia", StringComparison.Ordinal) ||
         h.StartsWith("giale", StringComparison.Ordinal) ||
         h.StartsWith("gianiemyet", StringComparison.Ordinal) ||
         h.StartsWith("giatien", StringComparison.Ordinal) ||
         (h.Contains("giaban", StringComparison.Ordinal) && !Regex.IsMatch(h, "^(chophep|khong|duoc|sua|hien|ngay|ma)")) ||
         h is "gia" or "giavnd" or "giad" or "giadong" or "giak" or "gia1000d" ||
         h.Contains("saleprice", StringComparison.Ordinal) ||
         h.Contains("price", StringComparison.Ordinal));

    internal static bool IsCostHeader(string h) =>
        h.Contains("giavon", StringComparison.Ordinal) ||
        h.Contains("gianhap", StringComparison.Ordinal) ||
        h.Contains("giamua", StringComparison.Ordinal) ||
        h.Contains("cost", StringComparison.Ordinal);

    /// <summary>
    /// Nhiều cột giá («Giá bán buôn», «Giá bán lẻ», «Đơn giá»): lấy giá bán lẻ. Trước đây lấy cột đứng trước, và «PL_Giá bán lẻ» của
    /// Sapo không được nhận nên cả tệp thành giá 0.
    /// </summary>
    static int PriceHeaderScore(string h) =>
        h.Contains("buon", StringComparison.Ordinal) || h.EndsWith("si", StringComparison.Ordinal) ||
        h.Contains("ctv", StringComparison.Ordinal) || h.Contains("daily", StringComparison.Ordinal) ? 1
        : h is "giaban" or "giabanle" || h.EndsWith("giabanle", StringComparison.Ordinal) ||
          h.EndsWith("giaban", StringComparison.Ordinal) ? 4
        : h.Contains("giaban", StringComparison.Ordinal) || h.StartsWith("giale", StringComparison.Ordinal) ? 3
        : 2;

    /// <summary>Dòng tiêu đề trong ~15 dòng đầu: có cột tên hàng (ưu tiên dòng có thêm cột giá / mã / đơn vị…).</summary>
    static int FindHeaderRow(IXLWorksheet ws)
    {
        var lastRow = Math.Min(ws.LastRowUsed()?.RowNumber() ?? HeaderScanRows, HeaderScanRows);
        var nameOnly = -1;

        for (var r = 1; r <= lastRow; r++)
        {
            var hasName = false;
            var others = 0;
            for (var c = 1; c <= HeaderScanCols; c++)
            {
                var h = Norm(HeaderText(ws, r, c));
                if (h.Length == 0) continue;
                if (IsNameHeader(h)) hasName = true;
                else if (KnownHeader(h)) others++;
            }

            if (hasName && others > 0) return r;
            if (hasName && nameOnly < 0) nameOnly = r;
        }

        return nameOnly;
    }

    /// <summary>Dòng tiêu đề đầu tiên (trong ~20 dòng đầu) có một ô khớp <paramref name="match"/>.</summary>
    static int FindRowWithHeader(IXLWorksheet ws, Func<string, bool> match)
    {
        var lastRow = Math.Min(ws.LastRowUsed()?.RowNumber() ?? 20, 20);
        for (var r = 1; r <= lastRow; r++)
        {
            for (var c = 1; c <= HeaderScanCols; c++)
            {
                var h = Norm(HeaderText(ws, r, c));
                if (h.Length > 0 && match(h)) return r;
            }
        }
        return -1;
    }

    static bool KnownHeader(string h)
    {
        var m = new ColumnMap();
        MapHeader(m, h, 1);
        return m.CodeCol > 0 || m.BarcodeCol > 0 || m.CategoryCol > 0 || m.CostCol > 0 || m.PriceCol > 0
               || m.StockCol > 0 || m.UnitCol > 0 || m.TypeCol > 0;
    }

    /// <summary>Chữ tiêu đề; ô nằm trong vùng gộp lấy chữ của ô đầu vùng.</summary>
    static string HeaderText(IXLWorksheet ws, int r, int c)
    {
        var cell = ws.Cell(r, c);
        var text = cell.GetFormattedString();
        if (string.IsNullOrWhiteSpace(text) && cell.IsMerged())
            text = cell.MergedRange()?.FirstCell().GetFormattedString() ?? "";
        return text;
    }

    /// <summary>Tiêu đề gộp dọc nhiều dòng → dữ liệu bắt đầu sau dòng cuối của vùng gộp.</summary>
    static int DataStartRow(IXLWorksheet ws, int headerRow)
    {
        var start = headerRow + 1;
        for (var c = 1; c <= HeaderScanCols; c++)
        {
            var cell = ws.Cell(headerRow, c);
            if (!cell.IsMerged()) continue;
            var last = cell.MergedRange()?.LastRow().RowNumber() ?? headerRow;
            if (last + 1 > start && last - headerRow <= 3) start = last + 1;
        }
        return start;
    }

    static int FindComboHeaderRow(IXLWorksheet ws) => FindRowWithHeader(ws, h =>
        h.Contains("macombo", StringComparison.Ordinal) ||
        (h.Contains("combo", StringComparison.Ordinal) && h.Contains("ma", StringComparison.Ordinal)));

    static ColumnMap BuildColumnMap(IXLWorksheet ws, int headerRow)
    {
        var map = new ColumnMap();
        for (var c = 1; c <= HeaderScanCols; c++)
        {
            var h = Norm(HeaderText(ws, headerRow, c));
            if (h.Length > 0) MapHeader(map, h, c);
        }
        return map;
    }

    /// <summary>Gán cột theo tiêu đề (đã chuẩn hóa bỏ dấu); cột đầu tiên khớp được giữ (không ghi đè).</summary>
    static void MapHeader(ColumnMap map, string h, int c)
    {
        static void Set(ref int field, int col)
        {
            if (field <= 0) field = col;
        }

        // «Size khác» (L=35000; XL=40000) — xét đầu tiên, không lẫn với cột nào khác.
        if (IsOtherSizesHeader(h))
            Set(ref map.OtherSizesCol, c);

        else if (h.Contains("cachtinhtien", StringComparison.Ordinal) || h.Contains("cachtinhgia", StringComparison.Ordinal)
                 || h.Contains("kieutinhtien", StringComparison.Ordinal) || h is "billingmode" or "servicebillingmode")
            Set(ref map.BillingCol, c);

        // Trước «nhóm hàng»: chữ «nhom» trong «Nhóm topping» sẽ bị hiểu là nhóm hàng.
        else if (h.Contains("nhomtopping", StringComparison.Ordinal) || h is "topping" or "toppingchonkem" or "toppingkem" or "toppinggroup" or "toppinggroups")
            Set(ref map.ToppingCol, c);

        // «Bán số lẻ» / «SL thập phân» — xét trước để «ban…» không rơi vào cột khác.
        else if (h.Contains("bansole", StringComparison.Ordinal) || h.Contains("slthapphan", StringComparison.Ordinal) ||
            h.Contains("soluongthapphan", StringComparison.Ordinal) || h.Contains("decimalqty", StringComparison.Ordinal))
            Set(ref map.DecimalQtyCol, c);

        // Cột của phần mềm khác, xét trước vì tên chứa chữ của cột thường («Giá bán ĐVT Lớn», «Mã ĐVT Cơ bản», «Mã HH Liên quan»).
        else if (h.Contains("dvtlon", StringComparison.Ordinal) || h.Contains("donvilon", StringComparison.Ordinal))
        {
            if (h.StartsWith("ma", StringComparison.Ordinal)) Set(ref map.BigUnitCodeCol, c);
            else if (h.StartsWith("gia", StringComparison.Ordinal)) Set(ref map.BigUnitPriceCol, c);
            else Set(ref map.BigUnitCol, c);
        }
        else if (h is "madvtcoban" or "madonvicoban" or "mahangcoban" or "madvtgoc") Set(ref map.BaseUnitCodeCol, c);
        else if (h is "quydoi" or "giatriquydoi" or "tylequydoi" or "tilequydoi" or "hesoquydoi" or "slquydoi") Set(ref map.RateCol, c);
        else if (h.Contains("lienquan", StringComparison.Ordinal)) Set(ref map.RelatedCol, c);
        else if (h is "hangthanhphan" or "mahangthanhphan") Set(ref map.ComponentsCol, c);
        else if (h is "thuoctinh" or "cacthuoctinh") Set(ref map.AttributesCol, c);
        else if (Regex.IsMatch(h, "^thuoctinh[1-9]$")) map.AttrNameCols.TryAdd(h[^1], c);
        else if (Regex.IsMatch(h, "^giatrithuoctinh[1-9]$")) map.AttrValueCols.TryAdd(h[^1], c);
        else if (h.Contains("imei", StringComparison.Ordinal) || h.Contains("quanlyseri", StringComparison.Ordinal)) Set(ref map.SerialCol, c);
        else if (h is "vat" or "thue" or "thuevat" or "vatphantram" or "thuesuat" or "thuesuatvat" or "thuegtgt" or "thuesuatgtgt" or "vatrate" or "taxrate")
            Set(ref map.VatCol, c);

        // «Mã hàng mới» phải xét TRƯỚC «Mã hàng» (chuỗi con) để không nuốt cột mã hàng.
        else if (h.Contains("mahangmoi", StringComparison.Ordinal) ||
            h.Contains("manewcode", StringComparison.Ordinal) ||
            h.Contains("madoithanh", StringComparison.Ordinal) ||
            h.Contains("masanphammoi", StringComparison.Ordinal) ||
            h.Contains("newcode", StringComparison.Ordinal) ||
            h.Contains("newproductcode", StringComparison.Ordinal))
            Set(ref map.NewCodeCol, c);

        else if (h.Contains("mahang", StringComparison.Ordinal) || h.Contains("masanpham", StringComparison.Ordinal) ||
            h.Contains("productcode", StringComparison.Ordinal) || h.Contains("itemcode", StringComparison.Ordinal) ||
            h is "code" or "ma" or "masp" or "mamon" or "mahh" or "sku" or "masku" or "mahanghoa")
            Set(ref map.CodeCol, c);

        else if (h.Contains("mavach", StringComparison.Ordinal) || h.Contains("barcode", StringComparison.Ordinal) ||
                 h is "ean" or "upc" or "ean13")
            Set(ref map.BarcodeCol, c);

        else if (IsNameHeader(h)) Set(ref map.NameCol, c);

        else if (h.Contains("nhomhang", StringComparison.Ordinal) || h.Contains("nhommon", StringComparison.Ordinal) ||
                 h.Contains("category", StringComparison.Ordinal) || h.Contains("danhmuc", StringComparison.Ordinal) ||
                 h.Contains("nganhhang", StringComparison.Ordinal) ||
                 h is "nhom" or "nhomsp" or "nhomsanpham" or "tennhom" or "tennhomsanpham" or "group")
            Set(ref map.CategoryCol, c);

        else if (h.Contains("thuonghieu", StringComparison.Ordinal) || h.Contains("nhanhieu", StringComparison.Ordinal) ||
                 h.Contains("brand", StringComparison.Ordinal)) Set(ref map.BrandCol, c);

        else if (h.Contains("nhacungcap", StringComparison.Ordinal) || h.Contains("supplier", StringComparison.Ordinal) || h is "ncc" or "mancc")
        {
            if (map.SupplierCol <= 0) map.SupplierIsCode = h.StartsWith("ma", StringComparison.Ordinal);
            Set(ref map.SupplierCol, c);
        }

        else if (IsCostHeader(h)) Set(ref map.CostCol, c);

        else if (IsPriceHeader(h))
        {
            var score = PriceHeaderScore(h);
            if (map.PriceCol <= 0 || score > map.PriceScore) (map.PriceCol, map.PriceScore) = (c, score);
        }

        else if (h.Contains("tonthap", StringComparison.Ordinal) || h.Contains("tonnhonhat", StringComparison.Ordinal) ||
                 h.Contains("tontoithieu", StringComparison.Ordinal) || h.Contains("minstock", StringComparison.Ordinal)) Set(ref map.MinStockCol, c);

        else if (h.Contains("toncao", StringComparison.Ordinal) || h.Contains("tonlonnhat", StringComparison.Ordinal) ||
                 h.Contains("tontoida", StringComparison.Ordinal) || h.Contains("maxstock", StringComparison.Ordinal)) Set(ref map.MaxStockCol, c);

        else if (h.Contains("tonkho", StringComparison.Ordinal) || h.Contains("soluongton", StringComparison.Ordinal) ||
                 h.Contains("stock", StringComparison.Ordinal) || h.Contains("onhand", StringComparison.Ordinal) ||
                 h is "ton" or "slton" or "tondauky" or "soluong" or "sl" or "qty" or "quantity")
            Set(ref map.StockCol, c);

        // «Đơn vị khối lượng» (kg) của Sapo không phải đơn vị bán.
        else if (h.Contains("khoiluong", StringComparison.Ordinal) || h.Contains("trongluong", StringComparison.Ordinal))
        {
            if (!h.StartsWith("donvi", StringComparison.Ordinal)) Set(ref map.WeightCol, c);
        }

        else if (h.Contains("donvi", StringComparison.Ordinal) || h.Contains("unit", StringComparison.Ordinal) ||
                 h is "dvt" or "uom")
            Set(ref map.UnitCol, c);

        else if (h.Contains("loaihang", StringComparison.Ordinal) || h.Contains("type", StringComparison.Ordinal) ||
                 h is "kieuhang" or "loaisp")
            Set(ref map.TypeCol, c);

        else if (h is "loaisanpham" or "loaimathang" or "loai") Set(ref map.TypeOrCategoryCol, c);

        else if (h.Contains("bantructiep", StringComparison.Ordinal) || h.Contains("direct", StringComparison.Ordinal)) Set(ref map.DirectSaleCol, c);

        else if (h.Contains("weight", StringComparison.Ordinal)) Set(ref map.WeightCol, c);

        else if (h.Contains("vitri", StringComparison.Ordinal) || h.Contains("location", StringComparison.Ordinal)) Set(ref map.LocationCol, c);

        else if (h.Contains("mota", StringComparison.Ordinal) || h.Contains("description", StringComparison.Ordinal) ||
                 h is "ghichu" or "note")
            Set(ref map.DescCol, c);

        else if (h.Contains("mayin", StringComparison.Ordinal) || h.Contains("printer", StringComparison.Ordinal)) Set(ref map.PrinterCol, c);
        else if (h.Contains("dangkd", StringComparison.Ordinal) || h.Contains("dangkinhdoanh", StringComparison.Ordinal) ||
                 h.Contains("dangban", StringComparison.Ordinal) ||
                 h.Contains("trangthai", StringComparison.Ordinal) ||
                 h.Contains("isactive", StringComparison.Ordinal) ||
                 h.Contains("active", StringComparison.Ordinal))
            Set(ref map.IsActiveCol, c);
        else if (h is "anh" or "hinh" or "photo" or "picture" ||
                 h.Contains("hinhanh") ||
                 h.Contains("linkanh") ||
                 h.Contains("linkhinh") ||
                 h.Contains("urlanh") ||
                 h.Contains("anhsp") || h.Contains("anhsanpham") || h.Contains("anhdaidien") ||
                 h.Contains("imageurl") ||
                 h.Contains("image"))
            Set(ref map.ImageCol, c);
    }

    static ComboColumnMap BuildComboColumnMap(IXLWorksheet ws, int headerRow)
    {
        var map = new ComboColumnMap();
        for (var c = 1; c <= 10; c++)
        {
            var h = Norm(ws.Cell(headerRow, c).GetFormattedString());
            if (h.Contains("macombo", StringComparison.Ordinal) ||
                (h.Contains("combo", StringComparison.Ordinal) && h.Contains("ma", StringComparison.Ordinal)))
                map.ComboCodeCol = c;
            else if (h.Contains("mathanhphan", StringComparison.Ordinal) ||
                     h.Contains("thanhphan", StringComparison.Ordinal) ||
                     h.Contains("component", StringComparison.Ordinal))
                map.ComponentCodeCol = c;
            else if (h.Contains("soluong", StringComparison.Ordinal) ||
                     h == "sl" ||
                     h.Contains("qty", StringComparison.Ordinal) ||
                     h.Contains("quantity", StringComparison.Ordinal))
                map.QtyCol = c;
        }

        return map;
    }

    // ===== Đọc ô =====

    static string Cell(IXLWorksheet ws, int row, int col) =>
        col > 0 ? ws.Cell(row, col).GetFormattedString().Trim() : "";

    static string ImageCell(IXLWorksheet ws, int row, int col)
    {
        if (col <= 0) return "";
        var cell = ws.Cell(row, col);
        var text = cell.GetFormattedString().Trim();
        if (cell.HasHyperlink)
        {
            var link = cell.GetHyperlink().ExternalAddress?.AbsoluteUri
                       ?? cell.GetHyperlink().InternalAddress ?? "";
            if (link.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
                link.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                return NormalizeImageLink(link);
        }
        if (text.Length > 0) return NormalizeImageLink(FirstImage(text));
        return "";
    }

    /// <summary>Link public-serve / serve của hàng khác → path lưu DB. URL ngoài giữ nguyên.</summary>
    static string NormalizeImageLink(string raw)
    {
        var s = raw.Trim();
        if (s.Length == 0) return "";
        if (!s.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            && !s.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            return s.TrimStart('/');
        if (!Uri.TryCreate(s, UriKind.Absolute, out var uri)) return s;
        var host = uri.Host;
        if (host.Contains("drive.google.com", StringComparison.OrdinalIgnoreCase) ||
            host.Contains("docs.google.com", StringComparison.OrdinalIgnoreCase))
        {
            var segs = uri.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
            var fileIdx = Array.FindIndex(segs, x => x.Equals("d", StringComparison.OrdinalIgnoreCase));
            if (fileIdx >= 0 && fileIdx + 1 < segs.Length)
                return $"https://drive.google.com/uc?export=view&id={segs[fileIdx + 1]}";
            var id = "";
            var q = uri.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries);
            foreach (var part in q)
            {
                var eq = part.IndexOf('=');
                if (eq <= 0) continue;
                if (part[..eq].Equals("id", StringComparison.OrdinalIgnoreCase))
                    id = Uri.UnescapeDataString(part[(eq + 1)..]);
            }
            if (id.Length > 0)
                return $"https://drive.google.com/uc?export=view&id={id}";
        }
        var query = uri.Query;
        if (query.Contains("path=", StringComparison.OrdinalIgnoreCase))
        {
            var parts = query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries);
            foreach (var part in parts)
            {
                var eq = part.IndexOf('=');
                if (eq <= 0) continue;
                if (!part[..eq].Equals("path", StringComparison.OrdinalIgnoreCase)) continue;
                var path = Uri.UnescapeDataString(part[(eq + 1)..]).Trim().TrimStart('/');
                if (path.Length > 0) return path;
            }
        }
        var abs = uri.AbsolutePath.TrimStart('/');
        if (abs.StartsWith("stores/", StringComparison.OrdinalIgnoreCase)
            || abs.StartsWith("uploads/", StringComparison.OrdinalIgnoreCase)
            || abs.Contains("uploads/pos-products", StringComparison.OrdinalIgnoreCase))
            return abs;
        return s;
    }

    static string Norm(string s)
    {
        if (string.IsNullOrWhiteSpace(s)) return string.Empty;
        var sb = new StringBuilder(s.Length);
        foreach (var ch in s.Trim().ToLowerInvariant().Normalize(NormalizationForm.FormD))
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) == UnicodeCategory.NonSpacingMark)
                continue;
            sb.Append(ch);
        }

        return Regex.Replace(
            sb.ToString().Replace('đ', 'd').Replace('Đ', 'd'),
            @"[^a-z0-9]",
            "");
    }

    /// <summary>
    /// Số trong ô: ô kiểu số lấy thẳng giá trị (không qua chữ hiển thị «25.000 ₫»); ô chữ đọc kiểu Việt Nam
    /// («25.000» / «25,000đ» = 25000, «1,5» = 1.5, giá «35k» / «1tr2»).
    /// </summary>
    static decimal NumCell(IXLWorksheet ws, int row, int col, bool price = false)
    {
        if (col <= 0) return 0;
        var cell = ws.Cell(row, col);
        try
        {
            if (cell.DataType == XLDataType.Number && cell.TryGetValue<double>(out var d)
                && !double.IsNaN(d) && !double.IsInfinity(d) && Math.Abs(d) < 1e15)
                return (decimal)d;
        }
        catch (Exception)
        {
            // Công thức lỗi… → đọc theo chữ hiển thị.
        }
        return ParseDec(cell.GetFormattedString(), price);
    }

    /// <summary>Tiêu đề cột «Size khác» (đã chuẩn hóa): «Size khác», «Các size», «Size», «Sizes».</summary>
    internal static bool IsOtherSizesHeader(string h) =>
        h.StartsWith("sizekhac", StringComparison.Ordinal) ||
        h.StartsWith("cacsize", StringComparison.Ordinal) ||
        h is "size" or "sizes" or "othersizes";

    static readonly Regex OtherSizePart = new(@"^(?<name>.+?)\s*[=:]\s*(?<price>.+)$", RegexOptions.CultureInvariant);

    /// <summary>
    /// Ô «Size khác»: «L=35000; XL=40000» (cũng nhận «L: 35.000», «L=35k», xuống dòng thay «;»).
    /// Phẩy KHÔNG phải dấu ngăn vì giá hay gõ «35,000». Trả size hợp lệ + lỗi từng phần (bỏ phần lỗi).
    /// </summary>
    internal static (List<(string Name, decimal Price)> Sizes, List<string> Errors) ParseOtherSizes(string? text)
    {
        var sizes = new List<(string Name, decimal Price)>();
        var errors = new List<string>();
        if (string.IsNullOrWhiteSpace(text)) return (sizes, errors);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var raw in text.Split(new[] { ';', '\n', '\r', '|' }, StringSplitOptions.RemoveEmptyEntries))
        {
            var part = raw.Trim();
            if (part.Length == 0) continue;
            var m = OtherSizePart.Match(part);
            if (!m.Success)
            {
                errors.Add($"«{part}» thiếu giá — ghi dạng L=35000");
                continue;
            }
            var name = m.Groups["name"].Value.Trim();
            var priceText = m.Groups["price"].Value.Trim();
            var price = ParseDec(priceText, price: true);
            if (name.Length == 0 || name.Length > 100)
            {
                errors.Add($"«{part}»: tên size trống hoặc dài quá 100 ký tự");
                continue;
            }
            if (price <= 0 && !Regex.IsMatch(priceText, @"^0+$"))
            {
                errors.Add($"«{part}»: không đọc được giá");
                continue;
            }
            if (price < 0)
            {
                errors.Add($"«{part}»: giá âm");
                continue;
            }
            if (!seen.Add(name))
            {
                errors.Add($"size «{name}» ghi hai lần — lấy lần đầu");
                continue;
            }
            sizes.Add((name, price));
        }
        return (sizes, errors);
    }

    /// <summary>Ghi ô «Size khác» từ danh sách size (giá số nguyên, không dấu nghìn) — nhập lại đọc đúng.</summary>
    internal static string FormatOtherSizes(IEnumerable<(string Name, decimal Price)> sizes) =>
        string.Join("; ", sizes.Select(x =>
            $"{x.Name.Trim()}={x.Price.ToString("0.##", CultureInfo.InvariantCulture)}"));

    internal static decimal ParseDec(string? s, bool price = false)
    {
        if (string.IsNullOrWhiteSpace(s)) return 0;
        var t = s.Trim();
        var negative = t.StartsWith('-') || (t.StartsWith('(') && t.EndsWith(')'));
        t = t.Trim('-', '(', ')', ' ');
        if (price)
        {
            var p = ZKTecoADMS.Api.Services.MenuPriceParser.Parse(t);
            if (p.Value is decimal pv && p.Flag is not ZKTecoADMS.Api.Services.MenuPriceFlag.Unreadable)
                return negative ? -pv : pv;
        }
        // Số lượng / trọng lượng: lấy số đầu chuỗi («10 cái», «1,5 kg»).
        var m = Regex.Match(t.Replace(" ", ""), @"^\d+(?:[.,]\d+)*");
        if (!m.Success) return 0;
        var v = ParseQtyText(m.Value) ?? 0;
        return negative ? -v : v;
    }

    /// <summary>
    /// SL gõ dạng chữ theo kiểu Việt Nam: phẩy là thập phân («0,250» = 0,25; «1,5» = 1,5), chấm nhóm nghìn
    /// («1.000» = 1000), có cả hai thì dấu sau cùng là thập phân. Trước đây dùng bộ đọc giá nên «0,250» thành 250.
    /// </summary>
    internal static decimal? ParseQtyText(string s)
    {
        if (string.IsNullOrEmpty(s)) return null;
        var hasDot = s.Contains('.');
        var hasComma = s.Contains(',');
        string norm;
        if (hasDot && hasComma)
        {
            var dec = Math.Max(s.LastIndexOf('.'), s.LastIndexOf(','));
            norm = s[..dec].Replace(".", "").Replace(",", "") + "." + s[(dec + 1)..];
        }
        else if (hasComma)
            norm = s.Count(c => c == ',') == 1 ? s.Replace(',', '.') : s.Replace(",", "");
        else if (hasDot)
            norm = Regex.IsMatch(s, @"^\d{1,3}(\.\d{3})+$") ? s.Replace(".", "") : s;
        else norm = s;
        return decimal.TryParse(norm, System.Globalization.NumberStyles.AllowDecimalPoint,
            System.Globalization.CultureInfo.InvariantCulture, out var d) ? d : null;
    }

    /// <summary>
    /// Ô Có / Không: nhận cách người dùng hay gõ («x», «✓», «Đúng», «Đang bán» / «Ngừng bán», «0» / «1»). null = trống hoặc không rõ.
    /// Trước đây «Ngừng bán», «Ngừng kinh doanh» không được nhận nên hàng đã nghỉ vẫn mở bán.
    /// </summary>
    internal static bool? ParseActive(string s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        if (s.Trim() is "✓" or "✔" or "☑" or "√") return true;
        if (s.Trim() is "✗" or "✘" or "☐" or "×") return false;
        var n = Norm(s);
        if (n.Contains("ngung", StringComparison.Ordinal) || n.StartsWith("ngunban", StringComparison.Ordinal)
            || n.StartsWith("khong", StringComparison.Ordinal) || n.StartsWith("tamngung", StringComparison.Ordinal)
            || n.StartsWith("hetban", StringComparison.Ordinal) || n.StartsWith("nghi", StringComparison.Ordinal)
            || n is "ko" or "k" or "no" or "n" or "false" or "0" or "sai" or "inactive" or "an" or "off")
            return false;
        if (n.StartsWith("dang", StringComparison.Ordinal) || n.StartsWith("conban", StringComparison.Ordinal)
            || n is "co" or "c" or "yes" or "y" or "true" or "1" or "x" or "v" or "dung" or "hoatdong" or "active" or "ban" or "on" or "ok")
            return true;
        return null;
    }

    static string? NullIfEmpty(string s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();

    /// <summary>Kiểm tra dòng trước khi tạo / sửa hàng (không để entity dở dang vào DbContext). Null = hợp lệ.</summary>
    internal static string? ValidateRow(ImportRow row)
    {
        if (string.IsNullOrWhiteSpace(row.Name)) return "thiếu tên hàng";
        if (row.Name.Trim().Length > 500) return "tên hàng dài quá 500 ký tự";
        if (row.ProductCode?.Trim().Length > 50) return "mã hàng dài quá 50 ký tự";
        if (row.NewProductCode?.Trim().Length > 50) return "mã hàng mới dài quá 50 ký tự";
        if (row.Barcode?.Trim().Length > 50) return "mã vạch dài quá 50 ký tự";
        if (row.BaseUnitName.Trim().Length > 100) return "đơn vị dài quá 100 ký tự";
        if (row.CategoryName?.Trim().Length > 200) return "tên nhóm hàng dài quá 200 ký tự";
        if (row.BasePrice < 0) return "giá bán âm";
        if (row.CostPrice < 0) return "giá vốn âm";
        if (row.BasePrice > 100_000_000_000m || row.CostPrice > 100_000_000_000m) return "giá quá lớn";
        if (row.MinStockQty < 0 || row.MaxStockQty < 0) return "tồn thấp / tồn cao âm";
        return null;
    }

    /// <summary>
    /// Hàng đã có ứng với dòng Excel: theo mã hàng, rồi mã vạch; dòng KHÔNG ghi mã hàng / mã vạch thì theo tên giống hệt
    /// (không phân biệt hoa thường / khoảng trắng, giữ dấu) — nhập lại file không có cột mã không nhân đôi hàng.
    /// </summary>
    internal static T? MatchExisting<T>(
        ImportRow row,
        IReadOnlyDictionary<string, T> byCode,
        IReadOnlyDictionary<string, T> byBarcode,
        IReadOnlyDictionary<string, T> byNameKey) where T : class
    {
        if (!string.IsNullOrWhiteSpace(row.ProductCode))
            return byCode.TryGetValue(row.ProductCode.Trim(), out var c) ? c
                : !string.IsNullOrWhiteSpace(row.Barcode) && byBarcode.TryGetValue(row.Barcode.Trim(), out var cb) ? cb
                : null;
        // Có mã vạch mà chưa có → hàng mới (cùng tên khác mã vạch là hàng khác, vd nhiều quy cách).
        if (!string.IsNullOrWhiteSpace(row.Barcode))
            return byBarcode.TryGetValue(row.Barcode.Trim(), out var b) ? b : null;
        return byNameKey.TryGetValue(ZKTecoADMS.Api.Services.PosProductNameMatch.ExactKey(row.Name), out var n) ? n : null;
    }
}
