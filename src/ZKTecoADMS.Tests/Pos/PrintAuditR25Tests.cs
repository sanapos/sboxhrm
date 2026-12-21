using System.IO.Compression;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Đợt rà mẫu in / thiết lập in / hàng đợi in (21/12/2026).</summary>
public class PrintAuditR25Tests
{
    static Dictionary<string, ModulePermissionDto> Map(params string[] modules) =>
        modules.ToDictionary(m => m, m => new ModulePermissionDto
        {
            Module = m, CanView = true, CanCreate = true, CanEdit = true, CanDelete = true,
        });

    [Theory]
    [InlineData(ModulePermissionAction.Create)]
    [InlineData(ModulePermissionAction.Edit)]
    [InlineData(ModulePermissionAction.Delete)]
    public void Quyen_hang_hoa_khong_keo_theo_sua_mau_in(ModulePermissionAction action) =>
        Assert.False(ModulePermissionImplicitGrants.TryGrant("PosPrintTemplates", action, Map("PosProducts")));

    [Fact]
    public void Quyen_hang_hoa_van_xem_duoc_mau_in() =>
        Assert.True(ModulePermissionImplicitGrants.TryGrant("PosPrintTemplates", ModulePermissionAction.View, Map("PosProducts")));

    [Fact]
    public void Quyen_hang_hoa_van_keo_theo_phieu_nhap() =>
        Assert.True(ModulePermissionImplicitGrants.TryGrant("PosPurchaseReceipts", ModulePermissionAction.Edit, Map("PosProducts")));

    [Theory]
    [InlineData("<p>A</p><script>alert(1)</script><p>B</p>", "<p>A</p><p>B</p>")]
    [InlineData("<img src=\"x\" onerror=\"fetch('//e')\">", "<img src=\"x\">")]
    [InlineData("<a href=\"javascript:alert(1)\">x</a>", "<a href=\"#blocked:alert(1)\">x</a>")]
    [InlineData("<iframe src=\"//evil\"></iframe><b>{Tong_Cong}</b>", "<b>{Tong_Cong}</b>")]
    [InlineData("<scr<script></script>ipt>alert(1)</script>", "alert(1)")]
    public void Lam_sach_mau_in_khi_luu(string input, string expected) =>
        Assert.Equal(expected, OfficePdfConverter.StripActiveContent(input));

    [Fact]
    public void Lam_sach_giu_anh_link_va_truong()
    {
        const string html = "<!--POS_A4_V9 paper=\"A4\"--><img src=\"https://cdn.example/logo.png\" style=\"width:80px\">"
            + "<a href=\"https://sboxpos.com\">web</a><!--IF:Ghi_Chu--><div>{Ghi_Chu}</div><!--ENDIF:Ghi_Chu-->";
        Assert.Equal(html, OfficePdfConverter.StripActiveContent(html));
    }

    [Fact]
    public void Ten_mau_cat_120_ky_tu()
    {
        Assert.Equal(120, PosPrintTemplatesController.FitName(new string('a', 300)).Length);
        Assert.Equal("Hóa đơn", PosPrintTemplatesController.FitName("  Hóa đơn  "));
    }

    static byte[] Zip(params (string Name, byte[] Data)[] entries)
    {
        using var ms = new MemoryStream();
        using (var z = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
        {
            foreach (var (name, data) in entries)
            {
                using var s = z.CreateEntry(name, CompressionLevel.Optimal).Open();
                s.Write(data);
            }
        }
        return ms.ToArray();
    }

    [Fact]
    public void Bom_zip_bi_chan()
    {
        var bomb = Zip(("word/document.xml", "<w:document/>"u8.ToArray()), ("word/media/big.bin", new byte[70 * 1024 * 1024]));
        Assert.True(bomb.Length < 1_000_000);
        var ex = Assert.Throws<InvalidOperationException>(() => DocxTemplateEngine.EnsureSafeArchive(bomb));
        Assert.Contains("quá lớn", ex.Message);
    }

    [Fact]
    public void File_word_binh_thuong_qua_kiem() =>
        DocxTemplateEngine.EnsureSafeArchive(Zip(("word/document.xml", new byte[200_000])));

    [Fact]
    public void Soft_requeue_chi_nhan_in_xong_tu_agent_cu()
    {
        var old = Guid.NewGuid();
        var other = Guid.NewGuid();
        Assert.True(PosPrintDispatchService.CanAcceptComplete(PosPrintJobStatus.Queued, null, "SOFT_REQUEUE", old, old));
        Assert.False(PosPrintDispatchService.CanAcceptComplete(PosPrintJobStatus.Queued, null, "SOFT_REQUEUE", other, old));
        // Dòng cũ chưa ghi Agent giữ lệnh: giữ cách cũ.
        Assert.True(PosPrintDispatchService.CanAcceptComplete(PosPrintJobStatus.Queued, null, "SOFT_REQUEUE", other, null));
    }

    [Fact]
    public void Mau_chung_A5_khai_kho_A5()
    {
        var a5 = PosPrintTemplateDefaults.BuildHtml(PosPrintDocumentType.Quote, PosPrintPaperSize.A5);
        var a4 = PosPrintTemplateDefaults.BuildHtml(PosPrintDocumentType.Quote, PosPrintPaperSize.A4);
        Assert.Contains("paper=\"A5\"", a5);
        Assert.Contains("paper=\"A4\"", a4);
    }
}
