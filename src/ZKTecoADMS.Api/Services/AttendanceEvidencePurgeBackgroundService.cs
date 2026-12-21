using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Mỗi 6 giờ: xóa ảnh bằng chứng chấm công mobile (ảnh hiện trường / ảnh mặt) của các bản đã duyệt/từ chối
/// quá hạn lưu của cửa hàng (mặc định 30 ngày).
/// </summary>
public class AttendanceEvidencePurgeBackgroundService(IServiceProvider sp, ILogger<AttendanceEvidencePurgeBackgroundService> logger) : BackgroundService
{
    public const int DefaultRetentionDays = 30;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Task.Delay(TimeSpan.FromMinutes(3), stoppingToken);
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                using var scope = sp.CreateScope();
                var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
                var storage = scope.ServiceProvider.GetRequiredService<IFileStorageService>();
                var n = await PurgeAsync(db, path => storage.DeleteAsync(path), DateTime.UtcNow, stoppingToken);
                if (n > 0) logger.LogInformation("Purged evidence photos of {Count} mobile attendance records", n);
                // Điều chuyển / bổ nhiệm hẹn ngày đã tới hiệu lực → cập nhật hồ sơ nhân viên.
                var moved = await ZKTecoADMS.Infrastructure.Helpers.CareerMoveApplier.ApplyDueAsync(
                    db, ZKTecoADMS.Infrastructure.Helpers.CareerMoveApplier.TodayVn, null, stoppingToken);
                if (moved > 0) logger.LogInformation("Applied {Count} scheduled employee transfers", moved);
            }
            catch (Exception ex) { logger.LogError(ex, "Attendance evidence purge failed"); }
            await Task.Delay(TimeSpan.FromHours(6), stoppingToken);
        }
    }

    public static async Task<int> PurgeAsync(ZKTecoDbContext db, Func<string, Task> deleteFile, DateTime nowUtc, CancellationToken ct)
    {
        var retention = await db.MobileAttendanceSettings.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.Deleted == null)
            .Select(s => new { s.StoreId, s.EvidenceRetentionDays })
            .ToListAsync(ct);
        var byStore = retention.GroupBy(r => r.StoreId).ToDictionary(g => g.Key, g => Math.Max(1, g.First().EvidenceRetentionDays));
        var explicitStores = byStore.Keys.ToList();
        // Hạn lưu khác nhau theo cửa hàng → lọc hạn NGAY trong SQL theo từng nhóm số ngày. Trước đây lấy 200 bản cũ
        // nhất của mọi cửa hàng rồi mới lọc: 200 bản đó thuộc cửa hàng lưu lâu (chưa tới hạn) là vòng dừng, ảnh quá hạn
        // của cửa hàng khác không bao giờ được xoá.
        var groups = byStore.GroupBy(kv => kv.Value).ToDictionary(g => g.Key, g => g.Select(kv => kv.Key).ToList());
        if (!groups.ContainsKey(DefaultRetentionDays)) groups[DefaultRetentionDays] = [];
        var total = 0;
        foreach (var (days, stores) in groups)
        {
            var cutoff = nowUtc.AddDays(-days);
            var isDefault = days == DefaultRetentionDays;
            for (var round = 0; round < 20; round++)
            {
                var due = await db.MobileAttendanceRecords.IgnoreQueryFilters().AsTracking()
                    .Where(r => r.EvidencePurgedAt == null && r.Status != "pending"
                        && (r.SitePhotoUrl != null || r.FaceImageUrl != null)
                        && (r.ApprovedAt ?? r.CreatedAt) < cutoff
                        && (stores.Contains(r.StoreId) || (isDefault && !explicitStores.Contains(r.StoreId))))
                    .OrderBy(r => r.ApprovedAt ?? r.CreatedAt)
                    .Take(200)
                    .ToListAsync(ct);
                if (due.Count == 0) break;
                foreach (var r in due)
                {
                    foreach (var path in new[] { r.SitePhotoUrl, r.FaceImageUrl })
                    {
                        if (string.IsNullOrWhiteSpace(path)) continue;
                        try { await deleteFile(path); } catch { /* tệp đã mất vẫn đánh dấu đã xóa */ }
                    }
                    r.SitePhotoUrl = null;
                    r.FaceImageUrl = null;
                    r.EvidencePurgedAt = nowUtc;
                }
                await db.SaveChangesAsync(ct);
                total += due.Count;
                if (due.Count < 200) break;
            }
        }
        return total;
    }
}
