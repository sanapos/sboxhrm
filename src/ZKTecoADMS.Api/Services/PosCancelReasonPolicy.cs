using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// «Bắt buộc chọn lý do» khi hủy / trả (sell-settings ExtraJson.cancelReturnReason.enabled). Trước đây chỉ app kiểm —
/// máy cũ / máy chưa tải thiết lập mới / gọi API thẳng vẫn hủy món, hủy hóa đơn, trả hàng không lý do.
/// </summary>
public static class PosCancelReasonPolicy
{
    /// <summary>Lý do ghi thay khi dữ liệu đồng bộ lại (không được từ chối — mất dữ liệu bán offline).</summary>
    public const string MissingReasonPlaceholder = "Không ghi lý do";

    public const string RequiredPrefix = "Bắt buộc chọn lý do";

    public static bool IsEnabled(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return false;
        try
        {
            using var doc = JsonDocument.Parse(extraJson);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return false;
            foreach (var prop in doc.RootElement.EnumerateObject())
            {
                if (!string.Equals(prop.Name, "cancelReturnReason", StringComparison.OrdinalIgnoreCase)) continue;
                if (prop.Value.ValueKind != JsonValueKind.Object) return false;
                foreach (var p in prop.Value.EnumerateObject())
                    if (string.Equals(p.Name, "enabled", StringComparison.OrdinalIgnoreCase))
                        return p.Value.ValueKind == JsonValueKind.True;
                return false;
            }
        }
        catch (JsonException)
        {
        }
        return false;
    }

    public static async Task<bool> IsEnabledAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        var extra = await db.PosStoreSellSettings.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .Select(x => x.ExtraJson)
            .FirstOrDefaultAsync(ct);
        return IsEnabled(extra);
    }

    /// <summary>Thao tác trực tiếp: lỗi khi cửa hàng bắt buộc lý do mà không gửi lý do. null = cho qua.</summary>
    public static async Task<string?> RequireReasonAsync(
        ZKTecoDbContext db, Guid storeId, string? reason, string action, CancellationToken ct = default)
    {
        if (!string.IsNullOrWhiteSpace(reason)) return null;
        return await IsEnabledAsync(db, storeId, ct)
            ? $"{RequiredPrefix} {action} — cửa hàng đã bật «Bắt buộc chọn lý do» trong Kiểm soát hủy / trả."
            : null;
    }

    /// <summary>Dữ liệu đồng bộ lại (offline / phát lại): không từ chối, thiếu lý do thì ghi «Không ghi lý do».</summary>
    public static async Task<string?> ReasonForReplayAsync(
        ZKTecoDbContext db, Guid storeId, string? reason, CancellationToken ct = default)
    {
        if (!string.IsNullOrWhiteSpace(reason)) return reason.Trim();
        return await IsEnabledAsync(db, storeId, ct) ? MissingReasonPlaceholder : null;
    }
}
