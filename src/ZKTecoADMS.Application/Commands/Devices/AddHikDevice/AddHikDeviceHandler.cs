using ZKTecoADMS.Application.Commands.IClock.HikEvent;
using ZKTecoADMS.Application.DTOs.Devices;

namespace ZKTecoADMS.Application.Commands.Devices.AddHikDevice;

public class AddHikDeviceHandler(
    IDeviceService deviceService,
    ISystemNotificationService notificationService,
    IStoreLicenseLimitService storeLicenseLimitService
    ) : ICommandHandler<AddHikDeviceCommand, AppResponse<HikDeviceConnectionDto>>
{
    public async Task<AppResponse<HikDeviceConnectionDto>> Handle(
        AddHikDeviceCommand request, CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(request.DeviceName))
            return AppResponse<HikDeviceConnectionDto>.Error("Chưa nhập tên máy.");

        if (!request.StoreId.HasValue)
            return AppResponse<HikDeviceConnectionDto>.Error("Thiếu cửa hàng.");

        var serialNumber = request.SerialNumber?.Trim();
        if (string.IsNullOrEmpty(serialNumber))
        {
            serialNumber = HikEventToken.NewSerialNumber();
        }
        else if (await deviceService.GetDeviceBySerialNumberAsync(serialNumber) is not null)
        {
            return AppResponse<HikDeviceConnectionDto>.Error(
                $"Đã có máy mang sê-ri {serialNumber} trong hệ thống.");
        }

        var limitCheck = await storeLicenseLimitService.CanAddDeviceAsync(request.StoreId.Value, cancellationToken);
        if (!limitCheck.Ok)
            return AppResponse<HikDeviceConnectionDto>.Error(limitCheck.Error!);

        var token = HikEventToken.New();
        var now = DateTime.Now;

        var device = new Device
        {
            Id = Guid.NewGuid(),
            Brand = DeviceBrand.Hikvision,
            EventToken = token,
            DeviceType = DeviceType.Attendance,
            SerialNumber = serialNumber,
            DeviceName = request.DeviceName.Trim(),
            Location = request.Location,
            Description = request.Description,
            ManagerId = request.ManagerId,
            OwnerId = request.ManagerId,
            StoreId = request.StoreId,
            // Chỉ Online khi máy đã đẩy sự kiện đầu tiên về.
            DeviceStatus = "Offline",
            IsActive = true,
            IsClaimed = true,
            ClaimedAt = now,
            CreatedAt = now,
            UpdatedAt = now
        };

        // Không xếp lệnh SyncDeviceUsers như máy ZKTeco: máy Hikvision không hỏi lệnh từ máy chủ.
        var created = await deviceService.CreateDeviceAsync(device);

        try
        {
            await notificationService.CreateAndSendAsync(
                targetUserId: null,
                type: NotificationType.Success,
                title: "Đã thêm máy chấm công Hikvision",
                message: $"{created.DeviceName} · chờ máy đẩy dữ liệu lần đầu",
                relatedEntityId: created.Id,
                relatedEntityType: "Device",
                categoryCode: "device",
                storeId: request.StoreId);
        }
        catch { }

        return AppResponse<HikDeviceConnectionDto>.Success(new HikDeviceConnectionDto
        {
            Id = created.Id,
            SerialNumber = created.SerialNumber,
            DeviceName = created.DeviceName,
            EventToken = token,
            EventPath = HikEventToken.PathFor(token),
            LinkedToStore = created.StoreId.HasValue,
            LastOnline = created.LastOnline
        });
    }
}
