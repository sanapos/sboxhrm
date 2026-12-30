import 'package:intl/intl.dart' show DateFormat;

import 'app_locale.dart';
import 'en_ui_map.g.dart';
import 'en_ui_more.g.dart';
import 'tr_pack.dart';

/// Built on first use: most stores run in Vietnamese and never need it.
/// Entries "translated" to themselves are untranslated leftovers; dropping them lets
/// the other paths (ALL-CAPS, templates, fragments) try.
final TrPack _english = TrPack(
  {
    for (final e in kEnUiMap.entries)
      if (e.key != e.value) e.key: e.value,
    ...kEnUiMore,
  },
  [for (final e in kEnUiTemplates.entries) TrTemplate(e.key, e.value)],
);

final Map<String, String> _cache = <String, String>{};

/// Translate a Vietnamese UI string when app language is English.
///
/// Keep Vietnamese literals in source (primary UI language). Call [tr] only for
/// **display** text — never for API/status comparisons or storage keys.
String tr(String vietnamese) {
  if (!AppLocale.isEnglish || vietnamese.isEmpty) return vietnamese;
  final cached = _cache[vietnamese];
  if (cached != null) return cached;
  final out = _english.translate(vietnamese) ?? vietnamese;
  if (_cache.length < 20000) _cache[vietnamese] = out;
  return out;
}

/// Written out: a 'Thứ {0}' in the table would also claim «Thứ Hai, 12/05».
const List<String> _weekdays = ['Thứ 2', 'Thứ 3', 'Thứ 4', 'Thứ 5', 'Thứ 6', 'Thứ 7', 'Chủ nhật'];

/// 'T2' … 'CN' for [weekday] (Monday = 1), or 'Thứ 2' … 'CN' when [long].
///
/// Not for [tr]: a table or a floor named «T2» would become «Mon».
String trWeekday(int weekday, {bool long = false}) {
  if (AppLocale.isEnglish) {
    final name = tr(_weekdays[weekday - 1]);
    return long ? name : name.substring(0, 3);
  }
  if (weekday == DateTime.sunday) return 'CN';
  return long ? _weekdays[weekday - 1] : 'T${weekday + 1}';
}

/// Như [tr], cho chữ ngắn mà nghĩa tùy chỗ dùng: tiếng Việt vẫn hiện [vietnamese], tiếng Anh dịch theo [meaning]
/// (câu đủ nghĩa có trong bảng dịch). Vd «Sau» là trang sau hay ngày sau.
String trAs(String vietnamese, String meaning) => tr(AppLocale.isEnglish ? meaning : vietnamese);

/// [day] with its weekday or month in words: 'EEEE, dd/MM/yyyy' is «Thứ Hai, 12/05/2026»,
/// «Monday, 12/05/2026».
String trDate(String pattern, DateTime day) =>
    DateFormat(pattern, AppLocale.isEnglish ? 'en_US' : 'vi').format(day);

/// A length of time as the code writes it: «45p», «1h55», «3 ngày 4h» (p is «phút»).
String trDuration(String label) => AppLocale.isEnglish
    ? label
        .replaceFirstMapped(RegExp(r'\dh\d+$'), (m) => '${m[0]}p')
        .replaceAllMapped(RegExp(r'(\d)( ngày|p)'), (m) => '${m[1]}${m[2] == 'p' ? 'm' : 'd'}')
    : label;

/// 'Nam', 'Nữ', 'Khác' for a [gender]. Not for [tr]: «Nam» is a common first name.
String trGender(String gender) =>
    gender == 'Nam' ? trAs(gender, 'Nam giới') : tr(gender);

/// Text the store typed, or a label standing in for it: the name of a product, a group, a shift, a note.
/// Translated only when all of it is a known label («Khác», «Ca sáng»), so «Sửa xe» never becomes «Edit xe».
String trLabel(String text) => AppLocale.isEnglish ? _english.lookup(text) ?? text : text;

/// The name of a role or a job title, as [trLabel]: «Quản lý» is a person there (Manager), on a button
/// it is to manage.
String trRole(String name) => name == 'Quản lý' ? trAs(name, 'Người quản lý') : trLabel(name);

/// A person's name, as [trLabel] («Khách lẻ», «Chưa có quản lý»). A single word is a first
/// name, though «Thu», «Chi», «Trang» are labels too.
String trName(String name) => name.contains(' ') ? trRole(name) : name;

/// Null-preserving [tr] for optional labels (hintText, errorText, ...).
String? trN(String? vietnamese) =>
    vietnamese == null ? null : tr(vietnamese);

/// Translate if [vietnamese] looks like UI copy; otherwise return as-is.
String trOr(String? vietnamese, [String fallback = '']) {
  final s = vietnamese ?? fallback;
  return tr(s);
}

/// Clear memoized translations (call when the UI language changes).
void trResetCache() => _cache.clear();
