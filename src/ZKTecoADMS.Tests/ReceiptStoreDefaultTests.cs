using System.Text.Json;
using Xunit;
using ZKTecoADMS.Api.Controllers;

namespace ZKTecoADMS.Tests;

/// <summary>Tên/địa chỉ/SĐT trên hóa đơn mặc định theo thông tin cửa hàng khi chủ chưa đặt.</summary>
public class ReceiptStoreDefaultTests
{
    static JsonElement Rs(string? json) => JsonDocument.Parse(json!).RootElement.GetProperty("receiptStore");

    [Fact]
    public void Cua_hang_moi_chua_co_ExtraJson_lay_ten_cua_hang()
    {
        var json = PosSellIndustryController.WithReceiptStoreDefault(null, "Quán Mây", "12 Bạch Đằng, Đà Nẵng", "0905123456");
        var rs = Rs(json);
        Assert.Equal("Quán Mây", rs.GetProperty("name").GetString());
        Assert.Equal("12 Bạch Đằng, Đà Nẵng", rs.GetProperty("address").GetString());
        Assert.Equal("0905123456", rs.GetProperty("phone").GetString());
    }

    [Fact]
    public void Gia_tri_chu_da_dat_giu_nguyen_chi_dien_truong_chua_co()
    {
        // address "" = chủ cửa hàng cố ý để trống (trước đây bị điền lại nên không xóa được); phone null = chưa đặt.
        var extra = """{"sellTax":{"mode":"added"},"receiptStore":{"name":"Mây Coffee - CN1","address":"","phone":null}}""";
        var json = PosSellIndustryController.WithReceiptStoreDefault(extra, "Quán Mây", "12 Bạch Đằng", "0905123456");
        var rs = Rs(json);
        Assert.Equal("Mây Coffee - CN1", rs.GetProperty("name").GetString());
        Assert.Equal("", rs.GetProperty("address").GetString());
        Assert.Equal("0905123456", rs.GetProperty("phone").GetString());
        Assert.Equal("added", JsonDocument.Parse(json!).RootElement.GetProperty("sellTax").GetProperty("mode").GetString());
    }

    [Fact]
    public void Ten_in_rong_van_lay_ten_cua_hang()
    {
        var json = PosSellIndustryController.WithReceiptStoreDefault(
            """{"receiptStore":{"name":"","address":""}}""", "Quán Mây", "12 Bạch Đằng", null);
        Assert.Equal("Quán Mây", Rs(json).GetProperty("name").GetString());
        Assert.Equal("", Rs(json).GetProperty("address").GetString());
    }

    [Fact]
    public void Gui_lai_mac_dinh_tu_GET_khong_doi_DB()
    {
        // DB chưa có receiptStore; màn khác gửi lại ExtraJson đã điền mặc định → bỏ phần mặc định.
        var before = """{"customerDisplay":{"viewerCode":"abc"}}""";
        var echoed = PosSellIndustryController.WithReceiptStoreDefault(before, "Quán Mây", "12 Bạch Đằng", "0905")!
            .Replace("\"abc\"", "\"xyz\"");
        var kept = PosSellIndustryController.DropEchoedReceiptStoreDefault(before, echoed, "Quán Mây", "12 Bạch Đằng", "0905");
        var root = JsonDocument.Parse(kept!).RootElement;
        Assert.False(root.TryGetProperty("receiptStore", out _));
        Assert.Equal("xyz", root.GetProperty("customerDisplay").GetProperty("viewerCode").GetString());

        // Tên in "" trong DB (GET điền tên cửa hàng) → gửi lại giữ "".
        var before2 = """{"receiptStore":{"name":"","address":"Kho 2"}}""";
        var echoed2 = PosSellIndustryController.WithReceiptStoreDefault(before2, "Quán Mây", "12 Bạch Đằng", "0905");
        var kept2 = JsonDocument.Parse(PosSellIndustryController.DropEchoedReceiptStoreDefault(
            before2, echoed2, "Quán Mây", "12 Bạch Đằng", "0905")!).RootElement.GetProperty("receiptStore");
        Assert.Equal("", kept2.GetProperty("name").GetString());
        Assert.Equal("Kho 2", kept2.GetProperty("address").GetString());
        Assert.False(kept2.TryGetProperty("phone", out _));

        // Đổi thật (khác mặc định) thì giữ nguyên thay đổi.
        var changed = """{"receiptStore":{"name":"Tên mới","address":"12 Bạch Đằng"}}""";
        var kept3 = JsonDocument.Parse(PosSellIndustryController.DropEchoedReceiptStoreDefault(
            "{}", changed, "Quán Mây", "12 Bạch Đằng", "0905")!).RootElement.GetProperty("receiptStore");
        Assert.Equal("Tên mới", kept3.GetProperty("name").GetString());
        Assert.False(kept3.TryGetProperty("address", out _));
    }

    [Fact]
    public void ExtraJson_hong_tra_nguyen_van()
    {
        Assert.Equal("{not json", PosSellIndustryController.WithReceiptStoreDefault("{not json", "A", null, null));
    }
}
