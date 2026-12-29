using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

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
            DiscountPercent = order.DiscountPercent,
            SurchargePercent = order.SurchargePercent,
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
            // Số lượng món này ở một mức giảm % (dòng app cũ không gửi % thì không tính vào mức nào).
            decimal At(List<SaleLineDto> list, decimal? percent) => list
                .Where(l => l.DiscountPercent == (percent ?? 0)
                    && OfflineLineKey(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId) == key)
                .Sum(l => l.Qty);
            // Lấy từ dòng ở mức giảm mà máy khác gọi thêm, rồi tới dòng mới nhất (dòng máy khác vừa thêm).
            foreach (var row in rows
                         .Where(r => OfflineLineKey(r.ProductId, r.VariantId, r.ToppingsJson, r.LineNote, r.UnitId) == key)
                         .OrderByDescending(r => At(merged, r.DiscountPercent) > At(client, r.DiscountPercent))
                         .ThenByDescending(r => r.CreatedAt))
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
                var moved = PosSellIndustryController.TakeSplitLine(
                    row, split.Id, storeId, take, takeKitchen, takeDisc, takeTotal, by, now);
                split.Lines.Add(moved);
                dbContext.PosSaleOrderLines.Add(moved);
                row.Qty = oldQty - take;
                row.DiscountAmount -= takeDisc;
                row.LineTotal -= takeTotal;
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

    /// <summary>
    /// Đơn / giỏ giữ lúc mất mạng phải ghi vào chi nhánh đã bán, dù máy đã đăng nhập người không có quyền ở đó. Trước đây
    /// máy chủ lặng lẽ lấy chi nhánh của người gửi: đơn bán ở A mà thu ngân B gửi lên thì doanh thu, phiếu thu, trừ kho đều
    /// vào B.
    /// <para>Đơn đã thu tiền và đúng là bán ở A (<see cref="SoldAtBranchAsync"/>) → người gửi chỉ chuyển hộ, ghi thẳng vào A.
    /// Giỏ chưa thu, hoặc không đủ căn cứ → từ chối, nói rõ cần tài khoản nào; máy bán giữ lại chờ.</para>
    /// </summary>
    /// <param name="offlineBranchId">Chi nhánh máy đang chọn lúc bán; trống = không phải đơn / giỏ giữ lúc mất mạng.</param>
    /// <returns>null = ghi tiếp được (ngữ cảnh chi nhánh đã đặt xong).</returns>
    async Task<ActionResult?> UseOfflineBranchAsync(
        string? offlineBranchId, Guid? orderBranchId, Guid? tableId, string? offlineNo, string? deviceKey, Guid? sellerId)
    {
        if (!Guid.TryParse(offlineBranchId, out var soldAt)) return null;
        if (HttpContext.BranchContext() is not { StoreUsesBranches: true, AllowedBranchIds: { } allowed } ctx) return null;
        var storeId = RequiredStoreId;
        // Đơn / bàn có chi nhánh riêng thì ghi theo đó (như SaleBranchForAsync), không theo chi nhánh máy đang chọn.
        if (orderBranchId == null && tableId is Guid t)
            orderBranchId = await dbContext.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == t && r.StoreId == storeId)
                .Select(r => r.BranchId).FirstOrDefaultAsync();
        var branch = orderBranchId ?? soldAt;
        if (allowed.Contains(branch)) return null;
        var name = await dbContext.Branches.AsNoTracking()
            .Where(b => b.Id == branch && b.StoreId == storeId && b.Deleted == null)
            .Select(b => b.Name).FirstOrDefaultAsync();
        // Chi nhánh đã xóa: không còn ai có quyền ở đó để gửi lại → ghi về chi nhánh đang thao tác như trước.
        if (name == null) return null;
        if (await SoldAtBranchAsync(storeId, branch, offlineNo, deviceKey, sellerId))
        {
            ctx.AllowedBranchIds = new HashSet<Guid>(allowed) { branch };
            ctx.CurrentBranchId = branch;
            return null;
        }
        var where = name.StartsWith("chi nhánh", StringComparison.OrdinalIgnoreCase) ? name : "chi nhánh " + name;
        return StatusCode(StatusCodes.Status403Forbidden, AppResponse<SaleOrderDto>.Fail(
            $"Đơn bán ở {where} — tài khoản này không có quyền ở đó. " +
            $"Đăng nhập tài khoản của {where} hoặc chủ cửa hàng trên máy này để gửi."));
    }

    /// <summary>
    /// Đơn offline đúng là bán ở chi nhánh này: người bán có quyền ở đó, và số hóa đơn thuộc dải mà người có quyền ở đó đã
    /// xin trên chính máy này. Vế sau do máy chủ tự ghi lúc cấp số — không chỉ tin tên người bán máy gửi lên, kẻo nhân viên
    /// chi nhánh khác tự ghi đơn sang đây được.
    /// </summary>
    async Task<bool> SoldAtBranchAsync(Guid storeId, Guid branch, string? offlineNo, string? deviceKey, Guid? sellerId)
    {
        if (sellerId is not Guid seller || PosOfflineSaleRules.SeqOf(offlineNo) is not { } seq) return false;
        var key = (deviceKey ?? "").Trim();
        var reservedBy = await dbContext.PosOfflineSerialBlocks.AsNoTracking()
            .Where(b => b.StoreId == storeId && b.DeviceKey == key && b.FromSeq <= seq && b.ToSeq >= seq)
            .Select(b => b.ReservedBy).FirstOrDefaultAsync();
        if (string.IsNullOrEmpty(reservedBy)) return false;
        var people = await dbContext.Users.AsNoTracking()
            .Where(u => (u.Id == seller && u.StoreId == storeId) || u.Email == reservedBy || u.UserName == reservedBy)
            .Select(u => new { u.Id, Reserved = u.Email == reservedBy || u.UserName == reservedBy }).ToListAsync();
        var inBranch = await NotifyRecipients.InBranchAsync(dbContext, storeId, branch, people.Select(p => p.Id).ToList());
        return inBranch.Contains(seller) && people.Any(p => p.Reserved && inBranch.Contains(p.Id));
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
