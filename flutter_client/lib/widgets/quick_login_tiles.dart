import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_tr.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import '../services/biometric_auth.dart';
import '../services/biometric_login_service.dart';
import '../theme/sbox_tokens.dart';
import '../utils/pos_kds_alert.dart';
import 'notification_overlay.dart';

/// Màn bếp đang mở thì chỉ thông báo mang nhãn bếp mới hiện ([NotificationOverlay]); không gắn thì trên SBOX KDS
/// bật hỏng mà người dùng không biết.
String? get quickLoginNotifyKind => PosKdsAlert.isOpen ? kPosKdsNotifyKind : null;

/// Dòng «Đăng nhập bằng Face ID / vân tay» và «Khóa khi mở lại app» trong Cài đặt (và trang tài khoản của SBOX KDS).
///
/// Luôn hiện, kể cả khi máy chưa dùng được: trước đây dòng này biến mất nên không ai biết vì sao và phải làm gì.
class QuickLoginTiles extends StatefulWidget {
  const QuickLoginTiles({super.key});

  @override
  State<QuickLoginTiles> createState() => _QuickLoginTilesState();
}

class _QuickLoginTilesState extends State<QuickLoginTiles> with WidgetsBindingObserver {
  final _bio = BiometricLoginService.instance;
  bool _loaded = false;
  bool _busy = false;
  bool _enabled = false;
  bool _lock = false;
  bool _paired = false;
  String _label = '';
  String? _otherAccount;
  BiometricReadiness _ready = BiometricReadiness.noHardware;

  bool get _isIos => defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Vừa cài vân tay / mở quyền Face ID trong Cài đặt của máy rồi quay lại.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) _load();
  }

  Future<void> _load() async {
    if (!_bio.offered) return;
    final ready = await _bio.readiness();
    final label = await _bio.loginLabel();
    final me = await _bio.lastLoginIdentity();
    final acc = await _bio.accountForCurrentServer();
    final lock = await _bio.lockEnabled();
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _ready = ready;
      _label = label;
      _lock = lock;
      _paired = me.email.isEmpty;
      _enabled = acc != null && acc.sameAs(ApiService.baseUrl, me.storeCode, me.email);
      _otherAccount = _enabled ? null : acc?.email;
    });
  }

  String get _subtitle {
    if (_enabled) {
      if (_ready == BiometricReadiness.ready) return tr('Đang bật trên máy này');
      return _isIos
          ? tr('Đang bật nhưng chưa quét được: iPhone chưa cài Face ID / Touch ID, hoặc quyền Face ID của app đang tắt.')
          : tr('Đang bật nhưng máy không còn vân tay / khuôn mặt nào. Cài lại trong Cài đặt của máy, hoặc tắt ở đây.');
    }
    if (_paired) return tr('Máy ghép bằng mã, không có mật khẩu nên không cần bật.');
    switch (_ready) {
      case BiometricReadiness.noHardware:
        return tr('Máy này không có cảm biến vân tay / khuôn mặt.');
      case BiometricReadiness.oldAndroid:
        return tr('Cần Android 9 trở lên.');
      case BiometricReadiness.notEnrolled:
        return _isIos
            ? tr('Chưa dùng được: iPhone chưa cài Face ID / Touch ID, hoặc quyền Face ID của app đang tắt. Bấm để mở Cài đặt.')
            : tr('Máy chưa cài vân tay / khuôn mặt. Cài trong phần Cài đặt của máy rồi quay lại đây.');
      case BiometricReadiness.ready:
        final other = _otherAccount;
        return other != null
            ? tr('Đang bật cho tài khoản $other. Bật cho bạn sẽ thay tài khoản đó.')
            : tr('Đăng nhập không cần nhập mật khẩu');
    }
  }

  Future<void> _toggle(bool on) async {
    if (!on) {
      await _bio.disable();
      return _load();
    }
    final me = await _bio.lastLoginIdentity();
    if (!mounted || me.email.isEmpty) return;
    final password = await _askPassword();
    if (password == null || !mounted) return;
    setState(() => _busy = true);
    try {
      // Kiểm tra mật khẩu bằng API đăng nhập (không đổi phiên đang dùng).
      final api = ApiService();
      final res = me.storeCode.isEmpty
          ? await api.adminLogin(me.email, password)
          : await api.login(me.storeCode, me.email, password);
      if (res['isSuccess'] != true) {
        appNotification.showError(
          title: tr('Chưa bật được'),
          relatedEntityType: quickLoginNotifyKind,
          message: res['message']?.toString() ?? tr('Mật khẩu không đúng'),
        );
        return;
      }
      final outcome = await _bio.enable(storeCode: me.storeCode, email: me.email, password: password);
      if (outcome == BiometricOutcome.success) {
        appNotification.showSuccess(
            title: _label, message: tr('Đã bật trên máy này.'), relatedEntityType: quickLoginNotifyKind);
      } else {
        appNotification.showError(
            title: tr('Chưa bật được'), message: _bio.outcomeMessage(outcome), relatedEntityType: quickLoginNotifyKind);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  Future<String?> _askPassword() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_label),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('Nhập mật khẩu hiện tại để bật đăng nhập nhanh trên máy này.')),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              decoration: InputDecoration(labelText: tr('Mật khẩu')),
              onSubmitted: (v) => Navigator.pop(ctx, v.isEmpty ? null : v),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.isEmpty ? null : controller.text),
            child: Text(tr('Tiếp tục')),
          ),
        ],
      ),
    );
  }

  Widget _tile({required IconData icon, required String title, required String subtitle, Widget? trailing, VoidCallback? onTap}) =>
      ListTile(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.brand600.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: SboxColors.isBoss ? SboxColors.iconOnBox : SboxColors.brand600, size: 20),
        ),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: trailing,
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) {
    final impersonating = context.select<AuthProvider, bool>((a) => a.isImpersonating);
    if (!_loaded || impersonating) return const SizedBox.shrink();
    // Đang bật thì luôn cho tắt, kể cả khi cảm biến vừa hỏng / bị gỡ.
    final usable = _enabled || (_ready == BiometricReadiness.ready && !_paired);
    final openSettings = !usable && !_paired && _isIos && _ready == BiometricReadiness.notEnrolled;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _tile(
        icon: _isIos ? Icons.face_outlined : Icons.fingerprint,
        title: _label,
        subtitle: _subtitle,
        onTap: openSettings ? () => unawaited(launchUrl(Uri.parse('app-settings:'))) : null,
        trailing: _busy
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
            : openSettings
                ? const Icon(Icons.chevron_right)
                : Switch(value: _enabled, onChanged: usable ? _toggle : null),
      ),
      if (_enabled)
        _tile(
          icon: Icons.lock_clock_outlined,
          title: tr('Khóa khi mở lại app'),
          subtitle: tr('Hỏi lại khi mở app, hoặc sau 5 phút không dùng.'),
          trailing: Switch(
            value: _lock,
            onChanged: (on) async {
              setState(() => _lock = on);
              await _bio.setLockEnabled(on);
            },
          ),
        ),
    ]);
  }
}
