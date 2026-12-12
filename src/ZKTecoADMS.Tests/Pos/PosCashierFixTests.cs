using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà soát thu ngân 12/12/2026: hủy phiếu trả của ngày đã chốt, hủy đơn có cọc đặt chỗ, trả bill bàn không xóa lịch
/// đặt bàn tối nay, gia hạn khóa đơn đã hết hạn.
/// </summary>
[Collection("pos-pg")]
public class PosCashierFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    async Task<(Guid OrderId, string ReturnNo, string Marker)> SellAndReturnOneAsync(Guid store)
    {
        var p = await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 10, 40000, 100000);
        var order = await SellAsync(store, (p.Id, 2, 100000, null));
        Assert.Null(Error(await ReturnAsync(store, order.Id, (p.Id, 1))));
        string returnNo;
        await using (var db = Fx.NewDb())
            returnNo = Data(await Sales(db, store).GetReturns(order.Id)).Single().ReturnNo;
        return (order.Id, returnNo, $"{PosFinanceSyncHelper.CustomerReturnMarker}{order.Id}|{returnNo}");
    }

    [Fact]
    public async Task Huy_phieu_tra_cua_ngay_da_chot_giu_phieu_chi_va_lap_phieu_thu_lai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var (orderId, returnNo, marker) = await SellAndReturnOneAsync(store);
        // Phiếu chi hoàn tiền thuộc hôm qua (ngày đã chốt).
        await using (var db = Fx.NewDb())
            Assert.Equal(1, await db.CashTransactions
                .Where(c => c.StoreId == store && c.InternalNote == marker)
                .ExecuteUpdateAsync(s => s.SetProperty(c => c.TransactionDate, c => c.TransactionDate.AddDays(-1))));

        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).CancelReturn(orderId, new PosSalesController.CancelSaleReturnDto(returnNo)));

        await using (var db = Fx.NewDb())
        {
            var rows = await db.CashTransactions.AsNoTracking()
                .Where(c => c.StoreId == store && c.InternalNote != null && c.InternalNote.StartsWith(marker))
                .ToListAsync();
            var chi = Assert.Single(rows, c => c.Type == CashTransactionType.Expense);
            Assert.True(chi.IsActive); // số của ngày đã chốt không đổi
            var thu = Assert.Single(rows, c => c.Type == CashTransactionType.Income);
            Assert.True(thu.IsActive); // ca hôm nay nhận lại tiền khách có phiếu thu
            Assert.Equal(chi.Amount, thu.Amount);
        }
        Assert.Equal(200000m, (await OrderAsync(orderId)).Total);
    }

    [Fact]
    public async Task Huy_phieu_tra_trong_ngay_van_huy_phieu_chi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var (orderId, returnNo, marker) = await SellAndReturnOneAsync(store);
        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).CancelReturn(orderId, new PosSalesController.CancelSaleReturnDto(returnNo)));

        await using var check = Fx.NewDb();
        var rows = await check.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == store && c.InternalNote != null && c.InternalNote.StartsWith(marker))
            .ToListAsync();
        var chi = Assert.Single(rows);
        Assert.Equal(CashTransactionType.Expense, chi.Type);
        Assert.False(chi.IsActive);
    }

    [Fact]
    public async Task Huy_don_co_coc_dat_cho_hoan_ca_coc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 10, 100000, 300000);
        var order = await SellAsync(store, (p.Id, 1, 300000, null));
        var bookingId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            var area = new PosServiceArea { Id = Guid.NewGuid(), StoreId = store, Name = "Tầng 1", IsActive = true };
            var res = new PosServiceResource { Id = Guid.NewGuid(), StoreId = store, AreaId = area.Id, Code = "B01", Name = "Bàn 1", IsActive = true };
            db.PosServiceAreas.Add(area);
            db.PosServiceResources.Add(res);
            db.PosResourceReservations.Add(new PosResourceReservation
            {
                Id = bookingId, StoreId = store, ResourceId = res.Id, CustomerName = "Khách cọc",
                ReservedAt = DateTime.UtcNow.AddHours(-2), Status = PosResourceReservationStatus.Seated,
                DepositAmount = 100000, DepositPaid = 100000, DepositStatus = PosReservationDepositStatus.Applied,
                DepositAppliedOrderId = order.Id, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).CancelSale(order.Id, new PosSalesController.CancelSaleDto("Khách đổi ý")));

        await using var check = Fx.NewDb();
        Assert.Equal(PosReservationDepositStatus.Refunded,
            (await check.PosResourceReservations.AsNoTracking().SingleAsync(r => r.Id == bookingId)).DepositStatus);
        var refund = await check.CashTransactions.AsNoTracking().SingleAsync(c => c.StoreId == store
            && c.InternalNote == $"{PosFinanceSyncHelper.ReservationDepositRefundMarker}{bookingId}");
        Assert.Equal(100000m, refund.Amount);
        Assert.Equal(CashTransactionType.Expense, refund.Type);
    }

    [Fact]
    public async Task Tra_bill_ban_khong_xoa_lich_dat_ban_toi_nay()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Cơm", PosProductType.Goods, 20, 20000, 50000);
        Guid table, tonight = Guid.NewGuid(), arrivingNow = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            var area = new PosServiceArea { Id = Guid.NewGuid(), StoreId = store, Name = "Tầng 1", IsActive = true };
            var res = new PosServiceResource { Id = Guid.NewGuid(), StoreId = store, AreaId = area.Id, Code = "B05", Name = "Bàn 5", IsActive = true };
            db.PosServiceAreas.Add(area);
            db.PosServiceResources.Add(res);
            // Đặt bàn thường: ReservedAt = lúc bấm đặt (sáng nay), ReservedUntil = giờ khách đến.
            db.PosResourceReservations.Add(new PosResourceReservation
            {
                Id = tonight, StoreId = store, ResourceId = res.Id, CustomerName = "Tối nay",
                ReservedAt = DateTime.UtcNow.AddHours(-4), ReservedUntil = DateTime.UtcNow.AddHours(6),
                Status = PosResourceReservationStatus.Booked, IsActive = true,
                DepositAmount = 200000, DepositPaid = 200000, DepositStatus = PosReservationDepositStatus.Held,
            });
            db.PosResourceReservations.Add(new PosResourceReservation
            {
                Id = arrivingNow, StoreId = store, ResourceId = res.Id, CustomerName = "Sắp đến",
                ReservedAt = DateTime.UtcNow.AddHours(-1), ReservedUntil = DateTime.UtcNow.AddMinutes(10),
                Status = PosResourceReservationStatus.Booked, IsActive = true,
            });
            await db.SaveChangesAsync();
            table = res.Id;
        }

        Guid orderId;
        await using (var db = Fx.NewDb())
            orderId = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(p.Id, 2, null, 50000, null)], 0, 0, "Tiền mặt",
                null, null, null, Complete: false, ServiceResourceId: table, ClientRequestId: "req-table-booking-1"))).Id;
        // Trả bill bàn lúc này (luồng màn bán: lưu đơn bàn + hoàn tất).
        await using (var db = Fx.NewDb())
            Assert.Equal("Completed", Data(await Sales(db, store).UpdateSale(orderId, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(p.Id, 2, null, 50000, null)], 0, 100000, "Tiền mặt",
                null, null, null, Complete: true))).Status);

        await using var check = Fx.NewDb();
        var kept = await check.PosResourceReservations.AsNoTracking().IgnoreQueryFilters().SingleAsync(r => r.Id == tonight);
        Assert.Null(kept.Deleted);
        Assert.Equal(PosResourceReservationStatus.Booked, kept.Status);
        var seated = await check.PosResourceReservations.AsNoTracking().IgnoreQueryFilters().SingleAsync(r => r.Id == arrivingNow);
        Assert.NotNull(seated.Deleted);
    }

    [Fact]
    public void Lich_dat_ban_den_han_tinh_theo_gio_khach_den()
    {
        var now = new DateTime(2026, 12, 12, 5, 0, 0, DateTimeKind.Utc);
        // Thường: đặt từ 3 tiếng trước, khách đến sau 6 tiếng → chưa tới.
        Assert.False(PosSalesController.IsReservationDueNow(now.AddHours(-3), now.AddHours(6), null, now));
        Assert.True(PosSalesController.IsReservationDueNow(now.AddHours(-3), now.AddMinutes(20), null, now));
        Assert.True(PosSalesController.IsReservationDueNow(now.AddMinutes(-5), null, null, now));
        // Có thời lượng: slot đang chạy / đã qua quá ân hạn / còn xa.
        Assert.True(PosSalesController.IsReservationDueNow(now.AddMinutes(-30), null, 60, now));
        Assert.False(PosSalesController.IsReservationDueNow(now.AddHours(-3), null, 60, now));
        Assert.False(PosSalesController.IsReservationDueNow(now.AddHours(2), null, 60, now));
    }

    [Fact]
    public async Task Gia_han_khoa_da_het_han_thi_giu_lai_khong_tra_409()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 20, 5000, 20000);
        await using (var db = Fx.NewDb())
        {
            db.PosStoreSellSettings.Add(new PosStoreSellSettings
                { Id = Guid.NewGuid(), StoreId = store, IsActive = true, EnableMultiDeviceDraftLock = true });
            await db.SaveChangesAsync();
        }
        Guid id;
        await using (var db = Fx.NewDb())
            id = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(p.Id, 1, null, 20000, null)], 0, 0, "Tiền mặt",
                null, null, null, Complete: false, ClientRequestId: "req-lock-expired-1"))).Id;
        // Khóa đã nhả / hết hạn (đơn mở lâu, máy khác vừa nhả…).
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == id).ExecuteUpdateAsync(s => s
                .SetProperty(o => o.LockedByUserId, (Guid?)null)
                .SetProperty(o => o.LockedByDeviceId, (string?)null)
                .SetProperty(o => o.LockExpiresAt, (DateTime?)null));

        await using (var db = Fx.NewDb())
        {
            var r = await Sales(db, store).HeartbeatDraftLock(id, new PosSalesController.DraftLockRequestDto("dev-A", "Máy A"));
            Assert.Null(Error(r));
        }
        await using var check = Fx.NewDb();
        var o = await check.PosSaleOrders.AsNoTracking().SingleAsync(x => x.Id == id);
        Assert.Equal("dev-A", o.LockedByDeviceId);
        Assert.True(o.LockExpiresAt > DateTime.UtcNow);
    }
}
