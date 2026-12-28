import 'package:flutter/foundation.dart';

import '../../../l10n/app_tr.dart';
import '../../../models/pos_store_printer.dart';
import '../../../utils/pos_local_printers_store.dart';
import '../../../utils/pos_print_orchestrator.dart';
import 'pos_setup_wizard_state.dart';

/// Máy in trên máy này + máy dùng chung — cho bước «Máy in» và mục «Máy in» trong «Việc cần làm».
/// Báo bếp tính cả máy đã gán vai Phiếu chế biến ở thiết bị khác, nhưng chỉ khi máy đó đã chia sẻ — máy in riêng
/// của thiết bị khác không nhận được phiếu gửi từ đây (cùng quy tắc in).
Future<PosSetupPrinterSummary> loadPosSetupPrinterSummary({bool forceRefresh = true}) async {
  try {
    final locals = (await PosLocalPrintersStore.instance.loadAll()).where((p) => p.enabled).toList();
    final orch = PosPrintOrchestrator.instance;
    await orch.refreshConfig(force: forceRefresh);
    final shared = orch.printers.where((p) => !p.isDeviceLocal).length;
    bool localRole(String role) => locals.any((p) => !p.isLabel && p.hasRole(role));
    return PosSetupPrinterSummary(
      local: locals.length,
      shared: shared,
      anyInStore: orch.printers.length,
      hasInvoice: localRole(PosLocalPrinterRoles.saleInvoice) ||
          orch.resolveCloudPrinters(PosCloudDocumentTypes.saleInvoice).isNotEmpty,
      hasKitchen: localRole(PosLocalPrinterRoles.kitchenSlip) ||
          orch
              .resolvePrinters(PosCloudDocumentTypes.kitchenSlip)
              .any((p) => !orch.preferCloudAgentPrinter(p).isDeviceLocal),
    );
  } catch (e) {
    debugPrint('loadPosSetupPrinterSummary: $e');
    return const PosSetupPrinterSummary();
  }
}

/// Mục «Máy in» trong «Việc cần làm».
/// [posChecks]: cửa hàng bán hàng (máy chủ có theo dõi món) — không thì giữ nhãn thông tin như trước.
/// [kitchenNeeded]: ngành có báo bếp. Không có máy in → «chưa cấu hình»; thiếu máy nhận Báo bếp → gợi ý
/// (quán dùng màn hình bếp không cần máy in bếp).
Map<String, dynamic> posPrinterHealthItem(
  PosSetupPrinterSummary s, {
  required bool posChecks,
  required bool kitchenNeeded,
  bool web = kIsWeb,
}) {
  final parts = [
    if (s.local > 0) tr('${s.local} máy in trên máy này'),
    if (s.shared > 0) tr('${s.shared} máy in đang chia sẻ'),
  ];
  final none = parts.isEmpty && !(web && s.anyInStore > 0);
  final String status;
  final String text;
  if (none) {
    status = posChecks ? 'todo' : 'info';
    text = tr('Chưa có máy in');
  } else if (posChecks && kitchenNeeded && !s.hasKitchen) {
    status = 'tip';
    text = parts.isEmpty ? tr('Chưa có máy nhận Báo bếp') : '${parts.join(' · ')} · ${tr('chưa có máy nhận Báo bếp')}';
  } else {
    status = 'ok';
    text = parts.isEmpty ? tr('Máy in ở thiết bị khác') : parts.join(' · ');
  }
  return {'key': 'cloudPrinter', 'status': status, 'text': text};
}
