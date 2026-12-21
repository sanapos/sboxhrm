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
/// Loa MoMo — tự xác nhận theo SỐ TIỀN (loa không gửi mã đơn): đúng 1 đơn chờ cùng số tiền trong 2 giờ →
/// tự hoàn tất + in; 0 hoặc ≥2 đơn → KHÔNG tự khớp, gắn cờ đối soát. Kèm test dựng/bóc VietQR động (CRC16).
/// </summary>
public class MomoAutoConfirmTests
{
    static readonly Guid Store = Guid.NewGuid();
    const string MomoStoreId = "bxxfyZF7mLFB6Hda";
    /// <summary>Khóa riêng của loa (loa không ký) — tự xác nhận chỉ chạy khi tin báo mang đúng khóa.</summary>
    const string SpeakerKey = "k-loa-quay-1";

    // --- VietQR động ---

    static readonly MomoVietQr.Template LoaTpl =
        new("971025", "PMC2535912800002348", MomoVietQr.DefaultService);

    [Fact]
    public void BuildDynamic_round_trips_through_parse()
    {
        var qr = MomoVietQr.BuildDynamic(LoaTpl, 50000m, "DEMOPOS01");
        // CRC đúng 4 ký tự hex cuối.
        Assert.Matches("[0-9A-F]{4}$", qr);
        var parsed = MomoVietQr.TryParseStatic(qr);
        Assert.NotNull(parsed);
        Assert.Equal(LoaTpl.BankBin, parsed!.BankBin);
        Assert.Equal(LoaTpl.AccountNumber, parsed.AccountNumber);
    }

    [Fact]
    public void Dynamic_qr_carries_amount_and_poi_12()
    {
        var qr = MomoVietQr.BuildDynamic(LoaTpl, 50000m, null);
        Assert.StartsWith("000201", qr);     // tag 00 = 01
        Assert.Contains("010212", qr);       // tag 01 = 12 (động)
        Assert.Contains("540550000", qr);    // tag 54 len 05 = "50000"
    }

    [Fact]
    public void Static_qr_has_poi_11_no_amount()
    {
        var qr = MomoVietQr.BuildDynamic(LoaTpl, 0m, null);
        Assert.Contains("010211", qr);       // tag 01 = 11 (tĩnh)
        Assert.DoesNotContain("5405", qr);
    }

    [Fact]
    public void Tampered_crc_fails_parse()
    {
        var qr = MomoVietQr.BuildDynamic(LoaTpl, 12000m, "ABC");
        var bad = qr[..^1] + (qr[^1] == '0' ? '1' : '0');
        Assert.Null(MomoVietQr.TryParseStatic(bad));
    }

    [Fact]
    public void Parse_rejects_non_vietqr()
    {
        Assert.Null(MomoVietQr.TryParseStatic("hello world"));
        Assert.Null(MomoVietQr.TryParseStatic(null));
        Assert.Null(MomoVietQr.TryParseStatic(""));
    }

    [Fact]
    public void Crc16_matches_known_vector()
    {
        // Vector CRC-16/CCITT-FALSE cho thân VietQR (đã có "6304").
        Assert.Equal("188F", MomoVietQr.Crc16("00020101021153037046304").ToString("X4"));
    }

    [Fact]
    public void AsciiNote_strips_accents_and_symbols()
    {
        Assert.Equal("Thanh toan POS DEMO", MomoVietQr.AsciiNote("Thanh toán POS #DEMO!"));
    }

    // --- Quyết định khớp + cờ đối soát ---

    [Theory]
    [InlineData(0, MomoAutoConfirm.MatchKind.NoMatch)]
    [InlineData(1, MomoAutoConfirm.MatchKind.Single)]
    [InlineData(2, MomoAutoConfirm.MatchKind.Duplicate)]
    [InlineData(5, MomoAutoConfirm.MatchKind.Duplicate)]
    public void Decide_by_count(int count, MomoAutoConfirm.MatchKind expected) =>
        Assert.Equal(expected, MomoAutoConfirm.Decide(count));

    [Fact]
    public void Mark_and_strip_flag_round_trip()
    {
        var marked = MomoAutoConfirm.Mark("MoMo T1 MOMO", MomoAutoConfirm.MatchKind.Single);
        Assert.True(MomoAutoConfirm.HasFlag(marked, MomoAutoConfirm.FlagSoftMatched));
        Assert.False(MomoAutoConfirm.HasFlag(marked, MomoAutoConfirm.FlagDuplicate));
        Assert.Equal("MoMo T1 MOMO", MomoAutoConfirm.StripFlag(marked));
        // Gắn lại cờ khác → không chồng 2 cờ.
        var re = MomoAutoConfirm.Mark(marked, MomoAutoConfirm.MatchKind.Duplicate);
        Assert.False(MomoAutoConfirm.HasFlag(re, MomoAutoConfirm.FlagSoftMatched));
        Assert.True(MomoAutoConfirm.HasFlag(re, MomoAutoConfirm.FlagDuplicate));
    }

    // --- Mẫu VietQR trong ExtraJson ---

    [Fact]
    public void ExtraJson_keeps_speakers_autoconfirm_and_vietqr()
    {
        var json = MomoSpeakerMapping.Serialize(null,
            [new MomoSpeakerMapping.SpeakerEntry(MomoStoreId, null)]);
        json = MomoSpeakerMapping.SetAutoConfirm(json, true);
        json = MomoSpeakerMapping.SetVietQr(json, LoaTpl, "RAWQR");

        Assert.True(MomoSpeakerMapping.IsAutoConfirmEnabled(json));
        Assert.True(MomoSpeakerMapping.HasMomoStoreId(json, MomoStoreId));
        var tpl = MomoSpeakerMapping.GetVietQr(json);
        Assert.Equal(LoaTpl.AccountNumber, tpl!.AccountNumber);

        // Tắt lại không mất speakers / vietqr.
        json = MomoSpeakerMapping.SetAutoConfirm(json, false);
        Assert.False(MomoSpeakerMapping.IsAutoConfirmEnabled(json));
        Assert.True(MomoSpeakerMapping.HasMomoStoreId(json, MomoStoreId));
        Assert.NotNull(MomoSpeakerMapping.GetVietQr(json));
    }

    // --- Webhook: tự xác nhận theo số tiền ---

    static ZKTecoDbContext NewDb() => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseInMemoryDatabase(Guid.NewGuid().ToString())
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .Options);

    static void SeedSettings(ZKTecoDbContext db, bool autoConfirm, bool tingee = true,
        Guid? store = null, Guid? branch = null, string speaker = MomoStoreId, string? key = SpeakerKey)
    {
        var json = MomoSpeakerMapping.Serialize(null,
            [new MomoSpeakerMapping.SpeakerEntry(speaker, branch, key)]);
        json = MomoSpeakerMapping.SetAutoConfirm(json, autoConfirm);
        db.PosPaymentGatewaySettings.Add(new PosPaymentGatewaySetting
        {
            Id = Guid.NewGuid(),
            StoreId = store ?? Store,
            TingeeEnabled = tingee,
            ExtraJson = json,
            IsActive = true,
        });
        db.SaveChanges();
        db.ChangeTracker.Clear();
    }

    static Guid SeedWaiting(ZKTecoDbContext db, decimal amount, string orderNo, DateTime? createdAt = null,
        Guid? saleOrderId = null, Guid? store = null)
    {
        var id = Guid.NewGuid();
        db.PosTransferPaymentIntents.Add(new PosTransferPaymentIntent
        {
            Id = id,
            StoreId = store ?? Store,
            SaleOrderId = saleOrderId ?? Guid.NewGuid(),
            ExternalOrderId = orderNo,
            OrderNo = orderNo,
            AmountExpected = amount,
            Provider = PosPaymentNotifyProvider.Tingee,
            Status = PosTransferPaymentIntentStatus.Waiting,
            ExpiresAt = DateTime.UtcNow.AddMinutes(90),
            CreatedAt = createdAt ?? DateTime.UtcNow,
            IsActive = true,
        });
        db.SaveChanges();
        db.ChangeTracker.Clear();
        return id;
    }

    static string Payload(decimal money, string tranId) =>
        $"{{\"syncType\":\"SOUND_BOX\",\"syncData\":\"{{\\\"money\\\":\\\"{money:0}\\\",\\\"tran_id\\\":\\\"{tranId}\\\",\\\"store_id\\\":\\\"{MomoStoreId}\\\",\\\"partner_code\\\":\\\"MOMO\\\"}}\"}}";

    static FakeFulfill NewFulfill(ZKTecoDbContext db) => new(db);

    static PosPaymentGatewayService Svc(ZKTecoDbContext db, FakeFulfill fulfill) => new(
        db,
        new FakeRegistry(),
        new FakeCredit(),
        new FakePlatformCredit(),
        new FakePlatformTingee(),
        new FakeProvision(),
        fulfill,
        new FakeNotifications());

    [Fact]
    public async Task AutoConfirm_off_does_not_fulfill_waiting_order()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: false);
        var waitingId = SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        // Đơn chờ còn nguyên — không tự khớp khi tắt.
        var waiting = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waitingId);
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting, waiting.Status);
        Assert.DoesNotContain(fulfill.Fulfilled, id => id == waitingId);
    }

    [Fact]
    public async Task AutoConfirm_single_amount_match_fulfills_and_flags_soft()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        var waitingId = SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        Assert.Contains(waitingId, fulfill.Fulfilled);
        var intent = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waitingId);
        Assert.Equal(PosTransferPaymentIntentStatus.Completed, intent.Status);
        Assert.Equal(PosPaymentNotifyProvider.Momo, intent.Provider);
        Assert.True(MomoAutoConfirm.HasFlag(intent.TransferContent, MomoAutoConfirm.FlagSoftMatched));
    }

    [Fact]
    public async Task AutoConfirm_duplicate_amount_does_not_fulfill_and_flags_dup()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        var a = SeedWaiting(db, 50000m, "HD01");
        var b = SeedWaiting(db, 50000m, "HD02");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        Assert.Empty(fulfill.Fulfilled);
        // Hai đơn chờ còn nguyên.
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == a)).Status);
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == b)).Status);
        // Giao dịch loa đứng riêng, gắn cờ trùng.
        var standalone = await db.PosTransferPaymentIntents.AsNoTracking()
            .FirstAsync(x => x.ProviderTransactionCode == "T1");
        Assert.True(MomoAutoConfirm.HasFlag(standalone.TransferContent, MomoAutoConfirm.FlagDuplicate));
    }

    [Fact]
    public async Task AutoConfirm_no_match_flags_none()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        SeedWaiting(db, 99000m, "HD01"); // số tiền khác
        var fulfill = NewFulfill(db);

        await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Empty(fulfill.Fulfilled);
        var standalone = await db.PosTransferPaymentIntents.AsNoTracking()
            .FirstAsync(x => x.ProviderTransactionCode == "T1");
        Assert.True(MomoAutoConfirm.HasFlag(standalone.TransferContent, MomoAutoConfirm.FlagNoMatch));
    }

    [Fact]
    public async Task AutoConfirm_ignores_waiting_older_than_window()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        SeedWaiting(db, 50000m, "HD01", createdAt: DateTime.UtcNow.AddHours(-3)); // quá 2 giờ
        var fulfill = NewFulfill(db);

        await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Empty(fulfill.Fulfilled);
        var standalone = await db.PosTransferPaymentIntents.AsNoTracking()
            .FirstAsync(x => x.ProviderTransactionCode == "T1");
        Assert.True(MomoAutoConfirm.HasFlag(standalone.TransferContent, MomoAutoConfirm.FlagNoMatch));
    }

    [Fact]
    public async Task Duplicate_tran_id_is_idempotent()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);
        var svc = Svc(db, fulfill);

        await svc.ProcessWebhookAsync(PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);
        var again = await svc.ProcessWebhookAsync(PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.True(again.AlreadyProcessed);
        Assert.Single(fulfill.Fulfilled); // chỉ khớp 1 lần
    }

    [Fact]
    public async Task Speaker_without_key_auto_assigns_the_single_live_qr_of_same_amount()
    {
        // 14/12 cửa hàng chọn «tự gán đơn» dù loa chưa có khóa (firmware chưa gửi được): đúng 1 QR còn hạn cùng số
        // tiền → tự gán + hoàn tất + in như loa có khóa.
        var db = NewDb();
        SeedSettings(db, autoConfirm: true, key: null);
        var waitingId = SeedWaiting(db, 9800m, "HD141220260002");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, null, null, Payload(9800m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        Assert.Equal(waitingId, Assert.Single(fulfill.Fulfilled));
        var row = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waitingId);
        Assert.Equal("T1", row.ProviderTransactionCode);
        Assert.False(PayFlags.Has(row.TransferContent, PayFlags.Unverified));
    }

    [Fact]
    public async Task Speaker_without_key_does_not_assign_an_expired_qr()
    {
        // Loa chưa khóa chỉ được gán QR còn hạn (khách đang quét) — lệnh chờ quá hạn không bị tin giả chốt.
        var db = NewDb();
        SeedSettings(db, autoConfirm: true, key: null);
        var waitingId = SeedWaiting(db, 50000m, "HD01");
        var w = await db.PosTransferPaymentIntents.AsTracking().FirstAsync(x => x.Id == waitingId);
        w.ExpiresAt = DateTime.UtcNow.AddMinutes(-1);
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, null, null, Payload(50000m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        Assert.Empty(fulfill.Fulfilled);
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waitingId)).Status);
        var standalone = await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.ProviderTransactionCode == "T1");
        Assert.True(PayFlags.Has(standalone.TransferContent, PayFlags.Unverified));
    }

    [Fact]
    public async Task Speaker_without_key_and_auto_confirm_off_never_assigns()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: false, key: null);
        var waitingId = SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, null, null, Payload(50000m, "T1"), null);

        Assert.Empty(fulfill.Fulfilled);
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waitingId)).Status);
        Assert.True(await db.PosTransferPaymentIntents.AsNoTracking().AnyAsync(x => x.ProviderTransactionCode == "T1"));
    }

    [Fact]
    public async Task Speaker_with_wrong_key_is_rejected()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        var waitingId = SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, "khoa-gia", null, Payload(50000m, "T1"), null);

        Assert.Empty(fulfill.Fulfilled);
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waitingId)).Status);
        Assert.False(await db.PosTransferPaymentIntents.AsNoTracking().AnyAsync(x => x.ProviderTransactionCode == "T1"));
    }

    [Fact]
    public void Saving_speakers_without_key_keeps_existing_key()
    {
        // Màn thiết lập chưa có ô khóa: lưu lại danh sách loa không được xóa khóa đã cấu hình.
        var json = MomoSpeakerMapping.Serialize(null, [new MomoSpeakerMapping.SpeakerEntry(MomoStoreId, null, SpeakerKey)]);
        json = MomoSpeakerMapping.Serialize(json, [new MomoSpeakerMapping.SpeakerEntry(MomoStoreId, Guid.NewGuid())]);
        Assert.Equal(SpeakerKey, MomoSpeakerMapping.FindKey(json, MomoStoreId));
        Assert.True(MomoSpeakerMapping.KeyMatches(SpeakerKey, SpeakerKey));
        Assert.False(MomoSpeakerMapping.KeyMatches(SpeakerKey, null));
    }

    // --- Tìm cửa hàng theo mã loa ---

    [Fact]
    public async Task Momo_only_store_without_tingee_still_matches()
    {
        // Cửa hàng chỉ dùng loa MoMo, không bật Tingee — trước đây bị từ chối «Store not configured».
        var db = NewDb();
        SeedSettings(db, autoConfirm: true, tingee: false);
        var waitingId = SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        Assert.Contains(waitingId, fulfill.Fulfilled);
    }

    [Fact]
    public async Task Unknown_speaker_does_not_fall_back_to_another_store()
    {
        // Mã loa lạ: trước đây rơi về «cửa hàng đầu tiên bật Tingee» → tiền ghi sang cửa hàng khác.
        var db = NewDb();
        SeedSettings(db, autoConfirm: true, speaker: "OTHERSPEAKER0001");
        var waitingId = SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("09", res.ResponseCode);
        Assert.Empty(fulfill.Fulfilled);
        Assert.Equal(PosTransferPaymentIntentStatus.Waiting,
            (await db.PosTransferPaymentIntents.AsNoTracking().FirstAsync(x => x.Id == waitingId)).Status);
    }

    [Fact]
    public async Task Speaker_routes_to_its_own_store_not_first_one()
    {
        var db = NewDb();
        var otherStore = Guid.NewGuid();
        SeedSettings(db, autoConfirm: true, store: otherStore, speaker: "OTHERSPEAKER0001");
        SeedSettings(db, autoConfirm: true);
        var otherWaiting = SeedWaiting(db, 50000m, "HDX", store: otherStore);
        var mine = SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        Assert.Equal(Store, res.StoreId);
        Assert.Contains(mine, fulfill.Fulfilled);
        Assert.DoesNotContain(otherWaiting, fulfill.Fulfilled);
    }

    [Fact]
    public async Task Speaker_code_claimed_by_two_stores_is_rejected()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        SeedSettings(db, autoConfirm: true, store: Guid.NewGuid());
        SeedWaiting(db, 50000m, "HD01");
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("09", res.ResponseCode);
        Assert.Empty(fulfill.Fulfilled);
    }

    static Guid SeedOrder(ZKTecoDbContext db, Guid? branchId,
        PosSaleOrderStatus status = PosSaleOrderStatus.Draft)
    {
        var id = Guid.NewGuid();
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = id,
            StoreId = Store,
            BranchId = branchId,
            OrderNo = "HD" + id.ToString("N")[..4],
            Status = status,
            IsActive = true,
        });
        db.SaveChanges();
        db.ChangeTracker.Clear();
        return id;
    }

    [Fact]
    public async Task Branch_speaker_skips_waiting_order_of_other_branch()
    {
        // Loa chi nhánh B: đơn chờ cùng số tiền ở chi nhánh A không được chốt (trước đây không lọc chi nhánh).
        var db = NewDb();
        var branchA = Guid.NewGuid();
        var branchB = Guid.NewGuid();
        SeedSettings(db, autoConfirm: true, branch: branchB);
        var orderA = SeedOrder(db, branchA);
        var orderB = SeedOrder(db, branchB);
        var waitingA = SeedWaiting(db, 50000m, "HDA", saleOrderId: orderA);
        var waitingB = SeedWaiting(db, 50000m, "HDB", saleOrderId: orderB);
        var fulfill = NewFulfill(db);

        var res = await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Equal("00", res.ResponseCode);
        // Chỉ còn 1 đơn cùng chi nhánh → khớp đúng đơn B (không báo «trùng số tiền»).
        Assert.Contains(waitingB, fulfill.Fulfilled);
        Assert.DoesNotContain(waitingA, fulfill.Fulfilled);
    }

    [Fact]
    public async Task Abandoned_waiting_of_order_paid_otherwise_is_not_matched()
    {
        // Thu ngân chọn CK (tạo lệnh chờ) rồi đổi sang tiền mặt → đơn Completed, lệnh vẫn Waiting.
        // Tiền loa cùng số tiền của khách khác phải chốt đơn đang chờ thật, không khớp vào đơn đã thu.
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        var paidCash = SeedOrder(db, null, PosSaleOrderStatus.Completed);
        var open = SeedOrder(db, null);
        var stale = SeedWaiting(db, 50000m, "HDA", saleOrderId: paidCash);
        var real = SeedWaiting(db, 50000m, "HDB", saleOrderId: open);
        var fulfill = NewFulfill(db);

        await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Contains(real, fulfill.Fulfilled);
        Assert.DoesNotContain(stale, fulfill.Fulfilled);
    }

    [Fact]
    public async Task Abandoned_waiting_only_gives_no_match_not_false_paid()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        var paidCash = SeedOrder(db, null, PosSaleOrderStatus.Completed);
        var stale = SeedWaiting(db, 50000m, "HDA", saleOrderId: paidCash);
        var fulfill = NewFulfill(db);

        await Svc(db, fulfill).ProcessWebhookAsync(
            PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);

        Assert.Empty(fulfill.Fulfilled);
        var standalone = await db.PosTransferPaymentIntents.AsNoTracking()
            .FirstAsync(x => x.ProviderTransactionCode == "T1");
        Assert.True(MomoAutoConfirm.HasFlag(standalone.TransferContent, MomoAutoConfirm.FlagNoMatch));
    }

    [Fact]
    public async Task Report_list_carries_received_amount_and_order_status()
    {
        var db = NewDb();
        SeedSettings(db, autoConfirm: true);
        var open = SeedOrder(db, null);
        var waiting = SeedWaiting(db, 50000m, "HDB", saleOrderId: open);
        var svc = Svc(db, NewFulfill(db));
        await svc.ProcessWebhookAsync(PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(50000m, "T1"), null);
        await svc.ProcessWebhookAsync(PosPaymentNotifyProvider.Momo, SpeakerKey, null, Payload(12000m, "T2"), null);

        var list = await svc.ListTransferIntentsAsync(Store, null, 100);

        var matched = list.Single(x => x.Id == waiting);
        Assert.Equal(50000m, matched.AmountReceived);
        Assert.Equal("Draft", matched.OrderStatus); // đơn giả không bị FakeFulfill đổi trạng thái
        var noOrder = list.Single(x => x.ProviderTransactionCode == "T2");
        Assert.Equal(12000m, noOrder.AmountReceived);
        Assert.Null(noOrder.OrderStatus);
        Assert.True(noOrder.Standalone);
        Assert.False(matched.Standalone);
    }

    // --- Fakes ---

    sealed class FakeRegistry : IPaymentWebhookProviderRegistry
    {
        readonly MomoSpeakerWebhookProvider _momo = new();
        public IPaymentWebhookProvider Get(PosPaymentNotifyProvider provider) => _momo;
    }

    sealed class FakeFulfill(ZKTecoDbContext db) : IPosTingeePaidOrderService
    {
        public readonly List<Guid> Fulfilled = [];
        public async Task<string?> TryFulfillConfirmedIntentAsync(
            PosTransferPaymentIntent intent, decimal? paidAmount,
            IHubContext<AttendanceHub>? hub, ISystemNotificationService notifications,
            CancellationToken ct = default)
        {
            // Mô phỏng Tingee: chỉ đơn có SaleOrderId mới hoàn tất được (bản thật tự SaveChanges).
            if (intent.SaleOrderId != null)
            {
                Fulfilled.Add(intent.Id);
                intent.Status = PosTransferPaymentIntentStatus.Completed;
                intent.CompletedAt = DateTime.UtcNow;
                await db.SaveChangesAsync(ct);
            }
            return null;
        }
        public Task<bool> IsTingeeEnabledAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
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

    sealed class FakeCredit : IPosNotificationCreditService
    {
        public Task<PosStoreNotificationCredit> GetOrCreateAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<NotificationCreditBalanceDto> GetBalanceAsync(Guid storeId, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<(bool ok, int balanceAfter, string? error)> TryConsumeOneAsync(Guid storeId, PosPaymentNotifyProvider provider, string providerTransactionCode, Guid? referenceId, string? note, CancellationToken ct = default) => throw new NotImplementedException();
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
        public Task<string?> ResolveWebhookSecretAsync(CancellationToken ct = default) => throw new NotImplementedException();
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
