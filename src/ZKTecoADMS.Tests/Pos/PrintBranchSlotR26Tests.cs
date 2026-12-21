using System.IO.Compression;
using System.Text;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Mã máy in kiểu KiotViet + gỡ liên kết ngoài trong tệp Word (21/12/2026).</summary>
public class PrintSlotDocxR26Tests
{
    [Theory]
    [InlineData("KitchenA", "KitchenA")]
    [InlineData("kitchen d", "KitchenD")]
    [InlineData("Bếp B", "KitchenB")]
    [InlineData("Máy in báo bếp C", "KitchenC")]
    [InlineData("BartenderD", "BartenderD")]
    [InlineData("Pha chế A", "BartenderA")]
    [InlineData("Máy in pha chế B", "BartenderB")]
    [InlineData("Tem C", "StampC")]
    [InlineData("Máy in tem D", "StampD")]
    [InlineData("StampA", "StampA")]
    [InlineData("[Nội bộ] Bếp A", null)]
    [InlineData("KitchenE", null)]
    [InlineData("Bếp", null)]
    [InlineData("Quầy bar", null)]
    [InlineData("", null)]
    public void Nhan_ma_may_in(string text, string? expected) =>
        Assert.Equal(expected, PosPrinterSlots.Normalize(text));

    [Fact]
    public void Ma_suy_tu_ten_may_noi_bo() =>
        Assert.Equal("KitchenA", PosPrinterSlots.CodeOf(null, "[Nội bộ] Bếp A"));

    [Fact]
    public void Tach_o_nhieu_may() =>
        Assert.Equal(["KitchenA", "BartenderD"], PosPrinterSlots.SplitCell("KitchenA,BartenderD"));

    [Fact]
    public void Mon_nhieu_ma_chon_ma_bep_dau_tien_co_may_va_tem_rieng()
    {
        var a = Guid.NewGuid(); var d = Guid.NewGuid(); var t = Guid.NewGuid();
        var map = new Dictionary<string, Guid>(StringComparer.OrdinalIgnoreCase) { ["BartenderD"] = d, ["StampB"] = t };
        var r = PosPrinterSlotAssigner.Resolve(["KitchenA", "BartenderD", "StampB"], map);
        Assert.Equal(d, r.Kitchen);
        Assert.Equal(t, r.Label);
        map["KitchenA"] = a;
        Assert.Equal(a, PosPrinterSlotAssigner.Resolve(["KitchenA", "BartenderD"], map).Kitchen);
    }

    [Fact]
    public void Bo_quan_he_ngoai_giu_lien_ket_bam()
    {
        const string rels = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="http://169.254.169.254/latest" TargetMode="External"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://sboxpos.com" TargetMode="External"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
            """;
        var outXml = DocxExternalContent.StripRels(rels)!;
        Assert.DoesNotContain("169.254", outXml);
        Assert.Contains("sboxpos.com", outXml);
        Assert.Contains("styles.xml", outXml);
        Assert.Null(DocxExternalContent.StripRels(rels.Replace("TargetMode=\"External\"", "")));
    }

    [Fact]
    public void Xoa_lenh_truong_keo_noi_dung_ngoai_ke_ca_bi_cat_doan()
    {
        const string xml =
            "<w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText xml:space=\"preserve\"> INCLUDE</w:instrText></w:r>"
            + "<w:r><w:instrText>PICTURE \"http://10.0.0.1/a.png\" \\d</w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>"
            + "<w:r><w:t>anh</w:t></w:r><w:r><w:fldChar w:fldCharType=\"end\"/></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText> PAGE </w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"end\"/></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText> HYPERLINK \"https://sboxpos.com\" </w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"end\"/></w:r>"
            + "<w:fldSimple w:instr=\" INCLUDETEXT &quot;\\\\srv\\a.docx&quot; \"><w:r><w:t>x</w:t></w:r></w:fldSimple></w:p>";
        var outXml = DocxExternalContent.StripFields(xml)!;
        Assert.DoesNotContain("10.0.0.1", outXml);
        Assert.DoesNotContain("INCLUDE", outXml);
        Assert.Contains(" PAGE ", outXml);
        Assert.Contains("sboxpos.com", outXml);
        Assert.Contains("<w:t>anh</w:t>", outXml);
    }

    [Fact]
    public void Tep_word_qua_strip_van_mo_duoc()
    {
        using var ms = new MemoryStream();
        using (var zip = new ZipArchive(ms, ZipArchiveMode.Create, true))
        {
            void Add(string name, string body)
            {
                using var w = new StreamWriter(zip.CreateEntry(name).Open(), new UTF8Encoding(false));
                w.Write(body);
            }
            Add("word/document.xml", "<w:document><w:body><w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText>LINK Excel.Sheet \"C:\\\\x.xlsx\"</w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p></w:body></w:document>");
            Add("word/_rels/document.xml.rels", "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"r1\" Type=\"x/attachedTemplate\" Target=\"file:///etc/passwd\" TargetMode=\"External\"/></Relationships>");
        }
        var cleaned = DocxExternalContent.Strip(ms.ToArray());
        using var outZip = new ZipArchive(new MemoryStream(cleaned), ZipArchiveMode.Read);
        string Read(string n) { using var r = new StreamReader(outZip.GetEntry(n)!.Open()); return r.ReadToEnd(); }
        Assert.DoesNotContain("LINK", Read("word/document.xml"));
        Assert.DoesNotContain("passwd", Read("word/_rels/document.xml.rels"));
    }
}

/// <summary>Máy in theo chi nhánh + gán món theo mã máy in (PostgreSQL thật).</summary>
[Collection("pos-pg")]
public class PrintBranchSlotR26PgTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    async Task<Guid> PrinterAsync(Guid store, string name, Guid? branch, string? slot = null, bool route = true,
        string? brand = null)
    {
        var id = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.PosStorePrinters.Add(new PosStorePrinter
        {
            Id = id, StoreId = store, Name = name, ConnectionType = PosPrinterConnectionType.Lan,
            LanHost = "10.9." + Random.Shared.Next(1, 250) + "." + Random.Shared.Next(1, 250), LanPort = 9100,
            PaperSize = "K80", IsActive = true, BranchId = branch, SlotCode = slot, PrinterBrand = brand,
            CreatedAt = DateTime.UtcNow,
        });
        if (route)
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(), StoreId = store, PrinterId = id, DocumentType = PosPrintDocumentType.KitchenSlip,
                DefaultCopies = 1, IsActive = true, CreatedAt = DateTime.UtcNow,
            });
        await db.SaveChangesAsync();
        return id;
    }

    PosPrintDispatchService Dispatch(Infrastructure.ZKTecoDbContext db) =>
        new(db, new PosPrintDispatchTests.NullHub(), NullLogger<PosPrintDispatchService>.Instance);

    [Fact]
    public async Task Don_chi_nhanh_B_khong_ra_may_chi_nhanh_A()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        Guid a = Guid.NewGuid(), b = Guid.NewGuid();
        var pa = await PrinterAsync(store, "Bếp CN A", a, "KitchenA");
        var pb = await PrinterAsync(store, "Bếp CN B", b, "KitchenA");
        var shared = await PrinterAsync(store, "Bếp chung", null);

        await using var db = fx.NewDb();
        var dispatch = Dispatch(db);
        var forB = await dispatch.ResolvePrintersForBranchAsync(store, PosPrintDocumentType.KitchenSlip, b);
        Assert.DoesNotContain(forB, p => p.Id == pa);
        Assert.Equal(pb, forB[0].Id);
        Assert.Contains(forB, p => p.Id == shared);

        var map = await dispatch.BranchPrinterMapperAsync(store, b);
        Assert.Equal(pb, map(pa));          // món gán Bếp A của CN A → Bếp A của CN B
        Assert.Equal(shared, map(shared));  // máy dùng chung giữ nguyên

        var job = await dispatch.EnqueueJobAsync(new EnqueuePrintJobRequest(
            store, PosPrintDocumentType.KitchenSlip, PosPrintPayloadFormat.EscPosBase64,
            Convert.ToBase64String(Encoding.UTF8.GetBytes("x")), 1, "R26-" + Guid.NewGuid().ToString("N")[..6],
            null, null, "test", BranchId: b));
        Assert.Equal(pb, job.PrinterId);
        Assert.Equal(b, job.BranchId);
    }

    [Fact]
    public async Task Dat_ma_may_in_tu_gan_mon_da_nhap_excel()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var bar = await PrinterAsync(store, "Quầy pha", null, route: false);
        var tem = await PrinterAsync(store, "Máy in tem B", null, route: false, brand: "label");
        var p1 = await fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 0, 0, 20000,
            p => p.PrinterSlotCodes = "KitchenA,BartenderD,StampB");
        var p2 = await fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 0, 0, 20000,
            p => p.PrinterSlotCodes = "KitchenC");

        // Đặt mã Pha chế D cho «Quầy pha» qua API sửa máy in.
        await using (var db = fx.NewDb())
        {
            var row = await db.PosStorePrinters.AsNoTracking().SingleAsync(x => x.Id == bar);
            var ctrl = PosPgFixture.As(new PosPrintersController(db, Dispatch(db), NullLogger<PosPrintersController>.Instance), store);
            var res = await ctrl.Update(bar, new PosPrintersController.PrinterSaveDto(
                row.Name, row.ConnectionType, row.PrinterBrand, row.PaperSize, row.TextMode, null, null, row.LanHost,
                row.LanPort, null, row.FeedBeforeCut, row.PartialCut, null, null, null, null, null, null, null,
                SlotCode: "Pha chế D"));
            Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(res.Result);
        }
        await using (var db = fx.NewDb())
        {
            Assert.Equal("BartenderD", (await db.PosStorePrinters.AsNoTracking().SingleAsync(x => x.Id == bar)).SlotCode);
            var a = await db.PosProducts.AsNoTracking().SingleAsync(x => x.Id == p1.Id);
            Assert.Equal(bar, a.DefaultPrinterId);   // KitchenA chưa có máy → mã bếp kế tiếp BartenderD
            Assert.Null((await db.PosProducts.AsNoTracking().SingleAsync(x => x.Id == p2.Id)).DefaultPrinterId);
            // Tem B: máy tên «Máy in tem B» suy ra mã — gán khi máy đó đổi mã / tên; ở đây gọi thẳng bộ gán.
            Assert.True(await PosPrinterSlotAssigner.ApplyAsync(db, store, ["StampB"]) >= 1);
        }
        await using (var db = fx.NewDb())
            Assert.Equal(tem, (await db.PosProducts.AsNoTracking().SingleAsync(x => x.Id == p1.Id)).DefaultLabelPrinterId);
    }
}
