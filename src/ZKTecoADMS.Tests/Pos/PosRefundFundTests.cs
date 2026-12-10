using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Hoàn tiền trả hàng phải rút từ đúng quỹ tiền đã vào: đơn chuyển khoản vào tài khoản X → phiếu chi gắn X.
/// Trước đây phiếu chi không gắn tài khoản → X giữ nguyên số dư, dòng «chưa gán tài khoản» bị âm.
/// </summary>
public class PosRefundFundTests
{
    readonly Guid _store = Guid.NewGuid();
    readonly Guid _user = Guid.NewGuid();
    readonly ZKTecoDbContext _db;

    public PosRefundFundTests()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        _db = services.BuildServiceProvider().CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();
    }

    async Task<PosSaleOrder> CompletedOrderAsync(params PosFinanceSyncHelper.SalePaymentSync[] pays)
    {
        var order = new PosSaleOrder
        {
            Id = Guid.NewGuid(), StoreId = _store, OrderNo = "HD0001", Status = PosSaleOrderStatus.Completed,
            Total = pays.Sum(p => p.Amount), PaidAmount = pays.Sum(p => p.Amount),
            PaymentMethod = string.Join(" + ", pays.Select(p => p.PaymentMethod)),
            SaleDate = DateTime.UtcNow, CreatedAt = DateTime.UtcNow, IsActive = true,
        };
        _db.PosSaleOrders.Add(order);
        await PosFinanceSyncHelper.SyncSaleOnCompleteAsync(_db, order, _user, pays);
        await _db.SaveChangesAsync();
        _db.ChangeTracker.Clear();
        return order;
    }

    async Task<CashTransaction> RefundAsync(PosSaleOrder order, string method)
    {
        await PosFinanceSyncHelper.SyncCustomerReturnAsync(_db, order, "TH0001", 50_000m, method, _user);
        await _db.SaveChangesAsync();
        return await _db.CashTransactions.AsNoTracking()
            .SingleAsync(c => c.Type == CashTransactionType.Expense);
    }

    [Fact]
    public async Task Transfer_refund_comes_out_of_the_receiving_bank_account()
    {
        var bank = Guid.NewGuid();
        var order = await CompletedOrderAsync(
            new PosFinanceSyncHelper.SalePaymentSync(100_000m, "BIDV 12345678", bank));

        var refund = await RefundAsync(order, "Chuyển khoản");

        Assert.Equal(PaymentMethodType.BankTransfer, refund.PaymentMethod);
        Assert.Equal(bank, refund.BankAccountId);
    }

    [Fact]
    public async Task Cash_refund_of_split_order_stays_in_the_drawer()
    {
        var bank = Guid.NewGuid();
        var order = await CompletedOrderAsync(
            new PosFinanceSyncHelper.SalePaymentSync(60_000m, "Tiền mặt", null),
            new PosFinanceSyncHelper.SalePaymentSync(40_000m, "Vietcombank 0123456789", bank));

        var refund = await RefundAsync(order, "Tiền mặt");

        Assert.Equal(PaymentMethodType.Cash, refund.PaymentMethod);
        Assert.Null(refund.BankAccountId);
    }
}
