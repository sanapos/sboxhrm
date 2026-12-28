import 'package:flutter/material.dart';

/// Khối ít đổi (thẻ món, dòng giỏ, ô bàn, thanh trên): vẽ một lần thành ảnh rồi dùng lại.
///
/// Máy bán hàng vẽ lại cả màn ở mỗi khung hình. Cuộn lưới món là vẽ lại ~360 nét, kể cả giỏ hàng đang đứng
/// yên. Gắn cờ «phức tạp» thì máy giữ ảnh đã vẽ của khối, khung sau chỉ dán lại (kể cả khi khối đang trượt).
/// Khối đổi nội dung thì tự vẽ lại, không cần báo.
class PosStillPicture extends StatelessWidget {
  const PosStillPicture({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(painter: const _KeepPicture(), isComplex: true, child: child),
      );
}

class _KeepPicture extends CustomPainter {
  const _KeepPicture();

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool shouldRepaint(_KeepPicture oldDelegate) => false;

  /// Không chiếm chạm: chỗ trống của khối vẫn thuộc về phần tử bên dưới như trước.
  @override
  bool? hitTest(Offset position) => false;
}
