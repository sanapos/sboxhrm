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
}
