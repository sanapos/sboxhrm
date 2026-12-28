import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/auth/auth_field_helpers.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../services/api_service.dart';
import '../services/biometric_login_service.dart';
import '../services/desktop_shell.dart';
import '../widgets/login_server_picker.dart';
import '../widgets/kds_device_pairing.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/sbox_hrm_brand.dart';
import '../widgets/sbox_pos_hero_panel.dart';
import '../config/sbox_app_variant.dart';
import '../widgets/store_agent_support_card.dart';
import '../utils/web_marketing_gate_stub.dart'
    if (dart.library.html) '../utils/web_marketing_gate_web.dart' as web_home;
import 'package:zkteco_flutter_client/l10n/app_locale.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with TickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _scrollController = ScrollController();
  final _storeCodeController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _rememberMe = false;
  String? _errorMessage;

  final _passwordFocus = FocusNode();
  final _emailFocus = FocusNode();

  /// Xác nhận mã cửa hàng (hiện tên cửa hàng dưới ô nhập).
  FieldCheckState _storeCheck = FieldCheckState.idle;
  String _storeCheckText = '';
  String? _storeName;
  int _storeLookupSeq = 0;

  /// Tài khoản đăng nhập gần đây trên máy này (mã cửa hàng + tên đăng nhập, không lưu mật khẩu).
  List<Map<String, String>> _recentLogins = [];
  static const String _prefRecentLogins = 'recent_logins_v1';

  /// Tài khoản đã bật đăng nhập bằng Face ID / vân tay trên máy này (null = ẩn nút).
  BiometricAccount? _bioAccount;
  String _bioLabel = '';

  /// Tự hỏi Face ID một lần mỗi lần mở app — đăng xuất xong không tự bật lên nữa.
  static bool _bioAutoPrompted = false;

  late AnimationController _animController;
  late Animation<double> _fadeAnim;
  late Animation<Offset> _slideAnim;

  static const String _prefRememberMe = 'remember_me';
  static const String _prefStoreCode = 'saved_store_code';
  static const String _prefEmail = 'saved_email';
  static const String _prefAdminEmail = 'admin_saved_email';

  // Footer link URLs (loaded from /api/publicsettings, with safe defaults)
  String? _learnMoreUrl;
  String? _contactUrl;
  String? _supportUrl;
  String? _websiteUrl;
  String _phoneNumber = '0973 024 042';
  String _zaloNumber = '0973024042';
  Map<String, dynamic>? _storeAgentContact;

  bool get _isPos => SboxAppVariant.posBranding;
  // SBOX KDS: cam theo logo (posBranding vẫn đúng vì KDS là bản POS độc lập, nhưng không dùng xanh lá POS cũ).
  Color get _brand => SboxColors.isKds
      ? SboxColors.brand600
      : SboxColors.posApp ? SboxColors.brand700 : _isPos ? SboxColors.successText : SboxColors.brand600;
  Color get _brandDim =>
      SboxColors.isKds || SboxColors.posApp ? SboxColors.brand800 : _isPos ? (SboxColors.posApp ? SboxColors.brand800 : Color(0xFF1B5E20)) : (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF004ABA));
  Timer? _agentLookupDebounce;
  String _appVersionLabel = '';

  Widget _loginLanguageSwitch() {
    final theme = context.watch<ThemeProvider>();
    final code = theme.locale.languageCode;
    return PopupMenuButton<String>(
      tooltip: AppLocale.languages[code],
      initialValue: code,
      onSelected: (lang) => theme.setLocale(Locale(lang)),
      itemBuilder: (_) => [
        for (final e in AppLocale.languages.entries)
          PopupMenuItem<String>(
            value: e.key,
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: Text(
                    AppLocale.shortLabels[e.key]!,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: e.key == code ? _brand : SboxColors.slate500,
                    ),
                  ),
                ),
                Text(e.value),
                if (e.key == code) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.check, size: 16, color: _brand),
                ],
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: SboxColors.slate100,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.language, size: 16, color: SboxColors.slate700),
            const SizedBox(width: 4),
            Text(
              AppLocale.shortLabels[code] ?? 'VI',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: SboxColors.slate700,
              ),
            ),
            const Icon(Icons.arrow_drop_down,
                size: 18, color: SboxColors.slate700),
          ],
        ),
      ),
    );
  }

  String get _siteOrigin {
    var origin = ApiService.baseUrl.replaceFirst(RegExp(r'/api/?$'), '');
    if (!origin.startsWith('http')) origin = 'https://$origin';
    return origin.replaceAll(RegExp(r'/+$'), '');
  }

  String get _phoneDigits => _phoneNumber.replaceAll(RegExp(r'\s+'), '');

  String get _zaloDigits {
    final agentZalo = _storeAgentContact?['zaloUrl']?.toString();
    if (agentZalo != null && agentZalo.isNotEmpty) {
      return agentZalo
          .replaceAll('https://zalo.me/', '')
          .replaceAll(RegExp(r'\s+'), '');
    }
    return _zaloNumber
        .replaceAll('https://zalo.me/', '')
        .replaceAll(RegExp(r'\s+'), '');
  }

  String get _supportPhoneDisplay {
    final agentPhone = _storeAgentContact?['phone']?.toString();
    if (agentPhone != null && agentPhone.isNotEmpty) return agentPhone;
    return _phoneNumber;
  }

  String get _supportPhoneDigits =>
      _supportPhoneDisplay.replaceAll(RegExp(r'\s+'), '');

  bool _isLicenseExpiredMessage(String message) =>
      message.toLowerCase().contains('hết hạn sử dụng');

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _fadeAnim = CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _slideAnim = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(
        CurvedAnimation(parent: _animController, curve: Curves.easeOutCubic));
    _animController.forward();
    // App mở ẩn cùng Windows mà phiên đã hết: phải hiện ra để đăng nhập, không thì không nhận được lệnh in.
    unawaited(DesktopShell.show());
    _loadSavedCredentials();
    _loadRecentLogins();
    _loadPublicSettings();
    _loadAppVersion();
    _storeCodeController.addListener(_onStoreCodeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final authError = context.read<AuthProvider>().error;
      if (authError != null && authError.isNotEmpty) {
        setState(() => _errorMessage = authError);
      }
      _loadBiometricLogin(autoPrompt: authError == null || authError.isEmpty);
    });
  }

  Future<void> _loadBiometricLogin({bool autoPrompt = false}) async {
    final bio = BiometricLoginService.instance;
    final acc = await bio.accountForCurrentServer();
    if (acc == null || !await bio.isAvailable()) {
      if (mounted && _bioAccount != null) setState(() => _bioAccount = null);
      return;
    }
    final label = await bio.loginLabel();
    if (!mounted) return;
    setState(() {
      _bioAccount = acc;
      _bioLabel = label;
    });
    if (autoPrompt && !_bioAutoPrompted) {
      _bioAutoPrompted = true;
      await _handleBiometricLogin();
    }
  }

  Future<void> _handleBiometricLogin() async {
    final acc = _bioAccount;
    if (acc == null || _isLoading) return;
    final password = await BiometricLoginService.instance
        .unlockPassword(acc, tr('Đăng nhập SBOX bằng tài khoản ${acc.email}'));
    if (!mounted) return;
    if (password == null) {
      // Hủy hoặc dữ liệu đã mất → nút tự ẩn nếu không còn tài khoản.
      await _loadBiometricLogin();
      return;
    }
    setState(() {
      _storeCodeController.text = acc.storeCode;
      _emailController.text = acc.email;
    });
    await _submitLogin(password: password, viaBiometric: true);
  }

  /// Sau lần đăng nhập bằng mật khẩu: hỏi bật Face ID (một lần cho mỗi tài khoản).
  Future<void> _offerBiometricLogin(
      String storeCode, String email, String password) async {
    final bio = BiometricLoginService.instance;
    if (!await bio.isAvailable()) return;
    final acc = await bio.savedAccount();
    if (acc != null && acc.sameAs(ApiService.baseUrl, storeCode, email)) {
      // Đã bật cho tài khoản này — giữ mật khẩu mới nhất (vừa đổi trên máy khác).
      await bio.updatePasswordIfEnabled(
          storeCode: storeCode, email: email, password: password);
      return;
    }
    // iOS: không mời bật ngay sau đăng nhập — hộp tự làm đứng trước hộp Face ID của hệ thống (Apple 5.1.1(iv)).
    // Người dùng bật trong Cài đặt, đúng như câu NSFaceIDUsageDescription.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) return;
    if (await bio.wasDeclined(storeCode, email)) return;
    final label = await bio.loginLabel();
    if (!mounted) return;
    final enable = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: Text(tr(
            'Lần sau mở app chỉ cần xác thực khuôn mặt hoặc vân tay, không phải nhập mật khẩu. Mật khẩu được giữ trong kho bảo mật của điện thoại này.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Để sau')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Bật')),
          ),
        ],
      ),
    );
    if (enable == true) {
      final ok = await bio.enable(
          storeCode: storeCode, email: email, password: password);
      if (ok) {
        NotificationOverlayManager().showSuccess(
          title: label,
          message: tr('Đã bật. Có thể tắt trong Cài đặt.'),
        );
      }
    } else if (enable == false) {
      await bio.markDeclined(storeCode, email);
    }
  }

  void _onStoreCodeChanged() {
    _agentLookupDebounce?.cancel();
    final code = _storeCodeController.text.trim();
    if (code.isEmpty) {
      setState(() {
        _storeCheck = FieldCheckState.idle;
        _storeName = null;
      });
    }
    _agentLookupDebounce = Timer(const Duration(milliseconds: 500), () {
      _loadStoreAgentContact(code);
      _lookupStore(code);
    });
  }

  /// Gõ mã cửa hàng → hiện tên cửa hàng để chắc chắn không gõ nhầm.
  Future<void> _lookupStore(String code) async {
    if (code.length < 2) return;
    final seq = ++_storeLookupSeq;
    setState(() {
      _storeCheck = FieldCheckState.checking;
      _storeCheckText = 'Đang kiểm tra mã cửa hàng…';
    });
    final r = await ApiService().authStoreLookup(code);
    if (!mounted || seq != _storeLookupSeq) return;
    final d = r['data'];
    setState(() {
      if (r['isSuccess'] != true || d is! Map) {
        _storeCheck = FieldCheckState.idle;
      } else if (d['exists'] != true) {
        _storeCheck = FieldCheckState.error;
        _storeCheckText = 'Không tìm thấy cửa hàng với mã «$code»';
        _storeName = null;
      } else if (d['active'] == false) {
        _storeCheck = FieldCheckState.warn;
        _storeCheckText = '${d['name']} — cửa hàng đang tạm ngưng';
        _storeName = d['name']?.toString();
      } else if (d['expired'] == true) {
        _storeCheck = FieldCheckState.warn;
        _storeCheckText = '${d['name']} — gói dịch vụ đã hết hạn, liên hệ đại lý để gia hạn';
        _storeName = d['name']?.toString();
      } else {
        _storeCheck = FieldCheckState.ok;
        _storeCheckText = d['name']?.toString() ?? '';
        _storeName = d['name']?.toString();
      }
    });
  }

  Future<void> _loadRecentLogins() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefRecentLogins);
      if (raw == null) return;
      final list = (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')))
          .where((m) => (m['email'] ?? '').isNotEmpty)
          .toList();
      if (mounted) setState(() => _recentLogins = list);
    } catch (_) {}
  }

  Future<void> _rememberRecentLogin() async {
    final store = _storeCodeController.text.trim();
    final email = _emailController.text.trim();
    if (email.isEmpty) return;
    final list = [
      {'storeCode': store, 'email': email, 'storeName': _storeName ?? ''},
      ..._recentLogins.where((m) =>
          !((m['storeCode'] ?? '').toLowerCase() == store.toLowerCase() &&
              (m['email'] ?? '').toLowerCase() == email.toLowerCase())),
    ].take(5).toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefRecentLogins, jsonEncode(list));
    } catch (_) {}
  }

  Future<void> _forgetRecentLogin(Map<String, String> m) async {
    setState(() => _recentLogins.remove(m));
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefRecentLogins, jsonEncode(_recentLogins));
    } catch (_) {}
  }

  void _useRecentLogin(Map<String, String> m) {
    setState(() {
      _storeCodeController.text = m['storeCode'] ?? '';
      _emailController.text = m['email'] ?? '';
      _passwordController.clear();
      _errorMessage = null;
    });
    _passwordFocus.requestFocus();
  }

  Widget _recentLoginsSection() {
    if (_recentLogins.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _buildLabel('ĐĂNG NHẬP GẦN ĐÂY'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final m in _recentLogins)
            InputChip(
              avatar: CircleAvatar(
                backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : _brand.withValues(alpha: 0.12),
                child: Icon(Icons.storefront_rounded, size: 14, color: SboxColors.isBoss ? SboxColors.iconOnBox : _brand),
              ),
              label: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  (m['storeName'] ?? '').isNotEmpty ? m['storeName']! : (m['storeCode'] ?? ''),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
                Text(m['email'] ?? '', style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
              ]),
              onPressed: () => _useRecentLogin(m),
              onDeleted: () => _forgetRecentLogin(m),
              deleteButtonTooltipMessage: tr('Xoá khỏi danh sách'),
              backgroundColor: Colors.white,
              side: BorderSide(color: SboxColors.slate200),
            ),
        ]),
      ]),
    );
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() {
        _appVersionLabel = 'v${info.version} (${info.buildNumber})';
      });
    } catch (_) {}
  }

  Future<void> _loadStoreAgentContact(String storeCode) async {
    if (storeCode.isEmpty) {
      if (mounted) setState(() => _storeAgentContact = null);
      return;
    }
    try {
      final res =
          await ApiService().getStoreAgentContactByStoreCode(storeCode);
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] != null) {
        setState(() =>
            _storeAgentContact = Map<String, dynamic>.from(res['data'] as Map));
      } else {
        setState(() => _storeAgentContact = null);
      }
    } catch (_) {
      if (mounted) setState(() => _storeAgentContact = null);
    }
  }

  Future<void> _loadPublicSettings() async {
    try {
      final res = await http
          .get(Uri.parse('${ApiService.baseUrl}/api/publicsettings'))
          .timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return;
      final body = json.decode(res.body) as Map<String, dynamic>;
      final data = body['data'] as Map<String, dynamic>?;
      if (data == null) return;
      String? pickNullable(String key) {
        final v = data[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
        return null;
      }

      if (!mounted) return;
      setState(() {
        _learnMoreUrl = pickNullable('learnMoreUrl');
        _contactUrl = pickNullable('contactUrl');
        _supportUrl = pickNullable('supportUrl');
        _websiteUrl = pickNullable('websiteUrl');
        _phoneNumber = pickNullable('technicalSupportPhone') ??
            pickNullable('salesPhone') ??
            _phoneNumber;
        final zaloRaw = pickNullable('zaloUrl');
        if (zaloRaw != null) {
          _zaloNumber = zaloRaw
              .replaceAll('https://zalo.me/', '')
              .replaceAll(RegExp(r'\s+'), '');
        }
      });
    } catch (e) {
      debugPrint('LoginScreen public settings load failed: $e');
    }
  }

  Future<void> _loadSavedCredentials() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rememberMe = prefs.getBool(_prefRememberMe) ?? false;
      // Always pre-fill saved store code + email (even if rememberMe is false)
      // so users don't need to re-enter them after logout.
      final savedStore = prefs.getString(_prefStoreCode) ?? '';
      final savedEmail = prefs.getString(_prefEmail) ?? '';
      final adminEmail = prefs.getString(_prefAdminEmail) ?? '';
      final isAdminPortalEmail = adminEmail.isNotEmpty &&
          savedEmail.isNotEmpty &&
          savedEmail.toLowerCase() == adminEmail.toLowerCase();
      if (savedStore.isNotEmpty || savedEmail.isNotEmpty || rememberMe) {
        setState(() {
          _rememberMe = rememberMe;
          // Tránh đăng nhập SuperAdmin nhầm qua mã cửa hàng đã lưu trước đó.
          _storeCodeController.text = isAdminPortalEmail ? '' : savedStore;
          _emailController.text = savedEmail;
        });
        if (!isAdminPortalEmail && savedStore.isNotEmpty) {
          _loadStoreAgentContact(savedStore);
          _lookupStore(savedStore);
        }
      }
      // Clean up any previously saved password
      await prefs.remove('saved_password');
    } catch (e) {
      debugPrint('Error loading saved credentials: $e');
    }
  }

  Future<void> _saveCredentials() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Always remember the last-used store code + email so logout preserves identity.
      await prefs.setString(_prefStoreCode, _storeCodeController.text.trim());
      await prefs.setString(_prefEmail, _emailController.text.trim());
      // rememberMe flag only controls whether to keep the session / auto-login feel.
      if (_rememberMe) {
        await prefs.setBool(_prefRememberMe, true);
      } else {
        await prefs.remove(_prefRememberMe);
      }
      // Always clean up any previously saved password
      await prefs.remove('saved_password');
    } catch (e) {
      debugPrint('Error saving credentials: $e');
    }
  }

  @override
  void dispose() {
    _animController.dispose();
    _scrollController.dispose();
    _agentLookupDebounce?.cancel();
    _storeCodeController.removeListener(_onStoreCodeChanged);
    _storeCodeController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _passwordFocus.dispose();
    _emailFocus.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    if (_isLoading) return; // Enter / bấm đúp khi đang gửi
    if (!_formKey.currentState!.validate()) return;
    await _submitLogin(password: _passwordController.text);
  }

  /// [viaBiometric]: mật khẩu lấy từ kho bảo mật sau Face ID, không phải ô nhập.
  Future<void> _submitLogin({
    required String password,
    bool viaBiometric = false,
  }) async {
    // Bấm Enter trong ô mật khẩu → sai thì trả focus về ô đó để xóa / gõ lại ngay.
    final passwordHadFocus = !viaBiometric && _passwordFocus.hasFocus;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final email = _emailController.text.trim();
      final prefs = await SharedPreferences.getInstance();
      final adminEmail = prefs.getString(_prefAdminEmail) ?? '';
      var storeCode = _storeCodeController.text.trim();
      if (adminEmail.isNotEmpty &&
          email.toLowerCase() == adminEmail.toLowerCase()) {
        storeCode = '';
      }
      final success = await authProvider.login(
        storeCode,
        email,
        password,
      );

      if (success && mounted) {
        if (!viaBiometric) {
          TextInput.finishAutofillContext(); // để trình duyệt / điện thoại đề nghị lưu mật khẩu
        }
        await _saveCredentials();
        await _rememberRecentLogin();
        final role = authProvider.userRole;
        if (!mounted) return;
        final adminBlockedInPos = (role == 'SuperAdmin' || role == 'Agent') &&
            SboxAppVariant.standalonePos;
        if (!viaBiometric && !adminBlockedInPos) {
          await _offerBiometricLogin(storeCode, email, password);
          if (!mounted) return;
        }
        if (role == 'SuperAdmin' || role == 'Agent') {
          if (SboxAppVariant.standalonePos) {
            await authProvider.logout();
            if (!mounted) return;
            NotificationOverlayManager().showError(
              title: 'Admin',
              message: tr('Dùng app SBOX HRM để vào cổng quản trị.'),
            );
          } else {
            Navigator.of(context).pushNamedAndRemoveUntil('/admin', (_) => false);
          }
        } else {
          Navigator.of(context).pushNamedAndRemoveUntil('/', (_) => false);
        }
      } else if (!success && mounted) {
        var errMsg = authProvider.error ?? 'Đăng nhập thất bại';
        if (viaBiometric && errMsg.contains('mật khẩu không đúng')) {
          // Mật khẩu đã đổi ở nơi khác → bỏ bản lưu cũ, đăng nhập lại bằng mật khẩu để bật lại.
          await BiometricLoginService.instance.disable();
          if (!mounted) return;
          setState(() => _bioAccount = null);
          errMsg = tr(
              'Mật khẩu đã thay đổi. Nhập mật khẩu mới để đăng nhập và bật lại đăng nhập nhanh.');
        }
        setState(() => _errorMessage = errMsg);
        NotificationOverlayManager()
            .showError(title: 'Đăng nhập thất bại', message: errMsg);
        _scrollController.animateTo(0,
            duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
        if (!viaBiometric) _selectPasswordForRetry(refocus: passwordHadFocus);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = 'Không thể kết nối đến server');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// App KDS: ghép máy bếp bằng mã số / QR (tài khoản vai Bếp) rồi mở màn bếp.
  Future<void> _openKdsPairing() async {
    final ok = await showKdsPairDeviceDialog(context);
    if (!ok || !mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/', (_) => false);
  }

  /// Sau khi đăng nhập sai: bôi đen cả mật khẩu (gõ đè / một lần Xóa là hết) và — nếu vừa bấm Enter
  /// trong ô — trả focus về ô mật khẩu. Trước đây ô mất focus sau khi báo lỗi nên bấm Xóa không ăn.
  void _selectPasswordForRetry({required bool refocus}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (refocus) _passwordFocus.requestFocus();
      final len = _passwordController.text.length;
      _passwordController.selection =
          TextSelection(baseOffset: 0, extentOffset: len);
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isDesktop = size.width >= 900;

    return Scaffold(
      backgroundColor:
          isDesktop ? null : (SboxColors.posApp ? SboxColors.page : SboxColors.isBoss ? SboxColors.page : Color(0xFFF8F9FA)),
      body: isDesktop ? _buildDesktopLayout(size) : _buildMobileLayout(size),
    );
  }

  // ====== DESKTOP: POS hero 2/3; HRM hero 7/12 ======
  Widget _buildDesktopLayout(Size size) {
    final pos = SboxAppVariant.posBranding;
    return Row(
      children: [
        Expanded(
          flex: pos ? 2 : 7,
          child: _buildHeroPanel(),
        ),
        Expanded(
          flex: pos ? 1 : 5,
          child: _buildFormPanel(isDesktop: true),
        ),
      ],
    );
  }

  // ====== MOBILE: Form only ======
  Widget _buildMobileLayout(Size size) {
    return _buildFormPanel(isDesktop: false);
  }

  // ===== Hero Panel (Left side) - ảnh nền + gradient overlay =====
  Widget _buildHeroPanel() {
    if (SboxAppVariant.posBranding) {
      return const SboxPosHeroPanel();
    }

    const imageUrl =
        'https://lh3.googleusercontent.com/aida-public/AB6AXuD6gKf5JQatbloDEXQAJyi7OUPnQiNzZORiDKYsBmYfd5RGNvPEOgNyL1K1NW3zrx3NMlwn7vfdnRQpjFl4njRzguVyN7-OTnFC3uKzO2NZxboaxRf0he8vwScXzAANWuVj-B3bWWox3NkiwL3EkbqgZsCF4UvY0S92s_ryURmITms5q7pfRNqenj848647ByfIGa-yEIcjh6nJXtHIPjZSgoX4keaiY1mtAA6DV5k-naedu6M8dnZQTEshrBgVY6JQ7G3-wOdyCsoG';

    return Container(
      color: (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFDAE2FF)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Background image - AI face recognition photo
          Image.network(
            imageUrl,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            opacity: const AlwaysStoppedAnimation(0.9),
            errorBuilder: (context, error, stackTrace) {
              // Fallback: gradient + icon if image fails to load
              return Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFDAE2FF)),
                      SboxColors.brand600.withValues(alpha: 0.3),
                    ],
                  ),
                ),
                child: Center(
                  child: Icon(
                    Icons.face_retouching_natural,
                    size: 180,
                    color: SboxColors.brand600.withValues(alpha: 0.2),
                  ),
                ),
              );
            },
          ),
          // Gradient overlay: from-primary/60 via-primary/20 to-transparent (top-right direction)
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomLeft,
                  end: Alignment.topRight,
                  colors: [
                    SboxColors.brand600.withValues(alpha: 0.60),
                    SboxColors.brand600.withValues(alpha: 0.20),
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.5, 1.0],
                ),
              ),
            ),
          ),
          // Content overlay at bottom - justify-end p-20
          Positioned(
            left: 56,
            right: 56,
            bottom: 56,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Badge - rounded-full bg-white/20 backdrop-blur
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    tr(SboxBrand.productLine),
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                // Title - font-headline text-5xl font-extrabold
                Text(tr(SboxAppVariant.loginHeroTitle),
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 38,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                    letterSpacing: -1,
                  ),
                ),
                const SizedBox(height: 16),
                // Description - text-white/80 text-lg
                Text(tr(SboxBrand.slogan),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.8),
                    fontSize: 16,
                    height: 1.55,
                  ),
                ),
                const SizedBox(height: 40),
                // Glass stat card - glass-card with backdrop blur effect
                Container(
                  padding: const EdgeInsets.all(22),
                  constraints: const BoxConstraints(maxWidth: 280),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(14),
                    border:
                        Border.all(color: Colors.white.withValues(alpha: 0.2)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.15),
                        blurRadius: 40,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.brand600.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.trending_up_rounded,
                            color: SboxColors.isBoss ? SboxColors.iconOnBox : SboxColors.brand600, size: 20),
                      ),
                      const SizedBox(width: 16),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(tr('HIỆU QUẢ CÔNG VIỆC'),
                              style: TextStyle(
                                  color: SboxColors.slate600,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1.2),
                              overflow: TextOverflow.ellipsis,
                            ),
                            SizedBox(height: 2),
                            Text(tr('TĂNG 100%'),
                              style: TextStyle(
                                  color: SboxColors.brand600,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ===== Form Panel (Right side / Mobile) =====
  Widget _buildFormPanel({required bool isDesktop}) {
    // Màn ngang thấp (Lenovo C20 / Sunmi T1 1920x1080 ≈ 632–720dp): thu gọn
    // khoảng cách để thấy trọn form + nút Đăng nhập mà không phải cuộn.
    final isShortDesktop =
        isDesktop && MediaQuery.sizeOf(context).height < 760;
    final tight = isShortDesktop;
    final fieldGap = tight ? 12.0 : 20.0;
    final scrollContent = Center(
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: EdgeInsets.symmetric(
          horizontal: isDesktop ? (isShortDesktop ? 48 : 60) : 24,
          vertical: tight ? 12 : 32,
        ),
        child: FadeTransition(
          opacity: _fadeAnim,
          child: SlideTransition(
            position: _slideAnim,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Back to home
                  Row(
                    children: [
                      // SBOX POS iOS: trang web có đăng ký và tải app nền tảng khác.
                      if (!SboxAppVariant.iosStoreApp) TextButton.icon(
                      onPressed: () async {
                        if (kIsWeb) {
                          web_home.redirectToStaticHome();
                          return;
                        }
                        // On mobile: open the web homepage in browser
                        final webUrl = ApiService.baseUrl
                            .replaceFirst(RegExp(r'/api$'), '');
                        final uri = Uri.parse(webUrl.endsWith('/')
                            ? webUrl
                            : '$webUrl/');
                        final ok = await launchUrl(uri,
                            mode: LaunchMode.externalApplication);
                        if (!ok && mounted) {
                          NotificationOverlayManager().showError(
                            title: 'Không mở được',
                            message: uri.toString(),
                          );
                        }
                      },
                      icon: const Icon(
                          kIsWeb
                              ? Icons.arrow_back_rounded
                              : Icons.open_in_browser_rounded,
                          size: 16,
                          color: SboxColors.slate500),
                      label: Text(tr('Trang chủ')),
                      style: TextButton.styleFrom(
                        foregroundColor: SboxColors.slate500,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 4),
                        textStyle: const TextStyle(fontSize: 13),
                      ),
                    ),
                      const Spacer(),
                      _loginLanguageSwitch(),
                    ],
                  ),
                  SizedBox(height: tight ? 0 : 8),
                  Align(
                    alignment: Alignment.center,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _buildLogo(isDesktop: isDesktop, tight: tight),
                    ),
                  ),
                  SizedBox(height: tight ? 16 : 28),
                  Align(
                    alignment: _isPos || !isDesktop
                        ? Alignment.center
                        : Alignment.centerLeft,
                    child: Text(tr('Chào mừng trở lại'),
                      style: TextStyle(
                        fontSize: tight ? 22 : 26,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF2B3437),
                        letterSpacing: -0.3,
                        height: 1.3,
                      ),
                    ),
                  ),
                  SizedBox(height: tight ? 4 : 8),
                  Align(
                    alignment: _isPos || !isDesktop
                        ? Alignment.center
                        : Alignment.centerLeft,
                    child: Text(tr(SboxAppVariant.loginSubtitle),
                      style: TextStyle(
                          color: SboxColors.slate600, fontSize: 14, height: 1.5),
                    ),
                  ),
                  SizedBox(height: tight ? 14 : 20),

                  // Form
                  Form(
                    key: _formKey,
                    child: AutofillGroup(
                     child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_errorMessage != null) ...[
                          _buildErrorBanner(_errorMessage!),
                          const SizedBox(height: 20),
                        ],

                        _recentLoginsSection(),

                        // Store Code
                        _buildLabel('MÃ CỬA HÀNG'),
                        const SizedBox(height: 8),
                        _buildField(
                          // Khóa cố định: báo lỗi chèn băng lỗi / dòng kiểm tra mã cửa hàng phía trên — không có
                          // khóa thì ô bị dựng lại, mất focus và mất kết nối bàn phím trình duyệt (gõ / xóa không ăn).
                          key: const ValueKey('login-store'),
                          controller: _storeCodeController,
                          hint: 'Ví dụ: sanapos',
                          icon: Icons.storefront_rounded,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) => _emailFocus.requestFocus(),
                          inputFormatters: [
                            FilteringTextInputFormatter.deny(RegExp(r'\s')),
                            TextInputFormatter.withFunction(
                                (o, n) => n.copyWith(text: n.text.toLowerCase())),
                          ],
                          // Để trống = SuperAdmin/Agent (AdminLogin). Store thường vẫn nhập mã.
                          validator: (_) => null,
                        ),
                        FieldStatusLine(state: _storeCheck, text: _storeCheckText),
                        if (_storeAgentContact != null) ...[
                          const SizedBox(height: 12),
                          StoreAgentSupportCard.fromMap(
                            _storeAgentContact!,
                            compact: true,
                          ),
                        ],
                        SizedBox(height: fieldGap),

                        // Email
                        _buildLabel('EMAIL / SĐT'),
                        const SizedBox(height: 8),
                        _buildField(
                          // Khóa cố định: báo lỗi chèn băng lỗi / dòng kiểm tra mã cửa hàng phía trên — không có
                          // khóa thì ô bị dựng lại, mất focus và mất kết nối bàn phím trình duyệt (gõ / xóa không ăn).
                          key: const ValueKey('login-email'),
                          controller: _emailController,
                          hint: 'Email hoặc số điện thoại',
                          icon: Icons.person_outline_rounded,
                          focusNode: _emailFocus,
                          keyboardType: TextInputType.emailAddress,
                          textInputAction: TextInputAction.next,
                          autofillHints: const [AutofillHints.username, AutofillHints.email],
                          onSubmitted: (_) => _passwordFocus.requestFocus(),
                          validator: (v) => (v == null || v.isEmpty)
                              ? 'Vui lòng nhập email hoặc số điện thoại'
                              : null,
                        ),
                        SizedBox(height: fieldGap),

                        // Password
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _buildLabel('MẬT KHẨU'),
                            // Không nhận focus: bấm «tiếp» trên bàn phím ở ô email phải sang ô mật khẩu,
                            // không dừng ở nút này (T2: phải chạm tay vào ô mật khẩu).
                            ExcludeFocus(
                              child: TextButton(
                              onPressed: () => Navigator.of(context).pushNamed(
                                '/forgot-password',
                                arguments: {
                                  'storeCode':
                                      _storeCodeController.text.trim(),
                                  'email': _emailController.text.trim(),
                                },
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: _brand,
                                padding: EdgeInsets.zero,
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: Text(tr('Quên mật khẩu?'),
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600)),
                            ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _buildField(
                          // Khóa cố định: báo lỗi chèn băng lỗi / dòng kiểm tra mã cửa hàng phía trên — không có
                          // khóa thì ô bị dựng lại, mất focus và mất kết nối bàn phím trình duyệt (gõ / xóa không ăn).
                          key: const ValueKey('login-password'),
                          controller: _passwordController,
                          hint: 'Nhập mật khẩu',
                          icon: Icons.lock_outline_rounded,
                          obscure: _obscurePassword,
                          focusNode: _passwordFocus,
                          textInputAction: TextInputAction.done,
                          autofillHints: const [AutofillHints.password],
                          onSubmitted: (_) {
                            if (!_isLoading) _handleLogin();
                          },
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: const Color(0xFFABB3B7),
                              size: 20,
                            ),
                            onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword),
                          ),
                          validator: (v) {
                            if (v == null || v.isEmpty) {
                              return 'Vui lòng nhập mật khẩu';
                            }
                            if (v.length < 6) {
                              return 'Mật khẩu phải có ít nhất 6 ký tự';
                            }
                            return null;
                          },
                        ),
                        CapsLockHint(focusNode: _passwordFocus),
                        SizedBox(height: tight ? 12 : 16),

                        // Remember me
                        GestureDetector(
                          // Cả hàng (khe giữa ô tích và chữ) đều bấm được.
                          behavior: HitTestBehavior.opaque,
                          onTap: () =>
                              setState(() => _rememberMe = !_rememberMe),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 20,
                                height: 20,
                                child: Checkbox(
                                  value: _rememberMe,
                                  onChanged: (v) =>
                                      setState(() => _rememberMe = v ?? false),
                                  side: BorderSide(
                                      color: const Color(0xFFABB3B7)
                                          .withValues(alpha: 0.3)),
                                  checkColor: Colors.white,
                                  fillColor: WidgetStateProperty.resolveWith(
                                    (s) => s.contains(WidgetState.selected)
                                        ? _brand
                                        : Colors.transparent,
                                  ),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(4)),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(tr('Ghi nhớ đăng nhập'),
                                  style: TextStyle(
                                      color: SboxColors.slate600, fontSize: 14)),
                            ],
                          ),
                        ),
                        SizedBox(height: tight ? 16 : 24),

                        // Login button - gradient from primary to primary-dim
                        SizedBox(
                          height: 54,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: SboxColors.isBoss ? const [SboxColors.gold, SboxColors.goldMain] : [_brand, _brandDim],
                              ),
                              borderRadius: BorderRadius.circular(14),
                              boxShadow: [
                                BoxShadow(
                                  color: (SboxColors.isBoss ? SboxColors.goldDeep : _brand).withValues(alpha: 0.28),
                                  blurRadius: 16,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: FilledButton(
                              onPressed: _isLoading ? null : _handleLogin,
                              onLongPress: _isLoading || SboxAppVariant.iosStoreApp
                                  ? null
                                  : () =>
                                      Navigator.of(context).pushNamed('/admin'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.transparent,
                                shadowColor: Colors.transparent,
                                foregroundColor: SboxColors.onAction,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14)),
                              ),
                              child: _isLoading
                                  ? const SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2.5,
                                          color: Colors.white),
                                    )
                                  : Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(tr('Đăng nhập'),
                                            style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w600)),
                                        SizedBox(width: 8),
                                        Icon(Icons.arrow_forward, size: 18),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                        if (_bioAccount != null) ...[
                          SizedBox(height: tight ? 10 : 12),
                          SizedBox(
                            height: 50,
                            child: OutlinedButton.icon(
                              onPressed:
                                  _isLoading ? null : _handleBiometricLogin,
                              icon: Icon(
                                defaultTargetPlatform == TargetPlatform.iOS
                                    ? Icons.face_outlined
                                    : Icons.fingerprint,
                                size: 22,
                              ),
                              label: Text(_bioLabel,
                                  style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _brand,
                                side: BorderSide(
                                    color: _brand.withValues(alpha: 0.45)),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14)),
                              ),
                            ),
                          ),
                        ],
                        // App SBOX KDS: ghép máy bếp bằng mã do quản lý tạo — không cần mật khẩu chủ.
                        if (SboxAppVariant.kitchenApp) ...[
                          SizedBox(height: tight ? 10 : 12),
                          SizedBox(
                            height: 50,
                            child: OutlinedButton.icon(
                              onPressed: _isLoading ? null : _openKdsPairing,
                              icon: const Icon(Icons.qr_code_2_rounded, size: 22),
                              label: Text(tr('Ghép máy bằng mã'),
                                  style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _brand,
                                side: BorderSide(
                                    color: _brand.withValues(alpha: 0.45)),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14)),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    ),
                  ),
                  const SizedBox(height: 28),

                  // Register link — web only (hidden on iOS/Android per App Store guideline 3.1.1)
                  if (kIsWeb)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(tr('Chưa có tài khoản?'),
                              style: const TextStyle(
                                  color: SboxColors.slate500, fontSize: 14)),
                          TextButton(
                            onPressed: () =>
                                Navigator.of(context).pushNamed('/register'),
                            child: Text(tr('Đăng ký ngay'),
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: _brand)),
                          ),
                        ],
                      ),
                    ),
                  if (kIsWeb && SboxAppVariant.posBranding) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () async {
                        final base = ApiService.baseUrl
                            .replaceFirst(RegExp(r'/api/?$'), '');
                        final uri = Uri.parse(
                            '${base.endsWith('/') ? base.substring(0, base.length - 1) : base}/api/app/pos-android-apk');
                        final ok = await launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication,
                        );
                        if (!ok && mounted) {
                          NotificationOverlayManager().showError(
                            title: 'Không mở được',
                            message: uri.toString(),
                          );
                        }
                      },
                      icon: const Icon(Icons.android, size: 18),
                      label: Text(tr('Tải APK SBOX POS (Android 6+)')),
                      style: TextButton.styleFrom(
                        foregroundColor: _brand,
                        textStyle: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                  const SizedBox(height: 40),

                  // Platform icons — hide Android icon on iOS (Apple guideline 2.3.10)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Opacity(
                      opacity: 0.5,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _buildPlatformIcon(Icons.language, 'WEB'),
                          const SizedBox(width: 32),
                          _buildPlatformIcon(Icons.apple, 'IOS'),
                          if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) ...[
                            const SizedBox(width: 32),
                            _buildPlatformIcon(Icons.android, 'ANDROID'),
                          ],
                        ],
                      ),
                    ),
                  ),
                  _buildLoginFooter(isDesktop: isDesktop),
                  if (!kIsWeb && SboxAppVariant.showsLoginServerPicker && !SboxAppVariant.fixedServer)
                    LoginServerPicker(onChanged: _onServerChanged),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return Container(
      color: _isPos ? Colors.white : (SboxColors.posApp ? SboxColors.page : Color(0xFFF8F9FA)),
      child: SafeArea(child: scrollContent),
    );
  }

  /// Mỗi máy chủ có danh sách cửa hàng riêng → tra lại mã đã nhập.
  void _onServerChanged() {
    setState(() => _errorMessage = null);
    _onStoreCodeChanged();
  }

  /// Footer nằm trong panel đăng nhập (cuộn theo form), không cố định viewport.
  Widget _buildLoginFooter({required bool isDesktop}) {
    final copyright = SboxAppVariant.copyright;
    final copyrightStyle = TextStyle(
      color: SboxColors.slate400,
      fontSize: 11,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.3,
    );
    final versionStyle = TextStyle(
      color: SboxColors.slate500,
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
    );
    final versionText = _appVersionLabel.isEmpty
        ? null
        : Text(_appVersionLabel, style: versionStyle, textAlign: TextAlign.center);
    final links = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!SboxAppVariant.iosStoreApp) ...[
          _buildFooterLink('TÌM HIỂU THÊM'),
          const SizedBox(width: 16),
        ],
        _buildFooterLink('LIÊN HỆ'),
        const SizedBox(width: 16),
        _buildFooterLink('HỖ TRỢ'),
      ],
    );

    if (isDesktop) {
      return Padding(
        padding: const EdgeInsets.only(top: 32),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr(copyright), style: copyrightStyle),
                  if (versionText != null) ...[
                    const SizedBox(height: 4),
                    versionText,
                  ],
                ],
              ),
            ),
            links,
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FittedBox(fit: BoxFit.scaleDown, child: links),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              tr(copyright),
              style: copyrightStyle,
              textAlign: TextAlign.center,
            ),
          ),
          if (versionText != null) ...[
            const SizedBox(height: 4),
            versionText,
          ],
        ],
      ),
    );
  }

  Widget _buildLogo({bool isDesktop = false, bool tight = false}) {
    if (_isPos) {
      return SboxBrandLockup(
        expandText: false,
        showSlogan: false,
        logoSize: SboxAppVariant.standalonePos ? 56 : tight ? 64 : (isDesktop ? 92 : 72),
        titleSize: SboxAppVariant.standalonePos ? 26 : 18,
        titleColor: SboxColors.brand600,
        alignment: MainAxisAlignment.center,
      );
    }
    return SboxBrandLockup(
      expandText: false,
      showSlogan: true,
      logoSize: 44,
      titleSize: isDesktop ? 22 : 18,
      sloganSize: 11,
      alignment:
          isDesktop ? MainAxisAlignment.start : MainAxisAlignment.center,
    );
  }

  Widget _buildFooterLink(String text) {
    return InkWell(
      onTap: () => _handleFooterLinkTap(text),
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Text(
          tr(text),
          style: TextStyle(
            color: SboxColors.slate500,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ),
        ),
      ),
    );
  }

  Future<void> _handleFooterLinkTap(String label) async {
    final raw = _footerUrlFor(label);
    if (raw.isEmpty) return;
    Uri? uri = Uri.tryParse(raw.trim());
    if (uri == null || (!uri.hasScheme)) {
      uri = Uri.tryParse('https://${raw.trim()}');
    }
    if (uri == null) return;
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        NotificationOverlayManager().showError(
          title: 'Không mở được liên kết',
          message: uri.toString(),
        );
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Lỗi mở liên kết',
          message: e.toString(),
        );
      }
    }
  }

  /// URL thực tế cho chip footer — ưu tiên cấu hình SuperAdmin, fallback liên hệ thật.
  String _footerUrlFor(String label) {
    switch (label) {
      case 'TÌM HIỂU THÊM':
        return _learnMoreUrl ??
            _websiteUrl ??
            '$_siteOrigin/';
      case 'LIÊN HỆ':
        if (_contactUrl != null) return _contactUrl!;
        if (kIsWeb) {
          return '$_siteOrigin/?section=contact';
        }
        return 'tel:+84${_phoneDigits.startsWith('0') ? _phoneDigits.substring(1) : _phoneDigits}';
      case 'HỖ TRỢ':
        if (_storeAgentContact?['zaloUrl'] != null) {
          return _storeAgentContact!['zaloUrl'].toString();
        }
        if (_supportUrl != null) return _supportUrl!;
        return 'https://zalo.me/$_zaloDigits';
    }
    return '';
  }

  Future<void> _launchTel(String phone) async {
    final digits = phone.replaceAll(RegExp(r'\s+'), '');
    final uri = Uri.parse(
      'tel:+84${digits.startsWith('0') ? digits.substring(1) : digits}',
    );
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  Future<void> _launchZalo(String phone) async {
    final digits = phone.replaceAll(RegExp(r'\s+'), '');
    final uri = Uri.parse('https://zalo.me/$digits');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  static Widget _buildLabel(String text) {
    return Text(
      tr(text),
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: SboxColors.slate600,
        letterSpacing: 1,
      ),
    );
  }

  Widget _buildPlatformIcon(IconData icon, String label) {
    return Column(
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: const Color(0xFFEEF0F2),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(icon, color: SboxColors.slate600, size: 24),
        ),
        const SizedBox(height: 6),
        Text(tr(label),
            style: const TextStyle(
                color: SboxColors.slate600,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.8)),
      ],
    );
  }

  Widget _buildErrorBanner(String message) {
    final isLicenseExpired = _isLicenseExpiredMessage(message);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SboxColors.dangerSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.error_outline_rounded,
                  color: SboxColors.danger, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Text(tr(message),
                    style: const TextStyle(
                        color: SboxColors.danger, fontSize: 13, height: 1.4)),
              ),
            ],
          ),
          if (isLicenseExpired && !SboxAppVariant.iosStoreApp) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: (SboxColors.posApp ? SboxColors.brand50 : Color(0xFFF0F9FF)),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand400 : Color(0xFF0891B2)).withValues(alpha: 0.35)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Liên hệ gia hạn ngay'),
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0C4A6E)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _launchTel(_supportPhoneDigits),
                        icon: const Icon(Icons.phone_rounded, size: 16),
                        label: Text(tr('Gọi $_supportPhoneDisplay')),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0C4A6E)),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _launchZalo(_zaloDigits),
                        icon: const Icon(Icons.chat_rounded, size: 16),
                        label: Text(
                            tr(_storeAgentContact != null
                                ? 'Zalo đại lý'
                                : 'Zalo $_phoneNumber')),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0C4A6E)),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildField({
    Key? key,
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType? keyboardType,
    bool obscure = false,
    Widget? suffixIcon,
    String? Function(String?)? validator,
    FocusNode? focusNode,
    TextInputAction? textInputAction,
    ValueChanged<String>? onSubmitted,
    Iterable<String>? autofillHints,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return TextFormField(
      key: key,
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscure,
      focusNode: focusNode,
      textInputAction: textInputAction,
      onFieldSubmitted: onSubmitted,
      autofillHints: autofillHints,
      inputFormatters: inputFormatters,
      autocorrect: false,
      enableSuggestions: !obscure,
      style:
          const TextStyle(color: Color(0xFF2B3437), fontSize: 16, height: 1.5),
      validator: validator,
      decoration: InputDecoration(
        hintText: tr(hint),
        hintStyle: const TextStyle(
            color: Color(0xFFABB3B7), fontSize: 14, height: 1.5),
        prefixIcon: Icon(icon, color: const Color(0xFFABB3B7), size: 20),
        suffixIcon: suffixIcon,
        filled: true,
        fillColor: Colors.white,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
              color: const Color(0xFFABB3B7).withValues(alpha: 0.15)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
              color: const Color(0xFFABB3B7).withValues(alpha: 0.15)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: _brand, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0xFFF87171)),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0xFFF87171), width: 2),
        ),
        errorStyle: const TextStyle(color: SboxColors.danger),
      ),
    );
  }
}
