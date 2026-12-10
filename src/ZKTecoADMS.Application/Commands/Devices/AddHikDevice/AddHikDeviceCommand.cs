using ZKTecoADMS.Application.DTOs.Devices;

namespace ZKTecoADMS.Application.Commands.Devices.AddHikDevice;

/// <summary>
/// Khai một máy chấm công Hikvision và cấp token để máy đẩy sự kiện về.
/// Không dùng <c>AddDeviceCommand</c> vì lệnh đó xếp luôn lệnh đồng bộ của ZKTeco —
/// máy Hikvision không bao giờ hỏi lệnh nên lệnh sẽ treo ở hàng đợi.
/// </summary>
public record AddHikDeviceCommand : ICommand<AppResponse<HikDeviceConnectionDto>>
{
    public string DeviceName { get; set; } = string.Empty;
    public string? SerialNumber { get; set; }
    public string? Location { get; set; }
    public string? Description { get; set; }
    public Guid ManagerId { get; set; }
    public Guid? StoreId { get; set; }
}
