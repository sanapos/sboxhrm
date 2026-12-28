using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;

namespace ZKTecoADMS.Application.Commands.Accounts;

/// <summary>
/// Chống trùng email / SĐT / tên đăng nhập khi tạo / sửa tài khoản (cùng luật với tạo hàng loạt).
/// <list type="bullet">
/// <item>Email tài khoản cửa hàng: không trùng email của tài khoản cửa hàng nào khác. Tài khoản quản trị (Super Admin / đại lý)
/// không tính: hai cổng đăng nhập tách nhau (cửa hàng tìm theo mã cửa hàng, cổng quản trị chỉ xét vai trò quản trị) nên một
/// người dùng chung email cho cả hai được. FindByEmailAsync của Identity NÉM LỖI khi có 2 tài khoản cùng email — đừng dùng
/// để kiểm trùng.</item>
/// <item>SĐT, tên đăng nhập: không trùng tên đăng nhập / email / SĐT của tài khoản khác trong cùng cửa hàng — đăng nhập
/// nhận cả ba nên trùng là đăng nhập nhầm tài khoản.</item>
/// </list>
/// Dùng truy vấn Any (không FindByEmailAsync) để dữ liệu trùng cũ không gây lỗi 500.
/// </summary>
public static class AccountContactGuard
{
    /// <summary>Email đã có ở một tài khoản cửa hàng (hoặc tài khoản thường không thuộc cửa hàng nào).</summary>
    public static Task<bool> EmailTakenAsync(UserManager<ApplicationUser> userManager, string email,
        Guid? exceptUserId = null, CancellationToken ct = default)
    {
        var normalized = userManager.NormalizeEmail(email.Trim());
        return userManager.Users.AnyAsync(u => u.NormalizedEmail == normalized
            && (u.StoreId != null || u.Role == null
                || (u.Role != nameof(Roles.SuperAdmin) && u.Role != nameof(Roles.Agent)))
            && (exceptUserId == null || u.Id != exceptUserId), ct);
    }

    /// <summary>
    /// Email đã có ở cổng quản trị: Super Admin / đại lý khác, hoặc tài khoản không thuộc cửa hàng nào (tên đăng nhập = email,
    /// chỉ mục UX_AspNetUsers_Store_UserName coi các tài khoản không cửa hàng là cùng một nhóm). Tài khoản cửa hàng không tính.
    /// </summary>
    public static Task<bool> AdminPortalEmailTakenAsync(UserManager<ApplicationUser> userManager, string email,
        Guid? exceptUserId = null, CancellationToken ct = default)
    {
        var normalized = userManager.NormalizeEmail(email.Trim());
        return userManager.Users.AnyAsync(u => (u.NormalizedEmail == normalized || (u.StoreId == null && u.NormalizedUserName == normalized))
            && (u.StoreId == null || u.Role == nameof(Roles.SuperAdmin) || u.Role == nameof(Roles.Agent))
            && (exceptUserId == null || u.Id != exceptUserId), ct);
    }

    /// <summary>Đổi email của một tài khoản có sẵn: kiểm theo đúng nhóm của tài khoản đó.</summary>
    public static Task<bool> EmailTakenForAsync(UserManager<ApplicationUser> userManager, ApplicationUser user, string email,
        CancellationToken ct = default) =>
        user.StoreId == null && user.Role is nameof(Roles.SuperAdmin) or nameof(Roles.Agent)
            ? AdminPortalEmailTakenAsync(userManager, email, user.Id, ct)
            : EmailTakenAsync(userManager, email, user.Id, ct);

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
