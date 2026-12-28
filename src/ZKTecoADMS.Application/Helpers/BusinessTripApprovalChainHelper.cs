using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>Số cấp duyệt công tác phí (người duyệt từng cấp: <see cref="Interfaces.INotificationTargetResolver"/>).</summary>
public static class BusinessTripApprovalChainHelper
{
    public static async Task<int> ReadApprovalLevelsAsync(
        IRepository<AppSettings> appSettingsRepository,
        Guid storeId,
        string settingsKey,
        string fallbackKey,
        CancellationToken ct = default)
    {
        try
        {
            var setting = await appSettingsRepository.GetSingleAsync(
                s => s.StoreId == storeId && s.Key == settingsKey, cancellationToken: ct);
            if (setting != null && int.TryParse(setting.Value, out var lvl) && lvl >= 1)
                return lvl;

            var fallback = await appSettingsRepository.GetSingleAsync(
                s => s.StoreId == storeId && s.Key == fallbackKey, cancellationToken: ct);
            if (fallback != null && int.TryParse(fallback.Value, out var fb) && fb >= 1)
                return fb;
        }
        catch { /* default */ }

        return 1;
    }
}
