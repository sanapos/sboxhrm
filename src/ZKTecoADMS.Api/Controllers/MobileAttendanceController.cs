using ZKTecoADMS.Application.Helpers;
using Microsoft.AspNetCore.Authorization;


using Microsoft.AspNetCore.Mvc;


using Microsoft.AspNetCore.RateLimiting;


using Microsoft.EntityFrameworkCore;


using Microsoft.Extensions.Caching.Memory;


using System.Text.Json;


using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;


using ZKTecoADMS.Application.Constants;


using ZKTecoADMS.Application.Interfaces;


using ZKTecoADMS.Application.Models;


using ZKTecoADMS.Domain.Entities;


using ZKTecoADMS.Domain.Enums;


using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Infrastructure.Helpers;


using ZKTecoADMS.Api.Services;





namespace ZKTecoADMS.Api.Controllers;





[ApiController]


[Route("api/mobile-attendance")]


[EnableRateLimiting("device")]


public partial class MobileAttendanceController : AuthenticatedControllerBase


{


    private readonly IFileStorageService _fileStorageService;


    private readonly ZKTecoDbContext _dbContext;


    private readonly ILogger<MobileAttendanceController> _logger;


    private readonly IMemoryCache _cache;


    private readonly FaceComparisonService _faceComparisonService;


    private readonly OnnxFaceEmbeddingService _onnxFaceEmbedding;
    private readonly FaceAntiSpoofService _faceAntiSpoof;


    private readonly IAttendanceNotificationService _attendanceNotificationService;

    private readonly IAttendanceService _attendanceService;

    private readonly ISystemNotificationService _systemNotificationService;





    // Normalize BSSID to hex-only lowercase string for comparison


    // Handles: "AA:BB:CC:DD:EE:FF", "aa-bb-cc-dd-ee-ff", "aabbccddeeff", " AA:BB:CC:DD:EE:FF "


    private static string NormalizeBssidHex(string bssid) =>


        new string(bssid.Where(c => char.IsAsciiHexDigit(c)).ToArray()).ToLowerInvariant();


    private static string NormalizeSsid(string? ssid) =>


        string.IsNullOrWhiteSpace(ssid) ? "" : ssid.Trim().Trim('"').ToLowerInvariant();


    /// <summary>Location may store one or several BSSIDs (comma/semicolon/newline separated) for mesh WiFi.</summary>


    private static bool BssidMatchesLocation(string? locationWifiBssid, string normalizedDeviceBssid)


    {


        if (string.IsNullOrWhiteSpace(locationWifiBssid) || string.IsNullOrEmpty(normalizedDeviceBssid))


            return false;
        // Android trả 02:00:00:00:00:00 khi app thiếu quyền vị trí; 0000… / ffff… cũng không phải MAC thật.
        if (normalizedDeviceBssid is "020000000000" or "000000000000" or "ffffffffffff" || normalizedDeviceBssid.Length != 12)
            return false;


        foreach (var part in locationWifiBssid.Split(new[] { ',', ';', '\n', '\r' }, StringSplitOptions.RemoveEmptyEntries))


        {


            var locBssid = NormalizeBssidHex(part.Trim());


            if (!string.IsNullOrEmpty(locBssid) && locBssid == normalizedDeviceBssid)


                return true;


        }


        return false;


    }


    private static bool SsidMatchesLocation(string? locationWifiSsid, string normalizedDeviceSsid)


    {


        if (string.IsNullOrWhiteSpace(locationWifiSsid) || string.IsNullOrEmpty(normalizedDeviceSsid))


            return false;


        // Không xác thực theo TÊN mạng: app gửi tên gì cũng được, ai cũng phát được WiFi trùng tên → chấm công
        // từ nhà vẫn «đã xác thực WiFi». Chỉ chấp nhận MAC điểm phát (BSSID) hoặc IP công khai của cửa hàng.
        return false;


    }
    // Legacy compatibility: old stores may still have MaxPunchesPerDay = 4 in DB.
    // Treat that legacy value as the new default. A value of 0 or negative now
    // means "unlimited" (no per-day cap) so stores with shift-based rotation
    // (e.g. restaurants, factories with multiple breaks) aren't blocked.
    private static int ResolveMaxPunchesPerDay(int? configured)
    {
        const int defaultMaxPunches = 20;
        const int legacyMaxPunches = 4;
        const int unlimited = int.MaxValue;

        if (!configured.HasValue) return defaultMaxPunches;
        if (configured.Value <= 0) return unlimited;
        if (configured.Value == legacyMaxPunches) return defaultMaxPunches;

        return configured.Value;
    }





    public MobileAttendanceController(


        IFileStorageService fileStorageService,


        ZKTecoDbContext dbContext,


        ILogger<MobileAttendanceController> logger,


        IMemoryCache cache,


        FaceComparisonService faceComparisonService,


        IAttendanceNotificationService attendanceNotificationService,

        IAttendanceService attendanceService,

        ISystemNotificationService systemNotificationService,


        OnnxFaceEmbeddingService onnxFaceEmbedding,
        FaceAntiSpoofService faceAntiSpoof)


    {


        _fileStorageService = fileStorageService;


        _dbContext = dbContext;


        _logger = logger;


        _cache = cache;


        _faceComparisonService = faceComparisonService;
        _faceAntiSpoof = faceAntiSpoof;


        _attendanceNotificationService = attendanceNotificationService;

        _attendanceService = attendanceService;

        _systemNotificationService = systemNotificationService;


        _onnxFaceEmbedding = onnxFaceEmbedding;


    }





    private async Task<string> GetStoreFolderAsync(string subfolder)


    {


        var storeId = CurrentStoreId;


        if (storeId.HasValue)


        {


            var storeCode = await _dbContext.Stores


                .Where(s => s.Id == storeId.Value)


                .Select(s => s.Code)


                .FirstOrDefaultAsync();


            if (!string.IsNullOrEmpty(storeCode))


                return $"stores/{storeCode}/{subfolder}";


        }


        return subfolder;


    }





    // ==================== SETTINGS ====================





    [HttpGet("settings")]


    [Authorize]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.View)]
    public async Task<ActionResult> GetSettings()


    {


        var storeId = RequiredStoreId;


        var settings = await _dbContext.MobileAttendanceSettings


            .AsNoTracking()


            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);





        if (settings == null)


        {


            return Ok(AppResponse<object>.Success(new


            {


                enableFaceId = true,


                enableGps = true,


                enableWifi = false,


                verificationMode = "all",


                enableLivenessDetection = true,


                gpsRadiusMeters = 100,


                minFaceMatchScore = 55.0,


                autoApproveInRange = true,


                allowManualApproval = true,


                maxPhotosPerRegistration = 5,


                maxPunchesPerDay = 10,


                requirePhotoProof = false,


                minPunchIntervalMinutes = 5,
                autoApproveNewDevices = false,


            }));


        }





        return Ok(AppResponse<object>.Success(new


        {


            enableFaceId = settings.EnableFaceId,


            enableGps = settings.EnableGps,


            enableWifi = settings.EnableWifi,


            verificationMode = settings.VerificationMode ?? "all",


            enableLivenessDetection = settings.EnableLivenessDetection,


            gpsRadiusMeters = settings.GpsRadiusMeters,


            minFaceMatchScore = settings.MinFaceMatchScore,


            autoApproveInRange = settings.AutoApproveInRange,


            allowManualApproval = settings.AllowManualApproval,


            maxPhotosPerRegistration = settings.MaxPhotosPerRegistration,


            maxPunchesPerDay = ResolveMaxPunchesPerDay(settings.MaxPunchesPerDay),


            requirePhotoProof = settings.RequirePhotoProof,


            minPunchIntervalMinutes = settings.MinPunchIntervalMinutes,
            autoApproveNewDevices = settings.AutoApproveNewDevices,


        }));


    }





    /// <summary>


    /// Employee-accessible endpoint to get mobile attendance verification requirements.


    /// </summary>


    [HttpGet("my-settings")]


    [Authorize]


    public async Task<ActionResult> GetMySettings()


    {


        var storeId = RequiredStoreId;


        var settings = await _cache.GetOrCreateAsync($"mobile_settings_{storeId}", async entry =>


        {


            entry.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(5);


            entry.Size = 1;


            return await _dbContext.MobileAttendanceSettings


                .AsNoTracking()


                .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);


        });





        return Ok(AppResponse<object>.Success(new


        {


            enableFaceId = settings?.EnableFaceId ?? true,


            enableGps = settings?.EnableGps ?? true,


            enableWifi = settings?.EnableWifi ?? false,


            verificationMode = settings?.VerificationMode ?? "all",


            minFaceMatchScore = settings?.MinFaceMatchScore ?? 55.0,


            autoApproveInRange = settings?.AutoApproveInRange ?? true,


            gpsRadiusMeters = settings?.GpsRadiusMeters ?? 100,


            requirePhotoProof = settings?.RequirePhotoProof ?? false,


            requireLivenessDetection = settings?.EnableLivenessDetection ?? true,


            minPunchIntervalMinutes = settings?.MinPunchIntervalMinutes ?? 5,


        }));


    }





    [HttpPut("settings")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.Edit)]
    public async Task<ActionResult> UpdateSettings([FromBody] UpdateMobileSettingsRequest request)


    {


        var storeId = RequiredStoreId;


        var settings = await _dbContext.MobileAttendanceSettings


            .AsTracking()


            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);





        if (settings == null)


        {


            settings = new MobileAttendanceSetting


            {


                Id = Guid.NewGuid(),


                StoreId = storeId,


                IsActive = true,


                CreatedBy = CurrentUserEmail,


            };


            _dbContext.MobileAttendanceSettings.Add(settings);


        }





        if (request.EnableFaceId.HasValue) settings.EnableFaceId = request.EnableFaceId.Value;


        if (request.EnableGps.HasValue) settings.EnableGps = request.EnableGps.Value;


        if (request.EnableWifi.HasValue) settings.EnableWifi = request.EnableWifi.Value;


        if (!string.IsNullOrEmpty(request.VerificationMode))
        {
            var mode = request.VerificationMode.Trim().ToLowerInvariant();
            if (mode is not ("all" or "any"))
                return BadRequest(AppResponse<object>.Fail("Chế độ xác thực chỉ nhận \"all\" hoặc \"any\""));
            settings.VerificationMode = mode;
        }


        if (request.EnableLivenessDetection.HasValue) settings.EnableLivenessDetection = request.EnableLivenessDetection.Value;


        if (request.GpsRadiusMeters.HasValue) settings.GpsRadiusMeters = (int)request.GpsRadiusMeters.Value;


        if (request.MinFaceMatchScore.HasValue) settings.MinFaceMatchScore = request.MinFaceMatchScore.Value;


        if (request.AutoApproveInRange.HasValue) settings.AutoApproveInRange = request.AutoApproveInRange.Value;


        if (request.AllowManualApproval.HasValue) settings.AllowManualApproval = request.AllowManualApproval.Value;


        if (request.MaxPunchesPerDay.HasValue) settings.MaxPunchesPerDay = ResolveMaxPunchesPerDay(request.MaxPunchesPerDay.Value);


        if (request.RequirePhotoProof.HasValue) settings.RequirePhotoProof = request.RequirePhotoProof.Value;


        if (request.MaxPhotosPerRegistration.HasValue) settings.MaxPhotosPerRegistration = request.MaxPhotosPerRegistration.Value;


        if (request.MinPunchIntervalMinutes.HasValue) settings.MinPunchIntervalMinutes = request.MinPunchIntervalMinutes.Value;
        if (request.AutoApproveNewDevices.HasValue) settings.AutoApproveNewDevices = request.AutoApproveNewDevices.Value;





        settings.UpdatedAt = DateTime.UtcNow;


        settings.UpdatedBy = CurrentUserEmail;


        await _dbContext.SaveChangesAsync();


        _cache.Remove($"mobile_settings_{storeId}");





        _logger.LogInformation("Mobile attendance settings updated for store {StoreId}", storeId);


        return Ok(AppResponse<object>.Success(new { updated = true }));


    }





    // ==================== WORK LOCATIONS ====================





    [HttpGet("locations")]


    [Authorize]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.View)]
    public async Task<ActionResult> GetLocations()


    {


        var storeId = RequiredStoreId;


        var locations = await _dbContext.MobileWorkLocations


            .AsNoTracking()


            .Where(l => l.StoreId == storeId && l.Deleted == null)


            .OrderByDescending(l => l.CreatedAt)


            .Select(l => new


            {


                id = l.Id.ToString(),


                name = l.Name,


                address = l.Address,


                latitude = l.Latitude,


                longitude = l.Longitude,


                radius = l.Radius,


                isActive = l.IsActive,


                autoApproveInRange = l.AutoApproveInRange,


                wifiSsid = l.WifiSsid,


                wifiBssid = l.WifiBssid,


                allowedIpRange = l.AllowedIpRange,


                createdAt = l.CreatedAt,


                updatedAt = l.UpdatedAt,


            })


            .ToListAsync();





        return Ok(AppResponse<object>.Success(locations));


    }





    [HttpPost("locations")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.Create)]
    public async Task<ActionResult> AddLocation([FromBody] WorkLocationRequest request)


    {


        if (string.IsNullOrWhiteSpace(request.Name))


            return BadRequest(AppResponse<object>.Fail("Tên vị trí không được để trống"));





        var storeId = RequiredStoreId;


        var location = new MobileWorkLocation


        {


            Id = Guid.NewGuid(),


            StoreId = storeId,


            Name = request.Name,


            Address = request.Address ?? string.Empty,


            Latitude = request.Latitude,


            Longitude = request.Longitude,


            Radius = (int)(request.Radius > 0 ? request.Radius : 100),


            AutoApproveInRange = request.AutoApproveInRange,


            WifiSsid = request.WifiSsid,


            WifiBssid = request.WifiBssid,


            AllowedIpRange = request.AllowedIpRange,


            IsActive = true,


            CreatedBy = CurrentUserEmail,


        };





        _dbContext.MobileWorkLocations.Add(location);


        await _dbContext.SaveChangesAsync();


        _cache.Remove($"work_locations_{storeId}");


        _cache.Remove($"wifi_locations_{storeId}");





        _logger.LogInformation("Work location {Name} added for store {StoreId}", request.Name, storeId);


        return Ok(AppResponse<object>.Success(new


        {


            id = location.Id.ToString(),


            name = location.Name,


            address = location.Address,


            latitude = location.Latitude,


            longitude = location.Longitude,


            radius = location.Radius,


            isActive = location.IsActive,


            autoApproveInRange = location.AutoApproveInRange,


            wifiSsid = location.WifiSsid,


            wifiBssid = location.WifiBssid,


            allowedIpRange = location.AllowedIpRange,


            createdAt = location.CreatedAt,


        }));


    }





    [HttpPut("locations/{id}")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.Edit)]
    public async Task<ActionResult> UpdateLocation(Guid id, [FromBody] WorkLocationRequest request)


    {


        var storeId = RequiredStoreId;


        var location = await _dbContext.MobileWorkLocations


            .AsTracking()


            .FirstOrDefaultAsync(l => l.Id == id && l.StoreId == storeId && l.Deleted == null);





        if (location == null)


            return NotFound(AppResponse<object>.Fail("Không tìm thấy vị trí"));





        if (!string.IsNullOrWhiteSpace(request.Name)) location.Name = request.Name;


        if (request.Address != null) location.Address = request.Address;


        location.Latitude = request.Latitude;


        location.Longitude = request.Longitude;


        if (request.Radius > 0) location.Radius = (int)request.Radius;


        location.AutoApproveInRange = request.AutoApproveInRange;


        location.WifiSsid = request.WifiSsid;


        location.WifiBssid = request.WifiBssid;


        location.AllowedIpRange = request.AllowedIpRange;


        location.UpdatedAt = DateTime.UtcNow;


        location.UpdatedBy = CurrentUserEmail;





        await _dbContext.SaveChangesAsync();


        _cache.Remove($"work_locations_{storeId}");


        _cache.Remove($"wifi_locations_{storeId}");





        _logger.LogInformation("Work location {Id} updated", id);


        return Ok(AppResponse<object>.Success(new


        {


            id = location.Id.ToString(),


            name = location.Name,


            address = location.Address,


            latitude = location.Latitude,


            longitude = location.Longitude,


            radius = location.Radius,


            isActive = location.IsActive,


            autoApproveInRange = location.AutoApproveInRange,


            wifiSsid = location.WifiSsid,


            wifiBssid = location.WifiBssid,


            allowedIpRange = location.AllowedIpRange,


            createdAt = location.CreatedAt,


            updatedAt = location.UpdatedAt,


        }));


    }





    [HttpDelete("locations/{id}")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.Delete)]
    public async Task<ActionResult> DeleteLocation(Guid id)


    {


        var storeId = RequiredStoreId;


        var location = await _dbContext.MobileWorkLocations


            .AsTracking()


            .FirstOrDefaultAsync(l => l.Id == id && l.StoreId == storeId && l.Deleted == null);





        if (location == null)


            return NotFound(AppResponse<object>.Fail("Không tìm thấy vị trí"));





        location.Deleted = DateTime.UtcNow;


        location.DeletedBy = CurrentUserEmail;


        await _dbContext.SaveChangesAsync();


        _cache.Remove($"work_locations_{storeId}");


        _cache.Remove($"wifi_locations_{storeId}");





        _logger.LogInformation("Work location {Id} deleted", id);


        return Ok(AppResponse<object>.Success(new { deleted = true }));


    }





    // ==================== FACE REGISTRATIONS ====================





    [HttpGet("face-registrations")]


    // Danh sách ảnh sinh trắc học cả store — chỉ quản lý (NV nào cũng có quyền xem MobileAttendance).
    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.View)]
    public async Task<ActionResult> GetFaceRegistrations()
    {
        var storeId = RequiredStoreId;

        var registrations = await _dbContext.MobileFaceRegistrations
            .AsNoTracking()
            .Where(f => f.StoreId == storeId && f.Deleted == null)
            .OrderByDescending(f => f.RegisteredAt)
            .ToListAsync();

        var employees = await _dbContext.Employees
            .AsNoTracking()
            .Where(e => e.StoreId == storeId)
            .Select(e => new
            {
                e.Id,
                e.ApplicationUserId,
                e.EmployeeCode,
                e.FirstName,
                e.LastName,
                DepartmentName = e.Department
            })
            .ToListAsync();

        string ResolveEmployeeName(string odooId, string stored)
        {
            if (!string.IsNullOrWhiteSpace(stored)) return stored.Trim();
            if (Guid.TryParse(odooId, out var gid))
            {
                var byId = employees.FirstOrDefault(e => e.Id == gid);
                if (byId != null) return $"{byId.LastName} {byId.FirstName}".Trim();
                var byUser = employees.FirstOrDefault(e => e.ApplicationUserId == gid);
                if (byUser != null) return $"{byUser.LastName} {byUser.FirstName}".Trim();
            }
            var byCode = employees.FirstOrDefault(e => e.EmployeeCode == odooId);
            if (byCode != null) return $"{byCode.LastName} {byCode.FirstName}".Trim();
            return string.IsNullOrWhiteSpace(odooId) ? "(Chưa có tên)" : odooId;
        }

        (string? code, string? dept) ResolveEmployeeMeta(string odooId, string? storedCode, string? storedDept)
        {
            if (Guid.TryParse(odooId, out var gid))
            {
                var emp = employees.FirstOrDefault(e => e.Id == gid)
                          ?? employees.FirstOrDefault(e => e.ApplicationUserId == gid);
                if (emp != null)
                    return (
                        string.IsNullOrWhiteSpace(storedCode) ? emp.EmployeeCode : storedCode,
                        string.IsNullOrWhiteSpace(storedDept) ? emp.DepartmentName : storedDept);
            }
            var byCode = employees.FirstOrDefault(e => e.EmployeeCode == odooId);
            if (byCode != null)
                return (
                    string.IsNullOrWhiteSpace(storedCode) ? byCode.EmployeeCode : storedCode,
                    string.IsNullOrWhiteSpace(storedDept) ? byCode.DepartmentName : storedDept);
            return (storedCode, storedDept);
        }

        var result = registrations.Select(f =>
        {
            var images = (JsonSerializer.Deserialize<List<string>>(f.FaceImagesJson ?? "[]") ?? new List<string>())
                .Select(NormalizeImagePath).ToList();
            var (code, dept) = ResolveEmployeeMeta(f.OdooEmployeeId, f.EmployeeCode, f.Department);
            return new
            {
                id = f.Id.ToString(),
                odooEmployeeId = f.OdooEmployeeId,
                employeeName = ResolveEmployeeName(f.OdooEmployeeId, f.EmployeeName),
                employeeCode = code,
                department = dept,
                faceImages = images,
                faceImageCount = images.Count,
                isVerified = f.IsVerified,
                registeredAt = f.RegisteredAt,
                lastVerifiedAt = f.LastVerifiedAt,
            };
        }).ToList();

        return Ok(AppResponse<object>.Success(result));
    }





    [HttpPost("face-registrations")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequestSizeLimit(20_000_000)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.Create)]
    public async Task<IActionResult> RegisterFace([FromBody] FaceRegistrationRequest request)


    {


        if (string.IsNullOrWhiteSpace(request.EmployeeId) || string.IsNullOrWhiteSpace(request.EmployeeName))


            return BadRequest(AppResponse<object>.Fail("Vui lòng cung cấp thông tin nhân viên"));





        if (request.FaceImages == null || request.FaceImages.Count == 0)


            return BadRequest(AppResponse<object>.Fail("Vui lòng cung cấp ít nhất 1 ảnh khuôn mặt"));





        if (request.FaceImages.Count > 5)


            return BadRequest(AppResponse<object>.Fail("Tối đa 5 ảnh khuôn mặt"));





        try


        {


            var storeId = RequiredStoreId;


            var uploadFolder = await GetStoreFolderAsync("uploads/face-registrations");


            var storedImageUrls = new List<string>();





            foreach (var base64Image in request.FaceImages)


            {


                if (string.IsNullOrWhiteSpace(base64Image)) continue;





                var base64Data = base64Image;


                if (base64Data.Contains(","))


                    base64Data = base64Data.Substring(base64Data.IndexOf(",") + 1);





                var estimatedSize = (long)(base64Data.Length * 3.0 / 4.0);


                if (estimatedSize > 5 * 1024 * 1024)


                    return BadRequest(AppResponse<object>.Fail("Mỗi ảnh khuôn mặt tối đa 5MB"));





                byte[] imageBytes;


                try { imageBytes = Convert.FromBase64String(base64Data); }


                catch { return BadRequest(AppResponse<object>.Fail("Dữ liệu ảnh không hợp lệ")); }





                if (imageBytes.Length < 4 ||


                    !(imageBytes[0] == 0xFF && imageBytes[1] == 0xD8 && imageBytes[2] == 0xFF) &&


                    !(imageBytes[0] == 0x89 && imageBytes[1] == 0x50 && imageBytes[2] == 0x4E && imageBytes[3] == 0x47))


                    return BadRequest(AppResponse<object>.Fail("Ảnh khuôn mặt chỉ hỗ trợ định dạng JPEG hoặc PNG"));





                var ext = (imageBytes[0] == 0xFF) ? ".jpg" : ".png";


                var fileName = $"face_{request.EmployeeId}_{Guid.NewGuid():N}{ext}";





                using var stream = new MemoryStream(imageBytes);


                var storedPath = await _fileStorageService.UploadAsync(stream, fileName, uploadFolder);


                // Store relative path (not absolute URL) so it works from any client


                storedImageUrls.Add(storedPath);


            }





            // Check for existing registration


            var existing = await _dbContext.MobileFaceRegistrations


                .AsTracking()


                .FirstOrDefaultAsync(f => f.OdooEmployeeId == request.EmployeeId && f.StoreId == storeId && f.Deleted == null);





            if (existing != null)


            {


                // Append new images to existing


                var existingImages = JsonSerializer.Deserialize<List<string>>(existing.FaceImagesJson ?? "[]") ?? new List<string>();


                existingImages.AddRange(storedImageUrls);


                existing.FaceImagesJson = JsonSerializer.Serialize(existingImages);
                if (!string.IsNullOrWhiteSpace(request.EmployeeName))
                    existing.EmployeeName = request.EmployeeName.Trim();
                if (!string.IsNullOrWhiteSpace(request.EmployeeCode))
                    existing.EmployeeCode = request.EmployeeCode.Trim();
                existing.UpdatedAt = DateTime.UtcNow;
                existing.UpdatedBy = CurrentUserEmail;
            }
            else
            {
                existing = new MobileFaceRegistration
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    OdooEmployeeId = request.EmployeeId,
                    EmployeeName = request.EmployeeName,
                    EmployeeCode = request.EmployeeCode,
                    FaceImagesJson = JsonSerializer.Serialize(storedImageUrls),


                    IsVerified = false,


                    RegisteredAt = DateTime.UtcNow,


                    IsActive = true,


                    CreatedBy = CurrentUserEmail,


                };


                _dbContext.MobileFaceRegistrations.Add(existing);


            }





            await _dbContext.SaveChangesAsync();





            _logger.LogInformation("Face registered for employee {EmployeeId} ({EmployeeName}), {Count} images",


                request.EmployeeId, request.EmployeeName, storedImageUrls.Count);





            return Ok(AppResponse<object>.Success(new


            {


                id = existing.Id.ToString(),


                odooEmployeeId = existing.OdooEmployeeId,


                employeeName = existing.EmployeeName,


                faceImages = JsonSerializer.Deserialize<List<string>>(existing.FaceImagesJson ?? "[]"),


                isVerified = existing.IsVerified,


                registeredAt = existing.RegisteredAt,


            }));


        }


        catch (Exception ex)


        {


            _logger.LogError(ex, "Error registering face for employee {EmployeeId}", request.EmployeeId);


            return StatusCode(500, AppResponse<object>.Fail("Lỗi khi đăng ký khuôn mặt"));


        }


    }





    [HttpDelete("face-registrations/{id}")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.Delete)]
    public async Task<ActionResult> DeleteFaceRegistration(Guid id)


    {


        var storeId = RequiredStoreId;


        var reg = await _dbContext.MobileFaceRegistrations


            .AsTracking()


            .FirstOrDefaultAsync(f => f.Id == id && f.StoreId == storeId && f.Deleted == null);





        if (reg == null)


            return NotFound(AppResponse<object>.Fail("Không tìm thấy đăng ký khuôn mặt"));





        reg.Deleted = DateTime.UtcNow;


        reg.DeletedBy = CurrentUserEmail;


        await _dbContext.SaveChangesAsync();





        _logger.LogInformation("Face registration {Id} deleted", id);


        return Ok(AppResponse<object>.Success(new { deleted = true }));


    }





    // ==================== AUTHORIZED DEVICES ====================





    [HttpGet("devices")]


    [Authorize]


    [RequireAnyModulePermission(ModulePermissionAction.View, "MobileAttendance", "MobileDeviceRegistration")]
    public async Task<ActionResult> GetDevices()


    {


        var storeId = RequiredStoreId;


        var devices = await _dbContext.AuthorizedMobileDevices


            .AsNoTracking()


            .Where(d => d.StoreId == storeId && d.Deleted == null)


            .OrderByDescending(d => d.AuthorizedAt)


            .ToListAsync();





        // Get all face registrations for this store to link with devices


        var faceRegs = await _dbContext.MobileFaceRegistrations


            .AsNoTracking()


            .Where(f => f.StoreId == storeId && f.Deleted == null)


            .ToListAsync();





        var faceRegMap = faceRegs
            .GroupBy(f => f.OdooEmployeeId)
            .ToDictionary(g => g.Key, g => g.First());

        var employees = await _dbContext.Employees
            .AsNoTracking()
            .Where(e => e.StoreId == storeId)
            .ToListAsync();

        var result = new List<object>();
        foreach (var d in devices)
        {
            FaceRegistrationInfo? faceInfo = null;
            var faceReg = ResolveFaceRegistrationForDevice(d.EmployeeId, faceRegMap, employees);
            if (faceReg != null)
            {
                faceInfo = new FaceRegistrationInfo
                {
                    FaceImages = (JsonSerializer.Deserialize<List<string>>(faceReg.FaceImagesJson ?? "[]") ?? new List<string>())
                        .Select(NormalizeImagePath)
                        .ToList(),
                    IsVerified = faceReg.IsVerified,
                    RegisteredAt = faceReg.RegisteredAt,
                };
            }

            var selectedWorkLocations = await BuildSelectedLocationsDtoAsync(storeId, d.SelectedLocationIdsJson);

            result.Add(new
            {
                id = d.Id.ToString(),
                deviceId = d.DeviceId,
                deviceName = d.DeviceName,
                deviceModel = d.DeviceModel,
                osVersion = d.OsVersion,
                employeeId = d.EmployeeId,
                employeeName = d.EmployeeName,
                isAuthorized = d.IsAuthorized,
                canUseFaceId = d.CanUseFaceId,
                canUseGps = d.CanUseGps,
                allowOutsideCheckIn = d.AllowOutsideCheckIn,
                allowTravelCheckIn = d.AllowTravelCheckIn,
                requirePhotoProof = d.RequirePhotoProof,
                wifiBssid = d.WifiBssid,
                authorizedAt = d.AuthorizedAt,
                lastUsedAt = d.LastUsedAt,
                selectedWorkLocationIds = d.SelectedLocationIdsJson,
                selectedWorkLocations,
                faceImages = faceInfo?.FaceImages ?? new List<string>(),


                faceVerified = faceInfo?.IsVerified ?? false,


                faceRegisteredAt = faceInfo?.RegisteredAt,


            });
        }





        return Ok(AppResponse<object>.Success(result));


    }





    [HttpPost("devices")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileDeviceRegistration", ModulePermissionAction.Create)]
    public async Task<ActionResult> AuthorizeDevice([FromBody] AuthorizeDeviceRequest request)


    {


        if (string.IsNullOrWhiteSpace(request.DeviceId) || string.IsNullOrWhiteSpace(request.DeviceName))


            return BadRequest(AppResponse<object>.Fail("Thông tin thiết bị không hợp lệ"));





        var storeId = RequiredStoreId;


        var (canonicalEmployeeId, canonicalEmployeeName) =
            await ResolveCanonicalEmployeeIdAsync(storeId, request.EmployeeId);
        if (string.IsNullOrWhiteSpace(canonicalEmployeeId))
            return BadRequest(AppResponse<object>.Fail("Không xác định được nhân viên"));

        // Cấp thẳng = duyệt luôn → cùng phạm vi duyệt, không tự cấp máy cho chính mình.
        if (await HttpContext.RequestServices.GetRequiredService<ApprovalScopeGuard>()
                .DenyForMobileEmployeeAsync(canonicalEmployeeId, CurrentUserId, storeId, CurrentUserRole, HttpContext.RequestAborted)
            is { } scopeDenied)
            return BadRequest(AppResponse<object>.Fail(scopeDenied));





        // Check if device already exists


        var existing = await _dbContext.AuthorizedMobileDevices


            .AsTracking()


            .FirstOrDefaultAsync(d => d.DeviceId == request.DeviceId && d.StoreId == storeId && d.Deleted == null);





        if (existing != null)


        {


            existing.IsAuthorized = true;


            existing.DeviceName = request.DeviceName;


            existing.DeviceModel = request.DeviceModel ?? existing.DeviceModel;


            existing.EmployeeId = canonicalEmployeeId;


            existing.EmployeeName = !string.IsNullOrWhiteSpace(request.EmployeeName)
                ? request.EmployeeName
                : canonicalEmployeeName ?? existing.EmployeeName;


            existing.CanUseFaceId = request.CanUseFaceId;


            existing.CanUseGps = request.CanUseGps;


            existing.AllowOutsideCheckIn = request.AllowOutsideCheckIn;


            existing.AllowTravelCheckIn = request.AllowTravelCheckIn;


            existing.RequirePhotoProof = request.RequirePhotoProof;


            existing.UpdatedAt = DateTime.UtcNow;


            existing.UpdatedBy = CurrentUserEmail;


            if (!request.AllowOutsideCheckIn)
                await ClearEmployeeLiveLocationsIfNoOutsideDevicesAsync(storeId, existing.EmployeeId);


        }


        else


        {


            existing = new AuthorizedMobileDevice


            {


                Id = Guid.NewGuid(),


                StoreId = storeId,


                DeviceId = request.DeviceId,


                DeviceName = request.DeviceName,


                DeviceModel = request.DeviceModel ?? "Unknown",


                OsVersion = request.OsVersion,


                EmployeeId = canonicalEmployeeId,


                EmployeeName = !string.IsNullOrWhiteSpace(request.EmployeeName)
                    ? request.EmployeeName
                    : canonicalEmployeeName ?? request.EmployeeName,


                IsAuthorized = true,


                CanUseFaceId = request.CanUseFaceId,


                CanUseGps = request.CanUseGps,


                AllowOutsideCheckIn = request.AllowOutsideCheckIn,


                AllowTravelCheckIn = request.AllowTravelCheckIn,


                RequirePhotoProof = request.RequirePhotoProof,


                AuthorizedAt = DateTime.UtcNow,


                IsActive = true,


                CreatedBy = CurrentUserEmail,


            };


            _dbContext.AuthorizedMobileDevices.Add(existing);


        }





        await _dbContext.SaveChangesAsync();





        _logger.LogInformation("Device {DeviceId} authorized for store {StoreId}", request.DeviceId, storeId);


        return Ok(AppResponse<object>.Success(new


        {


            id = existing.Id.ToString(),


            deviceId = existing.DeviceId,


            deviceName = existing.DeviceName,


            deviceModel = existing.DeviceModel,


            employeeId = existing.EmployeeId,


            employeeName = existing.EmployeeName,


            isAuthorized = existing.IsAuthorized,


            canUseFaceId = existing.CanUseFaceId,


            canUseGps = existing.CanUseGps,


            allowOutsideCheckIn = existing.AllowOutsideCheckIn,


            allowTravelCheckIn = existing.AllowTravelCheckIn,


            requirePhotoProof = existing.RequirePhotoProof,


            authorizedAt = existing.AuthorizedAt,


        }));


    }





    /// <summary>Chỉ cập nhật cờ chụp ảnh hiện trường cho thiết bị (tránh ghi đè các field khác).</summary>
    [HttpPatch("devices/{id}/require-photo-proof")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "MobileAttendance", "MobileDeviceRegistration")]
    public async Task<ActionResult> SetDeviceRequirePhotoProof(Guid id, [FromBody] SetDeviceRequirePhotoProofRequest request)
    {
        var storeId = RequiredStoreId;
        var device = await _dbContext.AuthorizedMobileDevices
            .AsTracking()
            .FirstOrDefaultAsync(d => d.Id == id && d.StoreId == storeId && d.Deleted == null);

        if (device == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy thiết bị"));

        device.RequirePhotoProof = request.RequirePhotoProof;
        device.UpdatedAt = DateTime.UtcNow;
        device.UpdatedBy = CurrentUserEmail;
        await _dbContext.SaveChangesAsync();

        return Ok(AppResponse<object>.Success(new
        {
            id = device.Id.ToString(),
            deviceId = device.DeviceId,
            deviceName = device.DeviceName,
            deviceModel = device.DeviceModel,
            osVersion = device.OsVersion,
            employeeId = device.EmployeeId,
            employeeName = device.EmployeeName,
            isAuthorized = device.IsAuthorized,
            canUseFaceId = device.CanUseFaceId,
            canUseGps = device.CanUseGps,
            allowOutsideCheckIn = device.AllowOutsideCheckIn,
            allowTravelCheckIn = device.AllowTravelCheckIn,
            requirePhotoProof = device.RequirePhotoProof,
            wifiBssid = device.WifiBssid,
            authorizedAt = device.AuthorizedAt,
            lastUsedAt = device.LastUsedAt,
        }));
    }

    /// <summary>Chỉ cập nhật cờ chấm ngoài CT (tránh ghi đè IsAuthorized / field khác).</summary>
    [HttpPatch("devices/{id}/allow-outside-checkin")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "MobileAttendance", "MobileDeviceRegistration")]
    public async Task<ActionResult> SetDeviceAllowOutsideCheckIn(Guid id, [FromBody] SetDeviceAllowOutsideCheckInRequest request)
    {
        var storeId = RequiredStoreId;
        var device = await _dbContext.AuthorizedMobileDevices
            .AsTracking()
            .FirstOrDefaultAsync(d => d.Id == id && d.StoreId == storeId && d.Deleted == null);

        if (device == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy thiết bị"));

        device.AllowOutsideCheckIn = request.AllowOutsideCheckIn;
        device.UpdatedAt = DateTime.UtcNow;
        device.UpdatedBy = CurrentUserEmail;
        await _dbContext.SaveChangesAsync();

        if (!request.AllowOutsideCheckIn)
            await ClearEmployeeLiveLocationsIfNoOutsideDevicesAsync(storeId, device.EmployeeId);

        return Ok(AppResponse<object>.Success(new
        {
            id = device.Id.ToString(),
            deviceId = device.DeviceId,
            deviceName = device.DeviceName,
            deviceModel = device.DeviceModel,
            osVersion = device.OsVersion,
            employeeId = device.EmployeeId,
            employeeName = device.EmployeeName,
            isAuthorized = device.IsAuthorized,
            canUseFaceId = device.CanUseFaceId,
            canUseGps = device.CanUseGps,
            allowOutsideCheckIn = device.AllowOutsideCheckIn,
            allowTravelCheckIn = device.AllowTravelCheckIn,
            requirePhotoProof = device.RequirePhotoProof,
            wifiBssid = device.WifiBssid,
            authorizedAt = device.AuthorizedAt,
            lastUsedAt = device.LastUsedAt,
        }));
    }


    /// <summary>Chỉ cập nhật cờ chấm công đi đường.</summary>
    [HttpPatch("devices/{id}/allow-travel-checkin")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "MobileAttendance", "MobileDeviceRegistration")]
    public async Task<ActionResult> SetDeviceAllowTravelCheckIn(Guid id, [FromBody] SetDeviceAllowTravelCheckInRequest request)
    {
        var storeId = RequiredStoreId;
        var device = await _dbContext.AuthorizedMobileDevices
            .AsTracking()
            .FirstOrDefaultAsync(d => d.Id == id && d.StoreId == storeId && d.Deleted == null);

        if (device == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy thiết bị"));

        device.AllowTravelCheckIn = request.AllowTravelCheckIn;
        device.UpdatedAt = DateTime.UtcNow;
        device.UpdatedBy = CurrentUserEmail;
        await _dbContext.SaveChangesAsync();

        return Ok(AppResponse<object>.Success(new
        {
            id = device.Id.ToString(),
            deviceId = device.DeviceId,
            deviceName = device.DeviceName,
            allowTravelCheckIn = device.AllowTravelCheckIn,
        }));
    }


    [HttpDelete("devices/{id}")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireModulePermission("MobileDeviceRegistration", ModulePermissionAction.Delete)]
    public async Task<ActionResult> RevokeDevice(Guid id)


    {


        var storeId = RequiredStoreId;


        var device = await _dbContext.AuthorizedMobileDevices


            .AsTracking()


            .FirstOrDefaultAsync(d => d.Id == id && d.StoreId == storeId && d.Deleted == null);





        if (device == null)


            return NotFound(AppResponse<object>.Fail("Không tìm thấy thiết bị"));





        device.IsAuthorized = false;


        device.Deleted = DateTime.UtcNow;


        device.DeletedBy = CurrentUserEmail;


        await _dbContext.SaveChangesAsync();





        _logger.LogInformation("Device {Id} revoked", id);


        return Ok(AppResponse<object>.Success(new { deleted = true }));


    }





    // ==================== EMPLOYEE SELF-SERVICE DEVICE REGISTRATION ====================





    /// <summary>


    /// Employee registers their mobile device + face for mobile attendance.


    /// One employee can only register ONE device.


    /// </summary>


    /// <summary>Cửa hàng có bật chấm công khuôn mặt không (chưa có cài đặt = bật, giống màn chấm công).</summary>
    private async Task<bool> IsStoreFaceIdEnabledAsync(Guid storeId) =>
        await _dbContext.MobileAttendanceSettings.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .Select(x => (bool?)x.EnableFaceId)
            .FirstOrDefaultAsync() ?? true;

    /// <summary>Cửa hàng bật «Tự duyệt máy mới» (chưa có cài đặt = tắt).</summary>
    private async Task<bool> IsAutoApproveNewDevicesAsync(Guid storeId) =>
        await _dbContext.MobileAttendanceSettings.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .Select(x => (bool?)x.AutoApproveNewDevices)
            .FirstOrDefaultAsync() ?? false;

    [HttpPost("register-device")]


    [Authorize]


    [RequestSizeLimit(20_000_000)]


    [RequireModulePermission("MobileDeviceRegistration", ModulePermissionAction.View)]
    public async Task<ActionResult> RegisterDeviceWithFace([FromBody] RegisterDeviceWithFaceRequest request)
    {
        if (string.IsNullOrWhiteSpace(request.DeviceId) || string.IsNullOrWhiteSpace(request.DeviceName))
            return BadRequest(AppResponse<object>.Fail("Thông tin thiết bị không hợp lệ"));

        // Cửa hàng tắt khuôn mặt: nhân viên đăng ký máy không cần chụp ảnh.
        request.FaceImages ??= new List<string>();
        if (request.FaceImages.Count == 0 && await IsStoreFaceIdEnabledAsync(RequiredStoreId))


            return BadRequest(AppResponse<object>.Fail("Vui lòng chụp ảnh khuôn mặt"));





        if (request.FaceImages.Count > 5)


            return BadRequest(AppResponse<object>.Fail("Tối đa 5 ảnh khuôn mặt"));





        var storeId = RequiredStoreId;


        var employeeId = request.EmployeeId;


        var employeeName = request.EmployeeName;


        var (regCanonicalId, regCanonicalName) =
            await ResolveCanonicalEmployeeIdAsync(storeId, employeeId);
        if (!string.IsNullOrWhiteSpace(regCanonicalId))
            employeeId = regCanonicalId;
        if (string.IsNullOrWhiteSpace(employeeName) && !string.IsNullOrWhiteSpace(regCanonicalName))
            employeeName = regCanonicalName;





        if (string.IsNullOrWhiteSpace(employeeId) || string.IsNullOrWhiteSpace(employeeName))


            return BadRequest(AppResponse<object>.Fail("Không xác định được nhân viên"));





        var regSelfErr = ValidateSelfServiceEmployeeAction(employeeId);


        if (regSelfErr != null)


            return regSelfErr;


        var (locOk, locErr, validLocIds) = await ValidateSelectedWorkLocationIdsAsync(
            storeId, request.SelectedWorkLocationIds);
        if (!locOk)
            return BadRequest(AppResponse<object>.Fail(locErr ?? "Vị trí chấm công không hợp lệ"));





        // Check if employee already has a registered device (not deleted)


        var existingDevice = await _dbContext.AuthorizedMobileDevices


            .AsNoTracking()


            .FirstOrDefaultAsync(d => d.EmployeeId == employeeId && d.StoreId == storeId && d.Deleted == null);





        if (existingDevice != null)


        {


            // Check if there's already a pending device change request


            var pendingChangeRequest = await _dbContext.DeviceChangeRequests


                .AsNoTracking()


                .FirstOrDefaultAsync(r => r.EmployeeId == employeeId && r.StoreId == storeId && r.Status == 0 && r.Deleted == null);





            return Conflict(AppResponse<object>.Success(new


            {


                alreadyRegistered = true,


                message = "Tài khoản đã đăng ký thiết bị. Mỗi tài khoản chỉ được đăng ký 1 thiết bị.",


                existingDeviceName = existingDevice.DeviceName,


                existingDeviceModel = existingDevice.DeviceModel,


                existingDeviceId = existingDevice.DeviceId,


                isAuthorized = existingDevice.IsAuthorized,


                registeredAt = existingDevice.AuthorizedAt,


                hasPendingChangeRequest = pendingChangeRequest != null,


                pendingChangeRequestId = pendingChangeRequest?.Id.ToString(),


            }));


        }





        // Check if this device is already registered by another employee


        var deviceUsed = await _dbContext.AuthorizedMobileDevices


            .AsNoTracking()


            .FirstOrDefaultAsync(d => d.DeviceId == request.DeviceId && d.StoreId == storeId && d.Deleted == null);





        if (deviceUsed != null)


            return BadRequest(AppResponse<object>.Fail($"Thiết bị này đã được đăng ký bởi nhân viên khác ({deviceUsed.EmployeeName})."));





        try


        {


            // Upload face images


            var uploadFolder = await GetStoreFolderAsync("uploads/face-registrations");


            var storedImageUrls = new List<string>();





            foreach (var base64Image in request.FaceImages)


            {


                if (string.IsNullOrWhiteSpace(base64Image)) continue;





                var base64Data = base64Image;


                if (base64Data.Contains(","))


                    base64Data = base64Data.Substring(base64Data.IndexOf(",") + 1);





                byte[] imageBytes;


                try { imageBytes = Convert.FromBase64String(base64Data); }


                catch { return BadRequest(AppResponse<object>.Fail("Dữ liệu ảnh không hợp lệ")); }





                if (imageBytes.Length < 4 ||


                    !(imageBytes[0] == 0xFF && imageBytes[1] == 0xD8 && imageBytes[2] == 0xFF) &&


                    !(imageBytes[0] == 0x89 && imageBytes[1] == 0x50 && imageBytes[2] == 0x4E && imageBytes[3] == 0x47))


                    return BadRequest(AppResponse<object>.Fail("Ảnh chỉ hỗ trợ JPEG hoặc PNG"));





                var ext = (imageBytes[0] == 0xFF) ? ".jpg" : ".png";


                var fileName = $"face_{employeeId}_{Guid.NewGuid():N}{ext}";





                using var stream = new MemoryStream(imageBytes);


                var storedPath = await _fileStorageService.UploadAsync(stream, fileName, uploadFolder);


                // Store relative path (not absolute URL) so it works from any client


                storedImageUrls.Add(storedPath);


            }





            // Create face registration (pending)


            var existingFace = await _dbContext.MobileFaceRegistrations


                .AsTracking()


                .FirstOrDefaultAsync(f => f.OdooEmployeeId == employeeId && f.StoreId == storeId && f.Deleted == null);





            // Không có ảnh (cửa hàng tắt khuôn mặt): không tạo / không ghi đè đăng ký khuôn mặt.
            if (storedImageUrls.Count > 0 && existingFace != null)
            {
                existingFace.FaceImagesJson = JsonSerializer.Serialize(storedImageUrls);


                existingFace.IsVerified = false;


                existingFace.UpdatedAt = DateTime.UtcNow;


                existingFace.UpdatedBy = CurrentUserEmail;


            }


            else if (storedImageUrls.Count > 0)


            {


                existingFace = new MobileFaceRegistration


                {


                    Id = Guid.NewGuid(),


                    StoreId = storeId,


                    OdooEmployeeId = employeeId,


                    EmployeeName = employeeName,


                    FaceImagesJson = JsonSerializer.Serialize(storedImageUrls),


                    IsVerified = false,


                    RegisteredAt = DateTime.UtcNow,


                    IsActive = true,


                    CreatedBy = CurrentUserEmail,


                };


                _dbContext.MobileFaceRegistrations.Add(existingFace);


            }





            // Cửa hàng bật «Tự duyệt máy mới»: máy và khuôn mặt được duyệt ngay, nhân viên chấm công được luôn.
            var autoApprove = await IsAutoApproveNewDevicesAsync(storeId);
            if (autoApprove && existingFace != null)
            {
                existingFace.IsVerified = true;
                existingFace.LastVerifiedAt = DateTime.UtcNow;
            }

            // Create device (pending approval - IsAuthorized = false)


            var newDevice = new AuthorizedMobileDevice


            {


                Id = Guid.NewGuid(),


                StoreId = storeId,


                DeviceId = request.DeviceId,


                DeviceName = request.DeviceName,


                DeviceModel = request.DeviceModel ?? "Unknown",


                OsVersion = request.OsVersion,


                EmployeeId = employeeId,


                EmployeeName = employeeName,


                IsAuthorized = autoApprove,


                CanUseFaceId = true,


                CanUseGps = true,


                WifiBssid = request.WifiBssid,


                SelectedLocationIdsJson = SerializeLocationIdList(validLocIds),


                AuthorizedAt = DateTime.UtcNow,


                IsActive = true,


                CreatedBy = CurrentUserEmail,


            };


            _dbContext.AuthorizedMobileDevices.Add(newDevice);
            if (autoApprove)
                await SyncEmployeeLocationsFromDeviceAsync(storeId, newDevice, approved: true);





            await _dbContext.SaveChangesAsync();

            InvalidateRegistrationEmbeddingCache(storeId, employeeId);





            _logger.LogInformation("Device registration submitted: {DeviceId} for employee {EmployeeId} ({EmployeeName}), BSSID: {WifiBssid}",


                request.DeviceId, employeeId, employeeName, request.WifiBssid ?? "N/A");





            try


            {


                var managerIds = await _dbContext.Users


                    .Where(u => u.StoreId == storeId && u.IsActive


                        && (u.Role == "Manager" || u.Role == "Admin")
                        && u.Id != CurrentUserId)


                    .Select(u => u.Id)


                    .ToListAsync();





                foreach (var managerId in managerIds)


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        managerId,


                        autoApprove ? NotificationType.Info : NotificationType.ApprovalRequired,


                        autoApprove ? "Điện thoại chấm công tự duyệt" : "Cần duyệt điện thoại chấm công",


                        // Tên người đăng ký đứng đầu: bộ định dạng push bỏ trùng với tên người gửi.
                        $"{employeeName} · «{request.DeviceName}»"
                            + (autoApprove ? " · tự duyệt theo thiết lập cửa hàng" : ""),


                        relatedEntityType: "AuthorizedMobileDevice",


                        relatedEntityId: newDevice.Id,


                        fromUserId: CurrentUserId,


                        categoryCode: "mobile_attendance",


                        storeId: storeId);


                }


                var submitterUserId = await ResolveEmployeeNotificationUserIdAsync(employeeId, storeId);


                if (submitterUserId.HasValue)


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        submitterUserId.Value,


                        NotificationType.Info,


                        autoApprove ? "Điện thoại đã được duyệt" : "Đã gửi đăng ký điện thoại",


                        autoApprove
                            ? "Bạn có thể chấm công trên app ngay"
                            : "Chờ quản lý duyệt",


                        relatedEntityType: "AuthorizedMobileDevice",


                        relatedEntityId: newDevice.Id,


                        // Tự đăng ký → không kèm người gửi (tránh «tên chính mình: …»); QL đăng ký hộ → hiện tên QL.
                        fromUserId: submitterUserId.Value == CurrentUserId ? null : CurrentUserId,


                        categoryCode: "mobile_attendance",


                        storeId: storeId);


                }


            }


            catch (Exception ex)


            {


                _logger.LogWarning(ex, "Failed to send device registration notifications");


            }





            return Ok(AppResponse<object>.Success(new


            {


                deviceId = newDevice.Id.ToString(),


                faceRegistrationId = existingFace?.Id.ToString(),


                status = autoApprove ? "approved" : "pending",
                autoApproved = autoApprove,


                message = autoApprove ? "Đăng ký thành công! Thiết bị đã được duyệt tự động." : "Đăng ký thành công! Chờ quản lý duyệt.",


                wifiBssid = request.WifiBssid,


            }));


        }


        catch (Exception ex)


        {


            _logger.LogError(ex, "Error registering device for employee {EmployeeId}", employeeId);


            return StatusCode(500, AppResponse<object>.Fail("Lỗi khi đăng ký thiết bị"));


        }


    }





    /// <summary>


    /// Employee checks their own device registration status.


    /// </summary>


    [HttpGet("my-device")]


    [Authorize]


    public async Task<ActionResult> GetMyDevice([FromQuery] string? employeeId, [FromQuery] string? currentDeviceId)


    {


        // SuperAdmin / đại lý không thuộc cửa hàng nào → không có thiết bị chấm công (trước đây ném lỗi 500).
        if (CurrentStoreId is not Guid storeId)
        {
            return Ok(AppResponse<object>.Success(new
            {
                registered = false,
                approved = false,
                registeredOnOtherDevice = false,
                trackLocation = false,
                pending = false,
                lastRejection = (object?)null,
            }));
        }

        // Store có bật chức năng "Bản đồ nhân sự" → app tự động báo vị trí (server chỉ
        // lưu trong thời gian ca làm việc đã duyệt). Store không có chức năng → không theo dõi.
        var trackLocation = await StorePackageHelper
            .IsModuleAllowedAsync(_dbContext, storeId, "FieldCheckIn");

        var selfErr = await ValidateSelfServiceEmployeeQueryAsync(storeId, employeeId);
        if (selfErr != null) return selfErr;

        var currentId = currentDeviceId?.Trim();
        var rawEmpId = employeeId ?? CurrentUserId.ToString();
        var (canonicalEmpId, _) = await ResolveCanonicalEmployeeIdAsync(storeId, rawEmpId);

        var empKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (!string.IsNullOrWhiteSpace(rawEmpId)) empKeys.Add(rawEmpId);
        if (!string.IsNullOrWhiteSpace(canonicalEmpId)) empKeys.Add(canonicalEmpId);
        empKeys.Add(CurrentUserId.ToString());
        // Dữ liệu cũ có thể lưu EmployeeId = mã NV / ApplicationUserId.
        if (Guid.TryParse(canonicalEmpId, out var canonicalGuid))
        {
            var empAlias = await _dbContext.Employees.AsNoTracking()
                .Where(e => e.Id == canonicalGuid && e.StoreId == storeId)
                .Select(e => new { e.EmployeeCode, e.ApplicationUserId })
                .FirstOrDefaultAsync();
            if (!string.IsNullOrWhiteSpace(empAlias?.EmployeeCode)) empKeys.Add(empAlias.EmployeeCode);
            if (empAlias?.ApplicationUserId is Guid aliasUserId) empKeys.Add(aliasUserId.ToString());
        }

        // Ưu tiên đúng thiết bị đang chấm (theo hardware id), sau đó mọi thiết bị gắn NV.
        // Luôn lọc theo NV: máy này nếu thuộc người khác thì không được trả về (lộ ảnh mặt / cờ).
        AuthorizedMobileDevice? device = null;
        if (!string.IsNullOrEmpty(currentId))
        {
            device = await _dbContext.AuthorizedMobileDevices
                .AsNoTracking()
                .Where(d => d.DeviceId == currentId && empKeys.Contains(d.EmployeeId)
                    && d.StoreId == storeId && d.Deleted == null)
                .OrderByDescending(d => d.AuthorizedAt)
                .FirstOrDefaultAsync();
        }

        device ??= await _dbContext.AuthorizedMobileDevices
            .AsNoTracking()
            .Where(d => empKeys.Contains(d.EmployeeId) && d.StoreId == storeId && d.Deleted == null)
            .OrderByDescending(d => d.IsAuthorized)
            .ThenByDescending(d => d.AuthorizedAt)
            .FirstOrDefaultAsync();





        // Lần bị từ chối gần nhất (30 ngày) — NV xem lý do rồi đăng ký lại.
        object? lastRejection = null;
        if (device == null)
        {
            var since = DateTime.UtcNow.AddDays(-30);
            var rej = await _dbContext.AuthorizedMobileDevices.IgnoreQueryFilters().AsNoTracking()
                .Where(d => d.StoreId == storeId && d.RejectedAt != null && d.RejectedAt >= since && empKeys.Contains(d.EmployeeId))
                .OrderByDescending(d => d.RejectedAt)
                .Select(d => new { d.DeviceName, d.RejectionReason, d.RejectedAt })
                .FirstOrDefaultAsync();
            if (rej != null) lastRejection = new { deviceName = rej.DeviceName, reason = rej.RejectionReason, rejectedAt = rej.RejectedAt };
        }
        if (device == null)


        {


            return Ok(AppResponse<object>.Success(new


            {


                registered = false,


                approved = false,


                registeredOnOtherDevice = false,

                trackLocation,

                pending = false,

                lastRejection,

            }));


        }





        var hasCurrentDeviceId = !string.IsNullOrEmpty(currentId);
        var deviceMatchesCurrent = hasCurrentDeviceId
            && string.Equals(device.DeviceId, currentId, StringComparison.OrdinalIgnoreCase);





        // Also get face registration


        var faceReg = await _dbContext.MobileFaceRegistrations


            .AsNoTracking()


            .Where(f => empKeys.Contains(f.OdooEmployeeId) && f.StoreId == storeId && f.Deleted == null)


            .FirstOrDefaultAsync();





        // Parse face image paths for client-side caching & on-device comparison


        var faceImagePaths = new List<string>();


        if (faceReg != null)


        {


            var rawPaths = JsonSerializer.Deserialize<List<string>>(faceReg.FaceImagesJson ?? "[]") ?? new List<string>();


            faceImagePaths = rawPaths.Select(NormalizeImagePath).ToList();


        }





        var mobileSettings = await _dbContext.MobileAttendanceSettings


            .AsNoTracking()


            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);


        var storePhotoOn = mobileSettings?.RequirePhotoProof ?? false;


        var devicePhotoOn = device.RequirePhotoProof;


        // Bật cửa hàng hoặc thiết bị → cho phép chụp ảnh hiện trường (khớp app).
        var photoProofEffective = (storePhotoOn || devicePhotoOn) && deviceMatchesCurrent && device.IsAuthorized;





        return Ok(AppResponse<object>.Success(new


        {


            registered = deviceMatchesCurrent && device.IsAuthorized,


            approved = deviceMatchesCurrent && device.IsAuthorized,


            registeredOnOtherDevice = hasCurrentDeviceId && !deviceMatchesCurrent,
            // Đăng ký trên chính máy này đang chờ duyệt (app cũ bỏ qua trường này).
            pending = deviceMatchesCurrent && !device.IsAuthorized,


            deviceId = device.DeviceId,


            deviceName = device.DeviceName,


            deviceModel = device.DeviceModel,


            allowOutsideCheckIn = device.AllowOutsideCheckIn,

            trackLocation,

            allowTravelCheckIn = device.AllowTravelCheckIn,


            requirePhotoProof = photoProofEffective,


            requirePhotoProofStore = storePhotoOn,


            requirePhotoProofDevice = devicePhotoOn,


            wifiBssid = device.WifiBssid,


            hasFaceRegistration = faceReg != null,


            faceVerified = faceReg?.IsVerified ?? false,


            faceImages = faceImagePaths,


            registeredAt = device.AuthorizedAt,


        }));


    }





    /// <summary>


    /// Manager approves/rejects a device registration (also approves linked face registration).


    /// </summary>


    [HttpPost("approve-device/{id}")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireAnyModulePermission(ModulePermissionAction.Approve, "AttendanceApproval", "MobileAttendanceApproval")]
    public async Task<ActionResult> ApproveDevice(Guid id, [FromBody] ApproveRequest request)


    {


        var storeId = RequiredStoreId;


        var device = await _dbContext.AuthorizedMobileDevices


            .AsTracking()


            .FirstOrDefaultAsync(d => d.Id == id && d.StoreId == storeId && d.Deleted == null);





        if (device == null)


            return NotFound(AppResponse<object>.Fail("Không tìm thấy thiết bị"));

        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.MobileDevice, device.Id) is { } denied)
            return BadRequest(AppResponse<object>.Fail(denied));





        device.IsAuthorized = request.Approved;


        device.UpdatedAt = DateTime.UtcNow;


        device.UpdatedBy = CurrentUserEmail;


        if (request.Approved)
        {
            var (canonicalEmployeeId, canonicalEmployeeName) =
                await ResolveCanonicalEmployeeIdAsync(storeId, device.EmployeeId);
            if (!string.IsNullOrWhiteSpace(canonicalEmployeeId))
            {
                device.EmployeeId = canonicalEmployeeId;
                if (!string.IsNullOrWhiteSpace(canonicalEmployeeName))
                    device.EmployeeName = canonicalEmployeeName;
            }

            await SyncEmployeeLocationsFromDeviceAsync(storeId, device, approved: true);
        }





        // Also approve/reject linked face registration


        if (!string.IsNullOrEmpty(device.EmployeeId))


        {


            var faceReg = await _dbContext.MobileFaceRegistrations


                .AsTracking()


                .FirstOrDefaultAsync(f => f.OdooEmployeeId == device.EmployeeId && f.StoreId == storeId && f.Deleted == null);





            if (faceReg != null)


            {


                faceReg.IsVerified = request.Approved;


                faceReg.UpdatedAt = DateTime.UtcNow;


                faceReg.UpdatedBy = CurrentUserEmail;


                if (request.Approved)


                    faceReg.LastVerifiedAt = DateTime.UtcNow;


            }


        }





        // If rejected, soft-delete the device so employee can re-register


        if (!request.Approved)


        {


            device.Deleted = DateTime.UtcNow;


            device.DeletedBy = CurrentUserEmail;
            device.RejectionReason = string.IsNullOrWhiteSpace(request.RejectionReason) ? null : request.RejectionReason.Trim()[..Math.Min(500, request.RejectionReason.Trim().Length)];
            device.RejectedAt = DateTime.UtcNow;


        }





        await _dbContext.SaveChangesAsync();





        _logger.LogInformation("Device {Id} {Action} by {User}",


            id, request.Approved ? "approved" : "rejected", CurrentUserEmail);





        try


        {


            var employeeUserId = await ResolveEmployeeNotificationUserIdAsync(device.EmployeeId ?? "", storeId);


            if (employeeUserId.HasValue)


            {


                if (request.Approved)


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        employeeUserId.Value,


                        NotificationType.Success,


                        "Điện thoại chấm công đã được duyệt",


                        $"«{device.DeviceName}» · bạn có thể chấm công trên app",


                        relatedEntityType: "AuthorizedMobileDevice",


                        relatedEntityId: device.Id,


                        fromUserId: CurrentUserId,


                        categoryCode: "mobile_attendance",


                        storeId: storeId);


                }


                else


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        employeeUserId.Value,


                        NotificationType.Warning,


                        "Điện thoại chấm công bị từ chối",


                        string.IsNullOrWhiteSpace(device.RejectionReason)
                            ? $"«{device.DeviceName}» · đăng ký lại trên app"
                            : $"Lý do: {device.RejectionReason} · đăng ký lại trên app",


                        relatedEntityType: "AuthorizedMobileDevice",


                        relatedEntityId: device.Id,


                        fromUserId: CurrentUserId,


                        categoryCode: "mobile_attendance",


                        storeId: storeId);


                }


            }


        }


        catch (Exception ex)


        {


            _logger.LogWarning(ex, "Failed to send device approval notification for {DeviceId}", id);


        }





        return Ok(AppResponse<object>.Success(new


        {


            id = device.Id.ToString(),


            isAuthorized = device.IsAuthorized,


            action = request.Approved ? "approved" : "rejected",


        }));


    }





    // ==================== DEVICE CHANGE REQUEST ====================





    /// <summary>


    /// Employee requests to change their registered mobile device.


    /// </summary>


    [HttpPost("request-device-change")]


    [Authorize]


    [RequestSizeLimit(20_000_000)]
    public async Task<ActionResult> RequestDeviceChange([FromBody] DeviceChangeRequestDto request)


    {


        if (string.IsNullOrWhiteSpace(request.NewDeviceId) || string.IsNullOrWhiteSpace(request.NewDeviceName))


            return BadRequest(AppResponse<object>.Fail("Thông tin thiết bị mới không hợp lệ"));





        request.FaceImages ??= new List<string>();
        if (request.FaceImages.Count == 0 && await IsStoreFaceIdEnabledAsync(RequiredStoreId))


            return BadRequest(AppResponse<object>.Fail("Vui lòng chụp ảnh khuôn mặt"));





        if (request.FaceImages.Count > 5)


            return BadRequest(AppResponse<object>.Fail("Tối đa 5 ảnh khuôn mặt"));





        var storeId = RequiredStoreId;


        var employeeId = request.EmployeeId;


        var employeeName = request.EmployeeName;





        if (string.IsNullOrWhiteSpace(employeeId) || string.IsNullOrWhiteSpace(employeeName))


            return BadRequest(AppResponse<object>.Fail("Không xác định được nhân viên"));





        var (changeReqCanonicalId, changeReqCanonicalName) =
            await ResolveCanonicalEmployeeIdAsync(storeId, employeeId);
        if (!string.IsNullOrWhiteSpace(changeReqCanonicalId))
            employeeId = changeReqCanonicalId;
        if (string.IsNullOrWhiteSpace(employeeName) && !string.IsNullOrWhiteSpace(changeReqCanonicalName))
            employeeName = changeReqCanonicalName;





                var changeSelfErr = ValidateSelfServiceEmployeeAction(employeeId);


        if (changeSelfErr != null)


            return changeSelfErr;





        // Must have an existing device


        var existingDevice = await _dbContext.AuthorizedMobileDevices


            .AsNoTracking()


            .FirstOrDefaultAsync(d => d.EmployeeId == employeeId && d.StoreId == storeId && d.Deleted == null);





        if (existingDevice == null)


            return BadRequest(AppResponse<object>.Fail("Chưa có thiết bị đăng ký. Vui lòng đăng ký thiết bị mới."));

        // Cửa hàng bật «Tự duyệt máy mới»: bỏ máy cũ, đăng ký máy mới ngay, không tạo yêu cầu chờ duyệt.
        // Trong một giao dịch: đăng ký máy mới lỗi thì máy cũ vẫn còn.
        if (await IsAutoApproveNewDevicesAsync(storeId))
        {
            await using var autoTx = await _dbContext.Database.BeginTransactionAsync();
            var oldDevice = await _dbContext.AuthorizedMobileDevices.AsTracking()
                .FirstAsync(x => x.Id == existingDevice.Id);
            oldDevice.Deleted = DateTime.UtcNow;
            oldDevice.DeletedBy = CurrentUserEmail;
            await _dbContext.SaveChangesAsync();
            var registered = await RegisterDeviceWithFace(new RegisterDeviceWithFaceRequest
            {
                DeviceId = request.NewDeviceId,
                DeviceName = request.NewDeviceName,
                DeviceModel = request.NewDeviceModel,
                OsVersion = request.NewOsVersion,
                EmployeeId = employeeId,
                EmployeeName = employeeName,
                FaceImages = request.FaceImages,
                WifiBssid = request.NewWifiBssid,
                SelectedWorkLocationIds = request.SelectedWorkLocationIds,
            });
            if (registered is OkObjectResult)
                await autoTx.CommitAsync();
            else
            {
                await autoTx.RollbackAsync();
                _dbContext.ChangeTracker.Clear();
            }
            return registered;
        }





        // Check for existing pending request


        var pendingRequest = await _dbContext.DeviceChangeRequests


            .FirstOrDefaultAsync(r => r.EmployeeId == employeeId && r.StoreId == storeId && r.Status == 0 && r.Deleted == null);





        if (pendingRequest != null)


            return BadRequest(AppResponse<object>.Fail("Đã có yêu cầu đổi máy đang chờ duyệt."));





        // Check if new device is used by another employee


        var deviceUsed = await _dbContext.AuthorizedMobileDevices


            .AsNoTracking()


            .FirstOrDefaultAsync(d => d.DeviceId == request.NewDeviceId && d.StoreId == storeId && d.Deleted == null);





        if (deviceUsed != null && deviceUsed.EmployeeId != employeeId)


            return BadRequest(AppResponse<object>.Fail($"Thiết bị mới đã được đăng ký bởi nhân viên khác ({deviceUsed.EmployeeName})."));






        List<Guid> validLocIds;
        if (request.SelectedWorkLocationIds != null && request.SelectedWorkLocationIds.Count > 0)
        {
            var (locOk, locErr, ids) = await ValidateSelectedWorkLocationIdsAsync(
                storeId, request.SelectedWorkLocationIds);
            if (!locOk)
                return BadRequest(AppResponse<object>.Fail(locErr ?? "Vị trí chấm công không hợp lệ"));
            validLocIds = ids;
        }
        else if (!string.IsNullOrWhiteSpace(existingDevice.SelectedLocationIdsJson))
        {
            validLocIds = ParseLocationIdList(
                JsonSerializer.Deserialize<List<string>>(existingDevice.SelectedLocationIdsJson));
            if (validLocIds.Count == 0)
                return BadRequest(AppResponse<object>.Fail("Chọn ít nhất một vị trí chấm công"));
        }
        else
        {
            return BadRequest(AppResponse<object>.Fail("Chọn ít nhất một vị trí chấm công"));
        }




        try


        {


            var changeRequest = new DeviceChangeRequest


            {


                Id = Guid.NewGuid(),


                StoreId = storeId,


                EmployeeId = employeeId,


                EmployeeName = employeeName,


                OldDeviceRecordId = existingDevice.Id,


                OldDeviceName = existingDevice.DeviceName,


                OldDeviceModel = existingDevice.DeviceModel,


                NewDeviceId = request.NewDeviceId,


                NewDeviceName = request.NewDeviceName,


                NewDeviceModel = request.NewDeviceModel ?? "Unknown",


                NewOsVersion = request.NewOsVersion,


                NewWifiBssid = request.NewWifiBssid,


                NewFaceImagesJson = JsonSerializer.Serialize(request.FaceImages),


                SelectedLocationIdsJson = SerializeLocationIdList(validLocIds),


                Status = 0,


                Reason = request.Reason,


                RequestedAt = DateTime.UtcNow,


                IsActive = true,


                CreatedBy = CurrentUserEmail,


            };





            _dbContext.DeviceChangeRequests.Add(changeRequest);


            await _dbContext.SaveChangesAsync();





            _logger.LogInformation("Device change request {Id} created by employee {EmployeeId} ({EmployeeName}): {OldDevice} -> {NewDevice}",


                changeRequest.Id, employeeId, employeeName, existingDevice.DeviceName, request.NewDeviceName);





            // Notify managers


            try


            {


                var managerIds = await _dbContext.Users


                    .Where(u => u.StoreId == storeId && u.IsActive


                        && (u.Role == "Manager" || u.Role == "Admin"))


                    .Select(u => u.Id)


                    .ToListAsync();





                foreach (var managerId in managerIds)


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        managerId,


                        NotificationType.ApprovalRequired,


                        "Cần duyệt đổi điện thoại chấm công",


                        $"{employeeName} · «{existingDevice.DeviceName}» → «{request.NewDeviceName}»",


                        relatedEntityType: "DeviceChangeRequest",


                        relatedEntityId: changeRequest.Id,


                        fromUserId: CurrentUserId,


                        categoryCode: "mobile_attendance",


                        storeId: storeId);


                }


            }


            catch (Exception ex)


            {


                _logger.LogWarning(ex, "Failed to send device change notification");


            }





            return Ok(AppResponse<object>.Success(new


            {


                requestId = changeRequest.Id.ToString(),


                status = "pending",


                message = "Yêu cầu đổi máy đã được gửi. Chờ quản lý duyệt.",


            }));


        }


        catch (Exception ex)


        {


            _logger.LogError(ex, "Error creating device change request for employee {EmployeeId}", employeeId);


            return StatusCode(500, AppResponse<object>.Fail("Lỗi khi gửi yêu cầu đổi máy"));


        }


    }





    /// <summary>


    /// Employee checks their device change request status.


    /// </summary>


    [HttpGet("my-device-change-request")]


    [Authorize]


    public async Task<ActionResult> GetMyDeviceChangeRequest([FromQuery] string? employeeId)


    {


        var storeId = RequiredStoreId;

        var selfErr = await ValidateSelfServiceEmployeeQueryAsync(storeId, employeeId);
        if (selfErr != null) return selfErr;


        var empId = employeeId ?? CurrentUserId.ToString();





        var request = await _dbContext.DeviceChangeRequests


            .AsNoTracking()


            .Where(r => r.EmployeeId == empId && r.StoreId == storeId && r.Status == 0 && r.Deleted == null)


            .OrderByDescending(r => r.RequestedAt)


            .FirstOrDefaultAsync();





        if (request == null)


            return Ok(AppResponse<object>.Success(new { hasPendingRequest = false }));





        return Ok(AppResponse<object>.Success(new


        {


            hasPendingRequest = true,


            requestId = request.Id.ToString(),


            oldDeviceName = request.OldDeviceName,


            oldDeviceModel = request.OldDeviceModel,


            newDeviceName = request.NewDeviceName,


            newDeviceModel = request.NewDeviceModel,


            reason = request.Reason,


            requestedAt = request.RequestedAt,


            selectedWorkLocations = await BuildSelectedLocationsDtoAsync(storeId, request.SelectedLocationIdsJson),


        }));


    }





    /// <summary>


    /// Manager gets list of device change requests.


    /// </summary>


    [HttpGet("device-change-requests")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireAnyModulePermission(ModulePermissionAction.View, "MobileAttendance", "MobileDeviceRegistration")]
    public async Task<ActionResult> GetDeviceChangeRequests([FromQuery] int? status)


    {


        var storeId = RequiredStoreId;


        var query = _dbContext.DeviceChangeRequests


            .AsNoTracking()


            .Where(r => r.StoreId == storeId && r.Deleted == null);





        if (status.HasValue)


            query = query.Where(r => r.Status == status.Value);





        var rows = await query


            .OrderByDescending(r => r.RequestedAt)


            .ToListAsync();





        var requests = new List<object>();


        foreach (var r in rows)


        {


            requests.Add(new


            {


                id = r.Id,


                employeeId = r.EmployeeId,


                employeeName = r.EmployeeName,


                oldDeviceName = r.OldDeviceName,


                oldDeviceModel = r.OldDeviceModel,


                newDeviceName = r.NewDeviceName,


                newDeviceModel = r.NewDeviceModel,


                newOsVersion = r.NewOsVersion,


                reason = r.Reason,


                status = r.Status,


                requestedAt = r.RequestedAt,


                approvedAt = r.ApprovedAt,


                rejectReason = r.RejectReason,


                selectedWorkLocations = await BuildSelectedLocationsDtoAsync(storeId, r.SelectedLocationIdsJson),


            });


        }





        return Ok(AppResponse<object>.Success(requests));


    }





    /// <summary>


    /// Manager approves or rejects a device change request.


    /// On approval: deletes old device + face data, registers new device + face.


    /// </summary>


    [HttpPost("approve-device-change/{id}")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequestSizeLimit(20_000_000)]


    [RequireAnyModulePermission(ModulePermissionAction.Approve, "AttendanceApproval", "MobileAttendanceApproval")]
    public async Task<ActionResult> ApproveDeviceChange(Guid id, [FromBody] ApproveRequest request)


    {


        var storeId = RequiredStoreId;


        var changeReq = await _dbContext.DeviceChangeRequests


            .AsTracking()


            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);





        if (changeReq == null)


            return NotFound(AppResponse<object>.Fail("Không tìm thấy yêu cầu đổi máy"));





        if (changeReq.Status != 0)


            return BadRequest(AppResponse<object>.Fail("Yêu cầu này đã được xử lý"));

        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.MobileDeviceChange, changeReq.Id) is { } denied)
            return BadRequest(AppResponse<object>.Fail(denied));





        changeReq.UpdatedAt = DateTime.UtcNow;


        changeReq.UpdatedBy = CurrentUserEmail;





        if (!request.Approved)


        {


            // Reject


            changeReq.Status = 2;


            changeReq.RejectReason = request.RejectionReason;


            changeReq.ApprovedBy = CurrentUserId;


            changeReq.ApprovedAt = DateTime.UtcNow;


            await _dbContext.SaveChangesAsync();





            _logger.LogInformation("Device change request {Id} rejected by {User}", id, CurrentUserEmail);





            // Notify employee


            try


            {


                var empUserId = await ResolveEmployeeNotificationUserIdAsync(changeReq.EmployeeId, storeId);


                if (empUserId.HasValue)


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        empUserId.Value,


                        NotificationType.Warning,


                        "Đổi điện thoại bị từ chối",


                        string.IsNullOrWhiteSpace(request.RejectionReason)
                            ? $"Không đổi sang «{changeReq.NewDeviceName}»"
                            : $"Lý do: {request.RejectionReason} · máy mới «{changeReq.NewDeviceName}»",


                        relatedEntityType: "DeviceChangeRequest",


                        relatedEntityId: changeReq.Id,


                        fromUserId: CurrentUserId,


                        categoryCode: "mobile_attendance",


                        storeId: storeId);


                }


            }


            catch (Exception ex) { _logger.LogWarning(ex, "Failed to send rejection notification"); }





            return Ok(AppResponse<object>.Success(new { action = "rejected" }));


        }





        // Approve - delete old device + face, create new ones


        try


        {


            // 1. Soft-delete old device


            var oldDevice = await _dbContext.AuthorizedMobileDevices


                .AsTracking()


                .FirstOrDefaultAsync(d => d.Id == changeReq.OldDeviceRecordId && d.Deleted == null);





            if (oldDevice != null)


            {


                oldDevice.Deleted = DateTime.UtcNow;


                oldDevice.DeletedBy = CurrentUserEmail;


            }





            // 2. Soft-delete old face registration


            var oldFace = await _dbContext.MobileFaceRegistrations


                .AsTracking()


                .FirstOrDefaultAsync(f => f.OdooEmployeeId == changeReq.EmployeeId && f.StoreId == storeId && f.Deleted == null);





            // Cửa hàng tắt khuôn mặt, yêu cầu không có ảnh: giữ nguyên đăng ký cũ (nếu có).
            var newFaceImageCount = (JsonSerializer.Deserialize<List<string>>(changeReq.NewFaceImagesJson ?? "[]") ?? new List<string>()).Count;
            if (oldFace != null && newFaceImageCount > 0)
            {
                oldFace.Deleted = DateTime.UtcNow;


                oldFace.DeletedBy = CurrentUserEmail;


            }





            // 3. Upload new face images


            var faceImages = JsonSerializer.Deserialize<List<string>>(changeReq.NewFaceImagesJson) ?? new List<string>();


            var uploadFolder = await GetStoreFolderAsync("uploads/face-registrations");


            var storedImageUrls = new List<string>();





            foreach (var base64Image in faceImages)


            {


                if (string.IsNullOrWhiteSpace(base64Image)) continue;





                var base64Data = base64Image;


                if (base64Data.Contains(","))


                    base64Data = base64Data.Substring(base64Data.IndexOf(",") + 1);





                byte[] imageBytes;


                try { imageBytes = Convert.FromBase64String(base64Data); }


                catch { continue; }





                var ext = (imageBytes.Length >= 2 && imageBytes[0] == 0xFF && imageBytes[1] == 0xD8) ? ".jpg" : ".png";


                var fileName = $"face_{changeReq.EmployeeId}_{Guid.NewGuid():N}{ext}";





                using var stream = new MemoryStream(imageBytes);


                var storedPath = await _fileStorageService.UploadAsync(stream, fileName, uploadFolder);


                storedImageUrls.Add(storedPath);


            }





            if (storedImageUrls.Count == 0 && (newFaceImageCount > 0 || await IsStoreFaceIdEnabledAsync(storeId)))
                return BadRequest(AppResponse<object>.Fail("Không thể duyệt: chưa có ảnh khuôn mặt hợp lệ trên yêu cầu đổi thiết bị."));





            // 4. Create new face registration


            var newFace = new MobileFaceRegistration


            {


                Id = Guid.NewGuid(),


                StoreId = storeId,


                OdooEmployeeId = changeReq.EmployeeId,


                EmployeeName = changeReq.EmployeeName,


                FaceImagesJson = JsonSerializer.Serialize(storedImageUrls),


                IsVerified = true,


                RegisteredAt = DateTime.UtcNow,


                LastVerifiedAt = DateTime.UtcNow,


                IsActive = true,


                CreatedBy = CurrentUserEmail,


            };


            if (storedImageUrls.Count > 0)
                _dbContext.MobileFaceRegistrations.Add(newFace);





            // 5. Create new device (already approved)


            var (changeCanonicalId, changeCanonicalName) =
                await ResolveCanonicalEmployeeIdAsync(storeId, changeReq.EmployeeId);
            var normalizedEmployeeId = changeCanonicalId ?? changeReq.EmployeeId;
            var normalizedEmployeeName = !string.IsNullOrWhiteSpace(changeCanonicalName)
                ? changeCanonicalName
                : changeReq.EmployeeName;

            var newDevice = new AuthorizedMobileDevice


            {


                Id = Guid.NewGuid(),


                StoreId = storeId,


                DeviceId = changeReq.NewDeviceId,


                DeviceName = changeReq.NewDeviceName,


                DeviceModel = changeReq.NewDeviceModel,


                OsVersion = changeReq.NewOsVersion,


                EmployeeId = normalizedEmployeeId,


                EmployeeName = normalizedEmployeeName,


                IsAuthorized = true,


                CanUseFaceId = true,


                CanUseGps = true,


                WifiBssid = changeReq.NewWifiBssid,


                AllowOutsideCheckIn = oldDevice?.AllowOutsideCheckIn ?? false,


                AllowTravelCheckIn = oldDevice?.AllowTravelCheckIn ?? false,


                RequirePhotoProof = oldDevice?.RequirePhotoProof ?? false,


                SelectedLocationIdsJson = !string.IsNullOrWhiteSpace(changeReq.SelectedLocationIdsJson)


                    ? changeReq.SelectedLocationIdsJson


                    : oldDevice?.SelectedLocationIdsJson,


                AuthorizedAt = DateTime.UtcNow,


                IsActive = true,


                CreatedBy = CurrentUserEmail,


            };


            _dbContext.AuthorizedMobileDevices.Add(newDevice);





            // 6. Update request status


            changeReq.Status = 1;


            changeReq.ApprovedBy = CurrentUserId;


            changeReq.ApprovedAt = DateTime.UtcNow;





            await SyncEmployeeLocationsFromDeviceAsync(storeId, newDevice, approved: true);





            await _dbContext.SaveChangesAsync();





            _logger.LogInformation("Device change request {Id} approved by {User}: old={OldDevice} -> new={NewDevice}",


                id, CurrentUserEmail, changeReq.OldDeviceName, changeReq.NewDeviceName);





            // Notify employee


            try


            {


                var empUserId2 = await ResolveEmployeeNotificationUserIdAsync(changeReq.EmployeeId, storeId);


                if (empUserId2.HasValue)


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        empUserId2.Value,


                        NotificationType.Success,


                        "Đổi điện thoại đã được duyệt",


                        $"Chấm công trên «{changeReq.NewDeviceName}» được ngay",


                        relatedEntityType: "DeviceChangeRequest",


                        relatedEntityId: changeReq.Id,


                        fromUserId: CurrentUserId,


                        categoryCode: "mobile_attendance",


                        storeId: storeId);


                }


            }


            catch (Exception ex) { _logger.LogWarning(ex, "Failed to send approval notification"); }





            return Ok(AppResponse<object>.Success(new


            {


                action = "approved",


                newDeviceId = newDevice.Id.ToString(),


            }));


        }


        catch (Exception ex)


        {


            _logger.LogError(ex, "Error approving device change request {Id}", id);


            return StatusCode(500, AppResponse<object>.Fail("Lỗi khi duyệt yêu cầu đổi máy"));


        }


    }





    // ==================== WIFI CHECK ====================





    [HttpGet("check-wifi")]


    [Authorize]


    public async Task<ActionResult> CheckWifi([FromQuery] string? bssid, [FromQuery] string? ssid)


    {


        var storeId = RequiredStoreId;


        var clientIp = ZKTecoADMS.Api.Services.ClientIp.Of(HttpContext);





        // Cache theo từng store: khóa chung từng làm store này nhận (và lộ) địa điểm của store khác.
        var locations = await _cache.GetOrCreateAsync($"wifi_locations_{storeId}", async entry =>


        {


            entry.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(5);


            entry.Size = 1;


            return await _dbContext.MobileWorkLocations


                .AsNoTracking()


                .Where(l => l.StoreId == storeId && l.Deleted == null && l.IsActive


                    && (l.WifiSsid != null || l.WifiBssid != null || l.AllowedIpRange != null))


                .ToListAsync();


        }) ?? new List<MobileWorkLocation>();





        var normalizedBssid = !string.IsNullOrEmpty(bssid) ? NormalizeBssidHex(bssid) : "";


        var normalizedSsid = NormalizeSsid(ssid);


        _logger.LogInformation("WiFi check: BSSID={Bssid}, SSID={Ssid}, ClientIP={ClientIp}, StoreId={StoreId}, Locations={Count}",


            string.IsNullOrEmpty(normalizedBssid) ? "null" : normalizedBssid,


            string.IsNullOrEmpty(normalizedSsid) ? "null" : normalizedSsid,


            clientIp, storeId, locations.Count);





        // Priority 1: BSSID match (supports multiple BSSIDs per location)


        if (!string.IsNullOrEmpty(normalizedBssid))


        {


            foreach (var loc in locations)


            {


                if (BssidMatchesLocation(loc.WifiBssid, normalizedBssid))


                {


                    _logger.LogInformation("WiFi BSSID match: device={DeviceBssid} location={LocName}",


                        normalizedBssid, loc.Name);


                    return Ok(AppResponse<object>.Success(new


                    {


                        isWifiVerified = true,


                        verifyType = "bssid",


                        locationName = loc.Name,


                        wifiSsid = loc.WifiSsid,


                        wifiBssid = loc.WifiBssid,


                        clientIp = clientIp,


                    }));


                }


            }


        }





        // Priority 2: SSID match (fallback when BSSID unavailable on device)


        if (!string.IsNullOrEmpty(normalizedSsid))


        {


            foreach (var loc in locations)


            {


                if (SsidMatchesLocation(loc.WifiSsid, normalizedSsid))


                {


                    _logger.LogInformation("WiFi SSID match: device={DeviceSsid} location={LocName}",


                        normalizedSsid, loc.Name);


                    return Ok(AppResponse<object>.Success(new


                    {


                        isWifiVerified = true,


                        verifyType = "ssid",


                        locationName = loc.Name,


                        wifiSsid = loc.WifiSsid,


                        wifiBssid = loc.WifiBssid,


                        clientIp = clientIp,


                    }));


                }


            }


        }





        // Priority 3: IP-based match (fallback for web where BSSID unavailable)


        foreach (var loc in locations)


        {


            if (string.IsNullOrEmpty(loc.AllowedIpRange)) continue;





            var allowedIps = loc.AllowedIpRange.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);


            if (allowedIps.Any(ip => ip.Equals(clientIp, StringComparison.OrdinalIgnoreCase)))


            {


                return Ok(AppResponse<object>.Success(new


                {


                    isWifiVerified = true,


                    verifyType = "ip",


                    locationName = loc.Name,


                    wifiSsid = loc.WifiSsid,


                    clientIp = clientIp,


                }));


            }


        }





        return Ok(AppResponse<object>.Success(new


        {


            isWifiVerified = false,


            clientIp = clientIp,


            receivedBssid = bssid,


            receivedSsid = ssid,


            locationsChecked = locations.Count,


            userStoreId = storeId.ToString(),


            message = string.IsNullOrEmpty(normalizedBssid)


                ? "Không đọc được MAC WiFi (BSSID). Bật quyền Vị trí + GPS, hoặc cấu hình lại MAC router tại Thiết lập → Chấm công mobile."


                : "MAC WiFi (BSSID) không khớp với vị trí đã cấu hình. Kiểm tra MAC router/AP đang dùng (mesh có thể có nhiều MAC).",


        }));


    }





    // ==================== PUNCH / ATTENDANCE ====================





    [HttpPost("punch")]


    [Authorize]


    [RequestSizeLimit(10_000_000)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.View)]
    public async Task<ActionResult> SubmitPunch([FromBody] MobilePunchRequest request)


    {


        _logger.LogWarning("ðŸ“Œ PUNCH START: EmpId={EmpId}, DeviceId={DeviceId}, PunchType={PunchType}, PunchTime={PunchTime}, FaceScore={FaceScore}, Liveness={Liveness}, Lat={Lat}, Lng={Lng}",


            request.EmployeeId, request.DeviceId, request.PunchType, request.PunchTime, request.FaceMatchScore, request.LivenessPassed, request.Latitude, request.Longitude);





        try


        {


        if (string.IsNullOrWhiteSpace(request.EmployeeId))


        {


            _logger.LogWarning("❌ PUNCH REJECT: empty EmployeeId");


            return BadRequest(AppResponse<object>.Fail("Thiếu thông tin nhân viên"));


        }





        if (request.PunchType is not 0 and not 1 and not 2 and not 3 and not 4 and not 5)


        {


            _logger.LogWarning("❌ PUNCH REJECT: invalid PunchType={PunchType}", request.PunchType);


            return BadRequest(AppResponse<object>.Fail("Loại chấm công không hợp lệ"));


        }


        var isTravelPunch = request.PunchType is 2 or 3;
        var isLunchOtPunch = request.PunchType is 4 or 5;





        var storeId = RequiredStoreId;


        _logger.LogWarning("ðŸ“Œ PUNCH STEP 1: StoreId={StoreId}", storeId);





        // Check device is registered and authorized


        if (string.IsNullOrWhiteSpace(request.DeviceId))


        {


            _logger.LogWarning("❌ PUNCH REJECT: empty DeviceId");


            return BadRequest(AppResponse<object>.Fail("Thiếu thông tin thiết bị. Vui lòng đăng ký thiết bị trước."));


        }





        // Tra theo DeviceId đang chấm — sau khi duyệt đổi máy, bản ghi cũ đã soft-delete nên máy cũ không còn khớp.
        var registeredDevice = await _dbContext.AuthorizedMobileDevices


            .AsNoTracking()


            .FirstOrDefaultAsync(d =>
                d.DeviceId == request.DeviceId
                && d.StoreId == storeId
                && d.Deleted == null);





        if (registeredDevice == null)


        {


            _logger.LogWarning("❌ PUNCH REJECT: device {DeviceId} not registered/active for store {StoreId}", request.DeviceId, storeId);


            return BadRequest(AppResponse<object>.Fail(


                "Thiết bị này chưa được đăng ký hoặc đã bị thay thế. Chỉ chấm công trên thiết bị đã duyệt hoặc gửi yêu cầu đổi thiết bị."));


        }


        var (punchCanonicalEmpId, _) = await ResolveCanonicalEmployeeIdAsync(storeId, request.EmployeeId);


        var punchEmpKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);


        if (!string.IsNullOrWhiteSpace(request.EmployeeId)) punchEmpKeys.Add(request.EmployeeId);


        if (!string.IsNullOrWhiteSpace(punchCanonicalEmpId)) punchEmpKeys.Add(punchCanonicalEmpId);


        if (!punchEmpKeys.Contains(registeredDevice.EmployeeId))


        {


            _logger.LogWarning("❌ PUNCH REJECT: device {DeviceId} belongs to {OwnerEmp}, punch from {EmpId}",


                request.DeviceId, registeredDevice.EmployeeId, request.EmployeeId);


            return BadRequest(AppResponse<object>.Fail(


                "Thiết bị này đã được đăng ký cho nhân viên khác."));


        }





        _logger.LogWarning("ðŸ“Œ PUNCH STEP 2: Device found, IsAuthorized={IsAuth}, AllowOutside={AllowOutside}", registeredDevice.IsAuthorized, registeredDevice.AllowOutsideCheckIn);





        if (!registeredDevice.IsAuthorized)


        {


            _logger.LogWarning("❌ PUNCH REJECT: device not authorized");


            return BadRequest(AppResponse<object>.Fail("Thiết bị chưa được duyệt hoặc đã bị thu hồi. Vui lòng liên hệ quản lý."));


        }


        if (isTravelPunch && !registeredDevice.AllowTravelCheckIn)


        {


            _logger.LogWarning("❌ PUNCH REJECT: travel punch without AllowTravelCheckIn");


            return BadRequest(AppResponse<object>.Fail("Thiết bị chưa được cấp quyền chấm công đi đường. Liên hệ quản lý."));


        }


        var selfServiceError = ValidateSelfServiceEmployeeAction(request.EmployeeId);


        if (selfServiceError != null)


            return selfServiceError;





        // Load settings to check rules (cached)


        var settings = await _cache.GetOrCreateAsync($"mobile_settings_{storeId}", async entry =>


        {


            entry.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(5);


            entry.Size = 1;


            return await _dbContext.MobileAttendanceSettings


                .AsNoTracking()


                .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);


        });





        var maxPunches = ResolveMaxPunchesPerDay(settings?.MaxPunchesPerDay);





        // Use Vietnam local time (UTC+7) for punch timestamp and duplicate checks.


        var utcNow = DateTime.UtcNow;


        DateTime serverPunchTime;


        try


        {


            var vnTz = TimeZoneInfo.FindSystemTimeZoneById("Asia/Ho_Chi_Minh");


            serverPunchTime = TimeZoneInfo.ConvertTimeFromUtc(utcNow, vnTz);


        }


        catch


        {


            try


            {


                var vnTz = TimeZoneInfo.FindSystemTimeZoneById("SE Asia Standard Time");


                serverPunchTime = TimeZoneInfo.ConvertTimeFromUtc(utcNow, vnTz);


            }


            catch


            {


                serverPunchTime = utcNow.AddHours(7);


            }


        }


        var today = serverPunchTime.Date;


        var todayCount = await _dbContext.MobileAttendanceRecords


            .CountAsync(r => r.OdooEmployeeId == request.EmployeeId


                && r.StoreId == storeId


                && r.PunchTime.Date == today


                && r.Deleted == null);





        _logger.LogWarning("ðŸ“Œ PUNCH STEP 3: maxPunches={Max}, todayCount={Count}, today={Today}", maxPunches, todayCount, today);





        if (todayCount >= maxPunches)


        {


            _logger.LogWarning("❌ PUNCH REJECT: max punches reached {Count}/{Max}", todayCount, maxPunches);


            return BadRequest(AppResponse<object>.Fail($"Đã đạt tối đa {maxPunches} lần chấm công trong ngày"));


        }





        // Check minimum interval between punches (duplicate detection)


        var minInterval = settings?.MinPunchIntervalMinutes ?? 5;


        if (minInterval > 0)


        {


            var lastPunch = await _dbContext.MobileAttendanceRecords


                .Where(r => r.OdooEmployeeId == request.EmployeeId


                    && r.StoreId == storeId


                    && r.Deleted == null)


                .OrderByDescending(r => r.PunchTime)


                .Select(r => r.PunchTime)


                .FirstOrDefaultAsync();





            _logger.LogWarning("ðŸ“Œ PUNCH STEP 4: lastPunch={LastPunch}, minInterval={Min}", lastPunch, minInterval);





            if (lastPunch != default)


            {


                var elapsed = serverPunchTime - lastPunch;


                _logger.LogWarning("ðŸ“Œ PUNCH STEP 4b: elapsed={Elapsed}min", elapsed.TotalMinutes);





                // If last punch is in the future (historical timezone skew), don't block current punch.


                if (elapsed.TotalMinutes < 0)


                {


                    _logger.LogWarning("⚠️ PUNCH STEP 4c: lastPunch is in future. serverPunchTime={ServerPunchTime}, lastPunch={LastPunch}",


                        serverPunchTime, lastPunch);


                }


                else if (elapsed.TotalMinutes < minInterval)


                {


                    var remaining = minInterval - (int)elapsed.TotalMinutes;


                    _logger.LogWarning("❌ PUNCH REJECT: min interval not met elapsed={Elapsed}min < {Min}min", elapsed.TotalMinutes, minInterval);


                    return BadRequest(AppResponse<object>.Fail(


                        $"Ch\u1ea5m c\u00f4ng tr\u00f9ng! Kho\u1ea3ng c\u00e1ch t\u1ed1i thi\u1ec3u gi\u1eefa 2 l\u1ea7n ch\u1ea5m l\u00e0 {minInterval} ph\u00fat. Vui l\u00f2ng ch\u1edd th\u00eam {remaining} ph\u00fat."));


                }


            }


        }





        // Find nearest work location


        string? locationName = null;


        double? distance = null;


        bool isInRange = false;


        bool isWifiVerified = false;


        string? matchedWifiSsid = null;





        var locations = await GetPunchWorkLocationsForEmployeeAsync(storeId, request.EmployeeId);





        var defaultGpsRadius = settings?.GpsRadiusMeters > 0 ? settings.GpsRadiusMeters : 100;





        double nearestRadius = defaultGpsRadius;


        if (request.Latitude.HasValue && request.Longitude.HasValue)


        {


            foreach (var loc in locations)


            {


                var d = CalculateDistance(request.Latitude.Value, request.Longitude.Value, loc.Latitude, loc.Longitude);


                var radius = loc.Radius > 0 ? loc.Radius : defaultGpsRadius;


                if (d <= radius)


                    isInRange = true;


                if (distance == null || d < distance)


                {


                    distance = d;


                    nearestRadius = radius;


                    locationName = loc.Name;


                }


            }


        }





        // WiFi verification: check BSSID match or IP match (server-side only, never trust client claims)


        {


            var clientIp = ZKTecoADMS.Api.Services.ClientIp.Of(HttpContext);





            var normalizedReqBssid = !string.IsNullOrEmpty(request.WifiBssid) ? NormalizeBssidHex(request.WifiBssid) : "";


            var normalizedReqSsid = NormalizeSsid(request.WifiSsid);


            foreach (var loc in locations)


            {


                if (!string.IsNullOrEmpty(normalizedReqBssid) && BssidMatchesLocation(loc.WifiBssid, normalizedReqBssid))


                {


                    isWifiVerified = true;


                    matchedWifiSsid = loc.WifiSsid ?? loc.Name;


                    if (locationName == null) locationName = loc.Name;


                    break;


                }


                if (!string.IsNullOrEmpty(normalizedReqSsid) && SsidMatchesLocation(loc.WifiSsid, normalizedReqSsid))


                {


                    isWifiVerified = true;


                    matchedWifiSsid = loc.WifiSsid ?? loc.Name;


                    if (locationName == null) locationName = loc.Name;


                    break;


                }


                


                // IP match (fallback for web where BSSID unavailable)


                if (!string.IsNullOrEmpty(loc.AllowedIpRange))


                {


                    var allowedIps = loc.AllowedIpRange.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);


                    if (allowedIps.Any(ip => ip.Equals(clientIp, StringComparison.OrdinalIgnoreCase)))


                    {


                        isWifiVerified = true;


                        matchedWifiSsid = loc.WifiSsid ?? loc.Name;


                        if (locationName == null) locationName = loc.Name;


                        break;


                    }


                }


            }


        }





        // Check if device is allowed to check in outside company (reuse registeredDevice from above)


        bool allowOutside = registeredDevice.AllowOutsideCheckIn
            || (isTravelPunch && registeredDevice.AllowTravelCheckIn);


        var autoApproveInRange = settings?.AutoApproveInRange ?? true;


        // Ảnh mặt chỉ dùng khi xác thực — không lưu sau khi xác thực xong.
        var persistPunchFaceImage = false;





        // Server-side verification mode enforcement


        var enableFace = (settings?.EnableFaceId ?? true) && registeredDevice.CanUseFaceId;


        var enableGps = (settings?.EnableGps ?? true) && registeredDevice.CanUseGps;


        var enableWifi = settings?.EnableWifi ?? false;


        // Giá trị lạ (vd "ALL" lưu từ trước) mà so khớp nguyên văn sẽ bỏ qua mọi điều kiện
        // → chỉ "any" mới nới lỏng, còn lại coi là "all".
        var verificationMode = string.Equals(settings?.VerificationMode?.Trim(), "any", StringComparison.OrdinalIgnoreCase)
            ? "any" : "all";





        // Server-side face verification: check employee has registration + face image was submitted


        bool isFaceVerified = false;


        double? serverFaceScore = null;


        string? faceImageStoredPath = null;





        if (enableFace)


        {


            // Verify employee has face registration


            var faceReg = await _dbContext.MobileFaceRegistrations


                .AsNoTracking()


                .FirstOrDefaultAsync(f => f.OdooEmployeeId == request.EmployeeId && f.StoreId == storeId && f.Deleted == null);





            // Thiết bị đã duyệt = đã có ảnh đăng ký hợp lệ (IsVerified có thể chưa sync).
            var hasRegistration = faceReg != null &&
                (faceReg.IsVerified || registeredDevice.IsAuthorized);


            if (hasRegistration)


            {


                var regImages0 = JsonSerializer.Deserialize<List<string>>(faceReg!.FaceImagesJson ?? "[]") ?? new List<string>();


                hasRegistration = regImages0.Count > 0;


            }





            var minFaceScore = settings?.MinFaceMatchScore ?? 55.0;
            // Chấm ngoài CT: ánh sáng/ góc khác → hạ nhẹ ngưỡng (vẫn có blink liveness).
            var minFaceScoreEffective = minFaceScore;
            if (allowOutside && !isInRange && !isWifiVerified)
                minFaceScoreEffective = Math.Max(minFaceScore - 10.0, 50.0);


            var hasClientImage = !string.IsNullOrWhiteSpace(request.FaceImageUrl) && request.FaceImageUrl!.Length > 100;


            var clientFaceScore = request.FaceMatchScore ?? 0.0;


            // Anti-spoof: when liveness detection is enabled, the client must
            // have passed the active blink challenge for the fast path. Otherwise
            // a photo/video of another person could be replayed to the camera
            // and pass the on-device match. Without liveness proof we fall
            // through to the slow server-side path.
            var requireLiveness = settings?.EnableLivenessDetection ?? true;
            var livenessOk = !requireLiveness || request.LivenessPassed;


            // Fast path: trust on-device TFLite / MLKit sau blink liveness.
            var clientEngine = (request.ClientFaceEngine ?? "").Trim().ToLowerInvariant();
            var trustClientEngine = clientEngine is "tflite" or "mlkit";
            var trustClient = livenessOk && hasRegistration && hasClientImage
                && trustClientEngine
                && clientFaceScore >= minFaceScoreEffective;





            // Decode image bytes (fast, in-memory) so we can either upload sync (for


            // server-side fallback comparison) or fire-and-forget for audit only.


            byte[]? imageBytes = null;


            string? imageExt = null;


            if (hasClientImage)


            {


                try


                {


                    var base64Data = request.FaceImageUrl!;


                    if (base64Data.Contains(","))


                        base64Data = base64Data.Substring(base64Data.IndexOf(",") + 1);


                    var decoded = Convert.FromBase64String(base64Data);


                    if (decoded.Length >= 4 &&


                        ((decoded[0] == 0xFF && decoded[1] == 0xD8 && decoded[2] == 0xFF) ||


                         (decoded[0] == 0x89 && decoded[1] == 0x50 && decoded[2] == 0x4E && decoded[3] == 0x47)))


                    {


                        imageBytes = decoded;


                        imageExt = (decoded[0] == 0xFF) ? ".jpg" : ".png";

                    }


                }


                catch (Exception ex)


                {


                    _logger.LogWarning(ex, "Failed to decode punch face image for {EmployeeId}", request.EmployeeId);


                }


            }





            if (requireLiveness && !request.LivenessPassed)


            {


                // Anti-spoof hard gate: client did not pass the active blink liveness


                // challenge. Reject regardless of the face-match score because both the


                // on-device comparator and the server-side 2D comparator can be fooled by


                // a printed photo or a video played from another phone.


                serverFaceScore = 0.0;


                isFaceVerified = false;


                _logger.LogWarning(


                    "Face verification rejected for employee {EmpId}: liveness check not passed (possible photo/video spoof)",


                    request.EmployeeId);


            }


            else if (hasRegistration && imageBytes != null && trustClient)


            {


                // FAST PATH: client already did on-device face comparison with the same


                // registered images using TFLite / HOG+LBP. Trust its score to avoid the


                // expensive synchronous Google Drive upload + server-side recomparison,


                // which is the primary cause of multi-second punch latency reported by users.


                serverFaceScore = clientFaceScore;


                isFaceVerified = true;





                if (persistPunchFaceImage)
                    faceImageStoredPath = await SavePunchFaceImageAsync(
                        imageBytes, request.EmployeeId, imageExt);





                _logger.LogInformation(


                    "Trusting client face score for employee {EmpId}: clientScore={Score}, threshold={Threshold}, persistFace={Persist}",


                    request.EmployeeId, clientFaceScore, minFaceScore, persistPunchFaceImage);


            }


            else if (hasRegistration && imageBytes != null)


            {


                var regImages = JsonSerializer.Deserialize<List<string>>(faceReg!.FaceImagesJson ?? "[]") ?? new List<string>();


                var onnxUsed = false;


                string onnxDetails = string.Empty;


                double compScore = 0;


                string compDetails = string.Empty;


                // FAST IN-MEMORY: compare punch bytes vs cached registration embeddings (no sync upload).


                var (memScore, memOnnx, memDetails) = await ComparePunchFaceInMemoryAsync(


                    imageBytes, regImages, storeId, request.EmployeeId);


                if (memOnnx)


                {


                    onnxUsed = true;


                    serverFaceScore = memScore;


                    onnxDetails = memDetails;


                    compScore = memScore;


                    compDetails = memDetails;


                }


                var verificationDone = false;


                if (memOnnx)


                {


                    var strictMinMem = minFaceScoreEffective;


                    isFaceVerified = compScore >= strictMinMem;


                    verificationDone = isFaceVerified;


                    if (isFaceVerified && persistPunchFaceImage)
                        faceImageStoredPath = await SavePunchFaceImageAsync(
                            imageBytes, request.EmployeeId, imageExt);


                    _logger.LogWarning(


                        "In-memory ONNX face for {EmpId}: score={Score}, verified={Verified}, strictMin={StrictMin}, details={Details}",


                        request.EmployeeId, compScore, isFaceVerified, strictMinMem, compDetails);


                }


                if (!verificationDone)


                {


                // SLOW PATH: gradient comparator needs a stored file; in-memory ONNX missed threshold or unavailable.


                try


                {


                    var fileName = $"punch_{request.EmployeeId}_{DateTime.UtcNow:yyyyMMdd_HHmmss}_{Guid.NewGuid():N}{imageExt}";


                    var uploadFolder = await GetStoreFolderAsync("uploads/face-verifications");


                    using var ms = new MemoryStream(imageBytes);


                    faceImageStoredPath = await _fileStorageService.UploadAsync(ms, fileName, uploadFolder);


                }


                catch (Exception ex)


                {


                    _logger.LogWarning(ex, "Failed to save punch face image for {EmployeeId}", request.EmployeeId);


                }





                if (faceImageStoredPath != null)


                {


                    if (_onnxFaceEmbedding.IsReady)


                    {


                        try


                        {


                            var checkInEmb = await _onnxFaceEmbedding.GetEmbeddingFromRelativeAsync(faceImageStoredPath);


                            if (checkInEmb != null)


                            {


                                var regEmbeddings = await GetCachedRegistrationEmbeddingsAsync(storeId, request.EmployeeId, regImages);


                                if (regEmbeddings.Count > 0)


                                {


                                    serverFaceScore = OnnxFaceEmbeddingService.BestCosineScore(checkInEmb, regEmbeddings, out var cosDbg);


                                    onnxUsed = true;


                                    onnxDetails = $"ONNX file match, {regEmbeddings.Count} refs, best={serverFaceScore:F1}, cos=[{cosDbg}]";


                                }


                            }


                        }


                        catch (Exception ex)


                        {


                            _logger.LogWarning(ex, "ONNX face embedding failed for {EmpId}, falling back to gradient", request.EmployeeId);


                        }


                    }





                    if (onnxUsed)


                    {


                        compScore = serverFaceScore!.Value;


                        compDetails = onnxDetails;


                    }


                    else


                    {


                        var (fbScore, fbDetails) = await _faceComparisonService.CompareAsync(faceImageStoredPath, regImages);


                        compScore = fbScore;


                        compDetails = fbDetails;


                        serverFaceScore = fbScore;


                    }





                    // Threshold selection:


                    //  - ONNX embedding scores are on the same scale as the client TFLite


                    //    model, so apply the full strict minFaceScore (default 80).


                    //  - Gradient fallback scores top out around 50 for same-person in


                    //    mismatched lighting, so keep the relaxed floor (40) when the


                    //    client passed active blink liveness.


                    //  - Without liveness proof in either mode, keep strict 75.


                    double strictMin;


                    if (onnxUsed)


                    {


                        // ONNX MobileFaceNet embeddings produce scores on the


                        // same scale as the Android TFLite client. Apply the


                        // full configured minimum (default 80). With liveness


                        // the blink already confirms a live person, but we


                        // still require identity match at the store's setting.


                        strictMin = minFaceScoreEffective;


                    }


                    else


                    {


                        // Gradient+histogram+pixel comparator is NOT identity-


                        // aware: it gives 35-50 for ANY two face crops (even


                        // different people). A low floor of 40 would accept


                        // anyone. Keep the strict minimum (≥55) even with


                        // liveness so a photo of a different face cannot pass.


                        // If the ONNX model is not deployed and the gradient


                        // score is below this, the punch rightly rejects.


                        strictMin = Math.Max(minFaceScoreEffective, 55.0);


                    }


                    isFaceVerified = compScore >= strictMin;

                    // Passive anti-spoof: check if the captured image looks like
                    // a real face vs a photo/video replay. If live probability is
                    // below 0.4 we reject even if the identity score passed —
                    // this catches attack vectors the client-side blink cannot
                    // (e.g. moving photo, screen replay with fake blink).
                    // Bỏ qua khi chấm ngoài CT (ảnh nhà/ngoài trời hay bị model đánh thấp).
                    var skipAntiSpoofForOutside = allowOutside && !isInRange && !isWifiVerified;
                    double liveProb = 1.0;
                    if (isFaceVerified && _faceAntiSpoof.IsReady && !skipAntiSpoofForOutside)
                    {
                        try
                        {
                            liveProb = await _faceAntiSpoof.GetLiveProbabilityFromRelativeAsync(faceImageStoredPath);
                            if (liveProb < 0.4)
                            {
                                isFaceVerified = false;
                                compDetails += $" | anti-spoof rejected (live={liveProb:F2})";
                            }
                        }
                        catch (Exception ex)
                        {
                            _logger.LogWarning(ex, "Anti-spoof inference failed for {EmpId}", request.EmployeeId);
                        }
                    }

                    _logger.LogWarning(
                        "Server face comparison for employee {EmpId}: mode={Mode}, score={Score}, verified={Verified}, strictMin={StrictMin}, liveness={Liveness}, liveProb={LiveProb:F2}, clientScore={ClientScore}, details={Details}",
                        request.EmployeeId, onnxUsed ? "ONNX" : "gradient", compScore, isFaceVerified, strictMin, request.LivenessPassed, liveProb, clientFaceScore, compDetails);


                }


                else


                {


                    serverFaceScore = 0.0;


                    isFaceVerified = false;


                    _logger.LogWarning("Face verification failed for employee {EmpId}: could not store face image", request.EmployeeId);


                }


                } // end !verificationDone (slow path)


            }


            else if (hasRegistration)


            {


                // Has registration but invalid or missing photo payload


                serverFaceScore = 0.0;


                isFaceVerified = false;


                _logger.LogWarning(


                    "Face verification failed for employee {EmpId}: hasRegistration=true, hasClientImage={HasClientImage}, imageStored={ImageStored}",


                    request.EmployeeId,


                    hasClientImage,


                    faceImageStoredPath != null);


            }


            else


            {


                // No face registration -> face verification fails


                serverFaceScore = 0.0;


                isFaceVerified = false;


                _logger.LogWarning("Face verification failed for employee {EmpId}: no face registration found", request.EmployeeId);


            }


        }





        // BLOCK: If Face ID is enabled and employee has no face registration, reject the punch


        if (enableFace && !isFaceVerified && serverFaceScore == null)


        {


            _logger.LogWarning("❌ PUNCH REJECT: no face registration");


            return BadRequest(AppResponse<object>.Fail("Nhân viên chưa đăng ký khuôn mặt. Vui lòng đăng ký Face ID trước khi chấm công."));


        }





        _logger.LogWarning("ðŸ“Œ PUNCH STEP 5: enableFace={Face}, enableGps={Gps}, enableWifi={Wifi}, mode={Mode}, isFaceVerified={FV}, isInRange={IR}, isWifiVerified={WV}, allowOutside={AO}",


            enableFace, enableGps, enableWifi, verificationMode, isFaceVerified, isInRange, isWifiVerified, allowOutside);





        {


            // allowOutside: không cần trong vùng GPS nhưng vẫn phải gửi tọa độ (GPS bật)


            var enabledMethods = new List<string>();


            var passedMethods = new List<string>();


            var hasGpsCoordinates = request.Latitude.HasValue && request.Longitude.HasValue
                && (Math.Abs(request.Latitude.Value) > 1e-5 || Math.Abs(request.Longitude.Value) > 1e-5);


            var gpsPassed = !enableGps || isInRange || (allowOutside && hasGpsCoordinates);





            if (enableFace) { enabledMethods.Add("face"); if (isFaceVerified) passedMethods.Add("face"); }


            if (enableGps) { enabledMethods.Add("gps"); if (gpsPassed) passedMethods.Add("gps"); }


            // Ngoài CT: không yêu cầu WiFi công ty (đồng bộ với app).
            if (enableWifi && !allowOutside) { enabledMethods.Add("wifi"); if (isWifiVerified) passedMethods.Add("wifi"); }





            _logger.LogWarning("ðŸ“Œ PUNCH STEP 5b: enabled=[{Enabled}], passed=[{Passed}]", string.Join(",", enabledMethods), string.Join(",", passedMethods));





            if (enabledMethods.Count > 0)


            {


                if (verificationMode == "all" && passedMethods.Count < enabledMethods.Count)


                {


                    var failedMethods = enabledMethods.Except(passedMethods).Select(m => m switch


                    {


                        "face" => "Khuôn mặt",


                        "gps" => "GPS",


                        "wifi" => "WiFi",


                        _ => m


                    });


                    _logger.LogWarning("❌ PUNCH REJECT: verification mode=all, failed: {Failed}", string.Join(", ", failedMethods));


                    var failMsg = $"Chưa đạt tất cả điều kiện xác thực: {string.Join(", ", failedMethods)}";
                    if (allowOutside)
                        failMsg += ". Chấm ngoài CT: cần GPS (đã bật) + khuôn mặt; không cần WiFi công ty.";
                    return BadRequest(AppResponse<object>.Fail(failMsg));


                }


                else if (verificationMode == "any" && passedMethods.Count == 0)


                {


                    _logger.LogWarning("❌ PUNCH REJECT: verification mode=any, all failed");


                    return BadRequest(AppResponse<object>.Fail("Cần ít nhất 1 phương thức xác thực (Khuôn mặt / GPS / WiFi) đạt yêu cầu"));


                }


            }


        }





        // Ảnh công trình: bắt buộc khi bật tính năng và chấm NGOÀI công ty (không trong GPS/WiFi công ty).
        var atCompany = isInRange || isWifiVerified;
        var photoProofRequired = ((settings?.RequirePhotoProof ?? false) || registeredDevice.RequirePhotoProof) && !atCompany;
        if (photoProofRequired)
        {
            if (string.IsNullOrWhiteSpace(request.SitePhotoBase64) || request.SitePhotoBase64.Length <= 100)
            {
                _logger.LogWarning("❌ PUNCH REJECT: missing mandatory site photo for {EmpId} (outside company)", request.EmployeeId);
                return BadRequest(AppResponse<object>.Fail(
                    "Bắt buộc chụp ảnh hiện trường (công trình) khi chấm ngoài công ty. Vui lòng chụp ảnh rồi chấm lại."));
            }
        }

        // Chấm ngoài công ty/công trình: luôn chờ duyệt mobile — chỉ ghi chấm công thô sau khi duyệt.
        // Chấm ngoài công ty/công trình: chấm điểm rủi ro — «tin cậy» được tự duyệt (nếu cửa hàng bật), còn lại chờ duyệt.
        MobilePunchRisk? punchRisk = null;
        if (!atCompany && registeredDevice.RequireOutsideReason && string.IsNullOrWhiteSpace(request.OutsideReason))
        {
            return BadRequest(AppResponse<object>.Create(false, new { code = "OUTSIDE_REASON_REQUIRED" },
                ["Vui lòng nhập lý do chấm công ngoài vị trí công ty."]));
        }
        string status;
        if (!atCompany)
        {
            punchRisk = await ScoreOutsidePunchAsync(storeId, request, settings, distance, nearestRadius,
                serverFaceScore, !string.IsNullOrWhiteSpace(request.SitePhotoBase64) && request.SitePhotoBase64.Length > 100,
                serverPunchTime, isTravelPunch);
            status = MobilePunchRiskScorer.CanAutoApprove(punchRisk, settings?.AutoApproveTrusted ?? true, isTravelPunch)
                ? "auto_approved"
                : "pending";
        }
        else if (IsAdmin)
            status = "auto_approved";
        else
            status = autoApproveInRange ? "auto_approved" : "pending";


        // Resolve employee name from device registration if not provided


        var employeeName = request.EmployeeName;


        if (string.IsNullOrWhiteSpace(employeeName))


        {


            employeeName = registeredDevice.EmployeeName;


        }





        var record = new MobileAttendanceRecord


        {


            Id = Guid.NewGuid(),


            StoreId = storeId,


            OdooEmployeeId = request.EmployeeId,


            EmployeeName = employeeName ?? "",


            // Always trust server time to prevent client/device timezone drift issues.


            PunchTime = serverPunchTime,


            PunchType = request.PunchType,


            Latitude = request.Latitude,


            Longitude = request.Longitude,


            LocationName = locationName,


            DistanceFromLocation = distance,


            // Never persist raw base64 payload into DB (column is varchar(500)).


            FaceImageUrl = NormalizeImagePathOrNull(faceImageStoredPath),


            FaceMatchScore = serverFaceScore,


            WifiSsid = matchedWifiSsid ?? request.WifiSsid,


            WifiBssid = isWifiVerified ? request.WifiBssid : null,


            WifiIpAddress = isWifiVerified ? (HttpContext.Connection.RemoteIpAddress?.ToString()) : null,


            VerifyMethod = DetermineVerifyMethod(isFaceVerified, isInRange, isWifiVerified),


            Status = status,


            DeviceId = request.DeviceId,


            IsActive = true,


            CreatedBy = CurrentUserEmail,


            IsOutside = !atCompany,


            OutsideReason = string.IsNullOrWhiteSpace(request.OutsideReason) ? null : request.OutsideReason.Trim()[..Math.Min(500, request.OutsideReason.Trim().Length)],


            GpsAccuracy = request.GpsAccuracy,


            RiskScore = punchRisk?.Score ?? 0,


            RiskLevel = punchRisk?.Level,


            RiskFlags = punchRisk == null || punchRisk.Flags.Count == 0 ? null : System.Text.Json.JsonSerializer.Serialize(punchRisk.Flags),


        };





        _logger.LogWarning("ðŸ“Œ PUNCH STEP 6: About to save record Id={Id}, PunchTime={PT}, Status={Status}", record.Id, record.PunchTime, record.Status);





        // Gửi lại khi mạng chậm / bấm 2 lần: lần đầu (đang tải ảnh khuôn mặt) chưa lưu nên lần sau qua được kiểm
        // «khoảng cách tối thiểu» ở trên → 2 lần vào cách nhau vài giây, ghép cặp vào / ra lệch. Khóa theo nhân viên rồi
        // kiểm lại ngay trước khi lưu.
        await using var punchTx = _dbContext.Database.ProviderName == "Npgsql.EntityFrameworkCore.PostgreSQL"
                                  && _dbContext.Database.CurrentTransaction == null
            ? await _dbContext.Database.BeginTransactionAsync()
            : null;
        if (punchTx != null && (settings?.MinPunchIntervalMinutes ?? 5) > 0)
        {
            await _dbContext.Database.ExecuteSqlRawAsync("SELECT pg_advisory_xact_lock(hashtext({0}))",
                "mobile-punch:" + storeId + ":" + (request.EmployeeId ?? "").Trim().ToLowerInvariant());
            var dupWindow = settings?.MinPunchIntervalMinutes ?? 5;
            var since = record.PunchTime.AddMinutes(-dupWindow);
            var dup = await _dbContext.MobileAttendanceRecords.AsNoTracking()
                .Where(r => r.OdooEmployeeId == request.EmployeeId && r.StoreId == storeId && r.Deleted == null
                            && r.PunchTime > since && r.PunchTime <= record.PunchTime.AddMinutes(1))
                .Select(r => (Guid?)r.Id).FirstOrDefaultAsync();
            if (dup != null)
                return BadRequest(AppResponse<object>.Fail(
                    $"Chấm công trùng! Lần chấm vừa rồi đã được ghi nhận — khoảng cách tối thiểu giữa 2 lần chấm là {dupWindow} phút."));
        }
        _dbContext.MobileAttendanceRecords.Add(record);


        await _dbContext.SaveChangesAsync();
        if (punchTx != null) await punchTx.CommitAsync();





        _logger.LogWarning("✅ PUNCH SAVED: Id={Id}", record.Id);

        if (!string.IsNullOrWhiteSpace(request.SitePhotoBase64) && request.SitePhotoBase64.Length > 100)
        {
            try
            {
                var sitePath = await TrySaveSitePhotoBytesAsync(record, request.SitePhotoBase64);
                if (!string.IsNullOrWhiteSpace(sitePath))
                {
                    record.SitePhotoUrl = sitePath;
                    record.UpdatedAt = DateTime.UtcNow;
                    record.UpdatedBy = CurrentUserEmail;
                    await _dbContext.SaveChangesAsync();
                    await PersistSitePhotoUrlAsync(record.Id, storeId, sitePath, CurrentUserEmail);
                }
                else if (photoProofRequired)
                {
                    _dbContext.MobileAttendanceRecords.Remove(record);
                    await _dbContext.SaveChangesAsync();
                    return BadRequest(AppResponse<object>.Fail(
                        "Không lưu được ảnh hiện trường. Vui lòng chụp lại và chấm công lại."));
                }
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Site photo on punch failed for record {RecordId}", record.Id);
                if (photoProofRequired)
                {
                    _dbContext.MobileAttendanceRecords.Remove(record);
                    await _dbContext.SaveChangesAsync();
                    return BadRequest(AppResponse<object>.Fail(
                        "Không lưu được ảnh hiện trường. Vui lòng chụp lại và chấm công lại."));
                }
            }
        }
        else if (photoProofRequired)
        {
            _dbContext.MobileAttendanceRecords.Remove(record);
            await _dbContext.SaveChangesAsync();
            return BadRequest(AppResponse<object>.Fail(
                "Bắt buộc chụp ảnh hiện trường (công trình) sau khi xác thực."));
        }

        // Ảnh hiện trường chỉ phục vụ duyệt thủ công — tự động duyệt thì xóa ngay.
        if (status != "pending" && atCompany)
            await TryPurgeSitePhotoAsync(record, CurrentUserEmail);

        // Đồng bộ vào bảng chấm công chính nếu auto_approved


        var syncedToRaw = false;


        if (status == "auto_approved")


        {


            syncedToRaw = await SyncMobileRecordToAttendanceLog(record);


            if (syncedToRaw)


                _logger.LogWarning("✅ PUNCH SYNCED to AttendanceLog");


            else


            {


                _logger.LogError("❌ PUNCH auto_approved but sync to AttendanceLog FAILED: {RecordId}", record.Id);


                return BadRequest(AppResponse<object>.Fail(


                    "Chấm công đã lưu nhưng chưa ghi được vào dữ liệu thô. Kiểm tra mã nhân viên trên hồ sơ HR hoặc liên hệ quản trị."));


            }


        }





        _logger.LogWarning("✅ PUNCH SUCCESS: {EmployeeId}, type={PunchType}, status={Status}",


            request.EmployeeId, request.PunchType, status);





        // Gửi thông báo cho quản lý nếu bản ghi cần duyệt


        if (status == "pending")


        {


            try


            {


                var managerIds = await ResolvePunchApproversAsync(storeId, record.OdooEmployeeId);





                var punchLabel = record.PunchType switch
                {
                    0 => "Vào",
                    1 => "Ra",
                    2 => "Bắt đầu đi",
                    3 => "Đến điểm làm",
                    _ => "Chấm",
                };

                // Tên NV đứng đầu (bộ định dạng push bỏ trùng với tên người gửi); không in mã NV (GUID) khi thiếu tên.
                var pendingTitle = isTravelPunch
                    ? "Cần duyệt giờ đi đường"
                    : "Cần duyệt chấm công qua app";
                var pendingBody =
                    $"{(string.IsNullOrWhiteSpace(employeeName) ? "Nhân viên" : employeeName)} · {punchLabel} {VnTimeHelper.AttendanceWallClock(record.PunchTime):HH:mm dd/MM}";
                var pendingCategory = isTravelPunch ? "travel_attendance" : "mobile_attendance";


                foreach (var managerId in managerIds)


                {


                    await _systemNotificationService.CreateAndSendAsync(


                        managerId,


                        NotificationType.ApprovalRequired,


                        pendingTitle,


                        pendingBody,


                        relatedEntityType: "MobileAttendance",


                        relatedEntityId: record.Id,


                        fromUserId: CurrentUserId,


                        categoryCode: pendingCategory,


                        storeId: storeId);


                }


            }


            catch (Exception ex)


            {


                _logger.LogWarning(ex, "Failed to send notification for mobile attendance {RecordId}", record.Id);


            }


        }


        // Thông báo FCM cho nhân viên khi chấm đi đường (không ghi chấm công thô).
        if (isTravelPunch)
        {
            try
            {
                var employeeUserId = await ResolveEmployeeNotificationUserIdAsync(request.EmployeeId, storeId);
                if (employeeUserId.HasValue)
                {
                    var punchLabel = record.PunchType switch
                    {
                        2 => "Bắt đầu đi",
                        3 => "Đến điểm làm",
                        _ => "chấm đi đường",
                    };
                    var title = record.PunchType switch
                    {
                        2 => "Bắt đầu đi thành công",
                        3 => "Đến điểm làm thành công",
                        _ => "Chấm đi đường thành công",
                    };
                    var timeStr = VnTimeHelper.AttendanceWallClock(record.PunchTime).ToString("HH:mm dd/MM");
                    var body = status == "pending"
                        ? $"{punchLabel} lúc {timeStr} · chờ duyệt để tính giờ đi đường"
                        : record.PunchType == 3
                            ? $"{punchLabel} lúc {timeStr} · cộng giờ từ lúc Bắt đầu đi"
                            : $"{punchLabel} lúc {timeStr} · tới công trình nhớ bấm Đến điểm làm";

                    await _systemNotificationService.CreateAndSendAsync(
                        employeeUserId.Value,
                        status == "pending" ? NotificationType.Info : NotificationType.Success,
                        title,
                        body,
                        relatedEntityType: "MobileAttendance",
                        relatedEntityId: record.Id,
                        // Tự chấm → không kèm người gửi (tránh «tên chính mình: …»).
                        fromUserId: employeeUserId.Value == CurrentUserId ? null : CurrentUserId,
                        categoryCode: "travel_attendance",
                        storeId: storeId);
                }
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Failed to send travel punch notification to employee {RecordId}", record.Id);
            }
        }

        return Ok(AppResponse<object>.Success(new


        {


            id = record.Id.ToString(),


            odooEmployeeId = record.OdooEmployeeId,


            punchTime = record.PunchTime,


            punchType = record.PunchType,


            locationName = record.LocationName,


            distanceFromLocation = record.DistanceFromLocation,


            faceMatchScore = record.FaceMatchScore,


            verifyMethod = record.VerifyMethod,


            status = record.Status,


            syncedToAttendanceLog = syncedToRaw,

            faceImageUrl = PunchFaceUrlForApi(record.Status, record.FaceImageUrl),

            sitePhotoUrl = SitePhotoUrlForApi(record.Status, record.SitePhotoUrl),


        }));


    }


    catch (Exception ex)


    {


        _logger.LogError(ex, "❌ PUNCH ERROR: EmpId={EmpId}", request.EmployeeId);


        return StatusCode(500, AppResponse<object>.Fail("Lỗi hệ thống khi lưu bản ghi chấm công. Vui lòng thử lại."));


    }


    }





    /// <summary>Chi tiết một bản ghi chấm công mobile (GPS, điểm chấm, ảnh…).</summary>
    [HttpGet("records/{recordId:guid}")]
    [Authorize]
    [RequireAnyModulePermission(ModulePermissionAction.View, "MobileAttendance", "MobileAttendanceApproval", "AttendanceApproval")]
    public async Task<ActionResult> GetRecord(Guid recordId)
    {
        var storeId = RequiredStoreId;
        // GPS, ảnh khuôn mặt của người khác là dữ liệu riêng tư — nhân viên chỉ xem bản ghi của mình.
        if (!IsPrivilegedMobileUser && !await CanApproveMobileAsync(storeId))
        {
            var owner = await _dbContext.MobileAttendanceRecords.AsNoTracking()
                .Where(x => x.Id == recordId && x.StoreId == storeId && x.Deleted == null)
                .Select(x => x.OdooEmployeeId).FirstOrDefaultAsync();
            if (owner == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy bản ghi"));
            if (!await EmployeeIdBelongsToCurrentUserAsync(storeId, owner)) return Forbid();
        }
        var r = await _dbContext.MobileAttendanceRecords
            .AsNoTracking()
            .Where(x => x.Id == recordId && x.StoreId == storeId && x.Deleted == null)
            .Select(x => new
            {
                id = x.Id.ToString(),
                odooEmployeeId = x.OdooEmployeeId,
                employeeName = x.EmployeeName,
                punchTime = x.PunchTime,
                punchType = x.PunchType,
                latitude = x.Latitude,
                longitude = x.Longitude,
                locationName = x.LocationName,
                distanceFromLocation = x.DistanceFromLocation,
                faceImageUrl = x.FaceImageUrl,
                sitePhotoUrl = x.SitePhotoUrl,
                faceMatchScore = x.FaceMatchScore,
                verifyMethod = x.VerifyMethod,
                status = x.Status,
                approvedBy = x.ApprovedBy,
                approvedAt = x.ApprovedAt,
                rejectReason = x.RejectReason,
                deviceId = x.DeviceId,
                deviceName = x.DeviceName,
                note = x.Note,
                wifiSsid = x.WifiSsid,
                wifiIpAddress = x.WifiIpAddress,
            })
            .FirstOrDefaultAsync();

        if (r == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy bản ghi chấm công"));

        var photoMap = await GetEmployeePhotoMapAsync(storeId, new[] { r.odooEmployeeId });
        return Ok(AppResponse<object>.Success(new
        {
            r.id,
            r.odooEmployeeId,
            r.employeeName,
            r.punchTime,
            r.punchType,
            r.latitude,
            r.longitude,
            r.locationName,
            r.distanceFromLocation,
            faceImageUrl = PunchFaceUrlForApi(r.status, r.faceImageUrl),
            sitePhotoUrl = SitePhotoUrlForApi(r.status, r.sitePhotoUrl),
            employeePhotoUrl = photoMap.GetValueOrDefault(r.odooEmployeeId),
            r.faceMatchScore,
            r.verifyMethod,
            r.status,
            r.approvedBy,
            r.approvedAt,
            r.rejectReason,
            r.deviceId,
            r.deviceName,
            r.note,
            r.wifiSsid,
            r.wifiIpAddress,
        }));
    }

    /// <summary>Sửa giờ chấm (ưu tiên đi đường) — quản lý điều chỉnh giờ đi đường đã duyệt.</summary>
    [HttpPut("records/{recordId}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "MobileAttendance", "MobileAttendanceApproval", "AttendanceByShift", "TravelHoursReport")]
    public async Task<ActionResult> UpdateRecord(Guid recordId, [FromBody] UpdateMobileAttendanceRecordRequest request)
    {
        if (request.PunchTime == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu thời gian chấm"));

        var storeId = RequiredStoreId;
        var record = await _dbContext.MobileAttendanceRecords
            .AsTracking()
            .FirstOrDefaultAsync(r => r.Id == recordId && r.StoreId == storeId && r.Deleted == null);

        if (record == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy bản ghi"));

        if (record.Status == "rejected")
            return BadRequest(AppResponse<object>.Fail("Không thể sửa bản ghi đã từ chối"));

        var wasApproved = record.Status is "approved" or "auto_approved";
        var oldPunchTime = record.PunchTime;
        var newPunchTime = request.PunchTime.Value;

        await using var transaction = await _dbContext.Database.BeginTransactionAsync();
        try
        {
            if (wasApproved)
                await RemoveSyncedAttendanceForMobileRecordAsync(record.Id);

            record.PunchTime = newPunchTime;
            if (request.Note != null)
                record.Note = request.Note.Trim();
            else if (oldPunchTime != newPunchTime)
            {
                var auditSuffix =
                    $"[Sửa giờ: {oldPunchTime:HH:mm dd/MM/yyyy} → {newPunchTime:HH:mm dd/MM/yyyy} bởi {CurrentUserEmail}]";
                record.Note = string.IsNullOrWhiteSpace(record.Note)
                    ? auditSuffix
                    : $"{record.Note}\n{auditSuffix}";
            }
            record.UpdatedAt = DateTime.UtcNow;
            record.UpdatedBy = CurrentUserEmail;
            await _dbContext.SaveChangesAsync();

            if (wasApproved)
            {
                var synced = await SyncMobileRecordToAttendanceLog(record);
                if (!synced)
                {
                    await transaction.RollbackAsync();
                    return BadRequest(AppResponse<object>.Fail(
                        "Không thể đồng bộ dữ liệu chấm công sau khi sửa giờ. Thử lại hoặc liên hệ quản trị."));
                }
            }

            await transaction.CommitAsync();
        }
        catch
        {
            await transaction.RollbackAsync();
            throw;
        }

        return Ok(AppResponse<object>.Success(new
        {
            id = record.Id.ToString(),
            punchTime = record.PunchTime,
            status = record.Status,
        }));
    }

    /// <summary>Xóa (soft) bản ghi chấm mobile — dùng để hủy giờ đi đường đã ghi nhầm.</summary>
    [HttpDelete("records/{recordId}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "MobileAttendance", "MobileAttendanceApproval", "AttendanceByShift", "TravelHoursReport")]
    public async Task<ActionResult> DeleteRecord(Guid recordId)
    {
        var storeId = RequiredStoreId;
        var record = await _dbContext.MobileAttendanceRecords
            .AsTracking()
            .FirstOrDefaultAsync(r => r.Id == recordId && r.StoreId == storeId && r.Deleted == null);

        if (record == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy bản ghi"));

        await using var transaction = await _dbContext.Database.BeginTransactionAsync();
        try
        {
            await RemoveSyncedAttendanceForMobileRecordAsync(record.Id);

            record.Deleted = DateTime.UtcNow;
            record.DeletedBy = CurrentUserEmail;
            record.UpdatedAt = DateTime.UtcNow;
            record.UpdatedBy = CurrentUserEmail;
            await _dbContext.SaveChangesAsync();
            await transaction.CommitAsync();
        }
        catch
        {
            await transaction.RollbackAsync();
            throw;
        }

        return Ok(AppResponse<object>.Success(new { id = record.Id.ToString(), deleted = true }));
    }

    /// <summary>
    /// Quản lý bổ sung cặp chấm đi đường (Bắt đầu đi + Đến điểm làm), trạng thái đã duyệt.
    /// Có thể gắn vào phiếu thiếu: ExistingStartRecordId / ExistingArriveRecordId
    /// (chỉ tạo chấm còn thiếu, không nhân đôi dòng cũ).
    /// </summary>
    [HttpPost("manual-travel")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "MobileAttendance", "MobileAttendanceApproval", "AttendanceByShift", "TravelHoursReport")]
    public async Task<ActionResult> CreateManualTravel([FromBody] ManualTravelAttendanceRequest request)
    {
        if (request == null || string.IsNullOrWhiteSpace(request.EmployeeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu nhân viên"));
        if (request.StartTime == null || request.ArriveTime == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu giờ bắt đầu đi hoặc đến điểm làm"));

        var start = request.StartTime.Value;
        var arrive = request.ArriveTime.Value;
        if (arrive < start)
            return BadRequest(AppResponse<object>.Fail("Giờ đến điểm làm phải sau giờ bắt đầu đi"));
        if ((arrive - start).TotalHours > 24)
            return BadRequest(AppResponse<object>.Fail("Khoảng đi đường không được vượt quá 24 giờ"));

        var storeId = RequiredStoreId;
        var (odooId, resolvedName) = await ResolveCanonicalEmployeeIdAsync(storeId, request.EmployeeId.Trim());
        if (string.IsNullOrWhiteSpace(odooId))
            return BadRequest(AppResponse<object>.Fail("Không tìm thấy nhân viên trong cửa hàng"));

        Employee? employee = null;
        if (Guid.TryParse(odooId, out var empGuid))
        {
            employee = await _dbContext.Employees.AsNoTracking()
                .FirstOrDefaultAsync(e => e.StoreId == storeId && e.Id == empGuid && e.Deleted == null);
        }
        if (employee == null)
            return BadRequest(AppResponse<object>.Fail("Không tìm thấy nhân viên trong cửa hàng"));

        var employeeName = !string.IsNullOrWhiteSpace(resolvedName)
            ? resolvedName!
            : $"{employee.LastName} {employee.FirstName}".Trim();
        if (string.IsNullOrWhiteSpace(employeeName))
            employeeName = employee.EmployeeCode ?? odooId;

        var note = string.IsNullOrWhiteSpace(request.Note)
            ? $"[Bổ sung thủ công bởi {CurrentUserEmail}]"
            : $"{request.Note.Trim()}\n[Bổ sung thủ công bởi {CurrentUserEmail}]";
        var now = DateTime.UtcNow;

        MobileAttendanceRecord MakeRecord(int punchType, DateTime punchTime) => new()
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            OdooEmployeeId = odooId,
            EmployeeName = employeeName,
            PunchTime = punchTime,
            PunchType = punchType,
            VerifyMethod = "manual",
            Status = "approved",
            ApprovedBy = CurrentUserEmail,
            ApprovedAt = now,
            Note = note,
            DeviceId = "MANUAL",
            DeviceName = "Bổ sung thủ công",
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            CreatedAt = now,
        };

        async Task<MobileAttendanceRecord?> LoadExistingAsync(string? idRaw, int expectedPunchType)
        {
            if (string.IsNullOrWhiteSpace(idRaw) || !Guid.TryParse(idRaw.Trim(), out var id))
                return null;
            var rec = await _dbContext.MobileAttendanceRecords
                .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.IsActive);
            if (rec == null)
                throw new InvalidOperationException("Không tìm thấy phiếu đi đường để bổ sung");
            if (!string.Equals(rec.OdooEmployeeId, odooId, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Phiếu đi đường không thuộc nhân viên đã chọn");
            if (rec.PunchType != expectedPunchType)
                throw new InvalidOperationException(
                    expectedPunchType == 2
                        ? "Phiếu hiện tại không phải Bắt đầu đi"
                        : "Phiếu hiện tại không phải Đến điểm làm");
            return rec;
        }

        MobileAttendanceRecord? startRecord;
        MobileAttendanceRecord? arriveRecord;
        try
        {
            startRecord = await LoadExistingAsync(request.ExistingStartRecordId, 2);
            arriveRecord = await LoadExistingAsync(request.ExistingArriveRecordId, 3);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }

        // Tự gắn vào phiếu "Bắt đầu đi" còn thiếu đến điểm nếu trùng giờ (tránh nhân đôi dòng).
        if (startRecord == null)
        {
            var dayFrom = start.Date;
            var dayTo = dayFrom.AddDays(1);
            var dayTravel = await _dbContext.MobileAttendanceRecords
                .Where(r => r.StoreId == storeId
                            && r.IsActive
                            && r.OdooEmployeeId == odooId
                            && (r.PunchType == 2 || r.PunchType == 3)
                            && r.PunchTime >= dayFrom
                            && r.PunchTime < dayTo)
                .OrderBy(r => r.PunchTime)
                .ThenBy(r => r.CreatedAt)
                .ToListAsync();

            MobileAttendanceRecord? pending = null;
            var unpairedStarts = new List<MobileAttendanceRecord>();
            foreach (var r in dayTravel)
            {
                if (r.PunchType == 2)
                {
                    if (pending != null) unpairedStarts.Add(pending);
                    pending = r;
                }
                else if (r.PunchType == 3)
                {
                    if (pending != null) pending = null;
                }
            }
            if (pending != null) unpairedStarts.Add(pending);

            startRecord = unpairedStarts.FirstOrDefault(s =>
                Math.Abs((s.PunchTime - start).TotalMinutes) < 1.0);
        }

        var createStart = startRecord == null;
        var createArrive = arriveRecord == null;
        if (!createStart && !createArrive)
            return BadRequest(AppResponse<object>.Fail("Cặp đi đường đã đủ, không cần bổ sung"));

        if (!createStart && startRecord != null && startRecord.PunchTime != start)
        {
            startRecord.PunchTime = start;
            startRecord.Note = string.IsNullOrWhiteSpace(startRecord.Note)
                ? note
                : $"{startRecord.Note}\n{note}";
            startRecord.Status = "approved";
            startRecord.ApprovedBy = CurrentUserEmail;
            startRecord.ApprovedAt = now;
            startRecord.UpdatedBy = CurrentUserEmail;
            startRecord.UpdatedAt = now;
        }

        if (!createArrive && arriveRecord != null && arriveRecord.PunchTime != arrive)
        {
            arriveRecord.PunchTime = arrive;
            arriveRecord.Note = string.IsNullOrWhiteSpace(arriveRecord.Note)
                ? note
                : $"{arriveRecord.Note}\n{note}";
            arriveRecord.Status = "approved";
            arriveRecord.ApprovedBy = CurrentUserEmail;
            arriveRecord.ApprovedAt = now;
            arriveRecord.UpdatedBy = CurrentUserEmail;
            arriveRecord.UpdatedAt = now;
        }

        if (createStart) startRecord = MakeRecord(2, start);
        if (createArrive) arriveRecord = MakeRecord(3, arrive);

        // Lưu phiếu mobile trước (commit). Sync AttendanceLogs tách riêng —
        // tránh Postgres abort transaction khi trùng UX_Attendance_Device_Pin_Time.
        if (createStart) _dbContext.MobileAttendanceRecords.Add(startRecord!);
        if (createArrive) _dbContext.MobileAttendanceRecords.Add(arriveRecord!);
        await _dbContext.SaveChangesAsync();

        try
        {
            var syncStart = await SyncMobileRecordToAttendanceLog(startRecord!);
            var syncArrive = await SyncMobileRecordToAttendanceLog(arriveRecord!);
            if (!syncStart || !syncArrive)
            {
                _logger.LogWarning(
                    "Manual travel saved but AttendanceLog sync incomplete: startOk={StartOk}, arriveOk={ArriveOk}, emp={Emp}",
                    syncStart, syncArrive, odooId);
            }
        }
        catch (Exception syncEx)
        {
            _logger.LogWarning(syncEx,
                "Manual travel saved; AttendanceLog sync threw for emp {Emp}", odooId);
            try { _dbContext.ChangeTracker.Clear(); } catch { /* ignore */ }
        }

        var hours = (arriveRecord!.PunchTime - startRecord!.PunchTime).TotalMinutes / 60.0;
        return Ok(AppResponse<object>.Success(new
        {
            startId = startRecord.Id.ToString(),
            arriveId = arriveRecord.Id.ToString(),
            employeeId = odooId,
            employeeName,
            startTime = startRecord.PunchTime,
            arriveTime = arriveRecord.PunchTime,
            hours,
            status = "approved",
            reusedStart = !createStart,
            reusedArrive = !createArrive,
        }));
    }

    private async Task RemoveSyncedAttendanceForMobileRecordAsync(Guid mobileRecordId)
    {
        var logs = await _dbContext.AttendanceLogs
            .Where(a => a.MobileAttendanceRecordId == mobileRecordId)
            .ToListAsync();
        if (logs.Count == 0) return;
        _dbContext.AttendanceLogs.RemoveRange(logs);
        await _dbContext.SaveChangesAsync();
    }

    /// <summary>Upload ảnh hiện trường (route trong body — tương thích proxy cũ).</summary>
    [HttpPost("upload-site-photo")]
    [Authorize]
    [RequestSizeLimit(10_000_000)]
    public async Task<ActionResult> UploadSitePhotoBody([FromBody] MobileSitePhotoUploadRequest request)
    {
        if (string.IsNullOrWhiteSpace(request.RecordId) ||
            !Guid.TryParse(request.RecordId.Trim(), out var recordId))
            return BadRequest(AppResponse<object>.Fail("Mã bản ghi chấm công không hợp lệ"));

        return await UploadSitePhotoCoreAsync(recordId, request.SitePhotoBase64);
    }

    /// <summary>Upload ảnh hiện trường sau khi chấm công thành công (khi bật RequirePhotoProof).</summary>
    [HttpPost("records/{recordId}/site-photo")]
    [Authorize]
    [RequestSizeLimit(10_000_000)]
    public async Task<ActionResult> UploadSitePhoto(string recordId, [FromBody] MobileSitePhotoRequest request)
    {
        if (!Guid.TryParse(recordId?.Trim(), out var id))
            return BadRequest(AppResponse<object>.Fail("Mã bản ghi chấm công không hợp lệ"));

        return await UploadSitePhotoCoreAsync(id, request.SitePhotoBase64);
    }

    private async Task<ActionResult> UploadSitePhotoCoreAsync(Guid recordId, string? sitePhotoBase64)
    {
        if (string.IsNullOrWhiteSpace(sitePhotoBase64) || sitePhotoBase64.Length < 100)
            return BadRequest(AppResponse<object>.Fail("Thiếu ảnh hiện trường"));

        var storeId = RequiredStoreId;
        var record = await _dbContext.MobileAttendanceRecords
            .FirstOrDefaultAsync(r => r.Id == recordId && r.StoreId == storeId && r.Deleted == null);
        if (record == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy bản ghi chấm công"));
        // Chỉ chủ bản ghi (hoặc QL) được gắn / thay ảnh hiện trường.
        if (!IsPrivilegedMobileUser && !await EmployeeIdBelongsToCurrentUserAsync(storeId, record.OdooEmployeeId))
            return Forbid();

        try
        {
            var storedPath = await TrySaveSitePhotoBytesAsync(record, sitePhotoBase64);
            if (string.IsNullOrWhiteSpace(storedPath))
                return BadRequest(AppResponse<object>.Fail("Không lưu được ảnh hiện trường"));

            if (!string.IsNullOrWhiteSpace(record.SitePhotoUrl))
                await TryDeletePunchFaceImageAsync(record.SitePhotoUrl);

            var persistedPath = await PersistSitePhotoUrlAsync(
                record.Id, storeId, storedPath, CurrentUserEmail);
            record.SitePhotoUrl = persistedPath;

            await EnsureMobileRecordLinkedToRawAttendanceAsync(record);

            _logger.LogInformation(
                "Site photo saved for record {RecordId}: {Path}",
                recordId, persistedPath);

            return Ok(AppResponse<object>.Success(new
            {
                id = record.Id.ToString(),
                sitePhotoUrl = NormalizeImagePathOrNull(persistedPath),
                syncedToAttendanceLog = await _dbContext.AttendanceLogs
                    .AnyAsync(a => a.MobileAttendanceRecordId == record.Id),
            }));
        }
        catch (FormatException)
        {
            return BadRequest(AppResponse<object>.Fail("Định dạng ảnh không hợp lệ"));
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "UploadSitePhoto failed for {RecordId}", recordId);
            return BadRequest(AppResponse<object>.Fail("Không thể lưu ảnh hiện trường"));
        }
    }


    [HttpGet("history")]


    [Authorize]


    [RequireAnyModulePermission(ModulePermissionAction.View, "MobileAttendance", "MobileAttendanceApproval", "AttendanceApproval")]
    public async Task<ActionResult> GetHistory(


        [FromQuery] string? employeeId,


        [FromQuery] DateTime? fromDate,


        [FromQuery] DateTime? toDate,


        [FromQuery] string? status,


        /// <summary>Comma-separated punch types (0..5). E.g. "2,3" for travel only.</summary>
        [FromQuery] string? punchTypes,


        [FromQuery] int pageSize = 200)


    {


        _logger.LogWarning("ðŸ“‹ HISTORY: empId={EmpId}, from={From}, to={To}, status={Status}, punchTypes={PunchTypes}, pageSize={PageSize}",


            employeeId, fromDate, toDate, status, punchTypes, pageSize);


        var storeId = RequiredStoreId;


        var query = _dbContext.MobileAttendanceRecords


            .AsNoTracking()


            .Where(r => r.StoreId == storeId && r.Deleted == null);





        if (!IsBusinessTripPrivileged)
        {
            // NV thường chỉ xem lịch sử của mình (trước đây bỏ trống employeeId là xem GPS / ảnh cả store).
            var selfErr = await ValidateSelfServiceEmployeeQueryAsync(storeId, employeeId);
            if (selfErr != null) return selfErr;
            var ownKeys = await GetCurrentUserEmployeeKeysAsync(storeId);
            query = query.Where(r => ownKeys.Contains(r.OdooEmployeeId));
        }
        else if (!string.IsNullOrEmpty(employeeId))


            query = query.Where(r => r.OdooEmployeeId == employeeId);


        if (fromDate.HasValue)


            query = query.Where(r => r.PunchTime >= fromDate.Value);


        if (toDate.HasValue)


            query = query.Where(r => r.PunchTime <= toDate.Value);


        if (!string.IsNullOrEmpty(status))


            query = query.Where(r => r.Status == status);







        if (!string.IsNullOrWhiteSpace(punchTypes))
        {
            var types = punchTypes
                .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(s => int.TryParse(s, out var t) ? t : (int?)null)
                .Where(t => t.HasValue)
                .Select(t => t!.Value)
                .Distinct()
                .ToList();
            if (types.Count > 0)
                query = query.Where(r => types.Contains(r.PunchType));
        }


        var take = Math.Clamp(pageSize <= 0 ? 200 : pageSize, 1, 5000);


        var records = await query


            .OrderByDescending(r => r.PunchTime)


            .Take(take)


            .Select(r => new


            {


                id = r.Id.ToString(),


                odooEmployeeId = r.OdooEmployeeId,


                employeeName = r.EmployeeName,


                punchTime = r.PunchTime,


                punchType = r.PunchType,


                latitude = r.Latitude,


                longitude = r.Longitude,


                locationName = r.LocationName,


                distanceFromLocation = r.DistanceFromLocation,


                faceImageUrl = r.FaceImageUrl,


                sitePhotoUrl = r.SitePhotoUrl,


                faceMatchScore = r.FaceMatchScore,


                verifyMethod = r.VerifyMethod,


                status = r.Status,


                approvedBy = r.ApprovedBy,


                approvedAt = r.ApprovedAt,


                rejectReason = r.RejectReason,


                deviceId = r.DeviceId,


                deviceName = r.DeviceName,


                note = r.Note,


            })


            .ToListAsync();


        var photoMap = await GetEmployeePhotoMapAsync(storeId, records.Select(r => r.odooEmployeeId));
        var enrichedHistory = records.Select(r => new
        {
            r.id,
            r.odooEmployeeId,
            r.employeeName,
            r.punchTime,
            r.punchType,
            r.latitude,
            r.longitude,
            r.locationName,
            r.distanceFromLocation,
            faceImageUrl = PunchFaceUrlForApi(r.status, r.faceImageUrl),
            sitePhotoUrl = SitePhotoUrlForApi(r.status, r.sitePhotoUrl),
            employeePhotoUrl = photoMap.GetValueOrDefault(r.odooEmployeeId),
            r.faceMatchScore,
            r.verifyMethod,
            r.status,
            r.approvedBy,
            r.approvedAt,
            r.rejectReason,
            r.deviceId,
            r.deviceName,
            r.note,
        }).ToList();


        _logger.LogWarning("ðŸ“‹ HISTORY RESULT: {Count} records found", enrichedHistory.Count);


        return Ok(AppResponse<object>.Success(enrichedHistory));


    }





    /// <summary>Đồng bộ lại mobile auto_approved chưa có trên AttendanceLogs (sửa lỗi thiếu máy MOBILE theo cửa hàng).</summary>
    [HttpPost("resync-missing-raw")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("MobileAttendance", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> ResyncMissingRaw([FromQuery] DateTime? date)
    {
        var storeId = RequiredStoreId;
        DateTime day;
        try
        {
            var vnTz = TimeZoneInfo.FindSystemTimeZoneById("Asia/Ho_Chi_Minh");
            day = TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, vnTz).Date;
        }
        catch
        {
            day = DateTime.UtcNow.AddHours(7).Date;
        }
        if (date.HasValue)
            day = date.Value.Date;

        var records = await _dbContext.MobileAttendanceRecords
            .Where(r => r.StoreId == storeId && r.Deleted == null
                && (r.Status == "auto_approved" || r.Status == "approved")
                && r.PunchTime >= day && r.PunchTime < day.AddDays(1))
            .ToListAsync();

        var synced = 0;
        var failed = 0;
        foreach (var r in records)
        {
            var exists = await _dbContext.AttendanceLogs
                .AnyAsync(a => a.MobileAttendanceRecordId == r.Id);
            if (exists)
                continue;
            if (await SyncMobileRecordToAttendanceLog(r))
                synced++;
            else
                failed++;
        }

        return Ok(AppResponse<object>.Success(new { synced, failed, total = records.Count, date = day }));
    }


    [HttpGet("pending")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireAnyModulePermission(ModulePermissionAction.View, "MobileAttendance", "MobileAttendanceApproval", "AttendanceApproval")]
    public async Task<ActionResult> GetPending()


    {


        var storeId = RequiredStoreId;


        var records = await _dbContext.MobileAttendanceRecords


            .AsNoTracking()


            .Where(r => r.StoreId == storeId && r.Status == "pending" && r.Deleted == null)


            .OrderByDescending(r => r.PunchTime)


            .Select(r => new


            {


                id = r.Id.ToString(),


                odooEmployeeId = r.OdooEmployeeId,


                employeeName = r.EmployeeName,


                punchTime = r.PunchTime,


                punchType = r.PunchType,


                latitude = r.Latitude,


                longitude = r.Longitude,


                locationName = r.LocationName,


                distanceFromLocation = r.DistanceFromLocation,


                faceMatchScore = r.FaceMatchScore,


                faceImageUrl = r.FaceImageUrl,


                sitePhotoUrl = r.SitePhotoUrl,


                verifyMethod = r.VerifyMethod,


                status = r.Status,


                wifiSsid = r.WifiSsid,


            })


            .ToListAsync();


        var photoMapPending = await GetEmployeePhotoMapAsync(storeId, records.Select(r => r.odooEmployeeId));
        var enrichedPending = records.Select(r => new
        {
            r.id,
            r.odooEmployeeId,
            r.employeeName,
            r.punchTime,
            r.punchType,
            r.latitude,
            r.longitude,
            r.locationName,
            r.distanceFromLocation,
            r.faceMatchScore,
            faceImageUrl = PunchFaceUrlForApi(r.status, r.faceImageUrl),
            sitePhotoUrl = SitePhotoUrlForApi(r.status, r.sitePhotoUrl),
            employeePhotoUrl = photoMapPending.GetValueOrDefault(r.odooEmployeeId),
            r.verifyMethod,
            r.status,
            r.wifiSsid,
        }).ToList();


        return Ok(AppResponse<object>.Success(enrichedPending));


    }





    [HttpPost("approve/{recordId}")]


    [Authorize(Policy = PolicyNames.AtLeastManager)]


    [RequireAnyModulePermission(ModulePermissionAction.Approve, "AttendanceApproval", "MobileAttendanceApproval")]
    public async Task<ActionResult> ApproveRecord(Guid recordId, [FromBody] ApproveRequest request)


    {


        var storeId = RequiredStoreId;


        var record = await _dbContext.MobileAttendanceRecords


            .AsTracking()


            .FirstOrDefaultAsync(r => r.Id == recordId && r.StoreId == storeId && r.Deleted == null);





        if (record == null)


            return NotFound(AppResponse<object>.Fail("Không tìm thấy bản ghi"));





        if (record.Status != "pending")


            return BadRequest(AppResponse<object>.Fail("Bản ghi này đã được xử lý"));

        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.MobilePunch, record.Id) is { } denied)
            return BadRequest(AppResponse<object>.Fail(denied));





        record.Status = request.Approved ? "approved" : "rejected";


        record.ApprovedBy = CurrentUserEmail;


        record.ApprovedAt = DateTime.UtcNow;


        record.RejectReason = request.RejectionReason;


        record.UpdatedAt = DateTime.UtcNow;


        record.UpdatedBy = CurrentUserEmail;


        // Ảnh bằng chứng được giữ theo hạn lưu (mặc định 30 ngày) để đối chiếu khi khiếu nại — dịch vụ nền tự xóa.


        await _dbContext.SaveChangesAsync();





        // Đồng bộ vào bảng chấm công chính khi được duyệt


        if (request.Approved)


        {


            var synced = await SyncMobileRecordToAttendanceLog(record);


            if (!synced)


                return BadRequest(AppResponse<object>.Fail(


                    "Đã duyệt bản ghi mobile nhưng không đồng bộ được vào dữ liệu thô. Vui lòng liên hệ quản trị."));


        }





        // Gửi thông báo cho nhân viên về kết quả duyệt


        try


        {


            // Không ghi «bởi {email}»: tên người duyệt do bộ định dạng push chèn từ fromUserId.
            // OdooEmployeeId có thể là Employee.Id (không phải UserId) → tra tài khoản như khi báo NV chấm đi đường.
            var empUserId = await ResolveEmployeeNotificationUserIdAsync(record.OdooEmployeeId, storeId);
            if (empUserId.HasValue)
            {
                var (decisionTitle, decisionBody) = MobileDecisionText(record, request.Approved, request.RejectionReason);
                await _systemNotificationService.CreateAndSendAsync(
                    empUserId.Value,
                    request.Approved ? NotificationType.Success : NotificationType.Warning,
                    decisionTitle,
                    decisionBody,
                    relatedEntityType: "MobileAttendance",
                    relatedEntityId: record.Id,
                    fromUserId: CurrentUserId,
                    categoryCode: "mobile_attendance",
                    storeId: storeId);
            }


        }


        catch (Exception ex)


        {


            _logger.LogWarning(ex, "Failed to send approval notification for mobile attendance {RecordId}", recordId);


        }





        _logger.LogInformation("Mobile attendance record {RecordId} {Action}", recordId, record.Status);


        return Ok(AppResponse<object>.Success(new { status = record.Status }));


    }





    // ==================== FACE VERIFY ====================





    [HttpPost("verify-face")]


    [Authorize]


    [RequestSizeLimit(10_000_000)]


    [RequireModulePermission("MobileAttendance", ModulePermissionAction.View)]
    public async Task<ActionResult> VerifyFace([FromBody] VerifyFaceRequest request)


    {


        if (string.IsNullOrWhiteSpace(request.EmployeeId))


            return BadRequest(AppResponse<object>.Fail("Thiếu thông tin nhân viên"));





        var verifySelfErr = ValidateSelfServiceEmployeeAction(request.EmployeeId);


        if (verifySelfErr != null)


            return verifySelfErr;




        var storeId = RequiredStoreId;


        var reg = await _dbContext.MobileFaceRegistrations


            .AsTracking()


            .FirstOrDefaultAsync(f => f.OdooEmployeeId == request.EmployeeId && f.StoreId == storeId && f.Deleted == null);





        if (reg == null)


            return BadRequest(AppResponse<object>.Fail("Nhân viên chưa đăng ký khuôn mặt"));





        var images = JsonSerializer.Deserialize<List<string>>(reg.FaceImagesJson ?? "[]") ?? new List<string>();


        if (images.Count == 0)


            return BadRequest(AppResponse<object>.Fail("Nhân viên chưa có ảnh khuôn mặt đăng ký"));





        // Validate submitted face image


        string? verifyImagePath = null;


        if (!string.IsNullOrWhiteSpace(request.FaceImage))


        {


            try


            {


                var base64Data = request.FaceImage;


                if (base64Data.Contains(","))


                    base64Data = base64Data.Substring(base64Data.IndexOf(",") + 1);





                var imageBytes = Convert.FromBase64String(base64Data);


                if (imageBytes.Length >= 4 &&


                    ((imageBytes[0] == 0xFF && imageBytes[1] == 0xD8 && imageBytes[2] == 0xFF) ||


                     (imageBytes[0] == 0x89 && imageBytes[1] == 0x50 && imageBytes[2] == 0x4E && imageBytes[3] == 0x47)))


                {


                    var ext = (imageBytes[0] == 0xFF) ? ".jpg" : ".png";


                    var fileName = $"verify_{request.EmployeeId}_{Guid.NewGuid():N}{ext}";


                    var uploadFolder = await GetStoreFolderAsync("uploads/face-verifications");


                    using var stream = new MemoryStream(imageBytes);


                    verifyImagePath = await _fileStorageService.UploadAsync(stream, fileName, uploadFolder);


                }


            }


            catch (Exception ex)


            {


                _logger.LogWarning(ex, "Failed to process verify face image for {EmployeeId}", request.EmployeeId);


            }


        }





        // Server-side scoring: real face comparison


        var hasRegisteredImages = images.Count > 0;


        var hasSubmittedPhoto = verifyImagePath != null;


        double matchScore;


        bool verified;





        if (hasRegisteredImages && hasSubmittedPhoto)


        {


            // Real face comparison


            var (compScore, compDetails) = await _faceComparisonService.CompareAsync(verifyImagePath!, images);


            matchScore = compScore;


            verified = matchScore >= 80.0;


            _logger.LogInformation("Face verify for {EmpId}: score={Score}, verified={Verified}, details={Details}",


                request.EmployeeId, matchScore, verified, compDetails);


        }


        else if (hasRegisteredImages && !hasSubmittedPhoto)


        {


            // Has registered but no photo submitted - lower score


            matchScore = 50.0;


            verified = false;


        }


        else


        {


            matchScore = 0.0;


            verified = false;


        }





        reg.LastVerifiedAt = DateTime.UtcNow;


        await _dbContext.SaveChangesAsync();





        return Ok(AppResponse<object>.Success(new


        {


            verified,


            matchScore,


            registeredImages = images.Count,


            verifyImageUrl = verifyImagePath,


            message = verified ? "Đã xác thực khuôn mặt" : "Không thể xác thực khuôn mặt",


        }));


    }





    // ==================== HELPERS ====================





    /// <summary>


    /// Normalize image paths: strip absolute URL prefix, keep only relative path.


    /// Handles legacy data stored as http://localhost:7070/uploads/... or similar.


    /// </summary>


    private static string? NormalizeImagePathOrNull(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        return NormalizeImagePath(path.Trim());
    }

    private static MobileFaceRegistration? ResolveFaceRegistrationForDevice(
        string? deviceEmployeeId,
        IReadOnlyDictionary<string, MobileFaceRegistration> faceRegMap,
        List<Employee> employees)
    {
        if (string.IsNullOrWhiteSpace(deviceEmployeeId)) return null;
        var key = deviceEmployeeId.Trim();
        if (faceRegMap.TryGetValue(key, out var direct)) return direct;

        if (Guid.TryParse(key, out var gid))
        {
            var byEmpId = employees.FirstOrDefault(e => e.Id == gid);
            if (byEmpId != null)
            {
                if (faceRegMap.TryGetValue(byEmpId.Id.ToString(), out var r)) return r;
                if (byEmpId.ApplicationUserId is Guid uid && faceRegMap.TryGetValue(uid.ToString(), out r)) return r;
                if (!string.IsNullOrEmpty(byEmpId.EmployeeCode) && faceRegMap.TryGetValue(byEmpId.EmployeeCode, out r)) return r;
            }

            var byUserId = employees.FirstOrDefault(e => e.ApplicationUserId == gid);
            if (byUserId != null)
            {
                if (faceRegMap.TryGetValue(byUserId.Id.ToString(), out var r)) return r;
                if (faceRegMap.TryGetValue(gid.ToString(), out r)) return r;
            }
        }

        var byCode = employees.FirstOrDefault(e =>
            string.Equals(e.EmployeeCode, key, StringComparison.OrdinalIgnoreCase));
        if (byCode != null)
        {
            if (faceRegMap.TryGetValue(byCode.Id.ToString(), out var r)) return r;
            if (faceRegMap.TryGetValue(key, out r)) return r;
        }

        return null;
    }

    private static string NormalizeImagePath(string path)


    {


        if (string.IsNullOrEmpty(path)) return path;

        path = path.Trim().Replace('\\', '/');
        if (path.StartsWith("wwwroot/", StringComparison.OrdinalIgnoreCase))
            path = path["wwwroot/".Length..];


        // Already relative


        if (path.StartsWith("/")) return path;





        // Strip absolute URL prefix (e.g., http://localhost:7070/uploads/... → /uploads/...)


        if (path.StartsWith("http://") || path.StartsWith("https://"))


        {


            try


            {


                var uri = new Uri(path);


                return uri.AbsolutePath; // e.g., /uploads/face-registrations/store_X/guid.jpg


            }


            catch


            {


                return path;


            }


        }





        return path;


    }





    private static double CalculateDistance(double lat1, double lon1, double lat2, double lon2)


    {


        const double R = 6371000; // Earth radius in meters


        var dLat = (lat2 - lat1) * Math.PI / 180;


        var dLon = (lon2 - lon1) * Math.PI / 180;


        var a = Math.Sin(dLat / 2) * Math.Sin(dLat / 2) +


                Math.Cos(lat1 * Math.PI / 180) * Math.Cos(lat2 * Math.PI / 180) *


                Math.Sin(dLon / 2) * Math.Sin(dLon / 2);


        var c = 2 * Math.Atan2(Math.Sqrt(a), Math.Sqrt(1 - a));


        return R * c;


    }





    private static string DetermineVerifyMethod(bool isFaceVerified, bool isGpsVerified, bool isWifiVerified)


    {


        var parts = new List<string>();


        if (isFaceVerified) parts.Add("face");


        if (isGpsVerified) parts.Add("gps");


        if (isWifiVerified) parts.Add("wifi");





        return parts.Count > 0 ? string.Join("_", parts) : "manual";


    }

    /// <summary>Cache registered-face ONNX embeddings per employee to avoid re-reading storage on every punch.</summary>
    private async Task<List<float[]>> GetCachedRegistrationEmbeddingsAsync(
        Guid storeId, string employeeId, IReadOnlyList<string> regImagePaths)
    {
        var cacheKey = $"face_reg_emb_{storeId:N}_{employeeId}";
        if (_cache.TryGetValue(cacheKey, out List<float[]>? cached) && cached is { Count: > 0 })
            return cached;

        var regEmbeddings = new List<float[]>();
        foreach (var regPath in regImagePaths)
        {
            var regEmb = await _onnxFaceEmbedding.GetEmbeddingFromRelativeAsync(regPath);
            if (regEmb != null) regEmbeddings.Add(regEmb);
        }

        if (regEmbeddings.Count > 0)
        {
            _cache.Set(cacheKey, regEmbeddings, new MemoryCacheEntryOptions
            {
                AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(30),
                Size = 1,
            });
        }

        return regEmbeddings;
    }

    private void InvalidateRegistrationEmbeddingCache(Guid storeId, string employeeId)
    {
        _cache.Remove($"face_reg_emb_{storeId:N}_{employeeId}");
    }

    /// <summary>Normalize device EmployeeId to Employees.Id (GUID string).</summary>
    private async Task<(string? canonicalId, string? employeeName)> ResolveCanonicalEmployeeIdAsync(
        Guid storeId, string? employeeIdOrCodeOrUserId)
    {
        if (string.IsNullOrWhiteSpace(employeeIdOrCodeOrUserId))
            return (null, null);

        var employee = await _dbContext.Employees.AsNoTracking()
            .FirstOrDefaultAsync(e => e.StoreId == storeId && e.Deleted == null &&
                (e.Id.ToString() == employeeIdOrCodeOrUserId ||
                 e.EmployeeCode == employeeIdOrCodeOrUserId ||
                 (e.ApplicationUserId != null && e.ApplicationUserId.ToString() == employeeIdOrCodeOrUserId)));

        if (employee != null)
            return (employee.Id.ToString(), $"{employee.LastName} {employee.FirstName}".Trim());

        return (employeeIdOrCodeOrUserId, null);
    }

    /// <summary>Xóa GPS live khi NV không còn thiết bị nào bật chấm ngoài CT.</summary>
    private async Task ClearEmployeeLiveLocationsIfNoOutsideDevicesAsync(Guid storeId, string? employeeId)
    {
        if (string.IsNullOrWhiteSpace(employeeId))
            return;

        var employee = await _dbContext.Employees.AsNoTracking()
            .FirstOrDefaultAsync(e => e.StoreId == storeId && e.Deleted == null &&
                (e.Id.ToString() == employeeId ||
                 e.EmployeeCode == employeeId ||
                 (e.ApplicationUserId != null && e.ApplicationUserId.ToString() == employeeId)));

        var matchIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { employeeId };
        if (employee != null)
        {
            matchIds.Add(employee.Id.ToString());
            if (!string.IsNullOrEmpty(employee.EmployeeCode))
                matchIds.Add(employee.EmployeeCode);
            if (employee.ApplicationUserId.HasValue)
                matchIds.Add(employee.ApplicationUserId.Value.ToString());
        }

        var stillOutside = await _dbContext.AuthorizedMobileDevices.AsNoTracking()
            .AnyAsync(d => d.StoreId == storeId && d.Deleted == null && d.IsAuthorized && d.AllowOutsideCheckIn
                && matchIds.Contains(d.EmployeeId));

        if (stillOutside)
            return;

        var stale = await _dbContext.EmployeeLiveLocations
            .Where(l => l.StoreId == storeId && matchIds.Contains(l.EmployeeId))
            .ToListAsync();
        if (stale.Count == 0)
            return;

        _dbContext.EmployeeLiveLocations.RemoveRange(stale);
        await _dbContext.SaveChangesAsync();
    }

    /// <summary>Resolve Application User Id for push/in-app notifications from employee id stored on mobile devices.</summary>
    private async Task<Guid?> ResolveEmployeeNotificationUserIdAsync(string employeeId, Guid storeId)
    {
        if (string.IsNullOrWhiteSpace(employeeId))
            return null;

        if (Guid.TryParse(employeeId, out var parsed))
        {
            var activeUser = await _dbContext.Users.AsNoTracking()
                .AnyAsync(u => u.Id == parsed && u.StoreId == storeId && u.IsActive);
            if (activeUser)
                return parsed;
        }

        var employee = await _dbContext.Employees.AsNoTracking()
            .FirstOrDefaultAsync(e => e.StoreId == storeId && e.Deleted == null &&
                (e.Id.ToString() == employeeId ||
                 (e.ApplicationUserId != null && e.ApplicationUserId.ToString() == employeeId)));

        if (employee?.ApplicationUserId != null)
            return employee.ApplicationUserId;

        return Guid.TryParse(employeeId, out parsed) ? parsed : null;
    }

    /// <summary>In-memory ONNX face match (no upload). Returns score 0-100 and whether ONNX was used.</summary>
    private async Task<(double score, bool onnxUsed, string details)> ComparePunchFaceInMemoryAsync(
        byte[] punchBytes, IReadOnlyList<string> regImagePaths, Guid storeId, string employeeId)
    {
        if (!_onnxFaceEmbedding.IsReady || regImagePaths.Count == 0)
            return (0, false, "ONNX not ready or no registration images");

        try
        {
            var checkInEmb = await _onnxFaceEmbedding.GetEmbeddingFromBytesAsync(punchBytes);
            if (checkInEmb == null)
                return (0, false, "Could not extract punch embedding");

            var regEmbeddings = await GetCachedRegistrationEmbeddingsAsync(storeId, employeeId, regImagePaths);
            if (regEmbeddings.Count == 0)
                return (0, false, "No registration embeddings");

            var score = OnnxFaceEmbeddingService.BestCosineScore(checkInEmb, regEmbeddings, out var cosDbg);
            return (score, true, $"ONNX in-memory, {regEmbeddings.Count} refs, best={score:F1}, cos=[{cosDbg}]");
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "In-memory ONNX face compare failed for {EmployeeId}", employeeId);
            return (0, false, ex.Message);
        }
    }

    private bool IsPrivilegedMobileUser =>
        IsAdmin || IsManager;

    /// <summary>Vai trò tùy chỉnh được giao duyệt chấm công mobile (không phải quản lý) vẫn xem được bản ghi cần duyệt.</summary>
    private async Task<bool> CanApproveMobileAsync(Guid storeId)
    {
        var svc = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Application.Interfaces.IModulePermissionService>();
        foreach (var module in new[] { "MobileAttendanceApproval", "AttendanceApproval" })
            if (await svc.HasPermissionAsync(CurrentUserId, CurrentUserRole, storeId, module, ModulePermissionAction.Approve))
                return true;
        return false;
    }


    private bool EmployeeIdMatchesCurrentUser(string employeeId)
    {
        if (string.IsNullOrWhiteSpace(employeeId))
            return false;
        if (string.Equals(employeeId, CurrentUserId.ToString(), StringComparison.OrdinalIgnoreCase))
            return true;
        if (EmployeeId.HasValue &&
            string.Equals(employeeId, EmployeeId.Value.ToString(), StringComparison.OrdinalIgnoreCase))
            return true;
        return false;
    }


    private ActionResult? ValidateSelfServiceEmployeeAction(string requestEmployeeId)
    {
        if (IsPrivilegedMobileUser)
            return null;
        if (!EmployeeIdMatchesCurrentUser(requestEmployeeId))
            return Forbid();
        return null;
    }

    /// <summary>
    /// Mã NV (Employee.Id / mã NV / ApplicationUserId) có phải của người đang đăng nhập không.
    /// Dùng cho các GET nhận employeeId từ query — trước đây đổi mã là xem được dữ liệu người khác.
    /// </summary>
    private async Task<bool> EmployeeIdBelongsToCurrentUserAsync(Guid storeId, string? employeeId)
    {
        if (string.IsNullOrWhiteSpace(employeeId))
            return false;
        if (EmployeeIdMatchesCurrentUser(employeeId))
            return true;
        var (canonicalId, _) = await ResolveCanonicalEmployeeIdAsync(storeId, employeeId);
        if (!Guid.TryParse(canonicalId, out var empGuid))
            return false;
        if (EmployeeId == empGuid)
            return true;
        var userId = CurrentUserId;
        return await _dbContext.Employees.AsNoTracking()
            .AnyAsync(e => e.Id == empGuid && e.StoreId == storeId && e.Deleted == null
                && e.ApplicationUserId == userId);
    }

    /// <summary>Mọi mã có thể đã lưu cho NV đang đăng nhập (userId, Employee.Id, mã NV).</summary>
    private async Task<List<string>> GetCurrentUserEmployeeKeysAsync(Guid storeId)
    {
        var userId = CurrentUserId;
        var empId = EmployeeId;
        var keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { userId.ToString() };
        if (empId.HasValue) keys.Add(empId.Value.ToString());
        var employees = await _dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null
                && (e.ApplicationUserId == userId || (empId != null && e.Id == empId)))
            .Select(e => new { e.Id, e.EmployeeCode })
            .ToListAsync();
        foreach (var e in employees)
        {
            keys.Add(e.Id.ToString());
            if (!string.IsNullOrWhiteSpace(e.EmployeeCode)) keys.Add(e.EmployeeCode);
        }
        return keys.ToList();
    }

    /// <summary>NV thường chỉ được truy vấn chính mình; quản lý / admin được truy vấn bất kỳ ai.</summary>
    private async Task<ActionResult?> ValidateSelfServiceEmployeeQueryAsync(Guid storeId, string? employeeId)
    {
        if (IsPrivilegedMobileUser || string.IsNullOrWhiteSpace(employeeId))
            return null;
        return await EmployeeIdBelongsToCurrentUserAsync(storeId, employeeId) ? null : Forbid();
    }


    private async Task<Dictionary<string, string?>> GetEmployeePhotoMapAsync(
        Guid storeId,
        IEnumerable<string> odooEmployeeIds)
    {
        var ids = odooEmployeeIds
            .Where(id => !string.IsNullOrWhiteSpace(id))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        if (ids.Count == 0)
            return new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);

        var guidIds = ids
            .Where(id => Guid.TryParse(id, out _))
            .Select(Guid.Parse)
            .ToList();

        var employees = await _dbContext.Employees
            .AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null
                && (guidIds.Contains(e.Id) || ids.Contains(e.EmployeeCode)))
            .Select(e => new { e.Id, e.EmployeeCode, e.PhotoUrl })
            .ToListAsync();

        var map = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        foreach (var e in employees)
        {
            if (string.IsNullOrWhiteSpace(e.PhotoUrl))
                continue;
            var normalized = NormalizeImagePathOrNull(e.PhotoUrl);
            map[e.Id.ToString()] = normalized;
            if (!string.IsNullOrEmpty(e.EmployeeCode))
                map[e.EmployeeCode] = normalized;
        }

        return map;
    }


    /// <summary>Ảnh hiện trường chỉ trả về API khi bản ghi chờ duyệt.</summary>
    private static string? SitePhotoUrlForApi(string? status, string? url)
    {
        return NormalizeImagePathOrNull(url);
    }

    /// <summary>Ảnh mặt lúc chấm không lưu sau xác thực — không trả về client.</summary>
    private static string? PunchFaceUrlForApi(string? status, string? url) => null;

    private async Task TryPurgeSitePhotoAsync(MobileAttendanceRecord record, string? updatedBy)
    {
        var path = record.SitePhotoUrl;
        if (string.IsNullOrWhiteSpace(path))
            return;

        record.SitePhotoUrl = null;
        record.UpdatedAt = DateTime.UtcNow;
        if (!string.IsNullOrWhiteSpace(updatedBy))
            record.UpdatedBy = updatedBy;
        await _dbContext.SaveChangesAsync();
        await TryDeletePunchFaceImageAsync(path);
        await ClearSitePhotoUrlAsync(record.Id, record.StoreId, updatedBy);
    }

    private async Task ClearSitePhotoUrlAsync(Guid recordId, Guid storeId, string? updatedBy)
    {
        await _dbContext.Database.ExecuteSqlInterpolatedAsync($"""
            UPDATE "MobileAttendanceRecords"
            SET "SitePhotoUrl" = NULL,
                "UpdatedAt" = {DateTime.UtcNow},
                "UpdatedBy" = {updatedBy}
            WHERE "Id" = {recordId} AND "StoreId" = {storeId} AND "Deleted" IS NULL
            """);
    }

    /// <summary>Serial MOBILE theo cửa hàng — tránh trùng IX_Devices_SerialNumber toàn hệ thống.</summary>
    private static string MobileDeviceSerialForStore(Guid storeId) =>
        $"MOB-{storeId:N}";

    private async Task<Device> GetOrCreateMobileDeviceForStoreAsync(Guid storeId)
    {
        var storeSerial = MobileDeviceSerialForStore(storeId);
        var device = await _dbContext.Devices
            .FirstOrDefaultAsync(d => d.StoreId == storeId
                && (d.SerialNumber == storeSerial || d.SerialNumber == "MOBILE"));
        if (device != null)
            return device;

        var managerId = CurrentUserId;
        if (managerId == Guid.Empty)
        {
            managerId = await _dbContext.Users
                .Where(u => u.StoreId == storeId && u.IsActive)
                .Select(u => u.Id)
                .FirstOrDefaultAsync();
        }
        if (managerId == Guid.Empty)
            managerId = CurrentUserId;

        var deviceInfo = new DeviceInfo
        {
            Id = Guid.NewGuid(),
            DeviceId = Guid.NewGuid(),
            FirmwareVersion = "virtual",
        };
        device = new Device
        {
            Id = deviceInfo.DeviceId,
            SerialNumber = storeSerial,
            DeviceName = "Chấm công Mobile",
            DeviceType = DeviceType.Attendance,
            DeviceStatus = "Online",
            ManagerId = managerId,
            StoreId = storeId,
            IsClaimed = true,
            ClaimedAt = DateTime.UtcNow,
            DeviceInfoId = deviceInfo.Id,
            IsActive = true,
            CreatedBy = "system",
        };
        deviceInfo.DeviceId = device.Id;
        _dbContext.DeviceInfos.Add(deviceInfo);
        _dbContext.Devices.Add(device);
        await _dbContext.SaveChangesAsync();
        return device;
    }


    private async Task TryDeletePunchFaceImageAsync(string? relativePath)
    {
        if (string.IsNullOrWhiteSpace(relativePath))
            return;

        try
        {
            await _fileStorageService.DeleteAsync(relativePath);
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Failed to delete punch face image at {Path}", relativePath);
        }
    }


    private async Task<string?> SavePunchFaceImageAsync(byte[] imageBytes, string employeeId, string? imageExt)
    {
        try
        {
            var ext = string.IsNullOrWhiteSpace(imageExt) ? ".jpg" : imageExt;
            var fileName =
                $"punch_{employeeId}_{DateTime.UtcNow:yyyyMMdd_HHmmss}_{Guid.NewGuid():N}{ext}";
            var uploadFolder = await GetStoreFolderAsync("uploads/face-verifications");
            using var ms = new MemoryStream(imageBytes);
            return await _fileStorageService.UploadAsync(ms, fileName, uploadFolder);
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Failed to save punch face image for {EmployeeId}", employeeId);
            return null;
        }
    }

    /// <summary>Ghi SitePhotoUrl trực tiếp SQL — EF từng không persist cột này dù file đã upload.</summary>
    private async Task<string> PersistSitePhotoUrlAsync(
        Guid recordId,
        Guid storeId,
        string storedPath,
        string? updatedBy)
    {
        var path = (NormalizeImagePathOrNull(storedPath) ?? storedPath.Trim()).Trim();
        if (path.Length > 500)
            path = path.Substring(path.Length - 500, 500);

        var rows = await _dbContext.Database.ExecuteSqlInterpolatedAsync($"""
            UPDATE "MobileAttendanceRecords"
            SET "SitePhotoUrl" = {path},
                "UpdatedAt" = {DateTime.UtcNow},
                "UpdatedBy" = {updatedBy}
            WHERE "Id" = {recordId} AND "StoreId" = {storeId} AND "Deleted" IS NULL
            """);

        if (rows == 0)
            _logger.LogWarning(
                "PersistSitePhotoUrl: no row updated for {RecordId} store {StoreId}",
                recordId, storeId);

        return path;
    }

    private async Task<string?> TrySaveSitePhotoBytesAsync(
        MobileAttendanceRecord record,
        string sitePhotoBase64)
    {
        var base64Data = sitePhotoBase64;
        if (base64Data.Contains(','))
            base64Data = base64Data.Split(',', 2)[1];

        var imageBytes = Convert.FromBase64String(base64Data);
        if (imageBytes.Length < 500)
            return null;

        var fileName =
            $"site_{record.OdooEmployeeId}_{DateTime.UtcNow:yyyyMMdd_HHmmss}_{Guid.NewGuid():N}.jpg";
        var uploadFolder = await GetStoreFolderAsync("uploads/mobile-site-photos");
        using var ms = new MemoryStream(imageBytes);
        return await _fileStorageService.UploadAsync(ms, fileName, uploadFolder);
    }

    /// <summary>Ảnh hiện trường chụp sau chấm — tạo/đảm bảo dòng chấm công thô liên kết MobileAttendanceRecordId.</summary>
    private async Task EnsureMobileRecordLinkedToRawAttendanceAsync(MobileAttendanceRecord record)
    {
        var linked = await _dbContext.AttendanceLogs
            .AnyAsync(a => a.MobileAttendanceRecordId == record.Id);
        if (linked)
            return;

        if (string.Equals(record.Status, "auto_approved", StringComparison.OrdinalIgnoreCase))
            await SyncMobileRecordToAttendanceLog(record);
    }

    /// <summary>


    /// Đồng bộ bản ghi chấm công mobile đã duyệt vào bảng AttendanceLogs chính


    /// để hiển thị trong báo cáo chấm công tổng hợp.


    /// </summary>


    private async Task<bool> SyncMobileRecordToAttendanceLog(MobileAttendanceRecord record)


    {


        try


        {


            // Chấm đi đường (2/3) ghi vào chấm công thô với AttendanceState riêng — không tính vào giờ ca.


            var mobileDevice = await GetOrCreateMobileDeviceForStoreAsync(record.StoreId);

            // Tìm DeviceUser qua Employee.ApplicationUserId == OdooEmployeeId
            Guid? deviceUserId = null;
            string pin = record.OdooEmployeeId;

            Employee? employee = null;
            if (Guid.TryParse(record.OdooEmployeeId, out var appUserId))
            {
                employee = await _dbContext.Employees
                    .Include(e => e.DeviceUsers)
                    .FirstOrDefaultAsync(e => e.StoreId == record.StoreId
                        && (e.ApplicationUserId == appUserId || e.Id == appUserId));
            }

            if (employee == null && !string.IsNullOrWhiteSpace(record.OdooEmployeeId))
            {
                employee = await _dbContext.Employees
                    .Include(e => e.DeviceUsers)
                    .FirstOrDefaultAsync(e => e.StoreId == record.StoreId
                        && e.EmployeeCode == record.OdooEmployeeId);
            }

            if (employee == null && Guid.TryParse(record.OdooEmployeeId, out var userIdForPin))
            {
                var appUser = await _dbContext.Users.AsNoTracking()
                    .FirstOrDefaultAsync(u => u.Id == userIdForPin);
                if (appUser != null)
                {
                    var phone = appUser.PhoneNumber?.Trim();
                    if (!string.IsNullOrEmpty(phone) && phone.Length <= 20)
                        pin = phone;
                    else
                        pin = $"U{userIdForPin:N}"[..20];
                }
            }

            if (employee != null)
            {
                pin = employee.EmployeeCode ?? record.OdooEmployeeId;

                var deviceUser = employee.DeviceUsers
                    .FirstOrDefault(du => du.DeviceId == mobileDevice.Id);

                if (deviceUser == null)
                    deviceUser = employee.DeviceUsers.FirstOrDefault();

                if (deviceUser == null)
                {
                    deviceUser = new DeviceUser
                    {
                        Id = Guid.NewGuid(),
                        Pin = pin.Length > 20 ? pin[..20] : pin,
                        Name = record.EmployeeName,
                        DeviceId = mobileDevice.Id,
                        EmployeeId = employee.Id,
                        IsActive = true,
                        CreatedBy = "system",
                    };
                    _dbContext.DeviceUsers.Add(deviceUser);
                    await _dbContext.SaveChangesAsync();
                }

                deviceUserId = deviceUser.Id;
                pin = deviceUser.Pin;
            }

            if (deviceUserId == null && !string.IsNullOrWhiteSpace(pin))
            {
                var existingDu = await _dbContext.DeviceUsers
                    .FirstOrDefaultAsync(du =>
                        du.DeviceId == mobileDevice.Id && du.Pin == pin);
                if (existingDu != null)
                {
                    deviceUserId = existingDu.Id;
                }
                else
                {
                    var newDu = new DeviceUser
                    {
                        Id = Guid.NewGuid(),
                        Pin = pin.Length > 20 ? pin[..20] : pin,
                        Name = string.IsNullOrWhiteSpace(record.EmployeeName)
                            ? pin
                            : record.EmployeeName,
                        DeviceId = mobileDevice.Id,
                        EmployeeId = employee?.Id,
                        IsActive = true,
                        CreatedBy = "system",
                    };
                    _dbContext.DeviceUsers.Add(newDu);
                    await _dbContext.SaveChangesAsync();
                    deviceUserId = newDu.Id;
                }
            }

            if (pin.Length > 20) pin = pin[..20];

            var verifyMode = record.VerifyMethod switch
            {
                "face" or "face_gps" or "face_wifi" or "face_gps_wifi" => VerifyModes.Face,
                _ => VerifyModes.Manual,
            };

            var isTravel = record.PunchType is 2 or 3;
            var resolvedState = await ResolveMobileAttendanceStateAsync(employee, record.PunchType);
            var travelNote = record.PunchType == 2
                ? "Mobile đi đường: Bắt đầu đi"
                : "Mobile đi đường: Đến điểm làm";
            var plainNote = $"Mobile: {record.VerifyMethod}";
            // Truncate giây — khớp UX_Attendance_Device_Pin_Time (tránh lệch ticks/Kind).
            var punchTime = new DateTime(
                record.PunchTime.Year, record.PunchTime.Month, record.PunchTime.Day,
                record.PunchTime.Hour, record.PunchTime.Minute, record.PunchTime.Second,
                DateTimeKind.Unspecified);
            var punchTimeEnd = punchTime.AddSeconds(1);

            // Đã sync theo MobileAttendanceRecordId → cập nhật metadata/giờ.
            var linked = await _dbContext.AttendanceLogs.AsTracking()
                .FirstOrDefaultAsync(a => a.MobileAttendanceRecordId == record.Id);
            if (linked != null)
            {
                if (linked.AttendanceTime != punchTime)
                {
                    var clashAtNewTime = await _dbContext.AttendanceLogs.AnyAsync(a =>
                        a.Id != linked.Id
                        && a.DeviceId == mobileDevice.Id
                        && a.PIN == pin
                        && a.AttendanceTime >= punchTime
                        && a.AttendanceTime < punchTimeEnd);
                    if (!clashAtNewTime)
                        linked.AttendanceTime = punchTime;
                }
                linked.AttendanceState = resolvedState;
                linked.VerifyMode = verifyMode;
                if (deviceUserId.HasValue) linked.EmployeeId = deviceUserId;
                if (isTravel)
                {
                    linked.WorkCode = "TRAVEL";
                    linked.Note = travelNote;
                }
                else if (string.IsNullOrWhiteSpace(linked.Note))
                {
                    linked.Note = plainNote;
                }
                await _dbContext.SaveChangesAsync();
            }
            else
            {
                // Trùng UX_Attendance_Device_Pin_Time → gắn bản ghi mobile, không insert mới.
                var existingSameKey = await _dbContext.AttendanceLogs.AsTracking()
                    .FirstOrDefaultAsync(a =>
                        a.DeviceId == mobileDevice.Id
                        && a.PIN == pin
                        && a.AttendanceTime >= punchTime
                        && a.AttendanceTime < punchTimeEnd);
                if (existingSameKey != null)
                {
                    existingSameKey.MobileAttendanceRecordId = record.Id;
                    existingSameKey.AttendanceState = resolvedState;
                    existingSameKey.VerifyMode = verifyMode;
                    existingSameKey.AttendanceTime = punchTime;
                    if (deviceUserId.HasValue) existingSameKey.EmployeeId = deviceUserId;
                    if (isTravel)
                    {
                        existingSameKey.WorkCode = "TRAVEL";
                        existingSameKey.Note = travelNote;
                    }
                    else if (string.IsNullOrWhiteSpace(existingSameKey.Note))
                    {
                        existingSameKey.Note = plainNote;
                    }
                    await _dbContext.SaveChangesAsync();
                }
                else
                {
                    var newLog = new Attendance
                    {
                        Id = Guid.NewGuid(),
                        DeviceId = mobileDevice.Id,
                        EmployeeId = deviceUserId,
                        PIN = pin,
                        VerifyMode = verifyMode,
                        AttendanceState = resolvedState,
                        AttendanceTime = punchTime,
                        WorkCode = isTravel ? "TRAVEL" : null,
                        Note = isTravel ? travelNote : plainNote,
                        MobileAttendanceRecordId = record.Id,
                    };
                    _dbContext.AttendanceLogs.Add(newLog);
                    try
                    {
                        await _dbContext.SaveChangesAsync();
                    }
                    catch (DbUpdateException)
                    {
                        // Race / lệch thời gian → gắn vào bản ghi đã có.
                        _dbContext.ChangeTracker.Clear();
                        var raced = await _dbContext.AttendanceLogs.AsTracking()
                            .FirstOrDefaultAsync(a =>
                                a.DeviceId == mobileDevice.Id
                                && a.PIN == pin
                                && a.AttendanceTime >= punchTime
                                && a.AttendanceTime < punchTimeEnd);
                        if (raced == null) throw;
                        raced.MobileAttendanceRecordId = record.Id;
                        raced.AttendanceState = resolvedState;
                        raced.VerifyMode = verifyMode;
                        raced.AttendanceTime = punchTime;
                        if (deviceUserId.HasValue) raced.EmployeeId = deviceUserId;
                        if (isTravel)
                        {
                            raced.WorkCode = "TRAVEL";
                            raced.Note = travelNote;
                        }
                        await _dbContext.SaveChangesAsync();
                    }
                }
            }

            Attendance? attendanceForNotify = await _dbContext.AttendanceLogs
                .FirstOrDefaultAsync(a => a.MobileAttendanceRecordId == record.Id);
            if (attendanceForNotify == null)
            {
                _logger.LogWarning(
                    "Sync mobile {MobileRecordId}: no AttendanceLog after upsert",
                    record.Id);
                return false;
            }
            var attendance = attendanceForNotify;

            // Send real-time notification for mobile attendance


            try


            {


                var deviceUser = deviceUserId.HasValue


                    ? await _dbContext.DeviceUsers


                        .Include(du => du.Employee)


                        .FirstOrDefaultAsync(du => du.Id == deviceUserId.Value)


                    : null;


            // Travel punches already notify the employee + managers via travel-specific
            // messages above; skip generic "Chấm công" fan-out to avoid duplicate FCM.
            if (!isTravel)
            {
                await _attendanceNotificationService.NotifyNewAttendanceAsync(
                    attendance, mobileDevice, deviceUser, record.EmployeeName,
                    branchLabel: record.LocationName);
            }


            }


            catch (Exception notifEx)


            {


                _logger.LogError(notifEx, "Failed to send mobile attendance notification for {AttendanceId}", attendance.Id);


            }





            _logger.LogInformation("Synced mobile record {MobileRecordId} → AttendanceLog {AttendanceId}",


                record.Id, attendance.Id);

            // Tự tạo phiếu phạt đi trễ / về sớm / tái phạm từ chấm công mobile (không áp dụng chấm đi đường).
            if (!isTravel)
            {
                try
                {
                    await _attendanceService.UpdateShiftAttendancesAsync(
                        new[] { attendance }, mobileDevice);
                }
                catch (Exception penaltyEx)
                {
                    _logger.LogError(penaltyEx,
                        "Failed to auto-create penalty ticket for mobile attendance {AttendanceId}",
                        attendance.Id);
                }
            }

            return true;


        }


        catch (Exception ex)


        {


            _logger.LogError(ex, "Failed to sync mobile record {MobileRecordId} to AttendanceLogs", record.Id);

            try { _dbContext.ChangeTracker.Clear(); } catch { /* ignore */ }

            return false;


        }


    }


    private static AttendanceStates MapMobilePunchTypeToAttendanceState(int punchType) => punchType switch
    {
        0 => AttendanceStates.CheckIn,
        1 => AttendanceStates.CheckOut,
        2 => AttendanceStates.TravelStart,
        3 => AttendanceStates.TravelArrive,
        4 => AttendanceStates.MealOut,
        5 => AttendanceStates.MealIn,
        _ => AttendanceStates.CheckIn,
    };

    /// <summary>
    /// Mode "once": mọi chấm vào/ra thường → CheckIn (1 lần/ca; giờ ra = hết ca trên bảng công).
    /// </summary>
    private async Task<AttendanceStates> ResolveMobileAttendanceStateAsync(Employee? employee, int punchType)
    {
        var state = MapMobilePunchTypeToAttendanceState(punchType);
        if (employee == null) return state;
        if (state is not (AttendanceStates.CheckIn or AttendanceStates.CheckOut)) return state;

        var versions = await _dbContext.EmployeeBenefits.AsNoTracking()
            .Include(eb => eb.Benefit)
            .Where(eb => eb.EmployeeId == employee.Id && eb.Deleted == null)
            .ToListAsync();
        var mode = BenefitTimeline.PickCurrent(versions, BenefitTimeline.VnToday())?.Benefit?.AttendanceMode;
        if (string.Equals(mode, "once", StringComparison.OrdinalIgnoreCase))
            return AttendanceStates.CheckIn;
        return state;
    }


}





// ==================== REQUEST DTOs ====================





public class FaceRegistrationRequest
{
    public string EmployeeId { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string? EmployeeCode { get; set; }
    public List<string> FaceImages { get; set; } = new();
}





public class UpdateMobileSettingsRequest


{


    public bool? EnableFaceId { get; set; }


    public bool? EnableGps { get; set; }


    public bool? EnableWifi { get; set; }


    public string? VerificationMode { get; set; }


    public bool? EnableLivenessDetection { get; set; }


    public double? GpsRadiusMeters { get; set; }


    public double? MinFaceMatchScore { get; set; }


    public bool? AutoApproveInRange { get; set; }


    public bool? AllowManualApproval { get; set; }
    public bool? AutoApproveNewDevices { get; set; }


    public int? MaxPunchesPerDay { get; set; }


    public bool? RequirePhotoProof { get; set; }


    public int? MaxPhotosPerRegistration { get; set; }


    public int? MinPunchIntervalMinutes { get; set; }


}





public class WorkLocationRequest


{


    public string Name { get; set; } = string.Empty;


    public string? Address { get; set; }


    public double Latitude { get; set; }


    public double Longitude { get; set; }


    public double Radius { get; set; } = 100;


    public bool AutoApproveInRange { get; set; } = true;


    public string? WifiSsid { get; set; }


    public string? WifiBssid { get; set; }


    public string? AllowedIpRange { get; set; }


}





public class AuthorizeDeviceRequest


{


    public string DeviceId { get; set; } = string.Empty;


    public string DeviceName { get; set; } = string.Empty;


    public string? DeviceModel { get; set; }


    public string? OsVersion { get; set; }


    public string? EmployeeId { get; set; }


    public string? EmployeeName { get; set; }


    public bool CanUseFaceId { get; set; } = true;


    public bool CanUseGps { get; set; } = true;


    public bool AllowOutsideCheckIn { get; set; } = false;


    public bool AllowTravelCheckIn { get; set; } = false;


    public bool RequirePhotoProof { get; set; } = false;


}





public class SetDeviceRequirePhotoProofRequest
{
    public bool RequirePhotoProof { get; set; }
}

public class SetDeviceAllowOutsideCheckInRequest
{
    public bool AllowOutsideCheckIn { get; set; }
}

public class SetDeviceAllowTravelCheckInRequest
{
    public bool AllowTravelCheckIn { get; set; }
}

public class MobilePunchRequest


{


    public string EmployeeId { get; set; } = string.Empty;


    public string? EmployeeName { get; set; }


    public int PunchType { get; set; }


    public double? Latitude { get; set; }


    public double? Longitude { get; set; }


    public string? FaceImageUrl { get; set; }


    public double? FaceMatchScore { get; set; }


    public string? DeviceId { get; set; }


    public DateTime? PunchTime { get; set; }


    public string? WifiSsid { get; set; }


    public string? WifiBssid { get; set; }


    // Anti-spoof: client-side active liveness result (blink challenge).
    // When settings.EnableLivenessDetection = true, the fast-path requires
    // this to be true; otherwise server falls back to its own comparison.
    public bool LivenessPassed { get; set; }


    /// <summary>On-device matcher: "tflite" (trusted fast path), "mlkit", "server", etc.</summary>
    public string? ClientFaceEngine { get; set; }

    /// <summary>Ảnh hiện trường (tùy chọn) gửi kèm punch hoặc upload sau.</summary>
    public string? SitePhotoBase64 { get; set; }

    /// <summary>Lý do chấm ngoài vị trí công ty</summary>
    public string? OutsideReason { get; set; }

    /// <summary>Độ chính xác GPS (m)</summary>
    public double? GpsAccuracy { get; set; }


}


public class MobileSitePhotoRequest
{
    public string? SitePhotoBase64 { get; set; }
}

public class MobileSitePhotoUploadRequest
{
    public string? RecordId { get; set; }
    public string? SitePhotoBase64 { get; set; }
}





public class ApproveRequest


{


    public bool Approved { get; set; }


    public string? RejectionReason { get; set; }


}





public class VerifyFaceRequest


{


    public string EmployeeId { get; set; } = string.Empty;


    public string FaceImage { get; set; } = string.Empty;


}





public class RegisterDeviceWithFaceRequest


{


    public string DeviceId { get; set; } = string.Empty;


    public string DeviceName { get; set; } = string.Empty;


    public string? DeviceModel { get; set; }


    public string? OsVersion { get; set; }


    public string EmployeeId { get; set; } = string.Empty;


    public string EmployeeName { get; set; } = string.Empty;


    public List<string> FaceImages { get; set; } = new();


    public string? WifiBssid { get; set; }


    /// <summary>Danh sách Id vị trí/chi nhánh (Guid string) NV chọn khi đăng ký.</summary>
    public List<string>? SelectedWorkLocationIds { get; set; }


}





public class DeviceChangeRequestDto


{


    public string EmployeeId { get; set; } = string.Empty;


    public string EmployeeName { get; set; } = string.Empty;


    public string NewDeviceId { get; set; } = string.Empty;


    public string NewDeviceName { get; set; } = string.Empty;


    public string? NewDeviceModel { get; set; }


    public string? NewOsVersion { get; set; }


    public string? NewWifiBssid { get; set; }


    public List<string> FaceImages { get; set; } = new();


    public string? Reason { get; set; }


    /// <summary>Danh sách Id vị trí/chi nhánh (Guid string) NV chọn khi đổi máy.</summary>
    public List<string>? SelectedWorkLocationIds { get; set; }


}





internal class FaceRegistrationInfo


{


    public List<string> FaceImages { get; set; } = new();


    public bool IsVerified { get; set; }


    public DateTime? RegisteredAt { get; set; }


}

public class UpdateMobileAttendanceRecordRequest
{
    public DateTime? PunchTime { get; set; }
    public string? Note { get; set; }
}

public class ManualTravelAttendanceRequest
{
    public string? EmployeeId { get; set; }
    public DateTime? StartTime { get; set; }
    public DateTime? ArriveTime { get; set; }
    public string? Note { get; set; }
    /// <summary>Gắn vào phiếu Bắt đầu đi đã có (chỉ tạo Đến điểm làm).</summary>
    public string? ExistingStartRecordId { get; set; }
    /// <summary>Gắn vào phiếu Đến điểm làm đã có (chỉ tạo Bắt đầu đi).</summary>
    public string? ExistingArriveRecordId { get; set; }
}






