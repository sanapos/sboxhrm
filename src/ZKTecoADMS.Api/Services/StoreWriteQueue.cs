using System.Collections.Concurrent;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Xếp hàng các thao tác GHI SỔ của cùng một cửa hàng (bán, trả, hủy, nhập, kiểm, thu / chi…): mỗi lúc một thao tác.
/// <para>Số phiếu (HD, PN, TH/CH, KK, KH, SP…) = số lớn nhất + 1 và tồn kho có token chống ghi đè, nên nhiều máy bấm trong
/// cùng khoảnh khắc thì một máy lưu được, các máy còn lại nhận «lỗi hệ thống» / «bấm lại» (đo 26/12/2026: 5 máy cùng trả
/// hàng → 9/12 lần hỏng, 3 máy cùng hoàn thành phiếu nhập → 7/12). Dữ liệu vẫn đúng nhưng nhân viên phải bấm lại.</para>
/// <para>Chỉ là lớp giảm đụng độ trong một tiến trình: chờ quá <c>maxWait</c> thì cho chạy luôn (không bao giờ treo máy
/// bán vì một thao tác chậm); ràng buộc unique, xmin và các vòng thử lại trong từng thao tác vẫn là lớp bảo vệ cuối.</para>
/// </summary>
public static class StoreWriteQueue
{
    public static readonly TimeSpan DefaultMaxWait = TimeSpan.FromSeconds(10);

    private static readonly ConcurrentDictionary<Guid, SemaphoreSlim> Gates = new();
    private static readonly AsyncLocal<Lease?> Current = new();

    /// <summary>
    /// Vào hàng của cửa hàng. Gọi lồng trong thao tác đang giữ hàng (cùng cửa hàng) → không chờ, không nhả thay.
    /// Cố ý KHÔNG phải hàm async: gán <see cref="Current"/> phải thấy được ở nơi gọi.
    /// </summary>
    public static Task<Lease> EnterAsync(Guid storeId, TimeSpan? maxWait = null)
    {
        if (Current.Value is { Held: true } held && held.StoreId == storeId)
            return Task.FromResult(new Lease(storeId, null));
        var lease = new Lease(storeId, Gates.GetOrAdd(storeId, _ => new SemaphoreSlim(1, 1)));
        Current.Value = lease;
        return lease.AcquireAsync(maxWait ?? DefaultMaxWait);
    }

    /// <summary>
    /// Nhả hàng sớm, ngay sau khi giao dịch chính đã lưu — trước các việc chậm không ghi sổ (gửi hóa đơn điện tử, đẩy
    /// thông báo, dựng dữ liệu trả về). Không giữ hàng thì không làm gì.
    /// </summary>
    public static void ReleaseCurrent() => Current.Value?.Dispose();

    public sealed class Lease : IDisposable
    {
        private readonly SemaphoreSlim? _gate;
        private int _state; // 0 = chưa giữ / đã nhả, 1 = đang giữ

        internal Lease(Guid storeId, SemaphoreSlim? gate)
        {
            StoreId = storeId;
            _gate = gate;
        }

        public Guid StoreId { get; }

        /// <summary>Đang giữ hàng. False khi chờ quá giờ (chạy luôn không giữ), lệnh lồng, hoặc đã nhả.</summary>
        public bool Held => Volatile.Read(ref _state) == 1;

        internal async Task<Lease> AcquireAsync(TimeSpan maxWait)
        {
            if (_gate != null && await _gate.WaitAsync(maxWait))
                Volatile.Write(ref _state, 1);
            return this;
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _state, 0) == 1) _gate!.Release();
        }
    }
}
