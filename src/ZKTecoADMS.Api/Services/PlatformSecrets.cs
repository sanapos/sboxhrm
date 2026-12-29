using System.Security.Cryptography;
using System.Text;
using ZKTecoADMS.Application.Settings;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Mã hóa bí mật dùng chung toàn hệ thống khi lưu vào AppSettings (khóa Claude, token Zalo bot nhận liên hệ…):
/// AES-GCM, khóa suy ra từ bí mật JWT của máy chủ + mục đích. Giá trị lưu có tiền tố <see cref="Prefix"/>;
/// giá trị không có tiền tố (lưu trước khi có mã hóa) đọc nguyên văn.
/// </summary>
public static class PlatformSecrets
{
    public const string Prefix = "enc1:";
    public const string PurposeClaude = "claude-api-key";
    public const string PurposeContactZalo = "contact-zalo-token";

    static byte[] Key(IConfiguration? config, string purpose)
    {
        var secret = config?.GetSection("JwtSettings").Get<JwtSettings>()?.AccessTokenSecret;
        if (string.IsNullOrWhiteSpace(secret)) secret = "sbox-dev-secret";
        return SHA256.HashData(Encoding.UTF8.GetBytes(secret + "|platform|" + purpose));
    }

    public static bool IsProtected(string? stored) => stored?.StartsWith(Prefix, StringComparison.Ordinal) == true;

    public static string Protect(string plain, IConfiguration? config, string purpose)
    {
        var nonce = RandomNumberGenerator.GetBytes(12);
        var data = Encoding.UTF8.GetBytes(plain);
        var cipher = new byte[data.Length];
        var tag = new byte[16];
        using var aes = new AesGcm(Key(config, purpose), 16);
        aes.Encrypt(nonce, data, cipher, tag);
        return Prefix + Convert.ToBase64String([.. nonce, .. tag, .. cipher]);
    }

    /// <summary>Giải mã; giá trị cũ chưa mã hóa trả nguyên văn; sai khóa (đổi bí mật JWT) → null.</summary>
    public static string? Unprotect(string? stored, IConfiguration? config, string purpose)
    {
        if (string.IsNullOrWhiteSpace(stored)) return null;
        if (!IsProtected(stored)) return stored.Trim();
        try
        {
            var all = Convert.FromBase64String(stored[Prefix.Length..]);
            if (all.Length < 28) return null;
            var plain = new byte[all.Length - 28];
            using var aes = new AesGcm(Key(config, purpose), 16);
            aes.Decrypt(all[..12], all[28..], all[12..28], plain);
            return Encoding.UTF8.GetString(plain);
        }
        catch (Exception ex) when (ex is FormatException or CryptographicException)
        {
            return null;
        }
    }
}

/// <summary>
/// Khóa AppSettings chứa bí mật (khóa API, token bot, mật khẩu): màn cấu hình hệ thống (Super Admin) chỉ thấy dạng che,
/// gửi lại dạng che thì giữ nguyên giá trị.
/// </summary>
public static partial class SecretSettingKeys
{
    public const string MaskPrefix = "••••";

    [System.Text.RegularExpressions.GeneratedRegex(@"(^|_)(api_key|api_keys|secret|secret_key|token|password|private_key)$",
        System.Text.RegularExpressions.RegexOptions.IgnoreCase)]
    private static partial System.Text.RegularExpressions.Regex SecretKey();

    public static bool IsSecret(string? key) => !string.IsNullOrEmpty(key) && SecretKey().IsMatch(key);

    public static string Mask(string? value)
    {
        if (string.IsNullOrEmpty(value)) return "";
        if (PlatformSecrets.IsProtected(value)) return MaskPrefix + " (đã mã hóa)";
        return value.Length <= 8 ? MaskPrefix : MaskPrefix + value[^4..];
    }

    public static bool IsMaskEcho(string? key, string? value) =>
        IsSecret(key) && value != null && value.StartsWith(MaskPrefix, StringComparison.Ordinal);

    public static ZKTecoADMS.Application.DTOs.SystemAdmin.AppSettingsDto MaskDto(ZKTecoADMS.Application.DTOs.SystemAdmin.AppSettingsDto d) =>
        IsSecret(d.Key) ? d with { Value = Mask(d.Value) } : d;
}
