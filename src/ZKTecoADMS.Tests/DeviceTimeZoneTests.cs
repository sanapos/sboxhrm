using System.Globalization;
using Xunit;
using ZKTecoADMS.Application.Constants;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Múi giờ gửi xuống máy chấm công. Trước đây server trả <c>DateTime.Now</c> gắn nhãn «+07:00»,
/// mà container API chạy UTC → máy tự đặt lùi 7 tiếng. Các test dưới chốt lại:
/// giờ gửi xuống phải đúng MỐC THỜI GIAN thật, không phụ thuộc đồng hồ máy chạy test.
/// </summary>
public class DeviceTimeZoneTests
{
    [Fact]
    public void Giờ_gửi_xuống_máy_đúng_mốc_thật_dù_máy_chủ_chạy_múi_nào()
    {
        var text = DeviceTimeZone.FormatDeviceTime(null);

        var parsed = DateTimeOffset.Parse(text, CultureInfo.InvariantCulture);
        // Mốc thời gian (UtcDateTime) phải khớp hiện tại. Lỗi cũ làm lệch đúng 7 giờ khi
        // máy chủ chạy UTC, nên sai số ở đây phải nhỏ hơn hẳn một giờ.
        Assert.True(
            Math.Abs((parsed.UtcDateTime - DateTime.UtcNow).TotalMinutes) < 2,
            $"lệch {(parsed.UtcDateTime - DateTime.UtcNow).TotalHours:0.##} giờ: {text}");
    }

    [Fact]
    public void Không_đặt_gì_thì_theo_giờ_Việt_Nam()
    {
        Assert.EndsWith("+07:00", DeviceTimeZone.FormatDeviceTime(null));
        Assert.Equal(DeviceTimeZone.VietnamMinutes, DeviceTimeZone.Normalize(null));
        Assert.Equal("UTC+07:00", DeviceTimeZone.Label(null));

        // Giờ địa phương VN = UtcNow + 7, không phải giờ của máy chủ.
        Assert.True(Math.Abs((DeviceTimeZone.NowFor(null) - DateTime.UtcNow.AddHours(7)).TotalMinutes) < 2);
    }

    [Theory]
    [InlineData(420, "+07:00")]
    [InlineData(540, "+09:00")]
    [InlineData(0, "+00:00")]
    [InlineData(-300, "-05:00")]
    [InlineData(-480, "-08:00")]
    [InlineData(330, "+05:30")]
    [InlineData(345, "+05:45")]
    [InlineData(840, "+14:00")]
    [InlineData(-720, "-12:00")]
    public void Hậu_tố_múi_giờ_đúng_định_dạng_ISO(int minutes, string expected)
    {
        Assert.Equal(expected, DeviceTimeZone.OffsetSuffix(minutes));
        Assert.EndsWith(expected, DeviceTimeZone.FormatDeviceTime(minutes));
    }

    [Fact]
    public void Máy_ở_nước_ngoài_nhận_giờ_địa_phương_của_nó()
    {
        // Hàn Quốc +09:00 — lệch đúng 2 giờ so với máy ở Việt Nam.
        var korea = DateTimeOffset.Parse(DeviceTimeZone.FormatDeviceTime(540), CultureInfo.InvariantCulture);
        var vietnam = DateTimeOffset.Parse(DeviceTimeZone.FormatDeviceTime(420), CultureInfo.InvariantCulture);

        Assert.Equal(2, Math.Round((korea.DateTime - vietnam.DateTime).TotalHours));
        // Cùng một mốc thời gian, chỉ khác cách ghi.
        Assert.True(Math.Abs((korea.UtcDateTime - vietnam.UtcDateTime).TotalMinutes) < 2);
    }

    [Theory]
    [InlineData(420, true)]
    [InlineData(0, true)]
    [InlineData(-720, true)]
    [InlineData(840, true)]
    [InlineData(345, true)]
    [InlineData(841, false)]      // quá +14:00
    [InlineData(-721, false)]     // quá -12:00
    [InlineData(425, false)]      // không chia hết 15 phút
    [InlineData(100000, false)]
    public void Chỉ_nhận_độ_lệch_có_thật(int minutes, bool valid)
    {
        Assert.Equal(valid, DeviceTimeZone.IsValid(minutes));
    }

    [Fact]
    public void Giá_trị_rác_quay_về_giờ_Việt_Nam_chứ_không_làm_lệch_công()
    {
        Assert.Equal(DeviceTimeZone.VietnamMinutes, DeviceTimeZone.Normalize(99999));
        Assert.Equal(DeviceTimeZone.VietnamMinutes, DeviceTimeZone.Normalize(425));
        Assert.EndsWith("+07:00", DeviceTimeZone.FormatDeviceTime(99999));
    }

    [Theory]
    [InlineData(null, "7")]
    [InlineData(420, "7")]
    [InlineData(540, "9")]
    [InlineData(0, "0")]
    [InlineData(-300, "-5")]
    [InlineData(330, "6")]   // +5:30 → firmware chỉ nhận số nguyên giờ, làm tròn lên
    [InlineData(-210, "-4")] // -3:30 → làm tròn ra xa 0
    public void Dòng_TimeZone_trong_bắt_tay_là_số_nguyên_giờ(int? minutes, string expected)
    {
        Assert.Equal(expected, DeviceTimeZone.OptionValue(minutes));
    }

    [Fact]
    public void Cấu_hình_bắt_tay_luôn_TimeZone_7_múi_thật_đi_qua_header_Date()
    {
        // Máy SenseFace 2A bỏ qua TimeZone= (thử thật 11/12/2026) — mọi máy nhận 7, múi thật đi qua header Date.
        foreach (int? tz in new int?[] { null, 420, 540, 60, -300 })
        {
            var cfg = PushDeviceConfigBuilder.BuildGetOptionResponse("0004521206093", "9999", timeZoneMinutes: tz);
            Assert.Contains("TimeZone=7\r\n", cfg);
        }
    }

    [Theory]
    [InlineData(null, 0)]     // chưa đặt riêng = Việt Nam, header giữ nguyên
    [InlineData(420, 0)]
    [InlineData(60, -360)]    // Pháp: GMT − 6 giờ, máy cộng 7 → giờ Pháp
    [InlineData(540, 120)]    // Hàn Quốc / Nhật
    [InlineData(-300, -720)]  // New York
    [InlineData(345, -75)]    // Nepal, múi lẻ vẫn đúng tới phút
    [InlineData(99999, 0)]    // giá trị rác → Việt Nam
    public void Header_Date_lệch_theo_múi_của_máy(int? minutes, int expectedShift)
    {
        Assert.Equal(expectedShift, DeviceTimeZone.DateHeaderShiftMinutes(minutes));
    }

    [Fact]
    public void Máy_ở_Pháp_cộng_7_giờ_vào_header_Date_ra_đúng_giờ_Pháp()
    {
        var utc = new DateTime(2026, 12, 11, 11, 30, 0, DateTimeKind.Utc);
        var header = ZKTecoADMS.API.Controllers.DeviceClockDateHeaderFilter.DateHeaderFor(utc, 60);
        Assert.Equal("Fri, 11 Dec 2026 05:30:00 GMT", header);

        // Máy đọc header (GMT) rồi cộng múi +7 trong menu máy → 12:30 = giờ Pháp (UTC+1).
        var deviceClock = DateTime.ParseExact(header, "R", System.Globalization.CultureInfo.InvariantCulture).AddHours(7);
        Assert.Equal(utc.AddHours(1).TimeOfDay, deviceClock.TimeOfDay);

        Assert.Equal("Fri, 11 Dec 2026 11:30:00 GMT",
            ZKTecoADMS.API.Controllers.DeviceClockDateHeaderFilter.DateHeaderFor(utc, null));
    }

    // ===== Lệnh đẩy giờ chủ động xuống máy (SET OPTION DateTime=) =====

    [Theory]
    // Mốc tự tính tay theo công thức PUSH SDK:
    // ((năm-2000)*12*31 + (tháng-1)*31 + (ngày-1)) * 86400 + giờ*3600 + phút*60 + giây
    [InlineData(2000, 1, 1, 0, 0, 0, 0L)]
    [InlineData(2000, 1, 2, 0, 0, 0, 86400L)]
    [InlineData(2000, 2, 1, 0, 0, 0, 31L * 86400L)]
    [InlineData(2001, 1, 1, 0, 0, 0, 12L * 31L * 86400L)]
    [InlineData(2026, 12, 10, 10, 51, 48, ((26L * 12 + 11) * 31 + 9) * 86400L + 10 * 3600 + 51 * 60 + 48)]
    public void Mã_hóa_giờ_đúng_công_thức_của_firmware(
        int y, int mo, int d, int h, int mi, int s, long expected)
    {
        Assert.Equal(expected, DeviceTimeZone.Encode(new DateTime(y, mo, d, h, mi, s)));
    }

    [Fact]
    public void Giải_ngược_ra_đúng_giờ_ban_đầu()
    {
        var mốc = new DateTime(2026, 12, 10, 10, 51, 48);
        Assert.Equal(mốc, DeviceTimeZone.Decode(DeviceTimeZone.Encode(mốc)));
    }

    [Fact]
    public void Lệnh_đặt_giờ_mang_múi_giờ_của_máy()
    {
        var vn = ClockCommandBuilder.BuildSetTimeCommand(null);
        var hànQuốc = ClockCommandBuilder.BuildSetTimeCommand(540);

        Assert.StartsWith("SET OPTION DateTime=", vn);
        Assert.StartsWith("SET OPTION DateTime=", hànQuốc);

        var giờVn = DeviceTimeZone.Decode(long.Parse(vn.Split('=')[1], CultureInfo.InvariantCulture));
        var giờHàn = DeviceTimeZone.Decode(long.Parse(hànQuốc.Split('=')[1], CultureInfo.InvariantCulture));

        // Hàn Quốc hơn Việt Nam đúng 2 tiếng, bất kể máy chủ đang chạy múi nào.
        Assert.True(Math.Abs((giờHàn - giờVn).TotalMinutes - 120) < 2,
            $"Lệch phải là 120 phút: VN={giờVn:O} Hàn={giờHàn:O}");

        // Và giờ gửi đi phải là mốc thật, không phải giờ UTC của máy chủ dán nhãn sai.
        Assert.True(Math.Abs((giờVn - DateTime.UtcNow.AddMinutes(420)).TotalMinutes) < 2,
            $"Giờ VN gửi xuống máy sai: {giờVn:O}");
    }

    [Fact]
    public void Lệnh_đặt_giờ_không_mang_ký_tự_lạ()
    {
        // Wire format là C:{id}:{command} nên TAB / xuống dòng trong thân lệnh sẽ làm máy đọc sai.
        var cmd = ClockCommandBuilder.BuildSetTimeCommand(330);
        Assert.DoesNotContain("\t", cmd);
        Assert.DoesNotContain("\r", cmd);
        Assert.DoesNotContain("\n", cmd);
        Assert.Matches(@"^SET OPTION DateTime=\d+$", cmd);
    }
}
