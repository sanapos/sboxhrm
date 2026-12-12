using System.Text.RegularExpressions;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Chuẩn hóa SĐT Việt Nam cho đăng ký / đăng nhập. Cùng một số có thể đang lưu dạng «0973024042», «+84973024042»,
/// «84973024042» hay có khoảng trắng / dấu chấm / gạch — đăng nhập phải nhận mọi dạng đó.
/// </summary>
public static class PhoneNumberRules
{
    static readonly Regex PhoneLike = new(@"^\+?[\d\s.\-()]+$", RegexOptions.Compiled);
    static readonly Regex NonDigit = new(@"\D", RegexOptions.Compiled);

    /// <summary>Chỉ giữ chữ số; 84xxxxxxxxx (≥ 11 số) → 0xxxxxxxxx. Cùng luật kiểm trùng SĐT khi đăng ký.</summary>
    public static string Normalize(string? phone)
    {
        if (string.IsNullOrWhiteSpace(phone)) return string.Empty;
        var digits = NonDigit.Replace(phone.Trim(), "");
        if (digits.StartsWith("84") && digits.Length >= 11)
            digits = "0" + digits[2..];
        return digits;
    }

    /// <summary>Chuỗi gõ vào trông như SĐT: chỉ chữ số (có thể có + đầu), khoảng trắng, chấm, gạch, ngoặc; 9–15 chữ số.</summary>
    public static bool LooksLikePhone(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return false;
        var trimmed = value.Trim();
        if (!PhoneLike.IsMatch(trimmed)) return false;
        var count = NonDigit.Replace(trimmed, "").Length;
        return count is >= 9 and <= 15;
    }

    /// <summary>Phần số quốc gia (bỏ 0 / 84 / +84 đầu). Rỗng nếu không phải SĐT.</summary>
    public static string National(string? phone)
    {
        var digits = Normalize(phone);
        if (digits.StartsWith('0')) return digits[1..];
        return digits;
    }

    /// <summary>Hai chuỗi là cùng một SĐT (so phần số quốc gia, tối thiểu 8 số).</summary>
    public static bool SameNumber(string? a, string? b)
    {
        var na = National(a);
        return na.Length >= 8 && na == National(b);
    }

    /// <summary>
    /// Các dạng lưu thường gặp của cùng một số — dùng cho truy vấn khớp chính xác (dùng được chỉ mục):
    /// chuỗi gốc, chỉ chữ số, 0xxx, 84xxx, +84xxx, xxx.
    /// </summary>
    public static List<string> StoredVariants(string phone)
    {
        var set = new HashSet<string>(StringComparer.Ordinal);
        var trimmed = phone.Trim();
        if (trimmed.Length > 0) set.Add(trimmed);
        var digits = NonDigit.Replace(trimmed, "");
        if (digits.Length == 0) return set.ToList();
        set.Add(digits);
        if (trimmed.StartsWith('+')) set.Add("+" + digits);
        var national = National(trimmed);
        if (national.Length >= 8)
        {
            set.Add(national);
            set.Add("0" + national);
            set.Add("84" + national);
            set.Add("+84" + national);
        }
        return set.ToList();
    }

    /// <summary>
    /// Dạng lưu khi đăng ký: số Việt Nam (0… / 84… / +84…, bỏ ký tự ngăn cách) về 0xxxxxxxxx; số khác (nước ngoài,
    /// thiếu số 0 đầu) giữ nguyên như người dùng gõ (đã trim).
    /// </summary>
    public static string ToStorageForm(string? phone)
    {
        if (string.IsNullOrWhiteSpace(phone)) return string.Empty;
        var normalized = Normalize(phone);
        return normalized.StartsWith('0') && normalized.Length >= 10 ? normalized : phone.Trim();
    }
}
