/// Ghi chú món trên màn bếp. Món đã báo bếp mà khách đổi thì máy chủ gửi «Bổ sung:», phần đổi, vạch «---», cách làm đầy đủ.
({String change, String full}) kdsSplitNote(String? raw) {
  final n = (raw ?? '').trim();
  const head = 'Bổ sung:\n';
  if (!n.startsWith(head)) return (change: '', full: n);
  const bar = '\n---\n';
  final cut = n.indexOf(bar);
  return cut < 0
      ? (change: n.substring(head.length).trim(), full: '')
      : (change: n.substring(head.length, cut).trim(), full: n.substring(cut + bar.length).trim());
}

/// Chữ hiện trên thẻ món: phần đổi gom một dòng, rồi cách làm đầy đủ.
/// [hideParts] khi món con của combo đã liệt kê riêng: bỏ các dòng «- món con» trong cách làm.
String kdsNoteText(String? raw, {bool hideParts = false}) {
  final n = kdsSplitNote(raw);
  final full = hideParts ? n.full.split('\n').where((l) => !l.trimLeft().startsWith('- ')).join('\n').trim() : n.full;
  final change = n.change.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).join(' · ');
  return [if (change.isNotEmpty) 'Bổ sung: $change', if (full.isNotEmpty) full].join('\n');
}
