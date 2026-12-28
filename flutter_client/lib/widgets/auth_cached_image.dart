import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/api_service.dart';

import '../theme/sbox_tokens.dart';
/// Ảnh lưu trên server (stores/uploads qua /api/upload/serve) hoặc data:image base64.
class AuthCachedImage extends StatefulWidget {
  const AuthCachedImage({
    super.key,
    required this.imagePath,
    required this.apiService,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.placeholder,
    this.errorWidget,
  });

  final String imagePath;
  final ApiService apiService;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget Function(BuildContext, String)? placeholder;
  final Widget Function(BuildContext, String, dynamic)? errorWidget;

  @override
  State<AuthCachedImage> createState() => _AuthCachedImageState();
}

class _AuthCachedImageState extends State<AuthCachedImage> {
  Uint8List? _bytes;
  bool _failed = false;
  String? _resolvedPath;

  static bool _isDataUrl(String path) {
    final p = path.trim().toLowerCase();
    return p.startsWith('data:image');
  }

  static Uint8List? _decodeDataUrl(String path) {
    try {
      final comma = path.indexOf(',');
      if (comma < 0) return null;
      return base64Decode(path.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _resolvedPath = widget.imagePath.trim();
    _load();
  }

  @override
  void didUpdateWidget(covariant AuthCachedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imagePath != widget.imagePath) {
      _bytes = null;
      _failed = false;
      _resolvedPath = widget.imagePath.trim();
      _load();
    }
  }

  Future<void> _load() async {
    final trimmed = _resolvedPath ?? '';
    if (trimmed.isEmpty) {
      if (mounted) setState(() => _failed = true);
      return;
    }

    if (_isDataUrl(trimmed)) {
      final bytes = _decodeDataUrl(trimmed);
      if (!mounted) return;
      setState(() {
        _bytes = bytes;
        _failed = bytes == null || bytes.isEmpty;
      });
      return;
    }

    for (final candidate in _candidatePaths(trimmed)) {
      final url = widget.apiService.getFileUrl(candidate);
      if (url.isEmpty) continue;

      try {
        final headers = <String, String>{
          ...?widget.apiService.imageHeadersFor(url),
        };
        final response = await http
            .get(Uri.parse(url), headers: headers)
            .timeout(const Duration(seconds: 30));
        if (!mounted) return;
        if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
          setState(() {
            _bytes = response.bodyBytes;
            _failed = false;
          });
          return;
        }
      } catch (_) {}
    }

    if (mounted) setState(() => _failed = true);
  }

  static List<String> _candidatePaths(String raw) {
    var p = raw.trim().replaceAll('\\', '/');
    if (p.startsWith('http')) {
      try {
        p = Uri.parse(p).path;
      } catch (_) {
        return [raw];
      }
    }
    if (p.startsWith('/')) p = p.substring(1);

    final paths = <String>[p];
    if (p.startsWith('stores/')) {
      final legacy = p.substring('stores/'.length);
      if (legacy.contains('uploads/pos-products')) paths.add(legacy);
    } else if (p.contains('uploads/pos-products')) {
      paths.add('stores/$p');
    }
    return paths.toSet().toList();
  }

  @override
  Widget build(BuildContext context) {
    final path = _resolvedPath ?? '';
    if (path.isEmpty) {
      return widget.errorWidget?.call(context, '', null) ??
          const SizedBox.shrink();
    }

    if (_failed) {
      return widget.errorWidget?.call(context, path, null) ??
          const Icon(Icons.broken_image, color: SboxColors.slate500);
    }

    if (_bytes == null) {
      return widget.placeholder?.call(context, path) ??
          SizedBox(
            width: widget.width,
            height: widget.height,
            child: const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
    }

    // Giải mã vừa ô hiển thị (×2 cho BoxFit.cover cắt ảnh lệch tỉ lệ): ảnh chụp 12 MP trước đây giải mã đủ
    // ~48 MB RAM cho một ô 48 px — danh sách vài chục ảnh làm máy RAM thấp bị đóng app.
    final w = widget.width, h = widget.height;
    final side = [if (w != null && w.isFinite) w, if (h != null && h.isFinite) h];
    final cacheW = side.isEmpty
        ? null
        : (side.reduce((a, b) => a > b ? a : b) * MediaQuery.devicePixelRatioOf(context) * 2).round().clamp(64, 2048);
    return Image.memory(
      _bytes!,
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      cacheWidth: cacheW,
      errorBuilder: (_, __, ___) =>
          widget.errorWidget?.call(context, path, null) ??
          const Icon(Icons.broken_image, color: SboxColors.slate500),
    );
  }
}

/// Avatar nhân viên / ảnh đại diện qua /api/upload/serve.
class AuthCircleAvatar extends StatelessWidget {
  const AuthCircleAvatar({
    super.key,
    required this.apiService,
    this.imagePath,
    this.radius = 18,
    this.backgroundColor,
    this.child,
    this.onBackgroundImageError,
  });

  final ApiService apiService;
  final String? imagePath;
  final double radius;
  final Color? backgroundColor;
  final Widget? child;
  final ImageErrorListener? onBackgroundImageError;

  @override
  Widget build(BuildContext context) {
    final path = imagePath?.trim();
    final hasImage = path != null && path.isNotEmpty;
    return CircleAvatar(
      radius: radius,
      backgroundColor: backgroundColor,
      backgroundImage:
          hasImage ? apiService.storeImageProvider(path) : null,
      onBackgroundImageError: hasImage ? onBackgroundImageError : null,
      child: child,
    );
  }
}
