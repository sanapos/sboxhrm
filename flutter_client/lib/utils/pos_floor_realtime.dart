import 'dart:async';

import '../services/signalr_service.dart';

/// Phân loại lý do của PosFloorChanged — màn nào chỉ xử lý sự kiện liên quan.
abstract final class PosSyncReasons {
  static String of(Map<String, dynamic> e) =>
      (e['reason'] ?? e['Reason'] ?? '').toString().toLowerCase();

  static String? id(Map<String, dynamic> e, String key) {
    final v = (e[key] ?? e[key[0].toUpperCase() + key.substring(1)])?.toString().trim();
    return v == null || v.isEmpty ? null : v.toLowerCase();
  }

  /// Hàng / giá / tồn đổi → máy bán đồng bộ phần thay đổi danh mục.
  static const catalog = {
    'catalogchanged', 'salecompleted', 'salereturned', 'returncancelled', 'saledeleted',
    // Hủy hóa đơn / đơn online hoàn kho, hủy đơn tạm nhả giữ chỗ: máy khác phải thấy tồn mới (trước đây chặn bán
    // «hết hàng» theo số cũ tới lượt đồng bộ 2 phút).
    'salecancelled', 'qronlinestatus', 'qronlinedeleted', 'draftcancelled',
  };

  /// Không liên quan sơ đồ bàn / bếp (chỉ danh mục hoặc HĐ quầy / thiết lập).
  static const notFloor = {'catalogchanged', 'slotsaved', 'settingschanged'};

  /// Thao tác bàn có thể đổi đơn đang mở trên máy này dù id không khớp tab.
  static const floorOps = {
    'transfer', 'merge', 'split', 'splitbill', 'opensession', 'closesession', 'freeresource',
  };
}

/// Debounced listener cho event `PosFloorChanged` (sơ đồ / draft bàn).
///
/// [maxWait]: sự kiện dồn liên tục (nhiều đơn QR / máy khác gọi món dồn dập) — debounce thuần
/// cứ reset mãi, sơ đồ đứng yên tới hết đợt (test 20 đơn / 10s: bàn cuối trễ ~16s). Quá [maxWait]
/// kể từ sự kiện đầu chưa xử lý thì chạy luôn.
class PosFloorRealtimeSubscription {
  PosFloorRealtimeSubscription({
    this.debounce = const Duration(milliseconds: 400),
    this.maxWait = const Duration(milliseconds: 1500),
  });

  final Duration debounce;
  final Duration maxWait;
  StreamSubscription<Map<String, dynamic>>? _sub;
  Timer? _timer;
  DateTime? _pendingSince;
  final List<Map<String, dynamic>> _batch = [];

  /// [onChanged] được gọi cho TỪNG sự kiện khác nhau trong đợt gom (gộp trùng lý do + đơn + bàn), theo thứ tự đến.
  /// Trước đây chỉ gọi với sự kiện cuối: máy khác gõ HĐ quầy (`slotSaved`) đúng lúc máy A thanh toán bàn
  /// → màn sơ đồ / bếp nhận `slotSaved`, bỏ qua, bàn vẫn «có khách» tới vòng hỏi dự phòng 30 giây.
  void start(void Function(Map<String, dynamic> event) onChanged) {
    dispose();
    void fire() {
      _timer?.cancel();
      _timer = null;
      _pendingSince = null;
      final events = List<Map<String, dynamic>>.of(_batch);
      _batch.clear();
      for (final e in coalesce(events)) {
        onChanged(e);
      }
    }

    _sub = SignalRService().onPosFloorChanged.listen((event) {
      _timer?.cancel();
      _batch.add(event);
      final since = _pendingSince ??= DateTime.now();
      if (DateTime.now().difference(since) >= maxWait) {
        fire();
        return;
      }
      _timer = Timer(debounce, fire);
    });
  }

  /// Bỏ sự kiện trùng (cùng lý do + đơn + bàn) trong một đợt, giữ bản đến sau cùng, theo thứ tự đến.
  static List<Map<String, dynamic>> coalesce(List<Map<String, dynamic>> events) {
    String key(Map<String, dynamic> e) => [
          PosSyncReasons.of(e),
          PosSyncReasons.id(e, 'orderId') ?? '',
          PosSyncReasons.id(e, 'resourceId') ?? '',
        ].join('|');
    final lastIndex = <String, int>{};
    for (var i = 0; i < events.length; i++) {
      lastIndex[key(events[i])] = i;
    }
    return [
      for (var i = 0; i < events.length; i++)
        if (lastIndex[key(events[i])] == i) events[i],
    ];
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _pendingSince = null;
    _batch.clear();
    _sub?.cancel();
    _sub = null;
  }
}
