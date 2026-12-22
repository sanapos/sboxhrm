using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Số hóa đơn offline (OFF-xxxxxx) chỉ hợp lệ khi nằm trong dải máy chủ đã cấp cho CHÍNH máy gửi lên.
/// Số offline được nhiều đặc quyền (bỏ kiểm tra ca thu ngân, tin đơn giá máy gửi, lùi ngày bán, ghi người bán khác),
/// nên trước đây ai có quyền bán cũng tự đặt «OFF-123» để lách; số trùng với máy khác thì chiếm luôn đơn của máy đó
/// (máy thật gửi sau nhận lại đơn cũ, đơn của nó mất). Dải số cấp tuần tự theo cửa hàng, không chồng nhau →
/// một số chỉ thuộc một máy.
/// </summary>
public static class PosOfflineNoGuard
{
    public static string Message(string offlineNo) =>
        $"Số hóa đơn offline {offlineNo} không do máy chủ cấp cho máy này — không ghi nhận. " +
        "Mở «Bán offline & kiểm soát» trên đúng máy đã bán để gửi lại, hoặc nhập đơn thường.";

    /// <returns>null = hợp lệ; ngược lại là lý do từ chối.</returns>
    public static async Task<string?> RejectReasonAsync(
        ZKTecoDbContext db, Guid storeId, string offlineNo, string? deviceKey, CancellationToken ct = default)
    {
        var seq = PosOfflineSaleRules.SeqOf(offlineNo);
        var key = (deviceKey ?? "").Trim();
        if (key.Length > 128) key = key[..128];
        if (seq is not { } s || key.Length == 0) return Message(offlineNo);
        var issued = await db.PosOfflineSerialBlocks.AsNoTracking()
            .AnyAsync(b => b.StoreId == storeId && b.DeviceKey == key && b.FromSeq <= s && b.ToSeq >= s, ct);
        return issued ? null : Message(offlineNo);
    }
}
