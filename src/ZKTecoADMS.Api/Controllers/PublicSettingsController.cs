using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.SystemAdmin;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Public endpoints for app settings (no authentication required)
/// </summary>
[ApiController]
[Route("api/[controller]")]
public class PublicSettingsController : ControllerBase
{
    private readonly ZKTecoDbContext _dbContext;
    private readonly ILogger<PublicSettingsController> _logger;
    private readonly ICacheService _cache;

    public PublicSettingsController(
        ZKTecoDbContext dbContext,
        ILogger<PublicSettingsController> logger,
        ICacheService cache)
    {
        _dbContext = dbContext;
        _logger = logger;
        _cache = cache;
    }

    /// <summary>
    /// Lấy tất cả public settings
    /// </summary>
    [HttpGet]
    public async Task<ActionResult<AppResponse<PublicAppSettingsResponse>>> GetPublicSettings()
    {
        try
        {
            var settings = await _cache.GetOrCreateAsync("public_settings", async () =>
            {
                // Chỉ lấy thiết lập CẤP HỆ THỐNG (StoreId = null) — đây là các khóa dùng cho trang chủ,
                // trang đăng nhập, SEO… Thiết lập riêng của từng cửa hàng (vd «overtime_rate» trong
                // thiết lập lương) cũng được ghi với IsPublic = true nên nếu không lọc theo StoreId thì
                // nhiều cửa hàng sẽ cho nhiều dòng cùng Key và ToDictionary ném ArgumentException.
                var rows = await _dbContext.AppSettings
                    .AsNoTracking()
                    .Where(s => s.IsPublic && s.StoreId == null)
                    .Select(s => new { s.Key, s.Value, s.LastModified, s.CreatedAt })
                    .ToListAsync();

                // Phòng xa dữ liệu cũ còn dòng trùng Key: lấy dòng được cập nhật gần nhất
                // (LastModified, nếu chưa sửa thì CreatedAt).
                return rows
                    .GroupBy(s => s.Key)
                    .ToDictionary(
                        g => g.Key,
                        g => g.OrderByDescending(s => s.LastModified ?? s.CreatedAt).First().Value);
            },
                TimeSpan.FromMinutes(10)) ?? new Dictionary<string, string?>();

            var response = new PublicAppSettingsResponse(
                // General
                settings.GetValueOrDefault(AppSettingKeys.CompanyLogo),
                settings.GetValueOrDefault(AppSettingKeys.CompanyName),
                settings.GetValueOrDefault(AppSettingKeys.CompanyAddress),
                settings.GetValueOrDefault(AppSettingKeys.CompanyDescription),
                
                // Contact
                settings.GetValueOrDefault(AppSettingKeys.FeedbackEmail),
                settings.GetValueOrDefault(AppSettingKeys.TechnicalSupportPhone),
                settings.GetValueOrDefault(AppSettingKeys.TechnicalSupportEmail),
                settings.GetValueOrDefault(AppSettingKeys.SalesPhone),
                settings.GetValueOrDefault(AppSettingKeys.SalesEmail),
                
                // Social
                settings.GetValueOrDefault(AppSettingKeys.FacebookUrl),
                settings.GetValueOrDefault(AppSettingKeys.YoutubeUrl),
                settings.GetValueOrDefault(AppSettingKeys.ZaloUrl),
                settings.GetValueOrDefault(AppSettingKeys.WebsiteUrl),

                // Footer
                settings.GetValueOrDefault(AppSettingKeys.LearnMoreUrl),
                settings.GetValueOrDefault(AppSettingKeys.ContactUrl),
                settings.GetValueOrDefault(AppSettingKeys.SupportUrl),

                // Legal
                settings.GetValueOrDefault(AppSettingKeys.TermsOfService),
                settings.GetValueOrDefault(AppSettingKeys.PrivacyPolicy),

                // Landing videos
                settings.GetValueOrDefault(AppSettingKeys.LandingVideoIntro),
                settings.GetValueOrDefault(AppSettingKeys.LandingVideoGuide),

                // Landing content
                settings.GetValueOrDefault(AppSettingKeys.LandingHeroTitle),
                settings.GetValueOrDefault(AppSettingKeys.LandingHeroSubtext),
                settings.GetValueOrDefault(AppSettingKeys.LandingFeaturesJson),
                settings.GetValueOrDefault(AppSettingKeys.LandingPricingJson),
                settings.GetValueOrDefault(AppSettingKeys.LandingGuideJson),
                settings.GetValueOrDefault(AppSettingKeys.LandingProducts),
                settings.GetValueOrDefault(AppSettingKeys.LandingDownloadsJson),
                settings.GetValueOrDefault(AppSettingKeys.LandingFaqJson),

                // SEO / Google
                settings.GetValueOrDefault(AppSettingKeys.GoogleSiteVerification),
                settings.GetValueOrDefault(AppSettingKeys.GoogleTagId),
                settings.GetValueOrDefault(AppSettingKeys.SeoMetaTitle),
                settings.GetValueOrDefault(AppSettingKeys.SeoMetaDescription),
                settings.GetValueOrDefault(AppSettingKeys.SeoMetaKeywords),
                settings.GetValueOrDefault(AppSettingKeys.SeoOgTitle),
                settings.GetValueOrDefault(AppSettingKeys.SeoOgDescription),
                settings.GetValueOrDefault(AppSettingKeys.SeoOgImage),
                settings.GetValueOrDefault(AppSettingKeys.SeoCanonicalUrl)
            );

            if (HttpContext is { } http)
                http.Response.Headers.CacheControl = "public, max-age=60"; // trang chủ gọi mỗi lượt mở: trình duyệt giữ 1 phút
            return Ok(AppResponse<PublicAppSettingsResponse>.Success(response));
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Error getting public settings");
            return StatusCode(500, AppResponse<PublicAppSettingsResponse>.Fail("Error getting public settings"));
        }
    }

    /// <summary>
    /// Lấy setting theo key (chỉ public settings)
    /// </summary>
    [HttpGet("{key}")]
    public async Task<ActionResult<AppResponse<string>>> GetSetting(string key)
    {
        // Không bao giờ trả khóa bí mật qua API không cần đăng nhập, kể cả khi lỡ đánh dấu IsPublic.
        var lower = (key ?? "").ToLowerInvariant();
        if (lower.Contains("key") || lower.Contains("secret") || lower.Contains("token") || lower.Contains("password"))
            return NotFound(AppResponse<string>.Fail("Setting không tồn tại hoặc không được phép truy cập"));

        try
        {
            // Cũng chỉ trả thiết lập cấp hệ thống: nếu không lọc StoreId thì endpoint công khai này
            // có thể trả ra thiết lập nội bộ của một cửa hàng bất kỳ (dòng nào vào trước trả trước).
            var setting = await _cache.GetOrCreateAsync($"public_setting:{key}", async () =>
                await _dbContext.AppSettings
                    .AsNoTracking()
                    .Where(s => s.Key == key && s.IsPublic && s.StoreId == null)
                    .OrderByDescending(s => s.LastModified ?? s.CreatedAt)
                    .FirstOrDefaultAsync(),
                TimeSpan.FromMinutes(10));

            if (setting == null)
            {
                return NotFound(AppResponse<string>.Fail("Setting không tồn tại hoặc không được phép truy cập"));
            }

            return Ok(AppResponse<string>.Success(setting.Value ?? ""));
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Error getting public setting {Key}", key);
            return StatusCode(500, AppResponse<string>.Fail("Error getting public setting"));
        }
    }
}
