import 'package:flutter/material.dart';

import 'pos_theme.dart';

import '../../theme/sbox_tokens.dart';
import '../../config/sbox_app_variant.dart';

/// Empty-state cột giỏ: logo SBox POS hơi mờ khi chưa chọn bàn / chưa có món.
class PosEmptyCartBrand extends StatelessWidget {
  const PosEmptyCartBrand({
    super.key,
    this.hint,
    this.below,
    this.logoWidth = 168,
  });

  final String? hint;
  final Widget? below;
  final double logoWidth;

  static const assetPath = 'assets/sbox_pos_logo.png';
  static const opacity = 0.72;
  static bool get _useMark => SboxAppVariant.companionApp || SboxAppVariant.standalonePos;

  @override
  Widget build(BuildContext context) {
    final hasHint = hint != null && hint!.trim().isNotEmpty;
    final logoSize = _useMark ? logoWidth * 0.5 : logoWidth;
    // Đệm + logo + lời nhắc hai dòng + một nút.
    final roomy = 32 + logoSize + (hasHint ? 60 : 0) + (below != null ? 64 : 0);
    return SizedBox.expand(
      child: ColoredBox(
        color: PosTheme.background,
        child: LayoutBuilder(builder: (context, box) {
          // Điện thoại xoay ngang, máy 7 inch: ô này chỉ còn vài chục dp — bỏ logo, giữ lời nhắc và nút.
          final short = box.maxHeight < roomy;
          final content = Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: short ? 6 : 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!short)
                  Opacity(
                    opacity: opacity,
                    // App: logo «S» như icon app. Logo chữ «SBOX POS» chỉ còn trên web sboxpos.com.
                    child: Image.asset(
                      _useMark ? SboxAppVariant.markAsset : assetPath,
                      width: logoSize,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.high,
                    ),
                  ),
                if (hasHint) ...[
                  if (!short) const SizedBox(height: 16),
                  Text(
                    hint!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: SboxColors.slate600,
                      fontSize: short ? 14 : 16,
                      height: 1.35,
                    ),
                  ),
                ],
                if (below != null) ...[
                  SizedBox(height: short ? 8 : 16),
                  below!,
                ],
              ],
            ),
          );
          return Center(child: short ? SingleChildScrollView(child: content) : content);
        }),
      ),
    );
  }
}
