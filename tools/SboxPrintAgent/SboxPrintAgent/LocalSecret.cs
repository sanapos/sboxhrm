using System.Security.Cryptography;
using System.Text;

namespace SboxPrintAgent;

/// <summary>Mã hóa mật khẩu lưu trên máy bằng DPAPI theo tài khoản Windows — chép tệp sang máy khác không đọc được.</summary>
public static class LocalSecret
{
    public const string Prefix = "dpapi1:";

    public static string Wrap(string? plain)
    {
        if (string.IsNullOrEmpty(plain)) return "";
        return Prefix + Convert.ToBase64String(
            ProtectedData.Protect(Encoding.UTF8.GetBytes(plain), null, DataProtectionScope.CurrentUser));
    }

    /// <summary>Giá trị bản cũ (chữ thường) trả nguyên. Không giải được (đổi máy / tài khoản Windows) → rỗng, phải nhập lại.</summary>
    public static string Unwrap(string? stored)
    {
        if (string.IsNullOrEmpty(stored)) return "";
        if (!stored.StartsWith(Prefix, StringComparison.Ordinal)) return stored;
        try
        {
            return Encoding.UTF8.GetString(ProtectedData.Unprotect(
                Convert.FromBase64String(stored[Prefix.Length..]), null, DataProtectionScope.CurrentUser));
        }
        catch (Exception ex) when (ex is CryptographicException or FormatException)
        {
            return "";
        }
    }
}
