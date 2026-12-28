namespace ZKTecoADMS.Application.Constants;

/// <summary>
/// Canonical notification category codes and aliases used when persisting preferences
/// or checking whether a user opted out of a category.
/// </summary>
public static class NotificationCategoryCodes
{
    public static readonly HashSet<string> AttendanceGroup = new(StringComparer.OrdinalIgnoreCase)
    {
        "attendance", "device", "travel_attendance"
    };

    /// <summary>
    /// Maps legacy or module-specific codes to a seeded <see cref="Domain.Entities.NotificationCategory"/> code.
    /// Không remap transaction/penalty/meal sang payroll/approval/system — làm sai tiêu đề FCM.
    /// </summary>
    public static string? Normalize(string? code)
    {
        if (string.IsNullOrWhiteSpace(code)) return null;

        return code.Trim().ToLowerInvariant() switch
        {
            "communication" => "internal_comm",
            "salary" => "payroll",
            "employee" => "hr",
            "department" => "hr",
            "account" => "hr",
            "mobile_attendance" => "attendance",
            "travel_attendance" => "travel_attendance",
            // Thu chi / phạt / suất ăn / POS / công tác: giữ mã riêng
            "transaction" => "transaction",
            "cashtransaction" => "transaction",
            "penalty" => "penalty",
            "penaltyticket" => "penalty",
            "meal" => "meal",
            "allowance" => "payroll",
            "store" => "system",
            "license" => "system",
            "shift" => "shift",
            "pos" => "pos",
            "possaleorder" => "pos",
            "posproduct" => "pos",
            "pospurchasereceipt" => "pos",
            PosSale or PosAlert or PosStock or PosTable => "pos",
            "business_trip" => "business_trip",
            "businesstrip" => "business_trip",
            "businesstripcase" => "business_trip",
            "businesstripexpense" => "business_trip",
            _ => code.Trim().ToLowerInvariant()
        };
    }

    // ── Nhóm con của «Bán hàng» ──
    // Chỉ dùng để hỏi người nhận có bật loại này không. Thông báo vẫn lưu và đẩy với mã «pos» (Normalize) nên bản app cũ
    // gom nhóm, mở màn như trước.

    /// <summary>Đơn bán vừa thu tiền, lịch chăm sóc khách báo giá.</summary>
    public const string PosSale = "pos_sale";

    /// <summary>Cảnh báo cho chủ: hủy đơn đã thu tiền, hủy món đã báo bếp, giảm giá lớn, lệch ca, thu trùng.</summary>
    public const string PosAlert = "pos_alert";

    /// <summary>Kho: hàng cần nhập thêm, hạn sử dụng, phiếu nhập hoàn tất.</summary>
    public const string PosStock = "pos_stock";

    /// <summary>Bàn và đơn khách: đơn QR, đơn online, đặt bàn, gọi nhân viên, gửi thu ngân, món đã xong.</summary>
    public const string PosTable = "pos_table";

    public static readonly IReadOnlyList<string> PosTopics = [PosSale, PosAlert, PosStock, PosTable];

    /// <summary>Mã dùng cho công tắc nhận thông báo: nhóm con của «Bán hàng» giữ nguyên, còn lại như <see cref="Normalize"/>.</summary>
    public static string? Topic(string? code)
    {
        var c = code?.Trim().ToLowerInvariant();
        return c != null && PosTopics.Contains(c) ? c : Normalize(code);
    }

    /// <summary>Mã cũ chung cho cả nhóm (bản app cũ chỉ có một công tắc «Bán hàng»); null = không có.</summary>
    public static string? ParentTopic(string? topic) =>
        topic != null && PosTopics.Contains(topic) ? "pos" : null;

    public static bool IsAttendanceGroup(string? code)
    {
        var normalized = Normalize(code);
        return normalized != null && AttendanceGroup.Contains(normalized);
    }
}
