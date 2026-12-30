import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/vietnam_provinces.dart';
import '../utils/app_error_utils.dart';
import '../utils/web_route_parser.dart';
import '../utils/agent_referral_prefs.dart';
import '../utils/permission_navigation.dart';
import 'dart:async';
import '../services/api_service.dart';
import '../widgets/auth/auth_field_helpers.dart';
import '../utils/web_marketing_gate_stub.dart'
    if (dart.library.html) '../utils/web_marketing_gate_web.dart' as web_home;
import '../widgets/sbox_hrm_brand.dart';
import '../widgets/sbox_pos_hero_panel.dart';
import '../config/sbox_app_variant.dart';
import '../widgets/store_agent_support_card.dart';
import 'store_success_screen.dart';
import 'login_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../models/pos_sell_industry.dart';

import '../theme/sbox_tokens.dart';
String _sanitizeStoreLoginNameInput(String input) {
  var code = input.toLowerCase();
  code = _removeVietnameseAccentsForLoginName(code);
  code = code.replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (code.length > 20) code = code.substring(0, 20);
  return code;
}

String _removeVietnameseAccentsForLoginName(String text) {
  const vietnamese = [
    'aàảãáạăằẳẵắặâầẩẫấậ',
    'dđ',
    'eèẻẽéẹêềểễếệ',
    'iìỉĩíị',
    'oòỏõóọôồổỗốộơờởỡớợ',
    'uùủũúụưừửữứự',
    'yỳỷỹýỵ',
  ];
  for (final chars in vietnamese) {
    for (int i = 1; i < chars.length; i++) {
      text = text.replaceAll(chars[i], chars[0]);
    }
  }
  return text;
}

class _StoreLoginNameInputFormatter extends TextInputFormatter {
  const _StoreLoginNameInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = _sanitizeStoreLoginNameInput(newValue.text);
    if (text == newValue.text) return newValue;
    final offset = newValue.selection.baseOffset.clamp(0, text.length);
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset),
    );
  }
}

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key, this.initialAgentCode, this.initialPackageName});

  final String? initialAgentCode;
  final String? initialPackageName;

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _scrollController = ScrollController();
  final _storeNameController = TextEditingController();
  final _loginNameController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  String? _selectedProvince;
  String? _agentCode; // Mã đại lý nếu vào từ link giới thiệu
  String? _agentName;
  String? _agentPhone;
  String? _agentEmail;
  String? _agentAddress;
  String? _agentZaloUrl;
  List<_PublicServicePackage> _servicePackages = const [];
  String? _selectedServicePackageId;
  PosSellProfile _selectedSellProfile = PosSellProfile.retail;
  String? _initialPackageName;
  bool _loadedRouteArgs = false;
  bool _isLoading = false;
  bool _isLoadingPackages = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _loginNameManuallyEdited = false;
  String? _errorMessage;

  // Kiểm tra trực tiếp: mã doanh nghiệp còn trống? email đã dùng?
  Timer? _codeDebounce;
  Timer? _emailDebounce;
  int _codeSeq = 0, _emailSeq = 0;
  FieldCheckState _codeCheck = FieldCheckState.idle;
  String _codeCheckText = '';
  List<String> _codeSuggestions = [];
  bool? _codeAvailable;
  FieldCheckState _emailCheck = FieldCheckState.idle;
  String _emailCheckText = '';
  bool? _emailAvailable;
  // Giá trị lần đổi gần nhất — listener của controller chạy cả khi chỉ di con trỏ / chọn chữ.
  String? _lastCodeValue, _lastEmailValue;

  void _onLoginNameChanged() {
    final code = _loginNameController.text.trim();
    if (code == _lastCodeValue) return;
    _lastCodeValue = code;
    _codeDebounce?.cancel();
    // Bỏ kết quả kiểm tra của mã cũ (kể cả request đang chạy): trước đây sửa «abc» (đã có người dùng)
    // thành «abc123» rồi bấm Đăng ký ngay vẫn bị chặn «Mã đã có người dùng».
    _codeSeq++;
    if (code.length < 2) {
      setState(() {
        _codeCheck = FieldCheckState.idle;
        _codeSuggestions = [];
        _codeAvailable = null;
      });
      return;
    }
    if (_codeAvailable != null || _codeCheck != FieldCheckState.idle) {
      setState(() {
        _codeAvailable = null;
        _codeCheck = FieldCheckState.idle;
      });
    }
    _codeDebounce = Timer(const Duration(milliseconds: 500), () => _checkCode(code));
  }

  Future<void> _checkCode(String code) async {
    final seq = ++_codeSeq;
    setState(() {
      _codeCheck = FieldCheckState.checking;
      _codeCheckText = 'Đang kiểm tra mã…';
    });
    final r = await ApiService().authCheckStoreCode(
        code: code, storeName: _storeNameController.text, province: _selectedProvince);
    if (!mounted || seq != _codeSeq) return;
    final d = r['data'];
    setState(() {
      if (r['isSuccess'] != true || d is! Map) {
        _codeCheck = FieldCheckState.idle;
        _codeAvailable = null;
        return;
      }
      _codeAvailable = d['available'] == true;
      _codeCheck = _codeAvailable! ? FieldCheckState.ok : FieldCheckState.error;
      _codeCheckText = _codeAvailable!
          ? 'Mã «$code» còn trống — nhân viên sẽ đăng nhập bằng mã này'
          : (d['message']?.toString() ?? 'Mã đã có người dùng');
      _codeSuggestions = [for (final x in (d['suggestions'] as List? ?? const [])) x.toString()];
    });
  }

  void _onEmailChanged() {
    final email = _emailController.text.trim();
    if (email == _lastEmailValue) return;
    _lastEmailValue = email;
    _emailDebounce?.cancel();
    _emailSeq++; // bỏ kết quả kiểm tra email cũ / request đang chạy
    if (_emailAvailable != null || _emailCheck != FieldCheckState.idle) {
      setState(() {
        _emailCheck = FieldCheckState.idle;
        _emailAvailable = null;
      });
    }
    if (!RegExp(r'^[\w\.\-+]+@[\w\.\-]+\.\w+$').hasMatch(email)) {
      return;
    }
    _emailDebounce = Timer(const Duration(milliseconds: 600), () async {
      final seq = ++_emailSeq;
      setState(() {
        _emailCheck = FieldCheckState.checking;
        _emailCheckText = 'Đang kiểm tra email…';
      });
      final r = await ApiService().authCheckEmail(email);
      if (!mounted || seq != _emailSeq) return;
      final d = r['data'];
      setState(() {
        if (r['isSuccess'] != true || d is! Map) {
          _emailCheck = FieldCheckState.idle;
          _emailAvailable = null;
          return;
        }
        _emailAvailable = d['available'] == true;
        _emailCheck = _emailAvailable! ? FieldCheckState.ok : FieldCheckState.error;
        _emailCheckText = _emailAvailable!
            ? 'Email dùng được'
            : 'Email này đã đăng ký cửa hàng khác — hãy đăng nhập hoặc dùng email khác';
      });
    });
  }
  String? _successMessage;

  bool get _isPos => SboxAppVariant.posBranding;
  Color get _brand =>
      SboxColors.posApp ? SboxColors.brand700 : _isPos ? SboxColors.successText : SboxColors.brand600;
  Color get _brandDim =>
      SboxColors.posApp ? SboxColors.brand800 : _isPos ? (SboxColors.posApp ? SboxColors.brand800 : Color(0xFF1B5E20)) : (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF004ABA));

  late AnimationController _animController;
  late Animation<double> _fadeAnim;
  late Animation<Offset> _slideAnim;

  @override
  void initState() {
    super.initState();
    _loadAgentCode();
    _loadServicePackages();
    _storeNameController.addListener(_onStoreNameChanged);
    _loginNameController.addListener(_onLoginNameChanged);
    _emailController.addListener(_onEmailChanged);
    _passwordController.addListener(() => setState(() {}));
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
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loadedRouteArgs) return;
    _loadedRouteArgs = true;
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map) {
      final packageName = args['packageName']?.toString().trim();
      if (packageName != null && packageName.isNotEmpty) {
        _initialPackageName = packageName;
        _applyInitialPackageSelection();
      }
      final routeAgent = args['agentCode']?.toString().trim();
      if (routeAgent != null && routeAgent.isNotEmpty) {
        _applyAgentCode(routeAgent);
      }
    }
    if (_initialPackageName == null &&
        widget.initialPackageName != null &&
        widget.initialPackageName!.trim().isNotEmpty) {
      _initialPackageName = widget.initialPackageName!.trim();
      _applyInitialPackageSelection();
    }
  }

  Future<void> _loadAgentCode() async {
    try {
      var code = widget.initialAgentCode?.trim();
      if (code == null || code.isEmpty) {
        final params = parseWebRouteQueryParams();
        code = params['agentCode'] ?? params['agent'] ?? params['ref'];
        code ??= InitialWebRoute.agentCode;
      }
      code ??= await AgentReferralPrefs.load();
      if (code != null && code.trim().isNotEmpty) {
        _applyAgentCode(code);
      }
    } catch (_) {}
  }

  void _applyAgentCode(String code) {
    final normalized = code.trim().toUpperCase();
    if (normalized.isEmpty) return;
    if (_agentCode == normalized) return;
    _agentCode = normalized;
    AgentReferralPrefs.save(normalized);
    _resolveAgentName();
    if (mounted) setState(() {});
  }

  Future<void> _resolveAgentName() async {
    if (_agentCode == null) return;
    try {
      final api = ApiService();
      final res = await api.lookupAgentByCode(_agentCode!);
      if (mounted && res['isSuccess'] == true) {
        final data = res['data'] as Map<String, dynamic>?;
        if (data == null) return;
        setState(() {
          _agentName = data['name']?.toString();
          _agentPhone = data['phone']?.toString();
          _agentEmail = data['email']?.toString();
          _agentAddress = data['address']?.toString();
          _agentZaloUrl = data['zaloUrl']?.toString();
        });
      }
    } catch (_) {}
  }

  Future<void> _loadServicePackages() async {
    setState(() => _isLoadingPackages = true);
    try {
      final api = ApiService();
      final result = await api.getPublicServicePackages();
      if (!mounted) return;
      final rawItems = (result['data'] as List?) ?? const [];
      final packages = rawItems
          .whereType<Map>()
          .map((item) =>
              _PublicServicePackage.fromMap(Map<String, dynamic>.from(item)))
          .toList();
      setState(() {
        _servicePackages = packages;
        if (packages.isNotEmpty && _selectedServicePackageId == null) {
          _selectedServicePackageId = packages.first.id;
        }
      });
      _applyInitialPackageSelection();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _servicePackages = const [];
      });
    } finally {
      if (mounted) {
        setState(() => _isLoadingPackages = false);
      }
    }
  }

  void _applyInitialPackageSelection() {
    // Bảng giá trang chủ: /register?package=<id>
    final qId = Uri.base.queryParameters['package']?.trim();
    if (qId != null && qId.isNotEmpty && _servicePackages.any((p) => p.id == qId)) {
      if (mounted) {
        setState(() => _selectedServicePackageId = qId);
      } else {
        _selectedServicePackageId = qId;
      }
      return;
    }
    if (_initialPackageName == null || _servicePackages.isEmpty) return;
    final normalizedTarget = _normalizePackageName(_initialPackageName!);
    final matched = _servicePackages
        .where((package) =>
            _normalizePackageName(package.name) == normalizedTarget)
        .firstOrNull;
    if (matched == null) return;
    if (mounted) {
      setState(() => _selectedServicePackageId = matched.id);
    } else {
      _selectedServicePackageId = matched.id;
    }
  }

  static String _normalizePackageName(String value) {
    return value.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  void _onStoreNameChanged() {
    if (!_loginNameManuallyEdited) {
      _loginNameController.text = _generateLoginName(_storeNameController.text);
    }
  }

  static String _generateLoginName(String storeName) =>
      _sanitizeStoreLoginNameInput(storeName);

  static String _registerErrorMessage(dynamic raw) {
    if (raw is List) {
      final parts = raw.map((e) => e.toString()).where((s) => s.isNotEmpty);
      if (parts.isNotEmpty) return parts.join('\n');
    }
    final msg = raw?.toString().trim() ?? '';
    if (msg.isEmpty) return 'Đăng ký thất bại';
    final lower = msg.toLowerCase();
    if (lower.contains('province') && lower.contains('required')) {
      return 'Vui lòng chọn tỉnh / thành phố';
    }
    if (lower.contains('phonenumber') && lower.contains('required')) {
      return 'Vui lòng nhập số điện thoại';
    }
    if (lower.contains('duplicate') &&
        (lower.contains('email') || lower.contains('username'))) {
      return 'Email này đã được sử dụng';
    }
    if (lower.contains('phone') &&
        (lower.contains('duplicate') || lower.contains('already'))) {
      return 'Số điện thoại này đã được sử dụng';
    }
    if (msg.contains('đã được sử dụng') ||
        msg.contains('đã tồn tại') ||
        msg.contains('Không thể hoàn tất')) {
      return msg;
    }
    return msg;
  }

  @override
  void dispose() {
    _animController.dispose();
    _scrollController.dispose();
    _codeDebounce?.cancel();
    _emailDebounce?.cancel();
    _storeNameController.removeListener(_onStoreNameChanged);
    _loginNameController.removeListener(_onLoginNameChanged);
    _emailController.removeListener(_onEmailChanged);
    _storeNameController.dispose();
    _loginNameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  void _goToLogin() {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
      return;
    }
    // Web `/register` là home → pop không được; thay bằng màn đăng nhập.
    nav.pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
    );
  }

  void _navigateToSuccessScreen(String storeCode) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => StoreSuccessScreen(
          storeName: _storeNameController.text.trim(),
          storeCode: storeCode,
          email: _emailController.text.trim(),
          phone: _phoneController.text.trim(),
          password: _passwordController.text,
        ),
      ),
    );
  }

  Future<void> _handleRegister() async {
    if (_isLoading) return; // bấm đúp / Enter khi đang gửi
    if (!_formKey.currentState!.validate()) return;
    if (_codeAvailable == false) {
      setState(() => _errorMessage = _codeSuggestions.isNotEmpty
          ? 'Mã doanh nghiệp đã có người dùng. Chọn một gợi ý: ${_codeSuggestions.join(', ')}'
          : 'Mã doanh nghiệp đã có người dùng. Vui lòng chọn mã khác.');
      return;
    }
    if (_emailAvailable == false) {
      setState(() => _errorMessage = 'Email này đã được dùng để đăng ký. Hãy đăng nhập hoặc dùng email khác.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _successMessage = null;
    });

    try {
      final apiService = ApiService();
      final result = await apiService.register(
        _storeNameController.text.trim(),
        _emailController.text.trim(),
        _passwordController.text,
        phoneNumber: _phoneController.text.trim(),
        province: _selectedProvince!.trim(),
        storeCode: _loginNameController.text.trim(),
        agentCode: _agentCode,
        servicePackageId: _selectedServicePackageId,
        sellProfile: _selectedSellProfile.apiValue,
      );

      if (result['isSuccess'] == true) {
        await AgentReferralPrefs.clear();
        final message = result['data'] as String? ?? 'Đăng ký thành công!';
        final codeMatch =
            RegExp(r'Mã cửa hàng của bạn là:\s*(\S+)').firstMatch(message);
        final storeCode = codeMatch?.group(1)?.replaceAll('.', '') ??
            _loginNameController.text.trim();
        if (mounted) {
          _navigateToSuccessScreen(storeCode);
        }
      } else {
        final errors = result['errors'];
        final message = result['message'];
        if (!mounted) return;
        setState(() {
          _errorMessage = _registerErrorMessage(
            (errors is List && errors.isNotEmpty) ? errors : message,
          );
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = AppErrorUtils.userMessage(e);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isDesktop = size.width >= 900;

    return Scaffold(
      body: isDesktop ? _buildDesktopLayout() : _buildMobileLayout(),
    );
  }

  // ====== DESKTOP: Split layout (left hero 7/12 + right form 5/12) ======
  Widget _buildDesktopLayout() {
    return Row(
      children: [
        Expanded(
          flex: 7,
          child: _buildHeroPanel(),
        ),
        Expanded(
          flex: 5,
          child: _buildFormPanel(isDesktop: true),
        ),
      ],
    );
  }

  // ====== MOBILE: Form only ======
  Widget _buildMobileLayout() {
    return _buildFormPanel(isDesktop: false);
  }

  // ===== Hero Panel (Left side) =====
  Widget _buildHeroPanel() {
    if (_isPos) return const SboxPosHeroPanel();

    const imageUrl =
        'https://lh3.googleusercontent.com/aida-public/AB6AXuD6gKf5JQatbloDEXQAJyi7OUPnQiNzZORiDKYsBmYfd5RGNvPEOgNyL1K1NW3zrx3NMlwn7vfdnRQpjFl4njRzguVyN7-OTnFC3uKzO2NZxboaxRf0he8vwScXzAANWuVj-B3bWWox3NkiwL3EkbqgZsCF4UvY0S92s_ryURmITms5q7pfRNqenj848647ByfIGa-yEIcjh6nJXtHIPjZSgoX4keaiY1mtAA6DV5k-naedu6M8dnZQTEshrBgVY6JQ7G3-wOdyCsoG';

    return Container(
      color: (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFDAE2FF)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.network(
            imageUrl,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            opacity: const AlwaysStoppedAnimation(0.9),
            errorBuilder: (context, error, stackTrace) {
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
                    Icons.store_rounded,
                    size: 180,
                    color: SboxColors.brand600.withValues(alpha: 0.2),
                  ),
                ),
              );
            },
          ),
          // Gradient overlay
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
          // Content overlay at bottom
          Positioned(
            left: 56,
            right: 56,
            bottom: 56,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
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
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text(tr('Bắt đầu hành trình\nquản lý nhân sự'),
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 42,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                    letterSpacing: -1.5,
                  ),
                ),
                const SizedBox(height: 16),
                Text(tr('Đăng ký doanh nghiệp để sử dụng hệ thống\nquản lý nhân sự thông minh.'),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.8),
                    fontSize: 18,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 40),
                // Glass stat card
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
                        child: const Icon(Icons.rocket_launch_rounded,
                            color: SboxColors.isBoss ? SboxColors.iconOnBox : SboxColors.brand600, size: 20),
                      ),
                      const SizedBox(width: 16),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(tr('THIẾT LẬP NHANH'),
                            style: TextStyle(
                                color: SboxColors.slate600,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.5),
                          ),
                          SizedBox(height: 2),
                          Text(tr('CHỈ 2 PHÚT'),
                            style: TextStyle(
                                color: SboxColors.brand600,
                                fontSize: 20,
                                fontWeight: FontWeight.w700),
                          ),
                        ],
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
    final scrollContent = Center(
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: EdgeInsets.symmetric(
          horizontal: isDesktop ? 60 : 24,
          vertical: 32,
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
                  Align(
                    alignment: Alignment.center,
                    child: _buildLogo(isDesktop: isDesktop),
                  ),
                  const SizedBox(height: 28),
                  // Title
                  Align(
                    alignment: _isPos || !isDesktop
                        ? Alignment.center
                        : Alignment.centerLeft,
                    child: Text(tr(SboxAppVariant.registerTitle),
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF2B3437),
                        letterSpacing: -0.5,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: _isPos || !isDesktop
                        ? Alignment.center
                        : Alignment.centerLeft,
                    child: Text(tr(SboxAppVariant.registerSubtitle),
                      style: TextStyle(color: SboxColors.slate600, fontSize: 14),
                    ),
                  ),
                  const SizedBox(height: 32),

                  // Banner: đăng ký qua link đại lý
                  if (_agentCode != null) ...[
                    if (_agentName != null || _agentPhone != null)
                      StoreAgentSupportCard(
                        agentName: _agentName ?? _agentCode!,
                        agentCode: _agentCode,
                        phone: _agentPhone,
                        email: _agentEmail,
                        address: _agentAddress,
                        zaloUrl: _agentZaloUrl,
                        compact: true,
                      )
                    else
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF7E6),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFFFD591)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.handshake_rounded,
                                color: Color(0xFFD46B08)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(tr('Bạn đang đăng ký qua mã đại lý: $_agentCode'),
                                style: const TextStyle(
                                  color: Color(0xFFAD4E00),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 20),
                  ],

                  // Form
                  Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Success message
                        if (_successMessage != null) ...[
                          _buildBanner(_successMessage!, isError: false),
                          const SizedBox(height: 20),
                        ],
                        // Error message
                        if (_errorMessage != null) ...[
                          _buildBanner(_errorMessage!, isError: true),
                          const SizedBox(height: 20),
                        ],

                        // Store name
                        _buildLabel(_isPos ? 'TÊN CỬA HÀNG' : 'TÊN DOANH NGHIỆP'),
                        const SizedBox(height: 8),
                        _buildField(
                          controller: _storeNameController,
                          hint: 'Nhập tên doanh nghiệp của bạn',
                          icon: Icons.store_rounded,
                          validator: (v) {
                            if (v == null || v.isEmpty) {
                              return 'Vui lòng nhập tên doanh nghiệp';
                            }
                            if (v.length < 2) {
                              return 'Tên doanh nghiệp phải có ít nhất 2 ký tự';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),

                        // Mô hình bán hàng chỉ dùng cho POS — bản HRM / doanh nghiệp không hỏi (giữ mặc định).
                        if (_isPos) ...[
                        _buildLabel('MÔ HÌNH KINH DOANH'),
                        const SizedBox(height: 6),
                        Text(
                          tr('Chọn để POS tự bật sơ đồ bàn/ghế/phòng, báo bếp, tính giờ…'),
                          style: TextStyle(
                            fontSize: 12,
                            color: SboxColors.slate600,
                          ),
                        ),
                        const SizedBox(height: 10),
                        _buildIndustryPicker(),
                        const SizedBox(height: 8),
                        Text(
                          tr(_selectedSellProfile.description),
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: SboxColors.slate700,
                          ),
                        ),
                        const SizedBox(height: 16),
                        ],

                        // Login name (auto-generated)
                        _buildLabel(_isPos
                            ? 'TÊN ĐĂNG NHẬP (MÃ CỬA HÀNG)'
                            : 'TÊN ĐĂNG NHẬP (MÃ DOANH NGHIỆP)'),
                        const SizedBox(height: 8),
                        _buildField(
                          controller: _loginNameController,
                          hint: 'Ví dụ: sanapos — chỉ chữ và số, không dấu',
                          icon: Icons.badge_rounded,
                          inputFormatters: const [_StoreLoginNameInputFormatter()],
                          maxLength: 20,
                          onChanged: (_) {
                            if (!_loginNameManuallyEdited) {
                              setState(() => _loginNameManuallyEdited = true);
                            }
                          },
                          suffixIcon: _loginNameManuallyEdited
                              ? IconButton(
                                  icon: Icon(Icons.refresh_rounded,
                                      color: _brand, size: 20),
                                  tooltip: tr(_isPos
                                      ? 'Tạo lại từ tên cửa hàng'
                                      : 'Tạo lại từ tên doanh nghiệp'),
                                  onPressed: () {
                                    setState(() {
                                      _loginNameManuallyEdited = false;
                                      _loginNameController.text =
                                          _generateLoginName(
                                              _storeNameController.text);
                                    });
                                  },
                                )
                              : null,
                          validator: (v) {
                            if (v == null || v.isEmpty) {
                              return 'Vui lòng nhập tên đăng nhập';
                            }
                            if (v.length < 2) {
                              return 'Tên đăng nhập phải có ít nhất 2 ký tự';
                            }
                            if (!RegExp(r'^[a-z0-9]+$').hasMatch(v)) {
                              return 'Chỉ nhập liền không dấu, không khoảng trắng (a-z, 0-9)';
                            }
                            return null;
                          },
                        ),
                        FieldStatusLine(state: _codeCheck, text: _codeCheckText),
                        if (_codeAvailable == false && _codeSuggestions.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6, left: 4),
                            child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                              Text(tr('Gợi ý:'), style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
                              for (final c in _codeSuggestions)
                                ActionChip(
                                  visualDensity: VisualDensity.compact,
                                  avatar: Icon(Icons.auto_fix_high_rounded, size: 14, color: _brand),
                                  label: Text(c, style: const TextStyle(fontWeight: FontWeight.w700)),
                                  onPressed: () => setState(() {
                                    _loginNameManuallyEdited = true;
                                    _loginNameController.text = c;
                                  }),
                                ),
                            ]),
                          ),
                        const SizedBox(height: 16),

                        // Email
                        _buildLabel('EMAIL'),
                        const SizedBox(height: 8),
                        _buildField(
                          controller: _emailController,
                          hint: 'Nhập email đăng nhập',
                          icon: Icons.email_rounded,
                          keyboardType: TextInputType.emailAddress,
                          validator: (v) {
                            if (v == null || v.isEmpty) {
                              return 'Vui lòng nhập email';
                            }
                            if (!RegExp(r'^[\w\.\-+]+@[\w\.\-]+\.\w+$')
                                .hasMatch(v.trim())) {
                              return 'Email không hợp lệ';
                            }
                            return null;
                          },
                        ),
                        FieldStatusLine(
                          state: _emailCheck,
                          text: _emailCheckText,
                          trailing: _emailAvailable == false
                              ? TextButton(
                                  onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen())),
                                  child: Text(tr('Đăng nhập')),
                                )
                              : null,
                        ),
                        const SizedBox(height: 16),

                        _buildLabel('TỈNH / THÀNH PHỐ'),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          initialValue: _selectedProvince,
                          isExpanded: true,
                          decoration: InputDecoration(
                            hintText: tr('Chọn tỉnh / thành phố'),
                            prefixIcon: const Icon(Icons.location_city_outlined,
                                color: SboxColors.slate600, size: 20),
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 18),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide:
                                  const BorderSide(color: Color(0xFFD9E0E3)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide:
                                  const BorderSide(color: Color(0xFFD9E0E3)),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                  color: _brand, width: 1.4),
                            ),
                          ),
                          items: kVietnamProvinces
                              .map(
                                (p) => DropdownMenuItem<String>(
                                  value: p,
                                  child: Text(
                                    tr(p),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (value) =>
                              setState(() => _selectedProvince = value),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) {
                              return 'Vui lòng chọn tỉnh / thành phố';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),

                        // phone
                        _buildLabel('SỐ ĐIỆN THOẠI'),
                        const SizedBox(height: 8),
                        _buildField(
                          controller: _phoneController,
                          hint: 'Nhập số điện thoại liên hệ',
                          icon: Icons.phone_rounded,
                          keyboardType: TextInputType.phone,
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) {
                              return 'Vui lòng nhập số điện thoại';
                            }
                            if (!RegExp(r'^\+?[0-9]{9,15}$').hasMatch(v.trim())) {
                              return 'Số điện thoại không hợp lệ';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),

                        _buildLabel('GÓI DÙNG THỬ'),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          initialValue: _selectedServicePackageId,
                          isExpanded: true,
                          decoration: InputDecoration(
                            hintText: tr(_isLoadingPackages
                                ? 'Đang tải gói dịch vụ...'
                                : 'Chọn gói dùng thử'),
                            prefixIcon: const Icon(Icons.inventory_2_outlined,
                                color: SboxColors.slate600, size: 20),
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 18),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide:
                                  const BorderSide(color: Color(0xFFD9E0E3)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide:
                                  const BorderSide(color: Color(0xFFD9E0E3)),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                  color: _brand, width: 1.4),
                            ),
                          ),
                          items: _servicePackages
                              .map(
                                (package) => DropdownMenuItem<String>(
                                  value: package.id,
                                  child: Text(
                                    tr(package.displayLabel),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged:
                              _isLoadingPackages || _servicePackages.isEmpty
                                  ? null
                                  : (value) => setState(
                                      () => _selectedServicePackageId = value),
                          validator: (_) {
                            if (_servicePackages.isNotEmpty &&
                                (_selectedServicePackageId == null ||
                                    _selectedServicePackageId!.isEmpty)) {
                              return 'Vui lòng chọn gói dùng thử';
                            }
                            return null;
                          },
                        ),
                        if (_servicePackages.isNotEmpty &&
                            _selectedServicePackageId != null)
                          _buildSelectedPackageInfo(),
                        const SizedBox(height: 16),

                        // Password
                        _buildLabel('MẬT KHẨU'),
                        const SizedBox(height: 8),
                        _buildField(
                          controller: _passwordController,
                          hint: 'Nhập mật khẩu',
                          icon: Icons.lock_outline_rounded,
                          obscure: _obscurePassword,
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
                        PasswordStrengthMeter(password: _passwordController.text),
                        const SizedBox(height: 16),

                        // Confirm password
                        _buildLabel('XÁC NHẬN MẬT KHẨU'),
                        const SizedBox(height: 8),
                        _buildField(
                          controller: _confirmPasswordController,
                          hint: 'Nhập lại mật khẩu',
                          icon: Icons.lock_outline_rounded,
                          obscure: _obscureConfirmPassword,
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureConfirmPassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: const Color(0xFFABB3B7),
                              size: 20,
                            ),
                            onPressed: () => setState(() =>
                                _obscureConfirmPassword =
                                    !_obscureConfirmPassword),
                          ),
                          validator: (v) {
                            if (v == null || v.isEmpty) {
                              return 'Vui lòng xác nhận mật khẩu';
                            }
                            if (v != _passwordController.text) {
                              return 'Mật khẩu không khớp';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 28),

                        // Register button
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
                              onPressed: _isLoading ? null : _handleRegister,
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
                                        Text(tr(SboxAppVariant.registerButton),
                                            style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w700)),
                                        SizedBox(width: 8),
                                        Icon(Icons.arrow_forward, size: 18),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),

                  // Login link
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(tr('Đã có tài khoản?'),
                          style: TextStyle(
                              color: SboxColors.slate600, fontSize: 14)),
                      TextButton(
                        onPressed: _goToLogin,
                        style: TextButton.styleFrom(
                            foregroundColor: _brand),
                        child: Text(tr('Đăng nhập'),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              decoration: TextDecoration.underline,
                              decorationColor: _brand,
                            )),
                      ),
                    ],
                  ),
                  // Spacing for footer (desktop only)
                  if (isDesktop) const SizedBox(height: 80),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return Container(
      color: _isPos ? Colors.white : (SboxColors.posApp ? SboxColors.page : SboxColors.isBoss ? SboxColors.page : Color(0xFFF8F9FA)),
      child: SafeArea(
        child: isDesktop
            ? Stack(
                children: [
                  scrollContent,
                  Positioned(
                    left: 24,
                    right: 24,
                    bottom: 20,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(tr(SboxAppVariant.copyright),
                          style: TextStyle(
                              color: SboxColors.slate400,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                              letterSpacing: 0.5),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildFooterLink('TÌM HIỂU THÊM'),
                            const SizedBox(width: 16),
                            _buildFooterLink('LIÊN HỆ'),
                            const SizedBox(width: 16),
                            _buildFooterLink('HỖ TRỢ'),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : Column(
                children: [
                  Expanded(child: scrollContent),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildFooterLink('TÌM HIỂU THÊM'),
                            const SizedBox(width: 16),
                            _buildFooterLink('LIÊN HỆ'),
                            const SizedBox(width: 16),
                            _buildFooterLink('HỖ TRỢ'),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(tr(SboxAppVariant.copyright),
                          style: TextStyle(
                              color: SboxColors.slate400,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                              letterSpacing: 0.5),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  // ===== Reusable widgets matching login screen =====

  Widget _buildLogo({bool isDesktop = false}) {
    if (_isPos) {
      return SboxBrandLockup(
        expandText: false,
        showSlogan: false,
        logoSize: SboxAppVariant.standalonePos ? 56 : isDesktop ? 88 : 68,
        titleSize: SboxAppVariant.standalonePos ? 26 : 18,
        titleColor: SboxColors.brand600,
        alignment: MainAxisAlignment.center,
      );
    }
    return SboxBrandLockup(
      expandText: true,
      showSlogan: true,
      logoSize: 44,
      titleSize: isDesktop ? 22 : 18,
      sloganSize: 11,
      alignment:
          isDesktop ? MainAxisAlignment.start : MainAxisAlignment.center,
    );
  }

  _PublicServicePackage? get _selectedPackage {
    final id = _selectedServicePackageId;
    if (id == null) return null;
    for (final package in _servicePackages) {
      if (package.id == id) return package;
    }
    return null;
  }

  Widget _buildSelectedPackageInfo() {
    final package = _selectedPackage;
    if (package == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        decoration: BoxDecoration(
          color: _isPos ? SboxColors.successSoft : const Color(0xFFF4F8FF),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: _isPos ? (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFC8E6C9)) : const Color(0xFFD6E4FF)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    trLabel(package.name),
                    style: TextStyle(
                      color: _brand,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                    ),
                  ),
                ),
                Material(
                  color: Colors.white,
                  shape: CircleBorder(
                    side: BorderSide(color: _brand, width: 1.2),
                  ),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => _showPackageModulesDialog(package),
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(
                        Icons.help_outline_rounded,
                        size: 18,
                        color: _brand,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              tr(package.descriptionText),
              style: const TextStyle(
                color: SboxColors.slate600,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              tr(package.limitsLine),
              style: const TextStyle(
                color: Color(0xFF7A8790),
                fontSize: 12,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => _showPackageModulesDialog(package),
              style: TextButton.styleFrom(
                foregroundColor: _brand,
                padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 0),
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.checklist_rounded, size: 16),
              label: Text(
                tr('Xem chi tiết ${package.features.length} chức năng'),
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
            ),
            const SizedBox(height: 10),
            InkWell(
              onTap: _openLandingPricing,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.open_in_new_rounded,
                        size: 15, color: _brand),
                    SizedBox(width: 6),
                    Flexible(
                      child: Text(tr('Xem bảng giá các gói dịch vụ trên trang chủ'),
                        style: TextStyle(
                          color: _brand,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.underline,
                          decorationColor: _brand,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showPackageModulesDialog(_PublicServicePackage package) {
    final groups = <String, List<String>>{};
    for (final feature in package.features) {
      groups.putIfAbsent(feature.category, () => []).add(feature.name);
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Row(
          children: [
            Expanded(
              child: Text(tr('Chức năng gói ${package.name}'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.of(ctx).pop(),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: groups.isEmpty
              ? Text(tr(_isPos
                  ? 'Gói này bao gồm các chức năng cơ bản của SBOX POS.'
                  : 'Gói này bao gồm các chức năng cơ bản của SBOX HRM.'),
                  style: const TextStyle(fontSize: 14, height: 1.5),
                )
              : SizedBox(
                  height: 420,
                  child: ListView(
                    children: [
                      Text(
                        tr('${package.features.length} chức năng'),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF7A8790),
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final entry in groups.entries) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 6),
                          child: Text(
                            tr(entry.key),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: _brand,
                            ),
                          ),
                        ),
                        for (final name in entry.value)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.check_circle_rounded,
                                    size: 16, color: SboxColors.success),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    trLabel(name),
                                    style: const TextStyle(
                                      fontSize: 14,
                                      height: 1.35,
                                      color: Color(0xFF2B3437),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _openLandingPricing();
            },
            child: Text(tr('Xem bảng giá trang chủ')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr('Đóng')),
          ),
        ],
      ),
    );
  }

  void _openLandingPricing() {
    if (kIsWeb) {
      web_home.redirectToStaticHome(section: 'pricing');
      return;
    }
    final base = ApiService.baseUrl.replaceFirst(RegExp(r'/api$'), '');
    final uri = Uri.parse('$base/?section=pricing');
    launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Widget _buildIndustryPicker() {
    IconData icon(PosSellProfile p) => switch (p) {
          PosSellProfile.retail => Icons.storefront_outlined,
          PosSellProfile.salon => Icons.content_cut_outlined,
          PosSellProfile.roomHourly => Icons.mic_external_on_outlined,
          PosSellProfile.restaurant => Icons.restaurant_outlined,
          PosSellProfile.gym => Icons.fitness_center_outlined,
          PosSellProfile.hotel => Icons.hotel_outlined,
        };
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final p in PosSellProfile.values)
          ChoiceChip(
            selected: _selectedSellProfile == p,
            avatar: Icon(
              icon(p),
              size: 16,
              color: _selectedSellProfile == p
                  ? _brand
                  : SboxColors.slate600,
            ),
            label: Text(
              tr(p.label),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: _selectedSellProfile == p
                    ? _brand
                    : const Color(0xFF1A1A1A),
              ),
            ),
            selectedColor:
                _isPos ? SboxColors.successSoft : const Color(0xFFE8F1FF),
            side: BorderSide(
              color: _selectedSellProfile == p
                  ? _brand
                  : const Color(0xFFD9E0E3),
            ),
            onSelected: (_) => setState(() => _selectedSellProfile = p),
          ),
      ],
    );
  }

  static Widget _buildLabel(String text) {
    return Text(
      tr(text),
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: SboxColors.slate600,
        letterSpacing: 1.2,
      ),
    );
  }

  Widget _buildFooterLink(String text) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Text(
        tr(text),
        style: TextStyle(
          color: SboxColors.slate400,
          fontSize: 10,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildBanner(String message, {required bool isError}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isError ? SboxColors.dangerSoft : SboxColors.successSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isError ? const Color(0xFFFECACA) : (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFBBF7D0)),
        ),
      ),
      child: Row(
        children: [
          Icon(
            isError
                ? Icons.error_outline_rounded
                : Icons.check_circle_outline_rounded,
            color: isError ? SboxColors.danger : SboxColors.success,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              tr(message),
              style: TextStyle(
                color:
                    isError ? SboxColors.danger : SboxColors.success,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType? keyboardType,
    bool obscure = false,
    Widget? suffixIcon,
    List<TextInputFormatter>? inputFormatters,
    int? maxLength,
    ValueChanged<String>? onChanged,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscure,
      onChanged: onChanged,
      inputFormatters: inputFormatters,
      maxLength: maxLength,
      buildCounter: maxLength == null
          ? null
          : (_, {required currentLength, required isFocused, maxLength}) =>
              null,
      style: const TextStyle(color: Color(0xFF2B3437), fontSize: 16),
      validator: validator,
      decoration: InputDecoration(
        hintText: tr(hint),
        hintStyle: const TextStyle(color: Color(0xFFABB3B7), fontSize: 14),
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

class _PackageFeature {
  const _PackageFeature({required this.name, required this.category});

  final String name;
  final String category;
}

class _PublicServicePackage {
  const _PublicServicePackage({
    required this.id,
    required this.name,
    required this.description,
    required this.defaultDurationDays,
    required this.maxUsers,
    required this.maxDevices,
    required this.maxAccessDevices,
    required this.maxBranches,
    required this.allowWeb,
    required this.allowMobile,
    required this.allowedModules,
    required this.features,
    this.monthlyPrice,
    this.yearlyPrice,
    this.trialDays = 0,
    this.productLine = 'both',
    this.badge,
  });

  final double? monthlyPrice;
  final double? yearlyPrice;
  final int trialDays;
  final String productLine;
  final String? badge;

  static String _vnd(double v) {
    final s = v.round().toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write('.');
      b.write(s[i]);
    }
    return '$bđ';
  }

  String get priceText {
    if (monthlyPrice == null && yearlyPrice == null) return 'Giá: liên hệ';
    if (monthlyPrice == null) return '${_vnd(yearlyPrice!)}/năm';
    return '${_vnd(monthlyPrice!)}/tháng${yearlyPrice != null ? ' · ${_vnd(yearlyPrice!)}/năm' : ''}';
  }

  final String id;
  final String name;
  final String description;
  final int defaultDurationDays;
  final int maxUsers;
  final int maxDevices;
  final int maxAccessDevices;
  final int maxBranches;
  final bool allowWeb;
  final bool allowMobile;
  final List<String> allowedModules;
  final List<_PackageFeature> features;

  String get displayLabel => '$name - ${monthlyPrice != null ? priceText : '$defaultDurationDays ngày'}';

  String get moduleSummary {
    if (features.isEmpty) return 'Chức năng cơ bản';
    return '${features.length} chức năng';
  }

  String _cap(int n, String unit) =>
      n > 0 ? '$n $unit' : 'không giới hạn $unit';

  String get limitsLine {
    final parts = [
      _cap(maxUsers, 'tài khoản'),
      _cap(maxDevices, 'máy chấm công'),
      _cap(maxAccessDevices, 'thiết bị truy cập'),
      _cap(maxBranches, 'chi nhánh'),
    ];
    if (!allowWeb) parts.add('không dùng web');
    if (!allowMobile) parts.add('không dùng mobile/POS');
    final trial = trialDays > 0 ? trialDays : defaultDurationDays;
    return '$priceText · Dùng thử $trial ngày · ${parts.join(' · ')}';
  }

  String get descriptionText {
    final desc = description.trim();
    if (desc.isNotEmpty) return desc;
    return SboxAppVariant.posBranding
        ? 'Gói dùng thử $name phù hợp để trải nghiệm SBOX POS trước khi nâng cấp.'
        : 'Gói dùng thử $name phù hợp để trải nghiệm SBOX HRM trước khi nâng cấp.';
  }

  String get summary {
    final desc = description.trim();
    final modules = 'Chức năng: $moduleSummary';
    if (desc.isEmpty) {
      return '$limitsLine. $modules';
    }
    return '$desc. $limitsLine. $modules';
  }

  factory _PublicServicePackage.fromMap(Map<String, dynamic> map) {
    final rawModules = map['allowedModules'];
    final modules = rawModules is List
        ? rawModules.map((e) => e.toString()).toList()
        : <String>[];
    bool asBool(dynamic v, {bool fallback = true}) {
      if (v == null) return fallback;
      if (v is bool) return v;
      return v.toString().toLowerCase() != 'false';
    }

    final features = <_PackageFeature>[];
    final rawFeatures = map['modules'];
    if (rawFeatures is List) {
      for (final item in rawFeatures) {
        if (item is! Map) continue;
        final row = Map<String, dynamic>.from(item);
        final label = (row['displayName'] ?? row['name'] ?? '').toString().trim();
        if (label.isEmpty) continue;
        final category = (row['category'] ?? 'Khác').toString().trim();
        features.add(_PackageFeature(
          name: label,
          category: category.isEmpty ? 'Khác' : category,
        ));
      }
    }
    if (features.isEmpty) {
      for (final code in modules) {
        final label = PermissionNavigation.label(code);
        if (label == code) continue;
        features.add(_PackageFeature(name: label, category: 'Chức năng'));
      }
    }

    return _PublicServicePackage(
      id: map['id']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      description: map['description']?.toString() ?? '',
      defaultDurationDays: _toInt(map['defaultDurationDays']),
      maxUsers: _toInt(map['maxUsers']),
      maxDevices: _toInt(map['maxDevices']),
      maxAccessDevices: _toInt(map['maxAccessDevices']),
      maxBranches: _toInt(map['maxBranches']),
      allowWeb: asBool(map['allowWeb']),
      allowMobile: asBool(map['allowMobile']),
      allowedModules: modules,
      features: features,
      monthlyPrice: (map['monthlyPrice'] as num?)?.toDouble(),
      yearlyPrice: (map['yearlyPrice'] as num?)?.toDouble(),
      trialDays: _toInt(map['trialDays']),
      productLine: map['productLine']?.toString() ?? 'both',
      badge: map['badge']?.toString(),
    );
  }

  static int _toInt(dynamic value) {
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}
