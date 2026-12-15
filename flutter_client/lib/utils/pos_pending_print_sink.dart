import 'dart:async';

import 'package:flutter/foundation.dart';

import 'pos_pending_print_store.dart';
import 'pos_sale_order_print.dart';

/// Màn bán hàng đang mở nhận phiếu treo trực tiếp (giữ trong bộ nhớ + tự lưu).
class PosPendingPrintListener {
  PosPendingPrintListener({
    required this.storeId,
    required this.onKitchen,
    required this.onCup,
    required this.onSale,
    required this.onRemoveKitchen,
  });

  /// Cửa hàng của màn đang mở (đọc lúc nhận phiếu — đổi cửa hàng không cần gắn lại).
  final String? Function() storeId;
  final void Function(PendingKitchenPrintJob job) onKitchen;
  final void Function(PendingCupLabelPrintJob job) onCup;
  final void Function(PendingSalePrintJob job) onSale;
  final void Function(String id) onRemoveKitchen;
}

/// Đích ghi phiếu treo KHÔNG phụ thuộc màn bán hàng.
///
/// Lệnh cloud treo sau 60–90 s, lúc đó thu ngân có thể đã rời màn bán (sang Sơ đồ bàn, Menu…). Trước đây
/// callback treo `if (!mounted) return;` → phiếu mất hẳn, không còn gì để in lại. Giờ:
/// - có màn bán đang mở (cùng cửa hàng) → giao cho màn đó (hiện ngay, màn tự lưu);
/// - không có → ghi thẳng xuống [PosPendingPrintStore]; mở lại màn bán sẽ đọc lên.
class PosPendingPrintSink {
  PosPendingPrintSink._();

  static final PosPendingPrintSink instance = PosPendingPrintSink._();

  PosPendingPrintListener? _live;
  Future<void> _chain = Future<void>.value();

  void attach(PosPendingPrintListener listener) => _live = listener;

  void detach(PosPendingPrintListener listener) {
    if (identical(_live, listener)) _live = null;
  }

  @visibleForTesting
  void resetForTest() {
    _live = null;
    _chain = Future<void>.value();
  }

  static String _norm(String? s) => (s ?? '').trim().toLowerCase();

  PosPendingPrintListener? _liveFor(String? storeId) {
    final live = _live;
    if (live == null) return null;
    return _norm(live.storeId()) == _norm(storeId) ? live : null;
  }

  Future<void> addKitchen(PendingKitchenPrintJob job, {String? storeId}) {
    final live = _liveFor(storeId);
    if (live != null) {
      live.onKitchen(job);
      return Future<void>.value();
    }
    return _mutate(storeId, (s) => s.copyWith(
          kitchen: PosPendingPrintStore.capList([
            job,
            ...s.kitchen.where((j) => j.id != job.id),
          ]),
        ));
  }

  Future<void> addCup(PendingCupLabelPrintJob job, {String? storeId}) {
    final live = _liveFor(storeId);
    if (live != null) {
      live.onCup(job);
      return Future<void>.value();
    }
    return _mutate(storeId, (s) => s.copyWith(
          cups: PosPendingPrintStore.capList([
            job,
            ...s.cups.where((j) => j.id != job.id),
          ]),
        ));
  }

  Future<void> addSale(PendingSalePrintJob job, {String? storeId}) {
    final live = _liveFor(storeId);
    if (live != null) {
      live.onSale(job);
      return Future<void>.value();
    }
    return _mutate(storeId, (s) => s.copyWith(
          sales: PosPendingPrintStore.capList([
            job,
            ...s.sales.where((j) => j.id != job.id),
          ]),
        ));
  }

  /// Gỡ phiếu ghi tạm (WAL) khi màn gửi đã đóng mà lệnh đã xếp xong.
  Future<void> removeKitchen(String id, {String? storeId}) {
    final live = _liveFor(storeId);
    if (live != null) {
      live.onRemoveKitchen(id);
      return Future<void>.value();
    }
    return _mutate(storeId, (s) {
      if (!s.kitchen.any((j) => j.id == id)) return null;
      return s.copyWith(kitchen: s.kitchen.where((j) => j.id != id).toList());
    });
  }

  /// Chờ các lần ghi đĩa đang chạy xong — màn bán gọi trước khi đọc hàng chờ (không đọc thiếu phiếu vừa ghi).
  Future<void> flush() => _chain;

  /// Đọc–sửa–ghi tuần tự (hai phiếu treo cùng lúc không đè nhau).
  Future<void> _mutate(
    String? storeId,
    PosPendingPrintSnapshot? Function(PosPendingPrintSnapshot) change,
  ) {
    final next = _chain.then((_) async {
      try {
        final snap = await PosPendingPrintStore.load(storeId: storeId);
        final out = change(snap);
        if (out != null) await PosPendingPrintStore.save(out, storeId: storeId);
      } catch (e) {
        debugPrint('PosPendingPrintSink: $e');
      }
    });
    _chain = next;
    return next;
  }
}
