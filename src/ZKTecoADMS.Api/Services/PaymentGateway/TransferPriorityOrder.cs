using System.Text.Json;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Thứ tự ưu tiên tài khoản nhận chuyển khoản trên màn bán hàng, dùng chung mọi máy của cửa hàng.
/// Lưu trong ExtraJson của cổng thanh toán (khóa «transferOrder») để khỏi thêm cột.
/// Mỗi phần tử: «tingee», «momo_loa» hoặc Id tài khoản ngân hàng (chữ thường). Đứng đầu = mặc định khi bấm «Chuyển khoản».
/// </summary>
internal static class TransferPriorityOrder
{
    public const string TingeeKey = "tingee";
    public const string MomoKey = "momo_loa";
    public const int MaxItems = 30;
    private const string JsonKey = "transferOrder";

    public static List<string> Read(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object
                || !doc.RootElement.TryGetProperty(JsonKey, out var arr)
                || arr.ValueKind != JsonValueKind.Array) return [];
            return arr.EnumerateArray()
                .Where(x => x.ValueKind == JsonValueKind.String)
                .Select(x => x.GetString() ?? "")
                .Where(x => x.Length > 0)
                .ToList();
        }
        catch (JsonException) { return []; }
    }

    /// <summary>Danh sách rỗng = bỏ sắp xếp (quay về cách chọn mặc định).</summary>
    public static string Write(string? existingJson, IReadOnlyCollection<string> order)
    {
        var dict = MomoSpeakerMapping.ReadObject(existingJson, JsonKey);
        if (order.Count > 0) dict[JsonKey] = order;
        return JsonSerializer.Serialize(dict);
    }

    /// <summary>Bỏ trùng, bỏ khóa lạ và tài khoản không thuộc cửa hàng.</summary>
    public static List<string> Normalize(IEnumerable<string?>? keys, IReadOnlySet<Guid> storeBankIds)
    {
        var result = new List<string>();
        foreach (var raw in keys ?? [])
        {
            var key = (raw ?? "").Trim().ToLowerInvariant();
            if (Guid.TryParse(key, out var id))
            {
                if (!storeBankIds.Contains(id)) continue;
                key = id.ToString();
            }
            else if (key != TingeeKey && key != MomoKey) continue;
            if (!result.Contains(key)) result.Add(key);
            if (result.Count >= MaxItems) break;
        }
        return result;
    }
}
