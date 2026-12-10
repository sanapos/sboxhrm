using System.Globalization;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Dấu «Đã xử lý» của báo cáo đối soát tiền về: thu ngân / quản lý đã rà tay một khoản lệch (khớp mềm, không có
/// đơn, trùng tiền, thiếu tiền…) thì đánh dấu để nó rời mục «Cần rà». Nhúng vào CUỐI TransferContent giống cờ
/// #AUTO_* — không thêm cột nên không cần migration (máy chủ nào chưa chạy migration cũng không lỗi truy vấn).
/// Dạng: «… #XL:2026-12-10T08:30Z|nguoi@xu.ly|ghi chú». Ghi chú luôn là phần cuối nên được chứa «|».
/// </summary>
public static class TransferReview
{
    public const string Marker = "#XL:";
    public const int MaxContentLength = 500; // = MaxLength của TransferContent

    public sealed record Info(DateTime At, string By, string? Note);

    public static Info? Parse(string? content)
    {
        if (string.IsNullOrEmpty(content)) return null;
        var i = content.LastIndexOf(Marker, StringComparison.Ordinal);
        if (i < 0) return null;
        var parts = content[(i + Marker.Length)..].Split('|', 3);
        if (!DateTime.TryParseExact(parts[0].Trim(), "yyyy-MM-dd'T'HH:mm'Z'", CultureInfo.InvariantCulture,
                DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var at))
            return null;
        var by = parts.Length > 1 ? parts[1].Trim() : "";
        var note = parts.Length > 2 ? parts[2].Trim() : null;
        return new Info(DateTime.SpecifyKind(at, DateTimeKind.Utc), by, string.IsNullOrEmpty(note) ? null : note);
    }

    /// <summary>Nội dung không kèm dấu đã xử lý (giữ nguyên cờ #AUTO_*).</summary>
    public static string? Strip(string? content)
    {
        if (string.IsNullOrEmpty(content)) return content;
        var i = content.LastIndexOf(Marker, StringComparison.Ordinal);
        return i < 0 ? content : content[..i].TrimEnd();
    }

    public static string Apply(string? content, DateTime atUtc, string? by, string? note)
    {
        var text = Strip(content) ?? "";
        var who = Clean(by, 60);
        var head = $"{Marker}{atUtc.ToUniversalTime():yyyy-MM-dd'T'HH:mm'Z'}|{who}|";
        // Cắt ghi chú cho vừa cột; nội dung gốc (có cờ #AUTO_*) không được cắt.
        var room = MaxContentLength - text.Length - (text.Length > 0 ? 1 : 0) - head.Length;
        var n = Clean(note, Math.Max(0, room));
        var tail = head + n;
        var result = text.Length > 0 ? $"{text} {tail}" : tail;
        return result.Length <= MaxContentLength ? result : result[..MaxContentLength];
    }

    static string Clean(string? s, int max)
    {
        var t = (s ?? "").Replace('\r', ' ').Replace('\n', ' ').Trim();
        return t.Length <= max ? t : t[..max].TrimEnd();
    }
}
