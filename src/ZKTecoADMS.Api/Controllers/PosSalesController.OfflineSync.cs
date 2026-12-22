using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosSalesController
{
    static string OfflineLineKey(Guid productId, Guid? variantId, string? toppingsJson, string? lineNote, Guid? unitId) =>
        KitchenMergeKey(productId, variantId, toppingsJson, lineNote) + "|u:" + (unitId?.ToString("N") ?? "");

    /// <summary>Số lượng mỗi món có trên đơn máy chủ (gộp 3 chiều) mà hóa đơn offline không có — máy khác gọi thêm.</summary>
    internal static Dictionary<string, decimal> RemoteExtrasByKey(List<SaleLineDto> client, List<SaleLineDto> merged)
    {
        var c = client
            .GroupBy(l => OfflineLineKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId))
            .ToDictionary(g => g.Key, g => g.Sum(x => x.Qty));
        return merged
            .GroupBy(l => OfflineLineKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId))
            .Select(g => (g.Key, Extra: g.Sum(x => x.Qty) - c.GetValueOrDefault(g.Key)))
            .Where(x => x.Extra > 0)
            .ToDictionary(x => x.Key, x => x.Extra);
    }

    /// <summary>
    /// Đồng bộ hóa đơn offline của một bàn mà trong lúc mất mạng máy khác đã gọi thêm món (có trên máy chủ, không có trên
    /// hóa đơn khách đã trả). Trước đây món đó bị xóa khỏi bàn khi hoàn tất (chỉ còn một dòng ghi chú «chưa thu»), kể cả
    /// món bếp đã làm. Giờ chuyển sang một bill tách chưa trả của cùng bàn (giữ trạng thái bếp, nhân viên, giá) — thanh
    /// toán bàn xong bill tách vẫn còn để thu.
    /// </summary>
    /// <returns>Số đơn tách, hoặc null khi không có món nào phải tách.</returns>
    async Task<string?> SplitRemoteExtrasForOfflineSyncAsync(
        Guid storeId, PosSaleOrder order, List<SaleLineDto> client, List<SaleLineDto> merged)
    {
        var extras = RemoteExtrasByKey(client, merged);
        if (extras.Count == 0) return null;
        var rows = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        var split = new PosSaleOrder
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            OrderNo = await PosSaleStockHelper.NextOrderNoAsync(dbContext, storeId),
            Status = PosSaleOrderStatus.Draft,
            PaymentMethod = order.PaymentMethod,
            CustomerName = order.CustomerName,
            ServiceResourceId = order.ServiceResourceId,
            ResourceSessionId = null,
            SplitFromOrderId = order.Id,
            ServiceStartedAt = order.ServiceStartedAt,
            SaleDate = now,
            SalesChannel = string.IsNullOrWhiteSpace(order.SalesChannel) ? "Bán thường" : order.SalesChannel,
            PriceListId = order.PriceListId,
            PriceListName = order.PriceListName,
            Note = $"Máy khác gọi thêm lúc mất mạng — tách từ {order.OrderNo}, chưa thu",
            LockVersion = 1,
            IsActive = true,
            CreatedBy = by,
            CreatedAt = now,
        };
        var rates = PosSellIndustryController.TaxRates(order);
        // Thêm đơn tách vào ngữ cảnh TRƯỚC khi chuyển dòng (như Tách bill) — dòng đổi đơn cha không bị coi là mồ côi.
        dbContext.PosSaleOrders.Add(split);
        foreach (var (key, want) in extras)
        {
            var left = want;
            // Lấy từ dòng mới nhất (dòng máy khác vừa thêm) trước.
            foreach (var row in rows
                         .Where(r => OfflineLineKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.UnitId) == key)
                         .OrderByDescending(r => r.CreatedAt))
            {
                if (left <= 0) break;
                var take = Math.Min(left, row.Qty);
                if (take <= 0) continue;
                left -= take;
                if (take >= row.Qty)
                {
                    order.Lines!.Remove(row);
                    row.SaleOrderId = split.Id;
                    row.UpdatedAt = now;
                    row.UpdatedBy = by;
                    split.Lines.Add(row);
                    continue;
                }
                var oldQty = row.Qty;
                var takeDisc = Math.Round(row.DiscountAmount * take / oldQty, 0, MidpointRounding.AwayFromZero);
                var takeTotal = Math.Round(row.LineTotal * take / oldQty, 0, MidpointRounding.AwayFromZero);
                // Phần đã báo bếp đi theo món máy khác gọi thêm (phần máy này bán đã có trên hóa đơn offline).
                var takeKitchen = Math.Min(take, row.KitchenSentQty);
                var moved = PosSellIndustryController.CloneSplitLine(
                    row, split.Id, storeId, take, takeKitchen, takeDisc, takeTotal, by, now);
                split.Lines.Add(moved);
                dbContext.PosSaleOrderLines.Add(moved);
                row.Qty = oldQty - take;
                row.DiscountAmount -= takeDisc;
                row.LineTotal -= takeTotal;
                row.KitchenSentQty = Math.Max(0, row.KitchenSentQty - takeKitchen);
                row.KitchenDoneQty = Math.Min(row.KitchenDoneQty, row.KitchenSentQty);
                if (row.KitchenSentQty <= 0)
                {
                    row.KitchenSentAt = null;
                    row.KitchenRound = 0;
                }
                row.UpdatedAt = now;
                row.UpdatedBy = by;
            }
        }
        if (split.Lines.Count == 0)
        {
            dbContext.Entry(split).State = EntityState.Detached;
            return null;
        }
        PosSellIndustryController.RecalcOrderTotals(split, rates);
        await dbContext.SaveChangesAsync();
        return split.OrderNo;
    }

    /// <summary>Gắn số hóa đơn offline vào đơn đã có (chưa có số) — không ghi đè số khác, trùng số thì bỏ qua.</summary>
    async Task StampOfflineNoOnExistingAsync(
        Guid storeId, Guid orderId, string offlineNo, DateTime? offlineAt, string? deviceKey)
    {
        var stamp = new PosSaleOrder();
        PosOfflineSaleRules.Stamp(stamp, offlineNo, offlineAt, deviceKey);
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
}
