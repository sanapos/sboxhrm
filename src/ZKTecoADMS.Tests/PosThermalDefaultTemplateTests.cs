using System.Text.Json;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests;

/// <summary>Mẫu nhiệt V2 mặc định (K80 / K58) do máy chủ tạo cho cửa hàng mới — hóa đơn và phiếu trả hàng.</summary>
public class PosThermalDefaultTemplateTests
{
    static JsonElement Blocks(PosPrintDocumentType doc, PosPrintPaperSize size)
    {
        var html = PosPrintTemplateDefaults.BuildHtml(doc, size);
        const string marker = "<!--POS_TEMPLATE_V2-->";
        Assert.StartsWith(marker, html);
        return JsonDocument.Parse(html[marker.Length..].Trim()).RootElement.GetProperty("blocks");
    }

    static List<string> Fields(JsonElement blocks) =>
        blocks.EnumerateArray()
            .Where(b => b.TryGetProperty("field", out _))
            .Select(b => b.GetProperty("field").GetString()!)
            .ToList();

    [Theory]
    [InlineData(PosPrintPaperSize.K80)]
    [InlineData(PosPrintPaperSize.K58)]
    public void Phieu_tra_hang_mac_dinh_in_so_phieu_tra_tren_so_hd(PosPrintPaperSize size)
    {
        var f = Fields(Blocks(PosPrintDocumentType.SaleReturn, size));
        Assert.Contains("Ma_Phieu_Tra", f);
        Assert.True(f.IndexOf("Ma_Phieu_Tra") < f.IndexOf("Ma_Don_Hang"));
        // Hóa đơn bán không có dòng này.
        Assert.DoesNotContain("Ma_Phieu_Tra", Fields(Blocks(PosPrintDocumentType.SaleInvoice, size)));
    }

    [Theory]
    [InlineData(PosPrintPaperSize.K80)]
    [InlineData(PosPrintPaperSize.K58)]
    public void Hoa_don_mac_dinh_du_khoan_giam_tru_va_khach_dua_tien_thua(PosPrintPaperSize size)
    {
        var blocks = Blocks(PosPrintDocumentType.SaleInvoice, size);
        var totals = blocks.EnumerateArray().Single(b => b.GetProperty("type").GetString() == "totals");
        var tf = totals.GetProperty("fields").EnumerateArray().Select(x => x.GetString()!).ToList();
        // Tổng tiền hàng − mọi khoản giảm = TỔNG CỘNG; sau đó thanh toán / khách đưa / tiền thừa (lỗi 4, B6).
        Assert.Equal(
            new[]
            {
                "Tong_Tien_Hang", "Giam_Gia_Dong", "Chiet_Khau_Hoa_Don", "Giam_Voucher", "Giam_Diem", "Tien_Thue",
                "Phu_Thu", "Phi_Giao_Hang", "Da_Tra_Hang", "Tong_Cong", "Hinh_Thuc_Thanh_Toan", "Khach_Dua", "Tien_Thua",
            },
            tf);
        var labels = totals.GetProperty("fieldLabels");
        Assert.Equal("Khách đưa", labels.GetProperty("Khach_Dua").GetString());
        Assert.Equal("Tiền thừa", labels.GetProperty("Tien_Thua").GetString());
        // B22a: giờ, thu ngân, SĐT, địa chỉ giao, ghi chú đơn.
        var f = Fields(blocks);
        foreach (var k in new[] { "Gio", "Nguoi_Ban", "SDT", "Dia_Chi_Giao", "Ghi_Chu" })
            Assert.Contains(k, f);
        // Phiếu trả hàng giữ khối tổng một dòng HOÀN TIỀN, không có SĐT / địa chỉ giao.
        var ret = Blocks(PosPrintDocumentType.SaleReturn, size);
        var rt = ret.EnumerateArray().Single(b => b.GetProperty("type").GetString() == "totals");
        Assert.Equal(new[] { "Tong_Cong" }, rt.GetProperty("fields").EnumerateArray().Select(x => x.GetString()!));
        Assert.DoesNotContain("Dia_Chi_Giao", Fields(ret));
    }
}
