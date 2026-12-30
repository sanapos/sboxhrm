import 'dart:async';
import 'package:flutter/material.dart';
import '../../providers/permission_provider.dart';
import 'package:provider/provider.dart';

import '../../models/pos_store_printer.dart';
import '../../services/api_service.dart';
import '../../services/pos_product_printer_service.dart';
import '../../utils/app_error_utils.dart';
import '../../utils/pos_device_product_printers.dart';
import '../../utils/pos_usb_printer.dart';
import '../../utils/pos_kitchen_direct_connect.dart';
import '../../utils/pos_local_printers_store.dart';
import '../../utils/pos_print_device_scope.dart';
import '../../utils/pos_print_orchestrator.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/scroll_aware_fab.dart';
/// Mục đích gán SP → máy in (phân biệt báo bếp / tem / kho).
enum PosAssignPrinterPurpose {
  kitchenSlip,
  kitchenLabel,
  stockIssue,
  mixed,
}

extension on PosAssignPrinterPurpose {
  String get titleVi => switch (this) {
        PosAssignPrinterPurpose.kitchenSlip => 'Báo bếp (phiếu nhiệt)',
        PosAssignPrinterPurpose.kitchenLabel => 'Tem bếp / tem ly',
        PosAssignPrinterPurpose.stockIssue => 'Báo kho / xuất kho',
        PosAssignPrinterPurpose.mixed => 'Gán máy in theo sản phẩm',
      };

  String get bannerVi => switch (this) {
        PosAssignPrinterPurpose.kitchenSlip =>
          'Gán phiếu bếp riêng — không đụng gán tem. '
              'Mỗi món chỉ thuộc 1 máy báo bếp.',
        PosAssignPrinterPurpose.kitchenLabel =>
          'Gán tem riêng — không đụng gán phiếu bếp/hóa đơn. '
              'Chỉ hiện món đã gán máy tem khác khi lọc «Tem máy khác».',
        PosAssignPrinterPurpose.stockIssue =>
          'Món gán máy này → phiếu xuất kho in đúng máy đó.',
        PosAssignPrinterPurpose.mixed =>
          'Mỗi món chỉ gán 1 máy. Món đã gán máy khác có thể chuyển sang máy này.',
      };

  Color get accent => switch (this) {
        PosAssignPrinterPurpose.kitchenSlip => SboxColors.brand600,
        PosAssignPrinterPurpose.kitchenLabel => const Color(0xFF6A1B9A),
        PosAssignPrinterPurpose.stockIssue => SboxColors.successText,
        PosAssignPrinterPurpose.mixed => PosTheme.kiotBlue,
      };

  IconData get icon => switch (this) {
        PosAssignPrinterPurpose.kitchenSlip => Icons.restaurant_menu,
        PosAssignPrinterPurpose.kitchenLabel => Icons.label_outline,
        PosAssignPrinterPurpose.stockIssue => Icons.inventory_2_outlined,
        PosAssignPrinterPurpose.mixed => Icons.link,
      };
}

PosAssignPrinterPurpose purposeFromRoles(Iterable<String> roles) {
  final set = roles.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
  final hasSlip = set.contains(PosLocalPrinterRoles.kitchenSlip) ||
      set.contains(PosLocalPrinterRoles.kitchenVoid);
  final hasLabel = set.contains(PosLocalPrinterRoles.kitchenLabel);
  final hasStock = set.contains(PosLocalPrinterRoles.stockIssue);
  if (hasLabel && !hasSlip && !hasStock) {
    return PosAssignPrinterPurpose.kitchenLabel;
  }
  if (hasStock && !hasSlip && !hasLabel) {
    return PosAssignPrinterPurpose.stockIssue;
  }
  if (hasSlip && !hasLabel) return PosAssignPrinterPurpose.kitchenSlip;
  if (hasLabel && hasSlip) return PosAssignPrinterPurpose.mixed;
  if (hasStock) return PosAssignPrinterPurpose.stockIssue;
  if (hasLabel) return PosAssignPrinterPurpose.kitchenLabel;
  if (hasSlip) return PosAssignPrinterPurpose.kitchenSlip;
  return PosAssignPrinterPurpose.mixed;
}

const _labelRoleKeys = {'kitchenlabel', 'barcodelabel', 'scalelabel', 'speclabel'};
const _slipRoleKeys = {'kitchenslip', 'kitchenvoid', 'saleinvoice', 'stockissue'};

/// Gán món vào lane tem hay lane phiếu bếp — cùng quy tắc server (IsLabelPrinterEntity):
/// máy có vai trò phiếu (bếp / hủy / hóa đơn / kho) là lane phiếu dù kèm vai trò tem.
/// Server tự gán mọi loại chứng từ (cả KitchenLabel, BarcodeLabel) cho máy cloud đầu tiên →
/// trước đây máy K80 báo bếp bị coi là máy tem: gán món vào lane tem, phiếu bếp không theo gán.
bool assignLaneIsLabel({
  required bool isLabelPrinter,
  required Iterable<String> roles,
}) {
  final set = roles.map((e) => e.trim().toLowerCase()).toSet();
  final hasLabel = set.any(_labelRoleKeys.contains);
  final hasSlip = set.any(_slipRoleKeys.contains);
  if (hasLabel || hasSlip) return hasLabel && !hasSlip;
  return isLabelPrinter;
}

/// Mục đích màn gán theo đúng lane [assignLaneIsLabel] (lane phiếu bỏ qua vai trò tem kèm theo).
PosAssignPrinterPurpose purposeForAssignLane({
  required bool isLabel,
  required Iterable<String> roles,
}) {
  if (roles.isEmpty) {
    return isLabel
        ? PosAssignPrinterPurpose.kitchenLabel
        : PosAssignPrinterPurpose.kitchenSlip;
  }
  if (isLabel) return purposeFromRoles(roles);
  return purposeFromRoles(
    roles.where((r) => !_labelRoleKeys.contains(r.trim().toLowerCase())),
  );
}

/// Gán trên máy này cho máy nội bộ đang «In hộ»: báo máy chủ để máy khác in theo gán mới.
/// [previousOwners]: món → máy nội bộ đang giữ món đó trước lần gán / bỏ gán này (gỡ khỏi bản cloud của
/// máy cũ TRƯỚC, máy chủ chỉ nhận món chưa thuộc máy cloud nào). Lỗi mạng / máy chủ → báo rõ.
Future<void> _syncSharedAfterDeviceAssign({
  required bool isLabel,
  String? assignedPrinterId,
  Map<String, String> previousOwners = const {},
}) async {
  final store = PosLocalPrintersStore.instance;
  final assigned = (assignedPrinterId ?? '').trim().toLowerCase();
  final removedByPrinter = <String, List<String>>{};
  previousOwners.forEach((productId, printerId) {
    final owner = printerId.trim();
    if (owner.isEmpty || owner.toLowerCase() == assigned) return;
    removedByPrinter.putIfAbsent(owner, () => []).add(productId);
  });
  final errors = <String>[];
  for (final e in removedByPrinter.entries) {
    final err = await store.syncSharedProductAssignment(
      e.key,
      label: isLabel,
      removedProductIds: e.value,
    );
    if (err != null) errors.add(err);
  }
  if (assigned.isNotEmpty) {
    final err = await store.syncSharedProductAssignment(assignedPrinterId!, label: isLabel);
    if (err != null) errors.add(err);
  }
  await PosProductPrinterService.instance.invalidate();
  if (errors.isEmpty) return;
  NotificationOverlayManager().showError(
    title: 'Chưa cập nhật «In hộ» lên máy chủ',
    message: '${tr('Đã lưu trên máy này nhưng máy khác chưa in theo gán mới — kiểm tra mạng rồi gán lại.')}'
        ' (${errors.first})',
    duration: const Duration(seconds: 8),
  );
}

/// Máy [printerId] là máy nội bộ CỦA THIẾT BỊ NÀY (gán món lưu trên máy) hay máy cửa hàng / Agent (gán trên server).
Future<bool> _isMineLocalPrinter(String printerId) async {
  await PosPrintOrchestrator.instance.refreshConfig();
  final p = PosPrintOrchestrator.instance.printerByIdExact(printerId);
  if (p != null) return PosPrintDeviceScope.isOwnedDeviceLocal(p);
  return (await PosLocalPrintersStore.instance.byStorePrinterId(printerId)) != null;
}

/// Món đang gán [printerId] ở đúng lớp của máy đó (nội bộ: trên thiết bị; cửa hàng: server).
Future<List<String>> _assignedProductIds(
  ApiService api,
  String printerId, {
  required bool isLabel,
  required bool local,
}) async {
  if (local) {
    return (await PosDeviceProductPrinters.instance.productIdsForPrinter(
      printerId,
      label: isLabel,
    ))
        .toList();
  }
  final ids = <String>[];
  for (var page = 1; page <= 50; page++) {
    final res = await api.getPosPrinterProducts(
      printerId,
      assignedOnly: true,
      forLabel: isLabel,
      page: page,
      pageSize: 200,
    );
    if (res['isSuccess'] != true || res['data'] is! Map) break;
    final data = Map<String, dynamic>.from(res['data'] as Map);
    final raw = data['items'] ?? data['Items'];
    if (raw is! List || raw.isEmpty) break;
    for (final e in raw.whereType<Map>()) {
      final id = (e['id'] ?? e['Id'] ?? e['productId'])?.toString() ?? '';
      if (id.isNotEmpty) ids.add(id);
    }
    if (raw.length < 200) break;
  }
  return ids;
}

/// Gán nhanh giống máy khác: lấy danh sách món của 1 máy nguồn (nội bộ hoặc cửa hàng / Agent)
/// rồi gán vào [targetPrinterId] theo đúng lớp của máy đích. KHÔNG đụng máy nguồn, không xóa gán
/// lớp còn lại — 2 lớp vẫn tách riêng (máy nội bộ in thẳng trên thiết bị, máy Agent cho máy khác in qua).
Future<bool> copyProductAssignmentsFromLocal({
  required BuildContext context,
  required ApiService api,
  required String targetPrinterId,
  required String targetPrinterName,
  required bool isLabel,
}) async {
  final targetLocal = await _isMineLocalPrinter(targetPrinterId);
  final res = await api.getPosPrinterProductSummary(
    includeLocal: true,
    ownerDeviceId: await PosPrintDeviceScope.myDeviceId(),
  );
  if (res['isSuccess'] != true || res['data'] is! List) {
    NotificationOverlayManager().showError(
      title: 'Không tải máy in',
      message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
    );
    return false;
  }
  final all = (res['data'] as List)
      .whereType<Map>()
      .map((e) => _PrinterSummary.fromJson(Map<String, dynamic>.from(e)))
      .where((p) => p.id.isNotEmpty && p.id != targetPrinterId)
      .where((p) => p.isLabel == isLabel)
      .toList();
  // Máy nội bộ của thiết bị này: số món đọc trên máy (server không biết gán nội bộ).
  final scoped = await _overlayLocalAssignCounts(await _scopePrintersToThisDevice(all));
  final sources = [
    ...scoped.where((p) => p.isDeviceLocal),
    ...scoped.where((p) => !p.isDeviceLocal),
  ].where((p) => p.productCount > 0).toList();
  if (sources.isEmpty) {
    NotificationOverlayManager().showWarning(
      title: 'Không có máy nguồn',
      message: tr('Chưa có máy cùng loại (bếp/tem) nào đang gán món để sao chép.'),
    );
    return false;
  }

  if (!context.mounted) return false;
  final picked = await showDialog<_PrinterSummary>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(tr('Gán nhanh giống máy khác')),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            tr(
              targetLocal
                  ? 'Chọn máy có sẵn danh sách món. «$targetPrinterName» cài trên máy này: gán lưu tại máy này, máy nguồn giữ nguyên.'
                  : 'Chọn máy có sẵn danh sách món. «$targetPrinterName» là máy in cloud: mỗi món chỉ thuộc 1 máy in cloud; phần gán riêng trên từng máy giữ nguyên.',
            ),
            style: const TextStyle(fontSize: 13, height: 1.35),
          ),
        ),
        for (final p in sources)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, p),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(
                p.isDeviceLocal ? Icons.phone_android : Icons.print_outlined,
                color: p.isDeviceLocal ? PosTheme.kiotBlue : SboxColors.slate500,
              ),
              title: Text(trLabel(p.name)),
              subtitle: Text(
                tr(
                  '${p.isDeviceLocal ? 'Trên máy này' : 'Máy in cloud'}'
                  ' · ${p.productCount} sản phẩm',
                ),
              ),
            ),
          ),
      ],
    ),
  );
  if (picked == null || !context.mounted) return false;

  final ids = await _assignedProductIds(
    api,
    picked.id,
    isLabel: isLabel,
    local: picked.isDeviceLocal,
  );
  if (ids.isEmpty) {
    NotificationOverlayManager().showWarning(
      title: 'Máy nguồn chưa gán món',
      message: trLabel(picked.name),
    );
    return false;
  }
  if (!context.mounted) return false;
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Gán ${ids.length} món?')),
      content: Text(
        tr(
          'Gán ${ids.length} món của «${picked.name}» vào «$targetPrinterName».'
          '${targetLocal ? '' : '\nMón đang thuộc máy cửa hàng khác sẽ chuyển sang máy này.'}'
          '\n«${picked.name}» giữ nguyên danh sách.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(tr('Hủy')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(tr('Gán')),
        ),
      ],
    ),
  );
  if (yes != true) return false;

  if (targetLocal) {
    final before = await PosDeviceProductPrinters.instance.laneSnapshot(label: isLabel);
    await PosDeviceProductPrinters.instance.assignProducts(
      printerId: targetPrinterId,
      productIds: ids,
      label: isLabel,
    );
    await _syncSharedAfterDeviceAssign(
      isLabel: isLabel,
      assignedPrinterId: targetPrinterId,
      previousOwners: {for (final id in ids) if (before[id] != null) id: before[id]!},
    );
  } else {
    final r = await api.assignProductsToPosPrinter(
      targetPrinterId,
      productIds: ids,
      forceReassign: true,
      forLabel: isLabel,
    );
    if (r['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Không gán được',
        message: r['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
      return false;
    }
  }
  await PosProductPrinterService.instance.invalidate();
  NotificationOverlayManager().showSuccess(
    title: 'Đã gán ${ids.length} món',
    message: '«${picked.name}» → «$targetPrinterName»',
  );
  return true;
}

Future<List<_PrinterSummary>> _scopePrintersToThisDevice(
  List<_PrinterSummary> list,
) async {
  if (list.isEmpty) return list;
  final me = (await PosPrintDeviceScope.myDeviceId()).trim();
  final out = <_PrinterSummary>[];
  for (final p in list) {
    if (!p.isDeviceLocal) {
      out.add(p);
      continue;
    }
    final owner = (p.ownerDeviceId ?? '').trim();
    if (me.isNotEmpty &&
        owner.isNotEmpty &&
        owner.toLowerCase() == me.toLowerCase()) {
      out.add(p);
      continue;
    }
    if (await PosPrintDeviceScope.isInstalledHere(p.id)) {
      out.add(p);
    }
  }
  return out;
}

Future<List<_PrinterSummary>> _overlayLocalAssignCounts(
  List<_PrinterSummary> list,
) async {
  if (list.isEmpty) return list;
  final out = <_PrinterSummary>[];
  for (final p in list) {
    if (!p.isDeviceLocal) {
      out.add(p);
      continue;
    }
    final n = (await PosDeviceProductPrinters.instance.productIdsForPrinter(
      p.id,
      label: p.isLabel,
    ))
        .length;
    out.add(p.copyWith(productCount: n));
  }
  return out;
}

/// Danh sách máy in → chọn máy in → gán sản phẩm.
class PosProductPrinterAssignmentScreen extends StatefulWidget {
  const PosProductPrinterAssignmentScreen({super.key, this.printers});

  final List<PosStorePrinter>? printers;

  @override
  State<PosProductPrinterAssignmentScreen> createState() =>
      _PosProductPrinterAssignmentScreenState();
}

enum _PrinterKindFilter { all, kitchen, label }

class _PosProductPrinterAssignmentScreenState
    extends State<PosProductPrinterAssignmentScreen> {
  final _api = ApiService();
  bool _loading = true;
  List<_PrinterSummary> _printers = [];
  _PrinterKindFilter _filter = _PrinterKindFilter.all;
  /// Hiện máy 0 món không còn trên chip Agent (mặc định ẩn).
  bool _showOrphans = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      // Không tự dọn máy cloud khi mở màn: chip Agent trên server có thể chưa kịp
      // cập nhật (máy Agent tắt / vừa cài lại) → xoá nhầm máy đang dùng. Dọn bằng nút.
      final res = await _api.getPosPrinterProductSummary(
        ownerDeviceId: await PosPrintDeviceScope.myDeviceId(),
      );
      if (res['isSuccess'] == true && res['data'] is List) {
        final parsed = (res['data'] as List)
            .whereType<Map>()
            .map((e) => _PrinterSummary.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => p.id.isNotEmpty)
            .toList();
        _printers = await _scopePrintersToThisDevice(parsed);
        _printers = await _overlayLocalAssignCounts(_printers);
      } else if (widget.printers != null && widget.printers!.isNotEmpty) {
        _printers = await _scopePrintersToThisDevice(
          widget.printers!
              .where((p) => p.isActive)
              .map((p) => _PrinterSummary(
                    id: p.id,
                    name: p.name,
                    productCount: 0,
                    isDeviceLocal: p.isDeviceLocal,
                    ownerDeviceId: p.ownerDeviceId,
                    isLabel: p.isLabelPrinter,
                    documentTypes: p.documentTypes,
                  ))
              .toList(),
        );
        _printers = await _overlayLocalAssignCounts(_printers);
      } else if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Không tải được danh sách',
          message: res['message']?.toString() ??
              tr('Kiểm tra kết nối rồi thử lại.'),
        );
      }
    } catch (e) {
      debugPrint('PosProductPrinterAssignment load: $e');
      if (widget.printers != null && widget.printers!.isNotEmpty) {
        _printers = await _scopePrintersToThisDevice(
          widget.printers!
              .where((p) => p.isActive)
              .map((p) => _PrinterSummary(
                    id: p.id,
                    name: p.name,
                    productCount: 0,
                    isDeviceLocal: p.isDeviceLocal,
                    ownerDeviceId: p.ownerDeviceId,
                    isLabel: p.isLabelPrinter,
                    documentTypes: p.documentTypes,
                  ))
              .toList(),
        );
        _printers = await _overlayLocalAssignCounts(_printers);
      } else if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Không tải được danh sách',
          message: tr('Kiểm tra kết nối rồi thử lại.'),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<_PrinterSummary> get _visible {
    Iterable<_PrinterSummary> list = switch (_filter) {
      _PrinterKindFilter.kitchen => _printers.where((p) => !p.isLabel),
      _PrinterKindFilter.label => _printers.where((p) => p.isLabel),
      _PrinterKindFilter.all => _printers,
    };
    // Ẩn máy rác: 0 món + không còn trong danh sách chip Agent.
    if (!_showOrphans) {
      list = list.where((p) => !p.isOrphanEmpty);
    }
    return list.toList();
  }

  List<_PrinterSummary> get _orphanEmpty =>
      _printers.where((p) => p.isOrphanEmpty).toList();


  Future<void> _deletePrinter(_PrinterSummary p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa máy in?')),
        content: Text(
          tr(
            '«${p.name}» sẽ bị xóa khỏi cửa hàng'
            '${p.productCount > 0 ? ' và gỡ gán ${p.productCount} món' : ''}.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _api.deletePosStorePrinter(p.id);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã xóa máy in',
        message: trLabel(p.name),
      );
      await _load();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không xóa được',
        message: res['message']?.toString() ?? tr('Thử lại'),
      );
    }
  }

  Future<void> _cleanupOrphans() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Dọn máy in không còn dùng?')),
        content: Text(
          tr(
            'Máy in dùng chung mà không còn thiết bị nào chia sẻ sẽ bị xóa. '
            'Món đã gán máy đó trở về chưa gán.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Dọn ngay')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _loading = true);
    try {
      final res = await _api.cleanupPosAgentOrphanPrinters();
      if (!mounted) return;
      if (res['isSuccess'] != true) {
        NotificationOverlayManager().showError(
          title: 'Không dọn được',
          message: res['message']?.toString() ?? tr('Thử lại'),
        );
        return;
      }
      final data = res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : <String, dynamic>{};
      if (data['skipped'] == true) {
        NotificationOverlayManager().show(
          title: 'Chưa dọn',
          message: tr(
            data['reason']?.toString() == 'no_agents'
                ? 'Quán chưa có thiết bị nào chia sẻ máy in.'
                : 'Thiết bị đang chia sẻ chưa chọn máy in nào nên chưa dọn được.',
          ),
        );
      } else {
        final deleted = _readInt(data, 'deletedPrinters') ?? 0;
        final freed = _readInt(data, 'freedProducts') ?? 0;
        NotificationOverlayManager().showSuccess(
          title: deleted > 0 ? 'Đã dọn máy in không còn dùng' : 'Không có máy cần dọn',
          message: tr('Xóa $deleted máy · trả $freed món về chưa gán'),
        );
      }
    } finally {
      if (mounted) await _load();
    }
  }

  void _openPrinter(_PrinterSummary printer) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PosPrinterManageProductsScreen(
          printerId: printer.id,
          printerName: printer.name,
          purpose: printer.purpose,
          isLabel: printer.isLabel,
        ),
      ),
    ).then((changed) {
      if (changed == true) _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final kitchenCount = _printers.where((p) => !p.isLabel).length;
    final labelCount = _printers.where((p) => p.isLabel).length;
    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(tr('Gán sản phẩm cho máy in')),
        backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: tr('Quay lại'),
          onPressed: () => Navigator.maybePop(context),
        ),
        actions: [
          if (_orphanEmpty.isNotEmpty)
            IconButton(
              tooltip: tr('Dọn máy in không còn thiết bị nào chia sẻ'),
              onPressed: _loading ? null : _cleanupOrphans,
              icon: Badge(
                label: Text('${_orphanEmpty.length}'),
                child: const Icon(Icons.delete_sweep_outlined),
              ),
            ),
          IconButton(
            tooltip: _showOrphans
                ? tr('Ẩn máy in không còn chia sẻ')
                : tr('Hiện máy in không còn chia sẻ'),
            onPressed: _loading
                ? null
                : () => setState(() => _showOrphans = !_showOrphans),
            icon: Icon(
              _showOrphans ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            ),
          ),
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: Material(
                    color: SboxColors.brand50,
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(
                        tr(
                          'Máy nhiệt in phiếu bếp, máy tem in tem ly và tem mã vạch. Muốn giống một máy đã gán sẵn: bấm «Gán nhanh giống máy khác». Món đang thuộc máy khác: bấm «Chuyển» để đổi.',
                        ),
                        style: TextStyle(
                          fontSize: 12,
                          color: SboxColors.brand900,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _loading
                              ? null
                              : () async {
                                  final saved =
                                      await PosKitchenDirectConnect.connectUsb(
                                          context);
                                  if (saved != null) _load();
                                },
                          icon: Icon(PosUsbPrinter.usesWindowsSpooler ? Icons.print : Icons.usb, size: 18),
                          label: Text(tr(PosUsbPrinter.usesWindowsSpooler ? 'Máy in trên Windows' : 'USB nội bộ')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _loading
                              ? null
                              : () async {
                                  final saved =
                                      await PosKitchenDirectConnect.connectLan(
                                          context);
                                  if (saved != null) _load();
                                },
                          icon: const Icon(Icons.wifi, size: 18),
                          label: Text(tr('LAN / WiFi')),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(tr('Tất cả (${_printers.length})')),
                        selected: _filter == _PrinterKindFilter.all,
                        onSelected: (_) =>
                            setState(() => _filter = _PrinterKindFilter.all),
                      ),
                      ChoiceChip(
                        avatar: const Icon(Icons.restaurant_menu, size: 16),
                        label: Text(tr('Báo bếp ($kitchenCount)')),
                        selected: _filter == _PrinterKindFilter.kitchen,
                        onSelected: (_) => setState(
                            () => _filter = _PrinterKindFilter.kitchen),
                      ),
                      ChoiceChip(
                        avatar: const Icon(Icons.label_outline, size: 16),
                        label: Text(tr('Tem ($labelCount)')),
                        selected: _filter == _PrinterKindFilter.label,
                        onSelected: (_) =>
                            setState(() => _filter = _PrinterKindFilter.label),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: visible.isEmpty
                      ? Center(
                          child: Text(
                            tr(_printers.isEmpty
                                ? 'Chưa có máy in. Thêm máy in trước.'
                                : 'Không có máy thuộc nhóm này.'),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(12),
                          itemCount: visible.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final p = visible[i];
                            final purpose = p.purpose;
                            return Card(
                              child: ListTile(
                                leading: CircleAvatar(
                                  backgroundColor:
                                      purpose.accent.withOpacity(0.12),
                                  child: Icon(
                                    p.isLabel
                                        ? Icons.label_outline
                                        : purpose.icon,
                                    color: purpose.accent,
                                    size: 22,
                                  ),
                                ),
                                title: Text(
                                  trLabel(p.name),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600),
                                ),
                                subtitle: Text(
                                  tr(
                                    '${purpose.titleVi}\n'
                                    '${p.isDeviceLocal ? 'Trên máy này' : 'Máy in cloud'}'
                                    ' · ${p.productCount} sản phẩm'
                                    '${p.isDeviceLocal || p.hasOnlineAgent ? '' : '\nChưa có thiết bị nào nhận in cho máy in này'}',
                                  ),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.isDeviceLocal || p.hasOnlineAgent
                                        ? null
                                        : Colors.orange.shade900,
                                  ),
                                ),
                                isThreeLine: true,
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (p.productCount == 0 &&
                                        context.watch<PermissionProvider>().canEdit('PosPrinters'))
                                      IconButton(
                                        tooltip: tr('Xóa máy in này'),
                                        icon: Icon(
                                          Icons.delete_outline,
                                          color: Colors.red.shade600,
                                        ),
                                        onPressed: () => unawaited(_deletePrinter(p)),
                                      ),
                                    if (context.watch<PermissionProvider>().canEdit('PosPrinters'))
                                    IconButton(
                                        tooltip: tr('Gán nhanh giống máy khác'),
                                        icon: const Icon(Icons.copy_all_outlined),
                                        onPressed: () async {
                                          final ok =
                                              await copyProductAssignmentsFromLocal(
                                            context: context,
                                            api: _api,
                                            targetPrinterId: p.id,
                                            targetPrinterName: p.name,
                                            isLabel: p.isLabel,
                                          );
                                          if (ok) _load();
                                        },
                                      ),
                                    const Icon(Icons.chevron_right),
                                  ],
                                ),
                                onTap: () => _openPrinter(p),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

class PosPrinterManageProductsScreen extends StatefulWidget {
  const PosPrinterManageProductsScreen({
    super.key,
    required this.printerId,
    required this.printerName,
    this.purpose = PosAssignPrinterPurpose.mixed,
    this.isLabel = false,
  });

  final String printerId;
  final String printerName;
  final PosAssignPrinterPurpose purpose;
  final bool isLabel;

  @override
  State<PosPrinterManageProductsScreen> createState() =>
      _PosPrinterManageProductsScreenState();
}

class _PosPrinterManageProductsScreenState
    extends State<PosPrinterManageProductsScreen> {
  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  List<_ProductItem> _assigned = [];
  int _total = 0;
  int _inactiveAssigned = 0;
  int _page = 1;
  static const _pageSize = 50;

  @override
  void initState() {
    super.initState();
    _loadAssigned();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _mineLocal = false;

  Future<void> _resolveMineLocal() async {
    await PosPrintOrchestrator.instance.refreshConfig();
    final p =
        PosPrintOrchestrator.instance.printerByIdExact(widget.printerId);
    if (p != null) {
      _mineLocal = await PosPrintDeviceScope.isOwnedDeviceLocal(p);
      return;
    }
    _mineLocal = (await PosLocalPrintersStore.instance
            .byStorePrinterId(widget.printerId)) !=
        null;
  }

  Future<void> _loadAssignedLocal() async {
    final ids = await PosDeviceProductPrinters.instance.productIdsForPrinter(
      widget.printerId,
      label: widget.isLabel,
    );
    final want = ids.map((e) => e.trim().toLowerCase()).toSet();
    if (want.isEmpty) {
      _assigned = [];
      _total = 0;
      _inactiveAssigned = 0;
      return;
    }
    // Duyệt hết các trang: trước chỉ đọc 200 món đầu (theo tên) nên cửa hàng nhiều món
    // gán xong không thấy món trong danh sách máy.
    final owner = await PosPrintDeviceScope.myDeviceId();
    final items = <_ProductItem>[];
    for (var page = 1; page <= 100 && items.length < want.length; page++) {
      final res = await _api.getPosProductPrinterProducts(
        search: _searchCtrl.text,
        page: page,
        pageSize: 200,
        forLabel: widget.isLabel,
        ownerDeviceId: owner,
        deviceLocalOnly: true,
      );
      if (res['isSuccess'] != true || res['data'] is! Map) break;
      final data = Map<String, dynamic>.from(res['data'] as Map);
      final raw = data['items'] ?? data['Items'];
      if (raw is! List || raw.isEmpty) break;
      items.addAll(raw
          .whereType<Map>()
          .map((e) => _ProductItem.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => want.contains(p.id.trim().toLowerCase())));
      final total = _readInt(data, 'total') ?? 0;
      if (raw.length < 200 || page * 200 >= total) break;
    }
    _assigned = items;
    _total = items.length;
    _inactiveAssigned = 0;
  }

  Future<void> _loadAssigned() async {
    setState(() => _loading = true);
    try {
      await _resolveMineLocal();
      if (_mineLocal) {
        await _loadAssignedLocal();
        return;
      }
      final res = await _api.getPosPrinterProducts(
        widget.printerId,
        assignedOnly: true,
        search: _searchCtrl.text,
        forLabel: widget.isLabel,
        page: _page,
        pageSize: _pageSize,
      );
      if (res['isSuccess'] == true && res['data'] != null) {
        final data = Map<String, dynamic>.from(res['data'] as Map);
        _total = _readInt(data, 'total') ?? 0;
        _inactiveAssigned = _readInt(data, 'inactiveAssigned') ?? 0;
        final items = data['items'] ?? data['Items'];
        if (items is List) {
          _assigned = items
              .whereType<Map>()
              .map((e) => _ProductItem.fromJson(Map<String, dynamic>.from(e)))
              .toList();
        } else {
          _assigned = [];
        }
      } else if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Không tải được danh sách',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        );
      }
    } catch (e) {
      debugPrint('PosPrinterManageProducts load: $e');
      if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Không tải được danh sách',
          message: tr('Kiểm tra kết nối rồi thử lại.'),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }


  Future<void> _clearInactiveAssigned() async {
    if (_busy || _inactiveAssigned <= 0) return;
    setState(() => _busy = true);
    try {
      final res =
          await _api.unassignInactiveProductsFromPosPrinter(
            widget.printerId,
            forLabel: widget.isLabel,
          );
      if (res['isSuccess'] != true) {
        if (mounted) {
          NotificationOverlayManager().showError(
            title: 'Không gỡ được',
            message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
          );
        }
        return;
      }
      final n = (res['data'] is Map)
          ? (_readInt(Map<String, dynamic>.from(res['data'] as Map), 'updated') ??
              _inactiveAssigned)
          : _inactiveAssigned;
      if (mounted) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã gỡ món ngừng bán',
          message: tr('$n món'),
        );
      }
      await _loadAssigned();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addProducts() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (_) => _AddProductsSheet(
        printerId: widget.printerId,
        printerName: widget.printerName,
        purpose: widget.purpose,
        isLabel: widget.isLabel,
      ),
    );
    if (changed == true) {
      _page = 1;
      _searchCtrl.clear();
      await PosProductPrinterService.instance.invalidate();
      await _loadAssigned();
      if (mounted) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã cập nhật',
          message: tr('Danh sách gán máy «${widget.printerName}» đã đổi'),
        );
      }
    }
  }

  Future<void> _removeProduct(_ProductItem p) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Bỏ khỏi máy in?')),
        content: Text('${p.name}\n(${p.productCode})'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Hủy'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Bỏ'))),
        ],
      ),
    );
    if (yes != true) return;

    setState(() => _busy = true);
    try {
      if (_mineLocal) {
        await PosDeviceProductPrinters.instance.unassignProducts(
          productIds: [p.id],
          label: widget.isLabel,
        );
        await _syncSharedAfterDeviceAssign(
          isLabel: widget.isLabel,
          previousOwners: {p.id: widget.printerId},
        );
        NotificationOverlayManager().showSuccess(
          title: 'Đã bỏ gán',
          message: trLabel(p.name),
        );
        await _loadAssigned();
        return;
      }
      final res = await _api.unassignProductsFromPosPrinter(
        widget.printerId,
        productIds: [p.id],
        forLabel: widget.isLabel,
      );
      if (res['isSuccess'] == true) {
        await PosProductPrinterService.instance.invalidate();
        NotificationOverlayManager().showSuccess(
          title: 'Đã bỏ gán',
          message: trLabel(p.name),
        );
        await _loadAssigned();
      } else {
        NotificationOverlayManager().showError(
          title: 'Không bỏ gán được máy in',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalPages = (_total / _pageSize).ceil().clamp(1, 9999);
    final purpose = widget.purpose;
    // Chỉ quyền Xem «Máy in»: thấy danh sách, không có nút gán / bỏ gán (server cũng chặn).
    final canEdit = context.watch<PermissionProvider>().canEdit('PosPrinters');
    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(trLabel(widget.printerName), overflow: TextOverflow.ellipsis),
        backgroundColor: SboxColors.isBoss ? SboxColors.bar : purpose.accent,
        foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: tr('Quay lại'),
          onPressed: () => Navigator.maybePop(context),
        ),
        actions: [
          if (canEdit)
          IconButton(
            tooltip: tr('Gán nhanh giống máy khác'),
            onPressed: _busy
                ? null
                : () async {
                    final ok = await copyProductAssignmentsFromLocal(
                      context: context,
                      api: _api,
                      targetPrinterId: widget.printerId,
                      targetPrinterName: widget.printerName,
                      isLabel: widget.isLabel,
                    );
                    if (ok) {
                      _page = 1;
                      await _loadAssigned();
                    }
                  },
            icon: const Icon(Icons.copy_all_outlined),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: SboxColors.isBoss ? SboxColors.onBar : Colors.white),
              ),
            )
          else
            IconButton(
                onPressed: _loadAssigned, icon: const Icon(Icons.refresh)),
        ],
      ),
      floatingActionButton: canEdit
          ? SboxFabExtended(
              onPressed: _busy ? null : _addProducts,
              backgroundColor: purpose.accent,
              icon: const Icon(Icons.add),
              label: Text(tr('Thêm / chuyển SP')),
            )
          : null,
      body: Column(
        children: [
          if (!canEdit)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: SboxColors.warningSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                tr('Chỉ xem — tài khoản chưa có quyền Sửa «Máy in» nên không gán / bỏ gán được.'),
                style: const TextStyle(fontSize: 13),
              ),
            ),
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: purpose.accent.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: purpose.accent.withOpacity(0.25)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(purpose.icon, color: purpose.accent, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr('${purpose.titleVi}\n${purpose.bannerVi}'),
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: purpose.accent,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: tr('Tìm trong danh sách đã gán…'),
                      prefixIcon: const Icon(Icons.search, size: 20),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    onSubmitted: (_) async {
                      _page = 1;
                      await _loadAssigned();
                    },
                  ),
                ),
                IconButton(
                  onPressed: _loading
                      ? null
                      : () async {
                          _page = 1;
                          await _loadAssigned();
                        },
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                tr('$_total sản phẩm đang gán máy này'),
                style: const TextStyle(
                    fontSize: 12, color: PosTheme.textSecondary),
              ),
            ),
          ),
          if (_inactiveAssigned > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Material(
                color: Colors.orange.shade50,
                borderRadius: BorderRadius.circular(10),
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.warning_amber_rounded,
                      color: Colors.orange.shade800),
                  title: Text(
                    tr(
                      '$_inactiveAssigned món ngừng bán vẫn đang gắn máy này',
                    ),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.orange.shade900,
                    ),
                  ),
                  trailing: canEdit
                      ? TextButton(
                          onPressed: _busy ? null : _clearInactiveAssigned,
                          child: Text(tr('Gỡ hết')),
                        )
                      : null,
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _assigned.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                tr(
                                  'Chưa có sản phẩm trên máy này.\n'
                                  'Bấm «Thêm / chuyển SP» để gán hoặc chuyển từ máy khác.',
                                ),
                                textAlign: TextAlign.center,
                              ),
                              if (canEdit) ...[
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                  onPressed: _addProducts,
                                  icon: const Icon(Icons.add),
                                  label: Text(tr('Thêm / chuyển SP')),
                                ),
                              ],
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 88),
                        itemCount: _assigned.length +
                            (_total > _pageSize ? 1 : 0),
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          if (_total > _pageSize && i == 0) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  IconButton(
                                    onPressed: _page <= 1
                                        ? null
                                        : () async {
                                            _page--;
                                            await _loadAssigned();
                                          },
                                    icon: const Icon(Icons.chevron_left),
                                  ),
                                  Text(tr('$_page / $totalPages')),
                                  IconButton(
                                    onPressed: _page >= totalPages
                                        ? null
                                        : () async {
                                            _page++;
                                            await _loadAssigned();
                                          },
                                    icon: const Icon(Icons.chevron_right),
                                  ),
                                ],
                              ),
                            );
                          }
                          final idx = _total > _pageSize ? i - 1 : i;
                          if (idx < 0 || idx >= _assigned.length) {
                            return const SizedBox.shrink();
                          }
                          final p = _assigned[idx];
                          return ListTile(
                            title: Text(trLabel(p.name)),
                            subtitle: Text(tr(p.productCode)),
                            trailing: canEdit
                                ? IconButton(
                                    tooltip: tr('Bỏ gán'),
                                    onPressed: _busy ? null : () => _removeProduct(p),
                                    icon: const Icon(Icons.link_off,
                                        color: Colors.redAccent),
                                  )
                                : null,
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

enum _ProductAssignFilter { all, unassigned, other, onThis }

class _AddProductsSheet extends StatefulWidget {
  const _AddProductsSheet({
    required this.printerId,
    required this.printerName,
    required this.purpose,
    required this.isLabel,
  });

  final String printerId;
  final String printerName;
  final PosAssignPrinterPurpose purpose;
  final bool isLabel;

  @override
  State<_AddProductsSheet> createState() => _AddProductsSheetState();
}

class _AddProductsSheetState extends State<_AddProductsSheet> {
  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  List<_CategoryItem> _categories = [];
  List<_ProductItem> _products = [];
  final _selectedProductIds = <String>{};
  final _selectedCategoryIds = <String>{};
  bool _selectAll = false;
  int _page = 1;
  int _productTotal = 0;
  static const _pageSize = 40;
  String? _lastProductsError;
  _ProductAssignFilter _filter = _ProductAssignFilter.all;
  /// Xác nhận chuyển máy ngay trong sheet (tránh dialog bị che).
  _ConflictPrompt? _conflictPrompt;
  String? _actionBanner;
  bool _actionBannerError = false;
  bool _mineLocal = false;
  final _deviceLane = <String, String>{};
  final _devicePrinterNames = <String, String>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _lanePrinterId(_ProductItem p) {
    if (_mineLocal) {
      // Chỉ map trên thiết bị này — không lấy DefaultPrinterId cửa hàng (máy POS khác).
      // Gán trỏ máy nội bộ đã xóa thì lúc in cũng bỏ qua → coi như chưa gán.
      final id = _deviceLane[p.id]?.trim() ?? '';
      if (id.isEmpty ||
          id.toLowerCase() == widget.printerId.toLowerCase() ||
          _devicePrinterNames.containsKey(id.toLowerCase())) {
        return id;
      }
      return '';
    }
    return (widget.isLabel ? p.labelPrinterId : p.defaultPrinterId)?.trim() ??
        '';
  }

  String _lanePrinterName(_ProductItem p) {
    if (_mineLocal) {
      final id = _lanePrinterId(p);
      if (id.isEmpty) return '';
      if (id.toLowerCase() == widget.printerId.toLowerCase()) {
        return widget.printerName;
      }
      return _devicePrinterNames[id.toLowerCase()] ?? 'máy in khác trên máy này';
    }
    return (widget.isLabel ? p.labelPrinterName : p.defaultPrinterName)
            ?.trim() ??
        (widget.isLabel ? 'máy tem khác' : 'máy khác');
  }

  bool _isOnThis(_ProductItem p) {
    final id = _lanePrinterId(p);
    return id.isNotEmpty &&
        id.toLowerCase() == widget.printerId.toLowerCase();
  }

  /// Máy nội bộ: «máy khác» = máy nội bộ khác trên thiết bị này (không gồm máy Agent / máy POS khác).
  bool _isOther(_ProductItem p) {
    final id = _lanePrinterId(p);
    return id.isNotEmpty &&
        id.toLowerCase() != widget.printerId.toLowerCase();
  }

  bool _isUnassigned(_ProductItem p) => _lanePrinterId(p).isEmpty;

  void _selectAllOnPage() {
    setState(() {
      _selectAll = false;
      for (final p in _filteredProducts) {
        _selectedProductIds.add(p.id);
      }
    });
  }

  void _selectCategory(_CategoryItem c, bool selected) {
    setState(() {
      _selectAll = false;
      if (selected) {
        // Chỉ đánh dấu nhóm — API gán cả nhóm; không tick trùng SP để tránh đếm 3+3=6.
        _selectedCategoryIds.add(c.id);
      } else {
        _selectedCategoryIds.remove(c.id);
      }
    });
  }

  bool _isChecked(_ProductItem p) {
    if (_selectAll) return true;
    if (_selectedProductIds.contains(p.id)) return true;
    final cid = (p.categoryId ?? '').trim();
    return cid.isNotEmpty && _selectedCategoryIds.contains(cid);
  }

  List<_ProductItem> get _filteredProducts {
    switch (_filter) {
      case _ProductAssignFilter.unassigned:
        return _products.where(_isUnassigned).toList();
      case _ProductAssignFilter.other:
        return _products.where(_isOther).toList();
      case _ProductAssignFilter.onThis:
        return _products.where(_isOnThis).toList();
      case _ProductAssignFilter.all:
        return _products;
    }
  }

  int get _selectedOtherCount => _selectedProductIds.where((id) {
        final p = _products.where((x) => x.id == id).firstOrNull;
        return p != null && _isOther(p);
      }).length;

  Future<void> _load() async {
    setState(() => _loading = true);
    String? err;
    try {
      await _refreshMineLocal();
      final catRes = await _api.getPosProductPrinterCategories();
      if (catRes['isSuccess'] == true && catRes['data'] is List) {
        _categories = (catRes['data'] as List)
            .whereType<Map>()
            .map((e) => _CategoryItem.fromJson(Map<String, dynamic>.from(e)))
            .where((c) => c.id.isNotEmpty)
            .toList();
      } else if (catRes['isSuccess'] != true) {
        err = catRes['message']?.toString();
      }
      await _loadProducts();
      if (_products.isEmpty && _productTotal == 0 && err == null) {
        if (_lastProductsError != null) err = _lastProductsError;
      }
    } catch (e) {
      err = AppErrorUtils.userMessage(e);
      debugPrint('AddProductsSheet._load: $e');
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        if (err != null && err.isNotEmpty) {
          NotificationOverlayManager().showError(
            title: 'Không tải được sản phẩm',
            message: err,
          );
        }
      }
    }
  }

  Future<void> _loadProducts() async {
    _lastProductsError = null;
    final res = await _api.getPosProductPrinterProducts(
      search: _searchCtrl.text,
      page: _page,
      pageSize: _pageSize,
      forLabel: widget.isLabel,
      ownerDeviceId:
          _mineLocal ? await PosPrintDeviceScope.myDeviceId() : null,
      deviceLocalOnly: _mineLocal,
    );
    if (res['isSuccess'] == true && res['data'] is Map) {
      final data = Map<String, dynamic>.from(res['data'] as Map);
      _productTotal = _readInt(data, 'total') ?? 0;
      final items = data['items'] ?? data['Items'];
      if (items is List) {
        _products = items
            .whereType<Map>()
            .map((e) => _ProductItem.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => p.id.isNotEmpty && p.id != 'null')
            .toList();
      } else {
        _products = [];
        _lastProductsError = 'Máy chủ chưa trả danh sách hàng. Thử lại sau ít phút.';
      }
    } else {
      _products = [];
      _productTotal = 0;
      _lastProductsError =
          res['message']?.toString() ?? 'Không tải được danh sách sản phẩm';
    }
    if (_mineLocal) {
      // Cả map của thiết bị (mọi máy nội bộ) — trước chỉ lấy máy này nên món đã gán
      // máy nội bộ khác hiện «Chưa gán» rồi bị chuyển máy mà không hỏi.
      _deviceLane
        ..clear()
        ..addAll(await PosDeviceProductPrinters.instance
            .laneSnapshot(label: widget.isLabel));
    }
  }

  /// Máy nội bộ: «Tất cả» / nhóm → danh sách món cụ thể (gán lưu trên thiết bị, không lên server).
  Future<List<_ProductItem>> _expandLocalSelection() async {
    final wantCats = <String>{};
    if (!_selectAll && _selectedCategoryIds.isNotEmpty) {
      // Gồm nhóm con — giống server gán cả nhóm (IncludeChildCategories).
      wantCats.addAll(_selectedCategoryIds);
      var grew = true;
      while (grew) {
        grew = false;
        for (final c in _categories) {
          final parent = (c.parentId ?? '').trim();
          if (parent.isNotEmpty &&
              wantCats.contains(parent) &&
              wantCats.add(c.id)) {
            grew = true;
          }
        }
      }
    }
    final out = <_ProductItem>[];
    final owner = await PosPrintDeviceScope.myDeviceId();
    for (var page = 1; page <= 100; page++) {
      final res = await _api.getPosProductPrinterProducts(
        page: page,
        pageSize: 200,
        forLabel: widget.isLabel,
        ownerDeviceId: owner,
        deviceLocalOnly: true,
      );
      if (res['isSuccess'] != true || res['data'] is! Map) {
        throw Exception(
            res['message']?.toString() ?? 'Không tải được danh sách sản phẩm');
      }
      final data = Map<String, dynamic>.from(res['data'] as Map);
      final raw = data['items'] ?? data['Items'];
      if (raw is! List || raw.isEmpty) break;
      for (final e in raw.whereType<Map>()) {
        final p = _ProductItem.fromJson(Map<String, dynamic>.from(e));
        if (p.id.isEmpty || p.id == 'null') continue;
        if (_selectAll || wantCats.contains((p.categoryId ?? '').trim())) {
          out.add(p);
        }
      }
      final total = _readInt(data, 'total') ?? 0;
      if (raw.length < 200 || page * 200 >= total) break;
    }
    return out;
  }

  Future<void> _refreshMineLocal() async {
    await PosPrintOrchestrator.instance.refreshConfig();
    final p =
        PosPrintOrchestrator.instance.printerByIdExact(widget.printerId);
    if (p != null) {
      _mineLocal = await PosPrintDeviceScope.isOwnedDeviceLocal(p);
    } else {
      final local = await PosLocalPrintersStore.instance
          .byStorePrinterId(widget.printerId);
      _mineLocal = local != null;
    }
    if (_mineLocal) {
      final locals = await PosLocalPrintersStore.instance.loadAll();
      _devicePrinterNames
        ..clear()
        ..addEntries([
          for (final x in locals)
            if ((x.storePrinterId ?? '').trim().isNotEmpty)
              MapEntry(x.storePrinterId!.trim().toLowerCase(), x.name),
        ]);
    }
  }

  int get _selectionEstimate {
    if (_selectAll) return _productTotal;
    var n = 0;
    // Đếm theo nhóm (cả nhóm trên server) — không cộng thêm SP đã tick trùng nhóm.
    final coveredCats = <String>{};
    for (final c in _categories.where((x) => _selectedCategoryIds.contains(x.id))) {
      n += c.productCount;
      coveredCats.add(c.id);
    }
    for (final id in _selectedProductIds) {
      final p = _products.where((x) => x.id == id).firstOrNull;
      final cid = (p?.categoryId ?? '').trim();
      if (cid.isNotEmpty && coveredCats.contains(cid)) continue;
      n++;
    }
    return n;
  }

  /// [warning] = cần người dùng xác nhận, không phải hỏng — đừng báo «Lỗi gán máy in».
  void _snack(String message, {bool error = false, bool warning = false}) {
    if (!mounted) return;
    setState(() {
      _actionBanner = message;
      _actionBannerError = error || warning;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(tr(message)),
        backgroundColor: warning
            ? Colors.orange.shade800
            : error
                ? Colors.red.shade700
                : SboxColors.okSwatch.shade700,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: error || warning ? 4 : 3),
      ),
    );
    // Overlay ngoài sheet thường bị modal che — vẫn gọi để hiện sau khi đóng.
    if (warning) {
      NotificationOverlayManager()
          .showWarning(title: 'Gán máy in', message: message);
    } else if (error) {
      NotificationOverlayManager()
          .showError(title: 'Không gán được máy in', message: message);
    } else {
      NotificationOverlayManager()
          .showSuccess(title: 'Gán máy in', message: message);
    }
  }

  void _toggleProduct(_ProductItem p, bool select) {
    setState(() {
      if (select) {
        _selectedProductIds.add(p.id);
      } else {
        _selectedProductIds.remove(p.id);
        final cid = (p.categoryId ?? '').trim();
        if (cid.isNotEmpty) _selectedCategoryIds.remove(cid);
      }
    });
  }

  /// Chọn xong → bấm 1 nút. Có món máy khác thì hỏi xác nhận rồi force chuyển.
  Future<void> _submit() async {
    if (_saving) return;
    if (!_selectAll &&
        _selectedProductIds.isEmpty &&
        _selectedCategoryIds.isEmpty) {
      _snack('Chọn sản phẩm (hoặc nhóm / Tất cả) rồi bấm Gán / Chuyển',
          error: true);
      return;
    }
    await _doAssign(forceReassign: false, openConfirmIfNeeded: true);
  }

  Future<void> _doAssign({
    required bool forceReassign,
    bool openConfirmIfNeeded = false,
    bool localSkipOthers = false,
  }) async {
    setState(() {
      _saving = true;
      if (forceReassign) _conflictPrompt = null;
    });
    try {
      final ids = _selectedProductIds
          .where((id) => id.isNotEmpty && id != 'null')
          .toList();
      debugPrint(
        'AssignProducts: printer=${widget.printerId} force=$forceReassign '
        'all=$_selectAll cats=${_selectedCategoryIds.length} ids=${ids.length}',
      );
      if (_mineLocal) {
        // Gán lưu trên thiết bị (không lên server — tránh đè gán máy Agent).
        // «Tất cả» / nhóm: tải danh sách món rồi gán từng món trên máy này.
        final expanded = _selectAll || _selectedCategoryIds.isNotEmpty
            ? await _expandLocalSelection()
            : const <_ProductItem>[];
        final byId = <String, _ProductItem>{
          for (final p in _products) p.id: p,
          for (final p in expanded) p.id: p,
        };
        final chosen = <String>{...ids, ...expanded.map((p) => p.id)};
        _ProductItem item(String id) =>
            byId[id] ?? _ProductItem(id: id, productCode: '', name: id);
        // Mỗi món chỉ 1 máy nội bộ / lane: món đang ở máy nội bộ khác → hỏi trước khi chuyển.
        final others = [
          for (final id in chosen)
            if (_isOther(item(id))) item(id),
        ];
        var localIds = chosen.toList();
        if (localSkipOthers) {
          final skip = others.map((p) => p.id).toSet();
          localIds = localIds.where((id) => !skip.contains(id)).toList();
        } else if (others.isNotEmpty && !forceReassign) {
          setState(() => _conflictPrompt = _ConflictPrompt.batch(others));
          _snack(
            'Có ${others.length} món đang gán máy in khác trên máy này — xác nhận để chuyển',
            warning: true,
          );
          return;
        }
        if (localIds.isEmpty) {
          _snack(
            chosen.isEmpty
                ? 'Chọn sản phẩm rồi bấm Gán'
                : 'Các món đã chọn đều đang thuộc máy khác',
            error: true,
          );
          return;
        }
        final before =
            await PosDeviceProductPrinters.instance.laneSnapshot(label: widget.isLabel);
        await PosDeviceProductPrinters.instance.assignProducts(
          printerId: widget.printerId,
          productIds: localIds,
          label: widget.isLabel,
        );
        // Máy đang «In hộ»: máy chủ chỉ biết món lúc bật chia sẻ — đồng bộ món mới / món chuyển máy.
        await _syncSharedAfterDeviceAssign(
          isLabel: widget.isLabel,
          assignedPrinterId: widget.printerId,
          previousOwners: {
            for (final id in localIds)
              if (before[id] != null) id: before[id]!,
          },
        );
        _snack(
          'Đã gán ${localIds.length} món trên máy này. '
          'In ở máy in dùng chung vẫn theo phần gán của máy in đó.',
        );
        if (mounted) Navigator.pop(context, true);
        return;
      }
      final res = await _api.assignProductsToPosPrinter(
        widget.printerId,
        allProducts: _selectAll,
        categoryIds: _selectedCategoryIds.toList(),
        productIds: ids,
        forceReassign: forceReassign,
        forLabel: widget.isLabel,
      );
      debugPrint('AssignProducts result: $res');

      if (res['isSuccess'] != true) {
        final msg = res['message']?.toString() ?? 'Không gán / chuyển được';
        if (msg.toLowerCase().contains('không hợp lệ')) {
          _snack(
            'Máy in này chưa có trên máy chủ. Đóng màn này, mở lại Thiết lập SBOX › Máy in rồi gán món lại. Chi tiết: $msg',
            error: true,
          );
        } else {
          _snack(msg, error: true);
        }
        return;
      }

      final raw = res['data'];
      final data = raw is Map ? Map<String, dynamic>.from(raw) : null;
      final needsConfirm =
          data?['needsConfirm'] == true || data?['NeedsConfirm'] == true;

      if (needsConfirm && !forceReassign && openConfirmIfNeeded) {
        final conflictsRaw = data?['conflicts'] ?? data?['Conflicts'];
        final items = <_ProductItem>[];
        if (conflictsRaw is List) {
          for (final e in conflictsRaw) {
            if (e is! Map) continue;
            final m = Map<String, dynamic>.from(e);
            final curId =
                (m['currentPrinterId'] ?? m['CurrentPrinterId'])?.toString();
            final curName = (m['currentPrinterName'] ??
                    m['CurrentPrinterName'])
                ?.toString();
            items.add(_ProductItem(
              id: (m['productId'] ?? m['ProductId'] ?? '').toString(),
              productCode:
                  (m['productCode'] ?? m['ProductCode'] ?? '').toString(),
              name: (m['productName'] ?? m['ProductName'] ?? '').toString(),
              defaultPrinterId: widget.isLabel ? null : curId,
              defaultPrinterName: widget.isLabel ? null : curName,
              labelPrinterId: widget.isLabel ? curId : null,
              labelPrinterName: widget.isLabel ? curName : null,
            ));
          }
        }
        // Fallback: dùng selection local nếu API không trả chi tiết.
        if (items.isEmpty) {
          items.addAll(
            _products.where(
                (p) => _selectedProductIds.contains(p.id) && _isOther(p)),
          );
        }
        if (items.isEmpty && (_selectAll || _selectedCategoryIds.isNotEmpty)) {
          final n = data == null
              ? '?'
              : '${_readInt(data, 'conflictCount') ?? '?'}';
          items.add(_ProductItem(
            id: '_batch',
            productCode: '',
            name: data?['message']?.toString() ??
                '$n món đang ở máy khác',
          ));
        }
        setState(() => _conflictPrompt = _ConflictPrompt.batch(items));
        _snack(
          'Có ${items.where((e) => e.id != '_batch').length} món đang gán máy khác — xác nhận để chuyển',
          warning: true,
        );
        return;
      }

      final updated = data != null ? (_readInt(data, 'updated') ?? 0) : 0;
      final already =
          data != null ? (_readInt(data, 'alreadyAssigned') ?? 0) : 0;
      final total = data != null ? (_readInt(data, 'total') ?? 0) : 0;
      final serverMsg = data?['message']?.toString();

      if (updated == 0 && already == 0 && total == 0) {
        _snack(
          serverMsg ??
              res['message']?.toString() ??
              'Không có sản phẩm nào được cập nhật',
          error: true,
        );
        return;
      }

      await PosProductPrinterService.instance.invalidate();
      final msg = forceReassign && updated > 0
          ? 'Đã chuyển $updated sản phẩm sang «${widget.printerName}»'
          : updated > 0
              ? 'Đã gán $updated sản phẩm vào «${widget.printerName}»'
              : already > 0
                  ? '$already sản phẩm vốn đã gán máy này'
                  : 'Đã gán sản phẩm';
      _snack(msg);
      if (mounted) Navigator.pop(context, true);
    } catch (e, st) {
      debugPrint('AssignProducts error: $e\n$st');
      _snack(AppErrorUtils.userMessage(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _resolveConflict(String choice) async {
    final prompt = _conflictPrompt;
    if (prompt == null) return;

    if (choice == 'cancel') {
      setState(() => _conflictPrompt = null);
      _snack('Đã hủy — chưa chuyển máy', warning: true);
      return;
    }
    if (choice == 'move') {
      // Chọn xong → chuyển một lần (force).
      await _doAssign(forceReassign: true, openConfirmIfNeeded: false);
      return;
    }
    if (choice == 'skip') {
      setState(() => _conflictPrompt = null);
      if (_mineLocal) {
        await _doAssign(forceReassign: false, localSkipOthers: true);
        return;
      }
      if (_selectAll || _selectedCategoryIds.isNotEmpty) {
        _snack(
          'Đang chọn nhóm/Tất cả — hãy bấm «Chuyển sang máy này» hoặc bỏ chọn nhóm',
          error: true,
        );
        return;
      }
      final freeIds = _selectedProductIds.where((id) {
        final p = _products.where((x) => x.id == id).firstOrNull;
        return p == null || !_isOther(p);
      }).toList();
      if (freeIds.isEmpty) {
        _snack('Các món đã chọn đều đang thuộc máy khác', error: true);
        return;
      }
      setState(() {
        _selectedProductIds
          ..clear()
          ..addAll(freeIds);
      });
      await _doAssign(forceReassign: false, openConfirmIfNeeded: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalPages = (_productTotal / _pageSize).ceil().clamp(1, 9999);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final purpose = widget.purpose;
    final filtered = _filteredProducts;
    final otherOnPage = _products.where(_isOther).length;

    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets.bottom),
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Stack(
          children: [
            Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr('Gán SP → ${widget.printerName}'),
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: purpose.accent.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      tr(
                        '${purpose.titleVi}: chọn nhanh (hết trang / cả nhóm) rồi bấm Gán hoặc Chuyển. '
                        '${purpose.bannerVi}'
                        '${_mineLocal ? ' Gán ở đây chỉ áp dụng khi in thẳng từ máy này. In ở máy in dùng chung thì theo phần gán của máy in đó.' : ''}',
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: purpose.accent,
                      ),
                    ),
                  ),
                ),
                if (_actionBanner != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Material(
                      color: _actionBannerError
                          ? Colors.red.shade50
                          : SboxColors.okSwatch.shade50,
                      borderRadius: BorderRadius.circular(10),
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          _actionBannerError
                              ? Icons.error_outline
                              : Icons.check_circle_outline,
                          color: _actionBannerError
                              ? Colors.red.shade700
                              : SboxColors.okSwatch.shade700,
                        ),
                        title: Text(
                          tr(_actionBanner!),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _actionBannerError
                                ? Colors.red.shade900
                                : SboxColors.okSwatch.shade900,
                          ),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(() => _actionBanner = null),
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilterChip(
                        label: Text(tr(widget.isLabel
                            ? 'Tất cả hàng đang bán ($_productTotal)'
                            : 'Tất cả hàng đang bán ($_productTotal)')),
                        selected: _selectAll,
                        onSelected: _saving
                            ? null
                            : (v) => setState(() {
                                  _selectAll = v;
                                  if (v) {
                                    _selectedProductIds.clear();
                                    _selectedCategoryIds.clear();
                                  }
                                }),
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.done_all, size: 16),
                        label: Text(tr('Chọn hết trang')),
                        onPressed: _saving ? null : _selectAllOnPage,
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.clear_all, size: 16),
                        label: Text(tr('Bỏ chọn')),
                        onPressed: _saving
                            ? null
                            : () => setState(() {
                                  _selectAll = false;
                                  _selectedProductIds.clear();
                                  _selectedCategoryIds.clear();
                                }),
                      ),
                      ChoiceChip(
                        label: Text(tr('Lọc: tất cả')),
                        selected: _filter == _ProductAssignFilter.all,
                        onSelected: (_) =>
                            setState(() => _filter = _ProductAssignFilter.all),
                      ),
                      ChoiceChip(
                        label: Text(tr(widget.isLabel
                            ? 'Chưa gán tem'
                            : 'Chưa gán bếp')),
                        selected: _filter == _ProductAssignFilter.unassigned,
                        onSelected: (_) => setState(
                            () => _filter = _ProductAssignFilter.unassigned),
                      ),
                      ChoiceChip(
                        label: Text(tr(widget.isLabel
                            ? 'Tem máy khác ($otherOnPage)'
                            : 'Bếp máy khác ($otherOnPage)')),
                        selected: _filter == _ProductAssignFilter.other,
                        onSelected: (_) => setState(
                            () => _filter = _ProductAssignFilter.other),
                      ),
                      ChoiceChip(
                        label: Text(tr('Máy này')),
                        selected: _filter == _ProductAssignFilter.onThis,
                        onSelected: (_) => setState(
                            () => _filter = _ProductAssignFilter.onThis),
                      ),
                    ],
                  ),
                ),
                if (_categories.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(tr('Nhóm hàng'),
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  ),
                  SizedBox(
                    height: 40,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: _categories.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (_, i) {
                        final c = _categories[i];
                        final sel = _selectedCategoryIds.contains(c.id);
                        return FilterChip(
                          label: Text(tr('Cả nhóm: ${c.name} (${c.productCount})')),
                          selected: sel,
                          onSelected: _saving || _selectAll
                              ? null
                              : (v) => _selectCategory(c, v),
                        );
                      },
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: tr('Tìm mã, tên hàng…'),
                      prefixIcon: const Icon(Icons.search, size: 20),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    onSubmitted: (_) async {
                      _page = 1;
                      await _loadProducts();
                      setState(() {});
                    },
                  ),
                ),
                if (_selectedProductIds.isNotEmpty || _selectAll)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Material(
                      color: _selectedOtherCount > 0
                          ? Colors.orange.shade50
                          : SboxColors.brand50,
                      borderRadius: BorderRadius.circular(10),
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          _selectedOtherCount > 0
                              ? Icons.swap_horiz
                              : Icons.check_circle_outline,
                          color: _selectedOtherCount > 0
                              ? Colors.orange.shade800
                              : SboxColors.brand800,
                        ),
                        title: Text(
                          tr(
                            _selectAll
                                ? 'Sẽ gán $_productTotal món đang bán (không gồm món ngừng bán)'
                                : 'Đã chọn ${_selectionEstimate} món'
                                    '${_selectedOtherCount > 0 ? ' · $_selectedOtherCount đang máy khác' : ''}'
                                    ' — bấm nút dưới một lần',
                          ),
                          style: TextStyle(
                            fontSize: 12,
                            color: _selectedOtherCount > 0
                                ? Colors.orange.shade900
                                : SboxColors.brand900,
                          ),
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : filtered.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      // Đang tìm mà không ra món → nói rõ là không khớp từ khóa,
                                      // không báo «cửa hàng không có sản phẩm».
                                      _lastProductsError != null
                                          ? tr(_lastProductsError!)
                                          : (_searchCtrl.text.trim().isNotEmpty
                                              ? tr('Không có sản phẩm khớp «${_searchCtrl.text.trim()}».')
                                              : tr(_products.isEmpty
                                                  ? 'Không có sản phẩm trong cửa hàng.'
                                                  : 'Không có sản phẩm trong bộ lọc này.')),
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 12),
                                    FilledButton.icon(
                                      onPressed: () async {
                                        _page = 1;
                                        await _load();
                                      },
                                      icon: const Icon(Icons.refresh),
                                      label: Text(tr('Thử lại')),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: filtered.length +
                                  (_productTotal > _pageSize ? 1 : 0),
                              itemBuilder: (_, i) {
                                final hasPager = _productTotal > _pageSize;
                                if (hasPager && i == 0) {
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        IconButton(
                                          onPressed: _page <= 1
                                              ? null
                                              : () async {
                                                  _page--;
                                                  await _loadProducts();
                                                  setState(() {});
                                                },
                                          icon: const Icon(Icons.chevron_left),
                                        ),
                                        Text(tr(' / ')),
                                        IconButton(
                                          onPressed: _page >= totalPages
                                              ? null
                                              : () async {
                                                  _page++;
                                                  await _loadProducts();
                                                  setState(() {});
                                                },
                                          icon:
                                              const Icon(Icons.chevron_right),
                                        ),
                                      ],
                                    ),
                                  );
                                }
                                final idx = hasPager ? i - 1 : i;
                                if (idx < 0 || idx >= filtered.length) {
                                  return const SizedBox.shrink();
                                }
                                final p = filtered[idx];
                                final checked = _isChecked(p);
                                final other = _isOther(p);
                                final onThis = _isOnThis(p);
                                return CheckboxListTile(
                                  value: checked,
                                  onChanged: _saving || _selectAll
                                      ? null
                                      : (v) => _toggleProduct(p, v == true),
                                  title: Text(
                                    trLabel(p.name),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(tr(p.productCode),
                                          style: const TextStyle(fontSize: 11)),
                                      const SizedBox(height: 4),
                                      Wrap(
                                        spacing: 6,
                                        children: [
                                          if (onThis)
                                            _StatusChip(
                                              label: 'Đã trên máy này',
                                              color: SboxColors.okSwatch.shade700,
                                            ),
                                          if (other)
                                            _StatusChip(
                                              label:
                                                  'Đã gán ${widget.isLabel ? 'tem' : 'bếp'}: ${_lanePrinterName(p)}',
                                              color: Colors.orange.shade800,
                                            ),
                                          if (!onThis && !other)
                                            _StatusChip(
                                              label: 'Chưa gán',
                                              color: Colors.blueGrey,
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                  isThreeLine: true,
                                  dense: true,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                );
                              },
                            ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if ((_selectedOtherCount > 0 || _selectAll) &&
                            !_saving)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: FilledButton.icon(
                              onPressed: () => _doAssign(
                                forceReassign: true,
                                openConfirmIfNeeded: false,
                              ),
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.orange.shade800,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                              ),
                              icon: const Icon(Icons.swap_horiz),
                              label: Text(
                                tr(_selectAll
                                    ? 'Chuyển tất cả sang máy này'
                                    : 'Chuyển ${_selectedOtherCount} món sang máy này'),
                              ),
                            ),
                          ),
                        FilledButton(
                          onPressed: _saving ? null : _submit,
                          style: FilledButton.styleFrom(
                            backgroundColor: purpose.accent,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          child: _saving
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(
                                  tr(_selectAll
                                      ? 'Gán tất cả (hỏi nếu trùng máy)'
                                      : 'Gán ${_selectionEstimate > 0 ? _selectionEstimate : ''} sản phẩm đã chọn'),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (_conflictPrompt != null)
              Positioned.fill(
                child: Material(
                  color: SboxColors.textSecondary,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Card(
                        margin: const EdgeInsets.all(24),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                tr('Có món đã gán máy khác'),
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                tr(
                                  'Xác nhận chuyển lựa chọn sang «${widget.printerName}».',
                                ),
                              ),
                              const SizedBox(height: 8),
                              ..._conflictPrompt!.items
                                  .where((p) => p.id != '_batch')
                                  .take(5)
                                  .map(
                                    (p) => Text(
                                      '• ${p.name} → «${trLabel(_lanePrinterName(p))}»',
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: _saving
                                    ? null
                                    : () => _resolveConflict('move'),
                                style: FilledButton.styleFrom(
                                  backgroundColor: purpose.accent,
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 14),
                                ),
                                child: Text(tr('Chuyển sang máy này')),
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton(
                                onPressed: _saving
                                    ? null
                                    : () => _resolveConflict('skip'),
                                child: Text(tr('Chỉ gán món chưa gán')),
                              ),
                              TextButton(
                                onPressed: _saving
                                    ? null
                                    : () => _resolveConflict('cancel'),
                                child: Text(tr('Hủy')),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}


class _ConflictPrompt {
  _ConflictPrompt._(this.items, {required this.isSingle});
  factory _ConflictPrompt.single(_ProductItem p) =>
      _ConflictPrompt._([p], isSingle: true);
  factory _ConflictPrompt.batch(List<_ProductItem> items) =>
      _ConflictPrompt._(items, isSingle: false);

  final List<_ProductItem> items;
  final bool isSingle;
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        tr(label),
        style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _PrinterSummary {
  _PrinterSummary({
    required this.id,
    required this.name,
    this.productCount = 0,
    this.isDeviceLocal = false,
    this.ownerDeviceId,
    bool isLabel = false,
    this.documentTypes = const [],
    this.hasOnlineAgent = true,
    this.listedByAgent = true,
  }) : isLabelFlag = isLabel;

  final String id;
  final String name;
  final int productCount;
  final bool isDeviceLocal;
  final String? ownerDeviceId;

  _PrinterSummary copyWith({int? productCount}) => _PrinterSummary(
        id: id,
        name: name,
        productCount: productCount ?? this.productCount,
        isDeviceLocal: isDeviceLocal,
        ownerDeviceId: ownerDeviceId,
        isLabel: isLabelFlag,
        documentTypes: documentTypes,
        hasOnlineAgent: hasOnlineAgent,
        listedByAgent: listedByAgent,
      );

  /// Máy in trùng tên (cắm lại USB sinh bản ghi mới) khiến món gán vào máy
  /// không Agent nào nhận lệnh: phiếu nằm hàng đợi rồi hết hạn, không ra giấy.
  final bool hasOnlineAgent;

  /// Còn trong chip AssignedPrinterIds của ≥1 Agent (kể cả offline).
  final bool listedByAgent;

  /// 0 món + cửa hàng + không còn trên Agent → ẩn/dọn.
  /// May cloud khong con tren chip Agent (ke ca con mon dang gan).
  bool get isOrphanEmpty => !isDeviceLocal && !listedByAgent;


  /// Cờ thô từ server (hãng / khổ giấy) — chỉ dùng khi máy chưa cấu hình chứng từ.
  final bool isLabelFlag;
  final List<String> documentTypes;

  /// Nhãn hiển thị và lane gán phải cùng một gốc, nếu không máy hiện «Báo kho»
  /// lại ghi vào lane tem → gán xong SP biến mất khỏi danh sách.
  PosAssignPrinterPurpose get purpose =>
      purposeForAssignLane(isLabel: isLabel, roles: documentTypes);

  bool get isLabel =>
      assignLaneIsLabel(isLabelPrinter: isLabelFlag, roles: documentTypes);

  factory _PrinterSummary.fromJson(Map<String, dynamic> j) => _PrinterSummary(
        id: (j['printerId'] ?? j['PrinterId'] ?? j['id'] ?? j['Id'])
            .toString(),
        name:
            (j['printerName'] ?? j['PrinterName'] ?? j['name'] ?? j['Name'] ?? '')
                .toString(),
        productCount: (j['productCount'] as num?)?.toInt() ??
            (j['ProductCount'] as num?)?.toInt() ??
            0,
        isDeviceLocal:
            j['isDeviceLocal'] == true || j['IsDeviceLocal'] == true,
        ownerDeviceId:
            (j['ownerDeviceId'] ?? j['OwnerDeviceId'])?.toString(),
        isLabel: j['isLabel'] == true ||
            j['IsLabel'] == true ||
            (j['printerBrand'] ?? j['PrinterBrand'])
                    ?.toString()
                    .toLowerCase() ==
                'label',
        documentTypes: () {
          final raw = j['documentTypes'] ?? j['DocumentTypes'];
          if (raw is! List) return const <String>[];
          return raw.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
        }(),
        // Server cũ không trả cờ này → coi như có Agent, tránh cảnh báo sai.
        hasOnlineAgent: (j['hasOnlineAgent'] ?? j['HasOnlineAgent']) == null
            ? true
            : (j['hasOnlineAgent'] == true || j['HasOnlineAgent'] == true),
        listedByAgent: (j['listedByAgent'] ?? j['ListedByAgent']) == null
            ? false
            : (j['listedByAgent'] == true || j['ListedByAgent'] == true),
      );
}

class _ProductItem {
  _ProductItem({
    required this.id,
    required this.productCode,
    required this.name,
    this.categoryId,
    this.categoryName,
    this.defaultPrinterId,
    this.defaultPrinterName,
    this.labelPrinterId,
    this.labelPrinterName,
    this.isActive = true,
  });

  final String id;
  final String productCode;
  final String name;
  final String? categoryId;
  final String? categoryName;
  final String? defaultPrinterId;
  final String? defaultPrinterName;
  final String? labelPrinterId;
  final String? labelPrinterName;
  final bool isActive;

  factory _ProductItem.fromJson(Map<String, dynamic> j) => _ProductItem(
        id: (j['id'] ?? j['Id'] ?? j['productId'] ?? j['ProductId']).toString(),
        productCode: (j['productCode'] ?? j['ProductCode'] ?? '').toString(),
        name: (j['name'] ?? j['Name'] ?? '').toString(),
        categoryId: (j['categoryId'] ?? j['CategoryId'])?.toString(),
        categoryName:
            j['categoryName']?.toString() ?? j['CategoryName']?.toString(),
        // Lane phiếu bếp
        defaultPrinterId: (j['defaultPrinterId'] ??
                j['DefaultPrinterId'] ??
                j['printerId'] ??
                j['PrinterId'])
            ?.toString(),
        defaultPrinterName: (j['defaultPrinterName'] ??
                j['DefaultPrinterName'] ??
                j['printerName'] ??
                j['PrinterName'])
            ?.toString(),
        // Lane tem — tách riêng, không đè phiếu bếp
        labelPrinterId: (j['labelPrinterId'] ??
                j['LabelPrinterId'] ??
                j['defaultLabelPrinterId'] ??
                j['DefaultLabelPrinterId'])
            ?.toString(),
        labelPrinterName: (j['labelPrinterName'] ??
                j['LabelPrinterName'] ??
                j['defaultLabelPrinterName'] ??
                j['DefaultLabelPrinterName'])
            ?.toString(),
        isActive: j['isActive'] != false && j['IsActive'] != false,
      );
}

class _CategoryItem {
  _CategoryItem({
    required this.id,
    required this.name,
    this.parentId,
    this.productCount = 0,
  });

  final String id;
  final String name;
  final String? parentId;
  final int productCount;

  factory _CategoryItem.fromJson(Map<String, dynamic> j) => _CategoryItem(
        id: (j['id'] ?? j['Id']).toString(),
        name: (j['name'] ?? j['Name'] ?? '').toString(),
        parentId: (j['parentId'] ?? j['ParentId'])?.toString(),
        productCount: (j['productCount'] as num?)?.toInt() ??
            (j['ProductCount'] as num?)?.toInt() ??
            0,
      );
}

int? _readInt(Map<String, dynamic> map, String key) {
  final camel = map[key];
  if (camel is num) return camel.toInt();
  final pascal = map[key[0].toUpperCase() + key.substring(1)];
  if (pascal is num) return pascal.toInt();
  return null;
}
