using System.Globalization;
using System.Text.Json;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Services;

/// <summary>
/// Công thức tiền giờ karaoke / bi-a / KS — client Flutter phải khớp từng bước.
/// </summary>
public static class PosServiceBillingMath
{
    public static DateTime AsUtc(DateTime value) =>
        value.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(value, DateTimeKind.Utc)
            : value.ToUniversalTime();

    /// <summary>Số phút nguyên từ TimeSpan: phần lẻ giây làm tròn lên.</summary>
    public static int CeilingMinutes(TimeSpan span)
    {
        if (span.Ticks <= 0) return 0;
        var minutes = span.Ticks / TimeSpan.TicksPerMinute;
        var rem = span.Ticks % TimeSpan.TicksPerMinute;
        return (int)(minutes + (rem > 0 ? 1 : 0));
    }

    /// <summary>Phút pause cộng vào Accumulated — cắt xuống để không trừ quá giờ dùng.</summary>
    public static int FloorMinutes(TimeSpan span)
    {
        if (span.Ticks <= 0) return 0;
        return (int)(span.Ticks / TimeSpan.TicksPerMinute);
    }

    /// <summary>
    /// Phút sử dụng thực = (end − start) − pause đã cộng − pause đang mở, rồi làm tròn lên phút.
    /// </summary>
    public static int ElapsedMinutes(
        DateTime startedAt,
        DateTime? endedAt,
        int accumulatedPauseMinutes = 0,
        DateTime? pausedAt = null)
    {
        var start = AsUtc(startedAt);
        var end = AsUtc(endedAt ?? DateTime.UtcNow);
        if (end <= start) return 0;

        var pause = TimeSpan.FromMinutes(Math.Max(0, accumulatedPauseMinutes));
        if (pausedAt.HasValue)
        {
            var pauseStart = AsUtc(pausedAt.Value);
            // Dòng bắt đầu sau lúc bàn dừng: chỉ trừ phần dừng từ lúc dòng bắt đầu.
            if (pauseStart < start) pauseStart = start;
            if (pauseStart < end)
                pause += end - pauseStart;
        }

        return CeilingMinutes((end - start) - pause);
    }

    /// <summary>Ghi thêm một khoảng tạm dừng đã kết thúc vào nhật ký (tối đa 200 khoảng — quá thì thôi ghi, tính như cũ).</summary>
    public static string? AppendPauseLog(string? log, DateTime startUtc, DateTime endUtc)
    {
        var s = AsUtc(startUtc);
        var e = AsUtc(endUtc);
        if (e <= s) return log;
        var parts = string.IsNullOrEmpty(log) ? 0 : log.Count(c => c == ';') + 1;
        if (parts >= 200) return log + ";x"; // hỏng có chủ ý → tổng không khớp → quay về cách tính cũ
        var item = $"{new DateTimeOffset(s).ToUnixTimeSeconds()}-{new DateTimeOffset(e).ToUnixTimeSeconds()}";
        return string.IsNullOrEmpty(log) ? item : log + ";" + item;
    }

    /// <summary>Các khoảng tạm dừng trong nhật ký; null = nhật ký không khớp tổng phút dừng (phiên cũ / gộp bàn).</summary>
    public static List<(DateTime Start, DateTime End)>? ParsePauseLog(string? log, int accumulatedPauseMinutes)
    {
        if (accumulatedPauseMinutes <= 0) return [];
        if (string.IsNullOrEmpty(log)) return null;
        var list = new List<(DateTime, DateTime)>();
        var logged = 0;
        foreach (var part in log.Split(';'))
        {
            var dash = part.IndexOf('-');
            if (dash <= 0 || !long.TryParse(part[..dash], out var a) || !long.TryParse(part[(dash + 1)..], out var b))
                return null;
            var s = DateTimeOffset.FromUnixTimeSeconds(a).UtcDateTime;
            var e = DateTimeOffset.FromUnixTimeSeconds(b).UtcDateTime;
            logged += FloorMinutes(e - s);
            list.Add((s, e));
        }
        return Math.Abs(logged - accumulatedPauseMinutes) > 1 ? null : list;
    }

    /// <summary>
    /// Phút tạm dừng cả bàn rơi vào [<paramref name="lineStart"/>, <paramref name="lineEnd"/>] của một dòng giờ. Trước
    /// đây tổng phút dừng trừ vào mọi dòng: bàn dừng 19:30–20:30, dòng giờ thứ hai thêm lúc 21:00 vẫn bị trừ 60 phút.
    /// null = nhật ký không khớp tổng phút dừng (phiên cũ / gộp bàn) → người gọi dùng tổng như trước.
    /// </summary>
    public static int? SessionPauseOverlapMinutes(
        string? log, int accumulatedPauseMinutes, DateTime lineStart, DateTime lineEnd)
    {
        if (accumulatedPauseMinutes <= 0) return 0;
        if (string.IsNullOrEmpty(log)) return null;
        var ls = AsUtc(lineStart);
        var le = AsUtc(lineEnd);
        var logged = 0;
        var overlap = TimeSpan.Zero;
        foreach (var part in log.Split(';'))
        {
            var dash = part.IndexOf('-');
            if (dash <= 0 || !long.TryParse(part[..dash], out var a) || !long.TryParse(part[(dash + 1)..], out var b))
                return null;
            var s = DateTimeOffset.FromUnixTimeSeconds(a).UtcDateTime;
            var e = DateTimeOffset.FromUnixTimeSeconds(b).UtcDateTime;
            logged += FloorMinutes(e - s);
            var os = s > ls ? s : ls;
            var oe = e < le ? e : le;
            if (oe > os) overlap += oe - os;
        }
        if (Math.Abs(logged - accumulatedPauseMinutes) > 1) return null;
        return FloorMinutes(overlap);
    }

    /// <summary>Các kiểu tính theo thời gian — dùng trong truy vấn EF (<c>TimedModes.Contains(p.ServiceBillingMode)</c>);
    /// gọi <see cref="IsTimed"/> trong LINQ-to-SQL sẽ lỗi «could not be translated».</summary>
    public static readonly PosServiceBillingMode[] TimedModes =
    [
        PosServiceBillingMode.PerHour, PosServiceBillingMode.PerMinute,
        PosServiceBillingMode.PerBlock, PosServiceBillingMode.PerDay,
    ];

    public static bool IsTimed(PosServiceBillingMode mode) =>
        mode is PosServiceBillingMode.PerHour
            or PosServiceBillingMode.PerMinute
            or PosServiceBillingMode.PerBlock
            or PosServiceBillingMode.PerDay;

    public static int BillableMinutes(
        int elapsedMinutes,
        PosServiceBillingMode mode,
        int? minBillMinutes,
        int? billRoundMinutes,
        int? graceMinutes = null,
        int? roundAfterMinutes = null)
    {
        if (mode is PosServiceBillingMode.Flat or PosServiceBillingMode.PerSession)
            return Math.Max(0, elapsedMinutes);

        var raw = Math.Max(0, elapsedMinutes);
        // Chưa dùng (preview 0p / chưa bấm bắt đầu) → 0 giờ; min chỉ khi elapsed > 0.
        if (raw <= 0) return 0;

        var grace = graceMinutes is > 0 ? graceMinutes.Value : 0;

        // Còn trong cửa sổ miễn → 0 giờ (phí mở phòng vẫn cộng riêng).
        if (grace > 0 && raw <= grace)
            return 0;

        var minutes = Math.Max(0, raw - grace);
        var min = minBillMinutes is > 0 ? minBillMinutes.Value : 0;
        if (min > 0 && minutes < min)
            minutes = min;

        var round = billRoundMinutes is > 0 ? billRoundMinutes.Value : 0;
        if (mode == PosServiceBillingMode.PerDay)
            round = round >= 60 ? round : 1440;
        if (mode == PosServiceBillingMode.PerBlock && round <= 0)
            round = 5;

        var roundAfter = roundAfterMinutes is > 0 ? roundAfterMinutes.Value : 0;
        var applyRound = round > 0 && minutes > 0
            && (roundAfter <= 0 || raw > roundAfter);
        if (applyRound)
        {
            var blocks = (int)Math.Ceiling(minutes / (double)round);
            minutes = blocks * round;
        }

        return minutes;
    }

    public static decimal BillableQty(
        PosServiceBillingMode mode,
        int billableMinutes,
        decimal fallbackQty,
        int? billRoundMinutes = null)
    {
        return mode switch
        {
            PosServiceBillingMode.PerHour =>
                Math.Round(billableMinutes / 60m, 4, MidpointRounding.AwayFromZero),
            PosServiceBillingMode.PerMinute => billableMinutes,
            PosServiceBillingMode.PerBlock => BlockQty(billableMinutes, billRoundMinutes),
            PosServiceBillingMode.PerDay => Math.Max(1,
                (int)Math.Ceiling(Math.Max(0, billableMinutes) / 1440m)),
            _ => fallbackQty,
        };
    }

    /// <summary>Số block nguyên — phần lẻ tính thêm 1 block (karaoke / bi-a).</summary>
    public static decimal BlockQty(int minutes, int? billRoundMinutes)
    {
        var block = billRoundMinutes is > 0 ? billRoundMinutes.Value : 5;
        if (minutes <= 0 || block <= 0) return 0;
        return (int)Math.Ceiling(minutes / (decimal)block);
    }

    public static decimal ExtraQty(
        PosServiceBillingMode mode,
        int billableMinutes,
        int? openingMinutes,
        int? billRoundMinutes,
        decimal fallbackQty = 0)
    {
        var included = openingMinutes is > 0 ? openingMinutes.Value : 0;
        var extra = Math.Max(0, billableMinutes - included);
        if (extra <= 0) return 0;
        return BillableQty(mode, extra, fallbackQty, billRoundMinutes);
    }

    /// <summary>
    /// Tiền phần giờ = SL × giá. Theo giờ: SL lưu 4 chữ số lẻ (85 phút = 1,4167 giờ) nên nhân thẳng ra 85.002đ —
    /// quy về số phút (1,4167 × 60 = 85) rồi × giá / 60 để đúng 85.000đ như bảng giá «60.000đ / giờ».
    /// </summary>
    public static decimal TimedAmount(PosServiceBillingMode mode, decimal qty, decimal unitPrice) =>
        mode == PosServiceBillingMode.PerHour
            ? Math.Round(qty * 60m, 0, MidpointRounding.AwayFromZero) * unitPrice / 60m
            : qty * unitPrice;

    public static decimal TimedLineCharge(
        PosServiceBillingMode mode,
        int billableMinutes,
        decimal unitPrice,
        decimal openingFee = 0,
        int? openingMinutes = null,
        int? billRoundMinutes = null)
    {
        var qty = ExtraQty(mode, billableMinutes, openingMinutes, billRoundMinutes);
        return Math.Max(0, openingFee) + TimedAmount(mode, qty, unitPrice);
    }

    // ─── Đơn vị tính khi bán ──────────────────────────────────────────

    static readonly string[] AutoUnitNames = ["", "cái", "chiếc", "phần", "lần", "giờ", "phút", "block", "ngày", "lượt"];

    /// <summary>
    /// ĐVT của dịch vụ tính giờ theo cách tính: số lượng là giờ / phút / block / ngày nên không được hiện «cái».
    /// ĐVT tự đặt khác (vd «Đêm») được giữ; «Cái» / trống / tên tự động cũ thì đổi theo cách tính.
    /// </summary>
    public static string TimedUnitName(PosServiceBillingMode mode, string? current = null)
    {
        var auto = mode switch
        {
            PosServiceBillingMode.PerHour => "Giờ",
            PosServiceBillingMode.PerMinute => "Phút",
            PosServiceBillingMode.PerBlock => "Block",
            PosServiceBillingMode.PerDay => "Ngày",
            _ => null,
        };
        var cur = (current ?? "").Trim();
        if (auto == null) return string.IsNullOrEmpty(cur) ? "Cái" : cur;
        return AutoUnitNames.Contains(cur.ToLowerInvariant()) ? auto : cur;
    }

    // ─── Khung giờ đặc biệt (cộng / trừ giá theo giờ trong ngày) ──────

    /// <summary>Một khung giờ: phút trong ngày [From, To) giờ VN; To ≤ From = qua đêm. Value âm = giảm.</summary>
    public record TimeSurchargeRule(int FromMinute, int ToMinute, bool IsPercent, decimal Value)
    {
        public bool Contains(int minuteOfDay) => FromMinute < ToMinute
            ? minuteOfDay >= FromMinute && minuteOfDay < ToMinute
            : minuteOfDay >= FromMinute || minuteOfDay < ToMinute;
    }

    static int? ParseHm(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var parts = raw.Trim().Split(':');
        if (parts.Length < 1 || !int.TryParse(parts[0], out var h)) return null;
        var m = 0;
        if (parts.Length > 1 && !int.TryParse(parts[1], out m)) return null;
        if (h is < 0 or > 24 || m is < 0 or > 59) return null;
        return Math.Min(1440, h * 60 + m) % 1440;
    }

    /// <summary>Đọc JSON khung giờ; dòng thiếu giờ / giá trị 0 / từ = đến bị bỏ.</summary>
    public static List<TimeSurchargeRule> ParseTimeSurcharges(string? json)
    {
        var list = new List<TimeSurchargeRule>();
        if (string.IsNullOrWhiteSpace(json)) return list;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return list;
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                if (el.ValueKind != JsonValueKind.Object) continue;
                string? Str(string name) =>
                    el.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
                var from = ParseHm(Str("from"));
                var to = ParseHm(Str("to"));
                decimal value = 0;
                if (el.TryGetProperty("value", out var vEl))
                {
                    if (vEl.ValueKind == JsonValueKind.Number) value = vEl.GetDecimal();
                    else if (vEl.ValueKind == JsonValueKind.String)
                        decimal.TryParse(vEl.GetString(), NumberStyles.Number, CultureInfo.InvariantCulture, out value);
                }
                if (from == null || to == null || from == to || value == 0) continue;
                var isPercent = !string.Equals(Str("kind"), "amount", StringComparison.OrdinalIgnoreCase);
                if (isPercent) value = Math.Clamp(value, -100, 1000);
                list.Add(new TimeSurchargeRule(from.Value, to.Value, isPercent, value));
            }
        }
        catch (JsonException)
        {
            // JSON hỏng → coi như không có khung giờ.
        }
        return list;
    }

    /// <summary>Chuẩn hóa JSON lưu DB (bỏ dòng sai); không còn dòng nào → null.</summary>
    public static string? NormalizeTimeSurcharges(string? json)
    {
        var rules = ParseTimeSurcharges(json);
        if (rules.Count == 0) return null;
        static string Hm(int m) => $"{m / 60:00}:{m % 60:00}";
        return JsonSerializer.Serialize(rules.Take(12).Select(r => new
        {
            from = Hm(r.FromMinute),
            to = Hm(r.ToMinute),
            kind = r.IsPercent ? "percent" : "amount",
            value = r.Value,
        }));
    }

    /// <summary>Số phút của 1 đơn vị giá: giờ 60, phút 1, block = độ dài block. Ngày / cố định = 0 (không áp khung giờ).</summary>
    static int PriceUnitMinutes(PosServiceBillingMode mode, int? billRoundMinutes) => mode switch
    {
        PosServiceBillingMode.PerHour => 60,
        PosServiceBillingMode.PerMinute => 1,
        PosServiceBillingMode.PerBlock => billRoundMinutes is > 0 ? billRoundMinutes.Value : 5,
        _ => 0,
    };

    /// <summary>
    /// Tiền cộng (dương) / trừ (âm) do khung giờ đặc biệt cho phần tính theo giá (sau phút đã gồm trong giá giờ đầu).
    /// Phút tính tiền thứ i ứng với giờ thực = bắt đầu + phút miễn + i (giờ VN, UTC+7). Mỗi phút trong khung:
    /// % → giá 1 phút × %; giá trị → (giá trị / phút của 1 đơn vị giá). Làm tròn đến đồng.
    /// </summary>
    public static decimal TimeSurchargeAmount(
        PosServiceBillingMode mode,
        DateTime startedAt,
        int billableMinutes,
        decimal unitPrice,
        int? openingMinutes,
        int? billRoundMinutes,
        int? graceMinutes,
        string? rulesJson,
        IReadOnlyList<(DateTime Start, DateTime End)>? pauses = null)
    {
        var unitMinutes = PriceUnitMinutes(mode, billRoundMinutes);
        if (unitMinutes <= 0 || billableMinutes <= 0) return 0;
        var rules = ParseTimeSurcharges(rulesJson);
        if (rules.Count == 0) return 0;

        var included = openingMinutes is > 0 ? openingMinutes.Value : 0;
        var grace = graceMinutes is > 0 ? graceMinutes.Value : 0;
        var startVn = AsUtc(startedAt).AddHours(7);
        var startMinuteOfDay = startVn.Hour * 60 + startVn.Minute;
        var perMinute = unitPrice / unitMinutes;
        // Phút thứ i đang tính rơi vào giờ đồng hồ nào: bỏ qua các khoảng bàn tạm dừng (dừng 21:00–22:30 thì phút
        // tính tiếp theo là 22:30, không phải 21:00 — trước đây giờ vàng / giờ khuya áp lệch đúng bằng thời gian dừng).
        var shift = new int[Math.Max(0, billableMinutes)];
        if (pauses is { Count: > 0 })
        {
            var start = AsUtc(startedAt);
            var sorted = pauses.Select(p => (S: AsUtc(p.Start), E: AsUtc(p.End))).Where(p => p.E > p.S)
                .OrderBy(p => p.S).ToList();
            var skipped = 0;
            var k = 0;
            for (var i = 0; i < billableMinutes; i++)
            {
                var clock = start.AddMinutes(grace + i + skipped);
                while (k < sorted.Count && sorted[k].E <= clock) k++;
                if (k < sorted.Count && sorted[k].S <= clock)
                {
                    skipped += (int)Math.Ceiling((sorted[k].E - clock).TotalMinutes);
                    k++;
                    i--; // tính lại phút này sau khoảng dừng
                    continue;
                }
                shift[i] = skipped;
            }
        }
        decimal total = 0;
        for (var i = included; i < billableMinutes; i++)
        {
            var mod = (startMinuteOfDay + grace + i + shift[i]) % 1440;
            foreach (var r in rules)
            {
                if (!r.Contains(mod)) continue;
                total += r.IsPercent ? perMinute * r.Value / 100m : r.Value / unitMinutes;
                break;
            }
        }
        return Math.Round(total, 0, MidpointRounding.AwayFromZero);
    }

    public record PreviewRow(int ElapsedMinutes, int BillableMinutes, decimal Qty, decimal Total);

    public static readonly int[] DefaultPreviewSamples =
    [
        0, 1, 5, 6, 10, 15, 16, 30, 31, 45, 59, 60, 61, 90, 120, 180, 240, 420
    ];

    public static List<PreviewRow> Preview(
        PosServiceBillingMode mode,
        decimal unitPrice,
        int? minBillMinutes,
        int? billRoundMinutes,
        int? graceMinutes,
        int? roundAfterMinutes,
        decimal openingFee,
        int? openingMinutes,
        IReadOnlyList<int>? elapsedSamples = null)
    {
        var samples = elapsedSamples is { Count: > 0 }
            ? elapsedSamples
            : DefaultPreviewSamples;
        var rows = new List<PreviewRow>(samples.Count);
        foreach (var elapsed in samples)
        {
            var billable = BillableMinutes(
                elapsed, mode, minBillMinutes, billRoundMinutes, graceMinutes, roundAfterMinutes);
            var qty = ExtraQty(mode, billable, openingMinutes, billRoundMinutes);
            rows.Add(new PreviewRow(elapsed, billable, qty,
                Math.Round(Math.Max(0, openingFee) + TimedAmount(mode, qty, unitPrice), 0, MidpointRounding.AwayFromZero)));
        }
        return rows;
    }
}
