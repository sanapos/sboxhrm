using Microsoft.AspNetCore.Authorization;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Notifications;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/notification-preferences")]
public class NotificationPreferencesController(
    IRepository<NotificationCategory> categoryRepository,
    IRepository<NotificationPreference> preferenceRepository,
    ZKTecoDbContext db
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
    /// Lấy thiết lập nhận thông báo của user hiện tại.
    /// </summary>
    /// <param name="split">true: «Bán hàng» trả thành 4 nhóm con. App bản cũ không gửi → vẫn một dòng «pos», bật khi còn ít nhất một nhóm con bật.</param>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Thiết lập nhận thông báo của chính mình: không cần quyền «Thiết lập thông báo».
    public async Task<ActionResult<AppResponse<List<NotificationPreferenceDto>>>> GetPreferences([FromQuery] bool split = false)
    {
        var categories = (await categoryRepository.GetAllAsync(
            filter: c => c.StoreId == null || c.StoreId == CurrentStoreId,
            orderBy: q => q.OrderBy(c => c.DisplayOrder))).ToList();
        // Mỗi nhóm một dòng hiệu lực: dòng của cửa hàng thắng dòng chung (StoreId null), rồi dòng sửa gần nhất.
        var saved = PickPrimary(await MyRowsAsync(), CurrentStoreId);
        var topics = NotificationTopics.From(categories);
        var off = await NotificationMutes.OwnerOffAsync(db, CurrentStoreId, CurrentUserId, topics.Select(t => t.Code));

        var dtos = split
            ? topics.Select(t => new NotificationPreferenceDto
            {
                CategoryCode = t.Code,
                CategoryDisplayName = t.Name,
                CategoryDescription = t.Description,
                CategoryIcon = t.Icon,
                DisplayOrder = t.Order,
                IsEnabled = IsOn(saved, t.Code, t.DefaultEnabled),
                LockedOff = off.Contains(t.Code)
            }).ToList()
            : categories.Select(c => new NotificationPreferenceDto
            {
                CategoryCode = c.Code,
                CategoryDisplayName = c.DisplayName,
                CategoryDescription = c.Description,
                CategoryIcon = c.Icon,
                DisplayOrder = c.DisplayOrder,
                IsEnabled = c.Code == PosParent ? AnyPosOn(saved, c.DefaultEnabled) : IsOn(saved, c.Code, c.DefaultEnabled),
                LockedOff = c.Code == PosParent
                    ? NotificationCategoryCodes.PosTopics.All(off.Contains)
                    : off.Contains(c.Code)
            }).ToList();

        return Ok(AppResponse<List<NotificationPreferenceDto>>.Success(dtos));
    }

    /// <summary>
    /// Cập nhật thiết lập nhận thông báo (loại không gửi lên giữ nguyên).
    /// </summary>
    [HttpPut]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Thiết lập nhận thông báo của chính mình: không cần quyền «Thiết lập thông báo».
    public async Task<ActionResult<AppResponse<List<NotificationPreferenceDto>>>> UpdatePreferences(
        [FromBody] UpdateNotificationPreferencesRequest request, [FromQuery] bool split = false)
    {
        // Khóa theo mã đã chuẩn hóa (trước đây khóa theo mã thô nhưng tra theo mã chuẩn → không thấy dòng cũ, thêm
        // dòng trùng; mã có cả dòng chung lẫn dòng cửa hàng → ToDictionary ném lỗi 500).
        var saved = PickPrimary(await MyRowsAsync(), CurrentStoreId);

        foreach (var item in request.Preferences)
        {
            var code = NotificationCategoryCodes.Topic(item.CategoryCode) ?? item.CategoryCode;
            if (code == PosParent)
            {
                // App bản cũ gửi lại mọi loại mỗi lần bật / tắt một loại: chỉ áp cho cả 4 nhóm con khi công tắc «Bán hàng» thật sự
                // đổi, không thì bật / tắt mục khác làm mất phần đã chọn riêng ở app mới.
                if (AnyPosOn(saved, true) == item.IsEnabled) continue;
                foreach (var topic in NotificationCategoryCodes.PosTopics.Where(saved.ContainsKey))
                    await SetAsync(topic, item.IsEnabled);
            }
            await SetAsync(code, item.IsEnabled);
        }

        return await GetPreferences(split);

        async Task SetAsync(string code, bool on)
        {
            if (saved.TryGetValue(code, out var existing))
            {
                if (existing.IsEnabled == on) return;
                existing.IsEnabled = on;
                existing.UpdatedAt = DateTime.UtcNow;
                await preferenceRepository.UpdateAsync(existing);
                return;
            }
            var added = new NotificationPreference
            {
                Id = Guid.NewGuid(),
                UserId = CurrentUserId,
                CategoryCode = code,
                IsEnabled = on,
                StoreId = CurrentStoreId
            };
            await preferenceRepository.AddAsync(added);
            saved[code] = added; // cùng mã gửi 2 lần trong một yêu cầu không thêm 2 dòng
        }
    }

    const string PosParent = "pos";

    Task<List<NotificationPreference>> MyRowsAsync() => preferenceRepository.GetAllAsync(
        filter: p => p.UserId == CurrentUserId && (p.StoreId == null || p.StoreId == CurrentStoreId));

    /// <summary>Nhóm con của «Bán hàng» chưa chọn riêng thì theo công tắc «Bán hàng» của app bản cũ.</summary>
    internal static bool IsOn(IReadOnlyDictionary<string, NotificationPreference> saved, string code, bool byDefault) =>
        saved.TryGetValue(code, out var own) ? own.IsEnabled
        : NotificationCategoryCodes.ParentTopic(code) is { } parent && saved.TryGetValue(parent, out var all) ? all.IsEnabled
        : byDefault;

    internal static bool AnyPosOn(IReadOnlyDictionary<string, NotificationPreference> saved, bool byDefault) =>
        NotificationCategoryCodes.PosTopics.Any(t => IsOn(saved, t, byDefault));

    /// <summary>
    /// Một dòng thiết lập cho mỗi nhóm (mã đã chuẩn hóa): ưu tiên dòng của cửa hàng hiện tại, rồi dòng sửa / tạo gần
    /// nhất. Dữ liệu cũ có dòng trùng vẫn đọc / ghi được.
    /// </summary>
    internal static Dictionary<string, NotificationPreference> PickPrimary(
        IEnumerable<NotificationPreference> rows, Guid? storeId) =>
        rows.GroupBy(p => NotificationCategoryCodes.Topic(p.CategoryCode) ?? p.CategoryCode,
                StringComparer.OrdinalIgnoreCase)
            .ToDictionary(
                g => g.Key,
                g => g.OrderBy(p => storeId != null && p.StoreId == storeId ? 0 : 1)
                    .ThenByDescending(p => p.UpdatedAt ?? p.CreatedAt)
                    .First(),
                StringComparer.OrdinalIgnoreCase);
}

