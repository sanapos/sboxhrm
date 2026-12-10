using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Commands.IClock.CDataPost.Strategy;
using ZKTecoADMS.Application.CQRS;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Commands.IClock.HikEvent;

/// <summary>
/// Nhận sự kiện Hikvision, đổi thành thân ATTLOG của ZKTeco rồi chạy đúng đường xử lý chấm công
/// đang dùng cho máy ZKTeco (ghép ca, phiếu phạt, thông báo, Google Sheet, suất ăn, hội viên gym).
/// </summary>
public class HikEventHandler(
    IDeviceService deviceService,
    ILogger<HikEventHandler> logger,
    IServiceProvider serviceProvider,
    IConfiguration? configuration = null)
    : ICommandHandler<HikEventCommand, HikEventResponse>
{
    public async Task<HikEventResponse> Handle(HikEventCommand request, CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(request.Token))
            return HikEventResponse.NotFound();

        var device = await deviceService.GetDeviceByEventTokenAsync(request.Token.Trim());
        if (device is null || device.Brand != DeviceBrand.Hikvision)
        {
            // Không ghi token vào log (là bí mật) — chỉ ghi IP để lần ra máy cấu hình sai.
            logger.LogWarning("[HIK IN] Token không khớp thiết bị nào. IP={IP}", request.RemoteIp);
            return HikEventResponse.NotFound();
        }

        logger.LogInformation(
            "[HIK IN] SN={SN} IP={IP} ContentType={ContentType} Bytes={Bytes}",
            device.SerialNumber, request.RemoteIp, request.ContentType, request.Body?.Length ?? 0);

        // Nhận được gói tin là máy còn sống — cập nhật trước cả khi đọc nội dung.
        await deviceService.UpdateDeviceHeartbeatAsync(device.SerialNumber);

        var result = HikvisionEventParser.Parse(request.Body ?? [], request.ContentType, ReadRules());

        if (!string.IsNullOrEmpty(result.DeviceIp) && result.DeviceIp != device.IpAddress)
        {
            await deviceService.UpdateDeviceIpAddressAsync(device.SerialNumber, result.DeviceIp);
        }

        if (result.Error is not null)
        {
            logger.LogWarning("[HIK IN] SN={SN} không đọc được gói tin: {Error}", device.SerialNumber, result.Error);
            return new HikEventResponse(true, 0, 0, result.Error);
        }

        // Ghi lại mã sự kiện để chốt danh sách nhận sau khi thử với máy thật (mỗi firmware một bộ mã).
        foreach (var punch in result.Punches)
        {
            logger.LogInformation(
                "[HIK EVENT] SN={SN} PIN={PIN} major={Major} minor={Minor} state={State} verify={Verify} time={Time}",
                device.SerialNumber, punch.Pin, punch.MajorEventType, punch.SubEventType,
                punch.State, punch.VerifyMode, punch.Time);
        }

        foreach (var skip in result.Skipped)
        {
            logger.LogInformation("[HIK EVENT] SN={SN} bỏ qua — {Reason}", device.SerialNumber, skip);
        }

        if (!device.IsActive)
        {
            logger.LogWarning("[HIK IN] SN={SN} đang tắt — bỏ {Count} lượt chấm",
                device.SerialNumber, result.Punches.Count);
            return new HikEventResponse(true, 0, result.EventCount, "Thiết bị đang tắt");
        }

        if (!device.StoreId.HasValue)
        {
            logger.LogWarning("[HIK IN] SN={SN} chưa gán cửa hàng — bỏ {Count} lượt chấm",
                device.SerialNumber, result.Punches.Count);
            return new HikEventResponse(true, 0, result.EventCount, "Thiết bị chưa gán cửa hàng");
        }

        if (result.Punches.Count == 0)
        {
            return new HikEventResponse(true, 0, result.EventCount,
                $"Không có lượt chấm trong {result.EventCount} sự kiện");
        }

        var attlog = HikvisionEventParser.BuildAttlogBody(result.Punches);
        var strategy = new PostStrategyContext(serviceProvider, "ATTLOG");
        var strategyResult = await strategy.ExecuteAsync(device, attlog);

        logger.LogInformation(
            "[HIK IN] SN={SN} xử lý {Count}/{Events} lượt chấm — kết quả {Result}",
            device.SerialNumber, result.Punches.Count, result.EventCount, strategyResult);

        return new HikEventResponse(true, result.Punches.Count, result.EventCount,
            $"Đã nhận {result.Punches.Count} lượt chấm");
    }

    /// <summary>
    /// Luật nhận sự kiện đọc từ cấu hình (<c>Hikvision:*</c>) — mã sự kiện khác nhau theo firmware,
    /// siết lại được mà không phải build lại.
    /// </summary>
    private HikPunchRules ReadRules()
    {
        if (configuration is null) return HikPunchRules.Default;

        var majors = configuration.GetSection("Hikvision:MajorEventTypes").Get<int[]>();
        var only = configuration.GetSection("Hikvision:OnlySubEventTypes").Get<int[]>();
        var skip = configuration.GetSection("Hikvision:SkipSubEventTypes").Get<int[]>();

        return new HikPunchRules
        {
            MajorEventTypes = majors is { Length: > 0 } ? majors : HikPunchRules.Default.MajorEventTypes,
            OnlySubEventTypes = only ?? [],
            SkipSubEventTypes = skip ?? []
        };
    }
}
