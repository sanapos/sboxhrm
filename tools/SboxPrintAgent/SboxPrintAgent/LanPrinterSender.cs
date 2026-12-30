using System.Diagnostics;
using System.Net.Sockets;
using System.Text;

namespace SboxPrintAgent;

/// <summary>
/// Gửi phiếu ra máy in LAN (cổng 9100) — cùng cách xử lý với app bán hàng (pos_printer_transport.dart):
/// <list type="bullet">
/// <item>Máy in LAN thường chỉ nhận MỘT kết nối: đang phục vụ máy bán khác thì từ chối hoặc cắt ngay kết nối
///   đến sau. Chưa gửi byte phiếu nào nên chờ nhịp ngắn rồi nối lại là an toàn (không ra hai phiếu).</item>
/// <item>Hỏi giấy trước khi gửi — hết giấy thì báo lỗi ngay, chưa in gì.</item>
/// <item>Gửi xong hỏi lại: TCP đi theo thứ tự nên máy chỉ trả lời khi đã đọc hết phiếu. Không trả lời hoặc đứt
///   giữa chừng → <see cref="MaybePrintedException"/>, bên gọi không được tự in lại ở máy khác.</item>
/// </list>
/// </summary>
public static class LanPrinterSender
{
    static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(5);
    /// <summary>Máy in nhận kết nối rồi cắt ngay (đang in cho máy khác): chờ tối đa chừng này.</summary>
    static readonly TimeSpan BusyWait = TimeSpan.FromSeconds(8);
    /// <summary>Bị từ chối kết nối: máy in một cổng đang bận, hoặc sai IP → chờ ngắn hơn.</summary>
    static readonly TimeSpan RefusedWait = TimeSpan.FromSeconds(3);
    static readonly TimeSpan SendTimeout = TimeSpan.FromSeconds(10);
    static readonly TimeSpan DrainTimeout = TimeSpan.FromSeconds(4);
    static readonly TimeSpan MaxDrainTimeout = TimeSpan.FromSeconds(20);
    static readonly TimeSpan StatusWait = TimeSpan.FromMilliseconds(600);
    /// <summary>Máy tem không hỏi trạng thái được — nghe một nhịp xem máy in có cắt ngay kết nối vừa nhận không.</summary>
    static readonly TimeSpan CutCheck = TimeSpan.FromMilliseconds(80);
    static readonly TimeSpan CloseWait = TimeSpan.FromSeconds(2);
    /// <summary>Máy đã xác nhận đọc hết phiếu: chờ chút cho nó nhả cổng, lệnh kế tiếp khỏi gặp «đang bận».</summary>
    static readonly TimeSpan ReleaseWait = TimeSpan.FromMilliseconds(400);

    /// <summary>DLE EOT 4 — hỏi cảm biến giấy (ESC/POS).</summary>
    static readonly byte[] PaperStatusQuery = [0x10, 0x04, 0x04];

    static readonly string[] LabelPrefixes =
    [
        "SIZE", "GAP", "CLS", "DIRECTION", "REFERENCE", "DENSITY", "SPEED", "SET ", "CODEPAGE",
        "BLINE", "OFFSET", "SHIFT", "^XA", "~", "^",
    ];

    /// <summary>Máy in không nhận kết nối mà CHƯA gửi byte phiếu nào — nối lại được.</summary>
    sealed class LanBusyException(bool refused) : Exception("Máy in đang bận")
    {
        public bool Refused { get; } = refused;
    }

    /// <summary>
    /// Lỗi thường = chắc chắn chưa in; <see cref="MaybePrintedException"/> = có thể đã ra giấy.
    /// </summary>
    public static async Task SendAsync(string host, int port, byte[] data, CancellationToken ct = default)
    {
        var clock = Stopwatch.StartNew();
        while (true)
        {
            try
            {
                await SendOnceAsync(host, port, data, ct);
                return;
            }
            catch (LanBusyException e)
            {
                if (clock.Elapsed >= (e.Refused ? RefusedWait : BusyWait))
                    throw new InvalidOperationException(e.Refused
                        ? $"Máy in {host}:{port} từ chối kết nối (sai IP / cổng, hoặc đang bận)."
                        : $"Máy in {host}:{port} đang bận phục vụ máy khác.");
            }
            await Task.Delay(250 + Random.Shared.Next(150), ct);
        }
    }

    static async Task SendOnceAsync(string host, int port, byte[] data, CancellationToken ct)
    {
        using var client = new TcpClient { NoDelay = true };
        using (var connectCts = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            connectCts.CancelAfter(ConnectTimeout);
            try
            {
                await client.ConnectAsync(host, port, connectCts.Token);
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                throw new TimeoutException(
                    $"Máy in {host}:{port} không phản hồi trong {ConnectTimeout.TotalSeconds:0} giây (TCP).");
            }
            catch (SocketException e) when (e.SocketErrorCode is SocketError.ConnectionRefused or SocketError.ConnectionReset)
            {
                throw new LanBusyException(refused: true);
            }
        }

        var stream = client.GetStream();
        var reader = new ReplyReader(stream);
        var label = IsLabelLanguage(data);
        var statusCapable = false;
        if (label)
        {
            await reader.FirstByteAsync(CutCheck, ct);
            if (reader.Broken) throw new LanBusyException(refused: false);
        }
        else
        {
            // Hỏi giấy kiểu ESC/POS chỉ với máy ESC/POS — máy tem TSPL/ZPL bỏ qua (không trả lời, in rác).
            byte? status;
            try
            {
                await stream.WriteAsync(PaperStatusQuery, ct);
                status = await reader.FirstByteAsync(StatusWait, ct);
            }
            catch (Exception e) when (e is IOException or SocketException)
            {
                throw new LanBusyException(refused: false);
            }
            if (PaperOut(status)) throw new InvalidOperationException($"Máy in {host} hết giấy.");
            if (reader.Broken) throw new LanBusyException(refused: false);
            statusCapable = IsStatusByte(status);
        }

        // Từ đây dữ liệu phiếu đã vào kết nối: mọi lỗi đều là «có thể đã in».
        using (var writeCts = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            writeCts.CancelAfter(Cap(SendTimeout + TimeSpan.FromMilliseconds(data.Length / 20.0), TimeSpan.FromSeconds(30)));
            try
            {
                await stream.WriteAsync(data, writeCts.Token);
                await stream.FlushAsync(writeCts.Token);
                if (!await ConfirmReadAsync(stream, reader, statusCapable, data.Length, label, ct))
                    throw new MaybePrintedException($"Máy in {host} không xác nhận đã nhận hết phiếu.");
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                throw new MaybePrintedException($"Máy in {host}:{port} nhận dữ liệu quá chậm (kẹt giấy / mở nắp?).");
            }
            catch (Exception e) when (e is IOException or SocketException)
            {
                throw new MaybePrintedException($"Máy in {host} ngắt kết nối khi đang nhận phiếu.");
            }
        }

        // Đóng êm: báo hết dữ liệu rồi chờ máy in đóng — đóng ngay thì phần còn trong bộ đệm có thể bị bỏ.
        try
        {
            client.Client.Shutdown(SocketShutdown.Send);
            await reader.ClosedAsync(statusCapable ? ReleaseWait : CloseWait);
        }
        catch { /* máy in đã đóng trước */ }
    }

    /// <summary>
    /// Ghi xong chỉ nghĩa là dữ liệu đã vào bộ đệm của máy tính — máy in đứt giữa chừng (kẹt, mất nguồn, rút cáp)
    /// vẫn «xong». Máy biết trả lời DLE EOT thì hỏi lại: có trả lời là đã đọc hết phiếu phía trước.
    /// </summary>
    static async Task<bool> ConfirmReadAsync(
        NetworkStream stream, ReplyReader reader, bool statusCapable, int length, bool label, CancellationToken ct)
    {
        if (!statusCapable)
        {
            await Task.Delay(200, ct);
            // Máy tem tự đóng sau khi nhận đủ vẫn là đã in; chỉ bị cắt ngang mới đáng ngờ.
            if (label) return !reader.Reset;
            if (reader.Broken) return false;
            // Câu trả lời lần đầu tới muộn (máy in bận) vẫn là máy biết báo trạng thái: hỏi lại như thường.
            var late = reader.Last;
            if (!IsStatusByte(late)) return true;
            if (PaperOut(late)) return false;
        }
        reader.Clear();
        using var queryCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        queryCts.CancelAfter(SendTimeout);
        await stream.WriteAsync(PaperStatusQuery, queryCts.Token);
        var wait = Cap(DrainTimeout + TimeSpan.FromMilliseconds(length / 10.0), MaxDrainTimeout);
        return await reader.FirstByteAsync(wait, ct) != null;
    }

    static TimeSpan Cap(TimeSpan value, TimeSpan max) => value > max ? max : value;

    /// <summary>Byte trạng thái hợp lệ dạng 0b0xx1xx10.</summary>
    static bool IsStatusByte(byte? b) => b is { } v && (v & 0x93) == 0x12;
    static bool PaperOut(byte? b) => IsStatusByte(b) && (b!.Value & 0x60) == 0x60;

    /// <summary>Byte gửi máy tem bằng ngôn ngữ TSPL / ZPL (không phải ESC/POS).</summary>
    public static bool IsLabelLanguage(byte[] data)
    {
        var i = 0;
        while (i < data.Length && data[i] is 0x20 or 0x0D or 0x0A or 0x09) i++;
        // ESC / GS / DLE / FS… mở đầu = ESC/POS.
        if (i >= data.Length || data[i] < 0x20) return false;
        var head = Encoding.Latin1.GetString(data, i, Math.Min(12, data.Length - i)).ToUpperInvariant();
        return LabelPrefixes.Any(p => head.StartsWith(p, StringComparison.Ordinal));
    }

    /// <summary>Nghe trả lời của máy in ở nền suốt phiên gửi.</summary>
    sealed class ReplyReader
    {
        readonly object _lock = new();
        readonly List<byte> _buffer = new();
        TaskCompletionSource _signal = NewSignal();
        bool _done;
        bool _reset;

        public ReplyReader(NetworkStream stream) => _ = Task.Run(() => ReadLoopAsync(stream));

        static TaskCompletionSource NewSignal() => new(TaskCreationOptions.RunContinuationsAsynchronously);

        /// <summary>Kết nối đã đóng hoặc bị cắt.</summary>
        public bool Broken { get { lock (_lock) return _done; } }
        /// <summary>Máy in cắt ngang (không phải tự đóng bình thường).</summary>
        public bool Reset { get { lock (_lock) return _reset; } }
        /// <summary>Byte mới nhất đã nhận (không chờ).</summary>
        public byte? Last { get { lock (_lock) return _buffer.Count == 0 ? null : _buffer[^1]; } }
        public void Clear() { lock (_lock) _buffer.Clear(); }

        async Task ReadLoopAsync(NetworkStream stream)
        {
            var chunk = new byte[256];
            var reset = false;
            try
            {
                while (true)
                {
                    var n = await stream.ReadAsync(chunk);
                    if (n == 0) break;
                    lock (_lock)
                    {
                        _buffer.AddRange(chunk.Take(n));
                        WakeLocked();
                    }
                }
            }
            catch { reset = true; }
            lock (_lock)
            {
                _done = true;
                _reset = reset;
                WakeLocked();
            }
        }

        void WakeLocked()
        {
            _signal.TrySetResult();
            _signal = NewSignal();
        }

        /// <summary>Byte đầu tiên nhận được (sau <see cref="Clear"/>); null khi hết giờ hoặc kết nối đứt.</summary>
        public async Task<byte?> FirstByteAsync(TimeSpan timeout, CancellationToken ct)
        {
            var clock = Stopwatch.StartNew();
            while (true)
            {
                Task signal;
                lock (_lock)
                {
                    if (_buffer.Count > 0) return _buffer[0];
                    if (_done) return null;
                    signal = _signal.Task;
                }
                var left = timeout - clock.Elapsed;
                if (left <= TimeSpan.Zero) return null;
                try { await signal.WaitAsync(left, ct); }
                catch (TimeoutException) { return null; }
            }
        }

        public async Task ClosedAsync(TimeSpan timeout)
        {
            var clock = Stopwatch.StartNew();
            while (true)
            {
                Task signal;
                lock (_lock)
                {
                    if (_done) return;
                    signal = _signal.Task;
                }
                var left = timeout - clock.Elapsed;
                if (left <= TimeSpan.Zero) return;
                try { await signal.WaitAsync(left); }
                catch (TimeoutException) { return; }
            }
        }
    }
}
