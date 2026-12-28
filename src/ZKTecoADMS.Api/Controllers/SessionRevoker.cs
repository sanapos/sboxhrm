using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Đăng xuất mọi phiên của tài khoản sau khi đổi mật khẩu / email / vai trò từ màn đại lý hoặc quản trị hệ thống (như
/// màn Tài khoản của cửa hàng): xóa mã làm mới, đổi SecurityStamp (mã truy cập cũ bị từ chối ngay), xóa kết quả kiểm
/// phiên 20 giây. Trước đây ai giữ mã làm mới bị lộ vẫn lấy được mã mới sau khi «đặt lại mật khẩu»; hạ vai trò thì mã
/// cũ còn vai trò cũ tới 60 phút.
/// </summary>
public static class SessionRevoker
{
    public static async Task RevokeAllAsync(ZKTecoDbContext db, UserManager<ApplicationUser> userManager,
        IServiceProvider services, ApplicationUser user)
    {
        await db.UserRefreshTokens.IgnoreQueryFilters().Where(t => t.ApplicationUserId == user.Id).ExecuteDeleteAsync();
        await ZKTecoADMS.Api.Services.DeviceTokenRegistry.RemoveUserAsync(db, user.Id);
        await userManager.UpdateSecurityStampAsync(user);
        ZKTecoADMS.Infrastructure.Services.Auth.AuthSessionCache.Evict(services.GetService<IMemoryCache>(), user.Id);
    }
}
