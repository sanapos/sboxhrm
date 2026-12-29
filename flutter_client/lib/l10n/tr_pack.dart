/// Translating Vietnamese UI strings, the ones put together at runtime included.
///
/// The same file in flutter_client and flutter_pos: change it in flutter_client, then
/// run `python tool/i18n_pos.py`, which copies it.
library;

/// Phrases long enough to be unambiguous UI copy (never a person/place name).
const int _kPhraseMinLen = 10;

/// Letters (incl. Vietnamese) — used to keep replacements on word boundaries so a
/// fragment is never substituted inside a longer word. Digits are deliberately not
/// word characters here: no Vietnamese word contains one, so a digit next to a
/// fragment is a real boundary. That matters because an interpolation often abuts
/// a word, as in 'chấm công$punch', which renders as "chấm công08:00".
final RegExp _wordChar = RegExp(r'\p{L}', unicode: true);

final RegExp _word = RegExp(r'\p{L}+', unicode: true);

/// Any letter carrying a Vietnamese diacritic, plus đ/Đ.
final RegExp _vietnameseLetter = RegExp(
    r'[ăâđêôơưĂÂĐÊÔƠƯáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ'
    r'ÁÀẢÃẠẮẰẲẴẶẤẦẨẪẬÉÈẺẼẸẾỀỂỄỆÍÌỈĨỊÓÒỎÕỌỐỒỔỖỘỚỜỞỠỢÚÙỦŨỤỨỪỬỮỰÝỲỶỸỴ]');

/// The đồng currency symbol ("1.000đ", "500 đ") stays as-is in every language.
final RegExp _dongSymbol =
    RegExp(r'(?<!\p{L})đ(?!\p{L})', unicode: true, caseSensitive: false);

final RegExp _hole = RegExp(r'\{(\d+)\}');

/// A letter or digit at the edge of the text around a value.
final RegExp _endsInWord = RegExp(r'[\p{L}\d]\s*$', unicode: true);
final RegExp _startsInWord = RegExp(r'^\s*[\p{L}\d]', unicode: true);

/// How an optional tail starts: ' · trễ 2', ', bỏ qua 2', ' (nửa ca)', '\nIn xong'…
final RegExp _tailStart = RegExp(r'^[\s,.;:(·•—–|/&+-]');
final RegExp _punctuation = RegExp(r'^\s*[^\s\p{L}\d{]|^\n', unicode: true);

/// What stands between sentences of their own: lines, 'Trễ 5 phút • Sớm 3 phút'.
final RegExp _breaks = RegExp(r'\n+| [•|] ');

/// A label and what is counted under it: 'Đang tập (7)', 'Tuần này (01/12 – 07/12)'.
final RegExp _withCount = RegExp(r'^(.+?)( \([^\p{L}]*\)\s*)$', unicode: true);

/// How a name starts inside a sentence: 'Khách Nguyễn Văn An'.
final RegExp _capitalStart = RegExp(r'^\s*\p{Lu}\p{Ll}', unicode: true);

final RegExp _lowercase = RegExp(r'\p{Ll}', unicode: true);

/// A number and its unit: '950k', '12,5 tr', '3 kg'.
final RegExp _measure =
    RegExp(r'\d ?(k|tr|kg|g|ml|l|m|cm|mm|km)(?!\p{L})', unicode: true);

/// Labels that are common names too. As a value ('Thu · 0901…') they are the name.
const Set<String> _names = {
  'Thu',
  'Chi',
  'Giao',
  'Cao',
  'Trang',
  'Ly',
  'Chung'
};

/// What stands right before a person's name: 'Khách: {0}', 'Tạo bởi {0}'. More labels
/// are names there: 'Đạt', 'Mạnh', 'Dương', 'Công'…
final RegExp _beforePerson = RegExp(
    r'(?<!\p{L})(khách( hàng)?|nhân viên|NV|bởi|của|cho|anh|chị)[:\s]*$',
    unicode: true,
    caseSensitive: false);

/// Vietnamese letters in [s], the đồng symbol aside.
int _vietnameseIn(String s) =>
    _vietnameseLetter.allMatches(s.replaceAll(_dongSymbol, '')).length;

bool _isClean(String s) => _vietnameseIn(s) == 0;

Set<String> _wordsIn(String s) => {for (final m in _word.allMatches(s)) m[0]!};

/// A Vietnamese word without a diacritic: 'xe', 'theo', 'trong'.
final RegExp _plainSyllable = RegExp(
    r'(?<!\p{L})(b|ch?|d|gh?|gi|h|kh?|l|m|ngh?|nh?|ph?|qu|r|s|th?|tr|v|x)?'
    r'(a[iouy]?|eo?|i[au]?|o[aei]?|oa[iy]|ua|u[iy]?|uya|uye|y)(m|ng?|nh)?(?!\p{L})',
    unicode: true);

final RegExp _capitalized =
    RegExp(r'^\p{Lu}\p{Ll}*( \p{Lu}\p{Ll}*)*$', unicode: true);

/// Longest first. Equal lengths go by text, so adding an entry never reorders the rest.
int _longestFirst(String a, String b) =>
    a.length != b.length ? b.length - a.length : a.compareTo(b);

/// A source sentence built by interpolation, e.g. 'Đã xóa {0} nhân viên'.
/// Matched against the runtime string so the target can reorder the values.
class TrTemplate {
  TrTemplate(this.vi, String target)
      : _pieces = vi.split(_hole),
        staticLength = vi
            .split(_hole)
            .fold(0, (n, p) => n + (p.trim().isEmpty ? 0 : p.length)),
        _order = _hole.allMatches(vi).map((m) => int.parse(m[1]!)).toList(),
        // Bản dịch cũng ghi «1.000 đ» như tiếng Việt.
        _target = target.replaceAll('}đ', '} đ');

  final String vi;

  /// Letters of its own. The space between two values ('{0} {1}') says nothing: any
  /// name of two words has one.
  final int staticLength;
  final String _target;
  final List<int> _order;

  /// The text around the values, in order.
  final List<String> _pieces;

  /// No word in it needs a diacritic: '{0} ca', 'Trang {0} / {1}'.
  late final bool isPlain = !_vietnameseLetter.hasMatch(vi);

  late final String _anchor =
      _pieces.fold('', (a, b) => b.length > a.length ? b : a);

  /// Built on first use: a pack has thousands of templates, a screen needs a few.
  /// «{0}đ» khớp cả «1.000đ» lẫn «1.000 đ» — chữ hiển thị đã thống nhất có dấu cách trước đ.
  late final RegExp _re = RegExp(
    '^${_pieces.map(RegExp.escape).join('(.*?)').replaceAll('(.*?)đ', '(.*?) ?đ')}\$',
    dotAll: true,
  );

  /// The values in [s], or null when [s] is another sentence.
  List<String>? match(String s) {
    if (!s.startsWith(_pieces.first) ||
        !s.endsWith(_pieces.last) ||
        !s.contains(_anchor)) {
      return null;
    }
    final m = _re.firstMatch(s);
    if (m == null) return null;
    final values = [for (var g = 1; g <= _order.length; g++) m[g]!];
    return _slashed.any((g) => values[g].contains(_listed)) ? null : values;
  }

  static final RegExp _listed = RegExp('/|, ');

  /// Values with a slash next to them: 'Ngày {0}/{1}/{2}' is a day, 'Ngày 1/12, 2/12' a
  /// list of days.
  late final List<int> _slashed = [
    for (var g = 0; g < _order.length; g++)
      if (_pieces[g].endsWith('/') || _pieces[g + 1].startsWith('/')) g,
  ];

  String fill(List<String> values) => _target.replaceAllMapped(_hole, (h) {
        final g = _order.indexOf(int.parse(h[1]!));
        return g < 0 ? h[0]! : values[g];
      });

  /// Where [s] ends with this tail, looking from the right; -1 when it does not.
  int tailOf(String s) {
    final head = _pieces.first;
    for (var at = s.lastIndexOf(head);
        at > 0;
        at = s.lastIndexOf(head, at - 1)) {
      if (match(s.substring(at)) != null) return at;
    }
    return -1;
  }

  /// Value [g] is set off by punctuation («Khách: {0}», '{0} · trễ {1}'), so what
  /// stands there is a value of its own, not the rest of some other sentence.
  bool isSetOff(int g) =>
      !_endsInWord.hasMatch(_pieces[g]) &&
      !_startsInWord.hasMatch(_pieces[g + 1]);

  /// Value [g] comes after other words, so a capital there starts a name.
  bool isInside(int g) => _word.hasMatch(_pieces[g]);

  bool isPerson(int g) => _beforePerson.hasMatch(_pieces[g]);

  /// Only a space stands between value [g] and the next one.
  bool touchesNext(int g) =>
      _pieces[g + 1].isNotEmpty && _pieces[g + 1].trim().isEmpty;

  /// The person value [g] starts with: 'Đạt' in 'Khách: Đạt · 0901…', where it is not
  /// the label 'Đạt'. Empty when there is none.
  String personIn(int g, String value) {
    final who = value.split(' · ').first;
    return _capitalized.hasMatch(who) && isPerson(g) ? who : '';
  }

  /// Nothing in Vietnamese is left in [values] but the names of people.
  bool isDone(List<String> values) => _isClean(fill([
        for (final (g, v) in values.indexed) v.substring(personIn(g, v).length),
      ]));

  /// '{0} ngày {1}' also matches 'Chốt ngày khác', and 'Sửa {0}' a product named
  /// 'Sửa xe': with little text of its own, a template is this sentence only when
  /// words do not run on from it.
  bool fits(List<String> raw) =>
      staticLength >= _kPhraseMinLen ||
      _nothingRunsOn(raw, isPlain ? _lowercase : _vietnameseLetter) &&
          _nothingRunsOn(raw, _plainSyllable);

  /// The same for a template without diacritics: 'Ca {0}' is 'Ca 2', not 'Ca cao'.
  bool fitsPlain(List<String> raw) => _nothingRunsOn(raw, _lowercase);

  /// One of several parts stops at the next ' · ': 'Còn 6 · đã dùng 4 · HSD 05/12' is not
  /// a ' · đã dùng {0}' to its end. An optional tail (' · HSD 05/12') is a value too.
  bool runsOver(List<String> raw) =>
      vi.contains(' · ') &&
      [
        for (var g = 0; g < raw.length; g++)
          raw[g].indexOf(' · ') > 0 && !isSetOff(g)
      ].any((over) => over);

  /// It would take a known label apart: '{0} nhà cung cấp' is not 'Phiếu 6 · Chưa gán
  /// nhà cung cấp', whose last part is an entry in [known].
  bool cutsLabel(String s, List<String> raw, bool Function(String) known) {
    if (!s.contains(' · ')) return false;
    var at = 0;
    final edges = <int>[];
    for (var g = 0; g < raw.length; g++) {
      at += _pieces[g].length;
      edges.addAll([at, at += raw[g].length]);
    }
    var start = 0;
    for (final part in s.split(' · ')) {
      final end = start + part.length;
      if (edges.any((e) => e > start && e < end) && known(part)) return true;
      start = end + 3;
    }
    return false;
  }

  /// Every value still in Vietnamese is set off, see [isSetOff].
  bool isApart(List<String> values) => [
        for (var g = 0; g < values.length; g++)
          _isClean(values[g]) || isSetOff(g)
      ].every((ok) => ok);

  /// No value that stands right next to a word has [text] in it, or another part of
  /// the sentence: ' · {0} trễ {1}' is not ' · Ra 17:00 · trễ 5'.
  bool _nothingRunsOn(List<String> raw, RegExp text) {
    for (var g = 0; g < raw.length; g++) {
      if ((raw[g].contains('·') ||
              raw[g]
                  .replaceAll(_dongSymbol, '')
                  .replaceAll(_measure, '')
                  .contains(text)) &&
          !isSetOff(g)) {
        return false;
      }
    }
    return true;
  }
}

/// Vietnamese → one target language.
class TrPack {
  TrPack(this.map, List<TrTemplate> templates, {this.fallback})
      // Most specific first: the template with the most fixed text wins.
      : templates = templates..sort(_mostTextFirst);

  /// With as much text, the one with fewer values: '{0} đ' before '{0} {1}đ'.
  static int _mostTextFirst(TrTemplate a, TrTemplate b) =>
      a.staticLength != b.staticLength
          ? b.staticLength - a.staticLength
          : a._order.length != b._order.length
              ? a._order.length - b._order.length
              : a.vi.compareTo(b.vi);

  final Map<String, String> map;
  final List<TrTemplate> templates;

  /// Consulted when this pack has no answer (ko/ja/zh fall back to English,
  /// which reads better than Vietnamese to those users).
  final TrPack? fallback;

  /// Every Vietnamese entry usable as a fragment inside a dynamic string, longest
  /// first. Keys must carry a diacritic so ASCII terms (PIN, OK, ID) are left be,
  /// and values must be free of Vietnamese so a substitution always makes progress.
  late final _PhraseIndex _fragments = _PhraseIndex(map.entries.where((e) =>
      e.key.length >= 2 &&
      _vietnameseLetter.hasMatch(e.key) &&
      !_vietnameseLetter.hasMatch(e.value)));

  late final _PhraseIndex _longPhrases =
      _PhraseIndex(map.entries.where((e) => e.key.length >= _kPhraseMinLen));

  /// Entries that continue another sentence: ' (nửa ca)', ' · trễ {0}'.
  late final List<TrTemplate> _tails = [
    for (final e in map.entries)
      if (_isTail(e.key)) TrTemplate(e.key, e.value),
    for (final t in templates)
      if (_isTail(t.vi)) t,
  ]..sort(_mostTextFirst);

  static bool _isTail(String vi) =>
      _tailStart.hasMatch(vi) && _word.hasMatch(vi);

  /// Templates of words that need no diacritic: '{0} ca', 'Trang {0} / {1}'.
  late final List<TrTemplate> _plain = [
    for (final t in templates)
      if (t.isPlain) t,
  ];

  String? lookup(String s) => map[s] ?? fallback?.lookup(s);

  /// [s] as a value inside a sentence: a label of the app's own, or data as it is.
  String _value(String s) =>
      _names.contains(s) ? s : lookup(s) ?? _fromPlain(s) ?? s;

  List<String> _valuesOf(TrTemplate t, List<String> raw) {
    String valueOf(int g, String v) {
      final who = t.personIn(g, v);
      if (who.isEmpty) return _value(v);
      return who == v ? v : '$who · ${_value(v.substring(who.length + 3))}';
    }

    final out = [for (final (g, v) in raw.indexed) valueOf(g, v)];
    for (var g = 0; g + 1 < raw.length; g++) {
      if (!t.touchesNext(g)) continue;
      final (first, second) = _twoValues(raw[g], raw[g + 1]);
      out[g] = first;
      out[g + 1] = second;
    }
    return out;
  }

  /// '{0} {1}' does not say where the first value ends: 'Thứ 2 12/05' is a 'Thứ 2', and
  /// 'Ca cao nóng' is a name, not a 'Ca' with something after it.
  (String, String) _twoValues(String a, String b) {
    final words = '$a $b'.split(' ');
    for (var n = words.length - 1; n > 0; n--) {
      final head = words.take(n).join(' '), rest = words.skip(n).join(' ');
      if (lookup(head) == null) continue;
      final after = _value(rest);
      if (_isClean(after)) return (_value(head), after);
    }
    return _word.hasMatch(a) ? (a, b) : (a, _value(b));
  }

  /// [s] by the templates without a diacritic, or part by part: 'Vào 8:00 · Ra 17:00'
  /// is a 'Vào {0}' whose value has a 'Ra {0}' in it.
  String? _fromPlain(String s) {
    for (final t in _plain) {
      final raw = t.match(s);
      if (raw != null && t.fitsPlain(raw)) {
        return t.fill(_valuesOf(t, raw));
      }
    }
    if (!s.contains(' · ')) return null;
    final parts = s.split(' · ');
    final out = StringBuffer(_value(parts.first));
    for (final p in parts.skip(1)) {
      final v = _value(p);
      out.write((v == p ? _plainTail(' · $p') : null) ?? ' · $v');
    }
    final joined = out.toString();
    return joined != s && _isClean(joined) ? joined : null;
  }

  /// ' · CK 10' by the entry ' · CK {0}'.
  String? _plainTail(String s) {
    for (final t in _tails) {
      final raw = t.isPlain ? t.match(s) : null;
      if (raw != null && t.fitsPlain(raw)) return t.fill(_valuesOf(t, raw));
    }
    return null;
  }

  /// Translation of [s], or null when this pack (and its fallback) know nothing.
  String? translate(String s) => _translate(s) ?? fallback?.translate(s);

  /// [s] as a value: maybe a sentence of its own ('3 giờ 5 phút'), maybe a name typed
  /// by the user, so it is never put together from fragments.
  String? _translateValue(String s) => _remember(_values, s, () {
        final out =
            _translate(s, isValue: true) ?? fallback?._translateValue(s);
        return out != null && _isClean(out) ? out : null;
      });

  /// [s] as a part of a longer sentence.
  String? _translatePart(String s) => _remember(_parts, s, () => translate(s));

  /// The ways to cut up one sentence share most of their pieces: without this, each
  /// ' · ' in it would multiply the work.
  final Map<String, String?> _values = {}, _parts = {};

  static String? _remember(
      Map<String, String?> known, String s, String? Function() work) {
    if (known.containsKey(s)) return known[s];
    final out = work();
    if (known.length >= 2000) known.clear();
    return known[s] = out;
  }

  String? _translate(String s, {bool isValue = false}) {
    final direct = map[s];
    if (direct != null) return direct;

    final trimmed = s.trim();
    if (trimmed != s) {
      final t = map[trimmed];
      if (t != null) return s.replaceFirst(trimmed, t);
    }

    for (final suffix in const [':', '...', '…', '.', '!', '?', ' *', '*']) {
      if (trimmed.endsWith(suffix)) {
        final core =
            trimmed.substring(0, trimmed.length - suffix.length).trimRight();
        final t = map[core];
        if (t != null) return '$t$suffix';
      }
    }

    // ALL-CAPS labels ('MÃ CỬA HÀNG') reuse the sentence-case entry.
    if (trimmed.length > 1 &&
        trimmed == trimmed.toUpperCase() &&
        trimmed != trimmed.toLowerCase()) {
      final lower = trimmed.toLowerCase();
      final t =
          map['${lower[0].toUpperCase()}${lower.substring(1)}'] ?? map[lower];
      if (t != null) return s.replaceFirst(trimmed, t.toUpperCase());
    }

    // Nearly every template and fragment carries a diacritic, so text without one
    // can skip the scan.
    final built = _vietnameseLetter.hasMatch(s)
        ? _translateBuilt(s, isValue: isValue)
        : _fromPlain(s) ?? _counted(s, isValue: isValue);
    if (built != null) return built;
    if (isValue) return null;

    // "Label: dynamic value" — translate the label part only.
    final colon = trimmed.indexOf(': ');
    if (colon > 1) {
      final t = map[trimmed.substring(0, colon)];
      if (t != null) return '$t${trimmed.substring(colon)}';
    }

    // Segmented labels such as "A • B" or "A - B".
    for (final sep in const [' • ', ' | ', ' - ', ' / ']) {
      if (trimmed.contains(sep)) {
        final parts = trimmed.split(sep);
        var hit = false;
        final out = parts.map((p) {
          final t = map[p.trim()];
          if (t != null) hit = true;
          return t ?? p;
        }).join(sep);
        if (hit) return out;
      }
    }

    // Last resort: replace long, unambiguous phrases inside a dynamic sentence.
    if (s.length < _kPhraseMinLen) return null;
    final result = _longPhrases.replaceIn(s);
    return result == s ? null : result;
  }

  /// A sentence put together at runtime ('Đã xóa $n nhân viên').
  String? _translateBuilt(String s, {required bool isValue}) {
    // Whole-sentence templates keep the target's word order; the values pass
    // through unchanged unless they are themselves known UI strings.
    final found = <(TrTemplate, List<String>, List<String>, bool)>[];
    String? over;
    final tail = _findTail(s);
    final withoutTail = tail == null ? null : _withoutTail(s, tail);
    for (final t in templates) {
      final raw = t.match(s);
      if (raw == null) continue;
      final values = _valuesOf(t, raw);
      final fits = t.fits(raw);
      if (t.runsOver(raw) || t.cutsLabel(s, raw, map.containsKey)) {
        if (fits && t.isDone(values)) over ??= t.fill(values);
        continue;
      }
      if (fits) {
        final out = t.fill(values);
        if (t.isDone(values)) {
          // ' · còn {0} ngày' knows the end of 'X · còn 9 ngày' better than
          // '{0} · còn {1} {2}' does.
          if (tail != null &&
              tail.$1.staticLength > t.staticLength &&
              withoutTail != null &&
              _isClean(withoutTail)) {
            return withoutTail;
          }
          return t.fitsPlain(raw) ? out : _labels(s) ?? out;
        }
      }
      found.add((t, raw, values, fits));
    }
    final done = withoutTail != null && _isClean(withoutTail);
    if (done && _punctuation.hasMatch(tail!.$1.vi)) return withoutTail;

    // Values that are sentences too ('Trễ 3 giờ 5 phút').
    for (final (t, _, values, _) in found.where((f) => f.$4).take(4)) {
      for (var g = 0; g < values.length; g++) {
        if (!_isClean(values[g]) && t.personIn(g, values[g]).isEmpty) {
          values[g] = _translateValue(values[g]) ?? values[g];
        }
      }
      if (t.isDone(values)) return t.fill(values);
    }

    final byLine = isValue || !s.contains(_breaks)
        ? null
        : s.splitMapJoin(_breaks, onNonMatch: (p) => _translatePart(p) ?? p);
    if (byLine != null && _isClean(byLine)) return byLine;

    // Parts that are copy of their own: 'A · B', 'HD001: chưa có số hóa đơn'. A part the
    // app does not know is data: the name of a product, a note.
    String part(String p) => _names.contains(p)
        ? p
        : _translateValue(p) ?? _labelled(p, _translateValue) ?? p;
    String? byPart;
    final cut = s.split(' · ');
    if (cut.length > 1) {
      // ' · trễ {0}' is an entry with its dot. Not for ' · A' itself: that is this call.
      final hasMore = cut.length > 2 || cut.first.isNotEmpty;
      byPart = part(cut.first) +
          cut.skip(1).map((p) {
            final v = part(p);
            return v == p && hasMore && _word.hasMatch(p)
                ? _translateValue(' · $p') ?? ' · $p'
                : ' · $v';
          }).join();
      if (_isClean(byPart)) return byPart;
    }
    final colon = s.indexOf(': ');
    if (colon > 0) {
      final out =
          '${part(s.substring(0, colon))}: ${part(s.substring(colon + 2))}';
      if (_isClean(out)) return out;
    }
    // ' ngày' is a tail too, yet '3 người · 5 ngày' reads better part by part.
    if (done) return withoutTail;
    if (over != null) return over;
    final counted = _counted(s, isValue: isValue);
    if (counted != null) return counted;
    if (isValue) return null;

    // 'Máy bếp (Nội bộ)'. As a value it may be a name: 'Combo (Lớn)'.
    final open = s.endsWith(')') ? s.lastIndexOf(' (') : -1;
    final inBrackets = open < 1
        ? null
        : '${part(s.substring(0, open))} '
            '(${part(s.substring(open + 2, s.length - 1))})';
    if (inBrackets != null && _isClean(inBrackets)) return inBrackets;

    // Substitute the Vietnamese fragments around the values, on word boundaries.
    // Tried before the partial paths because it only ever returns a fully
    // translated result.
    final byFragment = _replaceFragments(s);
    if (byFragment != null) return byFragment;

    // What stays in Vietnamese is a name or a note. A template is taken when its own
    // text is most of the sentence, or when nothing else in it is known UI copy; of
    // all the ways to translate the rest, keep the one that leaves the least.
    String? best;
    final words = _wordsIn(s);
    var left = _vietnameseIn(s), kept = words.length;
    final tailIsApart = tail != null && _punctuation.hasMatch(tail.$1.vi);
    for (final (out, rest, apart) in [
      for (final (t, raw, values, fits) in found)
        if (fits && t.staticLength * 2 >= s.length ||
            _isAllData(t, raw, values))
          (t.fill(values), values.join(' '), t.isApart(values)),
      if (byLine != null) (byLine, byLine, true),
      if (withoutTail != null && tailIsApart) (withoutTail, withoutTail, true),
      if (byPart != null) (byPart, byPart, true),
      if (inBrackets != null) (inBrackets, inBrackets, true),
      if (withoutTail != null && !tailIsApart)
        (withoutTail, withoutTail, false),
    ]) {
      final n = _vietnameseIn(out);
      if (out == s || n > left || n == left && !apart) continue;
      // 'In QR · Kho Quận 7' leaves as many letters, its own words having no diacritic.
      final same = words.intersection(_wordsIn(rest)).length;
      if (n < left || same < kept) (best, left, kept) = (out, n, same);
    }
    return best;
  }

  /// 'Đang tập (7)' by the entry 'Đang tập'; so too 'Đi trễ 7', 'Thuế TNCN ↑' and
  /// 'Thứ Hai, 12/05', but not as a value, where 'Kem 2' is a name.
  String? _counted(String s, {required bool isValue}) {
    final m = _withCount.firstMatch(s);
    if (m != null) {
      final label = isValue && _names.contains(m[1]) ? null : map[m[1]];
      return label == null ? null : '$label${m[2]}';
    }
    if (isValue) return null;
    final lettersEnd = s.lastIndexOf(_wordChar) + 1;
    for (var i = s.length - 1; i >= lettersEnd && i > 0; i--) {
      final label = s[i] == ' ' || s[i] == ',' ? map[s.substring(0, i)] : null;
      if (label != null) return '$label${s.substring(i)}';
    }
    return null;
  }

  /// 'Lý do: Về quê' as one part of several: the label is the app's, the rest is typed in.
  String? _labelled(String s, String? Function(String) value) {
    final colon = s.indexOf(': ');
    if (colon < 1) return null;
    final label = _byLabel[s.substring(0, colon)];
    if (label == null) return fallback?._labelled(s, value);
    final rest = s.substring(colon + 2);
    return label.fill([value(rest) ?? rest]);
  }

  /// 'Lý do: {0}' by its label, 'Lý do'.
  late final Map<String, TrTemplate> _byLabel = {
    for (final t in templates)
      if (t._order.length == 1 && t._pieces.last.isEmpty)
        if (t._pieces.first.endsWith(': '))
          t._pieces.first.substring(0, t._pieces.first.length - 2): t,
  };

  /// 'Tổng thu · 7' is a 'Tổng {0} · {1}' too, yet every part of it is known.
  String? _labels(String s) {
    if (!s.contains(' · ')) return null;
    final out = <String>[];
    for (final p in s.split(' · ')) {
      final t = _word.hasMatch(p) ? map[p] : p;
      if (t == null || _names.contains(p)) return null;
      out.add(t);
    }
    return out.join(' · ');
  }

  /// Every value still in Vietnamese is text the app did not write: it stands on its
  /// own, or it looks like a name. First in the sentence, or starting with a number, it
  /// does so only when no known UI word is in it. First before a word or two, only when
  /// it is a person: 'Nguyễn Văn An nợ 5', but 'Vé tháng' and 'Rửa xe máy' are products.
  bool _isAllData(TrTemplate t, List<String> raw, List<String> values) {
    for (var g = 0; g < values.length; g++) {
      final v = values[g];
      if (t.isSetOff(g) || _isClean(v) && !_keepsPlainWord(raw[g], v)) continue;
      final inside = t.isInside(g);
      if (inside && (_capitalStart.hasMatch(v) || t.isPerson(g))) continue;
      final startsWithPerson =
          !inside && v.contains(' ') && _capitalized.hasMatch(v);
      if (t.staticLength < _kPhraseMinLen && !startsWithPerson ||
          _fragments.replaceIn(v) != v) {
        return false;
      }
    }
    return true;
  }

  /// A Vietnamese word without a diacritic is still in [value]: the 'xe' of 'Sửa xe'.
  static bool _keepsPlainWord(String raw, String value) {
    final words = _wordsIn(value);
    return _plainSyllable.allMatches(raw).any((m) => words.contains(m[0]));
  }

  /// 'Đã duyệt 3 · trễ 2 · chờ 5': an optional tail (' · chờ {0}') is an entry of
  /// its own. The last one in [s], its values and where it starts.
  (TrTemplate, List<String>, int)? _findTail(String s) {
    TrTemplate? tail;
    var values = const <String>[];
    var start = 0;
    var known = false;
    for (final t in _tails) {
      final at = t.tailOf(s);
      if (at < 1) continue;
      final raw = t.match(s.substring(at))!;
      if (!t.fits(raw) || t.runsOver(raw)) continue;
      final startsApart = _punctuation.hasMatch(t.vi);
      final v = [
        for (final x in _valuesOf(t, raw))
          startsApart && !_isClean(x) ? _translateValue(x) ?? x : x,
      ];
      final allKnown = v.every(_isClean);
      // ' từ {0}': the rest of a sentence, not a tail.
      if (!allKnown && !startsApart) continue;
      // Fully known: take the longest. Otherwise the shortest, whose value is
      // least likely to hold another tail.
      if (tail == null ||
          (allKnown ? !known || at < start : !known && at > start)) {
        (tail, values, start, known) = (t, v, at, allKnown);
      }
    }
    return tail == null ? null : (tail, values, start);
  }

  /// [s] with its [tail] taken off, what is before it translated, and the tail back.
  String? _withoutTail(String s, (TrTemplate, List<String>, int) tail) {
    final (t, values, start) = tail;
    final head = s.substring(0, start);
    final before = _translatePart(head) ??
        (_isClean(head) && !_plainSyllable.hasMatch(head) ? head : null);
    // Nothing known about what is before the tail: a name, when punctuation follows.
    if (before == null && !_punctuation.hasMatch(t.vi)) return null;
    return '${before ?? head}${t.fill(values)}';
  }

  /// Substitute known Vietnamese UI fragments.
  ///
  /// All-or-nothing on purpose: a half-translated sentence reads worse than the
  /// original, so the result is kept only when no Vietnamese word survives. One phrase
  /// must be UI copy beyond doubt: short ones alone make up the name of a product.
  String? _replaceFragments(String s) {
    if (_longPhrases.replaceIn(s) == s) return null;
    final out = _fragments.replaceIn(s);
    if (out == s || !_isClean(out)) return null;
    return _plainSyllable.hasMatch(_fragments.replaceIn(s, erase: true))
        ? null
        : out;
  }
}

/// Entries to substitute inside a longer text, found by their first word: a pack
/// has over 20 000 of them, a sentence can only hold those that start with one of
/// its own words.
class _PhraseIndex {
  _PhraseIndex(Iterable<MapEntry<String, String>> entries) {
    for (final e in entries) {
      final word = _word.firstMatch(e.key)?[0];
      if (word != null) (_byFirstWord[word] ??= []).add(e);
    }
  }

  final Map<String, List<MapEntry<String, String>>> _byFirstWord = {};

  /// [s] with every known phrase replaced, longest first, only where both edges of
  /// the match fall on a word boundary. To [erase] them leaves what is not known.
  String replaceIn(String s, {bool erase = false}) {
    final words = {for (final m in _word.allMatches(s)) m[0]!};
    final phrases = [
      for (final w in words)
        for (final e in _byFirstWord[w] ?? const <MapEntry<String, String>>[])
          if (e.key.length <= s.length && s.contains(e.key)) e,
    ]..sort((a, b) => _longestFirst(a.key, b.key));
    var out = s;
    for (final e in phrases) {
      final to = erase ? '' : e.value;
      for (var i = _find(out, e.key, 0);
          i >= 0;
          i = _find(out, e.key, i + to.length)) {
        out = out.replaceRange(i, i + e.key.length, to);
      }
    }
    return out;
  }

  /// Index of [vi] in [s] from [from] on, never inside a longer word; -1 when absent.
  static int _find(String s, String vi, int from) {
    for (var i = s.indexOf(vi, from); i >= 0; i = s.indexOf(vi, i + 1)) {
      final end = i + vi.length;
      final beforeOk =
          i == 0 || !_wordChar.hasMatch(s[i - 1]) || !_wordChar.hasMatch(vi[0]);
      final afterOk = end >= s.length ||
          !_wordChar.hasMatch(s[end]) ||
          !_wordChar.hasMatch(vi[vi.length - 1]);
      if (beforeOk && afterOk) return i;
    }
    return -1;
  }
}
