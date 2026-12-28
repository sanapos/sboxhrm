using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Middlewares;

/// <summary>
/// Tệp cửa hàng tải lên nằm trong wwwroot nên máy chủ tệp tĩnh phát cho bất kỳ ai có đường dẫn, không cần đăng nhập. Chặn đường
/// tĩnh cho mọi thư mục riêng tư (<see cref="StoreFilePath"/>); app xem qua /api/upload/serve (kiểm đăng nhập + đúng cửa hàng),
/// mở ngoài app bằng link có chữ ký.
/// </summary>
public static class PrivateStaticFilesMiddleware
{
    /// <summary>Cho bản app cũ (mở ảnh bằng đường tĩnh) xem tiếp từ địa chỉ mạng vừa đăng nhập đúng cửa hàng đó.</summary>
    public const string AllowOldAppsKey = "PrivateFiles:AllowOldApps";

    private static bool AllowOldApps(IApplicationBuilder app) =>
        app.ApplicationServices.GetRequiredService<IConfiguration>().GetValue(AllowOldAppsKey, true);

    public static IApplicationBuilder UsePrivateStaticFiles(this IApplicationBuilder app)
    {
        var allowOldApps = AllowOldApps(app);
        return app.Use(async (context, next) =>
        {
            var path = context.Request.Path.Value;
            if (!IsPrivate(path))
            {
                await next();
                return;
            }
            if (!allowOldApps || StoreFilePath.IsIdCard(path) || !await SeenAtStoreAsync(context, path!))
            {
                context.Response.StatusCode = StatusCodes.Status404NotFound;
                return;
            }
            context.Response.OnStarting(() =>
            {
                context.Response.Headers.CacheControl = "private, max-age=3600";
                return Task.CompletedTask;
            });
            await next();
        });
    }

    /// <summary>Ghi địa chỉ mạng của yêu cầu đã đăng nhập (đặt sau UseAuthentication).</summary>
    public static IApplicationBuilder UseRecentStoreIps(this IApplicationBuilder app)
    {
        if (!AllowOldApps(app)) return app;
        var ips = app.ApplicationServices.GetRequiredService<RecentStoreIps>();
        return app.Use((context, next) =>
        {
            if (context.User.Identity?.IsAuthenticated == true
                && Guid.TryParse(context.User.FindFirst(ClaimTypeNames.StoreId)?.Value, out var storeId))
                ips.Touch(context.Connection.RemoteIpAddress, storeId);
            return next();
        });
    }

    internal static bool IsPrivate(string? path) => StoreFilePath.IsPrivate(path) || StoreFilePath.IsIdCard(path);

    private static async Task<bool> SeenAtStoreAsync(HttpContext context, string path)
    {
        var services = context.RequestServices;
        var stores = services.GetRequiredService<RecentStoreIps>().StoresOf(context.Connection.RemoteIpAddress);
        if (stores.Count == 0) return false;
        var segment = StoreFilePath.StoreSegment(path);
        if (segment == null) return true;
        var cache = services.GetRequiredService<IMemoryCache>();
        foreach (var storeId in stores)
        {
            var segments = await cache.GetOrCreateAsync($"store-file-segments:{storeId:N}", async entry =>
            {
                entry.Size = 1;
                entry.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(10);
                return await StoreFileOwner.SegmentsAsync(services.GetRequiredService<ZKTecoDbContext>(), storeId, context.RequestAborted);
            });
            if (segments!.Contains(segment)) return true;
        }
        return false;
    }
}
