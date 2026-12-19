using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Đợt sửa 1 sau phân tích hàng hóa (18/12/2026): combo chứa topping tắt quản lý tồn, mã NCC khi nhập Excel,
/// dòng mẫu của tệp mẫu, quyền Sửa khi nhập Excel đè hàng cũ, gói buổi khi đổi loại, lưu thành phần combo.
/// </summary>
[Collection("pos-pg")]
public class PosProductBatch1FixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    // ── Combo + topping không quản lý tồn ──

    [Fact]
    public async Task Combo_co_topping_tat_quan_ly_ton_ban_duoc_khi_topping_het_kho()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tea = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 10, 8000, 30000);
        var pearl = await Fx.AddProductAsync(store, "Trân châu", PosProductType.Topping, 0, 1000, 5000,
            x => { x.IsTopping = true; x.ToppingTrackStock = false; });
        var combo = await Fx.AddProductAsync(store, "Combo trà sữa trân châu", PosProductType.Combo, 0, 0, 33000);
        await AddComboLineAsync(store, combo.Id, tea.Id, 1);
        await AddComboLineAsync(store, combo.Id, pearl.Id, 1);

        await using (var db = Fx.NewDb())
        {
            var detail = Data(await Ctl(db, store).GetProduct(combo.Id));
            Assert.Equal(10, detail.SellableQty); // theo trà sữa; trước đây 0 vì trân châu tồn 0
            Assert.False(detail.ComboLines!.Single(l => l.ComponentProductId == pearl.Id).TrackStock);
        }

        await using (var db = Fx.NewDb())
        {
            var dto = new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(combo.Id, 1, null, 33000, null)],
                0, 33000, "Tiền mặt", null, null, null);
            Assert.Null(Error(await Sales(db, store).CreateSale(dto)));
        }
        Assert.Equal(9, await OnHandAsync(tea.Id));
        Assert.Equal(0, await OnHandAsync(pearl.Id));
    }

    // ── Excel: mã NCC ──

    [Fact]
    public async Task Nhap_excel_hai_nha_cung_cap_moi_cap_ma_rieng()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng"; ws.Cell(1, 2).Value = "Tên hàng"; ws.Cell(1, 3).Value = "Giá bán";
        ws.Cell(1, 4).Value = "Nhà cung cấp";
        ws.Cell(2, 2).Value = "Hàng A"; ws.Cell(2, 3).Value = 10000; ws.Cell(2, 4).Value = "NCC mới A";
        ws.Cell(3, 2).Value = "Hàng B"; ws.Cell(3, 3).Value = 12000; ws.Cell(3, 4).Value = "NCC mới B";
        await ImportAsync(Ctl, store, wb);

        await using var db = Fx.NewDb();
        var suppliers = await db.PosSuppliers.Where(s => s.StoreId == store).ToListAsync();
        Assert.Equal(2, suppliers.Count);
        Assert.All(suppliers, s => Assert.StartsWith("NCC", s.SupplierCode));
        Assert.Equal(2, suppliers.Select(s => s.SupplierCode).Distinct().Count());
        Assert.Equal(2, await db.PosProducts.CountAsync(p => p.StoreId == store && p.SupplierId != null));
    }

    // ── Excel: dòng mẫu ──

    [Fact]
    public async Task Tep_mau_giu_dong_mau_khi_nhap_khong_ghi_de_hang_that()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var real = await Fx.AddProductAsync(store, "Bia Tiger", PosProductType.Goods, 5, 15000, 20000,
            x => x.ProductCode = "HH00001");

        XLWorkbook wb;
        await using (var db = Fx.NewDb())
        {
            var file = Assert.IsType<FileContentResult>(await Ctl(db, store).ExcelTemplate(null));
            wb = new XLWorkbook(new MemoryStream(file.FileContents));
        }
        var ws = wb.Worksheet("TatCaHang");
        Assert.Contains(ws.CellsUsed(), c => c.GetString() == PosProductExcelImportParser.SampleCodePrefix + "HH");
        Assert.DoesNotContain(wb.Worksheets.SelectMany(w => w.CellsUsed()), c => c.GetString() == "HH00001");
        // Người dùng thêm một hàng của mình dưới các dòng mẫu.
        var last = ws.LastRowUsed()!.RowNumber() + 1;
        ws.Cell(last, 4).Value = "Nước suối";
        var priceCol = ws.Row(1).CellsUsed().First(c => c.GetString() == "Giá bán").Address.ColumnNumber;
        ws.Cell(last, priceCol).Value = 8000;
        var json = await ImportAsync(Ctl, store, wb);
        Assert.Contains("dòng mẫu", json);

        await using var db2 = Fx.NewDb();
        var after = await db2.PosProducts.SingleAsync(p => p.Id == real.Id);
        Assert.Equal("Bia Tiger", after.Name);
        Assert.Equal(20000, after.BasePrice);
        var names = await db2.PosProducts.Where(p => p.StoreId == store && p.Deleted == null).Select(p => p.Name).ToListAsync();
        Assert.Equal(["Bia Tiger", "Nước suối"], names.Order().ToList());
        Assert.Equal(0, await db2.PosProductVariants.CountAsync(v => v.StoreId == store));
        Assert.Equal(0, await db2.PosProductComboLines.CountAsync(c => c.StoreId == store));
    }

    [Fact]
    public async Task Tep_mau_ban_cu_ma_HH00001_cung_duoc_bo_qua()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var real = await Fx.AddProductAsync(store, "Bia Tiger", PosProductType.Goods, 5, 15000, 20000,
            x => x.ProductCode = "HH00001");
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng"; ws.Cell(1, 2).Value = "Tên hàng"; ws.Cell(1, 3).Value = "Giá bán";
        ws.Cell(2, 1).Value = "HH00001"; ws.Cell(2, 2).Value = "Tên hàng hóa mẫu"; ws.Cell(2, 3).Value = 0;
        ws.Cell(3, 2).Value = "Nước suối"; ws.Cell(3, 3).Value = 8000;
        var bt = wb.Worksheets.Add("BienThe");
        bt.Cell(2, 1).Value = "Mã hàng"; bt.Cell(2, 2).Value = "Tên biến thể";
        bt.Cell(3, 1).Value = "HH00001"; bt.Cell(3, 2).Value = "Size L";
        var dv = wb.Worksheets.Add("DonVi");
        dv.Cell(2, 1).Value = "Mã hàng"; dv.Cell(2, 2).Value = "Tên đơn vị"; dv.Cell(2, 3).Value = "Quy đổi"; dv.Cell(2, 4).Value = "Giá bán";
        dv.Cell(3, 1).Value = "HH00001"; dv.Cell(3, 2).Value = "Thùng"; dv.Cell(3, 3).Value = 24; dv.Cell(3, 4).Value = 0;
        var json = await ImportAsync(Ctl, store, wb);

        await using var db = Fx.NewDb();
        var after = await db.PosProducts.SingleAsync(p => p.Id == real.Id);
        Assert.Equal("Bia Tiger", after.Name);
        Assert.Equal(20000, after.BasePrice);
        Assert.Equal(0, await db.PosProductVariants.CountAsync(v => v.StoreId == store));
        Assert.False(await db.PosProductUnits.AnyAsync(u => u.ProductId == real.Id && u.UnitName == "Thùng"));
        Assert.Contains("dòng mẫu", json);
    }

    // ── Excel: quyền Sửa ──

    [Fact]
    public async Task Nhap_excel_khong_co_quyen_Sua_chi_tao_hang_moi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var old = await Fx.AddProductAsync(store, "Bia Tiger", PosProductType.Goods, 5, 15000, 20000,
            x => x.ProductCode = "HH00050");
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng"; ws.Cell(1, 2).Value = "Tên hàng"; ws.Cell(1, 3).Value = "Giá bán";
        ws.Cell(2, 1).Value = "HH00050"; ws.Cell(2, 2).Value = "Bia Tiger"; ws.Cell(2, 3).Value = 1000;
        ws.Cell(3, 2).Value = "Nước suối"; ws.Cell(3, 3).Value = 8000;

        var json = await ImportAsync(CreateOnly, store, wb);
        Assert.Contains("không có quyền Sửa", json);

        await using var db = Fx.NewDb();
        Assert.Equal(20000, (await db.PosProducts.SingleAsync(p => p.Id == old.Id)).BasePrice);
        Assert.True(await db.PosProducts.AnyAsync(p => p.StoreId == store && p.Name == "Nước suối"));
    }

    // ── Gói buổi khi đổi loại ──

    [Theory]
    [InlineData(PosProductType.Goods)]
    [InlineData(PosProductType.Combo)]
    public void Doi_goi_buoi_sang_loai_khac_xoa_so_buoi(PosProductType to)
    {
        var p = new PosProduct
        {
            Id = Guid.NewGuid(), Name = "Gói 10 buổi", ProductType = PosProductType.Service,
            SessionPackCount = 10, SessionPackValidDays = 90,
        };
        PosProductsController.NormalizeByProductType(p);
        Assert.Equal(10, p.SessionPackCount);
        Assert.Equal(90, p.SessionPackValidDays);

        p.ProductType = to;
        PosProductsController.NormalizeByProductType(p);
        Assert.Equal(0, p.SessionPackCount); // trước đây còn 10 buổi mà hết hạn dùng → cấp buổi vô hạn
        Assert.Equal(0, p.SessionPackValidDays);
    }

    // ── Lưu thành phần combo ──

    [Fact]
    public async Task Luu_thanh_phan_combo_cho_hang_thuong_bi_tu_choi_khong_doi_loai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var goods = await Fx.AddProductAsync(store, "Bia Tiger", PosProductType.Goods, 10, 15000, 20000);
        var part = await Fx.AddProductAsync(store, "Đậu phộng", PosProductType.Goods, 10, 5000, 10000);

        await using (var db = Fx.NewDb())
        {
            var ctl = PosPgFixture.As(new PosProductCombosController(db), store);
            var res = await ctl.SaveComboLines(goods.Id,
                new PosProductCombosController.SaveComboLinesDto([new(part.Id, 1)]));
            Assert.Contains("không phải combo", Error(res) ?? "");
        }
        await using (var db = Fx.NewDb())
        {
            var after = await db.PosProducts.SingleAsync(p => p.Id == goods.Id);
            Assert.Equal(PosProductType.Goods, after.ProductType);
            Assert.Equal(10, after.OnHandQty);
            Assert.Equal(0, await db.PosProductComboLines.CountAsync(c => c.ComboProductId == goods.Id));
        }
    }

    // ── helpers ──

    static PosProductsController Ctl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store);

    /// <summary>Nhân viên chỉ có quyền Thêm hàng hóa (không có Sửa).</summary>
    static PosProductsController CreateOnly(ZKTecoDbContext db, Guid store)
    {
        var c = PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store, "Employee");
        var sc = new ServiceCollection();
        sc.AddSingleton<IModulePermissionService>(new CreateOnlyPerms());
        c.HttpContext.RequestServices = sc.BuildServiceProvider();
        return c;
    }

    sealed class CreateOnlyPerms : IModulePermissionService
    {
        public Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(
            Guid userId, string role, Guid? storeId, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyDictionary<string, ModulePermissionDto>>(new Dictionary<string, ModulePermissionDto>());

        public Task<bool> HasPermissionAsync(Guid userId, string role, Guid? storeId, string module,
            ModulePermissionAction action, CancellationToken cancellationToken = default) =>
            Task.FromResult(module == "PosProducts" && action is ModulePermissionAction.Create or ModulePermissionAction.View);
    }

    async Task<string> ImportAsync(Func<ZKTecoDbContext, Guid, PosProductsController> ctl, Guid store, XLWorkbook wb)
    {
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        var form = new FormFile(ms, 0, ms.Length, "file", "hang.xlsx");
        await using var db = Fx.NewDb();
        var data = Data(await ctl(db, store).ImportExcelFile(form, null));
        return System.Text.Json.JsonSerializer.Serialize(data,
            new System.Text.Json.JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }
}
