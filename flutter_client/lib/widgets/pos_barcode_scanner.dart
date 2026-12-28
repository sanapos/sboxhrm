import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart' show openAppSettings;
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/pos_scan_beep.dart';
import 'package:zkteco_flutter_client/widgets/scanner_error_view.dart';
/// Nút quét mã vạch / QR bằng camera — dùng làm suffix ô nhập hoặc IconButton riêng.
class PosBarcodeScanIcon extends StatelessWidget {
  const PosBarcodeScanIcon({
    super.key,
    this.controller,
    this.onScanned,
    this.iconSize = 22,
    this.color,
    this.outlined = false,
  });

  final TextEditingController? controller;
  final ValueChanged<String>? onScanned;
  final double iconSize;
  final Color? color;
  final bool outlined;

  Future<void> _scan(BuildContext context) async {
    final code = await scanBarcodeWithCamera(context);
    if (code == null || code.isEmpty) return;
    controller?.text = code;
    onScanned?.call(code);
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tr('Quét mã vạch / QR'),
      icon: Icon(
        outlined ? Icons.qr_code_scanner_outlined : Icons.qr_code_scanner,
        size: iconSize,
        color: color ?? SboxColors.slate700,
      ),
      onPressed: () => _scan(context),
    );
  }
}

/// Gắn nút quét camera vào [InputDecoration].
InputDecoration posBarcodeScanDecoration(
  InputDecoration base, {
  TextEditingController? controller,
  ValueChanged<String>? onScanned,
  bool outlined = false,
}) {
  return base.copyWith(
    suffixIcon: PosBarcodeScanIcon(
      controller: controller,
      onScanned: onScanned,
      outlined: outlined,
    ),
  );
}

/// Mở camera quét mã vạch một lần, trả về chuỗi mã hoặc null nếu hủy.
Future<String?> scanBarcodeWithCamera(BuildContext context) async {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => _isWindows
        ? const _WindowsScanSheet()
        : const _BarcodeScannerSheet(continuous: false),
  );
}

/// Quét liên tục — mỗi mã hợp lệ gọi [onScan] cho đến khi người dùng bấm Xong.
Future<void> scanBarcodeContinuously(
  BuildContext context, {
  required Future<void> Function(String code) onScan,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => _isWindows
        ? _WindowsScanSheet(onContinuousScan: onScan)
        : _BarcodeScannerSheet(
            continuous: true,
            onContinuousScan: onScan,
          ),
  );
}

/// Thư viện quét camera không có bản Windows → dùng máy quét cắm USB (gõ như bàn phím rồi Enter) hoặc nhập tay.
bool get _isWindows => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

class _WindowsScanSheet extends StatefulWidget {
  const _WindowsScanSheet({this.onContinuousScan});

  /// null = quét một mã rồi đóng.
  final Future<void> Function(String code)? onContinuousScan;

  @override
  State<_WindowsScanSheet> createState() => _WindowsScanSheetState();
}

class _WindowsScanSheetState extends State<_WindowsScanSheet> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  int _count = 0;
  String? _last;

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit(String raw) async {
    final code = raw.trim();
    _ctrl.clear();
    if (code.isEmpty) {
      _focus.requestFocus();
      return;
    }
    final onScan = widget.onContinuousScan;
    if (onScan == null) {
      Navigator.of(context).pop(code);
      return;
    }
    setState(() {
      _count++;
      _last = code;
    });
    // Giữ con trỏ ở ô nhập để quét liền mã sau.
    _focus.requestFocus();
    await _playScanBeep();
    await onScan(code);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Quét mã vạch / QR'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
            tr('Bấm cò máy quét mã cắm USB, hoặc nhập mã rồi nhấn Enter.'),
            style: const TextStyle(color: SboxColors.slate700),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('windows_scan_input'),
            controller: _ctrl,
            focusNode: _focus,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.qr_code_scanner),
              labelText: tr('Mã vạch / QR'),
              border: const OutlineInputBorder(),
            ),
            onSubmitted: _submit,
          ),
          if (_last != null) ...[
            const SizedBox(height: 10),
            Text(tr('Đã quét $_count mã · $_last')),
          ],
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(tr(widget.onContinuousScan == null ? 'Hủy' : 'Xong')),
              ),
              const SizedBox(width: 8),
              FilledButton(onPressed: () => _submit(_ctrl.text), child: Text(tr('Nhận mã'))),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> _playScanBeep() async {
  // Tiếng «tít» rõ (to hơn tiếng click hệ thống) để nghe được khi quét ở nơi ồn.
  await PosScanBeep.play();
}

/// Định dạng mã bán lẻ. Không dùng `all` — decode chậm trên Sunmi V2s.
const _kPosScanFormats = <BarcodeFormat>[
  BarcodeFormat.ean13,
  BarcodeFormat.ean8,
  BarcodeFormat.upcA,
  BarcodeFormat.upcE,
  BarcodeFormat.code128,
  BarcodeFormat.code39,
  BarcodeFormat.code93,
  BarcodeFormat.codabar,
  BarcodeFormat.itf2of5,
  BarcodeFormat.itf14,
  BarcodeFormat.qrCode,
  BarcodeFormat.dataMatrix,
];

class _BarcodeScannerSheet extends StatefulWidget {
  const _BarcodeScannerSheet({
    this.continuous = false,
    this.onContinuousScan,
  });

  final bool continuous;
  final Future<void> Function(String code)? onContinuousScan;

  @override
  State<_BarcodeScannerSheet> createState() => _BarcodeScannerSheetState();
}

class _BarcodeScannerSheetState extends State<_BarcodeScannerSheet> {
  late final MobileScannerController _controller;
  bool _handled = false;
  bool _torchOn = false;
  int _scanCount = 0;
  String? _lastCode;
  DateTime? _lastAt;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.unrestricted,
      facing: CameraFacing.back,
      // 720p thay vì 640x480 — vạch EAN đủ điểm ảnh để đọc khi cầm gần.
      cameraResolution: const Size(1280, 720),
      // Tự zoom làm mất nét mã vạch 1D.
      autoZoom: false,
      formats: _kPosScanFormats,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _toggleTorch() async {
    await _controller.toggleTorch();
    if (!mounted) return;
    setState(() => _torchOn = !_torchOn);
  }

  bool _isDuplicate(String raw) {
    if (_lastCode != raw) return false;
    final at = _lastAt;
    if (at == null) return false;
    return DateTime.now().difference(at).inMilliseconds < 280;
  }

  void _onDetect(BarcodeCapture capture) {
    for (final b in capture.barcodes) {
      final raw = (b.rawValue ?? b.displayValue)?.trim();
      if (raw == null || raw.isEmpty) continue;

      if (!widget.continuous) {
        if (_handled) return;
        _handled = true;
        // ignore: discarded_futures
        _playScanBeep();
        Navigator.pop(context, raw);
        return;
      }

      if (_isDuplicate(raw)) return;
      _lastCode = raw;
      _lastAt = DateTime.now();
      if (mounted) {
        // ignore: discarded_futures
        _playScanBeep();
        HapticFeedback.mediumImpact();
        setState(() => _scanCount++);
      }
      // ignore: discarded_futures
      widget.onContinuousScan?.call(raw);
      break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height * 0.82;
    final title = widget.continuous ? 'Quét liên tục' : 'Quét mã vạch';
    return SizedBox(
      height: h,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 4, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr(title),
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                      if (widget.continuous)
                        Text(tr('Đã quét: $_scanCount'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: SboxColors.slate500,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tr(_torchOn ? 'Tắt đèn' : 'Bật đèn'),
                  onPressed: _toggleTorch,
                  icon: Icon(
                    _torchOn ? Icons.flash_on : Icons.flash_off_outlined,
                    color: _torchOn ? Colors.amber : SboxColors.slate700,
                  ),
                ),
                if (widget.continuous)
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(tr('Xong')),
                  )
                else
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    MobileScanner(
                      controller: _controller,
                      onDetect: _onDetect,
                      tapToFocus: true,
                      // Camera giờ chỉ được xin lúc bấm quét, nên từ chối rồi phải có đường bật lại.
                      errorBuilder: (ctx, error) => ColoredBox(
                        color: Colors.black,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: error.errorCode == MobileScannerErrorCode.permissionDenied
                                ? Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        tr('Cần cho phép camera để quét mã vạch'),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(color: Colors.white),
                                      ),
                                      const SizedBox(height: 12),
                                      FilledButton(
                                        onPressed: openAppSettings,
                                        child: Text(tr('Mở cài đặt')),
                                      ),
                                    ],
                                  )
                                : Text(
                                    tr('Không mở được camera'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: Colors.white),
                                  ),
                          ),
                        ),
                      ),
                    ),
                    // Camera lỗi / chưa có quyền thì bỏ khung ngắm, kẻo chấm giữa đè lên chữ báo lỗi.
                    ScannerOverlayGate(
                      controller: _controller,
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _ScanReticlePainter(),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              tr(widget.continuous
                  ? 'Đưa mã vào tâm khung — chạm màn hình để lấy nét. Ưu tiên đầu quét gắn sẵn trên máy nếu có.'
                  : 'Đưa mã vào tâm khung · chạm màn hình để lấy nét nhanh hơn'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: SboxColors.slate500),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScanReticlePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final rectW = size.width * 0.92;
    final rectH = size.height * 0.46;
    final rect = Rect.fromCenter(center: center, width: rectW, height: rectH);

    final dim = Paint()..color = const Color(0x99000000);
    final full = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(full),
        Path()..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(10))),
      ),
      dim,
    );

    final stroke = Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(10)),
      stroke,
    );

    // Góc + chấm giữa: BOSS dùng vàng, xanh đen chìm hẳn trên nền camera tối.
    final accent = SboxColors.isBoss ? SboxColors.gold : SboxColors.brand600;
    final corner = Paint()
      ..color = accent
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const len = 22.0;
    canvas.drawLine(rect.topLeft, rect.topLeft + const Offset(len, 0), corner);
    canvas.drawLine(rect.topLeft, rect.topLeft + const Offset(0, len), corner);
    canvas.drawLine(rect.topRight, rect.topRight + const Offset(-len, 0), corner);
    canvas.drawLine(rect.topRight, rect.topRight + const Offset(0, len), corner);
    canvas.drawLine(rect.bottomLeft, rect.bottomLeft + const Offset(len, 0), corner);
    canvas.drawLine(rect.bottomLeft, rect.bottomLeft + const Offset(0, -len), corner);
    canvas.drawLine(rect.bottomRight, rect.bottomRight + const Offset(-len, 0), corner);
    canvas.drawLine(rect.bottomRight, rect.bottomRight + const Offset(0, -len), corner);

    canvas.drawCircle(center, 4, Paint()..color = accent);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
