using ZKTecoADMS.Application.Services;
using Xunit;

namespace ZKTecoADMS.Tests;

/// <summary>Tạm dừng bàn chỉ trừ vào dòng giờ chạy trùng khoảng dừng.</summary>
public class PosPauseOverlapTests
{
    static readonly DateTime T0 = new(2026, 12, 20, 12, 0, 0, DateTimeKind.Utc);

    [Fact]
    public void Line_started_after_pause_gets_no_pause()
    {
        var log = PosServiceBillingMath.AppendPauseLog(null, T0.AddMinutes(30), T0.AddMinutes(90));
        Assert.Equal(0, PosServiceBillingMath.SessionPauseOverlapMinutes(log, 60, T0.AddMinutes(120), T0.AddMinutes(180)));
        Assert.Equal(60, PosServiceBillingMath.SessionPauseOverlapMinutes(log, 60, T0, T0.AddMinutes(180)));
    }

    [Fact]
    public void Partial_overlap_and_multiple_pauses()
    {
        var log = PosServiceBillingMath.AppendPauseLog(null, T0.AddMinutes(10), T0.AddMinutes(20));
        log = PosServiceBillingMath.AppendPauseLog(log, T0.AddMinutes(40), T0.AddMinutes(70));
        // dòng 50→120: trùng 50→70 = 20 phút
        Assert.Equal(20, PosServiceBillingMath.SessionPauseOverlapMinutes(log, 40, T0.AddMinutes(50), T0.AddMinutes(120)));
    }

    [Fact]
    public void Mismatched_or_missing_log_falls_back()
    {
        Assert.Null(PosServiceBillingMath.SessionPauseOverlapMinutes(null, 30, T0, T0.AddHours(2)));
        var log = PosServiceBillingMath.AppendPauseLog(null, T0, T0.AddMinutes(10));
        Assert.Null(PosServiceBillingMath.SessionPauseOverlapMinutes(log, 45, T0, T0.AddHours(2)));
        Assert.Equal(0, PosServiceBillingMath.SessionPauseOverlapMinutes(null, 0, T0, T0.AddHours(2)));
    }

    [Fact]
    public void Open_pause_before_line_start_counts_from_line_start()
    {
        // Bàn dừng lúc 12:00, dòng bắt đầu 12:30, giờ 13:00 → dòng chạy 0 phút (dừng cả 30 phút của dòng).
        Assert.Equal(0, PosServiceBillingMath.ElapsedMinutes(T0.AddMinutes(30), T0.AddMinutes(60), 0, T0));
    }

    [Fact]
    public void Surcharge_skips_paused_clock_time()
    {
        // 60.000đ/giờ; bắt đầu 17:00 (giờ VN = 10:00 UTC), dừng 17:30–18:30, dùng tiếp tới 19:00 → 90 phút tính tiền.
        // Khung 18:00–23:00 +50%: phút tính tiền nằm 17:00–17:30 và 18:30–19:30 → 60 phút trong khung = 30.000đ.
        // Không tính dừng thì 17:00–18:30 → chỉ 30 phút trong khung.
        const string rules = """[{"from":"18:00","to":"23:00","kind":"percent","value":50}]""";
        var start = new DateTime(2026, 12, 20, 10, 0, 0, DateTimeKind.Utc);
        var pauses = new List<(DateTime, DateTime)> { (start.AddMinutes(30), start.AddMinutes(90)) };
        Assert.Equal(30_000m, PosServiceBillingMath.TimeSurchargeAmount(
            ZKTecoADMS.Domain.Enums.PosServiceBillingMode.PerHour, start, 90, 60_000m, null, 15, null, rules, pauses));
        Assert.Equal(15_000m, PosServiceBillingMath.TimeSurchargeAmount(
            ZKTecoADMS.Domain.Enums.PosServiceBillingMode.PerHour, start, 90, 60_000m, null, 15, null, rules));
    }

    [Fact]
    public void Hotel_rule_only_for_hotel_or_configured_store()
    {
        Assert.False(HotelStayPolicy.ForStore(false, null).NightMode);
        Assert.True(HotelStayPolicy.ForStore(true, null).NightMode);
        Assert.True(HotelStayPolicy.ForStore(false, "{\"hotel\":{\"checkIn\":\"13:00\"}}").NightMode);
    }
}
