using System.Text.Json;
using System.Text.Json.Nodes;

namespace ZKTecoADMS.Api.Services.Shipping;

/// <summary>
/// Che mã bí mật nằm trong ExtraJson cấu hình hãng vận chuyển (webhookSecret GHTK / Viettel Post / SPX,
/// appSecret SPX…). API trả ExtraJson cho mọi người xem được cấu hình (cả thu ngân) — trước đây trả nguyên
/// văn nên ai xem được cũng lấy được mã ký webhook / app-secret. Khi lưu, giá trị che (hoặc để trống / bỏ khóa)
/// nghĩa là «giữ mã đang lưu»; gõ giá trị mới thì thay.
/// </summary>
public static class ShippingExtraJsonSecrets
{
    /// <summary>Giá trị thay cho mã bí mật trong ExtraJson trả về app.</summary>
    public const string Mask = "••••••••";

    // Giữ nguyên chữ tiếng Việt / dấu che (không \uXXXX) như bản lưu gốc.
    static readonly JsonSerializerOptions Relaxed = new()
    {
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    /// <summary>Khóa ExtraJson chứa mã bí mật (so không phân biệt hoa thường; tên chứa secret / password / token).</summary>
    public static bool IsSecretKey(string? key)
    {
        if (string.IsNullOrWhiteSpace(key)) return false;
        var k = key.Replace("_", "").Replace("-", "");
        return k.Contains("secret", StringComparison.OrdinalIgnoreCase)
               || k.Contains("password", StringComparison.OrdinalIgnoreCase)
               || k.Contains("token", StringComparison.OrdinalIgnoreCase)
               || k.Equals("apikey", StringComparison.OrdinalIgnoreCase);
    }

    static JsonObject? ParseObject(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            return JsonNode.Parse(json) as JsonObject;
        }
        catch
        {
            return null;
        }
    }

    static bool IsMaskOrEmpty(JsonNode? v)
    {
        if (v == null) return true;
        if (v is JsonValue jv && jv.TryGetValue<string>(out var s))
            return string.IsNullOrWhiteSpace(s) || s.Trim() == Mask;
        return false;
    }

    static bool HasValue(JsonNode? v) =>
        v != null && !(v is JsonValue jv && jv.TryGetValue<string>(out var s) && string.IsNullOrWhiteSpace(s));

    /// <summary>ExtraJson an toàn để trả app: mã bí mật thay bằng <see cref="Mask"/>.</summary>
    public static string? MaskForResponse(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return extraJson;
        var obj = ParseObject(extraJson);
        if (obj == null)
        {
            // Bản cũ: cả chuỗi là mã bí mật webhook.
            var t = extraJson.Trim();
            return t.StartsWith('{') || t.StartsWith('[') ? null : Mask;
        }
        foreach (var key in obj.Select(p => p.Key).ToList())
        {
            if (IsSecretKey(key) && HasValue(obj[key]))
                obj[key] = Mask;
        }
        return obj.ToJsonString(Relaxed);
    }

    /// <summary>Có mã bí mật khóa [keys] (khác rỗng) trong ExtraJson đang lưu.</summary>
    public static bool HasSecret(string? extraJson, params string[] keys)
    {
        var obj = ParseObject(extraJson);
        if (obj == null)
        {
            var t = (extraJson ?? "").Trim();
            return t.Length > 0 && !t.StartsWith('{') && keys.Any(k =>
                k.Equals(ViettelPostExtraJson.WebhookSecretKey, StringComparison.OrdinalIgnoreCase));
        }
        foreach (var p in obj)
        {
            if (keys.Any(k => string.Equals(k.Replace("_", ""), p.Key.Replace("_", ""), StringComparison.OrdinalIgnoreCase))
                && HasValue(p.Value))
                return true;
        }
        return false;
    }

    /// <summary>
    /// Gộp ExtraJson app gửi lên với bản đang lưu: khóa bí mật mang giá trị che / để trống / không gửi → giữ
    /// giá trị đang lưu; gõ giá trị mới → thay. Khóa thường lấy theo app gửi.
    /// </summary>
    public static string? MergeIncoming(string? incoming, string? stored)
    {
        if (incoming == null) return stored;
        var storedObj = ParseObject(stored);
        string? legacySecret = null;
        if (storedObj == null && !string.IsNullOrWhiteSpace(stored) && !stored.Trim().StartsWith('{'))
            legacySecret = stored.Trim();

        var inObj = ParseObject(incoming);
        if (inObj == null)
        {
            // App gửi chuỗi không phải JSON: chính là giá trị che → giữ nguyên bản lưu.
            var t = incoming.Trim();
            if (t == Mask) return stored;
            if (t.Length == 0)
                return storedObj == null && legacySecret == null ? incoming : KeepSecretsOnly(storedObj, legacySecret);
            return incoming;
        }

        // Khóa bí mật gửi lên là giá trị che / trống → lấy bản lưu (hoặc bỏ nếu chưa từng có).
        foreach (var key in inObj.Select(p => p.Key).ToList())
        {
            if (!IsSecretKey(key) || !IsMaskOrEmpty(inObj[key])) continue;
            var keep = FindStored(storedObj, legacySecret, key);
            if (keep != null) inObj[key] = keep.DeepClone();
            else inObj.Remove(key);
        }

        // Khóa bí mật đang lưu mà app không gửi (app ẩn mã khỏi ô nhập) → giữ.
        if (storedObj != null)
        {
            foreach (var p in storedObj)
            {
                if (!IsSecretKey(p.Key) || !HasValue(p.Value)) continue;
                if (inObj.Any(x => string.Equals(x.Key, p.Key, StringComparison.OrdinalIgnoreCase))) continue;
                inObj[p.Key] = p.Value!.DeepClone();
            }
        }
        else if (legacySecret != null &&
                 !inObj.Any(x => x.Key.Contains("webhook", StringComparison.OrdinalIgnoreCase) && IsSecretKey(x.Key)))
        {
            inObj[ViettelPostExtraJson.WebhookSecretKey] = legacySecret;
        }

        return inObj.Count == 0 ? "" : inObj.ToJsonString(Relaxed);
    }

    static string? KeepSecretsOnly(JsonObject? storedObj, string? legacySecret)
    {
        var o = new JsonObject();
        if (storedObj != null)
        {
            foreach (var p in storedObj)
                if (IsSecretKey(p.Key) && HasValue(p.Value))
                    o[p.Key] = p.Value!.DeepClone();
        }
        else if (legacySecret != null)
        {
            o[ViettelPostExtraJson.WebhookSecretKey] = legacySecret;
        }
        return o.Count == 0 ? "" : o.ToJsonString(Relaxed);
    }

    static JsonNode? FindStored(JsonObject? storedObj, string? legacySecret, string key)
    {
        if (storedObj != null)
        {
            var norm = key.Replace("_", "");
            foreach (var p in storedObj)
            {
                if (string.Equals(p.Key.Replace("_", ""), norm, StringComparison.OrdinalIgnoreCase) && HasValue(p.Value))
                    return p.Value;
            }
            return null;
        }
        if (legacySecret != null && key.Contains("webhook", StringComparison.OrdinalIgnoreCase))
            return JsonValue.Create(legacySecret);
        return null;
    }

    /// <summary>Địa chỉ API SPX có thể đặt trong ExtraJson (apiBaseUrl) — cũng là nơi nhận app-secret.</summary>
    public static string? ExtraBaseUrl(string? extraJson) =>
        SpxExtraJson.ReadString(extraJson, "apiBaseUrl", "api_base_url", "baseUrl");
}
