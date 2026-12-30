using ZKTecoADMS.Api.Controllers.Base;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Services.EInvoice;

public partial class PosEInvoiceService
{
    public static object Snapshot(PosSaleOrder order) => new
    {
        order.Id,
        order.OrderNo,
        order.EInvoiceStatus,
        order.EInvoiceProvider,
        order.EInvoiceNo,
        order.EInvoiceSeries,
        order.EInvoiceCode,
        order.EInvoiceReservationCode,
        order.EInvoiceIssuedAt,
        order.EInvoiceError,
        order.EInvoiceKind,
        order.EInvoiceOriginalNo,
        order.EInvoiceCancelledAt,
        order.EInvoiceCancelReason,
        order.EInvoiceEmailSentAt,
        order.EInvoiceEmailTo,
        order.EInvoiceBuyerName,
        order.EInvoiceBuyerEmail,
        order.EInvoiceBuyerTaxCode,
    };

    public async Task<object> ListAsync(
        Guid storeId,
        DateTime fromUtc,
        DateTime toUtc,
        string? status,
        string? q,
        int page,
        int pageSize,
        CancellationToken ct = default,
        Application.Interfaces.IBranchContext? bctx = null)
    {
        if (page < 1) page = 1;
        if (pageSize is < 1 or > 200) pageSize = 50;

        var attention = string.Equals(status?.Trim(), "attention", StringComparison.OrdinalIgnoreCase);
        var scoped = db.PosSaleOrders.AsNoTracking().Where(o =>
            o.StoreId == storeId && o.Deleted == null &&
            (o.SaleDate ?? o.CreatedAt) >= fromUtc && (o.SaleDate ?? o.CreatedAt) < toUtc)
            .ApplyBranchScope(bctx);
        // «Cần xử lý»: hóa đơn điện tử còn hiệu lực nhưng đơn bán đã hủy hoặc đã có trả hàng → phải hủy / điều chỉnh với cơ quan thuế.
        var query = attention
            ? scoped.Where(o => o.EInvoiceStatus == "Issued" &&
                (o.Status == Domain.Enums.PosSaleOrderStatus.Cancelled ||
                 (o.Status == Domain.Enums.PosSaleOrderStatus.Completed && db.PosStockTransactions.Any(t =>
                     t.SaleOrderId == o.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                     t.TransactionType == Domain.Enums.PosStockTransactionType.Return &&
                     (t.Note == null || (!t.Note.StartsWith("Hủy đơn") && !t.Note.StartsWith("Hủy trả hàng")))))))
            : scoped.Where(o => o.Status == Domain.Enums.PosSaleOrderStatus.Completed);

        if (!attention && !string.IsNullOrWhiteSpace(status) &&
            !status.Equals("all", StringComparison.OrdinalIgnoreCase))
        {
            var st = status.Trim();
            if (st.Equals("email", StringComparison.OrdinalIgnoreCase))
                query = query.Where(o => o.EInvoiceEmailSentAt != null);
            else if (st.Equals("replacement", StringComparison.OrdinalIgnoreCase))
                query = query.Where(o => o.EInvoiceKind == "Replacement");
            else
                query = query.Where(o => o.EInvoiceStatus == st);
        }

        if (!string.IsNullOrWhiteSpace(q))
        {
            var s = q.Trim();
            query = query.Where(o =>
                o.OrderNo.Contains(s) ||
                (o.CustomerName != null && o.CustomerName.Contains(s)) ||
                (o.EInvoiceNo != null && o.EInvoiceNo.Contains(s)) ||
                (o.EInvoiceBuyerName != null && o.EInvoiceBuyerName.Contains(s)) ||
                (o.EInvoiceBuyerEmail != null && o.EInvoiceBuyerEmail.Contains(s)));
        }

        var total = await query.CountAsync(ct);
        var items = await query
            .OrderByDescending(o => o.SaleDate ?? o.CreatedAt)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(o => new
            {
                o.Id,
                o.OrderNo,
                SaleDate = o.SaleDate ?? o.CreatedAt,
                o.Total,
                o.VatAmount,
                // Giá trị hóa đơn = tiền hàng + VAT + phụ thu + phí giao hàng (= PayableTotal, khớp HĐĐT).
                GrandTotal = o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee,
                OrderStatus = o.Status,
                HasReturn = o.Status == Domain.Enums.PosSaleOrderStatus.Completed && db.PosStockTransactions.Any(t =>
                    t.SaleOrderId == o.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                    t.TransactionType == Domain.Enums.PosStockTransactionType.Return &&
                    (t.Note == null || (!t.Note.StartsWith("Hủy đơn") && !t.Note.StartsWith("Hủy trả hàng")))),
                o.CustomerName,
                o.EInvoiceStatus,
                o.EInvoiceProvider,
                o.EInvoiceNo,
                o.EInvoiceSeries,
                o.EInvoiceCode,
                o.EInvoiceReservationCode,
                o.EInvoiceIssuedAt,
                o.EInvoiceError,
                o.EInvoiceKind,
                o.EInvoiceOriginalNo,
                o.EInvoiceCancelledAt,
                o.EInvoiceCancelReason,
                o.EInvoiceEmailSentAt,
                o.EInvoiceEmailTo,
                o.EInvoiceBuyerName,
                o.EInvoiceBuyerEmail,
                o.EInvoiceBuyerTaxCode,
            })
            .ToListAsync(ct);

        return new { items, total, page, pageSize };
    }

    public Task SaveDraftAsync(
        PosSaleOrder order, EInvoiceBuyerInput? buyer, CancellationToken ct = default) =>
        IssueNowAsync(order, buyer, draftOnly: true, ct);

    public async Task CancelAsync(
        PosSaleOrder order, string? reason, string? agreementDesc, CancellationToken ct = default)
    {
        using var gate = EInvoiceOrderGate.Enter(order.Id);
        await ReloadInvoiceFieldsAsync(order, ct);
        if (!string.Equals(order.EInvoiceStatus, "Issued", StringComparison.OrdinalIgnoreCase) &&
            !string.Equals(order.EInvoiceStatus, "Pending", StringComparison.OrdinalIgnoreCase) &&
            !string.Equals(order.EInvoiceStatus, "Draft", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Chỉ hủy được hóa đơn đã xuất, nháp hoặc chờ ký");
        if (string.IsNullOrWhiteSpace(order.EInvoiceNo) &&
            string.IsNullOrWhiteSpace(order.EInvoiceTransactionUuid))
            throw new InvalidOperationException("Đơn chưa có số hóa đơn / mã giao dịch để hủy");

        var settings = await GetOrCreateSettingsAsync(order.StoreId, ct);
        var provider = NormalizeProvider(settings.Provider);
        var why = string.IsNullOrWhiteSpace(reason) ? "Hủy hóa đơn theo yêu cầu cửa hàng" : reason.Trim();
        var agree = string.IsNullOrWhiteSpace(agreementDesc) ? why : agreementDesc.Trim();

        if (provider == "Viettel")
        {
            if (string.IsNullOrWhiteSpace(order.EInvoiceNo))
                throw new InvalidOperationException("Viettel cần số hóa đơn để hủy");
            var token = await viettel.GetAccessTokenAsync(
                order.StoreId, settings.ApiBaseUrl, settings.Username, settings.Password, ct);
            var issued = order.EInvoiceIssuedAt ?? order.SaleDate ?? DateTime.UtcNow;
            var cancelled = await viettel.CancelInvoiceAsync(
                settings.ApiBaseUrl, token, settings.SupplierTaxCode,
                order.EInvoiceNo, issued, agree, DateTime.UtcNow, why,
                settings.TemplateCode, ct);
            if (!cancelled.Ok)
                throw new InvalidOperationException(cancelled.Error ?? cancelled.ErrorCode ?? "Viettel từ chối hủy hóa đơn");
        }
        else if (provider == "Easy")
        {
            var (pattern, serial) = ResolveEasyPatternSerial(settings);
            var ikey = order.EInvoiceTransactionUuid
                ?? throw new InvalidOperationException("Easy Invoice cần ikey để hủy");
            var cancelled = await easy.CancelAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                ikey, pattern, serial, ct);
            if (!cancelled.Ok)
                throw new InvalidOperationException(cancelled.Error ?? cancelled.ErrorCode ?? "Easy Invoice từ chối hủy hóa đơn");
        }
        else if (provider == "Misa")
        {
            var transactionId = order.EInvoiceReservationCode
                ?? throw new InvalidOperationException("MISA cần mã tra cứu (TransactionID) để hủy — thử Đồng bộ trước");
            var token = await MisaTokenAsync(order.StoreId, settings, ct);
            var cancelled = await misa.CancelAsync(
                settings.ApiBaseUrl, token, settings.SupplierTaxCode, transactionId,
                FirstNonEmpty(order.EInvoiceSeries, ResolveMisaSeries(settings)), why, ct);
            if (!cancelled.Ok)
                throw new InvalidOperationException(cancelled.Error ?? "MISA từ chối hủy hóa đơn");
        }
        else if (provider == "Vnpt")
        {
            var fkey = order.EInvoiceTransactionUuid
                ?? throw new InvalidOperationException("VNPT cần fkey để hủy");
            var cancelled = await vnpt.CancelAsync(
                settings.ApiBaseUrl, settings.ServiceAccount, settings.ServicePassword,
                settings.Username, settings.Password, fkey, ct);
            if (!cancelled.Ok)
                throw new InvalidOperationException(cancelled.Error ?? "VNPT từ chối hủy hóa đơn");
        }
        else
            throw new InvalidOperationException($"Nhà cung cấp {provider} chưa hỗ trợ hủy hóa đơn");

        order.EInvoiceStatus = "Cancelled";
        order.EInvoiceCancelledAt = DateTime.UtcNow;
        order.EInvoiceCancelReason = Trim(why, 400);
        order.EInvoiceError = null;
        await db.SaveChangesAsync(ct);
    }

    public async Task ReplaceAsync(
        PosSaleOrder order, string? reason, EInvoiceBuyerInput? buyer, CancellationToken ct = default)
    {
        using var gate = EInvoiceOrderGate.Enter(order.Id);
        var seenNo = order.EInvoiceNo;
        await ReloadInvoiceFieldsAsync(order, ct);
        // Máy khác vừa thay thế xong: số đang cầm là hóa đơn cũ → không thay thế chồng lên hóa đơn thay thế.
        if (!string.IsNullOrWhiteSpace(seenNo) && !string.Equals(seenNo, order.EInvoiceNo, StringComparison.Ordinal))
            throw new InvalidOperationException("Hóa đơn vừa được thay đổi ở máy khác — tải lại đơn rồi thử lại.");
        if (!string.Equals(order.EInvoiceStatus, "Issued", StringComparison.OrdinalIgnoreCase) ||
            string.IsNullOrWhiteSpace(order.EInvoiceNo))
            throw new InvalidOperationException("Chỉ thay thế được hóa đơn đã phát hành có số");

        var settings = await GetOrCreateSettingsAsync(order.StoreId, ct);
        if (!settings.Enabled)
            throw new InvalidOperationException("Chưa bật hóa đơn điện tử cho cửa hàng");

        var provider = NormalizeProvider(settings.Provider);
        var originalNo = order.EInvoiceNo!;
        var originalUuid = order.EInvoiceTransactionUuid;
        var originalSeries = order.EInvoiceSeries;
        var originalLookup = order.EInvoiceReservationCode;
        var prevKind = order.EInvoiceKind;
        var prevOriginalNo = order.EInvoiceOriginalNo;
        var originalIssued = order.EInvoiceIssuedAt ?? order.SaleDate ?? DateTime.UtcNow;
        var why = string.IsNullOrWhiteSpace(reason)
            ? $"Thay thế hóa đơn {originalNo}"
            : reason.Trim();

        ApplyBuyerSnapshot(order, buyer ?? await BuyerFromCustomerAsync(order, ct));
        if (string.IsNullOrWhiteSpace(order.EInvoiceBuyerName))
            order.EInvoiceBuyerName = order.CustomerName;

        order.EInvoiceTransactionUuid = Guid.NewGuid().ToString();
        order.EInvoiceProvider = provider;
        order.EInvoiceKind = "Replacement";
        order.EInvoiceOriginalNo = originalNo;
        order.EInvoiceStatus = "Pending";
        order.EInvoiceError = null;
        order.EInvoiceNo = null;
        order.EInvoiceCode = null;
        order.EInvoiceReservationCode = null;
        await db.SaveChangesAsync(ct);

        var lines = await LoadLinesAsync(order, ct);
        var origMs = new DateTimeOffset(DateTime.SpecifyKind(originalIssued, DateTimeKind.Utc))
            .ToUnixTimeMilliseconds();
        var agreeDate = DateTime.UtcNow.AddHours(7).ToString("yyyyMMddHHmmss");

        try
        {
            if (provider == "Easy")
            {
                await IssueEasyAsync(
                    order, lines, settings,
                    draftOnly: false, signExistingDraft: false,
                    easyType: 2, originalNo: originalNo, originalIkey: originalUuid, ct: ct);
            }
            else if (provider == "Misa")
            {
                await IssueMisaAsync(order, lines, settings,
                    new MisaReplaceInfo(originalNo, FirstNonEmpty(originalSeries, ResolveMisaSeries(settings)),
                        originalIssued, why),
                    ct);
            }
            else if (provider == "Vnpt")
            {
                if (string.IsNullOrWhiteSpace(originalUuid))
                    throw new InvalidOperationException("VNPT cần fkey hóa đơn gốc để thay thế");
                await IssueVnptAsync(order, lines, settings, originalFkey: originalUuid, ct);
            }
            else
            {
                await IssueViettelAsync(
                    order, lines, settings, draftOnly: false,
                    opts: new ViettelIssueOpts(
                        AdjustmentType: "3",
                        OriginalInvoiceId: originalNo,
                        OriginalInvoiceIssueDate: origMs,
                        AdditionalReferenceDesc: why,
                        AdditionalReferenceDate: agreeDate,
                        InvoiceNote: why),
                    ct: ct);
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Replace e-invoice failed for order {OrderNo}", order.OrderNo);
            var failure = UserErrorText.WithPartnerReply(ex, "SBOX chưa lập xong hóa đơn thay thế. Xem trên trang của hãng đã có hóa đơn mới chưa rồi hãy làm lại.");
            // Không làm «mất» HĐ gốc: trả về trạng thái đã xuất với định danh cũ.
            order.EInvoiceStatus = "Issued";
            order.EInvoiceError = Trim($"Thay thế thất bại: {failure}", 1000);
            order.EInvoiceNo = originalNo;
            order.EInvoiceTransactionUuid = originalUuid;
            order.EInvoiceReservationCode = originalLookup;
            order.EInvoiceSeries = originalSeries;
            order.EInvoiceKind = prevKind;
            order.EInvoiceOriginalNo = prevOriginalNo;
            await db.SaveChangesAsync(ct);
            throw new InvalidOperationException(failure, ex);
        }

        if (string.Equals(order.EInvoiceStatus, "Failed", StringComparison.OrdinalIgnoreCase))
        {
            // Giữ nguyên định danh HĐ gốc để còn hủy / thay thế / xem lại được.
            order.EInvoiceNo = originalNo;
            order.EInvoiceTransactionUuid = originalUuid;
            order.EInvoiceReservationCode = originalLookup;
            order.EInvoiceSeries = originalSeries;
            order.EInvoiceStatus = "Issued";
            order.EInvoiceKind = prevKind;
            order.EInvoiceOriginalNo = prevOriginalNo;
            var failMsg = order.EInvoiceError ?? "Nhà cung cấp từ chối hóa đơn thay thế";
            order.EInvoiceError = $"Thay thế thất bại: {failMsg}";
            await db.SaveChangesAsync(ct);
            throw new InvalidOperationException(failMsg);
        }

        order.EInvoiceKind = "Replacement";
        order.EInvoiceOriginalNo = originalNo;
        await db.SaveChangesAsync(ct);
    }

    public async Task SendEmailAsync(PosSaleOrder order, string? email, CancellationToken ct = default)
    {
        if (!string.Equals(order.EInvoiceStatus, "Issued", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Chỉ gửi email cho hóa đơn đã phát hành");

        var to = FirstNonEmpty(email, order.EInvoiceBuyerEmail);
        if (string.IsNullOrWhiteSpace(to))
            throw new InvalidOperationException("Chưa có email khách hàng để gửi hóa đơn");

        var settings = await GetOrCreateSettingsAsync(order.StoreId, ct);
        if (!string.IsNullOrWhiteSpace(email))
            order.EInvoiceBuyerEmail = email.Trim();

        await SendBuyerEmailCoreAsync(order, settings, to.Trim(), ct);
        await db.SaveChangesAsync(ct);
    }

    public async Task SyncAsync(PosSaleOrder order, CancellationToken ct = default)
    {
        using var gate = EInvoiceOrderGate.Enter(order.Id);
        await ReloadInvoiceFieldsAsync(order, ct);
        if (string.IsNullOrWhiteSpace(order.EInvoiceTransactionUuid))
            throw new InvalidOperationException("Đơn chưa có mã giao dịch HĐĐT để đồng bộ");

        var settings = await GetOrCreateSettingsAsync(order.StoreId, ct);
        var provider = NormalizeProvider(settings.Provider);

        if (provider == "Viettel")
        {
            var token = await viettel.GetAccessTokenAsync(
                order.StoreId, settings.ApiBaseUrl, settings.Username, settings.Password, ct);
            var found = await viettel.SearchByTransactionUuidAsync(
                settings.ApiBaseUrl, token, settings.SupplierTaxCode,
                order.EInvoiceTransactionUuid, ct);
            if (!found.Ok)
                throw new InvalidOperationException(found.Error ?? "Không tìm thấy hóa đơn trên Viettel");
            ApplyViettelResult(
                order, settings, found,
                string.IsNullOrWhiteSpace(found.InvoiceNo) ? "Pending" : "Issued");
            order.EInvoiceError = string.IsNullOrWhiteSpace(found.InvoiceNo)
                ? "Đã đồng bộ — hóa đơn chưa có số (có thể còn nháp)"
                : null;
        }
        else if (provider == "Easy")
        {
            var found = await easy.LookupByIkeyAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                order.EInvoiceTransactionUuid, ct);
            if (!found.Ok)
                throw new InvalidOperationException(found.Error ?? "Không tìm thấy hóa đơn trên Easy Invoice");
            ApplyEasyResult(
                order, settings, found,
                string.IsNullOrWhiteSpace(found.InvoiceNo) ? "Draft" : "Issued");
            order.EInvoiceError = null;
        }
        else if (provider == "Misa")
        {
            await SyncMisaAsync(order, settings, ct);
        }
        else if (provider == "Vnpt")
        {
            await SyncVnptAsync(order, settings, ct);
        }
        else
            throw new InvalidOperationException($"Nhà cung cấp {provider} chưa hỗ trợ đồng bộ");

        await db.SaveChangesAsync(ct);
    }

    static void ResetInvoiceIdentity(PosSaleOrder order)
    {
        order.EInvoiceTransactionUuid = Guid.NewGuid().ToString();
        order.EInvoiceNo = null;
        order.EInvoiceCode = null;
        order.EInvoiceReservationCode = null;
        order.EInvoiceIssuedAt = null;
        order.EInvoiceKind = null;
        order.EInvoiceOriginalNo = null;
        order.EInvoiceCancelledAt = null;
        order.EInvoiceCancelReason = null;
        order.EInvoiceEmailSentAt = null;
        order.EInvoiceEmailTo = null;
        order.EInvoiceError = null;
    }

    async Task<List<PosSaleOrderLine>> LoadLinesAsync(PosSaleOrder order, CancellationToken ct)
    {
        var lines = order.Lines?.Where(l => l.Deleted == null).InEntryOrder();
        if (lines == null || lines.Count == 0)
            lines = await db.PosSaleOrderLines
                .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
                .OrderBy(l => l.CreatedAt).ThenBy(l => l.Id)
                .ToListAsync(ct);
        lines = await NetOfReturnsAsync(order, lines, ct);
        await PrimeProductVatAsync(order.StoreId, lines, ct);
        return lines;
    }

    async Task TrySendBuyerEmailAsync(PosSaleOrder order, PosEInvoiceSetting settings, CancellationToken ct)
    {
        if (!string.Equals(order.EInvoiceStatus, "Issued", StringComparison.OrdinalIgnoreCase))
            return;
        var to = Trim(order.EInvoiceBuyerEmail, 200);
        if (to == null) return;
        try
        {
            await SendBuyerEmailCoreAsync(order, settings, to, ct);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Auto-send e-invoice email failed for {OrderNo}", order.OrderNo);
            if (string.IsNullOrWhiteSpace(order.EInvoiceError))
                order.EInvoiceError = "Đã xuất — gửi email thất bại, thử gửi lại từ quản lý HĐĐT";
            await db.SaveChangesAsync(ct);
        }
    }

    async Task SendBuyerEmailCoreAsync(
        PosSaleOrder order, PosEInvoiceSetting settings, string email, CancellationToken ct)
    {
        var provider = NormalizeProvider(settings.Provider);
        if (provider == "Viettel")
        {
            if (string.IsNullOrWhiteSpace(order.EInvoiceTransactionUuid))
                throw new InvalidOperationException("Thiếu transactionUuid để gửi email Viettel");
            var token = await viettel.GetAccessTokenAsync(
                order.StoreId, settings.ApiBaseUrl, settings.Username, settings.Password, ct);
            var sent = await viettel.SendHtmlMailAsync(
                settings.ApiBaseUrl, token, settings.SupplierTaxCode,
                order.EInvoiceTransactionUuid, ct);
            if (!sent.Ok)
                throw new InvalidOperationException(sent.Error ?? sent.ErrorCode ?? "Viettel từ chối gửi email");
        }
        else if (provider == "Easy")
        {
            var ikey = order.EInvoiceTransactionUuid
                ?? throw new InvalidOperationException("Thiếu ikey để gửi email Easy Invoice");
            var sent = await easy.SendMailAsync(
                settings.ApiBaseUrl, settings.Username, settings.Password, settings.SupplierTaxCode,
                ikey, email, ct);
            if (!sent.Ok)
                throw new InvalidOperationException(sent.Error ?? sent.ErrorCode ?? "Easy Invoice từ chối gửi email");
        }
        else if (provider == "Misa")
        {
            var transactionId = order.EInvoiceReservationCode
                ?? throw new InvalidOperationException("Thiếu mã tra cứu MISA để gửi email — thử Đồng bộ");
            var token = await MisaTokenAsync(order.StoreId, settings, ct);
            var sent = await misa.SendEmailAsync(
                settings.ApiBaseUrl, token, settings.SupplierTaxCode, transactionId,
                FirstNonEmpty(order.EInvoiceBuyerName, order.CustomerName, "Quý khách"), email,
                invoiceWithCode: MisaWithCode(settings), cashRegister: settings.SignType == 5, ct);
            if (!sent.Ok)
                throw new InvalidOperationException(sent.Error ?? "MISA từ chối gửi email");
        }
        else if (provider == "Vnpt")
        {
            // VNPT gửi tới email ghi trên hóa đơn (DCTDTu) — không đổi được người nhận qua API.
            var fkey = order.EInvoiceTransactionUuid
                ?? throw new InvalidOperationException("Thiếu fkey để gửi email VNPT");
            var sent = await vnpt.DeliverAsync(settings.ApiBaseUrl, settings.Username, settings.Password, fkey, ct);
            if (!sent.Ok)
                throw new InvalidOperationException(sent.Error ?? "VNPT từ chối gửi email");
        }
        else
            throw new InvalidOperationException($"Nhà cung cấp {provider} chưa hỗ trợ gửi email");

        order.EInvoiceEmailSentAt = DateTime.UtcNow;
        order.EInvoiceEmailTo = Trim(email, 200);
    }
}
