using System.Text.Json;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using Xunit;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Lỗi Cao ở webhook chuyển khoản (báo cáo docs/phan-tich/chuyen-khoan-tingee-momo-20261213.md):
/// C1 loa MoMo không khóa giả mạo mã đơn · C2 hết lượt làm mất tiền · C3 chuyển bù sau khi thiếu · C4 chuyển trùng.
/// </summary>
public class PayWebhookHighFixTests
{
    static readonly Guid Store = Guid.NewGuid();
    const string ClientId = "CLI-PAYFIX";
    const string Speaker = "PAYFIXSPEAKER01";

    static ZKTecoDbContext NewDb() => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseInMemoryDatabase(Guid.NewGuid().ToString())
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .Options);

    static void SeedSettings(ZKTecoDbContext db, string? speakerKey = null)
    {
        var json = MomoSpeakerMapping.Serialize(null,
            [new MomoSpeakerMapping.SpeakerEntry(Speaker, null, speakerKey)]);
        db.PosPaymentGatewaySettings.Add(new PosPaymentGatewaySetting
        {
            Id = Guid.NewGuid(),
            StoreId = Store,
            TingeeEnabled = true,
            TingeeClientId = ClientId,
            TingeeWebhookSecret = "s",
            ExtraJson = json,
            IsActive = true,
        });
        db.SaveChanges();
        db.ChangeTracker.Clear();
    }

    static Guid SeedIntent(ZKTecoDbContext db, string ext, decimal amount, PosTransferPaymentIntentStatus status,
        string createdBy = "thu-ngan@qa", string? raw = null, Guid? saleOrderId = null, string? orderNo = null)
    {
        var id = Guid.NewGuid();
        db.PosTransferPaymentIntents.Add(new PosTransferPaymentIntent
        {
            Id = id,
            StoreId = Store,
            SaleOrderId = saleOrderId ?? Guid.NewGuid(),
            ExternalOrderId = ext,
            OrderNo = orderNo ?? ext,
            AmountExpected = amount,
            Provider = PosPaymentNotifyProvider.Tingee,
            Status = status,
            ProviderTransactionCode = status == PosTransferPaymentIntentStatus.Waiting ? null : "OLD-" + id.ToString("N")[..6],
            RawWebhookJson = raw,
            ExpiresAt = DateTime.UtcNow.AddMinutes(90),
            CreatedAt = DateTime.UtcNow.AddMinutes(-5),
            CreatedBy = createdBy,
            IsActive = true,
        });
        db.SaveChanges();
        db.ChangeTracker.Clear();
        return id;
    }

    static string Tingee(string tx, decimal amount, string content) =>
        JsonSerializer.Serialize(new { tx, amount, content });

    static string Momo(decimal money, string tranId) =>
        $"{{\"syncType\":\"SOUND_BOX\",\"syncData\":\"{{\\\"money\\\":\\\"{money:0}\\\",\\\"tran_id\\\":\\\"{tranId}\\\",\\\"store_id\\\":\\\"{Speaker}\\\",\\\"partner_code\\\":\\\"MOMO\\\"}}\"}}";

    static PosPaymentGatewayService Svc(ZKTecoDbContext db, FakeFulfill fulfill, bool credit = true) => new(
        db, new FakeRegistry(), new FakeCredit(credit), new FakePlatformCredit(), new FakePlatformTingee(),
        new FakeProvision(), fulfill, new FakeNotifications());

    static Task<WebhookProcessResult> Tx(PosPaymentGatewayService svc, string body) =>
        svc.ProcessWebhookAsync(PosPaymentNotifyProvider.Tingee, "sig", "ts", body, null);

    // --- C1: loa MoMo ---

    [Fact]
    public async Task Momo_keyless_tran_id_equal_to_cart_code_does_not_impersonate_the_order()
    {
        // Trước đây: tran_id dùng thẳng làm ExternalOrderId → POST «tiền về» với tran_id = mã giỏ là POS tự chốt + in.
        var db = NewDb();
        SeedSettings(db);
        var waiting = SeedIntent(db, "TMP01ABCD", 47000m, PosTransferPaymentIntentStatus.Waiting);
        var fulfill = new FakeFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, null, null, Momo(47000m, "TMP01ABCD"), null);

        Assert.Equal("00", res.ResponseCode);
        Assert.Empty(fulfill.Calls);
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waiting)).Status);
        var row = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "TMP01ABCD");
        Assert.Equal("MOMO-TMP01ABCD", row.ExternalOrderId);
        Assert.Null(row.OrderNo);
        Assert.True(PayFlags.Has(row.TransferContent, PayFlags.Unverified));
        Assert.True(PayFlags.NeedsCashier(row.TransferContent, row.Status));
    }

    [Fact]
    public async Task Momo_with_key_is_not_flagged_unverified()
    {
        var db = NewDb();
        SeedSettings(db, speakerKey: "khoa-dung");
        var fulfill = new FakeFulfill(db);

        await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, "khoa-dung", null, Momo(47000m, "T9"), null);

        var row = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "T9");
        Assert.Equal("MOMO-T9", row.ExternalOrderId);
        Assert.False(PayFlags.Has(row.TransferContent, PayFlags.Unverified));
    }

    // --- C2: hết lượt ---

    [Fact]
    public async Task Out_of_credit_still_records_money_but_does_not_auto_complete()
    {
        // Trước đây hết lượt → trả «xx», tiền không được ghi ở đâu, Tingee gửi lại mãi.
        var db = NewDb();
        SeedSettings(db);
        var waiting = SeedIntent(db, "TMP01AAAA", 50000m, PosTransferPaymentIntentStatus.Waiting);
        var fulfill = new FakeFulfill(db);

        var res = await Tx(Svc(db, fulfill, credit: false), Tingee("TX1", 50000m, "TMP01AAAA chuyen tien"));

        Assert.Equal("00", res.ResponseCode);
        Assert.Empty(fulfill.Calls);
        var row = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waiting);
        Assert.Equal(PosTransferPaymentIntentStatus.Confirmed, row.Status);
        Assert.True(PayFlags.Has(row.TransferContent, PayFlags.NoCredit));
        Assert.True(PayFlags.NeedsCashier(row.TransferContent, row.Status));
        Assert.True(await db.PosPaymentWebhookEvents.AsNoTracking().AnyAsync(e => e.EventType == "payment_no_credit"));
    }

    // --- C3: chuyển bù ---

    [Fact]
    public async Task Top_up_after_underpaid_completes_parent_with_total()
    {
        var db = NewDb();
        SeedSettings(db);
        var parent = SeedIntent(db, "TMP02BBBB", 100000m, PosTransferPaymentIntentStatus.Waiting);
        var fulfill = new FakeFulfill(db);
        var svc = Svc(db, fulfill);

        await Tx(svc, Tingee("TX1", 60000m, "TMP02BBBB"));
        Assert.Equal(PosTransferPaymentIntentStatus.Underpaid,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == parent)).Status);

        var res = await Tx(svc, Tingee("TX2", 40000m, "bu TMP02BBBB"));

        Assert.Equal("00", res.ResponseCode);
        var call = Assert.Single(fulfill.Calls);
        Assert.Equal(parent, call.IntentId);
        Assert.Equal(100000m, call.Paid);
        var topUp = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "TX2");
        Assert.True(PayFlags.Has(topUp.TransferContent, PayFlags.TopUp));
        Assert.Equal("TMP02BBBB", topUp.ExternalOrderId);
        Assert.Equal(PosTransferPaymentIntentStatus.Confirmed, topUp.Status);
    }

    [Fact]
    public async Task Two_small_top_ups_add_up()
    {
        var db = NewDb();
        SeedSettings(db);
        var parent = SeedIntent(db, "TMP03CCCC", 100000m, PosTransferPaymentIntentStatus.Waiting);
        var fulfill = new FakeFulfill(db);
        var svc = Svc(db, fulfill);

        await Tx(svc, Tingee("TX1", 50000m, "TMP03CCCC"));
        await Tx(svc, Tingee("TX2", 20000m, "TMP03CCCC"));
        Assert.Empty(fulfill.Calls);
        Assert.Equal(PosTransferPaymentIntentStatus.Underpaid,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "TX2")).Status);

        await Tx(svc, Tingee("TX3", 30000m, "TMP03CCCC"));

        var call = Assert.Single(fulfill.Calls);
        Assert.Equal(parent, call.IntentId);
        Assert.Equal(100000m, call.Paid);
        // Các lần bù trước không còn nằm ở «thiếu».
        Assert.Equal(PosTransferPaymentIntentStatus.Confirmed,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "TX2")).Status);
    }

    // --- C4: chuyển trùng ---

    [Fact]
    public async Task Second_payment_for_paid_intent_is_flagged_duplicate_and_not_fulfilled()
    {
        var db = NewDb();
        SeedSettings(db);
        var order = Guid.NewGuid();
        SeedIntent(db, "TMP04DDDD", 45000m, PosTransferPaymentIntentStatus.Completed, saleOrderId: order);
        var fulfill = new FakeFulfill(db);

        var res = await Tx(Svc(db, fulfill), Tingee("TX2", 45000m, "TMP04DDDD"));

        Assert.Equal("00", res.ResponseCode);
        Assert.Empty(fulfill.Calls);
        var dup = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "TX2");
        Assert.True(PayFlags.Has(dup.TransferContent, PayFlags.Duplicate));
        Assert.Equal(order, dup.SaleOrderId);
        Assert.True(PayFlags.NeedsCashier(dup.TransferContent, dup.Status));
    }

    [Fact]
    public async Task Unrelated_payment_without_code_is_not_treated_as_duplicate()
    {
        var db = NewDb();
        SeedSettings(db);
        SeedIntent(db, "TMP05EEEE", 45000m, PosTransferPaymentIntentStatus.Completed);
        var fulfill = new FakeFulfill(db);

        await Tx(Svc(db, fulfill), Tingee("TX9", 45000m, "chuyen tien an trua"));

        var row = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "TX9");
        Assert.False(PayFlags.Has(row.TransferContent, PayFlags.Duplicate));
        Assert.Null(row.SaleOrderId);
    }

    // --- TB1: gửi lặp đồng thời ---

    [Fact]
    public async Task Concurrent_repeats_of_same_momo_tran_id_create_one_intent()
    {
        // Trước đây 3 tin cùng tran_id gửi gần như cùng lúc → 2–3 lệnh, POS nhận nhiều sự kiện, loa đọc nhiều lần.
        var name = Guid.NewGuid().ToString();
        ZKTecoDbContext Ctx() => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(name)
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
            .Options);
        await using (var seed = Ctx()) SeedSettings(seed, speakerKey: "khoa");

        var results = await Task.WhenAll(Enumerable.Range(0, 3).Select(_ => Task.Run(async () =>
        {
            await using var db = Ctx();
            return await Svc(db, new FakeFulfill(db)).ProcessWebhookAsync(
                PosPaymentNotifyProvider.Momo, "khoa", null, Momo(12000m, "TB1-LAP"), null);
        })));

        await using var check = Ctx();
        Assert.Equal(1, await check.PosTransferPaymentIntents.AsNoTracking().CountAsync(x => x.ProviderTransactionCode == "TB1-LAP"));
        Assert.Single(results, r => !r.AlreadyProcessed);
    }

    // --- Cờ ---

    [Fact]
    public void Mark_keeps_review_marker_last_and_is_idempotent()
    {
        var s = PayFlags.Mark("ND abc #XL:da-xu-ly", PayFlags.Duplicate);
        s = PayFlags.Mark(s, PayFlags.Duplicate);
        Assert.EndsWith("#XL:da-xu-ly", s);
        Assert.Equal(1, s.Split(PayFlags.Duplicate).Length - 1);
        Assert.False(PayFlags.NeedsCashier("ND abc", PosTransferPaymentIntentStatus.Confirmed));
        Assert.True(PayFlags.NeedsCashier("ND abc", PosTransferPaymentIntentStatus.Underpaid));
    }

    // --- Fakes ---

    sealed class FakeTingeeProvider : IPaymentWebhookProvider
    {
        public PosPaymentNotifyProvider Provider => PosPaymentNotifyProvider.Tingee;
        public bool VerifySignature(string? signature, string? timestamp, string rawBody, string secretKey) => secretKey == "s";
        public PaymentWebhookPayload Parse(string rawBody)
        {
            using var doc = JsonDocument.Parse(rawBody);
            var r = doc.RootElement;
            var content = r.GetProperty("content").GetString();
            return new PaymentWebhookPayload(true, r.GetProperty("tx").GetString(),
                (content ?? "").Split(' ').FirstOrDefault(t => t.StartsWith("TMP")), ClientId, null, content,
                r.GetProperty("amount").GetDecimal(), DateTime.UtcNow, rawBody, null);
        }
    }

    sealed class FakeRegistry : IPaymentWebhookProviderRegistry
    {
        readonly MomoSpeakerWebhookProvider _momo = new();
        readonly FakeTingeeProvider _tingee = new();
        public IPaymentWebhookProvider Get(PosPaymentNotifyProvider provider) =>
            provider == PosPaymentNotifyProvider.Momo ? _momo : _tingee;
    }

    sealed class FakeFulfill(ZKTecoDbContext db) : IPosTingeePaidOrderService
    {
        public readonly List<(Guid IntentId, decimal? Paid)> Calls = [];
        public async Task<string?> TryFulfillConfirmedIntentAsync(
            PosTransferPaymentIntent intent, decimal? paidAmount,
            IHubContext<AttendanceHub>? hub, ISystemNotificationService notifications,
            CancellationToken ct = default)
        {
            Calls.Add((intent.Id, paidAmount));
            if (intent.SaleOrderId != null)
            {
                intent.Status = PosTransferPaymentIntentStatus.Completed;
                intent.CompletedAt = DateTime.UtcNow;
                await db.SaveChangesAsync(ct);
            }
            return null;
        }
        public Task<bool> IsTingeeEnabledAsync(Guid storeId, CancellationToken ct = default) => Task.FromResult(true);
        public Task<object?> BuildGuestPaymentAsync(Guid storeId, PosSaleOrder? order, decimal amount, string? tableLabel, bool paid, CancellationToken ct = default) => throw new NotImplementedException();
        public Task UpsertWaitingIntentAsync(Guid storeId, PosSaleOrder order, decimal amount, string? tableName, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<Guid?> ResolveReceiptBankIdAsync(Guid storeId, CancellationToken ct = default) => Task.FromResult<Guid?>(null);
    }

    sealed class FakeNotifications : ISystemNotificationService
    {
        public Task SendToUserAsync(Guid userId, Notification notification) => Task.CompletedTask;
        public Task SendToUsersAsync(IEnumerable<Guid> userIds, Notification notification) => Task.CompletedTask;
        public Task SendToAllAsync(Notification notification) => Task.CompletedTask;
        public Task CreateAndSendAsync(Guid? targetUserId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null) => Task.CompletedTask;
        public Task CreateAndSendToUsersAsync(IEnumerable<Guid> targetUserIds, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null, Guid? batchId = null) => Task.CompletedTask;
        public Task CreateAndSendToStoreEmployeesAsync(Guid storeId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null) => Task.CompletedTask;
    }

    sealed class FakeCredit(bool consume) : IPosNotificationCreditService
    {
        public Task<PosStoreNotificationCredit> GetOrCreateAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<NotificationCreditBalanceDto> GetBalanceAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<(bool ok, int balanceAfter, string? error)> TryConsumeOneAsync(Guid storeId, PosPaymentNotifyProvider provider, string providerTransactionCode, Guid? referenceId, string? note, CancellationToken ct = default) =>
            Task.FromResult((consume, consume ? 10 : 0, consume ? (string?)null : "Hết lượt"));
        public Task GrantAsync(Guid storeId, int creditCount, PosNotificationCreditLedgerSource source, Guid? referenceId, string? note, string? createdBy, CancellationToken ct = default) => throw new NotImplementedException();
    }

    sealed class FakePlatformCredit : IPosPlatformNotificationCreditService
    {
        public Task<PlatformCreditBalanceDto> GetBalanceAsync(CancellationToken ct = default) => throw new NotImplementedException();
        public Task TopUpAsync(int creditCount, decimal costPerCredit, string? note, string? actor, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<(bool ok, string? error)> TryAllocateToStoreAsync(Guid storeId, int creditCount, PosNotificationCreditLedgerSource storeLedgerSource, Guid? referenceId, string? note, string? actor, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<List<PlatformCreditLedgerDto>> ListLedgersAsync(int limit, CancellationToken ct = default) => throw new NotImplementedException();
    }

    sealed class FakePlatformTingee : IPosPlatformTingeeSettingService
    {
        public Task<PlatformTingeeSettingDto> GetSettingsAsync(CancellationToken ct = default) => throw new NotImplementedException();
        public Task<PlatformTingeeSettingDto> UpsertSettingsAsync(PlatformTingeeSettingUpsertRequest req, string? actor, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<string?> ResolveWebhookSecretAsync(CancellationToken ct = default) => Task.FromResult<string?>(null);
        public Task<TingeeOpenApiAuth> RequireOpenApiAuthAsync(CancellationToken ct = default) => throw new NotImplementedException();
        public string ResolveApiBaseUrl(PlatformTingeeSettingDto? settings = null) => throw new NotImplementedException();
        public Task<(string BankCode, string AccountNumber, string? AccountName)?> GetCreditReceiveAccountAsync(CancellationToken ct = default) =>
            Task.FromResult<(string BankCode, string AccountNumber, string? AccountName)?>(null);
    }

    sealed class FakeProvision : ITingeeMerchantProvisioningService
    {
        public Task<TingeeStoreProvisionDto> GetStatusAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<TingeeStoreProvisionDto> ProvisionAsync(Guid storeId, TingeeProvisionRequest req, string? actor, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<TingeeStoreProvisionDto> LinkBankAsync(Guid storeId, TingeeLinkBankRequest req, string? actor, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<TingeeStoreProvisionDto> ConfirmVaAsync(Guid storeId, TingeeConfirmVaRequest req, string? actor, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<TingeeStoreProvisionDto> CreateBankLinkSessionAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<List<TingeeVaAccountDto>> ListVaAccountsAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<TingeeStoreProvisionDto> ApplyVaAsync(Guid storeId, string vaAccountNumber, string? actor, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<List<TingeeSupportedBankDto>> ListSupportedBanksAsync(CancellationToken ct = default) => throw new NotImplementedException();
        public Task SyncVaQrDestinationAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
    }
}

/// <summary>
/// Giờ lệnh chuyển khoản (demopos 14/12: tiền về 21:48 nhưng màn Xác nhận chuyển khoản hiện 14:48). Cột giờ lưu UTC
/// kiểu không múi giờ → EF trả Kind=Unspecified → JSON thiếu «Z» → app hiểu là giờ máy, lùi 7 tiếng.
/// </summary>
public class TransferIntentUtcTimeTests
{
    [Fact]
    public void MapIntent_marks_db_times_as_utc_so_json_has_Z()
    {
        var at = new DateTime(2026, 12, 14, 14, 48, 52, DateTimeKind.Unspecified);
        var dto = PosPaymentGatewayService.MapIntent(new PosTransferPaymentIntent
        {
            Id = Guid.NewGuid(),
            ExternalOrderId = "161981479159",
            AmountExpected = 9800,
            Provider = PosPaymentNotifyProvider.Momo,
            Status = PosTransferPaymentIntentStatus.Confirmed,
            ConfirmedAt = at,
            ExpiresAt = at,
            CreatedAt = at,
        });

        Assert.Equal(DateTimeKind.Utc, dto.CreatedAt.Kind);
        Assert.Equal(DateTimeKind.Utc, dto.ConfirmedAt!.Value.Kind);
        Assert.Equal(DateTimeKind.Utc, dto.ExpiresAt.Kind);
        Assert.Equal(at.Ticks, dto.ConfirmedAt.Value.Ticks); // không dời giờ, chỉ gắn nhãn UTC
        Assert.Null(dto.CompletedAt);

        var opts = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        opts.Converters.Add(new ZKTecoADMS.Api.Serialization.UtcDateTimeJsonConverter());
        opts.Converters.Add(new ZKTecoADMS.Api.Serialization.NullableUtcDateTimeJsonConverter());
        var json = JsonSerializer.Serialize(dto, opts);
        Assert.Contains("\"confirmedAt\":\"2026-12-14T14:48:52.000Z\"", json);
    }

    [Fact]
    public void AsUtc_converts_local_and_keeps_utc()
    {
        var utc = new DateTime(2026, 12, 14, 14, 48, 0, DateTimeKind.Utc);
        Assert.Equal(utc, PosPaymentGatewayService.AsUtc(utc));
        Assert.Equal(utc, PosPaymentGatewayService.AsUtc(utc.ToLocalTime()));
        Assert.Equal(DateTimeKind.Utc, PosPaymentGatewayService.AsUtc(utc.ToLocalTime()).Kind);
        Assert.Null(PosPaymentGatewayService.AsUtc((DateTime?)null));
    }
}
