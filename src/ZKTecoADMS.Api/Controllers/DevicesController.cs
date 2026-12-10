using ZKTecoADMS.Application.DTOs.Devices;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.Devices.GetDevicesByUser;
using ZKTecoADMS.Application.Queries.Devices.GetAllDevices;
using ZKTecoADMS.Application.Queries.Devices.GetDeviceById;
using Mapster;
using Microsoft.AspNetCore.Authorization;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Commands.Devices.ToggleActive;
using ZKTecoADMS.Application.Commands.Devices.AddDevice;
using ZKTecoADMS.Application.Commands.Devices.AddHikDevice;
using ZKTecoADMS.Application.Commands.IClock.HikEvent;
using ZKTecoADMS.Application.Commands.Devices.DeleteDevice;
using ZKTecoADMS.Application.Queries.Devices.GetDeviceInfo;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.API.Controllers;

[ApiController]
[Route("api/[controller]")]
[Authorize(Policy = PolicyNames.AtLeastEmployee)]
public class DevicesController(
    IMediator bus,
    IDeviceService deviceService,
    IRepository<Device> deviceRepository,
    IDeviceCapabilityService capabilityService
    ) : AuthenticatedControllerBase
{
    [HttpGet("users/{CurrentUserId}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<DeviceDto>>> GetDevicesByUser(Guid CurrentUserId)
    {
        var query = new GetDevicesByUserQuery(CurrentUserId);
        return Ok(await bus.Send(query));
    }
    
    [HttpGet]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Device", "Attendance", "AttendanceSummary", "AttendanceByShift")]
    public async Task<ActionResult<AppResponse<IEnumerable<DeviceDto>>>> GetAllDevices([FromQuery] bool? storeOnly)
    {
        // Chỉ Super Admin xem được máy của mọi cửa hàng. Trước đây chủ cửa hàng (Admin / Director) gọi không kèm
        // storeOnly nhận về máy chấm công (serial, IP) của toàn hệ thống.
        var scoped = storeOnly == true || !IsSuperAdminUser;
        var query = new GetAllDevicesQuery(
            UserId: CurrentUserId,
            IsAdminRequest: IsAdmin,
            StoreId: scoped ? GetCurrentStoreId() : null,
            StoreScoped: scoped
        );
        
        return Ok(await bus.Send(query));
    }

    bool IsSuperAdminUser => CurrentUserRole.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Máy thuộc cửa hàng khác (người gọi không phải Super Admin). Mọi thao tác theo mã máy phải chặn —
    /// trước đây chủ cửa hàng (IsAdmin) xóa / sửa / bật tắt / xem được máy của cửa hàng khác.
    /// Máy chưa gán cửa hàng (chờ nhận) không chặn ở đây.
    /// </summary>
    async Task<bool> DeviceOfOtherStoreAsync(Guid id)
    {
        if (IsSuperAdminUser) return false;
        var device = await deviceRepository.GetByIdAsync(id);
        return device?.StoreId is Guid sid && sid != GetCurrentStoreId();
    }

    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<DeviceDto>>> GetDeviceById(Guid id)
    {
        if (await DeviceOfOtherStoreAsync(id))
            return Ok(AppResponse<DeviceDto>.Error("Không tìm thấy thiết bị"));
        var query = new GetDeviceByIdQuery(id);
        return Ok(await bus.Send(query));
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<DeviceDto>>> AddDevice([FromBody] AddDeviceRequest request)
    {
        try
        {
            Console.WriteLine($"[AddDevice] SN={request.SerialNumber}, Name={request.DeviceName}, UserId={CurrentUserId}, StoreId={GetCurrentStoreId()}");
            var cmd = request.Adapt<AddDeviceCommand>();
            cmd.ManagerId = CurrentUserId;
            cmd.StoreId = GetCurrentStoreId();
            
            var result = await bus.Send(cmd);
            Console.WriteLine($"[AddDevice] Success={result.IsSuccess}, Message={result.Message}");
            return Ok(result);
        }
        catch (Exception ex)
        {
            Console.WriteLine($"[AddDevice] ERROR: {ex.Message}");
            Console.WriteLine($"[AddDevice] Stack: {ex.StackTrace}");
            if (ex.InnerException != null)
                Console.WriteLine($"[AddDevice] Inner: {ex.InnerException.Message}");
            return Ok(AppResponse<DeviceDto>.Error($"Lỗi thêm thiết bị: {ex.Message}"));
        }
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<Guid>>> DeleteDevice(Guid id)
    {
        // Máy phải thuộc cửa hàng đang đăng nhập (chỉ Super Admin xóa được máy cửa hàng khác).
        if (!IsSuperAdminUser)
        {
            var device = await deviceRepository.GetByIdAsync(id);
            if (device == null)
                return Ok(AppResponse<Guid>.Error("Không tìm thấy thiết bị"));
            if (device.StoreId != GetCurrentStoreId())
                return Ok(AppResponse<Guid>.Error("Bạn không có quyền xóa thiết bị này"));
        }

        var cmd = new DeleteDeviceCommand(id);
        return Ok(await bus.Send(cmd));
    }

    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [HttpPut("{id}/toggle-active")]
    [RequireModulePermission("Device", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<DeviceDto>>> ActiveDevice(Guid id)
    {
        if (await DeviceOfOtherStoreAsync(id))
            return Ok(AppResponse<DeviceDto>.Error("Bạn không có quyền với thiết bị này"));
        var cmd = new ToggleActiveCommand(id);
        return Ok(await bus.Send(cmd));
    }
    
    [HttpGet("{deviceId}/device-info")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<DeviceInfoDto>>> GetDeviceInfo(Guid deviceId)
    {
        if (await DeviceOfOtherStoreAsync(deviceId))
            return Ok(AppResponse<DeviceInfoDto>.Error("Không tìm thấy thiết bị"));
        var query = new GetDeviceInfoQuery(deviceId);
        return Ok(await bus.Send(query));
    }

    /// <summary>ADMS capability / engine profile (QUERY, ENROLL_FP, stamp sync).</summary>
    [HttpGet("{deviceId}/capability")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<DeviceCapabilityDto>>> GetDeviceCapability(Guid deviceId)
    {
        if (await DeviceOfOtherStoreAsync(deviceId))
            return Ok(AppResponse<DeviceCapabilityDto>.Error("Không tìm thấy thiết bị"));
        var dto = await capabilityService.GetCapabilityDtoAsync(deviceId);
        return Ok(AppResponse<DeviceCapabilityDto>.Success(dto));
    }

    /// <summary>
    /// Refresh trạng thái online/offline của thiết bị dựa trên LastOnline thực tế
    /// </summary>
    [HttpGet("{deviceId}/refresh-status")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> RefreshDeviceStatus(Guid deviceId)
    {
        var device = await deviceRepository.GetByIdAsync(deviceId);
        if (device == null || (!IsSuperAdminUser && device.StoreId is Guid sid && sid != GetCurrentStoreId()))
            return NotFound(AppResponse<object>.Fail("Thiết bị không tồn tại"));

        var isOnline = DeviceConnectivity.IsOnline(device.LastOnline);
        
        // Update DeviceStatus in DB if inconsistent
        var expectedStatus = isOnline ? "Online" : "Offline";
        if (device.DeviceStatus != expectedStatus)
        {
            device.DeviceStatus = expectedStatus;
            device.UpdatedAt = DateTime.UtcNow;
            await deviceRepository.UpdateAsync(device);
        }

        return Ok(AppResponse<object>.Success(new
        {
            device.Id,
            device.SerialNumber,
            device.DeviceName,
            IsOnline = isOnline,
            DeviceStatus = expectedStatus,
            device.LastOnline,
        }));
    }
    
    /// <summary>
    /// Lấy danh sách thiết bị đang chờ duyệt (Pending)
    /// </summary>
    [HttpGet("pending")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<IEnumerable<DeviceDto>>>> GetPendingDevices()
    {
        var devices = await deviceService.GetPendingDevicesAsync();
        
        // Ngoài Super Admin: chỉ máy chờ chưa gán cửa hàng hoặc thuộc cửa hàng mình (trước đây chủ cửa hàng thấy cả cửa hàng khác).
        if (!IsSuperAdminUser)
        {
            var storeId = GetCurrentStoreId();
            devices = devices.Where(d => !d.StoreId.HasValue || d.StoreId == storeId);
        }
        
        var deviceDtos = devices.Adapt<IEnumerable<DeviceDto>>();
        return Ok(AppResponse<IEnumerable<DeviceDto>>.Success(deviceDtos));
    }
    
    /// <summary>
    /// Lấy danh sách thiết bị đang kết nối (online trong 5 phút gần đây)
    /// </summary>
    [HttpGet("connected")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<IEnumerable<DeviceDto>>>> GetConnectedDevices()
    {
        var devices = await deviceService.GetConnectedDevicesAsync();
        
        // Ngoài Super Admin: chỉ máy của cửa hàng mình.
        if (!IsSuperAdminUser)
        {
            var storeId = GetCurrentStoreId();
            devices = devices.Where(d => d.StoreId == storeId);
        }
        
        var deviceDtos = devices.Adapt<IEnumerable<DeviceDto>>();
        return Ok(AppResponse<IEnumerable<DeviceDto>>.Success(deviceDtos));
    }
    
    /// <summary>
    /// Duyệt thiết bị - chuyển từ Pending sang Active (Admin only)
    /// </summary>
    [HttpPost("{id}/approve")]
    [Authorize(Policy = PolicyNames.AdminOnly)]
    [RequireModulePermission("Device", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<DeviceDto>>> ApproveDevice(Guid id, [FromBody] ApproveDeviceRequest request)
    {
        if (await DeviceOfOtherStoreAsync(id))
            return Ok(AppResponse<DeviceDto>.Error("Không tìm thấy thiết bị"));
        var device = await deviceService.ApproveDeviceAsync(id, request.DeviceName, request.Description, request.Location);
        if (device == null)
        {
            return Ok(AppResponse<DeviceDto>.Error("Không tìm thấy thiết bị"));
        }
        
        var deviceDto = device.Adapt<DeviceDto>();
        return Ok(AppResponse<DeviceDto>.Success(deviceDto));
    }
    
    /// <summary>
    /// Từ chối thiết bị - xóa khỏi danh sách (Admin only)
    /// </summary>
    [HttpDelete("{id}/reject")]
    [Authorize(Policy = PolicyNames.AdminOnly)]
    [RequireModulePermission("Device", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> RejectDevice(Guid id)
    {
        if (await DeviceOfOtherStoreAsync(id))
            return Ok(AppResponse<bool>.Error("Không tìm thấy thiết bị"));
        var result = await deviceService.RejectDeviceAsync(id);
        if (!result)
        {
            return Ok(AppResponse<bool>.Error("Không tìm thấy thiết bị"));
        }
        
        return Ok(AppResponse<bool>.Success(true));
    }
    
    // ==================== USER CLAIM DEVICE APIs ====================
    
    /// <summary>
    /// Lấy danh sách thiết bị đã claim của user hiện tại
    /// </summary>
    [HttpGet("my-devices")]
    [Authorize]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<IEnumerable<DeviceDto>>>> GetMyDevices()
    {
        var devices = await deviceService.GetDevicesByOwnerAsync(CurrentUserId);
        var deviceDtos = devices.Adapt<IEnumerable<DeviceDto>>();
        return Ok(AppResponse<IEnumerable<DeviceDto>>.Success(deviceDtos));
    }
    
    /// <summary>
    /// User claim thiết bị bằng Serial Number
    /// Nếu thiết bị đã kết nối với server và chưa được claim, sẽ gán cho user
    /// </summary>
    [HttpPost("claim")]
    [Authorize]
    [RequireModulePermission("Device", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<DeviceDto>>> ClaimDevice([FromBody] ClaimDeviceRequest request)
    {
        var result = await deviceService.ClaimDeviceAsync(
            CurrentUserId, 
            request.SerialNumber, 
            request.DeviceName, 
            request.Description, 
            request.Location,
            GetCurrentStoreId());
        
        if (!result.IsSuccess)
        {
            return Ok(AppResponse<DeviceDto>.Error(result.Message));
        }
        
        var deviceDto = result.Data!.Adapt<DeviceDto>();
        return Ok(AppResponse<DeviceDto>.Success(deviceDto));
    }
    
    /// <summary>
    /// Kiểm tra Serial Number có tồn tại và available không
    /// </summary>
    [HttpGet("check-serial/{serialNumber}")]
    [Authorize]
    public async Task<ActionResult<AppResponse<DeviceAvailabilityDto>>> CheckSerialNumber(string serialNumber)
    {
        var device = await deviceService.GetDeviceBySerialNumberAsync(serialNumber);
        
        var availability = new DeviceAvailabilityDto
        {
            SerialNumber = serialNumber,
            Exists = device != null,
            IsAvailable = device != null && !device.IsClaimed,
            IsClaimed = device?.IsClaimed ?? false,
            LastOnline = device?.LastOnline,
            Message = device == null 
                ? "Thiết bị chưa kết nối với server" 
                : device.IsClaimed 
                    ? "Thiết bị đã được đăng ký bởi tài khoản khác" 
                    : "Thiết bị sẵn sàng để đăng ký"
        };
        
        return Ok(AppResponse<DeviceAvailabilityDto>.Success(availability));
    }
    
    /// <summary>
    /// User unclaim thiết bị - trả lại thiết bị về trạng thái available
    /// </summary>
    [HttpPost("{id}/unclaim")]
    [Authorize]
    [RequireModulePermission("Device", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<bool>>> UnclaimDevice(Guid id)
    {
        var result = await deviceService.UnclaimDeviceAsync(id, CurrentUserId);
        if (!result.IsSuccess)
        {
            return Ok(AppResponse<bool>.Error(result.Message));
        }
        
        return Ok(AppResponse<bool>.Success(true));
    }
    
    /// <summary>
    /// Cập nhật thông tin thiết bị (tên, vị trí, mô tả)
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<DeviceDto>>> UpdateDevice(Guid id, [FromBody] UpdateDeviceRequest request)
    {
        var device = await deviceRepository.GetByIdAsync(id);
        if (device == null)
        {
            return Ok(AppResponse<DeviceDto>.Error("Không tìm thấy thiết bị"));
        }

        // Máy phải thuộc cửa hàng đang đăng nhập (chỉ Super Admin sửa được máy cửa hàng khác).
        if (!IsSuperAdminUser && device.StoreId != GetCurrentStoreId())
        {
            return Ok(AppResponse<DeviceDto>.Error("Bạn không có quyền cập nhật thiết bị này"));
        }
        
        if (!string.IsNullOrWhiteSpace(request.DeviceName))
            device.DeviceName = request.DeviceName;
        if (request.Location != null)
            device.Location = request.Location;
        if (request.Description != null)
            device.Description = request.Description;

        // Múi giờ: máy gửi giờ chấm theo đồng hồ của chính nó, mà server lại đặt giờ cho máy
        // lúc bắt tay — đặt sai múi là lệch công cả cửa hàng, nên chặn giá trị vô lý ngay ở đây.
        if (request.ResetTimeZone)
        {
            device.TimeZoneMinutes = null;
        }
        else if (request.TimeZoneMinutes.HasValue)
        {
            if (!DeviceTimeZone.IsValid(request.TimeZoneMinutes.Value))
            {
                return Ok(AppResponse<DeviceDto>.Error(
                    "Múi giờ không hợp lệ: phải trong khoảng UTC-12:00 … UTC+14:00 và theo bước 15 phút"));
            }

            device.TimeZoneMinutes = request.TimeZoneMinutes.Value;
        }

        device.UpdatedAt = DateTime.UtcNow;
        await deviceRepository.UpdateAsync(device);
        
        var deviceDto = device.Adapt<DeviceDto>();
        return Ok(AppResponse<DeviceDto>.Success(deviceDto));
    }

    // ---- Máy chấm công Hikvision (đẩy sự kiện ISAPI, không dùng /iclock) ----

    /// <summary>
    /// Khai máy Hikvision và cấp URL để cấu hình vào máy (HTTP listening).
    /// </summary>
    [HttpPost("hikvision")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<HikDeviceConnectionDto>>> AddHikDevice(
        [FromBody] AddHikDeviceRequest request)
    {
        var result = await bus.Send(new AddHikDeviceCommand
        {
            DeviceName = request.DeviceName,
            SerialNumber = request.SerialNumber,
            Location = request.Location,
            Description = request.Description,
            ManagerId = CurrentUserId,
            StoreId = GetCurrentStoreId()
        });

        if (result.IsSuccess && result.Data is not null)
            result.Data.EventUrl = AbsoluteUrl(result.Data.EventPath);

        return Ok(result);
    }

    /// <summary>
    /// Xem lại URL đẩy sự kiện của một máy Hikvision (chỉ người quản lý của hàng đó).
    /// </summary>
    [HttpGet("{id}/hik-connection")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<HikDeviceConnectionDto>>> GetHikConnection(Guid id)
    {
        var device = await LoadHikDeviceAsync(id);
        if (device is null)
            return Ok(AppResponse<HikDeviceConnectionDto>.Error("Không tìm thấy máy Hikvision này"));

        return Ok(AppResponse<HikDeviceConnectionDto>.Success(ToHikConnectionDto(device)));
    }

    /// <summary>
    /// Đổi token: URL cũ hết hiệu lực ngay, phải cấu hình lại trên máy.
    /// Dùng khi token bị lọ hoặc người lạ gửi dự liệu vào.
    /// </summary>
    [HttpPost("{id}/hik-connection/rotate")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Device", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<HikDeviceConnectionDto>>> RotateHikToken(Guid id)
    {
        var device = await LoadHikDeviceAsync(id);
        if (device is null)
            return Ok(AppResponse<HikDeviceConnectionDto>.Error("Không tìm thấy máy Hikvision này"));

        device.EventToken = HikEventToken.New();
        device.UpdatedAt = DateTime.UtcNow;
        await deviceRepository.UpdateAsync(device);

        return Ok(AppResponse<HikDeviceConnectionDto>.Success(ToHikConnectionDto(device)));
    }

    /// <summary>Máy Hikvision thuộc cửa hàng đang đăng nhập (Super Admin xem được mọi cửa hàng).</summary>
    private async Task<Device?> LoadHikDeviceAsync(Guid id)
    {
        var device = await deviceRepository.GetByIdAsync(id);
        if (device is null || device.Brand != DeviceBrand.Hikvision)
            return null;
        if (!IsSuperAdminUser && device.StoreId != GetCurrentStoreId())
            return null;
        return device;
    }

    private HikDeviceConnectionDto ToHikConnectionDto(Device device)
    {
        var token = device.EventToken ?? string.Empty;
        return new HikDeviceConnectionDto
        {
            Id = device.Id,
            SerialNumber = device.SerialNumber,
            DeviceName = device.DeviceName,
            EventToken = token,
            EventPath = HikEventToken.PathFor(token),
            EventUrl = AbsoluteUrl(HikEventToken.PathFor(token)),
            LinkedToStore = device.StoreId.HasValue,
            LastOnline = device.LastOnline
        };
    }

    /// <summary>Dựng URL đầy đủ theo tên miền đang gọi — API không tự biết tên miền công khai của mình.</summary>
    private string AbsoluteUrl(string path) => $"{Request.Scheme}://{Request.Host}{path}";
}

/// <summary>
/// Request model cho việc duyệt thiết bị (Admin)
/// </summary>
public class ApproveDeviceRequest
{
    public string DeviceName { get; set; } = string.Empty;
    public string? Description { get; set; }
    public string? Location { get; set; }
}

/// <summary>
/// Request model cho user claim thiết bị
/// </summary>
public class ClaimDeviceRequest
{
    public string SerialNumber { get; set; } = string.Empty;
    public string DeviceName { get; set; } = string.Empty;
    public string? Description { get; set; }
    public string? Location { get; set; }
}

/// <summary>
/// DTO kiểm tra tình trạng thiết bị
/// </summary>
public class DeviceAvailabilityDto
{
    public string SerialNumber { get; set; } = string.Empty;
    public bool Exists { get; set; }
    public bool IsAvailable { get; set; }
    public bool IsClaimed { get; set; }
    public DateTime? LastOnline { get; set; }
    public string Message { get; set; } = string.Empty;
}

/// <summary>
/// Request model cho việc cập nhật thông tin thiết bị
/// </summary>
public class UpdateDeviceRequest
{
    public string? DeviceName { get; set; }
    public string? Description { get; set; }
    public string? Location { get; set; }

    /// <summary>
    /// Múi giờ nơi đặt máy, phút lệch so với UTC (Việt Nam = 420). Bỏ trống = không đổi.
    /// Gửi <c>ResetTimeZone = true</c> để quay về mặc định Việt Nam.
    /// </summary>
    public int? TimeZoneMinutes { get; set; }

    /// <summary>Đưa máy về múi giờ mặc định (Việt Nam), xóa giá trị riêng đã đặt.</summary>
    public bool ResetTimeZone { get; set; }
}

