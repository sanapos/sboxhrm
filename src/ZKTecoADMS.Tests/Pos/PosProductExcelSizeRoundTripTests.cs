using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Món có size tạo trong app (size mặc định «Ly» = Giá bán; «Size L» = biến thể _unit + ĐVT cùng tên):
/// file Excel xuất ra phải thấy giá size ngay ở sheet hàng, và nhập lại sửa giá ở BẤT KỲ sheet nào thì máy bán
/// (lấy giá biến thể) đổi theo — trước đây sửa ở DonVi không có tác dụng, thêm size ở BienThe làm mất size mặc định.
/// </summary>
[Collection("pos-pg")]
public class PosProductExcelSizeRoundTripTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Fact]
    public async Task Xuat_excel_sheet_hang_co_gia_size_va_BienThe_ngay_sau_sheet_hang()
    {
        if (NoDb) return;
        var (store, product) = await SeedMilkTeaAsync();

        using var wb = await ExportAsync(store);
        var names = wb.Worksheets.Select(w => w.Name).ToList();
        Assert.Equal(names.IndexOf("Topping") + 1, names.IndexOf("BienThe"));
        Assert.True(names.IndexOf("DonVi") < names.IndexOf("Combo"));

        var ws = wb.Worksheet("DichVu");
        // Size quy đổi 1 nằm ở cột «Size khác» (sửa được); cột «chỉ xem» không lặp lại.
        var (headerRow, col) = FindHeader(ws, PosProductsController.OtherSizesHeader);
        var dataRow = FindRow(ws, headerRow, product.ProductCode);
        Assert.Equal("Size L=38000", ws.Cell(dataRow, col).GetString());
        var (_, viewCol) = FindHeader(ws, PosProductsController.OtherPricesHeader);
        Assert.Equal("", ws.Cell(dataRow, viewCol).GetString());

        var donVi = wb.Worksheet("DonVi");
        var sizeRow = FindRow(donVi, 2, product.ProductCode, "Size L");
        Assert.Contains("BienThe", donVi.Cell(sizeRow, 8).GetString());
    }

    [Fact]
    public async Task Sua_gia_size_o_DonVi_thi_bien_the_doi_theo()
    {
        if (NoDb) return;
        var (store, product) = await SeedMilkTeaAsync();

        using var wb = await ExportAsync(store);
        var donVi = wb.Worksheet("DonVi");
        donVi.Cell(FindRow(donVi, 2, product.ProductCode, "Size L"), 4).Value = 40000;
        await ImportAsync(store, wb);

        var (variant, unit, p) = await LoadAsync(product.Id, "Size L");
        Assert.Equal(40000, variant.BasePrice);
        Assert.Equal(40000, unit.BasePrice);
        Assert.Equal(30000, p.BasePrice);
    }

    [Fact]
    public async Task Sua_gia_size_o_BienThe_thi_DVT_doi_theo_va_DonVi_cu_khong_de_lai()
    {
        if (NoDb) return;
        var (store, product) = await SeedMilkTeaAsync();

        using var wb = await ExportAsync(store);
        var bienThe = wb.Worksheet("BienThe");
        var (_, priceCol) = FindHeader(bienThe, "Giá bán");
        bienThe.Cell(FindRow(bienThe, 2, product.ProductCode, "Size L"), priceCol).Value = 42000;
        await ImportAsync(store, wb);

        var (variant, unit, _) = await LoadAsync(product.Id, "Size L");
        Assert.Equal(42000, variant.BasePrice);
        Assert.Equal(42000, unit.BasePrice);
    }

    [Fact]
    public async Task Sua_ca_hai_sheet_khac_nhau_thi_lay_BienThe_va_bao_canh_bao()
    {
        if (NoDb) return;
        var (store, product) = await SeedMilkTeaAsync();

        using var wb = await ExportAsync(store);
        var bienThe = wb.Worksheet("BienThe");
        var (_, priceCol) = FindHeader(bienThe, "Giá bán");
        bienThe.Cell(FindRow(bienThe, 2, product.ProductCode, "Size L"), priceCol).Value = 42000;
        var donVi = wb.Worksheet("DonVi");
        donVi.Cell(FindRow(donVi, 2, product.ProductCode, "Size L"), 4).Value = 41000;
        var result = await ImportAsync(store, wb);

        var (variant, unit, _) = await LoadAsync(product.Id, "Size L");
        Assert.Equal(42000, variant.BasePrice);
        Assert.Equal(42000, unit.BasePrice);
        Assert.Contains("giá khác sheet BienThe", result);
    }

    [Fact]
    public async Task Them_dong_BienThe_la_them_size_va_van_giu_size_mac_dinh()
    {
        if (NoDb) return;
        var (store, product) = await SeedMilkTeaAsync();

        using var wb = await ExportAsync(store);
        var bienThe = wb.Worksheet("BienThe");
        var (_, priceCol) = FindHeader(bienThe, "Giá bán");
        var r = bienThe.LastRowUsed()!.RowNumber() + 1;
        bienThe.Cell(r, 1).Value = product.ProductCode;
        bienThe.Cell(r, 2).Value = "Size XL";
        bienThe.Cell(r, priceCol).Value = 45000;
        await ImportAsync(store, wb);

        var (variant, unit, _) = await LoadAsync(product.Id, "Size XL");
        Assert.True(PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson));
        Assert.Equal("Size XL", PosVariantStockHelper.UnitNameOf(variant.AttributeJson));
        Assert.Equal(45000, variant.BasePrice);
        Assert.Equal(45000, unit.BasePrice);
        Assert.Equal(1, unit.ConversionRate);
        Assert.True(unit.IsDirectSale);

        // Không có biến thể «thuộc tính» nào → máy bán vẫn bán size mặc định «Ly».
        await using var db = Fx.NewDb();
        Assert.DoesNotContain(await db.PosProductVariants.Where(v => v.ProductId == product.Id && v.Deleted == null).ToListAsync(),
            v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson));
    }

    [Fact]
    public async Task Sua_gia_ban_sheet_hang_khong_bi_dong_DonVi_cu_tra_ve()
    {
        if (NoDb) return;
        var (store, product) = await SeedMilkTeaAsync();

        using var wb = await ExportAsync(store);
        var ws = wb.Worksheet("DichVu");
        var (headerRow, priceCol) = FindHeader(ws, "Giá bán");
        ws.Cell(FindRow(ws, headerRow, product.ProductCode), priceCol).Value = 32000;
        await ImportAsync(store, wb);

        await using var db = Fx.NewDb();
        var p = await db.PosProducts.FirstAsync(x => x.Id == product.Id);
        var baseUnit = await db.PosProductUnits.FirstAsync(u => u.ProductId == product.Id && u.IsBaseUnit && u.Deleted == null);
        Assert.Equal(32000, p.BasePrice);
        Assert.Equal(32000, baseUnit.BasePrice);
        var (variant, unit, _) = await LoadAsync(product.Id, "Size L");
        Assert.Equal(38000, variant.BasePrice);
        Assert.Equal(38000, unit.BasePrice);
    }

    // ── helpers ──

    async Task<(Guid Store, PosProduct Product)> SeedMilkTeaAsync()
    {
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Trà sữa truyền thống", PosProductType.Service, 0, 12000, 30000,
            x => x.BaseUnitName = "Ly");
        await using var db = Fx.NewDb();
        db.PosProductUnits.AddRange(
            new PosProductUnit
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = p.Id, UnitName = "Ly", ConversionRate = 1,
                BasePrice = 30000, IsBaseUnit = true, IsDirectSale = true, IsActive = true,
            },
            new PosProductUnit
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = p.Id, UnitName = "Size L", ConversionRate = 1,
                BasePrice = 38000, IsDirectSale = true, IsActive = true,
            });
        db.PosProductVariants.Add(new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = p.Id, Name = "Size L",
            SkuCode = p.ProductCode + "-size-l",
            AttributeJson = "{\"_unit\":\"Size L\",\"_conversion\":\"1\"}",
            CostPrice = 12000, BasePrice = 38000, IsActive = true,
        });
        await db.SaveChangesAsync();
        return (store, p);
    }

    async Task<XLWorkbook> ExportAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        var ctl = PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store);
        var file = Assert.IsType<FileContentResult>(await ctl.ExportExcel(null, null, null, null));
        return new XLWorkbook(new MemoryStream(file.FileContents));
    }

    /// <returns>Toàn bộ phản hồi dạng chuỗi (để tìm cảnh báo).</returns>
    async Task<string> ImportAsync(Guid store, XLWorkbook wb)
    {
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        var form = new FormFile(ms, 0, ms.Length, "file", "hang.xlsx");
        await using var db = Fx.NewDb();
        var ctl = PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store);
        var data = Data(await ctl.ImportExcelFile(form, null));
        return System.Text.Json.JsonSerializer.Serialize(data,
            new System.Text.Json.JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }

    async Task<(PosProductVariant Variant, PosProductUnit Unit, PosProduct Product)> LoadAsync(Guid productId, string size)
    {
        await using var db = Fx.NewDb();
        var v = (await db.PosProductVariants.Where(x => x.ProductId == productId && x.Deleted == null).ToListAsync())
            .Single(x => x.Name == size);
        var u = await db.PosProductUnits.SingleAsync(x => x.ProductId == productId && x.Deleted == null && x.UnitName == size);
        var p = await db.PosProducts.FirstAsync(x => x.Id == productId);
        return (v, u, p);
    }

    static (int Row, int Col) FindHeader(IXLWorksheet ws, string header)
    {
        foreach (var cell in ws.CellsUsed())
            if (cell.GetString() == header) return (cell.Address.RowNumber, cell.Address.ColumnNumber);
        throw new Xunit.Sdk.XunitException($"Không thấy cột «{header}» ở sheet {ws.Name}");
    }

    static int FindRow(IXLWorksheet ws, int afterRow, string code, string? name = null)
    {
        var last = ws.LastRowUsed()!.RowNumber();
        for (var r = afterRow + 1; r <= last; r++)
        {
            var row = ws.Row(r).CellsUsed().Select(c => c.GetString()).ToList();
            if (row.Contains(code) && (name == null || row.Contains(name))) return r;
        }
        throw new Xunit.Sdk.XunitException($"Không thấy dòng {code} {name} ở sheet {ws.Name}");
    }
}
