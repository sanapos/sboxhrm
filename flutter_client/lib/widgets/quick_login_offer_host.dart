import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../config/sbox_app_variant.dart';
import '../l10n/app_tr.dart';
import '../providers/auth_provider.dart';
import '../services/app_lock.dart';
import '../services/biometric_auth.dart';
import '../services/biometric_login_service.dart';
import 'notification_overlay.dart';
import 'quick_login_tiles.dart' show quickLoginNotifyKind;

/// Mời bật đăng nhập bằng vân tay / khuôn mặt sau khi đăng nhập bằng mật khẩu, khi đã vào màn chính (chỉ Android).
///
/// Trước đây hộp mời nằm ở màn đăng nhập; màn đó bị thay ngay khi đăng nhập xong nên hộp chưa bao giờ hiện.
class QuickLoginOfferHost extends StatefulWidget {
  const QuickLoginOfferHost({super.key, required this.child});

  final Widget child;

  @override
  State<QuickLoginOfferHost> createState() => _QuickLoginOfferHostState();
}

class _QuickLoginOfferHostState extends State<QuickLoginOfferHost> {
  final _bio = BiometricLoginService.instance;
  Timer? _timer;
  int _tries = 0;

  @override
  void initState() {
    super.initState();
    _bio.pendingOffer.addListener(_schedule);
    _schedule();
  }

  @override
  void dispose() {
    _bio.pendingOffer.removeListener(_schedule);
    _timer?.cancel();
    super.dispose();
  }

  /// Chờ màn chính dựng xong; đang có hộp khác (mở ca, chọn chi nhánh…) thì đợi người dùng làm xong đã.
  void _schedule() {
    _timer?.cancel();
    _tries = 0;
    if (_bio.pendingOffer.value == null) return;
    _timer = Timer.periodic(const Duration(milliseconds: 1500), (t) {
      if (!mounted || _bio.pendingOffer.value == null) return t.cancel();
      final auth = context.read<AuthProvider>();
      final free = auth.isAuthenticated && !AppLock.instance.showing && (ModalRoute.of(context)?.isCurrent ?? true);
      if (free) {
        t.cancel();
        unawaited(_show());
      } else if (++_tries >= 40) {
        t.cancel();
        _bio.pendingOffer.value = null;
      }
    });
  }

  Future<void> _show() async {
    final offer = _bio.pendingOffer.value;
    if (offer == null) return;
    // Lấy ra ngay: mật khẩu không nằm lại trong bộ nhớ, hộp không hiện hai lần.
    _bio.pendingOffer.value = null;
    final label = await _bio.loginLabel();
    if (!mounted) return;
    final other = offer.replaces;
    final enable = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: Text([
          tr('Lần sau vào app chỉ cần khuôn mặt hoặc vân tay, không phải nhập mật khẩu. Mật khẩu được giữ trong kho bảo mật của máy này.'),
          if (other != null) tr('Máy này đang bật cho tài khoản $other. Bật cho bạn sẽ thay tài khoản đó.'),
        ].join('\n\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Để sau'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Bật'))),
        ],
      ),
    );
    if (enable == false) return _bio.markDeclined(offer.storeCode, offer.email);
    if (enable != true) return;
    final outcome = await _bio.enable(storeCode: offer.storeCode, email: offer.email, password: offer.password);
    if (outcome == BiometricOutcome.success) {
      NotificationOverlayManager().showSuccess(
        title: label,
        message: SboxAppVariant.kitchenApp ? tr('Đã bật trên máy này.') : tr('Đã bật. Có thể tắt trong Cài đặt.'),
        relatedEntityType: quickLoginNotifyKind,
      );
    } else {
      NotificationOverlayManager().showError(
        title: tr('Chưa bật được'),
        message: [
          _bio.outcomeMessage(outcome),
          if (!SboxAppVariant.kitchenApp) tr('Có thể bật lại trong Cài đặt.'),
        ].join(' '),
        relatedEntityType: quickLoginNotifyKind,
      );
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
