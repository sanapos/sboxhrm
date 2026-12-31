using System.Data;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services.Shipping;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>Thanh toán COD / giao nội bộ / vận đơn cho đơn QR online.</summary>
public static class PosOnlineOrderHelper
{
    public const string InternalCarrierCode = "Internal";
    public const string InternalCarrierName = "Giao hàng nội bộ";
    public const string QrOnlineChannel = "QR online";

    public static bool IsInternalCarrier(string? code) =>
        string.Equals(code?.Trim(), InternalCarrierCode, StringComparison.OrdinalIgnoreCase)
        || string.Equals(code?.Trim(), "noibo", StringComparison.OrdinalIgnoreCase);

    public static bool IsQrOnlineOrder(PosSaleOrder order) =>
        string.Equals(order.SalesChannel, QrOnlineChannel, StringComparison.OrdinalIgnoreCase);

    public static bool IsWalkInCustomerName(string? name)
    {
        var t = (name ?? "").Trim();
        return t.Length == 0
               || t.Equals("Bán cho người tiêu dùng", StringComparison.OrdinalIgnoreCase)
               || t.Equals("Người tiêu dùng", StringComparison.OrdinalIgnoreCase);
    }

    public readonly record struct GuestMetaSnapshot(
        string? CustomerName,
        string? DeliveryPhone,
        string? DeliveryAddress,
        string? DeliveryProvince,
        string? DeliveryDistrict,
        string? DeliveryWard,
        string? DeliveryPartner,
        string? DeliveryStatus,
        bool IsDelivery);

    public static GuestMetaSnapshot CaptureGuestMeta(PosSaleOrder order) => new(
        order.CustomerName,
        order.DeliveryPhone,
        order.DeliveryAddress,
        order.DeliveryProvince,
        order.DeliveryDistrict,
        order.DeliveryWard,
        order.DeliveryPartner,
        order.DeliveryStatus,
        order.IsDelivery);

    /// <summary>POS thanh toán online — giữ tên/SĐT/địa chỉ khách đặt nếu client gửi walk-in hoặc thiếu field giao.</summary>
    public static void RestoreGuestMetaAfterDraftDto(
        PosSaleOrder order, GuestMetaSnapshot prev, string? dtoCustomerName,
        string? dtoDeliveryPhone, string? dtoDeliveryAddress, bool dtoIsDelivery)
    {
        if (!IsQrOnlineOrder(order)) return;

        order.SalesChannel = QrOnlineChannel;
        order.IsDelivery = true;

        if (IsWalkInCustomerName(dtoCustomerName) && !IsWalkInCustomerName(prev.CustomerName))
            order.CustomerName = prev.CustomerName;
        else if (!IsWalkInCustomerName(dtoCustomerName))
            order.CustomerName = dtoCustomerName!.Trim();

        if (string.IsNullOrWhiteSpace(dtoDeliveryPhone) && !string.IsNullOrWhiteSpace(prev.DeliveryPhone))
            order.DeliveryPhone = prev.DeliveryPhone;
        if (string.IsNullOrWhiteSpace(dtoDeliveryAddress) && !string.IsNullOrWhiteSpace(prev.DeliveryAddress))
            order.DeliveryAddress = prev.DeliveryAddress;
        if (string.IsNullOrWhiteSpace(order.DeliveryProvince) && !string.IsNullOrWhiteSpace(prev.DeliveryProvince))
            order.DeliveryProvince = prev.DeliveryProvince;
        if (string.IsNullOrWhiteSpace(order.DeliveryDistrict) && !string.IsNullOrWhiteSpace(prev.DeliveryDistrict))
            order.DeliveryDistrict = prev.DeliveryDistrict;
        if (string.IsNullOrWhiteSpace(order.DeliveryWard) && !string.IsNullOrWhiteSpace(prev.DeliveryWard))
            order.DeliveryWard = prev.DeliveryWard;
        if (string.IsNullOrWhiteSpace(order.DeliveryPartner) && !string.IsNullOrWhiteSpace(prev.DeliveryPartner))
            order.DeliveryPartner = prev.DeliveryPartner;

        if (!dtoIsDelivery && prev.IsDelivery)
            order.IsDelivery = true;

        if (string.IsNullOrWhiteSpace(order.DeliveryStatus) && !string.IsNullOrWhiteSpace(prev.DeliveryStatus))
            order.DeliveryStatus = prev.DeliveryStatus;
    }

    /// <summary>
    /// Đơn có vận đơn hãng: tiền COD nằm ở hãng tới lúc đối soát (SettleCodAsync ghi phiếu «Thu hộ COD»).
    /// Không vận đơn (giao nội bộ / khách tới lấy): người của quán cầm tiền mặt lúc giao.
    /// </summary>
    public static bool CodHeldByCarrier(PosSaleOrder order) =>
        !string.IsNullOrWhiteSpace(order.DeliveryTrackingCode) && !IsInternalCarrier(order.DeliveryCarrierCode);

    /// <summary>
    /// Hoàn thành đơn online COD. <paramref name="collected"/> = quán đã cầm tiền (giao nội bộ thành công) → phiếu thu
    /// tiền mặt đủ. Chưa thu → PaidAmount=0, không phiếu thu: tiền ghi lúc giao nội bộ (<see cref="CollectCodOnDeliveredAsync"/>)
    /// hoặc lúc đối soát COD với hãng — trước đây luôn ghi thu tiền mặt đủ ngay khi hoàn tất (quỹ / ca thừa tiền chưa thu,
    /// đối soát thấy đơn hết nợ nên không ghi tiền hãng chuyển về, vận đơn tạo sau thì COD = 0).
    /// </summary>
    public static Task<(bool Ok, string? Error)> TryCompleteAsCodAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        string? userEmail,
        bool collected,
        CancellationToken ct = default) =>
        TryCompletePaidDraftAsync(db, storeId, order, userEmail, "COD", collected ? null : 0m, closeTableSession: false, ct);

    /// <summary>
    /// Giao nội bộ thành công cho đơn đã hoàn tất COD chưa thu (tự hoàn tất lúc xác nhận): người giao đã cầm tiền →
    /// ghi phần còn thiếu vào quỹ tiền mặt. Đơn có khách (công nợ) thu qua «Thu nợ». Chưa SaveChanges.
    /// </summary>
    public static async Task CollectCodOnDeliveredAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, string? userEmail, CancellationToken ct = default)
    {
        if (order.Status != PosSaleOrderStatus.Completed || CodHeldByCarrier(order)) return;
        if (order.CustomerId.HasValue || order.PaidAmount > 0) return;
        var due = order.PayableTotal > 0 ? order.PayableTotal : order.Total;
        if (due <= 0) return;
        var actorId = await ResolveActorIdAsync(db, storeId, userEmail, ct);
        if (actorId == Guid.Empty) return;
        order.PaidAmount = due;
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = userEmail;
        await PosFinanceSyncHelper.SyncSaleOnCompleteAsync(
            db, order, actorId, [new PosFinanceSyncHelper.SalePaymentSync(due, order.PaymentMethod, null)], ct);
    }

    /// <summary>Hoàn thành đơn tạm đã thu tiền (Tingee / CK) — trừ kho, đóng bàn nếu có.</summary>
    /// <param name="paidAmount">Số đã thu; null = đủ số phải trả, 0 = chưa thu (COD).</param>
    public static async Task<(bool Ok, string? Error)> TryCompletePaidDraftAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        string? userEmail,
        string paymentMethod,
        decimal? paidAmount,
        bool closeTableSession,
        CancellationToken ct = default,
        Guid? bankAccountId = null)
    {
        if (order.Status == PosSaleOrderStatus.Completed)
            return (true, null);
        if (order.Status != PosSaleOrderStatus.Draft)
            return (false, "Đơn không ở trạng thái tạm");
        await PosSaleStockHelper.DropZeroQtyLinesAsync(db, storeId, order, ct);
        if (order.Lines.Count(l => l.Deleted == null) == 0)
            return (false, "Đơn trống");

        var sellSettings = await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null, ct);
        var allowNeg = sellSettings?.AllowNegativeStock == true;

        // Dịch vụ tính giờ (karaoke / bi-a / phòng): SL giờ trên đơn nháp là số lúc lưu gần nhất — tự hoàn tất theo nó là
        // thu thiếu tiền giờ và không dừng giờ đúng lúc. Để máy thu ngân chốt giờ (lệnh tiền về đã «Đã nhận»).
        var lineIds = order.Lines.Where(l => l.Deleted == null).Select(l => l.ProductId).Distinct().ToList();
        var timedModes = PosServiceBillingHelper.TimedModes;
        if (await db.PosProducts.AsNoTracking().AnyAsync(p => lineIds.Contains(p.Id) && p.StoreId == storeId
                && p.ProductType == PosProductType.Service && timedModes.Contains(p.ServiceBillingMode), ct))
            return (false, "Đơn có dịch vụ tính giờ — thu ngân chốt giờ rồi thanh toán bằng khoản tiền đã về");

        // Tiền QR về đúng lúc quầy khác đang bán: xếp hàng cùng các thao tác ghi sổ khác của cửa hàng. Trước đây trùng số
        // phiếu thu / tồn vừa đổi làm bước tự hoàn tất hỏng — khách đã chuyển tiền mà đơn vẫn treo.
        using var queue = await StoreWriteQueue.EnterAsync(storeId);

        // Ảnh chụp trước khi hàm này sửa gì: mọi nhánh THẤT BẠI trả về đúng như vậy. Trước đây chỉ nhánh lệch phiên bản
        // khôi phục — hết tồn chi nhánh / vượt hạn mức nợ / voucher hết lượt / lô hết hạn chỉ rollback giao dịch, đơn
        // vẫn «Completed» trong bộ nhớ và nơi gọi (xác nhận đơn online) SaveChanges → đơn hoàn tất mà không trừ kho,
        // không phiếu thu, ReservedQty đã nhả. Thay đổi riêng của nơi gọi (trạng thái giao hàng…) vẫn giữ.
        var restore = SnapshotTracked(db, order);
        // Nháp lưu VAT 0 → bổ sung VAT theo thiết lập thuế màn bán. Số tiền về cho biết khách thấy hóa đơn nào: chỉ
        // cộng VAT khi tiền về đủ cả thuế (hoặc chưa thu / COD) — thu ngân đã bỏ thuế đơn này thì tiền về chỉ bằng
        // tiền hàng, cộng VAT sẽ thành nợ ảo.
        var vatFix = await PosDraftVatHelper.ComputeMissingAsync(db, storeId, order, sellSettings?.ExtraJson, ct);
        if (vatFix > 0 && (paidAmount is null or 0m || paidAmount.Value + 0.5m >= order.PayableTotal + vatFix))
            order.VatAmount = vatFix;
        var due = order.PayableTotal > 0 ? order.PayableTotal : order.Total;
        var paid = Math.Max(0m, paidAmount ?? due);

        // Phiên bản đơn lúc nạp (giá trị gốc trong CSDL, trước khi nhả khóa tăng số trong bộ nhớ).
        var loadedEntry = db.Entry(order);
        var loadedLockVersion = loadedEntry.State == EntityState.Detached
            ? order.LockVersion
            : loadedEntry.Property(x => x.LockVersion).OriginalValue;

        PosDraftLockHelper.Release(order);
        order.Status = PosSaleOrderStatus.Completed;
        order.SaleDate = DateTime.UtcNow;
        order.SoldBy ??= userEmail;
        order.PaymentMethod = PosFinanceSyncHelper.FitPaymentMethodLabel(paymentMethod, "Tingee");
        // Tiền về là phần CÒN LẠI khi đơn đã có cọc (lịch đặt) → cộng dồn. Trước đây ghi đè PaidAmount = tiền về:
        // cọc biến mất khỏi đơn, phiếu thu ngân hàng còn bị trừ cọc lần nữa. null = «đủ số phải trả» → giữ như cũ.
        order.PaidAmount = paidAmount is null
            ? paid
            : Math.Max(Math.Max(0m, order.PaidAmount), await PosDraftPayableHelper.AppliedDepositAsync(db, order.Id, ct)) + paid;
        if (PosSaleStockHelper.NeedsOfficialOrderNo(order.OrderNo))
            order.OrderNo = await PosSaleStockHelper.NextOrderNoAsync(db, storeId, order.SaleDate);
        order.InvoiceSlot = null;
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = userEmail;

        await using var tx = await db.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead, ct);
        try
        {
            // Nhận đơn nguyên tử (cùng cách PosSalesController): thu ngân vừa bấm hoàn tất / máy khác
            // đã TT → 0 dòng → không trừ kho, ghi phiếu thu lần hai.
            var claimed = await db.PosSaleOrders
                .Where(o => o.Id == order.Id && o.StoreId == storeId
                    && o.Status == PosSaleOrderStatus.Draft && o.Deleted == null)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.UpdatedAt, DateTime.UtcNow), ct);
            if (claimed == 0)
            {
                await tx.RollbackAsync(ct);
                return await AfterLostClaimAsync(db, order, ct);
            }
            // Đơn bị ghi xong giữa lúc nạp và lúc nhận đơn (khách vừa gọi thêm món, thu ngân vừa sửa giỏ) → bản dòng
            // đang cầm đã cũ: tự hoàn tất theo nó thì món vừa thêm nằm trên hóa đơn mà không trừ kho, bàn bị đóng.
            // Không tự hoàn tất; tiền đã về vẫn được báo cho thu ngân để kiểm tra rồi thanh toán.
            var claimedOrderId = order.Id;
            var liveLockVersion = await db.PosSaleOrders.AsNoTracking()
                .Where(o => o.Id == claimedOrderId)
                .Select(o => o.LockVersion)
                .FirstAsync(ct);
            if (liveLockVersion != loadedLockVersion)
            {
                await tx.RollbackAsync(ct);
                // Trả đơn về đúng như lúc nạp để lần lưu sau của nơi gọi không ghi nhầm «đã hoàn tất».
                restore();
                return (false, "Đơn vừa thay đổi (khách gọi thêm / thu ngân sửa) — chưa tự hoàn tất");
            }
            await PosSaleStockHelper.EnsureLineUnitIdsAsync(db, order.Lines);
            var lineInputs = order.Lines
                .Where(l => l.Deleted == null)
                .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                .ToList();
            // Đơn nháp (QR bàn / online) đã giữ chỗ ReservedQty lúc gọi món — phải nhả trước khi
            // trừ tồn thật; không thì tồn khả dụng bị trừ 2 lần và ReservedQty rò rỉ vĩnh viễn.
            var releaseErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                db, storeId, lineInputs, [], allowNegativeStock: true);
            if (releaseErr != null)
            {
                await tx.RollbackAsync(ct);
                restore();
                return (false, releaseErr);
            }
            // Kiểm tồn theo chi nhánh của đơn như thu ngân bấm thanh toán — trước đây không truyền chi nhánh → chỉ kiểm tổng
            // cửa hàng, đơn chi nhánh hết hàng vẫn tự hoàn tất (tồn chi nhánh âm). Đơn chưa gắn chi nhánh → trụ sở.
            var saleHq = await PosStockLotHelper.ResolveHqAsync(db, storeId);
            var (plan, stockErr) = await PosSaleStockHelper.PrepareSaleStockAsync(
                db, storeId, PosSaleStockHelper.ExpandStockInputsWithToppings(lineInputs),
                allowNegativeStock: allowNeg,
                branchId: saleHq.HasValue ? order.BranchId ?? saleHq : null, hqBranchId: saleHq);
            if (stockErr != null)
            {
                await tx.RollbackAsync(ct);
                restore();
                return (false, stockErr);
            }

            // Các bước như thu ngân bấm thanh toán (PosSalesController.CompleteSale) — trước đây đường tiền về tự hoàn
            // tất bỏ qua: không trừ điểm đã đổi / không cộng điểm, không tính lượt voucher (voucher giới hạn lượt dùng
            // mãi), không cấp thẻ tập / gói buổi, không trừ cọc đã áp (sổ quỹ thu cọc hai lần), không kiểm hạn mức nợ.
            if (await PosDebtPolicy.CheckSaleAsync(db, storeId, order) is { } creditErr)
            {
                await tx.RollbackAsync(ct);
                restore();
                return (false, creditErr);
            }
            if (await PosSalesController.RecheckDraftRedemptionsAsync(db, storeId, order) is { } redeemErr)
            {
                await tx.RollbackAsync(ct);
                restore();
                return (false, redeemErr);
            }

            var doneLines = order.Lines.Where(l => l.Deleted == null).ToList();
            await PosSaleStockHelper.ApplySaleStockAsync(db, storeId, order, doneLines, plan!, userEmail);
            // Hàng có bảo hành (không bắt buộc seri) cũng phải có phiếu bảo hành như bán tại quầy.
            await PosSaleWarrantyHelper.RegisterOnSaleAsync(
                db, storeId, order, doneLines,
                doneLines.Select(l => new PosSalesController.SaleLineDto(l.ProductId, l.Qty, l.UnitId, null, l.VariantId)).ToList(),
                plan!.Products, userEmail ?? "system");
            await PosSaleStockHelper.UpdateCustomerOnSaleCompleteAsync(db, storeId, order);
            if (order.CustomerId.HasValue)
            {
                var saleCustomer = await db.PosCustomers.AsTracking()
                    .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null, ct);
                if (saleCustomer != null)
                {
                    order.PointsEarned = PosCustomerFinanceHelper.CalcPointsEarn(
                        order.Total,
                        doneLines.Select(l => new PosCustomerFinanceHelper.EarnLine(
                            l.LineTotal, plan!.Products.TryGetValue(l.ProductId, out var lp) ? lp.LoyaltyPercent : null)).ToList(),
                        PosCustomerFinanceHelper.ResolveRates(sellSettings));
                    await PosCustomerFinanceHelper.ApplyPointsOnSaleCompleteAsync(
                        db, storeId, order, saleCustomer, userEmail ?? "system");
                }
            }
            if (order.VoucherId.HasValue)
            {
                var vch = await db.PosVouchers.AsTracking()
                    .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId, ct);
                if (vch != null)
                {
                    vch.UsedCount += 1;
                    vch.UpdatedAt = DateTime.UtcNow;
                }
            }
            await PosSellIndustryController.GrantSessionPacksOnSaleCompleteAsync(
                db, storeId, order, doneLines, userEmail ?? "system");
            if (closeTableSession)
                await CloseOpenTableSessionAsync(db, storeId, order, userEmail, ct);
            // Phiếu thu sổ quỹ cần người tạo có thật (khóa ngoại) — trước đây truyền Guid.Empty nên hoàn tất
            // đơn online (COD / tự thanh toán / Tingee) nổ lỗi, hoặc đơn hoàn tất mà sổ quỹ không có phiếu thu.
            var actorId = await ResolveActorIdAsync(db, storeId, userEmail, ct);
            // Tiền Tingee vào tài khoản ngân hàng đã liên kết → phiếu thu gắn tài khoản đó (trước đây luôn rơi vào
            // dòng «chưa gán tài khoản» của số dư quỹ).
            // Đơn nhận bàn từ lịch đặt có cọc: PaidAmount gồm cọc (phiếu thu cọc ghi lúc đặt) → chỉ ghi phần còn lại.
            var appliedDeposit = await db.PosResourceReservations.AsNoTracking()
                .Where(x => x.DepositAppliedOrderId == order.Id
                    && x.DepositStatus == PosReservationDepositStatus.Applied)
                .SumAsync(x => (decimal?)x.DepositPaid, ct) ?? 0;
            List<PosFinanceSyncHelper.SalePaymentSync>? payments =
                bankAccountId == null && appliedDeposit <= 0 || order.PaidAmount <= 0
                    ? null
                    : [new PosFinanceSyncHelper.SalePaymentSync(order.PaidAmount, order.PaymentMethod, bankAccountId)];
            if (payments != null && appliedDeposit > 0)
                payments = PosFinanceSyncHelper.SubtractAlreadyCashed(payments, appliedDeposit);
            if (actorId != Guid.Empty)
                await PosFinanceSyncHelper.SyncSaleOnCompleteAsync(db, order, actorId, payments, ct);
            PosKitchenKdsHelper.OnOrderPaid(order, order.Lines);
            await db.SaveChangesAsync(ct);
            await tx.CommitAsync(ct);
            return (true, null);
        }
        catch (Exception ex) when (IsSerializationFailure(ex))
        {
            // Giao dịch khác (thu ngân) đang hoàn tất cùng đơn → xem kết quả của nó.
            await tx.RollbackAsync(ct);
            return await AfterLostClaimAsync(db, order, ct);
        }
        catch (InvalidOperationException ex) when (ex is not ObjectDisposedException)
        {
            // Lỗi nghiệp vụ kho (thiếu lô/HSD, lô vừa đổi…) → báo rõ thay vì lỗi hệ thống.
            await tx.RollbackAsync(ct);
            restore();
            return (false, ex.Message);
        }
        catch
        {
            await tx.RollbackAsync(ct);
            restore();
            throw;
        }
    }

    /// <summary>
    /// Chụp giá trị hiện tại của đơn + tập entity đang có thay đổi chưa lưu (của nơi gọi). Hàm trả về khôi phục: đơn về
    /// ảnh chụp; entity khác bị đụng SAU lúc chụp → Added thì bỏ, Modified/Deleted thì về giá trị gốc CSDL.
    /// </summary>
    static Action SnapshotTracked(ZKTecoDbContext db, PosSaleOrder order)
    {
        var orderEntry = db.Entry(order);
        var orderState = orderEntry.State;
        // Đơn không được theo dõi vẫn khôi phục thuộc tính trong bộ nhớ (nơi gọi có thể trả DTO từ nó).
        var orderValues = orderEntry.CurrentValues.Clone();
        var dirtyBefore = new HashSet<object>(
            db.ChangeTracker.Entries().Where(e => e.State != EntityState.Unchanged).Select(e => e.Entity),
            ReferenceEqualityComparer.Instance);
        return () =>
        {
            foreach (var e in db.ChangeTracker.Entries().ToList())
            {
                if (ReferenceEquals(e.Entity, order)) continue;
                if (dirtyBefore.Contains(e.Entity)) continue;
                switch (e.State)
                {
                    case EntityState.Added:
                        e.State = EntityState.Detached;
                        break;
                    case EntityState.Modified:
                    case EntityState.Deleted:
                        e.CurrentValues.SetValues(e.OriginalValues);
                        e.State = EntityState.Unchanged;
                        break;
                }
            }
            orderEntry.CurrentValues.SetValues(orderValues);
            if (orderState != EntityState.Detached) orderEntry.State = orderState;
        };
    }

    /// <summary>Yêu cầu khác đã nhận đơn trước: bỏ thay đổi trên bộ nhớ, đọc lại trạng thái thật.</summary>
    static async Task<(bool Ok, string? Error)> AfterLostClaimAsync(
        ZKTecoDbContext db, PosSaleOrder order, CancellationToken ct)
    {
        db.ChangeTracker.Clear();
        var status = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.Id == order.Id)
            .Select(o => (PosSaleOrderStatus?)o.Status)
            .FirstOrDefaultAsync(ct);
        return status switch
        {
            PosSaleOrderStatus.Completed => (true, null),
            // Vẫn là đơn tạm: giao dịch của mình bị hủy vì quầy khác vừa bán cùng món, không phải đơn đã đổi trạng thái.
            PosSaleOrderStatus.Draft => (false, BusyMessage),
            _ => (false, "Đơn không ở trạng thái tạm"),
        };
    }

    /// <summary>Đụng giao dịch khác ở kho / số hóa đơn — chạy lại là được (nơi gọi tự động nên thử lại).</summary>
    public const string BusyMessage = "Đơn hoặc tồn kho vừa được máy khác cập nhật cùng lúc — thử lại";

    static bool IsSerializationFailure(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is Npgsql.PostgresException { SqlState: "40001" or "40P01" })
                return true;
            // Tồn hàng hóa (xmin) đổi bởi quầy khác sau khi đọc — cùng cách xử lý như PosSalesController.
            if (e is DbUpdateConcurrencyException)
                return true;
        }
        return false;
    }

    /// <summary>Người ghi phiếu thu: nhân viên đang thao tác (theo email) → chủ cửa hàng → tài khoản đầu tiên của cửa hàng.</summary>
    internal static async Task<Guid> ResolveActorIdAsync(
        ZKTecoDbContext db, Guid storeId, string? userEmail, CancellationToken ct)
    {
        if (!string.IsNullOrWhiteSpace(userEmail) && userEmail.Contains('@'))
        {
            var email = userEmail.Trim().ToUpperInvariant();
            var byEmail = await db.Users.AsNoTracking()
                .Where(u => u.NormalizedEmail == email)
                // Super Admin có thể dùng chung email với thu ngân: phiếu phải ghi cho tài khoản của cửa hàng này.
                .OrderByDescending(u => u.StoreId == storeId)
                .Select(u => (Guid?)u.Id)
                .FirstOrDefaultAsync(ct);
            if (byEmail is Guid id) return id;
        }
        var owner = await db.Stores.AsNoTracking()
            .Where(s => s.Id == storeId)
            .Select(s => s.OwnerId)
            .FirstOrDefaultAsync(ct);
        if (owner is Guid o && o != Guid.Empty) return o;
        return await db.Users.AsNoTracking()
            .Where(u => u.StoreId == storeId)
            .OrderBy(u => u.CreatedAt)
            .Select(u => u.Id)
            .FirstOrDefaultAsync(ct);
    }

    static async Task CloseOpenTableSessionAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        string? userEmail,
        CancellationToken ct)
    {
        var now = DateTime.UtcNow;
        if (order.ResourceSessionId.HasValue)
        {
            var sess = await db.PosResourceSessions.AsTracking()
                .FirstOrDefaultAsync(s => s.Id == order.ResourceSessionId && s.StoreId == storeId
                    && s.Deleted == null, ct);
            if (sess != null && sess.Status != PosResourceSessionStatus.Closed)
            {
                PosServiceBillingHelper.FinalizeOpenPause(sess, now);
                sess.Status = PosResourceSessionStatus.Closed;
                sess.EndedAt = now;
                sess.UpdatedAt = now;
                sess.UpdatedBy = userEmail;
                var table = await db.PosServiceResources.AsTracking()
                    .FirstOrDefaultAsync(r => r.Id == sess.ResourceId && r.StoreId == storeId
                        && r.Deleted == null, ct);
                if (table != null)
                {
                    table.NeedsCleaning = false;
                    table.UpdatedAt = now;
                    table.UpdatedBy = userEmail;
                }
            }
            return;
        }

        if (order.SplitFromOrderId != null || !order.ServiceResourceId.HasValue)
            return;

        var live = await db.PosResourceSessions.AsTracking()
            .Where(s => s.ResourceId == order.ServiceResourceId
                && s.StoreId == storeId && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .ToListAsync(ct);
        foreach (var sess in live)
        {
            PosServiceBillingHelper.FinalizeOpenPause(sess, now);
            sess.Status = PosResourceSessionStatus.Closed;
            sess.EndedAt = now;
            sess.UpdatedAt = now;
            sess.UpdatedBy = userEmail;
        }
        if (live.Count == 0) return;
        var res = await db.PosServiceResources.AsTracking()
            .FirstOrDefaultAsync(r => r.Id == order.ServiceResourceId && r.StoreId == storeId
                && r.Deleted == null, ct);
        if (res == null) return;
        res.NeedsCleaning = false;
        res.UpdatedAt = now;
        res.UpdatedBy = userEmail;
    }

    public static void MarkInternalDelivery(PosSaleOrder order, string? userEmail)
    {
        order.DeliveryCarrierCode = InternalCarrierCode;
        order.DeliveryPartner = InternalCarrierName;
        order.DeliveryStatus = QrOnlineOrderStatuses.Shipping;
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = userEmail;
    }

    public static async Task<(bool Ok, string? TrackingCode, string? Message)> TryCreateShipmentAsync(
        PosShippingService shipping,
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        string carrierCode,
        string? userEmail,
        CancellationToken ct = default,
        int? weightGrams = null,
        int? lengthCm = null,
        int? widthCm = null,
        int? heightCm = null,
        decimal? codAmount = null,
        string? serviceCode = null,
        string? note = null,
        string? shipFeePayer = null,
        decimal? fixedShipFee = null)
    {
        if (IsInternalCarrier(carrierCode))
        {
            MarkInternalDelivery(order, userEmail);
            await db.SaveChangesAsync(ct);
            return (true, null, InternalCarrierName);
        }

        var code = ShippingCarrierCodes.Normalize(carrierCode);
        var payer = ShippingFeePayer.Normalize(shipFeePayer);
        // COD = phần khách còn nợ. Trước đây đơn đã hoàn tất luôn COD = 0 — đơn tự hoàn tất COD lúc xác nhận
        // (chưa thu đồng nào) giao hãng mà hãng không thu tiền khách.
        var cod = codAmount ?? Math.Max(0m, order.PayableTotal - Math.Max(0m, order.PaidAmount));

        var package = await shipping.EstimatePackageForOrderAsync(
            storeId, order.Id, weightGrams, lengthCm, widthCm, heightCm, ct);

        string? resolvedService = serviceCode;
        if (string.IsNullOrWhiteSpace(resolvedService))
        {
            var quote = await shipping.QuoteAsync(storeId, new ShippingQuoteRequest(
                code,
                order.CustomerName ?? "Khách",
                order.DeliveryPhone ?? "",
                order.DeliveryAddress ?? "",
                order.DeliveryProvince,
                order.DeliveryDistrict,
                order.DeliveryWard,
                WeightGrams: package.ChargeableWeightGrams,
                CodAmount: cod,
                InsuranceValue: order.PayableTotal,
                LengthCm: package.LengthCm,
                WidthCm: package.WidthCm,
                HeightCm: package.HeightCm), ct);
            if (quote.Success && !string.IsNullOrWhiteSpace(quote.ServiceCode))
                resolvedService = quote.ServiceCode;
        }

        var result = await shipping.CreateForOrderAsync(storeId, new ShippingCreateRequest(
            carrierCode,
            order.Id,
            Note: note,
            WeightGrams: package.ChargeableWeightGrams,
            // null → dịch vụ tự tính COD (trừ cước khi khách trả cước thẳng cho hãng).
            CodAmount: codAmount,
            ServiceCode: resolvedService,
            ToProvince: order.DeliveryProvince,
            ToDistrict: order.DeliveryDistrict,
            ToWard: order.DeliveryWard,
            LengthCm: package.LengthCm,
            WidthCm: package.WidthCm,
            HeightCm: package.HeightCm,
            ShipFeePayer: payer,
            FixedShipFee: fixedShipFee), userEmail, ct);
        if (!result.Success)
            return (false, result.TrackingCode, result.Message ?? "Không tạo được vận đơn");
        return (true, result.TrackingCode, result.Message ?? "Đã tạo vận đơn");
    }
}
