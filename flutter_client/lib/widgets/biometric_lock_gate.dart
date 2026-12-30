import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_tr.dart';
import '../providers/auth_provider.dart';
import '../services/app_lock.dart';
import '../services/biometric_auth.dart';
import '../services/biometric_login_service.dart';
import '../theme/sbox_tokens.dart';
import '../utils/vietnamese_font.dart';

/// Che toàn bộ app (cả hộp thoại, thông báo nổi) khi [AppLock] đang khóa. Màn bên dưới vẫn giữ nguyên trạng thái:
/// mở khóa xong quay lại đúng chỗ đang làm.
class BiometricLockGate extends StatelessWidget {
  const BiometricLockGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final signedIn = context.select<AuthProvider, bool>((a) => a.isAuthenticated && !a.isInitializing);
    return ListenableBuilder(
      listenable: AppLock.instance,
      child: child,
      builder: (context, child) {
        final lock = AppLock.instance;
        final show = lock.locked && signedIn;
        lock.showing = show;
        return Stack(fit: StackFit.expand, children: [
          ExcludeFocus(excluding: show, child: Offstage(offstage: show, child: child)),
          if (show) _LockScreen(key: ValueKey(lock.lockCount)),
        ]);
      },
    );
  }
}

class _LockScreen extends StatefulWidget {
  const _LockScreen({super.key});

  @override
  State<_LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<_LockScreen> {
  bool _busy = false;
  bool _confirmPassword = false;
  String _message = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
  }

  Future<void> _unlock() async {
    if (_busy || !mounted) return;
    setState(() {
      _busy = true;
      _message = '';
    });
    final bio = BiometricLoginService.instance;
    final outcome = await bio.authenticate(tr('Mở khóa SBOX'));
    if (!mounted) return;
    if (outcome == BiometricOutcome.success) {
      AppLock.instance.unlock();
      return;
    }
    setState(() {
      _busy = false;
      _message = bio.outcomeMessage(outcome);
    });
  }

  Future<void> _usePassword() async {
    setState(() => _busy = true);
    await context.read<AuthProvider>().logout();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final user = context.select<AuthProvider, String>(
        (a) => (a.user?.fullName ?? '').trim().isNotEmpty ? a.user!.fullName.trim() : a.user?.email ?? '');
    final isIos = defaultTargetPlatform == TargetPlatform.iOS;
    const text = SboxColors.slate900;
    // Không dùng Tooltip / TextField: màn này nằm trên Navigator nên không có Overlay.
    return Material(
      color: SboxColors.white,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Icon(isIos ? Icons.face_outlined : Icons.fingerprint, size: 64, color: SboxColors.brand600),
                const SizedBox(height: 16),
                Text(tr('SBOX đang khóa'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: text)),
                if (user.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(user,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 15, color: SboxColors.slate600)),
                ],
                const SizedBox(height: 24),
                if (_message.isNotEmpty) ...[
                  Text(_message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 14, height: 1.4, color: Color(0xFFB91C1C))),
                  const SizedBox(height: 16),
                ],
                if (_confirmPassword) ...[
                  Text(tr('Dùng mật khẩu sẽ đăng xuất tài khoản trên máy này, rồi đăng nhập lại.'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 14, height: 1.4, color: text)),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _busy ? null : _usePassword,
                    style: _filled,
                    child: Text(tr('Đăng xuất để nhập mật khẩu')),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _busy ? null : () => setState(() => _confirmPassword = false),
                    child: Text(tr('Quay lại')),
                  ),
                ] else ...[
                  FilledButton.icon(
                    onPressed: _busy ? null : () => unawaited(_unlock()),
                    style: _filled,
                    icon: const Icon(Icons.lock_open_rounded, size: 20),
                    label: Text(tr('Mở khóa')),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _busy ? null : () => setState(() => _confirmPassword = true),
                    child: Text(tr('Dùng mật khẩu')),
                  ),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  static final ButtonStyle _filled = FilledButton.styleFrom(
    minimumSize: const Size.fromHeight(52),
    backgroundColor: SboxColors.brand600,
    foregroundColor: SboxColors.onPrimary,
    textStyle: const TextStyle(
      fontFamily: kVietnameseFontFamily,
      fontFamilyFallback: kVietnameseFontFallback,
      fontSize: 16, fontWeight: FontWeight.w700,
    ),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );
}
