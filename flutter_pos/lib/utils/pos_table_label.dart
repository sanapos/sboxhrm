import 'pos_resource_words.dart';

/// Nhãn bàn in phiếu / UI: «Nhóm · Tên bàn» (tránh trùng tên giữa các khu).
String formatPosTableLabel({
  String? areaName,
  String? tableName,
  String fallback = 'Bàn',
}) {
  final t = (tableName ?? '').trim();
  final a = (areaName ?? '').trim();
  if (t.isEmpty && a.isEmpty) return fallback;
  if (a.isEmpty) return t.isEmpty ? fallback : t;
  if (t.isEmpty) return a;
  return '$a · $t';
}

/// Một hàng: «Bàn: Bàn 01    Khu: Ngoài Sân» — cách nhẹ giữa bàn và khu.
String formatPosTableOneLine({
  String? areaName,
  String? tableName,
  String fallback = 'Bàn',
}) {
  final t = (tableName ?? '').trim();
  final a = (areaName ?? '').trim();
  if (t.isEmpty && a.isEmpty) return '';
  if (a.isEmpty) return t.isEmpty ? 'Bàn: $fallback' : _withResourceNoun(t, t);
  if (t.isEmpty) return 'Khu: $a';
  return '${_withResourceNoun(t, '$a · $t')}    Khu: $a';
}

/// «Bàn: 05», «Phòng: P.101», nhưng tên đã có chữ gọi thì để nguyên: «Phòng QA 1», không «Bàn: Phòng QA 1».
String _withResourceNoun(String name, String place) {
  final label = posPlaceLabel(place);
  // Phiếu bếp gộp khu vào tên: «Tầng 1 · Phòng VIP 1» để nguyên, còn quán ăn vẫn in «Bàn: Tầng 1 · Bàn 5» như trước.
  final named = posNamesItself(name) || (label != 'Bàn' && posNamesItself(name.split(' · ').last));
  return named ? name : '$label: $name';
}

/// Dòng in nhiệt — bàn và khu cùng một hàng.
List<String> formatPosTablePrintLines({
  String? areaName,
  String? tableName,
  String fallback = 'Bàn',
}) {
  final line = formatPosTableOneLine(
    areaName: areaName,
    tableName: tableName,
    fallback: fallback,
  );
  return line.isEmpty ? const [] : [line];
}
