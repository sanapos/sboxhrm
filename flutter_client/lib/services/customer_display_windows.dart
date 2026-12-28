import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:win32/win32.dart';

/// Màn khách trên máy tính Windows có 2 màn hình: mở link màn khách toàn màn ở màn thứ hai bằng Edge / Chrome.
/// (Android vẽ bằng DisplayManager; bản Windows của Flutter chỉ có một cửa sổ.)
class CustomerDisplayWindows {
  CustomerDisplayWindows._();

  static Process? _proc;
  static String? _url;
  static int _job = 0;

  static List<({int left, int top, int width, int height, bool primary})> monitors() {
    final out = <({int left, int top, int width, int height, bool primary})>[];
    int visit(int hMonitor, int hdc, Pointer rect, int data) {
      final info = calloc<MONITORINFO>()..ref.cbSize = sizeOf<MONITORINFO>();
      try {
        if (GetMonitorInfo(hMonitor, info) != 0) {
          final r = info.ref.rcMonitor;
          out.add((
            left: r.left,
            top: r.top,
            width: r.right - r.left,
            height: r.bottom - r.top,
            primary: info.ref.dwFlags & 1 != 0,
          ));
        }
      } finally {
        calloc.free(info);
      }
      return 1;
    }

    final cb = NativeCallable<Int32 Function(IntPtr, IntPtr, Pointer, IntPtr)>.isolateLocal(
      visit,
      exceptionalReturn: 0,
    );
    try {
      EnumDisplayMonitors(0, nullptr, cb.nativeFunction, 0);
    } finally {
      cb.close();
    }
    return out;
  }

  static bool hasSecondary() => monitors().any((m) => !m.primary);

  static String? _browser() {
    final roots = {
      Platform.environment['ProgramFiles(x86)'],
      Platform.environment['ProgramFiles'],
      Platform.environment['LOCALAPPDATA'],
    }.whereType<String>();
    for (final exe in const [r'Microsoft\Edge\Application\msedge.exe', r'Google\Chrome\Application\chrome.exe']) {
      for (final root in roots) {
        final path = '$root\\$exe';
        if (File(path).existsSync()) return path;
      }
    }
    return null;
  }

  /// Trả null khi mở được, hoặc mã lý do («no-second-screen» / «no-browser» / «open-failed»).
  static Future<String?> open(String url) async {
    if (_proc != null && _url == url) return null;
    final second = monitors().where((m) => !m.primary).firstOrNull;
    if (second == null) return 'no-second-screen';
    final exe = _browser();
    if (exe == null) return 'no-browser';
    close();
    try {
      final data = Directory('${(await getApplicationSupportDirectory()).path}\\man_khach');
      final proc = await Process.start(exe, arguments(url, second, data.path));
      _proc = proc;
      _url = url;
      // Thu ngân tắt app (hay app dừng đột ngột) thì màn khách tắt theo, không để đơn cũ nằm trên màn.
      _tieToApp(proc.pid);
      proc.exitCode.then((_) {
        if (identical(_proc, proc)) {
          _proc = null;
          _url = null;
        }
      });
      return null;
    } catch (e) {
      debugPrint('CustomerDisplayWindows.open: $e');
      return 'open-failed';
    }
  }

  /// Hồ sơ trình duyệt riêng ([dataDir]) để không dính vào cửa sổ Edge người dùng đang mở.
  @visibleForTesting
  static List<String> arguments(
    String url,
    ({int left, int top, int width, int height, bool primary}) screen,
    String dataDir,
  ) =>
      [
        '--user-data-dir=$dataDir',
        '--no-first-run',
        '--no-default-browser-check',
        '--disable-features=Translate,msEdgeSidebarV2',
        '--autoplay-policy=no-user-gesture-required',
        '--window-position=${screen.left},${screen.top}',
        '--window-size=${screen.width},${screen.height}',
        '--edge-kiosk-type=fullscreen',
        '--kiosk',
        url,
      ];

  static bool close() {
    final p = _proc;
    _proc = null;
    _url = null;
    return p?.kill() ?? false;
  }

  static void _tieToApp(int pid) {
    try {
      if (_job == 0) {
        _job = CreateJobObject(nullptr, nullptr);
        if (_job == 0) return;
        // JOBOBJECT_EXTENDED_LIMIT_INFORMATION (x64: 144 byte), LimitFlags ở byte 16.
        final info = calloc<Uint8>(144);
        (info + 16).cast<Uint32>().value = 0x2000; // KILL_ON_JOB_CLOSE
        SetInformationJobObject(_job, 9, info, 144);
        calloc.free(info);
      }
      final h = OpenProcess(0x0101, 0, pid); // SET_QUOTA | TERMINATE
      if (h == 0) return;
      AssignProcessToJobObject(_job, h);
      CloseHandle(h);
    } catch (e) {
      debugPrint('CustomerDisplayWindows._tieToApp: $e');
    }
  }
}
