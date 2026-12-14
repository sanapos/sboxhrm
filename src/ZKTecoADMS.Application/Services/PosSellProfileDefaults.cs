using System.Text.Json;
using System.Text.Json.Nodes;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Services;

/// <summary>Mặc định hồ sơ ngành — dùng khi đăng ký cửa hàng và khi đổi ngành trên POS.</summary>
public static class PosSellProfileDefaults
{
    public static bool TryParse(string? raw, out PosSellProfile profile)
    {
        profile = PosSellProfile.Retail;
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var t = raw.Trim();
        if (Enum.TryParse<PosSellProfile>(t, ignoreCase: true, out profile))
            return true;
        if (int.TryParse(t, out var n) && Enum.IsDefined(typeof(PosSellProfile), n))
        {
            profile = (PosSellProfile)n;
            return true;
        }

        switch (t.ToLowerInvariant())
        {
            case "banle":
            case "bán lẻ":
            case "retail":
                profile = PosSellProfile.Retail;
                return true;
            case "salon":
            case "nail":
            case "spa":
                profile = PosSellProfile.Salon;
                return true;
            case "bia":
            case "bi-a":
            case "karaoke":
            case "room":
            case "roomhourly":
                profile = PosSellProfile.RoomHourly;
                return true;
            case "fnb":
            case "f&b":
            case "nhahang":
            case "nhà hàng":
            case "cafe":
            case "restaurant":
                profile = PosSellProfile.Restaurant;
                return true;
            case "gym":
            case "fitness":
            case "yoga":
                profile = PosSellProfile.Gym;
                return true;
            case "hotel":
            case "khachsan":
            case "khách sạn":
            case "homestay":
            case "motel":
            case "resort":
            case "luutru":
            case "lưu trú":
                profile = PosSellProfile.Hotel;
                return true;
            default:
                return false;
        }
    }

    /// <summary>
    /// Mặc định đầy đủ của ngành (cửa hàng mới / chưa có ngành trước): cấu trúc + mọi tùy chọn.
    /// </summary>
    public static void Apply(PosStoreSellSettings s)
    {
        ApplyStructure(s);
        foreach (var (key, value) in Preferences(s.SellProfile))
            SetPreference(s, key, value);
    }

    /// <summary>
    /// Đổi ngành trên cửa hàng đang dùng: cấu trúc (sơ đồ, tài nguyên, tính giờ, gói buổi) luôn theo ngành mới;
    /// tùy chọn (tạm tính, khóa đơn nhiều máy, hỏi số khách, hoa hồng, giờ chốt ngày) chỉ đổi khi cửa hàng
    /// CHƯA tự chỉnh — xem <see cref="IsManual"/>. Trước đây đổi ngành ghi đè hết lựa chọn cũ.
    /// </summary>
    public static void Apply(PosStoreSellSettings s, PosSellProfile previousProfile, IReadOnlyCollection<string> manualKeys)
    {
        var current = ReadPreferences(s);
        ApplyStructure(s);
        foreach (var (key, value) in Preferences(s.SellProfile))
        {
            if (IsManual(key, current, previousProfile, manualKeys)) continue;
            SetPreference(s, key, value);
        }
    }

    static void ApplyStructure(PosStoreSellSettings s)
    {
        switch (s.SellProfile)
        {
            case PosSellProfile.Retail:
            case PosSellProfile.Gym:
                s.EnableResources = false;
                s.EnableHourlyBilling = false;
                s.EnableSessionPacks = s.SellProfile == PosSellProfile.Gym;
                s.RequireResourceOnSale = false;
                s.ShowFloorPlan = false;
                break;
            case PosSellProfile.Salon:
                s.EnableResources = true;
                s.EnableHourlyBilling = true;
                s.EnableSessionPacks = true;
                s.RequireResourceOnSale = false;
                s.ShowFloorPlan = true;
                break;
            case PosSellProfile.RoomHourly:
            case PosSellProfile.Hotel:
                s.EnableResources = true;
                s.EnableHourlyBilling = true;
                s.EnableSessionPacks = false;
                s.RequireResourceOnSale = true;
                s.ShowFloorPlan = true;
                break;
            case PosSellProfile.Restaurant:
                s.EnableResources = true;
                s.EnableHourlyBilling = false;
                s.EnableSessionPacks = false;
                s.RequireResourceOnSale = false;
                s.ShowFloorPlan = true;
                break;
        }
    }

    // ── Tùy chọn theo ngành (tôn trọng lựa chọn tay) ────────────────────────────────────────────────
    // Khóa trùng tên trường JSON của app (flutter_client/lib/models/pos_sell_industry.dart — phải giống).

    public const string KeyProvisionalBill = "allowProvisionalBill";
    public const string KeyDraftLock = "enableMultiDeviceDraftLock";
    public const string KeyGuestCount = "promptGuestCountOnOpen";
    public const string KeyStaffCommission = "enableStaffCommission";
    public const string KeyReportDayStartHour = "reportDayStartHour";

    /// <summary>Khóa ExtraJson ghi các tùy chọn cửa hàng đã tự chỉnh (mảng chuỗi).</summary>
    public const string ManualFlagsKey = "manualFlags";

    public static readonly string[] PreferenceKeys =
        [KeyProvisionalBill, KeyDraftLock, KeyGuestCount, KeyStaffCommission, KeyReportDayStartHour];

    /// <summary>Giá trị khi ngành không nói gì về tùy chọn đó (cửa hàng mới tạo).</summary>
    static readonly Dictionary<string, int> Baseline = new()
    {
        [KeyProvisionalBill] = 1,
        [KeyDraftLock] = 0,
        [KeyGuestCount] = 0,
        [KeyStaffCommission] = 0,
        [KeyReportDayStartHour] = 0,
    };

    /// <summary>Tùy chọn ngành đặt sẵn (bool = 0/1). Ngành không đặt khóa nào thì đổi ngành không đụng khóa đó.</summary>
    public static IReadOnlyDictionary<string, int> Preferences(PosSellProfile p) => p switch
    {
        PosSellProfile.Retail => new Dictionary<string, int> { [KeyProvisionalBill] = 1, [KeyDraftLock] = 0, [KeyGuestCount] = 0 },
        PosSellProfile.Salon => new Dictionary<string, int>
            { [KeyProvisionalBill] = 1, [KeyDraftLock] = 1, [KeyGuestCount] = 0, [KeyStaffCommission] = 1 },
        PosSellProfile.RoomHourly => new Dictionary<string, int> { [KeyProvisionalBill] = 1, [KeyDraftLock] = 1, [KeyGuestCount] = 0 },
        // F&B: tạm tính, khóa đơn nhiều máy, hỏi số khách khi mở bàn (báo bếp: nút «Theo ngành» = Báo chế biến).
        PosSellProfile.Restaurant => new Dictionary<string, int> { [KeyProvisionalBill] = 1, [KeyDraftLock] = 1, [KeyGuestCount] = 1 },
        PosSellProfile.Gym => new Dictionary<string, int> { [KeyProvisionalBill] = 0, [KeyDraftLock] = 0, [KeyGuestCount] = 0 },
        PosSellProfile.Hotel => new Dictionary<string, int>
            { [KeyProvisionalBill] = 1, [KeyDraftLock] = 1, [KeyGuestCount] = 1, [KeyReportDayStartHour] = 12 },
        _ => new Dictionary<string, int>(),
    };

    /// <summary>
    /// Cửa hàng đã tự chỉnh tùy chọn này? Có trong danh sách đã ghi, hoặc (cửa hàng cũ chưa có danh sách) giá trị đang
    /// dùng khác mặc định của ngành trước — khác mặc định nghĩa là đã có người đổi.
    /// </summary>
    public static bool IsManual(string key, IReadOnlyDictionary<string, int> current, PosSellProfile previousProfile,
        IReadOnlyCollection<string> manualKeys)
    {
        if (manualKeys.Contains(key, StringComparer.OrdinalIgnoreCase)) return true;
        if (!current.TryGetValue(key, out var now)) return false;
        var expected = Preferences(previousProfile).TryGetValue(key, out var d) ? d : Baseline[key];
        return now != expected;
    }

    public static Dictionary<string, int> ReadPreferences(PosStoreSellSettings s) => new()
    {
        [KeyProvisionalBill] = s.AllowProvisionalBill ? 1 : 0,
        [KeyDraftLock] = s.EnableMultiDeviceDraftLock ? 1 : 0,
        [KeyGuestCount] = s.PromptGuestCountOnOpen ? 1 : 0,
        [KeyStaffCommission] = s.EnableStaffCommission ? 1 : 0,
        [KeyReportDayStartHour] = s.ReportDayStartHour,
    };

    static void SetPreference(PosStoreSellSettings s, string key, int value)
    {
        switch (key)
        {
            case KeyProvisionalBill: s.AllowProvisionalBill = value != 0; break;
            case KeyDraftLock: s.EnableMultiDeviceDraftLock = value != 0; break;
            case KeyGuestCount: s.PromptGuestCountOnOpen = value != 0; break;
            case KeyStaffCommission: s.EnableStaffCommission = value != 0; break;
            case KeyReportDayStartHour: s.ReportDayStartHour = value; break;
        }
    }

    /// <summary>Tùy chọn có giá trị khác giữa hai lần đọc (người dùng vừa tự chỉnh).</summary>
    public static List<string> ChangedPreferenceKeys(IReadOnlyDictionary<string, int> before, PosStoreSellSettings after)
    {
        var now = ReadPreferences(after);
        return PreferenceKeys.Where(k => before.TryGetValue(k, out var b) && b != now[k]).ToList();
    }

    public static IReadOnlyList<string> ReadManualFlags(string? extraJson)
    {
        if (ParseObject(extraJson)?[ManualFlagsKey] is not JsonArray arr) return [];
        return arr.Select(n => n is JsonValue v && v.TryGetValue<string>(out var t) ? t : null)
            .Where(t => !string.IsNullOrWhiteSpace(t))
            .Select(t => t!)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    /// <summary>Thêm <paramref name="keys"/> vào danh sách đã tự chỉnh. JSON hỏng → giữ nguyên chuỗi.</summary>
    public static string? WithManualFlags(string? extraJson, IEnumerable<string> keys)
    {
        var add = keys.Where(k => !string.IsNullOrWhiteSpace(k)).ToList();
        if (add.Count == 0) return extraJson;
        var root = ParseObject(extraJson);
        if (root == null) return extraJson;
        var all = ReadManualFlags(extraJson).ToList();
        foreach (var k in add)
            if (!all.Contains(k, StringComparer.OrdinalIgnoreCase)) all.Add(k);
        root[ManualFlagsKey] = new JsonArray(all.Select(k => (JsonNode?)JsonValue.Create(k)).ToArray());
        return root.ToJsonString();
    }

    /// <summary>
    /// Máy gửi ExtraJson không có / thiếu danh sách đã tự chỉnh (bản cũ) → giữ danh sách đang lưu trên máy chủ,
    /// không làm mất dấu và không bị coi là đổi thiết lập cửa hàng.
    /// </summary>
    public static string? KeepManualFlags(string? incoming, string? existing)
    {
        var keep = ReadManualFlags(existing);
        if (keep.Count == 0) return incoming;
        var have = ReadManualFlags(incoming);
        if (keep.All(k => have.Contains(k, StringComparer.OrdinalIgnoreCase))) return incoming;
        return WithManualFlags(string.IsNullOrWhiteSpace(incoming) ? "{}" : incoming, keep);
    }

    static JsonObject? ParseObject(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return new JsonObject();
        try
        {
            return JsonNode.Parse(raw) as JsonObject;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static PosStoreSellSettings Create(
        Guid storeId,
        string? createdBy,
        PosSellProfile profile = PosSellProfile.Retail)
    {
        var s = new PosStoreSellSettings
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SellProfile = profile,
            DefaultSellMode = "quick",
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = createdBy,
        };
        Apply(s);
        return s;
    }
}
