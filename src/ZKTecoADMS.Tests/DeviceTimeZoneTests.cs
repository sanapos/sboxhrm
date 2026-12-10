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
    public void Cấu_hình_bắt_tay_mang_múi_giờ_của_máy()
    {
        var vietnam = PushDeviceConfigBuilder.BuildGetOptionResponse("0004521206093", "9999");
        Assert.Contains("TimeZone=7\r\n", vietnam);

        var korea = PushDeviceConfigBuilder.BuildGetOptionResponse(
            "0004521206093", "9999", timeZoneMinutes: 540);
        Assert.Contains("TimeZone=9\r\n", korea);
        Assert.DoesNotContain("TimeZone=7\r\n", korea);

        // Máy chưa đặt riêng vẫn phải ra giờ Việt Nam, không phải 0.
        var mặcĐịnh = PushDeviceConfigBuilder.BuildGetOptionResponse(
            "0004521206093", "9999", timeZoneMinutes: null);
        Assert.Contains("TimeZone=7\r\n", mặcĐịnh);
    }
}
