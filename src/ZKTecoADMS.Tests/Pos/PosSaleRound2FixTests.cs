using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà soát bán hàng vòng 2 (12/12/2026): tiền về tự hoàn tất đơn phải làm đủ bước như thu ngân (lượt voucher, trừ cọc),
/// gộp giỏ phân biệt đơn vị tính, tính lại tổng sau tách / gộp bàn giữ voucher · điểm · VAT, ghi chú món bị đơn offline
/// ghi đè.
/// </summary>
[Collection("pos-pg")]
public class PosSaleRound2FixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    async Task<PosSalesController.SaleOrderDto> DraftAsync(Guid store, Guid product, decimal qty, decimal price,
        string? voucher = null)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(product, qty, null, price, null)],
            0, 0, "Tiền mặt", null, null, null, Complete: false, VoucherCode: voucher)));
    }

    static async Task<(bool Ok, string? Error)> WebhookCompleteAsync(
        ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store, Guid orderId, decimal paid)
    {
        var order = await db.PosSaleOrders.AsTracking().Include(o => o.Lines)
            .FirstAsync(o => o.Id == orderId);
        return await PosOnlineOrderHelper.TryCompletePaidDraftAsync(
            db, store, order, "tingee-webhook", "Tingee", paid, closeTableSession: false);
    }

    [Fact]
    public async Task Tien_ve_tu_hoan_tat_don_tinh_luot_voucher()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var nuoc = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 20, 4000, 10000);
        Guid voucherId;
        await using (var db = Fx.NewDb())
        {
            var v = new PosVoucher
            {
                Id = Guid.NewGuid(), StoreId = store, Code = "MOT", DiscountType = PosVoucherDiscountType.Fixed,
                DiscountValue = 5000, MaxUses = 1, IsActive = true,
            };
            db.PosVouchers.Add(v);
            await db.SaveChangesAsync();
            voucherId = v.Id;
        }
        var draft = await DraftAsync(store, nuoc.Id, 2, 10000, voucher: "MOT");

        await using (var db = Fx.NewDb())
        {
            var (ok, err) = await WebhookCompleteAsync(db, store, draft.Id, 15000);
            Assert.True(ok, err);
        }

        await using var check = Fx.NewDb();
        // Trước đây đường tiền về không cộng lượt → voucher 1 lượt dùng mãi.
        Assert.Equal(1, (await check.PosVouchers.AsNoTracking().FirstAsync(v => v.Id == voucherId)).UsedCount);
        Assert.Equal(PosSaleOrderStatus.Completed, (await OrderAsync(draft.Id)).Status);
    }

    [Fact]
    public async Task Tien_ve_tu_hoan_tat_don_co_coc_chi_ghi_phan_con_lai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var lau = await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 10, 100000, 300000);
        var draft = await DraftAsync(store, lau.Id, 1, 300000);
        await using (var db = Fx.NewDb())
        {
            var area = new PosServiceArea { Id = Guid.NewGuid(), StoreId = store, Name = "Tầng 1", IsActive = true };
            var res = new PosServiceResource { Id = Guid.NewGuid(), StoreId = store, AreaId = area.Id, Code = "B01", Name = "Bàn 1", IsActive = true };
            db.PosServiceAreas.Add(area);
            db.PosServiceResources.Add(res);
            db.PosResourceReservations.Add(new PosResourceReservation
            {
                Id = Guid.NewGuid(), StoreId = store, ResourceId = res.Id, CustomerName = "Khách cọc",
                ReservedAt = DateTime.UtcNow.AddHours(-2), Status = PosResourceReservationStatus.Seated,
                DepositAmount = 100000, DepositPaid = 100000, DepositStatus = PosReservationDepositStatus.Applied,
                DepositAppliedOrderId = draft.Id, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
        {
            // QR khách / lệnh chờ đòi phần CÒN LẠI (300.000 − cọc 100.000) → tiền về 200.000.
            var (ok, err) = await WebhookCompleteAsync(db, store, draft.Id, 200000);
            Assert.True(ok, err);
        }

        await using var check = Fx.NewDb();
        var prefix = $"{PosFinanceSyncHelper.SaleMarker}{draft.Id}";
        var receipts = await check.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == store && c.IsActive && c.InternalNote != null && c.InternalNote.StartsWith(prefix))
            .ToListAsync();
        // Cọc 100.000 đã có phiếu thu lúc đặt → phiếu thu bán hàng đúng 200.000 tiền về (trước đây ghi đè PaidAmount =
        // 200.000 rồi trừ cọc lần nữa → chỉ ghi 100.000).
        Assert.Equal(200000m, receipts.Sum(c => c.Amount));
        var done = await check.PosSaleOrders.AsNoTracking().FirstAsync(o => o.Id == draft.Id);
        Assert.Equal(300000m, done.PaidAmount);
    }

    [Fact]
    public void Gop_gio_phan_biet_don_vi_tinh()
    {
        var p = Guid.NewGuid();
        var thung = Guid.NewGuid();
        var lon = Guid.NewGuid();
        var rowThung = new PosSaleOrderLine { Id = Guid.NewGuid(), ProductId = p, UnitId = thung, Qty = 1, UnitPrice = 240000, ProductName = "Bia" };
        var rowLon = new PosSaleOrderLine { Id = Guid.NewGuid(), ProductId = p, UnitId = lon, Qty = 1, UnitPrice = 10000, ProductName = "Bia" };
        // Máy A cầm 1 thùng; máy B vừa thêm 1 lon. Trước đây khóa gộp không có ĐVT → máy A lưu thành 2 THÙNG.
        var merge = PosSalesController.MergeDraftLines(
            [new PosSalesController.SaleLineDto(p, 1, thung, 240000, null)],
            [new PosSalesController.BaseLineDto(rowThung.Id, p, null, null, null, 1, UnitId: thung)],
            [rowThung, rowLon]);

        Assert.Equal(1m, merge.Lines.Where(l => l.UnitId == thung).Sum(l => l.Qty));
        Assert.Equal(1m, merge.Lines.Where(l => l.UnitId == lon).Sum(l => l.Qty));
        Assert.Equal("Bia x1", PosSalesController.DescribeRemoteExtras(
            [new PosSalesController.SaleLineDto(p, 1, thung, 240000, null)], merge.Lines, [rowThung, rowLon]));
    }

    [Fact]
    public void Tinh_lai_tong_sau_tach_ban_giu_voucher_diem_va_vat()
    {
        var order = new PosSaleOrder
        {
            Lines =
            [
                new PosSaleOrderLine { ProductName = "A", Qty = 1, UnitPrice = 50000, LineTotal = 50000 },
                new PosSaleOrderLine { ProductName = "B", Qty = 1, UnitPrice = 50000, LineTotal = 50000 },
            ],
            SubTotal = 100000, VoucherDiscount = 10000, PointsDiscount = 5000, PointsRedeemed = 5,
            Total = 85000, VatAmount = 6800,
        };
        var rates = PosSellIndustryController.TaxRates(order);

        // Tách món B sang bàn khác.
        var moved = order.Lines.Last();
        order.Lines.Remove(moved);
        PosSellIndustryController.RecalcOrderTotals(order);
        // Trước đây Total = Σ dòng − giảm đơn = 50.000 (mất voucher + điểm) và VAT giữ 6.800 của cả bàn.
        Assert.Equal(35000m, order.Total);
        Assert.Equal(2800m, order.VatAmount);
        Assert.Equal(37800m, order.PayableTotal);

        var split = new PosSaleOrder { Lines = [moved] };
        PosSellIndustryController.RecalcOrderTotals(split, rates);
        Assert.Equal(50000m, split.Total);
        Assert.Equal(4000m, split.VatAmount); // 8% của phần hàng tách
    }

    [Fact]
    public void Tinh_lai_tong_khi_diem_doi_vuot_phan_hang_con_lai()
    {
        var order = new PosSaleOrder
        {
            Lines = [new PosSaleOrderLine { ProductName = "A", Qty = 1, UnitPrice = 20000, LineTotal = 20000 }],
            PointsDiscount = 40000, PointsRedeemed = 40, Total = 60000,
        };
        PosSellIndustryController.RecalcOrderTotals(order);
        Assert.Equal(0m, order.Total);
        Assert.Equal(20000m, order.PointsDiscount);
        Assert.Equal(20m, order.PointsRedeemed); // không trừ điểm cho phần tiền không dùng
    }
}
