using Xunit;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Helpers;

namespace ZKTecoADMS.Tests;

public class VietLunarCalendarTests
{
    [Theory]
    [InlineData(2007, 2, 17)] // lịch Việt Nam (+7) khác lịch Trung Quốc (18/2)
    [InlineData(2023, 1, 22)]
    [InlineData(2024, 2, 10)]
    [InlineData(2025, 1, 29)]
    [InlineData(2026, 2, 17)]
    [InlineData(2027, 2, 6)]
    [InlineData(2028, 1, 26)]
    public void Mung_1_Tet_dung_theo_nam(int year, int month, int day) =>
        Assert.Equal(new DateTime(year, month, day), VietLunarCalendar.TetDay(year));

    [Theory]
    [InlineData(2023, 4, 29)]
    [InlineData(2024, 4, 18)]
    [InlineData(2025, 4, 7)]
    [InlineData(2026, 4, 26)]
    public void Gio_To_10_3_am_lich(int year, int month, int day) =>
        Assert.Equal(new DateTime(year, month, day), VietLunarCalendar.LunarToSolar(10, 3, year));

    [Fact]
    public void Ngay_le_mac_dinh_2026_co_Tet_va_Gio_To_dung_ngay()
    {
        var dates = VietnamHolidays.GetDefaultHolidays(2026).Select(h => h.Date.Date).ToHashSet();
        Assert.Contains(new DateTime(2026, 2, 16), dates); // giao thừa
        Assert.Contains(new DateTime(2026, 2, 17), dates);
        Assert.Contains(new DateTime(2026, 2, 20), dates); // mùng 4
        Assert.Contains(new DateTime(2026, 4, 26), dates);
        Assert.DoesNotContain(new DateTime(2026, 1, 29), dates);
    }
}
