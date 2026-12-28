using System.Globalization;

namespace ZKTecoADMS.Api.Services;

/// <summary>Đọc số tiền tiếng Việt — cùng quy ước hóa đơn ({Tong_Cong_Bang_Chu}).</summary>
public static class PosVietnameseMoney
{
    static readonly string[] Ones =
        ["không", "một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín"];

    public static string InWords(decimal amount)
    {
        var n = (long)Math.Round(Math.Abs(amount), 0, MidpointRounding.AwayFromZero);
        if (n == 0) return "Không đồng";
        var s = ReadWhole(n, false);
        if (s.Length > 0)
            s = char.ToUpper(s[0], CultureInfo.GetCultureInfo("vi-VN")) + s[1..];
        return s + " đồng";
    }

    /// <summary>
    /// Đọc từ nhóm cao xuống thấp; chỉ thêm «không trăm (lẻ)» khi phía trước đã có nhóm được đọc.
    /// Cùng cách với <c>vietnameseMoneyInWords</c> của app — báo giá và hóa đơn phải đọc giống nhau.
    /// </summary>
    static string ReadWhole(long n, bool hasHigherGroup)
    {
        const long billion = 1_000_000_000;
        var parts = new List<string>();
        if (n >= billion)
        {
            parts.Add(ReadWhole(n / billion, hasHigherGroup) + " tỷ");
            hasHigherGroup = true;
        }

        (long size, string unit)[] scales = [(1_000_000, " triệu"), (1_000, " nghìn"), (1, "")];
        foreach (var (size, unit) in scales)
        {
            var group = (int)(n % billion / size % 1000);
            if (group == 0) continue;
            parts.Add(ReadThreeDigits(group, hasHigherGroup) + unit);
            hasHigherGroup = true;
        }
        return string.Join(' ', parts);
    }

    static string ReadThreeDigits(int n, bool hasHigherGroup)
    {
        var (hundred, ten, one) = (n / 100, n % 100 / 10, n % 10);
        var parts = new List<string>();
        if (hundred > 0 || hasHigherGroup) parts.Add(Ones[hundred] + " trăm");
        if (ten == 0)
        {
            if (one > 0 && parts.Count > 0) parts.Add("lẻ");
            if (one > 0) parts.Add(Ones[one]);
            return string.Join(' ', parts);
        }
        parts.Add(ten == 1 ? "mười" : Ones[ten] + " mươi");
        if (one == 1 && ten > 1) parts.Add("mốt");
        else if (one == 5) parts.Add("lăm");
        else if (one > 0) parts.Add(Ones[one]);
        return string.Join(' ', parts);
    }
}
