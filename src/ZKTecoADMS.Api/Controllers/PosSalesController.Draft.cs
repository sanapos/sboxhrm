using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Application.Services;
using ClosedXML.Excel;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Data;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosSalesController
{
    [HttpPut("{id:guid}")]
    [StoreWriteQueue(DraftMaxWaitMs = 1500)]
    [RequireAnyActionOnModule("PosSell", ModulePermissionAction.Create, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> UpdateSale(Guid id, [FromBody] UpdateSaleDto dto)
    {
        var originalDto = dto;
        var offlineNo = dto.Complete ? PosOfflineSaleRules.NormalizeNo(dto.OfflineNo) : null;
        // Số offline phải do máy chủ cấp cho chính máy này — trước khi được hưởng đặc quyền đơn offline (bỏ kiểm tra ca…).
        if (offlineNo != null
            && await PosOfflineNoGuard.RejectReasonAsync(dbContext, RequiredStoreId, offlineNo, dto.OfflineDeviceKey)
                is { } offlineRejected)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(offlineRejected));
        if (dto.Complete)
        {
            var denied = await DenyIfCannotCompleteSaleAsync(
                offlineSync: offlineNo != null, orderId: id, tableId: dto.ServiceResourceId);
            if (denied != null) return denied;
        }

        var storeId = RequiredStoreId;
        // DbContext mặc định NoTracking — bắt buộc AsTracking khi sửa đơn.
        var order = await dbContext.PosSaleOrders
            .AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
        var loadedLockVersion = order.LockVersion;
        // Idempotent như CompleteSale: webhook Tingee / máy khác đã hoàn tất đơn → trả đơn hiện tại
        // để thu ngân vẫn in hóa đơn, không báo "Không thanh toán được".
        if (dto.Complete && order.Status == PosSaleOrderStatus.Completed)
        {
            // Máy mất mạng đã thu tiền + in hóa đơn offline cho bàn này, nhưng đơn đã được hoàn tất ở nơi khác.
            if (offlineNo != null && !string.Equals(order.OfflineNo, offlineNo, StringComparison.OrdinalIgnoreCase))
                await NoteOfflineSaleOnCompletedOrderAsync(storeId, order, offlineNo, dto);
            SaleOrderDto already;
            try { already = await MapOrderAsync(storeId, order); }
            catch { already = MapOrder(order, order.Lines?.ToList() ?? [], viewerUserId: CurrentUserId); }
            return Ok(AppResponse<SaleOrderDto>.Success(already with { AlreadyCompleted = true }));
        }
        if (order.Status != PosSaleOrderStatus.Draft)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Chỉ sửa được đơn tạm"));
        if (await UseOfflineBranchAsync(dto.OfflineBranchId, order.BranchId, order.ServiceResourceId ?? dto.ServiceResourceId,
                offlineNo, dto.OfflineDeviceKey, dto.OfflineSellerUserId) is { } wrongBranch)
            return wrongBranch;

        var actor = CurrentLockActor(dto.DeviceId, dto.DeviceName);
        // Đồng bộ đơn offline: máy này giữ bàn lúc mất mạng, khóa có thể đã hết hạn / đổi phiên bản
        // trong lúc offline — đơn đã bán thật, không chặn vì khóa.
        var lockErr = offlineNo != null
            ? null
            : PosDraftLockHelper.EnsureCanMutate(order, actor, dto.ExpectedLockVersion);
        if (lockErr != null)
        {
            SaleOrderDto conflictMapped;
            try { conflictMapped = await MapOrderAsync(storeId, order, order.Lines?.ToList() ?? [], dto.DeviceId, dto.DeviceName); }
            catch { conflictMapped = MapOrder(order, order.Lines?.ToList() ?? [], viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
            return Conflict(AppResponse<SaleOrderDto>.Create(false, conflictMapped, [lockErr]));
        }
        PosDraftLockHelper.StampDeviceIfMissing(order, actor);
        if (offlineNo == null
            && PosDraftLockHelper.IsLockActive(order) && !PosDraftLockHelper.IsHeldBy(order, actor))
        {
            SaleOrderDto conflictMapped;
            try { conflictMapped = await MapOrderAsync(storeId, order, order.Lines?.ToList() ?? [], dto.DeviceId, dto.DeviceName); }
            catch { conflictMapped = MapOrder(order, order.Lines?.ToList() ?? [], viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
            return Conflict(AppResponse<SaleOrderDto>.Create(false, conflictMapped, [
                $"Đơn đang được mở bởi {PosDraftLockHelper.HolderLabel(order)}"
            ]));
        }

        // Gộp 3 chiều với đơn hiện tại: máy cầm giỏ cũ (409 rồi lưu lại, chưa kịp tải) không xóa món máy
        // khác / báo bếp vừa thêm. Đơn offline đồng bộ là đơn đã bán thật — giữ nguyên.
        var mergedRemote = 0;
        if (offlineNo == null && dto.BaseLines != null)
        {
            var serverRows = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
            var merge = MergeDraftLines(dto.Lines ?? [], dto.BaseLines, serverRows);
            if (merge.MergedKeys > 0 && dto.Complete)
            {
                // Không thu tiền theo giỏ cũ: thiếu món máy khác vừa gọi → bàn còn món / thu thiếu.
                SaleOrderDto staleMapped;
                try { staleMapped = await MapOrderAsync(storeId, order, serverRows, dto.DeviceId, dto.DeviceName); }
                catch { staleMapped = MapOrder(order, serverRows, viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
                return Conflict(AppResponse<SaleOrderDto>.Create(false, staleMapped with { MergedRemoteLines = merge.MergedKeys },
                    [StaleCartBeforePayMessage]));
            }
            if (merge.MergedKeys > 0)
            {
                mergedRemote = merge.MergedKeys;
                dto = dto with { Lines = merge.Lines };
            }
        }

        // Đơn offline đồng bộ: hóa đơn máy này thu lúc mất mạng là đúng thực tế → vẫn lưu theo nó. Nhưng món máy khác
        // gọi thêm cho bàn trong lúc đó (có trên server, không có trong bill offline) trước đây bị xóa im lặng → khách đã
        // dùng mà không ai thu. Ghi rõ vào ghi chú đơn để thu ngân thu bổ sung.
        if (offlineNo != null && dto.BaseLines != null)
        {
            var serverRows = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
            var merge = MergeDraftLines(dto.Lines ?? [], dto.BaseLines, serverRows);
            if (merge.MergedKeys > 0)
            {
                var missed = DescribeRemoteExtras(dto.Lines ?? [], merge.Lines, serverRows);
                // Món máy khác gọi thêm → bill tách chưa trả của cùng bàn (giữ món, trạng thái bếp) thay vì bị xóa.
                var splitNo = missed.Length > 0
                    ? await SplitRemoteExtrasForOfflineSyncAsync(storeId, order, dto.Lines ?? [], merge.Lines)
                    : null;
                if (missed.Length > 0)
                {
                    var note = splitNo != null
                        ? $"Máy khác gọi thêm lúc máy này mất mạng: {missed} — đã tách sang {splitNo} (chưa thu)"
                        : $"Máy khác gọi thêm lúc máy này mất mạng, CHƯA THU: {missed}";
                    var full = string.IsNullOrWhiteSpace(dto.Note) ? note : dto.Note.Trim() + " | " + note;
                    dto = dto with { Note = full.Length > 500 ? full[..500] : full };
                }
            }
        }

        dto = dto with { Lines = await CleanQtyAsync(storeId, dto.Lines) };

        // Bớt / xóa món đã báo bếp (kể cả xóa sạch giỏ, thanh toán giỏ đã bớt) — đơn offline đã bán thật, không chặn.
        if (offlineNo == null
            && await DenyVoidKitchenSentAsync(storeId, order.Lines ?? [], dto.Lines ?? []) is { } voidDenied)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(voidDenied));

        // Draft clear: cho phép lines rỗng — xóa hàng + nhả khóa (đồng bộ đa máy).
        if (!dto.Complete && (dto.Lines == null || dto.Lines.Count == 0))
        {
            var priorClearLines = order.Lines?
                .Where(l => l.Deleted == null)
                .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                .ToList() ?? [];
            if (priorClearLines.Count > 0)
            {
                var releaseClearErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                    dbContext, storeId, priorClearLines, [], allowNegativeStock: true);
                if (releaseClearErr != null)
                    return BadRequest(AppResponse<SaleOrderDto>.Fail(releaseClearErr));
            }

            dbContext.PosSaleOrderLines.RemoveRange(order.Lines);
            var clearComm = dbContext.PosSaleCommissionLines.Where(x => x.SaleOrderId == order.Id);
            dbContext.PosSaleCommissionLines.RemoveRange(clearComm);
            order.SubTotal = 0;
            order.Discount = dto.Discount;
            order.DiscountPercent = null;
            order.Total = 0;
            order.PaidAmount = 0;
            PosOrderSurchargeHelper.ClearForEmptyCart(order);
            // Giỏ trống → bỏ voucher / điểm / khuyến mãi đã gắn. Trước đây giữ lại: khách gọi thêm qua QR rồi chốt bằng
            // tiền về / «Hoàn thành nhanh» thì voucher vẫn bị trừ lượt, điểm vẫn bị trừ dù khách trả đủ giá.
            order.VoucherId = null;
            order.VoucherCode = null;
            order.VoucherDiscount = 0;
            order.PointsRedeemed = 0;
            order.PointsDiscount = 0;
            order.PromotionsJson = null;
            order.PromotionDiscount = 0;
            order.Note = dto.Note?.Trim();
            order.CustomerId = dto.CustomerId;
            order.CustomerName = string.IsNullOrWhiteSpace(dto.CustomerName)
                ? "Bán cho người tiêu dùng"
                : dto.CustomerName.Trim();
            order.PaymentMethod = PosFinanceSyncHelper.FitPaymentMethodLabel(dto.PaymentMethod);
            order.UpdatedAt = DateTime.UtcNow;
            order.UpdatedBy = CurrentUserEmail;
            var liveClearErr = await EnsureLiveLockStillHeldAsync(order, actor, dto.ExpectedLockVersion);
            if (liveClearErr != null)
            {
                dbContext.ChangeTracker.Clear();
                var fresh = await dbContext.PosSaleOrders.AsNoTracking()
                    .Include(o => o.Lines)
                    .FirstAsync(o => o.Id == id);
                SaleOrderDto conflictMapped;
                try { conflictMapped = await MapOrderAsync(storeId, fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], dto.DeviceId, dto.DeviceName); }
                catch { conflictMapped = MapOrder(fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
                return Conflict(AppResponse<SaleOrderDto>.Create(false, conflictMapped, [liveClearErr]));
            }
            PosDraftLockHelper.BumpAfterSuccessfulSave(order, actor, 0);
            var reconcileClearErr = await ReconcileLockFieldsBeforeSaveAsync(order, actor);
            if (reconcileClearErr != null)
            {
                dbContext.ChangeTracker.Clear();
                var fresh = await dbContext.PosSaleOrders.AsNoTracking()
                    .Include(o => o.Lines)
                    .FirstAsync(o => o.Id == id);
                SaleOrderDto conflictMapped;
                try { conflictMapped = await MapOrderAsync(storeId, fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], dto.DeviceId, dto.DeviceName); }
                catch { conflictMapped = MapOrder(fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
                return Conflict(AppResponse<SaleOrderDto>.Create(false, conflictMapped, [reconcileClearErr]));
            }
            await using (var txClear = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead))
            {
                try
                {
                    if (offlineNo == null && await DraftChangedSinceLoadAsync(order.Id, loadedLockVersion))
                    {
                        await txClear.RollbackAsync();
                        dbContext.ChangeTracker.Clear();
                        return Conflict(AppResponse<SaleOrderDto>.Fail("Đơn đang được máy khác lưu — thử lại"));
                    }
                    await dbContext.SaveChangesAsync();
                    await txClear.CommitAsync();
                }
                catch (Exception ex) when (IsSerializationFailure(ex))
                {
                    await txClear.RollbackAsync();
                    dbContext.ChangeTracker.Clear();
                    return Conflict(AppResponse<SaleOrderDto>.Fail(
                        "Đơn đang được máy khác lưu — thử lại"));
                }
            }
            order.Lines = [];
            SaleOrderDto cleared;
            try { cleared = await MapOrderAsync(storeId, order, [], dto.DeviceId, dto.DeviceName); }
            catch { cleared = MapOrder(order, [], viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
            return Ok(AppResponse<SaleOrderDto>.Success(cleared));
        }

        var slotBeforeComplete = order.InvoiceSlot;
        var createDto = new CreateSaleDto(
            dto.Lines, dto.Discount, dto.PaidAmount, dto.PaymentMethod,
            dto.CustomerName, dto.CustomerId, dto.Note, dto.Complete,
            dto.IsDelivery, dto.DeliveryAddress, dto.DeliveryPhone,
            dto.DeliveryPartner, dto.DeliveryProvince, dto.DeliveryDistrict, dto.DeliveryWard,
            dto.DeliveryStatus, dto.DeliveryDate,
            dto.SoldBy, dto.SoldByEmployeeId, dto.SalesChannel, dto.PriceListName,
            dto.PriceListId, dto.Payments, dto.VoucherCode, dto.PointsToRedeem,
            dto.ServiceResourceId, dto.ResourceSessionId, dto.ServiceStartedAt, dto.ServiceEndedAt,
            dto.ExpectedLockVersion, dto.DeviceId, dto.DeviceName, dto.InvoiceSlot,
            dto.VatAmount, dto.IssueEInvoice, dto.EInvoiceBuyer,
            dto.SurchargeAmount, dto.DeliveryFee, dto.SaleDate,
            PromotionsJson: dto.PromotionsJson,
            OfflineNo: offlineNo, OfflineAt: dto.OfflineAt, OfflineDeviceKey: dto.OfflineDeviceKey,
            CollectOldDebt: dto.CollectOldDebt,
            OrderVatExempt: dto.OrderVatExempt, OrderVatRate: dto.OrderVatRate,
            OfflineSellerUserId: dto.OfflineSellerUserId, OfflineBranchId: dto.OfflineBranchId,
            SurchargePercent: dto.SurchargePercent, DiscountPercent: dto.DiscountPercent);

        // Thanh toán: RepeatableRead + retry serialization/unique (giống CreateSale) —
        // tránh 500 «lỗi hệ thống» khi autosave/máy khác tranh chấp tồn hoặc mã HD/phiếu thu.
        if (dto.Complete)
        {
            List<PosSaleOrderLine>? linesComplete = null;
            var savedComplete = false;

            for (var outerAttempt = 0; outerAttempt < 5 && !savedComplete; outerAttempt++)
            {
                if (outerAttempt > 0)
                {
                    dbContext.ChangeTracker.Clear();
                    await Task.Delay(Random.Shared.Next(10, 50) * outerAttempt);
                    order = await dbContext.PosSaleOrders
                        .AsTracking()
                        .Include(o => o.Lines)
                        .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
                    if (order == null)
                        return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
                    if (order.Status == PosSaleOrderStatus.Completed)
                    {
                        // Request trước đã commit — trả đơn hoàn thành (idempotent).
                        var doneLines = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
                        SaleOrderDto already;
                        try { already = await MapOrderAsync(storeId, order, doneLines, dto.DeviceId, dto.DeviceName); }
                        catch
                        {
                            already = MapOrder(order, doneLines, viewerUserId: CurrentUserId,
                                viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName);
                        }
                        return Ok(AppResponse<SaleOrderDto>.Success(already with { AlreadyCompleted = true }));
                    }
                    if (order.Status != PosSaleOrderStatus.Draft)
                        return BadRequest(AppResponse<SaleOrderDto>.Fail("Chỉ sửa được đơn tạm"));
                    loadedLockVersion = order.LockVersion;
                    // Nạp lại vì đơn vừa bị giao dịch khác ghi (khách gọi thêm qua QR, máy khác, thao tác bàn):
                    // kiểm tra lại như lần nạp đầu. Trước đây lượt thử lại bỏ qua bước này → xóa hết dòng (kể cả
                    // món vừa thêm, đã in bếp) rồi hoàn tất theo giỏ cũ — món mất khỏi hóa đơn.
                    if (offlineNo == null)
                    {
                        var freshRows = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
                        string? staleErr = null;
                        var mergedKeys = 0;
                        if (PosDraftLockHelper.IsLockActive(order) && !PosDraftLockHelper.IsHeldBy(order, actor))
                            staleErr = $"Đơn đang được mở bởi {PosDraftLockHelper.HolderLabel(order)}";
                        else if (dto.BaseLines != null)
                        {
                            mergedKeys = MergeDraftLines(dto.Lines ?? [], dto.BaseLines, freshRows).MergedKeys;
                            if (mergedKeys > 0) staleErr = StaleCartBeforePayMessage;
                        }
                        // Không có giỏ gốc để gộp 3 chiều: phiên bản đơn đã khác bản máy gửi → giỏ máy này cũ,
                        // không được xóa-dựng lại theo nó (mất món QR / máy khác vừa thêm khỏi hóa đơn đã thu).
                        else if (dto.ExpectedLockVersion.HasValue && dto.ExpectedLockVersion.Value != order.LockVersion)
                            staleErr = StaleCartBeforePayMessage;
                        if (staleErr != null)
                        {
                            SaleOrderDto staleMapped;
                            try { staleMapped = await MapOrderAsync(storeId, order, freshRows, dto.DeviceId, dto.DeviceName); }
                            catch { staleMapped = MapOrder(order, freshRows, viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
                            if (mergedKeys > 0) staleMapped = staleMapped with { MergedRemoteLines = mergedKeys };
                            return Conflict(AppResponse<SaleOrderDto>.Create(false, staleMapped, [staleErr]));
                        }
                    }
                    PosDraftLockHelper.StampDeviceIfMissing(order, actor);
                }

                var priorComplete = SnapshotPricing(order);
                dbContext.PosSaleOrderLines.RemoveRange(order.Lines);

                await using var tx = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
                try
                {
                    // Nhận đơn nguyên tử: chỉ MỘT yêu cầu chuyển được Draft → hoàn tất. Yêu cầu đến sau
                    // (máy khác, webhook Tingee, bấm lại) thấy 0 dòng → thử lại → trả đơn đã hoàn tất,
                    // không trừ kho / ghi phiếu thu lần hai. Hàng đang bị giao dịch khác khóa → lỗi
                    // serialization → thử lại như cũ.
                    var claimed = await dbContext.PosSaleOrders
                        .Where(o => o.Id == order.Id && o.StoreId == storeId
                            && o.Status == PosSaleOrderStatus.Draft && o.Deleted == null)
                        .ExecuteUpdateAsync(s => s.SetProperty(x => x.UpdatedAt, DateTime.UtcNow));
                    if (claimed == 0)
                    {
                        await tx.RollbackAsync();
                        savedComplete = false;
                        continue;
                    }
                    // Đơn bị ghi xong giữa lúc nạp và lúc nhận đơn (khách gọi thêm qua QR, báo bếp, thao tác bàn)
                    // → bản dòng đang cầm đã cũ: xóa-tạo lại theo nó sẽ để sót món vừa thêm trên hóa đơn mà
                    // không vào tổng tiền, không trừ kho. Nạp lại rồi kiểm tra như lần đầu.
                    if (offlineNo == null)
                    {
                        var claimedOrderId = order.Id;
                        var liveLockVersion = await dbContext.PosSaleOrders.AsNoTracking()
                            .Where(o => o.Id == claimedOrderId)
                            .Select(o => o.LockVersion)
                            .FirstAsync();
                        if (liveLockVersion != loadedLockVersion)
                        {
                            await tx.RollbackAsync();
                            savedComplete = false;
                            continue;
                        }
                    }
                    var (_, builtLines, errComplete) =
                        await BuildSaleAsync(storeId, order, createDto, complete: true,
                            allowManualPriceOverride: await CanEditSellPriceAsync(),
                            allowManualDiscount: await CanGiveSellDiscountAsync(),
                            prior: priorComplete);
                    if (PricingDenied(errComplete) is { } pricingDeniedComplete)
                    {
                        await tx.RollbackAsync();
                        return pricingDeniedComplete;
                    }
                    if (errComplete != null)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<SaleOrderDto>.Fail(errComplete));
                    }
                    if (builtLines == null)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<SaleOrderDto>.Fail("Không cập nhật được đơn"));
                    }
                    // Thu ít hơn phiếu tạm tính đã đưa khách → cần quản lý duyệt (khi cửa hàng bật).
                    if (offlineNo == null
                        && await PosAfterBillApproval.DenyPaymentBelowBillAsync(
                            dbContext, HttpContext, storeId, order, CurrentUserRole) is { } needApproval)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<SaleOrderDto>.Fail(needApproval));
                    }
                    KeepLineCreators(order.Lines, builtLines);
                    KeepKitchenSentAt(order.Lines, builtLines);
                    // Đọc lại trong transaction: bếp có thể vừa bấm «Làm xong» sau lúc nạp đơn. Bấm sau mốc này thì xóa dòng
                    // gặp tranh chấp → thử lại từ đầu.
                    if (order.Lines.Any(l => l.KitchenSentQty > 0))
                        KeepKitchenProgress(await dbContext.PosSaleOrderLines.AsNoTracking()
                            .Where(l => l.SaleOrderId == order.Id && l.Deleted == null).ToListAsync(), builtLines);
                    PosKitchenKdsHelper.OnOrderPaid(order, builtLines, offlineSync: offlineNo != null);
                    dbContext.PosSaleOrderLines.AddRange(builtLines);
                    await SaveSaleChangesWithUniqueRetriesAsync(order, storeId);
                    // Dọn bàn (đóng phiên, xóa nháp sót) CÙNG transaction: trước đây chạy sau commit,
                    // lỗi một lần → đơn đã TT nhưng bàn kẹt nháp còn món, bấm lại rơi vào nhánh
                    // «đã hoàn tất» nên không dọn nữa.
                    if (order.Status == PosSaleOrderStatus.Completed)
                        await CloseResourceSessionForCompletedOrderAsync(storeId, order);
                    await tx.CommitAsync();
                    // Đã lưu xong: nhả hàng chờ cho máy khác trước khi gửi hóa đơn điện tử / thông báo / dựng dữ liệu trả về.
                    ZKTecoADMS.Api.Services.StoreWriteQueue.ReleaseCurrent();
                    linesComplete = builtLines;
                    savedComplete = true;
                }
                catch (Exception ex) when (outerAttempt < 4 && IsSerializationFailure(ex))
                {
                    await tx.RollbackAsync();
                    savedComplete = false;
                }
                catch (DbUpdateException ex) when (outerAttempt < 4
                    && (IsUniqueCashCodeConflict(ex) || IsUniqueOrderNoConflict(ex)))
                {
                    // Trùng số hóa đơn / mã phiếu thu vì quầy khác vừa lưu cùng số. Cấp lại số ngay trong giao dịch này
                    // (RepeatableRead) luôn ra đúng số cũ vì không thấy đơn vừa lưu → làm lại cả giao dịch để đọc số mới.
                    // Trước đây thu ngân nhận «lỗi hệ thống» / «bấm lại».
                    await tx.RollbackAsync();
                    savedComplete = false;
                }
                catch (DbUpdateException ex) when (IsUniqueCashCodeConflict(ex) || IsUniqueOrderNoConflict(ex))
                {
                    await tx.RollbackAsync();
                    SaleOrderDto conflictMapped;
                    try
                    {
                        conflictMapped = await MapOrderAsync(
                            storeId, order, order.Lines?.ToList() ?? [], dto.DeviceId, dto.DeviceName);
                    }
                    catch
                    {
                        conflictMapped = MapOrder(order, order.Lines?.ToList() ?? [],
                            viewerUserId: CurrentUserId,
                            viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName);
                    }
                    return Conflict(AppResponse<SaleOrderDto>.Create(
                        false, conflictMapped,
                        ["Trùng mã đơn/phiếu thu do xử lý đồng thời — vui lòng bấm thanh toán lại"]));
                }
                catch (InvalidOperationException ex) when (!IsSerializationFailure(ex))
                {
                    // Lỗi nghiệp vụ kho khi trừ tồn (lô/HSD vừa đổi, thiếu lô…) → báo rõ, không 500.
                    await tx.RollbackAsync();
                    return BadRequest(AppResponse<SaleOrderDto>.Fail(ex.Message));
                }
                catch
                {
                    await tx.RollbackAsync();
                    throw;
                }
            }

            if (!savedComplete || linesComplete == null)
            {
                return Conflict(AppResponse<SaleOrderDto>.Fail(
                    "Xung đột dữ liệu khi thanh toán — vui lòng bấm thanh toán lại"));
            }

            SaleOrderDto mappedComplete;
            try
            {
                mappedComplete = await MapOrderAsync(
                    storeId, order, linesComplete, dto.DeviceId, dto.DeviceName);
            }
            catch
            {
                order.Lines = linesComplete;
                mappedComplete = MapOrder(order, linesComplete, viewerUserId: CurrentUserId,
                    viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName);
            }

            if (order.Status == PosSaleOrderStatus.Completed)
            {
                await TryApplyEInvoiceAfterCompleteAsync(order, dto.IssueEInvoice, dto.EInvoiceBuyer);
                try
                {
                    mappedComplete = await MapOrderAsync(
                        storeId, order, linesComplete, dto.DeviceId, dto.DeviceName);
                }
                catch
                {
                    order.Lines = linesComplete;
                    mappedComplete = MapOrder(order, linesComplete, viewerUserId: CurrentUserId,
                        viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName);
                }
                await FlushPendingLowStockAsync(storeId);
                try
                {
                    await PosNotificationHelper.NotifySaleCompletedAsync(
                        notificationService, dbContext, storeId, order.Id, order.OrderNo,
                        order.Total, order.SoldBy, CurrentUserId);
                }
                catch { }
                try { await RecreateInvoiceSlotIfNeededAsync(storeId, slotBeforeComplete); }
                catch { }
                NotifyFloorChanged(storeId, "saleCompleted",
                    orderId: order.Id, resourceId: order.ServiceResourceId);
            }
            return Ok(AppResponse<SaleOrderDto>.Success(mappedComplete));
        }

        // Đọc KitchenSentQty mới từ DB (AsNoTracking) — tránh race với kitchen-send
        // khi tracked order.Lines còn stale (kitchen=0) rồi RemoveRange ghi đè.
        // Key gồm topping + ghi chú để không gộp nhầm dòng cùng SP.
        var priorRows = await dbContext.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
            .Select(l => new
            {
                l.Id,
                l.ProductId,
                l.VariantId,
                l.KitchenSentQty,
                l.KitchenSentAt,
                l.KitchenRound,
                l.KitchenDoneQty,
                l.KitchenCookedQty,
                l.KitchenPrepStatus,
                l.KitchenDoneAt,
                l.ToppingsJson,
                l.LineNote,
                l.KitchenSentContent,
                l.KitchenAddOnNote,
                l.CreatedBy,
            })
            .ToListAsync();
        var priorKitchen = priorRows
            .GroupBy(l => PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent))
            .ToDictionary(
                g => g.Key,
                g => (
                    Sent: g.Sum(x => x.KitchenSentQty),
                    At: g.Max(x => x.KitchenSentAt)));
        var priorDraft = SnapshotPricing(order);
        dbContext.PosSaleOrderLines.RemoveRange(order.Lines);

        var (_, lines, err) = await BuildSaleAsync(
            storeId, order, createDto, dto.Complete,
            allowManualPriceOverride: await CanEditSellPriceAsync(),
            allowManualDiscount: await CanGiveSellDiscountAsync(),
            prior: priorDraft);
        if (PricingDenied(err) is { } pricingDenied) return pricingDenied;
        if (err != null) return BadRequest(AppResponse<SaleOrderDto>.Fail(err));
        if (lines == null)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Không cập nhật được đơn"));

        // Dòng đã báo mà vừa đổi topping / ghi chú ghép theo nội dung lúc báo, để giữ số đã báo, số đã xong và Id
        // dòng. App cũ không gửi mốc → lấy theo dòng cùng nội dung hiện tại trên server.
        var priorContent = priorRows
            .Where(r => r.KitchenSentContent != null)
            .GroupBy(r => KitchenMergeKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote))
            .ToDictionary(g => g.Key, g => g.First().KitchenSentContent);
        foreach (var line in lines)
        {
            // Chỉ dòng máy báo là đã gửi bếp: dòng mới gọi trùng nội dung phải ở lại «chưa báo».
            if (line.KitchenSentQty > 0)
                line.KitchenSentContent ??= priorContent.GetValueOrDefault(KitchenMergeKey(line));
        }
        // Xét dòng có mốc trước: dòng mới gọi trùng nội dung cũ không được lấy mất phần đã báo.
        var carryOrder = lines.OrderByDescending(l => l.KitchenSentContent != null).ToList();

        // Ghép KitchenSentQty: max(client, prior lúc đầu, live DB ngay trước ghi).
        // Live đọc lại để không bị race với kitchen-send (autosave xóa dòng đang gửi bếp).
        var dtoKitchenByKey = dto.Lines
            .GroupBy(l => PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent))
            .ToDictionary(g => g.Key, g => g.Sum(x => x.KitchenSentQty ?? 0));
        var remainingPrior = priorKitchen.ToDictionary(kv => kv.Key, kv => kv.Value.Sent);
        var remainingAt = priorKitchen.ToDictionary(kv => kv.Key, kv => kv.Value.At);
        var remainingDto = dtoKitchenByKey.ToDictionary(kv => kv.Key, kv => kv.Value);
        var serverOwnedKitchenKeys = new HashSet<string>();
        // Máy không báo bếp thêm món nào so với lúc đồng bộ (giỏ ≤ nền) → theo số trên máy chủ. Trước đây luôn
        // lấy max(giỏ, máy chủ): phiếu bếp server tự gửi không in được đã trả món về «chưa báo bếp», máy cầm
        // giỏ cũ lưu lại → món lại thành «đã báo», bếp không bao giờ nhận.
        if (dto.BaseLines != null && dto.BaseLines.Any(b => b.KitchenSentQty.HasValue))
        {
            var baseKitchen = dto.BaseLines
                .GroupBy(b => PosKitchenContent.CarryKey(b.ProductId, b.VariantId, b.ToppingsJson, b.LineNote, b.KitchenSentContent))
                .ToDictionary(g => g.Key, g => g.Sum(x => x.KitchenSentQty ?? 0));
            foreach (var key in remainingDto.Keys.ToList())
            {
                if (remainingDto[key] <= baseKitchen.GetValueOrDefault(key))
                {
                    remainingDto[key] = 0;
                    serverOwnedKitchenKeys.Add(key);
                }
            }
        }

        var liveRows = await dbContext.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
            .Select(l => new
            {
                l.ProductId,
                l.VariantId,
                l.KitchenSentQty,
                l.KitchenSentAt,
                l.KitchenRound,
                l.KitchenDoneQty,
                l.KitchenCookedQty,
                l.KitchenPrepStatus,
                l.KitchenDoneAt,
                l.ToppingsJson,
                l.LineNote,
                l.KitchenSentContent,
                l.KitchenAddOnNote,
            })
            .ToListAsync();
        var liveKitchen = liveRows
            .GroupBy(l => PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent))
            .ToDictionary(
                g => g.Key,
                g => (
                    Sent: g.Sum(x => x.KitchenSentQty),
                    At: g.Max(x => x.KitchenSentAt)));
        foreach (var kv in liveKitchen)
        {
            if (!remainingPrior.ContainsKey(kv.Key) || remainingPrior[kv.Key] < kv.Value.Sent)
                remainingPrior[kv.Key] = kv.Value.Sent;
            if (kv.Value.At.HasValue &&
                (!remainingAt.TryGetValue(kv.Key, out var at) || at == null || kv.Value.At > at))
                remainingAt[kv.Key] = kv.Value.At;
        }

        foreach (var line in carryOrder)
        {
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (serverOwnedKitchenKeys.Contains(key))
            {
                // Dòng dựng từ giỏ mang số «đã báo» của máy — bỏ, lấy theo máy chủ ngay dưới.
                line.KitchenSentQty = 0;
                line.KitchenSentAt = null;
            }
            remainingDto.TryGetValue(key, out var fromClient);
            remainingPrior.TryGetValue(key, out var fromPrior);
            var take = Math.Max(fromClient, fromPrior);
            take = Math.Min(take, line.Qty);
            if (take <= 0) continue;
            line.KitchenSentQty = take;
            if (remainingAt.TryGetValue(key, out var at) && at.HasValue)
                line.KitchenSentAt = at;
            else
                line.KitchenSentAt = DateTime.UtcNow;
            remainingDto[key] = Math.Max(0, fromClient - take);
            remainingPrior[key] = Math.Max(0, fromPrior - take);
        }

        // Bảo vệ lần cuối: kitchen-send có thể vừa ghi KitchenSentQty lên dòng cũ
        // ngay trước khi ta SaveChanges xóa chúng — đọc lại DB và lấy max.
        var finalLiveRows = await dbContext.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
            .Select(l => new
            {
                l.ProductId,
                l.VariantId,
                l.KitchenSentQty,
                l.KitchenSentAt,
                l.KitchenRound,
                l.KitchenDoneQty,
                l.KitchenCookedQty,
                l.KitchenPrepStatus,
                l.KitchenDoneAt,
                l.ToppingsJson,
                l.LineNote,
                l.KitchenSentContent,
                l.KitchenAddOnNote,
            })
            .ToListAsync();
        var finalLive = finalLiveRows
            .GroupBy(l => PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent))
            .ToDictionary(
                g => g.Key,
                g => (
                    Sent: g.Sum(x => x.KitchenSentQty),
                    At: g.Max(x => x.KitchenSentAt)));
        // live.Sent là TỔNG của cả nhóm (cùng SP + topping + ghi chú). Phải chia
        // phần còn thiếu cho từng dòng, không gán tổng cho mọi dòng: 1 SP tách 2
        // dòng (1 đã báo, 1 mới) sẽ bị đánh dấu cả hai đã báo → báo bếp trả
        // alreadyAllSent, món mới không ra phiếu.
        var finalShortfall = new Dictionary<string, decimal>();
        foreach (var kv in finalLive)
        {
            finalShortfall[kv.Key] = kv.Value.Sent;
        }
        foreach (var line in carryOrder)
        {
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (finalShortfall.TryGetValue(key, out var rest))
                finalShortfall[key] = rest - line.KitchenSentQty;
        }
        foreach (var line in carryOrder)
        {
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (!finalShortfall.TryGetValue(key, out var rest) || rest <= 0) continue;
            var room = line.Qty - line.KitchenSentQty;
            if (room <= 0) continue;
            var add = Math.Min(rest, room);
            line.KitchenSentQty += add;
            if (finalLive.TryGetValue(key, out var live) && live.At.HasValue)
                line.KitchenSentAt = live.At;
            finalShortfall[key] = rest - add;
        }

        // Phiên order theo máy chủ (máy chủ gán lúc báo bếp). Máy cầm giỏ cũ lưu đè trước đây đưa mọi dòng về
        // phiên 0; giờ dòng đã báo lấy phiên của dòng cùng nội dung trên DB, giờ báo theo đúng phiên đó (không lấy
        // giờ mới nhất của cả nhóm). Chỉ khi DB chưa có phiên (báo offline vừa đồng bộ) mới theo số máy gửi.
        var roundPool = priorRows.Select(r => (r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent, r.KitchenRound, r.KitchenSentAt, r.KitchenSentQty))
            .Concat(finalLiveRows.Select(r => (r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent, r.KitchenRound, r.KitchenSentAt, r.KitchenSentQty)))
            .Where(r => r.KitchenRound > 0 && r.KitchenSentQty > 0)
            .GroupBy(r => PosKitchenContent.CarryKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent))
            .ToDictionary(
                g => g.Key,
                g => g.GroupBy(r => r.KitchenRound)
                    .Select(rg => (Round: rg.Key, At: rg.Max(x => x.KitchenSentAt)))
                    .OrderBy(x => x.Round)
                    .ToList());
        foreach (var line in carryOrder.OrderBy(l => l.KitchenRound <= 0).ThenBy(l => l.KitchenRound))
        {
            if (line.KitchenSentQty <= 0)
            {
                line.KitchenRound = 0;
                continue;
            }
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (!roundPool.TryGetValue(key, out var pool) || pool.Count == 0) continue;
            var pick = pool.FindIndex(x => x.Round == line.KitchenRound);
            if (pick < 0) pick = 0;
            line.KitchenRound = pool[pick].Round;
            if (pool[pick].At.HasValue) line.KitchenSentAt = pool[pick].At;
            pool.RemoveAt(pick);
        }

        // Giữ trạng thái KDS khi autosave rebuild dòng — POS giỏ không gửi done/prep.
        var kds = new Dictionary<string, PosKitchenKdsHelper.KdsProgress>();
        void AccKds(string key, IEnumerable<PosKitchenKdsHelper.KdsRow> rows)
        {
            var read = new PosKitchenKdsHelper.KdsProgress(rows);
            kds[key] = kds.TryGetValue(key, out var cur) ? cur.Merge(read) : read;
        }
        foreach (var g in priorRows.GroupBy(r =>
            PosKitchenContent.CarryKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent)))
            AccKds(g.Key, g.Select(x => new PosKitchenKdsHelper.KdsRow(
                x.KitchenSentQty, x.KitchenDoneQty, x.KitchenCookedQty, x.KitchenPrepStatus, x.KitchenDoneAt)));
        foreach (var g in liveRows.GroupBy(r =>
            PosKitchenContent.CarryKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent)))
            AccKds(g.Key, g.Select(x => new PosKitchenKdsHelper.KdsRow(
                x.KitchenSentQty, x.KitchenDoneQty, x.KitchenCookedQty, x.KitchenPrepStatus, x.KitchenDoneAt)));
        foreach (var g in finalLiveRows.GroupBy(r =>
            PosKitchenContent.CarryKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent)))
            AccKds(g.Key, g.Select(x => new PosKitchenKdsHelper.KdsRow(
                x.KitchenSentQty, x.KitchenDoneQty, x.KitchenCookedQty, x.KitchenPrepStatus, x.KitchenDoneAt)));
        foreach (var line in carryOrder)
        {
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            (kds.GetValueOrDefault(key) ?? new PosKitchenKdsHelper.KdsProgress([])).ApplyTo(line);
        }

        // Giữ Id dòng cũ — autosave chọn món không được tạo Guid mới (KDS sẽ đọc lại cả bàn).
        // Trước đây dòng dựng lại lấy CreatedBy = người vừa lưu → «món xong» báo nhầm người gọi món; giờ giữ người
        // tạo dòng cũ cùng với Id.
        var priorIdQ = priorRows
            .GroupBy(l => PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent))
            .ToDictionary(g => g.Key, g => new Queue<(Guid Id, string? CreatedBy)>(g.Select(x => (x.Id, x.CreatedBy))));
        foreach (var line in carryOrder)
        {
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (priorIdQ.TryGetValue(key, out var q) && q.Count > 0)
            {
                var prior = q.Dequeue();
                line.Id = prior.Id;
                if (!string.IsNullOrWhiteSpace(prior.CreatedBy)) line.CreatedBy = prior.CreatedBy;
            }
        }

        var addOnNotes = finalLiveRows
            .Where(r => r.KitchenAddOnNote != null)
            .GroupBy(r => PosKitchenContent.CarryKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent))
            .ToDictionary(g => g.Key, g => g.First().KitchenAddOnNote);
        foreach (var line in lines)
        {
            line.KitchenAddOnNote = addOnNotes.GetValueOrDefault(
                PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent));
            PosKitchenContent.Settle(line);
        }

        if (order.Status == PosSaleOrderStatus.Completed)
            PosKitchenKdsHelper.OnOrderPaid(order, lines, offlineSync: offlineNo != null);

        if (order.Status == PosSaleOrderStatus.Draft)
        {
            var liveErr = await EnsureLiveLockStillHeldAsync(order, actor, dto.ExpectedLockVersion);
            if (liveErr != null)
            {
                dbContext.ChangeTracker.Clear();
                var fresh = await dbContext.PosSaleOrders.AsNoTracking()
                    .Include(o => o.Lines)
                    .FirstAsync(o => o.Id == id);
                SaleOrderDto conflictMapped;
                try { conflictMapped = await MapOrderAsync(storeId, fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], dto.DeviceId, dto.DeviceName); }
                catch { conflictMapped = MapOrder(fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
                return Conflict(AppResponse<SaleOrderDto>.Create(false, conflictMapped, [liveErr]));
            }
            // Đồng bộ LockVersion từ DB trước khi bump (tránh ghi đè khóa máy vừa cướp).
            PosDraftLockHelper.BumpAfterSuccessfulSave(order, actor, lines.Count);

            // Bắt đầu đếm giờ sử dụng bàn từ lúc chọn món đầu tiên (không từ lúc mở bàn trống).
            if (lines.Count > 0 && order.ResourceSessionId.HasValue && liveRows.Count <= 0)
            {
                var nowFirst = DateTime.UtcNow;
                order.ServiceStartedAt = nowFirst;
                var sess = await dbContext.PosResourceSessions.AsTracking()
                    .FirstOrDefaultAsync(s => s.Id == order.ResourceSessionId.Value
                        && s.StoreId == storeId && s.Deleted == null);
                if (sess != null)
                {
                    sess.StartedAt = nowFirst;
                    sess.AccumulatedPauseMinutes = 0;
                    sess.PauseLogJson = null;
                    sess.UpdatedAt = nowFirst;
                    sess.UpdatedBy = CurrentUserEmail;
                }
            }
        }

        dbContext.PosSaleOrderLines.AddRange(lines);
        if (order.Status == PosSaleOrderStatus.Draft)
        {
            var reconcileErr = await ReconcileLockFieldsBeforeSaveAsync(order, actor);
            if (reconcileErr != null)
            {
                dbContext.ChangeTracker.Clear();
                var fresh = await dbContext.PosSaleOrders.AsNoTracking()
                    .Include(o => o.Lines)
                    .FirstAsync(o => o.Id == id);
                SaleOrderDto conflictMapped;
                try { conflictMapped = await MapOrderAsync(storeId, fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], dto.DeviceId, dto.DeviceName); }
                catch { conflictMapped = MapOrder(fresh, fresh.Lines?.Where(l => l.Deleted == null).ToList() ?? [], viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName); }
                return Conflict(AppResponse<SaleOrderDto>.Create(false, conflictMapped, [reconcileErr]));
            }
        }
        var retryDraftSave = false;
        await using (var txDraft = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead))
        {
            try
            {
                // Thao tác bàn (tách bill / chuyển / tách / gộp bàn, báo bếp…) vừa xong giữa lúc nạp đơn và lúc
                // ghi → không ghi đè: xóa-tạo lại dòng theo bản nạp cũ sẽ xóa luôn dòng vừa chuyển sang đơn khác.
                if (offlineNo == null && await DraftChangedSinceLoadAsync(order.Id, loadedLockVersion))
                {
                    await txDraft.RollbackAsync();
                    return Conflict(AppResponse<SaleOrderDto>.Fail("Đơn đang được máy khác lưu — thử lại"));
                }
                // Màn bếp bấm «Xong» / «Gọi lại» sau lần đọc finalLiveRows: trước đây ghi lại số xong / trạng thái bếp
                // đọc ngoài transaction (cũ) đè lên → giờ đọc lại trong transaction, nhóm món nào đổi thì lấy theo DB.
                if (order.Status == PosSaleOrderStatus.Draft)
                    await KeepFreshKdsStateAsync(order.Id, carryOrder);
                for (var attempt = 0; ; attempt++)
                {
                    try
                    {
                        await dbContext.SaveChangesAsync();
                        break;
                    }
                    catch (DbUpdateException ex) when (attempt < 5 &&
                        ex.InnerException?.Message.Contains("IX_CashTransactions_StoreId_TransactionCode") == true)
                    {
                        await PosFinanceSyncHelper.RegenerateDuplicateCodesAsync(dbContext, storeId);
                    }
                }
                await txDraft.CommitAsync();
                ZKTecoADMS.Api.Services.StoreWriteQueue.ReleaseCurrent();
            }
            catch (Exception ex) when (IsSerializationFailure(ex))
            {
                await txDraft.RollbackAsync();
                // Xung đột CHỈ ở dòng hàng hóa (giữ chỗ tồn): bàn khác vừa lưu cùng món (2 bàn cùng gọi bia) — không
                // phải ai sửa đơn này. Trước đây trả 409 «máy khác đang lưu» → máy bán báo lỗi, tự lưu lại liên tục.
                // Làm lại cả lần lưu với tồn mới (tối đa 2 lần).
                if (draftStockRetry < 2 && IsStockRowConcurrencyOnly(ex))
                {
                    draftStockRetry++;
                    retryDraftSave = true;
                }
                else
                    return Conflict(AppResponse<SaleOrderDto>.Fail(
                        "Đơn đang được máy khác lưu — thử lại"));
            }
        }
        if (retryDraftSave)
        {
            dbContext.ChangeTracker.Clear();
            pendingLowStock = null;
            await Task.Delay(Random.Shared.Next(20, 80));
            return await UpdateSale(id, originalDto);
        }

        SaleOrderDto mapped;
        try
        {
            mapped = await MapOrderAsync(storeId, order, lines, dto.DeviceId, dto.DeviceName);
        }
        catch
        {
            order.Lines = lines;
            mapped = MapOrder(order, lines, viewerUserId: CurrentUserId, viewerDeviceId: dto.DeviceId, viewerDeviceName: dto.DeviceName);
        }

        if (order.ServiceResourceId.HasValue)
        {
            NotifyFloorChanged(storeId, "draftSaved",
                orderId: order.Id, resourceId: order.ServiceResourceId);
        }
        else if (order.InvoiceSlot.HasValue && SlotEventThrottle.Allow(order.Id))
        {
            // HĐ quầy (dùng chung giữa các máy): máy khác cập nhật ngay thay vì đợi vòng hỏi 10s.
            NotifyFloorChanged(storeId, "slotSaved", orderId: order.Id);
        }
        return Ok(AppResponse<SaleOrderDto>.Success(mapped with { MergedRemoteLines = mergedRemote }));
    }

    /// <summary>
    /// Đơn offline của một bàn gửi lên khi đơn bàn đó đã được hoàn tất ở nơi khác (máy khác thanh toán, chuyển khoản
    /// tự hoàn tất). Không tạo đơn thứ hai, không cộng doanh thu. Gắn số hóa đơn offline vào đơn để tra được tờ hóa
    /// đơn khách cầm, và báo quản lý kiểm tra có thu tiền hai lần không. Trước đây số offline bị bỏ, không ai biết.
    /// Không báo khi đó là chính lần thanh toán của thu ngân này vừa mất phản hồi (cùng người, cùng số tiền, sát giờ).
    /// </summary>
    async Task NoteOfflineSaleOnCompletedOrderAsync(
        Guid storeId, PosSaleOrder order, string offlineNo, UpdateSaleDto dto)
    {
        try
        {
            var stamp = new PosSaleOrder();
            PosOfflineSaleRules.Stamp(stamp, offlineNo, dto.OfflineAt, dto.OfflineDeviceKey);
            var orderId = order.Id;
            if (order.OfflineNo == null)
            {
                try
                {
                    await dbContext.PosSaleOrders
                        .Where(o => o.Id == orderId && o.StoreId == storeId && o.OfflineNo == null)
                        .ExecuteUpdateAsync(s => s
                            .SetProperty(x => x.OfflineNo, stamp.OfflineNo)
                            .SetProperty(x => x.OfflineAt, stamp.OfflineAt)
                            .SetProperty(x => x.OfflineDeviceKey, stamp.OfflineDeviceKey));
                }
                catch (DbUpdateException) { /* số offline này đã gắn cho đơn khác */ }
                catch (Npgsql.PostgresException) { /* như trên (trùng chỉ mục duy nhất) */ }
            }

            var offlineAt = stamp.OfflineAt ?? DateTime.UtcNow;
            var paidAt = order.SaleDate ?? order.UpdatedAt ?? order.CreatedAt;
            var sameCashier = string.Equals(order.UpdatedBy ?? order.SoldBy, CurrentUserEmail,
                StringComparison.OrdinalIgnoreCase);
            var sameMoney = Math.Abs(order.PaidAmount - dto.PaidAmount) < 1m;
            var closeInTime = Math.Abs((paidAt - offlineAt).TotalMinutes) <= 5;
            if (sameCashier && sameMoney && closeInTime) return;

            var table = order.ServiceResourceId is Guid rid
                ? await dbContext.PosServiceResources.AsNoTracking()
                    .Where(r => r.Id == rid).Select(r => r.Name).FirstOrDefaultAsync()
                : null;
            var place = string.IsNullOrWhiteSpace(table) ? $"Đơn {order.OrderNo}" : table!.Trim();
            var otherOffline = order.OfflineNo != null ? $" (hóa đơn offline {order.OfflineNo})" : "";
            var message =
                $"Đơn {order.OrderNo}{otherOffline} đã ghi thu {PosNotificationHelper.Vnd(order.PaidAmount)} ({order.PaymentMethod}). "
                + $"Máy bán lúc mất mạng cũng đã thu {PosNotificationHelper.Vnd(dto.PaidAmount)} ({dto.PaymentMethod}) "
                + $"và in hóa đơn {offlineNo}. Kiểm tra có thu tiền hai lần không.";
            await PosNotificationHelper.NotifyOfflineDoublePaymentAsync(
                notificationService, dbContext, storeId, order.Id, $"{place} được thanh toán ở hai nơi", message);
        }
        catch
        {
            // Ghi chú / thông báo lỗi không được làm hỏng việc đồng bộ đơn offline.
        }
    }

    /// <summary>Khóa hàng đơn (trong transaction đang mở) rồi so phiên bản với lúc nạp.</summary>
    async Task<bool> DraftChangedSinceLoadAsync(Guid orderId, int loadedLockVersion)
    {
        if (!PosFloorOpGuard.IsPostgres(dbContext)) return false;
        await PosFloorOpGuard.LockOrderRowsAsync(dbContext, [orderId]);
        var live = await dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.Id == orderId)
            .Select(o => new { o.LockVersion, o.Status, o.Deleted })
            .FirstOrDefaultAsync();
        return live == null || live.Deleted != null || live.Status != PosSaleOrderStatus.Draft
            || live.LockVersion != loadedLockVersion;
    }

    /// <summary>
    /// Gọi TRONG transaction lưu đơn tạm (sau khi khóa đơn): số xong / trạng thái bếp của dòng dựng lại lấy theo DB
    /// lúc này — màn bếp là nơi duy nhất ghi hai cột đó, giỏ máy bán không gửi. Trước đây lấy max các lần đọc ngoài
    /// transaction → «Xong» / «Gọi lại» bấm sát lúc tự lưu bị ghi đè bằng bản cũ. Màn bếp ghi sau mốc này thì lần lưu
    /// gặp lỗi tranh chấp (RepeatableRead) → 409, không ghi đè.
    /// </summary>
    async Task KeepFreshKdsStateAsync(Guid orderId, IReadOnlyList<PosSaleOrderLine> carryOrder)
    {
        var fresh = (await dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.SaleOrderId == orderId && l.Deleted == null)
                .Select(l => new
                {
                    l.ProductId,
                    l.VariantId,
                    l.ToppingsJson,
                    l.LineNote,
                    l.KitchenSentContent,
                    l.KitchenSentQty,
                    l.KitchenDoneQty,
                    l.KitchenCookedQty,
                    l.KitchenPrepStatus,
                    l.KitchenDoneAt,
                })
                .ToListAsync())
            .GroupBy(r => PosKitchenContent.CarryKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.KitchenSentContent))
            .ToDictionary(g => g.Key, g => new PosKitchenKdsHelper.KdsProgress(g.Select(x => new PosKitchenKdsHelper.KdsRow(
                x.KitchenSentQty, x.KitchenDoneQty, x.KitchenCookedQty, x.KitchenPrepStatus, x.KitchenDoneAt))));
        foreach (var line in carryOrder)
        {
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (!fresh.TryGetValue(key, out var cur)) continue; // nhóm món mới / vừa đổi nội dung → giữ như đã tính
            cur.ApplyTo(line);
        }
    }

    /// <summary>
    /// Dòng dựng lại lúc thanh toán giữ người tạo dòng cũ (ghép theo nội dung món). Trước đây CreatedBy = người thanh
    /// toán → màn bếp bấm «Xong» báo nhầm người gọi món.
    /// </summary>
    /// <summary>
    /// Tên món đầu tiên là thẻ tập / gói buổi — kể cả combo có thành phần là gói buổi (combo «10 buổi + nước»: máy chủ
    /// cấp gói qua thành phần, không khách thì bỏ qua im lặng → khách trả tiền mà không có thẻ). null = không có.
    /// </summary>
    async Task<string?> FirstSessionPackNameAsync(Guid storeId, IReadOnlyCollection<Guid> productIds)
    {
        if (productIds.Count == 0) return null;
        var own = await dbContext.PosProducts.AsNoTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.SessionPackCount > 0)
            .Select(p => p.Name).FirstOrDefaultAsync();
        if (own != null) return own;
        return await dbContext.PosProductComboLines.AsNoTracking()
            .Where(c => productIds.Contains(c.ComboProductId) && c.StoreId == storeId && c.Deleted == null
                        && c.ComponentProduct != null && c.ComponentProduct.SessionPackCount > 0
                        && c.ComboProduct != null)
            .Select(c => c.ComboProduct!.Name + " (gồm " + c.ComponentProduct!.Name + ")")
            .FirstOrDefaultAsync();
    }

    /// <summary>Tiền topping cho 1 đơn vị dòng (giá × SL từng topping trong ToppingsJson); JSON hỏng / giá âm = 0.</summary>
    internal static decimal ToppingExtraPerUnit(string? toppingsJson)
    {
        if (string.IsNullOrWhiteSpace(toppingsJson)) return 0;
        decimal sum = 0;
        try
        {
            using var doc = System.Text.Json.JsonDocument.Parse(toppingsJson);
            if (doc.RootElement.ValueKind != System.Text.Json.JsonValueKind.Array) return 0;
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                if (!(el.TryGetProperty("price", out var pEl) || el.TryGetProperty("Price", out pEl))
                    || !pEl.TryGetDecimal(out var unit) || unit < 0) continue;
                var qty = 1m;
                if ((el.TryGetProperty("qty", out var qEl) || el.TryGetProperty("Qty", out qEl))
                    && qEl.TryGetDecimal(out var q) && q > 0) qty = q;
                sum += unit * qty;
            }
        }
        catch { return 0; }
        return sum;
    }

    static void KeepLineCreators(IEnumerable<PosSaleOrderLine>? prior, IEnumerable<PosSaleOrderLine> built)
    {
        var q = (prior ?? [])
            .Where(l => l.Deleted == null && !string.IsNullOrWhiteSpace(l.CreatedBy))
            .GroupBy(l => PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent))
            .ToDictionary(g => g.Key, g => new Queue<string>(g.Select(x => x.CreatedBy!)));
        foreach (var line in built)
        {
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (q.TryGetValue(key, out var creators) && creators.Count > 0)
                line.CreatedBy = creators.Dequeue();
        }
    }

    /// <summary>
    /// Dòng dựng lại lúc thanh toán giữ số phần bếp đã làm xong / đã mang ra (ghép theo nội dung món). Trước đây đơn quầy
    /// bếp làm xong rồi khách mới trả tiền thì món quay lại hàng chờ của bếp như chưa làm; đơn bàn thì mất mốc «bếp xong».
    /// </summary>
    internal static void KeepKitchenProgress(IEnumerable<PosSaleOrderLine>? prior, IEnumerable<PosSaleOrderLine> built)
    {
        static string KeyOf(PosSaleOrderLine l) =>
            PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent);
        var sent = (prior ?? []).Where(l => l.Deleted == null && l.KitchenSentQty > 0).ToList();
        if (sent.Count == 0) return;
        var byCarry = sent.GroupBy(KeyOf).ToDictionary(g => g.Key,
            g => new PosKitchenKdsHelper.KdsProgress(g.Select(l => new PosKitchenKdsHelper.KdsRow(l))));
        // App cũ không gửi nội dung lúc báo → ghép theo SP + topping + ghi chú.
        var carryOf = sent.GroupBy(l => KitchenMergeKey(l)).ToDictionary(g => g.Key, g => KeyOf(g.First()));
        foreach (var line in built)
        {
            if (line.KitchenSentQty <= 0) continue;
            var progress = byCarry.GetValueOrDefault(KeyOf(line))
                ?? byCarry.GetValueOrDefault(carryOf.GetValueOrDefault(KitchenMergeKey(line)) ?? "");
            progress?.ApplyTo(line);
        }
    }

    /// <summary>
    /// Dòng dựng lại lúc thanh toán giữ mốc báo bếp cũ (ghép theo nội dung món). BuildSaleAsync gán KitchenSentAt =
    /// lúc dựng dòng → thanh toán thủ công ghi đè giờ báo bếp thật bằng giờ thu tiền (báo cáo thời gian chờ món sai).
    /// Phần báo thêm vượt số đã báo cũ vẫn lấy mốc mới.
    /// </summary>
    internal static void KeepKitchenSentAt(IEnumerable<PosSaleOrderLine>? prior, IEnumerable<PosSaleOrderLine> built)
    {
        var sent = (prior ?? [])
            .Where(l => l.Deleted == null && l.KitchenSentQty > 0 && l.KitchenSentAt != null)
            .ToList();
        if (sent.Count == 0) return;
        var byCarry = sent
            .GroupBy(l => PosKitchenContent.CarryKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.KitchenSentContent))
            .ToDictionary(g => g.Key, g => (Qty: g.Sum(x => x.KitchenSentQty), At: g.Max(x => x.KitchenSentAt)));
        // App cũ không gửi nội dung lúc báo → ghép theo SP + topping + ghi chú.
        var byContent = sent
            .GroupBy(l => KitchenMergeKey(l))
            .ToDictionary(g => g.Key, g => (Qty: g.Sum(x => x.KitchenSentQty), At: g.Max(x => x.KitchenSentAt)));
        foreach (var line in built)
        {
            if (line.KitchenSentQty <= 0) continue;
            var key = PosKitchenContent.CarryKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote, line.KitchenSentContent);
            if (!byCarry.TryGetValue(key, out var old) && !byContent.TryGetValue(KitchenMergeKey(line), out old))
                continue;
            // Không báo thêm so với trước → giữ đúng mốc cũ.
            if (line.KitchenSentQty <= old.Qty + 0.0001m)
                line.KitchenSentAt = old.At;
        }
    }

    /// <summary>
    /// Đơn tạm (ô hóa đơn) từng là đơn giao qua hãng rồi được thanh toán như đơn thường (không giao): xóa mã hãng /
    /// mã vận đơn / mốc vận chuyển cũ — trước đây còn nguyên nên đơn bán tại quầy hiện mã vận đơn Ahamove, lọt vào
    /// danh sách vận đơn. Vận đơn còn sống (đã tạo, đang lấy / giao, đang tạo) thì GIỮ: xóa là mất dấu chuyến hàng
    /// đang chạy với hãng — shop phải hủy vận đơn trước. Trả true khi đã xóa.
    /// </summary>
    internal static bool ClearStaleCarrierFields(PosSaleOrder order)
    {
        var hasCarrier = !string.IsNullOrWhiteSpace(order.DeliveryCarrierCode)
            || !string.IsNullOrWhiteSpace(order.DeliveryTrackingCode)
            || !string.IsNullOrWhiteSpace(order.DeliveryCarrierOrderId);
        if (!hasCarrier) return false;
        var hasShipment = !string.IsNullOrWhiteSpace(order.DeliveryTrackingCode)
            || !string.IsNullOrWhiteSpace(order.DeliveryCarrierOrderId)
            || order.DeliveryStatusCode == ZKTecoADMS.Api.Services.Shipping.ShipmentStatus.Creating;
        if (hasShipment && order.DeliveryStatusCode != ZKTecoADMS.Api.Services.Shipping.ShipmentStatus.Cancelled)
            return false;
        order.DeliveryCarrierCode = null;
        order.DeliveryTrackingCode = null;
        order.DeliveryCarrierOrderId = null;
        order.DeliveryLabelUrl = null;
        order.DeliveryStatusCode = null;
        order.DeliveryStatusAt = null;
        order.DeliveryShippedAt = null;
        order.DeliveryPickedAt = null;
        order.DeliveryCancelledAt = null;
        order.DeliveryFailCount = 0;
        order.DeliveryLastReason = null;
        order.DeliveryCarrierFee = null;
        order.DeliveryCodAmount = null;
        order.DeliveryFeePayer = null;
        order.DeliveryServiceName = null;
        return true;
    }

    internal static string KitchenMergeKey(PosSaleOrderLine line) =>
        KitchenMergeKey(line.ProductId, line.VariantId, line.ToppingsJson, line.LineNote);

    internal static string KitchenMergeKey(
        Guid productId, Guid? variantId, string? toppingsJson, string? lineNote)
    {
        var top = string.IsNullOrWhiteSpace(toppingsJson) ? "" : toppingsJson.Trim();
        var note = string.IsNullOrWhiteSpace(lineNote) ? "" : lineNote.Trim();
        return $"{productId}|{variantId}|{top}|{note}";
    }

    /// <summary>
    /// Đọc khóa mới nhất từ DB trước khi Save — chặn autosave máy cũ ghi đè sau khi máy khác đã Lấy quyền.
    /// </summary>
    async Task<string?> EnsureLiveLockStillHeldAsync(
        PosSaleOrder tracked,
        PosDraftLockHelper.LockActor actor,
        int? expectedLockVersion)
    {
        var live = await dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.Id == tracked.Id)
            .Select(o => new
            {
                o.Status,
                o.LockVersion,
                o.LockedByUserId,
                o.LockedByDeviceId,
                o.LockedByDeviceName,
                o.LockedByDisplayName,
                o.LockExpiresAt,
            })
            .FirstOrDefaultAsync();
        if (live == null)
            return "Không tìm thấy đơn hàng";

        var err = PosDraftLockHelper.EnsureHeldByLiveSnapshot(
            live.LockedByUserId,
            live.LockedByDeviceId,
            live.LockedByDisplayName,
            live.LockedByDeviceName,
            live.LockExpiresAt,
            live.Status,
            actor,
            live.LockVersion,
            expectedLockVersion);
        if (err != null)
            return err;

        // Đồng bộ version/lock fields trên entity tracked trước bump.
        tracked.LockVersion = live.LockVersion;
        tracked.LockedByUserId = live.LockedByUserId;
        tracked.LockedByDeviceId = live.LockedByDeviceId;
        tracked.LockedByDeviceName = live.LockedByDeviceName;
        tracked.LockedByDisplayName = live.LockedByDisplayName;
        tracked.LockExpiresAt = live.LockExpiresAt;
        return null;
    }

    /// <summary>
    /// Ngay trước SaveChanges: nếu unlock/cướp đã commit trên DB thì copy lock fields từ DB
    /// (không ghi đè «đã nhả» bằng LockedBy* trên tracked từ lúc đầu request).
    /// </summary>
    async Task<string?> ReconcileLockFieldsBeforeSaveAsync(
        PosSaleOrder tracked,
        PosDraftLockHelper.LockActor actor)
    {
        var live = await dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.Id == tracked.Id)
            .Select(o => new
            {
                o.Status,
                o.LockVersion,
                o.LockedByUserId,
                o.LockedByEmployeeId,
                o.LockedByDeviceId,
                o.LockedByDeviceName,
                o.LockedByDisplayName,
                o.LockedAt,
                o.LockExpiresAt,
            })
            .FirstOrDefaultAsync();
        if (live == null)
            return "Không tìm thấy đơn hàng";

        var probe = new PosSaleOrder
        {
            Status = live.Status,
            LockedByUserId = live.LockedByUserId,
            LockedByDeviceId = live.LockedByDeviceId,
            LockedByDisplayName = live.LockedByDisplayName,
            LockedByDeviceName = live.LockedByDeviceName,
            LockExpiresAt = live.LockExpiresAt,
            LockedAt = live.LockedAt,
            LockVersion = live.LockVersion,
        };

        if (PosDraftLockHelper.IsLockActive(probe) && !PosDraftLockHelper.IsHeldBy(probe, actor))
        {
            var who = string.IsNullOrWhiteSpace(live.LockedByDisplayName)
                ? "người khác"
                : live.LockedByDisplayName!;
            var device = string.IsNullOrWhiteSpace(live.LockedByDeviceName)
                ? ""
                : $" · {live.LockedByDeviceName}";
            return $"Đơn đang được mở bởi {who}{device}";
        }

        if (!PosDraftLockHelper.IsHeldBy(probe, actor))
        {
            // DB đã nhả / TTL — giữ nội dung save nhưng không gắn lại khóa.
            tracked.LockedByUserId = null;
            tracked.LockedByEmployeeId = null;
            tracked.LockedByDisplayName = null;
            tracked.LockedByDeviceId = null;
            tracked.LockedByDeviceName = null;
            tracked.LockedAt = null;
            tracked.LockExpiresAt = null;
            if (live.LockVersion > tracked.LockVersion)
                tracked.LockVersion = live.LockVersion;
        }

        return null;
    }

    [HttpPost("{id:guid}/complete")]
    [StoreWriteQueue]
    [RequireModulePermission("PosSell", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<SaleOrderDto>>> CompleteSale(
        Guid id, [FromBody] CompleteSaleDto? dto = null)
    {
        var denied = await DenyIfCannotCompleteSaleAsync(orderId: id);
        if (denied != null) return denied;

        var storeId = RequiredStoreId;
        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi đơn.
        var order = await dbContext.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
        // Idempotent: máy khác / double-tap đã hoàn thành → trả đơn hiện tại, không chạy lại thông báo / HĐĐT / dọn bàn.
        async Task<ActionResult<AppResponse<SaleOrderDto>>> DoneByOtherAsync(PosSaleOrder done)
        {
            SaleOrderDto already;
            try { already = await MapOrderAsync(storeId, done); }
            catch { already = MapOrder(done, done.Lines?.ToList() ?? [], viewerUserId: CurrentUserId); }
            return Ok(AppResponse<SaleOrderDto>.Success(already with { AlreadyCompleted = true }));
        }
        if (order.Status == PosSaleOrderStatus.Completed) return await DoneByOtherAsync(order);
        if (order.Status != PosSaleOrderStatus.Draft)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn không ở trạng thái tạm"));
        await PosSaleStockHelper.DropZeroQtyLinesAsync(dbContext, storeId, order);
        if (order.Lines.Count == 0)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn trống"));

        var actor = CurrentLockActor(dto?.DeviceId, dto?.DeviceName);
        var lockErr = PosDraftLockHelper.EnsureCanMutate(order, actor, dto?.ExpectedLockVersion);
        if (lockErr != null)
        {
            SaleOrderDto conflictMapped;
            try { conflictMapped = await MapOrderAsync(storeId, order); }
            catch { conflictMapped = MapOrder(order, order.Lines?.ToList() ?? [], viewerUserId: CurrentUserId); }
            return Conflict(AppResponse<SaleOrderDto>.Create(false, conflictMapped, [lockErr]));
        }
        if (await PosAfterBillApproval.DenyPaymentBelowBillAsync(dbContext, HttpContext, storeId, order, CurrentUserRole)
            is { } needApproval)
            return BadRequest(AppResponse<SaleOrderDto>.Fail(needApproval));

        var sellSettingsComplete = await dbContext.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);
        var allowNegComplete = sellSettingsComplete?.AllowNegativeStock == true;
        var loyaltyRatesComplete = PosCustomerFinanceHelper.ResolveRates(sellSettingsComplete);
        // Draft cũ chỉ có UnitName — resolve UnitId để quy đổi tồn đúng.
        await PosSaleStockHelper.EnsureLineUnitIdsAsync(dbContext, order.Lines);
        var lineInputs = order.Lines
            .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
            .ToList();
        // Validate cấu trúc sớm (ngoài tx); kiểm tra tồn thật sau khi nhả ReservedQty trong RR tx.
        var (_, earlyStockErr) = await PosSaleStockHelper.PrepareSaleStockAsync(
            dbContext, storeId, PosSaleStockHelper.ExpandStockInputsWithToppings(lineInputs),
            allowNegativeStock: true);
        if (earlyStockErr != null) return BadRequest(AppResponse<SaleOrderDto>.Fail(earlyStockErr));
        // Bỏ entity tracked từ prepare sớm — tránh OnHand cũ dính change tracker.
        dbContext.ChangeTracker.Clear();
        order = await dbContext.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
        // Máy kia thu tiền xong ngay giữa hai lần đọc: đơn đã xong, không phải lỗi.
        if (order.Status == PosSaleOrderStatus.Completed) return await DoneByOtherAsync(order);
        if (order.Status != PosSaleOrderStatus.Draft)
            return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn không ở trạng thái tạm"));
        await PosSaleStockHelper.DropZeroQtyLinesAsync(dbContext, storeId, order);
        // Đơn có dịch vụ tính giờ (karaoke / bi-a / KS) hoàn thành từ màn Đơn hàng: tính lại giờ tới lúc thanh toán
        // (trước đây dùng SL lưu lúc mở bàn → 0 giờ báo lỗi «Số lượng không hợp lệ» hoặc thu thiếu tiền giờ).
        // KHÔNG lưu ngay: chỉ ghi cùng giao dịch thanh toán. Trước đây SaveChanges ở đây, trước các bước kiểm tra
        // (thanh toán gộp, kho, hạn mức nợ, voucher) → một bước sau báo lỗi thì mốc dừng giờ đã nằm trên đơn: khách
        // hát / chơi tiếp mà không tính tiền, phiên tạm dừng mất mốc dừng.
        await RecalcTimedLinesOnCompleteAsync(storeId, order, sellSettingsComplete);
        // Đơn tạm chỉ giữ tổng đã thu + chuỗi gộp «Tiền mặt + Chuyển khoản», mất số từng khoản và tài khoản ngân hàng.
        // Trước đây ghi MỘT phiếu thu theo chuỗi gộp → cả tiền mặt thành chuyển khoản, quỹ tiền mặt / tiền ca thiếu.
        if (order.PaidAmount > 0 && IsSplitPaymentMethod(order.PaymentMethod))
            return BadRequest(AppResponse<SaleOrderDto>.Fail(
                $"Đơn tạm ghi nhiều hình thức thanh toán ({order.PaymentMethod}) — mở đơn ở màn bán hàng và thanh toán lại "
                + "để sổ quỹ ghi đúng từng khoản"));

        var productIds = order.Lines.Select(l => l.ProductId).Distinct().ToList();
        var productsPreview = await dbContext.PosProducts.AsNoTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        // Thẻ tập / gói buổi ghi theo khách: đơn không có khách thì GrantSessionPacks bỏ qua im lặng
        // → khách trả tiền mà không có thẻ. Chặn tại máy chủ (máy bán có thể thiếu thông tin gói trong đệm).
        // Không phụ thuộc công tắc «Gói buổi»: gói luôn cộng buổi (cửa hàng đổi ngành vẫn bán thẻ cũ).
        if (!order.CustomerId.HasValue)
        {
            var packName = await FirstSessionPackNameAsync(storeId, productIds);
            if (packName != null)
                return BadRequest(AppResponse<SaleOrderDto>.Fail(
                    $"«{packName}» là thẻ tập / gói buổi — chọn khách hàng trước khi thanh toán."));
        }

        // Kiểm tồn / seri đúng nơi sẽ trừ kho: chi nhánh của đơn, không phải chi nhánh máy đang chọn.
        var (saleBranch, saleHq) = await SaleBranchForAsync(order.BranchId, order.ServiceResourceId);
        var dtoLines = BuildCompleteSaleLineDtos(order.Lines.ToList(), dto?.Lines);
        var warrantyLines = dtoLines
            .Where(l => productsPreview.TryGetValue(l.ProductId, out var wp) &&
                        PosSaleWarrantyHelper.NeedsRegistration(wp, l.WarrantyMonths))
            .Select(l => (l, productsPreview[l.ProductId]))
            .ToList();
        if (warrantyLines.Count > 0)
        {
            var warrantyErr = await PosSaleWarrantyHelper.ValidateSerialsAsync(
                dbContext, storeId, warrantyLines, saleBranch, saleHq);
            if (warrantyErr != null) return BadRequest(AppResponse<SaleOrderDto>.Fail(warrantyErr));
        }

        var slotBeforeComplete = order.InvoiceSlot;
        var savedComplete = false;
        var loadedLockVersion = order.LockVersion;
        SaleStockPlan? plan = null;
        Dictionary<Guid, PosProduct> products = productsPreview;

        for (var outerAttempt = 0; outerAttempt < 5 && !savedComplete; outerAttempt++)
        {
            if (outerAttempt > 0)
            {
                dbContext.ChangeTracker.Clear();
                await Task.Delay(Random.Shared.Next(10, 50) * outerAttempt);
                order = await dbContext.PosSaleOrders.AsTracking()
                    .Include(o => o.Lines)
                    .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
                if (order == null)
                    return NotFound(AppResponse<SaleOrderDto>.Fail("Không tìm thấy đơn hàng"));
                if (order.Status == PosSaleOrderStatus.Completed) return await DoneByOtherAsync(order);
                if (order.Status != PosSaleOrderStatus.Draft)
                    return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn không ở trạng thái tạm"));
                await PosSaleStockHelper.DropZeroQtyLinesAsync(dbContext, storeId, order);
                if (order.Lines.Count == 0)
                    return BadRequest(AppResponse<SaleOrderDto>.Fail("Đơn trống"));
                await RecalcTimedLinesOnCompleteAsync(storeId, order, sellSettingsComplete);

                loadedLockVersion = order.LockVersion;
                dtoLines = BuildCompleteSaleLineDtos(order.Lines.ToList(), dto?.Lines);
            }

            await PosDraftVatHelper.ApplyIfMissingAsync(dbContext, storeId, order, sellSettingsComplete?.ExtraJson);
            order.Status = PosSaleOrderStatus.Completed;
            var saleAt = PosSellExtraJsonHelper.ResolveSaleAt(
                sellSettingsComplete?.ExtraJson, dto?.SaleDate, DateTime.UtcNow, complete: true);
            order.SaleDate = saleAt;
            order.SoldBy ??= CurrentUserEmail;
            order.PaidAmount = order.PaidAmount > 0 ? order.PaidAmount : 0;
            // Cọc đặt chỗ đã trừ vào đơn là tiền khách đã trả: lưu nháp (app gửi đã trả = 0) làm PaidAmount về 0 → hoàn
            // tất từ danh sách đơn ghi nợ khách cả phần cọc (khách trả cọc 2 lần). Như đường Tingee (PosOnlineOrderHelper).
            var depositOnOrder = await dbContext.PosResourceReservations.AsNoTracking()
                .Where(x => x.DepositAppliedOrderId == order.Id
                    && x.DepositStatus == PosReservationDepositStatus.Applied)
                .SumAsync(x => (decimal?)x.DepositPaid) ?? 0;
            if (depositOnOrder > order.PaidAmount) order.PaidAmount = depositOnOrder;
            if (PosSaleStockHelper.NeedsOfficialOrderNo(order.OrderNo))
                order.OrderNo = await PosSaleStockHelper.NextOrderNoAsync(dbContext, storeId, saleAt);
            order.InvoiceSlot = null;
            PosDraftLockHelper.Release(order);

            await using var tx = await dbContext.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
            try
            {
                // Nhận đơn nguyên tử: chỉ MỘT yêu cầu chuyển được Draft → hoàn tất. Yêu cầu đến sau
                // (máy khác, webhook Tingee, bấm lại) thấy 0 dòng → thử lại → trả đơn đã hoàn tất,
                // không trừ kho / ghi phiếu thu lần hai. Hàng đang bị giao dịch khác khóa → lỗi
                // serialization → thử lại như cũ.
                var claimed = await dbContext.PosSaleOrders
                    .Where(o => o.Id == order.Id && o.StoreId == storeId
                        && o.Status == PosSaleOrderStatus.Draft && o.Deleted == null)
                    .ExecuteUpdateAsync(s => s.SetProperty(x => x.UpdatedAt, DateTime.UtcNow));
                if (claimed == 0)
                {
                    await tx.RollbackAsync();
                    savedComplete = false;
                    continue;
                }
                // Đơn bị ghi xong giữa lúc nạp và lúc nhận đơn (khách gọi thêm qua QR, thao tác bàn…) → bản dòng
                // đang cầm đã cũ: món vừa thêm sẽ nằm trên hóa đơn mà không trừ kho, số thu thấp hơn tổng. Đường
                // này hoàn tất theo dòng trên máy chủ, nên chỉ cần nạp lại rồi làm tiếp.
                var claimedOrderId = order.Id;
                var liveLockVersion = await dbContext.PosSaleOrders.AsNoTracking()
                    .Where(o => o.Id == claimedOrderId)
                    .Select(o => o.LockVersion)
                    .FirstAsync();
                if (liveLockVersion != loadedLockVersion)
                {
                    await tx.RollbackAsync();
                    savedComplete = false;
                    continue;
                }
                // Nhả giữ chỗ draft TRONG tx trước khi trừ tồn — tránh ReservedQty rò rỉ đa máy.
                var priorReserve = order.Lines
                    .Where(l => l.Deleted == null)
                    .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                    .ToList();
                if (priorReserve.Count > 0)
                {
                    var releaseErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                        dbContext, storeId, priorReserve, [], allowNegativeStock: true);
                    if (releaseErr != null)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<SaleOrderDto>.Fail(releaseErr));
                    }
                }

                // Prepare tồn TRONG RepeatableRead — tránh đọc OnHand ngoài tx rồi ghi đè mất cập nhật đồng thời.
                await PosSaleStockHelper.EnsureLineUnitIdsAsync(dbContext, order.Lines);
                string? stockErr;
                (plan, stockErr) = await PosSaleStockHelper.PrepareSaleStockAsync(
                    dbContext, storeId, PosSaleStockHelper.ExpandStockInputsWithToppings(
                        order.Lines.Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson)).ToList()),
                    allowNegativeStock: allowNegComplete,
                    branchId: saleBranch, hqBranchId: saleHq);
                if (stockErr != null)
                {
                    await tx.RollbackAsync();
                    return BadRequest(AppResponse<SaleOrderDto>.Fail(stockErr));
                }
                products = plan!.Products;

                // Hạn mức nợ / đơn quá hạn (khi cửa hàng bật chặn) — trước khi trừ kho.
                if (await PosDebtPolicy.CheckSaleAsync(dbContext, storeId, order) is { } creditErr)
                {
                    await tx.RollbackAsync();
                    return BadRequest(AppResponse<SaleOrderDto>.Fail(creditErr));
                }
                // Voucher / điểm áp lúc lưu nháp — kiểm lại lúc chốt: 2 đơn nháp cùng dùng voucher 1 lượt
                // hoặc cùng đổi hết điểm của khách thì đơn chốt sau phải bị chặn, không vượt lượt / tiêu điểm 2 lần.
                if (await RecheckDraftRedemptionsAsync(storeId, order) is { } redeemErr)
                {
                    await tx.RollbackAsync();
                    return BadRequest(AppResponse<SaleOrderDto>.Fail(redeemErr));
                }
                await PosSaleStockHelper.ApplySaleStockAsync(
                    dbContext, storeId, order, order.Lines.ToList(), plan!, CurrentUserEmail);
                await PosSaleStockHelper.UpdateCustomerOnSaleCompleteAsync(dbContext, storeId, order);
                if (order.CustomerId.HasValue)
                {
                    var saleCustomer = await dbContext.PosCustomers.AsTracking()
                        .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
                    if (saleCustomer != null)
                    {
                        order.PointsEarned = PosCustomerFinanceHelper.CalcPointsEarn(
                            order.Total,
                            order.Lines.Select(l => new PosCustomerFinanceHelper.EarnLine(
                                l.LineTotal, products.TryGetValue(l.ProductId, out var lp) ? lp.LoyaltyPercent : null)).ToList(),
                            loyaltyRatesComplete);
                        await PosCustomerFinanceHelper.ApplyPointsOnSaleCompleteAsync(
                            dbContext, storeId, order, saleCustomer, CurrentUserEmail);
                    }
                }
                // Lượt dùng voucher tính cho mọi đơn — trước đây chỉ cộng khi có khách hàng nên khách lẻ
                // dùng voucher giới hạn lượt không bao giờ hết lượt (còn hủy đơn thì vẫn trừ).
                if (order.VoucherId.HasValue)
                {
                    var vch = await dbContext.PosVouchers.AsTracking()
                        .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId);
                    if (vch != null)
                    {
                        vch.UsedCount += 1;
                        vch.UpdatedAt = DateTime.UtcNow;
                    }
                }
                await PosSellIndustryController.GrantSessionPacksOnSaleCompleteAsync(
                    dbContext, storeId, order, order.Lines.ToList(), CurrentUserEmail);
                await PosSaleWarrantyHelper.RegisterOnSaleAsync(
                    dbContext, storeId, order, order.Lines.ToList(), dtoLines, products, CurrentUserEmail);
                order.UpdatedAt = DateTime.UtcNow;
                order.UpdatedBy = CurrentUserEmail;
                // Đơn nhận bàn từ lịch đặt có cọc: PaidAmount đã gồm cọc (phiếu thu cọc ghi lúc đặt) → chỉ ghi phần
                // còn lại, nếu không sổ quỹ thu cọc 2 lần. Danh sách rỗng = cọc đã đủ, không thêm phiếu.
                var appliedDeposit = await dbContext.PosResourceReservations.AsNoTracking()
                    .Where(x => x.DepositAppliedOrderId == order.Id
                        && x.DepositStatus == PosReservationDepositStatus.Applied)
                    .SumAsync(x => (decimal?)x.DepositPaid) ?? 0;
                await PosFinanceSyncHelper.SyncSaleOnCompleteAsync(dbContext, order, CurrentUserId,
                    appliedDeposit > 0
                        ? PosFinanceSyncHelper.SubtractAlreadyCashed(
                            [new PosFinanceSyncHelper.SalePaymentSync(order.PaidAmount, order.PaymentMethod, null)],
                            appliedDeposit)
                        : null);
                PosKitchenKdsHelper.OnOrderPaid(order, order.Lines);
                await SaveSaleChangesWithUniqueRetriesAsync(order, storeId);
                // Dọn bàn cùng transaction (xem UpdateSale).
                await CloseResourceSessionForCompletedOrderAsync(storeId, order);
                await tx.CommitAsync();
                // Đã lưu xong: nhả hàng chờ cho máy khác trước khi gửi hóa đơn điện tử / thông báo / dựng dữ liệu trả về.
                ZKTecoADMS.Api.Services.StoreWriteQueue.ReleaseCurrent();
                savedComplete = true;
            }
            catch (Exception ex) when (outerAttempt < 4 && IsSerializationFailure(ex))
            {
                await tx.RollbackAsync();
                savedComplete = false;
            }
            catch (DbUpdateException ex) when (outerAttempt < 4
                && (IsUniqueCashCodeConflict(ex) || IsUniqueOrderNoConflict(ex)))
            {
                // Trùng số hóa đơn / mã phiếu thu vì quầy khác vừa lưu cùng số. Cấp lại số ngay trong giao dịch này
                // (RepeatableRead) luôn ra đúng số cũ vì không thấy đơn vừa lưu → làm lại cả giao dịch để đọc số mới.
                // Trước đây thu ngân nhận «lỗi hệ thống» / «bấm lại».
                await tx.RollbackAsync();
                savedComplete = false;
            }
            catch (DbUpdateException ex) when (IsUniqueCashCodeConflict(ex) || IsUniqueOrderNoConflict(ex))
            {
                await tx.RollbackAsync();
                SaleOrderDto conflictMapped;
                try { conflictMapped = await MapOrderAsync(storeId, order); }
                catch { conflictMapped = MapOrder(order, order.Lines?.ToList() ?? [], viewerUserId: CurrentUserId); }
                return Conflict(AppResponse<SaleOrderDto>.Create(
                    false, conflictMapped,
                    ["Trùng mã đơn/phiếu thu do xử lý đồng thời — vui lòng bấm hoàn thành lại"]));
            }
            catch (InvalidOperationException ex) when (!IsSerializationFailure(ex))
            {
                // Lỗi nghiệp vụ kho khi trừ tồn (lô/HSD vừa đổi, thiếu lô…) → báo rõ, không 500.
                await tx.RollbackAsync();
                return BadRequest(AppResponse<SaleOrderDto>.Fail(ex.Message));
            }
            catch
            {
                await tx.RollbackAsync();
                throw;
            }
        }

        if (!savedComplete)
        {
            return Conflict(AppResponse<SaleOrderDto>.Fail(
                "Xung đột dữ liệu khi hoàn thành đơn — vui lòng bấm lại"));
        }

        var lowStockItems = plan!.Products.Values
            .Select(p => (p.Id, p.Name, p.OnHandQty, p.MinStockQty));
        await PosNotificationHelper.NotifyLowStockAsync(
            notificationService, dbContext, storeId, order.BranchId, lowStockItems, CurrentUserId);

        await TryApplyEInvoiceAfterCompleteAsync(order, dto?.IssueEInvoice, dto?.EInvoiceBuyer);

        try
        {
            await PosNotificationHelper.NotifySaleCompletedAsync(
                notificationService, dbContext, storeId, order.Id, order.OrderNo,
                order.Total, order.SoldBy, CurrentUserId);
        }
        catch
        {
        }

        SaleOrderDto mapped;
        try
        {
            mapped = await MapOrderAsync(storeId, order);
        }
        catch
        {
            mapped = MapOrder(order, order.Lines?.ToList() ?? []);
        }

        try { await RecreateInvoiceSlotIfNeededAsync(storeId, slotBeforeComplete); }
        catch { }

        NotifyFloorChanged(storeId, "saleCompleted",
            orderId: order.Id, resourceId: order.ServiceResourceId);
        return Ok(AppResponse<SaleOrderDto>.Success(mapped));
    }

    /// <summary>
    /// Mốc bắt đầu tính giờ của dòng dịch vụ tính giờ — cùng quy tắc màn bán (_timedLineStart):
    /// dòng đã bấm «Bắt đầu» → giờ của dòng; cửa hàng bật «Tính tiền theo giờ» → giờ mở bàn.
    /// Tắt tính theo giờ mà dòng chưa bấm «Bắt đầu» → null: giữ SL nhập tay. Trước đây vẫn lấy giờ mở bàn
    /// → lưu đơn SL nhảy theo giờ mở bàn, app đứng yên ở số cũ, lúc chốt server tính lại → tổng hóa đơn
    /// cao hơn số khách đã trả, đơn hoàn tất kèm «còn nợ» (vd. trả 878.000, hóa đơn 1.098.000).
    /// </summary>
    internal static DateTime? TimedLineStart(
        DateTime? lineStarted, DateTime? orderStarted, PosStoreSellSettings? sellSettings, DateTime? now = null)
    {
        if (lineStarted.HasValue) return lineStarted;
        if (sellSettings?.EnableHourlyBilling != true) return null;
        return orderStarted ?? now ?? DateTime.UtcNow;
    }

    /// <summary>
    /// Tính lại SL / thành tiền các dòng dịch vụ tính giờ tới thời điểm thanh toán — cùng công thức lúc lưu đơn
    /// (phút dùng − tạm dừng, tối thiểu, làm tròn, miễn phí đầu giờ, phí mở + phút đã gồm, đêm KS).
    /// Trả về true nếu có dòng thay đổi.
    /// </summary>
    async Task<bool> RecalcTimedLinesOnCompleteAsync(Guid storeId, PosSaleOrder order, PosStoreSellSettings? sellSettings)
    {
        var timedModes = PosServiceBillingHelper.TimedModes;
        var ids = order.Lines.Where(l => l.Deleted == null).Select(l => l.ProductId).Distinct().ToList();
        var timed = await dbContext.PosProducts.AsNoTracking()
            .Where(p => ids.Contains(p.Id) && p.StoreId == storeId && p.ProductType == PosProductType.Service
                        && timedModes.Contains(p.ServiceBillingMode))
            .ToDictionaryAsync(p => p.Id);
        if (timed.Count == 0) return false;

        PosResourceSession? session = null;
        if (order.ResourceSessionId.HasValue)
            session = await dbContext.PosResourceSessions.AsTracking()
                .FirstOrDefaultAsync(x => x.Id == order.ResourceSessionId && x.StoreId == storeId && x.Deleted == null);
        else if (order.SplitFromOrderId == null && order.ServiceResourceId.HasValue)
            session = await dbContext.PosResourceSessions.AsTracking()
                .Where(x => x.ResourceId == order.ServiceResourceId && x.StoreId == storeId && x.Deleted == null
                            && (x.Status == PosResourceSessionStatus.Open || x.Status == PosResourceSessionStatus.Paused))
                .OrderByDescending(x => x.StartedAt)
                .FirstOrDefaultAsync();
        var now = DateTime.UtcNow;
        if (session != null) PosServiceBillingHelper.FinalizeOpenPause(session, now);
        var sessionPause = session?.AccumulatedPauseMinutes ?? 0;
        var hotelPolicy = HotelStayPolicy.ForStore(sellSettings?.SellProfile == PosSellProfile.Hotel, sellSettings?.ExtraJson);

        var changed = false;
        foreach (var line in order.Lines.Where(l => l.Deleted == null))
        {
            if (!timed.TryGetValue(line.ProductId, out var p)) continue;
            if (TimedLineStart(line.ServiceStartedAt, order.ServiceStartedAt, sellSettings, now) is not DateTime started)
                continue;
            var ended = line.ServiceEndedAt ?? now;
            var (elapsed, billable, qty, lineTotal, discount) = ComputeTimedLine(
                p, line, started, ended, sessionPause, session?.PauseLogJson, hotelPolicy, pausedAt: line.ServicePausedAt);
            var delta = lineTotal - line.LineTotal;

            line.ServiceStartedAt = started;
            line.ServiceEndedAt = ended;
            line.ServicePausedAt = null;
            line.DurationMinutes = elapsed;
            line.BillableMinutes = billable;
            if (line.Qty == qty && delta == 0 && line.DiscountAmount == discount) continue;
            line.Qty = qty;
            line.LineTotal = lineTotal;
            order.SubTotal += delta + discount - line.DiscountAmount; // SubTotal là tiền trước giảm
            line.DiscountAmount = discount;
            order.Total = Math.Max(0, order.Total + delta);
            changed = true;
        }
        if (changed)
        {
            PosOrderDiscountHelper.Rescale(order, order.Lines.Where(l => l.Deleted == null).Sum(l => l.LineTotal));
            PosOrderSurchargeHelper.Rescale(order);
            order.UpdatedAt = now;
            order.UpdatedBy = CurrentUserEmail;
        }
        return changed;
    }

    /// <summary>
    /// Tiền một dòng dịch vụ tính giờ từ <paramref name="started"/> tới <paramref name="ended"/> — dùng chung lúc chốt
    /// đơn và số tiền đang chạy trên sơ đồ bàn: phút dùng − tạm dừng (chỉ phần dừng trùng dòng), tối thiểu, làm tròn,
    /// miễn phí đầu giờ, phí mở + phút đã gồm, đêm KS, phụ thu khung giờ (bỏ qua khoảng dừng), topping, giảm giá dòng.
    /// </summary>
    internal static (int Elapsed, int Billable, decimal Qty, decimal LineTotal, decimal Discount) ComputeTimedLine(
        PosProduct p, PosSaleOrderLine line, DateTime started, DateTime ended,
        int sessionPause, string? sessionPauseLog, HotelStayPolicy hotelPolicy, DateTime? pausedAt = null)
    {
        var pauseForLine = PosServiceBillingMath.SessionPauseOverlapMinutes(
            sessionPauseLog, sessionPause, started, ended) ?? sessionPause;
        var elapsed = PosServiceBillingHelper.CalcElapsedMinutes(
            started, ended, pauseForLine + Math.Max(0, line.ServicePauseMinutes), pausedAt);
        var billable = PosServiceBillingHelper.CalcBillableMinutes(
            elapsed, p.ServiceBillingMode, p.MinBillMinutes, p.BillRoundMinutes, p.GraceMinutes, p.RoundAfterMinutes);
        var included = p.OpeningMinutes is > 0 ? p.OpeningMinutes.Value : 0;
        var extra = Math.Max(0, billable - included);
        var qty = extra <= 0
            ? 0
            : PosServiceBillingHelper.CalcBillableQty(p.ServiceBillingMode, extra, extra, p.BillRoundMinutes);
        if (p.ServiceBillingMode == PosServiceBillingMode.PerDay && hotelPolicy.NightMode)
            qty = PosHotelNightMath.Nights(started, ended, hotelPolicy);
        var surcharge = p.ServiceBillingMode == PosServiceBillingMode.PerDay
            ? 0m
            : PosServiceBillingMath.TimeSurchargeAmount(
                p.ServiceBillingMode, started, billable, line.UnitPrice,
                p.OpeningMinutes, p.BillRoundMinutes, p.GraceMinutes, p.TimeSurchargesJson,
                PosServiceBillingMath.ParsePauseLog(sessionPauseLog, sessionPause));
        // Cùng công thức lúc lưu đơn (quy về phút + cộng topping) — trước đây nhân thẳng số giờ đã làm tròn 4 chữ
        // số lẻ: 85 phút × 60.000đ/giờ ra 85.002đ thay vì 85.000đ, và mất tiền topping.
        var gross = Math.Max(0, Math.Round(
            p.OpeningFee + PosServiceBillingMath.TimedAmount(
                p.ServiceBillingMode, qty, line.UnitPrice + ToppingExtraPerUnit(line.ToppingsJson))
            + surcharge, 0, MidpointRounding.AwayFromZero));
        var discount = PosLineDiscountHelper.On(line, gross);
        return (elapsed, billable, qty, gross - discount, discount);
    }

    /// <summary>Lỗi nếu voucher / điểm đã áp trên đơn nháp không còn dùng được lúc chốt; null = hợp lệ.</summary>
    private Task<string?> RecheckDraftRedemptionsAsync(Guid storeId, PosSaleOrder order) =>
        RecheckDraftRedemptionsAsync(dbContext, storeId, order);

    /// <summary>Dùng chung với tự hoàn tất đơn khi tiền về (webhook).</summary>
    internal static async Task<string?> RecheckDraftRedemptionsAsync(
        ZKTecoADMS.Infrastructure.ZKTecoDbContext dbContext, Guid storeId, PosSaleOrder order)
    {
        if (order.VoucherId.HasValue && order.VoucherDiscount > 0)
        {
            var v = await dbContext.PosVouchers.AsNoTracking()
                .FirstOrDefaultAsync(x => x.Id == order.VoucherId && x.StoreId == storeId);
            var code = v?.Code ?? order.VoucherCode ?? "";
            if (v == null || v.Deleted != null || !v.IsActive)
                return $"Voucher «{code}» không còn hiệu lực — bỏ voucher rồi thanh toán lại";
            if (v.ValidTo.HasValue && DateTime.UtcNow > v.ValidTo.Value)
                return $"Voucher «{code}» đã hết hạn — bỏ voucher rồi thanh toán lại";
            if (v.MaxUses.HasValue && v.UsedCount >= v.MaxUses.Value)
                return $"Voucher «{code}» đã hết lượt dùng — bỏ voucher rồi thanh toán lại";
            // Áp voucher xong rồi đổi khách / bớt món trên đơn nháp: trước đây vẫn chốt được voucher riêng của khách khác
            // hoặc đơn dưới mức tối thiểu.
            if (v.CustomerId.HasValue && v.CustomerId != order.CustomerId)
                return $"Voucher «{code}» chỉ dành cho khách khác — bỏ voucher rồi thanh toán lại";
            var beforeVoucher = order.Total + order.VoucherDiscount + Math.Max(0, order.PointsDiscount);
            if (v.MinOrderAmount > 0 && beforeVoucher < v.MinOrderAmount)
                return $"Đơn chưa đủ mức tối thiểu {v.MinOrderAmount:#,0} đ của voucher «{code}» — bỏ voucher rồi thanh toán lại";
        }
        if (order.PointsRedeemed > 0 && order.CustomerId.HasValue)
        {
            var balance = await dbContext.PosCustomers.AsNoTracking()
                .Where(c => c.Id == order.CustomerId && c.StoreId == storeId)
                .Select(c => (decimal?)c.PointBalance)
                .FirstOrDefaultAsync() ?? 0;
            if (balance < order.PointsRedeemed)
                return $"Khách chỉ còn {balance:0} điểm, đơn đang đổi {order.PointsRedeemed:0} điểm — sửa lại số điểm đổi";
        }
        return null;
    }

    private static List<SaleLineDto> BuildCompleteSaleLineDtos(
        List<PosSaleOrderLine> orderLines, List<SaleLineDto>? inputLines)
    {
        if (inputLines == null || inputLines.Count == 0)
        {
            return orderLines.Select(l => new SaleLineDto(
                l.ProductId, l.Qty, null, l.UnitPrice, l.VariantId)).ToList();
        }

        var byKey = inputLines
            .GroupBy(l => (l.ProductId, l.VariantId))
            .ToDictionary(g => g.Key, g => g.First());

        return orderLines.Select(l =>
        {
            if (byKey.TryGetValue((l.ProductId, l.VariantId), out var matched))
                return matched with { Qty = l.Qty };
            return new SaleLineDto(l.ProductId, l.Qty, null, l.UnitPrice, l.VariantId);
        }).ToList();
    }

    [HttpGet("export/excel")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportExcel(
        [FromQuery] string? search,
        [FromQuery] string? statuses,
        [FromQuery] string? paymentMethod,
        [FromQuery] bool? isDelivery,
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to)
    {
        var storeId = RequiredStoreId;
        var query = dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive)
            .ApplyBranchScope(HttpContext.BranchContext());

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            query = query.Where(o => VnSearch.Has(o.OrderNo, s) ||
                                     (o.CustomerName != null && VnSearch.Has(o.CustomerName, s)));
        }
        if (!string.IsNullOrWhiteSpace(statuses))
        {
            var statusList = statuses.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(s => Enum.TryParse<PosSaleOrderStatus>(s, true, out var x) ? x : (PosSaleOrderStatus?)null)
                .Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();
            if (statusList.Count > 0)
                query = query.Where(o => statusList.Contains(o.Status));
        }
        if (!string.IsNullOrWhiteSpace(paymentMethod))
            query = query.Where(o => o.PaymentMethod.Contains(paymentMethod.Trim()));
        if (isDelivery.HasValue)
            query = query.Where(o => o.IsDelivery == isDelivery.Value);
        if (from.HasValue || to.HasValue)
        {
            var dayStart = await dbContext.PosStoreSellSettings.AsNoTracking()
                .Where(s => s.StoreId == storeId && s.Deleted == null)
                .Select(s => (int?)s.ReportDayStartHour)
                .FirstOrDefaultAsync() ?? 0;
            dayStart = Math.Clamp(dayStart, 0, 23);
            var (fromUtc, toUtc, _, _) =
                ZKTecoADMS.Api.Controllers.Reports.ReportHelpers.PosBusinessRange(from, to, dayStart);
            query = query.Where(o => (o.SaleDate ?? o.CreatedAt) >= fromUtc &&
                                     (o.SaleDate ?? o.CreatedAt) < toUtc);
        }

        if (ExportLimit.TooMany(await query.CountAsync(), "đơn hàng") is string tooMany)
            return BadRequest(AppResponse<object>.Fail(tooMany));
        // Chỉ đọc các cột có trong tệp (đơn hàng có hơn 100 cột) — đủ mọi đơn khớp bộ lọc, trước đây cắt ở 5.000 đơn mới nhất.
        var items = await query.OrderByDescending(o => o.SaleDate ?? o.CreatedAt).ThenByDescending(o => o.Id)
            .Select(o => new
            {
                o.OrderNo, o.SaleDate, o.CreatedAt, o.Status, o.CustomerName, o.IsDelivery, o.DeliveryStatus,
                o.SubTotal, o.Discount, o.Total, o.PaidAmount, o.PayableTotal, o.PaymentMethod, o.SoldBy,
            })
            .ToListAsync();

        using var workbook = new XLWorkbook();
        var ws = workbook.Worksheets.Add("Don hang");
        var headers = new[]
        {
            "Mã đơn", "Thời gian", "Trạng thái", "Khách hàng", "Giao hàng",
            "TT giao hàng", "Tạm tính", "Giảm giá", "Tổng", "Đã trả", "Còn lại", "Thanh toán", "Người bán"
        };
        var periodLabel = from.HasValue || to.HasValue
            ? $"{from?.ToString("dd/MM/yyyy") ?? "…"} – {to?.ToString("dd/MM/yyyy") ?? "…"}"
            : null;
        var meta = ReportExcelMeta.FromUser(User, "DANH SÁCH ĐƠN HÀNG", periodLabel, null,
            new[] { $"Tổng: {items.Count}" }, items.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);
        var row = dataStartRow;
        foreach (var o in items)
        {
            // DB lưu UTC → giờ VN (trước đây cột Ngày lệch 7 giờ).
            var dt = VnTimeHelper.UtcToVn(o.SaleDate ?? o.CreatedAt);
            ws.Cell(row, 1).Value = o.OrderNo;
            ws.Cell(row, 2).Value = dt.ToString("dd/MM/yyyy HH:mm");
            ws.Cell(row, 3).Value = o.Status switch
            {
                PosSaleOrderStatus.Draft => "Đang xử lý",
                PosSaleOrderStatus.Completed => "Hoàn thành",
                PosSaleOrderStatus.Cancelled => "Đã hủy",
                _ => o.Status.ToString()
            };
            ws.Cell(row, 4).Value = o.CustomerName ?? "Khách lẻ";
            ws.Cell(row, 5).Value = o.IsDelivery ? "Có" : "Không";
            ws.Cell(row, 6).Value = o.DeliveryStatus ?? "";
            ws.Cell(row, 7).Value = o.SubTotal;
            ws.Cell(row, 8).Value = o.Discount;
            ws.Cell(row, 9).Value = o.Total;
            ws.Cell(row, 10).Value = o.PaidAmount;
            ws.Cell(row, 11).Value = o.PayableTotal - o.PaidAmount;
            ws.Cell(row, 12).Value = o.PaymentMethod;
            ws.Cell(row, 13).Value = o.SoldBy ?? "";
            row++;
        }
        ReportExcelLayout.FinishSheet(ws, headerRow);
        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"DonHang_{DateTime.Now:yyyyMMdd}.xlsx");
    }

    const string PriceOverrideDeniedMessage = "PRICE_OVERRIDE_REQUIRES_APPROVE";
    const string DiscountDeniedMessage = "DISCOUNT_REQUIRES_PERMISSION";

    /// <summary>Giá / chiết khấu đang có trên đơn tạm — giữ nguyên thì không cần quyền (người có quyền đã đặt).</summary>
    sealed record PriorPricing(
        // Khóa gồm ĐVT: trước đây chỉ (hàng, biến thể) → đơn có «Bia lon 10.000» thì thu ngân không có quyền sửa giá
        // gửi «Bia thùng» giá 10.000 vẫn được nhận (bán thùng giá lon).
        Dictionary<(Guid ProductId, Guid? VariantId, Guid? UnitId), (decimal Price, decimal Disc)> Lines,
        decimal Discount,
        HashSet<(Guid ToppingId, decimal Price)>? ToppingPrices = null,
        decimal PromotionDiscount = 0,
        decimal? DiscountPercent = null,
        List<PriorRate>? Rates = null);

    /// <summary>Một dòng đang giảm theo % trên đơn tạm. <paramref name="ByRate"/> là phần theo % trong
    /// <paramref name="Discount"/> (còn lại là khuyến mãi).</summary>
    sealed record PriorRate(
        (Guid ProductId, Guid? VariantId, Guid? UnitId) Item, decimal Percent, decimal Discount, decimal ByRate);

    static PriorPricing SnapshotPricing(PosSaleOrder order) => new(
        (order.Lines ?? [])
            .GroupBy(l => (l.ProductId, l.VariantId, l.UnitId))
            // Tổng giảm của các dòng cùng khóa = «quỹ» giảm đã duyệt, dùng một lần cho cả các dòng gửi lên
            // (trước đây lấy Max và cấp cho từng dòng → tách thêm N dòng cùng hàng, dòng nào cũng được giảm như cũ).
            .ToDictionary(g => g.Key, g => (g.First().UnitPrice, g.Sum(x => x.DiscountAmount))),
        order.Discount,
        (order.Lines ?? [])
            .SelectMany(l => PosSaleStockHelper.ParseToppingPicks(l.ToppingsJson))
            .Select(t => (t.ProductId, Math.Round(t.UnitPrice, 2)))
            .ToHashSet(),
        order.PromotionDiscount,
        order.DiscountPercent,
        (order.Lines ?? [])
            .Where(l => l.DiscountPercent is > 0)
            .Select(l => new PriorRate((l.ProductId, l.VariantId, l.UnitId), l.DiscountPercent!.Value, l.DiscountAmount,
                PosLineDiscountHelper.ByRate(l)))
            .ToList());

    /// <summary>
    /// Tiền giảm của các dòng vượt quyền, khi người bán không có quyền «Giảm giá khi bán»: mỗi dòng chỉ được giảm bằng khuyến
    /// mãi máy chủ tự tính, hoặc trong quỹ đã duyệt của món đó. Mức giảm đã lưu trên đơn tạm ĐÃ GỒM khuyến mãi → không cộng
    /// dồn «khuyến mãi + đã có» (mỗi lần lưu lại cộng thêm một lần khuyến mãi: 100k → 200k → 400k).
    /// <para>Đã duyệt theo % là duyệt mức: tăng số lượng thì được giảm thêm; mức cao hơn mức đã duyệt không được ghi lại.</para>
    /// </summary>
    static List<decimal> LineDiscountsOverLimit(
        List<SaleLineDto> sent, List<PosSaleOrderLine> lines, PosPromotionEngine.Result promo, PriorPricing? prior)
    {
        var pool = prior?.Lines.ToDictionary(kv => kv.Key, kv => kv.Value.Disc)
                   ?? new Dictionary<(Guid ProductId, Guid? VariantId, Guid? UnitId), decimal>();
        var rows = sent.Zip(lines, (dto, line) => (Item: (dto.ProductId, dto.VariantId, dto.UnitId), Line: line))
            .Select((r, i) => (r.Item, r.Line, Promo: promo.LineDiscount.GetValueOrDefault(i.ToString())))
            .ToList();
        foreach (var g in rows.GroupBy(r => r.Item))
        {
            var approved = prior?.Rates?.Where(r => r.Item == g.Key).ToList() ?? [];
            foreach (var (_, line, _) in g)
                if (line.DiscountPercent > approved.Select(r => r.Percent).DefaultIfEmpty().Max()) line.DiscountPercent = null;
            var more = g.Sum(r => PosLineDiscountHelper.ByRate(r.Line)) - approved.Sum(r => r.ByRate);
            if (more > 0) pool[g.Key] = pool.GetValueOrDefault(g.Key) + more;
        }

        var over = new List<decimal>();
        foreach (var (item, line, promoDisc) in rows)
        {
            var byRate = PosLineDiscountHelper.ByRate(line);
            var used = line.DiscountAmount - byRate <= promoDisc + 1m ? byRate : line.DiscountAmount;
            if (used > pool.GetValueOrDefault(item) + 1m) over.Add(used);
            if (used > 0) pool[item] = Math.Max(0, pool.GetValueOrDefault(item) - used);
        }
        return over;
    }

    /// <summary>
    /// Giá topping trong ToppingsJson do máy bán gửi: không có quyền sửa giá thì phải là giá đang bán của topping
    /// (giá trong nhóm topping / tùy chọn thêm, hoặc giá bán topping) hoặc giá đã có trên đơn tạm — chặn gửi giá 0 / giá
    /// thấp để bớt tiền (trước đây server cộng nguyên giá client gửi).
    /// </summary>
    internal static async Task<bool> ToppingPricesAllowedAsync(
        ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid storeId,
        IEnumerable<string?> toppingsJsons, HashSet<(Guid ToppingId, decimal Price)>? priorPrices)
    {
        var picks = toppingsJsons.SelectMany(PosSaleStockHelper.ParseToppingPicks).ToList();
        if (picks.Count == 0) return true;
        var ids = picks.Select(t => t.ProductId).Distinct().ToList();
        var allowed = (await db.PosProducts.AsNoTracking()
                .Where(p => ids.Contains(p.Id) && p.StoreId == storeId)
                .Select(p => new { p.Id, Price = p.BasePrice })
                .ToListAsync())
            .Select(x => (x.Id, Math.Round(x.Price, 2)))
            .ToHashSet();
        foreach (var x in await db.PosToppingGroupItems.AsNoTracking()
                     .Where(i => ids.Contains(i.ToppingProductId) && i.StoreId == storeId && i.Deleted == null && i.ExtraPrice != null)
                     .Select(i => new { i.ToppingProductId, Price = i.ExtraPrice!.Value })
                     .ToListAsync())
            allowed.Add((x.ToppingProductId, Math.Round(x.Price, 2)));
        foreach (var x in await db.PosProductToppingOptions.AsNoTracking()
                     .Where(o => ids.Contains(o.ToppingProductId) && o.StoreId == storeId && o.Deleted == null && o.ExtraPrice != null)
                     .Select(o => new { o.ToppingProductId, Price = o.ExtraPrice!.Value })
                     .ToListAsync())
            allowed.Add((x.ToppingProductId, Math.Round(x.Price, 2)));
        return picks.All(t =>
        {
            var key = (t.ProductId, Math.Round(t.UnitPrice, 2));
            return allowed.Contains(key) || priorPrices?.Contains(key) == true;
        });
    }

    int draftStockRetry;

    /// <summary>Lỗi đồng thời chỉ do token xmin của hàng hóa / biến thể (không phải đơn).</summary>
    static bool IsStockRowConcurrencyOnly(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is DbUpdateConcurrencyException dce)
                return dce.Entries.Count > 0
                    && dce.Entries.All(en => en.Entity is PosProduct or PosProductVariant);
        }
        return false;
    }

    /// <summary>Hàng chạm mức tồn tối thiểu của lần BuildSale gần nhất — báo sau khi commit.</summary>
    List<(Guid ProductId, string ProductName, decimal OnHand, decimal MinStock)>? pendingLowStock;
    Guid? pendingLowStockBranch;

    private async Task FlushPendingLowStockAsync(Guid storeId)
    {
        var items = pendingLowStock;
        pendingLowStock = null;
        if (items == null || items.Count == 0) return;
        try
        {
            await PosNotificationHelper.NotifyLowStockAsync(
                notificationService, dbContext, storeId, pendingLowStockBranch, items, CurrentUserId);
        }
        catch { /* thông báo lỗi không ảnh hưởng đơn đã lưu */ }
    }

    private async Task<(PosSaleOrder? order, List<PosSaleOrderLine>? lines, string? error)> BuildSaleAsync(
        Guid storeId,
        PosSaleOrder? existing,
        CreateSaleDto dto,
        bool complete,
        bool allowManualPriceOverride = false,
        bool? allowManualDiscount = null,
        PriorPricing? prior = null)
    {
        var allowDiscount = allowManualDiscount ?? allowManualPriceOverride;
        // Đơn bán offline đã thu tiền: không chặn vì cờ «Bán số lẻ» bị tắt sau đó (đơn kẹt mãi trong hàng chờ).
        // Seri / gói buổi vẫn phải số nguyên — không cấp được nửa máy, nửa buổi.
        var offlinePaid = complete && PosOfflineSaleRules.NormalizeNo(dto.OfflineNo) != null;
        // Đơn offline đã thu tiền thật: điều kiện đổi trong lúc mất mạng (khách bị xóa, món ngừng bán / khóa hôm nay,
        // khuyến mãi hết giờ, bắt chọn bàn / nhân viên) không được làm đơn kẹt «lỗi» mãi (doanh thu không vào sổ).
        // Nhận đơn và ghi rõ điểm bất thường vào ghi chú đơn để quản lý xem lại.
        var offlineIssues = new List<string>();
        if (dto.Lines == null || dto.Lines.Count == 0)
        {
            // CreateSale / complete không cho trống; UpdateSale clear đã xử lý riêng.
            return (null, null, "Đơn hàng trống");
        }

        // Quyền «Giảm giá khi bán» được kiểm tra sau khi dựng dòng (cần thành tiền server) —
        // khuyến mãi tự áp không tính là giảm tay (xem PosPromotionEngine).

        if (dto.CustomerId.HasValue && !await dbContext.PosCustomers.AnyAsync(c =>
                c.Id == dto.CustomerId && c.StoreId == storeId && c.Deleted == null))
        {
            if (!offlinePaid) return (null, null, "Khách hàng không hợp lệ");
            offlineIssues.Add($"khách «{dto.CustomerName}» đã bị xóa — ghi khách lẻ");
            dto = dto with { CustomerId = null };
        }

        // Hồ sơ ngành yêu cầu chọn bàn/phòng trước khi giữ đơn / thanh toán.
        var sellSettings = await dbContext.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);
        // Khách sạn (dịch vụ tính theo ngày): tính theo đêm với giờ nhận / trả phòng của cửa hàng.
        var hotelPolicy = HotelStayPolicy.ForStore(sellSettings?.SellProfile == PosSellProfile.Hotel, sellSettings?.ExtraJson);
        var resourceId = dto.ServiceResourceId ?? existing?.ServiceResourceId;
        if (sellSettings?.RequireResourceOnSale == true && !resourceId.HasValue && !offlinePaid)
            return (null, null, "Cần chọn bàn/phòng trước khi lưu đơn");
        // Thẻ tập / gói buổi ghi theo khách — thanh toán không khách thì không tạo được thẻ (đơn offline
        // đã bán thật thì không chặn khi đồng bộ).
        if (complete && !dto.CustomerId.HasValue
            && PosOfflineSaleRules.NormalizeNo(dto.OfflineNo) == null)
        {
            var lineProductIds = dto.Lines.Select(l => l.ProductId).Distinct().ToList();
            var packName = await FirstSessionPackNameAsync(storeId, lineProductIds);
            if (packName != null)
                return (null, null, $"«{packName}» là thẻ tập / gói buổi — chọn khách hàng trước khi thanh toán.");
        }

        SaleStockPlan? plan = null;
        // Đơn offline: hàng đã giao cho khách lúc mất mạng → cho âm kho khi đồng bộ (báo cáo kiểm soát ghi lại).
        var allowNeg = sellSettings?.AllowNegativeStock == true
            || (complete && PosOfflineSaleRules.NormalizeNo(dto.OfflineNo) != null);
        var lineInputs = dto.Lines
            .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
            .ToList();

        // Giữ chỗ tồn cho draft mở (bàn A order → bàn B không lấy hết tồn còn lại).
        List<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId, string? ToppingsJson)> priorInputs = [];
        if (existing != null && existing.Status == PosSaleOrderStatus.Draft)
        {
            priorInputs = await dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.SaleOrderId == existing.Id && l.Deleted == null)
                .Select(l => new ValueTuple<Guid, decimal, Guid?, Guid?, string?>(
                    l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                .ToListAsync();
        }

        // Nơi sẽ trừ kho (chi nhánh của đơn / của bàn) — kiểm tồn và seri phải cùng chi nhánh đó.
        var (saleBranch, saleHq) = await SaleBranchForAsync(existing?.BranchId, resourceId);
        if (complete)
        {
            // Nhả giữ chỗ draft trước khi kiểm tra/trừ tồn thanh toán.
            if (priorInputs.Count > 0)
            {
                var releaseErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                    dbContext, storeId, priorInputs, [], allowNegativeStock: true);
                if (releaseErr != null) return (null, null, releaseErr);
            }
            var (p, stockErr) = await PosSaleStockHelper.PrepareSaleStockAsync(
                dbContext, storeId, PosSaleStockHelper.ExpandStockInputsWithToppings(lineInputs),
                allowNegativeStock: allowNeg,
                branchId: saleBranch, hqBranchId: saleHq,
                offlinePaid: offlinePaid,
                keepDeletedProductIds: offlinePaid
                    ? lineInputs.Select(x => x.ProductId).ToHashSet()
                    : priorInputs.Select(x => x.ProductId).ToHashSet());
            if (stockErr != null) return (null, null, stockErr);
            plan = p;
        }
        else
        {
            var reserveErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                dbContext, storeId, priorInputs, lineInputs, allowNeg);
            if (reserveErr != null) return (null, null, reserveErr);
        }

        var productIds = dto.Lines.Select(l => l.ProductId).Distinct().ToList();
        var variantIds = dto.Lines.Where(l => l.VariantId.HasValue)
            .Select(l => l.VariantId!.Value).Distinct().ToList();
        var products = plan?.Products ?? await dbContext.PosProducts
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        // Dòng có sẵn trên đơn của hàng đã bị xóa → vẫn lưu / thanh toán được (xem AddDeletedPriorProductsAsync).
        await PosSaleStockHelper.AddDeletedPriorProductsAsync(dbContext, storeId, productIds,
            offlinePaid ? productIds.ToHashSet() : priorInputs.Select(x => x.ProductId).ToHashSet(),
            products, tracking: false);
        var variants = plan?.Variants ?? (variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : offlinePaid
                // Đơn offline đã thu tiền: loại hàng bị tắt / xóa sau lúc bán vẫn nhận.
                ? await dbContext.PosProductVariants.IgnoreQueryFilters()
                    .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId)
                    .ToDictionaryAsync(v => v.Id)
                : await dbContext.PosProductVariants
                    .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null && v.IsActive)
                    .ToDictionaryAsync(v => v.Id));

        var priorProductIds = priorInputs.Select(x => x.ProductId).ToHashSet();
        // ĐVT của mọi dòng nạp một lần (trước đây mỗi dòng một truy vấn — giỏ 40 món = 40 lượt hỏi CSDL mỗi lần lưu).
        var lineUnitIds = dto.Lines.Where(l => l.UnitId.HasValue).Select(l => l.UnitId!.Value).Distinct().ToList();
        var unitsById = lineUnitIds.Count == 0
            ? new Dictionary<Guid, PosProductUnit>()
            : await dbContext.PosProductUnits.AsNoTracking()
                .Where(u => lineUnitIds.Contains(u.Id) && u.Deleted == null)
                .ToDictionaryAsync(u => u.Id);
        var bizDate = PosDailySoldOutHelper.BusinessDate(sellSettings?.ReportDayStartHour ?? 0);
        foreach (var line in dto.Lines)
        {
            if (!products.TryGetValue(line.ProductId, out var prod))
                return (null, null, await PosSaleStockHelper.InvalidLineProductMessageAsync(dbContext, storeId, line.ProductId));
            // Dòng tính giờ (karaoke / bi-a): SL do hệ thống tính (0 khi còn trong phút mở phòng, 1,75 giờ…) — như
            // PosSaleStockHelper. Trước đây SL 0 bị từ chối «số lượng phải > 0» nên mọi lần lưu nháp của phòng mới
            // mở đều 400 và món gọi thêm bị mất khi rời phòng.
            var timedService = prod.ProductType == PosProductType.Service && PosServiceBillingHelper.IsTimed(prod.ServiceBillingMode);
            var qtyErr = timedService
                ? (line.Qty < 0 ? $"Số lượng không hợp lệ: {prod.Name}" : null)
                : offlinePaid && line.Qty > 0 && PosQtyRules.CanUseDecimal(prod)
                    ? null
                    : PosQtyRules.ValidateLineQty(prod, line.Qty, complete ? "Thanh toán" : "Lưu đơn");
            if (qtyErr != null) return (null, null, qtyErr);
            if (PosDailySoldOutHelper.IsLockedToday(prod.DailySoldOutOn, bizDate)
                && !priorProductIds.Contains(prod.Id) && !offlinePaid)
                return (null, null, $"{prod.Name} đã hết / tạm khóa hôm nay");
            if (offlinePaid && (prod.Deleted != null || !prod.IsActive))
                offlineIssues.Add($"«{prod.Name}» đã ngừng bán / bị xóa");
        }

        var now = DateTime.UtcNow;
        var saleAt = PosOfflineSaleRules.ResolveOfflineSaleAt(dto.OfflineNo, dto.OfflineAt, now, complete)
            ?? PosSellExtraJsonHelper.ResolveSaleAt(sellSettings?.ExtraJson, dto.SaleDate, now, complete);
        PosSaleOrder order;
        if (existing == null)
        {
            string orderNo;
            int? slot = null;
            if (complete)
            {
                orderNo = await PosSaleStockHelper.NextOrderNoAsync(dbContext, storeId, saleAt);
            }
            else
            {
                slot = dto.InvoiceSlot;
                if (slot is null or < 1)
                {
                    var used = await dbContext.PosSaleOrders.AsNoTracking()
                        .Where(o => o.StoreId == storeId && o.Deleted == null
                            && o.Status == PosSaleOrderStatus.Draft && o.InvoiceSlot != null)
                        .Select(o => o.InvoiceSlot!.Value)
                        .ToListAsync();
                    slot = Enumerable.Range(1, 32).FirstOrDefault(i => !used.Contains(i));
                    if (slot <= 0) slot = used.DefaultIfEmpty(0).Max() + 1;
                }
                orderNo = PosDraftInvoiceSlots.TempOrderNo(slot.Value);
            }

            order = new PosSaleOrder
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                OrderNo = orderNo,
                InvoiceSlot = complete ? null : slot,
                IsActive = true,
                CreatedBy = CurrentUserEmail,
            };
        }
        else
        {
            order = existing;
            // Ô hóa đơn trống dựng sẵn ngay sau đơn trước (RecreateInvoiceSlotIfNeededAsync) — có khi từ hôm trước —
            // vừa có giỏ mới: giờ tạo đơn là lúc giỏ này bắt đầu, không phải lúc dựng ô. Trước đây đơn giữ CreatedAt
            // của ô trống → đơn offline (OFF-…) CreatedAt sớm hơn SaleDate cả ngày. Đơn bàn giữ giờ mở bàn. Đơn offline lấy
            // giờ bán thật trên máy (giỏ bắt đầu trước lúc đó); đơn thường lấy giờ máy chủ — kể cả khi lùi ngày bán.
            if (prior is { Lines.Count: 0 }
                && existing.ServiceResourceId == null && existing.ResourceSessionId == null)
                order.CreatedAt = offlinePaid && saleAt < now ? saleAt : now;
        }

        order.Status = complete ? PosSaleOrderStatus.Completed : PosSaleOrderStatus.Draft;
        // Khóa chỉ gán sau khi biết có dòng hàng (BumpAfterSuccessfulSave / CreateSale).
        if (complete)
        {
            // Mã HDxxxx chỉ gán lúc thanh toán (Draft dùng TMP{slot}).
            if (PosSaleStockHelper.NeedsOfficialOrderNo(order.OrderNo))
                order.OrderNo = await PosSaleStockHelper.NextOrderNoAsync(dbContext, storeId, saleAt);
            order.InvoiceSlot = null;
            PosDraftLockHelper.Release(order);
        }
        else if (existing != null && dto.InvoiceSlot is > 0 && order.InvoiceSlot == null)
        {
            order.InvoiceSlot = dto.InvoiceSlot;
            if (PosDraftInvoiceSlots.IsTempOrderNo(order.OrderNo) || string.IsNullOrWhiteSpace(order.OrderNo))
                order.OrderNo = PosDraftInvoiceSlots.TempOrderNo(dto.InvoiceSlot.Value);
        }

        PosOrderDiscountHelper.ApplyFromClient(order, dto.Discount, dto.DiscountPercent);
        order.PaymentMethod = PosFinanceSyncHelper.FitPaymentMethodLabel(dto.PaymentMethod);
        var qrGuest = existing != null && PosOnlineOrderHelper.IsQrOnlineOrder(existing)
            ? PosOnlineOrderHelper.CaptureGuestMeta(existing)
            : (PosOnlineOrderHelper.GuestMetaSnapshot?)null;
        order.CustomerId = dto.CustomerId;
        order.CustomerName = dto.CustomerName?.Trim();
        if (dto.CustomerId.HasValue && string.IsNullOrWhiteSpace(order.CustomerName))
        {
            var cust = await dbContext.PosCustomers.AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == dto.CustomerId && c.StoreId == storeId);
            order.CustomerName = cust?.Name;
        }
        if (string.IsNullOrWhiteSpace(order.CustomerName))
            order.CustomerName = "Bán cho người tiêu dùng";
        order.Note = dto.Note?.Trim();
        order.IsDelivery = dto.IsDelivery;
        order.DeliveryAddress = dto.DeliveryAddress?.Trim();
        order.DeliveryPhone = dto.DeliveryPhone?.Trim();
        order.DeliveryPartner = dto.DeliveryPartner?.Trim();
        order.DeliveryProvince = dto.DeliveryProvince?.Trim();
        order.DeliveryDistrict = dto.DeliveryDistrict?.Trim();
        order.DeliveryWard = dto.DeliveryWard?.Trim();
        order.DeliveryStatus = dto.IsDelivery
            ? (string.IsNullOrWhiteSpace(dto.DeliveryStatus) ? "Chờ giao" : dto.DeliveryStatus.Trim())
            : null;
        order.DeliveryDate = dto.DeliveryDate;
        order.SaleDate = complete ? saleAt : order.SaleDate;
        await ResolveSoldByAsync(storeId, order, dto.SoldByEmployeeId, dto.SoldBy);
        order.SalesChannel = dto.SalesChannel?.Trim() ?? "Bán trực tiếp";
        if (qrGuest.HasValue)
        {
            PosOnlineOrderHelper.RestoreGuestMetaAfterDraftDto(
                order, qrGuest.Value, dto.CustomerName, dto.DeliveryPhone,
                dto.DeliveryAddress, dto.IsDelivery);
        }
        // Thanh toán như đơn thường (không giao) → bỏ hãng / mã vận đơn cũ của ô hóa đơn (vận đơn còn sống thì giữ).
        if (complete && existing != null && !order.IsDelivery)
            ClearStaleCarrierFields(order);
        // Đơn đã gắn phiên bàn: bàn do máy chủ quản (chuyển / tách / gộp bàn). Máy cầm giỏ cũ gửi bàn cũ
        // không được kéo đơn về bàn cũ — trước đây thanh toán xong đóng nhầm phiên khách mới ngồi bàn cũ.
        if (order.ResourceSessionId == null)
        {
            order.ServiceResourceId = dto.ServiceResourceId ?? order.ServiceResourceId;
            order.ResourceSessionId = dto.ResourceSessionId ?? order.ResourceSessionId;
        }
        else
        {
            order.ServiceResourceId ??= dto.ServiceResourceId;
        }
        // Đơn mới mở từ bàn đã gắn chi nhánh → ghi về chi nhánh của bàn (như đơn QR tại bàn), không theo máy thu ngân.
        if (order.BranchId == null && order.ServiceResourceId is Guid tableId && SaleBranchScope().Branch != null)
            order.BranchId = await dbContext.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == tableId && r.StoreId == storeId)
                .Select(r => r.BranchId)
                .FirstOrDefaultAsync();
        order.ServiceStartedAt = dto.ServiceStartedAt ?? order.ServiceStartedAt;
        order.ServiceEndedAt = dto.ServiceEndedAt ?? order.ServiceEndedAt;
        if (complete && order.ServiceStartedAt.HasValue && !order.ServiceEndedAt.HasValue)
            order.ServiceEndedAt = now;
        if (dto.PriceListId.HasValue)
        {
            var pl = await dbContext.PosPriceLists.AsNoTracking()
                .FirstOrDefaultAsync(x => x.Id == dto.PriceListId && x.StoreId == storeId && x.Deleted == null);
            if (pl == null && offlinePaid)
                offlineIssues.Add($"bảng giá «{dto.PriceListName}» đã bị xóa");
            else if (pl == null)
                return (null, null, "Bảng giá không hợp lệ");
            // Bảng giá đã tắt / hết hạn (máy cũ, đơn offline còn giữ id «Khai trương −30%») không được chọn mới. Đơn đã
            // gắn sẵn bảng đó từ trước (mở trước lúc hết hạn) thì giữ.
            var plDay = (complete ? saleAt : (order.SaleDate ?? now)).AddHours(7).Date;
            // Đơn offline đã thu tiền: bảng giá có hiệu lực lúc bán (tắt sau đó) vẫn nhận — trước đây trả 400, đơn kẹt mãi.
            if (pl != null)
            {
                if (order.PriceListId != pl.Id && !offlinePaid && (!pl.IsActive || !PosPriceListResolver.IsApplicableOn(pl, plDay)))
                    return (null, null, $"Bảng giá «{pl.Name}» đã tắt hoặc không áp dụng ngày này — chọn bảng giá khác");
                order.PriceListId = pl.Id;
                order.PriceListName = pl.Name;
            }
        }
        else
        {
            // Ngày bán theo giờ VN (giờ lưu là UTC) — bảng giá theo ngày áp đúng cả 0h–7h sáng.
            var saleDay = (complete ? saleAt : (order.SaleDate ?? now)).AddHours(7).Date;
            var candidates = await dbContext.PosPriceLists.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive)
                .ToListAsync();
            var defaultPl = PosPriceListResolver.PickDefault(candidates, saleDay);
            if (defaultPl != null)
            {
                order.PriceListId = defaultPl.Id;
                order.PriceListName = defaultPl.Name;
            }
            else
            {
                order.PriceListName = string.IsNullOrWhiteSpace(dto.PriceListName)
                    ? "Bảng giá chung"
                    : dto.PriceListName.Trim();
            }
        }
        (order.PromotionsJson, order.PromotionDiscount) =
            await PosPromotionsController.SanitizeForStoreAsync(dbContext, storeId, dto.PromotionsJson);
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = CurrentUserEmail;

        Dictionary<string, decimal>? priceOverrides = null;
        if (order.PriceListId.HasValue)
        {
            priceOverrides = await PosPriceListResolver.LoadOverridesAsync(
                dbContext, storeId, order.PriceListId.Value, productIds: productIds);
        }

        var lines = new List<PosSaleOrderLine>();
        decimal subTotal = 0;
        decimal lineDiscountTotal = 0;

        // Pause phiên bàn — trừ khỏi phút tính giờ (draft + thanh toán).
        var sessionPauseAccum = 0;
        string? sessionPauseLog = null;
        DateTime? sessionPausedAt = null;
        PosResourceSession? billingSession = null;
        if (order.ResourceSessionId.HasValue)
        {
            billingSession = await dbContext.PosResourceSessions.AsTracking()
                .FirstOrDefaultAsync(s => s.Id == order.ResourceSessionId
                    && s.StoreId == storeId && s.Deleted == null);
        }
        else if (order.SplitFromOrderId == null && order.ServiceResourceId.HasValue)
        {
            billingSession = await dbContext.PosResourceSessions.AsTracking()
                .Where(s => s.ResourceId == order.ServiceResourceId
                    && s.StoreId == storeId && s.Deleted == null
                    && (s.Status == PosResourceSessionStatus.Open
                        || s.Status == PosResourceSessionStatus.Paused))
                .OrderByDescending(s => s.StartedAt)
                .FirstOrDefaultAsync();
        }
        if (billingSession != null)
        {
            if (complete)
                PosServiceBillingHelper.FinalizeOpenPause(billingSession, DateTime.UtcNow);
            sessionPauseAccum = billingSession.AccumulatedPauseMinutes;
            sessionPauseLog = billingSession.PauseLogJson;
            if (!complete && billingSession.Status == PosResourceSessionStatus.Paused)
                sessionPausedAt = billingSession.PausedAt;
        }

        // Dịch vụ tính giờ (karaoke / bi-a / phòng giờ): phút tính tiền do MÁY CHỦ tính từ mốc giờ — trước đây nhận thẳng
        // durationMinutes máy bán gửi (hát 95 phút, gửi 30 → tính 60.000 thay vì 105.000). Chỉ người có quyền sửa giá
        // (quản lý chỉnh giờ khách) và đơn offline đồng bộ sau (máy chủ không biết giờ thật) mới dùng số phút gửi lên.
        var trustClientMinutes = allowManualPriceOverride || PosOfflineSaleRules.NormalizeNo(dto.OfflineNo) != null;
        // Mốc giờ đã lưu theo TỪNG dòng (cùng món có thể có nhiều dòng: gộp 2 bàn bi-a mở 14h và 15h). Trước đây gom
        // theo món rồi lấy Min(bắt đầu)/Max(dừng) áp cho mọi dòng → dòng bàn 15h bị tính từ 14h; một dòng đã dừng thì
        // dòng kia cũng nhận mốc dừng đó (thu thiếu). Mỗi dòng gửi lên khớp với dòng đã lưu có mốc bắt đầu gần nhất.
        var storedTimed = new Dictionary<(Guid ProductId, Guid? VariantId),
            List<(DateTime? Start, DateTime? End, int PauseMinutes, DateTime? PausedAt)>>();
        // Lần lưu trước của đơn — giới hạn số phút tạm dừng máy bán được cộng thêm (không quá thời gian đã trôi qua).
        DateTime? lastSavedAt = null;
        if (existing != null)
        {
            var ee = dbContext.Entry(existing);
            lastSavedAt = ee.State == EntityState.Detached
                ? existing.UpdatedAt ?? existing.CreatedAt
                : ee.Property(x => x.UpdatedAt).OriginalValue ?? existing.CreatedAt;
        }
        if (!trustClientMinutes && existing != null)
        {
            var rows = await dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.SaleOrderId == existing.Id && l.Deleted == null && l.ServiceStartedAt != null)
                .Select(l => new { l.ProductId, l.VariantId, l.ServiceStartedAt, l.ServiceEndedAt, l.ServicePauseMinutes, l.ServicePausedAt })
                .ToListAsync();
            foreach (var g in rows.GroupBy(r => (r.ProductId, r.VariantId)))
                storedTimed[g.Key] = g.OrderBy(r => r.ServiceStartedAt)
                    .Select(r => (r.ServiceStartedAt, r.ServiceEndedAt, r.ServicePauseMinutes, r.ServicePausedAt)).ToList();
        }
        (DateTime? Start, DateTime? End, int PauseMinutes, DateTime? PausedAt)? TakeStoredTimed(Guid productId, Guid? variantId, DateTime? clientStart)
        {
            if (!storedTimed.TryGetValue((productId, variantId), out var list) || list.Count == 0) return null;
            var idx = 0;
            if (clientStart is DateTime cs)
            {
                var best = double.MaxValue;
                for (var i = 0; i < list.Count; i++)
                {
                    var d = list[i].Start is DateTime ss ? Math.Abs((ss - cs).TotalSeconds) : double.MaxValue / 2;
                    if (d < best) { best = d; idx = i; }
                }
            }
            var hit = list[idx];
            list.RemoveAt(idx);
            return hit;
        }

        // App cũ không gửi %: dòng còn đúng số tiền giảm cũ thì vẫn là giảm theo % đã đặt; mỗi dòng cũ chỉ nhận một lần.
        var oldRates = prior?.Rates?.ToList() ?? [];
        decimal? RateOf(SaleLineDto line, Guid? variantId, Guid? unitId, decimal amount)
        {
            if (line.DiscountPercent is { } sent) return PosOrderDiscountHelper.Rate(sent);
            var old = oldRates.Find(r => r.Item == (line.ProductId, variantId, unitId) && r.Discount == amount);
            if (old != null) oldRates.Remove(old);
            return old?.Percent;
        }

        // Đơn offline đồng bộ sau: giá topping theo bản lưu trên máy lúc bán — không chặn.
        if (!allowManualPriceOverride
            && !(complete && PosOfflineSaleRules.NormalizeNo(dto.OfflineNo) != null)
            && !await ToppingPricesAllowedAsync(dbContext, storeId, dto.Lines.Select(l => l.ToppingsJson), prior?.ToppingPrices))
            return (null, null, PriceOverrideDeniedMessage);

        foreach (var line in dto.Lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p))
                return (null, null, "Hàng hóa không hợp lệ hoặc đã ngừng kinh doanh");

            PosProductVariant? soldVariant = null;
            if (line.VariantId.HasValue)
            {
                if (!variants.TryGetValue(line.VariantId.Value, out soldVariant))
                    return (null, null, "Biến thể hàng hóa không hợp lệ");
            }

            var catalogPrice = soldVariant?.BasePrice ?? p.BasePrice;
            // Dịch vụ tính giờ: SL là giờ / phút / block → ĐVT theo cách tính (dữ liệu cũ còn «Cái»).
            string? unitName = PosServiceBillingHelper.IsTimed(p.ServiceBillingMode)
                ? PosServiceBillingMath.TimedUnitName(p.ServiceBillingMode, p.BaseUnitName)
                : p.BaseUnitName;
            var lineName = soldVariant != null ? $"{p.Name} — {soldVariant.Name}" : p.Name;

            // Dịch vụ tính giờ không bán theo ĐVT quy đổi: dòng ĐVT cũ («Giờ» giá 5.000 trên dịch vụ tính block)
            // làm hóa đơn ghi «17 Giờ × 5.000» trong khi 17 là số block — luôn lấy giá + ĐVT theo cách tính.
            // Chỉ giữ ĐVT thuộc đúng hàng này: id ĐVT của hàng / cửa hàng khác bị bỏ, nếu không hệ số quy đổi
            // của nó sẽ trừ kho sai (bán 100 trừ 1, hoặc trừ 10.000).
            Guid? resolvedUnitId = null;
            if (line.UnitId.HasValue && !PosServiceBillingHelper.IsTimed(p.ServiceBillingMode))
            {
                if (unitsById.TryGetValue(line.UnitId.Value, out var unit) && unit.ProductId == p.Id)
                {
                    resolvedUnitId = unit.Id;
                    unitName = unit.UnitName;
                    catalogPrice = unit.BasePrice;
                }
            }
            else if (soldVariant?.AttributeJson != null && !PosServiceBillingHelper.IsTimed(p.ServiceBillingMode))
            {
                try
                {
                    using var doc = System.Text.Json.JsonDocument.Parse(soldVariant.AttributeJson);
                    if (doc.RootElement.TryGetProperty("_unit", out var uEl))
                        unitName = uEl.GetString();
                }
                catch { /* ignore */ }
            }

            // Bảng giá thắng khi có override; cho phép sửa tay qua UnitPrice khi không có dòng giá.
            var listPrice = priceOverrides == null
                ? null
                : PosPriceListResolver.ResolvePrice(
                    priceOverrides, p.Id, line.VariantId, line.UnitId,
                    unitOnlyVariant: soldVariant != null && PosVariantStockHelper.IsUnitOnlyVariant(soldVariant.AttributeJson));
            if (!allowManualPriceOverride
                && !offlinePaid
                && listPrice == null
                && line.UnitPrice.HasValue
                && Math.Abs(line.UnitPrice.Value - catalogPrice) > 0.009m
                && !(prior != null
                     && prior.Lines.TryGetValue((line.ProductId, line.VariantId, line.UnitId), out var pp)
                     && Math.Abs(line.UnitPrice.Value - pp.Price) <= 0.009m))
            {
                return (null, null, PriceOverrideDeniedMessage);
            }
            var unitPrice = listPrice ?? line.UnitPrice ?? catalogPrice;
            // Đơn offline đã thu tiền theo giá lưu trên máy lúc bán: chủ đổi giá / bảng giá trước khi đồng bộ thì trước đây
            // bị 403 mãi (tiền trong két, không có đơn, không trừ kho) hoặc lưu giá mới → đơn «còn nợ» phần chênh.
            if (offlinePaid && line.UnitPrice.HasValue)
                unitPrice = line.UnitPrice.Value;
            // Người có quyền sửa giá đã sửa tay (giá gửi lên khác cả giá bảng lẫn giá gốc) → giữ giá sửa tay như app
            // đang hiển thị. Trước đây giá bảng luôn thắng: app thu 40.000đ, máy chủ lưu 45.000đ → đơn còn nợ 5.000đ.
            // Giá gửi lên bằng giá gốc (app cũ chưa biết bảng giá) thì vẫn theo bảng giá.
            if (allowManualPriceOverride && listPrice != null && line.UnitPrice.HasValue
                && Math.Abs(line.UnitPrice.Value - listPrice.Value) > 0.009m
                && Math.Abs(line.UnitPrice.Value - catalogPrice) > 0.009m)
                unitPrice = line.UnitPrice.Value;
            // Giá âm hạ tổng đơn mà không qua quyền giảm giá; trả hàng dòng đó lại làm tăng tổng đơn.
            if (unitPrice < 0)
                return (null, null, $"Đơn giá «{p.Name}» không được âm");

            var grossLine = unitPrice * line.Qty;
            var discAmt = Math.Max(0, Math.Min(line.DiscountAmount, grossLine));
            var lineQty = line.Qty;
            decimal lineTotal;
            int? durationMinutes = line.DurationMinutes;
            int? billableMinutes = line.BillableMinutes;
            DateTime? lineStarted = line.ServiceStartedAt;
            DateTime? lineEnded = line.ServiceEndedAt;
            var linePauseMin = Math.Max(0, line.ServicePauseMinutes);
            DateTime? linePausedAt = line.ServicePausedAt;

            // Topping: cộng vào thành tiền, không gộp vào UnitPrice (tránh nhân đôi khi đọc lại).
            decimal toppingExtra = 0;
            string? toppingsJson = string.IsNullOrWhiteSpace(line.ToppingsJson)
                ? null
                : line.ToppingsJson.Trim();
            if (!string.IsNullOrWhiteSpace(toppingsJson))
            {
                try
                {
                    using var doc = System.Text.Json.JsonDocument.Parse(toppingsJson);
                    if (doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Array)
                    {
                        foreach (var el in doc.RootElement.EnumerateArray())
                        {
                            if (!(el.TryGetProperty("price", out var pEl) ||
                                  el.TryGetProperty("Price", out pEl)))
                                continue;
                            var unit = pEl.GetDecimal();
                            if (unit < 0)
                                return (null, null, $"Giá topping của «{p.Name}» không được âm");
                            var qty = 1m;
                            if ((el.TryGetProperty("qty", out var qEl) ||
                                 el.TryGetProperty("Qty", out qEl)) &&
                                qEl.TryGetDecimal(out var q) && q > 0)
                                qty = q;
                            toppingExtra += unit * qty;
                        }
                    }
                }
                catch { /* ignore bad json */ }
            }
            // Tiền làm tròn đến đồng — khớp màn bán (hàng cân / giảm % không để số lẻ).
            grossLine = Math.Round((unitPrice + toppingExtra) * line.Qty, 0, MidpointRounding.AwayFromZero);
            discAmt = Math.Round(Math.Max(0, Math.Min(line.DiscountAmount, grossLine)), 0, MidpointRounding.AwayFromZero);

            var isTimedService = p.ProductType == PosProductType.Service
                && PosServiceBillingHelper.IsTimed(p.ServiceBillingMode);
            if (isTimedService && !trustClientMinutes)
            {
                var nowUtc = DateTime.UtcNow;
                var st = TakeStoredTimed(line.ProductId, line.VariantId, lineStarted);
                if (st is { } stv)
                {
                    // Mốc bắt đầu đã lưu không cho máy bán dời muộn đi; đã dừng giờ thì giữ mốc dừng đã lưu.
                    if (stv.Start.HasValue) lineStarted = stv.Start;
                    // «Tính tiếp» sau khi đã kết thúc dòng: máy bán bỏ mốc kết thúc (hoặc gửi mốc mới lúc chốt) và cộng
                    // khoảng nghỉ vào phút dừng. Trước đây mốc kết thúc đã lưu luôn thắng → giờ chơi tiếp không tính
                    // (màn bán thu 120.000đ, đơn ghi 30.000đ, két thừa tiền). Phút dừng vẫn chỉ được tăng tối đa bằng
                    // thời gian từ mốc kết thúc cũ → không dùng được để bớt giờ.
                    var resumed = stv.End.HasValue
                        && (lineEnded == null || lineEnded > stv.End.Value.AddMinutes(1))
                        && linePauseMin > stv.PauseMinutes;
                    if (stv.End.HasValue && !resumed) lineEnded = stv.End;
                    // Phút tạm dừng: trước đây nhận thẳng số máy bán gửi → gửi «tạm dừng 90 phút» là bớt 90 phút tiền giờ.
                    // Chỉ cho tăng tối đa bằng thời gian trôi qua từ lần lưu trước; mốc đang dừng đã lưu thì giữ.
                    // Đang dừng (đã lưu mốc) → được cộng đến hết khoảng dừng đó; không → tới lần lưu trước.
                    var growFrom = stv.PausedAt ?? (resumed ? stv.End : lastSavedAt);
                    var grow = growFrom.HasValue
                        ? (int)Math.Ceiling(Math.Max(0, (nowUtc - growFrom.Value).TotalMinutes)) + 1
                        : 0;
                    linePauseMin = Math.Min(linePauseMin, Math.Max(0, stv.PauseMinutes) + grow);
                    if (stv.PausedAt.HasValue && linePausedAt.HasValue) linePausedAt = stv.PausedAt;
                }
                else
                {
                    // Dòng mới: không có tạm dừng cũ.
                    linePauseMin = 0;
                }
                // Mốc bắt đầu tạm dừng mới phải là «vừa bấm» — lùi xa về trước là bớt giờ.
                if (linePausedAt.HasValue && (st is not { PausedAt: not null })
                    && (linePausedAt < nowUtc.AddMinutes(-5) || linePausedAt > nowUtc))
                    linePausedAt = nowUtc;
                if (lineStarted > nowUtc) lineStarted = nowUtc;
                // Bấm «dừng giờ» gửi mốc vừa xong; mốc dừng lùi xa về trước thì bỏ (tính tới lúc chốt).
                if (lineEnded.HasValue && (st is not { } st2 || st2.End == null)
                    && (lineEnded < nowUtc.AddMinutes(-5) || lineEnded > nowUtc))
                    lineEnded = null;
            }

            // Cửa hàng tắt «Tính tiền theo giờ» mà dòng chưa bấm «Bắt đầu» → không tính giờ, giữ SL nhập tay.
            if (isTimedService
                && TimedLineStart(lineStarted, order.ServiceStartedAt, sellSettings) is DateTime started)
            {
                if (!trustClientMinutes) durationMinutes = null;
                var ended = lineEnded ?? (complete ? DateTime.UtcNow : (DateTime?)null);
                // Tạm dừng riêng của dòng cộng với tạm dừng cả bàn; đang dừng lấy mốc sớm hơn.
                DateTime? pauseFrom = sessionPausedAt;
                if (linePausedAt is DateTime lp && (pauseFrom == null || lp < pauseFrom)) pauseFrom = lp;
                var sessionPauseForLine = PosServiceBillingMath.SessionPauseOverlapMinutes(
                    sessionPauseLog, sessionPauseAccum, started, ended ?? DateTime.UtcNow) ?? sessionPauseAccum;
                var elapsed = PosServiceBillingHelper.CalcElapsedMinutes(
                    started, ended, sessionPauseForLine + linePauseMin, pauseFrom);
                if (durationMinutes is null or <= 0) durationMinutes = elapsed;
                billableMinutes = PosServiceBillingHelper.CalcBillableMinutes(
                    durationMinutes ?? elapsed,
                    p.ServiceBillingMode,
                    p.MinBillMinutes,
                    p.BillRoundMinutes,
                    p.GraceMinutes,
                    p.RoundAfterMinutes);
                var included = p.OpeningMinutes is > 0 ? p.OpeningMinutes.Value : 0;
                var extra = Math.Max(0, billableMinutes.Value - included);
                lineQty = extra <= 0
                    ? 0
                    : PosServiceBillingHelper.CalcBillableQty(
                        p.ServiceBillingMode, extra, extra, p.BillRoundMinutes);
                if (p.ServiceBillingMode == PosServiceBillingMode.PerDay && hotelPolicy.NightMode)
                    lineQty = PosHotelNightMath.Nights(started, ended ?? DateTime.UtcNow, hotelPolicy);
                lineStarted ??= started;
                if (complete) lineEnded ??= ended ?? DateTime.UtcNow;
                // Khung giờ đặc biệt (giờ vàng / giờ khuya…) cộng / trừ thêm — khách sạn tính đêm không áp.
                var surcharge = p.ServiceBillingMode == PosServiceBillingMode.PerDay
                    ? 0m
                    : PosServiceBillingMath.TimeSurchargeAmount(
                        p.ServiceBillingMode, started, billableMinutes.Value, unitPrice,
                        p.OpeningMinutes, p.BillRoundMinutes, p.GraceMinutes, p.TimeSurchargesJson,
                        PosServiceBillingMath.ParsePauseLog(sessionPauseLog, sessionPauseAccum));
                grossLine = Math.Max(0, Math.Round(
                    p.OpeningFee + PosServiceBillingMath.TimedAmount(p.ServiceBillingMode, lineQty, unitPrice + toppingExtra)
                    + surcharge, 0, MidpointRounding.AwayFromZero));
                discAmt = Math.Round(Math.Max(0, Math.Min(line.DiscountAmount, grossLine)), 0, MidpointRounding.AwayFromZero);
                lineTotal = grossLine - discAmt;
            }
            else
            {
                lineTotal = grossLine - discAmt;
            }

            // Dòng giảm theo % trên đơn tạm: máy chủ tính lại trên thành tiền của nó (vừa gộp món máy khác gọi thêm, giờ hát
            // chạy tiếp). Lúc thu tiền giữ đúng số khách đã trả; app cũ không gửi % thì giữ số tiền của nó (như giảm giá đơn).
            var percent = RateOf(line, soldVariant?.Id, resolvedUnitId, discAmt);
            if (!complete && line.DiscountPercent is > 0)
            {
                discAmt = PosLineDiscountHelper.On(percent, order.PromotionDiscount > 0 ? discAmt : 0, grossLine, grossLine);
                lineTotal = grossLine - discAmt;
            }

            subTotal += grossLine;
            lineDiscountTotal += discAmt;
            var kitchenSent = line.KitchenSentQty is > 0
                ? Math.Min(line.KitchenSentQty.Value, lineQty)
                : 0;
            lines.Add(new PosSaleOrderLine
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                SaleOrderId = order.Id,
                ProductId = p.Id,
                VariantId = soldVariant?.Id,
                ProductName = lineName,
                UnitName = unitName,
                UnitId = resolvedUnitId,
                Qty = lineQty,
                UnitPrice = unitPrice,
                DiscountAmount = discAmt,
                DiscountPercent = percent,
                LineTotal = lineTotal,
                LineNote = string.IsNullOrWhiteSpace(line.LineNote) ? null : line.LineNote.Trim(),
                ToppingsJson = toppingsJson,
                DurationMinutes = durationMinutes,
                BillableMinutes = billableMinutes,
                ServiceStartedAt = lineStarted,
                ServiceEndedAt = lineEnded,
                ServicePausedAt = lineEnded == null ? linePausedAt : null,
                ServicePauseMinutes = linePauseMin,
                AssignedEmployeeId = line.AssignedEmployeeId
                    ?? line.StaffAssignments?.FirstOrDefault(a => a.ComponentProductId == null)?.AssignedEmployeeId,
                StaffAssignmentsJson = PosStaffCommissionHelper.SerializeAssignments(line.StaffAssignments),
                KitchenSentQty = kitchenSent,
                KitchenSentAt = kitchenSent > 0 ? DateTime.UtcNow : null,
                // Phiên order do máy bán gán khi báo bếp (giữ nguyên qua mỗi lần autosave dựng lại dòng).
                KitchenRound = Math.Max(0, line.KitchenRound ?? 0),
                KitchenSentContent = kitchenSent > 0 ? line.KitchenSentContent : null,
                IsActive = true,
                // Người gọi món (bếp xong món báo người này). Tài khoản không có email → tên đăng nhập; trước đây thành «API».
                CreatedBy = string.IsNullOrEmpty(CurrentUserEmail)
                    ? User.FindFirst(ClaimTypeNames.UserName)?.Value
                    : CurrentUserEmail,
            });
        }

        // Đơn tạm giảm theo %: máy chủ có thể vừa gộp món máy khác gọi thêm → tính trên đủ món. Lúc thu tiền giữ đúng số
        // khách đã trả. App cũ không gửi % thì giữ số tiền của nó, kẻo lần lưu sau gửi lại số cũ bị hiểu là vừa sửa.
        var goods = subTotal - lineDiscountTotal;
        if (!complete && dto.DiscountPercent is > 0) order.Discount = PosOrderDiscountHelper.On(order, goods);

        // Khuyến mãi máy chủ tự tính: chặn mức giảm của người không có quyền, và là trần cho «tiền khuyến mãi» máy bán khai
        // (gắn id chương trình bất kỳ + số tiền tùy ý → giảm tay 500k thành «khuyến mãi», tắt cảnh báo giảm giá lớn).
        PosPromotionEngine.Result? serverPromo = null;
        // Đơn offline đã thu tiền: khuyến mãi áp lúc bán có thể đã hết giờ khi đồng bộ → không lấy trần theo giờ hiện tại.
        if (!string.IsNullOrWhiteSpace(order.PromotionsJson) && allowDiscount && !offlinePaid)
        {
            var pbctx = ZKTecoADMS.Api.Controllers.Base.BranchScopeExtensions.BranchContext(HttpContext);
            var pBranch = order.BranchId ?? pbctx?.HeadquarterBranchId;
            var activePromos = await PosPromotionEngine.LoadAsync(dbContext, storeId,
                branchFilter: pbctx is { StoreUsesBranches: true }
                    ? p => PosPromotionsController.AppliesToBranch(p, pBranch)
                    : null);
            serverPromo = activePromos.Count == 0
                ? new PosPromotionEngine.Result()
                : PosPromotionEngine.ComputeTolerant(activePromos, lines.Select((l, i) =>
                {
                    var prodRow = products[l.ProductId];
                    var barcode = l.VariantId.HasValue && variants.TryGetValue(l.VariantId.Value, out var vv)
                        ? vv.Barcode ?? prodRow.Barcode
                        : prodRow.Barcode;
                    return new PosPromotionEngine.Line(
                        i.ToString(), l.ProductId, prodRow.CategoryId, !string.IsNullOrWhiteSpace(barcode),
                        l.Qty, l.LineTotal + l.DiscountAmount);
                }).ToList(), dto.CustomerId.HasValue);
        }

        if (!allowDiscount)
        {
            // Không có quyền giảm giá: chỉ cho phần giảm do khuyến mãi tự áp (server tự tính lại)
            // + phần giảm đã có sẵn trên đơn (quản lý giảm trước đó). Sai lệch ≤ 1đ do làm tròn.
            // Chương trình chỉ dành cho chi nhánh khác không được dùng để hợp thức mức giảm (thu ngân không có quyền
            // giảm giá gửi mức giảm của chương trình chi nhánh A khi bán ở chi nhánh B).
            var promoBctx = ZKTecoADMS.Api.Controllers.Base.BranchScopeExtensions.BranchContext(HttpContext);
            var promoBranch = order.BranchId ?? promoBctx?.HeadquarterBranchId;
            var promos = await PosPromotionEngine.LoadAsync(dbContext, storeId,
                branchFilter: promoBctx is { StoreUsesBranches: true }
                    ? p => PosPromotionsController.AppliesToBranch(p, promoBranch)
                    : null);
            var promo = new PosPromotionEngine.Result();
            if (promos.Count > 0)
            {
                var promoLines = lines.Select((l, i) =>
                {
                    var prodRow = products[l.ProductId];
                    var barcode = l.VariantId.HasValue && variants.TryGetValue(l.VariantId.Value, out var vv)
                        ? vv.Barcode ?? prodRow.Barcode
                        : prodRow.Barcode;
                    return new PosPromotionEngine.Line(
                        i.ToString(), l.ProductId, prodRow.CategoryId, !string.IsNullOrWhiteSpace(barcode),
                        l.Qty, l.LineTotal + l.DiscountAmount);
                }).ToList();
                promo = PosPromotionEngine.ComputeTolerant(promos, promoLines, dto.CustomerId.HasValue);
            }
            foreach (var over in LineDiscountsOverLimit(dto.Lines, lines, promo, prior))
            {
                if (!offlinePaid) return (null, null, DiscountDeniedMessage);
                offlineIssues.Add($"giảm giá dòng {over:#,0}đ vượt quyền người bán (khuyến mãi lúc đồng bộ không còn)");
            }
            // Đơn: phần giảm tay đã duyệt ≈ giảm đơn cũ − khuyến mãi cũ (ước thấp khi có KM dòng → không bao giờ nới thêm);
            // giữ nguyên mức cũ luôn được. Đã duyệt theo % thì món gọi thêm cũng được giảm.
            var priorBill = prior?.Discount ?? 0;
            var priorManualBill = Math.Max(priorBill - Math.Min(prior?.PromotionDiscount ?? 0, priorBill),
                PosOrderDiscountHelper.Share(prior?.DiscountPercent, goods));
            if (order.Discount > Math.Max(promo.BillDiscount + priorManualBill, priorBill) + 1m)
            {
                if (!offlinePaid) return (null, null, DiscountDeniedMessage);
                offlineIssues.Add($"giảm giá đơn {order.Discount:#,0}đ vượt quyền người bán");
            }
            // Bớt món rồi khai mức % cao hơn mức đã duyệt: tiền chưa vượt, nhưng ghi lại mức đó thì gọi thêm món là vượt.
            if (order.DiscountPercent > (prior?.DiscountPercent ?? 0)) order.DiscountPercent = null;
            serverPromo = promo;
        }
        if (order.PromotionDiscount > 0)
        {
            var cap = lineDiscountTotal + Math.Max(0, order.Discount);
            if (serverPromo != null)
                cap = Math.Min(cap, serverPromo.LineDiscount.Values.Sum() + serverPromo.BillDiscount);
            if (order.PromotionDiscount > cap + 1m)
                order.PromotionDiscount = Math.Max(0, cap);
        }

        order.SubTotal = subTotal;
        var merchandise = goods - order.Discount;
        if (merchandise < 0) merchandise = 0;

        var voucherApply = await PosCustomerFinanceHelper.TryApplyVoucherAsync(
            dbContext, storeId, dto.VoucherCode, merchandise, dto.CustomerId);
        if (voucherApply?.Error != null)
            return (null, null, voucherApply.Error);
        decimal voucherDiscount = 0;
        PosVoucher? appliedVoucher = null;
        if (voucherApply != null)
        {
            appliedVoucher = voucherApply.Voucher;
            voucherDiscount = voucherApply.DiscountAmount;
            order.VoucherId = appliedVoucher.Id;
            order.VoucherCode = appliedVoucher.Code;
            order.VoucherDiscount = voucherDiscount;
        }
        else
        {
            order.VoucherId = null;
            order.VoucherCode = null;
            order.VoucherDiscount = 0;
        }

        var afterVoucher = merchandise - voucherDiscount;
        var loyaltyRates = PosCustomerFinanceHelper.ResolveRates(sellSettings);
        if (dto.PointsToRedeem > 0)
        {
            if (!dto.CustomerId.HasValue)
                return (null, null, "Cần chọn khách hàng để đổi điểm");
            var ptCust = await dbContext.PosCustomers.AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == dto.CustomerId && c.StoreId == storeId && c.Deleted == null);
            if (ptCust == null) return (null, null, "Khách hàng không hợp lệ");
            var (ptDisc, ptRedeem, ptErr) = PosCustomerFinanceHelper.CalcPointsRedeem(
                dto.PointsToRedeem, ptCust.PointBalance, afterVoucher, loyaltyRates);
            if (ptErr != null) return (null, null, ptErr);
            order.PointsRedeemed = ptRedeem;
            order.PointsDiscount = ptDisc;
        }
        else
        {
            order.PointsRedeemed = 0;
            order.PointsDiscount = 0;
        }

        order.Total = Math.Max(0, afterVoucher - order.PointsDiscount);
        // Giá đã gồm thuế: không lưu VatAmount tách (tránh PayableTotal/in cộng thêm).
        {
            var sellTaxMode = QrOrderTaxHelper.Resolve(sellSettings?.ExtraJson, null).Mode;
            // Đơn offline: thuế theo chế độ máy dùng lúc bán (khách đã trả cả thuế) — đổi sang «giá gồm thuế» sau đó
            // không được cắt phần thuế đã thu.
            order.VatAmount = (sellTaxMode is "included" or "none") && !(offlinePaid && dto.VatAmount > 0)
                ? 0
                : Math.Round(Math.Max(0, dto.VatAmount), 0, MidpointRounding.AwayFromZero);
        }
        if (dto.OrderVatExempt.HasValue) order.OrderVatExempt = dto.OrderVatExempt.Value;
        if (dto.OrderVatRate.HasValue) order.OrderVatRate = Math.Clamp(dto.OrderVatRate.Value, 0, 100);
        PosOrderSurchargeHelper.ApplyFromClient(order, dto.SurchargeAmount, dto.SurchargePercent);
        // Đơn tạm: máy chủ có thể vừa gộp món máy khác gọi thêm → phí theo % tính trên đủ món. Lúc thu tiền giữ đúng số
        // khách đã trả.
        if (!complete && dto.SurchargePercent is > 0) PosOrderSurchargeHelper.Rescale(order);
        order.DeliveryFee = Math.Round(Math.Max(0, dto.DeliveryFee), 0, MidpointRounding.AwayFromZero);
        order.PointsEarned = complete && dto.CustomerId.HasValue
            ? PosCustomerFinanceHelper.CalcPointsEarn(
                order.Total,
                lines.Select(l => new PosCustomerFinanceHelper.EarnLine(
                    l.LineTotal, products.TryGetValue(l.ProductId, out var ep) ? ep.LoyaltyPercent : null)).ToList(),
                loyaltyRates)
            : 0;

        var seatedDeposit = 0m;
        if (complete)
        {
            seatedDeposit = await dbContext.PosResourceReservations.AsNoTracking()
                .Where(x => x.DepositAppliedOrderId == order.Id
                    && x.DepositStatus == PosReservationDepositStatus.Applied)
                .SumAsync(x => (decimal?)x.DepositPaid) ?? 0;
        }

        var paymentInputs = dto.Payments?
            .Where(p => p.Amount > 0)
            .ToList() ?? [];
        if (paymentInputs.Count == 0 && dto.PaidAmount > seatedDeposit)
        {
            paymentInputs.Add(new SalePaymentInputDto(
                dto.PaidAmount - seatedDeposit,
                string.IsNullOrWhiteSpace(dto.PaymentMethod) ? "Tiền mặt" : dto.PaymentMethod.Trim()));
        }
        else if (paymentInputs.Count == 0 && dto.PaidAmount > 0 && seatedDeposit <= 0)
        {
            paymentInputs.Add(new SalePaymentInputDto(
                dto.PaidAmount,
                string.IsNullOrWhiteSpace(dto.PaymentMethod) ? "Tiền mặt" : dto.PaymentMethod.Trim()));
        }

        // Id tài khoản ngân hàng phải thuộc cửa hàng: id lạ (máy bán giữ danh sách cũ, tài khoản đã xóa) làm phiếu thu
        // gắn vào quỹ không tồn tại → biến mất khỏi mọi số dư quỹ. Bỏ id đó, phương thức suy từ nhãn dòng.
        var payBankIds = paymentInputs.Where(p => p.BankAccountId != null).Select(p => p.BankAccountId!.Value)
            .Distinct().ToList();
        if (payBankIds.Count > 0)
        {
            var known = (await dbContext.BankAccounts.AsNoTracking()
                    .Where(b => b.StoreId == storeId && b.Deleted == null && payBankIds.Contains(b.Id))
                    .Select(b => b.Id)
                    .ToListAsync())
                .ToHashSet();
            for (var i = 0; i < paymentInputs.Count; i++)
                if (paymentInputs[i].BankAccountId is Guid bid && !known.Contains(bid))
                    paymentInputs[i] = paymentInputs[i] with { BankAccountId = null };
        }

        // Khách đưa thừa (màn bán gửi «khách đưa», tiền thối lại cho khách): chỉ ghi nhận đúng số phải trả —
        // không thu thừa vào sổ quỹ / không làm âm công nợ. Đơn có cọc giữ logic cũ bên dưới.
        // «Thu luôn nợ cũ»: phần vượt (theo phương thức của dòng cuối) thành phiếu thu nợ sau khi hoàn thành đơn.
        var oldDebtPay = (Amount: 0m, Method: "Tiền mặt", BankAccountId: (Guid?)null);
        if (seatedDeposit <= 0 && paymentInputs.Count > 0)
        {
            var over = paymentInputs.Sum(p => p.Amount) - Math.Max(0m, order.PayableTotal);
            if (complete && dto.CollectOldDebt && order.CustomerId.HasValue && over > 0.005m)
            {
                // Phần dư nằm ở dòng tiền mặt (nếu có) — giống thứ tự cắt tiền thối bên dưới.
                var last = paymentInputs.LastOrDefault(IsCashLine) ?? paymentInputs[^1];
                oldDebtPay = (over, last.PaymentMethod, last.BankAccountId);
            }
            CutOverpay(paymentInputs, over);
        }
        else if (seatedDeposit > 0 && paymentInputs.Count > 0)
        {
            // Đơn có cọc: app mới gửi phần còn lại, app cũ gửi cả hóa đơn (gồm cọc) — đưa thừa theo kiểu nào thì
            // cắt về đúng kiểu đó; trước đây không cắt → PaidAmount = đưa thừa + cọc, nợ âm, quỹ thu dư.
            var sum0 = paymentInputs.Sum(p => p.Amount);
            var includesDeposit = sum0 >= order.PayableTotal - 0.05m;
            var target = includesDeposit
                ? Math.Max(0m, order.PayableTotal)
                : Math.Max(0m, order.PayableTotal - seatedDeposit);
            CutOverpay(paymentInputs, sum0 - target);
        }

        // Tiền thối là tiền mặt rút từ két → cắt dòng tiền mặt trước. Trước đây cắt từ dòng cuối: «Tiền mặt + CK»
        // (màn bán luôn để tiền mặt trước) ghi CK thiếu còn tiền mặt dư đúng bằng tiền thối.
        static void CutOverpay(List<SalePaymentInputDto> inputs, decimal over)
        {
            for (var pass = 0; pass < 2 && over > 0.005m; pass++)
            {
                for (var i = inputs.Count - 1; i >= 0 && over > 0.005m; i--)
                {
                    if (pass == 0 && !IsCashLine(inputs[i])) continue;
                    var cut = Math.Min(over, inputs[i].Amount);
                    inputs[i] = inputs[i] with { Amount = inputs[i].Amount - cut };
                    over -= cut;
                }
            }
            inputs.RemoveAll(p => p.Amount <= 0.005m);
        }

        static bool IsCashLine(SalePaymentInputDto p) =>
            PosFinanceSyncHelper.ParsePaymentMethod(p.PaymentMethod, p.BankAccountId) == PaymentMethodType.Cash;

        // Dòng «Tingee» màn bán không kèm id tài khoản → gắn tài khoản thật đã liên kết Tingee, giống khi webhook tự
        // hoàn tất đơn (trước đây hai đường ghi hai quỹ khác nhau cho cùng một loại tiền).
        if (complete && paymentInputs.Any(p => p.BankAccountId == null
                && string.Equals(p.PaymentMethod?.Trim(), "Tingee", StringComparison.OrdinalIgnoreCase)))
        {
            var tingeeSvc = HttpContext?.RequestServices
                .GetService(typeof(ZKTecoADMS.Api.Services.PaymentGateway.IPosTingeePaidOrderService))
                as ZKTecoADMS.Api.Services.PaymentGateway.IPosTingeePaidOrderService;
            var tingeeBank = tingeeSvc == null
                ? null
                : await tingeeSvc.ResolveReceiptBankIdAsync(storeId, HttpContext?.RequestAborted ?? default);
            if (tingeeBank != null)
            {
                for (var i = 0; i < paymentInputs.Count; i++)
                    if (paymentInputs[i].BankAccountId == null
                        && string.Equals(paymentInputs[i].PaymentMethod?.Trim(), "Tingee", StringComparison.OrdinalIgnoreCase))
                        paymentInputs[i] = paymentInputs[i] with { BankAccountId = tingeeBank };
            }
        }

        var paySum = paymentInputs.Sum(p => p.Amount);
        if (paymentInputs.Count > 0)
        {
            // App mới: payments = phần còn lại; app cũ: payments = cả hóa đơn (gồm cọc).
            var paymentsIncludeDeposit = seatedDeposit > 0 && paySum >= order.PayableTotal - 0.05m;
            order.PaidAmount = paymentsIncludeDeposit ? paySum : paySum + seatedDeposit;
            order.PaymentMethod = PosFinanceSyncHelper.FitPaymentMethodLabel(string.Join(" + ", paymentInputs.Select(p => p.PaymentMethod)));
        }
        else
        {
            order.PaidAmount = seatedDeposit > 0
                ? Math.Max(Math.Min(dto.PaidAmount, Math.Max(0m, order.PayableTotal)), seatedDeposit)
                : Math.Min(Math.Max(0m, dto.PaidAmount), Math.Max(0m, order.PayableTotal));
        }

        var paymentSync = paymentInputs
            .Select(p => new PosFinanceSyncHelper.SalePaymentSync(p.Amount, p.PaymentMethod, p.BankAccountId))
            .ToList();
        if (seatedDeposit > 0 && paySum >= order.PayableTotal - 0.05m)
            paymentSync = PosFinanceSyncHelper.SubtractAlreadyCashed(paymentSync, seatedDeposit);

        if (complete && plan != null)
        {
            var warrantyLines = dto.Lines
                .Where(l => products.TryGetValue(l.ProductId, out var wp) &&
                            PosSaleWarrantyHelper.NeedsRegistration(wp, l.WarrantyMonths))
                .Select(l => (l, products[l.ProductId]))
                .ToList();
            if (warrantyLines.Count > 0)
            {
                var warrantyErr = await PosSaleWarrantyHelper.ValidateSerialsAsync(
                    dbContext, storeId, warrantyLines, order.BranchId ?? saleBranch, saleHq);
                if (warrantyErr != null) return (null, null, warrantyErr);
            }

            order.BranchId ??= saleBranch;
            // Hạn mức nợ / đơn quá hạn (khi cửa hàng bật chặn) — trước khi trừ kho.
            if (await PosDebtPolicy.CheckSaleAsync(dbContext, storeId, order) is { } creditErr)
                return (null, null, creditErr);
            await PosSaleStockHelper.ApplySaleStockAsync(
                dbContext, storeId, order, lines, plan, CurrentUserEmail);
            await PosSaleStockHelper.UpdateCustomerOnSaleCompleteAsync(dbContext, storeId, order);
            if (order.CustomerId.HasValue)
            {
                var saleCustomer = await dbContext.PosCustomers.AsTracking()
                    .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
                if (saleCustomer != null)
                {
                    await PosCustomerFinanceHelper.ApplyPointsOnSaleCompleteAsync(
                        dbContext, storeId, order, saleCustomer, CurrentUserEmail);
                }
            }
            // Lượt dùng voucher tính cho mọi đơn (kể cả khách lẻ).
            if (appliedVoucher != null)
            {
                appliedVoucher.UsedCount += 1;
                appliedVoucher.UpdatedAt = DateTime.UtcNow;
            }
            await PosSellIndustryController.GrantSessionPacksOnSaleCompleteAsync(
                dbContext, storeId, order, lines, CurrentUserEmail);
            if (order.ResourceSessionId.HasValue)
            {
                var sess = await dbContext.PosResourceSessions.AsTracking()
                    .FirstOrDefaultAsync(s => s.Id == order.ResourceSessionId && s.StoreId == storeId
                        && s.Deleted == null);
                if (sess != null && sess.Status != PosResourceSessionStatus.Closed)
                {
                    PosServiceBillingHelper.FinalizeOpenPause(sess, DateTime.UtcNow);
                    sess.Status = PosResourceSessionStatus.Closed;
                    sess.EndedAt = DateTime.UtcNow;
                    sess.UpdatedAt = DateTime.UtcNow;
                    sess.UpdatedBy = CurrentUserEmail;

                    // Sau thanh toán → bàn cần dọn, không còn «đang dùng».
                    var table = await dbContext.PosServiceResources.AsTracking()
                        .FirstOrDefaultAsync(r => r.Id == sess.ResourceId && r.StoreId == storeId
                            && r.Deleted == null);
                    if (table != null)
                    {
                        table.NeedsCleaning = false;
                        table.UpdatedAt = DateTime.UtcNow;
                        table.UpdatedBy = CurrentUserEmail;
                    }
                }
            }
            // Phòng trường hợp ResourceSessionId null nhưng vẫn còn phiên mở trên bàn.
            // Đơn offline (bàn mở lúc mất mạng) không đóng phiên — bàn có thể đã được máy khác mở trên máy chủ.
            else if (order.SplitFromOrderId == null && order.ServiceResourceId.HasValue
                && PosOfflineSaleRules.NormalizeNo(dto.OfflineNo) == null)
            {
                // Không đóng phiên đang thuộc hóa đơn khác còn mở trên bàn (vd giỏ mở offline bị trùng bàn
                // lưu thành hóa đơn thứ 2 — thanh toán nó không được trả bàn của khách kia).
                var live = await dbContext.PosResourceSessions.AsTracking()
                    .Where(s => s.ResourceId == order.ServiceResourceId
                        && s.StoreId == storeId && s.Deleted == null
                        && (s.Status == PosResourceSessionStatus.Open
                            || s.Status == PosResourceSessionStatus.Paused)
                        && (s.SaleOrderId == null || s.SaleOrderId == order.Id
                            || !dbContext.PosSaleOrders.Any(o => o.Id == s.SaleOrderId && o.Deleted == null
                                && o.Status == PosSaleOrderStatus.Draft)))
                    .ToListAsync();
                foreach (var sess in live)
                {
                    PosServiceBillingHelper.FinalizeOpenPause(sess, DateTime.UtcNow);
                    sess.Status = PosResourceSessionStatus.Closed;
                    sess.EndedAt = DateTime.UtcNow;
                    sess.UpdatedAt = DateTime.UtcNow;
                    sess.UpdatedBy = CurrentUserEmail;
                }
                if (live.Count > 0)
                {
                    var table = await dbContext.PosServiceResources.AsTracking()
                        .FirstOrDefaultAsync(r => r.Id == order.ServiceResourceId && r.StoreId == storeId
                            && r.Deleted == null);
                    if (table != null)
                    {
                        table.NeedsCleaning = false;
                        table.UpdatedAt = DateTime.UtcNow;
                        table.UpdatedBy = CurrentUserEmail;
                    }
                }
            }
            // Đơn offline do tài khoản khác gửi lên: phiếu thu mang tên người bán (cùng cửa hàng) → tiền vào ca người bán.
            var receiptUserId = CurrentUserId;
            if (offlinePaid && dto.OfflineSellerUserId is Guid sellerId && sellerId != CurrentUserId
                && await dbContext.Users.AsNoTracking().AnyAsync(u => u.Id == sellerId && u.StoreId == storeId))
                receiptUserId = sellerId;
            await PosFinanceSyncHelper.SyncSaleOnCompleteAsync(
                dbContext, order, receiptUserId, paymentSync);
            if (oldDebtPay.Amount > 0 && order.CustomerId.HasValue)
            {
                var debtor = await dbContext.PosCustomers.AsTracking()
                    .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
                var take = Math.Min(oldDebtPay.Amount, debtor?.CurrentDebt ?? 0);
                if (debtor != null && take > 0.005m)
                {
                    var (debtPay, _) = await PosCustomerFinanceHelper.CollectDebtAsync(
                        dbContext, storeId, debtor, take, oldDebtPay.Method, DateTime.UtcNow,
                        $"Thu nợ cũ kèm đơn {order.OrderNo}", null, CurrentUserEmail);
                    if (debtPay != null)
                        await PosFinanceSyncHelper.SyncCustomerPaymentAsync(
                            dbContext, debtPay, debtor, CurrentUserId, oldDebtPay.BankAccountId);
                }
            }
            await PosSaleWarrantyHelper.RegisterOnSaleAsync(
                dbContext, storeId, order, lines, dto.Lines, products, CurrentUserEmail);

            // Báo hàng cần nhập SAU khi giao dịch ghi xong (FlushPendingLowStockAsync): gọi ở đây là đọc/ghi thông báo
            // trong giao dịch RepeatableRead đang giữ khóa dòng hàng → kéo dài giao dịch; lần thử lại vì xung đột thì
            // thông báo đã đẩy cho lần bị hủy.
            pendingLowStock = plan.Products.Values
                .Select(p => (p.Id, p.Name, p.OnHandQty, p.MinStockQty)).ToList();
            pendingLowStockBranch = order.BranchId;
        }

        if (complete && sellSettings?.RequireStaffOnService == true && !offlinePaid)
        {
            var staffErr = await PosStaffCommissionHelper.ValidateRequiredStaffAsync(
                dbContext, storeId, lines, products, true);
            if (staffErr != null) return (null, null, staffErr);
        }
        await PosStaffCommissionHelper.ReplaceLinesAsync(
            dbContext, storeId, order, lines, products, CurrentUserEmail);

        if (complete)
            PosOfflineSaleRules.Stamp(order, PosOfflineSaleRules.NormalizeNo(dto.OfflineNo), dto.OfflineAt,
                dto.OfflineDeviceKey);
        if (offlineIssues.Count > 0)
        {
            var issueNote = PosOfflineSaleRules.IssuePrefix + string.Join("; ", offlineIssues.Distinct());
            var full = string.IsNullOrWhiteSpace(order.Note) ? issueNote : order.Note.Trim() + " | " + issueNote;
            order.Note = full.Length > 500 ? full[..500] : full;
        }
        return (order, lines, null);
    }

    /// <summary>
    /// Sau thanh toán: đóng mọi phiên trên bàn + soft-delete draft sót
    /// (tránh Occupied / «chờ bếp» ghost khi đơn đã TT).
    /// </summary>
    async Task CloseResourceSessionForCompletedOrderAsync(Guid storeId, PosSaleOrder order)
    {
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;

        // Tách bill: chỉ đóng phiên gắn đúng đơn này (không có) — bàn gốc vẫn mở.
        if (order.SplitFromOrderId.HasValue)
        {
            await dbContext.PosResourceSessions
                .Where(s => s.SaleOrderId == order.Id && s.Deleted == null
                    && (s.Status == PosResourceSessionStatus.Open
                        || s.Status == PosResourceSessionStatus.Paused))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(x => x.Status, PosResourceSessionStatus.Closed)
                    .SetProperty(x => x.EndedAt, now)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by));
            return;
        }

        Guid? tableId = order.ServiceResourceId;

        if (order.ResourceSessionId.HasValue)
        {
            var sessResId = await dbContext.PosResourceSessions.AsNoTracking()
                .Where(s => s.Id == order.ResourceSessionId && s.Deleted == null)
                .Select(s => (Guid?)s.ResourceId)
                .FirstOrDefaultAsync();
            tableId ??= sessResId;
        }

        if (!tableId.HasValue)
        {
            tableId = await dbContext.PosResourceSessions.AsNoTracking()
                .Where(s => s.SaleOrderId == order.Id && s.Deleted == null)
                .OrderByDescending(s => s.StartedAt)
                .Select(s => (Guid?)s.ResourceId)
                .FirstOrDefaultAsync();
        }

        // 1) Đóng mọi phiên Open/Paused gắn đơn này.
        await dbContext.PosResourceSessions
            .Where(s => s.SaleOrderId == order.Id && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .ExecuteUpdateAsync(s => s
                .SetProperty(x => x.Status, PosResourceSessionStatus.Closed)
                .SetProperty(x => x.EndedAt, now)
                .SetProperty(x => x.UpdatedAt, now)
                .SetProperty(x => x.UpdatedBy, by));

        if (order.ResourceSessionId.HasValue)
        {
            await dbContext.PosResourceSessions
                .Where(s => s.Id == order.ResourceSessionId && s.Deleted == null
                    && s.Status != PosResourceSessionStatus.Closed)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(x => x.Status, PosResourceSessionStatus.Closed)
                    .SetProperty(x => x.EndedAt, now)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by));
        }

        if (tableId.HasValue)
        {
            // 2) Đóng toàn bộ phiên còn mở trên bàn (Holding / draft khác).
            await dbContext.PosResourceSessions
                .Where(s => s.ResourceId == tableId && s.Deleted == null
                    && (s.Status == PosResourceSessionStatus.Open
                        || s.Status == PosResourceSessionStatus.Paused))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(x => x.Status, PosResourceSessionStatus.Closed)
                    .SetProperty(x => x.EndedAt, now)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by));

            // 3) Dọn Draft khác còn gắn bàn: nháp trống thì xóa mềm; nháp còn món giữ lại thành bill tách chưa trả.
            // F&B: một bàn = một bill; đã TT → bàn phải Free (trừ khi còn bill chưa trả).
            var leftoverIds = await dbContext.PosSaleOrders
                .Where(o => o.StoreId == storeId && o.Deleted == null
                    && o.Status == PosSaleOrderStatus.Draft
                    && o.ServiceResourceId == tableId
                    && o.Id != order.Id
                    // Bill tách chưa trả vẫn của khách đang ngồi — trước đây bị xóa khi trả bill chính.
                    && o.SplitFromOrderId == null)
                .Select(o => o.Id)
                .ToListAsync();
            if (leftoverIds.Count > 0)
            {
                // Đơn nháp khác của bàn CÒN MÓN (giỏ mở lúc mất mạng trùng bàn, sơ đồ cũ tạo đơn thứ hai…): đó là
                // món khách đã gọi, chưa ai thu tiền. Trước đây bị xóa mềm cùng lúc, không ghi nhật ký hủy → mất món.
                // Giữ lại như bill tách chưa trả của bàn (vẫn hiện trên sơ đồ để thu tiếp), giữ nguyên giữ chỗ tồn.
                var keepIds = await dbContext.PosSaleOrderLines.AsNoTracking()
                    .Where(l => leftoverIds.Contains(l.SaleOrderId) && l.Deleted == null)
                    .Select(l => l.SaleOrderId)
                    .Distinct()
                    .ToListAsync();
                if (keepIds.Count > 0)
                {
                    var paidOrderId = order.Id;
                    await dbContext.PosSaleOrders
                        .Where(o => keepIds.Contains(o.Id) && o.StoreId == storeId)
                        .ExecuteUpdateAsync(o => o
                            .SetProperty(x => x.SplitFromOrderId, (Guid?)paidOrderId)
                            .SetProperty(x => x.ResourceSessionId, (Guid?)null)
                            .SetProperty(x => x.UpdatedAt, now)
                            .SetProperty(x => x.UpdatedBy, by));
                    leftoverIds = leftoverIds.Except(keepIds).ToList();
                }
            }
            if (leftoverIds.Count > 0)
            {
                var leftoverLines = await dbContext.PosSaleOrderLines.AsNoTracking()
                    .Where(l => leftoverIds.Contains(l.SaleOrderId) && l.Deleted == null)
                    .Select(l => new ValueTuple<Guid, decimal, Guid?, Guid?, string?>(
                        l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                    .ToListAsync();
                if (leftoverLines.Count > 0)
                {
                    await PosSaleStockHelper.SyncDraftStockReservationAsync(
                        dbContext, storeId, leftoverLines, [], allowNegativeStock: true);
                }
                await dbContext.PosSaleOrders
                    .Where(o => leftoverIds.Contains(o.Id) && o.StoreId == storeId)
                    .ExecuteUpdateAsync(o => o
                        .SetProperty(x => x.Deleted, now)
                        .SetProperty(x => x.DeletedBy, by)
                        .SetProperty(x => x.UpdatedAt, now)
                        .SetProperty(x => x.UpdatedBy, by)
                        .SetProperty(x => x.ServiceEndedAt, now)
                        .SetProperty(x => x.ResourceSessionId, (Guid?)null)
                        .SetProperty(x => x.ServiceResourceId, (Guid?)null)
                        .SetProperty(x => x.LockedByUserId, (Guid?)null)
                        .SetProperty(x => x.LockedByEmployeeId, (Guid?)null)
                        .SetProperty(x => x.LockedByDeviceId, (string?)null)
                        .SetProperty(x => x.LockedByDeviceName, (string?)null)
                        .SetProperty(x => x.LockedByDisplayName, (string?)null)
                        .SetProperty(x => x.LockedAt, (DateTime?)null)
                        .SetProperty(x => x.LockExpiresAt, (DateTime?)null));
            }

            await dbContext.PosServiceResources
                .Where(r => r.Id == tableId && r.StoreId == storeId && r.Deleted == null)
                .ExecuteUpdateAsync(r => r
                    .SetProperty(x => x.NeedsCleaning, false)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by));

            // Chỉ lịch đã / sắp tới giờ (≤ 30 phút nữa) — cùng quy tắc chuyển bàn (ClearBookedReservationsOnResourceAsync).
            // Trước đây mọi lịch Booked của bàn bị xóa: trả bill bàn 5 lúc trưa làm mất lịch đặt bàn 5 tối nay (kể cả
            // lịch đã thu cọc → tiền cọc mồ côi).
            var bookedNow = (await dbContext.PosResourceReservations.AsNoTracking()
                    .Where(x => x.ResourceId == tableId && x.Deleted == null
                        && (x.StoreId == storeId || x.StoreId == Guid.Empty)
                        && x.Status == PosResourceReservationStatus.Booked)
                    .Select(x => new { x.Id, x.ReservedAt, x.ReservedUntil, x.DurationMinutes })
                    .ToListAsync())
                .Where(x => IsReservationDueNow(x.ReservedAt, x.ReservedUntil, x.DurationMinutes, now))
                .Select(x => x.Id)
                .ToList();
            if (bookedNow.Count > 0)
            await dbContext.PosResourceReservations
                .Where(x => bookedNow.Contains(x.Id))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(x => x.Status, PosResourceReservationStatus.Seated)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by)
                    .SetProperty(x => x.Deleted, now));
        }

        // Đơn đã TT: nhả khóa + bỏ gắn phiên (giữ ServiceResourceId để in/báo cáo).
        order.ResourceSessionId = null;
        PosDraftLockHelper.Release(order);
        order.UpdatedAt = now;
        order.UpdatedBy = by;
        await dbContext.SaveChangesAsync();
    }

    /// <summary>
    /// Lịch đặt bàn đã / sắp tới giờ (≤ 30 phút nữa). Đặt bàn thường (không thời lượng): ReservedAt = lúc bấm đặt,
    /// giờ khách đến = ReservedUntil (như ListReservations) — so theo giờ đến, không phải lúc bấm đặt.
    /// Lịch có thời lượng (salon / phòng): slot đã bắt đầu và còn trong slot + 15 phút ân hạn.
    /// </summary>
    internal static bool IsReservationDueNow(DateTime reservedAt, DateTime? reservedUntil, int? durationMinutes, DateTime now)
    {
        if (durationMinutes is null or <= 0) return (reservedUntil ?? reservedAt) <= now.AddMinutes(30);
        if (reservedAt > now.AddMinutes(30)) return false;
        var end = reservedUntil ?? reservedAt.AddMinutes(durationMinutes.Value);
        return now < end.AddMinutes(15);
    }

    private async Task ResolveSoldByAsync(
        Guid storeId, PosSaleOrder order, Guid? soldByEmployeeId, string? soldByFallback)
    {
        var employeeId = soldByEmployeeId ?? EmployeeId;
        if (employeeId.HasValue)
        {
            var emp = await dbContext.Employees.AsNoTracking()
                .FirstOrDefaultAsync(e => e.Id == employeeId.Value &&
                                          e.StoreId == storeId && e.Deleted == null);
            if (emp != null)
            {
                order.SoldByEmployeeId = emp.Id;
                var name = (emp.LastName + " " + emp.FirstName).Trim();
                order.SoldBy = !string.IsNullOrWhiteSpace(name)
                    ? name
                    : soldByFallback?.Trim() ?? emp.CompanyEmail ?? CurrentUserEmail;
                return;
            }
        }

        order.SoldByEmployeeId = null;
        order.SoldBy = soldByFallback?.Trim() ?? CurrentUserEmail;
    }

    /// <summary>
    /// Chi nhánh mà đơn này ghi vào: chi nhánh đã gán trên đơn → chi nhánh của bàn → chi nhánh đang bán. Mọi bước kiểm
    /// trước khi thu (ca, tồn, seri) dùng hàm này để khớp nơi trừ kho / ghi phiếu thu.
    /// </summary>
    async Task<(Guid? Branch, Guid? Hq)> SaleBranchForAsync(Guid? orderBranchId, Guid? tableId, CancellationToken ct = default)
    {
        var (work, hq) = SaleBranchScope();
        if (work == null) return (null, null);
        if (orderBranchId == null && tableId is Guid t)
            orderBranchId = await dbContext.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == t && r.StoreId == RequiredStoreId)
                .Select(r => r.BranchId).FirstOrDefaultAsync(ct);
        return (orderBranchId ?? work, hq);
    }

    /// <summary>Chi nhánh đang bán (null nếu cửa hàng chưa dùng chi nhánh) + trụ sở — để kiểm tra tồn / seri theo chi nhánh.</summary>
    (Guid? Branch, Guid? Hq) SaleBranchScope()
    {
        var b = ZKTecoADMS.Api.Controllers.Base.BranchScopeExtensions.BranchContext(HttpContext);
        return b is { StoreUsesBranches: true } ? (b.CurrentBranchId ?? b.HeadquarterBranchId, b.HeadquarterBranchId) : (null, null);
    }
}
