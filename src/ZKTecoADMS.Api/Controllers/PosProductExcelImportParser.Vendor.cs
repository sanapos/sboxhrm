using System.Globalization;
using System.Text.RegularExpressions;
using ClosedXML.Excel;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Tệp hàng hóa KHÔNG do SBOX xuất ra: KiotViet, POS365, Sapo và bảng giá tự gõ. Trước 26/12/2026 các tệp này nhập «thành công»
/// mà sai: POS365 «Loại hàng» 1/2/3 bị hiểu lệch một bậc (hàng hóa → dịch vụ, mất tồn; combo → nguyên liệu, không bán được),
/// thùng / lon thành hai mặt hàng nên tồn tính đôi, dòng «Tổng cộng» / «Người lập» thành hàng hóa — tất cả không một câu báo.
/// </summary>
internal static partial class PosProductExcelImportParser
{
    /// <summary>
    /// Mã tạm trỏ tới một dòng của sheet hàng: đơn vị / biến thể / thành phần đọc từ cùng dòng dùng mã này vì hàng có thể
    /// chưa có mã (hệ thống cấp khi nhập). Nơi nhập đổi về mã hàng thật.
    /// </summary>
    public const string RowRefPrefix = "#dong:";

    public static bool IsRowRef(string? code) => code != null && code.StartsWith(RowRefPrefix, StringComparison.Ordinal);

    /// <summary>Phần đọc thêm từ sheet hàng, ngoài danh sách hàng.</summary>
    internal sealed class SheetExtras
    {
        public List<ComboLineImportRow> Combos { get; } = [];
        public List<VariantImportRow> Variants { get; } = [];
        public List<UnitImportRow> Units { get; } = [];
        public List<string> Warnings { get; } = [];
    }

    /// <summary>Dòng hàng + các cột chỉ có ở tệp của phần mềm khác.</summary>
    sealed class RowMeta
    {
        public required ImportRow Row { get; set; }
        public string? RelatedCode;
        public string? BaseUnitCode;
        public decimal Rate;
        public List<(string Name, string Value)> Attributes = [];
        public string? Components;
        public string? BigUnitName;
        public string? BigUnitCode;
        public decimal BigUnitPrice;
        public bool Dropped;
        public string Where => $"dòng {Row.Line}";
    }

    /// <summary>«a, b, c và 12 dòng nữa» — cảnh báo gộp, không tràn màn hình khi tệp có hàng nghìn dòng.</summary>
    internal static string Sample(IReadOnlyCollection<string> items, int max = 6) =>
        string.Join("; ", items.Take(max)) + (items.Count > max ? $" … và {items.Count - max} dòng nữa" : "");

    // ===== Cột «Loại hàng» =====

    /// <summary>Loại hàng theo chữ; null = không phải tên loại hàng.</summary>
    internal static PosProductType? TypeFromText(string? text)
    {
        var n = Norm(text ?? "");
        if (n.Length == 0) return null;
        if (n is "hanghoa" or "hangthuong" or "sanpham" or "sanphamthuong" or "goods" or "product" or "chebien" or "hangchebien"
            or "hangsanxuat")
            return PosProductType.Goods;
        if (n.StartsWith("dichvu", StringComparison.Ordinal) || n is "service") return PosProductType.Service;
        if (n.StartsWith("combo", StringComparison.Ordinal) || n is "hangcombo" or "donggoi" or "sanphamcombo") return PosProductType.Combo;
        if (n.Contains("nguyenvatlieu", StringComparison.Ordinal) || n is "nvl" or "nguyenlieu" or "material") return PosProductType.Material;
        if (n.StartsWith("topping", StringComparison.Ordinal) || n is "monthem") return PosProductType.Topping;
        return null;
    }

    /// <summary>Số loại hàng của tệp POS365: 1 = Hàng hóa, 2 = Dịch vụ, 3 = Combo. SBOX luôn ghi bằng chữ nên không lẫn.</summary>
    static PosProductType? TypeFromNumber(string text) => text.Trim() switch
    {
        "0" or "1" => PosProductType.Goods,
        "2" => PosProductType.Service,
        "3" => PosProductType.Combo,
        _ => null,
    };

    /// <summary>«Loại sản phẩm» là loại hàng ở tệp này, là nhóm hàng ở tệp khác (Sapo) — xem nội dung cột rồi quyết định.</summary>
    static void ResolveTypeOrCategory(IXLWorksheet ws, ColumnMap cols, int firstRow, int lastRow)
    {
        if (cols.TypeOrCategoryCol <= 0) return;
        var seen = 0;
        var typed = 0;
        for (var r = firstRow; r <= lastRow && seen < 200; r++)
        {
            var t = Cell(ws, r, cols.TypeOrCategoryCol);
            if (t.Length == 0) continue;
            seen++;
            if (TypeFromText(t) != null) typed++;
        }
        if (seen == 0) return;
        if (typed * 2 >= seen)
        {
            if (cols.TypeCol <= 0) cols.TypeCol = cols.TypeOrCategoryCol;
        }
        else if (cols.CategoryCol <= 0) cols.CategoryCol = cols.TypeOrCategoryCol;
    }

    // ===== Dòng không phải hàng =====

    static readonly HashSet<string> TotalNames = new(StringComparer.Ordinal)
    {
        "tong", "cong", "tongcong", "tongso", "tongtien", "tonggiatri", "tongsoluong", "tongcongtien", "tongcongso", "total",
        "grandtotal", "sum",
    };

    internal static bool IsTotalLabel(string text) => TotalNames.Contains(Norm(text));

    static readonly Regex FooterName = new(
        @"^(nguoilap|nguoikiem|ketoantruong|thukho|giamdoc|kyten|kyvaghiro|ngay\d*thang|ngaylap|ngayin|luuy|sotienbangchu|bangchu)",
        RegexOptions.CultureInvariant);

    static readonly Regex NumberedHeading = new(@"^\s*(?:[IVXLC]{1,5}|[A-Z]|\d{1,2})\s*[\.\)\-/:]\s*\S", RegexOptions.CultureInvariant);

    static bool IsAllUpper(string s)
    {
        var letters = s.Where(char.IsLetter).ToList();
        return letters.Count >= 3 && letters.All(char.IsUpper);
    }

    /// <summary>Các ô có chữ trong dòng (tối đa hai là đủ để biết «chỉ có một ô»).</summary>
    static List<IXLCell> FilledCells(IXLWorksheet ws, int row, int lastCol)
    {
        var list = new List<IXLCell>();
        for (var c = 1; c <= lastCol && list.Count < 2; c++)
        {
            var cell = ws.Cell(row, c);
            if (cell.GetFormattedString().Trim().Length > 0) list.Add(cell);
        }
        return list;
    }

    /// <summary>
    /// Dòng tiêu đề nhóm giữa bảng giá («I. NƯỚC NGỌT», ô gộp ngang, chữ đậm / in hoa khác các dòng hàng). Chỉ gọi khi cả dòng có
    /// đúng một ô có chữ và sheet không có cột nhóm hàng.
    /// </summary>
    static bool LooksLikeHeading(IXLWorksheet ws, IXLCell cell, bool mostlyUpper, bool mostlyBold)
    {
        var text = cell.GetFormattedString().Trim();
        if (cell.IsMerged() && cell.MergedRange()?.ColumnCount() > 1) return true;
        if (NumberedHeading.IsMatch(text)) return true;
        var n = Norm(text);
        if (n.StartsWith("nhom", StringComparison.Ordinal) || n.StartsWith("danhmuc", StringComparison.Ordinal)) return true;
        if (!mostlyUpper && IsAllUpper(text)) return true;
        return !mostlyBold && cell.Style.Font.Bold;
    }

    /// <summary>«I. NƯỚC NGỌT:» → «NƯỚC NGỌT».</summary>
    static string HeadingText(string text) =>
        Regex.Replace(text.Trim(), @"^\s*(?:(?:[IVXLC]{1,5}|[A-Z]|\d{1,2})\s*[\.\)\-/:]|(?i:nhóm(?:\s+hàng)?|danh mục)\s*:)\s*", "").Trim(' ', ':', '-');

    // ===== Giá trị riêng =====

    /// <summary>Giá: báo riêng ô có chữ mà không đọc được thành giá («năm nghìn», «liên hệ») — trước đây lặng lẽ thành 0.</summary>
    static decimal PriceCell(IXLWorksheet ws, int row, int col, out string? unread)
    {
        unread = null;
        var v = NumCell(ws, row, col, price: true);
        if (v != 0 || col <= 0) return v;
        var text = Cell(ws, row, col);
        if (text.Length == 0 || Regex.IsMatch(text, @"^[\s\-–0.,đ₫]*$") || Regex.IsMatch(text, @"^0+([.,]0+)?\s*(đ|₫|vnd|vnđ|đồng)?$",
                RegexOptions.IgnoreCase))
            return 0;
        unread = text;
        return 0;
    }

    /// <summary>«8», «8%», 0,08 (ô định dạng %), «KCT» / «Không chịu thuế». null = ô trống hoặc không đọc được → giữ mặc định.</summary>
    internal static (decimal? Rate, bool Exempt) ParseVat(IXLCell cell)
    {
        if (cell.DataType == XLDataType.Number && cell.TryGetValue<double>(out var d))
        {
            var v = (decimal)d;
            // 0,08 là 8% khi ô định dạng phần trăm; 1 trong ô thường là 1% (thuế khoán), không phải 100%.
            if (v is > 0 and < 1 || (cell.Style.NumberFormat.Format?.Contains('%') == true && v <= 1)) v *= 100;
            return v is >= 0 and <= 100 ? (Math.Round(v, 2), false) : (null, false);
        }
        return ParseVat(cell.GetFormattedString());
    }

    internal static (decimal? Rate, bool Exempt) ParseVat(string? text)
    {
        var t = text?.Trim() ?? "";
        if (t.Length == 0) return (null, false);
        var n = Norm(t);
        if (n is "kct" or "khongchiuthue" or "kkknt" or "khongthue" or "mienthue") return (0, true);
        var m = Regex.Match(t, @"^\s*(\d{1,3}(?:[.,]\d{1,2})?)\s*%?\s*$");
        if (!m.Success) return (null, false);
        var v = decimal.Parse(m.Groups[1].Value.Replace(',', '.'), CultureInfo.InvariantCulture);
        return v <= 100 ? (v, false) : (null, false);
    }

    /// <summary>Ô nhiều link ảnh («url1,url2») → link đầu tiên (mỗi hàng giữ một ảnh).</summary>
    static string FirstImage(string raw)
    {
        var m = Regex.Match(raw, @"^\s*(https?://.+?)(?=\s*[,;|\s]\s*https?://|\s*$)", RegexOptions.IgnoreCase | RegexOptions.Singleline);
        return m.Success ? m.Groups[1].Value.Trim() : raw;
    }

    /// <summary>
    /// Một ô nhiều mã («8934804027784,8934804057149» của POS365): mã đầu là mã hàng, mã thứ hai là mã vạch, còn lại không có chỗ chứa.
    /// </summary>
    internal static (string? Code, string? Second, int Lost) SplitCodes(string? raw)
    {
        var t = raw?.Trim();
        if (string.IsNullOrEmpty(t) || !t.Contains(',')) return (t, null, 0);
        var parts = t.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        if (parts.Count == 0 || parts.Any(p => !Regex.IsMatch(p, @"^[A-Za-z0-9._\-]{3,50}$"))) return (t, null, 0);
        return (parts[0], parts.Count > 1 ? parts[1] : null, Math.Max(0, parts.Count - 2));
    }

    /// <summary>«SIZE:M|MÀU:Đỏ» (KiotViet) → các cặp thuộc tính; chữ không có dấu «:» thành thuộc tính tên «Loại».</summary>
    internal static List<(string Name, string Value)> ParseAttributes(string? text)
    {
        var list = new List<(string, string)>();
        foreach (var part in (text ?? "").Split(['|', ';', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            var i = part.IndexOf(':');
            var name = i > 0 ? part[..i].Trim() : "Loại";
            var value = i > 0 ? part[(i + 1)..].Trim() : part.Trim(':', ' ');
            if (value.Length > 0 && !name.StartsWith('_') && list.All(x => !x.Item1.Equals(name, StringComparison.OrdinalIgnoreCase)))
                list.Add((name, value));
        }
        return list;
    }

    static readonly Regex ComponentPart = new(@"^(?<code>.+?)\s*[:=×*]\s*(?<qty>\d+(?:[.,]\d+)*)$", RegexOptions.CultureInvariant);

    /// <summary>«SP000001:2|SP000008:1» → thành phần combo (thiếu số lượng = 1).</summary>
    internal static List<(string Code, decimal Qty)> ParseComponents(string? text) =>
        // Dấu phẩy vừa ngăn món vừa là phần thập phân («SP9:0,5»): chỉ ngắt khi sau nó còn một cặp «mã:số lượng».
        Regex.Split(text ?? "", (text ?? "").Contains(':') ? @"[|;\n]|,(?=[^,|;:\n]*:)" : @"[|;,\n]")
        .Select(p => p.Trim()).Where(p => p.Length > 0)
        .Select(p => ComponentPart.Match(p) is { Success: true } m
            ? (m.Groups["code"].Value.Trim(), ParseQtyText(m.Groups["qty"].Value) is decimal q and > 0 ? q : 1m)
            : (p, 1m))
        .Where(x => x.Item1.Length is > 0 and <= 50)
        .ToList();

    // ===== Nối các dòng liên quan =====

    static bool SameText(string? a, string? b) => string.Equals(a?.Trim(), b?.Trim(), StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Nhiều dòng của tệp phần mềm khác là MỘT mặt hàng: thùng trỏ về lon («Mã ĐVT Cơ bản»), áo M / áo L trỏ về nhau («Mã HH Liên
    /// quan»). Gộp về một hàng + đơn vị / biến thể; để rời thì tồn tính đôi và bán thùng không trừ lon.
    /// </summary>
    static void LinkVendorRows(List<RowMeta> metas, SheetExtras extras)
    {
        var byCode = new Dictionary<string, RowMeta>(StringComparer.OrdinalIgnoreCase);
        foreach (var m in metas)
            if (!string.IsNullOrWhiteSpace(m.Row.ProductCode)) byCode.TryAdd(m.Row.ProductCode, m);
        // Mã của dòng đã gộp → hàng đang giữ nó (kèm hệ số quy đổi), để thành phần combo trỏ đúng chỗ.
        var alias = new Dictionary<string, (string Target, decimal Rate)>(StringComparer.OrdinalIgnoreCase);

        // 1. Biến thể: cùng «Mã HH Liên quan», không có cột đó thì các dòng liền nhau cùng tên có thuộc tính.
        var groups = new List<List<RowMeta>>();
        if (metas.Any(m => m.RelatedCode != null))
            groups.AddRange(metas.Where(m => m.BaseUnitCode == null)
                .GroupBy(m => m.RelatedCode ?? m.Row.ProductCode ?? m.Row.RowKey!, StringComparer.OrdinalIgnoreCase)
                .Select(g => g.ToList()));
        else
        {
            List<RowMeta>? run = null;
            foreach (var m in metas.Where(m => m.Attributes.Count > 0 && m.BaseUnitCode == null))
            {
                if (run != null && SameText(run[0].Row.Name, m.Row.Name)) run.Add(m);
                else groups.Add(run = [m]);
            }
        }
        var merged = 0;
        foreach (var g in groups)
        {
            var withAttr = g.Where(m => m.Attributes.Count > 0).ToList();
            if (withAttr.Count == 0) continue;
            if (g.Count == 1)
            {
                var only = g[0];
                only.Row = only.Row with { Name = $"{only.Row.Name} - {string.Join(" - ", only.Attributes.Select(a => a.Value))}" };
                continue;
            }
            var head = g.FirstOrDefault(m => m.RelatedCode == null) ?? g[0];
            foreach (var m in withAttr)
            {
                extras.Variants.Add(new VariantImportRow(
                    head.Row.RowKey!, string.Join(" / ", m.Attributes.Select(a => a.Value)), m.Row.ProductCode, m.Row.Barcode,
                    m.Row.CostPrice, m.Row.BasePrice, m.Row.OnHandQty, m.Row.IsActive,
                    m.Row.Present & (PosImportCols.Name | PosImportCols.Barcode | PosImportCols.Cost | PosImportCols.Price
                                     | PosImportCols.Stock | PosImportCols.IsActive),
                    $"Dòng {m.Row.Line} «{m.Row.Name}»", m.Attributes));
                if (m != head)
                {
                    m.Dropped = true;
                    merged++;
                    if (m.Row.ProductCode != null) alias.TryAdd(m.Row.ProductCode, (head.Row.RowKey!, 1));
                }
            }
            // Tồn và mã vạch nằm ở biến thể; hàng cha không ghi tồn (hệ thống cộng từ biến thể).
            head.Row = head.Row with
            {
                Barcode = null, OnHandQty = 0,
                IsActive = g.Any(m => m.Row.IsActive == true) ? true : head.Row.IsActive,
                Present = head.Row.Present & ~(PosImportCols.Barcode | PosImportCols.Stock),
            };
        }
        if (merged > 0)
            extras.Warnings.Add($"{merged} dòng là size / màu của mặt hàng khác trong tệp — đã gộp thành biến thể của mặt hàng đó, tồn ghi theo từng biến thể.");

        // 2. Đơn vị quy đổi ghi thành dòng riêng («Mã ĐVT Cơ bản»): tồn của dòng này là tồn đã quy đổi, KHÔNG cộng thêm.
        var unitRows = 0;
        foreach (var m in metas.Where(m => !m.Dropped && m.BaseUnitCode != null && !SameText(m.BaseUnitCode, m.Row.ProductCode)))
        {
            var target = m.BaseUnitCode!;
            string? baseUnit = null;
            if (byCode.TryGetValue(target, out var b))
            {
                baseUnit = b.Row.BaseUnitName;
                target = b.Dropped && alias.TryGetValue(b.Row.ProductCode!, out var parent) ? parent.Target : b.Row.RowKey!;
            }
            var rate = m.Rate > 0 ? m.Rate : 1;
            extras.Units.Add(new UnitImportRow(target, UnitLabel(m.Row.BaseUnitName, baseUnit, rate), rate, m.Row.BasePrice, m.Row.IsDirectSale,
                m.Row.Barcode ?? m.Row.ProductCode, m.Row.Present & PosImportCols.Price | PosImportCols.Barcode | PosImportCols.DirectSale,
                $"Dòng {m.Row.Line}"));
            if (m.Row.ProductCode != null) alias[m.Row.ProductCode] = (m.BaseUnitCode!, rate);
            m.Dropped = true;
            unitRows++;
        }
        if (unitRows > 0)
            extras.Warnings.Add($"{unitRows} dòng là đơn vị quy đổi (thùng, lốc…) — đã gộp vào mặt hàng gốc, không tạo hàng riêng. "
                                + "Tồn của các dòng này là số đã quy đổi nên không cộng thêm.");

        // 3. «ĐVT Lớn» ghi cùng dòng (POS365).
        var rateOne = new List<string>();
        foreach (var m in metas.Where(m => !m.Dropped && !string.IsNullOrWhiteSpace(m.BigUnitName)))
        {
            var rate = m.Rate > 0 ? m.Rate : 1;
            if (rate == 1) rateOne.Add($"{m.Where} «{m.Row.Name}»");
            // «Mã ĐVT Lớn» hay bị gõ tên đơn vị («Thùng») — chỉ nhận khi giống mã.
            var code = SplitCodes(m.BigUnitCode).Code;
            if (code != null && (!Regex.IsMatch(code, @"^[A-Za-z0-9._\-]{6,50}$") || !code.Any(char.IsDigit)
                                 || SameText(code, m.Row.ProductCode) || SameText(code, m.Row.Barcode))) code = null;
            extras.Units.Add(new UnitImportRow(m.Row.RowKey!, UnitLabel(m.BigUnitName!, m.Row.BaseUnitName, rate), rate, m.BigUnitPrice, true, code,
                PosImportCols.Barcode | PosImportCols.DirectSale | (m.BigUnitPrice > 0 ? PosImportCols.Price : PosImportCols.None),
                $"Dòng {m.Row.Line}"));
        }
        if (rateOne.Count > 0)
            extras.Warnings.Add($"{rateOne.Count} hàng có đơn vị lớn nhưng «quy đổi» = 1 (bán 1 thùng chỉ trừ 1 cái trong kho) — "
                                + $"sửa số quy đổi trong tệp hoặc trên app: {Sample(rateOne)}");

        // 4. Thành phần combo ghi trong ô «Hàng thành phần».
        var recipes = 0;
        foreach (var m in metas.Where(m => !m.Dropped && !string.IsNullOrWhiteSpace(m.Components)))
        {
            if (m.Row.ProductType != PosProductType.Combo) { recipes++; continue; }
            foreach (var (code, qty) in ParseComponents(m.Components))
            {
                var hit = alias.TryGetValue(code, out var a) ? a : (Target: code, Rate: 1m);
                extras.Combos.Add(new ComboLineImportRow(m.Row.RowKey!, hit.Target, qty * hit.Rate));
            }
        }
        if (recipes > 0)
            extras.Warnings.Add($"{recipes} món có định lượng nguyên liệu ở cột «Hàng thành phần» — chưa nhập định lượng, khai trên app ở mục Định lượng.");
    }

    /// <summary>Đơn vị lớn trùng tên đơn vị nhỏ («Hộp» / «Hộp») → «Hộp 12», không thì bị hiểu là sửa giá đơn vị cơ bản.</summary>
    static string UnitLabel(string unit, string? baseUnit, decimal rate)
    {
        var u = unit.Trim();
        return SameText(u, baseUnit) ? $"{u} {(rate == 1 ? "lớn" : rate.ToString("0.###", CultureInfo.InvariantCulture))}" : u;
    }
}
