import 'package:flutter/material.dart';

import '../l10n/app_tr.dart';

/// Một thư viện nạp `deferred as`, nhớ đã nạp xong hay chưa.
///
/// Bản web tách mỗi thư viện thành tệp JS riêng: gọi [ensure] để tải trước trong nền, gọi lại bao nhiêu lần
/// cũng chỉ tải một lần; lần tải hỏng (mất mạng) thì lần gọi sau thử lại. Trên Android / iOS / Windows mã nằm
/// sẵn trong gói, `runSbox` gọi [ensure] hết ngay lúc khởi động nên màn hình dựng thẳng, không qua bước chờ.
class DeferredLib {
  DeferredLib(this._load, {this.onReady});

  final Future<void> Function() _load;

  /// Chạy đúng một lần ngay khi thư viện vừa nạp xong, trước khi màn nào của nó được dựng.
  final void Function()? onReady;

  bool _ready = false;
  Future<void>? _pending;

  bool get isReady => _ready;

  Future<void> ensure() {
    if (_ready) return Future<void>.value();
    return _pending ??= _run();
  }

  Future<void> _run() async {
    try {
      await _load();
      if (!_ready) {
        _ready = true;
        onReady?.call();
      }
    } finally {
      _pending = null;
    }
  }
}

/// Màn nạp theo `deferred as` — bản web tách thành file JS riêng, chỉ tải khi mở lần đầu
/// (giảm main.dart.js). Trên Android / iOS `loadLibrary()` xong ngay.
///
/// ```dart
/// import 'comm/comm_hub_screen.dart' deferred as comm_hub;
/// DeferredScreen(load: comm_hub.loadLibrary, builder: () => comm_hub.CommHubScreen())
/// ```
class DeferredScreen extends StatefulWidget {
  const DeferredScreen({
    super.key,
    required Future<void> Function() this.load,
    required this.builder,
  }) : lib = null;

  /// Dùng [DeferredLib]: đã nạp rồi thì dựng ngay trong cùng khung hình. Khoá theo thư viện để hai màn khác thư
  /// viện nằm cùng một chỗ trong cây (vd. khung bán hàng ↔ khung quản trị) không dùng nhầm trạng thái của nhau.
  DeferredScreen.lib(
    DeferredLib this.lib, {
    Key? key,
    required this.builder,
  })  : load = null,
        super(key: key ?? ObjectKey(lib));

  final Future<void> Function()? load;
  final DeferredLib? lib;
  final Widget Function() builder;

  @override
  State<DeferredScreen> createState() => _DeferredScreenState();
}

class _DeferredScreenState extends State<DeferredScreen> {
  Future<void> _start() => widget.lib?.ensure() ?? widget.load!();

  late Future<void> _loading = _start();

  void _retry() => setState(() => _loading = _start());

  /// Chốt một lần lúc dựng. Màn mở đầu tiên trên web dựng qua bước chờ; lần vẽ sau (xoay máy, bật toàn màn hình) mà đổi
  /// sang dựng thẳng thì màn con bị thay mới, mất chữ đang gõ và tải lại hết.
  late final bool _direct = widget.lib?.isReady ?? false;

  @override
  Widget build(BuildContext context) {
    if (_direct) return widget.builder();
    return FutureBuilder<void>(
      future: _loading,
      builder: (context, snap) {
        if ((widget.lib?.isReady ?? false) || (snap.connectionState == ConnectionState.done && !snap.hasError)) {
          return widget.builder();
        }
        if (snap.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(tr('Không tải được màn hình (mạng chập chờn).')),
                const SizedBox(height: 12),
                FilledButton(onPressed: _retry, child: Text(tr('Thử lại'))),
              ],
            ),
          );
        }
        // Thanh mảnh trên cùng thay spinner giữa màn — không nháy bố cục.
        return const Align(
          alignment: Alignment.topCenter,
          child: LinearProgressIndicator(minHeight: 2),
        );
      },
    );
  }
}
