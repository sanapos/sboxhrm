using System.Linq.Expressions;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Mỗi ngày dọn các bảng nhật ký KỸ THUẬT trước đây chỉ thêm, không bao giờ xóa. Chỉ xóa dòng đã xong việc và quá hạn giữ.
/// Dữ liệu nghiệp vụ (thẻ kho, chấm công, lịch sử công việc, sổ lượt, giao dịch tiền đã xác thực…) KHÔNG thuộc danh sách này —
/// đừng thêm vào đây. Các bảng khác đã có dịch vụ dọn riêng (AuditLogs, Notifications, PosPrintJobs, ZaloBotMessages…).
/// </summary>
public class TechnicalLogCleanupBackgroundService(
    IServiceProvider services, ILogger<TechnicalLogCleanupBackgroundService> logger) : BackgroundService
{
    /// <summary>Lệnh máy chấm công đã xong (thành công / lỗi). Lệnh còn chờ máy nhận không bao giờ xóa.</summary>
    public const int DeviceCommandDays = 90;
    /// <summary>Dòng «đã gửi cho ai» của thông báo hệ thống, khi thông báo không còn hiện cho người đó.</summary>
    public const int AnnouncementDeliveryDays = 180;
    /// <summary>Đếm lượt gọi AI — màn thống kê xem được tối đa 186 ngày.</summary>
    public const int GeminiUsageDays = 400;
    /// <summary>Đề xuất của trợ lý AI chưa từng thực hiện (bỏ qua / không xác nhận).</summary>
    public const int AiProposalDays = 90;
    /// <summary>Thao tác trợ lý AI đã thực hiện.</summary>
    public const int AiActionDays = 365;
    public const int AiMorningBriefDays = 180;
    /// <summary>Webhook thanh toán bị từ chối (sai chữ ký, không khớp cửa hàng). Webhook hợp lệ là vết tiền → giữ nguyên.</summary>
    public const int RejectedWebhookDays = 180;

    const int BatchSize = 2000;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Task.Delay(TimeSpan.FromMinutes(12), stoppingToken);
        while (!stoppingToken.IsCancellationRequested)
        {
            using (var scope = services.CreateScope())
                await RunOnceAsync(scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>(), DateTime.UtcNow, stoppingToken);
            await Task.Delay(TimeSpan.FromHours(24), stoppingToken);
        }
    }

    internal async Task<Dictionary<string, int>> RunOnceAsync(ZKTecoDbContext db, DateTime utcNow, CancellationToken ct)
    {
        var removed = new Dictionary<string, int>();
        DateTime Before(int days) => utcNow.AddDays(-days);

        async Task Clean<T>(string name, Expression<Func<T, bool>> expired) where T : Entity<Guid>
        {
            // Mỗi bảng một try riêng: một bảng lỗi không được chặn các bảng sau.
            try
            {
                var total = 0;
                int n;
                do
                {
                    // Theo lô để không khóa bảng lâu.
                    var ids = await db.Set<T>().IgnoreQueryFilters().Where(expired).Select(x => x.Id).Take(BatchSize).ToListAsync(ct);
                    n = ids.Count == 0 ? 0
                        : await db.Set<T>().IgnoreQueryFilters().Where(x => ids.Contains(x.Id)).ExecuteDeleteAsync(ct);
                    total += n;
                } while (n == BatchSize);
                removed[name] = total;
                if (total > 0) logger.LogInformation("Log cleanup: removed {Count} rows from {Table}", total, name);
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                logger.LogWarning(ex, "Log cleanup failed for {Table}", name);
            }
        }

        var commandCut = Before(DeviceCommandDays);
        await Clean<DeviceCommand>("DeviceCommands", c => c.CreatedAt < commandCut
            && (c.Status == CommandStatus.Success || c.Status == CommandStatus.Failed));

        // Banner chưa tắt của thông báo còn hiệu lực vẫn đang hiện nhờ dòng này → giữ.
        var deliveryCut = Before(AnnouncementDeliveryDays);
        await Clean<AnnouncementDelivery>("AnnouncementDeliveries", d => d.CreatedAt < deliveryCut
            && (d.DismissedAt != null || !db.SystemAnnouncements.Any(a => a.Id == d.AnnouncementId
                && a.Status == AnnouncementStatus.Sent && (a.ExpiresAt == null || a.ExpiresAt > utcNow))));

        var usageCut = Before(GeminiUsageDays);
        await Clean<GeminiUsageLog>("GeminiUsageLogs", l => l.CreatedAt < usageCut);

        var proposalCut = Before(AiProposalDays);
        var actionCut = Before(AiActionDays);
        await Clean<AiActionLog>("AiActionLogs", l => l.CreatedAt < actionCut
            || (l.CreatedAt < proposalCut && (l.Status == "proposed" || l.Status == "discarded")));

        var briefCut = Before(AiMorningBriefDays);
        await Clean<AiMorningBriefLog>("AiMorningBriefLogs", l => l.CreatedAt < briefCut);

        var webhookCut = Before(RejectedWebhookDays);
        await Clean<PosPaymentWebhookEvent>("PosPaymentWebhookEvents", e => e.ReceivedAt < webhookCut
            && !e.SignatureValid && e.EventType != "debit_ignored");

        return removed;
    }
}
