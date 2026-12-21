import 'dart:math' as math;

/// Chuyển đổi dương lịch / âm lịch Việt Nam — thuật toán Hồ Ngọc Đức, múi giờ +7 (giống máy chủ VietLunarCalendar).
///
/// Trước đây dùng bảng âm lịch Trung Quốc (múi giờ +8): một số năm lệch tháng / ngày so với lịch Việt Nam
/// (VD Tết 1985, 2007), các ngày lễ âm lịch và mốc thời gian theo âm lịch hiện sai ngày.
class LunarDate {
  final int day, month, year;
  final bool isLeapMonth;
  LunarDate(this.day, this.month, this.year, {this.isLeapMonth = false});

  String toShortString() =>
      '${day.toString().padLeft(2, '0')}/${month.toString().padLeft(2, '0')}${isLeapMonth ? ' (nhuận)' : ''}';

  @override
  String toString() =>
      '${day.toString().padLeft(2, '0')}/${month.toString().padLeft(2, '0')}/$year${isLeapMonth ? ' (nhuận)' : ''}';
}

class LunarConverter {
  static const double _timeZone = 7.0;

  static int _floor(double d) => d.floor();

  static int _jdFromDate(int dd, int mm, int yy) {
    final a = _floor((14 - mm) / 12.0);
    final y = yy + 4800 - a;
    final m = mm + 12 * a - 3;
    var jd = dd + _floor((153 * m + 2) / 5.0) + 365 * y + _floor(y / 4.0) - _floor(y / 100.0) + _floor(y / 400.0) - 32045;
    if (jd < 2299161) jd = dd + _floor((153 * m + 2) / 5.0) + 365 * y + _floor(y / 4.0) - 32083;
    return jd;
  }

  static DateTime _jdToDate(int jd) {
    int b, c;
    if (jd > 2299160) {
      final a = jd + 32044;
      b = _floor((4 * a + 3) / 146097.0);
      c = a - _floor(b * 146097 / 4.0);
    } else {
      b = 0;
      c = jd + 32082;
    }
    final d = _floor((4 * c + 3) / 1461.0);
    final e = c - _floor(1461 * d / 4.0);
    final m = _floor((5 * e + 2) / 153.0);
    final day = e - _floor((153 * m + 2) / 5.0) + 1;
    final month = m + 3 - 12 * _floor(m / 10.0);
    final year = b * 100 + d - 4800 + _floor(m / 10.0);
    return DateTime(year, month, day);
  }

  static double _newMoon(int k) {
    final t = k / 1236.85;
    final t2 = t * t;
    final t3 = t2 * t;
    const dr = math.pi / 180;
    var jd1 = 2415020.75933 + 29.53058868 * k + 0.0001178 * t2 - 0.000000155 * t3;
    jd1 += 0.00033 * math.sin((166.56 + 132.87 * t - 0.009173 * t2) * dr);
    final m = 359.2242 + 29.10535608 * k - 0.0000333 * t2 - 0.00000347 * t3;
    final mpr = 306.0253 + 385.81691806 * k + 0.0107306 * t2 + 0.00001236 * t3;
    final f = 21.2964 + 390.67050646 * k - 0.0016528 * t2 - 0.00000239 * t3;
    var c1 = (0.1734 - 0.000393 * t) * math.sin(m * dr) + 0.0021 * math.sin(2 * dr * m);
    c1 = c1 - 0.4068 * math.sin(mpr * dr) + 0.0161 * math.sin(dr * 2 * mpr);
    c1 -= 0.0004 * math.sin(dr * 3 * mpr);
    c1 = c1 + 0.0104 * math.sin(dr * 2 * f) - 0.0051 * math.sin(dr * (m + mpr));
    c1 = c1 - 0.0074 * math.sin(dr * (m - mpr)) + 0.0004 * math.sin(dr * (2 * f + m));
    c1 = c1 - 0.0004 * math.sin(dr * (2 * f - m)) - 0.0006 * math.sin(dr * (2 * f + mpr));
    c1 = c1 + 0.0010 * math.sin(dr * (2 * f - mpr)) + 0.0005 * math.sin(dr * (2 * mpr + m));
    final deltat = t < -11
        ? 0.001 + 0.000839 * t + 0.0002261 * t2 - 0.00000845 * t3 - 0.000000081 * t * t3
        : -0.000278 + 0.000265 * t + 0.000262 * t2;
    return jd1 + c1 - deltat;
  }

  static int _newMoonDay(int k) => _floor(_newMoon(k) + 0.5 + _timeZone / 24);

  static int _sunLongitudeSector(int dayNumber) {
    final jdn = dayNumber - 0.5 - _timeZone / 24;
    final t = (jdn - 2451545.0) / 36525;
    final t2 = t * t;
    const dr = math.pi / 180;
    final m = 357.52910 + 35999.05030 * t - 0.0001559 * t2 - 0.00000048 * t * t2;
    final l0 = 280.46645 + 36000.76983 * t + 0.0003032 * t2;
    var dl = (1.914600 - 0.004817 * t - 0.000014 * t2) * math.sin(dr * m);
    dl += (0.019993 - 0.000101 * t) * math.sin(dr * 2 * m) + 0.000290 * math.sin(dr * 3 * m);
    var l = (l0 + dl) * dr;
    l -= math.pi * 2 * _floor(l / (math.pi * 2));
    return _floor(l / math.pi * 6);
  }

  static int _lunarMonth11(int yy) {
    final off = _jdFromDate(31, 12, yy) - 2415021;
    final k = _floor(off / 29.530588853);
    var nm = _newMoonDay(k);
    if (_sunLongitudeSector(nm) >= 9) nm = _newMoonDay(k - 1);
    return nm;
  }

  static int _leapMonthOffset(int a11) {
    final k = _floor((a11 - 2415021.076998695) / 29.530588853 + 0.5);
    int last;
    var i = 1;
    var arc = _sunLongitudeSector(_newMoonDay(k + i));
    do {
      last = arc;
      i++;
      arc = _sunLongitudeSector(_newMoonDay(k + i));
    } while (arc != last && i < 14);
    return i - 1;
  }

  static LunarDate solarToLunar(DateTime solar) {
    final dayNumber = _jdFromDate(solar.day, solar.month, solar.year);
    final k = _floor((dayNumber - 2415021.076998695) / 29.530588853);
    var monthStart = _newMoonDay(k + 1);
    if (monthStart > dayNumber) monthStart = _newMoonDay(k);
    var a11 = _lunarMonth11(solar.year);
    var b11 = a11;
    int lunarYear;
    if (a11 >= monthStart) {
      lunarYear = solar.year;
      a11 = _lunarMonth11(solar.year - 1);
    } else {
      lunarYear = solar.year + 1;
      b11 = _lunarMonth11(solar.year + 1);
    }
    final lunarDay = dayNumber - monthStart + 1;
    final diff = _floor((monthStart - a11) / 29.0);
    var isLeap = false;
    var lunarMonth = diff + 11;
    if (b11 - a11 > 365) {
      final leapMonthDiff = _leapMonthOffset(a11);
      if (diff >= leapMonthDiff) {
        lunarMonth = diff + 10;
        if (diff == leapMonthDiff) isLeap = true;
      }
    }
    if (lunarMonth > 12) lunarMonth -= 12;
    if (lunarMonth >= 11 && diff < 4) lunarYear -= 1;
    return LunarDate(lunarDay, lunarMonth, lunarYear, isLeapMonth: isLeap);
  }

  static int _monthStartJd(int lunarYear, int lunarMonth, {bool isLeapMonth = false}) {
    int a11, b11;
    if (lunarMonth < 11) {
      a11 = _lunarMonth11(lunarYear - 1);
      b11 = _lunarMonth11(lunarYear);
    } else {
      a11 = _lunarMonth11(lunarYear);
      b11 = _lunarMonth11(lunarYear + 1);
    }
    final k = _floor(0.5 + (a11 - 2415021.076998695) / 29.530588853);
    var off = lunarMonth - 11;
    if (off < 0) off += 12;
    if (b11 - a11 > 365) {
      final leapOff = _leapMonthOffset(a11);
      var leapM = leapOff - 2;
      if (leapM < 0) leapM += 12;
      final leap = isLeapMonth && lunarMonth == leapM;
      if (leap || off >= leapOff) off += 1;
    }
    return _newMoonDay(k + off);
  }

  /// Số ngày của tháng âm (29 / 30). Tháng thường, không phải tháng nhuận.
  static int lunarMonthDays(int year, int month) {
    final start = _monthStartJd(year, month);
    return _newMoonDay(_floor(0.5 + (start - 2415021.076998695) / 29.530588853) + 1) - start;
  }

  static DateTime lunarToSolar(int lunarYear, int lunarMonth, int lunarDay, {bool isLeapMonth = false}) {
    final start = _monthStartJd(lunarYear, lunarMonth, isLeapMonth: isLeapMonth);
    return _jdToDate(start + lunarDay - 1);
  }
}
