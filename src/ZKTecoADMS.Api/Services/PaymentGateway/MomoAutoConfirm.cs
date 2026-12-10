namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Quyết định «tự xác nhận» cho loa MoMo và cờ đối soát. Loa chỉ gửi SỐ TIỀN (không mã đơn), nên việc khớp
/// đơn chỉ dựa trên số tiền + khung giờ. Đây là CHỖ DỄ SAI nhất của tính năng:
///   (a) hai đơn cùng số tiền → không biết đơn nào (Duplicate — KHÔNG tự khớp);
///   (b) đúng số tiền nhưng là khách khác / không phải đơn này (Single vẫn có thể sai — cờ mềm để đối soát);
///   (c) khách chuyển thiếu / thừa → không khớp đúng số tiền (NoMatch);
///   (d) loa báo trùng tran_id → chặn ở tầng idempotent trước khi tới đây;
///   (e) loa báo trễ, đơn đã đóng tay → không còn đơn chờ (NoMatch);
///   (f) nhiều thu ngân / chi nhánh cùng cửa hàng → dễ có hai đơn cùng số tiền (Duplicate).
/// Vì vậy mọi lần tự khớp đều gắn cờ «khớp mềm» để báo cáo đối soát rà lại.
/// </summary>
public static class MomoAutoConfirm
{
    public enum MatchKind
    {
        /// <summary>Không có đơn chờ nào đúng số tiền trong khung giờ.</summary>
        NoMatch,
        /// <summary>Đúng 1 đơn chờ cùng số tiền → tự xác nhận (khớp MỀM theo số tiền).</summary>
        Single,
        /// <summary>≥2 đơn chờ cùng số tiền → KHÔNG tự khớp, cần thu ngân kiểm tra.</summary>
        Duplicate,
    }

    /// <summary>Khung thời gian lùi về quá khứ để tìm đơn chờ cùng số tiền.</summary>
    public static readonly TimeSpan MatchWindow = TimeSpan.FromHours(2);

    public static MatchKind Decide(int sameAmountWaitingCount) => sameAmountWaitingCount switch
    {
        <= 0 => MatchKind.NoMatch,
        1 => MatchKind.Single,
        _ => MatchKind.Duplicate,
    };

    // Cờ nhúng vào TransferContent (không cần thêm cột → không cần migration). Báo cáo đối soát đọc lại.
    public const string FlagSoftMatched = "#AUTO_OK";    // đã tự khớp theo số tiền (khớp mềm)
    public const string FlagDuplicate = "#AUTO_DUP";     // ≥2 đơn cùng số tiền, chưa tự khớp
    public const string FlagNoMatch = "#AUTO_NONE";      // không khớp đơn nào

    public static string FlagOf(MatchKind kind) => kind switch
    {
        MatchKind.Single => FlagSoftMatched,
        MatchKind.Duplicate => FlagDuplicate,
        _ => FlagNoMatch,
    };

    /// <summary>Gắn cờ vào cuối nội dung chuyển khoản (bỏ cờ cũ nếu lỡ có).</summary>
    public static string Mark(string? baseContent, MatchKind kind)
    {
        // Dấu «đã xử lý» (TransferReview) phải luôn nằm CUỐI — ghi chú của nó đọc tới hết chuỗi.
        var content = baseContent ?? "";
        var r = content.LastIndexOf(TransferReview.Marker, StringComparison.Ordinal);
        var review = r < 0 ? "" : content[r..];
        var text = StripFlag(r < 0 ? content : content[..r]);
        var flag = FlagOf(kind);
        var marked = string.IsNullOrEmpty(text) ? flag : $"{text} {flag}";
        return review.Length == 0 ? marked : $"{marked} {review}";
    }

    public static string StripFlag(string? content)
    {
        var text = (content ?? string.Empty);
        foreach (var f in new[] { FlagSoftMatched, FlagDuplicate, FlagNoMatch })
            text = text.Replace(f, string.Empty, StringComparison.Ordinal);
        return text.Trim();
    }

    public static bool HasFlag(string? content, string flag) =>
        !string.IsNullOrEmpty(content) && content.Contains(flag, StringComparison.Ordinal);
}
