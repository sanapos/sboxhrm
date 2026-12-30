import 'package:flutter/foundation.dart';

import 'pos_kitchen_print.dart';
import 'pos_pending_print_store.dart';
import 'pos_print_alert.dart';
import 'pos_print_orchestrator.dart';
import 'pos_print_problem.dart';
import 'pos_print_template_runtime.dart';
import 'pos_printer_situation.dart';

/// Kết quả một lần gửi phiếu bếp.
class KitchenSendResult {
  const KitchenSendResult({this.unprinted, this.noPrinterNote = ''});

  /// Phiếu chưa ra giấy, đã vào «In treo». null = máy in đã nhận hết.
  final PosUnprinted? unprinted;

  /// Quán chưa có máy in bếp: món vẫn tới bếp, không có phiếu giấy nào để in lại nên không giữ phiếu.
  final String noPrinterNote;
}

/// Gửi phiếu bếp (báo hoặc hủy) tới các máy in rồi gom mọi phiếu chưa ra giấy thành MỘT kết quả.
///
/// Một lần báo có thể chia nhiều máy in, mỗi máy hỏng một kiểu. Trước đây máy nào hỏng báo máy đó, phiếu treo lại báo thêm
/// sau 12 giây.
///
/// [idPrefix] đầu mã phiếu treo: `kitchen`, `kcancel`, `kitchen_pay`. [keep] đưa phiếu vào «In treo». [onLate]: máy in đã
/// nhận lệnh nhưng một lúc sau vẫn chưa in, khi hàm này đã trả kết quả; phiếu cũng đã qua [keep].
Future<KitchenSendResult> sendKitchenSlips({
  required String idPrefix,
  required String tableName,
  required bool isCancel,
  required List<KitchenTicketLine> lines,
  required String senderName,
  String? orderNo,
  PosKitchenSlipInfo? slipInfo,
  bool skipDedup = false,
  required void Function(PendingKitchenPrintJob job) keep,
  void Function(PosUnprinted late)? onLate,
}) async {
  final slip = isCancel ? PosSlipKind.kitchenVoid : PosSlipKind.kitchen;
  final failed = <PendingKitchenPrintJob>[];
  var sending = true;

  PendingKitchenPrintJob job(
    String id,
    List<KitchenTicketLine> jobLines,
    String? why, {
    String? printerId,
    String? printerName,
  }) =>
      PendingKitchenPrintJob(
        id: id,
        isCancel: isCancel,
        tableName: tableName,
        senderName: senderName,
        orderNo: orderNo,
        lines: jobLines,
        slipInfo: slipInfo,
        printerId: printerId,
        printerName: printerName,
        errorMessage: why,
      );
  String failId(String? printerId) =>
      '${idPrefix}_fail_${printerId ?? ''}_${DateTime.now().millisecondsSinceEpoch}_${failed.length}';

  Future<List<PosPrintProblem>> describe(List<PendingKitchenPrintJob> jobs) async {
    final shop = await PosPrinterSituation.read();
    return [
      for (final j in jobs)
        shop.describe(slip: slip, reason: j.errorMessage, printerId: j.printerId, printerName: j.printerName),
    ];
  }

  Future<void> late(PendingKitchenPrintJob j) async {
    keep(j);
    onLate?.call(PosUnprinted(
      slip: slip,
      problems: await describe([j]),
      count: j.lines.length,
      total: lines.length,
    ));
  }

  bool ok;
  try {
    ok = await printKitchenCompactSlip(
      tableName: tableName,
      isCancel: isCancel,
      lines: lines,
      senderName: senderName,
      orderNo: orderNo,
      slipInfo: slipInfo,
      skipDedup: skipDedup,
      waitForCompletion: false,
      showFeedback: false,
      onCloudHang: ({
        required String jobId,
        required String printerId,
        required String printerName,
        required List<KitchenTicketLine> lines,
        String? referenceNo,
      }) {
        final j = job(
          '${idPrefix}_hang_$jobId',
          lines,
          PosPrintOrchestrator.instance.hangReason(jobId, printerName, printerId: printerId),
          printerId: printerId,
          printerName: printerName,
        );
        if (sending) {
          failed.add(j);
        } else {
          late(j);
        }
      },
      onPrinterFailed: ({
        required String printerId,
        required String printerName,
        required List<KitchenTicketLine> lines,
        required String errorMessage,
      }) =>
          failed.add(job(failId(printerId), lines, errorMessage, printerId: printerId, printerName: printerName)),
    );
  } catch (e) {
    debugPrint('sendKitchenSlips: $e');
    ok = false;
  }
  if (!ok && failed.isEmpty) failed.add(job(failId(null), lines, await kitchenPrintFailureReason()));
  sending = false;
  if (failed.isEmpty) return const KitchenSendResult();

  final problems = await describe(failed);
  if (problems.every((p) => p.kind == PosPrintProblemKind.noPrinter)) {
    return KitchenSendResult(noPrinterNote: problems.first.brief);
  }
  failed.forEach(keep);
  final unsent = Set<KitchenTicketLine>.identity()..addAll([for (final j in failed) ...j.lines]);
  return KitchenSendResult(
    unprinted: PosUnprinted(slip: slip, problems: problems, count: unsent.length, total: lines.length),
  );
}
