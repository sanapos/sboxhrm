using System.Collections.Concurrent;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cửa hàng có màn bếp (KDS) đang dùng không — để phiếu bếp in lỗi KHÔNG kéo món ra khỏi màn bếp.
/// Tiêu chí (một trong hai):
///  • có màn KDS tải vé trong <see cref="SeenWindow"/> gần nhất (màn KDS hỏi vé ít nhất 30 giây / lần, ghi nhớ
///    trong bộ nhớ máy chủ — khởi động lại máy chủ thì nửa phút sau màn bếp hỏi lại là có lại);
///  • có thao tác bếp trên KDS (bắt đầu làm / làm xong / ra món) trong <see cref="ActionWindow"/> gần nhất — ghi
///    trong CSDL nên vẫn đúng ngay sau khi khởi động lại máy chủ.
/// </summary>
internal static class PosKdsActivity
{
    public static readonly TimeSpan SeenWindow = TimeSpan.FromMinutes(15);
    public static readonly TimeSpan ActionWindow = TimeSpan.FromHours(12);

    static readonly ConcurrentDictionary<Guid, DateTime> LastSeen = new();

    /// <summary>Màn KDS vừa tải vé.</summary>
    public static void MarkSeen(Guid storeId, DateTime? at = null) => LastSeen[storeId] = at ?? DateTime.UtcNow;

    /// <summary>Chỉ dùng trong test.</summary>
    internal static void Forget(Guid storeId) => LastSeen.TryRemove(storeId, out _);

    public static async Task<bool> IsActiveAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        var now = DateTime.UtcNow;
        if (LastSeen.TryGetValue(storeId, out var seen) && now - seen <= SeenWindow) return true;
        var since = now - ActionWindow;
        return await db.PosSaleOrderLines.AsNoTracking()
            .AnyAsync(l => l.StoreId == storeId && l.Deleted == null
                && ((l.KitchenDoneAt != null && l.KitchenDoneAt >= since)
                    || (l.KitchenPrepStatus == PosKitchenKdsHelper.Cooking && l.UpdatedAt != null && l.UpdatedAt >= since)),
                ct);
    }
}
