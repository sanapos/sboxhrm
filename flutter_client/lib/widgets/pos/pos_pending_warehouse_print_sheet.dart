import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_sale_order.dart';
import '../../models/pos_store_printer.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/number_formatter.dart';
import '../../utils/pos_pending_print_store.dart';
import '../../utils/pos_print_orchestrator.dart';
import '../../utils/pos_print_problem.dart';
import '../../utils/pos_printer_situation.dart';
import '../../utils/pos_table_label.dart';
import '../../utils/pos_thermal_printer_settings.dart';
import '../notification_overlay.dart';
import 'pos_theme.dart';

/// Một lần «In lại» ra sao.
enum PendingPrintRetryResult {
  /// Đã ra giấy.
  printed,

  /// Phiếu đã ra giấy từ trước (máy chủ báo, hoặc người bán xác nhận): bỏ khỏi hộp, không in thêm.
  already,

  /// Đã gửi lại lệnh cho thiết bị cắm máy in, chưa biết đã ra giấy. Vẫn chưa in thì phiếu quay lại hộp.
  sent,

  /// Đã gửi lại lệnh nhưng chưa thiết bị nào nhận: phiếu còn trong hộp.
  waiting,

  /// Máy in đang in đúng phiếu này: chờ, không in thêm.
  printing,

  /// Chưa in được, phiếu còn trong hộp.
  failed,
}

/// Câu báo khi «In lại» chỉ gửi lại lệnh cho thiết bị cắm máy in, chưa biết đã ra giấy.
const kPendingRetrySentMessage = 'Sau 1 phút máy in chưa in thì app sẽ báo lại.';

/// Hộp «Phiếu chưa in»: phiếu bếp, tem ly, hóa đơn, phiếu kho hỏng cùng lý do gom một nhóm, lý do ghi một lần.
///
/// [read] danh sách phiếu đang chờ; [changes] báo khi danh sách đổi (máy in vừa in xong, phiếu khác hỏng thêm) để hộp
/// đang mở đổi theo.
///
/// [retry] in lại một phiếu rồi tự gỡ phiếu khi xong. Không chọn máy in thì in ở máy in của phiếu; `thisDevice`: máy in đã
/// bật ở màn «Tùy chọn in» của thiết bị này (chỉ phiếu kho).
///
/// [drop] bỏ các phiếu, không in nữa. [refresh] tải lại máy in của quán. [openPrinters] mở màn Máy in, null khi tài khoản
/// không có quyền.
///
/// [storeProblemCount] số phiếu chưa in của cả quán, gồm phiếu gửi từ máy khác; [onOpenStoreQueue] mở danh sách đó.
Future<void> showPendingWarehousePrintSheet({
  required BuildContext context,
  required PosPendingPrintSnapshot Function() read,
  required Future<PendingPrintRetryResult> Function(Object job, {PosStorePrinter? printer, bool thisDevice}) retry,
  required void Function(List<Object> jobs) drop,
  Listenable? changes,
  Future<void> Function()? refresh,
  Future<void> Function()? openPrinters,
  int storeProblemCount = 0,
  VoidCallback? onOpenStoreQueue,
}) async {
  if (read().isEmpty) return;
  final shop = await PosPrinterSituation.read();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    useSafeArea: true,
    builder: (_) => _PendingPrintSheet(
      shop: shop,
      read: read,
      retry: retry,
      drop: drop,
      changes: changes,
      refresh: refresh,
      openPrinters: openPrinters,
      storeProblemCount: storeProblemCount,
      onOpenStoreQueue: onOpenStoreQueue,
    ),
  );
}

/// Một phiếu trong hộp, đã đổi thành chữ để hiện.
class _Slip {
  _Slip({
    required this.job,
    required this.kind,
    required this.at,
    required this.where,
    required this.items,
    required this.problem,
  });

  final Object job;
  final PosSlipKind kind;
  final DateTime at;

  /// «Bàn 2 · Trong nhà», «Hóa đơn HD0123».
  final String where;

  /// «1 Cơm cuộn cá ngừ, 2 Trà đào».
  final String items;
  final PosPrintProblem problem;

  /// Phiếu này sau một lần in lại hỏng: mã phiếu có thể đã đổi, giờ báo thì không.
  bool same(_Slip o) => o.at == at && o.kind == kind && o.where == where;

  /// Bếp nhận phiếu cũ dễ làm món lần hai; hóa đơn, phiếu kho in muộn không sao.
  bool get riskyWhenOld =>
      (kind == PosSlipKind.kitchen || kind == PosSlipKind.kitchenVoid || kind == PosSlipKind.cupLabel) &&
      DateTime.now().difference(at) > const Duration(minutes: 30);
}

class _PendingPrintSheet extends StatefulWidget {
  const _PendingPrintSheet({
    required this.shop,
    required this.read,
    required this.retry,
    required this.drop,
    required this.changes,
    required this.refresh,
    required this.openPrinters,
    required this.storeProblemCount,
    required this.onOpenStoreQueue,
  });

  final PosPrinterSituation shop;
  final PosPendingPrintSnapshot Function() read;
  final Future<PendingPrintRetryResult> Function(Object job, {PosStorePrinter? printer, bool thisDevice}) retry;
  final void Function(List<Object> jobs) drop;
  final Listenable? changes;
  final Future<void> Function()? refresh;
  final Future<void> Function()? openPrinters;
  final int storeProblemCount;
  final VoidCallback? onOpenStoreQueue;

  @override
  State<_PendingPrintSheet> createState() => _PendingPrintSheetState();
}

class _PendingPrintSheetState extends State<_PendingPrintSheet> {
  late PosPrinterSituation _shop = widget.shop;
  String? _deviceId;
  bool _thisDevicePrinter = false;

  /// «Đang in 2/6…», null khi không in gì.
  String? _progress;

  @override
  void initState() {
    super.initState();
    widget.changes?.addListener(_onChanged);
    unawaited(_reload());
  }

  @override
  void dispose() {
    widget.changes?.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    _closeIfEmpty();
  }

  Future<void> _reload() async {
    final me = await PosPrintOrchestrator.stableDeviceId();
    final own = (await PosThermalPrinterSettings.load()).enabled;
    if (!mounted) return;
    setState(() {
      _deviceId = me;
      _thisDevicePrinter = own;
    });
    // Máy in vừa bật lại, vừa cài hay vừa xóa thì lý do của phiếu cũng phải đổi theo.
    await widget.refresh?.call();
    await _readShop();
  }

  Future<void> _readShop() async {
    final shop = await PosPrinterSituation.read();
    if (mounted) setState(() => _shop = shop);
  }

  void _closeIfEmpty() {
    if (!mounted || _progress != null || !widget.read().isEmpty) return;
    // Đang mở hộp hỏi phía trên thì đợi hộp đó đóng đã, không thì đóng nhầm.
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  // ---------- phiếu và nhóm ----------

  List<_Slip> _slips() {
    final s = widget.read();
    // Hộp chỉ có phiếu bếp thì tên bàn là đủ; có thêm hóa đơn, tem thì phải ghi rõ đâu là phiếu bếp.
    final mixed = s.kitchen.isNotEmpty && s.kitchen.length < s.totalCount;
    return [
      for (final j in s.kitchen)
        _Slip(
          job: j,
          kind: j.isCancel ? PosSlipKind.kitchenVoid : PosSlipKind.kitchen,
          at: j.sentAt,
          where: _named(j.isCancel ? 'Phiếu hủy' : (mixed ? 'Phiếu bếp' : ''), j.tableName, j.orderNo),
          items: _items([for (final l in j.lines) (l.qty, l.productName)]),
          problem: _shop.describe(
            slip: j.isCancel ? PosSlipKind.kitchenVoid : PosSlipKind.kitchen,
            reason: j.errorMessage,
            printerId: j.printerId,
            printerName: j.printerName,
          ),
        ),
      for (final j in s.cups)
        _Slip(
          job: j,
          kind: PosSlipKind.cupLabel,
          at: j.createdAt,
          where: _named('Tem ly', j.tableLabel ?? '', j.orderNo),
          items: _items([for (final t in j.tickets) (1, t.productName)]),
          problem: _shop.describe(slip: PosSlipKind.cupLabel, reason: j.errorMessage),
        ),
      for (final j in s.sales)
        _Slip(
          job: j,
          kind: PosSlipKind.invoice,
          at: j.createdAt,
          where: _order('Hóa đơn', j.order),
          items: _items([for (final l in j.order.lines) (l.qty, l.productName)]),
          problem: _shop.describe(slip: PosSlipKind.invoice, reason: j.errorMessage),
        ),
      for (final j in s.warehouse)
        _Slip(
          job: j,
          kind: PosSlipKind.warehouse,
          at: j.createdAt,
          where: _order('Phiếu kho', j.order),
          items: _items([for (final l in j.lines) (l.qty, l.productName)]),
          problem: _shop.describe(
            slip: PosSlipKind.warehouse,
            reason: j.errorMessage ?? j.reason.label,
            printerId: j.printerId,
            printerName: j.printerName,
          ),
        ),
    ]..sort((a, b) => b.at.compareTo(a.at));
  }

  /// «Trong nhà · Bàn 4» → «Bàn 4 · Trong nhà»: người bán tìm phiếu theo bàn. Đơn không gắn bàn thì ghi mã đơn.
  static String _named(String what, String table, String? orderNo) {
    final cut = table.lastIndexOf(' · ');
    final place = cut < 0 ? table.trim() : '${table.substring(cut + 3)} · ${table.substring(0, cut)}';
    final no = (orderNo ?? '').trim();
    final where = place.isEmpty || place == formatPosTableLabel() ? no : place;
    if (what.isEmpty) return where.isEmpty ? tr('Phiếu bếp') : where;
    return where.isEmpty ? tr(what) : '${tr(what)} · $where';
  }

  static String _order(String what, PosSaleOrder o) {
    final table = formatPosTableLabel(areaName: o.serviceAreaName, tableName: o.serviceResourceName, fallback: '');
    return [
      if (o.orderNo.isEmpty) tr(what) else '${tr(what)} ${o.orderNo}',
      if (table.isNotEmpty) table,
    ].join(' · ');
  }

  static String _items(List<(num, String)> lines) {
    final qty = <String, num>{};
    for (final (q, name) in lines) {
      final n = trLabel(name.trim());
      qty[n] = (qty[n] ?? 0) + q;
    }
    // Dấu cách cứng: số lượng không nằm lại cuối dòng trên khi tên món xuống dòng.
    return [for (final e in qty.entries) '${formatViQty(e.value)}\u00A0${e.key}'].join(', ');
  }

  /// Nhóm có phiếu mới nhất nằm trên.
  Map<String, List<_Slip>> _groups(List<_Slip> slips) {
    final groups = <String, List<_Slip>>{};
    for (final s in slips) {
      groups.putIfAbsent(s.problem.groupKey, () => []).add(s);
    }
    return groups;
  }

  /// Máy in khác của quán in được các phiếu này. Tem ly có luật chọn máy in tem riêng nên không cho chọn.
  List<PosStorePrinter> _othersFor(List<_Slip> slips) {
    if (slips.any((s) => s.kind == PosSlipKind.cupLabel)) return const [];
    final own = slips.first.problem.printerId.toLowerCase();
    final list = [
      for (final p in PosPrintOrchestrator.uniquePrintersForPicker(_shop.printers, deviceId: _deviceId))
        if (!p.isLabelPrinter && p.id.toLowerCase() != own) p,
    ];
    int rank(PosStorePrinter p) => (_here(p) ? 0 : p.isOnline ? 1 : 2) * 2 + (_invoiceOnly(p) ? 1 : 0);
    return list..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  /// Chọn được cho phiếu bếp nhưng phải nói rõ: phiếu sẽ ra ở quầy chứ không ra ở bếp.
  static bool _invoiceOnly(PosStorePrinter p) =>
      !p.documentTypes.contains(PosCloudDocumentTypes.kitchenSlip) &&
      !p.documentTypes.contains(PosCloudDocumentTypes.kitchenVoid);

  bool _here(PosStorePrinter p) => _shop.installedHere.contains(p.id.toLowerCase());

  bool _canPick(List<_Slip> slips) =>
      _othersFor(slips).isNotEmpty || _thisDevicePrinter && slips.every((s) => s.kind == PosSlipKind.warehouse);

  // ---------- in lại, bỏ ----------

  Future<void> _reprint(List<_Slip> picked, {PosStorePrinter? printer, bool thisDevice = false}) async {
    if (_progress != null) return;
    var slips = picked;
    final old = picked.where((s) => s.riskyWhenOld).length;
    if (picked.length > 1 && old > 0) {
      final all = await _askOld(old, picked.length);
      if (all == null || !mounted) return _closeIfEmpty();
      if (!all) slips = picked.where((s) => !s.riskyWhenOld).toList();
    }
    final n = slips.length;
    final got = <PendingPrintRetryResult, int>{};
    PosPrintProblem? whyLeft() => _slips().where((s) => slips.any(s.same)).firstOrNull?.problem;
    // Phiếu báo trước ra giấy trước.
    for (final (i, s) in slips.reversed.indexed) {
      if (!mounted) return;
      setState(() => _progress = n == 1 ? 'Đang in…' : 'Đang in ${i + 1}/$n…');
      var r = PendingPrintRetryResult.failed;
      try {
        r = await widget.retry(s.job, printer: printer, thisDevice: thisDevice);
      } catch (e) {
        debugPrint('Pending print retry: $e');
      }
      got[r] = (got[r] ?? 0) + 1;
      // Máy in không kết nối được thì các phiếu sau cũng vậy, thử tiếp chỉ mất thêm vài giây mỗi phiếu.
      if (r == PendingPrintRetryResult.failed &&
          mounted &&
          _slips().where(s.same).firstOrNull?.problem.kind == PosPrintProblemKind.notConnected) {
        break;
      }
    }
    if (!mounted) return;
    setState(() => _progress = null);
    await _readShop();
    if (!mounted) return;
    _tell(n, got, whyLeft());
    _closeIfEmpty();
  }

  static void _tell(int n, Map<PendingPrintRetryResult, int> got, PosPrintProblem? why) {
    int count(PendingPrintRetryResult r) => got[r] ?? 0;
    final already = count(PendingPrintRetryResult.already);
    final sent = count(PendingPrintRetryResult.sent);
    final busy = count(PendingPrintRetryResult.printing);
    // Gồm cả phiếu chưa tới lượt vì máy in không kết nối được.
    final left = n - count(PendingPrintRetryResult.printed) - already - sent;
    final notify = NotificationOverlayManager();
    if (left > 0 && left == busy) {
      notify.show(
        title: left == 1 ? 'Máy in đang in phiếu này' : 'Máy in đang in $left phiếu',
        message: 'Đợi khoảng 1 phút, giấy chưa ra thì bấm In lại.',
        compact: true,
        duration: const Duration(seconds: 5),
        relatedEntityType: kPosPrintNotifyKind,
      );
    } else if (left > 0) {
      final waiting = count(PendingPrintRetryResult.waiting) > 0 && why?.kind == PosPrintProblemKind.otherDeviceOff;
      notify.showWarning(
        title: n == 1
            ? 'Phiếu vẫn chưa in'
            : left == n
                ? '$n phiếu vẫn chưa in'
                : 'Còn $left trong $n phiếu chưa in',
        message: [
          tr(why?.brief ?? printSendFailedMessage),
          if (waiting) tr('Mở lại trong 5 phút thì phiếu tự in.'),
        ].join(' '),
        relatedEntityType: kPosPrintNotifyKind,
      );
    } else if (already == n) {
      notify.showSuccess(
        title: 'Phiếu đã in từ trước',
        message: 'Đã bỏ khỏi danh sách, không in thêm.',
        relatedEntityType: kPosPrintNotifyKind,
      );
    } else if (sent > 0) {
      notify.show(
        title: 'Đã gửi lại ${n - already} phiếu',
        message: kPendingRetrySentMessage,
        compact: true,
        duration: const Duration(seconds: 5),
        relatedEntityType: kPosPrintNotifyKind,
      );
    } else {
      notify.showSuccess(title: 'Đã in lại ${n - already} phiếu', message: '', relatedEntityType: kPosPrintNotifyKind);
    }
  }

  /// true = in cả phiếu cũ, false = chỉ in phiếu mới, null = thôi.
  Future<bool?> _askOld(int old, int n) => showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('$old phiếu đã hơn 30 phút')),
          content: Text(tr('Bếp có thể đã làm các món này, in lại thì dễ làm trùng.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Không in'))),
            if (old < n) ...[
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('In cả $n phiếu'))),
              FilledButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Chỉ in ${n - old} phiếu mới'))),
            ] else
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Vẫn in $n phiếu'))),
          ],
        ),
      );

  Future<void> _pickThenPrint(List<_Slip> slips) async {
    final kitchen = slips.any((s) => s.kind == PosSlipKind.kitchen || s.kind == PosSlipKind.kitchenVoid);
    final warehouse = slips.every((s) => s.kind == PosSlipKind.warehouse);
    Widget option(BuildContext ctx, String name, String note, ({PosStorePrinter? printer}) value) => SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, value),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(note, style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
            ]),
          ),
        );
    final to = await showDialog<({PosStorePrinter? printer})>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr(slips.length == 1 ? 'In phiếu này ở máy in nào?' : 'In ${slips.length} phiếu ở máy in nào?')),
        children: [
          if (warehouse && _thisDevicePrinter)
            option(ctx, tr('Máy in của thiết bị này'), tr('Máy in đã bật ở Tùy chọn in'), (printer: null)),
          for (final p in _othersFor(slips))
            option(
              ctx,
              trLabel(p.name),
              [
                if (kitchen && _invoiceOnly(p)) tr('Máy in hóa đơn'),
                tr(_here(p) ? 'Cài trên máy này' : (p.isOnline ? 'Đang kết nối' : 'Đang tắt hoặc mất mạng')),
              ].join(' · '),
              (printer: p),
            ),
        ],
      ),
    );
    if (to == null || !mounted) return _closeIfEmpty();
    await _reprint(slips, printer: to.printer, thisDevice: to.printer == null);
  }

  Future<void> _drop(List<_Slip> slips) async {
    final n = slips.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(n == 1 ? 'Bỏ phiếu này?' : 'Bỏ $n phiếu này?')),
        content: Text(n == 1 ? '${slips.single.where}\n${slips.single.items}' : tr('Các phiếu này sẽ không in nữa.')),
        actions: _dropActions(ctx, n),
      ),
    );
    if (ok == true) widget.drop([for (final s in slips) s.job]);
    _closeIfEmpty();
  }

  List<Widget> _dropActions(BuildContext ctx, int n) => [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Giữ lại'))),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
          onPressed: n == 0 ? null : () => Navigator.pop(ctx, true),
          child: Text(tr(n == 1 ? 'Bỏ phiếu' : 'Bỏ $n phiếu')),
        ),
      ];

  /// Có từ hai nhóm thì cho chọn bỏ nhóm nào: phiếu của máy in đang tắt thường cũ, nhóm kia có khi vừa hỏng.
  Future<void> _dropAll(Map<String, List<_Slip>> groups) async {
    if (groups.length < 2) return _drop(groups.values.single);
    final keep = <String>{};
    List<_Slip> chosen() => [
          for (final e in groups.entries)
            if (!keep.contains(e.key)) ...e.value,
        ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tr('Bỏ phiếu nào?')),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final e in groups.entries)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: !keep.contains(e.key),
                onChanged: (v) => setD(() => v == true ? keep.remove(e.key) : keep.add(e.key)),
                title: Text(tr(e.value.first.problem.title), style: const TextStyle(fontSize: 15)),
                subtitle: Text(tr('${e.value.length} phiếu')),
              ),
          ]),
          actions: _dropActions(ctx, chosen().length),
        ),
      ),
    );
    if (ok == true) widget.drop([for (final s in chosen()) s.job]);
    _closeIfEmpty();
  }

  /// Chạm một phiếu: in lại, đổi máy in hay bỏ riêng phiếu đó.
  Future<void> _openSlip(_Slip s) async {
    final actions = <(IconData, String, Color?, VoidCallback)>[
      if (_canRetry(s)) (Icons.refresh, 'In lại phiếu này', null, () => _reprint([s])),
      if (_canPick([s])) (Icons.print_outlined, 'In ở máy in khác', null, () => _pickThenPrint([s])),
      (Icons.close, 'Bỏ phiếu này', SboxColors.danger, () => _drop([s])),
    ];
    final run = await showDialog<VoidCallback>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(s.where),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(s.items, style: const TextStyle(fontSize: 14, height: 1.4, color: SboxColors.slate700)),
          ),
          for (final (icon, label, color, then) in actions)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              leading: Icon(icon, color: color ?? SboxColors.primary),
              title: Text(tr(label), style: TextStyle(fontWeight: FontWeight.w600, color: color)),
              onTap: () => Navigator.pop(ctx, then),
            ),
        ],
      ),
    );
    if (!mounted) return;
    run?.call();
    _closeIfEmpty();
  }

  /// Phiếu kho: app không biết vừa gán máy in cho hàng hay chưa nên luôn cho in lại để dò lại.
  bool _canRetry(_Slip s) => s.problem.canRetry || s.kind == PosSlipKind.warehouse;

  // ---------- giao diện ----------

  @override
  Widget build(BuildContext context) {
    final slips = _slips();
    final groups = _groups(slips);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.86),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 32,
              height: 4,
              margin: const EdgeInsets.only(top: 10),
              decoration: BoxDecoration(color: SboxColors.slate300, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 8, 6),
            child: Row(children: [
              const Icon(Icons.print_disabled_outlined, color: Color(0xFFEA580C)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tr('Phiếu chưa in (${slips.length})'),
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                ),
              ),
              if (_progress != null) ...[
                const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
                  child: Text(tr(_progress!), style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ] else if (slips.length > 1)
                TextButton(
                  onPressed: () => _dropAll(groups),
                  style: TextButton.styleFrom(foregroundColor: SboxColors.danger),
                  child: Text(tr('Bỏ tất cả')),
                ),
            ]),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              children: [
                for (final g in groups.values) _group(g),
                _storeQueueLink(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _group(List<_Slip> slips) {
    final p = slips.first.problem;
    final (icon, ink, fill) = switch (p.kind) {
      PosPrintProblemKind.noPrinter || PosPrintProblemKind.dishUnassigned => (
          Icons.info_outline,
          SboxColors.slate500,
          SboxColors.slate100
        ),
      PosPrintProblemKind.printerReady || PosPrintProblemKind.backOnline => (
          Icons.print_outlined,
          const Color(0xFF15803D),
          SboxColors.successSoft
        ),
      _ => (Icons.print_disabled_outlined, const Color(0xFFB45309), const Color(0xFFFFF7E6)),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: ink.withAlpha(115)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ColoredBox(
            color: fill,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(icon, size: 20, color: ink),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(tr(p.title), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.3)),
                  ),
                ]),
                const SizedBox(height: 4),
                Text(tr(p.detail), style: const TextStyle(fontSize: 13, height: 1.4, color: SboxColors.slate700)),
                const SizedBox(height: 10),
                _buttons(slips),
              ]),
            ),
          ),
          for (final (i, s) in slips.indexed) ...[
            if (i > 0) const Divider(height: 1),
            _row(s, menu: slips.length > 1 || _canPick([s])),
          ],
        ]),
      ),
    );
  }

  Widget _buttons(List<_Slip> slips) {
    final n = slips.length;
    final idle = _progress == null;
    final retry = slips.any(_canRetry);
    final pick = _canPick(slips);
    final install = widget.openPrinters;
    return Row(children: [
      for (final (i, b) in [
        if (retry)
          _button(n == 1 ? 'In lại' : 'In lại $n phiếu', Icons.refresh, idle ? () => _reprint(slips) : null, main: true),
        if (!retry && install != null)
          _button('Cài máy in', Icons.add, idle ? () => _install(install) : null)
        else if (pick)
          _button(retry ? 'Chọn máy in khác' : 'In ở máy in khác', Icons.print_outlined, idle ? () => _pickThenPrint(slips) : null),
        if (!retry)
          _button(n == 1 ? 'Bỏ phiếu' : 'Bỏ $n phiếu', Icons.close, idle ? () => _drop(slips) : null, danger: true),
      ].indexed) ...[
        if (i > 0) const SizedBox(width: 8),
        Expanded(child: b),
      ],
    ]);
  }

  Future<void> _install(Future<void> Function() open) async {
    await open();
    if (!mounted) return;
    _closeIfEmpty();
    await _reload();
  }

  Widget _button(String label, IconData icon, VoidCallback? onPressed, {bool main = false, bool danger = false}) {
    final text = FittedBox(fit: BoxFit.scaleDown, child: Text(tr(label), maxLines: 1));
    const pad = EdgeInsets.symmetric(horizontal: 8);
    return SizedBox(
      height: 42,
      child: main
          ? FilledButton.icon(
              onPressed: onPressed,
              icon: Icon(icon, size: 18),
              label: text,
              style: FilledButton.styleFrom(padding: pad),
            )
          : OutlinedButton.icon(
              onPressed: onPressed,
              icon: Icon(icon, size: 18),
              label: text,
              style: OutlinedButton.styleFrom(
                padding: pad,
                backgroundColor: Colors.white,
                foregroundColor: danger ? SboxColors.danger : SboxColors.primary,
              ),
            ),
    );
  }

  Widget _row(_Slip s, {required bool menu}) {
    final idle = _progress == null;
    return InkWell(
      onTap: menu && idle ? () => _openSlip(s) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 9, 0, 9),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Text(s.where, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700))),
                const SizedBox(width: 8),
                Text(_when(s.at), style: const TextStyle(fontSize: 12.5, height: 1.6, color: SboxColors.slate500)),
              ]),
              const SizedBox(height: 2),
              Text(s.items, style: const TextStyle(fontSize: 13.5, height: 1.35, color: SboxColors.slate700)),
            ]),
          ),
          IconButton(
            tooltip: tr('Bỏ phiếu'),
            onPressed: idle ? () => _drop([s]) : null,
            icon: const Icon(Icons.close, size: 18, color: SboxColors.slate400),
            constraints: const BoxConstraints.tightFor(width: 40, height: 40),
            padding: EdgeInsets.zero,
          ),
        ]),
      ),
    );
  }

  static String _when(DateTime at) {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = at.toLocal();
    final now = DateTime.now();
    final clock = '${two(t.hour)}:${two(t.minute)}';
    return t.year == now.year && t.month == now.month && t.day == now.day ? clock : '${two(t.day)}/${two(t.month)} $clock';
  }

  /// Phiếu gửi từ điện thoại, máy khác của quán không nằm trong hộp này.
  Widget _storeQueueLink() {
    final open = widget.onOpenStoreQueue;
    if (open == null) return const SizedBox.shrink();
    final n = widget.storeProblemCount;
    return Material(
      color: SboxColors.slate100,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _progress != null
            ? null
            : () {
                Navigator.pop(context);
                open();
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(children: [
            const Icon(Icons.storefront_outlined, size: 20, color: SboxColors.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                tr(n > 0 ? 'Phiếu in của cả quán · $n phiếu chưa in' : 'Phiếu in của cả quán'),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
            ),
            const Icon(Icons.chevron_right, color: PosTheme.textSecondary),
          ]),
        ),
      ),
    );
  }
}

/// Nút máy in có badge phiếu treo trên header thu ngân.
class PosPendingPrintIconButton extends StatelessWidget {
  const PosPendingPrintIconButton({
    super.key,
    required this.pendingCount,
    required this.onTap,
    this.iconColor = Colors.white,
    this.compact = false,
  });

  final int pendingCount;
  final VoidCallback onTap;
  final Color iconColor;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tooltip = tr(pendingCount > 0
        ? 'Phiếu chưa in ($pendingCount)'
        : 'Phiếu in treo');
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 48,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                Icon(
                  pendingCount > 0
                      ? Icons.print_disabled_outlined
                      : Icons.receipt_long_outlined,
                  size: compact ? 24 : 26,
                  color: pendingCount > 0 ? Colors.orange.shade200 : iconColor,
                ),
                if (pendingCount > 0)
                  Positioned(
                    right: 2,
                    top: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade700,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white, width: 1),
                      ),
                      constraints:
                          const BoxConstraints(minWidth: 16, minHeight: 16),
                      child: Text(
                        tr(pendingCount > 99 ? '99+' : '$pendingCount'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
