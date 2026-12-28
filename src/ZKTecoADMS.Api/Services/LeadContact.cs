using System.Text.RegularExpressions;

namespace ZKTecoADMS.Api.Services;

/// <summary>Chuẩn hóa dữ liệu khách tự nhập ở các form để lại số.</summary>
public static partial class LeadContact
{
    public const string NoName = "Khách chưa để tên";

    /// <summary>
    /// Số Việt Nam về dạng 0…, đủ 10–11 số (chấp nhận 84…, +84…, thiếu số 0 đầu); số nước ngoài phải ghi dấu +.
    /// null = không phải số điện thoại.
    /// </summary>
    public static string? Phone(string? raw)
    {
        var n = JunkRx().Replace(raw ?? "", "");
        n = VnPrefixRx().Replace(n, "0");
        if (MissingZeroRx().IsMatch(n)) n = "0" + n;
        return VnRx().IsMatch(n) || ForeignRx().IsMatch(n) ? n : null;
    }

    /// <summary>Một dòng, bỏ khoảng trắng thừa, cắt theo độ dài cột; rỗng → null.</summary>
    public static string? Line(string? value, int max)
    {
        var x = SpaceRx().Replace(value ?? "", " ").Trim();
        return x.Length == 0 ? null : x.Length > max ? x[..max].TrimEnd() : x;
    }

    [GeneratedRegex(@"[^\d+]")] private static partial Regex JunkRx();
    [GeneratedRegex(@"^(\+84|0084|84(?=\d{9}$))0?")] private static partial Regex VnPrefixRx();
    [GeneratedRegex(@"^[35789]\d{8}$")] private static partial Regex MissingZeroRx();
    [GeneratedRegex(@"^0[2-9]\d{8,9}$")] private static partial Regex VnRx();
    [GeneratedRegex(@"^\+[1-9]\d{8,14}$")] private static partial Regex ForeignRx();
    [GeneratedRegex(@"\s+")] private static partial Regex SpaceRx();
}
