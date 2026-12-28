using System.Collections.Concurrent;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cảnh báo cho chủ / quản lý (SBOX BOSS): hủy đơn đã thu tiền, hủy món đã báo bếp, giảm giá lớn, đóng ca lệch tiền.
/// Mặc định bật hết; ngưỡng giảm giá ≥ 30 % hoặc ≥ 500.000 đ, lệch ca ≥ 50.000 đ.
/// </summary>
public record PosOwnerAlertConfig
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

/// <summary>
/// Cảnh báo của cả cửa hàng (<paramref name="Common"/>) và phần đặt riêng của từng chi nhánh; chi nhánh không đặt riêng thì theo
/// phần chung.
/// </summary>
public sealed record PosOwnerAlertSet(PosOwnerAlertConfig Common, IReadOnlyDictionary<Guid, PosOwnerAlertConfig> Branches)
{
    public PosOwnerAlertConfig For(Guid? branchId) =>
        branchId is Guid id && Branches.TryGetValue(id, out var own) ? own : Common;
}

/// <summary>
/// Đọc / ghi <see cref="PosOwnerAlertSet"/> — một dòng AppSettings (StoreId, khóa <see cref="Key"/>) dạng JSON: phần chung ở cấp
/// ngoài như cũ, phần riêng nằm trong «branches» { mã chi nhánh: thiết lập }.
/// </summary>
public static class PosOwnerAlertSettings
{
    public const string Key = "pos_owner_alerts";

    static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    /// <summary>Bộ nhớ 60 giây: mỗi đơn bán đều đọc thiết lập (giảm giá lớn). Không dùng IMemoryCache (SizeLimit).</summary>
    static readonly ConcurrentDictionary<Guid, (PosOwnerAlertSet Set, DateTime At)> Cache = new();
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

    internal static PosOwnerAlertSet ParseSet(string? json)
    {
        var branches = new Dictionary<Guid, PosOwnerAlertConfig>();
        try
        {
            if (!string.IsNullOrWhiteSpace(json) && JsonNode.Parse(json)?[BranchesField] is JsonObject own)
                foreach (var (key, value) in own)
                    if (Guid.TryParse(key, out var id) && value is JsonObject)
                        branches[id] = Parse(value.ToJsonString());
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException)
        {
            // JSON hỏng: dùng mặc định, như Parse.
        }
        return new PosOwnerAlertSet(Parse(json), branches);
    }

    const string BranchesField = "branches";

    static string Serialize(PosOwnerAlertSet set)
    {
        var node = JsonSerializer.SerializeToNode(set.Common, Json)!.AsObject();
        if (set.Branches.Count > 0)
            node[BranchesField] = new JsonObject(set.Branches.Select(b =>
                KeyValuePair.Create(b.Key.ToString(), JsonSerializer.SerializeToNode(b.Value, Json))));
        return node.ToJsonString();
    }

    public static async Task<PosOwnerAlertSet> GetSetAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        if (Cache.TryGetValue(storeId, out var hit) && DateTime.UtcNow - hit.At < CacheFor) return hit.Set;
        var raw = await db.AppSettings.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Key == Key)
            .Select(s => s.Value)
            .FirstOrDefaultAsync(ct);
        var set = ParseSet(raw);
        Cache[storeId] = (set, DateTime.UtcNow);
        return set;
    }

    /// <summary>Phần chung của cửa hàng.</summary>
    public static async Task<PosOwnerAlertConfig> GetAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default) =>
        (await GetSetAsync(db, storeId, ct)).Common;

    /// <summary>Thiết lập áp dụng cho việc của một chi nhánh (null = trụ sở).</summary>
    public static async Task<PosOwnerAlertConfig> GetAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, CancellationToken ct = default)
    {
        var set = await GetSetAsync(db, storeId, ct);
        if (set.Branches.Count > 0 && branchId == null)
            branchId = BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId, ct));
        return set.For(branchId);
    }

    /// <summary>Lưu phần chung; phần riêng của các chi nhánh giữ nguyên (app cũ không biết tới phần riêng).</summary>
    public static async Task<PosOwnerAlertConfig> SaveAsync(ZKTecoDbContext db, Guid storeId, PosOwnerAlertConfig cfg,
        string? by, CancellationToken ct = default) =>
        (await SaveAsync(db, storeId, null, cfg, by, ct)).Common;

    /// <summary>
    /// Lưu phần chung (<paramref name="branchId"/> null) hoặc phần riêng của một chi nhánh; <paramref name="cfg"/> null = bỏ phần
    /// riêng, chi nhánh quay về theo phần chung.
    /// </summary>
    public static async Task<PosOwnerAlertSet> SaveAsync(ZKTecoDbContext db, Guid storeId, Guid? branchId, PosOwnerAlertConfig? cfg,
        string? by, CancellationToken ct = default)
    {
        await Gate.WaitAsync(ct);
        try { return await SaveCoreAsync(db, storeId, branchId, cfg, by, ct); }
        finally { Gate.Release(); }
    }

    /// <summary>Phần chung và phần riêng các chi nhánh nằm trong một dòng: hai lần lưu sát nhau phải nối tiếp.</summary>
    static readonly SemaphoreSlim Gate = new(1, 1);

    static async Task<PosOwnerAlertSet> SaveCoreAsync(ZKTecoDbContext db, Guid storeId, Guid? branchId, PosOwnerAlertConfig? cfg,
        string? by, CancellationToken ct)
    {
        cfg = cfg?.Clamp();
        var now = DateTime.UtcNow;
        // AsTracking: DbContext mặc định NoTracking — thiếu thì sửa dòng có sẵn không được lưu.
        var row = await db.AppSettings.IgnoreQueryFilters().AsTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Key == Key, ct);
        var before = ParseSet(row?.Value);
        PosOwnerAlertSet set;
        if (branchId is Guid id)
        {
            var own = before.Branches.ToDictionary(b => b.Key, b => b.Value);
            if (cfg == null) own.Remove(id);
            else own[id] = cfg;
            set = before with { Branches = own };
        }
        else
        {
            set = before with { Common = cfg ?? new PosOwnerAlertConfig() };
        }
        var json = Serialize(set);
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
        Cache[storeId] = (set, DateTime.UtcNow);
        return set;
    }

    /// <summary>Cho test: bỏ bộ nhớ đệm.</summary>
    internal static void Forget(Guid storeId) => Cache.TryRemove(storeId, out _);
}
