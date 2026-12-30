using System.Collections.Concurrent;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Chạy xem trước / xóa dữ liệu cửa hàng ở nền: cửa hàng lớn mất hơn 60 giây, nginx cắt yêu cầu /api/ ở 60 giây
/// (hủy yêu cầu = hủy giao dịch). Giao diện gọi bắt đầu rồi hỏi lại trạng thái theo mã việc.
/// Mỗi cửa hàng chỉ một việc chạy cùng lúc. Lưu trong bộ nhớ, giữ kết quả 2 giờ.
/// </summary>
public sealed class StoreDataResetJobs(IServiceScopeFactory scopes, ILogger<StoreDataResetJobs> logger)
{
    public sealed class Job
    {
        public Guid Id { get; init; }
        public Guid StoreId { get; init; }
        public bool DryRun { get; init; }
        public bool KeepSettings { get; init; }
        public string StartedBy { get; init; } = "";
        public DateTime StartedAt { get; init; }
        public DateTime? FinishedAt { get; set; }

        /// <summary>running | done | failed</summary>
        public string Status { get; set; } = "running";

        public string? Error { get; set; }
        public StoreDataResetService.ResetResult? Result { get; set; }
    }

    private readonly ConcurrentDictionary<Guid, Job> _jobs = new();
    private readonly ConcurrentDictionary<Guid, Guid> _runningByStore = new();

    public Job? Get(Guid jobId) => _jobs.TryGetValue(jobId, out var j) ? j : null;

    /// <summary>Trả việc mới; nếu cửa hàng đang có việc chạy thì trả việc đó (<paramref name="started"/> = false).</summary>
    public Job Start(Guid storeId, bool keepSettings, bool dryRun, string startedBy,
        Func<IServiceProvider, Task>? afterCommit, out bool started)
    {
        Prune();
        var job = new Job
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            DryRun = dryRun,
            KeepSettings = keepSettings,
            StartedBy = startedBy,
            StartedAt = DateTime.UtcNow,
        };
        if (!_runningByStore.TryAdd(storeId, job.Id))
        {
            started = false;
            return Get(_runningByStore[storeId]) ?? job;
        }

        _jobs[job.Id] = job;
        started = true;
        _ = Task.Run(async () =>
        {
            try
            {
                await using (var scope = scopes.CreateAsyncScope())
                {
                    var svc = scope.ServiceProvider.GetRequiredService<StoreDataResetService>();
                    job.Result = await svc.RunAsync(storeId, keepSettings, dryRun, CancellationToken.None);
                }

                if (!dryRun && afterCommit != null)
                {
                    try
                    {
                        await using var scope = scopes.CreateAsyncScope();
                        await afterCommit(scope.ServiceProvider);
                    }
                    catch (Exception ex)
                    {
                        // Dữ liệu đã xóa xong; bước dựng lại mẫu lỗi thì chủ cửa hàng tự tạo ở «Tạo mẫu thiết lập».
                        logger.LogError(ex, "After-reset step failed for store {StoreId}", storeId);
                    }
                }

                job.Status = "done";
            }
            catch (StoreDataResetService.ResetBlockedException ex)
            {
                job.Error = ex.Message;
                job.Status = "failed";
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "Store data reset job {JobId} failed for store {StoreId}", job.Id, storeId);
                job.Error = dryRun
                    ? UserErrorText.For(ex, "Máy chủ chưa xem trước được. Thử lại sau ít phút.")
                    : "Chưa xóa gì, dữ liệu vẫn còn nguyên. " + UserErrorText.For(ex, "Máy chủ gặp lỗi khi xóa, thử lại sau ít phút.");
                job.Status = "failed";
            }
            finally
            {
                job.FinishedAt = DateTime.UtcNow;
                _runningByStore.TryRemove(storeId, out _);
            }
        });
        return job;
    }

    private void Prune()
    {
        var cutoff = DateTime.UtcNow.AddHours(-2);
        foreach (var (id, j) in _jobs)
        {
            if (j.FinishedAt is { } f && f < cutoff) _jobs.TryRemove(id, out _);
        }
    }
}
