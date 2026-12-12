using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà soát trả hàng / hủy đơn / ca thu ngân / sổ quỹ / thu nợ / cuối ngày (12/12/2026): hoàn tiền cần ca mở và tính vào
/// ca giữ két, hủy + trả cùng lúc chỉ hoàn một lần, đơn xóa không làm âm két, phiếu chi tay vào két cuối ngày, đóng ca
/// một lệnh, hủy phiếu thu nợ, chặn hủy đơn đã thu nợ (&gt; 20 đơn), hình thức hoàn mặc định, làm tròn tiền hoàn.
/// </summary>
[Collection("pos-pg")]
public class PosReturnCashFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static decimal N(object o, string name) =>
        Convert.ToDecimal(o.GetType().GetProperty(name)?.GetValue(o)
                          ?? throw new Xunit.Sdk.XunitException($"Thiếu trường {name}"));

    async Task<Guid> AdminOfAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    async Task<Guid> NewUserAsync(Guid store)
    {
        var id = Guid.NewGuid();
        var email = $"u{id:N}@sbox.vn";
        await using var db = Fx.NewDb();
        db.Users.Add(new ApplicationUser
        {
            Id = id, StoreId = store, UserName = email, NormalizedUserName = email.ToUpperInvariant(),
            Email = email, NormalizedEmail = email.ToUpperInvariant(), SecurityStamp = Guid.NewGuid().ToString(),
            FirstName = "Thu", LastName = "Ngân",
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task EnableShiftsAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        var s = await db.PosStoreSellSettings.AsTracking().FirstOrDefaultAsync(x => x.StoreId == store);
        if (s == null)
        {
            s = new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, IsActive = true };
            db.PosStoreSellSettings.Add(s);
        }
        s.EnableCashierShift = true;
        await db.SaveChangesAsync();
    }

    async Task<Guid> AddShiftAsync(Guid store, Guid user, DateTime openedAt, DateTime? closedAt = null)
    {
        var s = new PosCashierShift
        {
            Id = Guid.NewGuid(), StoreId = store, OpenedAt = openedAt, OpenedByUserId = user, OpeningCash = 0,
            ClosedAt = closedAt, Status = closedAt == null ? "Open" : "Closed", IsActive = true,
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

    async Task<Guid> NewCustomerAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        var c = new PosCustomer
        {
            Id = Guid.NewGuid(), StoreId = store, CustomerCode = "KH" + Guid.NewGuid().ToString("N")[..6],
            Name = "Anh Nợ", IsActive = true,
        };
        db.PosCustomers.Add(c);
        await db.SaveChangesAsync();
        return c.Id;
    }

    async Task<PosSalesController.SaleOrderDto> SellOnCreditAsync(Guid store, Guid productId, Guid customerId, decimal price)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(productId, 1, null, price, null)], 0, 0, "Tiền mặt", null, customerId, null)));
    }

    async Task<List<CashTransaction>> CashAsync(Guid store, string prefix)
    {
        await using var db = Fx.NewDb();
        return await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == store && c.Deleted == null && c.InternalNote != null && c.InternalNote.StartsWith(prefix))
            .ToListAsync();
    }

    static (DateTime, DateTime) Today()
    {
        var d = DateTime.UtcNow.AddHours(7).Date;
        return (d, d);
    }

    // ── 1. Hoàn tiền mặt cần ca mở; quản lý hoàn từ két thu ngân → tính vào ca thu ngân, không cộng trùng ──

    [Fact]
    public async Task Hoan_tien_mat_khi_bat_ca_ma_khong_co_ca_mo_bi_chan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 10, 10000, 20000);
        var order = await SellAsync(store, (p.Id, 2, 20000, null));
        await EnableShiftsAsync(store);

        Assert.Contains("Chưa mở ca thu ngân", Error(await ReturnAsync(store, order.Id, (p.Id, 1))));
        await using (var db = Fx.NewDb())
            Assert.Contains("Chưa mở ca thu ngân", Error(await Sales(db, store).CancelSale(order.Id)));
        Assert.Equal(8m, await OnHandAsync(p.Id));
        Assert.Equal(PosSaleOrderStatus.Completed, (await OrderAsync(order.Id)).Status);
    }

    [Fact]
    public async Task Quan_ly_hoan_tien_tu_ket_thu_ngan_tinh_vao_ca_mo_som_nhat_mot_lan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 10, 10000, 50000);
        var order = await SellAsync(store, (p.Id, 2, 50000, null));
        await EnableShiftsAsync(store);
        var admin = await AdminOfAsync(store); // trước khi thêm thu ngân (người dùng đầu của cửa hàng)
        var cashierB = await NewUserAsync(store);
        var cashierC = await NewUserAsync(store);
        var shiftB = await AddShiftAsync(store, cashierB, DateTime.UtcNow.AddMinutes(-10));
        var shiftC = await AddShiftAsync(store, cashierC, DateTime.UtcNow.AddMinutes(-5));

        // Quản lý (không mở ca riêng) hoàn 1 cái tiền mặt.
        Assert.Null(Error(await ReturnAsync(store, order.Id, (p.Id, 1))));

        var refund = Assert.Single(await CashAsync(store, $"{PosFinanceSyncHelper.CustomerReturnMarker}{order.Id}"));
        Assert.Equal(admin, refund.CreatedByUserId);
        var b = await ShiftAsync(shiftB);
        Assert.Equal(50000m, b.RefundCash);
        Assert.Equal(-50000m, b.ExpectedCash);
        // Ca mở sau cùng chi nhánh không cộng trùng.
        Assert.Equal(0m, (await ShiftAsync(shiftC)).RefundCash);
    }

    // ── 2. Hủy + trả cùng lúc / 2 lệnh trả dịch vụ cùng lúc ──

    [Fact]
    public async Task Huy_don_va_tra_hang_cung_luc_chi_hoan_mot_lan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 100, 5000, 10000);
        for (var round = 0; round < 4; round++)
        {
            var before = await OnHandAsync(p.Id);
            var order = await SellAsync(store, (p.Id, 2, 10000, null));
            Assert.Equal(before - 2, await OnHandAsync(p.Id));

            var cancel = Task.Run(async () =>
            {
                try
                {
                    await using var db = Fx.NewDb();
                    return Error(await Sales(db, store).CancelSale(order.Id)) == null;
                }
                catch { return false; }
            });
            var ret = Task.Run(async () =>
            {
                try { return Error(await ReturnAsync(store, order.Id, (p.Id, 2))) == null; }
                catch { return false; }
            });
            var ok = await Task.WhenAll(cancel, ret);

            Assert.Equal(1, ok.Count(x => x));
            Assert.Equal(before, await OnHandAsync(p.Id)); // cộng kho đúng một lần
            var o = await OrderAsync(order.Id);
            var refunds = (await CashAsync(store, $"{PosFinanceSyncHelper.CustomerReturnMarker}{order.Id}"))
                .Where(c => c.IsActive && c.Type == CashTransactionType.Expense).ToList();
            var receipt = Assert.Single(await CashAsync(store, $"{PosFinanceSyncHelper.SaleMarker}{order.Id}"));
            if (o.Status == PosSaleOrderStatus.Cancelled)
            {
                Assert.Empty(refunds);
                Assert.False(receipt.IsActive);
            }
            else
            {
                Assert.Equal(20000m, Assert.Single(refunds).Amount);
                Assert.True(receipt.IsActive);
            }
        }
    }

    [Fact]
    public async Task Hai_lenh_tra_dich_vu_cung_luc_khong_ghi_de_tong_don()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var s1 = await Fx.AddProductAsync(store, "Gội đầu", PosProductType.Service, 0, 0, 100000);
        var s2 = await Fx.AddProductAsync(store, "Sấy tóc", PosProductType.Service, 0, 0, 50000);
        var order = await SellAsync(store, (s1.Id, 1, 100000, null), (s2.Id, 1, 50000, null));

        async Task<bool> Ret(Guid pid)
        {
            try { return Error(await ReturnAsync(store, order.Id, (pid, 1))) == null; }
            catch { return false; }
        }
        var ok = await Task.WhenAll(Task.Run(() => Ret(s1.Id)), Task.Run(() => Ret(s2.Id)));
        Assert.Contains(true, ok);

        var o = await OrderAsync(order.Id);
        await using var db = Fx.NewDb();
        var refunded = await db.PosSaleReturnLines.Where(r => r.SaleOrderId == order.Id && !r.IsVoided)
            .SumAsync(r => (decimal?)r.RefundAmount) ?? 0;
        var paidBack = (await CashAsync(store, $"{PosFinanceSyncHelper.CustomerReturnMarker}{order.Id}"))
            .Where(c => c.IsActive && c.Type == CashTransactionType.Expense).Sum(c => c.Amount);
        Assert.Equal(150000m - refunded, o.Total);
        Assert.Equal(150000m - paidBack, o.PaidAmount);
        Assert.Equal(refunded, paidBack);
    }

    // ── 3. Đơn trả hết rồi xóa không làm âm «Tiền mặt két» ──

    [Fact]
    public async Task Xoa_don_da_tra_het_khong_lam_am_tien_mat_ket()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Áo", PosProductType.Goods, 10, 50000, 100000);
        var order = await SellAsync(store, (p.Id, 1, 100000, null));
        Assert.Null(Error(await ReturnAsync(store, order.Id, (p.Id, 1))));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).DeleteSale(order.Id)));

        var (from, to) = Today();
        await using var check = Fx.NewDb();
        var e = Data(await Reports(check, store).GetEndOfDay(from, to, null, null));
        Assert.Equal(100000m, N(e, "refundPaidCash"));
        Assert.Equal(100000m, N(e, "cashTotal"));
        Assert.Equal(0m, N(e, "drawerCash")); // trước đây −100.000
        Assert.Equal(0, (int)N(e, "orderCount"));
    }

    // ── 4. Phiếu thu / chi tiền mặt tay vào «Tiền mặt két» cuối ngày ──

    [Fact]
    public async Task Tien_mat_ket_cuoi_ngay_tinh_phieu_chi_tay()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 10, 10000, 100000);
        await SellAsync(store, (p.Id, 1, 100000, null));
        var admin = await AdminOfAsync(store);
        await using (var db = Fx.NewDb())
        {
            var cat = new TransactionCategory
            {
                Id = Guid.NewGuid(), StoreId = store, Name = "Mua đá", Type = CashTransactionType.Expense, IsActive = true,
            };
            db.TransactionCategories.Add(cat);
            db.CashTransactions.Add(new CashTransaction
            {
                Id = Guid.NewGuid(), StoreId = store, TransactionCode = "CH-TAY-0001", Type = CashTransactionType.Expense,
                CategoryId = cat.Id, Amount = 20000, TransactionDate = DateTime.UtcNow.AddHours(7),
                Description = "Mua đá", PaymentMethod = PaymentMethodType.Cash, Status = CashTransactionStatus.Completed,
                IsPaid = true, CreatedByUserId = admin, IsActive = true, CreatedAt = DateTime.UtcNow,
            });
            await db.SaveChangesAsync();
        }

        var (from, to) = Today();
        await using var check = Fx.NewDb();
        var e = Data(await Reports(check, store).GetEndOfDay(from, to, null, null));
        Assert.Equal(20000m, N(e, "otherCashOut"));
        Assert.Equal(0m, N(e, "otherCashIn"));
        Assert.Equal(80000m, N(e, "drawerCash"));
    }

    // ── 5. Đóng ca một lệnh, đủ số ──

    [Fact]
    public async Task Dong_ca_ghi_du_so_trong_mot_lenh_va_khong_dong_lai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Trà", PosProductType.Goods, 10, 10000, 50000);
        await EnableShiftsAsync(store);
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await PosPgFixture.As(new PosCashierShiftsController(db), store)
                .Open(new PosCashierShiftsController.OpenShiftDto { OpeningCash = 100000 })));
        await SellAsync(store, (p.Id, 1, 50000, null));
        Guid shiftId;
        await using (var db = Fx.NewDb())
            shiftId = await db.PosCashierShifts.Where(s => s.StoreId == store).Select(s => s.Id).SingleAsync();

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await PosPgFixture.As(new PosCashierShiftsController(db), store)
                .Close(shiftId, new PosCashierShiftsController.CloseShiftDto { CountedCash = 140000, Note = "Thiếu 10k" })));
        await using (var db = Fx.NewDb())
        {
            var s = await db.PosCashierShifts.SingleAsync(x => x.Id == shiftId);
            Assert.Equal("Closed", s.Status);
            Assert.NotNull(s.ClosedAt);
            Assert.Equal(150000m, s.ExpectedCash);
            Assert.Equal(140000m, s.CountedCash);
            Assert.Equal(-10000m, s.Difference);
            Assert.Equal("Thiếu 10k", s.Note);
        }
        await using (var db = Fx.NewDb())
            Assert.Equal("Ca đã đóng", Error(await PosPgFixture.As(new PosCashierShiftsController(db), store)
                .Close(shiftId, new PosCashierShiftsController.CloseShiftDto { CountedCash = 0 })));
    }

    // ── 6. Hủy phiếu thu nợ ──

    async Task<(Guid Store, Guid Customer, Guid OrderId, Guid PaymentId)> CreditSaleAndPayAsync(decimal pay)
    {
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Gạo", PosProductType.Goods, 100, 50000, 100000);
        var customer = await NewCustomerAsync(store);
        var order = await SellOnCreditAsync(store, p.Id, customer, 100000);
        Guid payId;
        await using (var db = Fx.NewDb())
            payId = Data(await PosPgFixture.As(new PosCustomersController(db), store)
                .AddPayment(customer, new PosCustomersController.CreateCustomerPaymentDto(pay, "Tiền mặt", null, null))).Id;
        Assert.Equal(pay, (await OrderAsync(order.Id)).PaidAmount);
        return (store, customer, order.Id, payId);
    }

    [Fact]
    public async Task Huy_phieu_thu_no_trong_ngay_hoan_tac_don_cong_no_va_phieu_quy()
    {
        if (NoDb) return;
        var (store, customer, orderId, payId) = await CreditSaleAndPayAsync(60000);

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await PosPgFixture.As(new PosCustomersController(db), store)
                .CancelPayment(customer, payId, new PosCustomersController.CancelCustomerPaymentDto("Nhập sai số"))));

        Assert.Equal(0m, (await OrderAsync(orderId)).PaidAmount);
        await using var check = Fx.NewDb();
        Assert.Equal(100000m, (await check.PosCustomers.SingleAsync(c => c.Id == customer)).CurrentDebt);
        Assert.NotNull((await check.PosCustomerPayments.IgnoreQueryFilters().SingleAsync(x => x.Id == payId)).Deleted);
        var cash = Assert.Single(await CashAsync(store, $"{PosFinanceSyncHelper.CustomerPaymentMarker}{payId}"));
        Assert.False(cash.IsActive);
        // Hủy lần hai: phiếu đã hủy.
        await using var again = Fx.NewDb();
        Assert.NotNull(Error(await PosPgFixture.As(new PosCustomersController(again), store)
            .CancelPayment(customer, payId, new PosCustomersController.CancelCustomerPaymentDto("lần 2"))));
    }

    [Fact]
    public async Task Huy_phieu_thu_no_ngay_da_chot_giu_phieu_thu_va_lap_phieu_chi()
    {
        if (NoDb) return;
        var (store, customer, orderId, payId) = await CreditSaleAndPayAsync(60000);
        var marker = $"{PosFinanceSyncHelper.CustomerPaymentMarker}{payId}";
        await using (var db = Fx.NewDb())
            Assert.Equal(1, await db.CashTransactions.Where(c => c.StoreId == store && c.InternalNote == marker)
                .ExecuteUpdateAsync(s => s.SetProperty(c => c.TransactionDate, c => c.TransactionDate.AddDays(-1))));

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await PosPgFixture.As(new PosCustomersController(db), store)
                .CancelPayment(customer, payId, new PosCustomersController.CancelCustomerPaymentDto("Thu nhầm khách"))));

        var rows = await CashAsync(store, marker);
        Assert.True(Assert.Single(rows, c => c.Type == CashTransactionType.Income).IsActive);
        var back = Assert.Single(rows, c => c.Type == CashTransactionType.Expense);
        Assert.Equal(60000m, back.Amount);
        Assert.Equal(PaymentMethodType.Cash, back.PaymentMethod);
        Assert.Contains($"|{PosFinanceSyncHelper.CancelRefundTag}|", back.InternalNote);
        Assert.Equal(0m, (await OrderAsync(orderId)).PaidAmount);
    }

    // ── 7. Thu nợ > 20 đơn: đơn thứ 21 vẫn bị chặn hủy ──

    [Fact]
    public async Task Thu_no_hon_20_don_van_chan_huy_don_thu_21()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Kẹo", PosProductType.Goods, 1000, 1000, 10000);
        var customer = await NewCustomerAsync(store);
        var orders = new List<Guid>();
        for (var i = 0; i < 21; i++)
            orders.Add((await SellOnCreditAsync(store, p.Id, customer, 10000)).Id);
        await using (var db = Fx.NewDb())
        {
            var pay = Data(await PosPgFixture.As(new PosCustomersController(db), store)
                .AddPayment(customer, new PosCustomersController.CreateCustomerPaymentDto(210000, "Tiền mặt", null, null)));
            Assert.Null(pay.SaleOrderId);
            Assert.Contains("…", pay.Note);
        }
        var last = orders[^1];
        Assert.Equal(10000m, (await OrderAsync(last)).PaidAmount);

        await using (var db = Fx.NewDb())
            Assert.Contains("Khách đã trả nợ", Error(await Sales(db, store).CancelSale(last)));

        // Phiếu cũ (trước khi có sổ phân bổ): vẫn chặn nhờ so «đã trả» với tiền thu lúc bán.
        await using (var db = Fx.NewDb())
            await db.PosDebtLedgerEntries.Where(e => e.StoreId == store && e.PartyType == PosDebtPaymentAlloc.PartyType)
                .ExecuteDeleteAsync();
        await using (var db = Fx.NewDb())
            Assert.Contains("Khách đã trả nợ", Error(await Sales(db, store).CancelSale(last)));
        Assert.Equal(PosSaleOrderStatus.Completed, (await OrderAsync(last)).Status);
    }

    // ── 9. Hình thức hoàn mặc định của đơn trả gộp = tiền mặt ──

    [Fact]
    public void Hinh_thuc_hoan_mac_dinh()
    {
        Assert.Equal("Tiền mặt", PosSalesController.DefaultRefundMethod("Tiền mặt + Chuyển khoản"));
        Assert.Equal("Tiền mặt", PosSalesController.DefaultRefundMethod(null));
        Assert.Equal("Tiền mặt", PosSalesController.DefaultRefundMethod("Ghi nợ"));
        Assert.Equal("Chuyển khoản", PosSalesController.DefaultRefundMethod("Chuyển khoản"));
    }

    [Fact]
    public async Task Tra_hang_don_tra_gop_khong_chon_hinh_thuc_thi_hoan_tien_mat()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Dép", PosProductType.Goods, 10, 20000, 50000);
        var order = await SellAsync(store, (p.Id, 2, 50000, null));
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == order.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(o => o.PaymentMethod, "Tiền mặt + Chuyển khoản"));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).ReturnSale(order.Id, new PosSalesController.ReturnSaleDto(
                [new PosSalesController.ReturnLineDto(p.Id, 1, null)], null, null))));
        var refund = Assert.Single(await CashAsync(store, $"{PosFinanceSyncHelper.CustomerReturnMarker}{order.Id}"));
        Assert.Equal(PaymentMethodType.Cash, refund.PaymentMethod);
        Assert.Null(refund.BankAccountId);
    }

    // ── 10. Trả từng cái dòng chia lẻ không hoàn quá tiền dòng ──

    [Fact]
    public async Task Tra_tung_cai_dong_chia_le_khong_hoan_qua_tien_dong()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Kem", PosProductType.Goods, 10, 500, 2000);
        // 3 × 2.000 = 6.000, giảm đơn 1.000 → khách trả 5.000; tiền hoàn 1 cái = 1.666,67 → 1.667.
        var order = await SellAsync(store, 1000, 0, (p.Id, 3, 2000, null));
        for (var i = 0; i < 3; i++)
            Assert.Null(Error(await ReturnAsync(store, order.Id, (p.Id, 1))));

        await using var db = Fx.NewDb();
        var refunds = await db.PosSaleReturnLines.Where(r => r.SaleOrderId == order.Id && !r.IsVoided)
            .OrderBy(r => r.CreatedAt).Select(r => r.RefundAmount).ToListAsync();
        Assert.Equal(5000m, refunds.Sum()); // trước đây 1.667 × 3 = 5.001
        Assert.Equal(1666m, refunds[^1]);
        var paidBack = (await CashAsync(store, $"{PosFinanceSyncHelper.CustomerReturnMarker}{order.Id}"))
            .Where(c => c.IsActive).Sum(c => c.Amount);
        Assert.Equal(5000m, paidBack);
        Assert.Equal(0m, (await OrderAsync(order.Id)).PaidAmount);
    }

    // ── 12. Trả hết đơn trả lại lượt voucher, hủy phiếu trả thì tính lại ──

    [Fact]
    public async Task Tra_het_don_tra_lai_luot_voucher_huy_phieu_tra_thi_tinh_lai()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 50, 4000, 10000);
        Guid voucherId;
        await using (var db = Fx.NewDb())
        {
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
                [new PosSalesController.SaleLineDto(p.Id, 2, null, 10000, null)],
                0, 15000, "Tiền mặt", null, null, null, VoucherCode: "GIAM5")));
        async Task<int> Used()
        {
            await using var db = Fx.NewDb();
            return (await db.PosVouchers.SingleAsync(v => v.Id == voucherId)).UsedCount;
        }
        Assert.Equal(1, await Used());

        Assert.Null(Error(await ReturnAsync(store, order.Id, (p.Id, 1))));
        Assert.Equal(1, await Used()); // trả một phần: voucher vẫn dùng
        Assert.Null(Error(await ReturnAsync(store, order.Id, (p.Id, 1))));
        Assert.Equal(0, await Used()); // trả hết: trả lại lượt

        // Số phiếu trả ngẫu nhiên → lấy phiếu lập sau cùng (phiếu đã trả lại lượt voucher).
        string lastReturnNo;
        await using (var db = Fx.NewDb())
            lastReturnNo = await db.PosSaleReturnLines.Where(r => r.SaleOrderId == order.Id && !r.IsVoided)
                .OrderByDescending(r => r.CreatedAt).Select(r => r.ReturnNo).FirstAsync();
        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).CancelReturn(order.Id, new PosSalesController.CancelSaleReturnDto(lastReturnNo)));
        Assert.Equal(1, await Used());
        // Hủy phiếu trả đầu (không trả lại lượt) thì không cộng thêm.
        string firstReturnNo;
        await using (var db = Fx.NewDb())
            firstReturnNo = await db.PosSaleReturnLines.Where(r => r.SaleOrderId == order.Id && !r.IsVoided)
                .Select(r => r.ReturnNo).FirstAsync();
        await using (var db = Fx.NewDb())
            Data(await Sales(db, store).CancelReturn(order.Id, new PosSalesController.CancelSaleReturnDto(firstReturnNo)));
        Assert.Equal(1, await Used());
    }
}
