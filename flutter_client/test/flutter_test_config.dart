import 'dart:async';

import 'package:zkteco_flutter_client/utils/pos_windows_spooler.dart';

/// Áp cho mọi bài thử trong thư mục này.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // Máy chạy bài thử thường có máy in thật: màn máy in tự dò rồi báo «Đã nhận máy in» làm bài thử chập chờn
  // và lọt tên máy in thật vào ảnh hướng dẫn.
  PosWindowsSpooler.debugPrinterInfos = const [];
  await testMain();
}
