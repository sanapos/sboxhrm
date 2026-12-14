namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Xếp hàng các tin webhook cùng một mã giao dịch (cùng cổng). Cổng / loa gửi lặp gần như đồng thời: chống trùng
/// theo mã giao dịch chỉ đọc CSDL, nên các lượt chạy song song đều không thấy nhau → loa MoMo ra 2–3 lệnh, máy POS
/// nhận 2–3 sự kiện, loa đọc nhiều lần; Tingee thì lượt sau cập nhật lại lệnh đã xác nhận và bắn sự kiện lần hai. Lượt
/// sau chờ lượt trước xong rồi mới đọc CSDL → gặp đúng nhánh «đã xử lý» (02). Một tiến trình API (một container) là đủ.
/// </summary>
public sealed class WebhookTxGate : IDisposable
{
    sealed class Slot
    {
        public readonly SemaphoreSlim Sem = new(1, 1);
        public int Refs;
    }

    static readonly Dictionary<string, Slot> Slots = new();

    readonly string _key;
    readonly Slot _slot;
    readonly bool _entered;

    WebhookTxGate(string key, Slot slot, bool entered)
    {
        _key = key;
        _slot = slot;
        _entered = entered;
    }

    /// <summary>Chờ tối đa 20 giây; quá hạn vẫn cho chạy (không làm mất tiền về), chống trùng CSDL vẫn còn.</summary>
    public static async Task<WebhookTxGate> EnterAsync(string key, CancellationToken ct = default)
    {
        Slot slot;
        lock (Slots)
        {
            if (!Slots.TryGetValue(key, out slot!))
                Slots[key] = slot = new Slot();
            slot.Refs++;
        }
        var entered = false;
        try { entered = await slot.Sem.WaitAsync(TimeSpan.FromSeconds(20), ct); }
        catch (OperationCanceledException) { /* yêu cầu bị hủy — vẫn trả gate để Dispose dọn chỗ */ }
        return new WebhookTxGate(key, slot, entered);
    }

    public void Dispose()
    {
        if (_entered) _slot.Sem.Release();
        lock (Slots)
        {
            if (--_slot.Refs == 0)
                Slots.Remove(_key);
        }
    }
}
