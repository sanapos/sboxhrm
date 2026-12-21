namespace ZKTecoADMS.Domain.Helpers;

/// <summary>
/// Đổi âm lịch Việt Nam → dương lịch (thuật toán Hồ Ngọc Đức, múi giờ +7). Dùng để tạo ngày Tết Nguyên đán và
/// Giỗ Tổ Hùng Vương đúng theo năm — trước đây danh sách ngày lễ mặc định cố định ngày của năm 2025.
/// </summary>
public static class VietLunarCalendar
{
    const double TimeZone = 7.0;

    static int Floor(double d) => (int)Math.Floor(d);

    static int JdFromDate(int dd, int mm, int yy)
    {
        var a = Floor((14 - mm) / 12.0);
        var y = yy + 4800 - a;
        var m = mm + 12 * a - 3;
        var jd = dd + Floor((153 * m + 2) / 5.0) + 365 * y + Floor(y / 4.0) - Floor(y / 100.0) + Floor(y / 400.0) - 32045;
        if (jd < 2299161) jd = dd + Floor((153 * m + 2) / 5.0) + 365 * y + Floor(y / 4.0) - 32083;
        return jd;
    }

    static DateTime JdToDate(int jd)
    {
        int b, c;
        if (jd > 2299160)
        {
            var a = jd + 32044;
            b = Floor((4 * a + 3) / 146097.0);
            c = a - Floor(b * 146097 / 4.0);
        }
        else
        {
            b = 0;
            c = jd + 32082;
        }
        var d = Floor((4 * c + 3) / 1461.0);
        var e = c - Floor(1461 * d / 4.0);
        var m = Floor((5 * e + 2) / 153.0);
        var day = e - Floor((153 * m + 2) / 5.0) + 1;
        var month = m + 3 - 12 * Floor(m / 10.0);
        var year = b * 100 + d - 4800 + Floor(m / 10.0);
        return new DateTime(year, month, day);
    }

    static double NewMoon(int k)
    {
        var t = k / 1236.85;
        var t2 = t * t;
        var t3 = t2 * t;
        const double dr = Math.PI / 180;
        var jd1 = 2415020.75933 + 29.53058868 * k + 0.0001178 * t2 - 0.000000155 * t3;
        jd1 += 0.00033 * Math.Sin((166.56 + 132.87 * t - 0.009173 * t2) * dr);
        var m = 359.2242 + 29.10535608 * k - 0.0000333 * t2 - 0.00000347 * t3;
        var mpr = 306.0253 + 385.81691806 * k + 0.0107306 * t2 + 0.00001236 * t3;
        var f = 21.2964 + 390.67050646 * k - 0.0016528 * t2 - 0.00000239 * t3;
        var c1 = (0.1734 - 0.000393 * t) * Math.Sin(m * dr) + 0.0021 * Math.Sin(2 * dr * m);
        c1 = c1 - 0.4068 * Math.Sin(mpr * dr) + 0.0161 * Math.Sin(dr * 2 * mpr);
        c1 -= 0.0004 * Math.Sin(dr * 3 * mpr);
        c1 = c1 + 0.0104 * Math.Sin(dr * 2 * f) - 0.0051 * Math.Sin(dr * (m + mpr));
        c1 = c1 - 0.0074 * Math.Sin(dr * (m - mpr)) + 0.0004 * Math.Sin(dr * (2 * f + m));
        c1 = c1 - 0.0004 * Math.Sin(dr * (2 * f - m)) - 0.0006 * Math.Sin(dr * (2 * f + mpr));
        c1 = c1 + 0.0010 * Math.Sin(dr * (2 * f - mpr)) + 0.0005 * Math.Sin(dr * (2 * mpr + m));
        var deltat = t < -11
            ? 0.001 + 0.000839 * t + 0.0002261 * t2 - 0.00000845 * t3 - 0.000000081 * t * t3
            : -0.000278 + 0.000265 * t + 0.000262 * t2;
        return jd1 + c1 - deltat;
    }

    static int NewMoonDay(int k) => Floor(NewMoon(k) + 0.5 + TimeZone / 24);

    static int SunLongitudeSector(int dayNumber)
    {
        var jdn = dayNumber - 0.5 - TimeZone / 24;
        var t = (jdn - 2451545.0) / 36525;
        var t2 = t * t;
        const double dr = Math.PI / 180;
        var m = 357.52910 + 35999.05030 * t - 0.0001559 * t2 - 0.00000048 * t * t2;
        var l0 = 280.46645 + 36000.76983 * t + 0.0003032 * t2;
        var dl = (1.914600 - 0.004817 * t - 0.000014 * t2) * Math.Sin(dr * m);
        dl += (0.019993 - 0.000101 * t) * Math.Sin(dr * 2 * m) + 0.000290 * Math.Sin(dr * 3 * m);
        var l = (l0 + dl) * dr;
        l -= Math.PI * 2 * Floor(l / (Math.PI * 2));
        return Floor(l / Math.PI * 6);
    }

    static int LunarMonth11(int yy)
    {
        var off = JdFromDate(31, 12, yy) - 2415021;
        var k = Floor(off / 29.530588853);
        var nm = NewMoonDay(k);
        if (SunLongitudeSector(nm) >= 9) nm = NewMoonDay(k - 1);
        return nm;
    }

    static int LeapMonthOffset(int a11)
    {
        var k = Floor((a11 - 2415021.076998695) / 29.530588853 + 0.5);
        int last;
        var i = 1;
        var arc = SunLongitudeSector(NewMoonDay(k + i));
        do
        {
            last = arc;
            i++;
            arc = SunLongitudeSector(NewMoonDay(k + i));
        } while (arc != last && i < 14);
        return i - 1;
    }

    /// <summary>Ngày dương của ngày <paramref name="lunarDay"/>/<paramref name="lunarMonth"/> âm lịch năm <paramref name="lunarYear"/>.</summary>
    public static DateTime LunarToSolar(int lunarDay, int lunarMonth, int lunarYear, bool leapMonth = false)
    {
        int a11, b11;
        if (lunarMonth < 11)
        {
            a11 = LunarMonth11(lunarYear - 1);
            b11 = LunarMonth11(lunarYear);
        }
        else
        {
            a11 = LunarMonth11(lunarYear);
            b11 = LunarMonth11(lunarYear + 1);
        }
        var k = Floor(0.5 + (a11 - 2415021.076998695) / 29.530588853);
        var off = lunarMonth - 11;
        if (off < 0) off += 12;
        if (b11 - a11 > 365)
        {
            var leapOff = LeapMonthOffset(a11);
            var leapM = leapOff - 2;
            if (leapM < 0) leapM += 12;
            if (leapMonth && lunarMonth != leapM)
                throw new ArgumentException("Tháng nhuận không đúng với năm âm lịch.");
            if (leapMonth || off >= leapOff) off += 1;
        }
        var monthStart = NewMoonDay(k + off);
        return JdToDate(monthStart + lunarDay - 1);
    }

    /// <summary>Mùng 1 Tết Nguyên đán của năm âm lịch bắt đầu trong năm dương <paramref name="year"/>.</summary>
    public static DateTime TetDay(int year) => LunarToSolar(1, 1, year);
}
