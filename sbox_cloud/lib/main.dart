import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'api.dart';
import 'push.dart';
import 'screens/login.dart';
import 'screens/shell.dart';
import 'ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  push.start();
  session.start();
  runApp(const CloudApp());
}

class CloudApp extends StatefulWidget {
  const CloudApp({super.key});
  @override
  State<CloudApp> createState() => _CloudAppState();
}

class _CloudAppState extends State<CloudApp> {
  final _nav = GlobalKey<NavigatorState>();
  bool _in = false;

  @override
  void initState() {
    super.initState();
    session.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    session.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    // Bị đăng xuất khi đang ở màn con: đóng hết màn con để lộ màn đăng nhập.
    if (_in && !session.signedIn) _nav.currentState?.popUntil((r) => r.isFirst);
    _in = session.signedIn;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'SBOX CLOUD',
        navigatorKey: _nav,
        debugShowCheckedModeBanner: false,
        theme: appTheme(),
        locale: const Locale('vi'),
        supportedLocales: const [Locale('vi')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, child) => AnnotatedRegion<SystemUiOverlayStyle>(value: systemBars, child: child!),
        home: !session.ready
            ? const Scaffold(body: Center(child: CircularProgressIndicator()))
            : session.signedIn
                ? const Shell()
                : const LoginScreen(),
      );
}
