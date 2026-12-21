using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.DeviceUsers;

namespace ZKTecoADMS.Application.Queries.DeviceUsers.GetDeviceUserDevices;

public class GetDeviceUserDevicesHandler(
    IRepository<DeviceUser> deviceUserRepository
    ) : IQueryHandler<GetDeviceUserDevicesQuery, AppResponse<IEnumerable<DeviceUserDto>>>
{
    public async Task<AppResponse<IEnumerable<DeviceUserDto>>> Handle(GetDeviceUserDevicesQuery request, CancellationToken cancellationToken)
    {
        var hasDeviceFilter = request.DeviceIds != null && request.DeviceIds.Any();
        
        var deviceUsers = await deviceUserRepository.GetAllWithIncludeAsync(
            i => (!hasDeviceFilter || request.DeviceIds!.Contains(i.DeviceId)) && i.IsActive,
            includes: query => query
                .Include(i => i.Device)
                // KHÔNG Include mẫu vân tay / khuôn mặt (kèm ảnh PhotoData): danh sách chỉ cần số lượng —
                // nơi gọi đếm bằng SQL. Trước đây cửa hàng vài nghìn người dùng máy tải ~100+ MB mỗi lần mở màn.
                .Include(i => i.Employee!),
            orderBy: query => query.OrderByDescending(i => i.Device.DeviceName).ThenBy(i => i.Pin),
            cancellationToken: cancellationToken
        );

        return AppResponse<IEnumerable<DeviceUserDto>>.Success(deviceUsers.Adapt<List<DeviceUserDto>>());
    }
}