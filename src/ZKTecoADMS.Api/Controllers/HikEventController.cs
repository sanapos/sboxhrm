using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;
using ZKTecoADMS.Application.Commands.IClock.HikEvent;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.API.Controllers;

/// <summary>
/// Đường nhận chấm công của máy Hikvision (MinMoe DS-K1T34x…).
/// Máy được cấu hình HTTP listening (ISAPI <c>/ISAPI/Event/notification/httpHosts</c>) để tự POST sự kiện
/// vào <c>/hik/event/{token}</c>. Máy gọi ra nên xuyên NAT được, không cần IP tĩnh tại cửa hàng —
/// giống cách máy ZKTeco gọi <c>/iclock</c>.
/// </summary>
[ApiController]
[Route("hik")]
[EnableRateLimiting("device")]
public class HikEventController(
    ILogger<HikEventController> logger,
    IDeviceService deviceService,
    IMediator bus)
    : ControllerBase
{
    /// <summary>Ảnh chụp lúc chấm đi kèm trong multipart; chặn trên để một gói tin không chiếm hết bộ nhớ.</summary>
    private const int MaxBodyBytes = 12 * 1024 * 1024;

    /// <summary>
    /// Máy Hikvision đẩy một gói sự kiện. Thân có thể là JSON thuần hoặc multipart (JSON + ảnh).
    /// </summary>
    [HttpPost("event/{token}")]
    [RequestSizeLimit(MaxBodyBytes)]
    public async Task<IActionResult> Event(string token)
    {
        var clientIp = HttpContext.Connection.RemoteIpAddress?.ToString();

        var body = await ReadBodyAsync(HttpContext.RequestAborted);
        if (body is null)
        {
            logger.LogWarning("[HIK IN] Gói tin quá lớn (> {Max} byte). IP={IP}", MaxBodyBytes, clientIp);
            return StatusCode(StatusCodes.Status413PayloadTooLarge, "TOO LARGE");
        }

        var result = await bus.Send(new HikEventCommand(
            Token: token,
            ContentType: Request.ContentType,
            Body: body,
            RemoteIp: clientIp));

        if (!result.DeviceFound)
            return NotFound("UNKNOWN DEVICE");

        // Luôn trả 200 khi đã biết thiết bị: máy Hikvision gửi lại khi gặp mã lỗi, mà gói tin không đọc
        // được thì gửi lại bao nhiêu lần cũng vậy.
        return Content(result.Punches > 0 ? "OK" : $"OK · {result.Message}", "text/plain");
    }

    /// <summary>
    /// Thử đường dẫn khi đi lắp máy: mở URL trên trình duyệt / curl để biết token đã đúng máy chưa.
    /// </summary>
    [HttpGet("event/{token}")]
    public async Task<IActionResult> Check(string token)
    {
        var device = await deviceService.GetDeviceByEventTokenAsync(token);
        if (device is null || device.Brand != DeviceBrand.Hikvision)
            return NotFound("UNKNOWN DEVICE");

        var state = device.StoreId.HasValue ? "đã gán cửa hàng" : "CHƯA gán cửa hàng";
        return Content($"OK · {device.DeviceName} · {state}", "text/plain");
    }

    private async Task<byte[]?> ReadBodyAsync(CancellationToken cancellationToken)
    {
        if (Request.ContentLength is > MaxBodyBytes)
            return null;

        using var buffer = new MemoryStream();
        var chunk = new byte[64 * 1024];
        int read;
        while ((read = await Request.Body.ReadAsync(chunk, cancellationToken)) > 0)
        {
            if (buffer.Length + read > MaxBodyBytes)
                return null;
            buffer.Write(chunk, 0, read);
        }

        return buffer.ToArray();
    }
}
