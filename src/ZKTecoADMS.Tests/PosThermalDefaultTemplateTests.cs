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

    [Theory]
    [InlineData(PosPrintPaperSize.K80)]
    [InlineData(PosPrintPaperSize.K58)]
    public void Mau_goc_co_logo_va_moc_ban_chuan(PosPrintPaperSize size)
    {
        var html = PosPrintTemplateDefaults.BuildHtml(PosPrintDocumentType.SaleInvoice, size);
        var root = JsonDocument.Parse(html["<!--POS_TEMPLATE_V2-->".Length..].Trim()).RootElement;
        // Mốc bản chuẩn: app không chèn thêm trường cho mẫu đã đủ (khớp kPosPrintStdRev).
        Assert.Equal(2, root.GetProperty("stdRev").GetInt32());
        var first = root.GetProperty("blocks")[0];
        Assert.Equal("image", first.GetProperty("type").GetString());
        Assert.True(first.GetProperty("storeLogo").GetBoolean());
    }

    [Theory]
    [InlineData(PosPrintDocumentType.KitchenSlip, PosPrintPaperSize.K80)]
    [InlineData(PosPrintDocumentType.KitchenSlip, PosPrintPaperSize.K58)]
    [InlineData(PosPrintDocumentType.KitchenVoid, PosPrintPaperSize.K80)]
    public void Phieu_bep_goc_co_luot_goi_loai_don_so_khach_tong_mon_ghi_chu_don(PosPrintDocumentType doc, PosPrintPaperSize size)
    {
        var blocks = Blocks(doc, size);
        var f = Fields(blocks);
        foreach (var k in new[] { "Ten_Ban", "Dot_Goi", "Loai_Don", "So_Khach", "Tong_So_Mon", "Ghi_Chu_Don" })
            Assert.Contains(k, f);
        var types = blocks.EnumerateArray().Select(b => b.GetProperty("type").GetString()).ToList();
        var items = types.IndexOf("lineItemsKitchen");
        // Lượt gọi trên danh sách món, tổng số món + ghi chú đơn dưới danh sách.
        Assert.True(f.IndexOf("Dot_Goi") >= 0 && blocks[items - 1].GetProperty("type").GetString() == "divider");
        var after = blocks.EnumerateArray().Skip(items + 1)
            .Where(b => b.TryGetProperty("field", out _)).Select(b => b.GetProperty("field").GetString()).ToList();
        Assert.Equal(new[] { "Tong_So_Mon", "Ghi_Chu_Don" }, after);
        Assert.Contains("{Gio}", blocks.ToString());
    }

    [Theory]
    [InlineData(PosPrintPaperSize.Label50x30)]
    [InlineData(PosPrintPaperSize.Label40x30)]
    public void Tem_ly_goc_theo_bo_cuc_fnb(PosPrintPaperSize size)
    {
        var html = PosPrintTemplateDefaults.BuildHtml(PosPrintDocumentType.KitchenLabel, size);
        // TÊN QUÁN / mã đơn + giờ / tên món / topping + ghi chú / bàn__[ly/tổng]__giá — đúng thứ tự.
        var order = new[] { "{Ten_Cua_Hang}", "{Ma_Don_Hang} {Gio}", "{Ten_Hang_Hoa}", "{Ghi_Chu}", "{Ten_Ban}", "[{So_Luong}]", "{Don_Gia}₫" };
        var at = -1;
        foreach (var k in order)
        {
            var i = html.IndexOf(k, StringComparison.Ordinal);
            Assert.True(i > at, $"{k} sai vị trí");
            at = i;
        }
        Assert.Contains("text-transform:uppercase", html);
    }
}
