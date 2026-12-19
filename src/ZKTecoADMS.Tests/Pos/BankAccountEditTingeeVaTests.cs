using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Application.DTOs.Transactions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// (1) Màn «Sửa tài khoản NH» đổi được số tài khoản / ngân hàng (trước đây máy chủ bỏ qua).
/// (2) VA Tingee nhận theo ghi chú «Tingee VA» / tiền tố TGE — không còn coi «số có chữ» là VA:
/// STK thật có thể có chữ (MS00P…), VA Tingee có thể toàn số (BIDV 9935…).
/// </summary>
[Collection("pos-pg")]
public class BankAccountEditTingeeVaTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    sealed class NoNotifications : ISystemNotificationService
    {
        public Task SendToUserAsync(Guid userId, Notification notification) => Task.CompletedTask;
        public Task SendToUsersAsync(IEnumerable<Guid> userIds, Notification notification) => Task.CompletedTask;
        public Task SendToAllAsync(Notification notification) => Task.CompletedTask;
        public Task CreateAndSendAsync(Guid? targetUserId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null) => Task.CompletedTask;
        public Task CreateAndSendToUsersAsync(IEnumerable<Guid> targetUserIds, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null, Guid? batchId = null) => Task.CompletedTask;
        public Task CreateAndSendToStoreEmployeesAsync(Guid storeId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null) => Task.CompletedTask;
    }

    static BankAccountsController Bank(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new BankAccountsController(db), store);

    async Task<Guid> SeedBankAsync(Guid store, string number, bool isDefault = false, string? note = null)
    {
        var id = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.BankAccounts.Add(new BankAccount
        {
            Id = id, StoreId = store, AccountName = "CUA HANG", AccountNumber = number, BankCode = "970436",
            BankName = "Vietcombank", IsDefault = isDefault, IsActive = true, Note = note,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task SeedGatewayAsync(Guid store, string va)
    {
        await using var db = fx.NewDb();
        db.PosPaymentGatewaySettings.Add(new PosPaymentGatewaySetting
        {
            Id = Guid.NewGuid(), StoreId = store, TingeeVaAccountNumber = va, TingeeEnabled = true, IsActive = true,
        });
        await db.SaveChangesAsync();
    }

    async Task<BankAccount> RowAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.BankAccounts.IgnoreQueryFilters().AsNoTracking().SingleAsync(x => x.Id == id);
    }

    async Task<string?> GatewayVaAsync(Guid store)
    {
        await using var db = fx.NewDb();
        return (await db.PosPaymentGatewaySettings.SingleAsync(x => x.StoreId == store)).TingeeVaAccountNumber;
    }

    static string? ErrorOf<T>(ActionResult<AppResponse<T>> res)
    {
        var bad = Assert.IsType<BadRequestObjectResult>(res.Result);
        return Assert.IsType<AppResponse<T>>(bad.Value).Message;
    }

    // ── Quy tắc VA (không cần DB) ─────────────────────────────────────────

    [Theory]
    [InlineData("TGE123VCB", null, true)]
    [InlineData("tge123vcb", null, true)]
    [InlineData("9935364556", "Tingee VA", true)]   // VA BIDV toàn số — nhận theo ghi chú
    [InlineData("MS00P00000001519803", null, false)] // STK thật có chữ (tài khoản định danh)
    [InlineData("MS00P00000001519803", "Tingee", false)]
    [InlineData("1234567890", "Tingee", false)]
    public void Nhan_dien_VA_theo_ghi_chu_va_tien_to(string number, string? note, bool expected) =>
        Assert.Equal(expected, TingeeVaRules.IsVaRecord(number, note));

    [Fact]
    public void Giu_VA_chi_khi_so_moi_la_STK_that_khac_so()
    {
        Assert.True(TingeeVaRules.ShouldKeepVa("TGE1VCB", true, "MS00P123", false));    // STK có chữ không đè VA
        Assert.False(TingeeVaRules.ShouldKeepVa("TGE1VCB", true, "TGE2VCB", true));     // VA mới thay VA cũ
        Assert.False(TingeeVaRules.ShouldKeepVa("MS00P123", false, "1234567890", false)); // số cũ là STK thật → đổi
        Assert.False(TingeeVaRules.ShouldKeepVa("TGE1VCB", true, "tge1vcb", false));
        Assert.False(TingeeVaRules.ShouldKeepVa("", false, "1234567890", false));
    }

    // ── Sửa tài khoản đổi được số / ngân hàng ─────────────────────────────

    [Fact]
    public async Task Sua_tai_khoan_doi_duoc_so_va_ngan_hang()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var acc = await SeedBankAsync(store, "1234500000");
        await using (var db = fx.NewDb())
        {
            var res = await Bank(db, store).UpdateBankAccount(acc, new UpdateBankAccountDto
            {
                AccountName = "CUA HANG", AccountNumber = "ms00p-0000 0001519803", BankCode = "970407",
                BankName = "Techcombank", BankShortName = "Techcombank", IsActive = true,
            }, new NoNotifications());
            Assert.IsType<OkObjectResult>(res.Result);
        }
        var row = await RowAsync(acc);
        Assert.Equal("MS00P00000001519803", row.AccountNumber);
        Assert.Equal("970407", row.BankCode);
        Assert.Equal("Techcombank", row.BankName);

        // Máy cũ không gửi số / ngân hàng → giữ nguyên.
        await using (var db = fx.NewDb())
            await Bank(db, store).UpdateBankAccount(acc, new UpdateBankAccountDto { AccountName = "CUA HANG 2" },
                new NoNotifications());
        row = await RowAsync(acc);
        Assert.Equal("MS00P00000001519803", row.AccountNumber);
        Assert.Equal("970407", row.BankCode);
        Assert.Equal("CUA HANG 2", row.AccountName);
    }

    [Fact]
    public async Task Sua_so_sai_dinh_dang_hoac_trung_bi_tu_choi()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var acc = await SeedBankAsync(store, "1234500000");
        await SeedBankAsync(store, "AB12CD34000567");
        await using (var db = fx.NewDb())
        {
            var bad = await Bank(db, store).UpdateBankAccount(acc,
                new UpdateBankAccountDto { AccountName = "X", AccountNumber = "12345/678" }, new NoNotifications());
            Assert.Contains("chỉ gồm chữ và số", ErrorOf(bad));
            var dup = await Bank(db, store).UpdateBankAccount(acc,
                new UpdateBankAccountDto { AccountName = "X", AccountNumber = "ab12cd34000567" }, new NoNotifications());
            Assert.Contains("đã có trong cửa hàng", ErrorOf(dup));
        }
        Assert.Equal("1234500000", (await RowAsync(acc)).AccountNumber);
    }

    [Fact]
    public async Task VA_Tingee_khong_doi_so_duoc_va_giu_ghi_chu()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var va = await SeedBankAsync(store, "9935364556", note: TingeeVaRules.VaNote);
        await using (var db = fx.NewDb())
        {
            var res = await Bank(db, store).UpdateBankAccount(va,
                new UpdateBankAccountDto { AccountName = "X", AccountNumber = "9935364557", Note = "" }, new NoNotifications());
            Assert.Contains("VA Tingee", ErrorOf(res));
            var ok = await Bank(db, store).UpdateBankAccount(va,
                new UpdateBankAccountDto { AccountName = "X", Note = "ghi chu moi", IsActive = true }, new NoNotifications());
            Assert.IsType<OkObjectResult>(ok.Result);
        }
        var row = await RowAsync(va);
        Assert.Equal("9935364556", row.AccountNumber);
        Assert.Equal(TingeeVaRules.VaNote, row.Note);
    }

    [Fact]
    public async Task Doi_so_tai_khoan_cong_Tingee_dang_tro_thi_tro_sang_so_moi()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var acc = await SeedBankAsync(store, "1234500000");
        await SeedGatewayAsync(store, "1234500000");
        await using (var db = fx.NewDb())
            await Bank(db, store).UpdateBankAccount(acc,
                new UpdateBankAccountDto { AccountName = "X", AccountNumber = "1234500009", IsActive = true }, new NoNotifications());
        Assert.Equal("1234500009", await GatewayVaAsync(store));
    }

    // ── Đặt STK thật làm mặc định không đè VA (STK có chữ / VA toàn số) ───

    [Fact]
    public async Task STK_that_co_chu_lam_mac_dinh_khong_de_VA_toan_so()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await SeedBankAsync(store, "9935364556", note: TingeeVaRules.VaNote);
        var shop = await SeedBankAsync(store, "MS00P00000001519803");
        await SeedGatewayAsync(store, "9935364556");
        await using (var db = fx.NewDb())
            await Bank(db, store).SetDefaultBankAccount(shop, new NoNotifications());
        Assert.Equal("9935364556", await GatewayVaAsync(store));
    }

    [Fact]
    public async Task Cong_dang_tro_STK_that_co_chu_thi_doi_mac_dinh_van_cap_nhat()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await SeedBankAsync(store, "MS00P00000001519803");
        var other = await SeedBankAsync(store, "1234500000");
        await SeedGatewayAsync(store, "MS00P00000001519803");
        await using (var db = fx.NewDb())
            await Bank(db, store).SetDefaultBankAccount(other, new NoNotifications());
        // Trước đây «MS00P…» có chữ bị coi là VA → cổng kẹt ở số cũ, QR / báo có sai tài khoản.
        Assert.Equal("1234500000", await GatewayVaAsync(store));
    }
}
