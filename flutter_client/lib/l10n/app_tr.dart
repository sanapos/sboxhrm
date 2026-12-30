import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart' show DateFormat;

import '../config/sbox_app_variant.dart';
import 'app_locale.dart';
import 'en_ui_map.g.dart';
import 'tr_pack.dart';

final Map<String, TrPack> _packs = <String, TrPack>{};
TrPack? _active;
final Map<String, String> _cache = <String, String>{};

/// `assets/l10n/<code>.json`: {"m": {vi: text}, "t": [[viTemplate, template], …]}.
Future<(Map<String, String>, List<TrTemplate>)> _readAsset(String code) async {
  try {
    final raw = await rootBundle.loadString('assets/l10n/$code.json');
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final map = (data['m'] as Map<String, dynamic>? ?? const {})
        .map((k, v) => MapEntry(k, v as String));
    final templates = <TrTemplate>[
      for (final t in (data['t'] as List<dynamic>? ?? const []))
        TrTemplate((t as List<dynamic>)[0] as String, t[1] as String),
    ];
    return (map, templates);
  } catch (e) {
    debugPrint('l10n: cannot load $code pack: $e');
    return (<String, String>{}, <TrTemplate>[]);
  }
}

Future<TrPack> _pack(String code) async {
  final have = _packs[code];
  if (have != null) return have;
  final (map, templates) = await _readAsset(code);
  final TrPack pack;
  if (code == 'en') {
    // Entries "translated" to themselves are untranslated leftovers; dropping them
    // lets the other paths (ALL-CAPS, fragments, templates) try.
    final base = <String, String>{...kEnUiMap}..removeWhere((k, v) => k == v);
    pack = TrPack({...base, ...map}, templates);
  } else {
    pack = TrPack(map, templates, fallback: await _pack('en'));
  }
  return _packs[code] = pack;
}

/// Switch the UI language used by [tr]: loads its pack (once), then applies it.
Future<void> trUseLanguage(String code) async {
  AppLocale.setLanguageCode(code);
  final lang = AppLocale.languageCode;
  final pack = lang == 'vi' ? null : await _pack(lang);
  // A newer switch may have finished while this one was loading.
  if (AppLocale.languageCode != lang) return;
  _active = pack;
  _cache.clear();
}

/// Translate a Vietnamese UI string into the selected app language.
///
/// Keep Vietnamese literals in source (primary UI language). Call [tr] only for
/// **display** text — never for API/status comparisons or storage keys.
String tr(String vietnamese) => SboxAppVariant.rebrand(_translate(vietnamese));

String _translate(String vietnamese) {
  final pack = _active;
  if (pack == null || vietnamese.isEmpty) return vietnamese;
  final cached = _cache[vietnamese];
  if (cached != null) return cached;
  final out = pack.translate(vietnamese) ?? vietnamese;
  if (_cache.length < 20000) _cache[vietnamese] = out;
  return out;
}

/// Như [tr], cho chữ ngắn mà nghĩa tùy chỗ dùng: tiếng Việt vẫn hiện [vietnamese], ngôn ngữ khác dịch theo [meaning]
/// (câu đủ nghĩa có trong gói dịch). Vd «Trễ» trên màn bếp là món làm chậm, bên chấm công là đi trễ.
String trAs(String vietnamese, String meaning) =>
    tr(_active == null ? vietnamese : meaning);

/// 'T2' … 'CN' for [weekday] (Monday = 1), or 'Thứ 2' … 'CN' when [long].
///
/// Not for [tr]: a table or a floor named «T2» would become «Mon».
String trWeekday(int weekday, {bool long = false}) {
  final sunday = weekday == DateTime.sunday;
  if (!long || sunday && AppLocale.isVietnamese) return AppLocale.weekdayShort(weekday);
  return tr(_weekdays[weekday - 1]);
}

/// Written out: a 'Thứ {0}' in the packs would also claim «Thứ Hai, 12/05».
const List<String> _weekdays = ['Thứ 2', 'Thứ 3', 'Thứ 4', 'Thứ 5', 'Thứ 6', 'Thứ 7', 'Chủ nhật'];

/// 'T5' for a [month]; not for [tr] either.
String trMonth(int month) => switch (AppLocale.languageCode) {
      'en' => DateFormat.MMM('en_US').format(DateTime(2000, month)),
      'ko' => '$month월',
      'ja' || 'zh' => '$month月',
      _ => 'T$month',
    };

/// [day] with its weekday or month in words: 'EEEE, dd/MM/yyyy' is «Thứ Hai, 12/05/2026»,
/// «Monday, 12/05/2026».
String trDate(String pattern, DateTime day) =>
    DateFormat(pattern, AppLocale.isEnglish ? 'en_US' : AppLocale.languageCode).format(day);

const Map<String, (String, String, String)> _timeUnits = {
  'en': ('d', 'h', 'm'),
  'ko': ('일', '시간', '분'),
  'ja': ('日', '時間', '分'),
  'zh': ('天', '小时', '分'),
};

/// A length of time as the code writes it: «45p», «1h55», «1g 05p», «3 ngày 4h»
/// (g is «giờ», p, P and ph «phút»).
String trDuration(String label) {
  final units = _timeUnits[AppLocale.languageCode];
  if (units == null) return label;
  final (day, hour, minute) = units;
  return label
      .replaceFirstMapped(RegExp(r'\d[hg]\d+$'), (m) => '${m[0]}p')
      .replaceAllMapped(RegExp(r'(\d+) ?(ngày|ph?|P|[hg])'),
          (m) => '${m[1]}${switch (m[2]![0]) { 'n' => day, 'p' || 'P' => minute, _ => hour }}');
}

/// 'Nam', 'Nữ', 'Khác' for a [gender]. Not for [tr]: «Nam» is a common first name.
String trGender(String gender) =>
    gender == 'Nam' ? trAs(gender, 'Nam giới') : tr(gender);

/// Text the store typed, or a label standing in for it: the name of a product, a group, a shift, a note.
/// Translated only when all of it is a known label («Khác», «Ca sáng»), so «Sửa xe» never becomes «Edit xe».
String trLabel(String text) => SboxAppVariant.rebrand(_active?.lookup(text) ?? text);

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
