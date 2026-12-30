using System.Text.Json;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

public interface IPosTingeePaidOrderService
{
    Task<bool> IsTingeeEnabledAsync(Guid storeId, CancellationToken ct = default);
    Task<object?> BuildGuestPaymentAsync(
        Guid storeId,
        PosSaleOrder? order,
        decimal amount,
        string? tableLabel,
        bool paid,
        CancellationToken ct = default);
    Task UpsertWaitingIntentAsync(
        Guid storeId,
        PosSaleOrder order,
        decimal amount,
        string? tableName,
        CancellationToken ct = default);
    /// <summary>Hoàn tất đơn đã nhận CK. Trả câu cảnh báo để đọc loa (vd. chuyển thiếu), null nếu không có.</summary>
    Task<string?> TryFulfillConfirmedIntentAsync(
        PosTransferPaymentIntent intent,
        decimal? paidAmount,
        IHubContext<AttendanceHub>? hub,
        ISystemNotificationService notifications,
        CancellationToken ct = default);

    /// <summary>Tài khoản thật nhận tiền Tingee của cửa hàng (để phiếu thu vào đúng quỹ); null = không xác định.</summary>
    Task<Guid?> ResolveReceiptBankIdAsync(Guid storeId, CancellationToken ct = default);
}

public sealed class PosTingeePaidOrderService(
    ZKTecoDbContext db,
    IPosPrintDispatchService dispatch,
    ZKTecoADMS.Api.Services.EInvoice.PosEInvoiceAutoIssuer eInvoiceAuto,
    ILogger<PosTingeePaidOrderService> logger) : IPosTingeePaidOrderService
{
    public async Task<bool> IsTingeeEnabledAsync(Guid storeId, CancellationToken ct = default)
    {
        var s = await db.PosPaymentGatewaySettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        return s is { TingeeEnabled: true };
    }

    public async Task<object?> BuildGuestPaymentAsync(
        Guid storeId,
        PosSaleOrder? order,
        decimal amount,
        string? tableLabel,
        bool paid,
        CancellationToken ct = default)
    {
        var (bank, tingee) = await ResolvePayBankAsync(storeId, ct);
        if (bank == null) return null;

        var addInfo = TransferMemo(order == null ? null : ExternalIdOf(order), tableLabel, tingee);
        var qrUrl = VietQRBanks.GenerateVietQRUrl(
            bank.BankCode,
            bank.AccountNumber,
            amount > 0 && !paid ? amount : null,
            addInfo,
            string.IsNullOrWhiteSpace(bank.VietQRTemplate) ? "compact2" : bank.VietQRTemplate);
        return new
        {
            qrUrl,
            amount,
            addInfo,
            bankName = bank.BankShortName ?? bank.BankName,
            accountName = bank.AccountName,
            accountNumber = bank.AccountNumber,
            orderNo = order?.OrderNo,
            orderId = order?.Id,
            tingee,
            paid,
        };
    }

    public async Task UpsertWaitingIntentAsync(
        Guid storeId,
        PosSaleOrder order,
        decimal amount,
        string? tableName,
        CancellationToken ct = default)
    {
        if (!await IsTingeeEnabledAsync(storeId, ct)) return;
        if (amount <= 0) return;
        if (order.Status != PosSaleOrderStatus.Draft) return;

        var externalId = ExternalIdOf(order);
        var existing = await db.PosTransferPaymentIntents.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId
                && x.ExternalOrderId == externalId
                && x.Status == PosTransferPaymentIntentStatus.Waiting
                && x.Deleted == null, ct);
        if (existing != null)
        {
            existing.AmountExpected = amount;
            existing.OrderNo = order.OrderNo;
            existing.SaleOrderId = order.Id;
            existing.TableName = tableName?.Trim();
            existing.ExpiresAt = DateTime.UtcNow.AddMinutes(90);
            existing.UpdatedAt = DateTime.UtcNow;
            existing.UpdatedBy = "qr-guest";
            await db.SaveChangesAsync(ct);
            return;
        }

        db.PosTransferPaymentIntents.Add(new PosTransferPaymentIntent
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SaleOrderId = order.Id,
            ExternalOrderId = externalId,
            OrderNo = order.OrderNo,
            AmountExpected = amount,
            Provider = PosPaymentNotifyProvider.Tingee,
            Status = PosTransferPaymentIntentStatus.Waiting,
            ExpiresAt = DateTime.UtcNow.AddMinutes(90),
            TableName = tableName?.Trim(),
            IsActive = true,
            CreatedBy = "qr-guest",
        });
        await db.SaveChangesAsync(ct);
    }

    public async Task<string?> TryFulfillConfirmedIntentAsync(
        PosTransferPaymentIntent intent,
        decimal? paidAmount,
        IHubContext<AttendanceHub>? hub,
        ISystemNotificationService notifications,
        CancellationToken ct = default)
    {
        // Tiền đã về tài khoản: cổng ngắt kết nối giữa chừng cũng phải làm cho xong.
        ct = CancellationToken.None;
        var ready = true;
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                if (ready)
                {
                    var warning = await FulfillCoreAsync(intent, paidAmount, hub, notifications, ct);
                    // Lần thử lại không báo gì mà đơn vẫn chưa xong (vd. khách vừa gọi thêm món nên tiền không còn đủ) →
                    // phải nói cho thu ngân biết, không im lặng.
                    return warning ?? (attempt > 1 && intent.Status != PosTransferPaymentIntentStatus.Completed
                        ? NotCompleted(intent, paidAmount)
                        : null);
                }
            }
            catch (Exception ex)
            {
                // Webhook đã xác nhận CK — không rollback tiền. Thường gặp nhất: quầy khác vừa bán cùng món nên giao dịch
                // trừ kho bị hủy → chạy lại là xong. Trước đây bỏ luôn sau lần đầu: loa vẫn đọc «đã nhận chuyển khoản» còn
                // đơn nằm ở nháp, bàn không đóng, không ai được báo.
                logger.LogError(ex, "Tingee: chưa tự hoàn tất được đơn {OrderNo} (intent {IntentId}), lần {Attempt}",
                    intent.OrderNo ?? intent.ExternalOrderId, intent.Id, attempt);
            }

            ready = await TryResetAsync(intent, ct);
            if (ready && intent.Status == PosTransferPaymentIntentStatus.Completed) return null;
            if (attempt < FulfillAttempts)
            {
                await Task.Delay(TimeSpan.FromMilliseconds(250 * attempt), ct);
                continue;
            }
            // Không gắn với đơn nào → nơi gọi tự báo «tiền về chưa khớp đơn».
            if (intent.SaleOrderId == null && string.IsNullOrWhiteSpace(intent.OrderNo)) return null;
            return NotCompleted(intent, paidAmount);
        }
    }

    static string NotCompleted(PosTransferPaymentIntent intent, decimal? paidAmount)
    {
        var amount = paidAmount is > 0 ? paidAmount.Value : intent.AmountExpected;
        return $"Đã nhận chuyển khoản {amount:0} đồng nhưng chưa hoàn tất được đơn {intent.OrderNo}. Thu ngân kiểm tra lại";
    }

    const int FulfillAttempts = 3;

    /// <summary>
    /// Theo dõi lại lệnh nhận tiền sau khi bộ theo dõi bị xóa. EF đã nối sẵn intent.SaleOrder với bản đơn trong bộ nhớ (đang
    /// mang «đã hoàn tất» của lần hỏng): gắn lại nguyên cụm thì lần đọc đơn sau trả về bản sai đó — đơn còn nháp mà coi như
    /// đã xong, hoặc bỏ sót «đơn đã thu tiền mặt».
    /// </summary>
    void Reattach(PosTransferPaymentIntent intent)
    {
        intent.SaleOrder = null;
        db.Attach(intent);
    }

    /// <summary>
    /// Bỏ mọi thay đổi dở dang của lần vừa lỗi (đơn đã đổi «hoàn tất» trong bộ nhớ…) và đọc lại lệnh nhận tiền, để lần thử
    /// sau — và các lần lưu sau của nơi gọi — không ghi nhầm trạng thái nửa vời. false = CSDL không trả lời.
    /// </summary>
    async Task<bool> TryResetAsync(PosTransferPaymentIntent intent, CancellationToken ct)
    {
        db.ChangeTracker.Clear();
        try
        {
            var fresh = await db.PosTransferPaymentIntents.AsNoTracking()
                .FirstOrDefaultAsync(x => x.Id == intent.Id, ct);
            if (fresh != null) db.Entry(intent).CurrentValues.SetValues(fresh);
            Reattach(intent);
            return fresh != null;
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Tingee: không đọc lại được lệnh nhận tiền {IntentId}", intent.Id);
            return false;
        }
    }

    async Task<string?> FulfillCoreAsync(
        PosTransferPaymentIntent intent,
        decimal? paidAmount,
        IHubContext<AttendanceHub>? hub,
        ISystemNotificationService notifications,
        CancellationToken ct)
    {
        var storeId = intent.StoreId;
        PosSaleOrder? order = null;
        if (intent.SaleOrderId is Guid oid)
        {
            order = await db.PosSaleOrders.AsTracking()
                .Include(o => o.Lines)
                .FirstOrDefaultAsync(o => o.Id == oid && o.StoreId == storeId && o.Deleted == null, ct);
        }
        if (order == null)
        {
            var tokens = new[] { intent.OrderNo, intent.ExternalOrderId }
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x!.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            foreach (var token in tokens)
            {
                // Số đơn nháp «TMP{ô}» dùng lại cho mọi đơn của cùng ô: không tìm đơn theo nó (tiền về trễ của đơn
                // trước sẽ tự hoàn tất đơn mới cùng ô). Đơn nháp chỉ được khớp qua lệnh chờ có mã riêng.
                if (Controllers.PosDraftInvoiceSlots.IsTempOrderNo(token)) continue;
                order = await db.PosSaleOrders.AsTracking()
                    .Include(o => o.Lines)
                    .Where(o => o.StoreId == storeId && o.Deleted == null
                        && (o.OrderNo == token))
                    .OrderByDescending(o => o.CreatedAt)
                    .FirstOrDefaultAsync(ct);
                if (order != null) break;
            }
        }
        if (order == null) return null;

        intent.SaleOrderId ??= order.Id;
        if (string.IsNullOrWhiteSpace(intent.OrderNo))
            intent.OrderNo = order.OrderNo;

        // So với tổng đơn HIỆN TẠI — thu ngân có thể thêm món sau khi khách mở QR;
        // intent chỉ là 1 phần (CK + tiền mặt) thì để máy thu ngân hoàn tất.
        // Số CÒN phải trả: nháp tính cùng một hàm với QR trên trang khách (VAT nháp chưa lưu, phụ thu, voucher, điểm,
        // trừ cọc). Trước đây so với PayableTotal không VAT → trang khách thu VAT thì loa đọc «khách chuyển DƯ».
        decimal orderDue;
        var vatToApply = 0m;
        if (order.Status == PosSaleOrderStatus.Draft)
        {
            var calc = await PosDraftPayableHelper.ComputeAsync(db, storeId, order, ct);
            var dueNoVat = Math.Max(0m, calc.Due - calc.VatMissing);
            // Tiền về đủ cả thuế (hoặc không rõ số tiền) → ghi thuế vào đơn; chỉ đủ tiền hàng → thu ngân đã bỏ thuế / QR
            // cũ: không cộng VAT (thành nợ ảo).
            if (calc.VatMissing > 0 && (paidAmount is not > 0 || paidAmount.Value + 1m >= calc.Due))
            {
                vatToApply = calc.VatMissing;
                orderDue = calc.Due;
            }
            else orderDue = dueNoVat;
        }
        else orderDue = order.PayableTotal > 0 ? order.PayableTotal : order.Total;
        var expected = Math.Max(intent.AmountExpected, orderDue);
        var paid = paidAmount is > 0 ? paidAmount.Value : expected;
        if (expected > 0 && paid + 1m < expected)
            return null;

        var online = PosOnlineOrderHelper.IsQrOnlineOrder(order);
        var closeTable = !online && (order.ServiceResourceId.HasValue || order.ResourceSessionId.HasValue);

        if (order.Status == PosSaleOrderStatus.Draft && paid > orderDue + 1m
            && await db.PosSaleOrders.AnyAsync(o => o.SplitFromOrderId == order.Id && o.StoreId == storeId
                && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft, ct))
        {
            // QR in theo tổng cả bàn, sau đó bàn tách hóa đơn: tiền về nhiều hơn phần còn lại của đơn. Trước đây tự
            // hoàn tất đơn với tiền dư, bill tách vẫn hiện chưa thu → dễ thu lần hai. Để thu ngân phân bổ.
            logger.LogWarning("Tingee: CK {Paid} cho đơn {OrderNo} đã tách hóa đơn (còn {Due})", paid, order.OrderNo, orderDue);
            return $"Đã nhận chuyển khoản {paid:0} đồng cho {order.OrderNo} — bàn đã tách hóa đơn (đơn này còn {orderDue:0}). "
                + "Chưa tự hoàn tất: thu ngân hoàn tất đơn và bill tách bằng khoản chuyển khoản này";
        }
        // Ghi đúng nguồn tiền vào đơn: tiền loa MoMo trước đây ghi «Tingee» → báo cáo theo hình thức thanh toán sai.
        var methodLabel = intent.Provider == PosPaymentNotifyProvider.Momo ? "MoMo" : "Tingee";
        var completedHere = false;
        if (order.Status == PosSaleOrderStatus.Draft)
        {
            completedHere = true;
            // Tingee: tiền vào tài khoản cửa hàng đã liên kết → ghi phiếu thu vào đúng quỹ đó. MoMo không có tài khoản
            // ngân hàng trong hệ thống → để «chưa gán tài khoản».
            var payBankId = intent.Provider == PosPaymentNotifyProvider.Momo
                ? null
                : await ResolveReceiptBankIdAsync(storeId, ct);
            var vatBefore = order.VatAmount;
            if (vatToApply > 0) order.VatAmount = vatToApply;
            var (ok, err) = await PosOnlineOrderHelper.TryCompletePaidDraftAsync(
                db, storeId, order, "tingee-webhook", methodLabel, paid, closeTable, ct, payBankId);
            if (!ok)
            {
                if (order.Status == PosSaleOrderStatus.Draft) order.VatAmount = vatBefore;
                if (err == PosOnlineOrderHelper.BusyMessage)
                    throw new InvalidOperationException(err); // TryFulfillConfirmedIntentAsync thử lại
                logger.LogWarning("Tingee: không hoàn tất được đơn {OrderNo}: {Error}", order.OrderNo, err);
                return $"Đã nhận chuyển khoản {paid:0} đồng nhưng chưa hoàn tất được đơn {order.OrderNo}. Thu ngân kiểm tra lại";
            }
            if (db.Entry(intent).State == EntityState.Detached)
            {
                // Thu ngân vừa chốt đơn trước webhook vài mili giây: bước hoàn tất đã xóa bộ theo dõi → lưu yêu cầu thanh
                // toán về sau không ghi gì (kẹt «Đã nhận»), và bỏ qua cảnh báo «đơn đã thu tiền mặt» — khách trả hai lần mà
                // loa vẫn đọc «Đã thanh toán». Gắn lại yêu cầu, đọc trạng thái đơn thật rồi xét như đơn đã hoàn tất.
                Reattach(intent);
                completedHere = false;
                var fresh = await db.PosSaleOrders.AsTracking()
                    .FirstOrDefaultAsync(o => o.Id == order.Id && o.StoreId == storeId, ct);
                if (fresh != null)
                {
                    order = fresh;
                    if (!online && Infrastructure.Services.PosFinanceSyncHelper.ParsePaymentMethod(order.PaymentMethod)
                        == PaymentMethodType.Cash)
                    {
                        logger.LogWarning("Tingee: CK {Paid} cho đơn {OrderNo} vừa thu tiền mặt", paid, order.OrderNo);
                        return $"Đã nhận chuyển khoản {paid:0} đồng cho {order.OrderNo} nhưng đơn ĐÃ THU TIỀN MẶT. "
                            + "Kiểm tra: hoàn tiền mặt cho khách hoặc sửa đơn sang chuyển khoản";
                    }
                }
            }
            else eInvoiceAuto.Enqueue(storeId, order.Id);
        }
        else if (order.Status == PosSaleOrderStatus.Cancelled)
        {
            // Khách chuyển khoản cho đơn quán đã hủy → báo thu ngân để hoàn tiền (không tự mở lại đơn).
            logger.LogWarning("Tingee: nhận chuyển khoản cho đơn đã hủy {OrderNo}", order.OrderNo);
            // Đơn hủy vì gộp bàn: món đã sang đơn bàn kia — tiền dùng cho đơn đó, không phải hoàn.
            var mergedInto = System.Text.RegularExpressions.Regex.Match(order.Note ?? "", @"Gộp vào (\S+)");
            if (mergedInto.Success)
                return $"Đã nhận chuyển khoản {paid:0} đồng cho {order.OrderNo} — bàn này đã gộp vào đơn "
                    + $"{mergedInto.Groups[1].Value}. Trừ khoản này khi thu đơn đó";
            return $"Đã nhận chuyển khoản {paid:0} đồng cho đơn ĐÃ HỦY {order.OrderNo}. Liên hệ khách để hoàn tiền";
        }
        else if (order.Status != PosSaleOrderStatus.Completed)
        {
            return null;
        }
        else if (online && order.PaidAmount + 1m < (order.PayableTotal > 0 ? order.PayableTotal : order.Total))
        {
            // Đơn online đã «hoàn tất COD» (chưa thu) rồi khách mới chuyển khoản: trước đây đánh lệnh «Đã thanh toán» mà
            // không ghi phiếu thu, lúc giao lại thu tiền mặt đủ → thu hai lần. Giữ lệnh «Đã nhận» để thu ngân ghi nhận.
            logger.LogWarning("Tingee: CK {Paid} cho đơn online {OrderNo} đã hoàn tất COD chưa thu", paid, order.OrderNo);
            await db.SaveChangesAsync(ct);
            return $"Đã nhận chuyển khoản {paid:0} đồng cho đơn online {order.OrderNo} đã hoàn tất COD chưa thu tiền. "
                + "Thu ngân ghi nhận khoản này cho đơn, KHÔNG thu tiền mặt khi giao";
        }
        else if (!online && Infrastructure.Services.PosFinanceSyncHelper.ParsePaymentMethod(order.PaymentMethod)
                     == PaymentMethodType.Cash)
        {
            // Thu ngân đã chốt đơn bằng tiền mặt, sau đó chuyển khoản vẫn về → khách trả hai lần. Trước đây vẫn báo
            // «Đã thanh toán» và đánh dấu hoàn tất: khoản chuyển khoản không có phiếu thu, không ai biết để hoàn.
            // Giữ lệnh ở «Đã nhận» để báo cáo «Đối soát tiền về» xếp vào «Đơn ghi tiền mặt».
            logger.LogWarning("Tingee: CK {Paid} cho đơn {OrderNo} đã thu tiền mặt", paid, order.OrderNo);
            return $"Đã nhận chuyển khoản {paid:0} đồng cho {order.OrderNo} nhưng đơn ĐÃ THU TIỀN MẶT. "
                + "Kiểm tra: hoàn tiền mặt cho khách hoặc sửa đơn sang chuyển khoản";
        }
        else if (await db.PosTransferPaymentIntents.AsNoTracking().AnyAsync(x => x.Id != intent.Id
                     && x.StoreId == storeId && x.SaleOrderId == order.Id && x.Deleted == null
                     && x.Status == PosTransferPaymentIntentStatus.Completed
                     && x.ProviderTransactionCode != null && x.ProviderTransactionCode != intent.ProviderTransactionCode, ct))
        {
            // Đơn đã nhận chuyển khoản trước đó, lại có giao dịch khác về cho cùng đơn → khách chuyển hai lần. Trước đây
            // đọc «Đã thanh toán» như thường → không ai biết để hoàn. Giữ lệnh «Đã nhận» (đối soát xếp vào tiền chưa khớp).
            logger.LogWarning("Tingee: CK lần hai {Paid} cho đơn {OrderNo} đã thanh toán", paid, order.OrderNo);
            await db.SaveChangesAsync(ct);
            return $"Đã nhận THÊM {paid:0} đồng cho đơn {order.OrderNo} đã thanh toán trước đó — khách có thể chuyển trùng. "
                + "Kiểm tra rồi hoàn tiền cho khách";
        }

        if (online)
        {
            var st = QrOnlineOrderStatuses.Normalize(order.DeliveryStatus);
            if (st is QrOnlineOrderStatuses.Pending or "")
            {
                order.DeliveryStatus = QrOnlineOrderStatuses.Preparing;
                order.UpdatedAt = DateTime.UtcNow;
                order.UpdatedBy = "tingee-webhook";
            }
            await TryEnqueueOnlineKitchenAsync(storeId, order, ct);
        }

        intent.Status = PosTransferPaymentIntentStatus.Completed;
        intent.CompletedAt ??= DateTime.UtcNow;
        intent.UpdatedAt = DateTime.UtcNow;
        intent.UpdatedBy = "tingee-webhook";
        await db.SaveChangesAsync(ct);

        var table = intent.TableName ?? (online ? "Online" : null);
        var spoken = paid > 0
            ? $"Đã thanh toán {paid:0} đồng, đơn {order.OrderNo}"
            : $"Đã thanh toán đơn {order.OrderNo}";

        PosFloorRealtimeHelper.Notify(
            hub, storeId, online ? "qrOnlineStatus" : "saleCompleted",
            orderId: order.Id,
            resourceId: order.ServiceResourceId,
            tableName: table,
            message: spoken,
            orderNo: order.OrderNo);

        try
        {
            await PosNotificationHelper.NotifySaleCompletedAsync(
                notifications, db, storeId, order.Id, order.OrderNo ?? "",
                paid > 0 ? paid : order.PayableTotal, methodLabel, null, ct);
        }
        catch (Exception ex)
        {
            // Đơn đã hoàn tất và lưu xong — thông báo hỏng không được làm cả bước này bị coi là lỗi (rồi chạy lại).
            logger.LogWarning(ex, "Tingee: không gửi được thông báo bán hàng của đơn {OrderNo}", order.OrderNo);
        }
        // Khách chuyển DƯ (105k cho đơn 100k): sổ quỹ ghi đúng số tiền thật đã về tài khoản, nhưng trước đây loa chỉ
        // đọc «Đã thanh toán» → không ai biết phải trả lại khách phần dư.
        if (completedHere && paid > orderDue + 1m)
            return $"Đã thanh toán đơn {order.OrderNo}. Khách chuyển DƯ {paid - orderDue:0} đồng — trả lại khách";
        return null;
    }

    async Task<(BankAccount? Bank, bool Tingee)> ResolvePayBankAsync(Guid storeId, CancellationToken ct)
    {
        var banks = await db.BankAccounts.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.IsActive && x.Deleted == null)
            .ToListAsync(ct);
        var gw = await db.PosPaymentGatewaySettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        var va = (gw?.TingeeVaAccountNumber ?? "").Trim();
        if (gw is { TingeeEnabled: true } && va.Length > 0)
        {
            var hit = banks.FirstOrDefault(b =>
                b.AccountNumber.Equals(va, StringComparison.OrdinalIgnoreCase));
            if (hit != null) return (hit, true);
            var shop = banks.FirstOrDefault(b => !IsVirtual(b.AccountNumber, b.Note) && b.IsDefault)
                       ?? banks.FirstOrDefault(b => !IsVirtual(b.AccountNumber, b.Note));
            if (shop != null)
            {
                return (new BankAccount
                {
                    Id = shop.Id,
                    AccountName = shop.AccountName,
                    AccountNumber = va,
                    BankCode = shop.BankCode,
                    BankName = shop.BankName,
                    BankShortName = shop.BankShortName,
                    VietQRTemplate = shop.VietQRTemplate,
                }, true);
            }
        }

        var fallback = banks.FirstOrDefault(b => !IsVirtual(b.AccountNumber, b.Note) && b.IsDefault)
                       ?? banks.FirstOrDefault(b => !IsVirtual(b.AccountNumber, b.Note))
                       ?? banks.FirstOrDefault();
        return (fallback, false);
    }

    async Task TryEnqueueOnlineKitchenAsync(Guid storeId, PosSaleOrder order, CancellationToken ct)
    {
        var lines = order.Lines.Where(l => l.Deleted == null).ToList();
        if (lines.Count == 0) return;
        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts.AsNoTracking()
            .Include(p => p.Category)
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id, ct);

        var now = DateTime.UtcNow;
        var added = new List<(PosSaleOrderLine Line, decimal Qty, PosProduct Product)>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            var sentBefore = line.KitchenSentQty;
            var pending = line.Qty - sentBefore;
            if (pending <= 0) continue;
            line.KitchenSentQty = line.Qty;
            line.KitchenSentAt = now;
            PosKitchenKdsHelper.OnSent(line, sentBefore);
            added.Add((line, pending, p));
        }
        if (added.Count == 0) return;
        PosKitchenKdsHelper.StampRound(lines, added.Select(a => a.Line));
        await db.SaveChangesAsync(ct);

        // Máy theo chi nhánh của đơn (đơn chi nhánh B không in ra máy bếp chi nhánh A).
        var fallback = (await dispatch.ResolvePrintersForBranchAsync(storeId, PosPrintDocumentType.KitchenSlip, order.BranchId, ct)).FirstOrDefault();
        var toBranch = await dispatch.BranchPrinterMapperAsync(storeId, order.BranchId, ct);
        // Combo: in món con dưới tên combo như phiếu bếp thu ngân gửi và KDS.
        var comboParts = await PosKdsController.ComboPartsAsync(db, storeId, added.Select(r => (Guid?)r.Line.ProductId));
        string? NoteOf((PosSaleOrderLine Line, decimal Qty, PosProduct Product) r) =>
            PosKdsController.KitchenNoteWithCombo(
                PosKdsController.ComboComponents(comboParts, r.Line.ProductId, r.Qty),
                PosSaleStockHelper.FormatToppingKitchenNote(r.Line.ToppingsJson, r.Line.LineNote));
        var groups = new Dictionary<Guid, List<(Guid LineId, string Name, decimal Qty, string? Unit, string? Note)>>();
        foreach (var row in added)
        {
            var printerId = toBranch(row.Product.DefaultPrinterId ?? row.Product.Category?.DefaultPrinterId)
                ?? fallback?.Id;
            if (printerId == null) continue;
            if (!groups.TryGetValue(printerId.Value, out var list))
            {
                list = [];
                groups[printerId.Value] = list;
            }
            list.Add((row.Line.Id, row.Line.ProductName, row.Qty, row.Line.UnitName, NoteOf(row)));
        }
        if (groups.Count == 0 && fallback != null)
        {
            groups[fallback.Id] = added.Select(r =>
                (r.Line.Id, r.Line.ProductName, r.Qty, r.Line.UnitName, NoteOf(r))).ToList();
        }
        // Món không thuộc phiếu nào (chưa gán máy in bếp) → trả về «chưa báo bếp», báo máy bán.
        var covered = groups.Values.SelectMany(g => g).Select(x => x.LineId).ToHashSet();
        var lineById = added.GroupBy(r => r.Line.Id).ToDictionary(g => g.Key, g => g.First().Line);
        var orphanRows = added.Where(r => !covered.Contains(r.Line.Id))
            .Select(r => KitchenLineRef.Of(r.Line, r.Qty)).ToList();
        if (orphanRows.Count > 0)
            await dispatch.RevertKitchenLinesAsync(storeId, order.Id, orphanRows, order.OrderNo, ct);
        // Phiếu tổng: máy «nhận mọi món» nhận bản sao như phía app (trước đây phiếu máy chủ tự gửi bỏ sót).
        var copyOnly = PosPrintDispatchService.AddKitchenCopies(groups,
            groups.Values.SelectMany(g => g).GroupBy(x => x.LineId).Select(g => g.First()).ToList(),
            x => x.LineId, await dispatch.KitchenCopyAllPrinterIdsAsync(storeId, ct, order.BranchId));

        var tbl = string.IsNullOrWhiteSpace(order.CustomerName)
            ? "Đơn online"
            : $"Online · {order.CustomerName}";
        var stamp = now.ToString("HHmmss");
        foreach (var g in groups)
        {
            var payload = JsonSerializer.Serialize(new
            {
                tableName = tbl,
                isCancel = false,
                senderName = "Tingee",
                orderNo = order.OrderNo ?? "",
                sentAt = now.ToUniversalTime().ToString("o"),
                slipInfo = PosOrderNoteText.SlipInfo(order.Note),
                lines = g.Value.Select(l => new
                {
                    productName = l.Name,
                    qty = l.Qty,
                    unitName = l.Unit,
                    note = l.Note,
                }),
            });
            var refNo = $"QR|{order.OrderNo}|{stamp}|{g.Key.ToString("N")[..6]}";
            var lineRefs = g.Value.Where(l => !copyOnly.Contains((g.Key, l.LineId)))
                .Select(l => KitchenLineRef.Of(lineById[l.LineId], l.Qty)).ToList();
            try
            {
                await dispatch.EnqueueJobAsync(new EnqueuePrintJobRequest(
                    storeId,
                    PosPrintDocumentType.KitchenSlip,
                    PosPrintPayloadFormat.KitchenSlipJson,
                    payload,
                    1,
                    refNo,
                    order.Id,
                    null,
                    "Tingee",
                    g.Key,
                    KitchenLinesJson: lineRefs.Count == 0 ? null : PosPrintDispatchService.SerializeKitchenLines(lineRefs),
                    BranchId: order.BranchId), ct);
            }
            catch (InvalidOperationException)
            {
                // Bản sao phiếu tổng lỗi thì bỏ qua, không trả món (phiếu chính có máy in riêng).
                if (lineRefs.Count > 0)
                    await dispatch.RevertKitchenLinesAsync(storeId, order.Id, lineRefs, refNo, ct);
            }
        }
    }

    /// <summary>
    /// Tài khoản THẬT nhận tiền Tingee (quỹ ghi phiếu thu): số VA trùng một tài khoản thật thì lấy nó; VA ảo (TGE… / ghi chú «Tingee VA»)
    /// đổ về tài khoản thật mặc định của cửa hàng. Không xác định được → null (phiếu «chưa gán tài khoản» như cũ).
    /// </summary>
    public async Task<Guid?> ResolveReceiptBankIdAsync(Guid storeId, CancellationToken ct = default)
    {
        var (bank, viaTingee) = await ResolvePayBankAsync(storeId, ct);
        if (!viaTingee || bank == null || bank.Id == Guid.Empty) return null;
        var record = await db.BankAccounts.AsNoTracking()
            .Where(b => b.Id == bank.Id && b.StoreId == storeId && b.Deleted == null)
            .Select(b => new { b.Id, b.AccountNumber, b.Note })
            .FirstOrDefaultAsync(ct);
        if (record == null) return null;
        if (!IsVirtual(record.AccountNumber, record.Note)) return record.Id;
        var real = await db.BankAccounts.AsNoTracking()
            .Where(b => b.StoreId == storeId && b.IsActive && b.Deleted == null)
            .OrderByDescending(b => b.IsDefault)
            .Select(b => new { b.Id, b.AccountNumber, b.Note })
            .ToListAsync(ct);
        return real.FirstOrDefault(b => !IsVirtual(b.AccountNumber, b.Note))?.Id;
    }

    /// <summary>VA Tingee (ghi chú «Tingee VA» / tiền tố TGE) — không còn coi «số có chữ» là VA: STK thật có thể có chữ.</summary>
    static bool IsVirtual(string? number, string? note) => TingeeVaRules.IsVaRecord(number, note);

    /// <summary>Mã đối soát riêng của đơn (số đơn + 4 ký tự mã định danh) — xem <see cref="PosTransferCode"/>.</summary>
    static string ExternalIdOf(PosSaleOrder order) => PosTransferCode.For(order.OrderNo, order.Id);

    static string TransferMemo(string? orderNo, string? table, bool tingee)
    {
        var no = (orderNo ?? "").Trim();
        if (no.Length > 0)
            return no.Length > 25 ? no[..25] : no;
        if (tingee) return "QR ORDER";
        var raw = $"{table} {no}".Trim();
        var chars = raw.Where(c => char.IsLetterOrDigit(c) || c is ' ' or '-').ToArray();
        var s = new string(chars).Trim();
        if (s.Length > 25) s = s[..25];
        return string.IsNullOrWhiteSpace(s) ? "QR ORDER" : s;
    }
}
