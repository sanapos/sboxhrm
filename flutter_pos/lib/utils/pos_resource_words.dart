import '../l10n/app_locale.dart';
import '../l10n/app_tr.dart';
import '../models/pos_sell_industry.dart';
import 'pos_sell_settings_helper.dart';

/// Gọi một ô trên sơ đồ là «bàn», «phòng» hay «ghế».
///
/// Karaoke, bi-a và phòng giờ chung một ngành nên không suy từ ngành được: «Bàn bi-a 1» là bàn, «Phòng VIP» là phòng.
/// Theo tên chủ quán đặt, rồi tới loại ô, sau cùng mới theo ngành. Nhà hàng luôn là «bàn».
String posResourceNoun(PosSellProfile profile, {String? name, PosResourceKind? kind}) {
  final base = profile.resourceNoun.isEmpty ? 'bàn' : profile.resourceNoun;
  if (profile == PosSellProfile.restaurant || !profile.usesFloorPlan) return base;
  final n = (name ?? '').trim().toLowerCase();
  for (final w in const ['bàn', 'phòng', 'ghế']) {
    if (n == w || n.startsWith('$w ')) return w;
  }
  if (_billiards.hasMatch(n)) return 'bàn';
  if (_shortRoom.hasMatch(n)) return 'phòng';
  return switch (kind) {
    PosResourceKind.room => 'phòng',
    PosResourceKind.chair => 'ghế',
    // Ô không ghi loại thì máy chủ trả về «Bàn», nên ở salon / khách sạn loại này không chắc do chủ quán chọn.
    PosResourceKind.table when profile == PosSellProfile.roomHourly => 'bàn',
    _ => base,
  };
}

final RegExp _billiards = RegExp(r'(?<!\p{L})(bi[ -]?a|bida|billiards?)(?!\p{L})', unicode: true);

/// «P.101», «P.VIP», «P101» viết tắt chữ phòng: spa thêm phòng hay để nguyên loại «Ghế». «P1» thì không chắc (bàn pool số 1).
final RegExp _shortRoom = RegExp(r'^p(?:\. ?(?=\S)|[ -]?(?=\d{3}))', caseSensitive: false);

/// Chữ gọi chung mọi ô của quán: các ô cùng một chữ thì theo chữ đó, lẫn lộn thì theo ngành.
String posStoreResourceNoun(PosSellProfile profile, Iterable<PosServiceResourceDto> resources) {
  if (profile != PosSellProfile.restaurant && profile.usesFloorPlan) {
    final words = {for (final r in resources) posResourceNoun(profile, name: r.name, kind: r.resourceKind)};
    if (words.length == 1) return words.first;
  }
  return posResourceNoun(profile);
}

/// Nhãn ô đã có khách mà chưa gọi món. «Phòng chờ» đọc thành phòng đợi, nên ngoài bàn thì ghi «Có khách».
String posWaitingLabel(String noun) =>
    tr(noun == 'bàn' ? 'Bàn chờ' : (AppLocale.languageCode == 'vi' ? 'Có khách' : 'Đang sử dụng'));

/// Chữ đi sau «đặt»: salon hẹn giờ làm nên nói «đặt lịch», không nói «đặt ghế».
String posBookingNoun(PosSellProfile profile, {String? noun}) => switch (profile) {
      PosSellProfile.salon || PosSellProfile.gym => 'lịch',
      _ => noun ?? posResourceNoun(profile),
    };

/// Tên một mục trong Thiết lập SBOX, không phải chữ gọi ô: câu chỉ đường tới mục này phải ghi đúng tên đang hiện ở đó.
const _floorSetup = 'Sơ đồ bàn / ghế / phòng';

/// Hiện câu viết cho quán ăn ([vietnamese], ghi «bàn») bằng chữ của ngành khác: [noun] là «phòng», «ghế» hoặc «lịch».
///
/// Dịch câu gốc trước rồi mới đổi chữ, nên mỗi câu chỉ cần một bản dịch. [keep] là tên máy, tên món, tên khách nằm trong
/// câu: giữ nguyên dù có chữ «bàn».
String posResourceText(String vietnamese, String noun, {List<String?> keep = const []}) {
  final out = tr(vietnamese);
  if (noun == 'bàn' || out.isEmpty) return out;
  final names = [
    if (vietnamese.contains(_floorSetup)) tr(_floorSetup),
    for (final k in keep)
      if (k != null && k.trim().isNotEmpty) k.trim(),
  ]..sort((a, b) => b.length.compareTo(a.length));
  if (names.isEmpty) return _swap(out, noun);
  return out.splitMapJoin(
    RegExp('(?<!\\p{L})(?:${names.map(RegExp.escape).join('|')})(?!\\p{L})', unicode: true),
    onMatch: (m) => m[0]!,
    onNonMatch: (s) => _swap(s, noun),
  );
}

/// Ngành cho màn không tự biết (báo cáo, ca, phiếu in, bán lúc mất mạng): lần tải gần nhất, chưa tải thì như quán ăn.
PosSellProfile get posLastProfile => PosSellSettingsHelper.lastProfile ?? PosSellProfile.restaurant;

/// Các ô của lần tải sơ đồ gần nhất: hóa đơn, phiếu in chỉ có tên ô («VIP 1», «05») nên phải tra lại loại ô.
List<PosServiceResourceDto> posKnownResources = const [];

PosServiceResourceDto? _knownPlace(String place) {
  final p = place.trim().toLowerCase(), name = p.split(' · ').last;
  final same = [for (final r in posKnownResources) if (r.name.trim().toLowerCase() == name) r];
  // Spa có «01» là ghế ở khu Tóc và «01» là phòng ở khu Massage: theo khu, không rõ khu nào thì coi như chưa biết.
  return same.where((r) => '${r.areaName.trim().toLowerCase()} · $name' == p).firstOrNull ??
      (same.map((r) => r.resourceKind).toSet().length == 1 ? same.first : null);
}

/// Chữ gọi ô [place] («VIP 1», «Tầng 1 · VIP 1») cho màn chỉ có tên ô. Không nói ô nào thì theo cả quán.
String posPlaceNoun(String? place) => (place ?? '').trim().isEmpty
    ? posStoreResourceNoun(posLastProfile, posKnownResources)
    : posResourceNoun(posLastProfile, name: place!.trim().split(' · ').last, kind: _knownPlace(place)?.resourceKind);

/// Nhãn trước tên ô trên hóa đơn, phiếu in: «Phòng: P.101», «Ghế: 05».
String posPlaceLabel(String place) {
  // Quán bi-a có cả bàn lẫn phòng. Máy này chưa mở sơ đồ thì không biết «05» là gì: nói cả hai còn hơn gọi sai.
  if (posLastProfile == PosSellProfile.roomHourly && _knownPlace(place) == null) {
    final name = place.trim().split(' · ').last;
    final words = {
      for (final k in const [PosResourceKind.table, PosResourceKind.room])
        posResourceNoun(posLastProfile, name: name, kind: k),
    };
    if (words.length > 1) return 'Phòng / bàn';
  }
  return _likeCase(posPlaceNoun(place), 'Bàn');
}

/// Tên đã có sẵn chữ gọi: «Phòng VIP 1», «Giường 2».
bool posNamesItself(String name) =>
    const ['bàn', 'phòng', 'ghế', 'giường', 'room', 'table'].any(name.trim().toLowerCase().startsWith);

/// Ô [place] trong câu tiếng Việt: «phòng P.101», «bàn 05», nhưng «Phòng VIP 1» thì để nguyên.
String posPlaceWithNoun(String place) => [
      if (!posNamesItself(place.split(' · ').last)) posPlaceNoun(place),
      if (place.trim().isNotEmpty) place.trim(),
    ].join(' ');

/// Ô [place] để loa màn bếp đọc: «bàn 05», «phòng 101», còn «Phòng VIP 1» thì để nguyên.
String posSpokenPlace(String place) {
  final name = place.trim().split(' · ').last;
  final bare = name.replaceFirst(RegExp(r'^(?:bàn|ban)\s*(?=\S)', caseSensitive: false), '');
  if (bare != name) return 'bàn $bare';
  if (posNamesItself(name)) return name;
  final noun = posPlaceNoun(place);
  // «P.101» đã viết tắt chữ phòng: bỏ chữ P để loa không đọc «phòng P một trăm lẻ một».
  return '$noun ${noun == 'phòng' ? name.replaceFirst(_shortRoom, '') : name}';
}

/// [posResourceText] theo [posLastProfile]. [place] là chỗ đang nói tới, vd «Tầng 1 · Bàn bi-a 2».
String posStoreText(String vietnamese, {String? place, List<String?> keep = const []}) =>
    posResourceText(vietnamese, posPlaceNoun(place), keep: keep);

/// Câu có «đặt bàn» («Thu cọc đặt bàn») theo [posLastProfile].
String posBookingText(String vietnamese) => posResourceText(vietnamese, _storeBookingNoun);

/// «đặt bàn» / «đặt phòng» / «đặt lịch» cho phiếu in, luôn tiếng Việt.
String get posBookingWord => 'đặt $_storeBookingNoun';

String get _storeBookingNoun => posBookingNoun(posLastProfile, noun: posPlaceNoun(null));

String _swap(String s, String noun) {
  var out = s;
  for (final (pattern, words) in AppLocale.languageCode == 'vi' ? _vietnamese : _allWords) {
    out = out.replaceAllMapped(pattern, (m) {
      final word = words[noun];
      return word == null ? m[0]! : _likeCase(word, m[0]!);
    });
  }
  return noun == 'lịch' ? _dropTable(out) : out;
}

/// «Bàn 5» là tên bàn; «bàn chải», «khăn trải bàn», «bóng bàn» là tên hàng: không đổi.
final List<(RegExp, Map<String, String>)> _vietnamese = [
  // «đặt bàn» ở salon là «đặt lịch»: khách hẹn giờ làm chứ không giữ ghế.
  (RegExp(r'(?<=(?<!\p{L})đặt )bàn(?![\p{L}/]| *\d)', unicode: true, caseSensitive: false), const {'ghế': 'lịch'}),
  (
    RegExp(r'(?<!\p{L})trên bàn(?: ?/ ?ghế)?(?: ?/ ?phòng)?(?![\p{L}/]| *\d)', unicode: true, caseSensitive: false),
    const {'phòng': 'trong phòng', 'ghế': 'của ghế'},
  ),
  (
    RegExp(r'(?<!\p{L})bàn(?: ?/ ?ghế ?/ ?phòng| ?/ ?phòng| ?/ ?ghế)(?![\p{L}/])', unicode: true, caseSensitive: false),
    const {'phòng': 'phòng', 'ghế': 'ghế'},
  ),
  (
    RegExp(
      r'(?<![\p{L}/]|(?:bóng|trải|khăn|lau|đèn|chân|mặt|quạt) )bàn(?![\p{L}/]| *\d| (?:chải|ủi|là|phím|giao|ghế|cờ|tay|chân)(?!\p{L}))',
      unicode: true,
      caseSensitive: false,
    ),
    const {'phòng': 'phòng', 'ghế': 'ghế', 'lịch': 'lịch'},
  ),
];

final List<(RegExp, Map<String, String>)> _allWords = [..._vietnamese, ..._foreign];

/// Chữ chỉ bàn trong bốn bản dịch. Câu ghép riêng đứng trước chữ đơn.
final List<(RegExp, Map<String, String>)> _foreign = [
  // en
  (_en('(?:tables|desks)(?: ?/ ?chairs)? ?/ ?rooms'), const {'phòng': 'rooms', 'ghế': 'chairs'}),
  (_en('(?:table|desk)(?: ?/ ?chair)? ?/ ?room'), const {'phòng': 'room', 'ghế': 'chair'}),
  (_en('stay on table'), const {'phòng': 'stay in room', 'ghế': 'stay on chair'}),
  (_en('items on this table'), const {'phòng': 'items in this room', 'ghế': 'items on this chair'}),
  (_en('single table'), const {'phòng': 'room order', 'ghế': 'chair order'}),
  (_en('tables'), const {'phòng': 'rooms', 'ghế': 'chairs'}),
  (_en('table|desk'), const {'phòng': 'room', 'ghế': 'chair'}),
  // ko
  (RegExp('테이블(?: ?/ ?좌석)? ?/ ?룸'), const {'phòng': '룸', 'ghế': '좌석'}),
  (RegExp('테이블로'), const {'phòng': '룸으로', 'ghế': '좌석으로'}),
  (RegExp('테이블'), const {'phòng': '룸', 'ghế': '좌석'}),
  // ja
  (RegExp('テーブル(?: ?[/／] ?席)? ?[/／] ?(?:ルーム|部屋)'), const {'phòng': 'ルーム', 'ghế': '席'}),
  (RegExp('空席'), const {'phòng': '空室'}),
  (RegExp('未着席'), const {'phòng': '未入室'}),
  (RegExp('席(?=予約)'), const {'phòng': 'ルーム'}),
  (RegExp('テーブル'), const {'phòng': 'ルーム', 'ghế': '席'}),
  // zh
  (RegExp('桌台(?: ?/ ?座位)? ?/ ?(?:包间|房间)'), const {'phòng': '房间', 'ghế': '座位'}),
  (RegExp('开台状态'), const {'phòng': '打开状态', 'ghế': '打开状态'}),
  (RegExp('(?<=上)开台'), const {'phòng': '打开', 'ghế': '打开'}),
  (RegExp('开台'), const {'phòng': '打开房间', 'ghế': '打开座位'}),
  (RegExp('(?<!预)订[台桌]'), const {'phòng': '订房', 'ghế': '预约'}),
  (RegExp('退桌'), const {'phòng': '退房', 'ghế': '释放座位'}),
  (RegExp('占桌'), const {'phòng': '占用', 'ghế': '占用'}),
  (RegExp('整张桌台'), const {'phòng': '整个房间', 'ghế': '整个座位'}),
  (RegExp('桌台上(?=还有)'), const {'phòng': '房间里', 'ghế': '座位上'}),
  (RegExp('清台'), const {'phòng': '清空', 'ghế': '清空'}),
  (RegExp('未入座'), const {'phòng': '未入住'}),
  (RegExp('用餐人数'), const {'phòng': '房间人数', 'ghế': '座位人数'}),
  (RegExp('桌台|餐桌|桌'), const {'phòng': '房间', 'ghế': '座位'}),
];

RegExp _en(String words) => RegExp('\\b(?:$words)\\b', caseSensitive: false);

/// «đặt lịch»: bản dịch chỉ cần bỏ chữ bàn — «Table reservation deposit» thành «Reservation deposit».
String _dropTable(String s) => s
    .replaceAllMapped(RegExp(r'\btable (\w)', caseSensitive: false), (m) => _likeCase(m[1]!, m[0]![0]))
    .replaceAll(' the table', '')
    .replaceAll('테이블 ', '')
    .replaceAll(RegExp('(?:テーブルを?|席)(?=予約)'), '')
    .replaceAll(RegExp('(?<!预)订[台桌]'), '预约');

/// [word] viết hoa như [like]: «Bàn» → «Phòng», «BÀN» → «PHÒNG».
String _likeCase(String word, String like) {
  if (like.length > 1 && like == like.toUpperCase() && like != like.toLowerCase()) return word.toUpperCase();
  return like[0] == like[0].toUpperCase() ? '${word[0].toUpperCase()}${word.substring(1)}' : word;
}
