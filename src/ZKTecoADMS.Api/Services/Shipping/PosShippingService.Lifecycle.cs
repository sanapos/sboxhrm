using System.Security.Cryptography;
using System.Text;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Services.Shipping;

/// <summary>
/// Vòng đời vận đơn thống nhất mọi hãng: trạng thái chuẩn, nhật ký, xác thực webhook,
/// hoàn hàng (chỉ nhập kho lại khi hàng đã về shop), đối soát COD.
/// </summary>
public partial class PosShippingService
{
    // ── Xác thực webhook ──────────────────────────────────────────────

    /// <summary>Mã bí mật webhook của cửa hàng cho hãng (tự sinh nếu chưa có).</summary>
    public async Task<string?> EnsureWebhookSecretAsync(Guid storeId, string carrierCode, CancellationToken ct)
    {
        var code = ShippingCarrierCodes.Normalize(carrierCode);
        var row = await db.PosShippingCarrierSettings.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.CarrierCode == code && x.Deleted == null, ct);
        if (row == null) return null;
        var secret = ViettelPostExtraJson.GetWebhookSecret(row.ExtraJson);
        if (!string.IsNullOrWhiteSpace(secret) && !IsWeakWebhookSecret(secret)) return secret;
        secret = Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();
        row.ExtraJson = ViettelPostExtraJson.MergeWebhookSecret(row.ExtraJson, secret);
        row.UpdatedAt = DateTime.UtcNow;
        await db.SaveChangesAsync(ct);
        logger.LogInformation("Generated shipping webhook secret for store {StoreId} {Carrier}", storeId, code);
        return secret;
    }

    /// <summary>
    /// Mã quá ngắn hoặc là mã mẫu từng in sẵn trong app (ai cũng biết) → coi như chưa có, tự đổi mã ngẫu nhiên.
    /// </summary>
    public static bool IsWeakWebhookSecret(string secret)
    {
        var t = secret.Trim();
        return t.Length < 16
               || t.Equals("SboxGhtk2026", StringComparison.OrdinalIgnoreCase)
               || t.Equals("SboxVtp2026!", StringComparison.OrdinalIgnoreCase);
    }

    static bool SecretEquals(string secret, string? provided)
    {
        if (string.IsNullOrWhiteSpace(provided)) return false;
        var a = Encoding.UTF8.GetBytes(secret.Trim());
        var b = Encoding.UTF8.GetBytes(provided.Trim());
        return a.Length == b.Length && CryptographicOperations.FixedTimeEquals(a, b);
    }

    /// <summary>
    /// Webhook chỉ được nhận khi mã bí mật khớp đúng cửa hàng sở hữu vận đơn.
    /// Chưa cấu hình mã → tự sinh và TỪ CHỐI (chủ shop dán link webhook mới ở hãng).
    /// </summary>
    public async Task<bool> AuthorizeWebhookAsync(
        string carrierCode, string? trackingCode, string? orderNo, string? providedSecret,
        string? authorizationHeader, CancellationToken ct)
    {
        var order = await FindOrderByTrackingAsync(trackingCode, orderNo, ct);
        if (order == null) return false;
        var secret = await EnsureWebhookSecretAsync(order.StoreId, carrierCode, ct);
        if (string.IsNullOrWhiteSpace(secret)) return false;
        if (SecretEquals(secret, providedSecret)) return true;
        // Viettel Post gửi token qua header Authorization.
        if (!string.IsNullOrWhiteSpace(authorizationHeader))
        {
            var auth = authorizationHeader.Trim();
            if (auth.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase)) auth = auth[7..].Trim();
            if (SecretEquals(secret, auth)) return true;
        }
        logger.LogWarning("Shipping webhook {Carrier} rejected — secret mismatch for {Tracking}",
            carrierCode, trackingCode ?? orderNo);
        return false;
    }

    /// <summary>
    /// AhaMove cài MỘT callback URL cho mỗi API key (gửi URL cho AhaMove cài) — nhiều cửa hàng dùng chung key
    /// đối tác thì không gắn được <c>?hash=</c> riêng từng shop. Mọi callback đều kèm <c>api_key</c> trong body:
    /// nhận khi khớp API key AhaMove đã lưu của cửa hàng sở hữu vận đơn.
    /// </summary>
    public async Task<bool> AuthorizeAhamoveApiKeyAsync(string? trackingCode, string? apiKey, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(apiKey)) return false;
        var order = await FindOrderByTrackingAsync(trackingCode, null, ct);
        if (order == null) return false;
        var key = await db.PosShippingCarrierSettings.AsNoTracking()
            .Where(x => x.StoreId == order.StoreId && x.CarrierCode == ShippingCarrierCodes.Ahamove && x.Deleted == null)
            .Select(x => x.ApiToken)
            .FirstOrDefaultAsync(ct);
        return !string.IsNullOrWhiteSpace(key) && SecretEquals(key, apiKey);
    }

    async Task<PosSaleOrder?> FindOrderByTrackingAsync(string? trackingCode, string? orderNo, CancellationToken ct)
    {
        var t = (trackingCode ?? "").Trim();
        var no = (orderNo ?? "").Trim();
        if (t.Length == 0 && no.Length == 0) return null;
        // Mã vận đơn là duy nhất theo hãng → tra trước. Số đơn (HD{ngày}{stt}) TRÙNG giữa các cửa hàng: trước đây gộp
        // chung và lấy đơn mới nhất → webhook thật của cửa hàng A khớp đơn cửa hàng B, sai khóa bí mật → 401, mất trạng thái.
        if (t.Length > 0)
        {
            var byTracking = await db.PosSaleOrders.AsNoTracking()
                .Where(o => o.Deleted == null && o.IsDelivery
                    && (o.DeliveryTrackingCode == t || o.DeliveryCarrierOrderId == t))
                .OrderByDescending(o => o.CreatedAt)
                .FirstOrDefaultAsync(ct);
            if (byTracking != null) return byTracking;
        }
        if (no.Length == 0) return null;
        var byNo = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.Deleted == null && o.IsDelivery && o.OrderNo == no)
            .OrderByDescending(o => o.CreatedAt)
            .Take(2)
            .ToListAsync(ct);
        return byNo.Count == 1 ? byNo[0] : null; // nhiều cửa hàng cùng số → không đoán
    }

    // ── Cập nhật trạng thái chuẩn ─────────────────────────────────────

    /// <summary>
    /// Áp trạng thái vận đơn cho đơn. <paramref name="code"/> null = hãng gửi trạng thái chưa quy đổi
    /// được (chỉ ghi nhãn cho đơn tại quầy). Trả false nếu không tìm thấy đơn.
    /// </summary>
    public async Task<bool> ApplyShipmentStatusAsync(
        Guid orderId, string carrierCode, string? code, string? rawStatus, string? reason,
        string source, string? userEmail, CancellationToken ct, DateTime? occurredAt = null)
    {
        var order = await db.PosSaleOrders.AsNoTracking()
            .FirstOrDefaultAsync(o => o.Id == orderId && o.Deleted == null, ct);
        if (order == null) return false;

        var now = DateTime.UtcNow;
        var at = occurredAt ?? now;
        var carrier = ShippingCarrierCodes.Normalize(carrierCode);
        var isOnline = string.Equals(order.SalesChannel, QrOnlineOrderStatuses.Channel,
            StringComparison.OrdinalIgnoreCase);
        var safeReason = string.IsNullOrWhiteSpace(reason) ? null : Trim(reason, 500);

        if (code == null)
        {
            if (!isOnline && !string.IsNullOrWhiteSpace(rawStatus))
            {
                await db.PosSaleOrders.Where(o => o.Id == orderId)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(o => o.DeliveryStatus, Trim(rawStatus, 200))
                        .SetProperty(o => o.UpdatedAt, now), ct);
            }
            return true;
        }

        var prev = order.DeliveryStatusCode;
        if (!ShipmentStatus.CanTransition(prev, code))
        {
            logger.LogInformation("Shipment {OrderNo} skip {Prev} → {Next} (terminal)", order.OrderNo, prev, code);
            return true;
        }

        var isNew = prev != code;
        var display = isOnline
            ? ShipmentStatus.ToOnlineStatus(code) ?? order.DeliveryStatus
            : ShipmentStatus.Label(code);
        var picked = code is ShipmentStatus.InTransit or ShipmentStatus.Delivering;
        var delivered = code == ShipmentStatus.Delivered;
        var failedNow = isNew && code == ShipmentStatus.DeliveryFailed;
        var keepReason = code is ShipmentStatus.DeliveryFailed or ShipmentStatus.Returning
            or ShipmentStatus.Returned or ShipmentStatus.Cancelled or ShipmentStatus.Issue;

        // So-và-đổi theo trạng thái đã đọc: hãng gửi 2 webhook gần như cùng lúc → chỉ một lệnh ghi sự kiện / hủy đơn.
        var applied = await db.PosSaleOrders.Where(o => o.Id == orderId && o.DeliveryStatusCode == prev)
            .ExecuteUpdateAsync(s => s
                .SetProperty(o => o.DeliveryStatusCode, code)
                .SetProperty(o => o.DeliveryStatusAt, at)
                .SetProperty(o => o.DeliveryStatus, display)
                .SetProperty(o => o.DeliveryCarrierCode,
                    o => string.IsNullOrWhiteSpace(o.DeliveryCarrierCode) ? carrier : o.DeliveryCarrierCode)
                .SetProperty(o => o.DeliveryPickedAt, o => picked && o.DeliveryPickedAt == null ? at : o.DeliveryPickedAt)
                .SetProperty(o => o.DeliveryDeliveredAt, o => delivered ? (o.DeliveryDeliveredAt ?? at) : o.DeliveryDeliveredAt)
                .SetProperty(o => o.DeliveryDate, o => delivered ? (o.DeliveryDate ?? at) : o.DeliveryDate)
                .SetProperty(o => o.DeliveryFailCount, o => failedNow ? o.DeliveryFailCount + 1 : o.DeliveryFailCount)
                .SetProperty(o => o.DeliveryLastReason, o => keepReason && safeReason != null ? safeReason : o.DeliveryLastReason)
                .SetProperty(o => o.DeliveryReturnedAt,
                    o => code == ShipmentStatus.Returned ? (o.DeliveryReturnedAt ?? at) : o.DeliveryReturnedAt)
                .SetProperty(o => o.DeliveryCancelledAt,
                    o => code == ShipmentStatus.Cancelled ? (o.DeliveryCancelledAt ?? at) : o.DeliveryCancelledAt)
                .SetProperty(o => o.UpdatedAt, now)
                .SetProperty(o => o.UpdatedBy, o => userEmail ?? o.UpdatedBy), ct);
        if (applied == 0)
        {
            logger.LogInformation("Shipment {OrderNo} {Prev} → {Next}: trạng thái vừa đổi ở yêu cầu khác — bỏ qua",
                order.OrderNo, prev, code);
            return true;
        }

        if (isNew || safeReason != null)
        {
            db.PosShipmentEvents.Add(new PosShipmentEvent
            {
                Id = Guid.NewGuid(),
                StoreId = order.StoreId,
                SaleOrderId = order.Id,
                CarrierCode = carrier,
                TrackingCode = order.DeliveryTrackingCode,
                StatusCode = code,
                RawStatus = rawStatus == null ? null : Trim(rawStatus, 200),
                Reason = safeReason,
                Source = Trim(source, 20),
                OccurredAt = at,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = userEmail,
            });
            await db.SaveChangesAsync(ct);
        }

        if (!isNew) return true;

        // Hàng đã về shop → mới nhập kho lại / trừ doanh thu (cả đơn online và đơn tại quầy).
        if (code == ShipmentStatus.Returned)
            await ReverseSaleForShipmentAsync(orderId, "shipping-returned", ct);
        // Hủy vận đơn: đơn online = khách hủy → hủy đơn. Đơn tại quầy: shop có thể giao lại hãng khác.
        else if (code == ShipmentStatus.Cancelled && isOnline)
            await ReverseSaleForShipmentAsync(orderId, "shipping-cancelled", ct);

        logger.LogInformation("Shipment {OrderNo} {Carrier} {Prev} → {Next} ({Source})",
            order.OrderNo, carrier, prev, code, source);
        return true;
    }

    /// <summary>Hủy đơn bán do vận chuyển: đơn tạm → Hủy; đơn đã bán → hoàn kho, công nợ, điểm, sổ quỹ.</summary>
    async Task ReverseSaleForShipmentAsync(Guid orderId, string reason, CancellationToken ct)
    {
        var order = await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == orderId && o.Deleted == null, ct);
        if (order == null) return;
        if (order.Status == PosSaleOrderStatus.Draft)
        {
            order.Status = PosSaleOrderStatus.Cancelled;
            order.UpdatedAt = DateTime.UtcNow;
            await db.SaveChangesAsync(ct);
            return;
        }
        if (order.Status != PosSaleOrderStatus.Completed) return;
        // Khách đã trả một phần: hoàn kho khi hủy chỉ trừ phần «Hủy đơn» → cộng kho lần hai phần đã trả, hoàn tiền
        // lần hai. Không tự hủy — để shop xử lý tay (hủy tại quầy cũng chặn trường hợp này).
        if (await PosSaleReturnLedger.CustomerReturnTx(db, order.StoreId).AnyAsync(t => t.SaleOrderId == order.Id, ct))
        {
            logger.LogWarning("Shipment {OrderNo} {Reason}: đơn đã có trả hàng — không tự hủy / hoàn kho",
                order.OrderNo, reason);
            return;
        }

        // Cùng các chặn của «Hủy hóa đơn» tại quầy: khách đã trả nợ cho đơn qua «Thu nợ» (hủy chỉ trừ phần còn nợ, khoản
        // đã thu không hoàn → lệch công nợ / quỹ) hoặc đã dùng gói buổi → không tự hủy, để shop xử lý tay.
        if (await PosDebtPaymentAlloc.DebtPaymentNoOnOrderAsync(db, order.StoreId, order) is { } payNo)
        {
            logger.LogWarning("Shipment {OrderNo} {Reason}: khách đã trả nợ (phiếu {PayNo}) — không tự hủy",
                order.OrderNo, reason, payNo);
            return;
        }
        if ((await PosSellIndustryController.UsedSessionPacksOnOrderAsync(db, order.StoreId, order.Id)).Count > 0)
        {
            logger.LogWarning("Shipment {OrderNo} {Reason}: khách đã dùng gói buổi — không tự hủy", order.OrderNo, reason);
            return;
        }

        // Webhook hãng gửi lặp / shop bấm «Hủy hóa đơn» cùng lúc: trước đây cả hai cùng hoàn kho, công nợ, điểm lần hai.
        // Giành trạng thái Completed → Cancelled trong giao dịch; bên đến sau thấy 0 dòng → dừng.
        var relational = db.Database.IsRelational();
        await using var tx = relational && db.Database.CurrentTransaction == null
            ? await db.Database.BeginTransactionAsync(ct)
            : null;
        if (relational)
        {
            // Trả hàng khóa dòng đơn: khóa rồi kiểm lại — phiếu trả commit giữa lần kiểm ở trên và lúc giành trạng thái
            // (đơn trả một phần vẫn Completed) thì hủy sẽ cộng kho / hoàn tiền / trừ điểm lần hai.
            await ZKTecoADMS.Api.Controllers.PosFloorOpGuard.LockOrderRowsAsync(db, [order.Id]);
            if (await PosSaleReturnLedger.CustomerReturnTx(db, order.StoreId).AnyAsync(t => t.SaleOrderId == order.Id, ct))
            {
                logger.LogWarning("Shipment {OrderNo} {Reason}: đơn vừa có trả hàng — không tự hủy / hoàn kho",
                    order.OrderNo, reason);
                return;
            }
        }
        if (relational && !await PosSaleStockHelper.ClaimCancelAsync(db, order.StoreId, order.Id, reason))
            return;

        var stockFullyReversed = await PosSaleStockHelper.IsSaleStockFullyReversedAsync(db, order.StoreId, order);
        if (!stockFullyReversed)
            await PosSaleStockHelper.ReverseSaleOrderAsync(db, order.StoreId, order, reason);
        await PosSaleStockHelper.ReverseCustomerOnSaleCancelAsync(db, order.StoreId, order);
        await PosCustomerFinanceHelper.ReversePointsOnSaleCancelAsync(db, order.StoreId, order, reason);
        // Lượt dùng voucher (hủy tại quầy có trả, đường này trước đây không → voucher giới hạn lượt bị «hết» oan).
        if (order.VoucherId.HasValue)
        {
            var vch = await db.PosVouchers.AsTracking()
                .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == order.StoreId, ct);
            if (vch != null && vch.UsedCount > 0)
            {
                vch.UsedCount -= 1;
                vch.UpdatedAt = DateTime.UtcNow;
            }
        }
        await PosFinanceSyncHelper.ReverseSaleOnCancelAsync(db, order);
        await PosSaleWarrantyHelper.VoidOrderAsync(db, order.StoreId, order.Id, reason);
        await PosSellIndustryController.RevokeSessionPacksOnSaleCancelAsync(db, order.StoreId, order.Id, reason);
        order.Status = PosSaleOrderStatus.Cancelled;
        order.UpdatedAt = DateTime.UtcNow;
        await db.SaveChangesAsync(ct);
        if (tx != null) await tx.CommitAsync(ct);
    }

    /// <summary>
    /// Shop xác nhận đã nhận lại hàng hoàn (hãng không báo / báo trễ). Nhập kho lại + hủy đơn
    /// nếu chưa làm, ghi người xác nhận.
    /// </summary>
    public async Task<(bool Ok, string Message)> ConfirmReturnReceivedAsync(
        Guid storeId, Guid orderId, string? note, string? userEmail, CancellationToken ct, decimal? returnFee = null)
    {
        var order = await FindDeliveryOrderAsync(storeId, orderId, ct);
        if (order == null) return (false, "Không tìm thấy đơn giao hàng");
        if (order.DeliveryReturnReceivedAt != null)
            return (true, "Đơn đã xác nhận nhận hàng hoàn trước đó");
        if (order.DeliveryStatusCode == ShipmentStatus.Delivered)
            return (false, "Đơn đang ở trạng thái Đã giao — dùng Trả hàng bán nếu khách trả lại");

        if (returnFee is < 0) return (false, "Cước hoàn không được âm");
        if (order.Status == PosSaleOrderStatus.Completed
            && await PosSaleReturnLedger.CustomerReturnTx(db, storeId).AnyAsync(t => t.SaleOrderId == order.Id, ct))
            return (false, "Đơn đã có trả hàng — nhập lại phần còn lại bằng «Trả hàng bán», không xác nhận hoàn cả đơn");
        var carrier = order.DeliveryCarrierCode ?? "Internal";
        if (order.DeliveryStatusCode != ShipmentStatus.Returned)
            await ApplyShipmentStatusAsync(order.Id, carrier, ShipmentStatus.Returned, "manual",
                string.IsNullOrWhiteSpace(note) ? "Shop xác nhận đã nhận hàng hoàn" : note,
                "manual", userEmail, ct);
        var now = DateTime.UtcNow;
        await db.PosSaleOrders.Where(o => o.Id == order.Id)
            .ExecuteUpdateAsync(s => s
                .SetProperty(o => o.DeliveryReturnReceivedAt, now)
                .SetProperty(o => o.DeliveryReturnReceivedBy, userEmail)
                .SetProperty(o => o.DeliveryReturnFee, o => returnFee ?? o.DeliveryReturnFee)
                .SetProperty(o => o.UpdatedAt, now), ct);
        return (true, "Đã xác nhận nhận hàng hoàn — hàng đã nhập lại kho");
    }

    /// <summary>
    /// Đối soát COD: hãng đã chuyển tiền thu hộ cho shop. Ngoài bật cờ còn GHI SỔ: phiếu thu «Thu hộ COD» trong sổ quỹ,
    /// cộng vào «đã trả» của đơn và trừ công nợ khách (nếu đơn ghi nợ) — trước đây chỉ bật cờ nên đơn vẫn «còn nợ».
    /// Khách trả cước thẳng cho hãng: phần cước đó cũng được coi là đã thanh toán (không có tiền về quỹ).
    /// Bỏ đối soát chỉ được khi chưa ghi sổ (đơn cũ); đã ghi sổ phải hủy phiếu thu thủ công.
    /// </summary>
    public async Task<(int Updated, List<string> Errors)> SettleCodAsync(
        Guid storeId, IReadOnlyList<Guid> orderIds, bool settled, Guid userId, string? userEmail, CancellationToken ct)
    {
        var errors = new List<string>();
        if (orderIds.Count == 0) return (0, errors);
        var now = DateTime.UtcNow;
        // Bấm 2 lần / app gửi lại / 2 máy cùng đối soát: trước đây cả hai cùng thấy «chưa đối soát» → trừ nợ khách 2 lần,
        // 2 phiếu thu COD. Chốt từng đơn nguyên tử trong giao dịch (lệnh sau chờ khóa dòng rồi được 0 dòng).
        var relational = db.Database.IsRelational(); // CSDL thử InMemory không có giao dịch / ExecuteUpdate
        await using var tx = relational && db.Database.CurrentTransaction == null
            ? await db.Database.BeginTransactionAsync(ct)
            : null;
        var orders = await db.PosSaleOrders.AsTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsDelivery && orderIds.Contains(o.Id))
            .ToListAsync(ct);
        var updated = 0;
        foreach (var order in orders)
        {
            if (!settled)
            {
                var recv = order.DeliveryCodReceivedAmount ?? 0;
                var dir = order.DeliveryCodDirectAmount ?? 0;
                if (recv > 0 || dir > 0)
                {
                    // Đã trừ công nợ khách (phiếu thu nợ gắn đơn) → phải hủy phiếu thu nợ trước, tránh lệch công nợ.
                    var hasDebtPay = await db.PosCustomerPayments.AnyAsync(
                        p => p.StoreId == storeId && p.Deleted == null && p.SaleOrderId == order.Id, ct);
                    if (hasDebtPay)
                    {
                        errors.Add($"{order.OrderNo}: đã trừ công nợ khách — hủy phiếu thu nợ của đơn trước khi bỏ đối soát");
                        continue;
                    }
                    var marker = $"{PosFinanceSyncHelper.CodReceiptMarker}{order.Id}";
                    var vouchers = await db.CashTransactions.AsTracking()
                        .Where(c => c.StoreId == storeId && c.IsActive && c.Deleted == null && c.InternalNote == marker)
                        .ToListAsync(ct);
                    foreach (var v in vouchers)
                    {
                        v.IsActive = false;
                        v.Deleted = now;
                        v.DeletedBy = userEmail ?? userId.ToString();
                    }
                    // Phần đã trừ nợ qua phiếu thu nợ COD (đã hủy ở bước trên) — hủy phiếu đã trừ khỏi «đã trả» của đơn rồi;
                    // trước đây trừ thêm lần nữa → đơn mất cả tiền khách trả lúc bán.
                    var settledAt = (order.DeliveryCodSettledAt ?? now).AddSeconds(-5);
                    var codNote = $"Hãng chuyển COD — {order.OrderNo}";
                    var viaDebt = await db.PosCustomerPayments.IgnoreQueryFilters().AsNoTracking()
                        .Where(p => p.StoreId == storeId && p.SaleOrderId == order.Id && p.Deleted != null
                                    && p.PaidAt >= settledAt && p.Note != null && p.Note.StartsWith(codNote))
                        .SumAsync(p => (decimal?)p.Amount, ct) ?? 0m;
                    order.PaidAmount = Math.Max(0m, order.PaidAmount - Math.Max(0m, recv + dir - viaDebt));
                    order.DeliveryCodReceivedAmount = null;
                    order.DeliveryCodDirectAmount = null;
                }
                order.DeliveryCodSettledAt = null;
                order.UpdatedAt = now;
                order.UpdatedBy = userEmail;
                updated++;
                continue;
            }
            if (order.DeliveryCodSettledAt != null) continue;
            if (order.DeliveryStatusCode != ShipmentStatus.Delivered)
            {
                errors.Add($"{order.OrderNo}: đơn chưa giao thành công — chưa có tiền COD để đối soát");
                continue;
            }
            var settleOrderId = order.Id;
            if (relational)
            {
                var claimed = await db.PosSaleOrders
                    .Where(o => o.Id == settleOrderId && o.StoreId == storeId && o.DeliveryCodSettledAt == null)
                    .ExecuteUpdateAsync(x => x.SetProperty(o => o.DeliveryCodSettledAt, now), ct);
                if (claimed == 0) continue; // yêu cầu khác vừa đối soát đơn này
            }
            var balance = Math.Max(0m, order.PayableTotal - order.PaidAmount);
            var cod = Math.Max(0m, order.DeliveryCodAmount ?? 0m);
            var received = Math.Min(cod, balance);
            var direct = ShippingFeePayer.Normalize(order.DeliveryFeePayer) == ShippingFeePayer.Customer
                ? Math.Min(Math.Max(0m, order.DeliveryFee), Math.Max(0m, balance - received))
                : 0m;
            var credit = received + direct;

            var paidBefore = order.PaidAmount;
            if (credit > 0 && order.CustomerId.HasValue)
            {
                await PosCustomerFinanceHelper.LockCustomerRowAsync(db, order.CustomerId.Value, ct);
                var customer = await db.PosCustomers.AsTracking()
                    .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null, ct);
                var debtPart = customer == null ? 0m : Math.Min(credit, customer.CurrentDebt);
                if (customer != null && debtPart > 0)
                {
                    var (_, err) = await PosCustomerFinanceHelper.CollectDebtAsync(
                        db, storeId, customer, debtPart, "Chuyển khoản", now,
                        $"Hãng chuyển COD — {order.OrderNo}", order.Id, userEmail ?? "system");
                    if (err != null)
                    {
                        errors.Add($"{order.OrderNo}: {err}");
                        // Trả lại bước chốt — đơn chưa đối soát xong.
                        if (relational)
                            await db.PosSaleOrders.Where(o => o.Id == settleOrderId)
                                .ExecuteUpdateAsync(x => x.SetProperty(o => o.DeliveryCodSettledAt, (DateTime?)null), ct);
                        continue;
                    }
                }
            }
            // CollectDebtAsync đã cộng phần trừ nợ vào «đã trả» của đơn → chỉ cộng phần còn thiếu (khách lẻ / không ghi nợ),
            // không vượt phải trả.
            var appliedByDebt = order.PaidAmount - paidBefore;
            order.PaidAmount += Math.Max(0m, Math.Min(credit - appliedByDebt, order.PayableTotal - order.PaidAmount));

            await PosFinanceSyncHelper.SyncCodReceiptAsync(
                db, order, received, now, userId, ShippingCarrierCodes.DisplayName(order.DeliveryCarrierCode ?? ""), ct);
            order.DeliveryCodSettledAt = now;
            order.DeliveryCodReceivedAmount = received;
            order.DeliveryCodDirectAmount = direct > 0 ? direct : null;
            order.UpdatedAt = now;
            order.UpdatedBy = userEmail;
            updated++;
        }
        await db.SaveChangesAsync(ct);
        if (tx != null) await tx.CommitAsync(ct);
        return (updated, errors);
    }

    public async Task<List<object>> ListEventsAsync(Guid storeId, Guid orderId, CancellationToken ct)
    {
        var rows = await db.PosShipmentEvents.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.SaleOrderId == orderId && e.Deleted == null)
            .OrderBy(e => e.OccurredAt)
            .ToListAsync(ct);
        return rows.Select(e => (object)new
        {
            statusCode = e.StatusCode,
            label = ShipmentStatus.Label(e.StatusCode),
            rawStatus = e.RawStatus,
            reason = e.Reason,
            source = e.Source,
            carrierCode = e.CarrierCode,
            trackingCode = e.TrackingCode,
            occurredAt = e.OccurredAt,
        }).ToList();
    }

    static string Trim(string s, int max)
    {
        var t = s.Trim();
        return t.Length > max ? t[..max] : t;
    }
}
