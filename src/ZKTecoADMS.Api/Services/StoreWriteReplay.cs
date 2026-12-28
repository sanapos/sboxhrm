using System.Collections.Concurrent;
using Microsoft.AspNetCore.Mvc;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Chống ghi sổ hai lần khi app mất mạng đúng lúc chờ trả lời: phiếu nhập / trả NCC / phiếu chi / chuyển kho đã ghi xong
/// nhưng app báo lỗi kết nối, thu ngân bấm lại thì tồn và công nợ bị cộng đôi. App gửi kèm một mã cho mỗi lần thao tác
/// (<see cref="HeaderName"/>) và dùng lại đúng mã đó khi gửi lại cùng nội dung; máy chủ trả lại kết quả lần trước.
/// Lần trước hỏng (báo lỗi, ngoại lệ) thì không giữ, lần gửi lại chạy như mới.
/// Nhớ trong tiến trình <see cref="Keep"/>: đủ cho lúc mạng chập chờn, không thay cho mã lưu theo đơn bán.
/// </summary>
public static class StoreWriteReplay
{
    public const string HeaderName = "X-Pos-Request-Id";
    public static readonly TimeSpan Keep = TimeSpan.FromMinutes(15);

    public sealed class Entry
    {
        internal readonly TaskCompletionSource<IActionResult?> Done = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly long At = Environment.TickCount64;

        /// <summary>Kết quả thành công của lần đầu; null = lần đầu hỏng, cứ chạy lại.</summary>
        public Task<IActionResult?> Result => Done.Task;
    }

    private static readonly ConcurrentDictionary<string, Entry> Map = new();
    private static long _purgedAt = Environment.TickCount64;

    /// <summary>Owner = true: lần gửi đầu, chạy thao tác rồi gọi <see cref="Finish"/>. False: chờ <see cref="Entry.Result"/>.</summary>
    public static (Entry Entry, bool Owner) Begin(string key)
    {
        Purge();
        var mine = new Entry();
        var entry = Map.GetOrAdd(key, mine);
        return (entry, ReferenceEquals(entry, mine));
    }

    public static void Finish(string key, Entry entry, IActionResult? succeeded)
    {
        // Gỡ TRƯỚC khi báo hỏng: máy đang chờ phải thấy chỗ trống để tự chạy lại.
        if (succeeded == null) Map.TryRemove(new KeyValuePair<string, Entry>(key, entry));
        entry.Done.TrySetResult(succeeded);
    }

    /// <summary>Chỉ giữ câu trả lời thành công (AppResponse.IsSuccess); báo lỗi nghiệp vụ cũng là HTTP 200 nên phải nhìn nội dung.</summary>
    public static bool IsSuccess(IActionResult? result) =>
        result is ObjectResult { Value: { } value } obj && (obj.StatusCode ?? 200) is >= 200 and < 300 &&
        value.GetType().GetProperty("IsSuccess")?.GetValue(value) is true;

    private static void Purge()
    {
        var now = Environment.TickCount64;
        var last = Interlocked.Read(ref _purgedAt);
        if (now - last < 60_000 || Interlocked.CompareExchange(ref _purgedAt, now, last) != last) return;
        foreach (var kv in Map)
            if (kv.Value.Done.Task.IsCompleted && now - kv.Value.At > Keep.TotalMilliseconds) Map.TryRemove(kv);
    }
}
