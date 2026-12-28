namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Thứ nghỉ trong tuần theo thiết lập lương — dùng chung cho báo cáo công và phiếu phạt tự động (trước đây phiếu phạt
/// chỉ đọc WeeklyOffDays nên mẫu lương chọn «nghỉ thứ 7 + CN» bằng kiểu nghỉ vẫn bị phạt «Nghỉ không phép» thứ 7).
/// </summary>
public static class WeeklyOffRules
{
    /// <summary>
    /// WeeklyOffDays («Saturday,Sunday») hoặc kiểu nghỉ có lương. Chưa thiết lập gì → Chủ nhật.
    /// Kiểu «theo lịch / nghỉ N ngày bất kỳ / phép» → không có thứ nghỉ cố định.
    /// </summary>
    public static HashSet<DayOfWeek> Parse(string? weeklyOffDays, string? paidLeaveType)
    {
        var set = new HashSet<DayOfWeek>();
        foreach (var part in (weeklyOffDays ?? "").Split([',', ';', ' '], StringSplitOptions.RemoveEmptyEntries))
            if (Enum.TryParse<DayOfWeek>(part.Trim(), true, out var dow)) set.Add(dow);
        if (set.Count > 0) return set;
        return Norm(paidLeaveType) switch
        {
            "sunday" or "sat-afternoon-sun" => [DayOfWeek.Sunday],
            "saturday" => [DayOfWeek.Saturday],
            "sat-sun" => [DayOfWeek.Saturday, DayOfWeek.Sunday],
            "schedule" or "off-1" or "off-2" or "off-3" or "off-4" or "leave" => [],
            _ => [DayOfWeek.Sunday],
        };
    }

    /// <summary>
    /// Ngày nghỉ của nhân viên này không cố định theo thứ (theo lịch xếp ca, hoặc nghỉ N ngày bất kỳ trong tháng):
    /// ngày không xếp ca thì KHÔNG biết chắc là phải đi làm → không tự lập phiếu «Nghỉ không phép».
    /// </summary>
    public static bool HasFloatingOffDays(string? paidLeaveType) =>
        Norm(paidLeaveType) is "schedule" or "off-1" or "off-2" or "off-3" or "off-4";

    static string Norm(string? s) => (s ?? "").Trim().ToLowerInvariant();
}
