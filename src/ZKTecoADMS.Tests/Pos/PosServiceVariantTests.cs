using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Dịch vụ có size (cà phê đen S / M / L khai là dịch vụ). Trước đây API chặn «Chỉ hàng hóa
/// mới có biến thể» nên form dịch vụ lưu xong mất size, bán không chọn được size.
/// Dịch vụ không theo tồn: biến thể luôn tồn 0, bán không trừ kho, không báo hết hàng.
/// </summary>
[Collection("pos-pg")]
public class PosServiceVariantTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static PosProductVariantsController Variants(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosProductVariantsController(db, null!), store);

    static PosProductVariantsController.SyncVariantsDto Sizes(params (string Name, decimal Price)[] sizes) =>
        new([.. sizes.Select(s => new PosProductVariantsController.SyncVariantInput(
            null, null, null, s.Name, $"{{\"Size\":\"{s.Name}\"}}", 0, s.Price, 7))]);

    [Fact]
    public async Task Dich_vu_luu_duoc_nhieu_size_va_ton_size_luon_0()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var cafe = await Fx.AddProductAsync(store, "Cà phê đen", PosProductType.Service, 0, 0, 25000);

        await using var db = Fx.NewDb();
        var saved = Data(await Variants(db, store).Sync(cafe.Id, Sizes(("S", 25000), ("M", 30000), ("L", 35000))));

        Assert.Equal(new[] { "L", "M", "S" }, saved.Select(v => v.Name).OrderBy(n => n).ToArray());
        Assert.All(saved, v => Assert.Equal(0, v.OnHandQty));
    }

    [Fact]
    public async Task Ban_size_cua_dich_vu_khong_tru_kho_khong_bao_het_hang()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var cafe = await Fx.AddProductAsync(store, "Cà phê đen", PosProductType.Service, 0, 0, 25000);
        Guid sizeL;
        await using (var db = Fx.NewDb())
        {
            var saved = Data(await Variants(db, store).Sync(cafe.Id, Sizes(("S", 25000), ("L", 35000))));
            sizeL = saved.Single(v => v.Name == "L").Id;
        }

        var order = await SellVariantAsync(store, cafe.Id, sizeL, 2, 35000);
        Assert.Equal(70000, order.Total);

        await using var check = Fx.NewDb();
        Assert.Equal(0, (await check.PosProductVariants.FirstAsync(v => v.Id == sizeL)).OnHandQty);
        Assert.False(await check.PosStockTransactions.AnyAsync(t => t.VariantId == sizeL));
        var line = await check.PosSaleOrderLines.FirstAsync(l => l.SaleOrderId == order.Id);
        Assert.Equal(sizeL, line.VariantId);
    }

    [Fact]
    public async Task Hang_hoa_co_size_het_ton_van_bi_chan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var ao = await Fx.AddProductAsync(store, "Áo thun", PosProductType.Goods, 0, 0, 100000);
        Guid sizeM;
        await using (var db = Fx.NewDb())
        {
            var input = new PosProductVariantsController.SyncVariantsDto([
                new(null, null, null, "M", "{\"Size\":\"M\"}", 0, 100000, 0),
            ]);
            sizeM = Data(await Variants(db, store).Sync(ao.Id, input)).Single().Id;
        }

        await using var sell = Fx.NewDb();
        var res = await Sales(sell, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(ao.Id, 1, null, 100000, sizeM)],
            0, 100000, "Tiền mặt", null, null, null));
        Assert.NotNull(Error(res));
    }

    [Fact]
    public async Task Nguyen_vat_lieu_van_khong_co_bien_the()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var duong = await Fx.AddProductAsync(store, "Đường", PosProductType.Material, 10, 0, 0);
        await using var db = Fx.NewDb();
        var res = await Variants(db, store).Sync(duong.Id, Sizes(("1kg", 0)));
        Assert.Contains("hàng hóa và dịch vụ", Error(res));
    }

    async Task<PosSalesController.SaleOrderDto> SellVariantAsync(
        Guid store, Guid productId, Guid variantId, decimal qty, decimal price)
    {
        await using var db = Fx.NewDb();
        var dto = new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(productId, qty, null, price, variantId)],
            0, qty * price, "Tiền mặt", null, null, null);
        return Data(await Sales(db, store).CreateSale(dto));
    }
}
