namespace ZKTecoADMS.Infrastructure.Services.Push;

/// <summary>Người đọc thông báo — quyết định app nào trên máy nhận bản đẩy.</summary>
public enum PushAudience
{
    /// <summary>Việc của chủ / quản lý: đơn bán, cần duyệt, cảnh báo, kho, báo cáo, hệ thống.</summary>
    Manager,

    /// <summary>Việc của chính nhân viên: lịch, lương, nghỉ, chấm công, công việc, bản tin.</summary>
    Staff,

    /// <summary>Vận hành bán hàng tại quán: món xong, khách gọi, đơn QR, đặt bàn, gửi thu ngân.</summary>
    Ops,
}

/// <summary>
/// Một máy cài nhiều app SBOX (POS, BOSS, Nhân Viên, HRM… cùng khóa máy <c>DeviceKey</c>) đăng ký nhiều token FCM
/// cho cùng một người → trước đây nhận trùng mỗi thông báo ở mọi app. Nay mỗi máy chỉ nhận một bản ở app hợp nhất
/// với loại thông báo. Token chưa ghi app / khóa máy (app bản cũ) vẫn nhận như trước.
/// </summary>
public static class PushAppRouting
{
    public const string Pos = "pos";
    public const string Kds = "kds";
    public const string Boss = "boss";
    public const string Staff = "staff";
    public const string Hrm = "hrm";

    static readonly string[] KnownApps = [Pos, Kds, Boss, Staff, Hrm];

    static readonly string[] ManagerOrder = [Boss, Hrm, Pos, Staff];
    static readonly string[] StaffOrder = [Staff, Hrm, Boss, Pos];
    static readonly string[] OpsOrder = [Pos, Staff, Hrm];

    /// <summary>Vai trò được vào app BOSS (khớp <c>StoreRoleHelper.isBossRole</c> ở app) — người khác mở BOSS bị chặn.</summary>
    static readonly HashSet<string> BossRoles = new(StringComparer.OrdinalIgnoreCase)
    {
        "Admin", "StoreOwner", "Director", "Manager", "SuperAdmin",
    };

    /// <summary>Loại thực thể vận hành tại quán (thu ngân / phục vụ xử lý ngay).</summary>
    static readonly HashSet<string> OpsEntities = new(StringComparer.OrdinalIgnoreCase)
    {
        "PosQrTableOrder", "PosQrOnlineOrder", "PosResourceReservation",
        "PosKitchenReady", "PosPaymentRequest", "PosTableCall",
    };

    /// <summary>Loại thực thể chủ / quản lý theo dõi (dù mã nhóm là gì).</summary>
    static readonly HashSet<string> ManagerEntities = new(StringComparer.OrdinalIgnoreCase)
    {
        "PosSaleOrder", "PosPurchaseReceipt", "PosProduct", "PosReportExpiry", "PosCashierShift",
        "PosRemoteApproval", "PosOwnerAlert", "AiMorningBrief",
    };

    /// <summary>Nhóm thông báo về chính nhân viên.</summary>
    static readonly HashSet<string> StaffCategories = new(StringComparer.OrdinalIgnoreCase)
    {
        "attendance", "mobile_attendance", "travel_attendance", "shift", "leave", "overtime", "business_trip",
        "payroll", "salary", "penalty", "allowance", "kpi", "task", "communication", "internal_comm", "meal",
        "production", "benefit",
    };

    /// <summary>"POS " → "pos"; app lạ / rỗng → null (coi như app bản cũ).</summary>
    public static string? NormalizeApp(string? app)
    {
        if (string.IsNullOrWhiteSpace(app)) return null;
        var a = app.Trim().ToLowerInvariant();
        return Array.IndexOf(KnownApps, a) >= 0 ? a : null;
    }

    public static bool IsBossRole(string? role) => role != null && BossRoles.Contains(role.Trim());

    /// <summary>
    /// Phân loại theo dữ liệu đẩy: <paramref name="notificationType"/> (Info / ApprovalRequired…),
    /// <paramref name="categoryCode"/> (pos, leave…), <paramref name="relatedEntityType"/> (PosSaleOrder…).
    /// </summary>
    public static PushAudience Classify(string? notificationType, string? categoryCode, string? relatedEntityType)
    {
        var entity = relatedEntityType?.Trim() ?? "";
        if (OpsEntities.Contains(entity)) return PushAudience.Ops;
        // Yêu cầu chờ duyệt (đơn nghỉ, tăng ca… gửi người duyệt) là việc quản lý dù thuộc nhóm nhân viên.
        if (string.Equals(notificationType, "ApprovalRequired", StringComparison.OrdinalIgnoreCase)
            || notificationType == "4")
            return PushAudience.Manager;
        if (ManagerEntities.Contains(entity)) return PushAudience.Manager;
        var cat = categoryCode?.Trim() ?? "";
        if (StaffCategories.Contains(cat)) return PushAudience.Staff;
        return PushAudience.Manager;
    }

    public static PushAudience Classify(IDictionary<string, string>? data, string? androidTag = null)
    {
        string? Get(string k) => data != null && data.TryGetValue(k, out var v) ? v : null;
        var entity = Get("relatedEntityType");
        if (string.IsNullOrEmpty(entity) && Get("type") == "pos_remote_approval") entity = "PosRemoteApproval";
        return Classify(Get("notificationType"), Get("categoryCode") ?? androidTag, entity);
    }

    /// <summary>Thứ tự app ưu tiên (nhỏ = ưu tiên). App ngoài danh sách (KDS…) xếp sau cùng.</summary>
    public static int Rank(string app, PushAudience audience, bool bossAllowed)
    {
        var order = audience switch
        {
            PushAudience.Staff => StaffOrder,
            PushAudience.Ops => OpsOrder,
            _ => ManagerOrder,
        };
        var i = Array.IndexOf(order, app);
        var rank = i >= 0 ? i : 10 + (app == Boss ? 0 : 1);
        // Tài khoản không phải chủ / quản lý: app BOSS chặn ngay sau đăng nhập → chỉ nhận ở đó khi máy không còn app nào khác.
        if (app == Boss && !bossAllowed) rank += 50;
        return rank;
    }

    /// <summary>
    /// Lọc token của MỘT người: mỗi khóa máy (có app) chỉ giữ token của app ưu tiên nhất; token thiếu app hoặc
    /// thiếu khóa máy giữ nguyên. Thứ tự token còn lại giữ như đầu vào.
    /// </summary>
    public static List<T> SelectPerDevice<T>(
        IReadOnlyList<T> tokens,
        Func<T, string?> deviceKey,
        Func<T, string?> app,
        PushAudience audience,
        bool bossAllowed)
    {
        if (tokens.Count < 2) return tokens.ToList();
        var best = new Dictionary<string, (int Rank, int Index)>(StringComparer.Ordinal);
        for (var i = 0; i < tokens.Count; i++)
        {
            var key = deviceKey(tokens[i]);
            var a = NormalizeApp(app(tokens[i]));
            if (string.IsNullOrWhiteSpace(key) || a == null) continue;
            var r = Rank(a, audience, bossAllowed);
            // Cùng hạng (hiếm: hai token cùng app cùng máy) → giữ token đăng ký sau (đứng sau trong danh sách).
            if (!best.TryGetValue(key, out var cur) || r <= cur.Rank) best[key] = (r, i);
        }
        var result = new List<T>(tokens.Count);
        for (var i = 0; i < tokens.Count; i++)
        {
            var key = deviceKey(tokens[i]);
            var a = NormalizeApp(app(tokens[i]));
            if (string.IsNullOrWhiteSpace(key) || a == null || best[key].Index == i)
                result.Add(tokens[i]);
        }
        return result;
    }
}
