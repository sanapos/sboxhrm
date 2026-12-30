using System.Text.RegularExpressions;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Ghi chú đơn đưa lên tem dán ly: chỉ phần quán hoặc khách gõ, bỏ câu hệ thống tự ghi (đơn online, tọa độ khách,
/// tiền cọc đặt chỗ, đơn tách, bán lúc mất mạng). Cùng cách lọc với cupOrderNote / cupLabelNote của app.
/// </summary>
public static partial class PosOrderNoteText
{
    [GeneratedRegex(
        @"\[ĐẶT NGOÀI GIỜ[^\]]*\]"
        + @"|QR online — quán gọi lại xác nhận\.?"
        + @"|GPS -?[0-9][0-9.,-]*"
        + @"|Cọc đã thu: [0-9.,]+ ?đ"
        + @"|^Tách từ \S+$"
        + @"|Máy khác gọi thêm lúc mất mạng — tách từ [^,]+, chưa thu"
        + @"|(?: ?\| ?)?Bán offline — cần xem lại: .*")]
    private static partial Regex SystemText();

    [GeneratedRegex(@"\s+")]
    private static partial Regex Blank();

    public static string ForLabel(string? orderNote) =>
        string.Join(" · ", SystemText()
            .Replace(Blank().Replace(orderNote ?? "", " ").Trim(), "")
            .Split(" · ", StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries));

    /// <summary>
    /// Phần «slipInfo» của phiếu bếp máy chủ tự gửi (đơn online, đơn trả bằng chuyển khoản): ghi chú cả đơn như phiếu
    /// thu ngân gửi. Không có ghi chú thì null.
    /// </summary>
    public static object? SlipInfo(string? orderNote) =>
        ForLabel(orderNote) is { Length: > 0 } note ? new { orderNote = note } : null;

    /// <summary>Ghi chú trên một tem: ghi chú món trước, rồi ghi chú cả đơn (gõ trùng ở hai ô thì in một lần).</summary>
    public static string? LabelNote(string? lineNote, string? orderNote)
    {
        var line = (lineNote ?? "").Trim();
        var order = ForLabel(orderNote);
        if (order.Length == 0 || line.Contains(order, StringComparison.CurrentCultureIgnoreCase))
            return line.Length == 0 ? null : line;
        return line.Length == 0 ? order : $"{line} · {order}";
    }
}
