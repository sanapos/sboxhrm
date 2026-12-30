using Mapster;
using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Commands.DeviceUsers.Create;
using ZKTecoADMS.Application.Commands.DeviceUsers.Delete;
using ZKTecoADMS.Application.Commands.DeviceUsers.MapEmployee;
using ZKTecoADMS.Application.Commands.DeviceUsers.Update;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.DeviceUsers;
using ZKTecoADMS.Application.DTOs.Employees;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.DeviceUsers.GetDeviceUserDevices;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.API.Controllers;

[ApiController]
[Route("api/[controller]")]
[Authorize(Policy = PolicyNames.AtLeastManager)]
public class DeviceUsersController(
    IMediator bus,
    ZKTecoDbContext dbContext,
    ILogger<DeviceUsersController> logger) : AuthenticatedControllerBase
{
    // DeviceUser không có StoreId và handler tải theo id (không qua bộ lọc cửa hàng của Device) → kiểm rõ
    // máy thuộc ĐÚNG cửa hàng đang đăng nhập (StoreId null = máy chưa gán, không ai được ghi).
    private async Task<bool> OwnsDeviceAsync(Guid deviceId)
    {
        var storeId = RequiredStoreId;
        return await dbContext.Devices.AsNoTracking().AnyAsync(d => d.Id == deviceId && d.StoreId == storeId);
    }

    private async Task<bool> OwnsDeviceUserAsync(Guid deviceUserId)
    {
        var storeId = RequiredStoreId;
        return await dbContext.DeviceUsers.AsNoTracking()
            .AnyAsync(du => du.Id == deviceUserId && dbContext.Devices.Any(d => d.Id == du.DeviceId && d.StoreId == storeId));
    }

    [HttpPost("devices")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("DeviceUser", ModulePermissionAction.Create)]
    public async Task<ActionResult<IEnumerable<DeviceUserDto>>> GetDeviceUsersByDevices([FromBody] GetDeviceUsersByDevicesRequest request)
    {
        var query = request.Adapt<GetDeviceUserDevicesQuery>();
        var result = await bus.Send(query);

        // Số vân tay / khuôn mặt đếm trong SQL (handler không tải mẫu nữa).
        if (result.IsSuccess && result.Data != null)
        {
            var list = result.Data.ToList();
            var ids = list.Select(u => u.Id).ToList();
            if (ids.Count > 0)
            {
                const string placeholder = DeviceUserPins.EnrolledViaAdmsPlaceholder;
                var fp = await dbContext.FingerprintTemplates.AsNoTracking()
                    .Where(f => ids.Contains(f.EmployeeId))
                    .GroupBy(f => f.EmployeeId)
                    .Select(g => new
                    {
                        g.Key,
                        Total = g.Count(),
                        Copyable = g.Count(f => f.Template != null && f.Template.Trim().Length >= 80
                                                && f.Template.Trim().ToLower() != placeholder),
                    })
                    .ToDictionaryAsync(x => x.Key);
                var face = await dbContext.FaceTemplates.AsNoTracking()
                    .Where(f => ids.Contains(f.EmployeeId))
                    .GroupBy(f => f.EmployeeId)
                    .Select(g => new { g.Key, Total = g.Count() })
                    .ToDictionaryAsync(x => x.Key, x => x.Total);
                foreach (var u in list)
                {
                    if (fp.TryGetValue(u.Id, out var c))
                    {
                        u.FingerprintCount = c.Total;
                        u.CopyableFingerprintCount = c.Copyable;
                    }
                    if (face.TryGetValue(u.Id, out var fc)) u.FaceCount = fc;
                }
            }
            result = AppResponse<IEnumerable<DeviceUserDto>>.Success(list);
        }

        // Hội viên gym đăng ký từ POS quản lý ở màn Check-in hội viên — không lẫn vào danh sách nhân sự trên máy.
        if (result.IsSuccess && result.Data != null)
        {
            var memberUserIds = (await dbContext.PosGymMemberDevices.AsNoTracking()
                    .Where(m => m.Deleted == null && m.DeviceUserId != null)
                    .Select(m => m.DeviceUserId!.Value).ToListAsync())
                .ToHashSet();
            if (memberUserIds.Count > 0)
                result = AppResponse<IEnumerable<DeviceUserDto>>.Success(
                    result.Data.Where(u => !memberUserIds.Contains(u.Id)).ToList());
        }
        return Ok(result);
    }

    [HttpPost]
    [RequireModulePermission("DeviceUser", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<DeviceUserDto>>> CreateDeviceUser([FromBody] CreateDeviceUserRequest request)
    {
        // Log request data for debugging
        Console.WriteLine($"[CreateDeviceUser] Received: PIN={request.Pin}, Name={request.Name}, Privilege={request.Privilege}, DeviceId={request.DeviceId}, Card={request.CardNumber}");
        
        if (!await OwnsDeviceAsync(request.DeviceId))
            return Ok(AppResponse<DeviceUserDto>.Error("Không tìm thấy máy chấm công"));
        var command = request.Adapt<CreateDeviceUserCommand>();
        var created = await bus.Send(command);

        return Ok(created);
    }

    [HttpPut("{deviceUserId}")]
    [RequireModulePermission("DeviceUser", ModulePermissionAction.Edit)]
    public async Task<IActionResult> UpdateDeviceUser(Guid deviceUserId, [FromBody] UpdateDeviceUserRequest request)
    {
        if (!await OwnsDeviceUserAsync(deviceUserId)
            || (request.DeviceId != Guid.Empty && !await OwnsDeviceAsync(request.DeviceId)))
            return Ok(AppResponse<DeviceUserDto>.Error("Không tìm thấy người dùng máy"));
        var cmd = new UpdateDeviceUserCommand(
            deviceUserId,
            request.PIN,
            request.Name,
            request.CardNumber,
            request.Password,
            request.Privilege,
            request.Email,
            request.PhoneNumber,
            request.Department,
            request.DeviceId);
        
        return Ok(await bus.Send(cmd));
    }

    [HttpDelete("{deviceUserId}")]
    [RequireModulePermission("DeviceUser", ModulePermissionAction.Delete)]
    public async Task<IActionResult> DeleteDeviceUser(
        Guid deviceUserId,
        [FromQuery] bool syncToDevice = true)
    {
        if (!await OwnsDeviceUserAsync(deviceUserId))
            return Ok(AppResponse<bool>.Error("Không tìm thấy người dùng máy"));
        var cmd = new DeleteDeviceUserCommand(deviceUserId, syncToDevice);

        return Ok(await bus.Send(cmd));
    }

    [HttpPost("{deviceUserId}/map-employee/{employeeId}")]
    [RequireModulePermission("DeviceUser", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<EmployeeDto>>> MapDeviceUserToEmployee(Guid deviceUserId, Guid employeeId)
    {
        var storeId = RequiredStoreId;
        if (!await OwnsDeviceUserAsync(deviceUserId)
            || !await dbContext.Employees.AsNoTracking().AnyAsync(e => e.Id == employeeId && e.StoreId == storeId))
            return Ok(AppResponse<EmployeeDto>.Error("Không tìm thấy người dùng máy / nhân viên"));
        // Gắn mã máy chấm công với nhân viên ngoài phạm vi = chấm công của người này tính cho người kia.
        if (await VisibleEmployeeIdsAsync() is { } visible && !visible.Contains(employeeId))
            return Ok(AppResponse<EmployeeDto>.Error("Nhân viên này không thuộc phạm vi bạn quản lý"));
        var cmd = new MapDeviceUserToEmployeeCommand(deviceUserId, employeeId);
        return Ok(await bus.Send(cmd));
    }

    /// <summary>
    /// Lấy danh sách vân tay đã đăng ký cho device user
    /// </summary>
    [HttpGet("{deviceUserId}/fingerprints")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("DeviceUser", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<IEnumerable<FingerprintDto>>>> GetFingerprints(Guid deviceUserId)
    {
        try
        {
            // FingerprintTemplate/DeviceUser không có StoreId — lọc qua Devices (có bộ lọc cửa hàng).
            var fingerprints = await dbContext.FingerprintTemplates
                .Where(f => f.EmployeeId == deviceUserId
                    && dbContext.Devices.Any(d => d.Id == f.Employee.DeviceId))
                .Select(f => new FingerprintDto
                {
                    Id = f.Id,
                    FingerIndex = f.FingerIndex,
                    HasTemplate = DeviceUserPins.IsCopyableTemplate(f.Template),
                    Quality = f.Quality,
                    CreatedAt = f.CreatedAt
                })
                .ToListAsync();

            return Ok(AppResponse<IEnumerable<FingerprintDto>>.Success(fingerprints));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Load fingerprints failed for device user {Id}", deviceUserId);
            return Ok(AppResponse<IEnumerable<FingerprintDto>>.Fail(UserErrorText.For(ex, "Máy chủ chưa tải được vân tay của người này. Thử lại sau ít phút.")));
        }
    }

    /// <summary>
    /// Lấy danh sách khuôn mặt đã đăng ký cho device user
    /// </summary>
    [HttpGet("{deviceUserId}/faces")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("DeviceUser", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<IEnumerable<FaceDto>>>> GetFaces(Guid deviceUserId)
    {
        try
        {
            var faces = await dbContext.FaceTemplates
                .Where(f => f.EmployeeId == deviceUserId
                    && dbContext.Devices.Any(d => d.Id == f.Employee.DeviceId))
                .Select(f => new FaceDto
                {
                    Id = f.Id,
                    FaceIndex = f.FaceIndex,
                    HasTemplate = !string.IsNullOrEmpty(f.Template),
                    Version = f.Version,
                    CreatedAt = f.CreatedAt
                })
                .ToListAsync();

            return Ok(AppResponse<IEnumerable<FaceDto>>.Success(faces));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Load faces failed for device user {Id}", deviceUserId);
            return Ok(AppResponse<IEnumerable<FaceDto>>.Fail(UserErrorText.For(ex, "Máy chủ chưa tải được khuôn mặt của người này. Thử lại sau ít phút.")));
        }
    }
}

public record FingerprintDto
{
    public Guid Id { get; init; }
    public int FingerIndex { get; init; }
    public bool HasTemplate { get; init; }
    public int? Quality { get; init; }
    public DateTime CreatedAt { get; init; }
}

public record FaceDto
{
    public Guid Id { get; init; }
    public int FaceIndex { get; init; }
    public bool HasTemplate { get; init; }
    public int Version { get; init; }
    public DateTime CreatedAt { get; init; }
}

