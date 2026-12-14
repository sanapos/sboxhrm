using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Danh sách / nhả thiết bị đăng nhập (web, app, POS) theo hạn mức gói.</summary>
[ApiController]
[Route("api/store/access-devices")]
[Authorize]
public class StoreAccessDevicesController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public record AccessDeviceDto(
        Guid Id,
        string DeviceKey,
        string Platform,
        string? DeviceName,
        Guid? UserId,
        string? UserName,
        DateTime LastSeenAt,
        bool IsThisDevice,
        // Các app SBOX đã dùng máy này (một máy nhiều app = một suất).
        List<AccessDeviceAppDto> Apps);

    public record AccessDeviceAppDto(string Name, string Platform);

    [HttpGet]
    [RequireAnyModulePermission(ModulePermissionAction.View, "SettingsHub", "SystemSettings", "UserManagement")]
    public async Task<ActionResult<AppResponse<object>>> List([FromQuery] string? deviceKey, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var (used, max, unlimited) = await StorePackageHelper.GetAccessDeviceQuotaAsync(db, storeId, ct);

        var myKey = (deviceKey ?? "").Trim();
        if (myKey.Length > 80) myKey = myKey[..80];

        // Dòng khóa cũ đã gộp vào khóa chung của máy (MergedIntoKey) không hiện riêng.
        var rows = await db.StoreAccessDevices.AsNoTracking()
            .Where(d => d.StoreId == storeId && d.MergedIntoKey == null)
            .OrderByDescending(d => d.LastSeenAt)
            .Select(d => new
            {
                d.Id,
                d.DeviceKey,
                d.Platform,
                d.DeviceName,
                d.UserId,
                d.LastSeenAt,
                d.Apps,
            })
            .ToListAsync(ct);
        // App gửi khóa máy hiện tại; khóa đó có thể là khóa cũ đã gộp → «máy này» là dòng của khóa chung.
        if (myKey.Length > 0 && rows.All(r => r.DeviceKey != myKey))
        {
            var into = await db.StoreAccessDevices.AsNoTracking()
                .IgnoreQueryFilters()
                .Where(d => d.StoreId == storeId && d.DeviceKey == myKey && d.MergedIntoKey != null)
                .Select(d => d.MergedIntoKey)
                .FirstOrDefaultAsync(ct);
            if (!string.IsNullOrEmpty(into)) myKey = into;
        }

        var userIds = rows.Where(r => r.UserId.HasValue).Select(r => r.UserId!.Value).Distinct().ToList();
        var names = new Dictionary<Guid, string>();
        if (userIds.Count > 0)
        {
            var userRows = await db.Users.AsNoTracking()
                .Where(u => userIds.Contains(u.Id))
                .Select(u => new { u.Id, u.FirstName, u.LastName, u.Email, u.UserName })
                .ToListAsync(ct);
            foreach (var u in userRows)
            {
                var full = $"{u.LastName} {u.FirstName}".Trim();
                names[u.Id] = !string.IsNullOrWhiteSpace(full)
                    ? full
                    : (u.Email ?? u.UserName ?? "");
            }
        }

        var items = rows.Select(r => new AccessDeviceDto(
            r.Id,
            r.DeviceKey.Length <= 6 ? r.DeviceKey : "…" + r.DeviceKey[^6..],
            r.Platform,
            r.DeviceName,
            r.UserId,
            r.UserId.HasValue && names.TryGetValue(r.UserId.Value, out var n) ? n : null,
            r.LastSeenAt,
            myKey.Length > 0 && string.Equals(r.DeviceKey, myKey, StringComparison.Ordinal),
            AppsOf(r.Apps, r.DeviceName, r.Platform))).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            used,
            max,
            unlimited,
            items,
        }));
    }

    static List<AccessDeviceAppDto> AppsOf(string? apps, string? deviceName, string platform)
    {
        var list = StorePackageHelper.ParseApps(apps).Select(a => new AccessDeviceAppDto(a.Name, a.Platform)).ToList();
        // Dòng cũ (trước khi ghi danh sách app): một app theo tên / nền tảng của dòng.
        if (list.Count == 0) list.Add(new AccessDeviceAppDto(deviceName ?? "", platform));
        return list;
    }

    [HttpDelete("{id:guid}")]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "SettingsHub", "SystemSettings", "UserManagement")]
    public async Task<ActionResult<AppResponse<object>>> Release(Guid id, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var row = await db.StoreAccessDevices.AsTracking()
            .FirstOrDefaultAsync(d => d.Id == id && d.StoreId == storeId, ct);
        if (row == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy thiết bị"));

        var now = DateTime.UtcNow;
        row.IsActive = false;
        row.Deleted = now;
        row.DeletedBy = CurrentUserEmail ?? CurrentUserId.ToString();
        row.UpdatedAt = now;
        row.UpdatedBy = CurrentUserEmail;
        // Khóa cũ của các app khác trên cùng máy đã gộp vào dòng này cũng bị gỡ (app bản cũ phải đăng nhập lại).
        var merged = await db.StoreAccessDevices.AsTracking()
            .Where(d => d.StoreId == storeId && d.MergedIntoKey == row.DeviceKey)
            .ToListAsync(ct);
        foreach (var m in merged)
        {
            m.Deleted = now;
            m.DeletedBy = row.DeletedBy;
            m.UpdatedAt = now;
        }
        var keys = merged.Select(m => m.DeviceKey).Append(row.DeviceKey).ToList();
        // Máy bị thu hồi không nhận thông báo đẩy nữa.
        var tokens = await db.UserDeviceTokens.AsTracking().Where(t => t.DeviceKey != null && keys.Contains(t.DeviceKey)).ToListAsync(ct);
        if (tokens.Count > 0) db.UserDeviceTokens.RemoveRange(tokens);
        await db.SaveChangesAsync(ct);

        var (used, max, unlimited) = await StorePackageHelper.GetAccessDeviceQuotaAsync(db, storeId, ct);
        return Ok(AppResponse<object>.Success(new
        {
            released = true,
            id,
            used,
            max,
            unlimited,
        }));
    }
}
