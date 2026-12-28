using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Ghi «Lịch sử hủy / trả» cho các đường hủy trước đây không để lại dấu vết:
/// hủy đơn tạm đang có món (trả bàn / dọn bàn), xóa đơn, hủy phiếu trả hàng.
/// Các đường này cập nhật thẳng DB (ExecuteUpdate) nên cũng lọt khỏi «Lịch sử thao tác» — ghi bù vào đó luôn.
/// </summary>
internal static class PosCancelAuditHelper
{
    public const string KitchenVoid = "KitchenVoid";
    public const string SaleCancel = "SaleCancel";
    public const string SaleReturn = "SaleReturn";
    public const string DraftCancel = "DraftCancel";
    public const string OrderDelete = "OrderDelete";
    public const string ReturnCancel = "ReturnCancel";

    public static readonly string[] All = [KitchenVoid, SaleCancel, SaleReturn, DraftCancel, OrderDelete, ReturnCancel];

    /// <summary>
    /// Thêm một dòng nhật ký, cắt chữ theo độ dài cột (Lý do 80, Tên hàng 200, Ghi chú 500…).
    /// Trước đây lý do / tên hàng dài làm lỗi 500: hủy đơn đã hủy xong nhưng báo lỗi, trả hàng thì hỏng cả giao dịch.
    /// </summary>
    public static PosCancelReturnAudit Add(ZKTecoDbContext db, PosCancelReturnAudit a)
    {
        a.ActionType = Clip(a.ActionType, 40) ?? "";
        a.Reason = Clip(a.Reason, 80);
        a.DetailNote = Clip(a.DetailNote, 500);
        a.OrderNo = Clip(a.OrderNo, 40);
        a.ResourceName = Clip(a.ResourceName, 120);
        a.ProductName = Clip(a.ProductName, 200);
        a.UnitName = Clip(a.UnitName, 40);
        a.Actor = Clip(a.Actor, 200);
        a.DeviceName = Clip(a.DeviceName, 120);
        db.PosCancelReturnAudits.Add(a);
        return a;
    }

    /// <summary>
    /// Nhật ký không lưu chi nhánh: theo chi nhánh của đơn, không có đơn (đã xóa hẳn) thì theo bàn, không có cả hai thì
    /// tính cho trụ sở (như chứng từ chưa gắn chi nhánh). Dùng chung cho «Lịch sử hủy / trả» và báo cáo gian lận — trước đây
    /// chỉ báo cáo gian lận lọc, còn danh sách trả về lượt hủy của mọi chi nhánh.
    /// </summary>
    public static IQueryable<PosCancelReturnAudit> InBranches(
        IQueryable<PosCancelReturnAudit> q, ZKTecoDbContext db, ZKTecoADMS.Application.Interfaces.IBranchContext? ctx)
    {
        if (ctx is not { StoreUsesBranches: true }) return q;
        var scope = ctx.FilterBranchId is Guid f ? [f] : ctx.AllowedBranchIds?.ToList();
        if (scope == null) return q;
        var hq = ctx.HeadquarterBranchId ?? Guid.Empty;
        return q.Where(a => scope.Contains(
            db.PosSaleOrders.Where(o => o.StoreId == a.StoreId && o.Id == a.SaleOrderId).Select(o => (Guid?)(o.BranchId ?? hq)).FirstOrDefault()
            ?? db.PosServiceResources.Where(r => r.StoreId == a.StoreId && r.Id == a.ServiceResourceId).Select(r => (Guid?)(r.BranchId ?? hq)).FirstOrDefault()
            ?? hq));
    }

    /// <summary>Phiếu hủy món bếp: cùng giới hạn cột.</summary>
    public static void ClipSlip(PosKitchenVoidSlip s)
    {
        s.ProductName = Clip(s.ProductName, 200) ?? "";
        s.OrderNo = Clip(s.OrderNo, 40);
        s.ResourceName = Clip(s.ResourceName, 120);
        s.UnitName = Clip(s.UnitName, 40);
        s.LineNote = Clip(s.LineNote, 300);
        s.Reason = Clip(s.Reason, 80);
        s.DetailNote = Clip(s.DetailNote, 500);
        s.VoidedBy = Clip(s.VoidedBy, 200);
        s.DeviceName = Clip(s.DeviceName, 120);
    }

    /// <summary>
    /// Hủy cả đơn còn món đã báo bếp → một phiếu hủy bếp mỗi món (chưa in, Printed = false) để màn bếp hiện thẻ
    /// «Hủy» thay vì vé biến mất im lặng. [qtyOf] = số cần báo hủy của dòng (≤ 0 thì bỏ qua). Dùng chung cho hủy
    /// đơn tạm ở quầy và hủy đơn online / QR.
    /// </summary>
    public static List<PosKitchenVoidSlip> CancelledOrderKitchenVoids(Guid storeId, PosSaleOrder order,
        IEnumerable<PosSaleOrderLine> lines, Func<PosSaleOrderLine, decimal> qtyOf, string? resourceName,
        string reason, string? by, string? deviceName, DateTime now)
    {
        var rows = new List<PosKitchenVoidSlip>();
        foreach (var l in lines)
        {
            if (l.Deleted != null || string.IsNullOrWhiteSpace(l.ProductName)) continue;
            var qty = qtyOf(l);
            if (qty <= 0) continue;
            var slip = new PosKitchenVoidSlip
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                SaleOrderId = order.Id,
                OrderNo = order.OrderNo,
                ResourceSessionId = order.ResourceSessionId,
                ServiceResourceId = order.ServiceResourceId,
                ResourceName = resourceName,
                ProductId = l.ProductId,
                ProductName = l.ProductName.Trim(),
                UnitName = l.UnitName?.Trim(),
                Qty = qty,
                LineNote = l.LineNote?.Trim(),
                Reason = reason,
                VoidedAt = now,
                VoidedBy = by,
                DeviceName = deviceName?.Trim(),
                Printed = false,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = by,
            };
            ClipSlip(slip);
            rows.Add(slip);
        }
        return rows;
    }

    public static string? Clip(string? v, int max)
    {
        if (v == null) return null;
        v = v.Trim();
        if (v.Length == 0) return null;
        return v.Length <= max ? v : v[..(max - 1)] + "…";
    }

    /// <summary>Tóm tắt món: «Cà phê sữa, Trà đào +3 món».</summary>
    public static string? ProductSummary(IReadOnlyList<string> names, int take = 3)
    {
        var list = names.Where(n => !string.IsNullOrWhiteSpace(n)).Select(n => n.Trim()).ToList();
        if (list.Count == 0) return null;
        var head = string.Join(", ", list.Take(take));
        return Clip(list.Count > take ? $"{head} +{list.Count - take} món" : head, 200);
    }

    /// <summary>Tên bàn / phòng (đơn chỉ lưu id).</summary>
    public static async Task<string?> ResourceNameAsync(ZKTecoDbContext db, Guid storeId, Guid? resourceId)
    {
        if (resourceId is not Guid rid) return null;
        return await db.PosServiceResources.AsNoTracking()
            .Where(r => r.Id == rid && r.StoreId == storeId)
            .Select(r => r.Name)
            .FirstOrDefaultAsync();
    }

    /// <summary>Phiên bàn đã in tạm tính chưa (hủy sau tạm tính = cần soát).</summary>
    public static async Task<bool> AfterProvisionalBillAsync(ZKTecoDbContext db, Guid storeId, Guid? sessionId)
    {
        if (sessionId is not Guid sid) return false;
        return await db.PosResourceSessions.AsNoTracking()
            .AnyAsync(s => s.Id == sid && s.StoreId == storeId && s.Deleted == null && s.BillRequested);
    }

    /// <summary>
    /// Hủy / xóa đơn tạm đang có món. Đơn trống (HĐ tách trống, bàn chưa gọi món) không ghi — không có gì để soát.
    /// </summary>
    public static async Task AddOrderRemovalAsync(
        ZKTecoDbContext db,
        HttpContext http,
        Guid storeId,
        PosSaleOrder order,
        string actionType,
        string? actor,
        string? reason = null)
    {
        var lines = await db.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
            .Select(l => new { l.ProductName, l.Qty, l.LineTotal })
            .ToListAsync();
        MarkDeleted(http, order);
        if (lines.Count == 0 && order.Total <= 0) return;

        var now = DateTime.UtcNow;
        Add(db, new PosCancelReturnAudit
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ActionType = actionType,
            Reason = reason,
            AfterProvisionalBill = await AfterProvisionalBillAsync(db, storeId, order.ResourceSessionId),
            SaleOrderId = order.Id,
            OrderNo = order.OrderNo,
            ResourceSessionId = order.ResourceSessionId,
            ServiceResourceId = order.ServiceResourceId,
            ResourceName = await ResourceNameAsync(db, storeId, order.ServiceResourceId),
            ProductName = ProductSummary(lines.Select(l => l.ProductName).ToList()),
            Qty = lines.Sum(l => l.Qty),
            Amount = lines.Count > 0 ? lines.Sum(l => l.LineTotal) : order.Total,
            DetailNote = ZKTecoADMS.Api.Services.PosAfterBillApproval.ApproverNote(http, null),
            OccurredAt = now,
            Actor = actor,
            IsActive = true,
            CreatedAt = now,
            CreatedBy = actor,
        });
    }

    /// <summary>ExecuteUpdate không qua ChangeTracker → tự báo «Xóa đơn …» cho Lịch sử thao tác.</summary>
    public static void MarkDeleted(HttpContext http, PosSaleOrder order) =>
        Filters.ActivityTrail.Deleted(http, nameof(PosSaleOrder), order.Id, order.OrderNo);
}
