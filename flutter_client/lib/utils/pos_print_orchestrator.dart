import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../models/hrm.dart';
import '../models/pos_sale_order.dart';
import '../models/pos_store_printer.dart';
import '../services/api_service.dart';
import '../services/pos_local_agent_bridge.dart';
import '../services/pos_offline_service.dart';
import '../services/pos_print_agent_service.dart';
import '../services/signalr_service.dart';
import '../widgets/notification_overlay.dart';
import 'pos_device_identity.dart';
import 'pos_label_printer_service.dart';
import 'pos_local_printers_store.dart';
import 'pos_print_agent_settings.dart';
import 'pos_print_config_session.dart';
import 'pos_print_device_scope.dart';
import 'pos_print_role.dart';
import 'pos_print_template_renderer.dart';
import 'pos_print_template_runtime.dart';
import 'pos_sell_store_settings.dart';
import 'pos_printer_readiness.dart';
import 'pos_printer_transport.dart';
import 'pos_printer_peripheral.dart';
import 'pos_store_printer_mapper.dart';
import 'pos_sunmi_native_print.dart';
import 'pos_thermal_printer_service.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_usb_printer.dart';
import 'pos_usb_labels.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'pos_print_template_v2_codec.dart';
import 'pos_print_template_compiler.dart';
import 'pos_print_problem.dart';

String _kdsCutRef(String? base, int i, String name) {
  var s = '${base ?? 'k'}|i$i|${name.trim()}';
  if (s.length <= 64) return s;
  return s.substring(s.length - 64);
}

String _hhmm(DateTime t) {
  final l = t.toLocal();
  final h = l.hour.toString().padLeft(2, '0');
  final m = l.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

void _notifyPrintDedupSkip({String? detail}) {
  NotificationOverlayManager().showWarning(
    title: 'Phiếu này vừa gửi in',
    message: tr(detail ?? 'Máy in đang in phiếu vừa gửi, không gửi thêm lần nữa.'),
    relatedEntityType: kPosPrintNotifyKind,
    duration: const Duration(seconds: 3),
  );
}
/// Khóa chống trùng ([PosPrintDedup.shouldSkip]) ghi ngay lúc gửi; in lỗi (false / ngoại lệ) phải nhả khóa —
/// không thì gọi lại trong 25 giây bị «Bỏ qua lệnh trùng» và trả true như đã in.
Future<bool> _releaseDedupOnFail(
  bool locked,
  Future<bool> Function() send, {
  required String documentType,
  String? referenceId,
  String? referenceNo,
  String? printerId,
}) async {
  var ok = false;
  try {
    ok = await send();
    return ok;
  } finally {
    if (locked && !ok) {
      PosPrintDedup.release(
        documentType: documentType,
        referenceId: referenceId,
        referenceNo: referenceNo,
        printerId: printerId,
      );
    }
  }
}
/// Job cloud chưa xong sau [PosPrintOrchestrator.hangAfterDefault] → phiếu treo.
typedef PosPrintHangCallback = void Function({
  required String jobId,
  required String documentType,
  required String printerId,
  required String printerName,
  String? referenceNo,
});

/// Điều phối in cloud qua Máy in cửa hàng + Print Agent.
/// In LAN/BT cục bộ: dùng [dispatchLocalEscPos] / [dispatchLocalEscPosByRole].
/// Kết luận sau một lần hỏi trạng thái lệnh in đang theo dõi treo.
enum PosHangCheckAction {
  /// Đã in xong (hoặc hết hạn theo dõi mà Agent vẫn giữ lệnh) — bỏ theo dõi.
  done,

  /// Chưa kết luận được — hẹn kiểm tra lại.
  recheck,

  /// Chắc chắn chưa ra giấy — đưa vào «In treo».
  hang,
}

/// Quyết định theo trạng thái lệnh. [status] null = KHÔNG hỏi được máy chủ (mất mạng / lỗi tạm):
/// hẹn kiểm lại tới [pastDeadline], quá hạn vẫn không hỏi được thì coi là treo — trước đây lỗi mạng
/// là bỏ theo dõi vĩnh viễn, phiếu không bao giờ vào «In treo».
PosHangCheckAction decidePosHangCheck({
  required String? status,
  required bool acceptClaimedAsSuccess,
  required bool pastDeadline,
}) {
  if (status == null) {
    return pastDeadline ? PosHangCheckAction.hang : PosHangCheckAction.recheck;
  }
  if (status == 'Completed') return PosHangCheckAction.done;
  if (status == 'Claimed' || status == 'Printing') {
    // Hết hạn theo dõi mà Agent vẫn giữ job: coi như đã in xong để không dựng phiếu chờ gây in trùng.
    if (pastDeadline) {
      return acceptClaimedAsSuccess ? PosHangCheckAction.done : PosHangCheckAction.hang;
    }
    return PosHangCheckAction.recheck;
  }
  // Queued / Failed / Expired / Cancelled / không rõ → chắc chắn chưa ra giấy.
  return PosHangCheckAction.hang;
}

/// Trạng thái lệnh từ kết quả `getPosPrintJob`; null = không hỏi được (lỗi mạng / máy chủ lỗi tạm).
/// Máy chủ trả 404 (lệnh không còn) = chuỗi rỗng → coi như chưa in.
String? posPrintJobStatusOf(Map<String, dynamic>? res) {
  if (res == null) return null;
  if (res['data'] is Map) {
    return (res['data'] as Map)['status']?.toString() ?? '';
  }
  if (res['isSuccess'] == true) return '';
  final code = res['statusCode'];
  if (code is int && code == 404) return '';
  return null;
}

/// Số liên theo vai trò của máy ([printerIdsLower]) nếu có route; không thì thiết lập máy. Giới hạn 1–10.
int posCopiesForPrinter({
  required Iterable<PosPrinterRoute> routes,
  required String documentType,
  required Set<String> printerIdsLower,
  required int settingsCopies,
}) {
  final route = routes
      .where((r) =>
          r.documentType == documentType &&
          printerIdsLower.contains(r.printerId.trim().toLowerCase()))
      .firstOrNull;
  final n = route?.defaultCopies ?? settingsCopies;
  return n.clamp(1, 10).toInt();
}

/// In nhiều máy mà một phần máy lỗi: câu báo nêu rõ TÊN máy lỗi (trước đây vẫn báo thành công, không nói
/// máy nào chưa in). Null khi không có máy lỗi.
String? posPartialPrintFailureMessage({
  required List<String> failedNames,
  required int total,
  /// Lý do máy chủ trả về khi chỉ một máy lỗi (câu đó đã nêu tên máy + cách sửa).
  String? reason,
}) {
  if (failedNames.isEmpty) return null;
  final why = reason?.trim() ?? '';
  if (failedNames.length == 1 && why.isNotEmpty) return why;
  final names = posPrinterShortName(failedNames.join(', '));
  final printed = total - failedNames.length;
  return printed > 0
      ? 'Máy in $names chưa in được, $printed máy in khác đã in. Kiểm tra máy in rồi in lại ở máy in đó.'
      : 'Máy in $names chưa in được. Kiểm tra máy in đã bật, còn giấy rồi in lại.';
}

/// Nội dung lệnh in «SaleOrderJson» gửi trạm in Sunmi. Kèm mã QR đã chọn ở máy bán — trạm in không tự biết
/// công tắc «In mã VietQR» và tài khoản của máy bán (trước đây tạm tính / hóa đơn in qua trạm đều thiếu mã).
Map<String, dynamic> posSaleOrderJobPayload({
  required PosSaleOrder order,
  String? storeName,
  String? storeAddress,
  String? storePhone,
  bool mergeSameItems = true,
  String? documentTitle,
  bool vatIncludedInPrice = false,
  String? vietQrImageUrl,
  bool openCashDrawer = false,
}) =>
    {
      'orderId': order.id,
      'order': order.toPrintAgentJson(),
      'storeName': storeName,
      'storeAddress': storeAddress,
      'storePhone': storePhone,
      'mergeSameItems': mergeSameItems,
      'documentTitle': documentTitle,
      'vatIncludedInPrice': vatIncludedInPrice,
      if ((vietQrImageUrl ?? '').isNotEmpty) 'vietQrImageUrl': vietQrImageUrl,
      if (openCashDrawer) 'openCashDrawer': true,
    };

/// Phiếu chưa in ở máy in [printerId] vì [reason].
typedef PosSlipFailedCallback = void Function(String reason, {String? printerId, String? printerName});

class PosPrintOrchestrator {
  PosPrintOrchestrator._();
  static final PosPrintOrchestrator instance = PosPrintOrchestrator._();

  /// printerId → lần cuối có Print Agent báo đang nhận máy này (heartbeat).
  final Map<String, DateTime> _agentSeenAt = {};

  /// printerId (chữ thường) → câu lỗi máy chủ của lần gửi lệnh in gần nhất (VD «không có máy bán hàng nào
  /// nhận lệnh in») — để câu báo nêu đúng máy + lý do thay vì «Không in được trên máy in đã chọn».
  final Map<String, String> _lastFailReason = {};

  String? _failReasonFor(List<String> printerIds) {
    if (printerIds.length != 1) return null;
    final r = _lastFailReason[printerIds.single.toLowerCase()]?.trim() ?? '';
    return r.isEmpty ? null : r;
  }

  /// Vì sao máy chủ không nhận lệnh in. Mất mạng thì nói mất mạng, không nói «lỗi máy chủ».
  static String _sendFailText(Map<String, dynamic> res) {
    if (PosOfflineService.isConnectionFailure(res)) return printNoNetworkMessage;
    final m = posPlainPrintReason((res['message'] ?? '').toString());
    return m.isEmpty ? printSendFailedMessage : m;
  }

  void _noteSendFail(String printerId, Map<String, dynamic> res) {
    if (_lastFailReason.length > 100) _lastFailReason.clear();
    _lastFailReason[printerId.toLowerCase()] = _sendFailText(res);
  }

  /// Lý do lần gửi phiếu gần nhất tới máy in [printerId] hỏng: máy in trên thiết bị này không kết nối được, hoặc máy
  /// chủ không nhận lệnh. null = không rõ.
  String? sendFailReason(String printerId) => localFailReason(printerId) ?? _failReasonFor([printerId]);
  StreamSubscription<Map<String, dynamic>>? _agentHbSub;

  void _watchAgentHeartbeats() {
    _agentHbSub ??= SignalRService().onPrintAgentHeartbeat.listen((data) {
      if (data['isOnline'] == false) return;
      final ids = data['printerIds'];
      if (ids is! List) return;
      final now = DateTime.now();
      for (final id in ids) {
        _agentSeenAt['$id'.toLowerCase()] = now;
      }
    });
  }

  /// Có Agent nhận máy in này trong 5 phút gần đây (heartbeat thưa 2–4 phút).
  bool _agentSeenRecently(String printerId) {
    _watchAgentHeartbeats();
    final t = _agentSeenAt[printerId.toLowerCase()];
    return t != null && DateTime.now().difference(t) < const Duration(minutes: 5);
  }

  /// Thời gian chờ Agent in trước khi đưa phiếu vào hàng treo (máy gửi).
  static const hangAfterDefault = Duration(seconds: 60);

  /// Job còn Claimed/Printing thì kiểm tra lại sau chừng này thay vì bỏ theo dõi.
  static const hangWatchRecheck = Duration(seconds: 20);

  /// Trần theo dõi — dài hơn mốc server hủy job kẹt (180s) để bắt được Cancelled.
  static const hangWatchMaxWait = Duration(seconds: 240);

  final _api = ApiService();
  final _signalR = SignalRService();
  final _pendingJobs = <String, Completer<_JobOutcome>>{};
  /// True = server-side Cancelled (operator cancel / idempotency dedup / replaced).
  /// Distinguishes Cancelled from Failed so caller can suppress re-queue.
  final _cancelledJobs = <String>{};
  /// Policy chờ Completed (false = không coi Claimed/Printing là thành công).
  final _acceptClaimedByJob = <String, bool>{};
  /// showFeedback khi SignalR cập nhật status (tránh báo đỏ phiếu bếp fire-and-forget).
  final _showFeedbackByJob = <String, bool>{};
  final _jobMeta = <String, _JobFeedbackMeta>{};
  final _feedbackSent = <String>{};
  final _hangTimers = <String, Timer>{};
  /// Callback phiếu treo theo job — giữ khi fire-and-forget để Failed/Expired vẫn treo.
  final _hangCallbacks = <String, _HangWatch>{};

  List<PosStorePrinter> _printers = [];
  List<PosPrinterRoute> _routes = [];
  DateTime? _cacheAt;
  StreamSubscription<Map<String, dynamic>>? _statusSub;
  bool _listening = false;

  static const _cacheTtl = Duration(seconds: 60);
  static const _jobTimeout = Duration(seconds: 120);

  StreamSubscription<bool>? _connSub;

  StreamSubscription<Map<String, dynamic>>? _settingsSub;

  Future<void> ensureListening() async {
    if (_listening && _statusSub != null) return;
    _listening = true;
    // Web: tìm Agent Windows trên chính máy này ngay lúc mở POS. Chỉ gọi 127.0.0.1 khi cửa hàng có
    // Agent bật in thẳng, nên trình duyệt chỉ hỏi quyền mạng cục bộ ở máy quầy có Agent.
    PosLocalAgentBridge.instance.warmUp(_api);
    _statusSub = _signalR.onPrintJobStatusChanged.listen(_onJobStatus);
    _settingsSub?.cancel();
    _settingsSub = _signalR.onPosFloorChanged.listen(_onFloorChanged);
    _connSub?.cancel();
    _connSub = _signalR.onConnectionStateChanged.listen((connected) {
      if (connected) {
        debugPrint('📡 Print orchestrator: SignalR reconnected — re-arming status subscription');
        _statusSub?.cancel();
        _statusSub = _signalR.onPrintJobStatusChanged.listen(_onJobStatus);
        _settingsSub?.cancel();
        _settingsSub = _signalR.onPosFloorChanged.listen(_onFloorChanged);
        PosPrintAgentService.instance.nudgeClaim();
      }
    });
  }

  /// Máy chủ báo đổi máy in / vai trò / gán món / mẫu in («settingsChanged») → tải lại cấu hình in ngay.
  /// Bản cũ giữ tới khi tải xong (mất mạng vẫn in theo bản cũ). Trước đây máy khác phải chờ hết hạn đệm
  /// (1–5 phút) — phiếu vẫn in ra máy đã xóa / đã đổi.
  void _onFloorChanged(Map<String, dynamic> e) {
    final reason = (e['reason'] ?? e['Reason'] ?? '').toString().toLowerCase();
    if (reason != 'settingschanged') return;
    PosPrintConfigSession.instance.expireRemote();
    if (_cacheAt == null && _printers.isEmpty) return; // máy này chưa dùng in — không cần tải.
    _cacheAt = null;
    unawaited(refreshConfig(force: true));
  }

  void dispose() {
    _statusSub?.cancel();
    _settingsSub?.cancel();
    _settingsSub = null;
    _connSub?.cancel();
    _listening = false;
    for (final t in _hangTimers.values) {
      t.cancel();
    }
    _hangTimers.clear();
    _hangCallbacks.clear();
    for (final c in _pendingJobs.values) {
      if (!c.isCompleted) {
        c.complete(const _JobOutcome(false, 'Đã hủy'));
      }
    }
    _pendingJobs.clear();
    _acceptClaimedByJob.clear();
    _showFeedbackByJob.clear();
    _jobMeta.clear();
    _feedbackSent.clear();
  }

  void _cancelHangWatch(String jobId, {bool clearCallback = true}) {
    _hangTimers.remove(jobId)?.cancel();
    if (clearCallback) _hangCallbacks.remove(jobId);
  }

  /// Số lệnh đã giao cho thiết bị khác in mà không đứng chờ giấy ra. So trước và sau khi in lại để biết phiếu đã in xong
  /// hay mới gửi đi.
  int handedOff = 0;

  void _armHangWatch({
    required String jobId,
    required String documentType,
    required PosStorePrinter printer,
    String? referenceNo,
    bool acceptClaimedAsSuccess = true,
    Duration hangAfter = hangAfterDefault,
    PosPrintHangCallback? onHang,
  }) {
    // Trước đây thiếu onHang là bỏ theo dõi luôn: tem ly, phiếu kho, tạm tính,
    // in lại từ danh sách… gửi lên cloud xong coi như xong. Agent chết là mất
    // giấy mà không ai biết. Giờ vẫn theo dõi, chỉ khác cách xử lý khi treo.
    _cancelHangWatch(jobId);
    // In thẳng qua Agent cùng máy đã xong — không thể treo.
    if (PosLocalAgentBridge.instance.isLocalDone(jobId)) return;
    handedOff++;
    _hangCallbacks[jobId] = _HangWatch(
      documentType: documentType,
      printerId: printer.id,
      printerName: printer.name,
      referenceNo: referenceNo,
      onHang: onHang,
    );
    // Không ai nhận: vào «In treo» ngay, trong lúc nơi gọi còn đang gom kết quả để báo một câu. Trước đây 12 giây sau
    // mới treo, thu ngân thấy hai thông báo rời nhau cho cùng một phiếu. Nơi gọi không giữ phiếu thì
    // [_noteNoReceiver] đã báo rồi, không báo lại lần hai.
    if (_noReceiverJobs.containsKey(jobId)) {
      if (onHang == null) {
        _hangCallbacks.remove(jobId);
      } else {
        _invokeHangCallback(jobId);
      }
      return;
    }
    _armHangTimer(
      jobId: jobId,
      hangAfter: hangAfter,
      acceptClaimedAsSuccess: acceptClaimedAsSuccess,
      deadline: DateTime.now().add(hangWatchMaxWait),
    );
  }

  /// Agent nhận job rồi treo là trường hợp mất phiếu tệ nhất: server dọn bằng
  /// Cancelled sau ~3 phút, còn máy gửi thì đã bỏ theo dõi từ giây thứ 60 vì
  /// thấy trạng thái Claimed. Thu ngân không thấy lỗi, không có phiếu chờ, và
  /// hóa đơn/phiếu bếp biến mất. Vì vậy vẫn còn Claimed/Printing thì hẹn lại
  /// giờ kiểm tra thay vì bỏ, và Cancelled cũng tính là treo để in lại được.
  void _armHangTimer({
    required String jobId,
    required Duration hangAfter,
    required bool acceptClaimedAsSuccess,
    required DateTime deadline,
  }) {
    _hangTimers[jobId] = Timer(hangAfter, () {
      _hangTimers.remove(jobId);
      unawaited(() async {
        String? status, reason;
        try {
          final res = await _api.getPosPrintJob(jobId);
          status = posPrintJobStatusOf(res);
          if (res['data'] is Map) reason = (res['data'] as Map)['errorMessage']?.toString();
        } catch (_) {
          status = null;
        }
        if (!_hangCallbacks.containsKey(jobId)) return;
        switch (decidePosHangCheck(
          status: status,
          acceptClaimedAsSuccess: acceptClaimedAsSuccess,
          pastDeadline: DateTime.now().isAfter(deadline),
        )) {
          case PosHangCheckAction.done:
            _hangCallbacks.remove(jobId);
          case PosHangCheckAction.hang:
            _noteJobFail(jobId, reason);
            _invokeHangCallback(jobId);
          case PosHangCheckAction.recheck:
            if (status == null) {
              debugPrint('Hang watch $jobId: không hỏi được máy chủ — kiểm lại sau');
            }
            _armHangTimer(
              jobId: jobId,
              hangAfter: hangWatchRecheck,
              acceptClaimedAsSuccess: acceptClaimedAsSuccess,
              deadline: deadline,
            );
        }
      }());
    });
  }

  /// «In lại» một lệnh treo: XẾP LẠI đúng lệnh cũ trên máy chủ (đổi máy nếu [printerId]) thay vì gửi lệnh mới.
  /// Gửi lệnh mới mà lệnh cũ vẫn chờ → hàng đợi cửa hàng thêm 1 lệnh treo và Agent sống lại in cả hai (trùng phiếu).
  /// true = đã xếp lại; tiếp tục theo dõi — treo nữa thì gọi [onHang] với cùng [jobId] (phiếu chờ cũ quay lại,
  /// không sinh phiếu mới). false = máy chủ không xếp lại được (lệnh đã dọn / đang in / máy in bị xóa…) → [error].
  /// noReceiver = đã xếp lại nhưng thiết bị cắm máy in vẫn tắt: không canh treo, nơi gọi giữ nguyên phiếu treo (thiết
  /// bị mở lại trong 5 phút thì phiếu tự in rồi tự gỡ).
  Future<({bool ok, String? error, String? status, bool noReceiver})> requeueServerJob({
    required String jobId,
    required String documentType,
    String? printerId,
    String? referenceNo,
    PosPrintHangCallback? onHang,
  }) async {
    final res = await _api.retryPosPrintJob(jobId, printerId: printerId);
    if (res['isSuccess'] != true) {
      return (ok: false, error: res['message']?.toString(), status: null, noReceiver: false);
    }
    final data = res['data'] is Map ? Map<String, dynamic>.from(res['data'] as Map) : const <String, dynamic>{};
    final pid = (data['printerId'] ?? printerId ?? '').toString();
    _noReceiverJobs.remove(jobId);
    _jobFailReasons.remove(jobId);
    // Tải lại hẳn: bản đang giữ cũ tới 1 phút, thiết bị vừa mở lại sẽ bị coi là còn tắt.
    await refreshConfig(force: true);
    final printer = _printers.where((p) => p.id.toLowerCase() == pid.toLowerCase()).firstOrNull;
    if (printer != null && !await hasReceiver(printer)) {
      _noReceiverJobs[jobId] = posPrinterOffMessage(posPrinterShortName(printer.name), lan: printer.isLan);
      return (ok: true, error: null, status: data['status']?.toString(), noReceiver: true);
    }
    if (printer != null) {
      _armHangWatch(
        jobId: jobId,
        documentType: documentType,
        printer: printer,
        referenceNo: referenceNo,
        acceptClaimedAsSuccess: false,
        onHang: onHang,
      );
    }
    // Agent chính máy này (nếu có) nhận ngay, không chờ vòng quét.
    PosPrintAgentService.instance.nudgeClaim();
    return (ok: true, error: null, status: data['status']?.toString(), noReceiver: false);
  }

  void _invokeHangCallback(String jobId) {
    final watch = _hangCallbacks.remove(jobId);
    if (watch == null) return;
    final onHang = watch.onHang;
    if (onHang == null) {
      _notifyHangWithoutQueue(watch);
      return;
    }
    onHang(
      jobId: jobId,
      documentType: watch.documentType,
      printerId: watch.printerId,
      printerName: watch.printerName,
      referenceNo: watch.referenceNo,
    );
  }

  /// Caller không có hàng chờ riêng: ít nhất phải nói cho thu ngân biết tờ giấy
  /// đó chưa ra, kèm tên máy in để còn kiểm tra hoặc in lại.
  void _notifyHangWithoutQueue(_HangWatch watch) {
    NotificationOverlayManager().showError(
      title: _notPrintedTitle(watch.documentType, watch.referenceNo),
      message: tr('Máy in ${posPrinterShortName(watch.printerName)} chưa in phiếu này. Kiểm tra giấy, nắp máy in rồi in lại.'),
      relatedEntityType: kPosPrintNotifyKind,
    );
  }

  /// «Hóa đơn chưa in · HD0123». Mã tham chiếu của phiếu bếp, tem, bản in thử là khóa chống trùng nội bộ
  /// («ksend|HD0123|…»), không đưa lên màn hình.
  static String _notPrintedTitle(String documentType, String? referenceNo) {
    final title = tr(switch (documentType) {
      'SaleInvoice' => 'Hóa đơn chưa in',
      'SaleReturn' => 'Phiếu trả hàng chưa in',
      'KitchenSlip' => 'Phiếu bếp chưa in',
      'KitchenVoid' => 'Phiếu hủy bếp chưa in',
      'KitchenLabel' => 'Tem ly chưa in',
      'BarcodeLabel' => 'Tem mã vạch chưa in',
      'StockIssue' => 'Phiếu kho chưa in',
      _ => 'Phiếu chưa in',
    });
    final ref = (referenceNo ?? '').trim();
    final plain = RegExp(r'^[A-Za-z]{1,6}-?\d[\w-]*$').hasMatch(ref) && !ref.startsWith('TEST-') && !ref.startsWith('TPL-');
    return plain ? '$title · $ref' : title;
  }

  void _finishJob(String jobId, _JobOutcome outcome, {bool showFeedback = true}) {
    _hangTimers.remove(jobId)?.cancel();
    // Thành công / Cancelled: bỏ treo. Failed/Expired: gọi onHang (fire-and-forget
    // trước đây cancel hang → mất phiếu treo dù job đã Failed).
    if (outcome.ok || outcome.isCancelled) {
      _hangCallbacks.remove(jobId);
    } else {
      _noteJobFail(jobId, outcome.error);
      _invokeHangCallback(jobId);
    }
    final completer = _pendingJobs[jobId];
    if (completer != null && !completer.isCompleted) {
      completer.complete(outcome);
    }
    _pendingJobs.remove(jobId);
    _acceptClaimedByJob.remove(jobId);
    _showFeedbackByJob.remove(jobId);
    final queueExpired = _isQueueExpiredError(outcome.error);
    if (_feedbackSent.contains(jobId) || (_noReceiverTold.remove(jobId) && !outcome.ok)) {
      _jobMeta.remove(jobId);
      return;
    }
    if (!showFeedback && !queueExpired) {
      _jobMeta.remove(jobId);
      return;
    }
    // Máy mở cả ngày không khởi động lại: giữ gọn (chỉ cần chặn báo trùng của lệnh vừa xong).
    if (_feedbackSent.length > 300) _feedbackSent.clear();
    _feedbackSent.add(jobId);
    _jobMeta.remove(jobId);

    if (outcome.ok) {
      final name = outcome.printerName?.trim() ?? '';
      NotificationOverlayManager().showSuccess(
        title: 'Đã in xong',
        message: name,
        relatedEntityType: kPosPrintNotifyKind,
      );
      return;
    }
    if (outcome.isCancelled && !queueExpired) {
      return;
    }
    NotificationOverlayManager().showError(
      title: queueExpired ? 'Phiếu chưa in' : 'Chưa in được',
      message: (outcome.error ?? '').isEmpty
          ? 'Kiểm tra máy in đã bật, còn giấy rồi in lại.'
          : posPlainPrintReason(outcome.error!),
      relatedEntityType: kPosPrintNotifyKind,
    );
  }

  /// Máy chủ hủy lệnh vì quá 5 phút không thiết bị nào nhận.
  static const _queueExpiredMessage =
      'Thiết bị cắm máy in tắt hoặc mất mạng quá 5 phút nên phiếu chưa in. Mở lại thiết bị đó rồi in lại.';

  static bool _isQueueExpiredError(String? error) {
    final e = (error ?? '').toLowerCase();
    return error == _queueExpiredMessage ||
        e.contains('quá hạn hàng đợi') ||
        e.contains('stale_queued') ||
        e.contains('offline quá 5') ||
        e.contains('stuck_no_requeue') ||
        e.contains('max_attempts');
  }

  void _onJobStatus(Map<String, dynamic> data) {
    final jobId = data['jobId']?.toString() ?? data['id']?.toString() ?? '';
    if (jobId.isEmpty) return;
    if (!_pendingJobs.containsKey(jobId)) return;

    final status = data['status']?.toString() ?? '';
    final printerName = data['printerName']?.toString() ?? '';
    final error = data['errorMessage']?.toString();
    final errorCode = data['errorCode']?.toString();
    final acceptClaimed = _acceptClaimedByJob[jobId] ?? true;
    final showFeedback = _showFeedbackByJob[jobId] ?? true;

    // Agent nhả job (Queued lại) — tiếp tục chờ, không báo thất bại.
    if (status == 'Queued') return;

    if (status == 'Completed' ||
        (acceptClaimed && (status == 'Claimed' || status == 'Printing'))) {
      // Claimed/Printing chỉ OK khi caller cho phép (hóa đơn thường).
      // Phiếu bếp: bắt Completed — tránh báo thành công rồi Agent fail → sót bếp.
      _finishJob(
        jobId,
        _JobOutcome(true, null, printerName: printerName),
        showFeedback: showFeedback,
      );
    } else if (status == 'Cancelled') {
      // Cancelled = server-side cancel (operator / idempotency / replaced).
      // Không đưa vào pending queue — không báo thất bại giả.
      // Trừ hủy vì Agent treo / hết hạn hàng đợi: giấy KHÔNG ra mà im lặng thì
      // bếp mất món. Coi như thất bại để thu ngân thấy phiếu chờ và in lại.
      if (_isNothingPrintedCancel(errorCode) || isMaybePrintedCode(errorCode)) {
        // Vẫn vào hàng chờ để in lại; «có thể đã in» thì nói rõ (bấm In lại sẽ hỏi trước).
        _finishJob(
          jobId,
          _JobOutcome(
            false,
            isMaybePrintedCode(errorCode) ? maybePrintedMessage : _queueExpiredMessage,
            printerName: printerName,
          ),
          showFeedback: true,
        );
        return;
      }
      _cancelledJobs.add(jobId);
      _finishJob(
        jobId,
        _JobOutcome(false, error ?? 'Lệnh in đã bị hủy phía máy chủ',
            printerName: printerName, isCancelled: true),
        showFeedback: showFeedback,
      );
    } else if (status == 'Failed' || status == 'Expired') {
      _finishJob(
        jobId,
        _JobOutcome(false, error ?? 'In thất bại', printerName: printerName),
        showFeedback: showFeedback,
      );
    }
  }

  /// Hủy do server dọn hàng đợi — chắc chắn chưa có giấy nào ra (chưa ai nhận / Agent chưa bắt đầu in).
  static bool _isNothingPrintedCancel(String? errorCode) {
    final code = (errorCode ?? '').toUpperCase();
    return code == 'STALE_QUEUED' || code == 'STUCK_CLAIMED';
  }

  /// Lệnh bị hủy / lỗi khi Agent ĐANG in rồi mất liên lạc → có thể đã ra giấy. Trước đây coi là «chưa in»
  /// → thu ngân in lại → bếp nhận 2 phiếu, làm món 2 lần. STUCK_NO_REQUEUE: mã cũ (server chưa tách).
  static bool isMaybePrintedCode(String? errorCode) {
    final code = (errorCode ?? '').toUpperCase();
    return code == 'STUCK_PRINTING' ||
        code == 'STUCK_NO_REQUEUE' ||
        code == 'MAX_ATTEMPTS' ||
        code == 'PRINT_TIMEOUT';
  }

  /// True if the job was cancelled server-side (operator / idempotency / replaced).
  bool isServerCancelled(String jobId) => _cancelledJobs.contains(jobId);

  /// Remove a jobId from the cancelled set (used when re-dispatching a new job).
  void clearServerCancelled(String jobId) => _cancelledJobs.remove(jobId);

  bool _localResyncRunning = false;
  Set<String> _storePrinterIds = const {};
  final _localResyncTried = <String>{};

  /// Máy nội bộ có mã máy cửa hàng không còn trong danh sách cửa hàng đang đăng nhập (máy đăng
  /// nhập cửa hàng khác, bản ghi server bị xóa, chưa từng đồng bộ) → đăng ký lại cho cửa hàng này.
  /// Trước: máy vẫn in (phần cứng gắn trên thiết bị) nhưng không có trong danh sách cửa hàng —
  /// không gán món được, gán trên thiết bị trỏ mã cũ nên bị bỏ qua lúc in.
  Future<void> _resyncStaleLocalPrinters() async {
    if (kIsWeb || _localResyncRunning) return;
    _localResyncRunning = true;
    try {
      // Gồm cả máy đã tắt trên cửa hàng — không bật lại máy người dùng tắt.
      final known = _storePrinterIds;
      var changed = false;
      for (final p in await PosLocalPrintersStore.instance.loadAll()) {
        final id = (p.storePrinterId ?? '').trim().toLowerCase();
        if (!p.enabled || (id.isNotEmpty && known.contains(id))) continue;
        // Mỗi máy / mã thử 1 lần mỗi phiên (thiếu quyền Sửa máy in → không lặp lại).
        if (!_localResyncTried.add('${p.id}|$id')) continue;
        final synced = await PosLocalPrintersStore.instance.syncOne(p);
        final next = (synced?.storePrinterId ?? '').trim().toLowerCase();
        if (next.isNotEmpty && next != id) changed = true;
      }
      if (changed) _cacheAt = null;
    } catch (e) {
      debugPrint('PosPrintOrchestrator: đồng bộ lại máy nội bộ lỗi — $e');
    } finally {
      _localResyncRunning = false;
    }
  }

  Future<void> invalidateCache() async {
    _cacheAt = null;
    _printers = [];
    _routes = [];
  }

  Future<bool> refreshConfig({bool force = false}) async {
    if (!force &&
        _cacheAt != null &&
        DateTime.now().difference(_cacheAt!) < _cacheTtl &&
        _printers.isNotEmpty) {
      return true;
    }
    try {
      final printersRes = await _api.getPosStorePrinters();
      if (printersRes['isSuccess'] != true) return false;
      final routesRes = await _api.getPosPrinterRoutes();
      final all = (printersRes['data'] as List? ?? [])
          .map((e) => PosStorePrinter.fromJson(e as Map<String, dynamic>))
          .toList();
      _storePrinterIds = {for (final p in all) p.id.toLowerCase()};
      _printers = all.where((p) => p.isActive).toList();
      _routes = (routesRes['data'] as List? ?? [])
          .map((e) => PosPrinterRoute.fromJson(e as Map<String, dynamic>))
          .toList();
      _cacheAt = DateTime.now();
      unawaited(_resyncStaleLocalPrinters());
      return _printers.isNotEmpty;
    } catch (e) {
      debugPrint('PosPrintOrchestrator.refreshConfig: $e');
      return false;
    }
  }

  List<PosStorePrinter> get printers => List.unmodifiable(_printers);

  /// Mọi máy của cửa hàng lần tải gần nhất, gồm máy đang tắt ([printers] chỉ có máy đang bật).
  Set<String> get storePrinterIds => _storePrinterIds;

  /// Lúc tải danh sách máy in thành công gần nhất.
  DateTime? get configFetchedAt => _cacheAt;

  List<PosPrinterRoute> get routes => List.unmodifiable(_routes);

  /// Đánh dấu outbound chỉ khi máy này KHÔNG phải Agent của [printerId].
  /// A6 vừa gửi vừa Agent: mark → OUTBOUND_SKIP → không ra giấy.
  Future<void> _registerCloudJobForAgent({
    required String jobId,
    required String printerId,
  }) async {
    if (jobId.isEmpty) return;
    final selfAgent =
        !kIsWeb && await PosPrintRole.isAgentForPrinter(printerId);
    if (!selfAgent) {
      PosPrintSessionRegistry.markOutbound(jobId);
    }
    PosPrintAgentService.instance.nudgeClaim();
  }

  /// Đổi máy device-local → bản cloud/Agent cùng cổng (USB/LAN/BT/Sunmi).
  /// Job gửi ID nội bộ sẽ không được Agent claim.
  /// Lệnh cloud tới [printer] do Agent CHÍNH MÁY NÀY nhận → Agent bỏ qua lệnh do mình gửi
  /// (OUTBOUND_SKIP) → phiếu treo tới khi server báo lỗi (~2 phút). In local lỗi thì báo lỗi ngay.
  bool isServedBySelfAgent(PosStorePrinter printer) {
    final agent = PosPrintAgentService.instance;
    if (!agent.isRunning || !agent.isRegistered) return false;
    final ids = agent.registeredPrinterIds.map((e) => e.toLowerCase()).toSet();
    if (ids.isEmpty) return false;
    final twin = preferCloudAgentPrinter(printer);
    return ids.contains(printer.id.toLowerCase()) ||
        ids.contains(twin.id.toLowerCase());
  }

  PosStorePrinter preferCloudAgentPrinter(PosStorePrinter printer) {
    if (!printer.isDeviceLocal) return printer;
    // «In hộ máy khác»: bản cloud ghi rõ nguồn — không đoán theo cổng / tên.
    final wantId = printer.id.toLowerCase();
    final linked = _printers
        .where((p) =>
            !p.isDeviceLocal &&
            p.isActive &&
            (p.sharedFromPrinterId ?? '').toLowerCase() == wantId)
        .firstOrNull;
    if (linked != null) return linked;
    // Máy tích hợp (Sunmi) / máy tem chỉ ghép tên khi cùng thiết bị chủ — 2 quầy cùng tên
    // «Máy in Sunmi» từng làm phiếu của máy B in ra ở máy A.
    final owner = (printer.ownerDeviceId ?? '').trim().toLowerCase();
    bool sameOwner(PosStorePrinter p, {bool allowUnowned = false}) {
      final o = (p.ownerDeviceId ?? '').trim().toLowerCase();
      if (o.isEmpty) return allowUnowned;
      return owner.isNotEmpty && o == owner;
    }
    final cloud = _printers
        .where((p) =>
            !p.isDeviceLocal &&
            p.isActive &&
            p.connectionType.toLowerCase() ==
                printer.connectionType.toLowerCase())
        .toList();
    PosStorePrinter? twin;
    if (printer.isUsb) {
      final usb = _normPort(printer.usbDeviceName);
      if (usb.isNotEmpty) {
        final hits = cloud.where((p) {
          final o = _normPort(p.usbDeviceName);
          return o.isNotEmpty && o == usb;
        }).toList();
        if (hits.length == 1) twin = hits.first;
      }
    } else if (printer.isLan) {
      final host = (printer.lanHost ?? '').trim().toLowerCase();
      if (host.isNotEmpty) {
        int port(int v) => v <= 0 ? 9100 : v;
        final hits = cloud
            .where((p) =>
                (p.lanHost ?? '').trim().toLowerCase() == host &&
                port(p.lanPort) == port(printer.lanPort))
            .toList();
        if (hits.length == 1) twin = hits.first;
      }
    } else if (printer.isBluetooth) {
      final bt = (printer.bluetoothAddress ?? '').trim().toLowerCase();
      if (bt.isNotEmpty) {
        final hits = cloud
            .where((p) =>
                (p.bluetoothAddress ?? '').trim().toLowerCase() == bt)
            .toList();
        if (hits.length == 1) twin = hits.first;
      }
    } else if (printer.isSunmi) {
      final want = _stripLocalName(printer.name);
      // Bản cloud Sunmi tạo trước khi có OwnerDeviceId (chủ rỗng) vẫn ghép khi trùng tên — không thì
      // máy chủ giao lệnh cho chính Agent của máy này (bỏ qua vì tự gửi) và phiếu treo ~2 phút.
      final sunmiCloud = cloud
          .where((p) => p.isSunmi && sameOwner(p, allowUnowned: true))
          .toList();
      final named = sunmiCloud
          .where((p) => _stripLocalName(p.name) == want)
          .toList();
      if (named.length == 1) {
        twin = named.first;
      } else if (named.isEmpty &&
          sunmiCloud.length == 1 &&
          sameOwner(sunmiCloud.first)) {
        twin = sunmiCloud.first;
      }
    }
    // Tem: cửa hàng còn Zywell cloud → cloud.length>1, vẫn map đúng 1 máy tem Agent.
    if (twin == null && printer.isLabelPrinter) {
      final want = _stripLocalName(printer.name);
      final labelCloud = _printers
          .where((p) =>
              !p.isDeviceLocal &&
              p.isActive &&
              p.isLabelPrinter &&
              sameOwner(p, allowUnowned: true))
          .toList();
      final named = labelCloud
          .where((p) => _stripLocalName(p.name) == want)
          .toList();
      if (named.length == 1) {
        twin = named.first;
      } else if (named.isEmpty &&
          labelCloud.length == 1 &&
          sameOwner(labelCloud.first)) {
        // Không trùng tên: chỉ nhận khi máy tem cloud ghi đúng thiết bị này là chủ.
        twin = labelCloud.first;
      }
    }
    // Cùng tên chỉ khi đúng 1 máy cloud cùng loại — 2 «Bếp» không đoán twin.
    if (twin == null && cloud.length == 1 && !printer.isSunmi) {
      if (_stripLocalName(cloud.first.name) == _stripLocalName(printer.name)) {
        twin = cloud.first;
      }
    }
    if (twin != null) {
      debugPrint(
        'Print remap device-local ${printer.id} → cloud ${twin.id} (${twin.name})',
      );
      return twin;
    }
    return printer;
  }

  PosStorePrinter? printerById(String? id) {
    final p = printerByIdExact(id);
    return p == null ? null : preferCloudAgentPrinter(p);
  }

  /// Đúng bản ghi cửa hàng — không remap local → twin Agent (in lại / gán SP).
  /// Id là máy của chi nhánh khác (không có trong danh sách) → máy cùng mã ở chi nhánh này (aliasPrinterIds).
  PosStorePrinter? printerByIdExact(String? id) =>
      findPrinterByIdOrAlias(_printers, id);

  /// Id máy in thật cho món gán [id] (đổi máy chi nhánh khác → máy cùng mã ở chi nhánh này).
  String? resolveAliasPrinterId(String? id) => resolvePrinterAliasId(_printers, id);

  static String _normPort(String? raw) {
    var t = (raw ?? '').trim();
    final pipe = t.indexOf('|');
    if (pipe > 0) t = t.substring(0, pipe);
    return t.toLowerCase();
  }

  static String _stripLocalName(String name) {
    var n = name.trim();
    if (n.toLowerCase().startsWith('[nội bộ]')) {
      n = n.substring('[nội bộ]'.length).trim();
    }
    return n.toLowerCase();
  }

  PosStorePrinter? resolvePrinter(String documentType) {
    final list = resolvePrinters(documentType);
    return list.isEmpty ? null : list.first;
  }

  /// Máy in nhận chứng từ khi bấm in TRÊN MÁY NÀY (báo cáo in cho người đang đứng máy): máy cài ở đây và máy in dùng
  /// chung. Máy in nội bộ của máy bán hàng khác chỉ dùng khi máy này không cài máy in nào.
  /// Khách báo 24/12: T2 in tổng kết xong còn gửi thêm 6 phiếu sang máy khác, chờ lâu rồi báo «Chứng từ chưa in».
  Future<List<PosStorePrinter>> resolvePrintersForThisDevice(String documentType) async {
    final all = resolvePrinters(documentType);
    if (kIsWeb || all.isEmpty) return all;
    final mine = resolvePrinters(documentType,
        ownDeviceOnly: await PosPrintDeviceScope.myDeviceId());
    if (mine.isNotEmpty) return mine;
    // Mã máy đổi (cài lại app) nhưng máy in vẫn cài ở đây.
    final installed = [
      for (final p in all)
        if (await PosPrintDeviceScope.isInstalledHere(p.id)) p,
    ];
    if (installed.isNotEmpty) return installed;
    return (await PosThermalPrinterSettings.load()).enabled ? const [] : all;
  }

  /// Tất cả máy in gán cho loại chứng từ (in đa máy).
  /// Không fallback máy mặc định / máy duy nhất — tránh hóa đơn nhận báo bếp.
  /// [ownDeviceOnly] (mã máy đang in): bỏ máy NỘI BỘ của máy bán hàng khác — xem [resolveCloudPrinters].
  List<PosStorePrinter> resolvePrinters(String documentType, {String? ownDeviceOnly}) {
    if (_printers.isEmpty) return const [];

    final routed = _routes
        .where((r) => r.documentType == documentType)
        .map((r) => _printers.where((p) => p.id == r.printerId).firstOrNull)
        .whereType<PosStorePrinter>()
        .toList();
    final raw = routed.isNotEmpty
        ? routed
        : _printers
            .where((p) => p.documentTypes.contains(documentType))
            .toList();
    // Vai trò «Hóa đơn» đặt cho máy in nội bộ của máy bán hàng KHÁC chỉ dành cho máy kia. Trước đây
    // đổi sang bản cloud rồi mới lọc «nội bộ» nên lọt qua: tạm tính ở T1 ra cả máy USB của D2 (bếp).
    // Máy chia sẻ «In hộ máy khác» là bản cloud tự có vai trò — vẫn giữ.
    final mine = ownDeviceOnly?.trim().toLowerCase();
    final scoped = mine == null
        ? raw
        : raw
            .where((p) =>
                !p.isDeviceLocal ||
                (mine.isNotEmpty &&
                    (p.ownerDeviceId ?? '').trim().toLowerCase() == mine))
            .toList();
    final remapped = [for (final p in scoped) preferCloudAgentPrinter(p)];
    final unique = _dedupePrintersById(remapped);
    unique.sort((a, b) {
      final al = a.isDeviceLocal ? 1 : 0;
      final bl = b.isDeviceLocal ? 1 : 0;
      return al.compareTo(bl);
    });
    // Hóa đơn / tạm tính: in mọi máy đã cài vai trò (2 máy Hóa đơn → 2 bill, đúng cài đặt).
    return unique;
  }

  /// Máy hóa đơn/bếp Agent (đã chia sẻ) — không gồm bản [isDeviceLocal] của máy khác.
  /// [ownDeviceOnly]: máy đang in đã có máy hóa đơn riêng → không gửi sang máy nội bộ của máy khác.
  List<PosStorePrinter> resolveCloudPrinters(String documentType, {String? ownDeviceOnly}) =>
      resolvePrinters(documentType, ownDeviceOnly: ownDeviceOnly)
          .where((p) => !p.isDeviceLocal)
          .toList();

  List<PosStorePrinter> _dedupePrintersById(List<PosStorePrinter> list) {
    final seen = <String>{};
    final out = <PosStorePrinter>[];
    for (final p in list) {
      final id = p.id.trim().toLowerCase();
      if (id.isEmpty || !seen.add(id)) continue;
      out.add(p);
    }
    return out;
  }

  /// In lại / in thử: 1 máy / cổng vật lý — ẩn nội bộ máy khác và clone Cloud+Nội bộ.
  static List<PosStorePrinter> uniquePrintersForPicker(
    List<PosStorePrinter> raw, {
    String? deviceId,
  }) {
    final mine = (deviceId ?? '').trim();
    final eligible = <PosStorePrinter>[];
    for (final p in raw) {
      if (!p.isActive || p.id.isEmpty) continue;
      if (p.isDeviceLocal) {
        final owner = (p.ownerDeviceId ?? '').trim();
        if (owner.isEmpty || mine.isEmpty || owner != mine) continue;
      }
      eligible.add(p);
    }

    PosStorePrinter better(PosStorePrinter a, PosStorePrinter b) {
      int score(PosStorePrinter p) {
        var s = 0;
        if (!p.isDeviceLocal) s += 8;
        if (p.isOnline) s += 4;
        if (p.isDefault) s += 2;
        if (p.documentTypes.isNotEmpty) s += 1;
        return s;
      }

      return score(b) > score(a) ? b : a;
    }

    final byKey = <String, PosStorePrinter>{};
    final unmatched = <PosStorePrinter>[];
    for (final p in eligible) {
      // Máy tem và máy nhiệt cùng địa chỉ là hai máy khác nhau — không gộp (gộp xong bảng chọn
      // hóa đơn lọc bỏ máy tem là mất luôn máy nhiệt).
      final phys = _physicalPickerKey(p);
      final key = phys == null ? _namePickerKey(p) : '${p.isLabelPrinter ? 'label' : 'receipt'}:$phys';
      if (key.isEmpty) {
        unmatched.add(p);
        continue;
      }
      final prev = byKey[key];
      byKey[key] = prev == null ? p : better(prev, p);
    }

    var list = [...byKey.values, ...unmatched];
    // Bỏ bản nội bộ LAN chỉ khi nó là bản sao của một máy cửa hàng (ghi nguồn / cùng tên). Trước đây có bất kỳ
    // máy LAN cửa hàng nào là ẩn MỌI máy LAN nội bộ — máy hóa đơn LAN riêng của máy bán hàng biến mất khỏi
    // bảng «Máy khác» dù hộp chọn ghi «bếp hoặc hóa đơn».
    final cloudLan = list.where((p) => !p.isDeviceLocal && p.isLan).toList();
    if (cloudLan.isNotEmpty) {
      bool isCloneOfStore(PosStorePrinter p) {
        final id = p.id.toLowerCase();
        final nameKey = _namePickerKey(p);
        return cloudLan.any((q) =>
            (q.sharedFromPrinterId ?? '').toLowerCase() == id ||
            (nameKey.isNotEmpty && _namePickerKey(q) == nameKey));
      }

      list = list.where((p) => !(p.isDeviceLocal && p.isLan && isCloneOfStore(p))).toList();
    }

    final seen = <String>{};
    final out = <PosStorePrinter>[];
    for (final p in list) {
      if (!seen.add(p.id.toLowerCase())) continue;
      out.add(p);
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  static String? _physicalPickerKey(PosStorePrinter p) {
    if (p.isUsb) {
      final usb = _normPort(p.usbDeviceName);
      return usb.isEmpty ? null : 'usb:$usb';
    }
    if (p.isLan) {
      final host = (p.lanHost ?? '').trim().toLowerCase();
      return host.isEmpty ? null : 'lan:$host:${p.lanPort}';
    }
    if (p.isBluetooth) {
      final bt = (p.bluetoothAddress ?? '').trim().toLowerCase();
      return bt.isEmpty ? null : 'bt:$bt';
    }
    if (p.isSunmi) return 'sunmi';
    return null;
  }

  static String _namePickerKey(PosStorePrinter p) {
    final tokens = _stripLocalName(p.name)
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty && t != 'in' && t != 'may')
        .toList()
      ..sort();
    if (tokens.isEmpty) return '';
    return '${p.connectionType.toLowerCase()}:${tokens.join(' ')}';
  }

  /// Số liên — MỘT nguồn cho mọi đường in (hóa đơn, in nhiều máy…): số liên vai trò của chính máy này
  /// nếu đã đặt; vai trò không đặt (máy nhận chứng từ qua danh sách vai trò, không có dòng route) thì
  /// dùng thiết lập máy [fallback]. Trước đây hóa đơn lấy min(route, thiết lập) còn in nhiều máy lấy route
  /// (kể cả route của MÁY KHÁC cùng chứng từ) → cùng cấu hình mà số liên khác nhau.
  int copiesFor(String documentType, {String? printerId, int fallback = 1}) {
    final id = (printerId ?? '').trim().toLowerCase();
    // Máy nội bộ được đổi sang bản Agent (resolvePrinters) → route vẫn ghi theo id máy gốc.
    final ids = <String>{
      if (id.isNotEmpty) id,
      if (id.isNotEmpty)
        for (final p in _printers)
          if (p.isDeviceLocal && preferCloudAgentPrinter(p).id.toLowerCase() == id)
            p.id.toLowerCase(),
    };
    return posCopiesForPrinter(
      routes: _routes,
      documentType: documentType,
      printerIdsLower: ids,
      settingsCopies: fallback,
    );
  }

  /// Gửi byte ESC/POS qua cloud (Máy in cửa hàng → Print Agent).
  ///
  /// [forceCloud]: bỏ qua in trực tiếp trên Agent — luôn enqueue cloud
  /// (dùng cho «Test in qua cloud» trên chính máy Sunmi).
  Future<bool> dispatchEscPos({
    required String documentType,
    required List<int> bytes,
    int copies = 1,
    String? referenceNo,
    String? referenceId,
    String? printerId,
    bool showFeedback = true,
    String? successTitle,
    bool waitForCompletion = true,
    bool skipDedup = false,
    bool forceCloud = false,
    bool acceptClaimedAsSuccess = true,
    PosPrintHangCallback? onHang,
    Duration hangAfter = hangAfterDefault,
  }) async {
    if (!skipDedup &&
        PosPrintDedup.shouldSkip(
          documentType: documentType,
          referenceId: referenceId,
          referenceNo: referenceNo,
          printerId: printerId,
        )) {
      debugPrint(
        'Kitchen DBG dispatchEscPos: SKIPPED by dedup doc=$documentType ref=$referenceNo printerId=$printerId',
      );
      if (showFeedback) _notifyPrintDedupSkip();
      return true;
    }
    return _releaseDedupOnFail(
      !skipDedup,
      () async {
      await ensureListening();
      final hasCloud = await refreshConfig();
      PosStorePrinter? printer = printerId != null
          ? _printers.where((p) => p.id == printerId).firstOrNull
          : null;
      printer ??= resolvePrinter(documentType);
      debugPrint(
        'Kitchen DBG dispatchEscPos: doc=$documentType printerId=$printerId '
        'resolvedPrinter=${printer?.name} hasCloud=$hasCloud forceCloud=$forceCloud',
      );

      if (printer != null) {
        final n = copies.clamp(1, 10);

        // Có cổng thật trên máy này → in local (không cần bật Agent).
        // A7/web không cắm máy → false → cloud cho Agent.
        if (!kIsWeb &&
            !forceCloud &&
            await _canDispatchLocallyNow(printer)) {
          return _printDirectOnStorePrinter(
            printer: printer,
            bytes: bytes,
            copies: n,
            referenceNo: referenceNo,
            showFeedback: showFeedback,
            successTitle: successTitle,
          );
        }

        // A7: máy tem/bếp nội bộ A6 → chip Agent (twin). Job ID nội bộ không được claim.
        if (!await PosPrintDeviceScope.isOwnedDeviceLocal(printer)) {
          final facing = await PosPrintDeviceScope.agentFacingPrinter(printer.id);
          if (facing != null) printer = facing;
        }

        if (!hasCloud) {
          debugPrint('Kitchen DBG dispatchEscPos: ABORT — hasCloud=false');
          return false;
        }

        // Test qua cloud trên chính máy Agent (Zywell USB/LAN/BT): pause claim
        // NGAY trước khi tạo job — tránh SignalR/timer claim job này song song
        // với nhánh in nội bộ bên dưới (in ra 2 bản cùng lúc).
        final localTestOnAgent = forceCloud &&
            !kIsWeb &&
            await PosPrintRole.isAgentForPrinter(printer.id) &&
            await _canDispatchLocallyNow(printer);
        if (localTestOnAgent) {
          PosPrintAgentService.instance.pauseClaims();
        }

        final payload = base64Encode(bytes);
        final res = await _api.createPosPrintJob(
          documentType: documentType,
          payloadFormat: 'EscPosBase64',
          payload: payload,
          copies: n,
          referenceNo: referenceNo,
          referenceId: referenceId,
          printerId: printer.id,
        );
        debugPrint('Kitchen DBG dispatchEscPos: createPosPrintJob res=$res');
        if (res['isSuccess'] != true) {
          _noteSendFail(printerId ?? printer.id, res);
          if (localTestOnAgent) PosPrintAgentService.instance.resumeClaims();
          if (showFeedback) {
            NotificationOverlayManager().showError(
              title: 'Chưa gửi được lệnh in',
              message: _sendFailText(res),
              relatedEntityType: kPosPrintNotifyKind,
            );
          }
          return false;
        }

        final data = res['data'] as Map<String, dynamic>?;
        final jobId = data?['jobId']?.toString() ?? '';
        if (jobId.isEmpty) {
          if (localTestOnAgent) PosPrintAgentService.instance.resumeClaims();
          return false;
        }

        if (!localTestOnAgent) {
          _noteNoReceiver(printer, data, jobId,
              documentType: documentType, referenceNo: referenceNo, held: onHang != null && !waitForCompletion);
        }

        if (localTestOnAgent) {
          return _completeEscPosCloudTestOnLocalAgent(
            jobId: jobId,
            printer: printer,
            bytes: bytes,
            copies: n,
            showFeedback: showFeedback,
            successTitle: successTitle,
          );
        }

        // A6 vừa gửi vừa Agent: không mark outbound (OUTBOUND_SKIP).
        await _registerCloudJobForAgent(jobId: jobId, printerId: printer.id);

        _jobMeta[jobId] = _JobFeedbackMeta(
          referenceNo: referenceNo,
          printerName: printer.name,
        );

        if (_shouldToastSent(jobId, showFeedback)) {
          final ref = referenceNo?.trim() ?? '';
          NotificationOverlayManager().show(
            title: 'Đã gửi lệnh in',
            message: ref.isNotEmpty ? 'Đơn $ref → ${printer.name}' : printer.name,
            type: NotificationType.success,
            duration: const Duration(seconds: 3),
            relatedEntityType: kPosPrintNotifyKind,
          );
        }

        if (!waitForCompletion) {
          _armHangWatch(
            jobId: jobId,
            documentType: documentType,
            printer: printer,
            referenceNo: referenceNo,
            acceptClaimedAsSuccess: acceptClaimedAsSuccess,
            hangAfter: hangAfter,
            onHang: onHang,
          );
          // Không chặn UI. Không toast lỗi nền — trước đây showFeedback:true khiến
          // báo «In thất bại» dù Agent đã in (race reclaim/DUP/timeout sau giấy ra).
          unawaited(
            _waitJob(
              jobId,
              showFeedback: false,
              acceptClaimedAsSuccess: acceptClaimedAsSuccess,
            ).whenComplete(
              () => PosPrintSessionRegistry.clearOutbound(jobId),
            ),
          );
          return true;
        }

        final outcome = await _waitJob(
          jobId,
          showFeedback: showFeedback,
          acceptClaimedAsSuccess: acceptClaimedAsSuccess,
        );
        PosPrintSessionRegistry.clearOutbound(jobId);
        return outcome.ok;
      }

      return false;
      },
      documentType: documentType,
      referenceId: referenceId,
      referenceNo: referenceNo,
      printerId: printerId,
    );
  }

  /// Một phần máy in được, một phần lỗi: kết quả chung vẫn «đã gửi» (máy in được đã ra giấy, in lại cả
  /// lượt là trùng) nên LUÔN báo tên máy lỗi — kể cả khi màn gọi tắt thông báo — để thu ngân in lại đúng
  /// máy đó. Lỗi toàn bộ: màn gọi nhận false và tự xử lý (phiếu treo).
  void _notifyPartialFailure({
    required int okCount,
    required List<String> failNames,
    required int total,
    String? reason,
  }) {
    if (okCount == 0) return;
    final msg = posPartialPrintFailureMessage(
        failedNames: failNames, total: total, reason: reason);
    if (msg == null) return;
    NotificationOverlayManager().showError(
      title: failNames.length > 1 ? '${failNames.length} máy in chưa in' : 'Một máy in chưa in',
      message: msg,
      relatedEntityType: kPosPrintNotifyKind,
      duration: const Duration(seconds: 8),
    );
  }

  /// In cùng lúc lên mọi máy in được gán cho [documentType].
  Future<bool> dispatchEscPosToAll({
    required String documentType,
    required Future<List<int>> Function(PosStorePrinter printer) buildBytes,
    int copies = 1,
    String? referenceNo,
    String? referenceId,
    bool showFeedback = true,
    String? successTitle,
    bool skipDedup = false,
    /// Máy gửi qua Agent chưa in sau [hangAfterDefault] → phiếu treo (null = chỉ thông báo).
    PosPrintHangCallback? onHang,
    /// Máy in tích hợp của chính máy Sunmi này: in ảnh native như hóa đơn thay vì đẩy ESC/POS vào dịch vụ in.
    Future<bool> Function(PosStorePrinter printer, int copies)? printOnThisSunmi,
    /// Chỉ in các máy này; null = mọi máy gán [documentType].
    List<PosStorePrinter>? onlyPrinters,
  }) async {
    if (!skipDedup &&
        PosPrintDedup.shouldSkip(
          documentType: documentType,
          referenceId: referenceId,
          referenceNo: referenceNo,
        )) {
      if (showFeedback) _notifyPrintDedupSkip();
      return true;
    }
    return _releaseDedupOnFail(
      !skipDedup,
      () async {
      await ensureListening();
      await refreshConfig();
      final printers = onlyPrinters ?? resolvePrinters(documentType);
      if (printers.isEmpty) return false;

      var okCount = 0;
      var failCount = 0;
      final okNames = <String>[];
      final failNames = <String>[];

      for (final printer in printers) {
        _noReceiverPrinterIds.remove(printer.id.toLowerCase());
        try {
          final n =
              copiesFor(documentType, printerId: printer.id, fallback: copies);
          final isAgent =
              !kIsWeb && await PosPrintRole.isAgentForPrinter(printer.id);
          final nativeSunmi = printOnThisSunmi != null &&
              printer.isSunmi &&
              !kIsWeb &&
              await PosPrinterTransport.isSunmiDevice() &&
              await _canDispatchLocallyNow(printer);
          final ok = nativeSunmi
              ? await printOnThisSunmi(printer, n)
              : await dispatchEscPos(
            documentType: documentType,
            bytes: await buildBytes(printer),
            copies: n,
            referenceNo: referenceNo,
            referenceId: referenceId,
            printerId: printer.id,
            showFeedback: false,
            successTitle: successTitle,
            waitForCompletion: isAgent ||
                (!kIsWeb && await _canDispatchLocallyNow(printer)),
            acceptClaimedAsSuccess: false,
            skipDedup: true,
            onHang: onHang,
          );
          if (ok) {
            // Đã xếp hàng nhưng không thiết bị nào nhận: cảnh báo «Chưa có máy nhận lệnh in» đã hiện —
            // không gộp vào «Đã gửi lệnh in → …» (T2 demopos: báo gửi Xprinter mà giấy không ra).
            if (!_noReceiverPrinterIds.remove(printer.id.toLowerCase())) {
              okCount++;
              okNames.add(printer.name);
            }
          } else {
            failCount++;
            failNames.add(printer.name);
          }
        } catch (e, st) {
          failCount++;
          failNames.add(printer.name);
          debugPrint('dispatchEscPosToAll ${printer.name}: $e\n$st');
        }
      }

      if (showFeedback) {
        final ref = referenceNo?.trim() ?? '';
        if (okCount > 0) {
          final names = okNames.join(', ');
          NotificationOverlayManager().show(
            title: okCount > 1 ? 'Đã gửi lệnh in ($okCount máy)' : 'Đã gửi lệnh in',
            message: ref.isNotEmpty ? 'Đơn $ref → $names' : names,
            type: NotificationType.success,
            duration: const Duration(seconds: 4),
          );
        }
        // Lỗi một phần đã báo kèm tên máy ở _notifyPartialFailure.
        if (failCount > 0 && okCount == 0) {
          NotificationOverlayManager().showError(
            title: _notPrintedTitle(documentType, referenceNo),
            message: posPartialPrintFailureMessage(failedNames: failNames, total: printers.length) ?? printSendFailedMessage,
            relatedEntityType: kPosPrintNotifyKind,
          );
        }
      }

      // Sau toast thành công (toast in mới thay toast cũ) — câu lỗi phải là câu thu ngân thấy.
      _notifyPartialFailure(okCount: okCount, failNames: failNames, total: printers.length);
      return okCount > 0;
      },
      documentType: documentType,
      referenceId: referenceId,
      referenceNo: referenceNo,
    );
  }

  /// In hóa đơn qua cloud — Sunmi dùng native (giống máy in nội bộ), máy khác ESC/POS.
  Future<bool> dispatchSaleOrder({
    required PosSaleOrder order,
    required Future<List<int>> Function(PosStorePrinter printer) buildEscPos,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    bool mergeSameItems = true,
    String? documentTitle,
    int copies = 1,
    String? referenceNo,
    String? referenceId,
    bool showFeedback = true,
    String? successTitle,
    bool skipDedup = false,
    /// In lại chọn máy — chỉ gửi đúng máy này (bỏ route mặc định).
    String? overridePrinterId,
    PosStorePrinter? overridePrinter,
    /// Máy (id chữ thường) đã in tại máy này qua cổng nội bộ — không gửi cloud lần nữa.
    Set<String> excludePrinterIds = const {},
    /// Mã QR in trên bill cho máy Sunmi (native / trạm in). Máy ESC/POS đã có trong [buildEscPos].
    String? vietQrImageUrl,
    /// Mã máy đang in khi nó đã có máy hóa đơn riêng — xem [resolveCloudPrinters].
    String? ownDeviceOnly,
    PosPrintHangCallback? onHang,
    Duration hangAfter = hangAfterDefault,
    bool? vatIncludedInPrice,
    /// Có mở két cho máy này không (tiền mặt, không phải in lại…). Máy ESC/POS đã
    /// gắn ESC p trong [buildEscPos]; Sunmi in native cần biết để gọi SunmiDrawer.
    bool Function(PosStorePrinter printer)? shouldKickDrawer,
    /// Số máy đã in hóa đơn này tại máy (Sunmi / USB nội bộ) trước khi gửi cloud. Có máy đã ra giấy thì
    /// máy cloud lỗi là lỗi MỘT PHẦN (nêu tên máy + lý do), không phải «In thất bại» (T1 22/12/2026:
    /// Sunmi in xong vẫn hiện «Không in được trên máy in đã chọn» vì máy Xprinter không có Agent).
    int printedElsewhere = 0,
    /// Nơi gọi tự báo các máy in chưa in được (gom với phiếu khác thành một thẻ): ở đây không hiện thông báo lỗi.
    PosSlipFailedCallback? onFailed,
  }) async {
    if (!skipDedup &&
        PosPrintDedup.shouldSkip(
          documentType: PosCloudDocumentTypes.saleInvoice,
          referenceId: referenceId,
          referenceNo: referenceNo,
          printerId: overridePrinter?.id ?? overridePrinterId,
        )) {
      if (showFeedback) _notifyPrintDedupSkip();
      return true;
    }
    return _releaseDedupOnFail(
      !skipDedup,
      () async {
      await ensureListening();
      await refreshConfig();
      List<PosStorePrinter> printers;
      if (overridePrinter != null) {
        printers = [overridePrinter];
      } else if ((overridePrinterId ?? '').trim().isNotEmpty) {
        final want = overridePrinterId!.trim().toLowerCase();
        final hit = _printers
            .where((p) => p.id.toLowerCase() == want)
            .firstOrNull;
        printers = hit != null ? [hit] : const [];
      } else {
        // Mọi máy đã cài Hóa đơn — không đổi sang máy IsDefault (thường là bếp).
        printers = resolveCloudPrinters(PosCloudDocumentTypes.saleInvoice,
                ownDeviceOnly: ownDeviceOnly)
            .where((p) => !excludePrinterIds.contains(p.id.toLowerCase()))
            .toList();
      }
      if (printers.isEmpty) return false;

      var okCount = 0;
      var failCount = 0;
      final okNames = <String>[];
      final failNames = <String>[];
      final failIds = <String>[];

      for (final printer in printers) {
        _noReceiverPrinterIds.remove(printer.id.toLowerCase());
        _lastFailReason.remove(printer.id.toLowerCase());
        try {
          // Một nguồn số liên (xem copiesFor) — không lấy min(route, thiết lập) nữa.
          final n = copiesFor(
            PosCloudDocumentTypes.saleInvoice,
            printerId: printer.id,
            fallback: copies,
          );
          // Web: luôn enqueue cloud (Agent Android nhận in). Không native/local.
          final onSunmiHw =
              !kIsWeb && await PosPrinterTransport.isSunmiDevice();
          final canLocal = !kIsWeb && await _canDispatchLocallyNow(printer);
          // Máy nội bộ A6 chưa chia sẻ Agent: không gửi cloud (API nhận → «đã in», không treo).
          if (!canLocal && printer.isDeviceLocal) {
            debugPrint(
              'dispatchSaleOrder skip device-local ${printer.name} (${printer.id})',
            );
            failCount++;
            failNames.add(printer.name);
            failIds.add(printer.id);
            continue;
          }

          bool ok;
          if (printer.isSunmi && onSunmiHw && canLocal) {
            ok = await _printSaleNativeOnThisDevice(
              printer: printer,
              order: order,
              copies: n,
              storeName: storeName,
              storeAddress: storeAddress,
              storePhone: storePhone,
              mergeSameItems: mergeSameItems,
              documentTitle: documentTitle,
              vietQrImageUrl: vietQrImageUrl,
              referenceNo: referenceNo,
              showFeedback: false,
              successTitle: successTitle,
            );
            if (ok) {
              await PosPrinterPeripheral.afterSunmiNativePrint(
                toThermalSettings(printer),
                openDrawer: shouldKickDrawer?.call(printer) ?? false,
              );
            }
          } else if (printer.isSunmi) {
            // A7/web → Agent Sunmi: JSON native. EscPosBase64 bị Agent từ chối
            // (UNSUPPORTED_ON_SUNMI) — máy «nhận lệnh» nhưng không ra giấy.
            ok = await _enqueueSaleOrderJson(
              printer: printer,
              order: order,
              copies: n,
              storeName: storeName,
              storeAddress: storeAddress,
              storePhone: storePhone,
              mergeSameItems: mergeSameItems,
              documentTitle: documentTitle,
              referenceNo: referenceNo,
              referenceId: referenceId,
              showFeedback: false,
              waitForCompletion: true,
              onHang: onHang,
              hangAfter: hangAfter,
              vatIncludedInPrice: vatIncludedInPrice,
              vietQrImageUrl: vietQrImageUrl,
              openCashDrawer: shouldKickDrawer?.call(printer) ?? false,
            );
          } else {
            final bytes = await buildEscPos(printer);
            ok = await dispatchEscPos(
              documentType: PosCloudDocumentTypes.saleInvoice,
              bytes: bytes,
              copies: n,
              referenceNo: referenceNo,
              referenceId: referenceId,
              printerId: printer.id,
              showFeedback: false,
              successTitle: successTitle,
              waitForCompletion: canLocal,
              skipDedup: true,
              onHang: onHang,
              hangAfter: hangAfter,
            );
          }

          if (ok) {
            // Đã xếp hàng nhưng không thiết bị nào nhận: cảnh báo «Chưa có máy nhận lệnh in» đã hiện —
            // không gộp vào «Đã gửi lệnh in → …» (T2 demopos: báo gửi Xprinter mà giấy không ra).
            if (!_noReceiverPrinterIds.remove(printer.id.toLowerCase())) {
              okCount++;
              okNames.add(printer.name);
            }
          } else {
            failCount++;
            failNames.add(printer.name);
            failIds.add(printer.id);
          }
        } catch (e, st) {
          failCount++;
          failNames.add(printer.name);
          failIds.add(printer.id);
          debugPrint('dispatchSaleOrder ${printer.name}: $e\n$st');
        }
      }

      if (showFeedback) {
        final ref = referenceNo?.trim() ?? '';
        if (okCount > 0) {
          final names = okNames.join(', ');
          NotificationOverlayManager().show(
            title: okCount > 1 ? 'Đã gửi lệnh in ($okCount máy)' : 'Đã gửi lệnh in',
            message: ref.isNotEmpty ? 'Đơn $ref → $names' : names,
            type: NotificationType.success,
            duration: const Duration(seconds: 3),
            relatedEntityType: kPosPrintNotifyKind,
          );
        }
        // Lỗi một phần đã báo kèm tên máy ở _notifyPartialFailure.
        if (onFailed == null && failCount > 0 && okCount == 0 && printedElsewhere == 0) {
          NotificationOverlayManager().showError(
            title: _notPrintedTitle(PosCloudDocumentTypes.saleInvoice, referenceNo),
            message: posPartialPrintFailureMessage(
                  failedNames: failNames,
                  total: printers.length,
                  reason: _failReasonFor(failIds),
                ) ??
                printSendFailedMessage,
            relatedEntityType: kPosPrintNotifyKind,
          );
        }
      }

      if (onFailed != null) {
        for (var i = 0; i < failIds.length; i++) {
          onFailed(sendFailReason(failIds[i]) ?? printSendFailedMessage, printerId: failIds[i], printerName: failNames[i]);
        }
        return okCount > 0;
      }
      // Sau toast thành công (toast in mới thay toast cũ) — câu lỗi phải là câu thu ngân thấy.
      _notifyPartialFailure(
        okCount: okCount + printedElsewhere,
        failNames: failNames,
        total: printers.length + printedElsewhere,
        reason: _failReasonFor(failIds),
      );
      return okCount > 0;
      },
      documentType: PosCloudDocumentTypes.saleInvoice,
      referenceId: referenceId,
      referenceNo: referenceNo,
      printerId: overridePrinter?.id ?? overridePrinterId,
    );
  }

  Future<bool> _printSaleNativeOnThisDevice({
    required PosStorePrinter printer,
    required PosSaleOrder order,
    required int copies,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    bool mergeSameItems = true,
    String? documentTitle,
    String? vietQrImageUrl,
    String? referenceNo,
    bool showFeedback = true,
    String? successTitle,
  }) async {
    final settings = toThermalSettings(printer);
    final ref = referenceNo?.trim() ?? '';
    if (showFeedback) {
      NotificationOverlayManager().show(
        title: 'Đã nhận lệnh in',
        message: ref.isNotEmpty
            ? 'Đơn $ref — đang in trên ${printer.name}…'
            : 'Đang in trên ${printer.name}…',
        duration: const Duration(seconds: 4),
      );
    }

    var ok = true;
    final template = await resolvePosPrintTemplate(
      documentType: PosPrintDocumentTypes.saleInvoice,
      paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
    );
    final v2 = PosPrintTemplateRuntime.resolveOrPreset(
      template: template,
      documentType: PosPrintDocumentTypes.saleInvoice,
      paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
      printerProfile: settings.paperWidthMm <= 58
          ? PosPrintPrinterProfiles.sunmiK58
          : PosPrintPrinterProfiles.sunmiK80,
    );
    for (var i = 0; i < copies.clamp(1, 10); i++) {
      final output = PosPrintTemplateRuntime.compileSaleOrder(
        template: v2,
        order: order,
        storeName: storeName,
        storeAddress: storeAddress,
        storePhone: storePhone,
        mergeSameItems: mergeSameItems,
        titleOverride: documentTitle,
        vietQrImageUrl: vietQrImageUrl,
      );
      final sent = await PosPrintTemplateRuntime.printCompiledSunmi(
        output: output,
        settings: settings,
        copies: 1,
      );
      if (!sent) {
        ok = false;
        break;
      }
    }

    if (ok) {
      unawaited(_api.reportPosPrinterHealth(printer.id, status: 'Online'));
      if (showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: successTitle ?? 'In xong',
          message: ref.isNotEmpty ? 'Đơn $ref — ${printer.name}' : printer.name,
        );
      }
      return true;
    }
    unawaited(_api.reportPosPrinterHealth(
      printer.id,
      status: 'Offline',
      errorMessage: 'Sunmi native print failed',
    ));
    if (showFeedback) {
      NotificationOverlayManager().showError(
        title: 'In thất bại',
        message: tr('Máy in ${posPrinterShortName(printer.name)} chưa in được. Kiểm tra máy in đã bật, còn giấy.'),
      );
    }
    return false;
  }

  Future<bool> _enqueueSaleOrderJson({
    required PosStorePrinter printer,
    required PosSaleOrder order,
    required int copies,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    bool mergeSameItems = true,
    String? documentTitle,
    String? referenceNo,
    String? referenceId,
    bool showFeedback = true,
    bool waitForCompletion = true,
    PosPrintHangCallback? onHang,
    Duration hangAfter = hangAfterDefault,
    bool? vatIncludedInPrice,
    String? vietQrImageUrl,
    bool openCashDrawer = false,
  }) async {
    // Gửi kèm full order — Agent in native giống Oppo, không phụ thuộc getPosSale.
    final included = vatIncludedInPrice ??
        (await PosSellStoreSettings.load()).taxMode ==
            PosSellTaxMode.includedInPrice;
    final payload = jsonEncode(posSaleOrderJobPayload(
      order: order,
      storeName: storeName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      mergeSameItems: mergeSameItems,
      documentTitle: documentTitle,
      vatIncludedInPrice: included,
      vietQrImageUrl: vietQrImageUrl,
      openCashDrawer: openCashDrawer,
    ));
    final res = await _api.createPosPrintJob(
      documentType: PosCloudDocumentTypes.saleInvoice,
      payloadFormat: 'SaleOrderJson',
      payload: payload,
      copies: copies.clamp(1, 10),
      referenceNo: referenceNo,
      referenceId: referenceId ?? order.id,
      printerId: printer.id,
    );
    if (res['isSuccess'] != true) {
      _noteSendFail(printer.id, res);
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'Chưa gửi được lệnh in',
          message: _sendFailText(res),
          relatedEntityType: kPosPrintNotifyKind,
        );
      }
      return false;
    }
    final data = res['data'] as Map<String, dynamic>?;
    final jobId = data?['jobId']?.toString() ?? '';
    if (jobId.isEmpty) return false;

    _noteNoReceiver(printer, data, jobId,
        documentType: PosCloudDocumentTypes.saleInvoice, referenceNo: referenceNo, held: onHang != null);

    await _registerCloudJobForAgent(jobId: jobId, printerId: printer.id);
    if (_shouldToastSent(jobId, showFeedback)) {
      final ref = referenceNo?.trim() ?? '';
      NotificationOverlayManager().show(
        title: 'Đã gửi lệnh in',
        message: ref.isNotEmpty ? 'Đơn $ref → ${printer.name}' : printer.name,
        type: NotificationType.success,
        duration: const Duration(seconds: 3),
        relatedEntityType: kPosPrintNotifyKind,
      );
    }
    if (!waitForCompletion || (onHang != null && _noReceiverJobs.containsKey(jobId))) {
      _armHangWatch(
        jobId: jobId,
        documentType: PosCloudDocumentTypes.saleInvoice,
        printer: printer,
        referenceNo: referenceNo,
        acceptClaimedAsSuccess: false,
        hangAfter: hangAfter,
        onHang: onHang,
      );
      unawaited(
        _waitJob(
          jobId,
          showFeedback: false,
          acceptClaimedAsSuccess: false,
        ).whenComplete(
          () => PosPrintSessionRegistry.clearOutbound(jobId),
        ),
      );
      return true;
    }
    final outcome = await _waitJob(
      jobId,
      showFeedback: showFeedback,
      acceptClaimedAsSuccess: false,
    );
    PosPrintSessionRegistry.clearOutbound(jobId);
    return outcome.ok;
  }

  /// Lệnh vừa xếp mà không thiết bị nào đang nhận máy in đó → câu lý do. Không báo «Đã gửi», treo ngay.
  final Map<String, String> _noReceiverJobs = {};

  /// Lệnh đã báo «chưa in» ngay lúc gửi: hết giờ chờ thì không báo lại lần hai.
  final Set<String> _noReceiverTold = {};

  /// Máy in vừa nhận lệnh mà không ai in (xem [_noteNoReceiver]) — vòng gửi nhiều máy đọc rồi xóa.
  final Set<String> _noReceiverPrinterIds = {};

  /// Nơi gọi đứng chờ kết quả («In lại») mà không ai nhận: chờ thêm chừng này rồi trả hỏng. Nhịp báo của thiết bị có
  /// thể trễ, thiết bị thật vẫn nhận lệnh trong khoảng này thì coi là in được.
  static const noReceiverHangAfter = Duration(seconds: 12);

  /// 5 phút qua có thiết bị nào nhận lệnh cho máy in này không (mốc máy chủ ghi, hoặc nhịp báo vừa nghe được).
  bool _receiverSeen(PosStorePrinter printer) => posPrinterDeviceAlive(printer) || _agentSeenRecently(printer.id);

  /// Mã (chữ thường) các máy in đang có thiết bị nhận lệnh, hỏi thẳng máy chủ. null = không hỏi được.
  Future<Set<String>?> servedPrinterIds() async {
    try {
      final res = await _api.getPosPrintAgents();
      if (res['isSuccess'] != true || res['data'] is! List) return null;
      return {
        for (final a in res['data'] as List)
          if (a is Map)
            for (final id in (a['printerIds'] ?? a['PrinterIds']) as List? ?? const []) '$id'.toLowerCase(),
      };
    } catch (e) {
      debugPrint('servedPrinterIds: $e');
      return null;
    }
  }

  /// Có thiết bị nào nhận in cho [printer] không. Không hỏi được máy chủ thì coi như có: báo nhầm «đang tắt» làm người
  /// bán in lại trong khi giấy đang ra.
  Future<bool> hasReceiver(PosStorePrinter printer) async {
    if (_receiverSeen(printer) || !kIsWeb && await PosPrintRole.isAgentForPrinter(printer.id)) return true;
    return (await servedPrinterIds())?.contains(printer.id.toLowerCase()) ?? true;
  }

  /// Lệnh [jobId] có ai nhận không: máy chủ đếm 0 thiết bị nhận máy in này **và** 5 phút qua không thấy thiết bị nào.
  /// Không hủy lệnh: thiết bị mở lại trong 5 phút thì phiếu tự in.
  ///
  /// [held]: nơi gọi giữ phiếu treo (có `onHang`) và tự báo — không báo thêm ở đây, trước đây một phiếu ra hai thông báo.
  void _noteNoReceiver(
    PosStorePrinter printer,
    Map<String, dynamic>? data,
    String jobId, {
    required String documentType,
    String? referenceNo,
    bool held = false,
  }) {
    final agentsOnline = data?['agentOnlineForPrinter'];
    if (agentsOnline is! num || agentsOnline.toInt() > 0) return;
    if (_receiverSeen(printer)) return;
    final why = posPrinterOffMessage(posPrinterShortName(printer.name), lan: printer.isLan);
    if (_noReceiverJobs.length > 300) {
      _noReceiverJobs.clear();
      _noReceiverTold.clear();
    }
    _noReceiverJobs[jobId] = why;
    _noReceiverPrinterIds.add(printer.id.toLowerCase());
    if (held) return;
    _noReceiverTold.add(jobId);
    // Luôn báo (kể cả in tự động sau thanh toán): giấy sẽ không ra.
    NotificationOverlayManager().showWarning(
      title: _notPrintedTitle(documentType, referenceNo),
      message: '${tr(why)} ${tr('Mở lại trong 5 phút thì phiếu tự in.')}',
      duration: const Duration(seconds: 8),
      relatedEntityType: kPosPrintNotifyKind,
    );
  }

  /// Lý do ghi trên phiếu treo: không ai nhận (đã treo sau 12 s) khác máy in chậm / không phản hồi.
  /// Lệnh hỏng có lý do từ máy chủ / thiết bị in hộ thì ghi đúng lý do đó.
  /// Máy có cổng trên chính thiết bị này vừa in lỗi → nói đúng nguyên nhân (không kết nối được máy in),
  /// không đổ cho «không thiết bị nào nhận» / «bật Chia sẻ máy in».
  String hangReason(String jobId, String printerName, {String? printerId}) {
    final local = printerId == null ? null : localFailReason(printerId);
    if (local != null) return local;
    final off = _noReceiverJobs[jobId];
    if (off != null) return off;
    final why = _jobFailReasons[jobId];
    if (why != null) return why.contains(printerName) ? why : '$why ($printerName)';
    return 'Máy in ${posPrinterShortName(printerName)} chưa in phiếu này. Kiểm tra giấy, nắp máy in rồi bấm In lại.';
  }

  /// Mã lệnh → lý do máy chủ / thiết bị in hộ báo khi lệnh hỏng.
  final Map<String, String> _jobFailReasons = {};

  void _noteJobFail(String jobId, String? reason) {
    final r = (reason ?? '').trim();
    // Trạng thái trần (Failed / Expired) không nói được gì cho thu ngân.
    if (r.isEmpty || r == 'Failed' || r == 'Expired') return;
    if (_jobFailReasons.length > 300) _jobFailReasons.clear();
    _jobFailReasons[jobId] = r;
  }

  @visibleForTesting
  void debugNoteJobFail(String jobId, String? reason) => _noteJobFail(jobId, reason);

  /// printerId (chữ thường) → lý do lần in thẳng gần nhất trên thiết bị này lỗi.
  final Map<String, ({String reason, DateTime at})> _localFails = {};

  /// Lý do máy [printerId] (có cổng trên thiết bị này) in thẳng lỗi trong 15 phút qua; null = không có.
  String? localFailReason(String printerId) {
    final f = _localFails[printerId.trim().toLowerCase()];
    if (f == null) return null;
    if (DateTime.now().difference(f.at) > const Duration(minutes: 15)) return null;
    return f.reason;
  }

  void _noteLocalFail(PosStorePrinter printer, PosLocalPrinterProfile local, {String? reason}) {
    if (_localFails.length > 100) _localFails.clear();
    _localFails[printer.id.toLowerCase()] = (
      reason: reason ??
          // Windows cho biết đúng lý do (hết giấy, ngoại tuyến, tạm dừng…).
          (local.connectionType == PosThermalConnectionType.usb ? PosPrinterTransport.lastWindowsError : null) ??
          localPrinterUnreachableReason(
        printerName: printer.name,
        connectionType: local.connectionType,
        lanHost: local.lanHost,
        lanPort: local.lanPort,
      ),
      at: DateTime.now(),
    );
  }

  void _clearLocalFail(PosStorePrinter printer) => _localFails.remove(printer.id.toLowerCase());

  @visibleForTesting
  void debugNoteLocalFail(PosStorePrinter printer, PosLocalPrinterProfile local) =>
      _noteLocalFail(printer, local);

  @visibleForTesting
  set debugPrinters(List<PosStorePrinter> printers) => _printers = printers;

  /// Phiếu treo vì máy in trên chính thiết bị này không kết nối được (theo câu [localPrinterUnreachableReason]).
  static bool isLocalUnreachableReason(String? reason) =>
      (reason ?? '').startsWith('Không kết nối được máy in ');

  /// Câu lý do khi máy in cắm / khai trên chính thiết bị này không nhận lệnh.
  static String localPrinterUnreachableReason({
    required String printerName,
    required PosThermalConnectionType connectionType,
    String? lanHost,
    int lanPort = 9100,
    String retry = 'In lại',
  }) {
    final where = switch (connectionType) {
      PosThermalConnectionType.lan =>
        (lanHost ?? '').trim().isEmpty ? 'LAN' : '${lanHost!.trim()}:$lanPort',
      PosThermalConnectionType.usb => PosUsbLabels.connectionName(),
      PosThermalConnectionType.bluetooth => 'Bluetooth',
      _ => 'trên máy này',
    };
    final hint = connectionType == PosThermalConnectionType.lan
        ? 'kiểm tra máy in đã bật, cùng mạng với máy bán hàng'
        : 'kiểm tra máy in đã bật, cáp / kết nối';
    return 'Không kết nối được máy in $printerName ($where) — $hint rồi bấm $retry';
  }

  /// Máy nội bộ của thiết bị này, không chia sẻ (không có bản cloud cho Agent) → in thẳng lỗi thì đẩy
  /// lên máy chủ chỉ sinh lệnh Queued không ai nhận (máy chủ hủy STALE_QUEUED sau 5 phút).
  bool hasNoCloudRoute(PosStorePrinter printer) =>
      printer.isDeviceLocal && preferCloudAgentPrinter(printer).isDeviceLocal;

  /// Toast «Đã gửi lệnh in» chỉ khi có máy nhận — không thì đã có cảnh báo của [_noteNoReceiver] hoặc của nơi gọi.
  bool _shouldToastSent(String jobId, bool showFeedback) =>
      showFeedback && !_noReceiverJobs.containsKey(jobId);

  /// Phiếu xuất kho / báo chế biến kho → Agent Sunmi native (không ESC/POS).
  Future<bool> enqueueWarehouseSlipJson({
    required PosStorePrinter printer,
    required PosSaleOrder order,
    required List<PosSaleOrderLine> lines,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    String? slipTitle,
    bool showFeedback = false,
    bool waitForCompletion = true,
  }) async {
    final payload = jsonEncode({
      'orderId': order.id,
      'order': order.toPrintAgentJson(),
      'linesOverride': lines.map((l) => l.toPrintAgentJson()).toList(),
      'warehouseSlip': true,
      'slipTitle': slipTitle,
      'documentTitle': slipTitle,
      'storeName': storeName,
      'storeAddress': storeAddress,
      'storePhone': storePhone,
      'mergeSameItems': false,
    });
    final res = await _api.createPosPrintJob(
      documentType: PosCloudDocumentTypes.stockIssue,
      payloadFormat: 'SaleOrderJson',
      payload: payload,
      copies: 1,
      referenceNo: order.orderNo.isEmpty ? null : order.orderNo,
      referenceId: order.id.isEmpty ? null : order.id,
      printerId: printer.id,
    );
    if (res['isSuccess'] != true) {
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'Chưa gửi được phiếu kho',
          message: _sendFailText(res),
        );
      }
      return false;
    }
    final data = res['data'] as Map<String, dynamic>?;
    final jobId = data?['jobId']?.toString() ?? '';
    if (jobId.isEmpty) return false;

    _noteNoReceiver(printer, data, jobId,
        documentType: PosCloudDocumentTypes.stockIssue,
        referenceNo: order.orderNo,
        // Nơi gọi đứng chờ thì nhận kết quả hỏng và tự giữ phiếu treo.
        held: waitForCompletion);

    await _registerCloudJobForAgent(jobId: jobId, printerId: printer.id);
    if (!waitForCompletion) {
      _armHangWatch(
        jobId: jobId,
        documentType: PosCloudDocumentTypes.stockIssue,
        printer: printer,
        referenceNo: order.orderNo.isEmpty ? null : order.orderNo,
        acceptClaimedAsSuccess: false,
      );
      unawaited(
        _waitJob(
          jobId,
          showFeedback: false,
          acceptClaimedAsSuccess: false,
        ).whenComplete(
          () => PosPrintSessionRegistry.clearOutbound(jobId),
        ),
      );
      return true;
    }
    final outcome = await _waitJob(
      jobId,
      showFeedback: showFeedback,
      acceptClaimedAsSuccess: false,
    );
    PosPrintSessionRegistry.clearOutbound(jobId);
    return outcome.ok;
  }

  /// In phiếu báo chế biến / hủy — Sunmi dùng native (UTF-8), máy khác ESC/POS.
  ///
  /// [preferDirectPrint]: in lại / chọn máy — ưu tiên in thẳng trên thiết bị này
  /// (không bắt buộc Agent đã gán máy), rồi mới fallback cloud.
  Future<bool> dispatchKitchenSlip({
    required PosStorePrinter printer,
    required String tableName,
    required bool isCancel,
    required List<({
      String productName,
      double qty,
      String? unitName,
      String? note,
    })> lines,
    required String senderName,
    required DateTime sentAt,
    String? orderNo,
    String? referenceNo,
    String? retryOfReference,
    bool showFeedback = false,
    String? successTitle,
    bool skipDedup = false,
    bool waitForCompletion = true,
    bool preferDirectPrint = false,
    /// A7 / máy thu ngân: luôn enqueue cloud (không thử USB/LAN local).
    bool forceCloud = false,
    PosPrintHangCallback? onHang,
    /// Máy in cắt từng món: mỗi món một lệnh, phiếu treo của lệnh thứ i chỉ mang món i. Thiếu thì mọi phiếu treo đều
    /// mang đủ món, in lại ra gấp mấy lần.
    PosPrintHangCallback? Function(int index)? onHangOfLine,
    Duration hangAfter = hangAfterDefault,
  }) async {
    if (lines.isEmpty) return false;

    if (printer.cutPerItem && lines.length > 1) {
      var ok = true;
      for (var i = 0; i < lines.length; i++) {
        final one = await dispatchKitchenSlip(
          printer: printer,
          tableName: tableName,
          isCancel: isCancel,
          lines: [lines[i]],
          senderName: senderName,
          sentAt: sentAt,
          orderNo: orderNo,
          referenceNo: _kdsCutRef(referenceNo ?? orderNo, i, lines[i].productName),
          showFeedback: false,
          successTitle: successTitle,
          skipDedup: true,
          waitForCompletion: waitForCompletion,
          preferDirectPrint: preferDirectPrint,
          forceCloud: forceCloud,
          onHang: onHangOfLine?.call(i) ?? onHang,
          hangAfter: hangAfter,
        );
        ok = ok && one;
      }
      if (showFeedback) {
        if (ok) {
          NotificationOverlayManager().showSuccess(
            title: successTitle ?? (isCancel ? 'Đã in phiếu hủy bếp' : 'Đã in phiếu bếp'),
            message: '${printer.name} · ${tr('${lines.length} phiếu')}',
          );
        } else {
          NotificationOverlayManager().showError(
            title: 'In thất bại',
            message: tr('Máy in ${posPrinterShortName(printer.name)} chưa in hết món. Kiểm tra giấy rồi in lại.'),
          );
        }
      }
      return ok;
    }

    if (!skipDedup &&
        PosPrintDedup.shouldSkip(
          documentType: isCancel
              ? PosCloudDocumentTypes.kitchenVoid
              : PosCloudDocumentTypes.kitchenSlip,
          referenceNo: referenceNo,
          printerId: printer.id,
        )) {
      // Báo bếp thường showFeedback=true; sau TT có thể false — vẫn cảnh báo
      // để user biết vì sao lần 2 không in.
      _notifyPrintDedupSkip();
      return true;
    }
    return _releaseDedupOnFail(
      !skipDedup,
      () async {
      final isAgent =
          !kIsWeb && await PosPrintRole.isAgentForPrinter(printer.id);
      final onSunmiHw = !kIsWeb && await PosPrinterTransport.isSunmiDevice();
      final canLocal =
          !kIsWeb && await _canDispatchLocallyNow(printer, exactPort: true);
      // Có cổng trên máy này → in local dù Agent tắt. forceCloud chỉ khi
      // «Test qua cloud» (máy khác in hộ). Không có cổng → JSON cho Agent.
      var effectiveForceCloud = forceCloud;
      var effectivePreferDirect = preferDirectPrint;
      if (canLocal && !forceCloud) {
        effectiveForceCloud = false;
        effectivePreferDirect = true;
      } else if (!canLocal) {
        // Chỉ chặn cloud khi máy nội bộ thuộc thiết bị đang gửi (A7 USB bếp).
        // Máy tem/bếp IsDeviceLocal của A6: A7 phải đẩy Agent (chip twin).
        if (await PosPrintDeviceScope.isOwnedDeviceLocal(printer)) {
          effectiveForceCloud = false;
          effectivePreferDirect = true;
        } else {
          effectiveForceCloud = true;
          effectivePreferDirect = false;
          final facing = await PosPrintDeviceScope.agentFacingPrinter(printer.id);
          if (facing != null) printer = facing;
        }
      }
      // Máy cửa hàng chưa cài trên thiết bị này → chỉ Agent (máy giữ máy in) được in.
      // Không in thẳng IP LAN đọc từ máy chủ: trước đây «Máy in nội bộ» trống mà phiếu vẫn ra máy LAN
      // của thiết bị khác khi cùng WiFi, sang 3G thì treo — người dùng không biết máy nào đang nhận.
      // Không Agent nào nhận gần đây → vẫn đưa hàng đợi nhưng báo rõ máy + việc cần làm.
      // Nhịp SignalR chỉ có sau 2–4 phút từ lúc mở app → xét thêm lastSeenAt máy chủ, tránh báo nhầm.
      final noAgent = effectiveForceCloud && !kIsWeb && !_receiverSeen(printer);
      debugPrint(
        'Kitchen DBG dispatchKitchenSlip: printer=${printer.name} isSunmi=${printer.isSunmi} '
        'isAgent=$isAgent onSunmiHw=$onSunmiHw canLocal=$canLocal '
        'forceCloud=$effectiveForceCloud preferDirect=$effectivePreferDirect '
        'isDeviceLocal=${printer.isDeviceLocal} noAgent=$noAgent host=${printer.lanHost}',
      );

      // Máy in trong Sunmi: chỉ khi đã cài máy nội bộ Sunmi trên thiết bị này.
      // Chưa cài (dù hardware có in) → cloud cho Agent / máy đã cài.
      if (!effectiveForceCloud &&
          !kIsWeb &&
          printer.isSunmi &&
          onSunmiHw) {
        final role = isCancel
            ? PosLocalPrinterRoles.kitchenVoid
            : PosLocalPrinterRoles.kitchenSlip;
        final ownedLocal = await PosLocalPrintersStore.instance
            .resolveOnDeviceForStorePrinter(
          printer,
          documentRole: role,
          exactPort: true,
        );
        if (ownedLocal != null &&
            ownedLocal.connectionType == PosThermalConnectionType.sunmi) {
          return _printKitchenNativeOnThisDevice(
            printer: printer,
            tableName: tableName,
            isCancel: isCancel,
            lines: lines,
            senderName: senderName,
            sentAt: sentAt,
            orderNo: orderNo,
            showFeedback: showFeedback,
            successTitle: successTitle,
          );
        }
        if (ownedLocal != null) {
          debugPrint(
            'Kitchen DBG: bỏ native Sunmi — ${printer.name} map cổng '
            '${ownedLocal.connectionType} (${ownedLocal.name})',
          );
        }
      }

      // In local trên thiết bị này (USB/BT/LAN nội bộ) khi không force cloud.
      // Cloud/Agent: luôn KitchenSlipJson — payload nhỏ; Agent tự dựng ESC/POS.
      // Trước đây A7 compile EscPos bitmap VN rồi gửi base64: 2+ món rất nặng →
      // Agent USB chậm/timeout → phiếu treo; hủy từng món (payload nhỏ) lại in được.
      if (!effectiveForceCloud && !kIsWeb) {
        final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
        final table = tableName.trim().isEmpty ? 'Bàn' : tableName.trim();
        final sender = senderName.trim().isEmpty ? 'admin' : senderName.trim();
        final code = (orderNo ?? '').trim().isEmpty ? '-' : orderNo!.trim();
        final kitchenDoc = isCancel
            ? PosCloudDocumentTypes.kitchenVoid
            : PosCloudDocumentTypes.kitchenSlip;
        final role = isCancel
            ? PosLocalPrinterRoles.kitchenVoid
            : PosLocalPrinterRoles.kitchenSlip;
        var ownedLocal = await PosLocalPrintersStore.instance
            .resolveOnDeviceForStorePrinter(
          printer,
          documentRole: role,
          exactPort: true,
        );
        // KDS «Làm xong»: máy USB/LAN đã cắm có thể chưa gán vai trò Báo bếp.
        if (ownedLocal == null && preferDirectPrint) {
          final any = await PosLocalPrintersStore.instance
              .resolveForStorePrinter(printer, exactPort: true);
          if (any != null &&
              !any.isLabel &&
              PosLocalPrintersStore.profileAllowsDirectLocal(any)) {
            ownedLocal = any;
          }
        }
        // Tôn trọng feedBeforeCut máy nội bộ — không kẹp compact 2–3 dòng.
        final settings = (ownedLocal?.toThermalSettings() ??
                toThermalSettings(printer))
            .copyWith(openCashDrawer: false);
        final tpl = await PosPrintConfigSession.instance
            .kitchenTemplate(
              isCancel: isCancel,
              force: true,
              paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
            );
        final v2 = PosPrintTemplateRuntime.resolveOrPreset(
          template: tpl,
          documentType: isCancel
              ? PosPrintDocumentTypes.kitchenVoid
              : PosPrintDocumentTypes.kitchenSlip,
          paperSize: settings.paperSize,
          printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
            paperSize: settings.paperSize,
            isSunmi: printer.isSunmi ||
                settings.printerBrand == PosThermalPrinterBrand.sunmi,
            isZywell: settings.printerBrand == PosThermalPrinterBrand.zywell,
          ),
        );
        final output = PosPrintTemplateRuntime.compileKitchenSlip(
          template: v2,
          tableName: table,
          isCancel: isCancel,
          lines: [
            for (final l in lines)
              (
                name: l.productName,
                qty: qtyFmt.format(l.qty),
                unit: l.unitName,
                note: PosPrintTemplateRuntime.kitchenCallNote(l.note, sentAt),
              ),
          ],
          senderName: sender,
          orderNo: code == '-' ? '' : code,
          sentAt: sentAt,
        );
        final bytes = await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
          output: output,
          settings: settings,
        );
        if (ownedLocal != null) {
          final localResult = await dispatchLocalEscPosResult(
            bytes: bytes,
            showFeedback: showFeedback,
            successTitle: successTitle,
            settingsOverride: ownedLocal.toThermalSettings(),
            skipDedup: true,
            documentType: kitchenDoc,
            waitForCompletion: true,
          );
          if (localResult.ok) {
            _clearLocalFail(printer);
            return true;
          }
          // Máy đứt khi đang nhận phiếu: có thể đã in → không đẩy cloud (bếp nhận 2 phiếu). Trả lỗi để
          // phiếu vào hàng chờ phiếu treo mang lý do «có thể đã in», thu ngân tự quyết in lại.
          if (localResult == PosPrintSendResult.maybePrinted) {
            _noteLocalFail(printer, ownedLocal, reason: maybePrintedMessage);
            debugPrint('Kitchen DBG: local maybe-printed ${printer.name} — skip cloud fallback');
            return false;
          }
          _noteLocalFail(printer, ownedLocal);
          // Máy nội bộ không chia sẻ: không thiết bị nào khác in được máy này. Đẩy cloud trước đây sinh lệnh
          // Queued không ai nhận → phiếu treo báo «Không thiết bị nào nhận… bật Chia sẻ», «In lại» xếp lại lệnh
          // cloud đó (vẫn không ai in) mà báo thành công. Trả lỗi → phiếu treo mang máy này, In lại in thẳng.
          if (hasNoCloudRoute(printer)) {
            debugPrint(
              'Kitchen DBG: local fail ${printer.name} — máy nội bộ không chia sẻ, không đẩy cloud',
            );
            return false;
          }
          // Chính máy Agent: không enqueue — job tự claim in lần 2.
          if (isAgent) {
            debugPrint(
              'Kitchen DBG: Agent local fail ${printer.name} — không cloud (tránh trùng)',
            );
            return false;
          }
          if (isServedBySelfAgent(printer)) {
            debugPrint(
              'Kitchen DBG: local fail ${printer.name} — Agent là chính máy này, không đẩy cloud',
            );
            return false;
          }
          debugPrint(
            'Kitchen DBG: on-device local fail ${printer.name} — fallback cloud JSON',
          );
        }
      }

      // Không ai nhận: treo ngay nằm ở [_noteNoReceiver] (sau khi máy chủ đếm 0 thiết bị nhận).

      debugPrint(
        'Kitchen DBG: cloud KitchenSlipJson → ${printer.name} '
        '(${lines.length} món, forceCloud=$effectiveForceCloud)',
      );
      return _enqueueKitchenSlipJson(
        printer: printer,
        tableName: tableName,
        isCancel: isCancel,
        lines: lines,
        senderName: senderName,
        sentAt: sentAt,
        orderNo: orderNo,
        referenceNo: referenceNo,
        retryOfReference: retryOfReference,
        showFeedback: showFeedback,
        waitForCompletion: waitForCompletion,
        onHang: onHang,
        hangAfter: hangAfter,
      );
      },
      documentType: isCancel
          ? PosCloudDocumentTypes.kitchenVoid
          : PosCloudDocumentTypes.kitchenSlip,
      referenceNo: referenceNo,
      printerId: printer.id,
    );
  }

  Future<bool> _printKitchenNativeOnThisDevice({
    required PosStorePrinter printer,
    required String tableName,
    required bool isCancel,
    required List<({
      String productName,
      double qty,
      String? unitName,
      String? note,
    })> lines,
    required String senderName,
    required DateTime sentAt,
    String? orderNo,
    bool showFeedback = true,
    String? successTitle,
  }) async {
    final role = isCancel
        ? PosLocalPrinterRoles.kitchenVoid
        : PosLocalPrinterRoles.kitchenSlip;
    final ownedLocal = await PosLocalPrintersStore.instance
        .resolveOnDeviceForStorePrinter(
      printer,
      documentRole: role,
      exactPort: true,
    );
    final settings = (ownedLocal?.toThermalSettings() ??
            toThermalSettings(printer))
        .copyWith(openCashDrawer: false);
    final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
    final tpl = await PosPrintConfigSession.instance
        .kitchenTemplate(
          isCancel: isCancel,
          force: true,
          paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
        );
    final v2 = PosPrintTemplateRuntime.resolveOrPreset(
      template: tpl,
      documentType: isCancel
          ? PosPrintDocumentTypes.kitchenVoid
          : PosPrintDocumentTypes.kitchenSlip,
      paperSize: settings.paperSize,
      printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
        paperSize: settings.paperSize,
        isSunmi: true,
        isZywell: false,
      ),
    );
    final output = PosPrintTemplateRuntime.compileKitchenSlip(
      template: v2,
      tableName: tableName.trim().isEmpty ? 'Bàn' : tableName.trim(),
      isCancel: isCancel,
      lines: [
        for (final l in lines)
          (
            name: l.productName,
            qty: qtyFmt.format(l.qty),
            unit: l.unitName,
            note: PosPrintTemplateRuntime.kitchenCallNote(l.note, sentAt),
          ),
      ],
      senderName: senderName.trim().isEmpty ? 'admin' : senderName.trim(),
      orderNo: (orderNo ?? '').trim(),
      sentAt: sentAt,
    );
    final ok = await PosPrintTemplateRuntime.printCompiledSunmi(
      output: output,
      settings: settings.copyWith(
        connectionType: PosThermalConnectionType.sunmi,
        printerBrand: PosThermalPrinterBrand.sunmi,
      ),
      kitchenFeed: true,
    );
    if (ok) {
      unawaited(_api.reportPosPrinterHealth(printer.id, status: 'Online'));
      if (showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: successTitle ?? (isCancel ? 'Đã in phiếu hủy bếp' : 'Đã in phiếu bếp'),
          message: printer.name,
        );
      }
      return true;
    }
    unawaited(_api.reportPosPrinterHealth(
      printer.id,
      status: 'Offline',
      errorMessage: 'Sunmi kitchen native failed',
    ));
    if (showFeedback) {
      NotificationOverlayManager().showError(
        title: 'In thất bại',
        message: tr('Máy in ${posPrinterShortName(printer.name)} chưa in được. Kiểm tra máy in đã bật, còn giấy.'),
      );
    }
    return false;
  }

  Future<bool> _enqueueKitchenSlipJson({
    required PosStorePrinter printer,
    required String tableName,
    required bool isCancel,
    required List<({
      String productName,
      double qty,
      String? unitName,
      String? note,
    })> lines,
    required String senderName,
    required DateTime sentAt,
    String? orderNo,
    String? referenceNo,
    String? retryOfReference,
    bool showFeedback = true,
    bool waitForCompletion = true,
    PosPrintHangCallback? onHang,
    Duration hangAfter = hangAfterDefault,
  }) async {
    await ensureListening();
    final payload = jsonEncode({
      'tableName': tableName,
      'isCancel': isCancel,
      'senderName': senderName,
      'orderNo': orderNo ?? '',
      'sentAt': sentAt.toUtc().toIso8601String(),
      'cutPerItem': printer.cutPerItem,
      // In lại / chuyển máy từ hàng chờ: Agent in kèm dấu.
      if (PosPrintTemplateRuntime.currentKitchenReprintTag != null)
        'reprintTag': PosPrintTemplateRuntime.currentKitchenReprintTag,
      // Lượt gọi / ghi chú đơn / số khách / loại đơn — Agent in cùng nội dung với máy gửi.
      if (PosPrintTemplateRuntime.currentKitchenSlipInfo != null)
        'slipInfo': PosPrintTemplateRuntime.currentKitchenSlipInfo!.toJson(),
      'lines': [
        for (final l in lines)
          {
            'productName': l.productName,
            'qty': l.qty,
            if (l.unitName != null && l.unitName!.trim().isNotEmpty)
              'unitName': l.unitName!.trim(),
            'note': PosPrintTemplateRuntime.kitchenCallNote(l.note, sentAt),
            'calledAt': sentAt.toUtc().toIso8601String(),
          },
      ],
    });
    final kitchenDoc = isCancel
        ? PosCloudDocumentTypes.kitchenVoid
        : PosCloudDocumentTypes.kitchenSlip;
    final res = await _api.createPosPrintJob(
      documentType: kitchenDoc,
      payloadFormat: 'KitchenSlipJson',
      payload: payload,
      copies: 1,
      referenceNo: referenceNo,
      // Idempotency server (ReferenceNo + active job) — chống bấm nhiều lần.
      referenceId: null,
      printerId: printer.id,
      retryOfReference: retryOfReference,
    );
    if (res['isSuccess'] == true) {
      _lastFailReason.remove(printer.id.toLowerCase());
    } else {
      _noteSendFail(printer.id, res);
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'Chưa gửi được lệnh in',
          message: _sendFailText(res),
          relatedEntityType: kPosPrintNotifyKind,
        );
      }
      return false;
    }
    final data = res['data'] as Map<String, dynamic>?;
    final jobId = data?['jobId']?.toString() ?? '';
    if (jobId.isEmpty) return false;

    _noteNoReceiver(printer, data, jobId, documentType: kitchenDoc, held: onHang != null);

    await _registerCloudJobForAgent(jobId: jobId, printerId: printer.id);
    if (_shouldToastSent(jobId, showFeedback)) {
      NotificationOverlayManager().show(
        title: isCancel ? 'Đã gửi phiếu hủy bếp' : 'Đã gửi phiếu bếp',
        message: printer.name,
        type: NotificationType.success,
        duration: const Duration(seconds: 3),
        relatedEntityType: kPosPrintNotifyKind,
      );
    }
    if (!waitForCompletion) {
      // Không coi Claimed = OK: web→A6 hay kẹt Claimed rồi STUCK/Busy,
      // toast «đã in» giả + phiếu hủy không ra giấy.
      _armHangWatch(
        jobId: jobId,
        documentType: kitchenDoc,
        printer: printer,
        referenceNo: referenceNo,
        acceptClaimedAsSuccess: false,
        hangAfter: hangAfter,
        onHang: onHang,
      );
      unawaited(
        _waitJob(
          jobId,
          showFeedback: false,
          acceptClaimedAsSuccess: false,
        ).whenComplete(
          () => PosPrintSessionRegistry.clearOutbound(jobId),
        ),
      );
      return true;
    }
    // Phiếu bếp: chỉ Completed mới OK — Claimed sớm dễ để job kẹt rồi reclaim in trùng.
    final outcome = await _waitJob(
      jobId,
      showFeedback: showFeedback,
      acceptClaimedAsSuccess: false,
    );
    PosPrintSessionRegistry.clearOutbound(jobId);
    return outcome.ok;
  }

  Future<bool> _printKdsReadyOnThisDevice({
    required PosStorePrinter printer,
    required String tableName,
    String? areaName,
    String? orderNo,
    required DateTime calledAt,
    required DateTime readyAt,
    required List<({String productName, double qty, DateTime calledAt})> items,
  }) async {
    final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
    var ownedLocal = await PosLocalPrintersStore.instance
        .resolveOnDeviceForStorePrinter(
      printer,
      documentRole: PosLocalPrinterRoles.kitchenSlip,
      exactPort: true,
    );
    if (ownedLocal == null) {
      final any = await PosLocalPrintersStore.instance
          .resolveForStorePrinter(printer, exactPort: true);
      if (any != null &&
          !any.isLabel &&
          PosLocalPrintersStore.profileAllowsDirectLocal(any)) {
        ownedLocal = any;
      }
    }
    final settings = (ownedLocal?.toThermalSettings() ??
            toThermalSettings(printer))
        .copyWith(openCashDrawer: false);
    final paperSize = PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm);
    final output = PosPrintTemplateRuntime.compileKdsReadySlip(
      paperSize: paperSize,
      printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
        paperSize: paperSize,
        isSunmi: printer.isSunmi ||
            settings.printerBrand == PosThermalPrinterBrand.sunmi,
        isZywell: settings.printerBrand == PosThermalPrinterBrand.zywell,
      ),
      tableName: tableName,
      areaName: areaName,
      orderNo: orderNo ?? '',
      calledAt: calledAt,
      readyAt: readyAt,
      lines: [
        for (final it in items)
          (
            name: it.productName,
            qty: qtyFmt.format(it.qty),
            unit: null,
            note: null,
          ),
      ],
    );
    final targetSunmi =
        settings.connectionType == PosThermalConnectionType.sunmi ||
            settings.printerBrand == PosThermalPrinterBrand.sunmi;
    if (targetSunmi && await PosPrinterTransport.isSunmiDevice()) {
      final ok = await PosPrintTemplateRuntime.printCompiledSunmi(
        output: output,
        settings: settings.copyWith(
          connectionType: PosThermalConnectionType.sunmi,
          printerBrand: PosThermalPrinterBrand.sunmi,
        ),
        kitchenFeed: true,
      );
      if (ok) {
        NotificationOverlayManager().showSuccess(
          title: 'Ra món',
          message: printer.name,
        );
      } else {
        NotificationOverlayManager().showError(
          title: 'In thất bại',
          message: tr('Máy in ${posPrinterShortName(printer.name)} chưa in được. Kiểm tra máy in đã bật, còn giấy.'),
        );
      }
      return ok;
    }
    final bytes = await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
      output: output,
      settings: settings,
    );
    if (ownedLocal != null) {
      return dispatchLocalEscPos(
        bytes: bytes,
        showFeedback: true,
        successTitle: 'Ra món',
        settingsOverride: ownedLocal.toThermalSettings(),
        skipDedup: true,
        documentType: PosCloudDocumentTypes.kitchenSlip,
      );
    }
    final sent = (await _sendLocal(settings, bytes)).ok;
    if (sent) {
      NotificationOverlayManager().showSuccess(
        title: 'Ra món',
        message: printer.name,
      );
    } else {
      NotificationOverlayManager().showError(
        title: 'In thất bại',
        message: tr('Máy in ${posPrinterShortName(printer.name)} chưa in được. Kiểm tra máy in đã bật, còn giấy.'),
      );
    }
    return sent;
  }

  /// Phiếu ra món / trả món KDS — mẫu PHIẾU RA MÓN.
  /// [lines] gom nhiều món cùng bàn thành 1 phiếu.
  Future<bool> dispatchKdsReadySlip({
    required PosStorePrinter printer,
    required String tableName,
    String? areaName,
    String? orderNo,
    DateTime? readyAt,
    /// Một món (tương thích cũ) — dùng khi [lines] rỗng.
    String? productName,
    double qty = 1,
    DateTime? calledAt,
    List<({String productName, double qty, DateTime calledAt})> lines = const [],
  }) async {
    final at = readyAt ?? DateTime.now();
    final items = lines.isNotEmpty
        ? lines
        : [
            if ((productName ?? '').trim().isNotEmpty)
              (
                productName: productName!.trim(),
                qty: qty,
                calledAt: calledAt ?? at,
              ),
          ];
    if (items.isEmpty) return false;

    DateTime earliest = items.first.calledAt;
    for (final it in items) {
      if (it.calledAt.isBefore(earliest)) earliest = it.calledAt;
    }

    // Luôn in mẫu PHIẾU RA MÓN trên máy này trước — không dùng phiếu báo chế biến.
    if (!kIsWeb) {
      final localOk = await _printKdsReadyOnThisDevice(
        printer: printer,
        tableName: tableName.trim().isEmpty ? 'Bàn' : tableName.trim(),
        areaName: areaName,
        orderNo: orderNo,
        calledAt: earliest,
        readyAt: at,
        items: items,
      );
      if (localOk) return true;
    }

    final first = items.first;
    final payload = jsonEncode({
      'kind': 'kdsReady',
      'productName': first.productName,
      'qty': first.qty,
      'tableName': tableName,
      'areaName': areaName ?? '',
      'calledAt': earliest.toUtc().toIso8601String(),
      'readyAt': at.toUtc().toIso8601String(),
      'orderNo': orderNo ?? '',
      'senderName': 'KDS',
      'isCancel': false,
      'sentAt': at.toUtc().toIso8601String(),
      'lines': [
        for (final it in items)
          {
            'productName': it.productName,
            'qty': it.qty,
            'calledAt': it.calledAt.toUtc().toIso8601String(),
            'note': 'Gọi ${_hhmm(it.calledAt)} · Ra ${_hhmm(at)}',
          },
      ],
    });
    await ensureListening();
    final res = await _api.createPosPrintJob(
      documentType: PosCloudDocumentTypes.kitchenSlip,
      payloadFormat: 'KitchenSlipJson',
      payload: payload,
      copies: 1,
      referenceNo: _kdsCutRef(
        'kds|$tableName|${items.map((e) => e.productName).join('+')}',
        0,
        '${at.millisecondsSinceEpoch}',
      ),
      printerId: printer.id,
    );
    if (res['isSuccess'] != true) return false;
    final data = res['data'] as Map<String, dynamic>?;
    final jobId = data?['jobId']?.toString() ?? '';
    if (jobId.isEmpty) return false;
    await _registerCloudJobForAgent(jobId: jobId, printerId: printer.id);
    unawaited(
      _waitJob(
        jobId,
        showFeedback: false,
        acceptClaimedAsSuccess: false,
      ).whenComplete(
        () => PosPrintSessionRegistry.clearOutbound(jobId),
      ),
    );
    return true;
  }

  /// In trực tiếp trên thiết bị Agent (máy in gắn tại đây).
  Future<bool> _printDirectOnStorePrinter({
    required PosStorePrinter printer,
    required List<int> bytes,
    required int copies,
    String? referenceNo,
    bool showFeedback = true,
    String? successTitle,
  }) async {
    // Giống Agent: ưu tiên cấu hình máy nội bộ (id hoặc khớp cổng USB/BT/LAN).
    final local =
        await PosLocalPrintersStore.instance.resolveForStorePrinter(printer, exactPort: true);
    final settings = local != null
        ? local.toThermalSettings()
        : toThermalSettings(printer);
    final ref = referenceNo?.trim() ?? '';

    if (showFeedback) {
      NotificationOverlayManager().show(
        title: 'Đã nhận lệnh in',
        message: ref.isNotEmpty
            ? 'Đơn $ref — đang in trên ${printer.name}…'
            : 'Đang in trên ${printer.name}…',
        duration: const Duration(seconds: 4),
      );
    }

    // Tôn trọng feed cấu hình máy (không ép 4 dòng riêng cho Sunmi).
    final sunmiFeed = settings.resolvedFeedBeforeCut;

    var ok = true;
    // Tem TSPL đã có PRINT trong payload — không nhân bản theo copies job.
    final effectiveCopies = printer.isLabelPrinter ? 1 : copies.clamp(1, 10);
    for (var i = 0; i < effectiveCopies; i++) {
      final sent = await PosPrinterTransport.send(
        connectionType: settings.connectionType,
        bluetoothAddress: settings.bluetoothAddress,
        lanHost: settings.lanHost,
        lanPort: settings.lanPort,
        usbDeviceName: settings.usbDeviceName,
        bytes: bytes,
        sunmiFeedLines: sunmiFeed,
      );
      if (!sent) {
        ok = false;
        break;
      }
    }

    if (ok) {
      unawaited(_api.reportPosPrinterHealth(printer.id, status: 'Online'));
      if (showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: successTitle ?? 'In xong',
          message: ref.isNotEmpty
              ? 'Đơn $ref — ${printer.name}'
              : printer.name,
        );
      }
      return true;
    }

    unawaited(_api.reportPosPrinterHealth(
      printer.id,
      status: 'Offline',
      errorMessage: 'Không kết nối được máy in',
    ));
    if (showFeedback) {
      NotificationOverlayManager().showError(
        title: 'In thất bại',
        message: tr('Máy in ${posPrinterShortName(printer.name)} chưa in được. Kiểm tra máy in đã bật, còn giấy.'),
      );
    }
    return false;
  }

  /// In trực tiếp trên thiết bị này (Thiết lập máy in nhiệt — LAN/BT/USB cục bộ).
  ///
  /// Nếu [documentRole] có: in tới **tất cả** máy nội bộ mang vai trò đó.
  /// Không có role: dùng [settingsOverride] hoặc singleton legacy.
  Future<bool> dispatchLocalEscPos({
    required List<int> bytes,
    int copies = 1,
    bool showFeedback = true,
    String? successTitle,
    PosThermalPrinterSettings? settingsOverride,
    String? documentType,
    String? documentRole,
    String? referenceId,
    String? referenceNo,
    bool skipDedup = false,
    bool waitForCompletion = true,
  }) async =>
      (await dispatchLocalEscPosResult(
        bytes: bytes,
        copies: copies,
        showFeedback: showFeedback,
        successTitle: successTitle,
        settingsOverride: settingsOverride,
        documentType: documentType,
        documentRole: documentRole,
        referenceId: referenceId,
        referenceNo: referenceNo,
        skipDedup: skipDedup,
        waitForCompletion: waitForCompletion,
      ))
          .ok;

  /// Như [dispatchLocalEscPos] nhưng trả [PosPrintSendResult]: [PosPrintSendResult.maybePrinted] = máy đứt
  /// giữa chừng khi đang nhận phiếu — bên gọi KHÔNG được tự in lại ở máy khác / cloud (phiếu treo).
  Future<PosPrintSendResult> dispatchLocalEscPosResult({
    required List<int> bytes,
    int copies = 1,
    bool showFeedback = true,
    String? successTitle,
    PosThermalPrinterSettings? settingsOverride,
    String? documentType,
    String? documentRole,
    String? referenceId,
    String? referenceNo,
    bool skipDedup = false,
    bool waitForCompletion = true,
  }) async {
    if (kIsWeb) return PosPrintSendResult.notSent;

    if (!skipDedup &&
        documentType != null &&
        PosPrintDedup.shouldSkip(
          documentType: documentType,
          referenceId: referenceId,
          referenceNo: referenceNo,
        )) {
      if (showFeedback) _notifyPrintDedupSkip();
      return PosPrintSendResult.printed;
    }
    final result = await _dispatchLocalEscPosCore(
      bytes: bytes,
      copies: copies,
      showFeedback: showFeedback,
      successTitle: successTitle,
      settingsOverride: settingsOverride,
      documentType: documentType,
      documentRole: documentRole,
      waitForCompletion: waitForCompletion,
    );
    // Khóa chống trùng không gắn máy in: in lỗi mà giữ khóa thì máy bếp dự phòng
    // (vòng thử kế tiếp) bị coi «trùng» và phiếu mất im lặng.
    if (!result.ok && !skipDedup && documentType != null) {
      PosPrintDedup.release(
        documentType: documentType,
        referenceId: referenceId,
        referenceNo: referenceNo,
      );
    }
    return result;
  }

  /// Câu lỗi khi máy in nội bộ đứt giữa chừng lúc đang nhận phiếu (dùng chung với lệnh cloud mất liên lạc).
  static const maybePrintedMessage =
      'Máy in mất liên lạc khi đang in — phiếu CÓ THỂ đã ra giấy. Kiểm tra máy in / bếp trước khi in lại.';

  void _notifyMaybePrinted() {
    NotificationOverlayManager().showWarning(
      title: 'Phiếu có thể đã in',
      message: maybePrintedMessage,
      relatedEntityType: kPosPrintNotifyKind,
      duration: const Duration(seconds: 6),
    );
  }

  Future<PosPrintSendResult> _dispatchLocalEscPosCore({
    required List<int> bytes,
    required int copies,
    required bool showFeedback,
    String? successTitle,
    PosThermalPrinterSettings? settingsOverride,
    String? documentType,
    String? documentRole,
    required bool waitForCompletion,
  }) async {
    final role = documentRole ?? documentType;
    if (settingsOverride == null && role != null && role.isNotEmpty) {
      return dispatchLocalEscPosByRoleResult(
        role: role,
        bytes: bytes,
        copies: copies,
        showFeedback: showFeedback,
        successTitle: successTitle,
        waitForCompletion: waitForCompletion,
      );
    }

    final local = settingsOverride ?? await PosThermalPrinterSettings.load();
    if (!local.enabled) return PosPrintSendResult.notSent;

    Future<PosPrintSendResult> run() async {
      for (var c = 0; c < copies.clamp(1, 10); c++) {
        var r = await _sendLocal(local, bytes);
        // Liên sau lỗi: liên trước đã ra giấy — in lại chỗ khác là thừa bản.
        if (!r.ok && c > 0) r = PosPrintSendResult.maybePrinted;
        if (!r.ok) {
          if (showFeedback) {
            if (r == PosPrintSendResult.maybePrinted) {
              _notifyMaybePrinted();
            } else {
              NotificationOverlayManager().showError(
                title: 'In thất bại',
                message: tr((local.connectionType == PosThermalConnectionType.usb
                        ? PosPrinterTransport.lastWindowsError
                        : null) ??
                    'Không kết nối được máy in của máy này. Kiểm tra máy in đã bật, còn giấy.'),
              );
            }
          }
          return r;
        }
      }
      if (showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: successTitle ?? 'Đã in xong',
          message: tr('Máy in trên máy này'),
        );
      }
      return PosPrintSendResult.printed;
    }

    if (!waitForCompletion) {
      return run();
    }
    return run();
  }

  /// In tới mọi máy nội bộ có [role] (SaleInvoice / KitchenSlip / StockIssue…).
  Future<bool> dispatchLocalEscPosByRole({
    required String role,
    required List<int> bytes,
    int copies = 1,
    bool showFeedback = true,
    String? successTitle,
    bool waitForCompletion = true,
  }) async =>
      (await dispatchLocalEscPosByRoleResult(
        role: role,
        bytes: bytes,
        copies: copies,
        showFeedback: showFeedback,
        successTitle: successTitle,
        waitForCompletion: waitForCompletion,
      ))
          .ok;

  /// Như [dispatchLocalEscPosByRole]; máy đứt giữa chừng ([PosPrintSendResult.maybePrinted]) thì dừng,
  /// không thử máy cùng vai trò kế tiếp (phiếu có thể đã ra ở máy đầu).
  Future<PosPrintSendResult> dispatchLocalEscPosByRoleResult({
    required String role,
    required List<int> bytes,
    int copies = 1,
    bool showFeedback = true,
    String? successTitle,
    bool waitForCompletion = true,
  }) async {
    if (kIsWeb) return PosPrintSendResult.notSent;
    final printers = await PosLocalPrintersStore.instance.forRole(role);
    if (printers.isEmpty) {
      // Không fallback singleton — tránh máy chỉ hóa đơn vẫn nhận báo bếp.
      return PosPrintSendResult.notSent;
    }

    Future<PosPrintSendResult> run() async {
      var anyOk = false;
      var maybe = false;
      for (final p in printers) {
        var printerOk = false;
        for (var c = 0; c < copies.clamp(1, 10); c++) {
          final r = await _sendLocal(p.toThermalSettings(), bytes);
          if (r.ok) printerOk = true;
          if (r == PosPrintSendResult.maybePrinted) {
            maybe = true;
            break;
          }
        }
        if (printerOk) {
          // Một máy đủ — tránh in đôi khi nhiều profile cùng role.
          anyOk = true;
          break;
        }
        if (maybe) break;
      }
      if (!anyOk && maybe) {
        if (showFeedback) _notifyMaybePrinted();
        return PosPrintSendResult.maybePrinted;
      }
      if (!anyOk && showFeedback) {
        NotificationOverlayManager().showError(
          title: 'In thất bại',
          message: tr('Không kết nối được máy in của máy này. Kiểm tra máy in đã bật, còn giấy.'),
        );
      } else if (anyOk && showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: successTitle ?? 'Đã in xong',
          message: tr('Máy in trên máy này'),
        );
      }
      return anyOk ? PosPrintSendResult.printed : PosPrintSendResult.notSent;
    }

    if (!waitForCompletion) {
      // Luôn await — soft-OK (unawaited+true) gây lúc in lúc không.
      return run();
    }
    return run();
  }

  /// In theo máy gán sản phẩm: nếu là máy nội bộ trên thiết bị này → local;
  /// ngược lại trả false để caller đi cloud/agent.
  Future<bool> dispatchLocalEscPosForStorePrinterId({
    required String storePrinterId,
    required List<int> bytes,
    int copies = 1,
    bool showFeedback = false,
  }) async {
    final p =
        await PosLocalPrintersStore.instance.byStorePrinterId(storePrinterId);
    if (p == null) return false;
    return dispatchLocalEscPos(
      bytes: bytes,
      copies: copies,
      showFeedback: showFeedback,
      settingsOverride: p.toThermalSettings(),
      skipDedup: true,
    );
  }

  Future<PosPrintSendResult> _sendLocal(PosThermalPrinterSettings settings, List<int> bytes) async {
    if (settings.connectionType == PosThermalConnectionType.usb) {
      final resolved =
          await PosPrinterReadiness.resolveUsbForPrint(settings.usbDeviceName);
      if (resolved == null) {
        debugPrint(
          'Local print blocked: usb không khớp cổng '
          '(usb=${settings.usbDeviceName})',
        );
        return PosPrintSendResult.notSent;
      }
      if (!resolved.hasPermission) {
        final granted = await PosUsbPrinter.requestPermission(resolved);
        if (!granted) return PosPrintSendResult.notSent;
      }
      final up = await PosUsbPrinter.probeDevice(
        stableId: resolved.stableId,
        deviceName: resolved.deviceName,
        vendorId: resolved.vendorId,
        productId: resolved.productId,
        serialNumber: resolved.serialNumber,
      );
      if (!up) {
        debugPrint(
          'Local print blocked: usb open/claim fail ${resolved.displayName}',
        );
        return PosPrintSendResult.notSent;
      }
      return PosPrinterTransport.sendWithResult(
        connectionType: settings.connectionType,
        bluetoothAddress: settings.bluetoothAddress,
        lanHost: settings.lanHost,
        lanPort: settings.lanPort,
        usbDeviceName: resolved.savedRef,
        usbStableId: resolved.stableId,
        usbVendorId: resolved.vendorId,
        usbProductId: resolved.productId,
        usbSerial: resolved.serialNumber,
        bytes: bytes,
        sunmiFeedLines: settings.resolvedFeedBeforeCut,
      );
    }
    if (settings.connectionType == PosThermalConnectionType.sunmi) {
      final usbList = await PosPrinterReadiness.listUsbDevices();
      final up = await PosPrinterReadiness.probePort(
        connectionType: settings.connectionType,
        usbDeviceName: settings.usbDeviceName,
        lanHost: settings.lanHost,
        lanPort: settings.lanPort,
        bluetoothAddress: settings.bluetoothAddress,
        usbList: usbList,
      );
      if (!up) {
        debugPrint('Local print blocked: sunmi mat ket noi');
        return PosPrintSendResult.notSent;
      }
    }
    return PosPrinterTransport.sendWithResult(
      connectionType: settings.connectionType,
      bluetoothAddress: settings.bluetoothAddress,
      lanHost: settings.lanHost,
      lanPort: settings.lanPort,
      usbDeviceName: settings.usbDeviceName,
      bytes: bytes,
      sunmiFeedLines: settings.resolvedFeedBeforeCut,
    );
  }

  Future<_JobOutcome> _waitJob(
    String jobId, {
    bool showFeedback = true,
    bool acceptClaimedAsSuccess = true,
  }) async {
    final completer = Completer<_JobOutcome>();
    _pendingJobs[jobId] = completer;
    _acceptClaimedByJob[jobId] = acceptClaimedAsSuccess;
    _showFeedbackByJob[jobId] = showFeedback;

    // Trình duyệt đã in thẳng qua Agent cùng máy: giấy đã ra, không có gì để chờ.
    if (PosLocalAgentBridge.instance.isLocalDone(jobId)) {
      _finishJob(jobId, const _JobOutcome(true, null), showFeedback: showFeedback);
      return completer.future;
    }

    // Không thiết bị nào nhận máy in này: không bắt chờ đủ 120 s mới báo lỗi.
    final noReceiver = _noReceiverJobs[jobId];
    Timer(noReceiver != null ? noReceiverHangAfter : _jobTimeout, () {
      if (!completer.isCompleted) {
        // Soft-timeout: nếu Agent đã nhận (Claimed/Printing) thì coi OK —
        // tránh báo lỗi sau khi giấy đã ra mà Complete chậm.
        unawaited(() async {
          String? status;
          try {
            status = posPrintJobStatusOf(await _api.getPosPrintJob(jobId));
            if (status == 'Completed' ||
                (acceptClaimedAsSuccess &&
                    (status == 'Claimed' || status == 'Printing'))) {
              _finishJob(
                jobId,
                const _JobOutcome(true, null),
                showFeedback: showFeedback,
              );
              return;
            }
          } catch (_) {
            status = null;
          }
          if (!completer.isCompleted) {
            _finishJob(
              jobId,
              _JobOutcome(
                false,
                // Không hỏi được máy chủ ≠ không ai nhận lệnh: lệnh có thể đã in — nói rõ để thu ngân
                // kiểm tra máy in trước khi in lại (tránh in trùng).
                status == null
                    ? 'Mất mạng nên chưa biết kết quả, phiếu có thể đã ra giấy. Xem máy in trước khi in lại.'
                    : noReceiver ??
                        'Thiết bị cắm máy in chưa nhận lệnh sau 2 phút. Kiểm tra thiết bị đó đang mở SBOX, có mạng rồi in lại.',
              ),
              showFeedback: showFeedback,
            );
          }
        }());
      }
    });

    unawaited(_pollJobUntilDone(
      jobId,
      showFeedback: showFeedback,
      acceptClaimedAsSuccess: acceptClaimedAsSuccess,
    ));
    return completer.future;
  }

  Future<void> _pollJobUntilDone(
    String jobId, {
    bool showFeedback = true,
    bool acceptClaimedAsSuccess = true,
  }) async {
    for (var i = 0; i < 24; i++) {  // 24 × 5s = 120s, match _jobTimeout
      if (!_pendingJobs.containsKey(jobId)) return;
      await Future<void>.delayed(const Duration(seconds: 5));
      if (!_pendingJobs.containsKey(jobId)) return;
      try {
        final res = await _api.getPosPrintJob(jobId);
        if (res['isSuccess'] != true || res['data'] is! Map) continue;
        final data = res['data'] as Map;
        final status = data['status']?.toString() ?? '';
        if (status == 'Completed') {
          _finishJob(
            jobId,
            const _JobOutcome(true, null),
            showFeedback: showFeedback,
          );
        } else if (status == 'Cancelled') {
          final err = data['errorMessage']?.toString();
          if (_isNothingPrintedCancel(data['errorCode']?.toString())) {
            _finishJob(
              jobId,
              const _JobOutcome(false, _queueExpiredMessage),
              showFeedback: true,
            );
            continue;
          }
          _cancelledJobs.add(jobId);
          _finishJob(
            jobId,
            _JobOutcome(false, err ?? 'Lệnh in đã bị hủy phía máy chủ',
                isCancelled: true),
            showFeedback: showFeedback,
          );
        } else if (status == 'Failed' || status == 'Expired') {
          final err = data['errorMessage']?.toString();
          _finishJob(
            jobId,
            _JobOutcome(false, err ?? status),
            showFeedback: showFeedback,
          );
        } else if (acceptClaimedAsSuccess &&
            (status == 'Claimed' || status == 'Printing')) {
          // Agent đã nhận — coi thành công ngay (không chờ i>=2 ~15s).
          _finishJob(
            jobId,
            const _JobOutcome(true, null),
            showFeedback: showFeedback,
          );
        }
      } catch (_) {}
    }
  }

  Future<bool> dispatchLabelJobs({
    required List<List<int>> jobs,
    String? referenceNo,
    bool showFeedback = true,
    bool skipDedup = true,
  }) async {
    if (jobs.isEmpty) return false;
    for (var i = 0; i < jobs.length; i++) {
      final ok = await dispatchEscPos(
        documentType: PosCloudDocumentTypes.barcodeLabel,
        bytes: jobs[i],
        referenceNo: referenceNo,
        showFeedback: showFeedback && i == jobs.length - 1,
        successTitle: 'In tem thành công',
        skipDedup: skipDedup,
        // Không coi Claimed = OK — tem USB/TSPL hay kẹt rồi timeout.
        waitForCompletion: false,
        acceptClaimedAsSuccess: false,
      );
      if (!ok) return false;
    }
    return true;
  }

  /// [forceRemote]: bỏ qua in native cục bộ — gửi cloud như máy thu ngân (Oppo).

  /// In thử mẫu V2 qua Agent (Sunmi native / ESC) — gửi đúng draft editor.
  Future<bool> dispatchTemplatePreview({
    required PosPrintTemplateV2 template,
    required PosStorePrinter printer,
    required Map<String, String> data,
    List<Map<String, String>> lineItems = const [],
    String mode = 'sale',
    Map<String, dynamic>? kitchen,
    bool kitchenFeed = false,
    bool showFeedback = true,
    String? successTitle,
  }) async {
    await ensureListening();
    final hasCloud = await refreshConfig();

    // Cổng local trên máy này → in thẳng, không qua cloud.
    if (!kIsWeb && await _canDispatchLocallyNow(printer)) {
      final settings = toThermalSettings(printer).copyWith(
        enabled: true,
        paperSize: template.paperSize,
      );
      late final PosPrintCompiledOutput output;
      if (mode == 'kitchenSlip') {
        final km = kitchen ?? {};
        final linesRaw = km['lines'];
        final lines = <({String name, String qty, String? unit, String? note})>[];
        if (linesRaw is List) {
          for (final e in linesRaw) {
            if (e is! Map) continue;
            lines.add((
              name: e['name']?.toString() ?? '',
              qty: e['qty']?.toString() ?? '1',
              unit: e['unit']?.toString(),
              note: e['note']?.toString(),
            ));
          }
        }
        output = PosPrintTemplateRuntime.compileKitchenSlip(
          template: template,
          tableName: km['tableName']?.toString() ?? 'Bàn',
          isCancel: km['isCancel'] == true,
          lines: lines,
          senderName: km['senderName']?.toString() ?? 'NV',
          orderNo: km['orderNo']?.toString() ?? 'DH0001',
          sentAt: DateTime.now(),
        );
      } else {
        output = PosPrintTemplateCompiler.compile(
          template: template,
          data: data,
          lineItems: lineItems,
          // In thử: QR mẫu như khung xem trước của trình soạn.
          vietQrImageUrl: 'sample',
        );
      }
      if (printer.isSunmi && await PosPrinterTransport.isSunmiDevice()) {
        return PosPrintTemplateRuntime.printCompiledSunmi(
          output: output,
          settings: settings.copyWith(
            connectionType: PosThermalConnectionType.sunmi,
            printerBrand: PosThermalPrinterBrand.sunmi,
          ),
          kitchenFeed: kitchenFeed || mode == 'kitchenSlip',
        );
      }
      final bytes = await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
        output: output,
        settings: settings,
      );
      return _printDirectOnStorePrinter(
        printer: printer,
        bytes: bytes,
        copies: 1,
        showFeedback: showFeedback,
        successTitle: successTitle ?? 'In thử',
      );
    }

    if (!hasCloud) {
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'In thử thất bại',
          message: tr('Quán chưa có máy in dùng chung. Cài ở Thiết lập SBOX › Máy in.'),
        );
      }
      return false;
    }

    final payload = jsonEncode({
      'templateContent': PosPrintTemplateV2Codec.encode(template),
      'documentType': template.documentType,
      'paperSize': template.paperSize,
      'mode': mode,
      'data': data,
      'lineItems': lineItems,
      if (kitchen != null) 'kitchen': kitchen,
      'kitchenFeed': kitchenFeed || mode == 'kitchenSlip',
    });

    final res = await _api.createPosPrintJob(
      documentType: template.documentType,
      payloadFormat: 'TemplatePreviewJson',
      payload: payload,
      copies: 1,
      referenceNo: 'TPL-${DateTime.now().millisecondsSinceEpoch}',
      printerId: printer.id,
    );
    if (res['isSuccess'] != true) {
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'Chưa gửi được lệnh in',
          message: _sendFailText(res),
        );
      }
      return false;
    }
    final jobData = res['data'] as Map<String, dynamic>?;
    final jobId = jobData?['jobId']?.toString() ?? '';
    if (jobId.isEmpty) return false;

    _noteNoReceiver(printer, jobData, jobId, documentType: template.documentType);

    await _registerCloudJobForAgent(jobId: jobId, printerId: printer.id);
    _armHangWatch(
      jobId: jobId,
      documentType: template.documentType,
      printer: printer,
      referenceNo: 'TPL',
      acceptClaimedAsSuccess: false,
    );
    if (_shouldToastSent(jobId, showFeedback)) {
      NotificationOverlayManager().show(
        title: successTitle ?? 'In thử',
        message: tr('Đã gửi bản in thử tới ${printer.name}'),
        type: NotificationType.success,
        duration: const Duration(seconds: 3),
      );
    }
    unawaited(
      _waitJob(
        jobId,
        showFeedback: false,
        acceptClaimedAsSuccess: false,
      ).whenComplete(
        () => PosPrintSessionRegistry.clearOutbound(jobId),
      ),
    );
    return true;
  }

  Future<bool> testPrinter(
    PosStorePrinter printer, {
    bool forceRemote = false,
  }) async {
    if (printer.isLabelPrinter) {
      final settings = toLabelSettings(printer);
      // A7 «Test qua cloud» / không gắn USB tem → đẩy Agent (TSPL), không in local.
      if (!forceRemote && await _canDispatchLocallyNow(printer)) {
        return PosLabelPrinterService.testPrint(settings);
      }
      final bytes = await PosLabelPrinterService.buildTestBytes(settings);
      if (bytes == null || bytes.isEmpty) return false;
      return dispatchEscPos(
        documentType: PosCloudDocumentTypes.barcodeLabel,
        bytes: bytes,
        printerId: printer.id,
        referenceNo: 'TEST-LABEL-${DateTime.now().millisecondsSinceEpoch}',
        showFeedback: true,
        successTitle: 'Test tem OK',
        skipDedup: true,
        forceCloud: forceRemote,
      );
    }

    // Sunmi trên chính máy → native chỉ khi đã cài máy in nội bộ.
    if (!forceRemote &&
        printer.isSunmi &&
        await _canDispatchLocallyNow(printer) &&
        await PosPrinterTransport.isSunmiDevice()) {
      final settings = toThermalSettings(printer);
      final ok = await PosSunmiNativePrint.printTest(
        storeLabel: printer.name,
        feedLines: settings.resolvedFeedBeforeCut,
        paperWidthMm: settings.paperWidthMm,
      );
      if (ok) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã in thử',
          message: printer.name,
        );
      }
      return ok;
    }

    // Chip Sunmi (Oppo / hoặc «Test qua cloud» trên V2s) → JSON native trên Agent.
    // Tránh ESC/POS (lỗi font / in ra lệnh ESC @… / lần 2 bị dedup).
    if (printer.isSunmi) {
      return _enqueueTestPrintJson(
        printer: printer,
        forceCloud: forceRemote,
        showFeedback: true,
      );
    }

    final settings = toThermalSettings(printer);
    final bytes = await PosThermalPrinterService.buildTestEscPosBytes(settings);

    return dispatchEscPos(
      documentType: PosCloudDocumentTypes.saleInvoice,
      bytes: bytes,
      printerId: printer.id,
      referenceNo: 'TEST-${DateTime.now().millisecondsSinceEpoch}',
      showFeedback: true,
      successTitle: 'Đã in thử',
      skipDedup: true,
      forceCloud: forceRemote,
    );
  }

  /// Test in Sunmi qua cloud — Agent in native UTF-8.
  Future<bool> _enqueueTestPrintJson({
    required PosStorePrinter printer,
    bool forceCloud = false,
    bool showFeedback = true,
  }) async {
    await ensureListening();
    final hasCloud = await refreshConfig();

    // Agent trên chính máy + đã cài Sunmi nội bộ + không forceCloud → native.
    if (!forceCloud &&
        printer.isSunmi &&
        await _canDispatchLocallyNow(printer) &&
        await PosPrinterTransport.isSunmiDevice()) {
      final settings = toThermalSettings(printer);
      final ok = await PosSunmiNativePrint.printTest(
        storeLabel: printer.name,
        feedLines: settings.resolvedFeedBeforeCut,
        paperWidthMm: settings.paperWidthMm,
      );
      if (ok && showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã in thử',
          message: printer.name,
        );
      }
      return ok;
    }

    if (!hasCloud) {
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'In thử thất bại',
          message: tr('Quán chưa có máy in dùng chung. Cài ở Thiết lập SBOX › Máy in.'),
        );
      }
      return false;
    }

    final settings = toThermalSettings(printer);
    final refNo = 'TEST-${DateTime.now().millisecondsSinceEpoch}';
    final payload = jsonEncode({
      'storeLabel': printer.name,
      'paperWidthMm': settings.paperWidthMm,
      'feedLines': settings.resolvedFeedBeforeCut,
    });

    // Trên chính máy Agent (V2s): pause claim NGAY trước khi tạo job —
    // tránh SignalR/timer claim + in song song với nhánh in nội bộ bên dưới
    // (in ra 2 bản cùng lúc).
    final localTestOnAgent = await PosPrintRole.isAgentForPrinter(printer.id);
    if (localTestOnAgent) {
      PosPrintAgentService.instance.pauseClaims();
    }

    var res = await _api.createPosPrintJob(
      documentType: PosCloudDocumentTypes.saleInvoice,
      payloadFormat: 'TestPrintJson',
      payload: payload,
      copies: 1,
      referenceNo: refNo,
      printerId: printer.id,
    );

    // Server cũ chưa có TestPrintJson → EscPos; Agent Sunmi vẫn in native theo prefix TEST-.
    if (res['isSuccess'] != true) {
      final bytes =
          await PosThermalPrinterService.buildTestEscPosBytes(settings);
      res = await _api.createPosPrintJob(
        documentType: PosCloudDocumentTypes.saleInvoice,
        payloadFormat: 'EscPosBase64',
        payload: base64Encode(bytes),
        copies: 1,
        referenceNo: refNo,
        printerId: printer.id,
      );
    }
    if (res['isSuccess'] != true) {
      if (localTestOnAgent) PosPrintAgentService.instance.resumeClaims();
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'Chưa gửi được lệnh in',
          message: _sendFailText(res),
        );
      }
      return false;
    }

    final data = res['data'] as Map<String, dynamic>?;
    final jobId = data?['jobId']?.toString() ?? '';
    if (jobId.isEmpty) {
      if (localTestOnAgent) PosPrintAgentService.instance.resumeClaims();
      return false;
    }

    // Trên chính máy Agent (V2s): tự claim + in native ngay.
    // Không chờ SignalR/timer — hay bị kẹt Claimed khiến «test cloud không ra».
    if (localTestOnAgent) {
      return _completeCloudTestOnLocalAgent(
        jobId: jobId,
        printer: printer,
        settings: settings,
        showFeedback: showFeedback,
      );
    }

    // Không hủy job khi heartbeat DB lệch — Agent vẫn Claim được (demopos). Người bấm đang chờ kết quả: báo một lần ở cuối.
    _noteNoReceiver(printer, data, jobId, documentType: PosCloudDocumentTypes.saleInvoice, held: showFeedback);

    await _registerCloudJobForAgent(jobId: jobId, printerId: printer.id);
    _jobMeta[jobId] = _JobFeedbackMeta(
      referenceNo: 'TEST',
      printerName: printer.name,
    );

    if (_shouldToastSent(jobId, showFeedback)) {
      NotificationOverlayManager().show(
        title: 'Đã gửi lệnh in',
        message: tr('Đã gửi bản in thử tới ${printer.name}'),
        type: NotificationType.success,
        duration: const Duration(seconds: 3),
      );
    }

    final outcome = await _waitJob(
      jobId,
      showFeedback: showFeedback,
      acceptClaimedAsSuccess: false,
    );
    PosPrintSessionRegistry.clearOutbound(jobId);
    return outcome.ok;
  }

  /// V2s vừa là máy gửi vừa là Agent — in ngay, claim/complete nhanh (không chờ 5–10s).
  Future<bool> _completeCloudTestOnLocalAgent({
    required String jobId,
    required PosStorePrinter printer,
    required PosThermalPrinterSettings settings,
    bool showFeedback = true,
  }) async {
    final agent = PosPrintAgentService.instance;
    // Heartbeat nhẹ — không refresh toàn bộ máy in.
    await agent.forceRegister(refreshPrinters: false);
    if (!agent.isRegistered || agent.agentId == null) {
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'In thử thất bại',
          message: agent.lastRegisterError ??
              posPrintShareFirstMessage,
        );
      }
      return false;
    }

    final agentId = agent.agentId!;
    bool sameId(String a, String b) =>
        a.trim().toLowerCase() == b.trim().toLowerCase();

    agent.pauseClaims();
    try {
      // In native trước — người dùng thấy giấy ngay (~1s).
      final ok = await PosSunmiNativePrint.printTest(
        storeLabel: printer.name,
        feedLines: settings.resolvedFeedBeforeCut,
        paperWidthMm: settings.paperWidthMm,
      );
      if (!ok) {
        await _api.failPosPrintJob(
          jobId,
          agentId,
          errorCode: 'PRINT_FAILED',
          errorMessage: 'Sunmi native test thất bại',
        );
        if (showFeedback) {
          NotificationOverlayManager().showError(
            title: 'In thử thất bại',
            message: tr('Máy in sẵn của máy Sunmi chưa in được. Kiểm tra giấy, nắp máy in rồi thử lại.'),
          );
        }
        return false;
      }

      // Claim đúng job test — KHÔNG claimNext generic (tránh fail SUPERSEDED
      // đè hóa đơn/phiếu bếp đang chờ → sót bill).
      Map<String, dynamic>? claimed;
      for (var i = 0; i < 5 && claimed == null; i++) {
        final byId = await _api.claimPosPrintJobById(jobId, agentId);
        final byIdData = byId['data'];
        if (byIdData is Map) {
          final map = Map<String, dynamic>.from(byIdData);
          final id = map['jobId']?.toString() ?? map['JobId']?.toString() ?? '';
          if (sameId(id, jobId)) {
            claimed = map;
            break;
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }

      if (claimed != null) {
        await _api.markPosPrintJobPrinting(jobId, agentId);
        await _api.completePosPrintJob(jobId, agentId);
      } else {
        // Đánh Failed để không bị Agent in lần 2.
        await _api.failPosPrintJob(
          jobId,
          agentId,
          errorCode: 'LOCAL_TEST_DONE',
          errorMessage: 'Đã in trên máy Agent (claim bỏ qua)',
        );
      }
      await _api.reportPosPrinterHealth(printer.id, status: 'Online');

      if (showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã in thử',
          message: printer.name,
        );
      }
      return true;
    } finally {
      agent.resumeClaims();
    }
  }

  /// Test EscPos qua cloud trên máy Agent (Zywell USB/LAN/BT) — in cổng nội bộ rồi complete job.
  Future<bool> _completeEscPosCloudTestOnLocalAgent({
    required String jobId,
    required PosStorePrinter printer,
    required List<int> bytes,
    required int copies,
    bool showFeedback = true,
    String? successTitle,
  }) async {
    final agent = PosPrintAgentService.instance;
    await agent.forceRegister(refreshPrinters: false);
    if (!agent.isRegistered || agent.agentId == null) {
      if (showFeedback) {
        NotificationOverlayManager().showError(
          title: 'In thử thất bại',
          message: agent.lastRegisterError ??
              posPrintShareFirstMessage,
        );
      }
      return false;
    }

    final agentId = agent.agentId!;
    bool sameId(String a, String b) =>
        a.trim().toLowerCase() == b.trim().toLowerCase();

    agent.pauseClaims();
    try {
      final local =
          await PosLocalPrintersStore.instance.resolveForStorePrinter(printer, exactPort: true);
      final settings = local != null
          ? local.toThermalSettings()
          : toThermalSettings(printer);
      final sunmiFeed = settings.resolvedFeedBeforeCut;
      final n = copies.clamp(1, 10);
      var ok = true;
      for (var i = 0; i < n; i++) {
        final sent = await PosPrinterTransport.send(
          connectionType: settings.connectionType,
          bluetoothAddress: settings.bluetoothAddress,
          lanHost: settings.lanHost,
          lanPort: settings.lanPort,
          usbDeviceName: settings.usbDeviceName,
          bytes: bytes,
          sunmiFeedLines: sunmiFeed,
        );
        if (!sent) {
          ok = false;
          break;
        }
      }

      if (!ok) {
        await _api.failPosPrintJob(
          jobId,
          agentId,
          errorCode: 'PRINT_FAILED',
          errorMessage: 'Không kết nối được ${printer.name} (USB/LAN/BT)',
        );
        await _api.reportPosPrinterHealth(
          printer.id,
          status: 'Offline',
          errorMessage: 'Test cloud thất bại',
        );
        if (showFeedback) {
          NotificationOverlayManager().showError(
            title: 'In thử thất bại',
            message: tr('Máy in ${posPrinterShortName(printer.name)} chưa in được. Kiểm tra máy in đã bật, còn giấy.'),
          );
        }
        return false;
      }

      Map<String, dynamic>? claimed;
      for (var i = 0; i < 5 && claimed == null; i++) {
        final byId = await _api.claimPosPrintJobById(jobId, agentId);
        final byIdData = byId['data'];
        if (byIdData is Map) {
          final map = Map<String, dynamic>.from(byIdData);
          final id = map['jobId']?.toString() ?? map['JobId']?.toString() ?? '';
          if (sameId(id, jobId)) {
            claimed = map;
            break;
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }

      if (claimed != null) {
        await _api.markPosPrintJobPrinting(jobId, agentId);
        await _api.completePosPrintJob(jobId, agentId);
      } else {
        await _api.failPosPrintJob(
          jobId,
          agentId,
          errorCode: 'LOCAL_TEST_DONE',
          errorMessage: 'Đã in trên máy Agent (claim bỏ qua)',
        );
      }
      await _api.reportPosPrinterHealth(printer.id, status: 'Online');

      if (showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: successTitle ?? 'Đã in thử',
          message: printer.name,
        );
      }
      return true;
    } finally {
      agent.resumeClaims();
    }
  }

  /// Cổng in thẳng từ máy gửi lệnh: phải có profile nội bộ khớp máy
  /// (USB/BT/LAN/Sunmi) — user đã cài máy in trên thiết bị này.
  /// Hardware Sunmi chưa thêm vào «Máy in nội bộ» → false → đẩy cloud.
  /// Public cho màn Mẫu in — quyết định In thử local vs Agent.
  Future<bool> canProbeLocalPortForTest(PosStorePrinter printer) =>
      _canDispatchLocallyNow(printer);

  Future<bool> _canDispatchLocallyNow(
    PosStorePrinter printer, {
    bool exactPort = true,
  }) async {
    if (kIsWeb) return false;
    final local = await PosLocalPrintersStore.instance
        .resolveForStorePrinter(printer, exactPort: exactPort);
    if (local == null ||
        !PosLocalPrintersStore.profileAllowsDirectLocal(local)) {
      return false;
    }
    if (printer.isLan ||
        local.connectionType == PosThermalConnectionType.lan) {
      return local.connectionType == PosThermalConnectionType.lan &&
          (local.lanHost ?? '').trim().isNotEmpty;
    }
    final settings = local.toThermalSettings();
    if (settings.connectionType == PosThermalConnectionType.bluetooth) {
      return (settings.bluetoothAddress ?? '').trim().isNotEmpty;
    }
    if (settings.connectionType == PosThermalConnectionType.sunmi) {
      return PosPrinterTransport.isSunmiDevice();
    }
    final usbList = await PosPrinterReadiness.listUsbDevices();
    return PosPrinterReadiness.probePort(
      connectionType: settings.connectionType,
      usbDeviceName: settings.usbDeviceName,
      lanHost: settings.lanHost,
      lanPort: settings.lanPort,
      bluetoothAddress: settings.bluetoothAddress,
      usbList: usbList,
    );
  }

  static Future<String> stableDeviceId() async {
    final settings = await PosPrintAgentSettings.load();
    final existing = settings.deviceId?.trim() ?? '';
    // Bỏ android.id ngắn kiểu "235" — dùng UUID ổn định.
    if (existing.length >= 16) return existing;

    final identity = await PosDeviceIdentity.get();
    final id = identity.id;
    await settings.copyWith(deviceId: id).save();
    return id;
  }
}

class _HangWatch {
  const _HangWatch({
    required this.documentType,
    required this.printerId,
    required this.printerName,
    required this.onHang,
    this.referenceNo,
  });

  final String documentType;
  final String printerId;
  final String printerName;
  final String? referenceNo;

  /// Null = caller không dựng phiếu chờ riêng; orchestrator chỉ báo lỗi.
  final PosPrintHangCallback? onHang;
}

class _JobOutcome {
  const _JobOutcome(this.ok, this.error,
      {this.printerName, this.isCancelled = false});
  final bool ok;
  final String? error;
  final String? printerName;
  /// True when server-side Cancelled — caller can suppress re-queue.
  final bool isCancelled;
}

class _JobFeedbackMeta {
  const _JobFeedbackMeta({this.referenceNo, this.printerName});
  final String? referenceNo;
  final String? printerName;
}
