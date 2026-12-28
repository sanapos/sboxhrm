/// Màn bếp: từ (các) món vừa bấm trên bảng → lệnh gửi máy chủ.
///
/// Khách gọi thêm đúng món mà phần trước đã làm xong, đang chờ mang ra: máy chủ trả một dòng món thành HAI món cùng mã —
/// phần bếp còn phải làm và phần chờ mang ra (`part: "ready"`). Bấm món nào thì chỉ được tính món đó.
library;

typedef KdsPressItem = ({String id, String key, String status, double qty, double sentQty});

/// Khóa của món trên bảng bếp (mã dòng + phần).
String kdsItemKey(String id, String part) => part.isEmpty ? id : '$id|$part';

String _lineIdOf(String key) => key.split('|').first;

class KdsPress {
  const KdsPress({required this.ids, required this.seen, required this.keep, required this.cookOnly});

  /// Mã dòng gửi máy chủ (hai món của một dòng → một mã).
  final List<String> ids;

  /// Số đã báo bếp đang hiện của phần được bấm: bấm xong chỉ đóng tới số này.
  final Map<String, double> seen;

  /// Số phần đã xong TRƯỚC lần bấm «Làm xong» này — «Gọi lại» trả về bếp đúng phần vừa bấm.
  final Map<String, double> keep;

  /// Dòng chỉ bấm xong phần đang làm trong khi phần chờ mang ra vẫn nằm trên bảng.
  final List<String> cookOnly;
}

/// [board] = mọi món đang hiện, [keys] = khóa các món được bấm.
KdsPress kdsPress(Iterable<KdsPressItem> board, Iterable<String> keys, String status) {
  final pressed = keys.toSet();
  final finish = status == 'done' || status == 'ready';
  final seen = <String, double>{};
  final keep = <String, double>{};
  final waitingLeft = <String>{};
  for (final i in board) {
    if (!pressed.contains(i.key)) {
      if (i.status == 'ready') waitingLeft.add(i.id);
      continue;
    }
    if (!finish || i.sentQty <= 0) continue;
    if (i.sentQty > (seen[i.id] ?? 0)) seen[i.id] = i.sentQty;
    if (status == 'ready' && i.status != 'ready') {
      final before = i.sentQty - i.qty;
      keep[i.id] = before > 0 ? before : 0;
    }
  }
  final ids = <String>{for (final k in pressed) _lineIdOf(k)}.toList();
  return KdsPress(
    ids: ids,
    seen: seen,
    keep: keep,
    cookOnly: status == 'done' ? [for (final id in ids) if (waitingLeft.contains(id)) id] : const [],
  );
}

/// Thao tác bếp bấm lúc mất mạng đang chờ gửi → trạng thái hiện ngay trên bảng, theo khóa món (thao tác lưu từ bản app
/// cũ chỉ có mã dòng). `keep`: món «Gọi lại» — số phần vẫn chờ mang ra, không làm lại.
({Map<String, ({String status, double? keep})> status, Set<String> gone}) kdsPendingView(
    Iterable<Map<String, dynamic>> ops) {
  final status = <String, ({String status, double? keep})>{};
  final gone = <String>{};
  for (final op in ops) {
    final ids = kdsOpList(op, 'ids');
    if (op['kind'] == 'ack') {
      gone.addAll(ids);
    } else if (op['kind'] == 'prep') {
      final keys = kdsOpList(op, 'keys');
      final keep = kdsOpQty(op, 'keep');
      for (final k in keys.isEmpty ? ids : keys) {
        status[k] = (status: '${op['status']}', keep: keep[_lineIdOf(k)]);
      }
    }
  }
  return (status: status, gone: gone);
}

List<String> kdsOpList(Map<String, dynamic> op, String name) {
  final raw = op[name];
  return [if (raw is List) for (final x in raw) '$x'];
}

Map<String, double> kdsOpQty(Map<String, dynamic> op, String name) {
  final raw = op[name];
  return {
    if (raw is Map)
      for (final e in raw.entries)
        if (e.value is num) '${e.key}': (e.value as num).toDouble(),
  };
}
