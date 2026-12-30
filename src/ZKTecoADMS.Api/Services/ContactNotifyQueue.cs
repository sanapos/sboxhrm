using System.Threading.Channels;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Services;

/// <summary>Hàng đợi tin «khách cần tư vấn»: khách bấm gửi xong là xong, không phải chờ Zalo trả lời.</summary>
public sealed class ContactNotifyQueue
{
    public sealed record Job(string Text, int Attempt = 0);

    // Đầy thì bỏ tin mới nhất: liên hệ vẫn nằm trong Super Admin, chỉ thiếu tin báo.
    readonly Channel<Job> _jobs = Channel.CreateBounded<Job>(new BoundedChannelOptions(500) { FullMode = BoundedChannelFullMode.DropWrite });

    public void Enqueue(string text, int attempt = 0) => _jobs.Writer.TryWrite(new Job(text, attempt));
    public ChannelReader<Job> Reader => _jobs.Reader;
}

/// <summary>
/// Gửi hàng đợi trên qua Zalo Bot. Zalo chậm hoặc mất mạng thì thử lại thưa dần (10 giây, 1 phút, 5 phút, 30 phút);
/// token sai thì thôi vì thử lại vô ích.
/// </summary>
public sealed class ContactNotifyBackgroundService(
    ContactNotifyQueue queue, IServiceScopeFactory scopes, ILogger<ContactNotifyBackgroundService> logger) : BackgroundService
{
    public static readonly TimeSpan[] Delays =
        [TimeSpan.FromSeconds(10), TimeSpan.FromMinutes(1), TimeSpan.FromMinutes(5), TimeSpan.FromMinutes(30)];

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            await foreach (var job in queue.Reader.ReadAllAsync(stoppingToken))
            {
                ZaloBotResult? res;
                try
                {
                    using var scope = scopes.CreateScope();
                    res = await scope.ServiceProvider.GetRequiredService<ContactZaloNotifier>().SendAsync(job.Text, stoppingToken);
                }
                catch (Exception ex) when (ex is not OperationCanceledException || !stoppingToken.IsCancellationRequested)
                {
                    // Một tin hỏng không được làm dừng cả hàng đợi.
                    logger.LogWarning(ex, "Gửi tin báo liên hệ tư vấn lỗi");
                    res = new ZaloBotResult(false, null, UserErrorText.For(ex, "Chưa gửi được tin. Thử lại sau ít phút."), null);
                }
                if (NextDelay(res, job.Attempt) is { } wait) _ = RetryAsync(job, wait, stoppingToken);
                else if (res is { Ok: false }) logger.LogWarning("Bỏ tin báo liên hệ tư vấn sau {Count} lần gửi: {Error}", job.Attempt + 1, res.Error);
            }
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested) { }
    }

    /// <summary>null = không gửi lại (đã gửi được, chưa bật, token sai, hoặc hết lượt).</summary>
    public static TimeSpan? NextDelay(ZaloBotResult? res, int attempt) =>
        res is null or { Ok: true } or { TokenInvalid: true } || attempt >= Delays.Length ? null : Delays[attempt];

    async Task RetryAsync(ContactNotifyQueue.Job job, TimeSpan wait, CancellationToken ct)
    {
        try { await Task.Delay(wait, ct); }
        catch (OperationCanceledException) { return; }
        queue.Enqueue(job.Text, job.Attempt + 1);
    }
}
