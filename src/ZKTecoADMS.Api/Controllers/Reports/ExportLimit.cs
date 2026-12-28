namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Số dòng tối đa của một tệp xuất. Quá mức thì TỪ CHỐI kèm lời nhắn chia nhỏ khoảng ngày — trước đây các tệp cắt im lặng ở
/// 5.000 dòng mới nhất, người dùng cộng cột tiền trong tệp ra số thiếu mà không biết.
/// Đo: 50.000 dòng × 13 cột ghi hết 2 giây, 60 MB bộ nhớ.
/// </summary>
internal static class ExportLimit
{
    public const int MaxRows = 100_000;

    /// <summary>null = xuất được; ngược lại là câu báo cho người dùng.</summary>
    public static string? TooMany(int count, string noun) =>
        count <= MaxRows ? null
        : $"Có {VnNumber(count)} {noun}, mỗi tệp chứa tối đa {VnNumber(MaxRows)} dòng. Hãy chọn khoảng ngày ngắn hơn rồi xuất lại.";

    static string VnNumber(int n) => n.ToString("#,##0", System.Globalization.CultureInfo.InvariantCulture).Replace(',', '.');
}
