using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Mỗi sáng (sau 08:00 giờ VN) gửi quản lý cửa hàng 1 thông báo tổng hợp: lô hết hạn / sắp hết hạn
/// (theo «số ngày cảnh báo» từng hàng) và hàng dưới tồn tối thiểu. Trước đây tồn thấp chỉ báo lúc bán,
/// HSD không có thông báo. Chống gửi trùng: đã có thông báo cùng tiêu đề cho cửa hàng từ 00:00 hôm nay.
/// <para>Cửa hàng nhiều chi nhánh: tính theo kho từng chi nhánh, quản lý chi nhánh nào nhận phần của chi nhánh đó, người xem
/// nhiều chi nhánh nhận một thông báo gộp.</para>
/// </summary>
public class PosStockAlertBackgroundService(IServiceProvider sp, ILogger<PosStockAlertBackgroundService> logger)
    : BackgroundService
{
    internal const string ExpiryTitle = "Cảnh báo hạn sử dụng";
    internal const string LowStockTitle = "Hàng cần nhập thêm";
    static readonly TimeSpan VnOffset = TimeSpan.FromHours(7);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Task.Delay(TimeSpan.FromMinutes(2), stoppingToken);
        // Bản tổng hợp chỉ gửi 1 lần / ngày → sau lần chạy xong trong ngày không quét lại toàn bảng
        // PosProducts / lô của mọi cửa hàng mỗi 30 phút (trước đây chạy suốt từ 08:00 tới nửa đêm).
        DateTime? doneVnDate = null;
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var vnNow = DateTime.UtcNow + VnOffset;
                if (vnNow.Hour >= 8 && doneVnDate != vnNow.Date)
                {
                    await RunOnceAsync(stoppingToken);
                    doneVnDate = vnNow.Date;
                }
            }
            catch (Exception ex) { logger.LogError(ex, "PosStockAlert run failed"); }
            await Task.Delay(TimeSpan.FromMinutes(30), stoppingToken);
        }
    }

    internal async Task RunOnceAsync(CancellationToken ct)
    {
        using var scope = sp.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        var notifications = scope.ServiceProvider.GetRequiredService<ISystemNotificationService>();
        var dayStartUtc = (DateTime.UtcNow + VnOffset).Date - VnOffset;
        var horizon = PosStockLotHelper.ExpiryCutoffUtc().AddDays(365);
        var tracked = new[] { PosProductType.Goods, PosProductType.Material, PosProductType.Topping } /* topping có tồn (trân châu đóng gói) cũng cần cảnh báo */;

        var storeIds = await db.PosStockLots.AsNoTracking()
            .Where(l => l.Deleted == null && l.IsActive && l.Status == PosStockLotStatus.Active &&
                        l.QtyOnHand > 0 && l.ExpiryDate != null && l.ExpiryDate <= horizon)
            .Select(l => l.StoreId)
            .Union(db.PosProducts.AsNoTracking()
                .Where(p => p.Deleted == null && p.IsActive && tracked.Contains(p.ProductType) &&
                            p.MinStockQty > 0 && (p.OnHandQty <= p.MinStockQty
                                // Tổng còn đủ nhưng một kho chi nhánh có thể đã cạn.
                                || db.PosBranchStocks.Any(b => b.ProductId == p.Id && b.StoreId == p.StoreId)))
                .Select(p => p.StoreId))
            .Distinct()
            .ToListAsync(ct);

        foreach (var storeId in storeIds)
        {
            if (ct.IsCancellationRequested) break;
            try { await NotifyStoreAsync(db, notifications, storeId, dayStartUtc, ct); }
            catch (Exception ex) { logger.LogWarning(ex, "PosStockAlert store {StoreId} failed", storeId); }
        }
    }

    internal static async Task NotifyStoreAsync(ZKTecoDbContext db, ISystemNotificationService notifications,
        Guid storeId, DateTime dayStartUtc, CancellationToken ct)
    {
        // Báo tồn thấp theo đơn (PosNotificationHelper.NotifyLowStockAsync) dùng chung tiêu đề nhưng có
        // RelatedEntityId = món → chỉ bản tổng hợp (RelatedEntityId null) mới chặn gửi lại bản tổng hợp.
        var sentToday = await db.Notifications.AsNoTracking()
            .Where(n => n.StoreId == storeId && n.Timestamp >= dayStartUtc &&
                        (n.Title == ExpiryTitle || (n.Title == LowStockTitle && n.RelatedEntityId == null)))
            .Select(n => n.Title)
            .Distinct()
            .ToListAsync(ct);
        var branches = (await BranchStockService.GetStoreBranchesAsync(db, storeId, ct)).Where(b => b.IsActive).ToList();
        var hq = BranchStockService.ResolveHeadquarter(branches);
        var split = branches.Count >= 2;

        if (!sentToday.Contains(ExpiryTitle))
        {
            var lots = await PosStockAlertHelper.ExpiryLotsAsync(db, storeId, ct);
            var parts = new List<Part>();
            foreach (var g in lots.GroupBy(l => split ? (branches.Any(b => b.Id == l.BranchId) ? l.BranchId : hq) : null))
            {
                var expired = g.Where(l => l.Expired).ToList();
                var soon = g.Where(l => !l.Expired).ToList();
                var text = new List<string>();
                // Ngắn: số lô + tên trước, việc cần làm sau; «sắp hết» không bị cắt mất khi có lô đã hết.
                if (expired.Count > 0)
                    text.Add($"{expired.Count} lô hết hạn: {Names(expired.Select(l => l.ProductName))} — cần xuất hủy");
                if (soon.Count > 0)
                    text.Add($"{soon.Count} lô sắp hết: {Names(soon.Select(l => $"{l.ProductName} ({l.DaysLeft} ngày)"))}");
                var brief = string.Join(", ", new[]
                {
                    expired.Count > 0 ? $"{expired.Count} lô hết hạn" : null,
                    soon.Count > 0 ? $"{soon.Count} lô sắp hết" : null,
                }.OfType<string>());
                parts.Add(new Part(g.Key, LabelOf(g.Key), string.Join(" · ", text), brief, expired.Count > 0));
            }
            await SendAsync(db, notifications, storeId, ExpiryTitle, "PosReportExpiry", parts,
                urgent => urgent ? NotificationType.Error : NotificationType.Reminder, ct);
        }

        if (!sentToday.Contains(LowStockTitle))
        {
            var parts = new List<Part>();
            foreach (var (branchId, low) in await LowStockAsync(db, storeId, split ? branches : [], hq, ct))
            {
                // Cùng mẫu với báo theo đơn: «Đường hết · Sữa tươi còn 3 (tối thiểu 10)», số kiểu Việt.
                var outCount = low.Count(p => p.OnHand <= 0);
                var head = $"{low.Count} món" + (outCount > 0 ? $" ({outCount} đã hết)" : "");
                var shown = low.Take(2)
                    .Select(p => PosNotificationHelper.LowStockText(p.Name, p.OnHand, p.MinStock))
                    .ToList();
                if (low.Count > 2) shown.Add($"+{low.Count - 2} món");
                parts.Add(new Part(branchId, LabelOf(branchId), $"{head}: {string.Join(" · ", shown)}", head, false));
            }
            await SendAsync(db, notifications, storeId, LowStockTitle, "PosProduct", parts, _ => NotificationType.Reminder, ct);
        }

        string? LabelOf(Guid? id) => split ? branches.FirstOrDefault(b => b.Id == id)?.Name.Trim() : null;
    }

    /// <summary>Phần của một chi nhánh. <paramref name="Brief"/> dùng khi người nhận xem nhiều chi nhánh.</summary>
    sealed record Part(Guid? BranchId, string? Label, string Detail, string Brief, bool Urgent);

    internal sealed record LowItem(string Name, decimal OnHand, decimal MinStock);

    /// <summary>Mỗi người một thông báo: xem một chi nhánh → kể tên món; xem nhiều chi nhánh → số món từng chi nhánh.</summary>
    static async Task SendAsync(ZKTecoDbContext db, ISystemNotificationService notifications, Guid storeId,
        string title, string entityType, List<Part> parts, Func<bool, NotificationType> type, CancellationToken ct)
    {
        var mine = new Dictionary<Guid, List<Part>>();
        foreach (var part in parts)
            foreach (var id in await NotifyRecipients.PickAsync(db, storeId, part.BranchId, NotifyRecipients.ManagerRoles,
                         new("PosProducts"), ct: ct))
            {
                if (!mine.TryGetValue(id, out var list)) mine[id] = list = [];
                list.Add(part);
            }
        foreach (var group in mine.GroupBy(m => string.Join('|', m.Value.Select(p => p.BranchId))))
        {
            var seen = group.First().Value;
            var message = seen.Count == 1
                ? PosLowStock.WithLabel(seen[0].Label, seen[0].Detail)
                : string.Join(" · ", seen.Select(p => PosLowStock.WithLabel(p.Label, p.Brief)));
            await notifications.CreateAndSendToBranchAsync(seen.Count == 1 ? seen[0].BranchId : null,
                group.Select(m => m.Key).ToList(), type(seen.Any(p => p.Urgent)), title, message,
                relatedEntityType: entityType, categoryCode: NotificationCategoryCodes.PosStock, storeId: storeId);
        }
    }

    /// <summary>
    /// Hàng dưới mức tối thiểu của từng kho. Không chia chi nhánh → một nhóm, tính tổng tồn. Có chia → chỉ xét món kho đó thật sự
    /// có giữ: chi nhánh thì phải từng nhập món; trụ sở (tồn = tổng trừ chi nhánh khác) mà đang bằng 0 trong khi chi nhánh
    /// khác còn hàng thì phải có nhập xuất tại trụ sở trong 60 ngày, nếu không coi như món chỉ bán ở chi nhánh kia.
    /// </summary>
    internal static async Task<List<(Guid? BranchId, List<LowItem> Items)>> LowStockAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyList<BranchStockService.BranchInfo> branches, Guid? hq, CancellationToken ct)
    {
        var tracked = new[] { PosProductType.Goods, PosProductType.Material, PosProductType.Topping };
        var products = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive &&
                        tracked.Contains(p.ProductType) && p.MinStockQty > 0)
            .OrderBy(p => p.OnHandQty)
            .Select(p => new { p.Id, p.Name, p.OnHandQty, p.MinStockQty })
            .ToListAsync(ct);
        if (branches.Count == 0)
        {
            var low = products.Where(p => p.OnHandQty <= p.MinStockQty)
                .Select(p => new LowItem(p.Name, p.OnHandQty, p.MinStockQty)).ToList();
            return low.Count == 0 ? [] : [(null, low)];
        }

        var result = new List<(Guid?, List<LowItem>)>();
        var ids = products.Select(p => p.Id).ToList();
        foreach (var branch in branches)
        {
            var qty = await PosLowStock.BranchQtyAsync(db, storeId, branch.Id, ids, ct);
            var low = products.Where(p => qty.TryGetValue(p.Id, out var q) && q <= p.MinStockQty)
                .Select(p => (p.Id, p.OnHandQty, Item: new LowItem(p.Name, qty[p.Id], p.MinStockQty))).ToList();
            if (branch.Id == hq)
            {
                var doubt = low.Where(p => p.Item.OnHand <= 0 && p.OnHandQty > 0).Select(p => p.Id).ToList();
                if (doubt.Count > 0)
                {
                    var since = DateTime.UtcNow.AddDays(-60);
                    var moved = (await db.PosStockTransactions.AsNoTracking()
                        .Where(t => t.StoreId == storeId && doubt.Contains(t.ProductId) && t.CreatedAt >= since
                                    && (t.BranchId == null || t.BranchId == hq))
                        .Select(t => t.ProductId).Distinct().ToListAsync(ct)).ToHashSet();
                    low.RemoveAll(p => doubt.Contains(p.Id) && !moved.Contains(p.Id));
                }
            }
            if (low.Count > 0) result.Add((branch.Id, low.OrderBy(p => p.Item.OnHand).Select(p => p.Item).ToList()));
        }
        return result;
    }

    static string Names(IEnumerable<string> names)
    {
        var list = names.ToList();
        return string.Join(", ", list.Take(2)) + (list.Count > 2 ? $"… (+{list.Count - 2})" : "");
    }
}
