using Microsoft.EntityFrameworkCore;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Số thứ tự mã phiếu thu / chi «{TH|CH}-{yyyyMMdd}-{seq:D4}» = số lớn nhất đã cấp trong ngày + 1.
/// <para>Không sinh bằng cách ĐẾM phiếu: phiếu đã xóa (xóa phiếu, «Xóa hoàn toàn đơn hàng») không được đếm nên số đếm tụt
/// → mã mới trùng phiếu còn hiệu lực (unique (StoreId, TransactionCode) chỉ áp phiếu chưa xóa) → lập phiếu lỗi cả ngày.
/// Tính cả phiếu đã xóa để không cấp lại mã của phiếu đã xóa (bản chụp «Lịch sử thao tác» vẫn đối soát theo mã đó).</para>
/// </summary>
public static class CashTransactionCodeHelper
{
    /// <summary>Số thứ tự lớn nhất đã cấp cho <paramref name="fullPrefix"/> (vd «TH-20261212»), gồm cả phiếu đã xóa.</summary>
    public static async Task<int> MaxSeqAsync(ZKTecoDbContext db, Guid storeId, string fullPrefix, CancellationToken ct = default)
    {
        var p = fullPrefix + "-";
        var codes = await db.CashTransactions.IgnoreQueryFilters().AsNoTracking()
            .Where(x => x.StoreId == storeId && x.TransactionCode.StartsWith(p))
            .Select(x => x.TransactionCode)
            .ToListAsync(ct);
        return codes.Count == 0 ? 0 : codes.Max(Seq);
    }

    /// <summary>Mã kế tiếp; <paramref name="skip"/> = số mã đã cấp trong cùng lô nhưng chưa lưu.</summary>
    public static async Task<string> NextAsync(ZKTecoDbContext db, Guid storeId, string fullPrefix, int skip = 0,
        CancellationToken ct = default) =>
        Format(fullPrefix, await MaxSeqAsync(db, storeId, fullPrefix, ct) + skip + 1);

    public static string Format(string fullPrefix, int seq) => $"{fullPrefix}-{seq:D4}";

    /// <summary>Phần số cuối mã («TH-20261212-0012» → 12); mã lạ → 0.</summary>
    public static int Seq(string? code)
    {
        if (string.IsNullOrEmpty(code)) return 0;
        var i = code.LastIndexOf('-');
        return i >= 0 && int.TryParse(code.AsSpan(i + 1), out var n) && n > 0 ? n : 0;
    }
}
