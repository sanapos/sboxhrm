/// Vì sao phiếu in chưa ra giấy, nói bằng lời người bán hàng hiểu, kèm việc cần làm tiếp.
///
/// Câu được dựng lúc HIỂN THỊ, theo máy in quán đang có. Trước đây câu ghi cứng lúc phiếu hỏng rồi lưu kèm phiếu: máy in
/// đã xóa, đã nối lại, hay quán không có máy in nào, hộp phiếu vẫn hiện câu cũ kèm tên máy in cũ. Phiếu lưu từ bản trước
/// còn mang câu cũ nên [_reasonKindOf] nhận cả câu cũ lẫn câu mới.
///
/// Tệp này không tra cứu gì; phần tra máy in của quán nằm ở `pos_printer_situation.dart`.
library;

import '../models/pos_store_printer.dart';
import 'pos_server_clock.dart';

/// Loại phiếu đang chờ in.
enum PosSlipKind { kitchen, kitchenVoid, cupLabel, invoice, warehouse }

enum PosPrintProblemKind {
  /// Quán chưa có máy in nào nhận loại phiếu này.
  noPrinter,

  /// Lúc báo thì chưa có máy in, nay quán đã có.
  printerReady,

  /// Món chưa gán máy in và quán chưa có máy in chung cho món chưa gán (món khác vẫn in được).
  dishUnassigned,

  /// Máy in của phiếu đã bị xóa hoặc tắt trong Thiết lập SBOX.
  printerRemoved,

  /// Máy in cắm ở thiết bị khác của quán, thiết bị đó đang tắt hoặc mất mạng.
  otherDeviceOff,

  /// Thiết bị cắm máy in đã mở lại, phiếu vẫn chưa in.
  backOnline,

  /// Máy in cắm ở thiết bị khác và chưa được chia sẻ.
  notShared,

  /// Không kết nối được máy in cắm hoặc khai trên chính thiết bị này.
  notConnected,

  /// Máy in nhận lệnh nhưng báo lỗi, hoặc chưa ra giấy.
  notPrinting,

  /// Máy in mất liên lạc giữa chừng: có thể đã ra giấy.
  maybePrinted,

  /// Máy đang bán mất mạng nên chưa gửi được phiếu.
  noNetwork,

  /// Lý do khác, giữ nguyên câu đã ghi.
  other,
}

class PosPrintProblem {
  const PosPrintProblem({
    required this.kind,
    required this.title,
    required this.detail,
    required this.brief,
    this.printerId = '',
    this.printerName = '',
  });

  final PosPrintProblemKind kind;

  /// Dòng đậm đầu nhóm phiếu: «Máy in XP-80C đang tắt hoặc mất mạng».
  final String title;

  /// Vì sao và làm gì tiếp.
  final String detail;

  /// Một câu cho thông báo nổi, đủ nghĩa khi đứng một mình.
  final String brief;

  /// Máy in của phiếu theo danh sách hiện có của quán, rỗng khi không còn.
  final String printerId;

  /// Tên ngắn của máy in, đã bỏ chữ «Máy in» ở đầu ([posPrinterShortName]).
  final String printerName;

  /// Phiếu cùng khóa nằm chung một nhóm, lý do chỉ ghi một lần.
  String get groupKey => '$title\n$detail';

  /// Bấm «In lại» có thể ra giấy. Quán chưa có máy in nào thì bấm mấy lần cũng vậy.
  bool get canRetry => kind != PosPrintProblemKind.noPrinter;
}

/// Tên máy in đặt sau chữ «Máy in»: «Máy in XP-80C», «Máy bếp», «[Nội bộ] Bếp nóng» → «XP-80C», «bếp», «Bếp nóng».
/// Tên quán đặt thường đã có sẵn chữ «Máy in», ghép thẳng thì thành «Máy Máy in XP-80C».
String posPrinterShortName(String name) {
  final parts = [
    for (final p in name.split(', ')) _shortOne(p),
  ].where((p) => p.isNotEmpty);
  return parts.isEmpty ? 'chưa đặt tên' : parts.join(', ');
}

String _shortOne(String name) {
  var s = name.trim();
  if (s.toLowerCase().startsWith('[nội bộ]')) s = s.substring('[nội bộ]'.length).trim();
  return s.replaceFirst(RegExp(r'^(?:máy(?:\s+in)?|may\s+in)(?:\s+|$)', caseSensitive: false, unicode: true), '').trim();
}

/// Tên app tự đặt khi không biết máy in nào (phiếu lưu từ bản trước) — không phải tên máy in của quán.
final _unnamed = RegExp(r'^(?:máy bếp mặc định|máy đã gán(?: \(không tìm thấy\))?|máy in(?: hóa đơn| trên máy này)?|xuất kho)$');

/// Câu ghi kèm phiếu và câu cho thông báo khi thiết bị cắm máy in không nhận lệnh. [lan]: máy in mạng, in qua một thiết
/// bị của quán chứ không cắm vào thiết bị đó.
String posPrinterOffMessage(String printerNames, {bool lan = false}) => lan
    ? 'Máy in $printerNames in qua thiết bị khác của quán đang tắt hoặc mất mạng.'
    : 'Máy in $printerNames cắm ở thiết bị khác của quán đang tắt hoặc mất mạng.';

/// Gộp lý do của nhiều phiếu trong một lần gửi thành một, hai câu cho thông báo nổi. [tr] dịch từng câu trước khi ghép.
String posPrintProblemsBrief(Iterable<PosPrintProblem> problems, {String Function(String)? tr}) {
  final list = problems.toList();
  final off = {
    for (final p in list)
      if (p.kind == PosPrintProblemKind.otherDeviceOff) p.printerName,
  };
  final said = off.length > 1 && list.every((p) => p.kind == PosPrintProblemKind.otherDeviceOff)
      ? {posPrinterOffMessage(off.join(', '))}
      : {for (final p in list) p.brief};
  return said.take(2).map((s) => tr == null ? s : tr(s)).join(' ');
}

/// Câu ghi kèm phiếu khi quán chưa có máy in bếp nào.
const kitchenNoPrinterMessage = 'Quán chưa có máy in bếp. Cài ở Thiết lập SBOX › Máy in.';

/// Câu ghi kèm hóa đơn khi quán chưa có máy in hóa đơn nào.
const invoiceNoPrinterMessage = 'Quán chưa có máy in hóa đơn. Cài ở Thiết lập SBOX › Máy in.';

/// Câu ghi kèm phiếu khi chỉ các món này chưa có máy in, món khác trong cùng lần báo vẫn in được.
const kitchenDishUnassignedMessage = 'Món chưa gán máy in bếp và quán chưa có máy in bếp chung.';

/// Câu ghi kèm phiếu kho khi quán chưa có máy in nào nhận phiếu kho.
const warehouseNoPrinterMessage = 'Quán chưa có máy in phiếu kho.';

/// Câu ghi kèm phiếu kho khi quán có nhiều máy in kho mà hàng chưa gán máy nào.
const warehouseUnassignedMessage = 'Hàng chưa gán máy in kho.';

/// Câu ghi kèm phiếu khi máy đang bán mất mạng.
const printNoNetworkMessage = 'Máy này đang mất mạng nên chưa gửi được phiếu tới máy in.';

/// Câu ghi kèm phiếu khi không rõ lý do.
const printSendFailedMessage = 'Phiếu chưa gửi được tới máy in.';

/// Thiết bị này chưa bật chia sẻ, hoặc bật mà chưa chọn máy in.
const posPrintShareFirstMessage =
    'Máy này chưa chia sẻ máy in nào. Mở Thiết lập SBOX › Máy in, bật «Chia sẻ máy in của thiết bị này» rồi chọn máy in.';

const _noReceiver =
    'Chưa có thiết bị nào nhận in cho máy in này. Trên thiết bị nối với máy in, mở Thiết lập SBOX › Máy in và bật «Chia sẻ máy in của thiết bị này».';

/// Chữ nhận ra câu kỹ thuật (đã đổi sang chữ thường) và câu hiện thay nó.
final _plainReasons = [
  (RegExp('chưa cấu hình máy in cho'), 'Quán chưa có máy in cho loại phiếu này. Cài ở Thiết lập SBOX › Máy in.'),
  (RegExp('cần máy sunmi'), 'Phiếu này chỉ in được ở máy Sunmi có sẵn máy in. Chọn máy in khác rồi in lại.'),
  (
    RegExp('không tải được đơn để in'),
    'Thiết bị cắm máy in chưa tải được đơn. Kiểm tra mạng của thiết bị đó rồi in lại.'
  ),
  (
    RegExp('không tìm thấy cấu hình máy in|thiếu printerid'),
    'Máy in của phiếu không còn trong quán. Chọn máy in khác rồi in lại.'
  ),
  (
    RegExp('json|payload|không parse|escpos|esc/pos|agent không hỗ trợ'),
    'Thiết bị cắm máy in không đọc được phiếu này. Cập nhật SBOX trên thiết bị đó rồi in lại.'
  ),
  (
    RegExp('không in được trên sunmi'),
    'Máy in sẵn của máy Sunmi chưa in được. Kiểm tra giấy, nắp máy in rồi in lại.'
  ),
  (
    RegExp('không gửi được dữ liệu tới máy in'),
    'Máy in không nhận được phiếu. Kiểm tra máy in đã bật, dây cắm hoặc mạng rồi in lại.'
  ),
  (RegExp('đã claim'), 'Đã thử nhiều lần mà phiếu chưa in. Kiểm tra máy in rồi in lại.'),
];

/// Câu máy chủ hoặc thiết bị in hộ trả về, đổi sang lời người bán hàng hiểu. Đổi lúc HIỂN THỊ: thiết bị in hộ, trình in
/// trên máy tính và máy chủ có thể đang chạy bản cũ nên vẫn gửi câu cũ kèm chữ kỹ thuật.
String posPlainPrintReason(String reason) {
  final s = reason.trim();
  final low = s.toLowerCase();
  final quoted = RegExp('«([^»]+)»').firstMatch(s)?[1];
  if (low.contains('không có máy bán hàng nào nhận')) {
    return quoted == null
        ? _noReceiver
        : 'Chưa có thiết bị nào nhận in cho máy in ${posPrinterShortName(quoted)}. Trên thiết bị nối với máy in, mở Thiết lập SBOX › Máy in và bật «Chia sẻ máy in của thiết bị này».';
  }
  if (quoted != null && low.contains('chưa gắn sbox print agent')) {
    return 'Máy in ${posPrinterShortName(quoted)} chưa có trong SBOX Print Agent. Mở SBOX Print Agent trên máy tính nối máy in rồi thêm máy in này.';
  }
  for (final (words, plain) in _plainReasons) {
    if (words.hasMatch(low)) return plain;
  }
  // Quán có thể đặt tên máy in là «Máy in Agent», và SBOX Print Agent là tên phần mềm: không phải chữ kỹ thuật.
  if (low.replaceAll(RegExp('«[^»]*»|máy in agent|sbox print agent'), '').contains(RegExp('agent|claim'))) {
    return 'Thiết bị cắm máy in gặp lỗi khi in. Kiểm tra máy in rồi in lại.';
  }
  return s;
}

/// Thiết bị cắm máy in báo về trong khoảng này thì còn sống (nhịp báo thưa 2 đến 4 phút).
const posPrinterAliveWindow = Duration(minutes: 5);

/// Thiết bị nhận lệnh cho máy in [p] vừa báo về máy chủ. Đủ chắc để nói «đang tắt»: máy chủ ghi mốc này mỗi lần thiết
/// bị báo, dù máy in đang tốt hay đang lỗi.
bool posPrinterDeviceAlive(PosStorePrinter p, {DateTime? now}) {
  final seen = p.lastSeenAt;
  return seen != null && (now?.toUtc() ?? posServerUtcNow()).difference(seen.toUtc()) < posPrinterAliveWindow;
}

enum _Reason { none, maybePrinted, noPrinter, dishUnassigned, notShared, removed, deviceOff, notConnected, slow, noNetwork, text }

/// Chữ nhận ra lý do trong câu đã lưu kèm phiếu (đã đổi sang chữ thường), xét từ trên xuống.
final _reasonWords = [
  (RegExp('có thể đã ra giấy|có thể đã in'), _Reason.maybePrinted),
  (RegExp('^(?:(?:món|hàng) chưa gán máy in|chưa gán máy in cho sản phẩm|nhiều máy xuất kho)'), _Reason.dishUnassigned),
  (RegExp('^(?:quán chưa có máy in|chưa có máy in (?:nhận|vai trò)|chưa gán máy in)'), _Reason.noPrinter),
  (RegExp('chưa (?:được )?chia sẻ'), _Reason.notShared),
  (RegExp('không tìm thấy máy in|máy in không tồn tại|không còn trong|máy in không còn hoạt động'), _Reason.removed),
  (RegExp('đang mất mạng nên chưa gửi'), _Reason.noNetwork),
  (
    RegExp('tắt hoặc mất mạng|không thiết bị nào|chưa có máy nào nhận|chưa có máy nhận lệnh|agent offline|'
        'print agent không nhận|không có máy bán hàng nào nhận'),
    _Reason.deviceOff
  ),
  // Câu của chính máy này luôn kèm việc cần kiểm tra; thiết bị in hộ trả về câu trần, khi đó giữ nguyên lý do.
  (RegExp('^không kết nối được máy in .* — kiểm tra', dotAll: true), _Reason.notConnected),
  (RegExp('^vẫn chưa in sau khi in lại|chưa in phiếu này'), _Reason.slow),
  // Câu chung, không nói được gì cho người bán: coi như không có lý do.
  (
    RegExp('^(?:gửi lệnh in thất bại|phiếu chưa gửi được tới máy in|lỗi in sau thanh toán|không in được trên|'
        'in thất bại trên|in (?:phiếu bếp|phiếu hủy|báo bếp sau tt|sau thanh toán|tem ly|hóa đơn) thất bại)'),
    _Reason.none
  ),
];

_Reason _reasonKindOf(String reason) {
  if (reason.isEmpty) return _Reason.none;
  final low = reason.toLowerCase();
  for (final (words, kind) in _reasonWords) {
    if (words.hasMatch(low)) return kind;
  }
  return _Reason.text;
}

/// Tên máy in nằm trong câu lý do (phiếu tem, hóa đơn không lưu riêng máy in), rỗng khi câu không nói.
String posPrinterNameInReason(String? reason) {
  final r = (reason ?? '').trim();
  for (final re in [
    RegExp(r'^Máy in (.+?) (?:cắm ở|in qua) thiết bị khác', unicode: true),
    RegExp(r'^Không thiết bị nào nhận máy (.+?) — ', unicode: true),
    RegExp(r'^Máy in (.+?) chưa in phiếu này', unicode: true),
    RegExp(r'^Máy in chưa in phiếu này \((.+)\) — ', unicode: true),
    RegExp(r'^Vẫn chưa in sau khi in lại \((.+)\)$', unicode: true),
  ]) {
    final m = re.firstMatch(r);
    if (m != null) return posPrinterShortName(m[1]!);
  }
  return '';
}

/// Lý do phiếu [slip] chưa in.
///
/// [reason] câu ghi kèm phiếu; [printerName] tên máy in ghi kèm phiếu; [hasPrinterId] phiếu có ghi rõ máy in nào.
/// [printer] máy in đó theo danh sách hiện có của quán (máy riêng đã chia sẻ thì là bản dùng chung), null khi không còn.
/// [printersLoaded] đã tải được danh sách máy in: chưa tải được thì không kết luận «quán chưa có máy in».
/// [onThisDevice] máy in cài trên chính thiết bị này. [hasPrinter] quán đang có máy in nhận loại phiếu này.
/// [unsharedPrinter] tên máy in cắm ở thiết bị khác, đáng lẽ nhận phiếu này nhưng chưa chia sẻ.
PosPrintProblem describePosPrintProblem({
  required PosSlipKind slip,
  String? reason,
  String? printerName,
  bool hasPrinterId = false,
  PosStorePrinter? printer,
  bool printersLoaded = true,
  bool onThisDevice = false,
  bool hasPrinter = false,
  String unsharedPrinter = '',
  DateTime? now,
}) {
  final text = (reason ?? '').trim();
  final why = _reasonKindOf(text);
  final saved = _unnamed.hasMatch((printerName ?? '').trim().toLowerCase()) ? '' : (printerName ?? '').trim();
  final name = printer != null
      ? posPrinterShortName(printer.name)
      : saved.isNotEmpty
          ? posPrinterShortName(saved)
          : posPrinterNameInReason(text);
  PosPrintProblem make(PosPrintProblemKind kind, String title, String detail, [String? brief]) => PosPrintProblem(
        kind: kind,
        title: title,
        detail: detail,
        brief: brief ?? '$title.',
        printerId: printer?.id ?? '',
        printerName: name,
      );
  PosPrintProblem notShared(String who) => make(
        PosPrintProblemKind.notShared,
        'Máy in $who chưa được chia sẻ',
        'Máy in này cắm ở thiết bị khác của quán. Trên thiết bị đó, mở Thiết lập SBOX › Máy in, sửa máy in này rồi bật «Dùng cho máy khác». Xong thì bấm In lại.',
        'Máy in $who cắm ở thiết bị khác của quán và chưa được chia sẻ.',
      );
  // Câu do máy chủ hoặc thiết bị in hộ trả về.
  PosPrintProblem asSaid() {
    final plain = posPlainPrintReason(text);
    final said = RegExp(r'[.!?…]$').hasMatch(plain) ? plain : '$plain.';
    return make(PosPrintProblemKind.other, name.isEmpty ? 'Phiếu chưa in được' : 'Máy in $name chưa in được', said, said);
  }

  // In lại phiếu có thể đã ra giấy là bếp làm món hai lần, nên câu này đứng trên mọi lý do khác.
  if (why == _Reason.maybePrinted) {
    return make(
      PosPrintProblemKind.maybePrinted,
      'Phiếu có thể đã in rồi',
      slip == PosSlipKind.kitchen || slip == PosSlipKind.kitchenVoid
          ? 'Máy in mất liên lạc khi đang in. Xem máy in hoặc hỏi bếp trước khi bấm In lại.'
          : 'Máy in mất liên lạc khi đang in. Xem máy in trước khi bấm In lại.',
      'Máy in mất liên lạc khi đang in, phiếu có thể đã ra giấy. Xem máy in trước khi in lại.',
    );
  }
  if (why == _Reason.noNetwork) {
    return make(
      PosPrintProblemKind.noNetwork,
      'Phiếu chưa gửi được vì mất mạng',
      'Kiểm tra mạng của máy này rồi bấm In lại.',
      printNoNetworkMessage,
    );
  }

  if (printer == null) {
    if (why == _Reason.text) return asSaid();
    if (why == _Reason.notConnected) return _ownDown(make, text, name);
    if (why == _Reason.dishUnassigned && slip == PosSlipKind.warehouse) {
      return make(
        PosPrintProblemKind.dishUnassigned,
        'Hàng chưa gán máy in kho',
        'Gán các mặt hàng này cho máy in kho ở Thiết lập SBOX › Máy in rồi bấm In lại, hoặc bỏ phiếu nếu kho đã nhận hàng.',
        'Có hàng chưa gán máy in kho.',
      );
    }
    if (why == _Reason.dishUnassigned && !hasPrinter) {
      return make(
        PosPrintProblemKind.dishUnassigned,
        'Món chưa gán máy in bếp',
        'Các món này chưa gán máy in nào và quán chưa có máy in bếp chung. Cài ở Thiết lập SBOX › Máy in rồi bấm In lại.',
        'Có món chưa gán máy in bếp.',
      );
    }
    if (!printersLoaded) {
      if (why == _Reason.noPrinter) return _noPrinter(make, slip);
      if (why == _Reason.deviceOff && name.isNotEmpty) {
        return make(
          PosPrintProblemKind.otherDeviceOff,
          'Máy in $name đang tắt hoặc mất mạng',
          'Máy in này cắm ở thiết bị khác của quán. Mở SBOX trên thiết bị đó rồi bấm In lại.',
          posPrinterOffMessage(name),
        );
      }
      return _unknown(make, name);
    }
    if (hasPrinterId || name.isNotEmpty && why != _Reason.none) {
      final (gone, brief) = name.isEmpty
          ? ('Máy in của phiếu không còn trong quán', 'Máy in của phiếu không còn trong quán.')
          : ('Máy in $name không còn trong quán', 'Máy in $name không còn trong quán.');
      return hasPrinter
          ? make(PosPrintProblemKind.printerRemoved, gone,
              'Máy in này đã bị xóa hoặc tắt ở Thiết lập SBOX › Máy in. Bấm In lại để in ở máy in khác của quán.', brief)
          : make(PosPrintProblemKind.noPrinter, gone, _noPrinterDetail(slip), brief);
    }
    if (hasPrinter) return why == _Reason.none ? _unknown(make, name) : _ready(make, slip);
    if (unsharedPrinter.isNotEmpty) return notShared(posPrinterShortName(unsharedPrinter));
    return _noPrinter(make, slip);
  }

  if (onThisDevice) {
    if (why == _Reason.notConnected) return _ownDown(make, text, name);
    if (why == _Reason.text) return asSaid();
    return make(
      PosPrintProblemKind.notConnected,
      'Máy in $name chưa in được',
      'Máy in này cài trên chính máy đang dùng. Kiểm tra máy in đã bật, còn giấy, dây cắm hoặc mạng rồi bấm In lại.',
      'Máy in $name chưa in được. Kiểm tra máy in đã bật, còn giấy.',
    );
  }
  if (printer.isDeviceLocal) return notShared(name);
  if (!posPrinterDeviceAlive(printer, now: now)) {
    return make(
      PosPrintProblemKind.otherDeviceOff,
      'Máy in $name đang tắt hoặc mất mạng',
      printer.lastSeenAt == null
          ? _noReceiver
          : _openThatDevice(printer.lastSeenAt!, now ?? DateTime.now(), lan: printer.isLan),
      printer.lastSeenAt == null
          ? 'Chưa có thiết bị nào nhận in cho máy in $name.'
          : posPrinterOffMessage(name, lan: printer.isLan),
    );
  }
  if (why == _Reason.text) return asSaid();
  if (printer.healthStatus == 'Offline' || printer.healthStatus == 'Error') {
    return make(
      PosPrintProblemKind.notPrinting,
      'Máy in $name đang báo lỗi',
      'Thiết bị cắm máy in vẫn mở nhưng không in được. Kiểm tra máy in đã bật, còn giấy, dây cắm chặt rồi bấm In lại.',
      'Máy in $name đang báo lỗi. Kiểm tra máy in đã bật, còn giấy.',
    );
  }
  if (why == _Reason.deviceOff || why == _Reason.notConnected) {
    return make(
      PosPrintProblemKind.backOnline,
      'Máy in $name đã kết nối lại',
      'Phiếu chưa in. Bấm In lại để in ngay, hoặc bỏ phiếu nếu không cần nữa.',
    );
  }
  return make(
    PosPrintProblemKind.notPrinting,
    'Máy in $name chưa in phiếu',
    'Máy in vẫn kết nối nhưng giấy chưa ra. Kiểm tra giấy, nắp máy in rồi bấm In lại.',
    'Máy in $name chưa in phiếu. Kiểm tra giấy, nắp máy in.',
  );
}

typedef _Make = PosPrintProblem Function(PosPrintProblemKind kind, String title, String detail, [String? brief]);

String _two(int n) => n.toString().padLeft(2, '0');

/// Mở lại thiết bị cắm máy in, kèm lần cuối thiết bị đó còn báo về (giờ của máy đang xem). Viết trọn từng câu để dịch được.
String _openThatDevice(DateTime seen, DateTime now, {required bool lan}) {
  final t = seen.toLocal();
  final n = now.toLocal();
  final clock = '${_two(t.hour)}:${_two(t.minute)}';
  if (t.year == n.year && t.month == n.month && t.day == n.day) {
    return lan
        ? 'Máy in này in qua thiết bị khác của quán, kết nối lần cuối lúc $clock hôm nay. Mở SBOX trên thiết bị đó rồi bấm In lại.'
        : 'Máy in này cắm ở thiết bị khác của quán, kết nối lần cuối lúc $clock hôm nay. Mở SBOX trên thiết bị đó rồi bấm In lại.';
  }
  final day = '${_two(t.day)}/${_two(t.month)}${t.year == n.year ? '' : '/${t.year}'}';
  return lan
      ? 'Máy in này in qua thiết bị khác của quán, kết nối lần cuối $day lúc $clock. Mở SBOX trên thiết bị đó rồi bấm In lại.'
      : 'Máy in này cắm ở thiết bị khác của quán, kết nối lần cuối $day lúc $clock. Mở SBOX trên thiết bị đó rồi bấm In lại.';
}

String _noPrinterDetail(PosSlipKind slip) => switch (slip) {
      PosSlipKind.kitchen || PosSlipKind.kitchenVoid =>
        'Món đã báo bếp, chỉ phiếu giấy chưa in. Cài máy in ở Thiết lập SBOX › Máy in, hoặc bỏ phiếu nếu bếp đã nhận món.',
      PosSlipKind.cupLabel => 'Cài máy in tem ở Thiết lập SBOX › Máy in, hoặc bỏ phiếu nếu không cần tem.',
      PosSlipKind.invoice =>
        'Đơn đã lưu, chỉ hóa đơn giấy chưa in. Cài máy in ở Thiết lập SBOX › Máy in, hoặc bỏ phiếu nếu khách không cần.',
      PosSlipKind.warehouse =>
        'Mở Thiết lập SBOX › Máy in, sửa máy in nhiệt rồi bật «Báo kho / xuất kho». Không cần phiếu giấy thì bỏ phiếu.',
    };

PosPrintProblem _noPrinter(_Make make, PosSlipKind slip) {
  const kind = PosPrintProblemKind.noPrinter;
  final detail = _noPrinterDetail(slip);
  return switch (slip) {
    PosSlipKind.kitchen ||
    PosSlipKind.kitchenVoid =>
      make(kind, 'Quán chưa có máy in bếp', detail, 'Quán chưa có máy in bếp nên không in phiếu giấy.'),
    PosSlipKind.cupLabel => make(kind, 'Quán chưa có máy in tem', detail, 'Quán chưa có máy in tem. Cài ở Thiết lập SBOX › Máy in.'),
    PosSlipKind.invoice => make(kind, 'Quán chưa có máy in hóa đơn', detail, invoiceNoPrinterMessage),
    PosSlipKind.warehouse => make(kind, 'Quán chưa có máy in phiếu kho', detail),
  };
}

PosPrintProblem _ready(_Make make, PosSlipKind slip) {
  const kind = PosPrintProblemKind.printerReady;
  return switch (slip) {
    PosSlipKind.kitchen || PosSlipKind.kitchenVoid => make(kind, 'Quán đã có máy in bếp',
        'Phiếu giấy chưa in. Bấm In lại để in ngay, hoặc bỏ phiếu nếu bếp đã nhận món.'),
    PosSlipKind.cupLabel => make(kind, 'Quán đã có máy in tem',
        'Tem chưa in. Bấm In lại để in ngay, hoặc bỏ phiếu nếu không cần tem.'),
    PosSlipKind.invoice => make(kind, 'Quán đã có máy in hóa đơn',
        'Hóa đơn chưa in. Bấm In lại để in ngay, hoặc bỏ phiếu nếu khách không cần.'),
    PosSlipKind.warehouse => make(kind, 'Quán đã có máy in phiếu kho',
        'Phiếu chưa in. Bấm In lại để in ngay, hoặc bỏ phiếu nếu kho đã nhận hàng.'),
  };
}

PosPrintProblem _unknown(_Make make, String name) => make(
      PosPrintProblemKind.other,
      name.isEmpty ? 'Phiếu chưa in được' : 'Máy in $name chưa in được',
      'Kiểm tra máy in đã bật, còn giấy rồi bấm In lại.',
      name.isEmpty
          ? 'Phiếu chưa in được. Kiểm tra máy in đã bật, còn giấy.'
          : 'Máy in $name chưa in được. Kiểm tra máy in đã bật, còn giấy.',
    );

/// «Không kết nối được máy in Bếp (192.168.1.89:9100) — kiểm tra …»: tên và địa chỉ lên tiêu đề, việc cần làm xuống dưới.
PosPrintProblem _ownDown(_Make make, String text, String name) {
  final m = RegExp(r'^Không kết nối được máy in (.+?)(?: \(([^()]+)\))? — ', unicode: true).firstMatch(text);
  final who = name.isNotEmpty || m == null ? name : posPrinterShortName(m[1]!);
  final where = m?[2] ?? '';
  final (title, brief) = where.isEmpty
      ? ('Không kết nối được máy in $who', 'Không kết nối được máy in $who.')
      : ('Không kết nối được máy in $who ($where)', 'Không kết nối được máy in $who ($where).');
  return make(
    PosPrintProblemKind.notConnected,
    title,
    text.contains('cùng mạng')
        ? 'Kiểm tra máy in đã bật, cùng mạng với máy bán hàng rồi bấm In lại.'
        : 'Kiểm tra máy in đã bật, dây cắm hoặc Bluetooth còn nối rồi bấm In lại.',
    brief,
  );
}
