using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// «SP tính giờ mặc định» (PosStoreSellSettings.DefaultHourlyProductId) trỏ tới hàng đã xóa / đổi sang không tính giờ
/// → bỏ chọn. Trước đây id cũ nằm lại: mọi lần lưu thiết lập bán hàng (máy gửi lại id đó) đều bị 400.
/// </summary>
public static class PosDefaultHourlyProductCleanup
{
    public static Task<int> ClearIfInvalidAsync(ZKTecoDbContext db, Guid storeId, Guid productId)
    {
        var timedModes = PosServiceBillingHelper.TimedModes;
        return db.PosStoreSellSettings
            .Where(s => s.StoreId == storeId && s.DefaultHourlyProductId == productId
                && !db.PosProducts.Any(p => p.Id == productId && p.StoreId == storeId && p.Deleted == null
                    && p.ProductType == PosProductType.Service
                    && timedModes.Contains(p.ServiceBillingMode)))
            .ExecuteUpdateAsync(x => x
                .SetProperty(s => s.DefaultHourlyProductId, (Guid?)null)
                .SetProperty(s => s.UpdatedAt, DateTime.UtcNow));
    }
}
