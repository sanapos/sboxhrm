namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Cờ đối soát chung cho tiền chuyển khoản (Tingee + loa MoMo), nhúng vào TransferContent như cờ #AUTO_* của loa —
/// không thêm cột nên không cần migration. Dấu «đã xử lý» (TransferReview) luôn ở CUỐI nên cờ chèn trước nó.
/// </summary>
public static class PayFlags
{
    /// <summary>Tiền về cho đơn / mã đã nhận đủ tiền trước đó → khách có thể chuyển trùng, cần hoàn.</summary>
    public const string Duplicate = "#PAY_DUP";
    /// <summary>Cửa hàng hết lượt thông báo Tingee: vẫn ghi nhận tiền nhưng không tự xác nhận đơn.</summary>
    public const string NoCredit = "#PAY_NOCREDIT";
    /// <summary>Loa MoMo chưa khai khóa: tiền chưa xác thực, không bao giờ tự chốt đơn.</summary>
    public const string Unverified = "#PAY_UNVERIFIED";
    /// <summary>Lần chuyển bù của một lệnh đã nhận thiếu.</summary>
    public const string TopUp = "#PAY_TOPUP";

    static readonly string[] All = [Duplicate, NoCredit, Unverified, TopUp];

    public static bool Has(string? content, string flag) =>
        !string.IsNullOrEmpty(content) && content.Contains(flag, StringComparison.Ordinal);

    /// <summary>Thêm cờ (không lặp), giữ dấu «đã xử lý» ở cuối.</summary>
    public static string Mark(string? content, string flag)
    {
        var text = content ?? "";
        if (Has(text, flag)) return text;
        var r = text.LastIndexOf(TransferReview.Marker, StringComparison.Ordinal);
        var review = r < 0 ? "" : text[r..];
        var head = (r < 0 ? text : text[..r]).Trim();
        var marked = head.Length == 0 ? flag : $"{head} {flag}";
        var result = review.Length == 0 ? marked : $"{marked} {review}";
        return result.Length <= TransferReview.MaxContentLength ? result : result[..TransferReview.MaxContentLength];
    }

    public static string Strip(string? content)
    {
        var text = content ?? "";
        foreach (var f in All) text = text.Replace(f, string.Empty, StringComparison.Ordinal);
        return text.Trim();
    }

    /// <summary>Lệnh cần thu ngân xử lý tay — app không được tự chốt đơn theo lệnh này.</summary>
    public static bool NeedsCashier(string? content, Domain.Enums.PosTransferPaymentIntentStatus status) =>
        status == Domain.Enums.PosTransferPaymentIntentStatus.Underpaid
        || Has(content, Duplicate) || Has(content, NoCredit) || Has(content, Unverified);
}
