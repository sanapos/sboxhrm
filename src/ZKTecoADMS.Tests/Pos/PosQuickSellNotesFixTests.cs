using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Sổ tay bán nhanh: giữ loại hàng + đơn vị, không nhận món không bán được, chặn tên quá dài.</summary>
[Collection("pos-pg")]
public class PosQuickSellNotesFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static PosQuickSellNotesController Ctl(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosQuickSellNotesController(db), store);

    [Fact]
    public async Task Note_keeps_variant_and_unit_of_each_item()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tra = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 100, 0, 30000);
        var bia = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 100, 0, 15000);
        var sizeL = Guid.NewGuid();
        var sizeM = Guid.NewGuid();
        var thung = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosProductVariants.Add(new PosProductVariant { Id = sizeL, StoreId = store, ProductId = tra.Id, SkuCode = "TS-L", Name = "Size L", BasePrice = 35000, IsActive = true });
            db.PosProductVariants.Add(new PosProductVariant { Id = sizeM, StoreId = store, ProductId = tra.Id, SkuCode = "TS-M", Name = "Size M", BasePrice = 30000, IsActive = true });
            db.PosProductUnits.Add(new PosProductUnit { Id = thung, StoreId = store, ProductId = bia.Id, UnitName = "Thùng", ConversionRate = 24, BasePrice = 340000, IsActive = true });
            await db.SaveChangesAsync();
        }

        Guid noteId;
        await using (var db = Fx.NewDb())
        {
            var created = Data(await Ctl(db, store).Create(new(
                "Bàn nhậu", null, 0,
                [
                    new(tra.Id, 1, VariantId: sizeL),
                    new(tra.Id, 2, VariantId: sizeM),
                    new(bia.Id, 2, UnitId: thung),
                    // Loại hàng của món khác → bỏ, không lưu id lạ.
                    new(bia.Id, 1, VariantId: sizeL),
                ])));
            noteId = created.Id;
            Assert.Equal(4, created.Items.Count);
            Assert.Equal(1m, created.Items.Single(i => i.VariantId == sizeL).Qty);
            Assert.Equal("Size M", created.Items.Single(i => i.VariantId == sizeM).VariantName);
            var thungItem = created.Items.Single(i => i.UnitId == thung);
            Assert.Equal(("Thùng", 2m), (thungItem.UnitName, thungItem.Qty));
            Assert.Contains(created.Items, i => i.ProductId == bia.Id && i.VariantId == null && i.UnitId == null);
        }

        // Loại hàng bị xóa → món đó không hiện (không thêm nhầm sang loại khác).
        await using (var db = Fx.NewDb())
            await db.PosProductVariants.Where(v => v.Id == sizeM)
                .ExecuteUpdateAsync(x => x.SetProperty(v => v.Deleted, DateTime.UtcNow));
        await using (var db = Fx.NewDb())
        {
            var note = Assert.Single(Data(await Ctl(db, store).List()));
            Assert.Equal(noteId, note.Id);
            Assert.DoesNotContain(note.Items, i => i.VariantId == sizeM);
            Assert.Contains(note.Items, i => i.VariantId == sizeL);
        }
    }

    [Fact]
    public async Task Note_skips_products_that_cannot_be_sold()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pho = await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 50, 0, 50000);
        var thit = await Fx.AddProductAsync(store, "Thịt bò sống", PosProductType.Goods, 50, 0, 0);
        var topping = await Fx.AddProductAsync(store, "Trứng chần", PosProductType.Goods, 50, 0, 5000);
        var cu = await Fx.AddProductAsync(store, "Phở cuốn", PosProductType.Goods, 50, 0, 40000);
        await using (var db = Fx.NewDb())
        {
            await db.PosProducts.Where(p => p.Id == thit.Id).ExecuteUpdateAsync(x => x.SetProperty(p => p.IsDirectSale, false));
            await db.PosProducts.Where(p => p.Id == topping.Id).ExecuteUpdateAsync(x => x.SetProperty(p => p.IsTopping, true));
        }

        await using (var db = Fx.NewDb())
        {
            var created = Data(await Ctl(db, store).Create(new(
                "Mâm", null, 0, [new(pho.Id, 1), new(thit.Id, 1), new(topping.Id, 1), new(cu.Id, 1)])));
            Assert.Equal([pho.Id, cu.Id], created.Items.Select(i => i.ProductId).ToArray());
        }

        // Ngừng kinh doanh sau khi lưu → không còn hiện trong sổ.
        await using (var db = Fx.NewDb())
            await db.PosProducts.Where(p => p.Id == cu.Id).ExecuteUpdateAsync(x => x.SetProperty(p => p.IsActive, false));
        await using (var db = Fx.NewDb())
        {
            var note = Assert.Single(Data(await Ctl(db, store).List()));
            Assert.Equal(pho.Id, Assert.Single(note.Items).ProductId);
        }
    }

    [Fact]
    public async Task Too_long_name_is_a_clear_error_not_a_server_crash()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pho = await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 50, 0, 50000);
        await using var db = Fx.NewDb();
        var r = await Ctl(db, store).Create(new(new string('a', 201), null, 0, [new(pho.Id, 1)]));
        var bad = Assert.IsType<BadRequestObjectResult>(r.Result);
        Assert.Contains("200", ((ZKTecoADMS.Application.Models.AppResponse<PosQuickSellNotesController.QuickSellNoteDto>)bad.Value!).Message);
        Assert.False(await db.PosQuickSellNotes.AnyAsync(n => n.StoreId == store));
    }
}
