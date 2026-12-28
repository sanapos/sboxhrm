/// Kiểu dữ liệu + quy tắc thuần (không gọi Windows) cho hàng đợi in Windows — test được trên mọi máy.
library;

import 'dart:typed_data';

/// Kết quả một lệnh in qua hàng đợi Windows.
enum PosWinPrintOutcome {
  /// Windows đã đẩy hết lệnh xuống máy in (lệnh rời hàng đợi).
  printed,

  /// Chắc chắn chưa ra giấy và lệnh KHÔNG còn nằm trong hàng đợi — được in ở máy khác.
  notSent,

  /// Lệnh đã bắt đầu in rồi kẹt, hoặc không gỡ được khỏi hàng đợi — có thể đã / sẽ ra giấy.
  maybePrinted,
}

class PosWinPrintResult {
  const PosWinPrintResult(this.outcome, [this.reason]);

  final PosWinPrintOutcome outcome;

  /// Lý do cho người dùng (hết giấy, máy in tắt…); null khi in xong.
  final String? reason;
}

/// Một máy in đã cài trong Windows.
class PosWinPrinter {
  const PosWinPrinter({
    required this.name,
    this.driver = '',
    this.port = '',
    this.attributes = 0,
    this.status = 0,
  });

  final String name;
  final String driver;
  final String port;
  final int attributes;
  final int status;

  /// Máy in ảo (PDF, XPS, Fax, OneNote, AnyDesk…): nhận lệnh ESC/POS chỉ ra tệp rác hoặc bật hộp «Lưu».
  bool get isVirtual => PosWinSpoolRules.isVirtual(name: name, driver: driver, port: port, attributes: attributes);

  /// Đang không in được (rút cáp, tắt máy, tạm dừng); null = bình thường.
  String? get blockReason => PosWinSpoolRules.precheckReason(status: status, attributes: attributes);
}

/// Một trang chứng từ đã dựng thành ảnh BGRA (4 byte mỗi điểm, dòng trên trước).
class PosWinPageImage {
  const PosWinPageImage(this.width, this.height, this.bgra);

  final int width;
  final int height;
  final Uint8List bgra;

  bool get landscape => width > height;
}

/// Hằng số winspool (gói win32 không khai báo).
abstract final class PosWinSpool {
  static const attrWorkOffline = 0x00000400;
  static const attrFax = 0x00004000;

  static const printerPaused = 0x00000001;
  static const printerError = 0x00000002;
  static const printerPendingDeletion = 0x00000004;
  static const printerPaperJam = 0x00000008;
  static const printerPaperOut = 0x00000010;
  static const printerPaperProblem = 0x00000040;
  static const printerOffline = 0x00000080;
  static const printerNotAvailable = 0x00001000;
  static const printerUserIntervention = 0x00100000;
  static const printerDoorOpen = 0x00400000;

  static const jobPaused = 0x00000001;
  static const jobError = 0x00000002;
  static const jobDeleting = 0x00000004;
  static const jobPrinting = 0x00000010;
  static const jobOffline = 0x00000020;
  static const jobPaperOut = 0x00000040;
  static const jobPrinted = 0x00000080;
  static const jobDeleted = 0x00000100;
  static const jobBlockedDevQ = 0x00000200;
  static const jobUserIntervention = 0x00000400;
  static const jobComplete = 0x00001000;

  static const jobControlDelete = 5;
}

/// Bước tiếp theo khi theo dõi lệnh trong hàng đợi.
enum PosWinJobStep { wait, done, cancel, deleted }

abstract final class PosWinSpoolRules {
  static final _virtualPort = RegExp(
    r'^(portprompt:|file:|nul:?|shrfax:|xpsport:|ad_port|microsoft\.office\.onenote|cpw\d*:|pdf)|\.pdf$|pdf\s*port',
    caseSensitive: false,
  );
  static final _virtualName = RegExp(
    r'\bpdf\b|pdf ?(creator|writer|printer)|cutepdf|\bxps\b|\bfax\b|onenote|anydesk|teamviewer|ultraviewer|remote ?desktop|snagit',
    caseSensitive: false,
  );

  static final _thermalName = RegExp(
    r'\bpos|receipt|thermal|\bbill|tm-|xp-|k58|k80|\b(57|58|72|80)\b|\brp\d|tsp|gp-|label|\btem\b|zebra|godex|\btsc|sunmi|zywell',
    caseSensitive: false,
  );

  /// Máy in văn phòng (laser / phun, in A4): không phải máy ảo, không phải máy nhiệt / máy tem.
  static bool isOffice(PosWinPrinter p) =>
      !p.isVirtual && !_thermalName.hasMatch(p.name) && !_thermalName.hasMatch(p.driver);

  static bool isVirtual({required String name, String driver = '', String port = '', int attributes = 0}) =>
      attributes & PosWinSpool.attrFax != 0 ||
      _virtualPort.hasMatch(port.trim()) ||
      _virtualName.hasMatch(name) ||
      _virtualName.hasMatch(driver);

  /// Lý do chặn TRƯỚC khi gửi. Chỉ tin cờ Windows tự đặt chắc chắn; «hết giấy / lỗi» của driver hay cũ từ lần in
  /// trước nên để lệnh chạy rồi mới kết luận ([jobReason]).
  static String? precheckReason({required int status, required int attributes}) {
    if (attributes & PosWinSpool.attrWorkOffline != 0) return 'Máy in đang ngoại tuyến (tắt máy hoặc rút cáp)';
    if (status & PosWinSpool.printerPendingDeletion != 0) return 'Máy in đang bị gỡ khỏi Windows';
    if (status & PosWinSpool.printerPaused != 0) return 'Máy in đang tạm dừng trong Windows';
    return null;
  }

  /// Lý do lệnh đang kẹt; null = không thấy lỗi.
  static String? jobReason({required int jobStatus, required int printerStatus, required int attributes}) {
    if (jobStatus & PosWinSpool.jobPaperOut != 0 || printerStatus & PosWinSpool.printerPaperOut != 0) {
      return 'Máy in hết giấy';
    }
    if (printerStatus & PosWinSpool.printerPaperJam != 0) return 'Máy in kẹt giấy';
    if (printerStatus & PosWinSpool.printerPaperProblem != 0) return 'Máy in gặp lỗi giấy';
    if (printerStatus & PosWinSpool.printerDoorOpen != 0) return 'Nắp máy in đang mở';
    final pre = precheckReason(status: printerStatus, attributes: attributes);
    if (pre != null) return pre;
    if (jobStatus & PosWinSpool.jobOffline != 0 ||
        printerStatus & (PosWinSpool.printerOffline | PosWinSpool.printerNotAvailable) != 0) {
      return 'Máy in đang ngoại tuyến (tắt máy hoặc rút cáp)';
    }
    if (jobStatus & PosWinSpool.jobPaused != 0) return 'Lệnh in đang tạm dừng trong Windows';
    if (jobStatus & (PosWinSpool.jobUserIntervention) != 0 ||
        printerStatus & PosWinSpool.printerUserIntervention != 0) {
      return 'Máy in cần được xử lý (xem đèn báo trên máy)';
    }
    if (jobStatus & (PosWinSpool.jobError | PosWinSpool.jobBlockedDevQ) != 0 ||
        printerStatus & PosWinSpool.printerError != 0) {
      return 'Máy in báo lỗi trong Windows';
    }
    return null;
  }

  /// [jobStatus] null = lệnh đã rời hàng đợi. [blockedFor] = lỗi đã kéo dài bao lâu.
  static PosWinJobStep nextStep({
    required int? jobStatus,
    required Duration blockedFor,
    required Duration waited,
    required Duration blockedLimit,
    required Duration totalLimit,
  }) {
    if (jobStatus == null) return PosWinJobStep.done;
    if (jobStatus & (PosWinSpool.jobPrinted | PosWinSpool.jobComplete) != 0) return PosWinJobStep.done;
    if (jobStatus & (PosWinSpool.jobDeleting | PosWinSpool.jobDeleted) != 0) return PosWinJobStep.deleted;
    if (blockedFor >= blockedLimit || waited >= totalLimit) return PosWinJobStep.cancel;
    return PosWinJobStep.wait;
  }

  /// Sau khi hủy lệnh: chỉ «chưa in» khi gỡ được lệnh và máy in chưa hề bắt đầu nhận.
  static PosWinPrintOutcome afterCancel({required bool removed, required bool startedPrinting}) =>
      removed && !startedPrinting ? PosWinPrintOutcome.notSent : PosWinPrintOutcome.maybePrinted;
}
