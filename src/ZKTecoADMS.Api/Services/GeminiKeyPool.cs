using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Nhiều khóa Gemini cho một cửa hàng (lưu trong một setting, mỗi dòng một khóa) và
/// ghi nhớ khóa tạm hết lượt / hỏng để các yêu cầu sau bỏ qua trong một thời gian.
/// </summary>
public static class GeminiKeyPool
{
    static readonly char[] Separators = ['\n', '\r', ',', ';', ' ', '\t'];

    /// <summary>Tách danh sách khóa (mỗi dòng / dấu phẩy / chấm phẩy), bỏ trùng, bỏ chuỗi quá ngắn.</summary>
    public static List<string> Parse(string? raw) =>
        (raw ?? "")
            .Split(Separators, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Where(k => k.Length >= 8)
            .Distinct(StringComparer.Ordinal)
            .ToList();

    public static string Join(IEnumerable<string> keys) => string.Join("\n", keys);

    /// <summary>AIza************abcd — cùng định dạng mặt nạ cũ.</summary>
    public static string Mask(string key) =>
        string.IsNullOrWhiteSpace(key) || key.Length < 8
            ? string.Empty
            : key[..4] + new string('*', key.Length - 8) + key[^4..];

    /// <summary>
    /// Gộp khóa khi lưu: bỏ các khóa có mặt nạ nằm trong <paramref name="removeMasks"/>;
    /// <paramref name="append"/> = true thêm khóa mới vào cuối, false thay toàn bộ bằng khóa mới
    /// (nếu có). Dòng chứa '*' (mặt nạ gửi lại) bị bỏ qua. Trả null khi không có gì thay đổi.
    /// </summary>
    public static string? Merge(string? existingRaw, string? input, bool append, IEnumerable<string>? removeMasks)
    {
        var existing = Parse(existingRaw);
        var remove = new HashSet<string>(removeMasks ?? [], StringComparer.Ordinal);
        var kept = existing.Where(k => !remove.Contains(Mask(k))).ToList();
        var incoming = Parse(input).Where(k => !k.Contains('*')).ToList();
        List<string> result;
        if (incoming.Count == 0)
            result = kept;
        else if (append)
            result = kept.Concat(incoming.Where(k => !kept.Contains(k))).ToList();
        else
            result = incoming;
        return result.SequenceEqual(existing) ? null : Join(result);
    }

    // ── Khóa tạm nghỉ (hết lượt 429 / sai khóa 401-403) ──────────────────────
    static readonly ConcurrentDictionary<string, DateTime> CoolingUntil = new();

    static string Fingerprint(string key) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(key)))[..16];

    public static void MarkExhausted(string key, TimeSpan duration) =>
        CoolingUntil[Fingerprint(key)] = DateTime.UtcNow + duration;

    /// <summary>Giờ (UTC) khóa hết tạm nghỉ; null nếu khóa đang sẵn sàng.</summary>
    public static DateTime? CoolingUntilOf(string key) =>
        CoolingUntil.TryGetValue(Fingerprint(key), out var until) && until > DateTime.UtcNow ? until : null;

    // Google tính lượt theo từng MODEL của khóa (gói miễn phí: Flash 20 lượt / ngày, Flash-Lite vài trăm) — hết lượt Flash thì
    // khóa vẫn gọi được Flash-Lite. Trước đây cho nghỉ cả khóa nên trợ lý báo «quá tải» trong khi còn mấy trăm lượt.
    static string ModelKey(string key, string model) => key + "#m:" + model.ToLowerInvariant();

    public static void MarkModelExhausted(string key, string model, TimeSpan duration) => MarkExhausted(ModelKey(key, model), duration);

    /// <summary>Khóa còn gọi được model này không: null = được; có giờ = nghỉ tới lúc đó (khóa sai, hết lượt, hay model quá tải).</summary>
    public static DateTime? BlockedUntil(string key, string model)
    {
        DateTime? overload = OverloadedUntil.TryGetValue(model, out var o) && o > DateTime.UtcNow ? o : null;
        return new[] { CoolingUntilOf(key), CoolingUntilOf(ModelKey(key, model)), overload }.Max();
    }

    /// <summary>
    /// Thứ tự gọi: model ưu tiên trên mọi khóa trước, rồi mới tới model dự phòng (câu trả lời tốt hơn quan trọng hơn dùng hết khóa đầu).
    /// Bỏ các cặp đang nghỉ; mọi cặp đều nghỉ thì chỉ trả một cặp mở lại sớm nhất.
    /// </summary>
    public static List<(int Key, string Model)> Plan(IReadOnlyList<(string Key, IReadOnlyList<string> Models)> chain)
    {
        var all = new List<(int Key, string Model)>();
        for (var tier = 0; tier < chain.Select(c => c.Models.Count).DefaultIfEmpty(0).Max(); tier++)
            for (var i = 0; i < chain.Count; i++)
                if (tier < chain[i].Models.Count) all.Add((i, chain[i].Models[tier]));
        var ready = all.Where(s => BlockedUntil(chain[s.Key].Key, s.Model) == null).ToList();
        return ready.Count > 0 || all.Count == 0 ? ready : [all.MinBy(s => BlockedUntil(chain[s.Key].Key, s.Model) ?? DateTime.MinValue)];
    }

    /// <summary>
    /// Trạng thái từng khóa (đã che) để hiển thị. coolingUntil: khóa không gọi được model nào tới giờ đó; limited: hết lượt bản
    /// mạnh, đang trả lời bằng bản nhẹ.
    /// </summary>
    public static List<object> Status(IReadOnlyList<string> keys) =>
        keys.Select((k, i) =>
        {
            var models = GeminiModels.Supported.Select(m => CoolingUntilOf(ModelKey(k, m))).ToList();
            var until = CoolingUntilOf(k) ?? (models.All(m => m != null) ? models.Min() : null);
            return (object)new { index = i + 1, key = Mask(k), coolingUntil = until, limited = until == null && models[0] != null };
        }).ToList();

    public static bool IsCoolingDown(string key) =>
        CoolingUntil.TryGetValue(Fingerprint(key), out var until) && until > DateTime.UtcNow;

    // ── Model quá tải (503 «high demand») ─────────────────────────────────
    // Quá tải tính theo MODEL cho mọi khóa — Google mất ~20–25s mới trả 503, đổi khóa không giúp mà chỉ kéo dài tới khi
    // proxy cắt (504). Ghi nhớ để các lời gọi sau dùng model khác ngay.
    static readonly ConcurrentDictionary<string, DateTime> OverloadedUntil = new(StringComparer.OrdinalIgnoreCase);

    public static void MarkModelOverloaded(string model, TimeSpan duration) =>
        OverloadedUntil[model] = DateTime.UtcNow + duration;

    // Google treo cả tiếng mà chỉ tránh 90 giây thì cửa hàng hỏi cách nhau vài phút câu nào cũng chờ lại 9–14 giây rồi mới sang
    // model dự phòng → treo liên tiếp thì tránh dài dần; model đó trả lời được một lần là về mức đầu.
    static readonly ConcurrentDictionary<string, (int Streak, DateTime Until)> Stalls = new(StringComparer.OrdinalIgnoreCase);
    internal static readonly TimeSpan StallCap = TimeSpan.FromMinutes(10);

    internal static TimeSpan StallWindow(int streak) =>
        TimeSpan.FromSeconds(Math.Min(StallCap.TotalSeconds, 90 * Math.Pow(2, Math.Clamp(streak, 1, 10) - 1)));

    /// <summary>Model im lặng quá hạn / 503 sau 20–25 giây chờ: tránh 90 giây, các lần liên tiếp dài gấp đôi tới <see cref="StallCap"/>.</summary>
    public static TimeSpan MarkModelStalled(string model, DateTime? at = null)
    {
        var now = at ?? DateTime.UtcNow;
        var s = Stalls.AddOrUpdate(model, _ => (1, now + StallWindow(1)), (_, p) =>
            p.Until > now ? p                                      // nhiều lời gọi cùng lúc báo treo: tính một lần
            : now - p.Until > TimeSpan.FromMinutes(30) ? (1, now + StallWindow(1))
            : (p.Streak + 1, now + StallWindow(p.Streak + 1)));
        OverloadedUntil[model] = s.Until;
        return s.Until - now;
    }

    /// <summary>Model vừa trả lời bình thường: lần treo sau tính lại từ mức đầu.</summary>
    public static void MarkModelOk(string model) => Stalls.TryRemove(model, out _);

    public static bool IsModelOverloaded(string model) =>
        OverloadedUntil.TryGetValue(model, out var until) && until > DateTime.UtcNow;

    /// <summary>Model chưa quá tải trước (giữ thứ tự), model đang quá tải xếp cuối.</summary>
    public static List<string> OrderModels(IEnumerable<string> models)
    {
        var list = models.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        return [.. list.Where(m => !IsModelOverloaded(m)), .. list.Where(IsModelOverloaded)];
    }

    /// <summary>Khóa sẵn sàng trước, khóa đang nghỉ xếp cuối (vẫn thử nếu mọi khóa đều nghỉ).</summary>
    public static List<int> OrderForUse(IReadOnlyList<string> keys)
    {
        var ready = new List<int>();
        var cooling = new List<int>();
        for (var i = 0; i < keys.Count; i++)
            (IsCoolingDown(keys[i]) ? cooling : ready).Add(i);
        return [.. ready, .. cooling];
    }
}
