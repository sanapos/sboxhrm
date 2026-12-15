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
}
