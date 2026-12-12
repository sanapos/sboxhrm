using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà soát nhập hàng / trả hàng NCC (12/12/2026): hủy phiếu nhập đã có phiếu trả, hủy phiếu khi lô đã bán bớt,
/// tỷ lệ ĐVT lưu trên dòng phiếu, giới hạn SL trả theo phiếu gốc, giá trị trả gồm CK phiếu phân bổ,
/// thanh toán NCC không vượt số còn nợ sau trả hàng, tạo + hoàn thành phiếu trả trong một giao dịch.
/// </summary>
[Collection("pos-pg")]
public class PosPurchaseFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static PosPurchaseReceiptsController Receipts(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPurchaseReceiptsController(db, null!), store);

    static PosPurchaseReturnsController Returns(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPurchaseReturnsController(db), store);

    static PosPurchaseSuppliersController Suppliers(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPurchaseSuppliersController(db), store);

    async Task<Guid> SupplierAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        var s = new PosSupplier
        {
            Id = Guid.NewGuid(), StoreId = store, SupplierCode = "NCC" + Guid.NewGuid().ToString("N")[..4],
            Name = "NCC test", IsActive = true,
        };
        db.PosSuppliers.Add(s);
        await db.SaveChangesAsync();
        return s.Id;
    }

    async Task<PosPurchaseReceiptsController.ReceiptDto> ReceiveAsync(Guid store, Guid? supplier,
        decimal receiptDiscount, params PosPurchaseReceiptsController.ReceiptLineInput[] lines)
    {
        await using var db = Fx.NewDb();
        var dto = new PosPurchaseReceiptsController.SaveReceiptDto(
            supplier, null, null, null, receiptDiscount, false, receiptDiscount, 0, null, null, true, null, "Tiền mặt",
            [.. lines]);
        return Data(await Receipts(db, store).Create(dto));
    }

    static PosPurchaseReceiptsController.ReceiptLineInput Line(Guid productId, decimal qty, decimal price,
        string? unit = null, DateTime? expiry = null) =>
        new(productId, null, qty, price, 0, 0, false, true, unit, null, ExpiryDate: expiry);

    static PosPurchaseReturnsController.ReturnLineInput RLine(Guid productId, decimal qty, decimal price) =>
        new(productId, null, qty, price, 0, null, null, VatRate: 0);

    static PosPurchaseReturnsController.SaveReturnDto ReturnDto(Guid? supplier, Guid? source, decimal discount,
        params PosPurchaseReturnsController.ReturnLineInput[] lines) =>
        new(supplier, source, null, discount, 0, null, null, true, [.. lines]);

    async Task<(decimal OnHand, decimal LotSum)> StockAndLotsAsync(Guid productId)
    {
        await using var db = Fx.NewDb();
        var onHand = (await db.PosProducts.FirstAsync(p => p.Id == productId)).OnHandQty;
        var lots = await db.PosStockLots.Where(l => l.ProductId == productId && l.Deleted == null &&
                                                    l.Status != PosStockLotStatus.Voided)
            .SumAsync(l => (decimal?)l.QtyOnHand) ?? 0;
        return (onHand, lots);
    }

    [Fact]
    public async Task Huy_phieu_nhap_da_co_phieu_tra_bi_chan_den_khi_huy_phieu_tra()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var supplier = await SupplierAsync(store);
        var nuoc = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 0, 0, 10000);
        var receipt = await ReceiveAsync(store, supplier, 0, Line(nuoc.Id, 10, 5000));

        PosPurchaseReturnsController.ReturnDto ret;
        await using (var db = Fx.NewDb())
            ret = Data(await Returns(db, store).Create(ReturnDto(supplier, receipt.Id, 0, RLine(nuoc.Id, 3, 5000))));
        Assert.Equal(7, await OnHandAsync(nuoc.Id));

        await using (var db = Fx.NewDb())
        {
            var err = Error(await Receipts(db, store).Cancel(receipt.Id));
            Assert.NotNull(err);
            Assert.Contains(ret.ReturnNo, err);
        }
        Assert.Equal(7, await OnHandAsync(nuoc.Id)); // không trừ thêm

        await using (var db = Fx.NewDb())
            Data(await Returns(db, store).Cancel(ret.Id));
        await using (var db = Fx.NewDb())
            Data(await Receipts(db, store).Cancel(receipt.Id));
        Assert.Equal(0, await OnHandAsync(nuoc.Id));
        await using (var db = Fx.NewDb())
            Assert.Equal(0m, (await db.PosSuppliers.FirstAsync(s => s.Id == supplier)).CurrentDebt);
    }

    [Fact]
    public async Task Huy_phieu_nhap_khi_lo_da_ban_bot_tong_lo_bang_ton_kho()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sua = await Fx.AddProductAsync(store, "Sữa", PosProductType.Goods, 0, 0, 20000, p => p.TrackExpiry = true);
        var today = DateTime.UtcNow.Date;
        await ReceiveAsync(store, null, 0, Line(sua.Id, 10, 10000, expiry: today.AddDays(200)));
        var b = await ReceiveAsync(store, null, 0, Line(sua.Id, 10, 12000, expiry: today.AddDays(100)));

        // FEFO: bán 4 lấy từ lô của phiếu B (hết hạn trước) → lô B còn 6.
        await SellAsync(store, (sua.Id, 4, 20000, null));
        var before = await StockAndLotsAsync(sua.Id);
        Assert.Equal(16m, before.OnHand);
        Assert.Equal(16m, before.LotSum);

        await using (var db = Fx.NewDb())
            Data(await Receipts(db, store).Cancel(b.Id));

        var after = await StockAndLotsAsync(sua.Id);
        Assert.Equal(6m, after.OnHand);
        Assert.Equal(after.OnHand, after.LotSum); // trước đây: lô B về 0, lô A vẫn 10 → tổng lô 10 ≠ tồn 6

        await using (var db = Fx.NewDb())
        {
            var outs = await db.PosStockTransactions
                .Where(t => t.StockReceiptId == b.Id && t.TransactionType == PosStockTransactionType.StockOut)
                .ToListAsync();
            Assert.Equal(-10m, outs.Sum(t => t.QtyChange));
            Assert.All(outs, t => Assert.NotNull(t.LotId)); // thẻ kho ghi rõ lô bị trừ
            Assert.Equal(120000m, outs.Sum(t => t.LineAmount ?? 0)); // giá trị hủy = giá trị đã nhập
        }
    }

    [Fact]
    public async Task Doi_ty_le_DVT_sau_khi_nhap_huy_phieu_tru_dung_SL_da_cong()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var bia = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 0, 0, 15000, p => p.BaseUnitName = "Lon");
        var thung = await AddUnitAsync(store, bia.Id, "Thùng", 24);
        var receipt = await ReceiveAsync(store, null, 0, Line(bia.Id, 2, 240000, unit: "Thùng"));
        Assert.Equal(48, await OnHandAsync(bia.Id));
        await using (var db = Fx.NewDb())
        {
            var line = await db.PosStockReceiptLines.FirstAsync(l => l.ReceiptId == receipt.Id);
            Assert.Equal(24m, line.ConversionRate);
            Assert.Equal(48m, line.BaseQty);
            await db.PosProductUnits.Where(u => u.Id == thung)
                .ExecuteUpdateAsync(s => s.SetProperty(u => u.ConversionRate, 12m));
        }

        await using (var db = Fx.NewDb())
            Data(await Receipts(db, store).Cancel(receipt.Id));
        Assert.Equal(0, await OnHandAsync(bia.Id)); // trước đây tra lại theo tên: 2 × 12 = 24 → còn 24 lon ảo
    }

    [Fact]
    public async Task Tra_hang_gioi_han_SL_con_lai_cua_phieu_nhap_goc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var supplier = await SupplierAsync(store);
        var nuoc = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 50, 5000, 10000);
        var khac = await Fx.AddProductAsync(store, "Hàng khác", PosProductType.Goods, 50, 5000, 10000);

        // Phiếu tạm: không trả hàng theo được.
        await using (var db = Fx.NewDb())
        {
            var draft = Data(await Receipts(db, store).Create(new PosPurchaseReceiptsController.SaveReceiptDto(
                supplier, null, null, null, 0, false, 0, 0, null, null, false, null, "Tiền mặt",
                [Line(nuoc.Id, 5, 5000)])));
            Assert.NotNull(Error(await Returns(db, store).FromReceipt(draft.Id)));
        }

        var receipt = await ReceiveAsync(store, supplier, 0, Line(nuoc.Id, 10, 5000));
        await using (var db = Fx.NewDb())
            Data(await Returns(db, store).Create(ReturnDto(supplier, receipt.Id, 0, RLine(nuoc.Id, 6, 5000))));

        await using (var db = Fx.NewDb())
        {
            var pre = Data(await Returns(db, store).FromReceipt(receipt.Id));
            Assert.Equal(4m, Assert.Single(pre.Lines).Qty);

            Assert.NotNull(Error(await Returns(db, store).Create(
                ReturnDto(supplier, receipt.Id, 0, RLine(nuoc.Id, 5, 5000)))));
            Assert.NotNull(Error(await Returns(db, store).Create(
                ReturnDto(supplier, receipt.Id, 0, RLine(khac.Id, 1, 5000)))));
        }
        await using (var db = Fx.NewDb())
            Data(await Returns(db, store).Create(ReturnDto(supplier, receipt.Id, 0, RLine(nuoc.Id, 4, 5000))));
        await using (var db = Fx.NewDb())
            Assert.NotNull(Error(await Returns(db, store).FromReceipt(receipt.Id))); // đã trả hết
        Assert.Equal(50, await OnHandAsync(nuoc.Id));
    }

    [Fact]
    public async Task Gia_tri_tra_hang_tru_chiet_khau_phieu_nhap_phan_bo()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var supplier = await SupplierAsync(store);
        var nuoc = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 0, 0, 20000);
        // 10 × 10.000 − CK phiếu 10.000 = 90.000 nợ NCC.
        var receipt = await ReceiveAsync(store, supplier, 10000, Line(nuoc.Id, 10, 10000));

        await using (var db = Fx.NewDb())
        {
            var pre = Data(await Returns(db, store).FromReceipt(receipt.Id));
            Assert.Equal(10000m, pre.DiscountAmount);
            Assert.Equal(90000m, pre.RefundDue);
        }

        // App gửi giảm giá 0 (đơn giá chưa trừ CK phiếu) → server tự tính phần CK phân bổ: 5 × 9.000 = 45.000.
        PosPurchaseReturnsController.ReturnDto ret;
        await using (var db = Fx.NewDb())
            ret = Data(await Returns(db, store).Create(ReturnDto(supplier, receipt.Id, 0, RLine(nuoc.Id, 5, 10000))));
        Assert.Equal(5000m, ret.DiscountAmount);
        Assert.Equal(45000m, ret.TotalAmount + ret.TotalVat - ret.DiscountAmount);
        await using (var db = Fx.NewDb())
            Assert.Equal(45000m, (await db.PosSuppliers.FirstAsync(s => s.Id == supplier)).CurrentDebt);
    }

    [Fact]
    public async Task Thanh_toan_NCC_khong_vuot_so_con_no_sau_tra_hang()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var supplier = await SupplierAsync(store);
        var nuoc = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 0, 0, 20000);
        var receipt = await ReceiveAsync(store, supplier, 0, Line(nuoc.Id, 10, 10000)); // nợ 100.000
        await using (var db = Fx.NewDb())
            Data(await Returns(db, store).Create(ReturnDto(supplier, receipt.Id, 0, RLine(nuoc.Id, 4, 10000))));

        await using (var db = Fx.NewDb())
        {
            var r = Data(await Receipts(db, store).Get(receipt.Id));
            Assert.Equal(60000m, r.BalanceDue);
            Assert.NotNull(Error(await Receipts(db, store).AddPayment(receipt.Id,
                new PosPurchaseReceiptsController.CreatePaymentDto(100000, "Tiền mặt", null, null))));
        }
        await using (var db = Fx.NewDb())
            Assert.NotNull(Error(await Suppliers(db, store).PayAll(supplier,
                new PosPurchaseSuppliersController.SupplierPayAllDto(70000, "Tiền mặt", null, null))));
        await using (var db = Fx.NewDb())
            Data(await Receipts(db, store).AddPayment(receipt.Id,
                new PosPurchaseReceiptsController.CreatePaymentDto(60000, "Tiền mặt", null, null)));
        await using (var db = Fx.NewDb())
        {
            Assert.Equal(0m, (await db.PosSuppliers.FirstAsync(s => s.Id == supplier)).CurrentDebt);
            Assert.NotNull(Error(await Receipts(db, store).AddPayment(receipt.Id,
                new PosPurchaseReceiptsController.CreatePaymentDto(1000, "Tiền mặt", null, null))));
        }
    }

    [Fact]
    public async Task Tao_phieu_tra_loi_dong_sau_khong_tru_lo_dong_truoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var sua = await Fx.AddProductAsync(store, "Sữa", PosProductType.Goods, 0, 0, 20000, p => p.TrackExpiry = true);
        var het = await Fx.AddProductAsync(store, "Hết hàng", PosProductType.Goods, 0, 5000, 10000);
        await ReceiveAsync(store, null, 0, Line(sua.Id, 10, 10000, expiry: DateTime.UtcNow.Date.AddDays(100)));

        await using (var db = Fx.NewDb())
            Assert.NotNull(Error(await Returns(db, store).Create(ReturnDto(null, null, 0,
                RLine(sua.Id, 3, 10000), RLine(het.Id, 5, 5000)))));

        var (onHand, lots) = await StockAndLotsAsync(sua.Id);
        Assert.Equal(10m, onHand);
        Assert.Equal(10m, lots); // trước đây: lô bị trừ 3 (UPDATE tự ghi) dù phiếu không được tạo
    }
}
