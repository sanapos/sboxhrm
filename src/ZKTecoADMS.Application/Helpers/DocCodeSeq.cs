namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Số thứ tự trong mã chứng từ «{tiền tố}{số}…» (vd. PP-20261212-0003, CQ-20261212-0012, DM-0004).
/// Mã kế tiếp phải là SỐ LỚN NHẤT đã cấp + 1 — không phải ĐẾM số phiếu + 1: xóa một phiếu ở giữa
/// thì đếm + 1 ra đúng mã của phiếu cuối còn hiệu lực (trùng chỉ mục duy nhất → không lưu được),
/// xóa phiếu cuối thì cấp lại mã đã dùng (lịch sử đối soát có hai chứng từ cùng mã).
/// Truy vấn lấy mã nên bỏ bộ lọc xóa mềm (IgnoreQueryFilters) để tính cả phiếu đã xóa.
/// </summary>
public static class DocCodeSeq
{
    /// <summary>Các chữ số liền sau tiền tố; 0 khi mã không theo tiền tố hoặc không có số.</summary>
    public static long Seq(string? code, string prefix)
    {
        if (string.IsNullOrEmpty(code) || !code.StartsWith(prefix, StringComparison.Ordinal)) return 0;
        var i = prefix.Length;
        var end = i;
        while (end < code.Length && end - i < 18 && char.IsAsciiDigit(code[end])) end++;
        return end > i && long.TryParse(code.AsSpan(i, end - i), out var n) ? n : 0;
    }

    public static long Max(IEnumerable<string?> codes, string prefix)
    {
        var max = 0L;
        foreach (var c in codes)
        {
            var n = Seq(c, prefix);
            if (n > max) max = n;
        }
        return max;
    }
}
