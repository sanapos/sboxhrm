using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Chặn nhập trùng hóa đơn đầu vào: hoàn thành phiếu nhập mà NCC này đã có phiếu khác (chưa hủy, chưa xóa) cùng số hóa
/// đơn + ký hiệu (bỏ khoảng trắng đầu cuối, không phân biệt hoa thường) → từ chối. Chỉ xét khi phiếu có NCC và số hóa đơn.
/// </summary>
internal static class PosPurchaseInvoiceGuard
{
    public static async Task<string?> DuplicateErrorAsync(
        ZKTecoDbContext db, Guid storeId, Guid receiptId, Guid? supplierId, string? invoiceNo, string? invoiceSerial,
        CancellationToken ct = default)
    {
        var no = invoiceNo?.Trim();
        if (supplierId == null || string.IsNullOrEmpty(no)) return null;
        var noLower = no.ToLower();
        var serialLower = (invoiceSerial ?? "").Trim().ToLower();
        var other = await db.PosStockReceipts.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Id != receiptId && r.Deleted == null &&
                        r.SupplierId == supplierId && r.Status != PosPurchaseReceiptStatus.Cancelled &&
                        r.InputInvoiceNo != null && r.InputInvoiceNo.Trim().ToLower() == noLower &&
                        (r.InputInvoiceSerial ?? "").Trim().ToLower() == serialLower)
            .OrderBy(r => r.CreatedAt)
            .Select(r => r.ReceiptNo)
            .FirstOrDefaultAsync(ct);
        if (other == null) return null;
        var label = string.IsNullOrEmpty(serialLower) ? no : $"{invoiceSerial!.Trim()} - {no}";
        return $"Hóa đơn đầu vào {label} của NCC này đã có ở phiếu {other}";
    }
}
