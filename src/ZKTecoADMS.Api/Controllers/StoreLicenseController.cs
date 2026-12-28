using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Api.Controllers;

[Route("api/store")]
public class StoreLicenseController(IRepository<Store> storeRepository) : AuthenticatedControllerBase
{
    /// <summary>
    /// Trạng thái gói dịch vụ của cửa hàng hiện tại: còn bao nhiêu ngày, hạn đến ngày nào, đang dùng thử hay không.
    /// App gọi khi mở / resume và khi mở màn Cài đặt.
    /// </summary>
    [HttpGet("license-status")]
    public async Task<ActionResult<AppResponse<object>>> GetLicenseStatus(CancellationToken ct)
    {
        // Super Admin / đại lý không thuộc cửa hàng nào — app vẫn gọi khi mở trang quản trị, trước đây lỗi 500.
        if (CurrentStoreId is not { } storeId) return Ok(AppResponse<object>.Success(null!));
        var store = await storeRepository.GetByIdAsync(
            storeId, includeProperties: [nameof(Store.ServicePackage)], cancellationToken: ct);
        if (store == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy cửa hàng"));

        var expired = !store.IsActive || StoreLicenseHelper.IsExpired(store);

        // Hạn hiệu lực: ExpiryDate, hoặc cuối kỳ dùng thử khi cửa hàng chưa mua gói.
        // Endpoint cũ trả thẳng store.ExpiryDate nên cửa hàng đang dùng thử không thấy hạn nào.
        var expiry = StoreLicenseHelper.GetEffectiveExpiryDate(store);
        var onTrial = StoreLicenseHelper.IsOnTrial(store);

        // Đếm theo ngày lịch: hết hạn hôm nay = còn 0 ngày, hôm qua = -1.
        var daysLeft = StoreLicenseHelper.DaysLeft(store);

        return Ok(AppResponse<object>.Success(new
        {
            isExpired = expired,
            isActive = store.IsActive,
            expiryDate = store.ExpiryDate,
            effectiveExpiryDate = expiry,
            daysLeft,
            isTrial = onTrial,
            packageName = store.ServicePackage?.Name ?? LicenseTypeLabel(store.LicenseType),
            message = expired ? StoreLicenseHelper.ExpiredMessage : null
        }));
    }

    private static string LicenseTypeLabel(LicenseType type) => type switch
    {
        LicenseType.Basic => "Cơ bản",
        LicenseType.Advanced => "Nâng cao",
        LicenseType.Professional => "Chuyên nghiệp",
        _ => "SBOX",
    };
}
