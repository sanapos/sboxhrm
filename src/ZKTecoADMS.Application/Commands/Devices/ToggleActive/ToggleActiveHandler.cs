using ZKTecoADMS.Application.DTOs.Devices;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Commands.Devices.ToggleActive;

public class ToggleActiveHandler(
    IRepository<Device> deviceRepository,
    ISystemNotificationService notificationService,
    IStoreLicenseLimitService storeLicenseLimitService
) : ICommandHandler<ToggleActiveCommand, AppResponse<DeviceDto>>
{
    public async Task<AppResponse<DeviceDto>> Handle(ToggleActiveCommand request, CancellationToken cancellationToken)
    {
        var device = await deviceRepository.GetByIdAsync(request.DeviceId, cancellationToken: cancellationToken);
        if (device == null)
        {
            return  AppResponse<DeviceDto>.Error("Device not found");
        }
        
        // Tắt máy cũ → thêm máy mới → bật lại máy cũ: bật lại cũng phải còn suất.
        if (!device.IsActive && device.IsClaimed && device.StoreId is { } storeId)
        {
            var slot = await storeLicenseLimitService.CanAddDeviceAsync(storeId, cancellationToken);
            if (!slot.Ok) return AppResponse<DeviceDto>.Error(slot.Error!);
        }

        device.IsActive = !device.IsActive;
        // Trước đây máy đã được nhận (claimed) bị tắt thì lần kết nối kế tiếp (vài giây) tự bật lại → nút «Tắt» vô tác dụng.
        device.UpdatedBy = device.IsActive ? null : ZKTecoADMS.Domain.Entities.Device.DisabledByStoreMarker;
        device.UpdatedAt = DateTime.UtcNow;
        var result = await deviceRepository.UpdateAsync(device, cancellationToken);

        if (result)
        {
            try
            {
                // «Đã tắt máy chấm công» / «Máy cổng · SN …0123»
                await notificationService.CreateAndSendAsync(
                    targetUserId: null,
                    type: device.IsActive ? NotificationType.Success : NotificationType.Warning,
                    title: device.IsActive ? "Đã bật lại máy chấm công" : "Đã tắt máy chấm công",
                    message: global::ZKTecoADMS.Application.Commands.Devices.AddDevice.AddDeviceHandler.DeviceLabel(device.DeviceName, device.SerialNumber),
                    relatedEntityId: device.Id,
                    relatedEntityType: "Device",
                    categoryCode: "device",
                    storeId: device.StoreId);
            }
            catch { }
        }

        return result ? AppResponse<DeviceDto>.Success(device.Adapt<DeviceDto>()) : AppResponse<DeviceDto>.Error("Something went wrong");
    }
}