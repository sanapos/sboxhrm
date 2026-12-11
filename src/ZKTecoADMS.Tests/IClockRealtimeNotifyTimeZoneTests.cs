using Xunit;
using ZKTecoADMS.Application.Commands.IClock.CDataPost.Strategy;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Báo realtime lần chấm: mốc «15 phút gần đây» phải theo múi giờ nơi đặt máy.
/// Khách báo 11/12/2026: máy chuyển sang giờ Pháp thì nhân viên chấm công không còn báo realtime,
/// vì giờ Pháp chậm 6 giờ so với mốc tính theo giờ Việt Nam.
/// </summary>
public class IClockRealtimeNotifyTimeZoneTests
{
    [Fact]
    public void Máy_ở_Pháp_chấm_vừa_xong_vẫn_nằm_trong_cửa_sổ_báo_realtime()
    {
        var device = new Device { Id = Guid.NewGuid(), TimeZoneMinutes = 60 };
        var vuaCham = DateTime.UtcNow.AddHours(1).AddMinutes(-1); // giờ Pháp, 1 phút trước

        var cutoff = PostAttendancesStrategy.RealtimeCutoffFor(device);

        Assert.True(vuaCham >= cutoff);
        // Giờ Pháp vẫn bị coi là cũ nếu so theo giờ Việt Nam — đúng lỗi khách gặp.
        Assert.False(vuaCham >= DateTime.UtcNow.AddHours(7).AddMinutes(-15));
    }

    [Fact]
    public void Máy_ở_Pháp_log_cũ_hơn_15_phút_không_báo()
    {
        var device = new Device { Id = Guid.NewGuid(), TimeZoneMinutes = 60 };
        var logCu = DateTime.UtcNow.AddHours(1).AddMinutes(-20);

        Assert.False(logCu >= PostAttendancesStrategy.RealtimeCutoffFor(device));
    }

    [Theory]
    [InlineData(null)]
    [InlineData(420)]
    public void Máy_ở_Việt_Nam_giữ_nguyên_cửa_sổ_15_phút(int? tz)
    {
        var device = new Device { Id = Guid.NewGuid(), TimeZoneMinutes = tz };
        var cutoff = PostAttendancesStrategy.RealtimeCutoffFor(device);
        var expected = DateTime.UtcNow.AddHours(7).AddMinutes(-15);

        Assert.InRange((cutoff - expected).Duration(), TimeSpan.Zero, TimeSpan.FromSeconds(5));
        Assert.True(DateTime.UtcNow.AddHours(7).AddMinutes(-1) >= cutoff);
    }
}
