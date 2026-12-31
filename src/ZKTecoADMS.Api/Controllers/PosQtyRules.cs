using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Quy tắc số lượng nguyên / thập phân theo cấu hình hàng hóa.</summary>
public static class PosQtyRules
{
    public static bool IsWhole(decimal qty) => qty == decimal.Truncate(qty);

    /// <summary>Số lượng như lúc nằm trong CSDL: cột giữ 4 số lẻ.</summary>
    public static decimal Stored(decimal qty) => Math.Round(qty, 4, MidpointRounding.AwayFromZero);

    /// <summary>
    /// Bỏ phần dư của phép tính số thực trên máy bán: 1,9999999999999998 là 2; 1 − 0,1 mười lần còn 1e-16 là 0. Trước đây số dư đó
    /// qua được bước kiểm «lớn hơn 0» rồi ghi xuống thành 0,0000 — đơn có dòng số lượng 0 thì không lưu, xóa, thu tiền được nữa.
    /// Số lẻ thật hơn 4 chữ số (hàng bán theo diện tích) giữ nguyên để thành tiền khớp máy bán.
    /// </summary>
    public static decimal Clean(decimal qty)
    {
        var stored = Stored(qty);
        return stored == 0 || Math.Abs(qty - stored) < 0.000000001m ? stored : qty;
    }

    /// <summary>Dịch vụ tính giờ (karaoke / bi-a / phòng): SL do đồng hồ tính, luôn lẻ được — không theo cờ.</summary>
    public static bool IsTimedService(PosProduct product) =>
        product.ProductType == PosProductType.Service &&
        PosServiceBillingHelper.IsTimed(product.ServiceBillingMode);

    /// <summary>Gói buổi / thẻ tập: số buổi cấp = số gói × buổi/gói nên chỉ bán số nguyên.</summary>
    public static bool IsSessionPack(PosProduct product) => product.SessionPackCount > 0;

    /// <summary>
    /// Hàng được phép bật «Bán số lẻ»: mọi loại (hàng hóa, NVL, topping, dịch vụ, combo) trừ hàng seri,
    /// gói buổi / thẻ tập và dịch vụ tính giờ (đã tự tính SL lẻ theo phút).
    /// </summary>
    public static bool CanUseDecimal(PosProduct product) =>
        !product.RequiresSerial && !IsSessionPack(product) && !IsTimedService(product);

    /// <summary>Lý do không bật được «Bán số lẻ»; null = bật được.</summary>
    public static string? DecimalBlockedReason(PosProduct product)
    {
        if (product.RequiresSerial) return "Hàng bắt buộc seri chỉ bán số nguyên.";
        if (IsSessionPack(product)) return "Gói buổi / thẻ tập chỉ bán số nguyên.";
        if (IsTimedService(product)) return "Dịch vụ tính giờ đã tự tính số giờ lẻ theo đồng hồ.";
        return null;
    }

    /// <summary>
    /// ĐVT cân đo (kg, lít, mét…): hàng mới tạo từ tệp / hóa đơn / ảnh menu bật sẵn «Bán số lẻ» — không thì phiếu nhập 12,5 kg bị
    /// từ chối cả phiếu, và quầy không bán được nửa ký.
    /// </summary>
    public static bool IsMeasuredUnit(string? unitName) =>
        Services.PosProductNameMatch.FoldKey(unitName) is "kg" or "ki" or "ky" or "kilogam" or "kilogram" or "kilo" or "gam" or "gram"
            or "lang" or "yen" or "tan" or "lit" or "l" or "m" or "met"; // không xét «tạ»: bỏ dấu trùng «tá» (12 cái)

    /// <summary>Hàng đang bán được số lẻ (đã bật cờ và loại hàng cho phép).</summary>
    public static bool AllowsDecimal(PosProduct product) =>
        (product.AllowDecimalQty || product.AllowAreaQty) && CanUseDecimal(product);

    /// <summary>
    /// Null = hợp lệ. Không cho thập phân nếu hàng chưa bật AllowDecimalQty.
    /// Hàng bắt buộc seri và gói buổi / thẻ tập luôn phải số nguyên.
    /// </summary>
    public static string? ValidateLineQty(PosProduct product, decimal qty, string actionLabel)
    {
        if (qty <= 0)
            return $"{actionLabel}: số lượng phải > 0 («{product.Name}»).";

        if (!IsWhole(qty) && !AllowsDecimal(product))
        {
            if (product.RequiresSerial)
                return $"{actionLabel}: «{product.Name}» bắt buộc seri — số lượng phải là số nguyên.";
            if (IsSessionPack(product))
                return $"{actionLabel}: «{product.Name}» là gói buổi / thẻ tập — số lượng phải là số nguyên.";
            return $"{actionLabel}: «{product.Name}» chưa cho phép SL thập phân. Bật «Bán số lẻ» trong hàng hóa để bán/nhập {qty}.";
        }

        return null;
    }

    /// <summary>
    /// Số món / combo làm được từ tồn thành phần. Hàng bán số lẻ giữ phần lẻ (còn 0,7 combo vẫn bán được 0,5) —
    /// làm tròn xuống số nguyên trước đây báo «Hết hàng». Hàng số nguyên vẫn làm tròn xuống.
    /// </summary>
    public static decimal CanMake(decimal componentOnHand, decimal qtyPerUnit, bool allowFraction)
    {
        if (qtyPerUnit <= 0) return 0;
        var raw = componentOnHand / qtyPerUnit;
        return allowFraction ? Math.Floor(raw * 10000m) / 10000m : Math.Floor(raw);
    }

    /// <summary>
    /// Combo bán số lẻ: thành phần seri / gói buổi không chia được (0,5 combo không cấp được nửa buổi hay nửa máy).
    /// Null = hợp lệ.
    /// </summary>
    public static string? ValidateComboComponentQty(PosProduct combo, PosProduct component, decimal lineQty, string actionLabel)
    {
        if (IsWhole(lineQty)) return null;
        if (component.RequiresSerial)
            return $"{actionLabel}: combo «{combo.Name}» có hàng seri «{component.Name}» — số lượng phải là số nguyên.";
        if (IsSessionPack(component))
            return $"{actionLabel}: combo «{combo.Name}» có gói buổi «{component.Name}» — số lượng phải là số nguyên.";
        return null;
    }
}
