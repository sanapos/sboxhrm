using Microsoft.AspNetCore.SignalR;
using ZKTecoADMS.Api.Hubs;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Push realtime sơ đồ bàn / draft POS tới group store_{id} trên AttendanceHub.
/// Client poll vẫn là fallback.
/// </summary>
internal static class PosFloorRealtimeHelper
{
    public static string StoreGroup(Guid storeId) => $"store_{storeId}";

    public static void Notify(
        IHubContext<AttendanceHub>? hub,
        Guid storeId,
        string reason,
        Guid? orderId = null,
        Guid? resourceId = null,
        Guid? sessionId = null,
        string? tableName = null,
        string? message = null,
        string? orderNo = null,
        string? externalOrderId = null,
        decimal? amount = null,
        Guid? branchId = null,
        bool? needsCashier = null,
        string? source = null,
        decimal? receivedAmount = null)
    {
        if (hub == null || storeId == Guid.Empty || string.IsNullOrWhiteSpace(reason))
            return;

        _ = hub.Clients.Group(StoreGroup(storeId)).SendAsync(
            "PosFloorChanged",
            new
            {
                storeId,
                reason,
                orderId,
                resourceId,
                sessionId,
                tableName,
                message,
                orderNo,
                externalOrderId,
                amount,
                branchId,
                // Tiền chuyển khoản về: true = máy chủ cần thu ngân xử lý (app không tự chốt giỏ); source = ai tạo
                // lệnh chờ («qr-guest» = khách tự trả QR); receivedAmount = tổng đã nhận (cộng các lần bù).
                needsCashier,
                source,
                receivedAmount,
                at = DateTime.UtcNow,
            });
    }
}
