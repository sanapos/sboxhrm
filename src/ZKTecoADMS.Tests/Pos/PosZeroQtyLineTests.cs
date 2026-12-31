using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Đơn bàn kẹt cứng «Số lượng không hợp lệ» (khách báo 31/12/2026): món bán số lẻ bớt dần còn dư cỡ 1e-16 vì máy bán tính
/// bằng số thực; lớn hơn 0 nên được nhận, ghi vào cột 4 số lẻ thì thành 0. Từ đó mọi lần lưu, xóa, thu tiền đều bị từ chối.
/// </summary>
[Collection("pos-pg")]
public class PosZeroQtyLineTests(PosPgFixture fx) : PosDiscountTestBase(fx)
{
    /// <summary>1 − 0,1 mười lần, tính bằng số thực như máy bán.</summary>
    const decimal Dust = 0.00000000000000013877787807814m;

    async Task<Guid> SeafoodAsync(Shop shop) =>
        (await Fx.AddProductAsync(shop.Store, "Bề bề", PosProductType.Goods, 50, 300000, 650000, p => p.AllowDecimalQty = true)).Id;

    static PosSalesController.SaleLineDto Item(Guid product, decimal qty, decimal price = Price) =>
        new(product, qty, null, price, null);

    static PosSalesController.UpdateSaleDto Cart(List<PosSalesController.SaleLineDto> lines,
        List<PosSalesController.BaseLineDto>? baseLines = null, bool complete = false, decimal paid = 0) =>
        new(lines, 0, paid, "Tiền mặt", null, null, null, Complete: complete, BaseLines: baseLines);

    async Task<PosSalesController.SaleOrderDto> SaveAsync(Guid store, Guid order, PosSalesController.UpdateSaleDto cart)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).UpdateSale(order, cart));
    }

    async Task<PosSalesController.SaleOrderDto> DraftAsync(Guid store, params PosSalesController.SaleLineDto[] lines)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
            [.. lines], 0, 0, "Tiền mặt", null, null, null, Complete: false)));
    }

    async Task<List<PosSaleOrderLine>> LinesAsync(Guid order)
    {
        await using var db = Fx.NewDb();
        return await db.PosSaleOrderLines.AsNoTracking().Where(l => l.SaleOrderId == order).ToListAsync();
    }

    async Task<decimal> ReservedAsync(Guid product)
    {
        await using var db = Fx.NewDb();
        return (await db.PosProducts.FirstAsync(p => p.Id == product)).ReservedQty;
    }

    /// <summary>Đơn đã lỡ có dòng số lượng 0 từ trước, như đơn của khách.</summary>
    async Task<(Shop Shop, Guid Seafood, Guid Order)> StuckAsync()
    {
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var order = (await DraftAsync(shop.Store, Item(shop.Product, 2))).Id;
        await using var db = Fx.NewDb();
        db.PosSaleOrderLines.Add(new PosSaleOrderLine
        {
            Id = Guid.NewGuid(), StoreId = shop.Store, SaleOrderId = order, ProductId = seafood, ProductName = "Bề bề",
            Qty = 0, UnitPrice = 650000, LineTotal = 0,
        });
        await db.SaveChangesAsync();
        return (shop, seafood, order);
    }

    [Theory]
    [InlineData(1.3877787807814457e-16)]
    [InlineData(-2.7755575615628914e-17)]
    [InlineData(0.00004)]
    public async Task Bot_mon_le_ve_0_khong_de_lai_dong_so_0(double left)
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var order = (await DraftAsync(shop.Store, Item(shop.Product, 2), Item(seafood, 1, 650000))).Id;

        var saved = await SaveAsync(shop.Store, order, Cart([Item(shop.Product, 2), Item(seafood, (decimal)left, 650000)]));

        Assert.Equal(200000m, saved.Total);
        Assert.Equal(shop.Product, Assert.Single(await LinesAsync(order)).ProductId);
        Assert.Equal(0m, await ReservedAsync(seafood));
        // Lần lưu sau và thu tiền vẫn chạy bình thường.
        await SaveAsync(shop.Store, order, Cart([Item(shop.Product, 3)]));
        var paid = await SaveAsync(shop.Store, order, Cart([Item(shop.Product, 3)], complete: true, paid: 300000));
        Assert.Equal(nameof(PosSaleOrderStatus.Completed), paid.Status);
    }

    [Fact]
    public async Task So_du_viet_dang_e_16_trong_lenh_cua_may_ban_doc_duoc()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var order = (await DraftAsync(shop.Store, Item(shop.Product, 2), Item(seafood, 1, 650000))).Id;
        // Đúng chữ Dart ghi ra cho 1 − 0,1 mười lần và cho 0,1 + 0,2.
        var cart = System.Text.Json.JsonSerializer.Deserialize<PosSalesController.UpdateSaleDto>($$"""
            {"lines":[{"productId":"{{shop.Product}}","qty":2.0,"unitPrice":100000.0},
                      {"productId":"{{seafood}}","qty":1.3877787807814457e-16,"unitPrice":650000.0},
                      {"productId":"{{seafood}}","qty":0.30000000000000004,"unitPrice":650000.0}],
             "discount":0,"paidAmount":0,"paymentMethod":"Tiền mặt"}
            """, new System.Text.Json.JsonSerializerOptions(System.Text.Json.JsonSerializerDefaults.Web))!;

        await SaveAsync(shop.Store, order, cart);

        Assert.Equal([0.3m, 2m], (await LinesAsync(order)).Select(l => l.Qty).Order());
    }

    [Theory]
    [InlineData("2.89373", "2.89373")] // hàng bán theo diện tích: số lẻ thật giữ nguyên, thành tiền khớp máy bán
    [InlineData("1.9999999999999998", "2")]
    [InlineData("0.00005", "0.00005")]
    [InlineData("0.00004", "0")]
    [InlineData("-0.3", "-0.3")] // số âm thật vẫn để bước kiểm từ chối
    public void Chi_bo_phan_du_cua_phep_tinh(string qty, string expected) =>
        Assert.Equal(decimal.Parse(expected, System.Globalization.CultureInfo.InvariantCulture),
            PosQtyRules.Clean(decimal.Parse(qty, System.Globalization.CultureInfo.InvariantCulture)));

    [Fact]
    public async Task Bot_mon_cuoi_cung_ve_0_la_xoa_sach_gio()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var order = (await DraftAsync(shop.Store, Item(seafood, 0.3m, 650000))).Id;

        var saved = await SaveAsync(shop.Store, order, Cart([Item(seafood, Dust, 650000)]));

        Assert.Equal(0m, saved.Total);
        Assert.Empty(await LinesAsync(order));
        Assert.Equal(0m, await ReservedAsync(seafood));
    }

    [Fact]
    public async Task So_luong_le_luu_dung_4_so()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        // 0,1 + 0,2 tính bằng số thực; 1/3 suất.
        var order = (await DraftAsync(shop.Store, Item(seafood, 0.30000000000000004m, 650000), Item(seafood, 1m / 3, 650000))).Id;

        Assert.Equal([0.3m, 0.3333m], (await LinesAsync(order)).Select(l => l.Qty).Order());
        Assert.Equal(0.6333m, await ReservedAsync(seafood));
    }

    [Fact]
    public async Task Gop_hai_may_khong_them_lai_dong_da_bo()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var draft = await DraftAsync(shop.Store, Item(shop.Product, 2), Item(seafood, 0.1m, 650000));
        // Máy bán nhớ 0,1 thành 0,09999999999999998 (số thực) rồi xóa món đó.
        List<PosSalesController.BaseLineDto> seen =
            [.. draft.Lines.Select(l => new PosSalesController.BaseLineDto(l.Id, l.ProductId, l.VariantId, null, null,
                l.ProductId == seafood ? 0.09999999999999998m : l.Qty))];

        var saved = await SaveAsync(shop.Store, draft.Id, Cart([Item(shop.Product, 2)], seen));

        Assert.Equal(0, saved.MergedRemoteLines);
        Assert.Equal(shop.Product, Assert.Single(await LinesAsync(draft.Id)).ProductId);

        // Thu tiền ngay sau đó không bị báo oan «món trên bàn vừa thay đổi ở máy khác».
        var paid = await SaveAsync(shop.Store, draft.Id, Cart([Item(shop.Product, 2)],
            [new(null, shop.Product, null, null, null, 1.9999999999999998m)], complete: true, paid: 200000));
        Assert.Equal(nameof(PosSaleOrderStatus.Completed), paid.Status);
    }

    [Fact]
    public async Task Don_da_ket_tu_truoc_luu_lai_duoc()
    {
        if (NoDb) return;
        var (shop, seafood, order) = await StuckAsync();

        // Máy bán tải đơn về, dòng 0 nằm trong giỏ và được gửi lại y nguyên.
        await SaveAsync(shop.Store, order, Cart([Item(shop.Product, 3), Item(seafood, 0, 650000)]));

        var line = Assert.Single(await LinesAsync(order));
        Assert.Equal((shop.Product, 3m), (line.ProductId, line.Qty));
        Assert.Equal(3m, await ReservedAsync(shop.Product));
    }

    [Fact]
    public async Task Don_da_ket_tu_truoc_xoa_sach_gio_duoc()
    {
        if (NoDb) return;
        var (shop, _, order) = await StuckAsync();
        Assert.Equal(0m, (await SaveAsync(shop.Store, order, Cart([]))).Total);
        Assert.Empty(await LinesAsync(order));
        Assert.Equal(0m, await ReservedAsync(shop.Product));
    }

    [Fact]
    public async Task Don_da_ket_tu_truoc_xoa_don_duoc()
    {
        if (NoDb) return;
        var (shop, _, order) = await StuckAsync();
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, shop.Store).DeleteSale(order)));
        await using var check = Fx.NewDb();
        Assert.False(await check.PosSaleOrders.AnyAsync(o => o.Id == order && o.Deleted == null));
        Assert.Equal(0m, await ReservedAsync(shop.Product));
    }

    [Fact]
    public async Task Don_da_ket_tu_truoc_thu_tien_o_man_ban_hang_duoc()
    {
        if (NoDb) return;
        var (shop, seafood, order) = await StuckAsync();
        var paid = await SaveAsync(shop.Store, order,
            Cart([Item(shop.Product, 2), Item(seafood, 0, 650000)], complete: true, paid: 200000));
        Assert.Equal((nameof(PosSaleOrderStatus.Completed), 200000m), (paid.Status, paid.Total));
        Assert.Single(await LinesAsync(order));
        Assert.Equal((98m, 50m), (await OnHandAsync(shop.Product), await OnHandAsync(seafood)));
        Assert.Equal(0m, await ReservedAsync(shop.Product));
    }

    [Fact]
    public async Task Don_da_ket_tu_truoc_hoan_thanh_tu_danh_sach_don_duoc()
    {
        if (NoDb) return;
        var (shop, _, order) = await StuckAsync();
        await using (var db = Fx.NewDb())
        {
            var done = Data(await Sales(db, shop.Store).CompleteSale(order, new PosSalesController.CompleteSaleDto()));
            Assert.Equal((nameof(PosSaleOrderStatus.Completed), 200000m), (done.Status, done.Total));
            Assert.Single(done.Lines);
        }
        Assert.Single(await LinesAsync(order));
        Assert.Equal(98m, await OnHandAsync(shop.Product));
        Assert.Equal(0m, await ReservedAsync(shop.Product));
    }

    [Fact]
    public async Task Don_da_ket_tu_truoc_tien_ve_van_tu_hoan_tat()
    {
        if (NoDb) return;
        var (shop, _, id) = await StuckAsync();
        await using (var db = Fx.NewDb())
        {
            var order = await db.PosSaleOrders.AsTracking().Include(o => o.Lines).FirstAsync(o => o.Id == id);
            var (ok, err) = await PosOnlineOrderHelper.TryCompletePaidDraftAsync(
                db, shop.Store, order, "tingee-webhook", "Tingee", 200000, closeTableSession: false);
            Assert.True(ok, err);
        }
        Assert.Single(await LinesAsync(id));
        Assert.Equal(98m, await OnHandAsync(shop.Product));
        Assert.Equal(0m, await ReservedAsync(shop.Product));
    }

    [Fact]
    public async Task Chi_toan_dong_so_0_thi_khong_hoan_thanh_thanh_don_rong()
    {
        if (NoDb) return;
        var (shop, _, order) = await StuckAsync();
        await using (var db = Fx.NewDb())
            await db.PosSaleOrderLines.Where(l => l.SaleOrderId == order && l.Qty > 0).ExecuteDeleteAsync();
        await using (var db = Fx.NewDb())
            Assert.Equal("Đơn trống", Error(await Sales(db, shop.Store).CompleteSale(order, new PosSalesController.CompleteSaleDto())));
        Assert.Equal(PosSaleOrderStatus.Draft, (await OrderAsync(order)).Status);
    }

    [Fact]
    public async Task Gio_phong_dang_0_van_giu_dong()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var room = await RoomTimeAsync(shop);
        // Phòng mới mở: giờ hát còn 0, món gọi thêm vẫn lưu được và dòng giờ không được mất.
        var order = (await DraftAsync(shop.Store, Item(shop.Product, 1), Item(room, 0, 120000))).Id;
        await SaveAsync(shop.Store, order, Cart([Item(shop.Product, 2), Item(room, Dust, 120000)]));

        Assert.Equal([room, shop.Product], (await LinesAsync(order)).OrderBy(l => l.Qty).Select(l => l.ProductId));
    }

    [Fact]
    public async Task Tach_bill_so_le_khong_de_lai_dong_so_0()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var table = await OpenAsync(shop, "B1");
        await SaveAsync(shop.Store, table.Order, Cart([Item(shop.Product, 2), Item(seafood, 0.3m, 650000)])
            with { DeviceId = Dev, DeviceName = Dev });
        var line = (await LinesAsync(table.Order)).Single(l => l.ProductId == seafood).Id;

        // Máy bán tính 0,1 × 3 theo hai cách: thiếu một chút hoặc dư một chút so với 0,3.
        var split = await SplitBillAsync(shop, table, line, 0.29999999999999993m);

        Assert.Equal(shop.Product, Assert.Single(await LinesAsync(table.Order)).ProductId);
        Assert.Equal((seafood, 0.3m), (await LinesAsync(split)).Select(l => (l.ProductId, l.Qty)).Single());
    }

    [Fact]
    public async Task Tach_bill_du_mot_chut_khong_bao_vuot_qua()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var table = await OpenAsync(shop, "B1");
        await SaveAsync(shop.Store, table.Order, Cart([Item(shop.Product, 2), Item(seafood, 0.3m, 650000)])
            with { DeviceId = Dev, DeviceName = Dev });
        var line = (await LinesAsync(table.Order)).Single(l => l.ProductId == seafood).Id;
        var split = await SplitBillAsync(shop, table, line, 0.30000000000000004m);
        Assert.Equal(0.3m, Assert.Single(await LinesAsync(split)).Qty);
    }

    [Fact]
    public async Task Khach_quet_QR_gui_so_luong_sieu_nho_bi_tu_choi()
    {
        if (NoDb) return;
        var shop = await ShopAsync();
        var seafood = await SeafoodAsync(shop);
        var token = Guid.NewGuid().ToString("N");
        var table = await OpenAsync(shop, "B1", token);
        await using (var db = Fx.NewDb())
        {
            var qr = PosPgFixture.As(new PosQrTableOrderController(db, null!, null!, new MemoryCache(new MemoryCacheOptions()),
                null!, null!, null!, null!, new PosQrMenuService(db), null!, null!), shop.Store);
            Assert.Equal("Chọn món để đặt hàng", Error(await qr.Submit(token, new PosQrTableOrderController.QrOrderSubmitDto
            {
                ClientRequestId = Guid.NewGuid().ToString("N"),
                Items = [new PosQrTableOrderController.QrOrderItemDto { ProductId = seafood, Qty = 0.00001m }],
            })));
        }
        Assert.Empty(await LinesAsync(table.Order));
    }
}
