using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Filters;
using ZKTecoADMS.Api.Middlewares;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Interceptors;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>«Xóa hoàn toàn đơn hàng» — xem trước chứng từ liên quan rồi xóa đơn kèm mọi chứng từ (xem <see cref="PosSalePurge"/>).</summary>
public partial class PosSalesController
{
    public sealed record PurgePreviewDto(
        Guid OrderId,
        string OrderNo,
        string Status,
        string ReturnStatus,
        decimal Total,
        DateTime? SaleDate,
        bool CanPurge,
        List<string> Blockers,
        bool RequiresOwner,
        bool IsOwner,
        bool RequireReason,
        int DocumentCount,
        int CheckCount,
        List<PosSalePurge.DocumentDto> Documents,
        List<PosSalePurge.ClosedShiftDto> ClosedShifts,
        List<PosSalePurge.PastDayDto> PastDays,
        PosSalePurge.EffectsDto Effects);

    public sealed record PurgeSaleDto(
        bool AcknowledgeClosedShifts = false,
        string? Reason = null,
        int? ExpectedDocumentCount = null,
        string? DeviceId = null,
        string? DeviceName = null,
        int? ExpectedLockVersion = null);

    const string PurgeOwnerOnlyMessage =
        "Đơn có chứng từ thuộc ca thu ngân đã chốt / ngày đã qua — chỉ chủ cửa hàng (quản trị) mới được xóa hoàn toàn.";

    const string PurgeAckMessage =
        "Đơn có chứng từ thuộc ca thu ngân đã chốt / ngày đã qua — số liệu ca / ngày đó sẽ thay đổi. " +
        "Xác nhận «Tôi hiểu» (acknowledgeClosedShifts) rồi xóa lại.";

    bool IsStoreOwner => ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole);

    [HttpGet("{id:guid}/purge-preview")]
    [RequireModulePermission("PosSaleOrders", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<PurgePreviewDto>>> PurgePreview(Guid id)
    {
        var storeId = RequiredStoreId;
        // Chỉ đơn của chi nhánh được xem (người bị giới hạn chi nhánh không xóa được đơn chi nhánh khác).
        var order = await dbContext.PosSaleOrders.AsNoTracking()
            .Include(o => o.Lines)
            .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null)
            .ApplyBranchScope(HttpContext.BranchContext())
            .FirstOrDefaultAsync();
        if (order == null)
            return NotFound(AppResponse<PurgePreviewDto>.Fail("Không tìm thấy đơn hàng"));

        var plan = await PosSalePurge.CollectAsync(dbContext, storeId, order);
        var shifts = await PurgeClosedShiftsAsync(storeId, plan, dryRun: true);
        var pastDays = PosSalePurge.PastDays(plan);
        var windows = shifts.Select(s => s.Window).ToList();
        var requiresOwner = shifts.Count > 0 || pastDays.Count > 0;

        var returnStatus = "None";
        if (order.Status == PosSaleOrderStatus.Completed)
        {
            var returned = (await GetReturnedAmountsAsync(storeId, [id])).GetValueOrDefault(id);
            returnStatus = ComputeReturnStatus(order, returned, order.Lines?.ToList(),
                await GetReturnedQtyByLineAsync(storeId, id)) ?? "None";
        }

        var blockers = plan.Blockers.ToList();
        var documents = PosSalePurge.Documents(plan, windows);
        return Ok(AppResponse<PurgePreviewDto>.Success(new PurgePreviewDto(
            order.Id,
            order.OrderNo,
            order.Status.ToString(),
            returnStatus,
            order.Status == PosSaleOrderStatus.Draft ? order.Total : order.PayableTotal,
            order.SaleDate ?? order.CreatedAt,
            blockers.Count == 0,
            blockers,
            requiresOwner,
            IsStoreOwner,
            await PosCancelReasonPolicy.IsEnabledAsync(dbContext, storeId),
            // Số chứng từ hiển thị (mỗi phiếu một dòng) — khác số dòng CSDL dùng để phát hiện chứng từ đổi (CheckCount).
            documents.Count,
            plan.RowCount,
            documents,
            shifts.Select(s => s.Dto).ToList(),
            pastDays,
            PosSalePurge.Effects(plan))));
    }

    sealed record AffectedShift(PosSalePurge.ClosedShiftDto Dto, PosSalePurge.ShiftWindow Window, decimal Delta);

    /// <summary>
    /// Ca thu ngân đã đóng có tiền két dự kiến đổi khi ẩn phiếu thu / chi của đơn. Xem trước: ẩn thử trong transaction rồi
    /// hoàn tác (tính bằng đúng công thức tiền ca <see cref="PosShiftCashHelper"/>). Lúc xóa (đã ẩn thật): truyền
    /// <paramref name="before"/> đã tính trước khi ẩn.
    /// </summary>
    async Task<List<AffectedShift>> PurgeClosedShiftsAsync(Guid storeId, PosSalePurge.Plan plan, bool dryRun,
        Dictionary<Guid, decimal>? before = null, List<PosCashierShift>? candidates = null)
    {
        candidates ??= await PosSalePurge.CandidateClosedShiftsAsync(dbContext, storeId, plan);
        if (candidates.Count == 0) return [];
        var hq = await PosStockLotHelper.ResolveHqAsync(dbContext, storeId);
        before ??= await PosSalePurge.ExpectedCashAsync(dbContext, candidates, hq);
        Dictionary<Guid, decimal> after;
        if (dryRun)
        {
            var ids = plan.Cash.Select(c => c.Id).ToList();
            if (ids.Count == 0 || !PosFloorOpGuard.IsPostgres(dbContext) || dbContext.Database.CurrentTransaction != null)
                after = before;
            else
            {
                await using var tx = await dbContext.Database.BeginTransactionAsync();
                await dbContext.CashTransactions.Where(c => ids.Contains(c.Id))
                    .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, DateTime.UtcNow));
                after = await PosSalePurge.ExpectedCashAsync(dbContext, candidates, hq);
                await tx.RollbackAsync();
            }
        }
        else
            after = await PosSalePurge.ExpectedCashAsync(dbContext, candidates, hq);

        var result = new List<AffectedShift>();
        foreach (var s in candidates)
        {
            var b = before.GetValueOrDefault(s.Id);
            var a = after.GetValueOrDefault(s.Id);
            var hasDoc = plan.Cash.Any(c => c.IsActive && c.Status == CashTransactionStatus.Completed
                && c.CreatedByUserId == s.OpenedByUserId && c.CreatedAt >= s.OpenedAt && c.CreatedAt <= s.ClosedAt);
            if (a == b && !hasDoc) continue;
            var window = new PosSalePurge.ShiftWindow(s.Id, s.OpenedByUserId, s.OpenedAt, s.ClosedAt ?? DateTime.UtcNow);
            result.Add(new AffectedShift(
                new PosSalePurge.ClosedShiftDto(s.Id, PosSalePurge.ShiftLabel(s), s.OpenedAt, s.ClosedAt, s.OpenedByName,
                    b, a, a - b),
                window, a - b));
        }
        return result;
    }

    [HttpPost("{id:guid}/purge")]
    [NotifyPosFloor("saleDeleted", "order")]
    [RequireModulePermission("PosSaleOrders", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<object>>> PurgeSale(Guid id, [FromBody] PurgeSaleDto? dto = null)
    {
        dto ??= new PurgeSaleDto();
        var storeId = RequiredStoreId;
        var reason = dto.Reason?.Trim();
        if (await PosCancelReasonPolicy.RequireReasonAsync(dbContext, storeId, reason, "xóa hoàn toàn đơn") is { } needReason)
            return BadRequest(AppResponse<object>.Fail(needReason));

        // Nhật ký thao tác ghi tay một dòng đầy đủ (bản chụp) — tắt bộ thu tự động để không thêm dòng «Sửa hàng hóa…» lẻ.
        var collector = HttpContext.RequestServices.GetService<ActivityAuditCollector>();
        if (collector != null) collector.Suspended = true;

        var peek = await dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null)
            .ApplyBranchScope(HttpContext.BranchContext())
            .FirstOrDefaultAsync();
        if (peek == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        if (peek.Status == PosSaleOrderStatus.Draft)
            return await PurgeDraftAsync(storeId, peek, dto, reason, collector);

        await using var tx = PosFloorOpGuard.IsPostgres(dbContext)
            ? await dbContext.Database.BeginTransactionAsync()
            : null;
        try
        {
            await PosFloorOpGuard.LockOrderRowsAsync(dbContext, [id]);
            var order = await dbContext.PosSaleOrders.AsNoTracking()
                .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null);
            if (order == null)
                return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
            if (order.Status == PosSaleOrderStatus.Draft)
                return Conflict(AppResponse<object>.Fail("Đơn vừa thay đổi — mở lại đơn rồi thử lại"));

            var plan = await PosSalePurge.CollectAsync(dbContext, storeId, order);
            if (plan.Blockers.Count > 0)
                return BadRequest(AppResponse<object>.Fail(string.Join("\n", plan.Blockers)));
            if (dto.ExpectedDocumentCount is int expected && expected != plan.RowCount)
                return Conflict(AppResponse<object>.Fail(
                    $"Chứng từ của đơn vừa thay đổi (lúc xem: {expected}, bây giờ: {plan.RowCount}) — xem lại danh sách rồi xác nhận lại"));

            var candidates = await PosSalePurge.CandidateClosedShiftsAsync(dbContext, storeId, plan);
            var hq = candidates.Count > 0 ? await PosStockLotHelper.ResolveHqAsync(dbContext, storeId) : null;
            var before = await PosSalePurge.ExpectedCashAsync(dbContext, candidates, hq);
            var pastDays = PosSalePurge.PastDays(plan);
            var documents = PosSalePurge.Documents(plan, []);
            var effects = PosSalePurge.Effects(plan);
            var closedPossible = pastDays.Count > 0 || candidates.Count > 0;
            if (pastDays.Count > 0 && !IsStoreOwner)
                return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(PurgeOwnerOnlyMessage));
            if (pastDays.Count > 0 && !dto.AcknowledgeClosedShifts)
                return BadRequest(AppResponse<object>.Fail(PurgeAckMessage));

            var snapshotEffects = new List<object>();
            if (await ApplyPurgeEffectsAsync(storeId, plan, snapshotEffects) is { } effectErr)
            {
                if (tx != null) await tx.RollbackAsync();
                return BadRequest(AppResponse<object>.Fail(effectErr));
            }
            await dbContext.SaveChangesAsync();

            await PosSalePurge.HideAsync(dbContext, storeId, plan, CurrentUserEmail);
            await PosSalePurge.RebaseRunningBalancesAsync(dbContext, storeId, plan);

            var shifts = closedPossible
                ? await PurgeClosedShiftsAsync(storeId, plan, dryRun: false, before, candidates)
                : [];
            if (shifts.Count > 0 && !IsStoreOwner)
            {
                if (tx != null) await tx.RollbackAsync();
                return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(PurgeOwnerOnlyMessage));
            }
            if (shifts.Count > 0 && !dto.AcknowledgeClosedShifts)
            {
                if (tx != null) await tx.RollbackAsync();
                return BadRequest(AppResponse<object>.Fail(PurgeAckMessage));
            }
            // Ca đã đóng lưu sẵn tiền két dự kiến / chênh lệch lúc chốt → chỉnh theo đúng phần tiền vừa ẩn.
            foreach (var s in shifts.Where(s => s.Delta != 0))
            {
                var d = s.Delta;
                await dbContext.PosCashierShifts.Where(x => x.Id == s.Dto.Id && x.ExpectedCash != null)
                    .ExecuteUpdateAsync(u => u
                        .SetProperty(x => x.ExpectedCash, x => x.ExpectedCash + d)
                        .SetProperty(x => x.Difference, x => x.CountedCash == null ? x.Difference : x.CountedCash - (x.ExpectedCash + d))
                        .SetProperty(x => x.UpdatedAt, DateTime.UtcNow)
                        .SetProperty(x => x.UpdatedBy, CurrentUserEmail));
                snapshotEffects.Add(Change("PosCashierShift", s.Dto.Id, "Update", s.Dto.Label,
                    ("ExpectedCash", s.Dto.ExpectedCashBefore, s.Dto.ExpectedCashAfter)));
            }

            var lineSummary = plan.Lines.Where(l => l.Deleted == null).ToList();
            PosCancelAuditHelper.Add(dbContext, new PosCancelReturnAudit
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ActionType = PosCancelAuditHelper.OrderDelete,
                Reason = reason,
                DetailNote = $"Xóa hoàn toàn (kèm {documents.Count - 1} chứng từ liên quan)" +
                             (shifts.Count > 0 ? $" — đổi số liệu {shifts.Count} ca đã chốt" : ""),
                SaleOrderId = order.Id,
                OrderNo = order.OrderNo,
                ResourceSessionId = order.ResourceSessionId,
                ServiceResourceId = order.ServiceResourceId,
                ResourceName = await PosCancelAuditHelper.ResourceNameAsync(dbContext, storeId, order.ServiceResourceId),
                ProductName = PosCancelAuditHelper.ProductSummary(lineSummary.Select(l => l.ProductName).ToList()),
                Qty = lineSummary.Sum(l => l.Qty),
                Amount = order.PayableTotal,
                OccurredAt = DateTime.UtcNow,
                Actor = CurrentUserEmail,
                DeviceName = dto.DeviceName?.Trim(),
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = CurrentUserEmail,
            });
            dbContext.AuditLogs.Add(await WithFullNameAsync(BuildPurgeAuditLog(storeId, plan, reason, documents, effects,
                shifts.Select(s => s.Dto).ToList(), pastDays, snapshotEffects)));
            await dbContext.SaveChangesAsync();
            if (tx != null) await tx.CommitAsync();

            collector?.Changes.Clear();
            return Ok(AppResponse<object>.Success(new { purged = true, orderNo = order.OrderNo, documentCount = documents.Count }));
        }
        catch (Exception ex) when (PosFloorOpGuard.IsRace(ex))
        {
            if (tx != null) await tx.RollbackAsync();
            return Conflict(AppResponse<object>.Fail("Dữ liệu vừa thay đổi ở máy khác — thử lại"));
        }
    }

    /// <summary>
    /// Hoàn tác tác động còn hiệu lực của đơn (không lập chứng từ hoàn): tồn kho theo phần còn xuất, điểm theo sổ điểm,
    /// với đơn hoàn thành thêm công nợ / doanh số khách, lượt voucher, cọc, bảo hành, gói buổi. null = được.
    /// </summary>
    async Task<string?> ApplyPurgeEffectsAsync(Guid storeId, PosSalePurge.Plan plan, List<object> snap)
    {
        var order = plan.Order;
        var by = CurrentUserEmail;
        var now = DateTime.UtcNow;

        // ── Tồn kho: cộng lại phần còn xuất (bán − trả − hủy), theo đúng lô / chi nhánh của thẻ kho gốc ──
        var restores = plan.StockRestore();
        if (restores.Count > 0)
        {
            var pids = restores.Select(r => r.ProductId).Distinct().ToList();
            var products = await dbContext.PosProducts.AsTracking()
                .Where(p => pids.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ToDictionaryAsync(p => p.Id);
            var vids = restores.Where(r => r.VariantId.HasValue).Select(r => r.VariantId!.Value).Distinct().ToList();
            var variants = vids.Count == 0
                ? new Dictionary<Guid, PosProductVariant>()
                : await dbContext.PosProductVariants.AsTracking()
                    .Where(v => vids.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                    .ToDictionaryAsync(v => v.Id);
            var oldQty = products.Values.ToDictionary(p => p.Id, p => p.OnHandQty);
            var oldVariantQty = variants.Values.ToDictionary(v => v.Id, v => v.OnHandQty);
            var touched = new HashSet<Guid>();
            foreach (var r in restores)
            {
                if (!products.TryGetValue(r.ProductId, out var p)) continue;
                PosProductVariant? variant = null;
                if (r.VariantId.HasValue) variants.TryGetValue(r.VariantId.Value, out variant);
                decimal qtyAfter;
                if (variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    variant.OnHandQty += r.Restore;
                    variant.UpdatedAt = now;
                    variant.UpdatedBy = by;
                    qtyAfter = variant.OnHandQty;
                    touched.Add(p.Id);
                }
                else
                {
                    p.OnHandQty += r.Restore;
                    qtyAfter = p.OnHandQty;
                }
                p.UpdatedAt = now;
                p.UpdatedBy = by;
                // Dòng thẻ kho tạm (cùng chi nhánh với thẻ kho gốc → tồn chi nhánh cộng đúng nơi) — ẩn cùng các dòng khác.
                dbContext.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    BranchId = r.BranchId,
                    ProductId = p.Id,
                    VariantId = variant?.Id,
                    LotId = r.LotId,
                    TransactionType = r.Restore > 0 ? PosStockTransactionType.Return : PosStockTransactionType.StockOut,
                    QtyChange = r.Restore,
                    QtyAfter = qtyAfter,
                    ReferenceNo = order.OrderNo,
                    SaleOrderId = order.Id,
                    Note = PosSalePurge.RestoreNotePrefix + order.OrderNo,
                    IsActive = true,
                    CreatedBy = by,
                });
                if (r.LotId is Guid lot)
                {
                    if (r.Restore > 0)
                        await PosStockLotHelper.RestoreLotQtyAsync(dbContext, storeId, lot, r.Restore, by);
                    else
                    {
                        var (ok, err) = await PosStockLotHelper.DeductLotQtyAsync(dbContext, storeId, lot, -r.Restore, by);
                        if (!ok) return err;
                    }
                }
            }
            foreach (var pid in touched)
                await PosVariantStockHelper.SyncParentStockFromVariantsAsync(dbContext, products[pid]);
            foreach (var p in products.Values.Where(p => oldQty[p.Id] != p.OnHandQty))
                snap.Add(Change("PosProduct", p.Id, "Update", p.Name, ("OnHandQty", oldQty[p.Id], p.OnHandQty)));
            foreach (var v in variants.Values.Where(v => oldVariantQty[v.Id] != v.OnHandQty))
                snap.Add(Change("PosProductVariant", v.Id, "Update", plan.ProductLabel(v.ProductId, v.Id),
                    ("OnHandQty", oldVariantQty[v.Id], v.OnHandQty)));
        }

        // ── Khách: điểm (mọi trạng thái — sổ điểm của đơn cộng lại là phần còn hiệu lực), công nợ / doanh số (đơn hoàn thành) ──
        if (plan.Customer != null)
        {
            await PosCustomerFinanceHelper.LockCustomerRowAsync(dbContext, plan.Customer.Id);
            var c = await dbContext.PosCustomers.AsTracking()
                .FirstOrDefaultAsync(x => x.Id == plan.Customer.Id && x.StoreId == storeId);
            if (c != null)
            {
                var (debt0, buy0, pts0) = (c.CurrentDebt, c.TotalPurchase, c.PointBalance);
                if (plan.IsCompleted)
                {
                    c.CurrentDebt = Math.Max(0, c.CurrentDebt - Math.Max(0, order.PayableTotal - order.PaidAmount));
                    c.TotalPurchase = Math.Max(0, c.TotalPurchase - Math.Max(0, order.Total));
                }
                var pts = plan.PointsNet;
                if (pts != 0) c.PointBalance = Math.Max(0, c.PointBalance - pts);
                if (debt0 != c.CurrentDebt || buy0 != c.TotalPurchase || pts0 != c.PointBalance)
                {
                    c.UpdatedAt = now;
                    c.UpdatedBy = by;
                    snap.Add(Change("PosCustomer", c.Id, "Update", c.Name,
                        ("CurrentDebt", debt0, c.CurrentDebt), ("TotalPurchase", buy0, c.TotalPurchase),
                        ("PointBalance", pts0, c.PointBalance)));
                }
            }
        }

        if (!plan.IsCompleted) return null;

        if (order.VoucherId.HasValue && !plan.VoucherReleased)
        {
            var v = await dbContext.PosVouchers.AsTracking()
                .FirstOrDefaultAsync(x => x.Id == order.VoucherId && x.StoreId == storeId);
            if (v != null && v.UsedCount > 0)
            {
                snap.Add(Change("PosVoucher", v.Id, "Update", v.Code, ("UsedCount", v.UsedCount, v.UsedCount - 1)));
                v.UsedCount -= 1;
                v.UpdatedAt = now;
            }
        }

        var depIds = plan.Deposits.Where(d => d.DepositStatus == PosReservationDepositStatus.Applied).Select(d => d.Id).ToList();
        if (depIds.Count > 0)
            foreach (var dep in await dbContext.PosResourceReservations.AsTracking().Where(r => depIds.Contains(r.Id)).ToListAsync())
            {
                if (dep.StoreId == Guid.Empty) dep.StoreId = storeId;
                dep.DepositStatus = PosReservationDepositStatus.Refunded;
                dep.UpdatedAt = now;
                dep.UpdatedBy = by;
                snap.Add(Change("PosResourceReservation", dep.Id, "Update", dep.CustomerName,
                    ("DepositStatus", PosReservationDepositStatus.Applied, PosReservationDepositStatus.Refunded)));
            }

        await PosSaleWarrantyHelper.VoidOrderAsync(dbContext, storeId, order.Id, by ?? "");
        await PosSellIndustryController.RevokeSessionPacksOnSaleCancelAsync(dbContext, storeId, order.Id, by);
        return null;
    }

    async Task<ActionResult<AppResponse<object>>> PurgeDraftAsync(
        Guid storeId, PosSaleOrder order, PurgeSaleDto dto, string? reason, ActivityAuditCollector? collector)
    {
        var plan = await PosSalePurge.CollectAsync(dbContext, storeId, order);
        if (dto.ExpectedDocumentCount is int expected && expected != plan.RowCount)
            return Conflict(AppResponse<object>.Fail(
                $"Đơn tạm vừa thay đổi (lúc xem: {expected}, bây giờ: {plan.RowCount}) — xem lại rồi xác nhận lại"));
        var documents = PosSalePurge.Documents(plan, []);
        var effects = PosSalePurge.Effects(plan);

        // Đơn tạm: dùng đúng luồng xóa đơn tạm (khóa đơn, kiểm máy đang giữ đơn, duyệt sau tạm tính, nhả tồn giữ chỗ).
        var r = await DeleteSale(order.Id, dto.DeviceId, dto.DeviceName, dto.ExpectedLockVersion);
        if (r.Result is not OkObjectResult) return r;

        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        await PosSalePurge.HideAsync(dbContext, storeId, plan, by);
        dbContext.AuditLogs.Add(await WithFullNameAsync(BuildPurgeAuditLog(storeId, plan, reason, documents, effects, [], [], [])));
        await dbContext.SaveChangesAsync();
        collector?.Changes.Clear();
        return Ok(AppResponse<object>.Success(new { purged = true, orderNo = order.OrderNo, documentCount = documents.Count }));
    }

    static object Change(string type, Guid id, string op, string? label, params (string Field, object? Old, object? New)[] fields) =>
        new
        {
            type,
            typeName = ActivityAuditFilter.EntityLabel(type),
            id = id.ToString(),
            op,
            label,
            fields = fields.Select(f => new { field = f.Field, old = Str(f.Old), @new = Str(f.New) }).ToList(),
        };

    static string? Str(object? v) => v switch
    {
        null => null,
        decimal d => d.ToString("0.####", System.Globalization.CultureInfo.InvariantCulture),
        // Ngày giờ hiển thị trong «Lịch sử thao tác»: giờ VN (chỗ gọi đổi từ UTC), dạng người đọc.
        DateTime t => t.ToString("dd/MM/yyyy HH:mm:ss"),
        _ => v.ToString(),
    };

    /// <summary>Tên người thao tác như các dòng nhật ký khác (Họ Tên, không phải email đăng nhập).</summary>
    async Task<AuditLog> WithFullNameAsync(AuditLog log)
    {
        if (CurrentUserId == Guid.Empty) return log;
        var u = await dbContext.Users.IgnoreQueryFilters().AsNoTracking()
            .Where(x => x.Id == CurrentUserId).Select(x => new { x.FirstName, x.LastName, x.Email })
            .FirstOrDefaultAsync();
        var full = $"{u?.LastName} {u?.FirstName}".Trim();
        if (full.Length > 0) log.UserName = full;
        log.UserEmail ??= u?.Email;
        return log;
    }

    /// <summary>
    /// Một dòng «Lịch sử thao tác» (giữ 30 ngày) chứa bản chụp đủ để đối soát: đầu đơn, dòng hàng, mọi chứng từ đã ẩn
    /// (mã / loại / tiền / ngày / ca / chi nhánh) và các tác động đã hoàn (tồn, khách, điểm, voucher, ca).
    /// </summary>
    AuditLog BuildPurgeAuditLog(Guid storeId, PosSalePurge.Plan plan, string? reason,
        List<PosSalePurge.DocumentDto> documents, PosSalePurge.EffectsDto effects,
        List<PosSalePurge.ClosedShiftDto> shifts, List<PosSalePurge.PastDayDto> pastDays, List<object> effectChanges)
    {
        var o = plan.Order;
        var summary = $"Xóa hoàn toàn đơn {o.OrderNo} · {PosSalePurge.Money(o.Status == PosSaleOrderStatus.Draft ? o.Total : o.PayableTotal)}đ" +
                      $" · {documents.Count - 1} chứng từ liên quan";
        var changes = new List<object>
        {
            Change(nameof(PosSaleOrder), o.Id, "Delete", o.OrderNo,
                ("Status", o.Status, null), ("Total", o.PayableTotal, null), ("PaidAmount", o.PaidAmount, null),
                ("CustomerName", o.CustomerName, null), ("SaleDate", ZKTecoADMS.Application.Helpers.VnTimeHelper.UtcToVn(o.SaleDate ?? o.CreatedAt), null),
                ("PaymentMethod", o.PaymentMethod, null), ("Reason", reason, null)),
        };
        changes.AddRange(plan.Lines.Take(100).Select(l => Change(nameof(PosSaleOrderLine), l.Id, "Delete", l.ProductName,
            ("Qty", l.Qty, null), ("UnitPrice", l.UnitPrice, null), ("LineTotal", l.LineTotal, null))));
        changes.AddRange(plan.Cash.Select(c => Change(nameof(CashTransaction), c.Id, "Delete", c.TransactionCode,
            ("Type", c.Type == CashTransactionType.Income ? "Phiếu thu" : "Phiếu chi", null), ("Amount", c.Amount, null),
            ("TransactionDate", c.TransactionDate, null), ("Description", c.Description, null),
            ("Status", c.IsActive ? c.Status.ToString() : "Cancelled", null))));
        changes.AddRange(documents.Where(d => d.Type is not ("order" or "cash_in" or "cash_out")).Take(150)
            .Select(d => (object)new
            {
                type = d.Type switch
                {
                    "stock" => nameof(PosStockTransaction),
                    "return" => nameof(PosSaleReturnLine),
                    "debt_payment" => nameof(PosCustomerPayment),
                    "points" => nameof(PosCustomerPointTransaction),
                    "commission" => nameof(PosSaleCommissionLine),
                    "warranty" => nameof(PosProductWarrantyRegistration),
                    _ => d.TypeLabel,
                },
                typeName = d.TypeLabel,
                id = (string?)null,
                op = "Delete",
                label = d.Code ?? d.TypeLabel,
                fields = new[]
                {
                    new { field = "Amount", old = Str(d.Amount), @new = (string?)null },
                    new { field = "Date", old = Str(d.Date is DateTime dd ? ZKTecoADMS.Application.Helpers.VnTimeHelper.UtcToVn(dd) : null), @new = (string?)null },
                    new { field = "Note", old = d.Note, @new = (string?)null },
                }.Where(f => f.old != null).ToList(),
            }));
        changes.AddRange(effectChanges);

        var user = User;
        var details = JsonSerializer.Serialize(new
        {
            source = ActivityAuditFilter.Source,
            endpoint = $"POST /api/pos/sales/{o.Id}/purge",
            kind = "purge",
            summary,
            reason,
            orderId = o.Id,
            orderNo = o.OrderNo,
            changes,
            snapshot = new
            {
                order = new
                {
                    o.Id, o.OrderNo, status = o.Status.ToString(), o.SaleDate, o.CreatedAt, o.BranchId, o.CustomerId,
                    o.CustomerName, o.SubTotal, o.Discount, o.Total, o.VatAmount, o.SurchargeAmount, o.DeliveryFee,
                    payable = o.PayableTotal, o.PaidAmount, o.PaymentMethod, o.VoucherCode, o.VoucherDiscount,
                    o.PointsRedeemed, o.PointsEarned, o.SoldBy, o.Note, o.ResourceSessionId, o.ServiceResourceId,
                },
                lines = plan.Lines.Select(l => new
                {
                    l.Id, l.ProductId, l.VariantId, l.ProductName, l.UnitName, l.Qty, l.UnitPrice, l.DiscountAmount, l.LineTotal,
                }),
                cash = plan.Cash.Select(c => new
                {
                    c.Id, c.TransactionCode, type = c.Type.ToString(), c.Amount, c.TransactionDate, c.CreatedAt,
                    paymentMethod = c.PaymentMethod.ToString(), status = c.Status.ToString(), c.IsActive, c.BranchId,
                    c.CreatedByUserId, c.Description, c.InternalNote,
                }),
                stock = plan.Stock.Select(t => new
                {
                    t.Id, t.ProductId, t.VariantId, t.LotId, t.BranchId, type = t.TransactionType.ToString(), t.QtyChange,
                    t.QtyAfter, t.UnitCost, t.LineAmount, t.ReferenceNo, t.Note, t.CreatedAt,
                }),
                returns = plan.ReturnLines.Select(r => new { r.ReturnNo, r.SaleOrderLineId, r.Qty, r.RefundAmount, r.VatRefund, r.IsVoided, r.CreatedAt }),
                points = plan.Points.Select(p => new { p.Id, type = p.TransactionType.ToString(), p.Points, p.BalanceAfter, p.Note, p.CreatedAt }),
                debtPayments = plan.Payments.Select(p => new { p.Id, p.PaymentNo, p.Amount, p.PaidAt, p.Note }),
                debtLedger = plan.Ledger.Select(e => new { e.Id, e.PartyType, e.PartyId, e.DocType, e.DocNo, e.Delta, e.BalanceAfter, e.At }),
                documents,
                effects,
                closedShifts = shifts,
                pastDays,
            },
        }, new JsonSerializerOptions(JsonSerializerDefaults.Web));

        return new AuditLog
        {
            Id = Guid.NewGuid(),
            Action = "Delete",
            EntityType = StorePackageModuleMiddleware.ResolveModule($"/api/pos/sales/{o.Id}/purge") ?? "PosSell",
            EntityId = o.Id.ToString(),
            EntityName = summary.Length > 480 ? summary[..480] : summary,
            Details = details,
            UserId = CurrentUserId == Guid.Empty ? null : CurrentUserId,
            UserEmail = user.FindFirst(ClaimTypes.Email)?.Value,
            UserName = user.FindFirst(ClaimTypeNames.UserName)?.Value ?? user.Identity?.Name ?? CurrentUserEmail,
            UserRole = user.FindFirst(ClaimTypes.Role)?.Value,
            StoreId = storeId,
            StoreName = user.FindFirst(ClaimTypeNames.StoreName)?.Value,
            IpAddress = HttpContext.Connection.RemoteIpAddress?.ToString(),
            UserAgent = HttpContext.Request.Headers.UserAgent.ToString() is { Length: > 500 } ua ? ua[..500] : HttpContext.Request.Headers.UserAgent.ToString(),
            Timestamp = DateTime.UtcNow,
            Status = "Success",
        };
    }
}
