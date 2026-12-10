/// Múi giờ của máy chấm công — phải khớp `DeviceTimeZone` ở server
/// (`src/ZKTecoADMS.Application/Constants/DeviceTimeZone.cs`).
///
/// Máy ZKTeco lấy giờ từ server lúc bắt tay, nên đặt sai múi là lệch công cả cửa hàng.
/// Lưu bằng PHÚT lệch so với UTC để đỡ được cả múi lẻ 30 / 45 phút.
class DeviceTimeZone {
  const DeviceTimeZone._();

  /// Việt Nam, UTC+07:00 — mặc định của mọi máy chưa đặt riêng.
  static const int vietnamMinutes = 7 * 60;

  /// Các múi giờ cho chọn: toàn bộ múi nguyên giờ −12…+14, cộng các múi lẻ đang dùng thật.
  /// Giá trị là phút; `null` trong giao diện nghĩa là «theo mặc định Việt Nam».
  static const List<int> options = [
    -720, -660, -600, -540, -480, -420, -360, -300, -240, -210, -180, -120, -60,
    0,
    60, 120, 180, 210, 240, 270, 300, 330, 345, 360, 390,
    420, 480, 540, 570, 600, 660, 720, 780, 840,
  ];

  /// Gợi ý nơi dùng múi đó, để người không quen UTC vẫn chọn đúng.
  static const Map<int, String> places = {
    -600: 'Hawaii',
    -480: 'Los Angeles, Vancouver',
    -420: 'Denver, Phoenix',
    -360: 'Chicago, Mexico City',
    -300: 'New York, Toronto',
    -240: 'Santiago',
    -180: 'São Paulo',
    0: 'London, Lisbon',
    60: 'Paris, Berlin, Praha',
    120: 'Athens, Helsinki',
    180: 'Moskva, Nairobi',
    210: 'Tehran',
    240: 'Dubai',
    270: 'Kabul',
    300: 'Tashkent, Karachi',
    330: 'Ấn Độ, Sri Lanka',
    345: 'Nepal',
    360: 'Dhaka, Almaty',
    390: 'Yangon',
    420: 'Việt Nam, Thái Lan, Lào, Campuchia',
    480: 'Singapore, Malaysia, Trung Quốc, Đài Loan',
    540: 'Hàn Quốc, Nhật Bản',
    570: 'Adelaide',
    600: 'Sydney, Brisbane',
    660: 'Nouméa',
    720: 'Auckland',
  };

  /// Hậu tố ISO: `+07:00`, `-05:00`, `+05:45`.
  static String offsetSuffix(int minutes) {
    final sign = minutes < 0 ? '-' : '+';
    final abs = minutes.abs();
    final h = (abs ~/ 60).toString().padLeft(2, '0');
    final m = (abs % 60).toString().padLeft(2, '0');
    return '$sign$h:$m';
  }

  /// Nhãn ngắn: `UTC+07:00`.
  static String label(int minutes) => 'UTC${offsetSuffix(minutes)}';

  /// Nhãn đầy đủ cho ô chọn: `UTC+07:00 — Việt Nam, Thái Lan, Lào, Campuchia`.
  static String describe(int minutes) {
    final place = places[minutes];
    return place == null ? label(minutes) : '${label(minutes)} — $place';
  }

  /// Múi giờ dùng thật khi máy chưa đặt riêng.
  static int effective(int? minutes) => minutes ?? vietnamMinutes;

  /// Máy này có đang chạy khác mặc định Việt Nam không (để nhắc trên danh sách máy).
  static bool isCustom(int? minutes) =>
      minutes != null && minutes != vietnamMinutes;

  /// ZKTeco đọc dòng `TimeZone=` dạng số nguyên giờ, nên múi lẻ 30 / 45 phút
  /// bị làm tròn ở dòng đó — cần cảnh báo cho người đặt biết.
  static bool isWholeHour(int minutes) => minutes % 60 == 0;
}
