using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Cột «Cách tính tiền» trong Excel hàng hóa: karaoke, phòng tập, khách sạn, liệu trình.</summary>
public class PosServiceBillingTextTests
{
    [Theory]
    [InlineData("Theo giờ", PosServiceBillingMode.PerHour, null, null, 0, 0)]
    [InlineData("theo giờ; tối thiểu 60 phút; làm tròn 15 phút", PosServiceBillingMode.PerHour, 60, 15, 0, 0)]
    [InlineData("Theo giờ, tối thiểu 1 giờ", PosServiceBillingMode.PerHour, 60, null, 0, 0)]
    [InlineData("Theo block 15 phút", PosServiceBillingMode.PerBlock, null, 15, 0, 0)]
    [InlineData("Theo phút", PosServiceBillingMode.PerMinute, null, null, 0, 0)]
    [InlineData("Theo đêm", PosServiceBillingMode.PerDay, null, null, 0, 0)]
    [InlineData("Theo ngày", PosServiceBillingMode.PerDay, null, null, 0, 0)]
    [InlineData("Theo lần", PosServiceBillingMode.Flat, null, null, 0, 0)]
    [InlineData("Gói 10 buổi; hạn 90 ngày", PosServiceBillingMode.PerSession, null, null, 10, 90)]
    [InlineData("gói 12 buổi hạn 3 tháng", PosServiceBillingMode.PerSession, null, null, 12, 90)]
    [InlineData("Không giới hạn buổi; hạn 30 ngày", PosServiceBillingMode.PerSession, null, null, 9999, 30)]
    public void Doc_o_cach_tinh_tien(string text, PosServiceBillingMode mode, int? min, int? round, int sessions, int days)
    {
        var b = PosServiceBillingText.Parse(text)!;
        Assert.Equal((mode, min, round, sessions, days), (b.Mode, b.MinMinutes, b.RoundMinutes, b.Sessions, b.ValidDays));
    }

    [Theory]
    [InlineData("")]
    [InlineData("tùy")]
    [InlineData("50000")]
    public void Khong_hieu_thi_khong_doan(string text) => Assert.Null(PosServiceBillingText.Parse(text));

    [Theory]
    [InlineData("Giờ hát phòng VIP", "Giờ", PosServiceBillingMode.PerHour, 0, 0)]
    [InlineData("Phòng Deluxe", "Đêm", PosServiceBillingMode.PerDay, 0, 0)]
    [InlineData("Gói PT cá nhân 10 buổi", "Gói", PosServiceBillingMode.PerSession, 10, 90)]
    [InlineData("Liệu trình trị mụn 5 buổi (2 tháng)", "Liệu trình", PosServiceBillingMode.PerSession, 5, 60)]
    [InlineData("Thẻ tập gym 3 tháng", "Thẻ", PosServiceBillingMode.PerSession, 9999, 90)]
    [InlineData("Thẻ tháng yoga không giới hạn", "Tháng", PosServiceBillingMode.PerSession, 9999, 30)]
    [InlineData("Thẻ hội viên năm", "Thẻ", PosServiceBillingMode.PerSession, 9999, 365)]
    public void Doan_theo_don_vi_va_ten(string name, string unit, PosServiceBillingMode mode, int sessions, int days)
    {
        var b = PosServiceBillingText.Infer(name, unit)!;
        Assert.Equal((mode, sessions, days), (b.Mode, b.Sessions, b.ValidDays));
    }

    [Theory]
    [InlineData("Cắt tóc nam", "Lần")]
    [InlineData("Massage body 60 phút", "Suất")]
    [InlineData("Phí giao hàng trong ngày", "Lần")]
    [InlineData("Gói quà Tết", "Gói")]
    [InlineData("Set nướng 2 người", "Set")]
    public void Dich_vu_thuong_khong_bi_doan_nham(string name, string unit) => Assert.Null(PosServiceBillingText.Infer(name, unit));

    [Fact]
    public void Ghi_ra_roi_doc_lai_giu_nguyen()
    {
        foreach (var p in new[]
                 {
                     new PosProduct { ServiceBillingMode = PosServiceBillingMode.PerHour, MinBillMinutes = 60, BillRoundMinutes = 15, GraceMinutes = 5, OpeningFee = 50000, OpeningMinutes = 30 },
                     new PosProduct { ServiceBillingMode = PosServiceBillingMode.PerBlock, BillRoundMinutes = 10, MinBillMinutes = 30 },
                     new PosProduct { ServiceBillingMode = PosServiceBillingMode.PerDay },
                     new PosProduct { ServiceBillingMode = PosServiceBillingMode.PerSession, SessionPackCount = 10, SessionPackValidDays = 90 },
                     new PosProduct { ServiceBillingMode = PosServiceBillingMode.PerSession, SessionPackCount = 9999, SessionPackValidDays = 365 },
                     new PosProduct(),
                 })
        {
            p.ProductType = PosProductType.Service;
            var text = PosServiceBillingText.Format(p);
            var back = new PosProduct { ProductType = PosProductType.Service };
            PosServiceBillingText.Apply(back, PosServiceBillingText.Parse(text)!);
            Assert.Equal(text, PosServiceBillingText.Format(back));
            Assert.Equal((p.ServiceBillingMode, p.MinBillMinutes, p.BillRoundMinutes, p.GraceMinutes, p.OpeningFee, p.OpeningMinutes, p.SessionPackCount, p.SessionPackValidDays),
                (back.ServiceBillingMode, back.MinBillMinutes, back.BillRoundMinutes, back.GraceMinutes, back.OpeningFee, back.OpeningMinutes, back.SessionPackCount, back.SessionPackValidDays));
        }
    }
}
