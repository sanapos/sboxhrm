using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services.EInvoice;

/// <summary>
/// Xuất HĐĐT nền cho đơn hoàn tất KHÔNG qua quầy (đơn online COD, Tingee webhook tự hoàn tất):
/// không có thu ngân bấm chip → theo «Mặc định xuất hóa đơn» trong cấu hình.
/// Chạy nền để webhook / API trả về ngay (gọi hãng có thể mất 30–90 giây).
/// </summary>
public sealed class PosEInvoiceAutoIssuer(IServiceScopeFactory scopes, ILogger<PosEInvoiceAutoIssuer> logger)
{
    public void Enqueue(Guid storeId, Guid orderId) =>
        // Chờ request gốc commit xong (paid amount / phương thức TT cập nhật sau hoàn tất).
        _ = Start(storeId, orderId, TimeSpan.FromSeconds(3), (svc, order) =>
            // Đơn đã có trạng thái hóa đơn (thu ngân vừa xử lý) → không tự xuất.
            string.IsNullOrWhiteSpace(order.EInvoiceStatus) ||
            string.Equals(order.EInvoiceStatus, "None", StringComparison.OrdinalIgnoreCase)
                ? svc.HandleAfterCompleteAsync(order, issueFlag: null, buyer: null, inBackground: true)
                : Task.CompletedTask);

    /// <summary>
    /// Xuất hóa đơn cho đơn vừa thanh toán ở quầy (đơn đã commit): chờ tối đa <paramref name="wait"/>, quá thì trả về cho
    /// thu ngân bán tiếp còn việc xuất vẫn chạy tới khi ghi xong kết quả vào đơn. true = đã xong trong thời gian chờ.
    /// </summary>
    public async Task<bool> IssueAndWaitAsync(Guid storeId, Guid orderId, EInvoiceBuyerInput? buyer, TimeSpan wait)
    {
        var work = Start(storeId, orderId, TimeSpan.Zero, (svc, order) => svc.IssueNowAsync(order, buyer));
        return await Task.WhenAny(work, Task.Delay(wait)) == work;
    }

    Task Start(Guid storeId, Guid orderId, TimeSpan delay, Func<PosEInvoiceService, PosSaleOrder, Task> run)
    {
        // Không mang theo HttpContext của request: request xong trước là mọi thứ gắn với nó bị thu hồi.
        using var _ = ExecutionContext.SuppressFlow();
        return Task.Run(async () =>
        {
            try
            {
                if (delay > TimeSpan.Zero) await Task.Delay(delay);
                using var scope = scopes.CreateScope();
                var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
                var svc = scope.ServiceProvider.GetRequiredService<PosEInvoiceService>();
                var order = await db.PosSaleOrders.AsTracking() // NoTracking mặc định → kết quả phát hành không được lưu
                    .Include(o => o.Lines)
                    .FirstOrDefaultAsync(o => o.Id == orderId && o.StoreId == storeId && o.Deleted == null);
                if (order == null || order.Status != PosSaleOrderStatus.Completed)
                    return;
                await run(svc, order);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Auto e-invoice failed for order {OrderId}", orderId);
            }
        });
    }
}
