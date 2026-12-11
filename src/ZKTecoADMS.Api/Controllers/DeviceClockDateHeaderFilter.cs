using System.Globalization;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;

namespace ZKTecoADMS.API.Controllers;

/// <summary>
/// Đặt header <c>Date</c> của mọi phản hồi /iclock theo múi giờ nơi đặt máy.
/// </summary>
/// <remarks>
/// Máy ZKTeco tự chỉnh đồng hồ ở mỗi lần hỏi server: header <c>Date</c> (GMT) + múi giờ của máy (+7).
/// Máy SenseFace 2A bỏ qua <c>TimeZone=</c> và <c>SET OPTION DateTime</c> (thử thật 11/12/2026),
/// nên muốn máy ở Pháp chạy giờ Pháp thì phải lệch chính header này: GMT − 6 giờ + 7 = giờ Pháp.
/// Máy ở Việt Nam / chưa đặt riêng thì header giữ nguyên như Kestrel tự đặt.
/// </remarks>
public sealed class DeviceClockDateHeaderFilter(IDeviceService devices, IMemoryCache cache) : IAsyncActionFilter
{
    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        var sn = context.HttpContext.Request.Query["SN"].ToString().Trim();
        if (sn.Length > 0)
        {
            // Máy hỏi 5 giây một lần — đọc múi giờ từ DB tối đa mỗi 30 giây / máy.
            // Size = 1 bắt buộc: MemoryCache của API có SizeLimit, thiếu Size là ném lỗi.
            var tz = await cache.GetOrCreateAsync("iclock-tz:" + sn, async entry =>
            {
                entry.Size = 1;
                entry.AbsoluteExpirationRelativeToNow = TimeSpan.FromSeconds(30);
                return (await devices.GetDeviceBySerialNumberAsync(sn))?.TimeZoneMinutes;
            });

            var shift = DeviceTimeZone.DateHeaderShiftMinutes(tz);
            if (shift != 0)
            {
                var response = context.HttpContext.Response;
                response.OnStarting(() =>
                {
                    response.Headers.Date = DateHeaderFor(DateTime.UtcNow, tz);
                    return Task.CompletedTask;
                });
            }
        }

        await next();
    }

    /// <summary>Giá trị header <c>Date</c> (RFC 1123) cho máy có múi <paramref name="timeZoneMinutes"/>.</summary>
    public static string DateHeaderFor(DateTime utcNow, int? timeZoneMinutes) =>
        utcNow.AddMinutes(DeviceTimeZone.DateHeaderShiftMinutes(timeZoneMinutes))
            .ToString("R", CultureInfo.InvariantCulture);
}
