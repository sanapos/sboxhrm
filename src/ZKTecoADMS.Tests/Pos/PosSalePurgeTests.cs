using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>«Xóa hoàn toàn đơn hàng»: đơn + mọi chứng từ biến mất, tác động (kho / quỹ / khách) hoàn đúng, nhật ký còn bản chụp.</summary>
[Collection("pos-pg")]
public class PosSalePurgeTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    PosSalesController SalesAs(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store, string role) =>
        PosPgFixture.As(new PosSalesController(db, null!, null!, null!, null!), store, role);

    async Task<PosSalesController.PurgePreviewDto> PreviewAsync(Guid store, Guid orderId)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).PurgePreview(orderId));
    }

    async Task<string?> PurgeAsync(Guid store, Guid orderId, int? expected, bool ack = false, string role = "Admin",
        string? reason = "Nhập nhầm")
    {
        await using var db = Fx.NewDb();
        var r = await SalesAs(db, store, role).PurgeSale(orderId, new PosSalesController.PurgeSaleDto(ack, reason, expected));
        return Error(r);
    }

    async Task<int?> PurgeStatusAsync(Guid store, Guid orderId, int? expected, bool ack, string role)
    {
        await using var db = Fx.NewDb();
        var r = await SalesAs(db, store, role).PurgeSale(orderId, new PosSalesController.PurgeSaleDto(ack, "x", expected));
        return (r.Result as Microsoft.AspNetCore.Mvc.ObjectResult)?.StatusCode;
    }

    async Task<Guid> UserOfAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    /// <summary>Số dư quỹ của cửa hàng theo sổ quỹ (phiếu còn hiệu lực, chưa xóa).</summary>
    async Task<decimal> CashBalanceAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.CashTransactions
            .Where(c => c.StoreId == store && c.IsActive && c.Status == CashTransactionStatus.Completed)
            .SumAsync(c => (decimal?)(c.Type == CashTransactionType.Income ? c.Amount : -c.Amount)) ?? 0;
    }

    async Task AssertGoneAsync(Guid store, Guid orderId)
    {
        await using var db = Fx.NewDb();
        Assert.False(await db.PosSaleOrders.AnyAsync(o => o.Id == orderId));
        Assert.True(await db.PosSaleOrders.IgnoreQueryFilters().AnyAsync(o => o.Id == orderId && o.Deleted != null));
        Assert.False(await db.PosSaleOrderLines.AnyAsync(l => l.SaleOrderId == orderId));
        Assert.False(await db.PosStockTransactions.AnyAsync(t => t.SaleOrderId == orderId));
        Assert.False(await db.PosSaleReturnLines.AnyAsync(r => r.SaleOrderId == orderId));
        Assert.False(await db.PosCustomerPointTransactions.AnyAsync(t => t.SaleOrderId == orderId));
        var sale = $"{PosFinanceSyncHelper.SaleMarker}{orderId}";
        var back = $"{PosFinanceSyncHelper.CustomerReturnMarker}{orderId}";
        Assert.False(await db.CashTransactions.AnyAsync(c => c.StoreId == store && c.InternalNote != null
            && (c.InternalNote.StartsWith(sale) || c.InternalNote.StartsWith(back))));
        // Lịch sử thao tác: một dòng «Xóa hoàn toàn đơn …» có bản chụp.
        var log = await db.AuditLogs.SingleAsync(a => a.StoreId == store && a.EntityId == orderId.ToString());
        Assert.Equal("Delete", log.Action);
        Assert.Contains("\"kind\":\"purge\"", log.Details);
        Assert.Contains("\"snapshot\"", log.Details);
        // Lịch sử hủy / trả: thêm một dòng xóa đơn.
        Assert.True(await db.PosCancelReturnAudits.AnyAsync(a => a.SaleOrderId == orderId
            && a.ActionType == "OrderDelete" && a.DetailNote != null && a.DetailNote.StartsWith("Xóa hoàn toàn")));
    }

    [Fact]
    public async Task Purge_completed_cash_order_restores_stock_hides_receipt_and_logs_snapshot()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Bia Tiger", PosProductType.Goods, 50, 10000, 20000)).Id;
        var order = await SellAsync(store, (p, 2, 20000, null));
        Assert.Equal(48m, await OnHandAsync(p));
        Assert.Equal(40000m, await CashBalanceAsync(store));

        var preview = await PreviewAsync(store, order.Id);
        Assert.True(preview.CanPurge);
        Assert.Empty(preview.Blockers);
        Assert.False(preview.RequiresOwner);
        Assert.Contains(preview.Documents, d => d.Type == "cash_in" && d.Amount == 40000m);
        Assert.Contains(preview.Documents, d => d.Type == "stock");
        Assert.Contains(preview.Effects.Lines, l => l.Contains("Trả lại kho: 2 × Bia Tiger"));
        // Số chứng từ hiển thị = số dòng danh sách (đơn + phiếu thu + thẻ kho), không đếm từng dòng hàng.
        Assert.Equal(preview.Documents.Count, preview.DocumentCount);
        Assert.True(preview.CheckCount >= preview.DocumentCount);

        Assert.Null(await PurgeAsync(store, order.Id, preview.CheckCount));

        Assert.Equal(50m, await OnHandAsync(p));
        Assert.Equal(0m, await CashBalanceAsync(store));
        await AssertGoneAsync(store, order.Id);
        await using var db = Fx.NewDb();
        // Không lập phiếu chi hoàn tiền nào (kể cả đã ẩn).
        Assert.False(await db.CashTransactions.IgnoreQueryFilters()
            .AnyAsync(c => c.StoreId == store && c.Type == CashTransactionType.Expense));
        // Thẻ kho hàng không còn dòng nào của đơn.
        Assert.False(await db.PosStockTransactions.AnyAsync(t => t.ProductId == p));

        // Hiện trong «Lịch sử thao tác», tìm được theo số hóa đơn.
        var logs = await PosPgFixture.As(new ActivityLogsController(db), store)
            .List(null, null, null, null, null, order.OrderNo);
        var json = JsonSerializer.Serialize(Data(logs), new JsonSerializerOptions
        {
            Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        });
        Assert.Contains("\"total\":1", json);
        Assert.Contains("Xóa hoàn toàn đơn " + order.OrderNo, json);
    }

    [Fact]
    public async Task Purge_cancelled_order_from_closed_shift_needs_owner_and_ack_and_hides_refund_voucher()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserOfAsync(store);
        var p = (await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 50, 4000, 10000)).Id;
        var shiftId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosCashierShifts.Add(new PosCashierShift
            {
                Id = shiftId, StoreId = store, OpenedAt = DateTime.UtcNow.AddHours(-2), OpenedByUserId = user,
                OpenedByName = "Thu ngân A", OpeningCash = 0, Status = "Open", IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var order = await SellAsync(store, (p, 1, 10000, null));
        await using (var db = Fx.NewDb())
            await db.PosCashierShifts.Where(s => s.Id == shiftId).ExecuteUpdateAsync(s => s
                .SetProperty(x => x.ClosedAt, DateTime.UtcNow).SetProperty(x => x.Status, "Closed")
                .SetProperty(x => x.ExpectedCash, 10000m).SetProperty(x => x.CountedCash, 10000m)
                .SetProperty(x => x.Difference, 0m));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).CancelSale(order.Id)));
        // Hủy đơn của ca đã chốt: phiếu thu giữ nguyên + phiếu chi «Hoàn tiền hủy đơn».
        Assert.Equal(0m, await CashBalanceAsync(store));
        await using (var db = Fx.NewDb())
            Assert.True(await db.CashTransactions.AnyAsync(c => c.StoreId == store && c.Type == CashTransactionType.Expense));

        var preview = await PreviewAsync(store, order.Id);
        Assert.True(preview.CanPurge);
        Assert.True(preview.RequiresOwner);
        var shift = Assert.Single(preview.ClosedShifts);
        Assert.Equal(shiftId, shift.Id);
        Assert.Equal(-10000m, shift.AmountDelta);
        Assert.Contains(preview.Documents, d => d.Type == "cash_in" && d.InClosedShift);
        Assert.Contains(preview.Documents, d => d.Type == "cash_out");

        Assert.Equal(403, await PurgeStatusAsync(store, order.Id, preview.CheckCount, ack: true, role: "Manager"));
        Assert.Equal(400, await PurgeStatusAsync(store, order.Id, preview.CheckCount, ack: false, role: "Admin"));
        await using (var db = Fx.NewDb())
            Assert.True(await db.PosSaleOrders.AnyAsync(o => o.Id == order.Id)); // bị từ chối → không đổi gì

        Assert.Null(await PurgeAsync(store, order.Id, preview.CheckCount, ack: true));
        await AssertGoneAsync(store, order.Id);
        Assert.Equal(0m, await CashBalanceAsync(store));
        await using (var db = Fx.NewDb())
        {
            Assert.False(await db.CashTransactions.AnyAsync(c => c.StoreId == store)); // cả phiếu chi hoàn tiền
            var s = await db.PosCashierShifts.FirstAsync(x => x.Id == shiftId);
            Assert.Equal(0m, s.ExpectedCash);
            Assert.Equal(10000m, s.Difference);
            Assert.Equal(0m, (await PosShiftCashHelper.ComputeAsync(db, s, null)).ExpectedCash);
        }
        Assert.Equal(50m, await OnHandAsync(p));
    }

    [Fact]
    public async Task Purge_order_with_partial_return_restores_remaining_stock_and_hides_return()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 10, 4000, 10000)).Id;
        var order = await SellAsync(store, (p, 3, 10000, null));
        Assert.Null(Error(await ReturnAsync(store, order.Id, (p, 1))));
        Assert.Equal(8m, await OnHandAsync(p));
        Assert.Equal(20000m, await CashBalanceAsync(store));

        var preview = await PreviewAsync(store, order.Id);
        Assert.Equal("Partial", preview.ReturnStatus);
        Assert.Contains(preview.Documents, d => d.Type == "return");
        Assert.Contains(preview.Effects.Stock, s => s.ProductId == p && s.Qty == 2);

        Assert.Null(await PurgeAsync(store, order.Id, preview.CheckCount));
        Assert.Equal(10m, await OnHandAsync(p));
        Assert.Equal(0m, await CashBalanceAsync(store));
        await AssertGoneAsync(store, order.Id);
    }

    [Fact]
    public async Task Purge_order_with_debt_points_and_voucher_restores_customer()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Rượu", PosProductType.Goods, 20, 50000, 100000)).Id;
        var customer = Guid.NewGuid();
        Guid voucherId;
        await using (var db = Fx.NewDb())
        {
            db.PosCustomers.Add(new PosCustomer
            {
                Id = customer, StoreId = store, CustomerCode = "KH" + customer.ToString("N")[..6], Name = "Chị Lan",
                PointBalance = 50, CurrentDebt = 7000, TotalPurchase = 300000, IsActive = true,
            });
            var v = new PosVoucher
            {
                Id = Guid.NewGuid(), StoreId = store, Code = "GIAM5", DiscountType = PosVoucherDiscountType.Fixed,
                DiscountValue = 5000, MaxUses = 10, IsActive = true,
            };
            db.PosVouchers.Add(v);
            await db.SaveChangesAsync();
            voucherId = v.Id;
        }
        PosSalesController.SaleOrderDto order;
        await using (var db = Fx.NewDb())
            order = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(p, 1, null, 100000, null)],
                0, 50000, "Tiền mặt", null, customer, null, VoucherCode: "GIAM5", PointsToRedeem: 10)));
        async Task<PosCustomer> Cust()
        {
            await using var db = Fx.NewDb();
            return await db.PosCustomers.FirstAsync(c => c.Id == customer);
        }
        var after = await Cust();
        Assert.True(after.CurrentDebt > 7000);
        Assert.NotEqual(50m, after.PointBalance);
        await using (var db = Fx.NewDb())
            Assert.Equal(1, (await db.PosVouchers.FirstAsync(v => v.Id == voucherId)).UsedCount);

        var preview = await PreviewAsync(store, order.Id);
        Assert.True(preview.CanPurge);
        Assert.Contains(preview.Documents, d => d.Type == "points");
        Assert.Contains(preview.Documents, d => d.Type == "debt_ledger");
        Assert.True(preview.Effects.DebtDelta < 0);

        Assert.Null(await PurgeAsync(store, order.Id, preview.CheckCount));
        var c = await Cust();
        Assert.Equal(7000m, c.CurrentDebt);
        Assert.Equal(50m, c.PointBalance);
        Assert.Equal(300000m, c.TotalPurchase);
        await using (var db = Fx.NewDb())
        {
            Assert.Equal(0, (await db.PosVouchers.FirstAsync(v => v.Id == voucherId)).UsedCount);
            Assert.False(await db.PosDebtLedgerEntries.AnyAsync(e => e.PartyType == "customer" && e.PartyId == customer));
        }
        Assert.Equal(20m, await OnHandAsync(p));
        await AssertGoneAsync(store, order.Id);
    }

    [Fact]
    public async Task Issued_einvoice_blocks_purge()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 10, 4000, 10000)).Id;
        var order = await SellAsync(store, (p, 1, 10000, null));
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == order.Id).ExecuteUpdateAsync(s => s
                .SetProperty(o => o.EInvoiceStatus, "Issued").SetProperty(o => o.EInvoiceNo, "0000123"));

        var preview = await PreviewAsync(store, order.Id);
        Assert.False(preview.CanPurge);
        Assert.Contains(preview.Blockers, b => b.Contains("hóa đơn điện tử"));
        Assert.Equal(400, await PurgeStatusAsync(store, order.Id, preview.CheckCount, ack: true, role: "Admin"));
        Assert.Equal(9m, await OnHandAsync(p));
        await using var check = Fx.NewDb();
        Assert.True(await check.PosSaleOrders.AnyAsync(o => o.Id == order.Id));
    }

    [Fact]
    public async Task Changed_document_count_returns_conflict()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Cơm", PosProductType.Goods, 10, 4000, 10000)).Id;
        var order = await SellAsync(store, (p, 1, 10000, null));
        var preview = await PreviewAsync(store, order.Id);
        // Có thêm phiếu trả sau lúc xem trước.
        Assert.Null(Error(await ReturnAsync(store, order.Id, (p, 1))));
        Assert.Equal(409, await PurgeStatusAsync(store, order.Id, preview.CheckCount, ack: true, role: "Admin"));
        await using var check = Fx.NewDb();
        Assert.True(await check.PosSaleOrders.AnyAsync(o => o.Id == order.Id));
    }

    [Fact]
    public async Task Purge_draft_releases_reserved_stock()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Phở", PosProductType.Goods, 10, 4000, 30000)).Id;
        PosSalesController.SaleOrderDto draft;
        await using (var db = Fx.NewDb())
            draft = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(p, 2, null, 30000, null)],
                0, 0, "Tiền mặt", null, null, null, Complete: false)));
        async Task<decimal> Reserved()
        {
            await using var db = Fx.NewDb();
            return (await db.PosProducts.FirstAsync(x => x.Id == p)).ReservedQty;
        }
        Assert.Equal(2m, await Reserved());

        var preview = await PreviewAsync(store, draft.Id);
        Assert.Equal("Draft", preview.Status);
        Assert.True(preview.CanPurge);
        Assert.False(preview.RequiresOwner);

        Assert.Null(await PurgeAsync(store, draft.Id, preview.CheckCount));
        Assert.Equal(0m, await Reserved());
        Assert.Equal(10m, await OnHandAsync(p));
        await using var db2 = Fx.NewDb();
        Assert.False(await db2.PosSaleOrders.AnyAsync(o => o.Id == draft.Id));
        Assert.False(await db2.PosSaleOrderLines.AnyAsync(l => l.SaleOrderId == draft.Id));
        Assert.True(await db2.AuditLogs.AnyAsync(a => a.StoreId == store && a.EntityId == draft.Id.ToString()
            && a.Details!.Contains("\"kind\":\"purge\"")));
    }
    async Task<string> CashCodeOfAsync(Guid orderId)
    {
        await using var db = Fx.NewDb();
        var sale = $"{PosFinanceSyncHelper.SaleMarker}{orderId}";
        return await db.CashTransactions.IgnoreQueryFilters()
            .Where(c => c.InternalNote != null && c.InternalNote.StartsWith(sale))
            .Select(c => c.TransactionCode).FirstAsync();
    }

    [Fact]
    public async Task Cash_codes_after_purge_never_reuse_or_collide()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 50, 4000, 10000)).Id;
        var o1 = await SellAsync(store, (p, 1, 10000, null));
        var o2 = await SellAsync(store, (p, 1, 10000, null));
        var o3 = await SellAsync(store, (p, 1, 10000, null));
        var c3 = await CashCodeOfAsync(o3.Id);
        Assert.EndsWith("-0003", c3);
        var prefix = c3[..c3.LastIndexOf('-')];

        // Xóa phiếu cuối: đơn mới KHÔNG lấy lại mã của phiếu đã xóa (đếm phiếu cũ sẽ ra lại «-0003»).
        Assert.Null(await PurgeAsync(store, o3.Id, (await PreviewAsync(store, o3.Id)).CheckCount));
        var o4 = await SellAsync(store, (p, 1, 10000, null));
        Assert.Equal($"{prefix}-0004", await CashCodeOfAsync(o4.Id));

        // Xóa phiếu giữa ngày: mã kế tiếp không trùng phiếu còn hiệu lực (đếm phiếu cũ ra «-0003» rồi trùng / lỗi).
        Assert.Null(await PurgeAsync(store, o2.Id, (await PreviewAsync(store, o2.Id)).CheckCount));
        await using var db = Fx.NewDb();
        Assert.Equal($"{prefix}-0005", await CashTransactionCodeHelper.NextAsync(db, store, prefix));
        var active = await db.CashTransactions.Where(c => c.StoreId == store).Select(c => c.TransactionCode).ToListAsync();
        Assert.Equal(active.Count, active.Distinct().Count());
        Assert.Contains(await CashCodeOfAsync(o1.Id), active);
    }
}
