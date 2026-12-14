using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers;
using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Lỗi tìm ra khi rà SBOX POS trên Sunmi T2 (13/12/2026) — phần không cần CSDL.</summary>
public class PosT2AuditFixTests
{
    [Fact]
    public void Stamp_OfflineAt_lech_gio_lay_gio_may_chu_nhu_SaleDate()
    {
        var now = DateTime.UtcNow;

        // Đồng hồ máy chạy nhanh 1 giờ: SaleDate đã bỏ giờ máy (ResolveOfflineSaleAt null) → OfflineAt cũng phải bỏ,
        // không thì tiền rơi ra ngoài mọi ca.
        var fast = new PosSaleOrder();
        PosOfflineSaleRules.Stamp(fast, "OFF-1", now.AddHours(1), "a:dev");
        Assert.Null(PosOfflineSaleRules.ResolveOfflineSaleAt("OFF-1", now.AddHours(1), now, true));
        Assert.InRange(fast.OfflineAt!.Value, now.AddSeconds(-5), now.AddSeconds(5));

        var tooOld = new PosSaleOrder();
        PosOfflineSaleRules.Stamp(tooOld, "OFF-2", now.AddDays(-10), "a:dev");
        Assert.InRange(tooOld.OfflineAt!.Value, now.AddSeconds(-5), now.AddSeconds(5));

        // Giờ hợp lệ (bán lúc mất mạng 2 giờ trước) giữ nguyên — cùng giá trị với SaleDate.
        var ok = new PosSaleOrder();
        var at = now.AddHours(-2);
        PosOfflineSaleRules.Stamp(ok, "OFF-3", at, "a:dev");
        Assert.Equal(at, ok.OfflineAt);
        Assert.Equal(at, PosOfflineSaleRules.ResolveOfflineSaleAt("OFF-3", at, now, true));
    }
}

/// <summary>Lỗi tìm ra khi rà SBOX POS trên Sunmi T2 (13/12/2026) — phần cần Postgres.</summary>
[Collection("pos-pg")]
public class PosT2AuditPgTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    async Task<(Guid Store, Guid Order, Guid Product)> PaidOnlineOrderWithReturnAsync(string? deliveryStatus)
    {
        var store = await Fx.NewStoreAsync();
        var product = (await Fx.AddProductAsync(store, "Bánh", Domain.Enums.PosProductType.Goods, 10, 10000, 30000)).Id;
        var id = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = id, StoreId = store, OrderNo = "OL-" + id.ToString("N")[..6], Status = Domain.Enums.PosSaleOrderStatus.Completed,
            SubTotal = 90_000, Total = 90_000, PaidAmount = 90_000,
            SalesChannel = QrOnlineOrderStatuses.Channel, DeliveryStatus = deliveryStatus ?? QrOnlineOrderStatuses.Shipping,
        });
        // Khách trả 1 cái (thẻ kho «Trả hàng» gắn đơn).
        db.PosStockTransactions.Add(new PosStockTransaction
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = product, SaleOrderId = id, IsActive = true,
            TransactionType = Domain.Enums.PosStockTransactionType.Return, QtyChange = 1, QtyAfter = 11,
            Note = "Trả hàng TH0001",
        });
        await db.SaveChangesAsync();
        return (store, id, product);
    }

    static PosQrTableOrderController Online(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosQrTableOrderController(db, null!, null!, null!, null!, null!, null!, null!, null!, null!, null!), store);

    static async Task<decimal> OnHandAsync(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid product) =>
        (await db.PosProducts.AsNoTracking().SingleAsync(p => p.Id == product)).OnHandQty;

    [Fact]
    public async Task Huy_don_online_da_tra_hang_bi_chan_khong_cong_kho_lan_hai()
    {
        if (NoDb) return;
        var (store, id, product) = await PaidOnlineOrderWithReturnAsync(null);
        await using (var db = Fx.NewDb())
        {
            var r = await Online(db, store).SetOnlineOrderStatus(id,
                new PosQrTableOrderController.QrOnlineStatusDto { Status = QrOnlineOrderStatuses.Cancelled });
            var bad = Assert.IsType<Microsoft.AspNetCore.Mvc.BadRequestObjectResult>(r.Result);
            Assert.Contains("trả hàng", ((ZKTecoADMS.Application.Models.AppResponse<object>)bad.Value!).Message);
        }
        await using var check = Fx.NewDb();
        var o = await check.PosSaleOrders.AsNoTracking().SingleAsync(x => x.Id == id);
        Assert.Equal(Domain.Enums.PosSaleOrderStatus.Completed, o.Status);
        Assert.Equal(QrOnlineOrderStatuses.Shipping, o.DeliveryStatus);
        Assert.Equal(10, await OnHandAsync(check, product));
    }

    [Fact]
    public async Task Xoa_don_online_huy_giao_da_tra_hang_bi_chan()
    {
        if (NoDb) return;
        var (store, id, product) = await PaidOnlineOrderWithReturnAsync(QrOnlineOrderStatuses.Cancelled);
        await using (var db = Fx.NewDb())
            Assert.IsType<Microsoft.AspNetCore.Mvc.BadRequestObjectResult>(
                (await Online(db, store).DeleteCancelledOnlineOrder(id)).Result);
        await using var check = Fx.NewDb();
        Assert.Null((await check.PosSaleOrders.AsNoTracking().SingleAsync(x => x.Id == id)).Deleted);
        Assert.Equal(10, await OnHandAsync(check, product));
    }

    // ── B2: thu ngân khác hủy đơn khi ca người thu còn mở ──────────────────────────

    async Task<Guid> AddShiftAsync(Guid store, Guid user)
    {
        var s = new PosCashierShift
        {
            Id = Guid.NewGuid(), StoreId = store, OpenedAt = DateTime.UtcNow.AddMinutes(-30), OpenedByUserId = user,
            OpeningCash = 0, Status = "Open",
        };
        await using var db = Fx.NewDb();
        db.PosCashierShifts.Add(s);
        await db.SaveChangesAsync();
        return s.Id;
    }

    async Task<PosShiftCashHelper.Breakdown> ShiftAsync(Guid shiftId)
    {
        await using var db = Fx.NewDb();
        var s = await db.PosCashierShifts.FirstAsync(x => x.Id == shiftId);
        return await PosShiftCashHelper.ComputeAsync(db, s, null);
    }

    /// <summary>Đơn tiền mặt 10.000 do thu ngân X thu (ca X đang mở); trả về (store, đơn, ca X, người hủy).</summary>
    async Task<(Guid Store, Guid Order, Guid ShiftX, Guid Canceller)> SaleByOtherCashierAsync()
    {
        var store = await Fx.NewStoreAsync();
        await using (var db0 = Fx.NewDb())
        {
            var canceller = await db0.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
            var p = (await Fx.AddProductAsync(store, "Bánh", Domain.Enums.PosProductType.Goods, 50, 4000, 10000)).Id;
            var order = await SellAsync(store, (p, 1, 10000, null));
            var x = Guid.NewGuid();
            var email = $"x{x:N}@q.vn";
            db0.Users.Add(new ApplicationUser
            {
                Id = x, StoreId = store, UserName = email, NormalizedUserName = email.ToUpperInvariant(),
                Email = email, NormalizedEmail = email.ToUpperInvariant(), SecurityStamp = Guid.NewGuid().ToString(),
                FirstName = "Thu", LastName = "Ngân X",
            });
            await db0.SaveChangesAsync();
            var shiftX = await AddShiftAsync(store, x);
            await using var db = Fx.NewDb();
            await db.CashTransactions.Where(c => c.StoreId == store)
                .ExecuteUpdateAsync(u => u.SetProperty(c => c.CreatedByUserId, x));
            return (store, order.Id, shiftX, canceller);
        }
    }

    async Task<List<CashTransaction>> OrderCashAsync(Guid store, Guid orderId)
    {
        await using var db = Fx.NewDb();
        var sale = $"{PosFinanceSyncHelper.SaleMarker}{orderId}";
        var refund = $"{PosFinanceSyncHelper.CustomerReturnMarker}{orderId}";
        return await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == store && c.Deleted == null && c.InternalNote != null
                && (c.InternalNote.StartsWith(sale) || c.InternalNote.StartsWith(refund)))
            .ToListAsync();
    }

    [Fact]
    public async Task Thu_ngan_khac_dang_mo_ca_huy_don_thi_chi_hoan_tren_ca_minh_ca_nguoi_thu_giu_tien()
    {
        if (NoDb) return;
        var (store, order, shiftX, canceller) = await SaleByOtherCashierAsync();
        var shiftY = await AddShiftAsync(store, canceller);
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).CancelSale(order)));

        var cash = await OrderCashAsync(store, order);
        var receipt = Assert.Single(cash, c => c.Type == CashTransactionType.Income);
        Assert.True(receipt.IsActive && receipt.Status == CashTransactionStatus.Completed);
        var refund = Assert.Single(cash, c => c.Type == CashTransactionType.Expense);
        Assert.Equal(canceller, refund.CreatedByUserId);
        // Trước: phiếu thu bị hủy → ca X kỳ vọng 0 mà két còn 10.000 (thừa), ca Y trả khách 10.000 không phiếu (thiếu).
        Assert.Equal(10000m, (await ShiftAsync(shiftX)).ExpectedCash);
        Assert.Equal(-10000m, (await ShiftAsync(shiftY)).ExpectedCash);
    }

    [Fact]
    public async Task Nguoi_huy_khong_mo_ca_dung_chung_ket_thi_huy_phieu_thu_nhu_cu()
    {
        if (NoDb) return;
        var (store, order, shiftX, _) = await SaleByOtherCashierAsync();
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).CancelSale(order)));
        var cash = Assert.Single(await OrderCashAsync(store, order));
        Assert.False(cash.IsActive && cash.Status == CashTransactionStatus.Completed);
        Assert.Equal(0m, (await ShiftAsync(shiftX)).ExpectedCash);
    }

    // ── K2: hãng báo hoàn hàng cho đơn đã có trả hàng ───────────────────────────

    [Fact]
    public async Task Hang_bao_hoan_don_da_tra_hang_khong_tu_huy_khong_cong_kho_lan_hai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Áo", Domain.Enums.PosProductType.Goods, 10, 50000, 100000)).Id;
        var order = await SellAsync(store, (p, 2, 100000, null));
        await using (var db = Fx.NewDb())
        {
            await db.PosSaleOrders.Where(o => o.Id == order.Id).ExecuteUpdateAsync(u => u
                .SetProperty(o => o.IsDelivery, true)
                .SetProperty(o => o.DeliveryCarrierCode, "Internal")
                .SetProperty(o => o.DeliveryStatusCode, ZKTecoADMS.Api.Services.Shipping.ShipmentStatus.InTransit));
            // Khách đã trả 1 cái (kho 8 → 9).
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = p, SaleOrderId = order.Id, IsActive = true,
                TransactionType = PosStockTransactionType.Return, QtyChange = 1, QtyAfter = 9, Note = "Trả hàng TH0001",
            });
            await db.SaveChangesAsync();
            await db.PosProducts.Where(x => x.Id == p).ExecuteUpdateAsync(u => u.SetProperty(x => x.OnHandQty, 9));
        }
        await using (var db = Fx.NewDb())
        {
            var svc = new ZKTecoADMS.Api.Services.Shipping.PosShippingService(db, [],
                Microsoft.Extensions.Logging.Abstractions.NullLogger<ZKTecoADMS.Api.Services.Shipping.PosShippingService>.Instance);
            await svc.ApplyShipmentStatusAsync(order.Id, "Internal", ZKTecoADMS.Api.Services.Shipping.ShipmentStatus.Returned,
                "returned", null, "webhook", null, default);
            var (ok, _) = await svc.ConfirmReturnReceivedAsync(store, order.Id, null, "a", default);
            Assert.False(ok);
        }
        await using var check = Fx.NewDb();
        // Trước: hoàn cả 2 cái → kho 11 (cộng lần hai cái đã trả), đơn Hủy, hoàn tiền cả đơn.
        Assert.Equal(9, (await check.PosProducts.AsNoTracking().SingleAsync(x => x.Id == p)).OnHandQty);
        Assert.Equal(PosSaleOrderStatus.Completed,
            (await check.PosSaleOrders.AsNoTracking().SingleAsync(o => o.Id == order.Id)).Status);
    }

    // ── K3: xuất kho theo báo giá ───────────────────────────────────────────────

    sealed class QuoteEnv : Microsoft.AspNetCore.Hosting.IWebHostEnvironment
    {
        public string WebRootPath { get; set; } = AppContext.BaseDirectory;
        public Microsoft.Extensions.FileProviders.IFileProvider WebRootFileProvider { get; set; } =
            new Microsoft.Extensions.FileProviders.NullFileProvider();
        public string ApplicationName { get; set; } = "test";
        public Microsoft.Extensions.FileProviders.IFileProvider ContentRootFileProvider { get; set; } =
            new Microsoft.Extensions.FileProviders.NullFileProvider();
        public string ContentRootPath { get; set; } = AppContext.BaseDirectory;
        public string EnvironmentName { get; set; } = "Test";
    }

    [Fact]
    public async Task Xuat_kho_bao_gia_tru_theo_dvt_va_bam_hai_lan_chi_tru_mot_lan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Bia lon", PosProductType.Goods, 100, 10000, 15000)).Id;
        var quoteId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosProductUnits.Add(new PosProductUnit
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = p, UnitName = "Thùng", ConversionRate = 24,
                BasePrice = 340000, IsActive = true,
            });
            db.PosQuotes.Add(new PosQuote
            {
                Id = quoteId, StoreId = store, QuoteNo = "BG-T2-" + quoteId.ToString("N")[..6],
                Status = PosQuoteStatus.Accepted, CustomerName = "Anh Nam", SubTotal = 680000, Total = 680000,
                IsActive = true,
                Lines = [new PosQuoteLine
                {
                    Id = Guid.NewGuid(), StoreId = store, QuoteId = quoteId, ProductId = p, ProductName = "Bia lon",
                    UnitName = "Thùng", Qty = 2, UnitPrice = 340000, LineTotal = 680000, IsActive = true,
                }],
            });
            await db.SaveChangesAsync();
        }
        async Task<Microsoft.AspNetCore.Mvc.ActionResult<ZKTecoADMS.Application.Models.AppResponse<PosQuotesController.QuoteDocumentDto>>> Issue()
        {
            await using var db = Fx.NewDb();
            return await PosPgFixture.As(new PosQuotesController(db, new QuoteEnv()), store)
                .CreateStockIssue(quoteId, new PosQuotesController.CreateQuoteDocumentDto("StockIssue", null));
        }
        // Hai máy / bấm 2 lần cùng lúc.
        var results = await Task.WhenAll(Issue(), Issue());
        Assert.All(results, r => Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(r.Result));

        await using var check = Fx.NewDb();
        // Trước: trừ 2 (lon, bỏ ĐVT) × 2 lần = 4. Giờ: 2 thùng = 48 lon, một lần.
        Assert.Equal(52, (await check.PosProducts.AsNoTracking().SingleAsync(x => x.Id == p)).OnHandQty);
        Assert.Single(await check.PosStockIssues.AsNoTracking()
            .Where(i => i.QuoteId == quoteId && i.Deleted == null).ToListAsync());
        Assert.Equal(2, await check.PosQuoteDocuments.CountAsync(d => d.QuoteId == quoteId && d.Deleted == null));
    }
}
