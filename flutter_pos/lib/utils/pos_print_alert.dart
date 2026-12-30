import 'package:flutter/foundation.dart';

import '../l10n/app_tr.dart';
import '../widgets/notification_overlay.dart';
import 'pos_print_problem.dart';

/// Một loại giấy chưa ra trong một lần bấm.
class PosUnprinted {
  const PosUnprinted({
    required this.slip,
    required this.problems,
    this.count = 0,
    this.total = 0,
    this.partly = false,
  });

  final PosSlipKind slip;
  final List<PosPrintProblem> problems;

  /// Số món chưa có phiếu trên tổng số món của lần gửi.
  final int count;
  final int total;

  /// Đã ra giấy ở một máy in, còn máy in khác thì chưa.
  final bool partly;

  bool get maybePrinted =>
      problems.isNotEmpty && problems.every((p) => p.kind == PosPrintProblemKind.maybePrinted);
}

/// Tiêu đề thẻ. [sent] là việc đã xong («Đã báo bếp 3 món»), rỗng khi việc đó đã có thông báo riêng.
String posUnprintedTitle(String sent, List<PosUnprinted> items) {
  if (sent.isNotEmpty) {
    return [
      sent,
      for (final u in items)
        switch (u.slip) {
          PosSlipKind.cupLabel => tr('chưa in tem ly'),
          _ when u.maybePrinted => tr('phiếu giấy có thể đã in'),
          _ when u.count > 0 && u.count < u.total => tr('${u.count} món chưa in phiếu giấy'),
          _ => tr('chưa in phiếu giấy'),
        },
    ].join(', ');
  }
  if (items.length == 1) {
    final u = items.single;
    if (u.maybePrinted) {
      return tr(switch (u.slip) {
        PosSlipKind.invoice => 'Hóa đơn có thể đã in',
        PosSlipKind.cupLabel => 'Tem ly có thể đã in',
        PosSlipKind.kitchenVoid => 'Phiếu hủy bếp có thể đã in',
        PosSlipKind.warehouse => 'Phiếu kho có thể đã in',
        PosSlipKind.kitchen => 'Phiếu bếp có thể đã in',
      });
    }
    if (u.partly && u.slip == PosSlipKind.invoice) return tr('Hóa đơn chưa in đủ');
    if (u.partly && u.slip == PosSlipKind.warehouse) return tr('Phiếu kho chưa in đủ');
    return tr(switch (u.slip) {
      PosSlipKind.invoice => 'Hóa đơn chưa in',
      PosSlipKind.cupLabel => 'Tem ly chưa in',
      PosSlipKind.kitchenVoid => 'Phiếu hủy bếp chưa in',
      PosSlipKind.warehouse => 'Phiếu kho chưa in',
      PosSlipKind.kitchen => 'Phiếu bếp chưa in',
    });
  }
  final names = {
    for (final u in items)
      tr(switch (u.slip) {
        PosSlipKind.invoice => 'hóa đơn',
        PosSlipKind.cupLabel => 'tem ly',
        PosSlipKind.kitchenVoid => 'phiếu hủy bếp',
        PosSlipKind.warehouse => 'phiếu kho',
        PosSlipKind.kitchen => 'phiếu bếp',
      }),
  };
  return '${tr('Chưa in')}: ${names.join(', ')}';
}

/// Giấy chưa ra của MỘT lần bấm (báo bếp, hủy bếp, thu tiền…), báo bằng một thẻ.
///
/// Phiếu bếp, tem, hóa đơn hỏng lần lượt trong vài giây. Trước đây mỗi thứ một thông báo, thẻ sau đè thẻ trước nên người
/// bán chỉ kịp thấy cái cuối. Nay thêm lỗi nào thì thẻ cũ được thay bằng thẻ nói đủ các lỗi từ đầu.
class PosPrintAlert {
  PosPrintAlert({this.sent = '', this.place = '', this.onOpen, this.canOpen});

  final String sent;

  /// Bàn của phiếu, đứng đầu nội dung khi người bán có thể đang xem bàn khác.
  final String place;

  /// Mở hộp «Phiếu chưa in».
  final VoidCallback? onOpen;

  /// Màn có hộp «Phiếu chưa in» còn mở không.
  final bool Function()? canOpen;

  final _items = <PosUnprinted>[];

  List<PosUnprinted> get items => List.unmodifiable(_items);

  /// [kept]: phiếu đã vào «In treo», bấm thẻ thì mở hộp phiếu.
  void add(PosUnprinted item, {bool kept = true}) {
    _items.add(item);
    final open = kept && (canOpen?.call() ?? true) ? onOpen : null;
    NotificationOverlayManager().showWarning(
      title: posUnprintedTitle(sent, _items),
      message: [
        if (place.isNotEmpty) '$place.',
        posPrintProblemsBrief([for (final u in _items) ...u.problems], tr: tr),
      ].join(' '),
      relatedEntityType: kPosPrintNotifyKind,
      duration: const Duration(seconds: 8),
      actionLabel: open == null ? null : 'Xem phiếu',
      onTap: open,
    );
  }
}

/// Lời báo món đã tới bếp: [title] «Đã báo bếp 3 món», [place] bàn của món. [note]: điều cần nói thêm (quán chưa có máy in
/// bếp) — khi đó hiện thành thẻ đọc được trọn câu thay vì viên gọn.
void showKitchenSent(String title, {String place = '', String note = ''}) {
  if (note.isEmpty) {
    NotificationOverlayManager().showSuccess(title: title, message: place, relatedEntityType: kPosPrintNotifyKind);
    return;
  }
  NotificationOverlayManager().show(
    title: title,
    message: note,
    type: NotificationType.success,
    compact: false,
    playSound: false,
    duration: const Duration(seconds: 5),
    relatedEntityType: kPosPrintNotifyKind,
  );
}
