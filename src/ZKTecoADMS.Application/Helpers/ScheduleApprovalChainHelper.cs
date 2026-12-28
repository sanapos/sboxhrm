using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Helpers;

public static class ScheduleApprovalChainHelper
{
    public static async Task<int> GetApprovalLevelsAsync(
        IRepository<AppSettings> appSettingsRepository,
        Guid storeId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var setting = await appSettingsRepository.GetSingleAsync(
                s => s.Key == "schedule_approval_levels" && s.StoreId == storeId,
                cancellationToken: cancellationToken);
            if (setting?.Value != null && int.TryParse(setting.Value, out var levels) && levels is >= 1 and <= 5)
                return levels;
        }
        catch { }

        return 1;
    }
}
