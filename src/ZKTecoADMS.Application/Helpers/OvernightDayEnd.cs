namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Mốc cắt ngày công cho nhân viên có ca qua đêm khi cửa hàng CHƯA đặt «Giờ kết thúc ngày»: lần ra 06:02 sáng hôm sau
/// vẫn thuộc ngày vào ca. Dùng chung cho phiếu phạt và báo cáo công máy chủ.
/// </summary>
public static class OvernightDayEnd
{
    static readonly TimeSpan After = TimeSpan.FromHours(3);
    static readonly TimeSpan Max = TimeSpan.FromHours(12);
    static readonly TimeSpan BeforeNextShift = TimeSpan.FromHours(1);

    /// <summary>
    /// Giờ ra muộn nhất của ca qua đêm + 3 giờ (tối đa 12:00). Không có ca qua đêm → 0 (ngày công = ngày lịch).
    /// Người làm cả ca ngày: mốc phải trước giờ vào ca ngày sớm nhất 1 giờ, nếu không giờ vào ca sáng 05:58 bị tính
    /// về hôm trước; không đủ khoảng cách (ca đêm hết 06:00, ca sáng cũng từ 06:00) → 0.
    /// </summary>
    public static TimeSpan For(IEnumerable<(TimeSpan Start, TimeSpan End)> shifts)
    {
        var tail = TimeSpan.Zero;
        TimeSpan? earliestDay = null;
        foreach (var (start, end) in shifts)
        {
            if (end < start)
            {
                if (end > tail) tail = end;
            }
            else if (earliestDay == null || start < earliestDay) earliestDay = start;
        }
        if (tail == TimeSpan.Zero) return TimeSpan.Zero;
        var cut = tail + After;
        if (cut > Max) cut = Max;
        if (earliestDay is { } d && d - BeforeNextShift < cut)
        {
            cut = d - BeforeNextShift;
            if (cut <= tail) return TimeSpan.Zero;
        }
        return cut;
    }
}
