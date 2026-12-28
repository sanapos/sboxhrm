using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Quán FnB: topping tắt «Quản lý tồn kho» bán không cần nhập kho; Excel có cột «Size khác» (L=35000; XL=40000)
/// sửa / thêm size ngay ở sheet hàng; ô «Nhóm hàng» có danh sách chọn; đổi nhóm cho nhiều hàng một lần.
/// </summary>
[Collection("pos-pg")]
public class PosFnbToppingSizeCategoryTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    // ── Topping không quản lý tồn ──

    [Fact]
    public async Task Topping_tat_quan_ly_ton_ban_duoc_khi_kho_bang_0_va_khong_tru()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tea = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 10, 8000, 30000);
        var pearl = await Fx.AddProductAsync(store, "Trân châu", PosProductType.Topping, 0, 1000, 5000,
            x => { x.IsTopping = true; x.ToppingTrackStock = false; });

        var res = await SellWithToppingAsync(store, tea, pearl);
        Assert.Null(Error(res));
        Assert.Equal(9, await OnHandAsync(tea.Id));
        Assert.Equal(0, await OnHandAsync(pearl.Id));
    }

    [Fact]
    public async Task Topping_bat_quan_ly_ton_van_chan_khi_het_kho()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tea = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 10, 8000, 30000);
        var pearl = await Fx.AddProductAsync(store, "Trân châu", PosProductType.Topping, 0, 1000, 5000,
            x => x.IsTopping = true);

        var res = await SellWithToppingAsync(store, tea, pearl);
        Assert.Contains("Không đủ tồn kho", Error(res) ?? "");
    }

    [Fact]
    public async Task Topping_moi_mac_dinh_tat_quan_ly_ton_o_quan_FnB_bat_o_ban_le()
    {
        if (NoDb) return;
        var fnb = await Fx.NewStoreAsync();
        await SetProfileAsync(fnb, PosSellProfile.Restaurant);
        var retail = await Fx.NewStoreAsync();
        await SetProfileAsync(retail, PosSellProfile.Retail);
        var none = await Fx.NewStoreAsync();

        await using var db = Fx.NewDb();
        Assert.False(await Ctl(db, fnb).DefaultToppingTrackStockAsync(fnb));
        Assert.True(await Ctl(db, retail).DefaultToppingTrackStockAsync(retail));
        Assert.True(await Ctl(db, none).DefaultToppingTrackStockAsync(none));
    }

    // ── Câu báo thiếu hàng ──

    [Theory]
    [InlineData(100, 50, "cần 100, còn 50)", "cần thêm 100, còn khả dụng 50)")]
    [InlineData(0.005, 0.002, "cần 0.005, còn 0.002)", "cần thêm 0.005, còn khả dụng 0.002)")]
    public async Task Cau_bao_thieu_nguyen_lieu_ghi_so_gon(double need, double onHand, string sell, string draft)
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var cake = await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 0, 0, 30000);
        var flour = await Fx.AddProductAsync(store, "Bột", PosProductType.Material, (decimal)onHand, 20, 0);
        await AddRecipeLineAsync(store, cake.Id, flour.Id, (decimal)need);

        await using var db = Fx.NewDb();
        var res = await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(cake.Id, 1, null, 30000, null)], 0, 30000, "Tiền mặt", null, null, null));
        // Trước đây: «cần 100.000000000, còn 50.0000» — dễ đọc nhầm thành trăm tỷ.
        Assert.EndsWith(sell, Error(res));

        await using var db2 = Fx.NewDb();
        Assert.EndsWith(draft, await PosSaleStockHelper.SyncDraftStockReservationAsync(
            db2, store, null, [(cake.Id, 1, null, null, null)], false));
    }

    // ── Cột «Size khác» ──

    [Fact]
    public async Task Xuat_excel_co_cot_Size_khac_va_cot_chi_xem_khong_lap_size()
    {
        if (NoDb) return;
        var (store, product) = await SeedSizedTeaAsync();

        using var wb = await ExportAsync(store);
        var ws = wb.Worksheet("HangHoa");
        var (headerRow, sizeCol) = FindHeader(ws, PosProductsController.OtherSizesHeader);
        var (_, unitCol) = FindHeader(ws, "Đơn vị");
        Assert.Equal(unitCol + 1, sizeCol);
        var row = FindRow(ws, headerRow, product.ProductCode);
        Assert.Equal("L=35000", ws.Cell(row, sizeCol).GetString());
        var (_, viewCol) = FindHeader(ws, PosProductsController.OtherPricesHeader);
        Assert.Equal("", ws.Cell(row, viewCol).GetString());
    }

    [Fact]
    public async Task Sua_gia_va_them_size_o_cot_Size_khac_roi_nhap_lai()
    {
        if (NoDb) return;
        var (store, product) = await SeedSizedTeaAsync();

        using var wb = await ExportAsync(store);
        var ws = wb.Worksheet("HangHoa");
        var (headerRow, sizeCol) = FindHeader(ws, PosProductsController.OtherSizesHeader);
        ws.Cell(FindRow(ws, headerRow, product.ProductCode), sizeCol).Value = "L=36.000; XL = 42k";
        var json = await ImportAsync(store, wb);

        await using var db = Fx.NewDb();
        var variants = await db.PosProductVariants.Where(v => v.ProductId == product.Id && v.Deleted == null).ToListAsync();
        var units = await db.PosProductUnits.Where(u => u.ProductId == product.Id && u.Deleted == null).ToListAsync();
        Assert.Equal(36000, variants.Single(v => v.Name == "L").BasePrice);
        Assert.Equal(36000, units.Single(u => u.UnitName == "L").BasePrice);
        var xl = variants.Single(v => v.Name == "XL");
        Assert.Equal(42000, xl.BasePrice);
        Assert.Contains("_unit", xl.AttributeJson ?? "");
        var xlUnit = units.Single(u => u.UnitName == "XL");
        Assert.Equal(1, xlUnit.ConversionRate);
        Assert.Equal(42000, xlUnit.BasePrice);
        Assert.True(xlUnit.IsDirectSale);
        Assert.Equal(30000, (await db.PosProducts.SingleAsync(p => p.Id == product.Id)).BasePrice);
        Assert.DoesNotContain("Size khác", json);
    }

    [Fact]
    public async Task Mon_moi_trong_file_co_Size_khac_tao_du_size()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        string[] headers = ["Mã hàng", "Tên hàng", "Nhóm hàng", "Giá bán", "Đơn vị", "Size khác", "Loại hàng"];
        for (var i = 0; i < headers.Length; i++) ws.Cell(1, i + 1).Value = headers[i];
        object[] values = ["", "Cà phê sữa", "Cà phê", 25000, "M", "L=29000; XL=33000; M=1", "Hàng hóa"];
        for (var i = 0; i < values.Length; i++) ws.Cell(2, i + 1).Value = XLCellValue.FromObject(values[i]);
        var json = await ImportAsync(store, wb);

        await using var db = Fx.NewDb();
        var p = await db.PosProducts.SingleAsync(x => x.StoreId == store && x.Name == "Cà phê sữa");
        Assert.Equal("M", p.BaseUnitName);
        var units = await db.PosProductUnits.Where(u => u.ProductId == p.Id && u.Deleted == null).ToListAsync();
        Assert.Equal(new[] { "L", "M", "XL" }, units.Select(u => u.UnitName).OrderBy(x => x).ToArray());
        Assert.Equal(29000, units.Single(u => u.UnitName == "L").BasePrice);
        Assert.Equal(2, await db.PosProductVariants.CountAsync(v => v.ProductId == p.Id && v.Deleted == null));
        // «M=1» trùng size mặc định → bỏ qua có cảnh báo, không đổi giá M.
        Assert.Contains("size mặc định", json);
        Assert.Equal(25000, p.BasePrice);
    }

    [Fact]
    public async Task Nhap_dong_khong_ma_khong_trung_ma_hang_da_xoa()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        // Hàng đã xoá giữ mã HH00001 / HH00002 (chỉ mục duy nhất tính cả hàng đã xoá) — trước đây mã tự cấp
        // trùng → SaveChanges lỗi 23505, cả file báo «lỗi hệ thống».
        await Fx.AddProductAsync(store, "Đã xoá 1", PosProductType.Goods, 0, 0, 1000,
            x => { x.ProductCode = "HH00001"; x.Deleted = DateTime.UtcNow; });
        await Fx.AddProductAsync(store, "Đã xoá 2", PosProductType.Goods, 0, 0, 1000,
            x => { x.ProductCode = "HH00002"; x.Deleted = DateTime.UtcNow; });
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng"; ws.Cell(1, 2).Value = "Tên hàng"; ws.Cell(1, 3).Value = "Giá bán";
        ws.Cell(2, 2).Value = "Món mới không mã"; ws.Cell(2, 3).Value = 20000;
        ws.Cell(3, 1).Value = "HH00002"; ws.Cell(3, 2).Value = "Món ghi mã của hàng đã xoá"; ws.Cell(3, 3).Value = 25000;
        await ImportAsync(store, wb);

        await using var db = Fx.NewDb();
        var codes = await db.PosProducts.Where(p => p.StoreId == store && p.Deleted == null)
            .Select(p => p.ProductCode).ToListAsync();
        Assert.Equal(2, codes.Count);
        Assert.DoesNotContain("HH00001", codes);
        Assert.DoesNotContain("HH00002", codes);
    }

    // ── Danh sách chọn trong Excel ──

    [Fact]
    public async Task Tep_mau_quan_FnB_co_size_mau_va_o_nhom_hang_chon_tu_danh_sach()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await SetProfileAsync(store, PosSellProfile.Restaurant);
        await using (var db = Fx.NewDb())
        {
            db.PosProductCategories.Add(new PosProductCategory
            {
                Id = Guid.NewGuid(), StoreId = store, Name = "Trà sữa", IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using var db2 = Fx.NewDb();
        var file = Assert.IsType<FileContentResult>(await Ctl(db2, store).ExcelTemplate(null));
        using var wb = new XLWorkbook(new MemoryStream(file.FileContents));
        var ws = wb.Worksheet("TatCaHang");
        var (_, sizeCol) = FindHeader(ws, PosProductsController.OtherSizesHeader);
        Assert.Contains(ws.Column(sizeCol).CellsUsed(), c => c.GetString() == "L=35000; XL=40000");
        Assert.Equal(0, wb.Worksheet("DonVi").RangeUsed()!.RowCount() - 2);

        var lists = wb.Worksheet(PosProductsController.PickListSheetName);
        Assert.Equal(XLWorksheetVisibility.Hidden, lists.Visibility);
        Assert.Equal("Trà sữa", lists.Cell(2, 1).GetString());
        var (headerRow, catCol) = FindHeader(ws, "Nhóm hàng");
        Assert.True(ws.Cell(headerRow + 1, catCol).HasDataValidation);
        var (_, typeCol) = FindHeader(ws, "Loại hàng");
        Assert.True(ws.Cell(headerRow + 1, typeCol).HasDataValidation);

        // Nhập lại chính tệp mẫu (đã xoá mã MAU-… để dùng các dòng mẫu): sheet danh sách không thành hàng hóa.
        var (_, codeCol) = FindHeader(ws, "Mã hàng");
        for (var r = headerRow + 1; r <= ws.LastRowUsed()!.RowNumber(); r++) ws.Cell(r, codeCol).Value = "";
        var json = await ImportAsync(store, wb);
        Assert.DoesNotContain(PosProductsController.PickListSheetName, json);
        await using var db3 = Fx.NewDb();
        Assert.False(await db3.PosProducts.AnyAsync(p => p.StoreId == store && p.Name == "Trà sữa"));
    }

    // ── Đổi nhóm hàng loạt ──

    [Fact]
    public async Task Doi_nhom_hang_loat_xep_cuoi_nhom_moi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Trà đào", PosProductType.Goods, 0, 0, 30000);
        var b = await Fx.AddProductAsync(store, "Trà vải", PosProductType.Goods, 0, 0, 30000);
        var other = await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 0, 0, 20000);
        var catId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosProductCategories.Add(new PosProductCategory { Id = catId, StoreId = store, Name = "Trà trái cây", IsActive = true });
            await db.SaveChangesAsync();
            await db.PosProducts.Where(p => p.Id == other.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.CategoryId, catId).SetProperty(p => p.SortOrder, 7));
        }

        await using (var db = Fx.NewDb())
        {
            var res = await Ctl(db, store).BulkChangeCategory(new PosProductsController.BulkCategoryDto([a.Id, b.Id], catId));
            Assert.Null(Error(res));
        }
        await using (var db = Fx.NewDb())
        {
            var moved = await db.PosProducts.Where(p => p.Id == a.Id || p.Id == b.Id).ToListAsync();
            Assert.All(moved, p => Assert.Equal(catId, p.CategoryId));
            Assert.All(moved, p => Assert.True(p.SortOrder > 7));
            Assert.NotEqual(moved[0].SortOrder, moved[1].SortOrder);
        }

        await using (var db = Fx.NewDb())
        {
            var bad = await Ctl(db, store).BulkChangeCategory(new PosProductsController.BulkCategoryDto([a.Id], Guid.NewGuid()));
            Assert.Contains("Không tìm thấy nhóm", Error(bad) ?? "");
            var cleared = await Ctl(db, store).BulkChangeCategory(new PosProductsController.BulkCategoryDto([a.Id], null));
            Assert.Null(Error(cleared));
        }
        await using (var db = Fx.NewDb())
            Assert.Null((await db.PosProducts.SingleAsync(p => p.Id == a.Id)).CategoryId);
    }

    // ── helpers ──

    static PosProductsController Ctl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store);

    async Task<ActionResult<ZKTecoADMS.Application.Models.AppResponse<PosSalesController.SaleOrderDto>>> SellWithToppingAsync(
        Guid store, PosProduct tea, PosProduct topping)
    {
        await using var db = Fx.NewDb();
        var toppings = $$"""[{"id":"{{topping.Id}}","name":"{{topping.Name}}","price":5000,"qty":1}]""";
        var dto = new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(tea.Id, 1, null, 30000, null, ToppingsJson: toppings)],
            0, 35000, "Tiền mặt", null, null, null);
        return await Sales(db, store).CreateSale(dto);
    }

    async Task SetProfileAsync(Guid store, PosSellProfile profile)
    {
        await using var db = Fx.NewDb();
        db.PosStoreSellSettings.Add(new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, SellProfile = profile });
        await db.SaveChangesAsync();
    }

    /// <summary>Trà sữa size mặc định M 30.000 + size L 35.000 (biến thể _unit + ĐVT quy đổi 1, như app tạo).</summary>
    async Task<(Guid Store, PosProduct Product)> SeedSizedTeaAsync()
    {
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 0, 10000, 30000,
            x => x.BaseUnitName = "M");
        await using var db = Fx.NewDb();
        db.PosProductUnits.AddRange(
            new PosProductUnit
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = p.Id, UnitName = "M", ConversionRate = 1,
                BasePrice = 30000, IsBaseUnit = true, IsDirectSale = true, IsActive = true,
            },
            new PosProductUnit
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = p.Id, UnitName = "L", ConversionRate = 1,
                BasePrice = 35000, IsDirectSale = true, IsActive = true,
            });
        db.PosProductVariants.Add(new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = p.Id, Name = "L", SkuCode = p.ProductCode + "-L",
            AttributeJson = "{\"_unit\":\"L\",\"_conversion\":\"1\"}",
            BasePrice = 35000, IsActive = true,
        });
        await db.SaveChangesAsync();
        return (store, p);
    }

    async Task<XLWorkbook> ExportAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        var file = Assert.IsType<FileContentResult>(await Ctl(db, store).ExportExcel(null, null, null, null));
        return new XLWorkbook(new MemoryStream(file.FileContents));
    }

    async Task<string> ImportAsync(Guid store, XLWorkbook wb)
    {
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        var form = new FormFile(ms, 0, ms.Length, "file", "hang.xlsx");
        await using var db = Fx.NewDb();
        var data = Data(await Ctl(db, store).ImportExcelFile(form, null));
        return System.Text.Json.JsonSerializer.Serialize(data,
            new System.Text.Json.JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }

    static (int Row, int Col) FindHeader(IXLWorksheet ws, string header)
    {
        foreach (var cell in ws.CellsUsed())
            if (cell.GetString() == header) return (cell.Address.RowNumber, cell.Address.ColumnNumber);
        throw new Xunit.Sdk.XunitException($"Không thấy cột «{header}» ở sheet {ws.Name}");
    }

    static int FindRow(IXLWorksheet ws, int afterRow, string code)
    {
        var last = ws.LastRowUsed()!.RowNumber();
        for (var r = afterRow + 1; r <= last; r++)
            if (ws.Row(r).CellsUsed().Any(c => c.GetString() == code)) return r;
        throw new Xunit.Sdk.XunitException($"Không thấy dòng {code} ở sheet {ws.Name}");
    }
}
