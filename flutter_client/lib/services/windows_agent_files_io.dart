import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

const _folders = ['SboxPrintAgent-POS', 'SboxPrintAgent'];
const _exe = 'SboxPrintAgent.exe';
const _runKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

File _settings(String folder) => File('${Platform.environment['LOCALAPPDATA']}\\$folder\\settings.json');

/// (thư mục, nội dung settings.json) của Print Agent bản POS và bản HRM.
Future<List<(String, String)>> readOldPrintAgentSettings() async {
  if (!Platform.isWindows) return const [];
  final out = <(String, String)>[];
  for (final folder in _folders) {
    try {
      final f = _settings(folder);
      if (await f.exists()) out.add((folder, (await f.readAsString()).replaceFirst('\uFEFF', '')));
    } catch (e) {
      debugPrint('readOldPrintAgentSettings $folder: $e');
    }
  }
  return out;
}

/// Tắt hẳn Print Agent cũ và bỏ tự khởi động. Trả false nếu nó vẫn chạy.
Future<bool> closeOldPrintAgent(String folder) async {
  if (!Platform.isWindows) return false;
  await Process.run('reg', ['delete', _runKey, '/v', folder, '/f']);
  try {
    final f = _settings(folder);
    final m = jsonDecode((await f.readAsString()).replaceFirst('\uFEFF', '')) as Map<String, dynamic>;
    // Mở lại bằng tay thì Agent cũ cũng không tự nhận lệnh nữa.
    m['AutoStartAgent'] = false;
    m['RunAtWindowsStartup'] = false;
    await f.writeAsString(const JsonEncoder.withIndent('  ').convert(m));
  } catch (e) {
    debugPrint('closeOldPrintAgent $folder: $e');
  }
  // Agent của máy chủ kia (HRM / POS) dùng chung tên tệp chạy: còn đang bật thì không tắt chương trình.
  for (final other in _folders.where((x) => x != folder)) {
    try {
      final f = _settings(other);
      if (await f.exists() && (jsonDecode((await f.readAsString()).replaceFirst('\uFEFF', '')) as Map)['AutoStartAgent'] == true) {
        return true;
      }
    } catch (_) {}
  }
  await Process.run('taskkill', ['/F', '/IM', _exe]);
  await Future<void>.delayed(const Duration(milliseconds: 500));
  final left = await Process.run('tasklist', ['/FI', 'IMAGENAME eq $_exe', '/NH']);
  return !'${left.stdout}'.contains(_exe);
}
