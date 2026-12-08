using System.Text;
using ClosedXML.Excel;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests;

/// <summary>Nhập Excel thường (tiêu đề đồng nghĩa, giá định dạng, khớp tên) và đọc bảng tính cho AI (TSV + giới hạn).</summary>
public class PosProductExcelImportTests
{
    static MemoryStream Save(XLWorkbook wb)
    {
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        return ms;
    }

    // ===== Nhập Excel thường (mục 5) =====

    [Fact]
    public void Parser_finds_header_synonyms_below_title_rows_and_reads_vietnamese_prices()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("Menu");
        ws.Cell(1, 1).Value = "MENU QUÁN CÀ PHÊ ABC";
        ws.Cell(2, 1).Value = "Địa chỉ: 12 Lê Lợi";
        ws.Cell(4, 1).Value = "STT";
        ws.Cell(4, 2).Value = "Tên món";
        ws.Cell(4, 3).Value = "Đơn giá";
        ws.Cell(4, 4).Value = "ĐVT";
        ws.Cell(4, 5).Value = "Danh mục";
        ws.Cell(4, 6).Value = "Giá nhập";
        ws.Cell(4, 7).Value = "SL tồn";

        ws.Cell(5, 2).Value = "Cà phê sữa";
        ws.Cell(5, 3).SetValue("25.000đ"); // chữ
        ws.Cell(5, 4).Value = "Ly";
        ws.Cell(5, 5).Value = "Cà phê";
        ws.Cell(5, 6).SetValue("12.500");
        ws.Cell(6, 2).Value = "Bạc xỉu";
        ws.Cell(6, 3).Value = 30000; // số có định dạng tiền tệ
        ws.Cell(6, 3).Style.NumberFormat.Format = "#,##0 \"₫\"";
        ws.Cell(6, 7).SetValue("1.500");
        ws.Cell(7, 2).Value = "Trà đào";
        ws.Cell(7, 3).SetValue("35k");
        ws.Cell(8, 2).Value = "Tên món"; // tiêu đề lặp lại giữa bảng
        ws.Cell(8, 3).Value = "Đơn giá";

        var rows = PosProductExcelImportParser.ParseAll(Save(wb)).Products;

        Assert.Equal(["Cà phê sữa", "Bạc xỉu", "Trà đào"], rows.Select(r => r.Name));
        Assert.Equal([25000m, 30000m, 35000m], rows.Select(r => r.BasePrice));
        Assert.Equal("Ly", rows[0].BaseUnitName);
        Assert.Equal("Cà phê", rows[0].CategoryName);
        Assert.Equal(12500, rows[0].CostPrice);
        Assert.Equal(1500, rows[1].OnHandQty);
    }

    [Theory]
    [InlineData("Tên hàng")]
    [InlineData("Tên sản phẩm")]
    [InlineData("Mặt hàng")]
    [InlineData("Sản phẩm")]
    [InlineData("Món")]
    [InlineData("Product")]
    [InlineData("Item")]
    public void Parser_accepts_name_header_synonyms(string header)
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("A");
        ws.Cell(1, 1).Value = header;
        ws.Cell(1, 2).Value = "Giá bán";
        ws.Cell(2, 1).Value = "Phở bò";
        ws.Cell(2, 2).Value = 45000;
        var row = Assert.Single(PosProductExcelImportParser.ParseAll(Save(wb)).Products);
        Assert.Equal("Phở bò", row.Name);
        Assert.Equal(45000, row.BasePrice);
    }

    [Fact]
    public void Parser_handles_merged_header_cells()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("A");
        ws.Cell(2, 1).Value = "Tên sản phẩm";
        ws.Range(2, 1, 3, 1).Merge(); // tiêu đề gộp 2 dòng
        ws.Cell(2, 2).Value = "Giá";
        ws.Range(2, 2, 2, 3).Merge(); // tiêu đề gộp 2 cột
        ws.Cell(3, 2).Value = "Lẻ";
        ws.Cell(4, 1).Value = "Bánh mì";
        ws.Cell(4, 2).Value = 20000;
        var row = Assert.Single(PosProductExcelImportParser.ParseAll(Save(wb)).Products);
        Assert.Equal("Bánh mì", row.Name);
        Assert.Equal(20000, row.BasePrice);
    }

    [Fact]
    public void Parser_reads_csv_and_rejects_xls()
    {
        var csv = Encoding.UTF8.GetBytes("Tên món;Giá bán;Đơn vị\nCà phê đen;\"25.000\";Ly\nNước cam;30k;Ly\n");
        var rows = PosProductExcelImportParser.ParseAll(csv, "menu.csv").Products;
        Assert.Equal([25000m, 30000m], rows.Select(r => r.BasePrice));
        Assert.True(PosProductExcelImportParser.IsLegacyXls([0xD0, 0xCF, 0x11, 0xE0, 0, 0, 0, 0], "a.xlsx"));
        Assert.True(PosProductExcelImportParser.IsLegacyXls([0x50, 0x4B, 3, 4], "old.XLS"));
        Assert.False(PosProductExcelImportParser.IsLegacyXls([0x50, 0x4B, 3, 4], "new.xlsx"));
    }

    [Theory]
    [InlineData("25.000", false, 25000)]
    [InlineData("25.000đ", true, 25000)]
    [InlineData("25,000 ₫", true, 25000)]
    [InlineData("1,5", false, 1.5)]
    [InlineData("10 cái", false, 10)]
    [InlineData("1tr2", true, 1200000)]
    [InlineData("-5", false, -5)]
    [InlineData("", false, 0)]
    public void ParseDec_reads_vietnamese_number_formats(string text, bool price, double expected) =>
        Assert.Equal((decimal)expected, PosProductExcelImportParser.ParseDec(text, price));

    static PosProductExcelImportParser.ImportRow Row(string name, string? code = null, string? barcode = null) =>
        new(code, barcode, name, null, null, null, 0, 1000, 0, 0, 0, "Cái",
            ZKTecoADMS.Domain.Enums.PosProductType.Goods, true, null, null, null, null);

    // ===== Cột có mặt / loại theo sheet / sheet mới =====

    /// <summary>Cột bị cắt khỏi file KHÔNG được coi là «xóa dữ liệu» — nhập chỉ ghi cột có trong file.</summary>
    [Fact]
    public void Parser_marks_only_columns_present_in_the_sheet()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng";
        ws.Cell(1, 2).Value = "Tên hàng";
        ws.Cell(1, 3).Value = "Giá bán";
        ws.Cell(2, 1).Value = "HH00001";
        ws.Cell(2, 2).Value = "Cà phê sữa";
        ws.Cell(2, 3).Value = 25000;

        var row = Assert.Single(PosProductExcelImportParser.ParseAll(Save(wb)).Products);
        Assert.True(row.Has(PosImportCols.Code));
        Assert.True(row.Has(PosImportCols.Name));
        Assert.True(row.Has(PosImportCols.Price));
        Assert.False(row.Has(PosImportCols.Barcode));
        Assert.False(row.Has(PosImportCols.Category));
        Assert.False(row.Has(PosImportCols.Cost));
        Assert.False(row.Has(PosImportCols.Unit));
        Assert.False(row.Has(PosImportCols.MinStock));
        Assert.False(row.Has(PosImportCols.Weight));
        Assert.False(row.Has(PosImportCols.Desc));
    }

    /// <summary>Không có cột «Loại hàng» → lấy loại theo TÊN SHEET, không về Hàng hóa hết.</summary>
    [Fact]
    public void Parser_takes_product_type_from_sheet_name_when_no_type_column()
    {
        using var wb = new XLWorkbook();
        foreach (var (sheet, code) in new[]
                 {
                     ("HangHoa", "HH1"), ("DichVu", "DV1"), ("Nguyên vật liệu", "NVL1"),
                     ("Topping", "TP1"), ("ComboHang", "CB1"), ("Sheet1", "X1"),
                 })
        {
            var ws = wb.Worksheets.Add(sheet);
            ws.Cell(1, 1).Value = "Mã hàng";
            ws.Cell(1, 2).Value = "Tên hàng";
            ws.Cell(1, 3).Value = "Giá bán";
            ws.Cell(2, 1).Value = code;
            ws.Cell(2, 2).Value = "Món " + sheet;
            ws.Cell(2, 3).Value = 1000;
        }

        var rows = PosProductExcelImportParser.ParseAll(Save(wb)).Products;
        Assert.Equal(
            [
                PosProductType.Goods, PosProductType.Service, PosProductType.Material,
                PosProductType.Topping, PosProductType.Combo, PosProductType.Goods,
            ],
            rows.Select(r => r.ProductType));
        // Suy từ tên sheet được đánh dấu riêng (chỉ áp cho hàng mới, không đổi loại hàng đã có);
        // không dòng nào được coi là có cột «Loại hàng».
        Assert.True(rows[1].Has(PosImportCols.TypeFromSheet));
        Assert.False(rows[1].Has(PosImportCols.Type));
        Assert.False(rows[5].Has(PosImportCols.TypeFromSheet));
    }

    /// <summary>Cột «Loại hàng» trong file vẫn thắng tên sheet.</summary>
    [Fact]
    public void Type_column_wins_over_sheet_name()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("DichVu");
        ws.Cell(1, 1).Value = "Tên hàng";
        ws.Cell(1, 2).Value = "Loại hàng";
        ws.Cell(2, 1).Value = "Sữa đặc";
        ws.Cell(2, 2).Value = "Nguyên vật liệu";
        var row = Assert.Single(PosProductExcelImportParser.ParseAll(Save(wb)).Products);
        Assert.Equal(PosProductType.Material, row.ProductType);
    }

    /// <summary>Sheet tên «Combo» chứa chính hàng combo (không có cột «Mã thành phần») phải được ĐỌC, không bỏ.</summary>
    [Fact]
    public void Sheet_named_combo_with_products_is_read_not_skipped()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("Combo");
        ws.Cell(1, 1).Value = "Mã hàng";
        ws.Cell(1, 2).Value = "Tên hàng";
        ws.Cell(1, 3).Value = "Giá bán";
        ws.Cell(2, 1).Value = "CB00002";
        ws.Cell(2, 2).Value = "Combo trưa";
        ws.Cell(2, 3).Value = 70000;

        var parsed = PosProductExcelImportParser.ParseAll(Save(wb));
        var row = Assert.Single(parsed.Products);
        Assert.Equal("Combo trưa", row.Name);
        Assert.Equal(PosProductType.Combo, row.ProductType);
        Assert.Empty(parsed.ComboLines);
    }

    /// <summary>Sheet «Combo» đúng nghĩa thành phần thì vẫn đọc thành dòng combo và KHÔNG thành hàng.</summary>
    [Fact]
    public void Sheet_named_combo_with_components_still_parses_combo_lines()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("Combo");
        ws.Cell(1, 1).Value = "Mã combo";
        ws.Cell(1, 2).Value = "Mã thành phần";
        ws.Cell(1, 3).Value = "Số lượng";
        ws.Cell(2, 1).Value = "CB00001";
        ws.Cell(2, 2).Value = "HH00001";
        ws.Cell(2, 3).Value = 2;

        var parsed = PosProductExcelImportParser.ParseAll(Save(wb));
        Assert.Empty(parsed.Products);
        var line = Assert.Single(parsed.ComboLines);
        Assert.Equal(("CB00001", "HH00001", 2m),
            (line.ComboProductCode, line.ComponentProductCode, line.Qty));
    }

    /// <summary>Sheet không dò được cột tên hàng phải được BÁO LẠI, không bỏ im lặng.</summary>
    [Fact]
    public void Sheet_without_name_column_is_reported_as_skipped()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("Ghi chú");
        ws.Cell(1, 1).Value = "Chú thích nội bộ";
        ws.Cell(2, 1).Value = "linh tinh";
        var ok = wb.Worksheets.Add("HangHoa");
        ok.Cell(1, 1).Value = "Tên hàng";
        ok.Cell(1, 2).Value = "Giá bán";
        ok.Cell(2, 1).Value = "Trà đào";
        ok.Cell(2, 2).Value = 30000;

        var parsed = PosProductExcelImportParser.ParseAll(Save(wb));
        Assert.Single(parsed.Products);
        var skipped = Assert.Single(parsed.Skipped);
        Assert.Equal("Ghi chú", skipped.SheetName);
        Assert.Contains("tên hàng", skipped.Reason);
    }

    [Fact]
    public void Parser_reads_new_product_code_column_without_eating_code_column()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng";
        ws.Cell(1, 2).Value = "Tên hàng";
        ws.Cell(1, 3).Value = "Mã hàng mới";
        ws.Cell(2, 1).Value = "HH00001";
        ws.Cell(2, 2).Value = "Cà phê sữa";
        ws.Cell(2, 3).Value = "CF-01";

        var row = Assert.Single(PosProductExcelImportParser.ParseAll(Save(wb)).Products);
        Assert.Equal("HH00001", row.ProductCode);
        Assert.Equal("CF-01", row.NewProductCode);
        Assert.True(row.Has(PosImportCols.NewCode));
    }

    [Fact]
    public void Parser_reads_variant_and_unit_sheets()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng";
        ws.Cell(1, 2).Value = "Tên hàng";
        ws.Cell(2, 1).Value = "HH00001";
        ws.Cell(2, 2).Value = "Bia Tiger";

        var v = wb.Worksheets.Add("BienThe");
        v.Cell(1, 1).Value = "BIẾN THỂ";
        v.Cell(2, 1).Value = "Mã hàng";
        v.Cell(2, 2).Value = "Tên biến thể";
        v.Cell(2, 3).Value = "SKU";
        v.Cell(2, 4).Value = "Mã vạch";
        v.Cell(2, 5).Value = "Giá vốn";
        v.Cell(2, 6).Value = "Giá bán";
        v.Cell(2, 7).Value = "Tồn kho";
        v.Cell(3, 1).Value = "HH00001";
        v.Cell(3, 2).Value = "Lon 330ml";
        v.Cell(3, 3).Value = "HH00001-V01";
        v.Cell(3, 4).Value = "893111";
        v.Cell(3, 5).SetValue("12.000");
        v.Cell(3, 6).SetValue("18.000");
        v.Cell(3, 7).Value = 40;

        var u = wb.Worksheets.Add("DonVi");
        u.Cell(1, 1).Value = "ĐƠN VỊ";
        u.Cell(2, 1).Value = "Mã hàng";
        u.Cell(2, 2).Value = "Tên đơn vị";
        u.Cell(2, 3).Value = "Quy đổi";
        u.Cell(2, 4).Value = "Giá bán";
        u.Cell(2, 5).Value = "Bán trực tiếp";
        u.Cell(2, 6).Value = "Mã vạch";
        u.Cell(3, 1).Value = "HH00001";
        u.Cell(3, 2).Value = "Thùng";
        u.Cell(3, 3).Value = 24;
        u.Cell(3, 4).SetValue("400k");
        u.Cell(3, 5).Value = "Có";
        u.Cell(3, 6).Value = "893222";

        var parsed = PosProductExcelImportParser.ParseAll(Save(wb));
        Assert.Single(parsed.Products);
        Assert.Empty(parsed.Skipped);

        var variant = Assert.Single(parsed.VariantRows);
        Assert.Equal("HH00001", variant.ProductCode);
        Assert.Equal("Lon 330ml", variant.Name);
        Assert.Equal("HH00001-V01", variant.SkuCode);
        Assert.Equal("893111", variant.Barcode);
        Assert.Equal(12000m, variant.CostPrice);
        Assert.Equal(18000m, variant.BasePrice);
        Assert.Equal(40m, variant.OnHandQty);

        var unit = Assert.Single(parsed.UnitRows);
        Assert.Equal("HH00001", unit.ProductCode);
        Assert.Equal("Thùng", unit.UnitName);
        Assert.Equal(24m, unit.ConversionRate);
        Assert.Equal(400000m, unit.BasePrice);
        Assert.True(unit.IsDirectSale);
        Assert.Equal("893222", unit.Barcode);
    }

    /// <summary>CSV chỉ giữ 1 sheet → phải cảnh báo mất thành phần combo / biến thể / đơn vị.</summary>
    [Fact]
    public void Csv_warns_that_other_sheets_are_lost()
    {
        var csv = Encoding.UTF8.GetBytes("Tên món;Giá bán\nCà phê đen;25000\n");
        var parsed = PosProductExcelImportParser.ParseAll(csv, "menu.csv");
        Assert.Single(parsed.Products);
        var skipped = Assert.Single(parsed.Skipped);
        Assert.Contains("CSV", skipped.Reason);
    }

    [Fact]
    public void MatchExisting_by_code_barcode_then_exact_name_only_without_codes()
    {
        var a = new object();
        var b = new object();
        var byCode = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase) { ["HH00001"] = a };
        var byBarcode = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase) { ["893"] = b };
        var byName = new Dictionary<string, object>
        {
            [PosProductNameMatch.ExactKey("Bánh mì bò")] = a,
            [PosProductNameMatch.ExactKey("Nước suối")] = b,
        };

        Assert.Same(a, PosProductExcelImportParser.MatchExisting(Row("x", code: "hh00001"), byCode, byBarcode, byName));
        Assert.Same(b, PosProductExcelImportParser.MatchExisting(Row("x", code: "HH9", barcode: "893"), byCode, byBarcode, byName));
        Assert.Same(a, PosProductExcelImportParser.MatchExisting(Row("  BÁNH MÌ  BÒ "), byCode, byBarcode, byName));
        Assert.Null(PosProductExcelImportParser.MatchExisting(Row("Bánh mì bơ"), byCode, byBarcode, byName)); // khác dấu
        Assert.Null(PosProductExcelImportParser.MatchExisting(Row("Bánh mì bò", code: "HH00099"), byCode, byBarcode, byName));
        Assert.Null(PosProductExcelImportParser.MatchExisting(Row("Nước suối", barcode: "999"), byCode, byBarcode, byName));
    }

    [Fact]
    public void ValidateRow_rejects_bad_rows_before_creating_entities()
    {
        Assert.Null(PosProductExcelImportParser.ValidateRow(Row("Cà phê")));
        Assert.NotNull(PosProductExcelImportParser.ValidateRow(Row(new string('x', 501))));
        Assert.NotNull(PosProductExcelImportParser.ValidateRow(Row("A", code: new string('1', 51))));
        Assert.NotNull(PosProductExcelImportParser.ValidateRow(Row("A") with { BasePrice = -1 }));
    }

    // ===== Bảng tính → TSV cho AI (mục 6) =====

    [Fact]
    public void SheetReader_xlsx_to_compact_tsv_fills_vertical_merges_and_keeps_numbers()
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("Bảng giá");
        ws.Cell(1, 1).Value = "Nhóm";
        ws.Cell(1, 2).Value = "Món";
        ws.Cell(1, 3).Value = "Giá";
        ws.Cell(2, 1).Value = "Cà phê";
        ws.Range(2, 1, 3, 1).Merge();
        ws.Cell(2, 2).Value = "Đen\t đá";
        ws.Cell(2, 3).Value = 25000;
        ws.Cell(2, 3).Style.NumberFormat.Format = "#,##0 \"₫\"";
        ws.Cell(3, 2).Value = "Sữa";
        ws.Cell(3, 3).Value = 29000;
        ws.Cell(5, 2).Value = "Ghi chú";
        var hidden = wb.Worksheets.Add("Ẩn");
        hidden.Cell(1, 1).Value = "bí mật";
        hidden.Hide();

        var sheets = PosMenuSheetReader.ReadXlsx(Save(wb));
        var (name, rows) = Assert.Single(sheets);
        Assert.Equal("Bảng giá", name);
        Assert.Equal(["Nhóm\tMón\tGiá", "Cà phê\tĐen đá\t25000", "Cà phê\tSữa\t29000", "\tGhi chú"], rows);
    }

    [Fact]
    public void SheetReader_csv_detects_delimiter_and_quotes()
    {
        var bytes = Encoding.UTF8.GetPreamble()
            .Concat(Encoding.UTF8.GetBytes("Tên,Giá\n\"Trà sữa, trân châu\",\"30,000\"\n\nBánh flan,15000\n"))
            .ToArray();
        var text = PosMenuSheetReader.Read(bytes, "hang.csv");
        var chunk = Assert.Single(text.Chunks);
        Assert.Equal(3, text.RowCount);
        Assert.Contains("Trà sữa, trân châu\t30,000\n", chunk.Text);
        Assert.Contains("Bánh flan\t15000\n", chunk.Text);
    }

    [Fact]
    public void SheetReader_rejects_too_large_and_xls()
    {
        var rows = Enumerable.Range(1, PosMenuSheetReader.MaxRows + 1).Select(i => $"Món {i}\t1000").ToList();
        var ex = Assert.Throws<InvalidOperationException>(() => PosMenuSheetReader.Build([("A", rows)]));
        Assert.Contains("Nhập Excel", ex.Message);

        var wide = Enumerable.Range(1, 100).Select(i => new string('x', 700)).ToList(); // ~70k ký tự
        Assert.Throws<InvalidOperationException>(() => PosMenuSheetReader.Build([("A", wide)]));

        var xls = Assert.Throws<InvalidOperationException>(() => PosMenuSheetReader.Read([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1], "menu.xls"));
        Assert.Equal(PosMenuSheetReader.XlsMessage, xls.Message);
    }

    [Fact]
    public void SheetReader_chunks_by_rows_and_chars_with_context_header()
    {
        var rows = new List<string> { "Tên\tGiá" };
        rows.AddRange(Enumerable.Range(1, 300).Select(i => $"Món {i}\t{i}000"));
        var text = PosMenuSheetReader.Build([("Menu", rows)]);
        Assert.Equal(3, text.Chunks.Count); // 120 + 120 + 61 dòng
        Assert.Equal((1, 120), (text.Chunks[0].FirstRow, text.Chunks[0].LastRow));
        Assert.DoesNotContain("chỉ để hiểu cột", text.Chunks[0].Text);
        Assert.Contains("Tên\tGiá\n", text.Chunks[2].Text);
        Assert.Contains("Món 300\t300000", text.Chunks[2].Text);

        var longRows = Enumerable.Range(1, 50).Select(i => $"Món {i}\t" + new string('a', 600)).ToList();
        var byChars = PosMenuSheetReader.Build([("B", longRows)]);
        Assert.True(byChars.Chunks.Count >= 3);
        Assert.All(byChars.Chunks, c => Assert.True(c.Text.Length < PosMenuSheetReader.ChunkChars + 3000));
    }
}
