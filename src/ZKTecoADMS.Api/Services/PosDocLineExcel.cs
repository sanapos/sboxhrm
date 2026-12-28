using System.Globalization;
using System.Text.RegularExpressions;
using ClosedXML.Excel;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Reports;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// File Excel / CSV của dòng hàng chứng từ kho: đọc (tìm dòng tiêu đề theo tên cột tiếng Việt, số / ngày kiểu Việt Nam),
/// file mẫu theo chứng từ, và bảng dòng hàng dùng chung cho file xuất (cùng tên cột với file mẫu → xuất ra nhập lại được).
/// </summary>
public static class PosDocLineExcel
{
    public const string XlsxMime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";

    // ── Tên cột (dùng cho mẫu + file xuất) ──
    public const string ColCode = "Mã hàng";
    public const string ColVariant = "Biến thể";
    public const string ColUnit = "ĐVT";
    public const string ColQty = "Số lượng";
    public const string ColCountQty = "Số lượng thực tế";
    public const string ColPrice = "Đơn giá";
    public const string ColCost = "Giá vốn";
    public const string ColDiscount = "Chiết khấu";
    public const string ColVat = "VAT %";
    public const string ColLot = "Số lô";
    public const string ColMfg = "NSX";
    public const string ColExpiry = "HSD";
    public const string ColSerial = "Seri";
    public const string ColNote = "Ghi chú";

    /// <summary>Các cột nhập được theo chứng từ (thứ tự cột của file mẫu và phần đầu bảng dòng hàng khi xuất).</summary>
    public static string[] InputColumns(string purpose) => purpose switch
    {
        PosDocLinePurpose.Count => [ColCode, ColVariant, ColUnit, ColCountQty, ColNote],
        PosDocLinePurpose.Issue => [ColCode, ColVariant, ColUnit, ColQty, ColNote],
        PosDocLinePurpose.Transfer => [ColCode, ColVariant, ColUnit, ColQty],
        PosDocLinePurpose.Opening => [ColCode, ColVariant, ColUnit, ColQty, ColCost, ColLot, ColMfg, ColExpiry],
        _ => [ColCode, ColVariant, ColUnit, ColQty, ColPrice, ColDiscount, ColVat, ColLot, ColMfg, ColExpiry, ColSerial, ColNote],
    };

    enum Field { Code, Name, Variant, Unit, Qty, Price, Discount, Vat, Lot, Mfg, Expiry, Serial, Note }

    /// <summary>Tiêu đề cột (đã bỏ dấu, chữ thường, chỉ chữ số) → trường. Không gồm «Giá vốn» (trừ tồn đầu kỳ).</summary>
    static readonly Dictionary<string, Field> Synonyms = new()
    {
        ["mahang"] = Field.Code, ["ma"] = Field.Code, ["mavach"] = Field.Code, ["barcode"] = Field.Code,
        ["sku"] = Field.Code, ["mahanghoa"] = Field.Code, ["masp"] = Field.Code, ["masanpham"] = Field.Code,
        ["code"] = Field.Code, ["mahangmavach"] = Field.Code,
        ["tenhang"] = Field.Name, ["tenhanghoa"] = Field.Name, ["tensanpham"] = Field.Name, ["tensp"] = Field.Name,
        ["tenmathang"] = Field.Name, ["mathang"] = Field.Name, ["hanghoa"] = Field.Name, ["ten"] = Field.Name,
        ["tenhanghoadichvu"] = Field.Name, ["tenhangdichvu"] = Field.Name, ["hanghoadichvu"] = Field.Name,
        ["tenthuoc"] = Field.Name, ["tennguyenlieu"] = Field.Name, ["sanpham"] = Field.Name,
        ["bienthe"] = Field.Variant, ["tenbienthe"] = Field.Variant, ["size"] = Field.Variant, ["variant"] = Field.Variant,
        ["thuoctinh"] = Field.Variant,
        ["dvt"] = Field.Unit, ["donvi"] = Field.Unit, ["donvitinh"] = Field.Unit, ["unit"] = Field.Unit,
        ["soluong"] = Field.Qty, ["sl"] = Field.Qty, ["soluongthucte"] = Field.Qty, ["slthucte"] = Field.Qty,
        ["thucte"] = Field.Qty, ["qty"] = Field.Qty, ["soluongnhap"] = Field.Qty, ["soluongxuat"] = Field.Qty,
        ["soluongchuyen"] = Field.Qty, ["soluongtra"] = Field.Qty, ["slnhap"] = Field.Qty, ["slxuat"] = Field.Qty,
        ["dongia"] = Field.Price, ["gianhap"] = Field.Price, ["gia"] = Field.Price, ["price"] = Field.Price,
        ["dongianhap"] = Field.Price, ["giatra"] = Field.Price, ["dongiatra"] = Field.Price,
        ["dongiavnd"] = Field.Price, ["dongiachuavat"] = Field.Price, ["dongiatruocthue"] = Field.Price,
        ["chietkhau"] = Field.Discount, ["ck"] = Field.Discount, ["giamgia"] = Field.Discount, ["discount"] = Field.Discount,
        ["vat"] = Field.Vat, ["thue"] = Field.Vat, ["thuesuat"] = Field.Vat, ["thuegtgt"] = Field.Vat, ["vatrate"] = Field.Vat,
        ["solo"] = Field.Lot, ["lo"] = Field.Lot, ["malo"] = Field.Lot, ["lot"] = Field.Lot, ["lono"] = Field.Lot,
        ["nsx"] = Field.Mfg, ["ngaysanxuat"] = Field.Mfg, ["mfg"] = Field.Mfg,
        ["hsd"] = Field.Expiry, ["handung"] = Field.Expiry, ["hansudung"] = Field.Expiry, ["ngayhethan"] = Field.Expiry,
        ["exp"] = Field.Expiry,
        ["seri"] = Field.Serial, ["serial"] = Field.Serial, ["imei"] = Field.Serial, ["soseri"] = Field.Serial,
        ["serimei"] = Field.Serial, ["seriimei"] = Field.Serial,
        ["ghichu"] = Field.Note, ["note"] = Field.Note,
    };

    public sealed record ParseResult(List<PosDocLineInput> Lines, List<PosDocLineResolved> Errors, string? FatalError);

    /// <summary>
    /// Đọc file .xlsx / .csv / .tsv: tìm dòng tiêu đề trong 30 dòng đầu (cần cột mã hàng + số lượng), mỗi dòng dữ liệu
    /// thành một <see cref="PosDocLineInput"/> (Row = số dòng Excel). Ô số / ngày đọc lỗi → dòng lỗi riêng.
    /// </summary>
    public static ParseResult Parse(byte[] bytes, string? fileName, string purpose, int maxRows = PosDocLineResolver.MaxLines)
    {
        if (bytes.Length == 0) return new([], [], "File trống");
        if (PosProductExcelImportParser.IsLegacyXls(bytes, fileName)) return new([], [], PosMenuSheetReader.XlsMessage);
        var isZip = bytes.Length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04;
        var ext = Path.GetExtension(fileName ?? "").ToLowerInvariant();

        XLWorkbook wb;
        try
        {
            if (isZip)
            {
                wb = new XLWorkbook(new MemoryStream(bytes));
                wb.EnsureFormulaResults();
            }
            else if (ext is ".csv" or ".tsv" or ".txt" or "")
            {
                wb = new XLWorkbook();
                var ws0 = wb.Worksheets.Add("CSV");
                var r = 1;
                foreach (var cells in PosMenuSheetReader.ReadCsvCells(bytes))
                {
                    for (var c = 0; c < cells.Count; c++)
                        if (cells[c].Length > 0) ws0.Cell(r, c + 1).SetValue(cells[c]);
                    r++;
                    if (r > maxRows + 40) break;
                }
            }
            else return new([], [], "Chỉ nhận file Excel .xlsx hoặc .csv");
        }
        catch (Exception)
        {
            return new([], [], "Không đọc được file Excel — kiểm tra file .xlsx / .csv mở được bằng Excel.");
        }

        using (wb)
        {
            foreach (var ws in wb.Worksheets.Where(w => w.Visibility == XLWorksheetVisibility.Visible))
            {
                if (PosDocLineResolver.Fold(ws.Name) is "huongdan" or "hdsd") continue;
                var map = FindHeader(ws, purpose, out var headerRow);
                if (map == null) continue;
                return ReadRows(ws, map, headerRow, maxRows);
            }
        }
        return new([], [], "Không tìm thấy dòng tiêu đề có cột «Mã hàng» (hoặc «Tên hàng») và «Số lượng» — dùng file mẫu.");
    }

    static Dictionary<Field, int>? FindHeader(IXLWorksheet ws, string purpose, out int headerRow)
    {
        headerRow = 0;
        var lastRow = Math.Min(30, ws.LastRowUsed()?.RowNumber() ?? 0);
        var lastCol = Math.Min(60, ws.LastColumnUsed()?.ColumnNumber() ?? 0);
        for (var r = 1; r <= lastRow; r++)
        {
            var map = new Dictionary<Field, int>();
            for (var c = 1; c <= lastCol; c++)
            {
                var h = PosDocLineResolver.Fold(ws.Cell(r, c).GetFormattedString());
                if (h.Length == 0) continue;
                Field f;
                if (purpose == PosDocLinePurpose.Opening && h is "giavon" or "dongiavon" or "cost")
                    f = Field.Price;
                // «Đơn giá (VNĐ)», «Số lượng (thùng)»: thử lại sau khi bỏ phần trong ngoặc.
                else if (!Synonyms.TryGetValue(h, out f) && !Synonyms.TryGetValue(
                             PosDocLineResolver.Fold(Regex.Replace(ws.Cell(r, c).GetFormattedString(), @"\([^)]*\)|\[[^\]]*\]", "")), out f)) continue;
                map.TryAdd(f, c); // cột trùng nghĩa: lấy cột đầu tiên («Số lượng thực tế» trước «Thực tế»)
            }
            if ((map.ContainsKey(Field.Code) || map.ContainsKey(Field.Name)) && map.ContainsKey(Field.Qty))
            {
                headerRow = r;
                return map;
            }
        }
        return null;
    }

    static ParseResult ReadRows(IXLWorksheet ws, Dictionary<Field, int> map, int headerRow, int maxRows)
    {
        var lines = new List<PosDocLineInput>();
        var errors = new List<PosDocLineResolved>();
        var lastRow = ws.LastRowUsed()?.RowNumber() ?? headerRow;
        var dataRows = 0;
        for (var r = headerRow + 1; r <= lastRow; r++)
        {
            string Text(Field f) => map.TryGetValue(f, out var c) ? ws.Cell(r, c).GetFormattedString().Trim() : "";
            var allEmpty = map.Values.All(c => ws.Cell(r, c).IsEmpty() || ws.Cell(r, c).GetFormattedString().Trim().Length == 0);
            if (allEmpty) continue;
            var code = Text(Field.Code);
            // Dòng tổng cộng cuối bảng (file xuất) → bỏ.
            var name = Text(Field.Name);
            if (code.Length == 0 && name.Length > 0 && PosProductExcelImportParser.IsTotalLabel(name)) continue;
            if (code.Length == 0 && name.Length == 0 && PosDocLineResolver.Fold(string.Join("", map.Values.Select(c => ws.Cell(r, c).GetFormattedString())))
                    .StartsWith("tong")) continue;
            if (code.Length == 0 && name.Length > 0)
            {
                var qtyText = Text(Field.Qty);
                // Dòng đánh số cột của hóa đơn («1 | 2 | 3 | 4 = 2x3») ngay dưới tiêu đề.
                if (r <= headerRow + 2 && Regex.IsMatch(name, @"^\(?\w{1,2}\)?$") && Regex.IsMatch(qtyText, @"^\(?\w{1,2}\)?$")) continue;
                // Chân bảng kê: cộng tiền hàng, thuế, số tiền bằng chữ, người lập…
                if (qtyText.Length == 0 && Regex.IsMatch(PosDocLineResolver.Fold(name),
                        "^(tong|cong|thue|tienthue|sotien|bangchu|nguoi|ketoan|thukho|thutruong|ngay|ghichu|kyten|chietkhau)")) continue;
            }
            if (++dataRows > maxRows)
                return new([], [], $"File có hơn {maxRows:N0} dòng hàng — chia nhỏ file rồi nhập từng phần.");

            var bad = new List<string>();
            decimal? Num(Field f, string label)
            {
                if (!map.TryGetValue(f, out var c)) return null;
                var (v, ok) = ReadNumber(ws.Cell(r, c));
                if (!ok) bad.Add($"{label} «{ws.Cell(r, c).GetFormattedString().Trim()}» không phải số");
                return v;
            }
            DateTime? Date(Field f, string label)
            {
                if (!map.TryGetValue(f, out var c)) return null;
                var (v, ok) = ReadDate(ws.Cell(r, c));
                if (!ok) bad.Add($"{label} «{ws.Cell(r, c).GetFormattedString().Trim()}» không phải ngày (dd/MM/yyyy)");
                return v;
            }

            var input = new PosDocLineInput(
                r, code,
                Variant: NullIf(Text(Field.Variant)),
                Unit: NullIf(Text(Field.Unit)),
                Qty: Num(Field.Qty, "Số lượng"),
                Price: Num(Field.Price, "Đơn giá"),
                Discount: Num(Field.Discount, "Chiết khấu"),
                VatRate: Num(Field.Vat, "VAT"),
                LotNo: NullIf(Text(Field.Lot)),
                MfgDate: Date(Field.Mfg, "NSX"),
                ExpiryDate: Date(Field.Expiry, "HSD"),
                Serials: SplitSerials(Text(Field.Serial)),
                Note: NullIf(Text(Field.Note)),
                Name: NullIf(name));
            if (bad.Count > 0)
                errors.Add(new PosDocLineResolved(r, code, false, string.Join("; ", bad), null, null, null, null, null, null,
                    null, input.Unit ?? "", 1, "", input.Qty ?? 0, input.Price, input.Discount, input.VatRate, input.LotNo,
                    PosDocLineResolver.Ymd(input.MfgDate), PosDocLineResolver.Ymd(input.ExpiryDate), input.Serials, input.Note,
                    0, null, 0, false, false, false));
            else lines.Add(input);
        }
        if (lines.Count == 0 && errors.Count == 0) return new([], [], "File không có dòng hàng nào dưới dòng tiêu đề");
        return new(lines, errors, null);
    }

    static string? NullIf(string s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();

    public static List<string>? SplitSerials(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        var list = s.Split([',', ';', '\n', '\r', '\t'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Where(x => x.Length > 0).ToList();
        return list.Count == 0 ? null : list;
    }

    /// <summary>Ô số: ô kiểu số lấy thẳng; chữ đọc kiểu Việt Nam («1.234,5», «1,234.5», «12.500» = 12500, «25.000đ», «8%»).</summary>
    internal static (decimal? Value, bool Ok) ReadNumber(IXLCell cell)
    {
        if (cell.IsEmpty()) return (null, true);
        try
        {
            if (cell.DataType == XLDataType.Number && cell.TryGetValue<double>(out var d) &&
                !double.IsNaN(d) && !double.IsInfinity(d) && Math.Abs(d) < 1e15)
                return ((decimal)Math.Round(d, 6), true);
        }
        catch (Exception) { /* công thức lỗi → đọc chữ */ }
        return ParseVnNumber(cell.GetFormattedString());
    }

    internal static (decimal? Value, bool Ok) ParseVnNumber(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return (null, true);
        var t = text.Trim().Replace(" ", "").Replace(" ", "");
        var negative = t.StartsWith('-') || (t.StartsWith('(') && t.EndsWith(')'));
        t = t.Trim('-', '(', ')', '+');
        var m = Regex.Match(t, @"^\d+(?:[.,]\d+)*");
        if (!m.Success) return (null, false);
        var rest = t[m.Length..].ToLowerInvariant();
        if (rest.Length > 0 && !Regex.IsMatch(rest, @"^(đ|d|₫|vnd|vnđ|%|[a-zà-ỹ]+)$")) return (null, false);
        var v = PosProductExcelImportParser.ParseQtyText(m.Value);
        if (v == null) return (null, false);
        return (negative ? -v : v, true);
    }

    static readonly string[] DateFormats =
    [
        "dd/MM/yyyy", "d/M/yyyy", "dd-MM-yyyy", "d-M-yyyy", "dd.MM.yyyy", "d.M.yyyy", "yyyy-MM-dd", "yyyy/MM/dd",
        "dd/MM/yy", "d/M/yy", "dd/MM/yyyy HH:mm", "dd/MM/yyyy HH:mm:ss", "yyyy-MM-ddTHH:mm:ss", "yyyy-MM-dd HH:mm:ss",
    ];

    /// <summary>Ô ngày: ô kiểu ngày, số sê-ri Excel, hoặc chữ dd/MM/yyyy / yyyy-MM-dd.</summary>
    internal static (DateTime? Value, bool Ok) ReadDate(IXLCell cell)
    {
        if (cell.IsEmpty()) return (null, true);
        try
        {
            if (cell.DataType == XLDataType.DateTime && cell.TryGetValue<DateTime>(out var dt)) return (dt.Date, true);
            if (cell.DataType == XLDataType.Number && cell.TryGetValue<double>(out var serial) && serial is > 1 and < 2958465)
                return (DateTime.FromOADate(serial).Date, true);
        }
        catch (Exception) { /* đọc chữ */ }
        return ParseVnDate(cell.GetFormattedString());
    }

    internal static (DateTime? Value, bool Ok) ParseVnDate(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return (null, true);
        var t = text.Trim();
        if (DateTime.TryParseExact(t, DateFormats, CultureInfo.InvariantCulture, DateTimeStyles.None, out var d))
            return (d.Date, true);
        if (double.TryParse(t, NumberStyles.Float, CultureInfo.InvariantCulture, out var serial) && serial is > 20000 and < 80000)
            return (DateTime.FromOADate(serial).Date, true);
        return (null, false);
    }

    // ── File mẫu ──

    public static string PurposeLabel(string purpose) => purpose switch
    {
        PosDocLinePurpose.Purchase => "phiếu nhập hàng",
        PosDocLinePurpose.PurchaseReturn => "phiếu trả hàng nhập",
        PosDocLinePurpose.Count => "phiếu kiểm kho",
        PosDocLinePurpose.Issue => "phiếu xuất kho",
        PosDocLinePurpose.Transfer => "phiếu chuyển kho",
        PosDocLinePurpose.Opening => "tồn đầu kỳ",
        _ => "chứng từ",
    };

    public static string PurposeFileTag(string purpose) => purpose switch
    {
        PosDocLinePurpose.Purchase => "NhapHang",
        PosDocLinePurpose.PurchaseReturn => "TraHangNhap",
        PosDocLinePurpose.Count => "KiemKho",
        PosDocLinePurpose.Issue => "XuatKho",
        PosDocLinePurpose.Transfer => "ChuyenKho",
        PosDocLinePurpose.Opening => "TonDauKy",
        _ => "ChungTu",
    };

    public static byte[] BuildTemplate(string purpose)
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("DongHang");
        var cols = InputColumns(purpose);
        ReportExcelLayout.ApplyHeaderRow(ws, 1, cols);
        object?[][] examples =
        [
            ["HH000001", "", "", 10, 25000, 0, 8, "L2601", "01/11/2026", "01/11/2027", "", "Ví dụ: hàng thường — xóa dòng này"],
            ["8935049500013", "Size L", "Thùng", 2, 480000, 10000, 8, "", "", "", "", "Ví dụ: theo mã vạch + ĐVT"],
        ];
        for (var r = 0; r < examples.Length; r++)
            for (var c = 0; c < cols.Length; c++)
            {
                var v = ExampleValue(cols[c], examples[r], purpose, r);
                if (v is decimal or int or double) ws.Cell(r + 2, c + 1).Value = Convert.ToDouble(v);
                else if (v is string s && s.Length > 0) ws.Cell(r + 2, c + 1).Value = s;
            }
        for (var c = 0; c < cols.Length; c++)
        {
            ws.Column(c + 1).Width = cols[c] is ColNote ? 34 : cols[c] is ColCode ? 18 : 14;
            if (cols[c] is ColCode or ColLot or ColSerial) ws.Column(c + 1).Style.NumberFormat.Format = "@";
            if (cols[c] is ColMfg or ColExpiry) ws.Column(c + 1).Style.NumberFormat.Format = "@";
        }
        ws.SheetView.FreezeRows(1);
        WriteHelpSheet(wb, purpose);
        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        return ms.ToArray();
    }

    static object? ExampleValue(string col, object?[] ex, string purpose, int row) => col switch
    {
        ColCode => ex[0],
        ColVariant => ex[1],
        ColUnit => ex[2],
        ColQty or ColCountQty => ex[3],
        ColPrice => ex[4],
        ColCost => row == 0 ? 20000 : 450000,
        ColDiscount => ex[5],
        ColVat => ex[6],
        ColLot => ex[7],
        ColMfg => ex[8],
        ColExpiry => ex[9],
        ColSerial => purpose == PosDocLinePurpose.Purchase && row == 1 ? "" : ex[10],
        ColNote => ex[11],
        _ => null,
    };

    static void WriteHelpSheet(XLWorkbook wb, string purpose)
    {
        var ws = wb.Worksheets.Add("HuongDan");
        var lines = new List<string>
        {
            $"CÁCH NHẬP DÒNG HÀNG CHO {PurposeLabel(purpose).ToUpperInvariant()}",
            "",
            "1. Mỗi dòng một mặt hàng. Dòng tiêu đề (dòng 1) giữ nguyên tên cột; cột không dùng có thể xóa.",
            "2. «Mã hàng»: mã hàng, mã vạch, SKU của biến thể hoặc mã vạch của ĐVT (thùng / lốc) đều được.",
            "3. «Biến thể»: ghi tên hoặc SKU của size / màu khi hàng có nhiều biến thể; để trống với hàng không có biến thể.",
            "4. «ĐVT»: để trống = đơn vị cơ bản; ghi tên ĐVT quy đổi (Thùng, Lốc…) để nhập theo ĐVT đó.",
            "5. Số viết kiểu Việt Nam: 1.234,5 hoặc 12.500 (= 12500). Ngày viết dd/MM/yyyy (vd 25/12/2026).",
        };
        switch (purpose)
        {
            case PosDocLinePurpose.Purchase:
            case PosDocLinePurpose.PurchaseReturn:
                lines.Add("6. «Đơn giá» chưa gồm VAT; để trống thì lấy giá nhập gần nhất (hoặc giá vốn). «Chiết khấu» là số tiền giảm của cả dòng.");
                lines.Add("7. «Seri»: hàng quản lý seri / IMEI ghi các số seri cách nhau bởi dấu phẩy, chấm phẩy hoặc xuống dòng.");
                lines.Add("8. Hàng theo dõi hạn dùng phải có «HSD».");
                break;
            case PosDocLinePurpose.Count:
                lines.Add("6. «Số lượng thực tế» là số đếm được. Hàng dịch vụ / combo không quản lý tồn sẽ bị từ chối.");
                break;
            case PosDocLinePurpose.Opening:
                lines.Add("6. «Số lượng» được CỘNG vào tồn hiện tại của chi nhánh đã chọn (thẻ kho ghi «Tồn đầu kỳ»).");
                lines.Add("7. «Giá vốn» (theo ĐVT của dòng) để tính lại giá vốn bình quân như nhập hàng; để trống thì giữ giá vốn hiện tại.");
                lines.Add("8. Hàng theo dõi hạn dùng phải có «HSD»; có «Số lô» / «HSD» thì hệ thống tạo lô tương ứng.");
                break;
            default:
                lines.Add("6. Hàng dịch vụ không quản lý tồn kho sẽ bị từ chối.");
                break;
        }
        lines.Add("");
        lines.Add("Tối đa 5.000 dòng mỗi file. Chỉ nhận .xlsx hoặc .csv (UTF-8). Sheet «HuongDan» luôn được bỏ qua.");
        for (var i = 0; i < lines.Count; i++)
        {
            ws.Cell(i + 1, 1).Value = lines[i];
            if (i == 0) ws.Cell(i + 1, 1).Style.Font.Bold = true;
        }
        ws.Column(1).Width = 120;
        ws.Column(1).Style.Alignment.WrapText = true;
    }

    // ── Bảng dòng hàng trong file xuất ──

    /// <summary>
    /// Ghi phần thông tin phiếu (nhãn / giá trị) từ dòng 1; trả dòng tiêu đề bảng (đã chừa 1 dòng trống).
    /// </summary>
    public static int WriteInfo(IXLWorksheet ws, string title, IEnumerable<(string Label, object? Value)> info)
    {
        ws.Cell(1, 1).Value = title;
        ws.Cell(1, 1).Style.Font.SetBold(true).Font.SetFontSize(15);
        var r = 2;
        foreach (var (label, value) in info)
        {
            ws.Cell(r, 1).Value = label;
            ws.Cell(r, 1).Style.Font.Bold = true;
            SetCell(ws.Cell(r, 2), value);
            r++;
        }
        return r + 1;
    }

    public static void SetCell(IXLCell cell, object? value)
    {
        switch (value)
        {
            case null: break;
            case decimal d:
                cell.Value = (double)d;
                cell.Style.NumberFormat.Format = d == decimal.Truncate(d) ? "#,##0" : "#,##0.0##";
                break;
            case int i: cell.Value = i; break;
            case double db: cell.Value = db; break;
            case DateTime dt:
                cell.Value = dt;
                cell.Style.NumberFormat.Format = dt.TimeOfDay == TimeSpan.Zero ? "dd/MM/yyyy" : "dd/MM/yyyy HH:mm";
                break;
            default:
                cell.SetValue(value.ToString() ?? "");
                break;
        }
    }

    /// <summary>Bảng: dòng tiêu đề tô màu + các dòng dữ liệu (mỗi ô theo kiểu). Trả dòng cuối đã ghi.</summary>
    public static int WriteTable(IXLWorksheet ws, int headerRow, IReadOnlyList<string> headers, IEnumerable<object?[]> rows)
    {
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);
        var r = headerRow;
        foreach (var row in rows)
        {
            r++;
            for (var c = 0; c < headers.Count && c < row.Length; c++)
            {
                var v = row[c];
                var cell = ws.Cell(r, c + 1);
                // Mã / số lô / seri luôn là chữ (mã vạch 13 số không bị Excel đổi thành 8.9E+12).
                if (headers[c] is ColCode or ColLot or ColSerial || v is string)
                    cell.SetValue(v?.ToString() ?? "");
                else SetCell(cell, v);
                if (headers[c] is ColMfg or ColExpiry && v is DateTime) cell.Style.NumberFormat.Format = "dd/MM/yyyy";
            }
        }
        for (var c = 1; c <= headers.Count; c++)
            ws.Column(c).Width = headers[c - 1] is "Tên hàng" or ColNote or "Lý do" ? 30 : headers[c - 1] == ColCode ? 18 : 13;
        ws.SheetView.FreezeRows(headerRow);
        return r;
    }

    public static byte[] Save(XLWorkbook wb)
    {
        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        return ms.ToArray();
    }
}
