using System.Collections.Concurrent;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cảnh báo cho chủ / quản lý (SBOX BOSS): hủy đơn đã thu tiền, hủy món đã báo bếp, giảm giá lớn, đóng ca lệch tiền.
/// Mặc định bật hết; ngưỡng giảm giá ≥ 30 % hoặc ≥ 500.000 đ, lệch ca ≥ 50.000 đ.
/// </summary>
public sealed record PosOwnerAlertConfig
{
    public bool CancelPaid { get; init; } = true;
    public bool KitchenVoid { get; init; } = true;
    public bool BigDiscount { get; init; } = true;

    /// <summary>Giảm tay ≥ ngần này % tiền hàng thì báo (0 = không xét theo %).</summary>
    public decimal DiscountPercent { get; init; } = 30;

    /// <summary>Giảm tay ≥ ngần này đồng thì báo (0 = không xét theo số tiền).</summary>
    public decimal DiscountAmount { get; init; } = 500_000;

    public bool ShiftDiff { get; init; } = true;

    /// <summary>Đóng ca lệch (thừa hoặc thiếu) ≥ ngần này đồng thì báo.</summary>
    public decimal ShiftDiffAmount { get; init; } = 50_000;

    /// <summary>Giới hạn giá trị hợp lệ (số âm → 0, % ≤ 100).</summary>
    public PosOwnerAlertConfig Clamp() => this with
    {
        DiscountPercent = Math.Clamp(Math.Round(DiscountPercent, 1), 0, 100),
        DiscountAmount = Math.Max(0, Math.Round(DiscountAmount, 0)),
        ShiftDiffAmount = Math.Max(0, Math.Round(ShiftDiffAmount, 0)),
    };

    /// <summary>
    /// Giảm tay (không tính khuyến mãi tự áp / voucher / điểm) có vượt ngưỡng không.
    /// <paramref name="goodsTotal"/> = tiền hàng trước giảm.
    /// </summary>
    public bool IsBigDiscount(decimal manualDiscount, decimal goodsTotal)
    {
        if (!BigDiscount || manualDiscount <= 0) return false;
        if (DiscountAmount > 0 && manualDiscount >= DiscountAmount) return true;
        return DiscountPercent > 0 && goodsTotal > 0 && manualDiscount * 100m >= DiscountPercent * goodsTotal;
    }

    public bool IsShiftDiffAlert(decimal difference) =>
        ShiftDiff && difference != 0 && Math.Abs(difference) >= Math.Max(1, ShiftDiffAmount);
}

/// <summary>Đọc / ghi <see cref="PosOwnerAlertConfig"/> — một dòng AppSettings (StoreId, khóa <see cref="Key"/>) dạng JSON.</summary>
public static class PosOwnerAlertSettings
{
    public const string Key = "pos_owner_alerts";

    static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    /// <summary>Bộ nhớ 60 giây: mỗi đơn bán đều đọc thiết lập (giảm giá lớn). Không dùng IMemoryCache (SizeLimit).</summary>
    static readonly ConcurrentDictionary<Guid, (PosOwnerAlertConfig Config, DateTime At)> Cache = new();
    static readonly TimeSpan CacheFor = TimeSpan.FromSeconds(60);

    public static PosOwnerAlertConfig Parse(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new PosOwnerAlertConfig();
        try
        {
            return (JsonSerializer.Deserialize<PosOwnerAlertConfig>(json, Json) ?? new PosOwnerAlertConfig()).Clamp();
        }
        catch (JsonException)
        {
            return new PosOwnerAlertConfig();
        }
    }

    public static async Task<PosOwnerAlertConfig> GetAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        if (Cache.TryGetValue(storeId, out var hit) && DateTime.UtcNow - hit.At < CacheFor) return hit.Config;
        var raw = await db.AppSettings.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Key == Key)
            .Select(s => s.Value)
            .FirstOrDefaultAsync(ct);
        var cfg = Parse(raw);
        Cache[storeId] = (cfg, DateTime.UtcNow);
        return cfg;
    }

    public static async Task<PosOwnerAlertConfig> SaveAsync(ZKTecoDbContext db, Guid storeId, PosOwnerAlertConfig cfg,
        string? by, CancellationToken ct = default)
    {
        cfg = cfg.Clamp();
        var json = JsonSerializer.Serialize(cfg, Json);
        var now = DateTime.UtcNow;
        // AsTracking: DbContext mặc định NoTracking — thiếu thì sửa dòng có sẵn không được lưu.
        var row = await db.AppSettings.IgnoreQueryFilters().AsTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Key == Key, ct);
        if (row != null)
        {
            row.Value = json;
            row.IsActive = true;
            row.Deleted = null;
            row.UpdatedAt = now;
            row.UpdatedBy = by;
        }
        else
        {
            db.AppSettings.Add(new AppSettings
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                Key = Key,
                Value = json,
                Group = "Notifications",
                DataType = "json",
                Description = "Cảnh báo cho chủ cửa hàng (hủy đơn, hủy món, giảm giá lớn, lệch ca)",
                IsPublic = false,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = by,
            });
        }
        await db.SaveChangesAsync(ct);
        Cache[storeId] = (cfg, DateTime.UtcNow);
        return cfg;
    }

    /// <summary>Cho test: bỏ bộ nhớ đệm.</summary>
    internal static void Forget(Guid storeId) => Cache.TryRemove(storeId, out _);
}
