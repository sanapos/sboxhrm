using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Máy + người dùng máy để ghi lượt chấm bù / trả lại lượt đã xóa. Trước đây luôn lấy máy đầu tiên của cửa hàng: nhân
/// viên đăng ký ở máy khác bị tạo thêm người dùng trùng (PIN khác), còn cửa hàng chỉ chấm bằng điện thoại thì không sửa
/// công được («Không tìm thấy thiết bị»).
/// </summary>
public static class CorrectionPunchTarget
{
    /// <param name="preferredDeviceId">Máy của lượt chấm cũ (khôi phục lượt đã xóa).</param>
    /// <param name="actorUserId">Người duyệt — chủ của máy ảo «Chấm công Mobile» khi cửa hàng chưa có máy nào.</param>
    public static async Task<DeviceUser> ResolveAsync(
        IRepository<Device> devices,
        IRepository<DeviceUser> deviceUsers,
        Guid storeId,
        Employee? employee,
        string? employeeCode,
        string? preferredDeviceId,
        Guid actorUserId,
        CancellationToken ct = default)
    {
        var all = (await devices.GetAllAsync(d => d.StoreId == storeId, cancellationToken: ct))
            .OrderBy(d => d.DeviceType == DeviceType.Attendance ? 0 : 1).ThenBy(d => d.CreatedAt).ToList();
        var preferred = Guid.TryParse(preferredDeviceId, out var pid) ? all.FirstOrDefault(d => d.Id == pid) : null;
        var ids = all.Select(d => d.Id).ToList();
        DeviceUser? Best(IEnumerable<DeviceUser> rows) => rows
            .OrderBy(du => du.DeviceId == preferred?.Id ? 0 : 1).ThenBy(du => ids.IndexOf(du.DeviceId)).FirstOrDefault();

        var code = (employee?.EmployeeCode ?? employeeCode ?? "").Trim();
        if (employee != null)
        {
            var linked = Best(await deviceUsers.GetAllAsync(
                du => du.EmployeeId == employee.Id && ids.Contains(du.DeviceId), cancellationToken: ct));
            if (linked != null) return linked;
        }
        else if (code.Length > 0)
        {
            var byPin = Best(await deviceUsers.GetAllAsync(
                du => du.Pin == code && ids.Contains(du.DeviceId), cancellationToken: ct));
            if (byPin != null) return byPin;
        }

        var device = preferred ?? all.FirstOrDefault() ?? await devices.AddAsync(VirtualDevice(storeId, actorUserId), ct);
        var name = employee != null ? $"{employee.LastName} {employee.FirstName}".Trim() : "";
        if (name.Length == 0) name = code.Length > 0 ? code : "NV";
        if (name.Length > 200) name = name[..200];
        var pin = code.Length > 20 ? code[..20] : code.Length > 0 ? code : "0";

        var onDevice = (await deviceUsers.GetAllAsync(du => du.DeviceId == device.Id, cancellationToken: ct)).ToList();
        var owner = onDevice.FirstOrDefault(du => du.Pin == pin);
        if (owner is { EmployeeId: null } && employee != null)
        {
            owner.EmployeeId = employee.Id;
            if (string.IsNullOrWhiteSpace(owner.Name)) owner.Name = name;
            await deviceUsers.UpdateAsync(owner, ct);
            return owner;
        }
        if (owner != null)
            pin = DeviceUserPinAllocator.AllocateSequential(onDevice.Select(u => u.Pin).ToHashSet(StringComparer.Ordinal));
        return await deviceUsers.AddAsync(new DeviceUser
        {
            Id = Guid.NewGuid(),
            Pin = pin,
            Name = name,
            DeviceId = device.Id,
            EmployeeId = employee?.Id,
            IsActive = true,
            GroupId = 1,
            CreatedAt = DateTime.UtcNow,
        }, ct);
    }

    /// <summary>Cùng số máy với máy ảo của chấm công điện thoại — sau này nhân viên chấm bằng điện thoại dùng lại máy này.</summary>
    static Device VirtualDevice(Guid storeId, Guid actorUserId)
    {
        var id = Guid.NewGuid();
        var infoId = Guid.NewGuid();
        return new Device
        {
            Id = id,
            SerialNumber = $"MOB-{storeId:N}",
            DeviceName = "Chấm công Mobile",
            DeviceType = DeviceType.Attendance,
            DeviceStatus = "Online",
            ManagerId = actorUserId,
            StoreId = storeId,
            IsClaimed = true,
            ClaimedAt = DateTime.UtcNow,
            DeviceInfoId = infoId,
            DeviceInfo = new DeviceInfo { Id = infoId, DeviceId = id, FirmwareVersion = "virtual" },
            IsActive = true,
            CreatedBy = "system",
        };
    }
}
