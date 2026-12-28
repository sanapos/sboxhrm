using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Rà SBOX POS trên T2 (13/12/2026) — ca thu ngân + báo cáo: ngày phiếu COD, BOSS «Tiền hôm nay», tổng kết ca,
/// sổ quỹ theo giờ cắt ngày, bản tin sáng, drill «Tiền mặt».</summary>
[Collection("pos-pg")]
public class PosT2AuditCaTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Me = "test@sbox.vn"; // email của PosPgFixture.As

    static object? P(object o, string name) => o.GetType().GetProperty(name)?.GetValue(o);
    static decimal N(object o, string name) => Convert.ToDecimal(P(o, name) ?? 0m);
    static List<object> L(object o, string name) => ((System.Collections.IEnumerable)P(o, name)!).Cast<object>().ToList();
    static DateTime VnToday => VnTimeHelper.NowVn().Date;

    async Task<Guid> UserOfAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    async Task AddCashAsync(Guid store, CashTransactionType type, decimal amount, DateTime transactionDateVn,
        string category, string? note = null)
    {
        var user = await UserOfAsync(store);
        await using var db = Fx.NewDb();
        var cat = new TransactionCategory { Id = Guid.NewGuid(), StoreId = store, Name = category, Type = type, IsActive = true };
        db.TransactionCategories.Add(cat);
        db.CashTransactions.Add(new CashTransaction
        {
            Id = Guid.NewGuid(), TransactionCode = "T" + Guid.NewGuid().ToString("N")[..8], Type = type, CategoryId = cat.Id,
            Amount = amount, TransactionDate = transactionDateVn, Description = category, PaymentMethod = PaymentMethodType.Cash,
            Status = CashTransactionStatus.Completed, IsPaid = true, CreatedByUserId = user, StoreId = store,
            InternalNote = note, IsActive = true, CreatedAt = DateTime.UtcNow,
        });
        await db.SaveChangesAsync();
    }

    // ── B4: đơn online COD giao nội bộ — phiếu thu ngày thu tiền, không phải ngày xác nhận ────────────

    [Fact]
    public async Task B4_Cod_giao_noi_bo_phieu_thu_ghi_ngay_thu_tien()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 50, 4000, 10000)).Id;
        Guid id;
        await using (var db = Fx.NewDb())
            id = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(p, 2, null, 10000, null)], 0, 0, "Tiền mặt", null, null, null,
                Complete: false, ClientRequestId: "req-t2-cod-date-01"))).Id;
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == id).ExecuteUpdateAsync(s => s
                .SetProperty(o => o.SalesChannel, PosOnlineOrderHelper.QrOnlineChannel)
                .SetProperty(o => o.IsDelivery, true)
                .SetProperty(o => o.DeliveryCarrierCode, PosOnlineOrderHelper.InternalCarrierCode));
        // Xác nhận đơn (tự hoàn tất COD chưa thu) — rồi giả lập xác nhận từ 3 ngày trước.
        await using (var db = Fx.NewDb())
        {
            var order = await db.PosSaleOrders.AsTracking().Include(o => o.Lines).FirstAsync(o => o.Id == id);
            Assert.Equal((true, (string?)null),
                await PosOnlineOrderHelper.TryCompleteAsCodAsync(db, store, order, Me, collected: false));
        }
        var confirmedAt = DateTime.UtcNow.AddDays(-3);
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == id).ExecuteUpdateAsync(s => s.SetProperty(o => o.SaleDate, confirmedAt));

        // Hôm nay người giao của quán giao xong, cầm tiền.
        await using (var db = Fx.NewDb())
        {
            var order = await db.PosSaleOrders.AsTracking().FirstAsync(o => o.Id == id);
            await PosOnlineOrderHelper.CollectCodOnDeliveredAsync(db, store, order, Me);
            await db.SaveChangesAsync();
        }

        await using var check = Fx.NewDb();
        var cash = await check.CashTransactions.SingleAsync(c => c.StoreId == store && c.InternalNote != null
            && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker + id));
        Assert.Equal(20000m, cash.Amount);
        // Trước đây = ngày xác nhận (3 ngày trước) → sổ quỹ / báo cáo ngày sai ngày.
        Assert.Equal(VnToday, cash.TransactionDate.Date);
        Assert.True(cash.PaidDate > DateTime.UtcNow.AddMinutes(-5));
        // Ngày bán của đơn giữ nguyên.
        Assert.Equal(confirmedAt.Date, (await OrderAsync(id)).SaleDate!.Value.Date);
    }

    // ── B6: BOSS «Tiền hôm nay» — thu và chi cùng quy tắc (mọi phiếu) ─────────────────────────

    [Fact]
    public async Task B6_Boss_tien_hom_nay_thu_tinh_moi_phieu_nhu_chi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 50, 4000, 20000)).Id;
        await SellAsync(store, (p, 1, 20000, null));
        var nowVn = VnTimeHelper.NowVn();
        await AddCashAsync(store, CashTransactionType.Income, 5000, nowVn, "Thu nợ khách",
            $"{PosFinanceSyncHelper.CustomerPaymentMarker}{Guid.NewGuid()}");
        await AddCashAsync(store, CashTransactionType.Expense, 3000, nowVn, "Mua đá");

        await using var db = Fx.NewDb();
        var d = Data(await Reports(db, store).GetBossDashboard(default));
        var today = P(d, "today")!;
        // Trước đây «Đã thu» chỉ phiếu bán hàng (20.000) mà «Đã chi» mọi phiếu → thu − chi tiền mặt 17.000 ≠ két 22.000.
        Assert.Equal(25000m, N(today, "collected"));
        Assert.Equal(25000m, N(today, "collectedCash"));
        Assert.Equal(20000m, N(today, "saleCollected"));
        Assert.Equal(3000m, N(today, "expenseCash"));
        // «Phương thức thanh toán» vẫn là tiền bán hàng.
        Assert.Equal(20000m, L(d, "byPayment").Sum(x => N(x, "total")));
    }

    [Fact]
    public async Task Boss_vua_co_don_moi_thi_tinh_lai_ngay_khong_lay_so_luu_tam_30_giay()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 50, 4000, 20000)).Id;
        using var cache = new MemoryCache(new MemoryCacheOptions { SizeLimit = 100 });
        await using var services = new ServiceCollection().AddSingleton<IMemoryCache>(cache).BuildServiceProvider();
        async Task<decimal> Orders(bool fresh)
        {
            await using var db = Fx.NewDb();
            var reports = Reports(db, store);
            reports.HttpContext.RequestServices = services;
            return N(P(Data(await reports.GetBossDashboard(default, fresh)), "today")!, "orderCount");
        }

        await SellAsync(store, (p, 1, 20000, null));
        Assert.Equal(1m, await Orders(fresh: false));

        // Tin «Đơn … 20.000đ» vừa hiện, app xin số vừa tính: phải thấy đơn thứ hai dù số cũ còn trong bộ nhớ đệm.
        await SellAsync(store, (p, 1, 20000, null));
        Assert.Equal(2m, await Orders(fresh: true));
        // Máy khác tự tải theo nhịp mỗi phút dùng lại số vừa tính, không quay về số cũ.
        Assert.Equal(2m, await Orders(fresh: false));
    }

    // ── B5: tổng kết ca — đơn ghi nợ do người khác tạo mà thu ngân chốt, đơn trả hết bằng cọc ─────────────

    [Fact]
    public async Task B5_Tong_ket_ca_gom_don_ghi_no_nguoi_khac_tao_va_don_tra_bang_coc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserOfAsync(store);
        var shiftId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosCashierShifts.Add(new PosCashierShift
            {
                Id = shiftId, StoreId = store, OpenedAt = DateTime.UtcNow.AddMinutes(-30), OpenedByUserId = user,
                OpenedByName = Me, OpeningCash = 0, Status = "Open", IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var p = (await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 50, 4000, 20000)).Id;
        await SellAsync(store, (p, 1, 20000, null)); // đơn tiền mặt thường

        var debtOrder = Guid.NewGuid();
        var depositOrder = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            // Phục vụ tạo đơn, thu ngân (người mở ca) chốt ghi nợ toàn bộ — không phiếu thu.
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = debtOrder, StoreId = store, OrderNo = "HD-NO-" + debtOrder.ToString("N")[..4],
                Status = PosSaleOrderStatus.Completed, SubTotal = 50000, Total = 50000, PaidAmount = 0,
                SaleDate = DateTime.UtcNow.AddMinutes(-10), CreatedAt = DateTime.UtcNow.AddMinutes(-20),
                CreatedBy = "phucvu@sbox.vn", UpdatedBy = Me, IsActive = true,
            });
            // Đơn trả hết bằng cọc đặt bàn (cọc thu lúc đặt) — không phiếu thu bán hàng.
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = depositOrder, StoreId = store, OrderNo = "HD-COC-" + depositOrder.ToString("N")[..4],
                Status = PosSaleOrderStatus.Completed, SubTotal = 80000, Total = 80000, PaidAmount = 80000,
                SaleDate = DateTime.UtcNow.AddMinutes(-5), CreatedAt = DateTime.UtcNow.AddMinutes(-15),
                CreatedBy = Me, UpdatedBy = Me, IsActive = true,
            });
            var area = new PosServiceArea { Id = Guid.NewGuid(), StoreId = store, Name = "Tầng 1", IsActive = true };
            var res = new PosServiceResource { Id = Guid.NewGuid(), StoreId = store, AreaId = area.Id, Code = "B01", Name = "Bàn 1", IsActive = true };
            db.PosServiceAreas.Add(area);
            db.PosServiceResources.Add(res);
            db.PosResourceReservations.Add(new PosResourceReservation
            {
                Id = Guid.NewGuid(), StoreId = store, ResourceId = res.Id, CustomerName = "Khách cọc",
                ReservedAt = DateTime.UtcNow.AddHours(-2), Status = PosResourceReservationStatus.Seated,
                DepositAmount = 80000, DepositPaid = 80000, DepositStatus = PosReservationDepositStatus.Applied,
                DepositAppliedOrderId = depositOrder, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using var rdb = Fx.NewDb();
        var sum = Data(await Reports(rdb, store).GetCashierShiftSummary(shiftId));
        // Trước đây chỉ 1 đơn (20.000): thiếu đơn ghi nợ do phục vụ tạo và đơn trả bằng cọc.
        Assert.Equal(3m, N(sum, "orderCount"));
        Assert.Equal(150000m, N(sum, "revenue"));
        Assert.Equal(20000m, N(sum, "saleCash"));
    }

    // ── B7: sổ quỹ / chi phí nhóm theo ngày kinh doanh (giờ cắt ngày) ─────────────────────────

    [Fact]
    public async Task B7_So_quy_va_chi_phi_theo_ngay_kinh_doanh()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var d = VnToday.AddDays(-3);
        // 02:00 ngày D (giờ VN), cắt ngày 6 giờ → thuộc ngày kinh doanh D-1.
        await AddCashAsync(store, CashTransactionType.Income, 7000, d.AddHours(2), "Thu khác");
        await AddCashAsync(store, CashTransactionType.Expense, 4000, d.AddHours(3), "Mua đá");

        await using var db = Fx.NewDb();
        var cb = Data(await Reports(db, store).GetCashbookSummary(d.AddDays(-2), d, dayStartHour: 6));
        var day = Assert.Single(L(cb, "byDay"));
        Assert.Equal(d.AddDays(-1), (DateTime)P(day, "date")!);
        Assert.Equal(7000m, N(day, "income"));
        Assert.Equal(4000m, N(day, "expense"));

        var ex = Data(await Reports(db, store).GetExpenseSummary(d.AddDays(-2), d, dayStartHour: 6));
        var exDay = Assert.Single(L(ex, "byDay"));
        Assert.Equal(d.AddDays(-1), (DateTime)P(exDay, "date")!);
        Assert.Equal(4000m, N(exDay, "total"));
    }

    // ── B9: bản tin sáng theo giờ cắt ngày + nợ mới gồm VAT ─────────────────────────

    [Fact]
    public async Task B9_Ban_tin_sang_theo_gio_cat_ngay_va_no_gom_vat()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var d = VnToday.AddDays(-1);
        PosSaleOrder Order(DateTime vn, decimal total, decimal vat, decimal paid) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, OrderNo = "HD" + Guid.NewGuid().ToString("N")[..6],
            Status = PosSaleOrderStatus.Completed, SubTotal = total, Total = total, VatAmount = vat, PaidAmount = paid,
            SaleDate = VnTimeHelper.VnLocalToUtcWall(vn), IsActive = true,
        };
        await using (var db = Fx.NewDb())
        {
            db.PosStoreSellSettings.Add(new PosStoreSellSettings
                { Id = Guid.NewGuid(), StoreId = store, ReportDayStartHour = 6, IsActive = true });
            db.PosSaleOrders.AddRange(
                Order(d.AddHours(10), 100000, 10000, 100000), // ngày D, còn nợ VAT 10.000
                Order(d.AddHours(3), 50000, 0, 50000),        // 03:00 ngày D → ngày kinh doanh D-1
                Order(d.AddDays(1).AddHours(2), 30000, 0, 30000)); // 02:00 ngày D+1 → vẫn ngày kinh doanh D
            await db.SaveChangesAsync();
        }

        await using var rdb = Fx.NewDb();
        var s = await AiMorningBriefCollector.SalesAsync(rdb, store, d, default);
        Assert.Equal(2, s.Orders);
        Assert.Equal(130000m, s.Revenue);
        var debt = await AiMorningBriefCollector.DebtAsync(rdb, store, d, default);
        // Trước đây Total − PaidAmount = 0 → không thấy 10.000 VAT khách còn nợ.
        Assert.Equal(10000m, debt.NewDebt);
        Assert.Equal(1, debt.NewDebtOrders);
    }

    // ── B10: drill «Tiền mặt» gồm đơn đã hủy (ngày sau) còn phiếu thu ─────────────────────────

    [Fact]
    public async Task B10_Drill_tien_mat_gom_don_huy_ngay_sau_con_phieu_thu()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = (await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 50, 4000, 10000)).Id;
        var keep = await SellAsync(store, (p, 1, 10000, null));
        var laterCancelled = await SellAsync(store, (p, 2, 10000, null));
        var sameDayCancelled = await SellAsync(store, (p, 3, 10000, null));
        // Hủy ở ngày sau: phiếu thu gốc giữ hiệu lực (tiền đã vào két ngày bán) — chỉ đổi trạng thái đơn.
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == laterCancelled.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(o => o.Status, PosSaleOrderStatus.Cancelled));
        // Hủy cùng ngày: phiếu thu bị hủy theo → không thuộc «Tiền mặt».
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).CancelSale(sameDayCancelled.Id)));

        await using var rdb = Fx.NewDb();
        var r = Data(await Reports(rdb, store).GetSalesOrders(VnToday, VnToday, paymentMethod: "Tiền mặt"));
        var ids = L(r, "items").Select(x => (Guid)P(x, "Id")!).ToHashSet();
        Assert.Equal(2m, N(r, "total"));
        Assert.Contains(keep.Id, ids);
        Assert.Contains(laterCancelled.Id, ids);
        Assert.DoesNotContain(sameDayCancelled.Id, ids);

        // Danh sách không lọc PTTT vẫn chỉ đơn hoàn thành.
        var all = Data(await Reports(rdb, store).GetSalesOrders(VnToday, VnToday));
        Assert.Equal(1m, N(all, "total"));
    }
}
