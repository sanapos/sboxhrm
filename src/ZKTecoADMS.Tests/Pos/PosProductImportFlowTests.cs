using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Nhập Excel hàng hóa qua máy chủ thật (PostgreSQL): xem trước không ghi, trùng trong tệp, nhập lại không nhân đôi; dòng phiếu khớp theo tên.</summary>
[Collection("pos-pg")]
public class PosProductImportFlowTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static byte[] Book(params object?[][] rows)
    {
        using var wb = new XLWorkbook();
        var ws = wb.AddWorksheet("Sheet1");
        for (var r = 0; r < rows.Length; r++)
            for (var c = 0; c < rows[r].Length; c++)
                if (rows[r][c] != null) ws.Cell(r + 1, c + 1).Value = XLCellValue.FromObject(rows[r][c]);
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        return ms.ToArray();
    }

    async Task<string> SendAsync(Guid store, byte[] bytes, bool preview = false)
    {
        await using var db = Fx.NewDb();
        var ctl = PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store);
        var form = new FormFile(new MemoryStream(bytes), 0, bytes.Length, "file", "hang.xlsx");
        var data = Data(preview ? await ctl.PreviewExcelFile(form, null) : await ctl.ImportExcelFile(form, null));
        return System.Text.Json.JsonSerializer.Serialize(data,
            new System.Text.Json.JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }

    static readonly object?[] Head = ["Mã hàng", "Mã vạch", "Tên hàng", "Nhóm hàng", "Giá bán", "Giá vốn", "Tồn kho", "ĐVT"];

    [Fact]
    public async Task Xem_truoc_ra_dung_ket_qua_ma_khong_ghi_gi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var file = Book(Head, ["A1", null, "Bia", "Đồ uống>>Bia", 20000, 15000, 10, "Lon"], ["A2", null, "Rượu", "Đồ uống>>Rượu", 90000, 50000, 2, "Chai"]);
        var preview = await SendAsync(store, file, preview: true);
        Assert.Contains("\"created\":2", preview);
        Assert.Contains("Đồ uống › Bia", preview);
        await using (var db = Fx.NewDb())
        {
            Assert.Equal(0, await db.PosProducts.CountAsync(p => p.StoreId == store));
            Assert.Equal(0, await db.PosProductCategories.CountAsync(p => p.StoreId == store));
            Assert.Equal(0, await db.PosStockTransactions.CountAsync(p => p.StoreId == store));
        }
        Assert.Contains("\"created\":2", await SendAsync(store, file));
        await using var db2 = Fx.NewDb();
        var cats = await db2.PosProductCategories.Where(c => c.StoreId == store).ToListAsync();
        Assert.Equal(["Bia", "Rượu", "Đồ uống"], cats.Select(c => c.Name).OrderBy(x => x, StringComparer.Ordinal));
        var root = cats.Single(c => c.Name == "Đồ uống");
        Assert.All(cats.Where(c => c.Name != "Đồ uống"), c => Assert.Equal(root.Id, c.ParentId));
    }

    [Fact]
    public async Task Trung_ma_trung_ma_vach_trong_tep_khong_mat_hang_va_nhap_lai_khong_nhan_doi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var file = Book(Head,
            ["A1", "8930000000011", "Bút bi A", null, 5000, 3000, 10, "Cây"],
            ["A2", "8930000000011", "Bút bi B", null, 6000, 3000, 10, "Cây"], // trùng mã vạch
            ["A1", null, "Thước kẻ", null, 7000, 3000, 10, "Cây"], // trùng mã, khác hàng
            ["A1", null, "Bút bi A", null, 9999, 3000, 99, "Cây"], // lặp lại
            ["A5", null, "Tẩy", null, 4000, 1000, -7, "Cục"],
            [null, null, "Thước kẻ 30cm", null, "liên hệ", 1000, 1, "Cây"]);
        for (var round = 0; round < 3; round++)
        {
            var res = await SendAsync(store, file);
            Assert.Contains(round == 0 ? "\"created\":5" : "\"created\":0", res);
            Assert.Contains("Dòng 5 «Bút bi A»", res);
            Assert.Contains("Dòng 4 «Thước kẻ»", round == 0 ? res : "Dòng 4 «Thước kẻ»");
            Assert.Contains("không gán mã vạch", res);
            Assert.Contains("liên hệ", res);
            await using var db = Fx.NewDb();
            var ps = await db.PosProducts.Where(p => p.StoreId == store && p.Deleted == null).ToListAsync();
            Assert.Equal(5, ps.Count);
            var a = ps.Single(p => p.ProductCode == "A1");
            Assert.Equal(("Bút bi A", 5000m, 10m, "8930000000011"), (a.Name, a.BasePrice, a.OnHandQty, a.Barcode));
            Assert.Null(ps.Single(p => p.Name == "Bút bi B").Barcode);
            Assert.Equal(7000m, ps.Single(p => p.Name == "Thước kẻ").BasePrice);
            Assert.Equal(0m, ps.Single(p => p.Name == "Tẩy").OnHandQty);
        }
    }

    [Fact]
    public async Task Doi_cheo_ma_vach_hai_hang_bang_tep_van_duoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await SendAsync(store, Book(Head, ["C1", "111111", "A", null, 1000, 0, 0, "Cái"], ["C2", "222222", "B", null, 1000, 0, 0, "Cái"]));
        var res = await SendAsync(store, Book(Head, ["C1", "222222", "A", null, 1000, 0, 0, "Cái"], ["C2", "111111", "B", null, 1000, 0, 0, "Cái"]));
        Assert.DoesNotContain("không gán mã vạch", res);
        await using var db = Fx.NewDb();
        var ps = await db.PosProducts.Where(p => p.StoreId == store).ToDictionaryAsync(p => p.ProductCode, p => p.Barcode);
        Assert.Equal(("222222", "111111"), (ps["C1"], ps["C2"]));
    }

    [Fact]
    public async Task Vat_nhap_tu_tep_va_o_trong_giu_thue_cu()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await SendAsync(store, Book(["Mã hàng", "Tên hàng", "Giá bán", "VAT (%)"], ["V1", "A", 1000, 5], ["V2", "B", 1000, "KCT"], ["V3", "C", 1000, null]));
        await SendAsync(store, Book(["Mã hàng", "Tên hàng", "Giá bán", "VAT (%)"], ["V1", "A", 2000, null], ["V2", "B", 2000, 10]));
        await using var db = Fx.NewDb();
        var ps = await db.PosProducts.Where(p => p.StoreId == store).ToDictionaryAsync(p => p.ProductCode);
        Assert.Equal((5m, false), (ps["V1"].VatRate, ps["V1"].VatExempt));
        Assert.Equal((10m, false), (ps["V2"].VatRate, ps["V2"].VatExempt));
        Assert.Equal((8m, false), (ps["V3"].VatRate, ps["V3"].VatExempt));
    }

    [Fact]
    public async Task Bang_ke_nha_cung_cap_khong_co_ma_thi_khop_theo_ten()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var bia = await Fx.AddProductAsync(store, "Bia Tiger lon 330ml", PosProductType.Goods, 0, 0, 15000);
        await Fx.AddProductAsync(store, "Bánh mì bơ", PosProductType.Goods, 0, 0, 15000);
        await Fx.AddProductAsync(store, "Bánh mì bò", PosProductType.Goods, 0, 0, 15000);
        await Fx.AddProductAsync(store, "Tổng hợp vitamin C", PosProductType.Goods, 0, 0, 15000);
        var file = Book(
            ["CÔNG TY NƯỚC GIẢI KHÁT ABC"], ["Phiếu giao hàng số 0123"],
            ["STT", "Tên hàng hóa, dịch vụ", "Đơn vị tính", "Số lượng", "Đơn giá (VNĐ)", "Thành tiền"],
            [1, 2, 3, 4, 5, "6=4x5"],
            [1, "Bia Tiger lon 330ml", "Cái", 48, 12500, 600000],
            [2, "BANH MI BO", "Cái", 10, 8000, 80000], // bỏ dấu: hai hàng cùng khớp
            [3, "Nước lạ", "Cái", 5, 1000, 5000],
            [4, "Tổng hợp vitamin C", "Cái", 2, "9.500", 19000],
            [null, "Tổng cộng", null, 65, null, 704000],
            [null, "Thuế GTGT 8%", null, null, null, 56320],
            [null, "Người giao hàng", null, null, null, null]);
        var parsed = PosDocLineExcel.Parse(file, "phieu.xlsx", PosDocLinePurpose.Purchase);
        Assert.Null(parsed.FatalError);
        Assert.Equal([5, 6, 7, 8], parsed.Lines.Select(l => l.Row));
        await using var db = Fx.NewDb();
        var res = await PosDocLineResolver.ResolveAsync(db, store, PosDocLinePurpose.Purchase, null, null, parsed.Lines, true);
        Assert.Equal([true, false, false, true], res.Lines.Select(l => l.Ok));
        Assert.Equal((bia.Id, 48m, 12500m), (res.Lines[0].ProductId, res.Lines[0].Qty, res.Lines[0].Price));
        Assert.Contains("trùng ở 2 hàng", res.Lines[1].Error);
        Assert.Contains("Chưa có hàng tên «Nước lạ»", res.Lines[2].Error);
        Assert.Equal(9500m, res.Lines[3].Price);

        // Mã riêng của nhà cung cấp + đúng tên → khớp kèm cảnh báo; dán tên vào ô mã cũng khớp.
        var mixed = await PosDocLineResolver.ResolveAsync(db, store, PosDocLinePurpose.Purchase, null, null,
            [new(1, "NCC-777", Qty: 1, Price: 1, Name: "bia tiger  lon 330ml"), new(2, "Bia Tiger lon 330ml", Qty: 2)], true);
        Assert.All(mixed.Lines, l => Assert.True(l.Ok));
        Assert.Contains("NCC-777", mixed.Lines[0].Warning);
        Assert.Null(mixed.Lines[1].Warning);
    }

    [Fact]
    public async Task Cach_tinh_tien_dich_vu_nhap_xuat_va_o_loai_trong()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await SendAsync(store, Book(["Mã hàng", "Tên hàng", "Loại hàng", "ĐVT", "Giá bán", "Cách tính tiền"],
            ["G1", "Giờ hát", "Dịch vụ", "Giờ", 200000, "Theo giờ; tối thiểu 60 phút; làm tròn 15 phút"],
            ["T1", "Thẻ gym", "Dịch vụ", "Thẻ", 600000, "Không giới hạn buổi; hạn 30 ngày"]));
        async Task CheckAsync()
        {
            await using var db = Fx.NewDb();
            var p = await db.PosProducts.Where(x => x.StoreId == store).ToDictionaryAsync(x => x.ProductCode);
            Assert.Equal((PosProductType.Service, PosServiceBillingMode.PerHour, 60, 15), (p["G1"].ProductType, p["G1"].ServiceBillingMode, p["G1"].MinBillMinutes, p["G1"].BillRoundMinutes));
            Assert.Equal((PosServiceBillingMode.PerSession, 9999, 30), (p["T1"].ServiceBillingMode, p["T1"].SessionPackCount, p["T1"].SessionPackValidDays));
        }
        await CheckAsync();
        // Ô loại hàng, ô cách tính tiền để trống: giữ nguyên dịch vụ và cách tính.
        await SendAsync(store, Book(["Mã hàng", "Tên hàng", "Loại hàng", "Giá bán", "Cách tính tiền"], ["G1", "Giờ hát", null, 220000, null], ["T1", "Thẻ gym", null, 650000, null]));
        await CheckAsync();
        // Hàng mới không có cột: hiểu theo ĐVT / tên và nhắc soát lại.
        var res = await SendAsync(store, Book(["Mã hàng", "Tên hàng", "Loại hàng", "ĐVT", "Giá bán"], ["S1", "Thuê sân", null, "Giờ", 120000], ["P1", "Gói PT 10 buổi", "Dịch vụ", "Gói", 3500000]));
        Assert.Contains("kiểm tra lại", res);
        await using var db2 = Fx.NewDb();
        var n = await db2.PosProducts.Where(x => x.StoreId == store).ToDictionaryAsync(x => x.ProductCode);
        Assert.Equal((PosProductType.Service, PosServiceBillingMode.PerHour), (n["S1"].ProductType, n["S1"].ServiceBillingMode));
        Assert.Equal((10, 90), (n["P1"].SessionPackCount, n["P1"].SessionPackValidDays));
    }

    [Fact]
    public async Task Cot_nhom_topping_gan_mon_nhap_lai_khong_doi_va_go_duoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        object?[] head = ["Mã hàng", "Tên hàng", "Loại hàng", "ĐVT", "Giá bán", "Nhóm topping"];
        async Task<Dictionary<string, (bool Allow, string Text)>> StateAsync()
        {
            await using var db = Fx.NewDb();
            var texts = await PosToppingGroupExcel.TextsAsync(db, store);
            return await db.PosProducts.Where(p => p.StoreId == store && p.Deleted == null)
                .ToDictionaryAsync(p => p.ProductCode, p => (p.AllowToppings, texts.GetValueOrDefault(p.Id, "")));
        }

        // Dòng món đứng TRƯỚC dòng topping; món ghi cả tên nhóm lẫn tên một topping; sai chính tả thì báo.
        var file = Book(head,
            ["M1", "Trà sữa", "Hàng hóa", "Ly", 45000, "Topping trà sữa"],
            ["M2", "Trà đào", "Hàng hóa", "Ly", 40000, "Topping trà sữa, Kem cheese"],
            ["M3", "Bánh", "Hàng hóa", "Cái", 20000, null],
            ["M4", "Cà phê", "Hàng hóa", "Ly", 25000, "Topin tra sua"],
            ["T1", "Trân châu", "Topping", "Phần", 5000, "Topping trà sữa"],
            ["T2", "Thạch", "Topping", "Phần", 6000, "topping TRÀ SỮA; Topping chè"],
            ["T3", "Kem cheese", "Topping", "Phần", 10000, null],
            ["T4", "Pudding", "Topping", "Phần", 8000, null]);
        Assert.Contains("Topin tra sua", await SendAsync(store, file, preview: true));
        await using (var db = Fx.NewDb()) Assert.Equal(0, await db.PosToppingGroups.CountAsync(g => g.StoreId == store));

        var res = await SendAsync(store, file);
        Assert.Contains("Topin tra sua", res);
        Assert.Contains("1 topping chưa thuộc nhóm nào", res);
        Assert.Contains("Pudding", res);
        var s1 = await StateAsync();
        Assert.Equal((true, "Topping trà sữa"), s1["M1"]);
        Assert.Equal((true, "Topping trà sữa; Kem cheese"), s1["M2"]);
        Assert.Equal((false, ""), s1["M3"]);
        Assert.Equal((false, ""), s1["M4"]);
        Assert.Equal("Topping trà sữa; Topping chè", s1["T2"].Text);
        await using (var db = Fx.NewDb()) Assert.Equal(2, await db.PosToppingGroups.CountAsync(g => g.StoreId == store && g.Deleted == null));

        // Giá phụ thu riêng đặt trong app phải còn sau khi nhập lại đúng tệp đó.
        await using (var db = Fx.NewDb())
        {
            var it = await db.PosToppingGroupItems.AsTracking().FirstAsync(i => i.StoreId == store && i.ToppingProduct!.ProductCode == "T1");
            it.ExtraPrice = 3000;
            await db.SaveChangesAsync();
        }
        await SendAsync(store, file);
        Assert.Equal(s1, await StateAsync());
        await using (var db = Fx.NewDb())
        {
            Assert.Equal(3000m, (await db.PosToppingGroupItems.SingleAsync(i => i.StoreId == store && i.ToppingProduct!.ProductCode == "T1")).ExtraPrice);
            Assert.Equal(3, await db.PosToppingGroupItems.CountAsync(i => i.StoreId == store && i.Deleted == null));
            Assert.Equal(2, await db.PosProductToppingGroupLinks.CountAsync(i => i.StoreId == store && i.Deleted == null));
        }

        // Tệp không có cột: giữ nguyên. Gõ sai một tên: không gỡ cái đang có. «Không»: gỡ hết. Bớt tên: gỡ đúng tên đó. Gắn lại được.
        await SendAsync(store, Book(["Mã hàng", "Tên hàng", "Giá bán"], ["M1", "Trà sữa", 46000]));
        Assert.Equal((true, "Topping trà sữa"), (await StateAsync())["M1"]);
        await SendAsync(store, Book(head, ["M1", "Trà sữa", "Hàng hóa", "Ly", 45000, "Pudding; Sai tên"], ["M2", "Trà đào", "Hàng hóa", "Ly", 40000, "Topping trà sữa"]));
        var s2 = await StateAsync();
        Assert.Equal((true, "Topping trà sữa; Pudding"), s2["M1"]);
        Assert.Equal((true, "Topping trà sữa"), s2["M2"]);
        await SendAsync(store, Book(head, ["M1", "Trà sữa", "Hàng hóa", "Ly", 45000, "Không"]));
        Assert.Equal((false, ""), (await StateAsync())["M1"]);
        await SendAsync(store, Book(head, ["M1", "Trà sữa", "Hàng hóa", "Ly", 45000, "Topping trà sữa"]));
        Assert.Equal((true, "Topping trà sữa"), (await StateAsync())["M1"]);
    }
}
