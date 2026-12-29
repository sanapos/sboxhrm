using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Giảm giá theo % của từng dòng món (<see cref="PosSaleOrderLine.DiscountPercent"/>). Trước đây dòng chỉ nhớ số tiền: giảm 10%
/// một món rồi rời bàn, vào lại là 20.000 đ cứng — tăng số lượng không được giảm thêm.
/// <para><see cref="PosSaleOrderLine.DiscountAmount"/> luôn là tổng tiền giảm của dòng: phần thu ngân đặt + khuyến mãi của món.
/// % chỉ tính cho phần thu ngân đặt, trên thành tiền trước giảm; phần còn lại là khuyến mãi, giữ nguyên số tiền.</para>
/// </summary>
public static class PosLineDiscountHelper
{
    /// <summary>Thành tiền trước giảm.</summary>
    public static decimal Gross(PosSaleOrderLine line) => line.LineTotal + line.DiscountAmount;

    /// <summary>Phần theo % đang nằm trong tiền giảm của dòng; 0 khi dòng giảm số tiền cố định.</summary>
    public static decimal ByRate(PosSaleOrderLine line) =>
        Math.Min(line.DiscountAmount, PosOrderDiscountHelper.Share(line.DiscountPercent, Gross(line)));

    /// <summary>Tiền giảm khi thành tiền đổi từ <paramref name="oldGross"/> sang <paramref name="gross"/>: phần theo % tính lại,
    /// phần còn lại giữ nguyên; không giảm quá thành tiền.</summary>
    public static decimal On(decimal? percent, decimal amount, decimal oldGross, decimal gross)
    {
        var rest = Math.Max(0, amount - PosOrderDiscountHelper.Share(percent, oldGross));
        return Math.Min(rest + PosOrderDiscountHelper.Share(percent, gross), Math.Max(0, gross));
    }

    /// <summary>Tiền giảm của dòng nếu thành tiền là <paramref name="gross"/>.</summary>
    public static decimal On(PosSaleOrderLine line, decimal gross) =>
        On(line.DiscountPercent, line.DiscountAmount, Gross(line), gross);

    /// <summary>Thành tiền vừa đổi trên máy chủ (đổi giá lúc chép đơn) → tính lại tiền giảm và còn lại của dòng.</summary>
    public static void Rescale(PosSaleOrderLine line, decimal gross)
    {
        line.DiscountAmount = On(line, gross);
        line.LineTotal = Math.Max(0, gross - line.DiscountAmount);
    }
}
