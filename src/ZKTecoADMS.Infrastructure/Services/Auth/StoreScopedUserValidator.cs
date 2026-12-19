using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Services.Auth;

/// <summary>
/// Thay <see cref="UserValidator{TUser}"/> mặc định: tên đăng nhập chỉ cần không trùng TRONG CÙNG CỬA HÀNG
/// (đăng nhập theo mã cửa hàng + tên; chỉ mục UX_AspNetUsers_Store_UserName), nên mỗi cửa hàng đều đặt được «thungan».
/// <para>
/// Bản mặc định dùng FindByNameAsync — không thấy cửa hàng khác khi có bộ lọc cửa hàng, nhưng khi KHÔNG có (đăng nhập,
/// quên mật khẩu, Super Admin) nó ra tài khoản cùng tên của cửa hàng khác và báo «đã được sử dụng»: đăng nhập sai
/// mật khẩu / đặt lại mật khẩu của «thungan» cửa hàng B hỏng vì cửa hàng A cũng có «thungan».
/// </para>
/// Email không bắt duy nhất ở đây (RequireUniqueEmail = false, giống bản mặc định); AccountContactGuard lo phần đó.
/// </summary>
public sealed class StoreScopedUserValidator(IdentityErrorDescriber describer) : IUserValidator<ApplicationUser>
{
    public async Task<IdentityResult> ValidateAsync(UserManager<ApplicationUser> manager, ApplicationUser user)
    {
        var userName = await manager.GetUserNameAsync(user);
        if (string.IsNullOrWhiteSpace(userName))
            return IdentityResult.Failed(describer.InvalidUserName(userName));

        var allowed = manager.Options.User.AllowedUserNameCharacters;
        if (!string.IsNullOrEmpty(allowed) && userName.Any(c => !allowed.Contains(c)))
            return IdentityResult.Failed(describer.InvalidUserName(userName));

        var normalized = manager.NormalizeName(userName);
        var storeId = user.StoreId;
        var userId = user.Id;
        var taken = await manager.Users.IgnoreQueryFilters()
            .AnyAsync(u => u.NormalizedUserName == normalized && u.StoreId == storeId && u.Id != userId);
        return taken ? IdentityResult.Failed(describer.DuplicateUserName(userName)) : IdentityResult.Success;
    }
}
