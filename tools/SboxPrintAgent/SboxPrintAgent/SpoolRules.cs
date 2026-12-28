namespace SboxPrintAgent;

/// <summary>Máy in có thể đã ra giấy (lệnh kẹt giữa chừng / không gỡ được) — KHÔNG được tự in lại.</summary>
public sealed class MaybePrintedException(string message) : Exception(message);

/// <summary>Quy tắc hàng đợi in Windows, cùng cách tính với app bán hàng (pos_windows_spooler_types.dart).</summary>
public static class SpoolRules
{
    public const int AttrWorkOffline = 0x400;

    const int PPaused = 0x1, PError = 0x2, PPendingDeletion = 0x4, PPaperJam = 0x8, PPaperOut = 0x10,
        PPaperProblem = 0x40, POffline = 0x80, PNotAvailable = 0x1000, PUserIntervention = 0x100000, PDoorOpen = 0x400000;

    public const int JobPrinting = 0x10;
    const int JPaused = 0x1, JError = 0x2, JDeleting = 0x4, JOffline = 0x20, JPaperOut = 0x40, JPrinted = 0x80,
        JDeleted = 0x100, JBlocked = 0x200, JUserIntervention = 0x400, JComplete = 0x1000;

    public enum Step { Wait, Done, Cancel, Deleted }

    /// <summary>Lý do chặn trước khi gửi — chỉ tin các cờ Windows tự đặt chắc chắn.</summary>
    public static string? Precheck(int status, int attributes)
    {
        if ((attributes & AttrWorkOffline) != 0) return "Máy in đang ngoại tuyến (tắt máy hoặc rút cáp)";
        if ((status & PPendingDeletion) != 0) return "Máy in đang bị gỡ khỏi Windows";
        if ((status & PPaused) != 0) return "Máy in đang tạm dừng trong Windows";
        return null;
    }

    public static string? JobReason(int job, int status, int attributes)
    {
        if ((job & JPaperOut) != 0 || (status & PPaperOut) != 0) return "Máy in hết giấy";
        if ((status & PPaperJam) != 0) return "Máy in kẹt giấy";
        if ((status & PPaperProblem) != 0) return "Máy in gặp lỗi giấy";
        if ((status & PDoorOpen) != 0) return "Nắp máy in đang mở";
        if (Precheck(status, attributes) is { } pre) return pre;
        if ((job & JOffline) != 0 || (status & (POffline | PNotAvailable)) != 0)
            return "Máy in đang ngoại tuyến (tắt máy hoặc rút cáp)";
        if ((job & JPaused) != 0) return "Lệnh in đang tạm dừng trong Windows";
        if ((job & JUserIntervention) != 0 || (status & PUserIntervention) != 0)
            return "Máy in cần được xử lý (xem đèn báo trên máy)";
        if ((job & (JError | JBlocked)) != 0 || (status & PError) != 0) return "Máy in báo lỗi trong Windows";
        return null;
    }

    /// <param name="job">null = lệnh đã rời hàng đợi.</param>
    public static Step Next(int? job, TimeSpan blockedFor, TimeSpan waited, TimeSpan blockedLimit, TimeSpan totalLimit)
    {
        if (job is not { } j) return Step.Done;
        if ((j & (JPrinted | JComplete)) != 0) return Step.Done;
        if ((j & (JDeleting | JDeleted)) != 0) return Step.Deleted;
        return blockedFor >= blockedLimit || waited >= totalLimit ? Step.Cancel : Step.Wait;
    }

    /// <summary>
    /// Tìm máy in theo tên đã lưu. Không trùng khít thì chỉ nhận khi còn ĐÚNG MỘT máy khác nhau phần đuôi tách hẳn
    /// («EPSON TM-T82» ↔ «EPSON TM-T82 Receipt», «XP-80C» ↔ «XP-80C (Copy 1)») — «XP-80» không phải «XP-80C»,
    /// nhầm máy là phiếu bếp ra quầy.
    /// </summary>
    public static string MatchName(string want, IReadOnlyList<string> installed)
    {
        want = want.Trim();
        if (want.Length == 0) return want;
        var exact = installed.FirstOrDefault(n => string.Equals(n, want, StringComparison.OrdinalIgnoreCase));
        if (exact != null) return exact;
        var near = installed.Where(n => Extends(n, want) || Extends(want, n)).ToList();
        return near.Count == 1 ? near[0] : want;
    }

    static bool Extends(string longer, string shorter) =>
        longer.Length > shorter.Length &&
        longer.StartsWith(shorter, StringComparison.OrdinalIgnoreCase) &&
        longer[shorter.Length] is ' ' or '(';
}
