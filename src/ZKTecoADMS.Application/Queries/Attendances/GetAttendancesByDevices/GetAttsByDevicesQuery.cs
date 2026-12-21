using ZKTecoADMS.Application.DTOs.Attendances;

namespace ZKTecoADMS.Application.Queries.Attendances.GetAttendancesByDevices;

/// <param name="Scope">Phạm vi xem theo DeviceUser (null = cả cửa hàng).</param>
public record GetAttsByDevicesQuery(PaginationRequest PaginationRequest, GetAttendancesByDeviceRequest Filter, AttendanceViewScope? Scope = null) : ICommand<AppResponse<PagedResult<AttendanceDto>>>;

/// <summary>
/// Lần chấm được xem: gắn DeviceUser trong <paramref name="DeviceUserIds"/>, hoặc chưa gắn DeviceUser nhưng
/// khớp đúng máy + PIN (<paramref name="DevicePinKeys"/>, dạng "deviceId|PIN"). Không lọc PIN trần — PIN trùng giữa các máy.
/// </summary>
public record AttendanceViewScope(List<Guid> DeviceUserIds, List<string> DevicePinKeys)
{
    public static string DevicePinKey(Guid deviceId, string? pin) => deviceId.ToString() + "|" + (pin ?? "");
}