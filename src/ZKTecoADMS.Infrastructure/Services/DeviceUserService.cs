using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Core.Services;

public class DeviceUserService(
    ZKTecoDbContext context,
    IRepository<Device> deviceRepository) : IDeviceUserService
{
    public async Task<DeviceUser?> GetEmployeeByIdAsync(Guid id)
    {
        return await context.DeviceUsers.FindAsync(id);
    }

    public async Task<DeviceUser?> GetDeviceUserByPinAsync(Guid deviceId, string pin)
    {
        // Dữ liệu cũ có thể trùng PIN trên một máy → ưu tiên bản đã liên kết nhân viên (lần chấm không bị «mồ côi»).
        return await context.DeviceUsers
            .Where(u => u.Pin == pin && u.DeviceId == deviceId)
            .OrderByDescending(u => u.EmployeeId != null)
            .ThenBy(u => u.CreatedAt)
            .FirstOrDefaultAsync();
    }

    public async Task<IEnumerable<DeviceUser>> CreateDeviceUsersAsync(Guid deviceId, IEnumerable<DeviceUser> newUsers)
    {
        var device = await deviceRepository.GetSingleAsync(d => d.Id == deviceId);
        if (device == null)
        {
            throw new ArgumentException("Device not found", nameof(deviceId));
        }

        // Cùng PIN xuất hiện nhiều lần trong một lô OPERLOG (sửa người dùng 2 lần lúc máy mất mạng) → giữ bản cuối.
        // Trước đây thêm 2 dòng cùng PIN; từ lần sau ToDictionary(Pin) lỗi khóa trùng → 500, máy gửi lại mãi.
        var incoming = newUsers
            .GroupBy(u => u.Pin)
            .Select(g => g.Last())
            .ToList();
        if (incoming.Count == 0)
        {
            return [];
        }

        var pins = incoming.Select(u => u.Pin).Distinct().ToList();
        var existingByPin = (await context.DeviceUsers
                .Where(u => u.DeviceId == deviceId && pins.Contains(u.Pin))
                .ToListAsync())
            .GroupBy(u => u.Pin)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(u => u.EmployeeId != null).ThenBy(u => u.CreatedAt).First());

        var toInsert = new List<DeviceUser>();
        var updated = new List<DeviceUser>();

        foreach (var u in incoming)
        {
            if (existingByPin.TryGetValue(u.Pin, out var existing))
            {
                existing.Name = u.Name;
                existing.CardNumber = u.CardNumber;
                existing.Password = u.Password;
                existing.GroupId = u.GroupId;
                existing.Privilege = u.Privilege;
                existing.VerifyMode = u.VerifyMode;
                if (u.EmployeeId.HasValue)
                {
                    existing.EmployeeId = u.EmployeeId;
                }
                updated.Add(existing);
            }
            else
            {
                u.DeviceId = deviceId;
                toInsert.Add(u);
            }
        }

        if (updated.Count > 0)
        {
            context.DeviceUsers.UpdateRange(updated);
        }

        if (toInsert.Count > 0)
        {
            await context.DeviceUsers.AddRangeAsync(toInsert);
        }

        if (updated.Count > 0 || toInsert.Count > 0)
        {
            await context.SaveChangesAsync();
        }

        return toInsert.Concat(updated);
    }
}
