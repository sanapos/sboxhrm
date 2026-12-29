import 'pos_windows_spooler_types.dart';

/// Web: không có hàng đợi in Windows.
class PosWindowsSpooler {
  PosWindowsSpooler._();

  static String? lastError;

  static bool get isSupported => false;

  static List<PosWinPrinter>? debugPrinterInfos;

  static Future<List<PosWinPrinter>> listPrinterInfos() async => debugPrinterInfos ?? const [];

  static Future<List<String>> listPrinters() async => const [];

  static Future<String?> defaultPrinter() async => null;

  static Future<bool> canOpen(String printerName) async => false;

  static Future<PosWinPrintResult> printRaw(String printerName, List<int> bytes,
          {String docName = 'SBOX POS', String? outputFile}) async =>
      const PosWinPrintResult(PosWinPrintOutcome.notSent);

  static Future<PosWinPrintResult> printPages(String printerName, List<PosWinPageImage> pages,
          {int copies = 1, bool a5 = false, String docName = 'SBOX POS', String? outputFile}) async =>
      const PosWinPrintResult(PosWinPrintOutcome.notSent);
}
