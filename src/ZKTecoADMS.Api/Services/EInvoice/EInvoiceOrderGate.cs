using System.Collections.Concurrent;

namespace ZKTecoADMS.Api.Services.EInvoice;

/// <summary>
/// Mỗi đơn chỉ một lượt làm việc với hãng hóa đơn điện tử tại một thời điểm (xuất / thay thế / hủy / đồng bộ). Hai máy
/// cùng bấm «Xuất hóa đơn» thì cả hai đều thấy «chưa xuất», mỗi bên tự sinh mã giao dịch riêng → hãng phát hành HAI hóa
/// đơn thật cho một đơn. Máy sau không chờ (hãng có thể mất tới 90 giây) mà nhận thông báo ngay. API chạy một tiến trình
/// (một container) nên khóa trong bộ nhớ là đủ — cùng giả định với WebhookTxGate.
/// </summary>
internal sealed class EInvoiceOrderGate : IDisposable
{
    public const string BusyMessage =
        "Hóa đơn của đơn này đang được xử lý ở máy khác — đợi vài giây rồi tải lại để xem kết quả.";

    static readonly ConcurrentDictionary<Guid, byte> Busy = new();
    readonly Guid _orderId;

    EInvoiceOrderGate(Guid orderId) => _orderId = orderId;

    public static EInvoiceOrderGate Enter(Guid orderId) =>
        Busy.TryAdd(orderId, 0) ? new EInvoiceOrderGate(orderId) : throw new InvalidOperationException(BusyMessage);

    public void Dispose() => Busy.TryRemove(_orderId, out _);
}
