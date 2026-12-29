using System.Text.Json;
using System.Text.Json.Nodes;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Giảm giá đơn theo % (<see cref="PosSaleOrder.DiscountPercent"/>). Trước đây đơn chỉ nhớ số tiền: đặt 10% rồi rời bàn, vào
/// lại là 20.000 đ cứng — gọi thêm món không được giảm thêm.
/// <para><see cref="PosSaleOrder.Discount"/> luôn là tổng tiền giảm của đơn: phần thu ngân đặt + khuyến mãi trên cả hóa đơn.
/// % chỉ tính cho phần thu ngân đặt, trên tiền hàng sau giảm giá từng dòng (cùng cách máy bán tính).</para>
/// </summary>
public static class PosOrderDiscountHelper
{
    /// <summary>Phần thu ngân đặt theo % khi tiền hàng là <paramref name="goods"/>; 0 khi đơn không giảm theo %.</summary>
    public static decimal Share(decimal? percent, decimal goods) =>
        percent is > 0 ? Money(Math.Max(0, goods) * percent.Value / 100m) : 0;

    /// <summary>Giảm giá của đơn khi tiền hàng là <paramref name="goods"/>: theo % thì tính lại, theo số tiền thì giữ nguyên.</summary>
    public static decimal On(PosSaleOrder order, decimal goods) =>
        order.DiscountPercent is > 0
            ? Math.Min(Math.Max(0, goods), Share(order.DiscountPercent, goods) + BillPromo(order))
            : order.Discount;

    /// <summary>Tiền hàng vừa đổi trên máy chủ (khách gọi thêm qua QR, chốt giờ) và đã cộng vào tổng đơn → tính lại phần giảm.</summary>
    public static void Rescale(PosSaleOrder order, decimal goods)
    {
        var next = On(order, goods);
        order.Total = Math.Max(0, order.Total + order.Discount - next);
        order.Discount = next;
    }

    /// <summary>Máy bán lưu đơn. App cũ không gửi % (<paramref name="percent"/> null): số tiền giữ nguyên thì vẫn là giảm theo %
    /// đã đặt; số tiền khác đi thì là thu ngân vừa đặt số cứng.</summary>
    public static void ApplyFromClient(PosSaleOrder order, decimal amount, decimal? percent)
    {
        var next = Money(amount);
        if (percent is { } p) order.DiscountPercent = Rate(p);
        else if (next != order.Discount) order.DiscountPercent = null;
        order.Discount = next;
    }

    /// <summary>
    /// Gộp bàn: giảm giá của bàn nguồn đi theo món sang bàn đích (gọi khi món đã chuyển, trước khi tính lại tổng).
    /// Bàn đích đang giảm theo % thì món chuyển sang cũng được giảm, như gọi thêm; hai bàn hai mức khác nhau thì cộng số tiền
    /// của mỗi bàn, từ đó là số cứng.
    /// </summary>
    public static void Merge(PosSaleOrder target, PosSaleOrder source, bool targetWasEmpty)
    {
        var sourcePromo = BillPromo(source);
        var keep =
            target.DiscountPercent is > 0
                && (source.Discount <= sourcePromo || source.DiscountPercent == target.DiscountPercent) ? target.DiscountPercent
            : targetWasEmpty ? source.DiscountPercent
            : null;
        if (keep is > 0) AddBillPromo(target, sourcePromo);
        else target.Discount += source.Discount;
        target.DiscountPercent = keep;
        source.Discount = 0;
        source.DiscountPercent = null;
    }

    /// <summary>Phần khuyến mãi trên cả hóa đơn đang nằm trong Discount (máy bán ghi ở PromotionsJson «bill»), không quá số
    /// khuyến mãi máy chủ đã công nhận.</summary>
    static decimal BillPromo(PosSaleOrder order)
    {
        if (order.PromotionDiscount <= 0 || string.IsNullOrWhiteSpace(order.PromotionsJson)) return 0;
        try
        {
            using var doc = JsonDocument.Parse(order.PromotionsJson);
            return doc.RootElement.ValueKind == JsonValueKind.Object
                && doc.RootElement.TryGetProperty("bill", out var bill)
                && bill.ValueKind == JsonValueKind.Number && bill.TryGetDecimal(out var amount)
                    ? Math.Clamp(Money(amount), 0, order.PromotionDiscount)
                    : 0;
        }
        catch (JsonException)
        {
            return 0;
        }
    }

    static void AddBillPromo(PosSaleOrder order, decimal amount)
    {
        if (amount <= 0) return;
        JsonObject root;
        try { root = JsonNode.Parse(order.PromotionsJson ?? "{}") as JsonObject ?? []; }
        catch (JsonException) { root = []; }
        root["bill"] = BillPromo(order) + amount;
        order.PromotionDiscount = Math.Max(0, order.PromotionDiscount) + amount;
        order.PromotionsJson = root.ToJsonString(Plain);
    }

    static readonly JsonSerializerOptions Plain = new() { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    static decimal Money(decimal v) => Math.Round(v, 0, MidpointRounding.AwayFromZero);

    /// <summary>Mức % máy bán gửi → mức lưu lại: trong 0–100, 0 = không giảm theo % (null).</summary>
    public static decimal? Rate(decimal v)
    {
        var p = Math.Round(Math.Clamp(v, 0, 100), 4, MidpointRounding.AwayFromZero);
        return p > 0 ? p : null;
    }
}
