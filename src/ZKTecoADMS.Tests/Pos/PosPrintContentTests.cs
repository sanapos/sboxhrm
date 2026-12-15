using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Rà nội dung phiếu in (15/12/2026): tổng kết ca thiếu ghi nợ, cuối ngày «Doanh thu» ôm giảm giá hàng đã trả.</summary>
[Collection("pos-pg")]
public class PosPrintContentTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Me = "test@sbox.vn"; // email của PosPgFixture.As

    static object? P(object o, string name) => o.GetType().GetProperty(name)?.GetValue(o);
    static decimal N(object o, string name) => Convert.ToDecimal(P(o, name) ?? 0m);
    static List<object> L(object o, string name) => ((System.Collections.IEnumerable)P(o, name)!).Cast<object>().ToList();
    static (DateTime, DateTime) Today() { var d = VnTimeHelper.NowVn().Date; return (d, d); }

    // ── Lỗi 2: tổng kết ca — «Thanh toán» có ghi nợ / trừ cọc, cộng ra phải thu ──

    [Fact]
    public async Task Tong_ket_ca_co_ghi_no_va_tru_coc_cong_ra_phai_thu()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid user;
        await using (var db = Fx.NewDb())
            user = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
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
        await SellAsync(store, (p, 1, 20000, null)); // tiền mặt 20.000

        var debtOrder = Guid.NewGuid();
        var depositOrder = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = debtOrder, StoreId = store, OrderNo = "HD-NO-" + debtOrder.ToString("N")[..4],
                Status = PosSaleOrderStatus.Completed, SubTotal = 50000, Total = 50000, PaidAmount = 0,
                SaleDate = DateTime.UtcNow.AddMinutes(-10), CreatedAt = DateTime.UtcNow.AddMinutes(-20),
                CreatedBy = Me, UpdatedBy = Me, IsActive = true,
            });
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
        Assert.Equal(150000m, N(sum, "payable"));
        // Trước đây không có 2 trường này: «Thanh toán» chỉ 20.000 tiền mặt, không khớp phải thu 150.000.
        Assert.Equal(50000m, N(sum, "debtTotal"));
        Assert.Equal(80000m, N(sum, "depositApplied"));
        var paid = L(sum, "payments").Sum(x => N(x, "total"));
        Assert.Equal(N(sum, "payable"), paid + N(sum, "debtTotal") + N(sum, "depositApplied"));
    }

    // ── Lỗi 3: cuối ngày — doanh thu / chiết khấu sau trả hàng là của hàng còn lại ──

    [Fact]
    public async Task Cuoi_ngay_tra_mot_phan_don_co_chiet_khau_doanh_thu_khong_om_chiet_khau_hang_tra()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = (await Fx.AddProductAsync(store, "Hàng A", PosProductType.Goods, 50, 20000, 50000)).Id;
        var b = (await Fx.AddProductAsync(store, "Hàng B", PosProductType.Goods, 50, 10000, 30000)).Id;
        // 30.000 + 2 × 50.000 = 130.000, giảm 5.000 → 125.000; trả 1 A → hoàn 50.000 × 125/130 = 48.077.
        var order = await SellAsync(store, 5000, 0, (b, 1, 30000, null), (a, 2, 50000, null));
        Assert.Null(Error(await ReturnAsync(store, order.Id, (a, 1))));

        var (from, to) = Today();
        await using var db = Fx.NewDb();
        var e = Data(await Reports(db, store).GetEndOfDay(from, to, null, null));
        Assert.Equal(48077m, N(e, "refundTotal"));
        Assert.Equal(76923m, N(e, "netSales"));
        // Trước đây Doanh thu 81.923 (= 130.000 − tiền hoàn 48.077) và CK 5.000: «doanh thu» không phải số của hàng nào.
        Assert.Equal(80000m, N(e, "totalSales"));
        Assert.Equal(3077m, N(e, "orderDiscount"));
        Assert.Equal(N(e, "netSales"),
            N(e, "totalSales") - N(e, "lineDiscountTotal") - N(e, "orderDiscount")
            - N(e, "voucherDiscount") - N(e, "pointsDiscount"));
    }

    [Fact]
    public async Task Cuoi_ngay_tra_het_don_co_chiet_khau_doanh_thu_ve_0()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = (await Fx.AddProductAsync(store, "Hàng A", PosProductType.Goods, 50, 20000, 50000)).Id;
        var b = (await Fx.AddProductAsync(store, "Hàng B", PosProductType.Goods, 50, 10000, 30000)).Id;
        var order = await SellAsync(store, 5000, 0, (b, 1, 30000, null), (a, 2, 50000, null));
        Assert.Null(Error(await ReturnAsync(store, order.Id, (a, 2), (b, 1))));

        // Đơn lưu SubTotal 5.000 (130.000 − hoàn 125.000) — giữ nguyên dữ liệu, báo cáo bỏ phần giảm giá đã trả.
        Assert.Equal(5000m, (await OrderAsync(order.Id)).SubTotal);
        var (from, to) = Today();
        await using var db = Fx.NewDb();
        var e = Data(await Reports(db, store).GetEndOfDay(from, to, null, null));
        Assert.Equal(0m, N(e, "netSales"));
        Assert.Equal(0m, N(e, "totalSales"));
        Assert.Equal(0m, N(e, "orderDiscount"));
    }

    [Fact]
    public async Task Cuoi_ngay_tra_hang_giam_gia_dong_tru_ca_ck_mat_hang()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = (await Fx.AddProductAsync(store, "Hàng A", PosProductType.Goods, 50, 20000, 50000)).Id;
        // 2 × 50.000, giảm dòng 10.000 → 90.000; trả 1 → hoàn 45.000.
        await using (var db = Fx.NewDb())
        {
            var dto = new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(a, 2, null, 50000, null, DiscountAmount: 10000)],
                0, 90000, "Tiền mặt", null, null, null);
            var o = Data(await Sales(db, store).CreateSale(dto));
            Assert.Null(Error(await ReturnAsync(store, o.Id, (a, 1))));
        }
        var (from, to) = Today();
        await using var rdb = Fx.NewDb();
        var e = Data(await Reports(rdb, store).GetEndOfDay(from, to, null, null));
        Assert.Equal(45000m, N(e, "netSales"));
        Assert.Equal(50000m, N(e, "totalSales"));
        Assert.Equal(5000m, N(e, "lineDiscountTotal"));
    }

    [Theory]
    [InlineData(1923, 5000, 0, 0, 1923, 0, 0)]
    [InlineData(100, 50, 50, 0, 50, 50, 0)]
    [InlineData(10, 4, 4, 4, 4, 3, 3)] // 10 × 4/12 = 3,33 → 3+3+3, lẻ 1 vào mục đầu
    [InlineData(10, 3, 3, 3, 3, 3, 3)] // không vượt tổng giảm giá còn lại (9)
    [InlineData(9999, 100, 0, 0, 100, 0, 0)]
    [InlineData(5, 0, 0, 0, 0, 0, 0)]
    public void Chia_giam_gia_don_da_tra_theo_ty_le(decimal share, decimal d, decimal v, decimal p,
        decimal ed, decimal ev, decimal ep)
    {
        var r = PosSaleReturnLedger.SplitReturnedOrderDiscount(share, d, v, p);
        Assert.Equal((ed, ev, ep), r);
    }
}
