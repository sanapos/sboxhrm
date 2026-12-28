using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cách tính tiền của dịch vụ dạng chữ người đọc được — cột «Cách tính tiền» trong Excel hàng hóa: «Theo giờ; tối thiểu 60 phút»,
/// «Theo block 15 phút», «Theo đêm», «Gói 10 buổi; hạn 90 ngày», «Không giới hạn buổi; hạn 30 ngày». Trước đây tệp không có cột này nên
/// giờ hát, gói tập, phòng nghỉ nhập từ Excel đều thành dịch vụ giá cố định.
/// </summary>
public static partial class PosServiceBillingText
{
    public sealed record Billing(
        PosServiceBillingMode Mode, int? MinMinutes = null, int? RoundMinutes = null, int? GraceMinutes = null,
        decimal OpeningFee = 0, int? OpeningMinutes = null, int Sessions = 0, int ValidDays = 0);

    public const int DefaultPackDays = 90;
    public const int DefaultMembershipDays = 30;

    /// <summary>Danh sách chọn trong tệp mẫu.</summary>
    public static readonly string[] Examples =
    [
        "Theo lần", "Theo giờ", "Theo giờ; tối thiểu 60 phút; làm tròn 15 phút", "Theo block 15 phút", "Theo phút", "Theo đêm",
        "Gói 10 buổi; hạn 90 ngày", "Không giới hạn buổi; hạn 30 ngày",
    ];

    public static string Format(PosProduct p)
    {
        if (p.ProductType != PosProductType.Service) return "";
        if (p.ServiceBillingMode == PosServiceBillingMode.PerSession)
        {
            if (p.SessionPackCount <= 0) return "Theo buổi";
            var head = PosCustomerSessionBalance.IsUnlimitedCount(p.SessionPackCount) ? "Không giới hạn buổi" : $"Gói {p.SessionPackCount} buổi";
            return p.SessionPackValidDays > 0 ? $"{head}; hạn {p.SessionPackValidDays} ngày" : head;
        }
        var sb = new StringBuilder(p.ServiceBillingMode switch
        {
            PosServiceBillingMode.PerHour => "Theo giờ",
            PosServiceBillingMode.PerMinute => "Theo phút",
            PosServiceBillingMode.PerBlock => $"Theo block {(p.BillRoundMinutes is > 0 ? p.BillRoundMinutes : 5)} phút",
            PosServiceBillingMode.PerDay => "Theo đêm",
            _ => "Theo lần",
        });
        if (!PosServiceBillingMath.IsTimed(p.ServiceBillingMode)) return sb.ToString();
        if (p.MinBillMinutes is > 0) sb.Append($"; tối thiểu {p.MinBillMinutes} phút");
        if (p.BillRoundMinutes is > 0 && p.ServiceBillingMode != PosServiceBillingMode.PerBlock) sb.Append($"; làm tròn {p.BillRoundMinutes} phút");
        if (p.GraceMinutes is > 0) sb.Append($"; miễn {p.GraceMinutes} phút");
        if (p.OpeningFee > 0)
        {
            sb.Append($"; phí mở {p.OpeningFee.ToString("0", CultureInfo.InvariantCulture)}");
            if (p.OpeningMinutes is > 0) sb.Append($" / {p.OpeningMinutes} phút");
        }
        return sb.ToString();
    }

    /// <summary>Đọc ô «Cách tính tiền»; null = không hiểu (báo người dùng, không đoán).</summary>
    public static Billing? Parse(string? text)
    {
        var t = Fold(text);
        if (t.Length == 0) return null;
        if (Unlimited().IsMatch(t)) return new(PosServiceBillingMode.PerSession, Sessions: PosCustomerSessionBalance.UnlimitedSessions, ValidDays: Days(t) ?? DefaultMembershipDays);
        if (PackCount().Match(t) is { Success: true } pack) return new(PosServiceBillingMode.PerSession, Sessions: int.Parse(pack.Groups[1].Value), ValidDays: Days(t) ?? 0);
        if (Regex.IsMatch(t, @"^(theo )?buoi\b")) return new(PosServiceBillingMode.PerSession);

        PosServiceBillingMode mode;
        int? round = Num(t, @"lam tron (?:moi )?(\d+)");
        if (Regex.IsMatch(t, @"\bblock\b")) (mode, round) = (PosServiceBillingMode.PerBlock, Num(t, @"block (\d+)") ?? Num(t, @"(\d+) phut") ?? 5);
        else if (Regex.IsMatch(t, @"^(tinh )?(theo |/)?(gio|h|tieng|hour)\b")) mode = PosServiceBillingMode.PerHour;
        else if (Regex.IsMatch(t, @"^(tinh )?(theo |/)?(phut|minute)\b")) mode = PosServiceBillingMode.PerMinute;
        else if (Regex.IsMatch(t, @"^(tinh )?(theo |/)?(dem|ngay|night|day)\b")) mode = PosServiceBillingMode.PerDay;
        else if (Regex.IsMatch(t, @"^(tinh )?(theo |/)?(lan|luot|co dinh|gia co dinh|mot gia)\b")) return new(PosServiceBillingMode.Flat);
        else return null;

        var fee = Regex.Match(t, @"phi mo (?:cua |phong |ban )?([\d.,]+)(?: ?/ ?(\d+))?");
        return new(mode,
            Num(t, @"toi thieu (\d+)(?! gio)") ?? Num(t, @"toi thieu (\d+) gio") * 60, round, Num(t, @"(?:mien|an han) (\d+)"),
            fee.Success ? MenuPriceParser.ParseNumber(fee.Groups[1].Value.Trim('.', ',')) ?? 0 : 0,
            fee.Success && fee.Groups[2].Success ? int.Parse(fee.Groups[2].Value) : null);
    }

    /// <summary>
    /// Tệp của phần mềm khác không có cột cách tính tiền: đoán theo ĐVT («Giờ», «Đêm») và tên («Gói PT 10 buổi», «Thẻ tập tháng»).
    /// Chỉ đoán khi rõ ràng; nơi gọi phải liệt kê lại cho người dùng soát.
    /// </summary>
    public static Billing? Infer(string? name, string? unit)
    {
        var u = Fold(unit);
        if (TimedUnit(u) is { } timed) return new(timed);
        var n = Fold(name);
        if (Unlimited().IsMatch(n)) return Membership(n);
        if (Regex.IsMatch(n, @"\b(goi|the|lieu trinh|khoa|combo)\b") && PackCount().Match(n) is { Success: true } pack && int.Parse(pack.Groups[1].Value) > 1)
            return new(PosServiceBillingMode.PerSession, Sessions: int.Parse(pack.Groups[1].Value), ValidDays: Days(n) ?? DefaultPackDays);
        if (Regex.IsMatch(n, @"\b(the|goi|hoi vien|membership)\b") && Regex.IsMatch(n, @"\b(thang|nam|quy|tuan)\b")
            && Regex.IsMatch(n, @"\b(tap|gym|yoga|fitness|zumba|boi|hoi vien|membership|the thang)\b"))
            return Membership(n);
        return null;

        static Billing Membership(string s) => new(PosServiceBillingMode.PerSession, Sessions: PosCustomerSessionBalance.UnlimitedSessions,
            ValidDays: Days(s) ?? (Regex.IsMatch(s, @"\bnam\b") ? 365 : Regex.IsMatch(s, @"\bquy\b") ? 90 : Regex.IsMatch(s, @"\btuan\b") ? 7 : DefaultMembershipDays));
    }

    /// <summary>ĐVT chỉ dùng cho dịch vụ tính giờ / đêm.</summary>
    public static PosServiceBillingMode? TimedUnit(string? unit) => Fold(unit) switch
    {
        "gio" or "h" or "tieng" or "hour" or "gio hat" or "gio choi" => PosServiceBillingMode.PerHour,
        "dem" or "ngay dem" or "phong/dem" or "dem/phong" or "night" => PosServiceBillingMode.PerDay,
        _ => null,
    };

    public static void Apply(PosProduct p, Billing b)
    {
        p.ServiceBillingMode = b.Mode;
        p.MinBillMinutes = b.MinMinutes;
        p.BillRoundMinutes = b.RoundMinutes;
        p.GraceMinutes = b.GraceMinutes;
        p.OpeningFee = b.OpeningFee;
        p.OpeningMinutes = b.OpeningMinutes;
        p.SessionPackCount = b.Sessions;
        p.SessionPackValidDays = b.ValidDays;
    }

    static int? Num(string t, string pattern) =>
        Regex.Match(t, pattern) is { Success: true } m && int.TryParse(m.Groups[1].Value, out var n) && n > 0 ? n : null;

    /// <summary>«hạn 90 ngày», «3 tháng», «1 năm» → số ngày.</summary>
    static int? Days(string t) =>
        Num(t, @"(\d{1,4}) ?ngay\b") ?? Num(t, @"(\d{1,2}) ?tuan\b") * 7 ?? Num(t, @"(\d{1,2}) ?thang\b") * 30 ?? Num(t, @"(\d{1,2}) ?nam\b") * 365;

    [GeneratedRegex(@"khong gioi han|khong gh|vo han|unlimited")]
    private static partial Regex Unlimited();

    [GeneratedRegex(@"\b(\d{1,3}) ?(?:buoi|lan|session)\b")]
    private static partial Regex PackCount();

    /// <summary>Chữ thường, bỏ dấu, gộp khoảng trắng.</summary>
    static string Fold(string? s)
    {
        var sb = new StringBuilder();
        foreach (var ch in (s ?? "").Trim().ToLowerInvariant().Normalize(NormalizationForm.FormD))
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark) sb.Append(ch == 'đ' ? 'd' : ch);
        return Regex.Replace(sb.ToString(), @"\s+", " ").Trim();
    }
}
