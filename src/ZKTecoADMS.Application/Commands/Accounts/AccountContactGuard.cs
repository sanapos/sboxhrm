using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;

namespace ZKTecoADMS.Application.Commands.Accounts;

/// <summary>
/// Chống trùng email / SĐT / tên đăng nhập khi tạo / sửa tài khoản (cùng luật với tạo hàng loạt).
/// <list type="bullet">
/// <item>Email: không trùng email của bất kỳ tài khoản nào (FindByEmailAsync của Identity tìm toàn hệ thống và NÉM LỖI khi
/// có 2 tài khoản cùng email — làm hỏng đăng ký / quên mật khẩu).</item>
/// <item>SĐT, tên đăng nhập: không trùng tên đăng nhập / email / SĐT của tài khoản khác trong cùng cửa hàng — đăng nhập
/// nhận cả ba nên trùng là đăng nhập nhầm tài khoản.</item>
/// </list>
/// Dùng truy vấn Any (không FindByEmailAsync) để dữ liệu trùng cũ không gây lỗi 500.
/// </summary>
public static class AccountContactGuard
{
    public static Task<bool> EmailTakenAsync(UserManager<ApplicationUser> userManager, string email,
        Guid? exceptUserId = null, CancellationToken ct = default)
    {
        var normalized = userManager.NormalizeEmail(email.Trim());
        return userManager.Users.AnyAsync(u => u.NormalizedEmail == normalized
            && (exceptUserId == null || u.Id != exceptUserId), ct);
    }

    /// <summary>null = không trùng; ngược lại là câu báo lỗi. Trường null / rỗng không kiểm.</summary>
    public static async Task<string?> DenyDuplicateAsync(
        UserManager<ApplicationUser> userManager,
        Guid? storeId,
        Guid? exceptUserId,
        string? userName,
        string? email,
        string? phone,
        CancellationToken ct = default)
    {
        email = string.IsNullOrWhiteSpace(email) ? null : email.Trim();
        phone = string.IsNullOrWhiteSpace(phone) ? null : phone.Trim();
        userName = string.IsNullOrWhiteSpace(userName) ? null : userName.Trim();

        if (email != null && await EmailTakenAsync(userManager, email, exceptUserId, ct))
            return "Email đã được dùng cho tài khoản khác.";

        var others = userManager.Users.Where(u => u.StoreId == storeId
            && (exceptUserId == null || u.Id != exceptUserId));

        if (phone != null && await others.AnyAsync(u => u.PhoneNumber == phone || u.UserName == phone || u.Email == phone, ct))
            return "Số điện thoại đã được dùng cho tài khoản khác trong cửa hàng.";

        if (userName != null)
        {
            var normalizedName = userManager.NormalizeName(userName);
            // Tên đăng nhập chỉ cần không trùng TRONG CỬA HÀNG (đăng nhập theo mã cửa hàng; chỉ mục
            // UX_AspNetUsers_Store_UserName) — mỗi cửa hàng đều có thể có «thungan».
            if (await others.AnyAsync(u => u.NormalizedUserName == normalizedName || u.PhoneNumber == userName
                    || u.Email == userName, ct))
                return "Tên đăng nhập đã được dùng cho tài khoản khác trong cửa hàng.";
        }

        if (email != null && await others.AnyAsync(u => u.UserName == email || u.PhoneNumber == email, ct))
            return "Email trùng tên đăng nhập của tài khoản khác trong cửa hàng.";

        return null;
    }
}
