using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Bấm «Xong» (bump) ở một trạm KDS chỉ đóng món của trạm đó — trước đây máy chủ đóng mọi món chưa xong của đơn,
/// món quầy bar biến khỏi màn bar khi bếp nóng bấm Xong.
/// </summary>
[Collection("pos-pg")]
public class PosKdsStationBumpTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    record Seed(Guid Store, Guid Kitchen, Guid Bar, Guid Order, Guid PhoLine, Guid BeerLine);

    async Task<Seed> SeedAsync()
    {
        var store = await fx.NewStoreAsync();
        Guid kitchen = Guid.NewGuid(), bar = Guid.NewGuid();
        var t0 = DateTime.UtcNow.AddDays(-1);
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.AddRange(
                new PosStorePrinter { Id = kitchen, StoreId = store, Name = "Bếp nóng", IsActive = true, IsDefault = true },
                new PosStorePrinter { Id = bar, StoreId = store, Name = "Quầy bar", IsActive = true });
            foreach (var (p, at) in new[] { (kitchen, t0), (bar, t0.AddMinutes(1)) })
                db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
                {
                    Id = Guid.NewGuid(), StoreId = store, PrinterId = p, DocumentType = PosPrintDocumentType.KitchenSlip,
                    IsActive = true, CreatedAt = at,
                });
            await db.SaveChangesAsync();
        }
        var pho = await fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 0, 50000, p => p.DefaultPrinterId = kitchen);
        var beer = await fx.AddProductAsync(store, "Bia", PosProductType.Goods, 100, 0, 20000, p => p.DefaultPrinterId = bar);
        var order = Guid.NewGuid();
        Guid phoLine = Guid.NewGuid(), beerLine = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = order, StoreId = store, OrderNo = "KB" + order.ToString("N")[..6],
                Status = PosSaleOrderStatus.Draft, IsActive = true,
            });
            foreach (var (id, p) in new[] { (phoLine, pho), (beerLine, beer) })
                db.PosSaleOrderLines.Add(new PosSaleOrderLine
                {
                    Id = id, StoreId = store, SaleOrderId = order, ProductId = p.Id, ProductName = p.Name,
                    Qty = 2, UnitPrice = p.BasePrice, LineTotal = 2 * p.BasePrice,
                    KitchenSentQty = 2, KitchenSentAt = DateTime.UtcNow.AddMinutes(-5), KitchenPrepStatus = "queued",
                });
            await db.SaveChangesAsync();
        }
        return new Seed(store, kitchen, bar, order, phoLine, beerLine);
    }

    async Task<PosSaleOrderLine> LineAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.PosSaleOrderLines.AsNoTracking().FirstAsync(l => l.Id == id);
    }

    static PosKdsController Ctl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosKdsController(db, null!, null!), store);

    [Fact]
    public async Task Bump_with_seen_list_closes_only_dishes_the_station_showed()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store).Bump(s.Order, new PosKdsController.BumpDto
            {
                SeenSentQty = new Dictionary<Guid, decimal> { [s.PhoLine] = 2 },
            });

        var pho = await LineAsync(s.PhoLine);
        Assert.Equal(2, pho.KitchenDoneQty);
        Assert.Equal("done", pho.KitchenPrepStatus);
        var beer = await LineAsync(s.BeerLine);
        Assert.Equal(0, beer.KitchenDoneQty);
        Assert.Equal("queued", beer.KitchenPrepStatus);
    }

    [Fact]
    public async Task Bump_with_station_closes_only_that_station_dishes()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store).Bump(s.Order, null, printerId: s.Bar);

        Assert.Equal(0, (await LineAsync(s.PhoLine)).KitchenDoneQty);
        Assert.Equal(2, (await LineAsync(s.BeerLine)).KitchenDoneQty);
    }

    [Fact]
    public async Task Bump_from_old_app_without_seen_or_station_closes_whole_order()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store).Bump(s.Order);

        Assert.Equal(2, (await LineAsync(s.PhoLine)).KitchenDoneQty);
        Assert.Equal(2, (await LineAsync(s.BeerLine)).KitchenDoneQty);
    }
}
