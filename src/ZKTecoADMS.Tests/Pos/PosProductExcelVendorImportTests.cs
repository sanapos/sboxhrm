using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;
using ClosedXML.Excel;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Tệp hàng hóa của POS365 / KiotViet / Sapo và bảng giá tự gõ (26/12/2026). Tệp POS365 thật 97 hàng từng nhập «thành công» mà
/// hàng hóa thành dịch vụ, dịch vụ thành combo, combo thành nguyên liệu.
/// </summary>
public class PosProductExcelVendorImportTests
{
    static MemoryStream Book(params object?[][] rows)
    {
        using var wb = new XLWorkbook();
        var ws = wb.AddWorksheet("Sheet1");
        for (var r = 0; r < rows.Length; r++)
            for (var c = 0; c < rows[r].Length; c++)
            {
                var v = rows[r][c];
                var cell = ws.Cell(r + 1, c + 1);
                if (v is string s && s.StartsWith('=')) cell.FormulaA1 = s[1..];
                else if (v != null) cell.Value = XLCellValue.FromObject(v);
            }
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        return ms;
    }

    static PosProductExcelImportParser.ParseResult Parse(params object?[][] rows) => PosProductExcelImportParser.ParseAll(Book(rows));

    [Fact]
    public void Pos365_loai_hang_ghi_so_va_don_vi_lon()
    {
        var p = Parse(
            ["Loại hàng", "Mã hàng hóa", "Tên hàng hóa", "Tên nhóm", "Giá vốn", "Giá bán", "ĐVT", "Tồn kho", "Định mức tồn nhỏ nhất",
                "Định mức tồn lớn nhất", "ĐVT Lớn", "Mã ĐVT Lớn", "Giá trị quy đổi", "Giá bán ĐVT Lớn", "Mã nhà cung cấp", "Không cho phép bán?"],
            [1, "HH-1", "Sting", "ĐỒ UỐNG", 7708, 15000, "Lon", 12, 5, 999, "Thùng", "8934588012345", 24, 340000, "unilever,NCC-0009", 1],
            [2, "HH-2", "Thuê ghế", "DỊCH VỤ", 0, 20000, "Cái", 0, 0, 0, null, null, null, null, null, 0],
            [3, "HH-3", "Combo check in", "CHECK-IN", 0, 40000, "Người", 0, 0, 0, null, null, null, null, null, 0],
            [1, "HH-4", "Bánh hộp", "BÁNH", 1000, 2000, "Hộp", 3, 0, 0, "Hộp", "Hộp", 1, 0, null, 0]);
        Assert.Equal([PosProductType.Goods, PosProductType.Service, PosProductType.Combo, PosProductType.Goods], p.Products.Select(x => x.ProductType));
        var sting = p.Products[0];
        Assert.Equal(("ĐỒ UỐNG", 5m, 999m, 15000m, "unilever"), (sting.CategoryName, sting.MinStockQty, sting.MaxStockQty, sting.BasePrice, sting.SupplierName));
        // «Không cho phép bán?» là «không bán khi hết tồn» — không được hiểu là ngừng bán.
        Assert.All(p.Products, x => { Assert.Null(x.IsActive); Assert.True(x.IsDirectSale); });
        Assert.Equal(2, p.Units.Count);
        Assert.Equal((sting.RowKey, "Thùng", 24m, 340000m, "8934588012345"),
            (p.Units[0].ProductCode, p.Units[0].UnitName, p.Units[0].ConversionRate, p.Units[0].BasePrice, p.Units[0].Barcode));
        // Đơn vị lớn trùng tên đơn vị nhỏ, mã gõ chữ, không giá: không đè giá đơn vị cơ bản, không nhận «Hộp» làm mã vạch.
        Assert.Equal("Hộp lớn", p.Units[1].UnitName);
        Assert.Null(p.Units[1].Barcode);
        Assert.False(p.Units[1].Has(PosImportCols.Price));
        Assert.Contains(p.Notes, w => w.Contains("1 = Hàng hóa"));
        Assert.Contains(p.Notes, w => w.Contains("quy đổi") && w.Contains("Bánh hộp"));
    }

    [Fact]
    public void KiotViet_thung_va_size_gop_ve_mot_hang()
    {
        var p = Parse(
            ["Loại hàng", "Nhóm hàng(3 Cấp)", "Mã hàng", "Mã vạch", "Tên hàng", "Giá bán", "Giá vốn", "Tồn kho", "Tồn nhỏ nhất", "Tồn lớn nhất",
                "ĐVT", "Mã ĐVT Cơ bản", "Quy đổi", "Thuộc tính", "Mã HH Liên quan", "Hình ảnh (url1,url2...)", "Đang kinh doanh", "Hàng thành phần"],
            ["Hàng hóa", "Đồ uống>>Bia", "SP1", 8934822101336, "Heineken lon", 22000, 17500, 240, 24, 999999999, "Lon", null, 1, null, null, "https://a.vn/1.jpg,https://a.vn/2.jpg", 1, null],
            ["Hàng hóa", "Đồ uống>>Bia", "SP2", 8934822101343, "Heineken lon", 510000, 420000, 10, 0, 0, "Thùng", "SP1", 24, null, null, null, 1, null],
            ["Hàng hóa", "Áo", "SP3", null, "Áo thun", 150000, 80000, 12, 0, 0, null, null, 1, "SIZE:M|MÀU:Đỏ", null, null, 1, null],
            ["Hàng hóa", "Áo", "SP4", null, "Áo thun", 160000, 80000, 8, 0, 0, null, null, 1, "SIZE:L|MÀU:Đỏ", "SP3", null, 1, null],
            ["Combo - đóng gói", "Combo", "SP7", null, "Combo bia", 99000, 0, 0, 0, 0, null, null, 1, null, null, null, 1, "SP2:1|SP8:2"],
            ["Hàng hóa", "Đồ ăn", "SP8", null, "Khô mực", 55000, 40000, 0, 0, 0, "Gói", null, 1, null, null, null, 0, null]);
        Assert.Equal(["SP1", "SP3", "SP7", "SP8"], p.Products.Select(x => x.ProductCode));
        var bia = p.Products[0];
        Assert.Equal(("8934822101336", 240m, 24m, 0m, "https://a.vn/1.jpg"), (bia.Barcode, bia.OnHandQty, bia.MinStockQty, bia.MaxStockQty, bia.ImageUrl));
        var unit = Assert.Single(p.Units);
        Assert.Equal((bia.RowKey, "Thùng", 24m, 510000m, "8934822101343"), (unit.ProductCode, unit.UnitName, unit.ConversionRate, unit.BasePrice, unit.Barcode));
        Assert.Equal(["M / Đỏ", "L / Đỏ"], p.Variants.Select(v => v.Name));
        Assert.All(p.Variants, v => Assert.Equal(p.Products[1].RowKey, v.ProductCode));
        Assert.Equal([12m, 8m], p.Variants.Select(v => v.OnHandQty));
        Assert.Equal([("SIZE", "M"), ("MÀU", "Đỏ")], p.Variants[0].Attributes!);
        Assert.False(p.Products[1].Has(PosImportCols.Stock)); // tồn cha = tổng biến thể
        Assert.False(p.Products[3].IsActive);
        // Combo dùng 1 thùng = 24 lon của hàng gốc.
        Assert.Equal([(p.Products[2].RowKey, "SP1", 24m), (p.Products[2].RowKey, "SP8", 2m)],
            p.ComboLines.Select(c => (c.ComboProductCode, c.ComponentProductCode, c.Qty)));
    }

    [Fact]
    public void Sapo_gia_ban_le_va_phien_ban_bo_trong_ten()
    {
        var p = Parse(
            ["Tên sản phẩm*", "Loại sản phẩm", "Nhãn hiệu", "Thuộc tính 1", "Giá trị thuộc tính 1", "Mã SKU*", "Barcode", "Khối lượng",
                "Đơn vị khối lượng", "Ảnh đại diện", "Đơn vị", "PL_Giá bán buôn", "PL_Giá bán lẻ", "PL_Giá nhập", "LC_CN1_Tồn kho ban đầu", "LC_CN1_Tồn tối thiểu", "LC_CN1_Tồn tối đa"],
            ["Sữa Vinamilk 1L", "Sữa", "Vinamilk", null, null, "SVN01", "8934673573399", 1.03, "kg", "https://a.vn/s.jpg", "Hộp", 30000, 35000, 28000, 50, 10, 200],
            ["Áo khoác", "Áo", "Coolmate", "Kích thước", "M", "AK-M", null, 0.4, "kg", null, "Cái", 200000, 250000, 120000, 5, 1, 9],
            [null, null, null, null, "L", "AK-L", null, 0.4, "kg", null, "Cái", 200000, 260000, 120000, 7, 1, 9]);
        Assert.Equal(2, p.Products.Count);
        var sua = p.Products[0];
        Assert.Equal((35000m, 28000m, 50m, 10m, 200m), (sua.BasePrice, sua.CostPrice, sua.OnHandQty, sua.MinStockQty, sua.MaxStockQty));
        Assert.Equal(("SVN01", "Sữa", "Vinamilk", "Hộp", 1.03m), (sua.ProductCode, sua.CategoryName, sua.BrandName, sua.BaseUnitName, sua.Weight));
        Assert.Equal(["M", "L"], p.Variants.Select(v => v.Name));
        Assert.Equal([250000m, 260000m], p.Variants.Select(v => v.BasePrice));
    }

    [Fact]
    public void Bang_gia_tu_go_tieu_de_nhom_dong_tong_va_gia_chu()
    {
        var p = Parse(
            ["STT", "Tên hàng", "ĐVT", "Giá nhập", "Đơn giá", "Tồn"],
            ["I. NƯỚC NGỌT"],
            [1, "Coca lon", "Lon", 7500, 10000, "48 lon"],
            [2, "Sting", "Chai", 8500, "=D4*2", 24],
            [null, "II. MÌ GÓI"],
            [3, "Hảo Hảo", "Gói", "3k5", "5.000 đ", 120],
            [4, "Mì trộn", "Gói", 0, "thời giá", 1],
            [null, null, "Gói", null, 9000],
            [null, "Tổng cộng", null, null, 99999],
            [null, "Người lập: Nguyễn Văn A"]);
        Assert.Equal(["Coca lon", "Sting", "Hảo Hảo", "Mì trộn"], p.Products.Select(x => x.Name));
        Assert.Equal(["NƯỚC NGỌT", "NƯỚC NGỌT", "MÌ GÓI", "MÌ GÓI"], p.Products.Select(x => x.CategoryName));
        Assert.Equal([10000m, 17000m, 5000m, 0m], p.Products.Select(x => x.BasePrice));
        Assert.Equal([3, 4, 6, 7], p.Products.Select(x => x.Line)); // số dòng đúng như trong Excel
        Assert.Contains(p.Notes, w => w.Contains("dòng 7") && w.Contains("thời giá"));
        Assert.Contains(p.Notes, w => w.Contains("thiếu tên hàng") && w.Contains("dòng 8"));
        Assert.Contains(p.Notes, w => w.Contains("dòng 9 «Tổng cộng»") && w.Contains("dòng 10"));
    }

    [Fact]
    public void Khong_nham_mon_an_thanh_tieu_de_nhom()
    {
        // Danh sách chỉ có tên (chưa điền giá) và tên in hoa hết: vẫn là hàng.
        var p = Parse(["Tên hàng", "Giá bán"], ["CÀ PHÊ ĐEN", 15000], ["TRÀ ĐÀO", 25000], ["SINH TỐ BƠ", null], ["7 UP lon", null], ["Ngày mới (trà)", null]);
        Assert.Equal(5, p.Products.Count);
        Assert.Equal(3, Parse(["Tên hàng"], ["CÀ PHÊ"], ["Trà đá"], ["I. Nước"]).Products.Count);
        // Có cột nhóm → không suy nhóm từ dòng.
        Assert.Equal(2, Parse(["Tên hàng", "Nhóm hàng", "Giá bán"], ["COCA", "Nước", 1000], ["PEPSI", null, null]).Products.Count);
    }

    [Theory]
    [InlineData("<v></v>")]
    [InlineData("<v/>")]
    [InlineData("")]
    public void Cong_thuc_chua_co_ket_qua_luu_san_thi_tu_tinh(string cached)
    {
        // Tệp do phần mềm khác tạo, chưa mở bằng Excel: ô công thức không kèm kết quả.
        var ms = Book(["Tên hàng", "Giá vốn", "Giá bán"], ["Coca", "=4000+1000", "=ROUND(B2*1.5,-2)"]);
        var copy = new MemoryStream();
        ms.CopyTo(copy);
        using (var zip = new ZipArchive(copy, ZipArchiveMode.Update, leaveOpen: true))
        {
            var entry = zip.Entries.First(e => e.FullName.EndsWith("sheet1.xml", StringComparison.OrdinalIgnoreCase));
            string xml;
            using (var r = new StreamReader(entry.Open())) xml = r.ReadToEnd();
            var name = entry.FullName;
            entry.Delete();
            xml = Regex.Replace(xml, @"(</(?:x:)?f>)(?:<(?:x:)?v>[^<]*</(?:x:)?v>)?", m => m.Groups[1].Value + (xml.Contains("<x:") ? cached.Replace("<v", "<x:v").Replace("</v", "</x:v") : cached));
            using var w = new StreamWriter(zip.CreateEntry(name).Open(), new UTF8Encoding(false));
            w.Write(xml);
        }
        copy.Position = 0;
        var row = Assert.Single(PosProductExcelImportParser.ParseAll(copy).Products);
        Assert.Equal((5000m, 7500m), (row.CostPrice, row.BasePrice));
    }

    [Theory]
    [InlineData("Có", true)] [InlineData("x", true)] [InlineData("✓", true)] [InlineData("Đúng", true)] [InlineData("1", true)]
    [InlineData("Đang bán", true)] [InlineData("Đang kinh doanh", true)] [InlineData("Co", true)]
    [InlineData("Không", false)] [InlineData("0", false)] [InlineData("Ngừng bán", false)] [InlineData("Ngưng kinh doanh", false)]
    [InlineData("Đang ngừng bán", false)] [InlineData("ko", false)] [InlineData("Sai", false)] [InlineData("", null)] [InlineData("???", null)]
    public void O_co_khong(string text, bool? expected) => Assert.Equal(expected, PosProductExcelImportParser.ParseActive(text));

    [Fact]
    public void O_nhieu_ma_va_thuoc_tinh_va_thanh_phan()
    {
        Assert.Equal(("8934804027784", "8934804057149", 0), PosProductExcelImportParser.SplitCodes("8934804027784,8934804057149"));
        Assert.Equal(("A01", "B02", 1), PosProductExcelImportParser.SplitCodes("A01, B02, C03"));
        Assert.Equal(("Bún, phở", (string?)null, 0), PosProductExcelImportParser.SplitCodes("Bún, phở"));
        Assert.Equal([("SIZE", "M"), ("MÀU", "Đỏ")], PosProductExcelImportParser.ParseAttributes("SIZE:M|MÀU:Đỏ"));
        Assert.Equal([("SP1", 2m), ("SP8", 1m), ("SP9", 0.5m)], PosProductExcelImportParser.ParseComponents("SP1:2|SP8|SP9:0,5"));
    }

    [Fact]
    public void Vat_phan_tram_va_khong_chiu_thue()
    {
        Assert.Equal((8m, false), PosProductExcelImportParser.ParseVat("8%"));
        Assert.Equal((0m, true), PosProductExcelImportParser.ParseVat("KCT"));
        Assert.Equal(((decimal?)null, false), PosProductExcelImportParser.ParseVat(""));
        Assert.Equal(((decimal?)null, false), PosProductExcelImportParser.ParseVat("theo quy định"));
        var p = Parse(["Tên hàng", "Giá bán", "Thuế suất (%)"], ["A", 1000, 10], ["B", 1000, 0.08], ["C", 1000, "Không chịu thuế"], ["D", 1000, null]);
        Assert.Equal([10m, 8m, 0m, null], p.Products.Select(x => x.VatRate));
        Assert.Equal([false, false, true, false], p.Products.Select(x => x.VatExempt));
    }

    [Fact]
    public void Csv_dau_inch_khong_nuot_dong_sau()
    {
        var csv = Encoding.UTF8.GetBytes("Tên hàng,Giá bán,Ghi chú\nỐng nước 3/4\" loại dày,25000,\nKeo 502,5000,\"dán, nhanh\ntrong 5 giây\"\nKềm 5\",45000,\n");
        var p = PosProductExcelImportParser.ParseAll(csv, "a.csv").Products;
        Assert.Equal(["Ống nước 3/4\" loại dày", "Keo 502", "Kềm 5\""], p.Select(x => x.Name));
        Assert.Equal([25000m, 5000m, 45000m], p.Select(x => x.BasePrice));
        // Ngoặc mở mà không đóng: không nuốt phần còn lại của tệp.
        var broken = Encoding.UTF8.GetBytes("Tên hàng,Giá bán\n\"Hỏng ngoặc,1000\nHàng sau,2000\n");
        Assert.Contains(PosProductExcelImportParser.ParseAll(broken, "b.csv").Products, x => x.Name == "Hàng sau");
    }
}
