using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Sinh số chứng từ thẻ kho (kiểu KiotViet).</summary>
/// <remarks>
/// Phần ngày theo giờ Việt Nam như mã HĐ (<see cref="PosSaleStockHelper.NextOrderNoAsync"/>). Trước dùng
/// DateTime.UtcNow → từ 0h đến 7h sáng giờ VN mã ghi ngày hôm trước (phiếu trả TH261214… lúc đã là 15/12).
/// </remarks>
internal static class PosStockDocumentNo
{
    /// <summary>Phần ngày «yyMMdd» theo giờ VN của thời điểm UTC [utcNow].</summary>
    internal static string DatePart(DateTime utcNow) =>
        VnTimeHelper.UtcToVn(DateTime.SpecifyKind(utcNow, DateTimeKind.Utc)).ToString("yyMMdd");

    private static string Stamp(string prefix) =>
        prefix + DatePart(DateTime.UtcNow) + Random.Shared.Next(1000, 9999);

    public static string NewAdjust() => Stamp(AdjustPrefix);

    /// <summary>
    /// Tồn đầu kỳ khi tạo hàng / biến thể / nhập Excel (và chuyển sang quản lý tồn theo biến thể). Tiền tố riêng để
    /// báo cáo kết quả kinh doanh không tính tồn đầu kỳ là «thừa kho» như điều chỉnh tay (mã DC).
    /// </summary>
    public static string NewOpening() => Stamp("TDK");

    /// <summary>Tiền tố số chứng từ điều chỉnh tồn sửa tay (xem <see cref="NewAdjust"/>).</summary>
    public const string AdjustPrefix = "DC";

    public static string NewCostUpdate() => Stamp("CP");

    public static string NewIssue() => Stamp("XK");

    public static string NewCount() => Stamp("KK");

    public static string NewReturn() => Stamp("TH");

    public static string NewPurchaseReceipt() => Stamp("PN");

    public static string NewPurchaseReturn() => Stamp("THN");

    public static string NewSupplierPayment() => Stamp("TTN");

    public static string NewCustomerPayment() => Stamp("TTK");
}
