using System.Diagnostics;
using System.Security.Claims;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Api.Authorization;

/// <summary>
/// Thao tác ghi sổ của cửa hàng: chạy lần lượt theo cửa hàng (xem <see cref="StoreWriteQueue"/>). Chạy sau khi đã kiểm
/// quyền và đọc xong nội dung gửi lên, nên máy mạng chậm không giữ chỗ của máy khác.
/// App gửi kèm mã thao tác thì lần gửi lại (mất mạng lúc chờ) nhận kết quả lần trước — xem <see cref="StoreWriteReplay"/>.
/// </summary>
[AttributeUsage(AttributeTargets.Method)]
public sealed class StoreWriteQueueAttribute : Attribute, IAsyncActionFilter
{
    /// <summary>
    /// Lưu đơn tạm (tự lưu mỗi lần sửa giỏ) chỉ chờ chừng này mili giây rồi chạy luôn: đường lưu tạm có vòng thử lại
    /// riêng, không để một phiếu nhập dài làm khựng giỏ hàng. 0 = chờ như thao tác thường.
    /// </summary>
    public int DraftMaxWaitMs { get; set; }

    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        if (!Guid.TryParse(context.HttpContext.User.FindFirstValue(ClaimTypeNames.StoreId), out var storeId))
        {
            await next();
            return;
        }
        var requestId = PosIdempotency.Normalize(context.HttpContext.Request.Headers[StoreWriteReplay.HeaderName].FirstOrDefault());
        if (requestId == null)
        {
            await RunAsync(context, next, storeId);
            return;
        }
        var key = $"{storeId:N}|{context.ActionDescriptor.Id}|{context.HttpContext.Request.Path}|{requestId}";
        while (true)
        {
            var (entry, owner) = StoreWriteReplay.Begin(key);
            if (owner)
            {
                IActionResult? ok = null;
                try
                {
                    var done = await RunAsync(context, next, storeId);
                    if (done.Exception == null && !done.Canceled && StoreWriteReplay.IsSuccess(done.Result)) ok = done.Result;
                }
                finally
                {
                    StoreWriteReplay.Finish(key, entry, ok);
                }
                return;
            }
            IActionResult? previous;
            try
            {
                previous = await entry.Result.WaitAsync(ReplayWait);
            }
            catch (TimeoutException)
            {
                context.Result = new ConflictObjectResult(AppResponse<object>.Fail(
                    "Lần lưu trước vẫn đang chạy trên máy chủ — chờ một lát rồi tải lại danh sách để xem kết quả"));
                return;
            }
            if (previous == null) continue;
            context.HttpContext.RequestServices.GetRequiredService<ILogger<StoreWriteQueueAttribute>>().LogInformation(
                "Gửi lại thao tác đã ghi: {Action} của cửa hàng {StoreId} — trả kết quả lần trước",
                context.ActionDescriptor.DisplayName, storeId);
            context.Result = previous;
            return;
        }
    }

    private static readonly TimeSpan ReplayWait = TimeSpan.FromSeconds(45);

    private async Task<ActionExecutedContext> RunAsync(ActionExecutingContext context, ActionExecutionDelegate next, Guid storeId)
    {
        TimeSpan? wait = DraftMaxWaitMs > 0 && IsDraftSave(context.ActionArguments.Values)
            ? TimeSpan.FromMilliseconds(DraftMaxWaitMs) : null;
        var started = Stopwatch.GetTimestamp();
        using var lease = await StoreWriteQueue.EnterAsync(storeId, wait);
        var waited = Stopwatch.GetElapsedTime(started);
        var skipped = !lease.Held;
        var executed = await next();
        // Nhật ký để lần ra thao tác giữ hàng lâu làm máy khác phải chờ (bình thường mỗi thao tác vài chục mili giây).
        var ran = Stopwatch.GetElapsedTime(started) - waited;
        if ((skipped && wait == null) || ran > SlowHold)
            context.HttpContext.RequestServices.GetRequiredService<ILogger<StoreWriteQueueAttribute>>().LogWarning(
                "Hàng chờ ghi sổ: {Action} của cửa hàng {StoreId} chờ {WaitedMs} ms{Skipped}, chạy {RanMs} ms",
                context.ActionDescriptor.DisplayName, storeId, (int)waited.TotalMilliseconds,
                skipped ? " (quá hạn, chạy không giữ hàng)" : "", (int)ran.TotalMilliseconds);
        return executed;
    }

    private static readonly TimeSpan SlowHold = TimeSpan.FromSeconds(3);

    /// <summary>Nội dung gửi lên có cờ «Complete» = false (đơn / phiếu lưu tạm).</summary>
    internal static bool IsDraftSave(IEnumerable<object?> args)
    {
        foreach (var arg in args)
            if (arg?.GetType().GetProperty("Complete") is { } p && p.PropertyType == typeof(bool))
                return !(bool)p.GetValue(arg)!;
        return false;
    }
}
