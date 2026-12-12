namespace ZKTecoADMS.Api.Controllers;

/// <summary>Sinh số chứng từ thẻ kho (kiểu KiotViet).</summary>
internal static class PosStockDocumentNo
{
    public static string NewAdjust() =>
        AdjustPrefix + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    /// <summary>
    /// Tồn đầu kỳ khi tạo hàng / biến thể / nhập Excel (và chuyển sang quản lý tồn theo biến thể). Tiền tố riêng để
    /// báo cáo kết quả kinh doanh không tính tồn đầu kỳ là «thừa kho» như điều chỉnh tay (mã DC).
    /// </summary>
    public static string NewOpening() =>
        "TDK" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    /// <summary>Tiền tố số chứng từ điều chỉnh tồn sửa tay (xem <see cref="NewAdjust"/>).</summary>
    public const string AdjustPrefix = "DC";

    public static string NewCostUpdate() =>
        "CP" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    public static string NewIssue() =>
        "XK" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    public static string NewCount() =>
        "KK" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    public static string NewReturn() =>
        "TH" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    public static string NewPurchaseReceipt() =>
        "PN" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    public static string NewPurchaseReturn() =>
        "THN" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    public static string NewSupplierPayment() =>
        "TTN" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    public static string NewCustomerPayment() =>
        "TTK" + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);
}
