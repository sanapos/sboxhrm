using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Application.Helpers;

public static class LockoutMessageHelper
{
    /// <summary>
    /// Số phút còn lại trước khi có thể đăng nhập lại (làm tròn lên, tối thiểu 1).
    /// </summary>
    public static int? GetRemainingMinutes(ApplicationUser user)
    {
        if (user.LockoutEnd == null) return null;
        var remaining = user.LockoutEnd.Value - DateTimeOffset.UtcNow;
        if (remaining <= TimeSpan.Zero) return null;
        var mins = (int)Math.Ceiling(remaining.TotalMinutes);
        return mins < 1 ? 1 : mins;
    }

    /// <summary>Tài khoản bị quản lý khóa (Khóa tài khoản / vô hiệu hóa).</summary>
    public const string DisabledMessage = "Tài khoản đã bị khóa, vui lòng liên hệ quản lý.";

    public static string GetLockedMessage(ApplicationUser user, bool adminPortal = false)
    {
        // Khóa dài hạn (vô hiệu hóa đặt khóa 100 năm) — không in số phút vô nghĩa.
        if (!user.IsActive
            || (user.LockoutEnd is { } end && end - DateTimeOffset.UtcNow > TimeSpan.FromDays(365)))
        {
            return adminPortal
                ? "Tài khoản đã bị khóa. Vui lòng liên hệ quản trị hệ thống."
                : DisabledMessage;
        }

        var minutes = GetRemainingMinutes(user);
        if (minutes == null)
        {
            return adminPortal
                ? "Tài khoản đã bị khóa. Vui lòng thử lại sau hoặc liên hệ quản trị hệ thống."
                : "Tài khoản đã bị khóa. Vui lòng thử lại sau hoặc dùng Quên mật khẩu.";
        }

        return adminPortal
            ? $"Tài khoản đã bị khóa. Bạn có thể đăng nhập lại sau {minutes} phút."
            : $"Tài khoản đã bị khóa. Bạn có thể đăng nhập lại sau {minutes} phút hoặc dùng Quên mật khẩu.";
    }
}
