using System.Text.Json;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Phụ thu / phí dịch vụ của một đơn (<see cref="PosSaleOrder.SurchargePercent"/>). Trước đây đơn chỉ nhớ số tiền: mở bàn là
/// phí về 0 (mức tự điền của cửa hàng chỉ có ở đơn bán nhanh), phí 5% mở lại thành số cứng — gọi thêm món không tính thêm.
/// </summary>
public static class PosOrderSurchargeHelper
{
    public readonly record struct StoreDefault(bool IsPercent, decimal Value);

    /// <summary>Mức tự điền trong thiết lập «Phụ thu &amp; phí giao hàng» (ExtraJson.fees); null khi tắt hoặc để trống.</summary>
    public static StoreDefault? ReadDefault(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return null;
        try
        {
            using var doc = JsonDocument.Parse(extraJson);
            if (Get(doc.RootElement, "fees") is not { ValueKind: JsonValueKind.Object } fees) return null;
            if (!Flag(Get(fees, "enableSurcharge"))) return null;
            var value = Number(Get(fees, "surchargeDefault"));
            return value > 0 ? new StoreDefault(Flag(Get(fees, "surchargeIsPercent")), value) : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>Đơn máy chủ tự tạo cho bàn (mở bàn, khách gọi QR, nhận bàn đặt) mang sẵn mức của cửa hàng. Số tiền cố định
    /// chỉ ghi khi đã có món — bàn vừa mở chưa gọi gì không được có tiền phải trả.</summary>
    public static void Seed(PosSaleOrder order, string? extraJson)
    {
        if (order.SurchargePercent != null || order.SurchargeAmount > 0) return;
        if (ReadDefault(extraJson) is not { } store) return;
        if (store.IsPercent)
        {
            order.SurchargePercent = Clamp(store.Value);
            Rescale(order);
        }
        else if (order.Total > 0)
        {
            order.SurchargePercent = 0;
            order.SurchargeAmount = Money(store.Value);
        }
    }

    /// <summary>Tiền hàng vừa đổi trên máy chủ (khách gọi thêm, tách, gộp, chốt giờ) → phụ thu theo % tính lại, cùng cách máy
    /// bán tính: trên tiền hàng sau giảm giá đơn, trước voucher và điểm.</summary>
    public static void Rescale(PosSaleOrder order)
    {
        if (order.SurchargePercent is not > 0) return;
        var goods = Math.Max(0, order.Total) + Math.Max(0, order.VoucherDiscount) + Math.Max(0, order.PointsDiscount);
        order.SurchargeAmount = Money(goods * order.SurchargePercent.Value / 100m);
    }

    /// <summary>Máy bán lưu đơn. App cũ không gửi % (<paramref name="percent"/> null): số tiền giữ nguyên thì vẫn là phí theo %
    /// đã đặt; số tiền khác đi thì không còn biết là % hay số cứng.</summary>
    public static void ApplyFromClient(PosSaleOrder order, decimal amount, decimal? percent)
    {
        var next = Money(amount);
        if (percent is { } p) order.SurchargePercent = Clamp(p);
        else if (next != order.SurchargeAmount) order.SurchargePercent = null;
        order.SurchargeAmount = next;
    }

    /// <summary>Đơn vừa bị bỏ hết món: không còn gì để tính phí. Phí theo % giữ mức cho món gọi sau; số tiền cố định trả về
    /// «chưa đặt» để máy bán điền lại khi có món.</summary>
    public static void ClearForEmptyCart(PosSaleOrder order)
    {
        if (order.SurchargePercent is not > 0 && order.SurchargeAmount > 0) order.SurchargePercent = null;
        order.SurchargeAmount = 0;
    }

    static decimal Money(decimal v) => Math.Round(Math.Max(0, v), 0, MidpointRounding.AwayFromZero);
    static decimal Clamp(decimal v) => Math.Round(Math.Clamp(v, 0, 1000), 4, MidpointRounding.AwayFromZero);

    static JsonElement? Get(JsonElement obj, string name)
    {
        if (obj.ValueKind != JsonValueKind.Object) return null;
        foreach (var p in obj.EnumerateObject())
            if (string.Equals(p.Name, name, StringComparison.OrdinalIgnoreCase))
                return p.Value;
        return null;
    }

    static bool Flag(JsonElement? v) => v is { } e && (e.ValueKind == JsonValueKind.True
        || (e.ValueKind == JsonValueKind.String && bool.TryParse(e.GetString(), out var b) && b)
        || (e.ValueKind == JsonValueKind.Number && e.TryGetInt32(out var n) && n == 1));

    static decimal Number(JsonElement? v) => v is not { } e ? 0
        : e.ValueKind == JsonValueKind.Number && e.TryGetDecimal(out var d) ? d
        : e.ValueKind == JsonValueKind.String && decimal.TryParse(e.GetString(),
            System.Globalization.NumberStyles.Number, System.Globalization.CultureInfo.InvariantCulture, out var s) ? s
        : 0;
}
