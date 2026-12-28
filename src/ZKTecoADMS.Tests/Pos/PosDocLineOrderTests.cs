using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Interceptors;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Dòng phiếu / đơn mở lại đúng thứ tự đã nhập (26/12/2026): trước đây theo chỗ nằm trong cơ sở dữ liệu — phiếu nhập không dò
/// được với hóa đơn giấy, phiếu kiểm kho cứ lưu một lần là các dòng vừa đếm nhảy chỗ.
/// </summary>
[Collection("pos-pg")]
public class PosDocLineOrderTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static readonly string[] Names = [.. "QWERTYUIOPASDFGHJKLZXCVBNM".Select(c => "Hàng " + c)];

    /// <summary>Có bộ đánh thời điểm như máy chủ thật — thiếu nó thì hai dòng thêm liền nhau trùng CreatedAt.</summary>
    ZKTecoDbContext NewDb() => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseNpgsql(Fx.ConnectionString!).UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .AddInterceptors(new AuditableEntityInterceptor()).Options);

    async Task<List<Guid>> GoodsAsync(Guid store)
    {
        var ids = new List<Guid>();
        foreach (var n in Names)
            ids.Add((await Fx.AddProductAsync(store, n, PosProductType.Goods, 50, 3000, 5000, p => p.IsDirectSale = true)).Id);
        return ids;
    }

    [Fact]
    public async Task Phieu_nhap_mo_lai_dung_thu_tu_nhap()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var ids = await GoodsAsync(store);
        PosPurchaseReceiptsController Ctl(ZKTecoDbContext db) => PosPgFixture.As(new PosPurchaseReceiptsController(db, null!), store);
        PosPurchaseReceiptsController.SaveReceiptDto Dto(IEnumerable<Guid> order) => new(null, null, null, null, 0, false, 0, 0, null, null, false, null, null,
            [.. order.Select(id => new PosPurchaseReceiptsController.ReceiptLineInput(id, null, 1, 3000, 0, 0, false, false, null, null))]);
        Guid id;
        await using (var db = NewDb()) id = Data(await Ctl(db).Create(Dto(ids))).Id;
        await using (var db = NewDb()) Assert.Equal(ids, Data(await Ctl(db).Get(id)).Lines.Select(l => l.ProductId));
        var back = Enumerable.Reverse(ids).ToList();
        await using (var db = NewDb()) Data(await Ctl(db).Update(id, Dto(back)));
        await using (var db = NewDb()) Assert.Equal(back, Data(await Ctl(db).Get(id)).Lines.Select(l => l.ProductId));
    }

    [Fact]
    public async Task Phieu_kiem_luu_tung_dong_khong_nhay_cho()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await GoodsAsync(store);
        PosStockCountsController Ctl(ZKTecoDbContext db) => PosPgFixture.As(new PosStockCountsController(db), store);
        PosStockCountsController.StockCountDto c;
        await using (var db = NewDb()) c = Data(await Ctl(db).CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null, Scope: "all")));
        var want = c.Lines.Select(l => l.Id).ToList();
        Assert.Equal(Names.Order(StringComparer.Ordinal), c.Lines.Select(l => l.ProductName));
        foreach (var k in new[] { 3, 17, 9 })
        {
            await using var db = NewDb();
            var r = Data(await Ctl(db).UpdateLines(c.Id, new PosStockCountsController.UpdateCountLinesDto(
                [new PosStockCountsController.UpdateCountLineDto(want[k], 40, null)])));
            Assert.Equal(want, r.Lines.Select(l => l.Id));
        }
    }

    [Fact]
    public async Task Don_ban_mo_lai_dung_thu_tu_bam()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var ids = await GoodsAsync(store);
        Guid orderId;
        await using (var db = NewDb())
            orderId = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [.. ids.Select(id => new PosSalesController.SaleLineDto(id, 1, null, 5000, null))],
                0, ids.Count * 5000, "Tiền mặt", null, null, null))).Id;
        await using (var db = NewDb())
            Assert.Equal(ids, Data(await Sales(db, store).GetSale(orderId)).Lines.Select(l => l.ProductId));
    }
}
