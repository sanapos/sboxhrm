namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Phiếu hủy món bếp máy bán gửi lại sau khi mất mạng. Món đã bỏ khỏi đơn ngay trên máy; trước đây phiếu hủy
/// chỉ gửi một lần không chờ nên mất mạng là mất dấu (đơn «tự mất món», báo cáo hủy món, màn bếp, chủ đều không biết).
/// Máy giữ phiếu trong kho offline, có mạng lại thì gửi kèm giờ hủy thật.
/// </summary>
public static class PosKitchenVoidReplay
{
    public const string OfflineNote = "Hủy lúc mất mạng, gửi lại khi có mạng";
    public const string NoApprovalNote = "Chưa có quản lý duyệt (đã in tạm tính)";

    /// <summary>
    /// Giờ hủy máy gửi lên: chỉ nhận trong 30 ngày qua (lệch đồng hồ tối đa 5 phút về sau); ngoài khoảng / thiếu → null
    /// (dùng giờ máy chủ). Giữ nguyên giờ máy (kể cả lệch vài phút) để lần gửi lại so trùng được. Cắt về mili giây để so trùng ổn định giữa máy bán, .NET và PostgreSQL.
    /// </summary>
    public static DateTime? ClampVoidedAt(DateTime? voidedAt, DateTime nowUtc)
    {
        if (voidedAt is not DateTime v) return null;
        var utc = v.Kind switch
        {
            DateTimeKind.Utc => v,
            DateTimeKind.Local => v.ToUniversalTime(),
            _ => DateTime.SpecifyKind(v, DateTimeKind.Utc),
        };
        if (utc > nowUtc.AddMinutes(5) || utc < nowUtc.AddDays(-30)) return null;
        return new DateTime(utc.Ticks - utc.Ticks % TimeSpan.TicksPerMillisecond, DateTimeKind.Utc);
    }

    /// <summary>Khóa so trùng một dòng hủy (tên đã cắt như khi lưu + số lượng làm tròn 3 số lẻ như cột Qty).</summary>
    public static string Key(string? productName, decimal qty)
    {
        var name = (productName ?? "").Trim();
        if (name.Length > 200) name = name[..200];
        return $"{name}\u0001{Math.Round(qty, 3).Normalize()}";
    }

    public static string? Note(string? detail, string? replayNote)
    {
        if (string.IsNullOrWhiteSpace(replayNote)) return detail;
        return string.IsNullOrWhiteSpace(detail) ? replayNote : $"{detail} · {replayNote}";
    }

    static decimal Normalize(this decimal d) => d / 1.000000000000000000000000000000000m;
}
