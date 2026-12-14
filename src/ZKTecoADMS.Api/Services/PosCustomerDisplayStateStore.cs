using System.Collections.Concurrent;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Extensions.Caching.Distributed;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cache trạng thái màn hình phụ theo cửa hàng / mã xem công khai (máy khác mở link).
/// Giữ memory + file để sống qua recycle API (single instance), Redis khi chạy nhiều API.
///
/// Mã xem:
/// - «mã cửa hàng-mã máy» — link RIÊNG của từng máy thu ngân (không lẫn đơn quầy khác).
/// - «mã cửa hàng» — link chung (bản cũ). Chỉ MỘT máy giữ: máy đẩy đầu tiên; máy giữ ngừng cập nhật quá
///   <see cref="SharedOwnerTimeout"/> thì máy khác giành; máy có thể ép giành (claimShared).
///   POS bản cũ (không gửi mã máy) vẫn ghi thẳng như trước.
/// </summary>
public static partial class PosCustomerDisplayStateStore
{
    private static readonly ConcurrentDictionary<Guid, Entry> ByStore = new();
    private static readonly ConcurrentDictionary<string, Entry> ByViewerCode =
        new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Máy đang giữ link chung: mã cửa hàng → (mã máy, lần cập nhật cuối).</summary>
    private static readonly ConcurrentDictionary<string, (string Device, DateTime SeenUtc)> SharedOwner =
        new(StringComparer.OrdinalIgnoreCase);
    private static readonly object FileLock = new();
    private static readonly object OwnerLock = new();
    private static bool _loaded;
    private static Timer? _persistTimer;

    /// <summary>Máy giữ link chung im lặng quá lâu (POS đẩy lại 45 giây/lần) → máy khác được giành.</summary>
    public static readonly TimeSpan SharedOwnerTimeout = TimeSpan.FromMinutes(3);

    /// <summary>Trạng thái cũ hơn mức này không ghi xuống file / bị dọn khỏi bộ nhớ.</summary>
    static readonly TimeSpan KeepFor = TimeSpan.FromDays(2);

    /// <summary>Bật khi Redis kết nối được lúc khởi động — chia sẻ trạng thái giữa nhiều API.</summary>
    public static bool UseDistributed { get; set; }

    private static DateTime _distributedDownUntil = DateTime.MinValue;
    private const string DistPrefix = "pos_cd_v1_";
    private const string DistOwnerPrefix = "pos_cd_owner_v1_";

    private sealed record Entry(string Json, DateTime UpdatedUtc, Guid StoreId, string ViewerCode);

    /// <summary>Kết quả đọc: JSON + lúc máy thu ngân đẩy (để màn xem từ xa biết dữ liệu đã cũ).</summary>
    public sealed record Snapshot(string Json, DateTime UpdatedUtc);

    [GeneratedRegex("^[A-Za-z0-9]{3,12}$")]
    private static partial Regex DeviceCodeRegex();

    public static bool IsValidDeviceCode(string? deviceCode) =>
        !string.IsNullOrWhiteSpace(deviceCode) && DeviceCodeRegex().IsMatch(deviceCode.Trim());

    public static string DeviceViewerCode(string storeCode, string deviceCode) =>
        $"{storeCode.Trim()}-{deviceCode.Trim()}";

    private static string PersistPath
    {
        get
        {
            var dir = Path.Combine(AppContext.BaseDirectory, "App_Data");
            Directory.CreateDirectory(dir);
            return Path.Combine(dir, "customer-display-state.json");
        }
    }

    private static void EnsureLoaded()
    {
        if (_loaded) return;
        lock (FileLock)
        {
            if (_loaded) return;
            try
            {
                var path = PersistPath;
                if (File.Exists(path))
                {
                    var raw = File.ReadAllText(path);
                    using var doc = JsonDocument.Parse(raw);
                    if (doc.RootElement.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var el in doc.RootElement.EnumerateArray())
                        {
                            var storeId = el.TryGetProperty("storeId", out var s)
                                && Guid.TryParse(s.GetString(), out var g)
                                ? g
                                : Guid.Empty;
                            var code = el.TryGetProperty("viewerCode", out var c)
                                ? (c.GetString() ?? "").Trim()
                                : "";
                            var json = el.TryGetProperty("json", out var j) ? j.GetString() : null;
                            var updated = el.TryGetProperty("updatedUtc", out var u)
                                && DateTime.TryParse(u.GetString(), out var dt)
                                ? dt.ToUniversalTime()
                                : DateTime.UtcNow;
                            if (storeId == Guid.Empty || string.IsNullOrWhiteSpace(json) || code.Length < 4)
                                continue;
                            var entry = new Entry(json!, updated, storeId, code);
                            ByViewerCode[code] = entry;
                            if (!ByStore.TryGetValue(storeId, out var cur) || cur.UpdatedUtc < updated)
                                ByStore[storeId] = entry;
                        }
                    }
                }
            }
            catch
            {
                // ignore corrupt file
            }
            _loaded = true;
        }
    }

    private static void PersistAll()
    {
        try
        {
            lock (FileLock)
            {
                var cutoff = DateTime.UtcNow - KeepFor;
                // Dọn mã máy cũ (máy thu ngân không còn dùng) — bộ nhớ không phình theo số máy từng bán.
                foreach (var kv in ByViewerCode)
                {
                    if (kv.Value.UpdatedUtc < cutoff) ByViewerCode.TryRemove(kv.Key, out _);
                }
                var list = ByViewerCode.Values
                    .Select(e => new
                    {
                        storeId = e.StoreId,
                        viewerCode = e.ViewerCode,
                        json = e.Json,
                        updatedUtc = e.UpdatedUtc,
                    })
                    .ToList();
                var path = PersistPath;
                File.WriteAllText(path, JsonSerializer.Serialize(list));
            }
        }
        catch
        {
            // best-effort
        }
    }

    /// <summary>
    /// Ghi state. false = mã xem đang thuộc cửa hàng khác (trước đây cửa hàng nào cũng ghi đè được màn phụ của
    /// cửa hàng khác nếu biết mã — mã hiện trên link / QR màn phụ).
    /// </summary>
    public static bool Publish(Guid storeId, string viewerCode, string json)
    {
        EnsureLoaded();
        if (storeId == Guid.Empty || string.IsNullOrWhiteSpace(json)) return false;
        var code = (viewerCode ?? "").Trim();
        if (code.Length < 4) return false;
        if (ByViewerCode.TryGetValue(code, out var owner) && owner.StoreId != storeId) return false;

        var entry = new Entry(json, DateTime.UtcNow, storeId, code);
        ByStore[storeId] = entry;
        ByViewerCode[code] = entry;
        // Giỏ đổi liên tục: ghi file tối đa 1 lần / 3 giây (trước đây ghi mỗi lần đẩy).
        _persistTimer ??= new Timer(_ => PersistAll(), null, Timeout.Infinite, Timeout.Infinite);
        _persistTimer.Change(TimeSpan.FromSeconds(3), Timeout.InfiniteTimeSpan);
        return true;
    }

    /// <summary>Đẩy + chia sẻ qua Redis (nhiều instance API). Lỗi Redis → tạm tắt 60s, vẫn dùng memory.</summary>
    public static bool Publish(Guid storeId, string viewerCode, string json, IDistributedCache? dist)
    {
        if (!Publish(storeId, viewerCode, json)) return false;
        if (!DistributedAvailable(dist)) return true;
        var code = (viewerCode ?? "").Trim();
        if (code.Length < 4) return true;
        _ = Task.Run(async () =>
        {
            try
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                // «ticks|json» — đọc lại so với bản memory, lấy bản mới hơn.
                await dist!.SetStringAsync(DistPrefix + code.ToLowerInvariant(),
                    $"{DateTime.UtcNow.Ticks}|{json}",
                    new DistributedCacheEntryOptions { AbsoluteExpirationRelativeToNow = KeepFor },
                    cts.Token);
            }
            catch { MarkDistributedDown(); }
        });
        return true;
    }

    /// <summary>
    /// Máy (có mã máy) đẩy state: luôn ghi vào link riêng «mã cửa hàng-mã máy»; ghi vào link chung «mã cửa hàng»
    /// chỉ khi máy này đang / được giữ link chung. Trả null = mã xem thuộc cửa hàng khác / mã máy sai.
    /// </summary>
    public static async Task<(bool Ok, bool SharedOwned)?> PublishFromDeviceAsync(
        Guid storeId, string storeCode, string deviceCode, string json, bool claimShared, IDistributedCache? dist)
    {
        var shared = (storeCode ?? "").Trim();
        var device = (deviceCode ?? "").Trim();
        if (shared.Length < 4 || !IsValidDeviceCode(device)) return null;
        if (!Publish(storeId, DeviceViewerCode(shared, device), json, dist)) return null;

        var owned = await TakeSharedOwnershipAsync(shared, device, claimShared, dist);
        if (owned && !Publish(storeId, shared, json, dist)) return null;
        return (true, owned);
    }

    /// <summary>Máy này giữ (hoặc vừa giành được) link chung không.</summary>
    static async Task<bool> TakeSharedOwnershipAsync(string storeCode, string device, bool claim, IDistributedCache? dist)
    {
        var now = DateTime.UtcNow;
        (string Device, DateTime SeenUtc)? current = SharedOwner.TryGetValue(storeCode, out var mem) ? mem : null;
        var distKey = DistOwnerPrefix + storeCode.ToLowerInvariant();
        if (DistributedAvailable(dist))
        {
            try
            {
                var task = dist!.GetStringAsync(distKey);
                if (await Task.WhenAny(task, Task.Delay(400)) == task)
                {
                    var raw = await task;
                    var bar = raw?.IndexOf('|') ?? -1;
                    if (bar > 0 && long.TryParse(raw![(bar + 1)..], out var ticks)
                        && (current == null || current.Value.SeenUtc.Ticks < ticks))
                    {
                        current = (raw[..bar], new DateTime(ticks, DateTimeKind.Utc));
                    }
                }
                else MarkDistributedDown();
            }
            catch { MarkDistributedDown(); }
        }

        bool owned;
        lock (OwnerLock)
        {
            // Đọc lại trong khóa: hai máy cùng lúc giành link trống — chỉ máy vào trước giữ.
            if (SharedOwner.TryGetValue(storeCode, out var latest)
                && (current == null || latest.SeenUtc > current.Value.SeenUtc))
            {
                current = latest;
            }
            owned = claim
                || current == null
                || string.Equals(current.Value.Device, device, StringComparison.OrdinalIgnoreCase)
                || now - current.Value.SeenUtc > SharedOwnerTimeout;
            if (owned) SharedOwner[storeCode] = (device, now);
            else if (current != null) SharedOwner[storeCode] = current.Value;
        }
        if (owned && DistributedAvailable(dist))
        {
            _ = Task.Run(async () =>
            {
                try
                {
                    using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                    await dist!.SetStringAsync(distKey, $"{device}|{now.Ticks}",
                        new DistributedCacheEntryOptions { AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(30) },
                        cts.Token);
                }
                catch { MarkDistributedDown(); }
            });
        }
        return owned;
    }

    /// <summary>Đọc theo mã xem: Redis (bản mới nhất từ mọi instance) → memory.</summary>
    public static async Task<string?> GetByViewerCodeAsync(string? code, IDistributedCache? dist) =>
        (await GetSnapshotAsync(code, dist))?.Json;

    /// <summary>Đọc theo mã xem kèm lúc cập nhật.</summary>
    public static async Task<Snapshot?> GetSnapshotAsync(string? code, IDistributedCache? dist)
    {
        if (string.IsNullOrWhiteSpace(code)) return null;
        EnsureLoaded();
        var local = ByViewerCode.TryGetValue(code.Trim(), out var e) ? e : null;
        if (DistributedAvailable(dist))
        {
            try
            {
                var task = dist!.GetStringAsync(DistPrefix + code.Trim().ToLowerInvariant());
                if (await Task.WhenAny(task, Task.Delay(400)) == task)
                {
                    var raw = await task;
                    var bar = raw?.IndexOf('|') ?? -1;
                    if (bar > 0 && long.TryParse(raw![..bar], out var ticks))
                    {
                        // Redis từng lỗi lúc ghi → bản memory có thể mới hơn.
                        if (local == null || local.UpdatedUtc.Ticks <= ticks)
                            return new Snapshot(raw[(bar + 1)..], new DateTime(ticks, DateTimeKind.Utc));
                        return new Snapshot(local.Json, local.UpdatedUtc);
                    }
                }
                else MarkDistributedDown();
            }
            catch { MarkDistributedDown(); }
        }
        return local == null ? null : new Snapshot(local.Json, local.UpdatedUtc);
    }

    static bool DistributedAvailable(IDistributedCache? dist) =>
        UseDistributed && dist != null && DateTime.UtcNow >= _distributedDownUntil;

    static void MarkDistributedDown() => _distributedDownUntil = DateTime.UtcNow.AddSeconds(60);

    public static string? GetByStore(Guid storeId)
    {
        EnsureLoaded();
        return ByStore.TryGetValue(storeId, out var e) ? e.Json : null;
    }

    public static string? GetByViewerCode(string? code)
    {
        EnsureLoaded();
        if (string.IsNullOrWhiteSpace(code)) return null;
        return ByViewerCode.TryGetValue(code.Trim(), out var e) ? e.Json : null;
    }

    /// <summary>Chỉ cho test: xóa toàn bộ trạng thái trong bộ nhớ (không đọc file).</summary>
    internal static void ResetForTests()
    {
        ByStore.Clear();
        ByViewerCode.Clear();
        SharedOwner.Clear();
        _loaded = true;
    }

    /// <summary>Chỉ cho test: lùi giờ «lần cuối thấy» của máy giữ link chung.</summary>
    internal static void AgeSharedOwnerForTests(string storeCode, TimeSpan by)
    {
        if (SharedOwner.TryGetValue(storeCode, out var cur))
            SharedOwner[storeCode] = (cur.Device, cur.SeenUtc - by);
    }
}
