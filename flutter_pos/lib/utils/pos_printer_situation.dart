import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;

import '../models/pos_store_printer.dart';
import 'pos_cup_label_print.dart' show hasReadyCupLabelPrinter;
import 'pos_local_printers_store.dart';
import 'pos_print_device_scope.dart';
import 'pos_print_orchestrator.dart';
import 'pos_print_problem.dart';
import 'pos_store_printer_mapper.dart' show findPrinterByIdOrAlias;

/// Máy in quán đang có, nhìn từ thiết bị này. Chụp một lần rồi dùng cho mọi phiếu trong danh sách.
class PosPrinterSituation {
  const PosPrinterSituation({
    this.loaded = false,
    this.printers = const [],
    this.installedHere = const {},
    this.ready = const {},
    this.unshared = const {},
  });

  /// Đã tải được danh sách máy in của quán từ máy chủ. Chưa tải được thì không kết luận «quán chưa có máy in».
  final bool loaded;

  /// Máy in đang bật của quán.
  final List<PosStorePrinter> printers;

  /// Mã (chữ thường) các máy in cài trên chính thiết bị này.
  final Set<String> installedHere;

  /// Loại phiếu đang có máy in nhận.
  final Set<PosSlipKind> ready;

  /// Loại phiếu chỉ có máy in cắm ở thiết bị khác chưa chia sẻ → tên các máy in đó.
  final Map<PosSlipKind, String> unshared;

  @visibleForTesting
  static PosPrinterSituation? debugOverride;

  /// Đọc danh sách máy in đang giữ trong app, không gọi máy chủ (nơi cần bản mới thì tự `refreshConfig` trước).
  static Future<PosPrinterSituation> read() async {
    if (debugOverride != null) return debugOverride!;
    final o = PosPrintOrchestrator.instance;
    final printers = o.printers;
    final here = <String>{};
    final roles = <String>{};
    try {
      if (!kIsWeb) {
        for (final p in await PosLocalPrintersStore.instance.loadAll()) {
          if (PosLocalPrintersStore.profileAllowsDirectLocal(p)) roles.addAll(p.roles);
        }
        for (final p in printers) {
          if (await PosPrintDeviceScope.isOwnedDeviceLocal(p) || await PosPrintDeviceScope.isInstalledHere(p.id)) {
            here.add(p.id.toLowerCase());
          }
        }
      }
    } catch (e) {
      debugPrint('PosPrinterSituation: $e');
    }
    final ready = <PosSlipKind>{};
    final unshared = <PosSlipKind, String>{};
    void look(PosSlipKind slip, String localRole, List<String> documents) {
      if (PosLocalPrintersStore.roleMatchesDocument(roles, localRole)) {
        ready.add(slip);
        return;
      }
      final others = [
        for (final d in documents) ...o.resolvePrinters(d),
      ].where((p) => !here.contains(p.id.toLowerCase())).toList();
      if (others.any((p) => !p.isDeviceLocal)) {
        ready.add(slip);
      } else if (others.isNotEmpty) {
        unshared[slip] = {for (final p in others) p.name}.join(', ');
      }
    }

    look(PosSlipKind.kitchen, PosLocalPrinterRoles.kitchenSlip, const [PosCloudDocumentTypes.kitchenSlip]);
    look(PosSlipKind.kitchenVoid, PosLocalPrinterRoles.kitchenVoid,
        const [PosCloudDocumentTypes.kitchenVoid, PosCloudDocumentTypes.kitchenSlip]);
    look(PosSlipKind.invoice, PosLocalPrinterRoles.saleInvoice, const [PosCloudDocumentTypes.saleInvoice]);
    look(PosSlipKind.warehouse, PosLocalPrinterRoles.stockIssue, const [PosCloudDocumentTypes.stockIssue]);
    try {
      if (await hasReadyCupLabelPrinter(refresh: false)) ready.add(PosSlipKind.cupLabel);
    } catch (e) {
      debugPrint('PosPrinterSituation: $e');
    }
    return PosPrinterSituation(
      loaded: o.configFetchedAt != null,
      printers: printers,
      installedHere: here,
      ready: ready,
      unshared: unshared,
    );
  }

  /// Máy in của phiếu theo danh sách hiện có. Phiếu không ghi mã máy in (tem ly, hóa đơn) thì tìm theo tên trong câu lý do.
  PosStorePrinter? _printerOf(String? printerId, String? printerName, String? reason) {
    final id = (printerId ?? '').trim();
    if (id.isNotEmpty) {
      final p = findPrinterByIdOrAlias(printers, id);
      if (p == null || !p.isDeviceLocal || installedHere.contains(p.id.toLowerCase())) return p;
      return PosPrintOrchestrator.instance.preferCloudAgentPrinter(p);
    }
    final want = posPrinterNameInReason(reason);
    if (want.isEmpty) return null;
    final named = printers.where((p) => posPrinterShortName(p.name) == want).toList();
    return named.where((p) => !p.isDeviceLocal).firstOrNull ?? named.firstOrNull;
  }

  PosPrintProblem describe({
    required PosSlipKind slip,
    String? reason,
    String? printerId,
    String? printerName,
    DateTime? now,
  }) {
    final printer = _printerOf(printerId, printerName, reason);
    return describePosPrintProblem(
      slip: slip,
      reason: reason,
      printerName: printerName,
      hasPrinterId: (printerId ?? '').trim().isNotEmpty,
      printer: printer,
      printersLoaded: loaded,
      onThisDevice: printer != null && installedHere.contains(printer.id.toLowerCase()),
      hasPrinter: ready.contains(slip),
      unsharedPrinter: unshared[slip] ?? '',
      now: now,
    );
  }
}
