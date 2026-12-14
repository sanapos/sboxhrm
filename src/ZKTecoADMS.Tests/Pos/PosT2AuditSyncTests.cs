using System.Data.Common;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà T2 13/12 — đồng bộ đa máy / màn bếp: «Xong» của bếp không bị máy bán tự lưu ghi đè (S10), dòng dựng lại giữ
/// người gọi món (S11), màn bếp lọc theo chi nhánh và hiện phiếu hủy của đơn tạm vừa hủy (S4).
/// </summary>
[Collection("pos-pg")]
public class PosT2AuditSyncTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    /// <summary>Chạy <paramref name="action"/> một lần, ngay trước lệnh khóa đơn (SELECT … FOR UPDATE) của lần lưu nháp
    /// — tức là sau mọi lần đọc dòng ngoài transaction.</summary>
    sealed class BeforeOrderLock(Func<Task> action) : DbCommandInterceptor
    {
        int _fired;

        public override async ValueTask<InterceptionResult<int>> NonQueryExecutingAsync(
            DbCommand command, CommandEventData eventData, InterceptionResult<int> result,
            CancellationToken cancellationToken = default)
        {
            if (command.CommandText.Contains("FOR UPDATE") && command.CommandText.Contains("\"PosSaleOrders\"")
                && Interlocked.Exchange(ref _fired, 1) == 0)
                await action();
            return result;
        }

        public bool Fired => _fired == 1;
    }

    ZKTecoDbContext DbWith(DbCommandInterceptor interceptor) => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseNpgsql(Fx.ConnectionString!)
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .AddInterceptors(interceptor)
        .Options);

    static PosKdsController Kds(ZKTecoDbContext db, Guid store, IBranchContext? branch = null)
    {
        var c = PosPgFixture.As(new PosKdsController(db, null!, null!), store);
        if (branch != null)
            c.ControllerContext.HttpContext.RequestServices =
                new ServiceCollection().AddSingleton(branch).BuildServiceProvider();
        return c;
    }

    static JsonElement Json(ActionResult<AppResponse<object>> r) =>
        JsonSerializer.SerializeToElement(((AppResponse<object>)((OkObjectResult)r.Result!).Value!).Data);

    static List<JsonElement> Tickets(ActionResult<AppResponse<object>> r) =>
        [.. Json(r).GetProperty("tickets").EnumerateArray()];

    static Guid OrderIdOf(JsonElement ticket) => ticket.GetProperty("orderId").GetGuid();

    async Task<PosSalesController.SaleOrderDto> DraftAsync(Guid store, Guid product, decimal qty)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(product, qty, null, 10000, null)], 0, 0, "Tiền mặt", null, null, null,
            Complete: false)));
    }

    /// <summary>Đơn tạm đã báo bếp 1 món, gắn chi nhánh <paramref name="branch"/>.</summary>
    async Task<Guid> SentDraftAsync(Guid store, Guid product, Guid? branch)
    {
        var order = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = order, StoreId = store, OrderNo = "HD" + order.ToString("N")[..8], Status = PosSaleOrderStatus.Draft,
            BranchId = branch, SubTotal = 10000, Total = 10000, IsActive = true,
            Lines = [new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = product, ProductName = "Phở", Qty = 1,
                UnitPrice = 10000, LineTotal = 10000, KitchenSentQty = 1, KitchenSentAt = DateTime.UtcNow,
                KitchenPrepStatus = "queued",
            }],
        });
        await db.SaveChangesAsync();
        await db.PosSaleOrders.Where(o => o.Id == order).ExecuteUpdateAsync(x => x.SetProperty(o => o.BranchId, branch));
        return order;
    }

    [Fact]
    public async Task Kds_done_pressed_while_the_cart_autosaves_is_not_overwritten()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tra = (await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 100, 4000, 10000)).Id;
        var a = await DraftAsync(store, tra, 2);
        var line = a.Lines.Single().Id;
        await using (var db = Fx.NewDb())
            await db.PosSaleOrderLines.Where(l => l.Id == line).ExecuteUpdateAsync(x => x
                .SetProperty(l => l.KitchenSentQty, 2m)
                .SetProperty(l => l.KitchenSentAt, DateTime.UtcNow)
                .SetProperty(l => l.KitchenPrepStatus, "cooking"));

        // Bếp bấm «Xong» đúng lúc máy bán tự lưu: lần lưu đã đọc dòng (chưa xong) nhưng chưa ghi.
        var kds = new BeforeOrderLock(async () =>
        {
            await using var other = Fx.NewDb();
            await other.PosSaleOrderLines.Where(l => l.Id == line).ExecuteUpdateAsync(x => x
                .SetProperty(l => l.KitchenDoneQty, 2m)
                .SetProperty(l => l.KitchenPrepStatus, "done"));
        });
        await using (var db = DbWith(kds))
            Data(await Sales(db, store).UpdateSale(a.Id, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(tra, 2, null, 10000, null, KitchenSentQty: 2)],
                0, 0, "Tiền mặt", null, null, null)));
        Assert.True(kds.Fired);

        // Trước: lần lưu ghi lại số xong / trạng thái đọc lúc đầu → món quay về «đang làm», bếp phải bấm lại.
        await using var check = Fx.NewDb();
        var saved = await check.PosSaleOrderLines.SingleAsync(l => l.SaleOrderId == a.Id);
        Assert.Equal(2, saved.KitchenDoneQty);
        Assert.Equal("done", saved.KitchenPrepStatus);
    }

    [Fact]
    public async Task Autosave_keeps_the_waiter_who_ordered_the_line()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tra = (await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 100, 4000, 10000)).Id;
        var banh = (await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 100, 4000, 10000)).Id;
        var a = await DraftAsync(store, tra, 1);
        var line = a.Lines.Single().Id;
        await using (var db = Fx.NewDb())
            await db.PosSaleOrderLines.Where(l => l.Id == line).ExecuteUpdateAsync(x => x
                .SetProperty(l => l.CreatedBy, "waiter@q.vn"));

        // Thu ngân (tài khoản khác) thêm món, máy tự lưu — dòng cũ dựng lại.
        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).UpdateSale(a.Id, new PosSalesController.UpdateSaleDto(
                [
                    new PosSalesController.SaleLineDto(tra, 1, null, 10000, null),
                    new PosSalesController.SaleLineDto(banh, 1, null, 10000, null),
                ],
                0, 0, "Tiền mặt", null, null, null)));

        // Trước: CreatedBy đổi sang người vừa lưu → bếp bấm «Xong» báo nhầm người.
        await using var check = Fx.NewDb();
        var rows = await check.PosSaleOrderLines.Where(l => l.SaleOrderId == a.Id).ToListAsync();
        Assert.Equal("waiter@q.vn", rows.Single(l => l.ProductId == tra).CreatedBy);
        Assert.NotEqual("waiter@q.vn", rows.Single(l => l.ProductId == banh).CreatedBy);
    }

    [Fact]
    public async Task Kds_only_shows_dishes_of_the_selected_branch()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pho = (await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 4000, 10000)).Id;
        var hq = Guid.NewGuid();
        var other = Guid.NewGuid();
        var atHq = await SentDraftAsync(store, pho, hq);
        var atOther = await SentDraftAsync(store, pho, other);

        await using var db = Fx.NewDb();
        // Màn bếp chi nhánh trụ sở (header X-Branch-Id).
        var branch = new BranchContext
        {
            StoreUsesBranches = true, HeadquarterBranchId = hq, CurrentBranchId = hq, FilterBranchId = hq,
        };
        var ids = Tickets(await Kds(db, store, branch).Tickets()).Select(OrderIdOf).ToList();
        Assert.Contains(atHq, ids);
        Assert.DoesNotContain(atOther, ids); // trước: hiện cả món của chi nhánh khác

        // Chủ xem «tất cả» / cửa hàng chưa dùng chi nhánh → như cũ.
        var all = Tickets(await Kds(db, store).Tickets()).Select(OrderIdOf).ToList();
        Assert.Contains(atHq, all);
        Assert.Contains(atOther, all);
    }

    [Fact]
    public async Task Kitchen_void_of_a_cancelled_draft_shows_on_the_kds()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pho = (await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 4000, 10000)).Id;
        var order = await SentDraftAsync(store, pho, null);
        await using (var db = Fx.NewDb())
        {
            // Như «Trả bàn / hủy đơn tạm»: phiếu hủy bếp cho phần đã báo rồi xóa mềm đơn.
            db.PosKitchenVoidSlips.Add(new PosKitchenVoidSlip
            {
                Id = Guid.NewGuid(), StoreId = store, SaleOrderId = order, OrderNo = "HD-huy", ProductId = pho,
                ProductName = "Phở", Qty = 1, Reason = "Hủy đơn / trả bàn", VoidedAt = DateTime.UtcNow, IsActive = true,
            });
            await db.SaveChangesAsync();
            await db.PosSaleOrders.Where(o => o.Id == order)
                .ExecuteUpdateAsync(x => x.SetProperty(o => o.Deleted, DateTime.UtcNow));
        }

        await using var check = Fx.NewDb();
        var ticket = Tickets(await Kds(check, store).Tickets()).SingleOrDefault(t => OrderIdOf(t) == order);
        // Trước: đơn đã xóa không còn là đơn tạm → phiếu hủy bị lọc, bếp không thấy thẻ «Hủy».
        Assert.Equal(JsonValueKind.Object, ticket.ValueKind);
        Assert.Equal("voided", ticket.GetProperty("status").GetString());
    }
}
