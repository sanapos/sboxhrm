using Microsoft.AspNetCore.Authorization;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Notifications;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/notification-preferences")]
public class NotificationPreferencesController(
    IRepository<NotificationCategory> categoryRepository,
    IRepository<NotificationPreference> preferenceRepository
) : AuthenticatedControllerBase
{
    /// <summary>
    /// Lấy danh sách nhóm thông báo
    /// </summary>
    [HttpGet("categories")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Thiết lập nhận thông báo của chính mình: không cần quyền «Thiết lập thông báo».
    public async Task<ActionResult<AppResponse<List<NotificationCategoryDto>>>> GetCategories()
    {
        var categories = await categoryRepository.GetAllAsync(
            filter: c => c.StoreId == null || c.StoreId == CurrentStoreId,
            orderBy: q => q.OrderBy(c => c.DisplayOrder));

        var dtos = categories.Select(c => new NotificationCategoryDto
        {
            Id = c.Id,
            Code = c.Code,
            DisplayName = c.DisplayName,
            Description = c.Description,
            Icon = c.Icon,
            DisplayOrder = c.DisplayOrder,
            IsSystem = c.IsSystem,
            DefaultEnabled = c.DefaultEnabled
        }).ToList();

        return Ok(AppResponse<List<NotificationCategoryDto>>.Success(dtos));
    }

    /// <summary>
    /// Lấy thiết lập nhận thông báo của user hiện tại
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Thiết lập nhận thông báo của chính mình: không cần quyền «Thiết lập thông báo».
    public async Task<ActionResult<AppResponse<List<NotificationPreferenceDto>>>> GetPreferences()
    {
        var categories = await categoryRepository.GetAllAsync(
            filter: c => c.StoreId == null || c.StoreId == CurrentStoreId,
            orderBy: q => q.OrderBy(c => c.DisplayOrder));

        var preferences = await preferenceRepository.GetAllAsync(
            filter: p => p.UserId == CurrentUserId && (p.StoreId == null || p.StoreId == CurrentStoreId));

        // Mỗi nhóm một dòng hiệu lực: dòng của cửa hàng thắng dòng chung (StoreId null), rồi dòng sửa gần nhất.
        var prefDict = PickPrimary(preferences, CurrentStoreId)
            .ToDictionary(kv => kv.Key, kv => kv.Value.IsEnabled, StringComparer.OrdinalIgnoreCase);

        var dtos = categories.Select(c => new NotificationPreferenceDto
        {
            CategoryCode = c.Code,
            CategoryDisplayName = c.DisplayName,
            CategoryDescription = c.Description,
            CategoryIcon = c.Icon,
            DisplayOrder = c.DisplayOrder,
            IsEnabled = prefDict.TryGetValue(c.Code, out var enabled) ? enabled : c.DefaultEnabled
        }).ToList();

        return Ok(AppResponse<List<NotificationPreferenceDto>>.Success(dtos));
    }

    /// <summary>
    /// Cập nhật thiết lập nhận thông báo
    /// </summary>
    [HttpPut]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Thiết lập nhận thông báo của chính mình: không cần quyền «Thiết lập thông báo».
    public async Task<ActionResult<AppResponse<List<NotificationPreferenceDto>>>> UpdatePreferences(
        [FromBody] UpdateNotificationPreferencesRequest request)
    {
        var storeId = CurrentStoreId;

        // Pre-load all existing preferences to avoid N+1
        var existingPrefs = await preferenceRepository.GetAllAsync(
            p => p.UserId == CurrentUserId && (p.StoreId == null || p.StoreId == storeId));
        // Khóa theo mã đã chuẩn hóa (trước đây khóa theo mã thô nhưng tra theo mã chuẩn → không thấy dòng cũ, thêm
        // dòng trùng; mã có cả dòng chung lẫn dòng cửa hàng → ToDictionary ném lỗi 500).
        var existingMap = PickPrimary(existingPrefs, storeId);

        foreach (var item in request.Preferences)
        {
            var categoryCode = NotificationCategoryCodes.Normalize(item.CategoryCode) ?? item.CategoryCode;
            if (existingMap.TryGetValue(categoryCode, out var existing))
            {
                if (existing.IsEnabled == item.IsEnabled) continue;
                existing.IsEnabled = item.IsEnabled;
                existing.UpdatedAt = DateTime.UtcNow;
                await preferenceRepository.UpdateAsync(existing);
            }
            else
            {
                var added = new NotificationPreference
                {
                    Id = Guid.NewGuid(),
                    UserId = CurrentUserId,
                    CategoryCode = categoryCode,
                    IsEnabled = item.IsEnabled,
                    StoreId = storeId
                };
                await preferenceRepository.AddAsync(added);
                existingMap[categoryCode] = added; // cùng mã gửi 2 lần trong một yêu cầu không thêm 2 dòng
            }
        }

        return await GetPreferences();
    }

    /// <summary>
    /// Một dòng thiết lập cho mỗi nhóm (mã đã chuẩn hóa): ưu tiên dòng của cửa hàng hiện tại, rồi dòng sửa / tạo gần
    /// nhất. Dữ liệu cũ có dòng trùng vẫn đọc / ghi được.
    /// </summary>
    internal static Dictionary<string, NotificationPreference> PickPrimary(
        IEnumerable<NotificationPreference> rows, Guid? storeId) =>
        rows.GroupBy(p => NotificationCategoryCodes.Normalize(p.CategoryCode) ?? p.CategoryCode,
                StringComparer.OrdinalIgnoreCase)
            .ToDictionary(
                g => g.Key,
                g => g.OrderBy(p => storeId != null && p.StoreId == storeId ? 0 : 1)
                    .ThenByDescending(p => p.UpdatedAt ?? p.CreatedAt)
                    .First(),
                StringComparer.OrdinalIgnoreCase);
}

