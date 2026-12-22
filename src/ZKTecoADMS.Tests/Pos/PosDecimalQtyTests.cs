using ClosedXML.Excel;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Bán số lượng lẻ (0,5 kg · 1,5 giờ · 2,3 m) theo loại hàng: dịch vụ / combo trước đây bị ép tắt «Bán số lẻ»
/// nên màn bán ngành dịch vụ không nhập được số lẻ.
/// </summary>
public class PosDecimalQtyRuleTests
{
    static PosProduct P(PosProductType type, Action<PosProduct>? cfg = null)
    {
        var p = new PosProduct { Name = "SP", ProductType = type };
        cfg?.Invoke(p);
        return p;
    }

    [Theory]
    [InlineData(PosProductType.Goods)]
    [InlineData(PosProductType.Material)]
    [InlineData(PosProductType.Topping)]
    [InlineData(PosProductType.Service)]
    [InlineData(PosProductType.Combo)]
    public void Moi_loai_hang_deu_bat_duoc_ban_so_le(PosProductType type) =>
        Assert.True(PosQtyRules.CanUseDecimal(P(type)));

    [Fact]
    public void Seri_goi_buoi_va_dich_vu_tinh_gio_khong_bat_co_so_le()
    {
        Assert.False(PosQtyRules.CanUseDecimal(P(PosProductType.Goods, p => p.RequiresSerial = true)));
        Assert.False(PosQtyRules.CanUseDecimal(P(PosProductType.Service, p => p.SessionPackCount = 10)));
        Assert.False(PosQtyRules.CanUseDecimal(P(PosProductType.Service,
            p => p.ServiceBillingMode = PosServiceBillingMode.PerHour)));
        Assert.NotNull(PosQtyRules.DecimalBlockedReason(P(PosProductType.Service, p => p.SessionPackCount = 10)));
    }

    [Fact]
    public void Luu_dich_vu_va_combo_giu_co_ban_so_le()
    {
        var spa = P(PosProductType.Service, p => p.AllowDecimalQty = true);
        PosProductsController.NormalizeByProductType(spa);
        Assert.True(spa.AllowDecimalQty);

        var combo = P(PosProductType.Combo, p => p.AllowDecimalQty = true);
        PosProductsController.NormalizeByProductType(combo);
        Assert.True(combo.AllowDecimalQty);

        var nvl = P(PosProductType.Material, p => p.AllowDecimalQty = true);
        PosProductsController.NormalizeByProductType(nvl);
        Assert.True(nvl.AllowDecimalQty);
    }

    [Fact]
    public void Luu_goi_buoi_hoac_dich_vu_tinh_gio_tat_co_ban_so_le()
    {
        var pack = P(PosProductType.Service, p => { p.AllowDecimalQty = true; p.SessionPackCount = 10; });
        PosProductsController.NormalizeByProductType(pack);
        Assert.False(pack.AllowDecimalQty);

        var karaoke = P(PosProductType.Service, p =>
        {
            p.AllowDecimalQty = true;
            p.ServiceBillingMode = PosServiceBillingMode.PerHour;
        });
        PosProductsController.NormalizeByProductType(karaoke);
        Assert.False(karaoke.AllowDecimalQty);
    }

    [Fact]
    public void Kiem_tra_so_luong_theo_co()
    {
        var on = P(PosProductType.Service, p => p.AllowDecimalQty = true);
        var off = P(PosProductType.Service);
        Assert.Null(PosQtyRules.ValidateLineQty(on, 1.5m, "Bán"));
        Assert.Null(PosQtyRules.ValidateLineQty(off, 2m, "Bán"));
        Assert.NotNull(PosQtyRules.ValidateLineQty(off, 1.5m, "Bán"));
        Assert.NotNull(PosQtyRules.ValidateLineQty(on, 0m, "Bán"));
        // Cờ cũ còn bật trên gói buổi vẫn không cho bán nửa gói.
        var pack = P(PosProductType.Service, p => { p.AllowDecimalQty = true; p.SessionPackCount = 10; });
        Assert.NotNull(PosQtyRules.ValidateLineQty(pack, 0.5m, "Bán"));
    }

    [Theory]
    [InlineData(7, 10, true, 0.7)]
    [InlineData(17, 10, true, 1.7)]
    [InlineData(7, 10, false, 0)]
    [InlineData(17, 10, false, 1)]
    [InlineData(5, 0, true, 0)]
    public void Ton_combo_giu_phan_le_khi_ban_so_le(decimal onHand, decimal per, bool frac, decimal expected) =>
        Assert.Equal(expected, PosQtyRules.CanMake(onHand, per, frac));

    [Theory]
    [InlineData("0,250", 0.25)]
    [InlineData("1,5", 1.5)]
    [InlineData("2.5", 2.5)]
    [InlineData("1.000", 1000)]
    [InlineData("1.234,5", 1234.5)]
    [InlineData("12", 12)]
    public void Excel_doc_so_luong_kieu_viet_nam(string text, decimal expected) =>
        Assert.Equal(expected, PosProductExcelImportParser.ParseQtyText(text));

    [Fact]
    public void Excel_nhap_cot_ban_so_le()
    {
        using var wb = new XLWorkbook();
        var ws = wb.AddWorksheet("HangHoa");
        ws.Cell(1, 1).Value = "Mã hàng";
        ws.Cell(1, 2).Value = "Tên hàng";
        ws.Cell(1, 3).Value = "Tồn kho";
        ws.Cell(1, 4).Value = "Bán số lẻ";
        ws.Cell(2, 1).Value = "HH1";
        ws.Cell(2, 2).Value = "Cá thu (kg)";
        ws.Cell(2, 3).SetValue("0,250");
        ws.Cell(2, 4).Value = "Có";
        ws.Cell(3, 1).Value = "HH2";
        ws.Cell(3, 2).Value = "Nước suối";
        ws.Cell(3, 3).Value = 24;
        ws.Cell(3, 4).Value = "Không";
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        var rows = PosProductExcelImportParser.ParseAll(ms).Products;
        Assert.Equal(2, rows.Count);
        Assert.True(rows[0].Has(PosImportCols.DecimalQty));
        Assert.True(rows[0].AllowDecimalQty);
        Assert.Equal(0.25m, rows[0].OnHandQty);
        Assert.False(rows[1].AllowDecimalQty);
        Assert.Equal(24m, rows[1].OnHandQty);
    }

    [Fact]
    public void Gui_ca_seri_va_so_le_thi_giu_seri()
    {
        var p = P(PosProductType.Goods, x => { x.RequiresSerial = true; x.AllowDecimalQty = true; });
        PosProductsController.NormalizeByProductType(p);
        Assert.True(p.RequiresSerial);
        Assert.False(p.AllowDecimalQty);
    }
}

/// <summary>Bán / trả số lẻ qua controller thật (PostgreSQL tạm).</summary>
[Collection("pos-pg")]
public class PosDecimalQtyFlowTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static PosProductsController Products(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid storeId) =>
        PosPgFixture.As(new PosProductsController(db, null!, null!, null!), storeId);

    [Fact]
    public async Task Ban_dich_vu_1_5_gio_va_tra_0_5()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var massage = await Fx.AddProductAsync(store, "Massage (giờ)", PosProductType.Service, 0, 0, 200000,
            p => p.AllowDecimalQty = true);

        var order = await SellAsync(store, (massage.Id, 1.5m, 200000, null));
        Assert.Equal(300000m, (await OrderAsync(order.Id)).Total);
        await using (var db = Fx.NewDb())
        {
            var line = await db.PosSaleOrderLines.SingleAsync(l => l.SaleOrderId == order.Id);
            Assert.Equal(1.5m, line.Qty);
        }

        Assert.Null(Error(await ReturnAsync(store, order.Id, (massage.Id, 0.5m))));
        // Đã trả 0,5 — còn 1 giờ, trả 1,5 nữa là vượt.
        Assert.NotNull(Error(await ReturnAsync(store, order.Id, (massage.Id, 1.5m))));
    }

    [Fact]
    public async Task Dich_vu_chua_bat_so_le_bi_chan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var cat = await Fx.AddProductAsync(store, "Cắt tóc", PosProductType.Service, 0, 0, 80000);
        await using var db = Fx.NewDb();
        var dto = new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(cat.Id, 0.5m, null, 80000, null)],
            0, 40000, "Tiền mặt", null, null, null);
        Assert.NotNull(Error(await Sales(db, store).CreateSale(dto)));
    }

    [Fact]
    public async Task Combo_ban_nua_set_tru_kho_thanh_phan_theo_ti_le()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var thit = await Fx.AddProductAsync(store, "Thịt bò (kg)", PosProductType.Goods, 10, 200000, 0,
            p => p.AllowDecimalQty = true);
        var lau = await Fx.AddProductAsync(store, "Set lẩu", PosProductType.Combo, 0, 0, 400000,
            p => p.AllowDecimalQty = true);
        await AddComboLineAsync(store, lau.Id, thit.Id, 1);

        await SellAsync(store, (lau.Id, 0.5m, 400000, null));
        Assert.Equal(9.5m, await OnHandAsync(thit.Id));
    }

    [Fact]
    public async Task Combo_co_goi_buoi_khong_ban_so_le()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var goi = await Fx.AddProductAsync(store, "Gói 10 buổi", PosProductType.Service, 0, 0, 1000000,
            p => p.SessionPackCount = 10);
        var combo = await Fx.AddProductAsync(store, "Combo gói", PosProductType.Combo, 0, 0, 1000000,
            p => p.AllowDecimalQty = true);
        await AddComboLineAsync(store, combo.Id, goi.Id, 1);

        await using var db = Fx.NewDb();
        var dto = new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(combo.Id, 0.5m, null, 1000000, null)],
            0, 500000, "Tiền mặt", null, null, null);
        var err = Error(await Sales(db, store).CreateSale(dto));
        Assert.NotNull(err);
        Assert.Contains("gói buổi", err);
    }

    [Fact]
    public async Task Bat_ban_so_le_cho_dich_vu_nhung_khong_cho_dich_vu_tinh_gio()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var giat = await Fx.AddProductAsync(store, "Giặt sấy (kg)", PosProductType.Service, 0, 0, 25000);
        var bida = await Fx.AddProductAsync(store, "Bàn bi-a", PosProductType.Service, 0, 0, 60000,
            p => p.ServiceBillingMode = PosServiceBillingMode.PerHour);

        await using (var db = Fx.NewDb())
        {
            var ok = await Products(db, store).SetAllowDecimalQty(giat.Id,
                new PosProductsController.SetAllowDecimalQtyBody { Allow = true });
            Assert.IsType<OkObjectResult>(ok.Result);
            var bad = await Products(db, store).SetAllowDecimalQty(bida.Id,
                new PosProductsController.SetAllowDecimalQtyBody { Allow = true });
            Assert.IsType<BadRequestObjectResult>(bad.Result);
        }

        await using (var db = Fx.NewDb())
        {
            Assert.True((await db.PosProducts.FirstAsync(p => p.Id == giat.Id)).AllowDecimalQty);
            Assert.False((await db.PosProducts.FirstAsync(p => p.Id == bida.Id)).AllowDecimalQty);
        }

        var order = await SellAsync(store, (giat.Id, 2.5m, 25000, null));
        Assert.Equal(62500m, (await OrderAsync(order.Id)).Total);
    }

    [Fact]
    public async Task Don_offline_da_thu_tien_khong_ket_khi_co_so_le_bi_tat()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await Fx.IssueOfflineBlockAsync(store, "a:dev-1");
        // Máy bán lúc mất mạng còn cờ «Bán số lẻ»; chủ tắt cờ trước khi máy có mạng lại.
        var ca = await Fx.AddProductAsync(store, "Cá thu (kg)", PosProductType.Goods, 10, 100000, 200000);
        var goi = await Fx.AddProductAsync(store, "Gói 10 buổi", PosProductType.Service, 0, 0, 1000000,
            p => p.SessionPackCount = 10);
        var at = DateTime.UtcNow.AddHours(-1);
        PosSalesController.CreateSaleDto Dto(Guid id, decimal qty, decimal price, string no) =>
            new([new PosSalesController.SaleLineDto(id, qty, null, price, null)],
                0, price * qty, "Tiền mặt", null, null, null,
                ClientRequestId: "cr-" + no, OfflineNo: no, OfflineAt: at, OfflineDeviceKey: "a:dev-1");

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).CreateSale(Dto(ca.Id, 1.5m, 200000, "OFF-000011"))));
        Assert.Equal(8.5m, await OnHandAsync(ca.Id));

        // Nửa gói buổi vẫn không hợp lệ kể cả đơn offline.
        await using (var db = Fx.NewDb())
            Assert.NotNull(Error(await Sales(db, store).CreateSale(Dto(goi.Id, 0.5m, 1000000, "OFF-000012"))));

        // Đơn thường (có mạng) vẫn bị chặn khi cờ tắt.
        await using (var db = Fx.NewDb())
        {
            var dto = new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(ca.Id, 1.5m, null, 200000, null)],
                0, 300000, "Tiền mặt", null, null, null);
            Assert.NotNull(Error(await Sales(db, store).CreateSale(dto)));
        }
    }
}
