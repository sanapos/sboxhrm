using ZKTecoADMS.Api.Controllers.Base;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Xml.Linq;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services.EInvoice;

public record EInvoiceBuyerInput(
    string? Name,
    string? TaxCode,
    string? CompanyName,
    string? Address,
    string? Email,
    string? Phone);

public record ViettelIssueOpts(
    string AdjustmentType = "1",
    string? OriginalInvoiceId = null,
    long? OriginalInvoiceIssueDate = null,
    string? AdditionalReferenceDesc = null,
    string? AdditionalReferenceDate = null,
    string? InvoiceNote = null);

public partial class PosEInvoiceService(
    ZKTecoDbContext db,
    ViettelSInvoiceClient viettel,
    EasyInvoiceClient easy,
    MisaMeInvoiceClient misa,
    VnptInvoiceClient vnpt,
    ILogger<PosEInvoiceService> logger,
    PosEInvoiceAutoIssuer? autoIssuer = null)
{
    /// <summary>
    /// Thu ngân chờ hãng tối đa chừng này lúc thanh toán. Hãng chậm hơn thì trả kết quả thanh toán ngay (hóa đơn «chờ»),
    /// việc xuất chạy tiếp ở nền rồi tự ghi số. Trước đây chờ hết: cổng web cắt ở 60 giây → thu ngân thấy lỗi dù đơn đã xong.
    /// </summary>
    internal static readonly TimeSpan CheckoutWait = TimeSpan.FromSeconds(12);

    /// <summary>Lấy lại các trường hóa đơn của đơn từ CSDL (nền / máy khác vừa ghi), không đụng trường khác.</summary>
    async Task ReloadInvoiceFieldsAsync(PosSaleOrder order, CancellationToken ct)
    {
        var fresh = await db.PosSaleOrders.AsNoTracking().FirstOrDefaultAsync(o => o.Id == order.Id, ct);
        if (fresh == null) return;
        var entry = db.Entry(order);
        var tracked = entry.State is EntityState.Unchanged or EntityState.Modified;
        foreach (var p in entry.Metadata.GetProperties()
                     .Where(p => p.PropertyInfo != null && p.Name.StartsWith("EInvoice", StringComparison.Ordinal)))
        {
            var value = p.PropertyInfo!.GetValue(fresh);
            var prop = entry.Property(p.Name);
            prop.CurrentValue = value;
            if (!tracked) continue;
            // Đang theo dõi: đặt cả giá trị gốc, để lần lưu sau của nơi gọi không ghi đè kết quả của nền.
            prop.OriginalValue = value;
            prop.IsModified = false;
        }
    }

    public async Task<PosEInvoiceSetting> GetOrCreateSettingsAsync(Guid storeId, CancellationToken ct = default)
    {
        var row = await db.PosEInvoiceSettings
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null, ct);
        if (row != null) return row;
        row = new PosEInvoiceSetting
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Enabled = false,
            Provider = "Viettel",
            ApiBaseUrl = "https://api-vinvoice.viettel.vn",
            TemplateCode = "1/001",
            InvoiceType = "1",
            AskAtCheckout = true,
            DefaultIssueAtCheckout = false,
            TaxMode = "included",
            DefaultTaxPercent = 10,
            IsActive = true,
        };
        db.PosEInvoiceSettings.Add(row);
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException)
        {
            // Màn thiết lập gọi 2 API cùng lúc ở cửa hàng chưa có dòng nào → cả hai cùng tạo, cái sau trùng khóa (500).
            db.Entry(row).State = EntityState.Detached;
            var other = await db.PosEInvoiceSettings
                .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null, ct);
            if (other == null) throw;
            return other;
        }
        return row;
    }

    public async Task SaveSettingsAsync(
        Guid storeId, PosEInvoiceSetting incoming, string? newPassword, string? newServicePassword = null,
        CancellationToken ct = default)
    {
        var row = await GetOrCreateSettingsAsync(storeId, ct);
        var newProvider = NormalizeProvider(incoming.Provider);
        var newBaseUrl = NormalizeBaseUrl(newProvider, incoming.ApiBaseUrl);
        await OutboundUrlGuard.EnsureAllowedAsync(newBaseUrl, ct);
        // Đổi nhà cung cấp / địa chỉ API mà không nhập lại mật khẩu → mật khẩu đang lưu sẽ được gửi tới địa chỉ
        // mới (lưu rồi bấm «Thử kết nối» là lộ mật khẩu cổng HĐĐT). Bắt nhập lại; mật khẩu tài khoản dịch vụ
        // không nhập lại thì bỏ.
        var endpointChanged = IsEInvoiceEndpointChanged(row, newProvider, newBaseUrl);
        if (endpointChanged)
        {
            if (!string.IsNullOrEmpty(row.Password) && string.IsNullOrWhiteSpace(newPassword))
                throw new InvalidOperationException(EndpointNeedsPasswordMessage);
            if (string.IsNullOrWhiteSpace(newServicePassword))
                row.ServicePassword = "";
        }
        row.Enabled = incoming.Enabled;
        row.Provider = newProvider;
        row.ApiBaseUrl = newBaseUrl;
        row.Username = (incoming.Username ?? "").Trim();
        if (!string.IsNullOrWhiteSpace(newPassword))
            row.Password = newPassword;
        row.SupplierTaxCode = (incoming.SupplierTaxCode ?? "").Trim();
        row.TemplateCode = string.IsNullOrWhiteSpace(incoming.TemplateCode) ? "1/001" : incoming.TemplateCode.Trim();
        row.InvoiceSeries = (incoming.InvoiceSeries ?? "").Trim();
        if (row.Provider == "Easy")
        {
            var (pattern, serial) = ResolveEasyPatternSerial(row);
            row.TemplateCode = pattern;
            row.InvoiceSeries = serial;
        }
        row.InvoiceType = string.IsNullOrWhiteSpace(incoming.InvoiceType) ? "1" : incoming.InvoiceType.Trim();
        row.AskAtCheckout = incoming.AskAtCheckout;
        row.DefaultIssueAtCheckout = incoming.DefaultIssueAtCheckout;
        row.TaxMode = string.IsNullOrWhiteSpace(incoming.TaxMode) ? "included" : incoming.TaxMode.Trim().ToLowerInvariant();
        row.DefaultTaxPercent = incoming.DefaultTaxPercent;
        row.AppId = (incoming.AppId ?? "").Trim();
        row.ServiceAccount = (incoming.ServiceAccount ?? "").Trim();
        if (!string.IsNullOrWhiteSpace(newServicePassword))
            row.ServicePassword = newServicePassword;
        row.SignType = incoming.SignType is 2 or 5 ? incoming.SignType : 2;
        row.PortalUrl = (incoming.PortalUrl ?? "").Trim();
        row.PrintQrOnReceipt = incoming.PrintQrOnReceipt;
        row.SurchargeTaxPercent = NormalizeFeeTaxPercent(incoming.SurchargeTaxPercent);
        row.DeliveryFeeTaxPercent = NormalizeFeeTaxPercent(incoming.DeliveryFeeTaxPercent);
        row.UpdatedAt = DateTime.UtcNow;
        row.LastModified = DateTime.UtcNow;
        row.IsActive = true;

        // Force write — tránh change-tracker bỏ qua update trên một số host.
        db.Entry(row).State = EntityState.Modified;
        var written = await db.SaveChangesAsync(ct);
        logger.LogInformation(
            "EInvoice SaveSettings store={StoreId} written={Written} template={Template} provider={Provider}",
            storeId, written, row.TemplateCode, row.Provider);
        viettel.InvalidateToken(storeId);
        misa.InvalidateToken(storeId);
    }

    public const string EndpointNeedsPasswordMessage =
        "Đổi địa chỉ / nhà cung cấp hóa đơn điện tử thì nhập lại mật khẩu (mật khẩu đang lưu không được gửi sang địa chỉ mới).";

    /// <summary>Nhà cung cấp hoặc địa chỉ API (đã chuẩn hóa) khác với cấu hình đang lưu.</summary>
    internal static bool IsEInvoiceEndpointChanged(PosEInvoiceSetting stored, string newProvider, string newBaseUrl)
    {
        var oldProvider = NormalizeProvider(stored.Provider);
        if (!string.Equals(oldProvider, newProvider, StringComparison.Ordinal)) return true;
        static string Key(string? u) => (u ?? "").Trim().TrimEnd('/').ToLowerInvariant();
        return Key(NormalizeBaseUrl(oldProvider, stored.ApiBaseUrl)) != Key(newBaseUrl);
    }

    public async Task<(bool Ok, string Message)> TestConnectionAsync(Guid storeId, CancellationToken ct = default)
    {
        var s = await GetOrCreateSettingsAsync(storeId, ct);
        var provider = NormalizeProvider(s.Provider);
        if (string.IsNullOrWhiteSpace(s.Username) || string.IsNullOrWhiteSpace(s.Password))
            return (false, "Chưa nhập tài khoản / mật khẩu nhà cung cấp HĐĐT");

        if (provider == "Easy")
        {
            if (string.IsNullOrWhiteSpace(s.SupplierTaxCode))
                return (false, "Easy Invoice cần MST người bán (taxCode trong token từ 01/01/2026)");
            return await easy.TestConnectionAsync(s.ApiBaseUrl, s.Username, s.Password, s.SupplierTaxCode, ct);
        }

        if (provider == "Misa")
            return await TestMisaAsync(s, ct);
        if (provider == "Vnpt")
        {
            if (string.IsNullOrWhiteSpace(s.ApiBaseUrl))
                return (false, "Chưa nhập địa chỉ web service VNPT (vd. https://<MST>-tt78admin.vnpt-invoice.com.vn)");
            return await vnpt.TestConnectionAsync(s.ApiBaseUrl, s.Username, s.Password, ct);
        }

        viettel.InvalidateToken(storeId);
        var login = await viettel.LoginAsync(s.ApiBaseUrl, s.Username, s.Password, ct);
        return login.Ok
            ? (true, "Đăng nhập Viettel SInvoice thành công")
            : (false, login.Error ?? "Đăng nhập thất bại");
    }

    /// <summary>Sau thanh toán: xuất nếu cashier chọn / cấu hình mặc định; không rollback đơn.</summary>
    /// <param name="inBackground">Nơi gọi đã chạy nền (AutoIssuer) → xuất tại chỗ, không đẩy ra nền lần nữa.</param>
    public async Task HandleAfterCompleteAsync(
        PosSaleOrder order,
        bool? issueFlag,
        EInvoiceBuyerInput? buyer,
        CancellationToken ct = default,
        bool inBackground = false)
    {
        var settings = await db.PosEInvoiceSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == order.StoreId && s.Deleted == null, ct);
        if (settings == null || !settings.Enabled)
            return;

        if (string.Equals(order.EInvoiceStatus, "Issued", StringComparison.OrdinalIgnoreCase))
            return;

        buyer ??= await BuyerFromCustomerAsync(order, ct);

        var want = issueFlag ?? settings.DefaultIssueAtCheckout;
        if (!want)
        {
            ApplyBuyerSnapshot(order, buyer);
            order.EInvoiceStatus = "Skipped";
            order.EInvoiceProvider = NormalizeProvider(settings.Provider);
            order.EInvoiceError = null;
            await db.SaveChangesAsync(ct);
            return;
        }

        if (inBackground || autoIssuer == null)
        {
            await IssueNowAsync(order, buyer, ct);
            return;
        }
        await autoIssuer.IssueAndWaitAsync(order.StoreId, order.Id, buyer, CheckoutWait);
        await ReloadInvoiceFieldsAsync(order, ct);
    }

    public Task IssueNowAsync(
        PosSaleOrder order,
        EInvoiceBuyerInput? buyer,
        CancellationToken ct = default) =>
        IssueNowAsync(order, buyer, draftOnly: false, ct);

    public async Task IssueNowAsync(
        PosSaleOrder order,
        EInvoiceBuyerInput? buyer,
        bool draftOnly,
        CancellationToken ct = default)
    {
        using var gate = EInvoiceOrderGate.Enter(order.Id);
        // Đơn nạp TRƯỚC khi giữ khóa: máy khác có thể vừa xuất xong → đọc lại trạng thái / số / mã giao dịch.
        await ReloadInvoiceFieldsAsync(order, ct);
        await IssueCoreAsync(order, buyer, draftOnly, ct);
    }

    async Task IssueCoreAsync(
        PosSaleOrder order, EInvoiceBuyerInput? buyer, bool draftOnly, CancellationToken ct)
    {
        var settings = await GetOrCreateSettingsAsync(order.StoreId, ct);
        if (!settings.Enabled)
            throw new InvalidOperationException("Chưa bật hóa đơn điện tử cho cửa hàng");
        if (!draftOnly &&
            string.Equals(order.EInvoiceStatus, "Issued", StringComparison.OrdinalIgnoreCase) &&
            !string.IsNullOrWhiteSpace(order.EInvoiceNo))
            throw new InvalidOperationException($"Đơn đã xuất HĐĐT {order.EInvoiceNo}");
        if (string.Equals(order.EInvoiceStatus, "Cancelled", StringComparison.OrdinalIgnoreCase))
            ResetInvoiceIdentity(order);
        var signExistingDraft =
            !draftOnly &&
            string.Equals(order.EInvoiceStatus, "Draft", StringComparison.OrdinalIgnoreCase) &&
            !string.IsNullOrWhiteSpace(order.EInvoiceTransactionUuid);

        var provider = NormalizeProvider(settings.Provider);
        if (draftOnly && provider is "Misa" or "Vnpt")
            throw new InvalidOperationException(
                $"{ProviderLabel(provider)} không hỗ trợ lưu nháp qua API — dùng «Phát hành» hoặc tạo nháp trên trang quản lý của hãng");

        var missing = MissingConfig(settings, provider);
        if (missing != null)
        {
            order.EInvoiceStatus = "Failed";
            order.EInvoiceProvider = provider;
            order.EInvoiceError = missing;
            await db.SaveChangesAsync(ct);
            return;
        }

        ApplyBuyerSnapshot(order, buyer ?? await BuyerFromCustomerAsync(order, ct));
        if (string.IsNullOrWhiteSpace(order.EInvoiceBuyerName))
            order.EInvoiceBuyerName = order.CustomerName;

        if (string.IsNullOrWhiteSpace(order.EInvoiceTransactionUuid))
            order.EInvoiceTransactionUuid = Guid.NewGuid().ToString();
        order.EInvoiceProvider = provider;
        order.EInvoiceStatus = "Pending";
        order.EInvoiceError = null;
        await db.SaveChangesAsync(ct);

        var lines = order.Lines?.Where(l => l.Deleted == null).InEntryOrder();
        if (lines == null || lines.Count == 0)
        {
            lines = await db.PosSaleOrderLines
                .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
                .OrderBy(l => l.CreatedAt).ThenBy(l => l.Id)
                .ToListAsync(ct);
        }
        lines = await NetOfReturnsAsync(order, lines, ct);
        await PrimeProductVatAsync(order.StoreId, lines, ct);

        try
        {
            switch (provider)
            {
                case "Easy":
                    await IssueEasyAsync(order, lines, settings, draftOnly, signExistingDraft, ct: ct);
                    break;
                case "Misa":
                    await IssueMisaAsync(order, lines, settings, replace: null, ct);
                    break;
                case "Vnpt":
                    await IssueVnptAsync(order, lines, settings, originalFkey: null, ct);
                    break;
                default:
                    await IssueViettelAsync(order, lines, settings, draftOnly, ct: ct);
                    break;
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Issue e-invoice failed for order {OrderNo}", order.OrderNo);
            order.EInvoiceStatus = "Failed";
            order.EInvoiceError = Trim(UserErrorText.WithPartnerReply(ex, "SBOX chưa xuất được hóa đơn điện tử. Thử xuất lại từ danh sách đơn sau ít phút."), 1000);
            await db.SaveChangesAsync(ct);
        }
    }

    async Task IssueViettelAsync(
        PosSaleOrder order,
        List<PosSaleOrderLine> lines,
        PosEInvoiceSetting settings,
        bool draftOnly,
        ViettelIssueOpts? opts = null,
        CancellationToken ct = default)
    {
        var payload = BuildViettelPayload(order, lines, settings, opts);
        var token = await viettel.GetAccessTokenAsync(
            order.StoreId, settings.ApiBaseUrl, settings.Username, settings.Password, ct);

        ViettelCreateResult created;
        if (draftOnly)
        {
            created = await viettel.CreateInvoiceDraftAsync(
                settings.ApiBaseUrl, token, settings.SupplierTaxCode, payload, ct);
        }
        else
        {
            created = await viettel.CreateInvoiceAsync(
                settings.ApiBaseUrl, token, settings.SupplierTaxCode, payload, ct);

            if (!created.Ok && created.ErrorCode == "TIMEOUT" &&
                !string.IsNullOrWhiteSpace(order.EInvoiceTransactionUuid))
            {
                created = await viettel.SearchByTransactionUuidAsync(
                    settings.ApiBaseUrl, token, settings.SupplierTaxCode,
                    order.EInvoiceTransactionUuid, ct);
            }

            // Tài khoản chưa gắn CKS / HSM → tạo nháp chờ ký trên portal Viettel.
            if (!created.Ok && IsSignatureMissing(created))
            {
                created = await viettel.CreateInvoiceDraftAsync(
                    settings.ApiBaseUrl, token, settings.SupplierTaxCode, payload, ct);
                if (created.Ok)
                {
                    ApplyViettelResult(order, settings, created, "Pending");
                    order.EInvoiceError =
                        "Đã tạo nháp Viettel — chờ ký số trên portal (chưa có chứng thư số gắn API)";
                    await db.SaveChangesAsync(ct);
                    return;
                }
            }
        }

        if (!created.Ok)
        {
            order.EInvoiceStatus = "Failed";
            order.EInvoiceError = created.Error ?? created.ErrorCode ?? "Viettel từ chối hóa đơn";
            await db.SaveChangesAsync(ct);
            return;
        }

        if (draftOnly)
        {
            ApplyViettelResult(order, settings, created, "Draft");
            order.EInvoiceError = "Đã lưu nháp trên Viettel — chưa ký phát hành";
            await db.SaveChangesAsync(ct);
            return;
        }

        ApplyViettelResult(order, settings, created, "Issued");
        order.EInvoiceError = string.IsNullOrWhiteSpace(created.InvoiceNo)
            ? "Đã gửi Viettel — chờ số hóa đơn (có thể tra cứu lại)"
            : null;
        await db.SaveChangesAsync(ct);
        await TrySendBuyerEmailAsync(order, settings, ct);
    }

    static void ApplyViettelResult(
        PosSaleOrder order, PosEInvoiceSetting settings, ViettelCreateResult created, string status)
    {
        order.EInvoiceStatus = status;
        order.EInvoiceNo = created.InvoiceNo;
        order.EInvoiceSeries = settings.InvoiceSeries;
        order.EInvoiceReservationCode = created.ReservationCode;
        order.EInvoiceCode = created.CodeOfTax;
        order.EInvoiceIssuedAt = DateTime.UtcNow;
        if (string.IsNullOrWhiteSpace(order.EInvoiceKind))
            order.EInvoiceKind = "Original";
    }

    static bool IsSignatureMissing(ViettelCreateResult created)
    {
        var blob = $"{created.ErrorCode} {created.Error}".ToUpperInvariant();
        return blob.Contains("SIGNATURE_NOT_FOUND", StringComparison.Ordinal) ||
               blob.Contains("CHỨNG THƯ", StringComparison.Ordinal) ||
               blob.Contains("CHUNG THU", StringComparison.Ordinal);
    }

    async Task IssueEasyAsync(
        PosSaleOrder order,
        List<PosSaleOrderLine> lines,
        PosEInvoiceSetting settings,
        bool draftOnly,
        bool signExistingDraft = false,
        int easyType = 1,
        string? originalNo = null,
        string? originalIkey = null,
        CancellationToken ct = default)
    {
        var xml = BuildEasyXml(order, lines, settings, easyType, originalNo);
        var (pattern, serial) = ResolveEasyPatternSerial(settings);
        EasyInvoiceResult created;

        if (!draftOnly && signExistingDraft)
        {
            created = await easy.IssueByIkeysAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                [order.EInvoiceTransactionUuid!], pattern, serial, ct);
        }
        else if (easyType == 2 && !string.IsNullOrWhiteSpace(originalIkey))
        {
            created = await easy.ReplaceAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                originalIkey, xml, pattern, serial, ct);
        }
        else if (draftOnly)
        {
            created = await easy.ImportDraftAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                xml, pattern, serial, ct);
        }
        else
        {
            created = await easy.ImportAndIssueAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                xml, pattern, serial, ct);
        }

        if (!created.Ok && created.ErrorCode == "TIMEOUT" &&
            !string.IsNullOrWhiteSpace(order.EInvoiceTransactionUuid))
        {
            created = await easy.LookupByIkeyAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                order.EInvoiceTransactionUuid, ct);
        }

        if (!created.Ok)
        {
            order.EInvoiceStatus = "Failed";
            order.EInvoiceError = created.Error ?? created.ErrorCode ?? "Easy Invoice từ chối hóa đơn";
            await db.SaveChangesAsync(ct);
            return;
        }

        if (draftOnly)
        {
            ApplyEasyResult(order, settings, created, "Draft");
            order.EInvoiceError = "Đã lưu nháp Easy Invoice — chưa ký phát hành";
            await db.SaveChangesAsync(ct);
            return;
        }

        ApplyEasyResult(order, settings, created, "Issued");
        order.EInvoiceError = string.IsNullOrWhiteSpace(created.InvoiceNo)
            ? created.Error ?? "Đã gửi Easy Invoice — chờ số hóa đơn (có thể tra cứu lại)"
            : null;
        await db.SaveChangesAsync(ct);
        await TrySendBuyerEmailAsync(order, settings, ct);
    }

    static void ApplyEasyResult(
        PosSaleOrder order, PosEInvoiceSetting settings, EasyInvoiceResult created, string status)
    {
        order.EInvoiceStatus = status;
        order.EInvoiceNo = created.InvoiceNo;
        order.EInvoiceSeries = created.Pattern ?? settings.InvoiceSeries;
        order.EInvoiceReservationCode = created.LookupCode;
        order.EInvoiceCode = created.TaxAuthorityCode;
        order.EInvoiceIssuedAt = DateTime.UtcNow;
        if (string.IsNullOrWhiteSpace(order.EInvoiceKind))
            order.EInvoiceKind = "Original";
    }

    public async Task<object> SummaryAsync(
        Guid storeId, DateTime fromUtc, DateTime toUtc, CancellationToken ct = default,
        Application.Interfaces.IBranchContext? bctx = null)
    {
        var inRange = db.PosSaleOrders.AsNoTracking().Where(o =>
            o.StoreId == storeId && o.Deleted == null &&
            (o.SaleDate ?? o.CreatedAt) >= fromUtc && (o.SaleDate ?? o.CreatedAt) < toUtc)
            .ApplyBranchScope(bctx);
        var q = inRange.Where(o => o.Status == Domain.Enums.PosSaleOrderStatus.Completed);

        // Hóa đơn điện tử còn hiệu lực nhưng đơn đã hủy / đã trả hàng → cần hủy hoặc điều chỉnh với cơ quan thuế.
        var cancelledIssued = inRange.Where(o =>
            o.Status == Domain.Enums.PosSaleOrderStatus.Cancelled && o.EInvoiceStatus == "Issued");
        var returnedIssued = q.Where(o => o.EInvoiceStatus == "Issued" && db.PosStockTransactions.Any(t =>
            t.SaleOrderId == o.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
            t.TransactionType == Domain.Enums.PosStockTransactionType.Return &&
            (t.Note == null || (!t.Note.StartsWith("Hủy đơn") && !t.Note.StartsWith("Hủy trả hàng")))));

        var issued = q.Where(o => o.EInvoiceStatus == "Issued");
        var skipped = q.Where(o => o.EInvoiceStatus == "Skipped");
        var failed = q.Where(o => o.EInvoiceStatus == "Failed");
        var pending = q.Where(o => o.EInvoiceStatus == "Pending");
        var vatIssued = issued;
        var draft = q.Where(o => o.EInvoiceStatus == "Draft");
        var cancelled = q.Where(o => o.EInvoiceStatus == "Cancelled");
        var none = q.Where(o => o.EInvoiceStatus == "None" || o.EInvoiceStatus == null);
        var emailed = q.Where(o => o.EInvoiceEmailSentAt != null);
        var replaced = q.Where(o => o.EInvoiceKind == "Replacement");

        return new
        {
            from = fromUtc,
            to = toUtc,
            issuedCount = await issued.CountAsync(ct),
            issuedAmount = await issued.SumAsync(o => (decimal?)(o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee), ct) ?? 0,
            issuedVatAmount = await vatIssued.SumAsync(o => (decimal?)o.VatAmount, ct) ?? 0,
            cancelledAmount = await cancelled.SumAsync(o => (decimal?)(o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee), ct) ?? 0,
            noneAmount = await none.SumAsync(o => (decimal?)(o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee), ct) ?? 0,
            skippedCount = await skipped.CountAsync(ct),
            skippedAmount = await skipped.SumAsync(o => (decimal?)(o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee), ct) ?? 0,
            failedCount = await failed.CountAsync(ct),
            failedAmount = await failed.SumAsync(o => (decimal?)(o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee), ct) ?? 0,
            pendingCount = await pending.CountAsync(ct),
            draftCount = await draft.CountAsync(ct),
            cancelledCount = await cancelled.CountAsync(ct),
            emailSentCount = await emailed.CountAsync(ct),
            replacedCount = await replaced.CountAsync(ct),
            noneCount = await none.CountAsync(ct),
            totalCompleted = await q.CountAsync(ct),
            attentionCancelledCount = await cancelledIssued.CountAsync(ct),
            attentionCancelledAmount = await cancelledIssued.SumAsync(o => (decimal?)(o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee), ct) ?? 0,
            attentionReturnedCount = await returnedIssued.CountAsync(ct),
            attentionReturnedAmount = await returnedIssued.SumAsync(o => (decimal?)(o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee), ct) ?? 0,
        };
    }

    async Task<EInvoiceBuyerInput?> BuyerFromCustomerAsync(PosSaleOrder order, CancellationToken ct)
    {
        if (!order.CustomerId.HasValue) return null;
        var c = await db.PosCustomers.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == order.CustomerId && x.StoreId == order.StoreId && x.Deleted == null, ct);
        if (c == null) return null;
        return new EInvoiceBuyerInput(c.Name, c.TaxCode, c.CompanyName, c.Address, c.Email, c.Phone);
    }

    static void ApplyBuyerSnapshot(PosSaleOrder order, EInvoiceBuyerInput? buyer)
    {
        if (buyer == null) return;
        // Tách rõ: Name = người mua hàng; CompanyName = tên doanh nghiệp / đơn vị.
        if (!string.IsNullOrWhiteSpace(buyer.Name))
            order.EInvoiceBuyerName = buyer.Name.Trim();
        if (!string.IsNullOrWhiteSpace(buyer.CompanyName))
            order.EInvoiceBuyerCompanyName = buyer.CompanyName.Trim();
        if (!string.IsNullOrWhiteSpace(buyer.TaxCode))
            order.EInvoiceBuyerTaxCode = buyer.TaxCode.Trim();
        if (!string.IsNullOrWhiteSpace(buyer.Address))
            order.EInvoiceBuyerAddress = buyer.Address.Trim();
        if (!string.IsNullOrWhiteSpace(buyer.Email))
            order.EInvoiceBuyerEmail = buyer.Email.Trim();
        if (!string.IsNullOrWhiteSpace(buyer.Phone))
            order.EInvoiceBuyerPhone = buyer.Phone.Trim();
    }

    object BuildViettelPayload(
        PosSaleOrder order, List<PosSaleOrderLine> lines, PosEInvoiceSetting s, ViettelIssueOpts? opts = null)
    {
        var calc = ComputeInvoice(order, lines, s);
        // Viettel API (TT78): dùng *WithoutTax/*WithTax — *WithoutVat gây IVI_TOTAL_A_…_NOT_COMPARED.
        var items = calc.Lines.Select(l =>
        {
            var row = new Dictionary<string, object?>
            {
                ["lineNumber"] = l.No,
                ["itemName"] = Trim(l.Name, 500),
                ["unitPrice"] = (double)l.UnitPrice,
                ["quantity"] = (double)l.Qty,
                ["itemTotalAmountWithoutTax"] = (double)l.Without,
                ["taxPercentage"] = (double)l.VatRate,
                ["taxAmount"] = (double)l.Vat,
                ["itemTotalAmountWithTax"] = (double)l.With,
                ["discount"] = 0.0,
                ["itemDiscount"] = (double)l.LineDiscount,
                ["itemNote"] = l.Note,
            };
            var unit = ResolveInvoiceUnit(l.Unit);
            if (unit != null) row["unitName"] = unit;
            return (object)row;
        }).ToList();

        var hasTax = !string.IsNullOrWhiteSpace(order.EInvoiceBuyerTaxCode);
        var personName = FirstNonEmpty(order.EInvoiceBuyerName, order.CustomerName);
        var companyName = FirstNonEmpty(order.EInvoiceBuyerCompanyName);
        // Không MST → NTD. Có MST: buyerName = người mua; buyerLegalName = doanh nghiệp.
        var buyerName = hasTax
            ? FirstNonEmpty(personName, companyName, ConsumerBuyerLabel)
            : ConsumerBuyerLabel;
        var buyerLegal = hasTax
            ? FirstNonEmpty(companyName, personName)
            : null;
        var (payCode, payName) = MapPaymentMethod(order.PaymentMethod);
        var issuedMs = new DateTimeOffset(DateTime.SpecifyKind(
            order.SaleDate ?? DateTime.UtcNow, DateTimeKind.Utc)).ToUnixTimeMilliseconds();

        var gi = new Dictionary<string, object?>
        {
            ["transactionUuid"] = order.EInvoiceTransactionUuid,
            ["invoiceType"] = s.InvoiceType,
            ["templateCode"] = s.TemplateCode,
            ["invoiceSeries"] = s.InvoiceSeries,
            ["currencyCode"] = "VND",
            ["exchangeRate"] = 1,
            ["adjustmentType"] = opts?.AdjustmentType ?? "1",
            ["paymentStatus"] = true,
            ["cusGetInvoiceRight"] = true,
            ["invoiceIssuedDate"] = issuedMs,
        };
        if (!string.IsNullOrWhiteSpace(opts?.OriginalInvoiceId))
            gi["originalInvoiceId"] = opts!.OriginalInvoiceId;
        if (opts?.OriginalInvoiceIssueDate is long origMs)
            gi["originalInvoiceIssueDate"] = origMs;
        if (!string.IsNullOrWhiteSpace(opts?.AdditionalReferenceDesc))
            gi["additionalReferenceDesc"] = opts!.AdditionalReferenceDesc;
        if (!string.IsNullOrWhiteSpace(opts?.AdditionalReferenceDate))
            gi["additionalReferenceDate"] = opts!.AdditionalReferenceDate;
        if (!string.IsNullOrWhiteSpace(opts?.InvoiceNote))
            gi["invoiceNote"] = opts!.InvoiceNote;

        return new
        {
            generalInvoiceInfo = gi,
            buyerInfo = new Dictionary<string, object?>
            {
                ["buyerName"] = Trim(buyerName, 100),
                ["buyerLegalName"] = hasTax ? Trim(buyerLegal, 200) : null,
                ["buyerTaxCode"] = hasTax ? order.EInvoiceBuyerTaxCode : null,
                ["buyerAddressLine"] = hasTax ? Trim(order.EInvoiceBuyerAddress, 400) : null,
                ["buyerPhoneNumber"] = hasTax ? Trim(order.EInvoiceBuyerPhone, 20) : null,
                ["buyerEmail"] = Trim(order.EInvoiceBuyerEmail, 50),
            },
            payments = new object[]
            {
                new Dictionary<string, object?>
                {
                    ["paymentMethod"] = payCode,
                    // Tên hiển thị trên HĐ Viettel (đồng bộ Easy): Tiền mặt / Chuyển khoản / hỗn hợp
                    ["paymentMethodName"] = MapEasyPayment(order.PaymentMethod),
                },
            },
            itemInfo = items,
            summarizeInfo = new Dictionary<string, object?>
            {
                ["sumOfTotalLineAmountWithoutTax"] = (double)calc.SumWithout,
                ["totalAmountWithoutTax"] = (double)calc.SumWithout,
                ["totalTaxAmount"] = (double)calc.SumVat,
                ["totalAmountWithTax"] = (double)calc.SumWith,
                ["discountAmount"] = (double)calc.ExtraDiscount,
            },
            // Mỗi thuế suất 1 dòng (hàng hóa, phụ thu, phí giao hàng có thể khác thuế suất).
            taxBreakdowns = calc.Buckets.Select(b => (object)new Dictionary<string, object?>
            {
                ["taxPercentage"] = (double)b.Rate,
                ["taxableAmount"] = (double)b.Without,
                ["taxAmount"] = (double)b.Vat,
            }).ToArray(),
        };
    }

    const string ConsumerBuyerLabel = "Bán cho người tiêu dùng";

    string BuildEasyXml(
        PosSaleOrder order,
        List<PosSaleOrderLine> lines,
        PosEInvoiceSetting s,
        int invoiceType = 1,
        string? originalInvoiceNo = null)
    {
        var calc = ComputeInvoice(order, lines, s);
        var hasTax = !string.IsNullOrWhiteSpace(order.EInvoiceBuyerTaxCode);
        var personName = FirstNonEmpty(order.EInvoiceBuyerName, order.CustomerName);
        var companyName = FirstNonEmpty(order.EInvoiceBuyerCompanyName);
        // SoftDreams: Buyer = tên người mua hàng; CusName = tên doanh nghiệp / đơn vị.
        string buyer;
        string cusName;
        if (!hasTax)
        {
            buyer = ConsumerBuyerLabel;
            cusName = ConsumerBuyerLabel;
        }
        else
        {
            cusName = FirstNonEmpty(companyName, personName, ConsumerBuyerLabel);
            buyer = FirstNonEmpty(personName, companyName, ConsumerBuyerLabel);
        }
        var cusCode = hasTax
            ? order.EInvoiceBuyerTaxCode!.Trim()
            : "NTD";
        var arising = DateTime.SpecifyKind(order.SaleDate ?? DateTime.UtcNow, DateTimeKind.Utc)
            .AddHours(7)
            .ToString("dd/MM/yyyy", CultureInfo.InvariantCulture);
        // VATRate cấp hóa đơn = thuế suất hàng hóa; từng dòng (phụ thu / phí GH) mang thuế suất riêng.
        var vatRateStr = Num(calc.VatRate, 0);

        var products = new XElement("Products");
        foreach (var l in calc.Lines)
        {
            var product = new XElement("Product",
                new XElement("No", l.No),
                new XElement("Feature", "1"),
                new XElement("ProdName", l.Name));
            var unit = ResolveInvoiceUnit(l.Unit);
            if (unit != null) product.Add(new XElement("ProdUnit", unit));
            product.Add(
                new XElement("ProdQuantity", Num(l.Qty, 4)),
                new XElement("ProdPrice", Num(l.UnitPrice, 4)),
                new XElement("DiscountAmount", Num(l.LineDiscount, 0)),
                new XElement("Total", Num(l.Without, 0)),
                new XElement("VATRate", Num(l.VatRate, 0)),
                new XElement("VATAmount", Num(l.Vat, 0)),
                new XElement("Amount", Num(l.With, 0)));
            products.Add(product);
        }

        var invoice = new XElement("Invoice",
            new XElement("Ikey", order.EInvoiceTransactionUuid),
            new XElement("Type", invoiceType <= 0 ? 1 : invoiceType),
            new XElement("CusCode", Trim(cusCode, 50) ?? "NTD"),
            new XElement("Buyer", Trim(buyer, 100) ?? ConsumerBuyerLabel),
            new XElement("CusName", Trim(cusName, 200) ?? ConsumerBuyerLabel));
        if (invoiceType == 2 && !string.IsNullOrWhiteSpace(originalInvoiceNo))
            invoice.Add(new XElement("ComInvoiceNo", originalInvoiceNo.Trim()));
        if (hasTax)
        {
            var addr = Trim(order.EInvoiceBuyerAddress, 400);
            if (addr != null) invoice.Add(new XElement("CusAddress", addr));
            var phone = Trim(order.EInvoiceBuyerPhone, 20);
            if (phone != null) invoice.Add(new XElement("CusPhone", phone));
            invoice.Add(new XElement("CusTaxCode", order.EInvoiceBuyerTaxCode!.Trim()));
        }
        var email = Trim(order.EInvoiceBuyerEmail, 50);
        if (email != null) invoice.Add(new XElement("Email", email));
        invoice.Add(
            new XElement("PaymentMethod", MapEasyPayment(order.PaymentMethod)),
            new XElement("ArisingDate", arising),
            new XElement("CurrencyUnit", "VND"),
            products,
            new XElement("Total", Num(calc.SumWithout, 0)),
            new XElement("VATRate", vatRateStr),
            new XElement("VATAmount", Num(calc.SumVat, 0)),
            new XElement("Amount", Num(calc.SumWith, 0)),
            new XElement("DiscountAmount", Num(calc.ExtraDiscount, 0)),
            new XElement("AmountInWords", VndInWords(calc.SumWith)));

        AppendEasyTaxBuckets(invoice, calc);

        var xml = new XElement("Invoices", new XElement("Inv", invoice));
        return xml.ToString(SaveOptions.DisableFormatting);
    }

    /// <summary>ĐVT trên HĐ: chỉ lấy từ hàng hóa/dòng bán; không có thì bỏ (không ghi mặc định).</summary>
    static string? ResolveInvoiceUnit(string? unitName) =>
        string.IsNullOrWhiteSpace(unitName) ? null : unitName.Trim();

    /// <summary>Tổng theo thuế suất SoftDreams: GrossValue{r} / VatAmount{r} / Amount{r} — mỗi thuế suất một bộ.</summary>
    static void AppendEasyTaxBuckets(XElement invoice, InvoiceCalc calc)
    {
        foreach (var b in calc.Buckets)
        {
            var without = Num(b.Without, 0);
            var vat = Num(b.Vat, 0);
            var with = Num(b.With, 0);
            switch (b.Rate)
            {
                case 10:
                    invoice.Add(new XElement("GrossValue10", without), new XElement("VatAmount10", vat), new XElement("Amount10", with));
                    break;
                case 8:
                    invoice.Add(new XElement("GrossValue8", without), new XElement("VatAmount8", vat), new XElement("Amount8", with));
                    break;
                case 5:
                    invoice.Add(new XElement("GrossValue5", without), new XElement("VatAmount5", vat), new XElement("Amount5", with));
                    break;
                case 0:
                    invoice.Add(new XElement("GrossValue0", without), new XElement("VatAmount0", vat), new XElement("Amount0", with));
                    break;
                case -1:
                    invoice.Add(new XElement("GrossValue", without));
                    break;
                default:
                    invoice.Add(new XElement("GrossValueNDeclared", without), new XElement("VatAmountNDeclared", vat), new XElement("AmountNDeclared", with));
                    break;
            }
        }
    }

    /// <summary>Thuế suất / không chịu thuế của từng mặt hàng trong đơn (chế độ thuế theo mặt hàng).</summary>
    Dictionary<Guid, (decimal Rate, bool Exempt)>? _productVat;

    /// <summary>
    /// Dòng hàng sau khi trừ phần đã trả (bản sao, không ghi lại đơn). Trả hàng giảm Total nhưng giữ dòng gốc → trước đây
    /// hóa đơn vẫn ghi đủ món đã trả và dồn tiền hoàn thành «chiết khấu» chia lên mọi dòng (A 100.000 + B 50.000×2, trả
    /// 1 B → A 75.000, B×2 75.000); trả hết thì mọi món 0đ.
    /// </summary>
    async Task<List<PosSaleOrderLine>> NetOfReturnsAsync(PosSaleOrder order, List<PosSaleOrderLine> lines, CancellationToken ct)
    {
        var returned = await db.PosSaleReturnLines.AsNoTracking()
            .Where(r => r.StoreId == order.StoreId && r.SaleOrderId == order.Id && r.Deleted == null && r.Qty > 0)
            .GroupBy(r => r.SaleOrderLineId)
            .Select(g => new { g.Key, Qty = g.Sum(x => x.Qty) })
            .ToDictionaryAsync(x => x.Key, x => x.Qty, ct);
        if (returned.Count == 0) return lines;
        var result = new List<PosSaleOrderLine>(lines.Count);
        foreach (var l in lines)
        {
            if (!returned.TryGetValue(l.Id, out var rq) || l.Qty <= 0) { result.Add(l); continue; }
            var left = l.Qty - rq;
            if (left <= 0) continue;
            var copy = (PosSaleOrderLine)CloneMethod.Invoke(l, null)!;
            copy.LineTotal = RoundVnd(l.LineTotal * left / l.Qty);
            copy.DiscountAmount = RoundVnd(l.DiscountAmount * left / l.Qty);
            copy.Qty = left;
            result.Add(copy);
        }
        return result;
    }

    static readonly System.Reflection.MethodInfo CloneMethod = typeof(object).GetMethod(
        "MemberwiseClone", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!;

    async Task PrimeProductVatAsync(Guid storeId, List<PosSaleOrderLine> lines, CancellationToken ct)
    {
        var ids = lines.Select(l => l.ProductId).Distinct().ToList();
        _productVat = ids.Count == 0
            ? new()
            : await db.PosProducts.AsNoTracking().IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId && ids.Contains(p.Id))
                .ToDictionaryAsync(p => p.Id, p => (p.VatRate, p.VatExempt), ct);
    }

    /// <summary>
    /// Thuế theo từng mặt hàng: VAT mỗi dòng = phần tiền dòng × thuế suất của hàng (miễn thuế → KCT). Chỉ dùng khi tổng
    /// khớp VAT đơn đã thu (lệch do làm tròn ≤ 1đ / dòng) — tức đơn được tính thuế theo mặt hàng. Trước đây cả hóa đơn
    /// một thuế suất suy từ tổng (đồ ăn 8% + bia 10% → 9% → ép 10%): VAT hóa đơn 20.000 trong khi khách trả 18.000.
    /// </summary>
    (decimal[] Vats, decimal[] Rates)? PerItemVat(PosSaleOrder order, List<PosSaleOrderLine> lines, List<decimal> lineNets)
    {
        if (_productVat == null || order.VatAmount <= 0 || lines.Count == 0) return null;
        var rates = new decimal[lines.Count];
        var vats = new decimal[lines.Count];
        for (var i = 0; i < lines.Count; i++)
        {
            if (!_productVat.TryGetValue(lines[i].ProductId, out var pv)) return null;
            rates[i] = pv.Exempt ? -2 : pv.Rate;
            if (rates[i] is not (-2 or 0 or 5 or 8 or 10)) return null;
            vats[i] = rates[i] > 0 ? RoundVnd(lineNets[i] * rates[i] / 100m) : 0;
        }
        if (rates.Distinct().Count() < 2) return null; // một thuế suất: cách cũ đã đúng
        var diff = RoundVnd(order.VatAmount) - vats.Sum();
        if (Math.Abs(diff) > lines.Count) return null;
        if (diff != 0)
        {
            var big = -1;
            for (var i = 0; i < lines.Count; i++)
                if (rates[i] > 0 && (big < 0 || lineNets[i] > lineNets[big])) big = i;
            if (big < 0 || vats[big] + diff < 0) return null;
            vats[big] += diff;
        }
        return (vats, rates);
    }

    InvoiceCalc ComputeInvoice(PosSaleOrder order, List<PosSaleOrderLine> lines, PosEInvoiceSetting s)
    {
        var taxMode = (s.TaxMode ?? "included").ToLowerInvariant();
        var taxPct = s.DefaultTaxPercent;
        if (taxMode == "added" && order.VatAmount <= 0)
        {
            // Đơn không thu VAT (thu ngân chọn «Không VAT», hàng đều miễn thuế): trước đây vẫn cộng thuế mặc định →
            // khách trả 100.000, hóa đơn 108.000. Không cộng thuế khách chưa trả.
            taxMode = "none";
        }
        if (order.VatAmount > 0)
        {
            taxMode = "added";
            var net = order.Total > 0 ? order.Total : lines.Sum(l => l.LineTotal);
            if (net > 0)
                taxPct = Math.Round(order.VatAmount / net * 100m, 0, MidpointRounding.AwayFromZero);
            if (taxPct is not (0 or 5 or 8 or 10))
                taxPct = 10;
        }
        else if (taxMode == "none" || taxPct <= 0)
        {
            taxMode = "none";
            taxPct = -2;
        }

        var goodsRate = taxMode == "none" ? -2 : taxPct;
        var extraDiscount = Math.Max(0, lines.Sum(l => l.LineTotal) - order.Total);
        var lineNets = Allocate(lines.Select(l => l.LineTotal).ToList(), extraDiscount);
        var withouts = new decimal[lines.Count];
        var vats = new decimal[lines.Count];
        var perItem = taxMode == "added" ? PerItemVat(order, lines, lineNets) : null;
        for (var i = 0; i < lines.Count; i++)
        {
            if (perItem is { } pi)
            {
                withouts[i] = lineNets[i];
                vats[i] = pi.Vats[i];
                continue;
            }
            var net = lineNets[i];
            if (taxMode == "none")
            {
                withouts[i] = net;
                vats[i] = 0;
            }
            else if (taxMode == "added")
            {
                withouts[i] = net;
                vats[i] = RoundVnd(net * taxPct / 100m);
            }
            else
            {
                withouts[i] = taxPct > 0 ? RoundVnd(net / (1 + taxPct / 100m)) : net;
                vats[i] = net - withouts[i];
            }
        }

        // VAT cộng thêm: làm tròn từng dòng có thể lệch vài đồng so với VAT đơn đã thu → dồn chênh lệch
        // vào dòng lớn nhất để tổng hóa đơn = tiền khách trả (chỉ khi lệch do làm tròn, ≤ 1đ / dòng).
        if (taxMode == "added" && order.VatAmount > 0 && lines.Count > 0 && perItem == null)
        {
            var diff = RoundVnd(order.VatAmount) - vats.Sum();
            if (diff != 0 && Math.Abs(diff) <= lines.Count)
            {
                var big = Array.IndexOf(withouts, withouts.Max());
                if (vats[big] + diff >= 0) vats[big] += diff;
            }
        }

        var calcLines = new List<LineCalc>(lines.Count + 2);
        for (var i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            var qty = line.Qty <= 0 ? 1 : line.Qty;
            calcLines.Add(new LineCalc(
                i + 1,
                LineName(line),
                ResolveInvoiceUnit(line.UnitName) ?? "",
                qty,
                RoundMoney(withouts[i] / qty, 4),
                withouts[i],
                vats[i],
                withouts[i] + vats[i],
                line.DiscountAmount,
                line.LineNote,
                perItem is { } pr ? pr.Rates[i] : goodsRate));
        }

        // Phụ thu / phí giao hàng: số khách trả là giá cuối (đã gồm VAT) → tách ngược theo thuế suất riêng.
        AddFeeLine(calcLines, SurchargeLineName, order.SurchargeAmount,
            ResolveFeeRate(s.SurchargeTaxPercent, goodsRate));
        AddFeeLine(calcLines, DeliveryFeeLineName, order.DeliveryFee,
            ResolveFeeRate(s.DeliveryFeeTaxPercent, goodsRate));

        var buckets = calcLines
            .GroupBy(l => l.VatRate)
            .Select(g => new TaxBucket(g.Key, g.Sum(l => l.Without), g.Sum(l => l.Vat), g.Sum(l => l.With)))
            .ToList();
        return new InvoiceCalc(
            calcLines,
            calcLines.Sum(l => l.Without),
            calcLines.Sum(l => l.Vat),
            calcLines.Sum(l => l.With),
            extraDiscount,
            goodsRate,
            buckets);
    }

    internal const string SurchargeLineName = "Phụ thu";
    internal const string DeliveryFeeLineName = "Phí giao hàng";

    /// <summary>Thuế suất hợp lệ cho phụ thu / phí GH: 0, 5, 8, 10, -1 = KCT, -2 = KKKNT; khác → null (theo hàng hóa).</summary>
    internal static decimal? NormalizeFeeTaxPercent(decimal? v) =>
        v is 0 or 5 or 8 or 10 or -1 or -2 ? v : null;

    static decimal ResolveFeeRate(decimal? configured, decimal goodsRate) =>
        NormalizeFeeTaxPercent(configured) ?? goodsRate;

    /// <summary>Dòng phí (số tiền đã gồm VAT): chưa thuế = phí / (1 + r), VAT = phí − chưa thuế; KCT/KKKNT/0% không thuế.</summary>
    static void AddFeeLine(List<LineCalc> calcLines, string name, decimal amount, decimal rate)
    {
        var gross = RoundVnd(amount);
        if (gross <= 0) return;
        var without = rate > 0 ? RoundVnd(gross / (1 + rate / 100m)) : gross;
        calcLines.Add(new LineCalc(
            calcLines.Count + 1, name, "", 1, without, without, gross - without, gross, 0, null, rate));
    }

    static string LineName(PosSaleOrderLine line)
    {
        var name = line.ProductName;
        if (string.IsNullOrWhiteSpace(line.ToppingsJson)) return name;
        try
        {
            using var doc = JsonDocument.Parse(line.ToppingsJson);
            if (doc.RootElement.ValueKind == JsonValueKind.Array)
            {
                var extras = new List<string>();
                foreach (var e in doc.RootElement.EnumerateArray())
                {
                    if (!e.TryGetProperty("name", out var n)) continue;
                    var label = n.GetString()?.Trim();
                    if (string.IsNullOrWhiteSpace(label)) continue;
                    var qty = 1m;
                    if ((e.TryGetProperty("qty", out var qEl) || e.TryGetProperty("Qty", out qEl))
                        && qEl.TryGetDecimal(out var q) && q > 1)
                        qty = q;
                    extras.Add(qty > 1 ? $"{label} x{qty:0.##}" : label);
                }
                if (extras.Count > 0)
                    name = $"{name} ({string.Join(", ", extras)})";
            }
        }
        catch { /* ignore topping parse */ }
        return name;
    }

    /// <summary>VatRate: 0/5/8/10, -1 = KCT, -2 = KKKNT.</summary>
    sealed record LineCalc(
        int No, string Name, string Unit, decimal Qty, decimal UnitPrice,
        decimal Without, decimal Vat, decimal With, decimal LineDiscount, string? Note, decimal VatRate);

    /// <summary>Tổng theo từng thuế suất (bảng tổng hợp thuế trên hóa đơn).</summary>
    sealed record TaxBucket(decimal Rate, decimal Without, decimal Vat, decimal With);

    /// <summary>VatRate = thuế suất hàng hóa; Buckets = mọi thuế suất trên hóa đơn (gồm phụ thu / phí GH).</summary>
    sealed record InvoiceCalc(
        List<LineCalc> Lines, decimal SumWithout, decimal SumVat, decimal SumWith,
        decimal ExtraDiscount, decimal VatRate, List<TaxBucket> Buckets);

    static List<decimal> Allocate(List<decimal> amounts, decimal extraDiscount)
    {
        var sum = amounts.Sum();
        if (extraDiscount <= 0 || sum <= 0) return amounts;
        var left = extraDiscount;
        var result = new List<decimal>(amounts.Count);
        for (var i = 0; i < amounts.Count; i++)
        {
            var share = i == amounts.Count - 1
                ? left
                : RoundVnd(extraDiscount * amounts[i] / sum);
            if (i < amounts.Count - 1) left -= share;
            result.Add(Math.Max(0, amounts[i] - share));
        }
        return result;
    }

    /// <summary>
    /// Viettel: paymentMethod = 1/2/3; Name = TM / CK / TM/CK.
    /// POS lưu nhãn thực tế: «Tiền mặt», «VietQR», «Vietcombank 1234», hoặc «Tiền mặt + …».
    /// </summary>
    static (string Code, string Name) MapPaymentMethod(string? method)
    {
        var raw = (method ?? "").Trim();
        if (string.IsNullOrEmpty(raw))
            return ("1", "TM");

        var parts = raw.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var kinds = parts.Select(ClassifyPaymentPart).Distinct().ToList();
        var hasCash = kinds.Contains("TM");
        var hasTransfer = kinds.Contains("CK");
        if (hasCash && hasTransfer)
            return ("3", "TM/CK");
        if (hasTransfer && !hasCash)
            return ("2", "CK");
        return ("1", "TM");
    }

    static string ClassifyPaymentPart(string part)
    {
        var lower = part.Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(lower)) return "TM";
        if (lower is "tiền mặt" or "tm" or "cash")
            return "TM";
        if (lower.StartsWith("tiền mặt", StringComparison.Ordinal))
            return "TM";
        if (lower.Contains("chuyển", StringComparison.Ordinal) ||
            lower.Contains("vietqr", StringComparison.Ordinal) ||
            lower.Contains("ngân hàng", StringComparison.Ordinal) ||
            lower.Contains("bank", StringComparison.Ordinal) ||
            lower == "ck" ||
            lower.Contains("thẻ", StringComparison.Ordinal) ||
            lower.Contains("card", StringComparison.Ordinal) ||
            lower.Contains("ví điện", StringComparison.Ordinal) ||
            lower.Contains("ewallet", StringComparison.Ordinal) ||
            // Nhãn CK từ POS: «Vietcombank 0123456789» (có số TK, không phải tiền mặt)
            lower.Any(char.IsDigit))
            return "CK";
        return "TM";
    }

    /// <summary>Easy SoftDreams: Tiền mặt | Chuyển khoản | Chuyển khoản/Tiền mặt.</summary>
    static string MapEasyPayment(string? method) => MapPaymentMethod(method).Name switch
    {
        "CK" => "Chuyển khoản",
        "TM/CK" => "Chuyển khoản/Tiền mặt",
        _ => "Tiền mặt",
    };

    static string NormalizeProvider(string? raw)
    {
        var p = (raw ?? "").Trim();
        if (p.Equals("Easy", StringComparison.OrdinalIgnoreCase) ||
            p.Equals("EasyInvoice", StringComparison.OrdinalIgnoreCase) ||
            p.Contains("easy", StringComparison.OrdinalIgnoreCase))
            return "Easy";
        if (p.Equals("Misa", StringComparison.OrdinalIgnoreCase) ||
            p.Contains("misa", StringComparison.OrdinalIgnoreCase))
            return "Misa";
        if (p.Contains("vnpt", StringComparison.OrdinalIgnoreCase))
            return "Vnpt";
        return "Viettel";
    }

    /// <summary>
    /// SoftDreams (portal Sen Garden): cột «Mẫu số» = cả chuỗi Pattern (vd. 1C26MAA),
    /// cột «Ký hiệu» thường trống. API nhận Pattern đầy đủ + Serial rỗng.
    /// Vẫn hỗ trợ nhập tách 1 + C26MAA → ghép thành 1C26MAA.
    /// TemplateCode = Pattern; InvoiceSeries = Serial (có thể rỗng).
    /// </summary>
    internal static (string Pattern, string Serial) ResolveEasyPatternSerial(PosEInvoiceSetting s)
    {
        var a = (s.TemplateCode ?? "").Trim().Replace(" ", "");
        var b = (s.InvoiceSeries ?? "").Trim().Replace(" ", "");

        if (LooksLikeEasyCombinedPattern(a))
            return (a.ToUpperInvariant(), "");
        if (LooksLikeEasyCombinedPattern(b))
            return (b.ToUpperInvariant(), "");

        // Nhập tách: mẫu số + ký hiệu → ghép kiểu portal SoftDreams
        if (LooksLikeEasyPattern(a) && LooksLikeEasySerial(b))
            return (($"{a}{b}").ToUpperInvariant(), "");
        if (LooksLikeEasyPattern(b) && LooksLikeEasySerial(a))
            return (($"{b}{a}").ToUpperInvariant(), "");

        // Fallback: giữ nguyên (Pattern / Serial riêng nếu SoftDreams yêu cầu)
        return (a, b);
    }

    static bool LooksLikeEasyCombinedPattern(string v)
    {
        if (string.IsNullOrWhiteSpace(v) || v.Length < 4) return false;
        var i = 0;
        while (i < v.Length && char.IsDigit(v[i])) i++;
        return i is >= 1 and <= 2 && i < v.Length && char.IsLetter(v[i]);
    }

    static bool LooksLikeEasyPattern(string v) =>
        !string.IsNullOrWhiteSpace(v) && v.All(char.IsDigit) && v.Length <= 2;

    static bool LooksLikeEasySerial(string v) =>
        !string.IsNullOrWhiteSpace(v) && char.IsLetter(v[0]) && v.Length >= 3;

    static string NormalizeBaseUrl(string provider, string? raw)
    {
        return provider switch
        {
            "Easy" => EasyInvoiceClient.NormalizeBaseUrl(raw),
            "Misa" => MisaMeInvoiceClient.NormalizeBaseUrl(raw),
            "Vnpt" => VnptInvoiceClient.NormalizeBaseUrl(raw),
            _ => ViettelSInvoiceClient.NormalizeBaseUrl(raw),
        };
    }

    static string Num(decimal v, int decimals)
    {
        var rounded = decimals <= 0
            ? RoundVnd(v)
            : RoundMoney(v, decimals);
        return rounded.ToString(decimals <= 0 ? "0" : "0.####", CultureInfo.InvariantCulture);
    }

    static string SanitizeCode(string raw)
    {
        var sb = new StringBuilder();
        foreach (var c in raw)
        {
            if (char.IsLetterOrDigit(c)) sb.Append(c);
            if (sb.Length >= 40) break;
        }
        return sb.Length > 0 ? sb.ToString() : "KL";
    }

    static string VndInWords(decimal amount)
    {
        var n = (long)RoundVnd(amount);
        if (n == 0) return "Không đồng";
        var negative = n < 0;
        if (negative) n = -n;
        var words = ReadVndGroups(n);
        if (string.IsNullOrWhiteSpace(words)) return "Không đồng";
        words = char.ToUpper(words[0], CultureInfo.GetCultureInfo("vi-VN")) + words[1..];
        return negative ? $"Âm {words} đồng" : $"{words} đồng";
    }

    static string ReadVndGroups(long n)
    {
        string[] scales = ["", " nghìn", " triệu", " tỷ", " nghìn tỷ"];
        var parts = new List<string>();
        var scale = 0;
        while (n > 0 && scale < scales.Length)
        {
            var group = (int)(n % 1000);
            n /= 1000;
            if (group > 0)
            {
                var g = ReadVndTriple(group, scale > 0 && n > 0);
                parts.Insert(0, g + scales[scale]);
            }
            scale++;
        }
        return string.Join(" ", parts).Trim();
    }

    static string ReadVndTriple(int n, bool padHundred)
    {
        string[] digits = ["không", "một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín"];
        var hundred = n / 100;
        var ten = (n % 100) / 10;
        var unit = n % 10;
        var sb = new StringBuilder();
        if (hundred > 0)
        {
            sb.Append(digits[hundred]).Append(" trăm");
        }
        else if (padHundred && (ten > 0 || unit > 0))
        {
            sb.Append("không trăm");
        }

        if (ten > 1)
        {
            if (sb.Length > 0) sb.Append(' ');
            sb.Append(digits[ten]).Append(" mươi");
            if (unit == 1) sb.Append(" mốt");
            else if (unit == 4) sb.Append(" tư");
            else if (unit == 5) sb.Append(" lăm");
            else if (unit > 0) sb.Append(' ').Append(digits[unit]);
        }
        else if (ten == 1)
        {
            if (sb.Length > 0) sb.Append(' ');
            sb.Append("mười");
            if (unit == 5) sb.Append(" lăm");
            else if (unit > 0) sb.Append(' ').Append(digits[unit]);
        }
        else if (unit > 0)
        {
            if (sb.Length > 0) sb.Append(" linh ");
            else if (padHundred) sb.Append("linh ");
            if (unit == 4 && sb.Length > 0) sb.Append("bốn");
            else sb.Append(digits[unit]);
        }
        return sb.ToString().Trim();
    }

    static decimal RoundVnd(decimal v) => Math.Round(v, 0, MidpointRounding.AwayFromZero);
    static decimal RoundMoney(decimal v, int d) => Math.Round(v, d, MidpointRounding.AwayFromZero);

    static string FirstNonEmpty(params string?[] values)
    {
        foreach (var v in values)
        {
            if (!string.IsNullOrWhiteSpace(v)) return v.Trim();
        }
        return "";
    }

    static string? Trim(string? s, int max)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        s = s.Trim();
        return s.Length <= max ? s : s[..max];
    }
}
