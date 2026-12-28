using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

public interface IPosPaymentGatewayService
{
    Task<PaymentGatewaySettingDto?> GetSettingsAsync(Guid storeId, CancellationToken ct = default);
    Task<PaymentGatewaySettingDto> UpsertSettingsAsync(
        Guid storeId, PaymentGatewaySettingUpsertRequest req, string? actor, CancellationToken ct = default);
    Task<NotificationCreditPurchaseDto> CreateCreditPurchaseAsync(
        Guid storeId, CreateCreditPurchaseRequest req, string? actor, CancellationToken ct = default);
    Task<List<NotificationCreditPurchaseDto>> ListCreditPurchasesAsync(
        Guid storeId, string? status, int limit, CancellationToken ct = default);
    Task<NotificationCreditPurchaseDto?> GetCreditPurchaseAsync(
        Guid storeId, Guid id, CancellationToken ct = default);
    Task<TransferPaymentIntentDto> CreateTransferIntentAsync(
        Guid storeId, CreateTransferIntentRequest req, string? actor, CancellationToken ct = default);
    Task<List<TransferPaymentIntentDto>> ListTransferIntentsAsync(
        Guid storeId, string? status, int limit,
        DateTime? from = null, DateTime? to = null, CancellationToken ct = default);
    Task<TransferPaymentIntentDto?> GetTransferIntentAsync(
        Guid storeId, Guid id, CancellationToken ct = default);
    Task<WebhookProcessResult> ProcessWebhookAsync(
        PosPaymentNotifyProvider provider,
        string? signature,
        string? timestamp,
        string rawBody,
        IHubContext<AttendanceHub>? hub,
        CancellationToken ct = default);
}

public sealed record PaymentGatewaySettingUpsertRequest(
    string? DefaultTransferProvider,
    bool? TingeeEnabled,
    string? TingeeClientId,
    string? TingeeSecretKey,
    string? TingeeVaAccountNumber,
    string? TingeeMerchantId,
    string? TingeeShopId,
    string? TingeeWebhookSecret);

/// <summary>
/// Mã merchant / shop Tingee do SBOX cấp (Super Admin: «Tạo merchant Tingee» — admin/tingee-provision). Người dùng
/// cửa hàng không được ghi: màn «Cổng thanh toán» tải cấu hình lỗi (mạng / 403) từng gửi chuỗi rỗng → xóa mất
/// merchant, Tingee ngừng báo tiền về.
/// </summary>
public static class PaymentGatewaySettingsGuard
{
    public static PaymentGatewaySettingUpsertRequest ForStoreUser(PaymentGatewaySettingUpsertRequest req, bool isSuperAdmin) =>
        isSuperAdmin ? req : req with { TingeeMerchantId = null, TingeeShopId = null };
}

public sealed record CreateTransferIntentRequest(
    Guid? SaleOrderId,
    string ExternalOrderId,
    string? OrderNo,
    decimal AmountExpected,
    string? Provider,
    string? TableName,
    int ExpireMinutes = 30);

public sealed record CreateCreditPurchaseRequest(
    Guid PackageId,
    string? Note,
    string? ExternalPaymentRef = null);

public sealed class PosPaymentGatewayService(
    ZKTecoDbContext db,
    IPaymentWebhookProviderRegistry providerRegistry,
    IPosNotificationCreditService creditService,
    IPosPlatformNotificationCreditService platformCreditService,
    IPosPlatformTingeeSettingService platformTingeeService,
    ITingeeMerchantProvisioningService tingeeProvision,
    IPosTingeePaidOrderService tingeePaidOrders,
    ISystemNotificationService notifications,
    ILogger<PosPaymentGatewayService>? logger = null) : IPosPaymentGatewayService
{
    public async Task<PaymentGatewaySettingDto?> GetSettingsAsync(Guid storeId, CancellationToken ct = default)
    {
        var s = await db.PosPaymentGatewaySettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        if (s != null && s.TingeeEnabled && !string.IsNullOrWhiteSpace(s.TingeeMerchantId))
        {
            var va = (s.TingeeVaAccountNumber ?? "").Trim();
            // Chưa có số VA (đang trỏ STK thật — có thể có chữ) → hỏi Tingee lấy VA.
            if (va.Length == 0 || !await TingeeVaRules.IsStoreVaAsync(db, storeId, va, ct))
            {
                await tingeeProvision.SyncVaQrDestinationAsync(storeId, ct);
                s = await db.PosPaymentGatewaySettings.AsNoTracking()
                    .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
            }
        }
        var platform = await platformTingeeService.GetSettingsAsync(ct);
        return s == null ? null : MapSetting(s, platform);
    }

    public async Task<PaymentGatewaySettingDto> UpsertSettingsAsync(
        Guid storeId, PaymentGatewaySettingUpsertRequest req, string? actor, CancellationToken ct = default)
    {
        var row = await db.PosPaymentGatewaySettings.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        if (row == null)
        {
            row = new PosPaymentGatewaySetting
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                IsActive = true,
                CreatedBy = actor,
            };
            db.PosPaymentGatewaySettings.Add(row);
        }

        if (!string.IsNullOrWhiteSpace(req.DefaultTransferProvider) &&
            Enum.TryParse<PosPaymentNotifyProvider>(req.DefaultTransferProvider, true, out var prov))
            row.DefaultTransferProvider = prov;
        if (req.TingeeEnabled.HasValue) row.TingeeEnabled = req.TingeeEnabled.Value;
        if (req.TingeeVaAccountNumber != null)
        {
            var incoming = req.TingeeVaAccountNumber.Trim();
            var current = (row.TingeeVaAccountNumber ?? "").Trim();
            // Số VA Tingee cấp riêng cho từng cửa hàng: khai VA của cửa hàng khác (in trên QR của họ) thì chuyển khoản
            // không khớp đơn của họ bị ghi vào cửa hàng này. Số tài khoản ngân hàng thật vẫn được dùng chung (chuỗi).
            if (incoming.Length > 0 && TingeeVaRules.LooksLikeVa(incoming)
                && !string.Equals(incoming, current, StringComparison.OrdinalIgnoreCase))
            {
                var lowerVa = incoming.ToLower();
                var usedElsewhere = await db.PosPaymentGatewaySettings.AsNoTracking().AnyAsync(x =>
                    x.StoreId != storeId && x.Deleted == null && x.TingeeVaAccountNumber != null
                    && x.TingeeVaAccountNumber.ToLower() == lowerVa, ct);
                if (usedElsewhere)
                    throw new InvalidOperationException("Số VA này thuộc cửa hàng khác — dùng VA Tingee cấp cho cửa hàng của bạn");
            }
            var keepVa = TingeeVaRules.ShouldKeepVa(
                current, await TingeeVaRules.IsStoreVaAsync(db, storeId, current, ct),
                incoming, await TingeeVaRules.IsStoreVaAsync(db, storeId, incoming, ct));
            if (!keepVa)
                row.TingeeVaAccountNumber = incoming;
        }
        if (req.TingeeMerchantId != null) row.TingeeMerchantId = req.TingeeMerchantId.Trim();
        if (req.TingeeShopId != null) row.TingeeShopId = req.TingeeShopId.Trim();
        if (string.IsNullOrWhiteSpace(row.TingeeVaAccountNumber))
        {
            var defaultBank = await db.BankAccounts.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.IsDefault && x.IsActive && x.Deleted == null)
                .Select(x => x.AccountNumber)
                .FirstOrDefaultAsync(ct);
            if (!string.IsNullOrWhiteSpace(defaultBank))
                row.TingeeVaAccountNumber = defaultBank.Trim();
        }
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = actor;
        await db.SaveChangesAsync(ct);
        if (row.TingeeEnabled)
            await tingeeProvision.SyncVaQrDestinationAsync(storeId, ct);
        var platform = await platformTingeeService.GetSettingsAsync(ct);
        return MapSetting(row, platform);
    }

    public async Task<NotificationCreditPurchaseDto> CreateCreditPurchaseAsync(
        Guid storeId, CreateCreditPurchaseRequest req, string? actor, CancellationToken ct = default)
    {
        var pkg = await db.PosNotificationCreditPackages.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == req.PackageId && x.IsActive && x.IsPublic && x.Deleted == null, ct);
        if (pkg == null)
            throw new InvalidOperationException("Không tìm thấy gói credit đang mở bán");

        // Tiền mua gói trả cho SBOX: QR trỏ VA của SBOX. Trước đây app dựng QR vào tài khoản CỬA HÀNG → cửa hàng tự
        // chuyển tiền cho mình mà vẫn được cộng lượt rút từ kho SBOX.
        var payTo = await platformTingeeService.GetCreditReceiveAccountAsync(ct)
            ?? throw new InvalidOperationException(
                "SBOX chưa cấu hình tài khoản nhận tiền mua gói — vui lòng liên hệ SBOX để mua lượt");

        var pool = await platformCreditService.GetBalanceAsync(ct);
        if (pool.RemainingCount < pkg.CreditCount)
            throw new InvalidOperationException(
                $"Kho Sbox không đủ lượt để bán gói này (còn {pool.RemainingCount}, cần {pkg.CreditCount})");

        // Mã đối soát luôn do máy chủ sinh: webhook dò mã này trong nội dung chuyển khoản của MỌI cửa hàng —
        // mã client tự chọn (vd. «CK», tên món) có thể khớp nhầm giao dịch của cửa hàng khác.
        var paymentRef = $"CRD{DateTime.UtcNow:yyyyMMddHHmmss}{Random.Shared.Next(1000, 9999)}";

        var existing = await db.PosNotificationCreditPurchases.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId
                && x.ExternalPaymentRef == paymentRef
                && x.Deleted == null, ct);
        if (existing != null)
            return MapPurchase(existing, pkg.Name) with
            {
                PayBankCode = payTo.BankCode, PayAccountNumber = payTo.AccountNumber, PayAccountName = payTo.AccountName,
            };

        var row = new PosNotificationCreditPurchase
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            PackageId = pkg.Id,
            CreditCount = pkg.CreditCount,
            AmountPaid = pkg.Price,
            Status = PosNotificationCreditPurchaseStatus.Pending,
            ExternalPaymentRef = paymentRef,
            Note = req.Note?.Trim(),
            IsActive = true,
            CreatedBy = actor,
        };
        db.PosNotificationCreditPurchases.Add(row);
        await db.SaveChangesAsync(ct);
        return MapPurchase(row, pkg.Name) with
        {
            PayBankCode = payTo.BankCode, PayAccountNumber = payTo.AccountNumber, PayAccountName = payTo.AccountName,
        };
    }

    public async Task<List<NotificationCreditPurchaseDto>> ListCreditPurchasesAsync(
        Guid storeId, string? status, int limit, CancellationToken ct = default)
    {
        limit = Math.Clamp(limit, 1, 100);
        var q = db.PosNotificationCreditPurchases.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .Include(x => x.Package)
            .AsQueryable();
        if (!string.IsNullOrWhiteSpace(status) &&
            Enum.TryParse<PosNotificationCreditPurchaseStatus>(status, true, out var st))
            q = q.Where(x => x.Status == st);
        var rows = await q.OrderByDescending(x => x.CreatedAt).Take(limit).ToListAsync(ct);
        return rows.Select(x => MapPurchase(x, x.Package?.Name)).ToList();
    }

    public async Task<NotificationCreditPurchaseDto?> GetCreditPurchaseAsync(
        Guid storeId, Guid id, CancellationToken ct = default)
    {
        var row = await db.PosNotificationCreditPurchases.AsNoTracking()
            .Include(x => x.Package)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null, ct);
        return row == null ? null : MapPurchase(row, row.Package?.Name);
    }

    public async Task<TransferPaymentIntentDto> CreateTransferIntentAsync(
        Guid storeId, CreateTransferIntentRequest req, string? actor, CancellationToken ct = default)
    {
        var externalId = req.ExternalOrderId.Trim();
        if (externalId.Length == 0)
            throw new InvalidOperationException("Thiếu mã đơn (ExternalOrderId)");

        var provider = PosPaymentNotifyProvider.Tingee;
        if (!string.IsNullOrWhiteSpace(req.Provider) &&
            Enum.TryParse<PosPaymentNotifyProvider>(req.Provider, true, out var p))
            provider = p;

        var existing = await db.PosTransferPaymentIntents.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.ExternalOrderId == externalId
                && x.Status == PosTransferPaymentIntentStatus.Waiting && x.Deleted == null, ct);
        if (existing != null)
        {
            existing.AmountExpected = req.AmountExpected;
            existing.OrderNo = req.OrderNo?.Trim();
            existing.TableName = req.TableName?.Trim();
            existing.ExpiresAt = DateTime.UtcNow.AddMinutes(Math.Clamp(req.ExpireMinutes, 5, 120));
            existing.UpdatedAt = DateTime.UtcNow;
            existing.UpdatedBy = actor;
            if (req.SaleOrderId.HasValue) existing.SaleOrderId = req.SaleOrderId;
            await db.SaveChangesAsync(ct);
            return MapIntent(existing);
        }

        var intent = new PosTransferPaymentIntent
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SaleOrderId = req.SaleOrderId,
            ExternalOrderId = externalId,
            OrderNo = req.OrderNo?.Trim(),
            AmountExpected = req.AmountExpected,
            Provider = provider,
            Status = PosTransferPaymentIntentStatus.Waiting,
            ExpiresAt = DateTime.UtcNow.AddMinutes(Math.Clamp(req.ExpireMinutes, 5, 120)),
            TableName = req.TableName?.Trim(),
            IsActive = true,
            CreatedBy = actor,
        };
        db.PosTransferPaymentIntents.Add(intent);
        await db.SaveChangesAsync(ct);
        return MapIntent(intent);
    }

    public async Task<List<TransferPaymentIntentDto>> ListTransferIntentsAsync(
        Guid storeId, string? status, int limit,
        DateTime? from = null, DateTime? to = null, CancellationToken ct = default)
    {
        // Báo cáo đối soát cần khoảng thời gian → nới trần khi có from/to.
        limit = Math.Clamp(limit, 1, 2000);
        var q = db.PosTransferPaymentIntents.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null);
        // App gửi mốc UTC kèm «Z» (bind ra Kind=Local theo múi giờ máy chủ) → quy về UTC dạng Unspecified như cột.
        if (from.HasValue)
        {
            var f = DateTime.SpecifyKind(AsUtc(from.Value), DateTimeKind.Unspecified);
            q = q.Where(x => x.CreatedAt >= f);
        }
        if (to.HasValue)
        {
            var t = DateTime.SpecifyKind(AsUtc(to.Value), DateTimeKind.Unspecified);
            q = q.Where(x => x.CreatedAt <= t);
        }
        if (!string.IsNullOrWhiteSpace(status) &&
            Enum.TryParse<PosTransferPaymentIntentStatus>(status, true, out var st))
            q = q.Where(x => x.Status == st);
        var rows = await q.OrderByDescending(x => x.CreatedAt).Take(limit).ToListAsync(ct);

        // Trạng thái đơn gắn với lệnh: phân biệt «tiền về đã chốt đơn» / «tiền về nhưng đơn còn mở» / «đơn đã thu
        // cách khác» (lệnh chờ bỏ dở) / «tiền về cho đơn đã hủy». Bỏ bộ lọc chi nhánh: báo cáo xem cả cửa hàng.
        var orderIds = rows.Where(r => r.SaleOrderId != null).Select(r => r.SaleOrderId!.Value).Distinct().ToList();
        // Lệnh chưa gắn mã đơn (POS tạo lúc đơn nháp chưa lưu) → tra theo số đơn. Bỏ số nháp «TMP{ô}»: dùng lại
        // cho mọi đơn của cùng ô, tra theo nó sẽ ra nhầm đơn khác.
        var orderNos = rows.Where(r => r.SaleOrderId == null && !string.IsNullOrWhiteSpace(r.OrderNo)
                && !Controllers.PosDraftInvoiceSlots.IsTempOrderNo(r.OrderNo!.Trim()))
            .Select(r => r.OrderNo!.Trim()).Distinct().ToList();
        var found = (orderIds.Count == 0 && orderNos.Count == 0)
            ? []
            : await db.PosSaleOrders.IgnoreQueryFilters().AsNoTracking()
                .Where(o => o.StoreId == storeId && o.Deleted == null
                    && (orderIds.Contains(o.Id) || orderNos.Contains(o.OrderNo)))
                .Select(o => new { o.Id, o.OrderNo, o.Status, o.PaymentMethod, o.CreatedAt })
                .ToListAsync(ct);
        var byId = found.ToDictionary(o => o.Id);
        var byNo = found.GroupBy(o => o.OrderNo)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(o => o.CreatedAt).First());

        return rows.Select(r =>
        {
            var dto = MapIntent(r);
            var ord = r.SaleOrderId is Guid oid
                ? byId.GetValueOrDefault(oid)
                : (r.OrderNo is { } no ? byNo.GetValueOrDefault(no.Trim()) : null);
            return dto with
            {
                AmountReceived = ReceivedAmountOf(r),
                OrderStatus = ord?.Status.ToString(),
                OrderPaymentMethod = ord?.PaymentMethod,
                Standalone = r.CreatedBy == "webhook" && r.SaleOrderId == null,
            };
        }).ToList();
    }

    /// <summary>Số tiền thực nhận bóc lại từ webhook đã lưu; lệnh chưa nhận tiền / xác nhận tay → null.</summary>
    decimal? ReceivedAmountOf(PosTransferPaymentIntent r)
    {
        if (r.Status is not (PosTransferPaymentIntentStatus.Confirmed or PosTransferPaymentIntentStatus.Completed
            or PosTransferPaymentIntentStatus.Underpaid)) return null;
        if (string.IsNullOrWhiteSpace(r.RawWebhookJson)) return null;
        try
        {
            var amt = providerRegistry.Get(r.Provider).Parse(r.RawWebhookJson).Amount;
            return amt is > 0 ? amt : null;
        }
        catch
        {
            return null; // cổng không có bộ đọc / bản lưu bị cắt → báo cáo dùng số cần thu
        }
    }

    public async Task<TransferPaymentIntentDto?> GetTransferIntentAsync(
        Guid storeId, Guid id, CancellationToken ct = default)
    {
        var row = await db.PosTransferPaymentIntents.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null, ct);
        return row == null ? null : MapIntent(row);
    }

    public async Task<WebhookProcessResult> ProcessWebhookAsync(
        PosPaymentNotifyProvider provider,
        string? signature,
        string? timestamp,
        string rawBody,
        IHubContext<AttendanceHub>? hub,
        CancellationToken ct = default)
    {
        var webhookProvider = providerRegistry.Get(provider);
        var payload = webhookProvider.Parse(rawBody);
        // Tin gửi lặp cùng mã giao dịch chạy lần lượt (xem WebhookTxGate) — chống trùng phía dưới mới có tác dụng.
        using var txGate = string.IsNullOrWhiteSpace(payload.TransactionCode)
            ? null
            : await WebhookTxGate.EnterAsync($"{provider}:{payload.TransactionCode!.Trim()}", ct);

        var audit = new PosPaymentWebhookEvent
        {
            Id = Guid.NewGuid(),
            Provider = provider,
            ProviderTransactionCode = payload.TransactionCode,
            EventType = payload.IsSuccess ? "payment_success" : "payment_invalid",
            PayloadJson = rawBody.Length > 8000 ? rawBody[..8000] : rawBody,
            ReceivedAt = DateTime.UtcNow,
            IsActive = true,
            CreatedBy = "webhook",
        };

        // Tiền ra khỏi tài khoản: chỉ lưu vết, không khớp đơn/gói. Trả 00 để Tingee không gửi lại.
        if (payload.IsDebit)
        {
            audit.EventType = "debit_ignored";
            audit.ResultCode = "00";
            db.PosPaymentWebhookEvents.Add(audit);
            await db.SaveChangesAsync(ct);
            return new WebhookProcessResult("00", "Debit transaction ignored", false, null, null, null, null);
        }

        if (!payload.IsSuccess || string.IsNullOrWhiteSpace(payload.TransactionCode))
        {
            audit.SignatureValid = false;
            audit.ResultCode = "09";
            db.PosPaymentWebhookEvents.Add(audit);
            await db.SaveChangesAsync(ct);
            return new WebhookProcessResult("09", payload.ErrorMessage ?? "Invalid payload", false, null, null, null, null);
        }

        // Match purchase-credit first so store can tự mua gói và auto cộng credit.
        // Loa MoMo KHÔNG được khớp gói mua lượt: payload loa không có chữ ký (mã loa lạ coi như hợp lệ)
        // và tiền loa là tiền khách trả cửa hàng, không phải tiền trả SBOX — trước đây POST ẩn danh
        // {"partner_code":"<mã gói>"} là gói thành «đã trả», lượt rút từ kho SBOX.
        var purchase = provider == PosPaymentNotifyProvider.Momo
            ? null
            : await FindPendingCreditPurchaseAsync(payload, ct);
        // Chỉ khớp đơn mua gói khi tiền vào ĐÚNG VA của SBOX: mọi VA cửa hàng đều ký cùng khóa nền tảng → trước đây cửa
        // hàng chuyển tiền vào chính VA của mình kèm mã CRD… là đơn mua thành «đã trả».
        if (purchase != null)
        {
            var sboxVa = (await platformTingeeService.GetCreditReceiveAccountAsync(ct))?.AccountNumber;
            if (string.IsNullOrWhiteSpace(sboxVa)
                || !string.Equals((payload.VaAccountNumber ?? "").Trim(), sboxVa, StringComparison.OrdinalIgnoreCase))
                purchase = null;
        }

        // Resolve store by purchase match first, then VA (ưu tiên), rồi legacy clientId
        PosPaymentGatewaySetting? settings = null;
        if (purchase != null)
        {
            settings = await db.PosPaymentGatewaySettings.AsNoTracking()
                .FirstOrDefaultAsync(x => x.StoreId == purchase.StoreId && x.Deleted == null, ct);
        }
        Guid? momoBranchId = null;
        if (provider == PosPaymentNotifyProvider.Momo)
        {
            // Loa MoMo: CHỈ nhận cửa hàng đã khai mã loa (store_id) ở «Mã MoMo theo chi nhánh».
            // Trước đây: mã gán «cửa hàng gốc» (chi nhánh trống) không được nhận, rồi rơi về «cửa hàng đầu tiên
            // bật Tingee» — tiền loa của cửa hàng này ghi sang cửa hàng khác. Cũng không đi các đường dò của Tingee
            // (VA / ClientId / nội dung) để không bắt nhầm cửa hàng khác. Không bắt buộc bật Tingee.
            if (settings == null)
                (settings, momoBranchId) = await FindMomoSpeakerSettingsAsync(payload.ClientId, ct);
        }
        else
        {
            if (settings == null)
            {
                settings = await FindTingeeSettingsByAccountAsync(payload.VaAccountNumber, payload, ct);
            }
            if (settings == null && !string.IsNullOrWhiteSpace(payload.ClientId))
            {
                settings = await db.PosPaymentGatewaySettings.AsNoTracking()
                    .FirstOrDefaultAsync(x => x.TingeeClientId == payload.ClientId && x.Deleted == null, ct);
            }
            if (settings == null)
                settings = await FindTingeeSettingsByIntentAsync(payload, ct);
        }

        if (settings == null
            || (provider != PosPaymentNotifyProvider.Momo && !settings.TingeeEnabled))
        {
            audit.ResultCode = "09";
            db.PosPaymentWebhookEvents.Add(audit);
            await db.SaveChangesAsync(ct);
            return new WebhookProcessResult("09", "Store not configured for payment gateway", false, null, null, null, null);
        }

        // Loa MoMo: payload không có chữ ký (đã kiểm dữ liệu thật) và endpoint cho truy cập ẩn danh → ai biết mã loa
        // cũng POST được «tiền về» giả. Loa đã khai khóa: bắt buộc đúng khóa (header X-Sbox-Speaker-Key / ?k=, nhận
        // qua tham số signature). Loa chưa khai khóa (speakerUnverified): vẫn nhận; bật «tự xác nhận» thì chỉ được tự
        // gán vào lệnh QR DUY NHẤT cùng số tiền còn hạn (theo yêu cầu cửa hàng 14/12 — firmware loa chưa gửi được khóa),
        // còn lại là dòng #PAY_UNVERIFIED chờ thu ngân. Rủi ro còn lại: ai biết mã loa POST đúng số tiền của QR đang
        // chờ là chốt được đơn đó — khai khóa cho loa để chặn hẳn.
        var speakerUnverified = false;
        if (provider == PosPaymentNotifyProvider.Momo)
        {
            var speakerKey = MomoSpeakerMapping.FindKey(settings.ExtraJson, payload.ClientId);
            audit.SignatureValid = speakerKey == null || MomoSpeakerMapping.KeyMatches(speakerKey, signature);
            speakerUnverified = speakerKey == null;
        }
        else
        {
            var platformSecret = await platformTingeeService.ResolveWebhookSecretAsync(ct);
            var secrets = new List<string>();
            if (!string.IsNullOrWhiteSpace(platformSecret)) secrets.Add(platformSecret);
            var legacyStoreSecret = settings.TingeeWebhookSecret ?? settings.TingeeSecretKey ?? "";
            if (!string.IsNullOrWhiteSpace(legacyStoreSecret)) secrets.Add(legacyStoreSecret);

            audit.SignatureValid = secrets.Any(s =>
                webhookProvider.VerifySignature(signature, timestamp, rawBody, s));
        }
        audit.StoreId = settings.StoreId;

        if (!audit.SignatureValid)
        {
            audit.ResultCode = "09";
            db.PosPaymentWebhookEvents.Add(audit);
            await db.SaveChangesAsync(ct);
            return new WebhookProcessResult("09", "Invalid signature", false, settings.StoreId, null, null, null);
        }

        if (purchase != null)
        {
            if (purchase.Status == PosNotificationCreditPurchaseStatus.Paid)
            {
                audit.ResultCode = "02";
                db.PosPaymentWebhookEvents.Add(audit);
                await db.SaveChangesAsync(ct);
                return new WebhookProcessResult("02", "Purchase already processed", true, purchase.StoreId, null, null, purchase.AmountPaid);
            }

            // Chuyển thiếu (nội dung có mã gói nhưng số tiền nhỏ hơn giá gói) → không cấp lượt, để SBOX xử lý tay.
            if (purchase.AmountPaid > 0 && (payload.Amount ?? 0m) < purchase.AmountPaid)
            {
                purchase.Note = JoinNote(purchase.Note,
                    $"UNDERPAID TXN:{payload.TransactionCode}; amount:{payload.Amount?.ToString("0.##") ?? "0"} < {purchase.AmountPaid:0.##}");
                purchase.UpdatedAt = DateTime.UtcNow;
                purchase.UpdatedBy = "webhook";
                audit.ResultCode = "10";
                db.PosPaymentWebhookEvents.Add(audit);
                await db.SaveChangesAsync(ct);
                return new WebhookProcessResult("10", "Credit purchase underpaid", false, purchase.StoreId, null,
                    purchase.ExternalPaymentRef, purchase.AmountPaid);
            }

            var pendingNote = purchase.Note;
            purchase.Status = PosNotificationCreditPurchaseStatus.Paid;
            purchase.PaidAt = payload.TransactionAt ?? DateTime.UtcNow;
            purchase.UpdatedAt = DateTime.UtcNow;
            purchase.UpdatedBy = "webhook";
            purchase.Note = JoinNote(purchase.Note,
                $"TXN:{payload.TransactionCode}; amount:{payload.Amount?.ToString("0.##") ?? "0"}");

            var (allocated, allocErr) = await platformCreditService.TryAllocateToStoreAsync(
                purchase.StoreId,
                purchase.CreditCount,
                PosNotificationCreditLedgerSource.Purchase,
                purchase.Id,
                $"Credit package paid via {provider} - {purchase.ExternalPaymentRef}",
                "webhook",
                ct);
            if (!allocated)
            {
                // Kho SBOX hết lượt: tiền đã nhận nhưng chưa cấp được. Giữ «chờ» để cổng gửi lại (mã «xx») là cấp tiếp khi
                // kho có lượt — trước đây đã đánh «Đã trả» nên lần gửi lại báo «đã xử lý», cửa hàng mất tiền mà không có lượt.
                purchase.Status = PosNotificationCreditPurchaseStatus.Pending;
                purchase.PaidAt = null;
                var waiting = $"PAID-WAIT TXN:{payload.TransactionCode}";
                purchase.Note = pendingNote?.Contains(waiting, StringComparison.Ordinal) == true
                    ? pendingNote
                    : JoinNote(pendingNote, $"{waiting}; amount:{payload.Amount?.ToString("0.##") ?? "0"}");
                logger?.LogError("Đã nhận tiền mua lượt {Ref} nhưng kho SBOX không đủ lượt: {Error}",
                    purchase.ExternalPaymentRef, allocErr);
                audit.ResultCode = "xx";
                db.PosPaymentWebhookEvents.Add(audit);
                await db.SaveChangesAsync(ct);
                return new WebhookProcessResult("xx", allocErr ?? "Platform pool insufficient", false,
                    purchase.StoreId, null, purchase.ExternalPaymentRef, purchase.AmountPaid);
            }

            audit.ResultCode = "00";
            db.PosPaymentWebhookEvents.Add(audit);
            await db.SaveChangesAsync(ct);
            return new WebhookProcessResult("00", "Credit purchase paid", false, purchase.StoreId, null,
                purchase.ExternalPaymentRef, purchase.AmountPaid);
        }

        // Idempotent: already processed intent?
        // Theo cửa hàng + cổng: mã giao dịch của hai cổng / hai cửa hàng có thể trùng nhau.
        var already = await db.PosTransferPaymentIntents.AsNoTracking()
            .FirstOrDefaultAsync(x => x.ProviderTransactionCode == payload.TransactionCode && x.Deleted == null
                && x.StoreId == settings.StoreId && x.Provider == provider, ct);
        if (already != null &&
            already.Status is PosTransferPaymentIntentStatus.Confirmed or PosTransferPaymentIntentStatus.Completed
                or PosTransferPaymentIntentStatus.Underpaid)
        {
            audit.TransferIntentId = already.Id;
            audit.ResultCode = "02";
            db.PosPaymentWebhookEvents.Add(audit);
            await db.SaveChangesAsync(ct);
            return new WebhookProcessResult("02", "Already processed", true, already.StoreId, already.Id,
                already.OrderNo, already.AmountExpected);
        }

        // MoMo speaker relay: không trừ credit thông báo — loa MoMo là thiết bị riêng
        // Hết lượt: trước đây trả «xx» và bỏ luôn giao dịch — không lập lệnh, không báo thu ngân, không có trong đối
        // soát, đơn đang chờ treo mãi dù tiền đã về. Nay vẫn ghi nhận + khớp lệnh nhưng KHÔNG tự xác nhận đơn
        // (thu ngân tự bấm thanh toán), gắn cờ để đối soát; trả «00» để Tingee không gửi lại.
        var noCredit = false;
        if (provider != PosPaymentNotifyProvider.Momo)
        {
            var (consumed, _, _) = await creditService.TryConsumeOneAsync(
                settings.StoreId, provider, payload.TransactionCode!, null,
                $"Webhook {provider}", ct);
            if (!consumed)
            {
                noCredit = true;
                audit.EventType = "payment_no_credit";
            }
        }

        PosTransferPaymentIntent? intent = null;
        if (!string.IsNullOrWhiteSpace(payload.ExternalOrderId))
        {
            // Mã đơn nháp TMP{ô} dùng lại cho mọi đơn của cùng ô hóa đơn → nhiều lệnh cùng mã.
            // Ưu tiên lệnh đang chờ, mới nhất; trước đây FirstOrDefault hay rơi vào lệnh cũ đã xong
            // → báo «thiếu tiền» / «đã xử lý», đơn đang chờ không tự hoàn tất.
            // CHỈ lệnh đang chờ: không còn lệnh chờ mà tiền lại về (khách chuyển lần hai) → trước đây chọn lại lệnh đã
            // xong và ghi đè mã giao dịch: giao dịch đầu mất dấu, khách trả hai lần không ai biết. Nay rơi xuống nhánh
            // «tiền về chưa khớp» — lập bản ghi riêng để thu ngân / đối soát thấy và hoàn lại.
            intent = await db.PosTransferPaymentIntents.AsTracking()
                .Where(x => x.StoreId == settings.StoreId
                    && x.ExternalOrderId == payload.ExternalOrderId && x.Deleted == null
                    && x.Status == PosTransferPaymentIntentStatus.Waiting)
                .OrderByDescending(x => x.CreatedAt)
                .FirstOrDefaultAsync(ct);
        }
        // Loa MoMo không có nội dung chuyển khoản thật (TransferContent ghép từ tran_id do người gửi tự đặt) → không dò
        // mã đơn trong đó: chèn mã lệnh đang chờ vào tran_id là chốt được đơn.
        if (intent == null && provider != PosPaymentNotifyProvider.Momo
            && !string.IsNullOrWhiteSpace(payload.TransferContent))
        {
            // Tìm mã đối soát của lệnh đang chờ trong nội dung chuyển khoản. Ngân hàng hay chèn tiền tố / dấu chấm
            // («MBVCB.123.TMP05A3F9.CT tu…») nên tách theo mọi ký tự không phải chữ-số, không chỉ dấu cách.
            var waiting = await db.PosTransferPaymentIntents.AsNoTracking()
                .Where(x => x.StoreId == settings.StoreId
                    && x.Status == PosTransferPaymentIntentStatus.Waiting
                    && x.Deleted == null)
                .OrderByDescending(x => x.CreatedAt)
                .Take(300)
                .Select(x => new WaitingCode(x.Id, x.ExternalOrderId, x.OrderNo))
                .ToListAsync(ct);
            // Số đơn nháp «TMP{ô}» dùng lại giữa các đơn: lệnh đã có mã riêng thì không khớp theo số đơn nháp nữa.
            var hit = PosTransferCode.PickByContent(payload.TransferContent, waiting, CodesOf);
            if (hit != null)
                intent = await db.PosTransferPaymentIntents.AsTracking()
                    .FirstOrDefaultAsync(x => x.Id == hit.Id && x.Status == PosTransferPaymentIntentStatus.Waiting, ct);
        }
        // Không còn lệnh chờ nhưng nội dung có mã của một lệnh ĐÃ nhận tiền (Tingee — loa không có mã):
        //  • lệnh đã nhận THIẾU → đây là lần chuyển bù: cộng dồn, đủ thì xác nhận lệnh gốc như thường. Trước đây
        //    lần bù thành «tiền lạ» (loa đọc «không ghi mã đơn»), đơn không bao giờ tự chốt;
        //  • lệnh đã nhận ĐỦ → khách chuyển trùng: báo hoàn tiền. Trước đây đơn mã TMP… không bao giờ vào được nhánh
        //    «Đã nhận THÊM» (Fulfill bỏ tìm đơn theo mã TMP) và loa còn bảo thu ngân «bấm thanh toán».
        PosTransferPaymentIntent? underpaidParent = null;
        PosTransferPaymentIntent? paidBefore = null;
        if (intent == null && provider != PosPaymentNotifyProvider.Momo)
            (underpaidParent, paidBefore) = await FindSettledIntentByCodeAsync(settings.StoreId, payload, ct);

        // Tiền về KHÔNG có mã: không tự gắn vào đơn nào. Trước đây gắn vào lệnh chờ duy nhất cùng số tiền rồi tự hoàn
        // tất đơn đó — khách khác chuyển đúng số tiền ấy là bàn đang chờ thành «đã thanh toán». Nay chỉ gợi ý cho
        // thu ngân (đọc loa / thông báo) để kiểm tra rồi tự bấm thanh toán.
        // Loa MoMo — tự xác nhận CÓ KIỂM SOÁT: loa chỉ gửi SỐ TIỀN (không mã đơn), nên chỉ khớp theo số tiền
        // trong 2 giờ. Đúng 1 đơn chờ cùng số tiền → nạp lệnh đó để tự hoàn tất + in như Tingee; 0 hoặc ≥2 đơn →
        // KHÔNG tự khớp, giữ gợi ý cho thu ngân. Mọi lần tự khớp đều là «khớp mềm» (gắn cờ để đối soát rà lại).
        // Xem MomoAutoConfirm để biết các chỗ có thể sai (hai đơn cùng tiền, đúng tiền sai khách, thiếu/thừa tiền…).
        var momoAutoConfirm = provider == PosPaymentNotifyProvider.Momo
            && MomoSpeakerMapping.IsAutoConfirmEnabled(settings.ExtraJson);
        MomoAutoConfirm.MatchKind? momoMatch = null;
        string? sameAmountHint = null;
        if (intent == null && underpaidParent == null && paidBefore == null
            && payload.Amount is decimal paid && paid > 0)
        {
            var since = DateTime.UtcNow.Subtract(MomoAutoConfirm.MatchWindow);
            var sameAmountQ = db.PosTransferPaymentIntents.AsNoTracking()
                .Where(x => x.StoreId == settings.StoreId
                    && x.Status == PosTransferPaymentIntentStatus.Waiting
                    && x.Deleted == null
                    && x.CreatedAt >= since
                    && x.AmountExpected == paid);
            // Loa chưa khóa: chỉ xét QR còn hạn (khách đang quét) — thu hẹp cửa cho tin giả cùng số tiền.
            if (speakerUnverified)
            {
                var nowUtc = DateTime.UtcNow;
                sameAmountQ = sameAmountQ.Where(x => x.ExpiresAt > nowUtc);
            }
            // Bỏ lệnh chờ «bỏ dở»: thu ngân chọn chuyển khoản (tạo lệnh chờ) rồi đổi sang tiền mặt / hủy đơn — lệnh
            // vẫn Waiting vì không ai đóng nó. Trước đây tiền loa của khách khác cùng số tiền bị khớp vào đơn đã
            // thu tiền mặt (báo «đã thanh toán» nhầm) hoặc làm đơn thật thành «trùng số tiền», không tự chốt.
            {
                var sid = settings.StoreId;
                sameAmountQ = sameAmountQ.Where(x => !db.PosSaleOrders.IgnoreQueryFilters()
                    .Any(o => o.Id == x.SaleOrderId && o.StoreId == sid
                        && (o.Status != PosSaleOrderStatus.Draft || o.Deleted != null)));
            }
            // Loa gán cho một chi nhánh → bỏ lệnh chờ của đơn thuộc CHI NHÁNH KHÁC (khách quét loa chi nhánh B
            // không được chốt đơn đang chờ ở chi nhánh A). Lệnh chưa gắn đơn / đơn chưa chia chi nhánh vẫn xét.
            if (momoBranchId is Guid loaBranch)
            {
                var storeId = settings.StoreId;
                sameAmountQ = sameAmountQ.Where(x => !db.PosSaleOrders.IgnoreQueryFilters()
                    .Any(o => o.Id == x.SaleOrderId && o.StoreId == storeId
                        && o.BranchId != null && o.BranchId != loaBranch));
            }
            var sameAmount = await sameAmountQ
                .OrderByDescending(x => x.CreatedAt)
                .Select(x => new { x.Id, x.TableName, x.OrderNo })
                .Take(2)
                .ToListAsync(ct);

            if (momoAutoConfirm)
            {
                momoMatch = MomoAutoConfirm.Decide(sameAmount.Count);
                if (momoMatch == MomoAutoConfirm.MatchKind.Single)
                {
                    // Nạp đúng lệnh chờ đó (AsTracking) để nhánh bên dưới xác nhận + hoàn tất đơn.
                    intent = await db.PosTransferPaymentIntents.AsTracking()
                        .FirstOrDefaultAsync(x => x.Id == sameAmount[0].Id
                            && x.Status == PosTransferPaymentIntentStatus.Waiting, ct);
                    if (intent == null) momoMatch = MomoAutoConfirm.MatchKind.NoMatch; // đã bị đổi trạng thái
                }
            }

            if (intent == null && sameAmount.Count == 1)
            {
                var guess = !string.IsNullOrWhiteSpace(sameAmount[0].TableName)
                    ? sameAmount[0].TableName!.Trim()
                    : (string.IsNullOrWhiteSpace(sameAmount[0].OrderNo) ? null : $"đơn {sameAmount[0].OrderNo!.Trim()}");
                if (guess != null) sameAmountHint = guess;
            }
        }
        var unmatched = intent == null && underpaidParent == null && paidBefore == null;
        // Loa chưa khai khóa mà KHÔNG tự gán được vào QR đang chờ: tiền chưa xác thực → không tự chốt đơn nào.
        var unverifiedMomo = provider == PosPaymentNotifyProvider.Momo && speakerUnverified
            && momoMatch != MomoAutoConfirm.MatchKind.Single;
        var raw = rawBody.Length > 2000 ? rawBody[..2000] : rawBody;
        var confirmedAt = payload.TransactionAt ?? DateTime.UtcNow;
        decimal? receivedTotal = payload.Amount;
        // Lần chuyển bù / chuyển trùng: mỗi giao dịch một dòng riêng (giữ mã giao dịch để chống lặp + đối soát).
        PosTransferPaymentIntent? extraRow = null;

        if ((underpaidParent ?? paidBefore) is { } sameTx
            && string.Equals(sameTx.ProviderTransactionCode, payload.TransactionCode, StringComparison.Ordinal))
        {
            // Cổng gửi lại đúng giao dịch đã ghi (lượt trước vừa xong khi lượt này đang chạy): không phải chuyển bù /
            // chuyển trùng của khách.
            audit.ResultCode = "02";
            audit.TransferIntentId = sameTx.Id;
            db.PosPaymentWebhookEvents.Add(audit);
            await db.SaveChangesAsync(ct);
            return new WebhookProcessResult("02", "Transaction already processed", true, settings.StoreId, sameTx.Id,
                sameTx.OrderNo, sameTx.AmountExpected);
        }

        if (underpaidParent != null || paidBefore != null)
        {
            var reference = underpaidParent ?? paidBefore!;
            extraRow = new PosTransferPaymentIntent
            {
                Id = Guid.NewGuid(),
                StoreId = settings.StoreId,
                SaleOrderId = reference.SaleOrderId,
                ExternalOrderId = reference.ExternalOrderId,
                OrderNo = reference.OrderNo,
                TableName = reference.TableName,
                AmountExpected = payload.Amount ?? 0,
                Provider = provider,
                Status = PosTransferPaymentIntentStatus.Confirmed,
                ProviderTransactionCode = payload.TransactionCode,
                TransferContent = PayFlags.Mark(payload.TransferContent,
                    underpaidParent != null ? PayFlags.TopUp : PayFlags.Duplicate),
                ConfirmedAt = confirmedAt,
                ExpiresAt = DateTime.UtcNow,
                RawWebhookJson = raw,
                IsActive = true,
                CreatedBy = "webhook",
            };
            if (noCredit) extraRow.TransferContent = PayFlags.Mark(extraRow.TransferContent, PayFlags.NoCredit);
            db.PosTransferPaymentIntents.Add(extraRow);
            if (underpaidParent != null)
            {
                receivedTotal = await ReceivedSoFarAsync(underpaidParent, ct) + (payload.Amount ?? 0);
                if (receivedTotal + 1m >= underpaidParent.AmountExpected)
                {
                    // Đã đủ tiền (cộng các lần) → xác nhận lệnh gốc, hoàn tất đơn như khi trả đủ một lần.
                    underpaidParent.Status = PosTransferPaymentIntentStatus.Confirmed;
                    underpaidParent.ConfirmedAt = confirmedAt;
                    underpaidParent.UpdatedAt = DateTime.UtcNow;
                    underpaidParent.UpdatedBy = "webhook";
                    if (noCredit)
                        underpaidParent.TransferContent = PayFlags.Mark(underpaidParent.TransferContent, PayFlags.NoCredit);
                    intent = underpaidParent;
                    // Các lần bù trước (còn «thiếu») giờ đã thành một phần của khoản đủ → bỏ khỏi mục cần rà.
                    var parentExt = underpaidParent.ExternalOrderId;
                    var parentAt = underpaidParent.CreatedAt;
                    var earlierTopUps = await db.PosTransferPaymentIntents.AsTracking()
                        .Where(x => x.StoreId == settings.StoreId && x.ExternalOrderId == parentExt
                            && x.CreatedBy == "webhook" && x.CreatedAt >= parentAt && x.Deleted == null
                            && x.Status == PosTransferPaymentIntentStatus.Underpaid
                            && x.TransferContent != null && x.TransferContent.Contains(PayFlags.TopUp))
                        .ToListAsync(ct);
                    foreach (var t in earlierTopUps)
                    {
                        t.Status = PosTransferPaymentIntentStatus.Confirmed;
                        t.UpdatedAt = DateTime.UtcNow;
                        t.UpdatedBy = "webhook";
                    }
                }
                else
                {
                    extraRow.Status = PosTransferPaymentIntentStatus.Underpaid;
                    intent = extraRow;
                }
            }
            else
            {
                intent = extraRow;
            }
        }
        else if (intent == null)
        {
            var content = momoMatch is MomoAutoConfirm.MatchKind kind
                ? MomoAutoConfirm.Mark(payload.TransferContent, kind)
                : payload.TransferContent;
            if (unverifiedMomo) content = PayFlags.Mark(content, PayFlags.Unverified);
            if (noCredit) content = PayFlags.Mark(content, PayFlags.NoCredit);
            intent = new PosTransferPaymentIntent
            {
                Id = Guid.NewGuid(),
                StoreId = settings.StoreId,
                // Loa MoMo: tran_id do bên gửi tự đặt — trước đây dùng thẳng làm mã đơn, nên POST «tiền về» với
                // tran_id = mã giỏ đang chờ là máy POS tự chốt + in như đã nhận tiền. Nay luôn có tiền tố riêng.
                ExternalOrderId = provider == PosPaymentNotifyProvider.Momo
                    ? $"MOMO-{payload.TransactionCode}"
                    : payload.ExternalOrderId ?? payload.TransactionCode!,
                OrderNo = provider == PosPaymentNotifyProvider.Momo ? null : payload.ExternalOrderId,
                AmountExpected = payload.Amount ?? 0,
                Provider = provider,
                Status = PosTransferPaymentIntentStatus.Confirmed,
                ProviderTransactionCode = payload.TransactionCode,
                // Loa bật tự xác nhận nhưng không khớp đơn nào (0 / ≥2 đơn cùng số tiền) → gắn cờ để đối soát.
                TransferContent = content,
                ConfirmedAt = confirmedAt,
                ExpiresAt = DateTime.UtcNow,
                RawWebhookJson = raw,
                IsActive = true,
                CreatedBy = "webhook",
            };
            db.PosTransferPaymentIntents.Add(intent);
        }
        else
        {
            // Khách chuyển ít hơn QR → không đánh dấu Confirmed (máy thu ngân sẽ tự hoàn tất nếu Confirmed).
            var underpaid = payload.Amount is decimal got && intent.AmountExpected > 0
                && got + 1m < intent.AmountExpected;
            intent.Status = underpaid
                ? PosTransferPaymentIntentStatus.Underpaid
                : PosTransferPaymentIntentStatus.Confirmed;
            intent.ProviderTransactionCode = payload.TransactionCode;
            var baseContent = payload.TransferContent ?? intent.TransferContent;
            if (momoMatch == MomoAutoConfirm.MatchKind.Single)
            {
                // Loa tự khớp theo số tiền (khớp MỀM) → đổi provider sang MoMo + gắn cờ cho báo cáo đối soát.
                intent.Provider = provider;
                baseContent = MomoAutoConfirm.Mark(baseContent, MomoAutoConfirm.MatchKind.Single);
            }
            if (noCredit) baseContent = PayFlags.Mark(baseContent, PayFlags.NoCredit);
            intent.TransferContent = baseContent;
            intent.ConfirmedAt = confirmedAt;
            intent.RawWebhookJson = raw;
            intent.UpdatedAt = DateTime.UtcNow;
            intent.UpdatedBy = "webhook";
        }

        audit.TransferIntentId = (extraRow ?? intent).Id;
        audit.ResultCode = "00";
        db.PosPaymentWebhookEvents.Add(audit);
        await db.SaveChangesAsync(ct);

        // Câu đọc loa trên máy thu ngân: "đồng" (TTS đọc "đ" thành chữ cái),
        // không đọc mã nội bộ "POS{tab}-{ms}" của giỏ chưa lưu.
        var orderNo = (intent.OrderNo ?? "").Trim();
        if (paidBefore?.SaleOrderId is Guid paidOrderId)
        {
            // Số nháp «TMP{ô}» đã đổi thành số hóa đơn thật khi chốt → đọc số hiện tại cho thu ngân tra được.
            var curNo = await db.PosSaleOrders.IgnoreQueryFilters().AsNoTracking()
                .Where(o => o.Id == paidOrderId && o.StoreId == settings.StoreId)
                .Select(o => o.OrderNo).FirstOrDefaultAsync(ct);
            if (!string.IsNullOrWhiteSpace(curNo)) orderNo = curNo.Trim();
        }
        var suffix = orderNo.Length > 0
            ? $", đơn {orderNo}"
            : (string.IsNullOrWhiteSpace(intent.TableName) ? "" : $", {intent.TableName}");
        var amountText = receivedTotal.HasValue ? $" {receivedTotal.Value:0} đồng" : "";
        var thisAmountText = payload.Amount.HasValue ? $" {payload.Amount.Value:0} đồng" : "";

        string? warning;
        if (paidBefore != null)
        {
            warning = $"Đã nhận THÊM{thisAmountText}{suffix} đã nhận tiền trước đó — khách có thể chuyển trùng. "
                + "Kiểm tra rồi hoàn tiền cho khách";
        }
        else if (intent.Status == PosTransferPaymentIntentStatus.Underpaid)
        {
            var need = underpaidParent?.AmountExpected ?? intent.AmountExpected;
            warning = underpaidParent != null
                ? $"Chuyển khoản thiếu. Đã nhận tổng {receivedTotal:0} đồng, cần {need:0} đồng"
                : $"Chuyển khoản thiếu. Nhận {payload.Amount:0} đồng, cần {need:0} đồng";
            if (!string.IsNullOrWhiteSpace(intent.OrderNo)) warning += $", đơn {intent.OrderNo}";
        }
        else if (noCredit)
        {
            warning = $"Đã nhận chuyển khoản{amountText}{suffix}. Cửa hàng đã hết lượt thông báo chuyển khoản nên "
                + "không tự xác nhận — thu ngân kiểm tra rồi bấm thanh toán";
        }
        else if (unverifiedMomo)
        {
            // Tiền loa chưa xác thực: không bao giờ tự hoàn tất đơn nào.
            warning = null;
        }
        else
        {
            warning = await tingeePaidOrders.TryFulfillConfirmedIntentAsync(
                intent, receivedTotal, hub, notifications, ct);
        }

        var spoken = warning ?? (intent.Status == PosTransferPaymentIntentStatus.Completed
            ? $"Đã thanh toán{amountText}{suffix}"
            : $"Đã nhận chuyển khoản{amountText}{suffix}");
        // Tiền về không có mã và không tự hoàn tất đơn nào → nói rõ cho thu ngân.
        if (warning == null && unmatched && intent.SaleOrderId == null
            && intent.Status == PosTransferPaymentIntentStatus.Confirmed)
        {
            spoken = momoMatch == MomoAutoConfirm.MatchKind.Duplicate
                ? $"Đã nhận chuyển khoản{amountText}, có nhiều đơn cùng số tiền nên chưa tự khớp. Thu ngân chọn đơn rồi bấm thanh toán"
                : $"Đã nhận chuyển khoản{amountText}"
                    + (string.IsNullOrWhiteSpace(payload.ExternalOrderId) || provider == PosPaymentNotifyProvider.Momo
                        ? " không ghi mã đơn, chưa khớp đơn nào"
                        : ", chưa khớp đơn nào đang chờ")
                    + (sameAmountHint == null ? "" : $". Có thể là {sameAmountHint}, cùng số tiền")
                    + ". Thu ngân kiểm tra rồi bấm thanh toán";
            if (unverifiedMomo) spoken += ". Loa chưa khai khóa nên tiền chưa được xác thực";
        }
        // Loa tự khớp theo số tiền (khớp mềm) → nhắc thu ngân rà lại phòng khi khớp nhầm đơn cùng số tiền.
        else if (warning == null && momoMatch == MomoAutoConfirm.MatchKind.Single
            && intent.Status == PosTransferPaymentIntentStatus.Completed)
        {
            spoken = $"Đã thanh toán{amountText}{suffix}. Loa tự khớp theo số tiền — thu ngân rà lại";
        }

        // App chỉ tự chốt giỏ khi máy chủ không cần thu ngân xử lý: thiếu tiền, chuyển trùng, đơn hủy / đã thu tiền
        // mặt / đã tách bill, hết lượt, loa chưa xác thực → để thu ngân quyết.
        var needsCashier = intent.Status != PosTransferPaymentIntentStatus.Completed
            && (warning != null || noCredit || unverifiedMomo
                || (unmatched && provider == PosPaymentNotifyProvider.Momo));

        PosFloorRealtimeHelper.Notify(
            hub,
            settings.StoreId,
            "tingeePaymentConfirmed",
            orderId: intent.SaleOrderId,
            tableName: intent.TableName,
            message: spoken,
            orderNo: intent.OrderNo ?? intent.ExternalOrderId,
            externalOrderId: intent.ExternalOrderId,
            amount: payload.Amount ?? intent.AmountExpected,
            branchId: momoBranchId,
            needsCashier: needsCashier,
            source: (underpaidParent ?? intent).CreatedBy,
            receivedAmount: receivedTotal);

        return new WebhookProcessResult("00", "Success", false, settings.StoreId, intent.Id,
            intent.OrderNo, intent.AmountExpected);
    }

    /// <summary>
    /// Cửa hàng + chi nhánh của loa MoMo theo store_id loa gửi về. Chỉ nhận mã đã khai đúng MỘT cửa hàng;
    /// mã lạ hoặc bị khai ở nhiều cửa hàng → null (không đoán, kẻo ghi tiền sang cửa hàng khác).
    /// Chi nhánh null = loa của cả cửa hàng (chi nhánh gốc).
    /// </summary>
    async Task<(PosPaymentGatewaySetting? Settings, Guid? BranchId)> FindMomoSpeakerSettingsAsync(
        string? momoStoreId, CancellationToken ct)
    {
        var sid = momoStoreId?.Trim();
        if (string.IsNullOrWhiteSpace(sid)) return (null, null);
        // Lọc thô bằng chuỗi (LIKE) rồi bóc JSON để so đúng mã — không khớp nhầm mã là chuỗi con của mã khác.
        var needle = $"\"{sid}\"";
        var candidates = await db.PosPaymentGatewaySettings.AsNoTracking()
            .Where(x => x.Deleted == null && x.ExtraJson != null && x.ExtraJson.Contains(needle))
            .ToListAsync(ct);
        var hits = candidates.Where(c => MomoSpeakerMapping.HasMomoStoreId(c.ExtraJson, sid)).ToList();
        if (hits.Count != 1) return (null, null);
        return (hits[0], MomoSpeakerMapping.FindBranchId(hits[0].ExtraJson, sid));
    }

    async Task<PosPaymentGatewaySetting?> FindTingeeSettingsByAccountAsync(
        string? account, PaymentWebhookPayload payload, CancellationToken ct)
    {
        var needle = (account ?? "").Trim();
        if (needle.Length == 0) return null;
        var lower = needle.ToLower();
        var byVa = await db.PosPaymentGatewaySettings.AsNoTracking()
            .Where(x => x.TingeeEnabled && x.Deleted == null
                && x.TingeeVaAccountNumber != null
                && x.TingeeVaAccountNumber.ToLower() == lower)
            .OrderBy(x => x.CreatedAt)
            .Take(20)
            .ToListAsync(ct);
        if (byVa.Count > 0) return await PickAmongSharedAccountAsync(byVa, payload, ct);

        var storeIds = await db.BankAccounts.AsNoTracking()
            .Where(b => b.IsActive && b.Deleted == null && b.AccountNumber.ToLower() == lower && b.StoreId != null)
            .Select(b => b.StoreId!.Value)
            .Distinct()
            .Take(20)
            .ToListAsync(ct);
        if (storeIds.Count == 0) return null;
        var byBank = await db.PosPaymentGatewaySettings.AsNoTracking()
            .Where(x => storeIds.Contains(x.StoreId) && x.TingeeEnabled && x.Deleted == null)
            .OrderBy(x => x.CreatedAt)
            .ToListAsync(ct);
        return byBank.Count == 0 ? null : await PickAmongSharedAccountAsync(byBank, payload, ct);
    }

    /// <summary>
    /// Số tài khoản không có ràng buộc duy nhất giữa các cửa hàng. Nhiều cửa hàng cùng khai một số tài khoản →
    /// chọn cửa hàng đang có lệnh chờ khớp mã đơn trong nội dung chuyển khoản (hoặc, không có mã, là cửa hàng DUY
    /// NHẤT có lệnh chờ đúng số tiền). Trước đây lấy đại cửa hàng đầu tiên → tiền của cửa hàng A ghi cho cửa hàng B.
    /// Không phân định được → giữ cách cũ (cửa hàng khai trước).
    /// </summary>
    async Task<PosPaymentGatewaySetting> PickAmongSharedAccountAsync(
        List<PosPaymentGatewaySetting> candidates, PaymentWebhookPayload payload, CancellationToken ct)
    {
        if (candidates.Count == 1) return candidates[0];
        var ids = candidates.Select(c => c.StoreId).Distinct().ToList();
        var tokens = WebhookTokens(payload);
        if (tokens.Count > 0)
        {
            var byToken = await db.PosTransferPaymentIntents.AsNoTracking()
                .Where(x => x.Deleted == null && ids.Contains(x.StoreId)
                    && x.Status == PosTransferPaymentIntentStatus.Waiting
                    && (tokens.Contains(x.ExternalOrderId!) || tokens.Contains(x.OrderNo!)))
                .Select(x => x.StoreId).Distinct().Take(2).ToListAsync(ct);
            if (byToken.Count == 1) return candidates.First(c => c.StoreId == byToken[0]);
        }
        if (payload.Amount is decimal amount && amount > 0)
        {
            var since = DateTime.UtcNow.AddHours(-2);
            var byAmount = await db.PosTransferPaymentIntents.AsNoTracking()
                .Where(x => x.Deleted == null && ids.Contains(x.StoreId)
                    && x.Status == PosTransferPaymentIntentStatus.Waiting
                    && x.AmountExpected == amount && x.CreatedAt >= since)
                .Select(x => x.StoreId).Distinct().Take(2).ToListAsync(ct);
            if (byAmount.Count == 1) return candidates.First(c => c.StoreId == byAmount[0]);
        }
        return candidates[0];
    }

    static List<string> WebhookTokens(PaymentWebhookPayload payload)
    {
        var tokens = new List<string>();
        if (!string.IsNullOrWhiteSpace(payload.ExternalOrderId))
            tokens.Add(payload.ExternalOrderId.Trim());
        if (!string.IsNullOrWhiteSpace(payload.TransferContent))
        {
            tokens.AddRange(payload.TransferContent.Split(
                ' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
        }
        return tokens.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }

    async Task<PosPaymentGatewaySetting?> FindTingeeSettingsByIntentAsync(
        PaymentWebhookPayload payload, CancellationToken ct)
    {
        foreach (var token in WebhookTokens(payload))
        {
            // Mã «TMP{ô}» và số hóa đơn trùng nhau giữa các cửa hàng: lệnh chờ khớp mã ở nhiều cửa hàng thì
            // không đoán (trước đây lấy lệnh mới nhất → đơn của cửa hàng khác tự hoàn tất).
            var stores = await db.PosTransferPaymentIntents.AsNoTracking()
                .Where(x => x.Deleted == null
                    && x.Status == PosTransferPaymentIntentStatus.Waiting
                    && (x.ExternalOrderId == token || x.OrderNo == token))
                .Select(x => x.StoreId).Distinct().Take(2).ToListAsync(ct);
            if (stores.Count != 1) continue;
            var storeId = stores[0];
            var settings = await db.PosPaymentGatewaySettings.AsNoTracking()
                .FirstOrDefaultAsync(x => x.StoreId == storeId && x.TingeeEnabled && x.Deleted == null, ct);
            if (settings != null) return settings;
        }
        return null;
    }

    sealed record WaitingCode(Guid Id, string? ExternalOrderId, string? OrderNo);

    // Số đơn nháp «TMP{ô}» dùng lại giữa các đơn: lệnh đã có mã riêng thì không khớp theo số đơn nháp nữa.
    static IEnumerable<string?> CodesOf(WaitingCode w) =>
        Controllers.PosDraftInvoiceSlots.IsTempOrderNo(w.OrderNo)
        && !string.Equals(w.OrderNo, w.ExternalOrderId, StringComparison.OrdinalIgnoreCase)
            ? [w.ExternalOrderId]
            : [w.ExternalOrderId, w.OrderNo];

    /// <summary>
    /// Lệnh do POS / trang khách tạo (không phải dòng mồ côi «webhook»), trong 2 ngày, ĐÃ nhận tiền, có mã trùng
    /// mã của giao dịch mới: thiếu → (lệnh đó, null) để cộng dồn chuyển bù; đủ → (null, lệnh đó) = chuyển trùng.
    /// </summary>
    async Task<(PosTransferPaymentIntent? Underpaid, PosTransferPaymentIntent? Paid)> FindSettledIntentByCodeAsync(
        Guid storeId, PaymentWebhookPayload payload, CancellationToken ct)
    {
        var since = DateTime.UtcNow.AddDays(-2);
        var q = db.PosTransferPaymentIntents.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.CreatedBy != "webhook"
                && x.CreatedAt >= since
                && (x.Status == PosTransferPaymentIntentStatus.Underpaid
                    || x.Status == PosTransferPaymentIntentStatus.Confirmed
                    || x.Status == PosTransferPaymentIntentStatus.Completed));
        Guid? hitId = null;
        if (!string.IsNullOrWhiteSpace(payload.ExternalOrderId))
        {
            var ext = payload.ExternalOrderId;
            hitId = await q.Where(x => x.ExternalOrderId == ext)
                .OrderByDescending(x => x.CreatedAt)
                .Select(x => (Guid?)x.Id)
                .FirstOrDefaultAsync(ct);
        }
        if (hitId == null && !string.IsNullOrWhiteSpace(payload.TransferContent))
        {
            var rows = await q.OrderByDescending(x => x.CreatedAt)
                .Take(300)
                .Select(x => new WaitingCode(x.Id, x.ExternalOrderId, x.OrderNo))
                .ToListAsync(ct);
            hitId = PosTransferCode.PickByContent(payload.TransferContent, rows, CodesOf)?.Id;
        }
        if (hitId == null) return (null, null);
        var row = await db.PosTransferPaymentIntents.AsTracking().FirstOrDefaultAsync(x => x.Id == hitId, ct);
        if (row == null) return (null, null);
        return row.Status == PosTransferPaymentIntentStatus.Underpaid ? (row, null) : (null, row);
    }

    /// <summary>Tổng đã nhận của lệnh thiếu: lần đầu + các lần chuyển bù đã lưu trước đó.</summary>
    async Task<decimal> ReceivedSoFarAsync(PosTransferPaymentIntent parent, CancellationToken ct)
    {
        var total = ReceivedAmountOf(parent) ?? 0m;
        var ext = parent.ExternalOrderId;
        var at = parent.CreatedAt;
        var topUps = await db.PosTransferPaymentIntents.AsNoTracking()
            .Where(x => x.StoreId == parent.StoreId && x.ExternalOrderId == ext && x.Id != parent.Id
                && x.CreatedBy == "webhook" && x.CreatedAt >= at && x.Deleted == null
                && x.TransferContent != null && x.TransferContent.Contains(PayFlags.TopUp)
                && (x.Status == PosTransferPaymentIntentStatus.Underpaid
                    || x.Status == PosTransferPaymentIntentStatus.Confirmed
                    || x.Status == PosTransferPaymentIntentStatus.Completed))
            .ToListAsync(ct);
        foreach (var t in topUps) total += ReceivedAmountOf(t) ?? t.AmountExpected;
        return total;
    }

    private static PaymentGatewaySettingDto MapSetting(
        PosPaymentGatewaySetting s,
        PlatformTingeeSettingDto platform) => new(
        s.DefaultTransferProvider.ToString(),
        s.TingeeEnabled,
        platform.TingeeClientId,
        platform.HasTingeeSecretKey,
        s.TingeeVaAccountNumber,
        s.TingeeMerchantId,
        s.TingeeShopId,
        platform.HasTingeeWebhookSecret,
        platform.TingeeEnabled && platform.HasTingeeWebhookSecret,
        TransferPriorityOrder.Read(s.ExtraJson) is { Count: > 0 } order ? order : null);

    private async Task<PosNotificationCreditPurchase?> FindPendingCreditPurchaseAsync(
        PaymentWebhookPayload payload,
        CancellationToken ct)
    {
        var q = db.PosNotificationCreditPurchases.AsTracking()
            .Where(x => x.Deleted == null && x.Status == PosNotificationCreditPurchaseStatus.Pending);

        if (!string.IsNullOrWhiteSpace(payload.ExternalOrderId))
        {
            var hit = await q.FirstOrDefaultAsync(x => x.ExternalPaymentRef == payload.ExternalOrderId, ct);
            if (hit != null) return hit;
        }

        if (!string.IsNullOrWhiteSpace(payload.TransferContent))
        {
            var guess = payload.TransferContent.Split(' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            foreach (var token in guess)
            {
                var hit = await q.FirstOrDefaultAsync(x => x.ExternalPaymentRef == token, ct);
                if (hit != null) return hit;
            }
        }

        return null;
    }

    private static string? JoinNote(string? oldNote, string append)
    {
        var prev = (oldNote ?? "").Trim();
        if (prev.Length == 0) return append;
        if (prev.Contains(append, StringComparison.OrdinalIgnoreCase)) return prev;
        return $"{prev} | {append}";
    }

    // Cột giờ lưu UTC kiểu «timestamp without time zone» → EF đọc ra Kind=Unspecified, JSON thiếu «Z» và app hiểu
    // nhầm là giờ máy (lùi 7 tiếng: tiền về 21:48 hiện 14:48, lệnh chờ vừa tạo bị coi là hết hạn).
    internal static DateTime AsUtc(DateTime d) => d.Kind switch
    {
        DateTimeKind.Utc => d,
        DateTimeKind.Local => d.ToUniversalTime(),
        _ => DateTime.SpecifyKind(d, DateTimeKind.Utc),
    };

    internal static DateTime? AsUtc(DateTime? d) => d is DateTime v ? AsUtc(v) : null;

    internal static TransferPaymentIntentDto MapIntent(PosTransferPaymentIntent x)
    {
        var review = TransferReview.Parse(x.TransferContent);
        return new(
            x.Id,
            x.SaleOrderId,
            x.ExternalOrderId,
            x.OrderNo,
            x.AmountExpected,
            x.Provider.ToString(),
            x.Status.ToString(),
            x.ProviderTransactionCode,
            TransferReview.Strip(x.TransferContent),
            AsUtc(x.ConfirmedAt),
            AsUtc(x.CompletedAt),
            AsUtc(x.ExpiresAt),
            x.TableName,
            AsUtc(x.CreatedAt),
            ReviewedAt: review?.At,
            ReviewedBy: review?.By,
            ReviewNote: review?.Note,
            NeedsCashier: PayFlags.NeedsCashier(x.TransferContent, x.Status));
    }

    private static NotificationCreditPurchaseDto MapPurchase(PosNotificationCreditPurchase x, string? packageName) => new(
        x.Id,
        x.PackageId,
        packageName ?? "Gói credit",
        x.CreditCount,
        x.AmountPaid,
        x.Status.ToString(),
        x.ExternalPaymentRef,
        x.PaidAt,
        x.Note,
        x.CreatedAt);
}
