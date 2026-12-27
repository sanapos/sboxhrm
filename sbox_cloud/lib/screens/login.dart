import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _u = TextEditingController(text: session.lastUser), _p = TextEditingController();
  final _pf = FocusNode();
  bool _busy = false, _show = false;
  String? _err = session.notice;

  @override
  void dispose() {
    _u.dispose();
    _p.dispose();
    _pf.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy) return;
    final u = _u.text.trim();
    if (u.isEmpty || _p.text.isEmpty) {
      setState(() => _err = 'Nhập tài khoản và mật khẩu.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await session.login(u, _p.text);
    } catch (e) {
      if (mounted) {
        setState(() {
          _err = '$e';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: AutofillGroup(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Center(child: ClipRRect(borderRadius: BorderRadius.circular(20), child: Image.asset('assets/icon.png', width: 84, height: 84))),
                    const SizedBox(height: 16),
                    const Text('SBOX CLOUD', textAlign: TextAlign.center, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    const Text('Quản lý thiết bị POS', textAlign: TextAlign.center, style: TextStyle(color: C.mut)),
                    const SizedBox(height: 28),
                    if (_err != null) Alert(_err!, bad: true),
                    TextField(
                        controller: _u, autofillHints: const [AutofillHints.username], autocorrect: false, enableSuggestions: false,
                        textInputAction: TextInputAction.next, onSubmitted: (_) => _pf.requestFocus(),
                        decoration: const InputDecoration(labelText: 'Tài khoản', prefixIcon: Icon(Icons.person_outline))),
                    const SizedBox(height: 14),
                    TextField(
                        controller: _p, focusNode: _pf, obscureText: !_show, autofillHints: const [AutofillHints.password], onSubmitted: (_) => _go(),
                        decoration: InputDecoration(
                            labelText: 'Mật khẩu', prefixIcon: const Icon(Icons.lock_outline),
                            suffixIcon: IconButton(
                                tooltip: _show ? 'Ẩn mật khẩu' : 'Hiện mật khẩu', onPressed: () => setState(() => _show = !_show),
                                icon: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined)))),
                    const SizedBox(height: 20),
                    FilledButton(
                        onPressed: _busy ? null : _go,
                        child: _busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)) : const Text('Đăng nhập')),
                    const SizedBox(height: 18),
                    const Text('Dùng tài khoản của trang pos.sana.vn. Quên mật khẩu thì nhờ chủ đại lý hoặc tổng công ty đặt lại.',
                        textAlign: TextAlign.center, style: TextStyle(color: C.mut, fontSize: 13, height: 1.4)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}
