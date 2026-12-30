using System.Globalization;
using System.Text.Json;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Parse dữ liệu từ loa MoMo qua relay cục bộ (MQTT → HTTP).
/// Không xác thực chữ ký — relay chạy trên mạng nội bộ, dữ liệu đến trực tiếp từ MoMo.
/// </summary>
public sealed class MomoSpeakerWebhookProvider(ILogger<MomoSpeakerWebhookProvider>? logger = null) : IPaymentWebhookProvider
{
    public PosPaymentNotifyProvider Provider => PosPaymentNotifyProvider.Momo;

    public bool VerifySignature(string? signature, string? timestamp, string rawBody, string secretKey)
        => true;

    public PaymentWebhookPayload Parse(string rawBody)
    {
        try
        {
            // ESP32 tap gửi nguyên MQTT payload: {"syncData":{...}} hoặc {"syncData":"..."}
            // Relay cũ gửi syncData đã unwrap: {"money":"2000","tran_id":"..."}
            var body = UnwrapSyncData(rawBody);

            using var doc = JsonDocument.Parse(body);
            var root = doc.RootElement;

            var tranId = GetString(root, "tran_id");
            var money = GetString(root, "money");

            decimal? amount = null;
            if (!string.IsNullOrWhiteSpace(money) &&
                decimal.TryParse(money, NumberStyles.Any, CultureInfo.InvariantCulture, out var d))
                amount = d;

            var requestId = GetString(root, "request_id");
            var partnerCode = GetString(root, "partner_code");
            var momoStoreId = GetString(root, "store_id");

            return new PaymentWebhookPayload(
                IsSuccess: !string.IsNullOrWhiteSpace(tranId),
                TransactionCode: tranId,
                ExternalOrderId: null,
                ClientId: momoStoreId,
                VaAccountNumber: null,
                TransferContent: $"MoMo {tranId} {partnerCode}",
                Amount: amount,
                TransactionAt: DateTime.UtcNow,
                RawJson: rawBody,
                ErrorMessage: string.IsNullOrWhiteSpace(tranId) ? "Missing tran_id" : null);
        }
        catch (Exception ex)
        {
            logger?.LogWarning(ex, "MoMo speaker webhook payload unreadable");
            return new PaymentWebhookPayload(
                false, null, null, null, null, null, null, null, rawBody, "Invalid payload");
        }
    }

    private static string UnwrapSyncData(string raw)
    {
        try
        {
            using var doc = JsonDocument.Parse(raw);
            if (!doc.RootElement.TryGetProperty("syncData", out var sd)) return raw;
            if (sd.ValueKind == JsonValueKind.Object) return sd.GetRawText();
            if (sd.ValueKind == JsonValueKind.String) return sd.GetString()!;
        }
        catch { }
        return raw;
    }

    private static string? GetString(JsonElement el, string name)
    {
        if (el.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String)
            return v.GetString();
        return null;
    }
}

/// <summary>
/// ExtraJson format: {"momoSpeakers":[{"momoStoreId":"xxx","branchId":"guid"},…]}
/// </summary>
internal static class MomoSpeakerMapping
{
    /// <param name="Key">Khóa riêng của loa (firmware gửi kèm header X-Sbox-Speaker-Key hoặc ?k=). Payload MoMo không có
    /// chữ ký: thiếu khóa thì ai biết mã loa cũng gửi được «tiền về» giả → loa chưa có khóa KHÔNG được tự hoàn tất đơn.</param>
    public record SpeakerEntry(string MomoStoreId, Guid? BranchId, string? Key = null);

    public static string? FindKey(string? json, string? momoStoreId)
    {
        if (string.IsNullOrWhiteSpace(momoStoreId)) return null;
        foreach (var e in ParseList(json))
            if (string.Equals(e.MomoStoreId, momoStoreId, StringComparison.OrdinalIgnoreCase))
                return string.IsNullOrWhiteSpace(e.Key) ? null : e.Key;
        return null;
    }

    /// <summary>So khóa loa thời gian hằng (tránh dò từng ký tự).</summary>
    public static bool KeyMatches(string? expected, string? given)
    {
        if (string.IsNullOrEmpty(expected) || string.IsNullOrEmpty(given)) return false;
        var a = System.Text.Encoding.UTF8.GetBytes(expected.Trim());
        var b = System.Text.Encoding.UTF8.GetBytes(given.Trim());
        return a.Length == b.Length && System.Security.Cryptography.CryptographicOperations.FixedTimeEquals(a, b);
    }

    public static Guid? FindBranchId(string? json, string momoStoreId)
    {
        foreach (var e in ParseList(json))
            if (string.Equals(e.MomoStoreId, momoStoreId, StringComparison.OrdinalIgnoreCase))
                return e.BranchId;
        return null;
    }

    public static bool HasMomoStoreId(string? json, string momoStoreId)
    {
        foreach (var e in ParseList(json))
            if (string.Equals(e.MomoStoreId, momoStoreId, StringComparison.OrdinalIgnoreCase))
                return true;
        return false;
    }

    public static List<SpeakerEntry> ParseList(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("momoSpeakers", out var arr)
                || arr.ValueKind != JsonValueKind.Array) return [];
            var list = new List<SpeakerEntry>();
            foreach (var item in arr.EnumerateArray())
            {
                var sid = item.TryGetProperty("momoStoreId", out var sv) ? sv.GetString() : null;
                if (string.IsNullOrWhiteSpace(sid)) continue;
                Guid? bid = item.TryGetProperty("branchId", out var bv)
                    && bv.ValueKind == JsonValueKind.String
                    && Guid.TryParse(bv.GetString(), out var g) ? g : null;
                var key = item.TryGetProperty("key", out var kv) && kv.ValueKind == JsonValueKind.String
                    ? kv.GetString() : null;
                list.Add(new SpeakerEntry(sid!, bid, key));
            }
            return list;
        }
        catch { return []; }
    }

    public static string Serialize(string? existingJson, List<SpeakerEntry> speakers)
    {
        var dict = ReadObject(existingJson, "momoSpeakers", "momoStoreId");
        // Màn thiết lập không gửi khóa loa → giữ khóa đã có theo mã loa (lưu lại danh sách không làm mất khóa).
        var oldKeys = ParseList(existingJson)
            .Where(e => !string.IsNullOrWhiteSpace(e.Key))
            .GroupBy(e => e.MomoStoreId, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First().Key, StringComparer.OrdinalIgnoreCase);
        dict["momoSpeakers"] = speakers.Select(s => new Dictionary<string, object?>
        {
            ["momoStoreId"] = s.MomoStoreId,
            ["branchId"] = s.BranchId?.ToString(),
            ["key"] = !string.IsNullOrWhiteSpace(s.Key) ? s.Key
                : oldKeys.TryGetValue(s.MomoStoreId, out var k) ? k : null,
        }.Where(kv => kv.Value != null).ToDictionary(kv => kv.Key, kv => kv.Value)).ToArray();
        return JsonSerializer.Serialize(dict);
    }

    // --- Tự xác nhận (momoAutoConfirm) + mẫu VietQR của loa (momoVietQr) ---
    // Lưu trong cùng ExtraJson để khỏi thêm cột (không cần migration).

    public static bool IsAutoConfirmEnabled(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return false;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("momoAutoConfirm", out var v)) return false;
            return v.ValueKind switch
            {
                JsonValueKind.True => true,
                JsonValueKind.False => false,
                JsonValueKind.String => bool.TryParse(v.GetString(), out var b) && b,
                _ => false,
            };
        }
        catch { return false; }
    }

    public static string SetAutoConfirm(string? existingJson, bool enabled)
    {
        var dict = ReadObject(existingJson, except: "momoAutoConfirm");
        dict["momoAutoConfirm"] = enabled;
        return JsonSerializer.Serialize(dict);
    }

    public static MomoVietQr.Template? GetVietQr(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("momoVietQr", out var v)
                || v.ValueKind != JsonValueKind.Object)
                return null;
            var bin = v.TryGetProperty("bin", out var b) ? b.GetString() : null;
            var acc = v.TryGetProperty("account", out var a) ? a.GetString() : null;
            var svc = v.TryGetProperty("service", out var s) ? s.GetString() : null;
            if (string.IsNullOrWhiteSpace(bin) || string.IsNullOrWhiteSpace(acc)) return null;
            return new MomoVietQr.Template(bin!.Trim(), acc!.Trim(),
                string.IsNullOrWhiteSpace(svc) ? MomoVietQr.DefaultService : svc!.Trim());
        }
        catch { return null; }
    }

    public static string SetVietQr(string? existingJson, MomoVietQr.Template? template, string? raw = null)
    {
        var dict = ReadObject(existingJson, except: "momoVietQr");
        if (template != null)
            dict["momoVietQr"] = new
            {
                bin = template.BankBin,
                account = template.AccountNumber,
                service = template.Service,
                raw = string.IsNullOrWhiteSpace(raw) ? null : raw.Trim(),
            };
        return JsonSerializer.Serialize(dict);
    }

    /// <summary>Đọc ExtraJson thành dict, giữ nguyên mọi khóa khác trừ các khóa trong <paramref name="except"/>.</summary>
    internal static Dictionary<string, object?> ReadObject(string? json, params string[] except)
    {
        var skip = new HashSet<string>(except, StringComparer.Ordinal);
        var dict = new Dictionary<string, object?>();
        if (string.IsNullOrWhiteSpace(json)) return dict;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return dict;
            foreach (var p in doc.RootElement.EnumerateObject())
                if (!skip.Contains(p.Name))
                    dict[p.Name] = p.Value.Clone();
        }
        catch { }
        return dict;
    }
}
