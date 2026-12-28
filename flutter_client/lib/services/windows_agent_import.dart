import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../l10n/app_tr.dart';
import '../utils/pos_print_agent_settings.dart';
import '../widgets/notification_overlay.dart';
import 'api_service.dart';
import 'desktop_shell.dart';
import 'pos_print_agent_service.dart';
import 'windows_agent_files_stub.dart' if (dart.library.io) 'windows_agent_files_io.dart';

/// Thiết lập của SBOX Print Agent (chương trình riêng, bản cũ) trên máy tính này.
class OldPrintAgent {
  const OldPrintAgent({
    required this.folder,
    required this.deviceId,
    required this.printerIds,
    required this.settledJobs,
  });

  /// Tên thư mục dữ liệu, cũng là tên mục tự khởi động của Agent.
  final String folder;
  final String deviceId;
  final List<String> printerIds;
  final List<String> settledJobs;

  /// null khi không phải của cửa hàng / máy chủ đang dùng, hoặc Agent đã tắt.
  static OldPrintAgent? parse(String folder, String json, {required String baseUrl, required String storeId}) {
    try {
      final m = jsonDecode(json);
      if (m is! Map || m['AutoStartAgent'] != true) return null;
      if (Uri.tryParse('${m['ApiBaseUrl']}')?.host != Uri.tryParse(baseUrl)?.host) return null;
      if ('${m['StoreId']}'.toLowerCase() != storeId.toLowerCase()) return null;
      List<String> list(Object? v) => v is List ? [for (final e in v) '$e'] : const [];
      final deviceId = '${m['DeviceId'] ?? ''}'.trim();
      final ids = list(m['AssignedPrinterIds']);
      if (deviceId.isEmpty || ids.isEmpty) return null;
      return OldPrintAgent(folder: folder, deviceId: deviceId, printerIds: ids, settledJobs: list(m['SettledJobIds']));
    } catch (_) {
      return null;
    }
  }
}

/// SBOX POS tự nhận lệnh in thay SBOX Print Agent: máy đang chạy Agent cũ thì đề nghị chuyển sang,
/// giữ nguyên các máy in đã gán.
class WindowsAgentImport {
  WindowsAgentImport._();

  static bool _offered = false;

  /// [allowed]: người dùng có quyền thiết lập máy in (quyền có thể tải xong sau khi mở app vài giây).
  static Future<void> offer(BuildContext context, String storeId, {required bool Function() allowed}) async {
    if (!DesktopShell.supported || _offered) return;
    _offered = true;
    OldPrintAgent? old;
    for (final f in await readOldPrintAgentSettings()) {
      old ??= OldPrintAgent.parse(f.$1, f.$2, baseUrl: ApiService.baseUrl, storeId: storeId);
    }
    if (old == null) return;
    for (var i = 0; i < 15 && !allowed(); i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (!context.mounted || !allowed()) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Gộp Print Agent vào SBOX POS?')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Text([
            tr('Máy này đang chạy SBOX Print Agent riêng để nhận lệnh in. SBOX POS nay tự làm việc đó.'),
            tr('Chuyển ${old!.printerIds.length} máy in đã gán sang SBOX POS và tắt Print Agent cũ.'),
          ].join('\n\n')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Để sau'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Gộp lại'))),
        ],
      ),
    );
    if (go != true) return;
    final error = await run(old, storeId);
    if (error == null) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã gộp Print Agent vào SBOX POS',
        message: tr('Đóng cửa sổ app vẫn nhận lệnh in. Có thể gỡ Print Agent cũ.'),
      );
    } else {
      NotificationOverlayManager().showError(title: 'Chưa gộp được Print Agent', message: error);
    }
  }

  /// null = xong; chuỗi = lỗi (Agent cũ vẫn chạy như trước).
  static Future<String?> run(OldPrintAgent old, String storeId,
      {@visibleForTesting Future<bool> Function(String folder) close = closeOldPrintAgent}) async {
    // Tắt Agent cũ TRƯỚC khi app nhận lệnh: hai bên cùng phục vụ một máy in thì khó biết phiếu nào do ai in.
    final res = await ApiService().markPosPrintAgentOffline(deviceId: old.deviceId);
    if (res['isSuccess'] != true) return res['message']?.toString() ?? tr('Không kết nối được máy chủ');
    // Agent cũ nhận lệnh tắt qua kết nối trực tiếp, in nốt phiếu dở rồi dừng.
    await Future<void>.delayed(const Duration(seconds: 3));
    if (!await close(old.folder)) {
      return tr('Không tắt được SBOX Print Agent. Hãy thoát chương trình đó rồi mở lại SBOX POS.');
    }
    await PosPrintAgentService.instance.stop();
    // Lệnh Agent cũ đã in: máy chủ giao lại thì chỉ báo xong, không in lần hai.
    await PosPrintAgentService.instance.adoptSettledJobs(old.settledJobs);
    final settings = await PosPrintAgentSettings.load();
    final have = {for (final id in settings.assignedPrinterIds) id.toLowerCase()};
    await settings.copyWith(enabled: true, assignedPrinterIds: [
      ...settings.assignedPrinterIds,
      for (final id in old.printerIds)
        if (!have.contains(id.toLowerCase())) id,
    ]).save();
    await PosPrintAgentService.instance.ensureRunning(storeId, forceReregister: true);
    return null;
  }

  @visibleForTesting
  static void reset() => _offered = false;
}
