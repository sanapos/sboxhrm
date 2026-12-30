import 'package:flutter/material.dart';
import '../widgets/delete_account_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import '../utils/app_error_utils.dart';
import '../utils/notification_open_screens.dart';
import '../utils/responsive_helper.dart';
import '../widgets/mobile_bottom_nav_config_sheet.dart';
import '../widgets/hrm_page_chrome.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/app_localizations.dart';
import '../l10n/app_locale.dart';
import '../app/app_shells.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../config/sbox_app_variant.dart';
import '../utils/navigation_notifier.dart';
import '../utils/settings_hub_catalog.dart';
import '../utils/store_role_helper.dart';
import 'package:intl/intl.dart';
import '../services/api_service.dart';
import '../services/biometric_login_service.dart';
import '../services/zalo_bot_api.dart';
import '../widgets/zalo_link_sheet.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/server_url_dialog.dart';
import '../widgets/settings/settings_anchor.dart';
import 'app_info_screen.dart';
import 'settings_hub_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/permission_role_options.dart';
/// «Cài đặt» — trang cá nhân dùng chung HRM và POS: hồ sơ, mật khẩu, giao diện, ngôn ngữ,
/// thanh công cụ dưới, phiên bản, trợ giúp, đăng xuất, xóa tài khoản.
/// Cấu hình cửa hàng nằm ở «Thiết lập SBOX» — người có quyền thấy thẻ dẫn sang đó ngay đầu trang.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.showAppBar = false});

  /// Mở bằng Navigator.push (POS Thêm, menu màn bán) — tự vẽ thanh tiêu đề + nút quay lại.
  final bool showAppBar;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _serverUrl = ApiService.baseUrl;
  String _appVersionLabel = '…';

  /// Zalo bot của cửa hàng (/api/zalo-bot/me) — dòng «Liên kết Zalo» chỉ hiện khi cửa hàng đã bật bot.
  Map<String, dynamic>? _zalo;

  /// Gói dịch vụ của cửa hàng (/api/store/license-status) — chủ cửa hàng xem còn bao nhiêu ngày.
  Map<String, dynamic>? _license;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
    _loadAppVersion();
    _loadZalo();
    _loadLicense();
  }

  /// App Nhân Viên: «Gói dịch vụ» là việc của chủ / quản lý — nhân viên không cần (và hay hỏi nhầm «sắp hết hạn»).
  bool get _showLicense =>
      !SboxAppVariant.staffApp || StoreRoleHelper.isBossRole(context.read<AuthProvider>().user?.role);

  Future<void> _loadLicense() async {
    if (!_showLicense) return;
    final r = await ApiService().getStoreLicenseStatus();
    if (!mounted || r['isSuccess'] != true || r['data'] is! Map) return;
    setState(() => _license = Map<String, dynamic>.from(r['data'] as Map));
  }

  Future<void> _loadZalo() async {
    if (SboxAppVariant.standalonePos) return;
    final r = await ZaloBotApi().getMyLink();
    if (!mounted || r['isSuccess'] != true || r['data'] is! Map) return;
    setState(() => _zalo = Map<String, dynamic>.from(r['data'] as Map));
  }

  Future<void> _openZaloLink() async {
    final z = _zalo;
    if (z == null) return;
    final next = await ZaloLinkSheet.show(context, z);
    if (!mounted) return;
    if (next != null) setState(() => _zalo = next);
    await _loadZalo();
  }

  Future<void> _loadPreferences() async {
    await SharedPreferences.getInstance();
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() {
        _appVersionLabel = '${info.version} (${info.buildNumber})';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _appVersionLabel = '—');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: HrmPageChrome.background,
      appBar: widget.showAppBar ? AppBar(title: Text(tr('Cài đặt'))) : null,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Điện thoại: thanh trên đã ghi «Cài đặt» — bỏ tiêu đề to lặp lại.
            if (!widget.showAppBar && !Responsive.isMobile(context)) Text(
              tr('Cài đặt'),
              style: const TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              tr('Tài khoản của bạn và cách ứng dụng hiển thị trên máy này.'),
              style: TextStyle(color: SboxColors.slate500),
            ),
            if (_canOpenStoreSettings(context)) ...[
              const SizedBox(height: 16),
              Card(
                clipBehavior: Clip.antiAlias,
                child: _buildSettingTile(
                  context,
                  icon: Icons.tune_rounded,
                  title: 'Thiết lập SBOX',
                  subtitle: 'Cấu hình cửa hàng: bán hàng, thanh toán, máy in, người dùng',
                  onTap: () => _openStoreSettings(context),
                ),
              ),
            ],
            const SizedBox(height: 24),

            // Account section
            _buildSection(
              context,
              title: l.account,
              icon: Icons.person,
              children: [
                SettingsAnchor('meProfile', child: _buildProfileCard(context)),
                const Divider(height: 1),
                _buildSettingTile(
                  context,
                  icon: Icons.lock_outline,
                  title: 'Đổi mật khẩu',
                  anchor: 'mePassword',
                  subtitle: 'Cập nhật mật khẩu đăng nhập của bạn',
                  onTap: () => _showChangePasswordDialog(context),
                ),
                if (_zalo != null && (_zalo!['available'] == true || _zalo!['linked'] == true))
                  _buildSettingTile(
                    context,
                    icon: Icons.forum_outlined,
                    title: 'Liên kết Zalo',
                    subtitle: _zalo!['linked'] == true
                        ? 'Đang nhận thông báo qua Zalo'
                        : 'Nhận thông báo lương, chấm công qua Zalo',
                    onTap: _openZaloLink,
                  ),
                if (AppShells.quickLoginTiles case final tiles?) SettingsAnchor('meQuickLogin', child: tiles()),
              ],
            ),
            const SizedBox(height: 24),

            // App settings
            _buildSection(
              context,
              title: l.application,
              icon: Icons.settings,
              children: [
                if (ThemeProvider.darkModeAvailable)
                _buildSettingTile(
                  context,
                  icon: Icons.dark_mode,
                  title: l.darkMode,
                  subtitle: Consumer<ThemeProvider>(
                    builder: (context, tp, _) => Text(
                      tr(tp.isDarkMode ? l.turnedOn : l.turnedOff),
                      style: TextStyle(color: SboxColors.slate400, fontSize: 14),
                    ),
                  ),
                  trailing: Consumer<ThemeProvider>(
                    builder: (context, themeProvider, child) {
                      return Switch(
                        value: themeProvider.isDarkMode,
                        onChanged: (value) {
                          themeProvider.toggleTheme();
                        },
                      );
                    },
                  ),
                ),
                Consumer<ThemeProvider>(
                  builder: (context, themeProvider, _) {
                    return _buildSettingTile(
                      context,
                      icon: Icons.language,
                      title: l.language,
                      anchor: 'meLanguage',
                      subtitle: Text(
                        tr(themeProvider.languageLabel),
                        style: TextStyle(color: SboxColors.slate400, fontSize: 14),
                      ),
                      onTap: () => _showLanguageDialog(context),
                    );
                  },
                ),
                // Nhận tin gì, giờ yên lặng là của từng người: để ở trang cá nhân. BOSS / Nhân Viên không có
                // «Thiết lập SBOX» nên trước đây chỉ vào được từ dấu ⋮ của màn chuông. Bán hàng (POS, KDS) có ở Thiết lập.
                if (!SboxAppVariant.standalonePos)
                  _buildSettingTile(
                    context,
                    icon: Icons.notifications_outlined,
                    title: tr('Thông báo'),
                    subtitle: tr('Giờ yên lặng, nhóm nhận'),
                    onTap: () => openNotificationSettings(context),
                  ),
                // App BOSS / Nhân Viên / KDS có thanh dưới cố định: tùy chọn này không có tác dụng.
                if (Responsive.isMobile(context) && !SboxAppVariant.companionApp)
                  _buildSettingTile(
                    context,
                    icon: Icons.tune_rounded,
                    title: 'Thanh công cụ dưới',
                    anchor: 'meBottomBar',
                    subtitle:
                        '5 vị trí cố định — đổi thứ tự và chức năng hiển thị',
                    onTap: () => MobileBottomNavConfigSheet.show(context),
                  ),
                // Máy chủ kết nối là thiết lập của máy này; app POS phát hành cố định máy chủ,
                // app BOSS / Nhân Viên / KDS đổi ở màn đăng nhập (có mã bảo mật).
                if (!SboxAppVariant.standalonePos && !SboxAppVariant.companionApp)
                  _buildSettingTile(
                    context,
                    icon: Icons.dns,
                    title: l.serverConfig,
                    subtitle: _serverUrl,
                    onTap: () => _showServerDialog(context),
                  ),
              ],
            ),
            const SizedBox(height: 24),

            // About
            _buildSection(
              context,
              title: l.information,
              icon: Icons.info,
              children: [
                if (_license != null && _showLicense) _buildLicenseTile(context),
                _buildSettingTile(
                  context,
                  icon: Icons.app_shortcut,
                  title: l.version,
                  anchor: 'meVersion',
                  subtitle: _appVersionLabel,
                ),
                _buildSettingTile(
                  context,
                  icon: Icons.description,
                  title: l.termsOfUse,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const AppInfoScreen(type: 'terms'),
                  )),
                ),
                _buildSettingTile(
                  context,
                  icon: Icons.privacy_tip,
                  title: l.privacyPolicy,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const AppInfoScreen(type: 'privacy'),
                  )),
                ),
                _buildSettingTile(
                  context,
                  icon: Icons.help,
                  title: l.help,
                  anchor: 'meHelp',
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const AppInfoScreen(type: 'help'),
                  )),
                ),
                _buildSettingTile(
                  context,
                  icon: Icons.bug_report_outlined,
                  title: 'Báo lỗi & Góp ý',
                  anchor: 'meFeedback',
                  subtitle: 'Gửi phản hồi cho nhà phát triển',
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const AppInfoScreen(type: 'bugreport'),
                  )),
                ),
              ],
            ),
            const SizedBox(height: 24),

            // Logout
            SettingsAnchor(
              'meLogout',
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _showLogoutDialog(context),
                  icon: const Icon(Icons.logout, color: Colors.red),
                  label: Text(
                    tr(l.logout),
                    style: const TextStyle(color: Colors.red),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.red),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: SettingsAnchor(
                'meDelete',
                child: TextButton.icon(
                  onPressed: () => showDeleteAccountDialog(context),
                  icon: const Icon(Icons.person_remove_outlined, size: 18, color: Colors.red),
                  label: Text(tr('Xóa tài khoản'), style: const TextStyle(color: Colors.red)),
                ),
              ),
            ),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  /// Khách hay vào «Cài đặt» để tìm máy in, thuế, ca… App BOSS / Nhân Viên / KDS có lối vào riêng.
  bool _canOpenStoreSettings(BuildContext context) =>
      !SboxAppVariant.companionApp &&
      SettingsHubScreen.visibleItems(context, SettingsHubCatalog.itemsForCurrentApp).isNotEmpty;

  void _openStoreSettings(BuildContext context) {
    // Đang trong khung chính thì chuyển menu; mở riêng (POS, menu màn bán) thì mở đè để quay lại được.
    if (!widget.showAppBar && NavigationNotifier.mainLayoutReady.value) {
      NavigationNotifier.goToModule('SettingsHub');
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsHubScreen()));
  }

  Widget _buildSection(
    BuildContext context, {
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 20, color: Theme.of(context).primaryColor),
            const SizedBox(width: 8),
            Text(
              tr(title),
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Card(
          child: Column(children: children),
        ),
      ],
    );
  }

  Widget _buildProfileCard(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context);
    final user = authProvider.user;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          CircleAvatar(
            radius: 32,
            backgroundColor:
                Theme.of(context).primaryColor.withValues(alpha: 0.2),
            child: Text(
              tr((user?.fullName ?? 'U')[0].toUpperCase()),
              style: TextStyle(
                color: Theme.of(context).primaryColor,
                fontWeight: FontWeight.bold,
                fontSize: 24,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trName(user?.fullName ?? 'User'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  tr(user?.email ?? ''),
                  style: TextStyle(color: SboxColors.slate400),
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color:
                        Theme.of(context).primaryColor.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    // Tên vai trò tiếng Việt («Admin» → «Quản trị viên») như màn Phân quyền.
                    trRole(PermissionRoleOptions.displayNameOf(user?.role ?? 'Employee')),
                    style: TextStyle(
                      color: Theme.of(context).primaryColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.edit),
            onPressed: () => _showEditProfileDialog(context),
          ),
        ],
      ),
    );
  }

  /// «Gói dịch vụ — còn N ngày». Chỉ báo số ngày, KHÔNG mời mua hay mời gia hạn: bản bán trên
  /// App Store bị cấm điều đó (điều 3.1.1), xem `SboxAppVariant.stripIosPosUpsell`.
  Widget _buildLicenseTile(BuildContext context) {
    final lic = _license!;
    final days = lic['daysLeft'] is num ? (lic['daysLeft'] as num).toInt() : null;
    final expired = lic['isExpired'] == true;
    final trial = lic['isTrial'] == true;
    final pkg = (lic['packageName'] ?? '').toString().trim();
    final raw = (lic['effectiveExpiryDate'] ?? lic['expiryDate'] ?? '').toString();
    final until = DateTime.tryParse(raw)?.toLocal();
    final untilText =
        until == null ? '' : DateFormat('dd/MM/yyyy').format(until);

    final String remain;
    if (expired) {
      remain = tr('Đã hết hạn');
    } else if (days == null) {
      remain = tr('Không giới hạn');
    } else if (days == 0) {
      remain = tr('Hết hạn hôm nay');
    } else {
      remain = '${tr('Còn')} $days ${tr('ngày')}';
    }

    // Đỏ khi đã hết hoặc còn ≤ 7 ngày, vàng khi còn ≤ 30 ngày.
    final Color? tone = expired || (days != null && days <= 7)
        ? SboxColors.dangerText
        : (days != null && days <= 30 ? SboxColors.warningText : null);

    return _buildSettingTile(
      context,
      icon: Icons.verified_user_outlined,
      title: 'Gói dịch vụ',
      anchor: 'meLicense',
      subtitle: Row(
        children: [
          Flexible(
            child: Text(
              [
                if (pkg.isNotEmpty) pkg,
                if (trial) tr('dùng thử'),
                if (untilText.isNotEmpty) '${tr('đến')} $untilText',
              ].join(' · '),
              style: TextStyle(color: SboxColors.slate400, fontSize: 13),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      trailing: Text(
        remain,
        style: TextStyle(
          color: tone ?? SboxColors.slate400,
          fontWeight: tone == null ? FontWeight.w500 : FontWeight.w700,
          fontSize: 13,
        ),
      ),
    );
  }

  Widget _buildSettingTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    dynamic subtitle,
    Widget? trailing,
    VoidCallback? onTap,
    String? anchor,
  }) {
    Widget? subtitleWidget;
    if (subtitle is Widget) {
      subtitleWidget = subtitle;
    } else if (subtitle is String) {
      subtitleWidget = Text(tr(subtitle));
    }

    final tile = ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: SboxColors.isBoss ? SboxColors.iconBox : Theme.of(context).primaryColor.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(
          icon,
          color: SboxColors.isBoss ? SboxColors.iconOnBox : Theme.of(context).primaryColor,
          size: 20,
        ),
      ),
      title: Text(tr(title)),
      subtitle: subtitleWidget,
      trailing:
          trailing ?? (onTap != null ? const Icon(Icons.chevron_right) : null),
      onTap: onTap,
    );
    return anchor == null ? tile : SettingsAnchor(anchor, child: tile);
  }

  void _showLanguageDialog(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context, listen: false);
    final currentLang = themeProvider.locale.languageCode;
    final l = AppLocalizations.of(context);

    showDialog(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        title: Text(tr(l.selectLanguage)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in AppLocale.languages.entries)
              ListTile(
                leading: Text(_languageFlags[e.key] ?? ''),
                // Native names on purpose: a user who picked the wrong language
                // must still recognise their own.
                title: Text(e.value),
                trailing: currentLang == e.key
                    ? const Icon(Icons.check, color: SboxColors.okSwatch)
                    : null,
                onTap: () {
                  themeProvider.setLocale(Locale(e.key));
                  Navigator.pop(context);
                },
              ),
          ],
        ),
      ),
    );
  }

  static const Map<String, String> _languageFlags = {
    'vi': '🇻🇳',
    'en': '🇺🇸',
    'ko': '🇰🇷',
    'ja': '🇯🇵',
    'zh': '🇨🇳',
  };

  Future<void> _showServerDialog(BuildContext context) async {
    await showServerUrlDialog(context);
    if (!mounted) return;
    setState(() => _serverUrl = ApiService.baseUrl);
  }

  void _showEditProfileDialog(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final user = authProvider.user;
    final l = AppLocalizations.of(context);

    final parts = (user?.fullName ?? '').trim().split(RegExp(r'\s+'));
    final lastNameCtl = TextEditingController(
        text: parts.isNotEmpty ? parts.first : '');
    final firstNameCtl = TextEditingController(
        text: parts.length > 1 ? parts.sublist(1).join(' ') : '');
    final phoneCtl = TextEditingController();
    // Giá trị lúc mở — hồ sơ tải về muộn chỉ điền ô người dùng chưa sửa.
    final initialLast = lastNameCtl.text;
    final initialFirst = firstNameCtl.text;
    var profileRequested = false;
    // Chưa tải xong hồ sơ thì chưa cho Lưu: ô SĐT còn trống, lưu lúc đó xóa mất SĐT.
    var profileLoaded = false;
    String? profileError;
    var saving = false;

    void loadProfile(BuildContext ctx, StateSetter setDlg) {
      ApiService().getOwnProfile().then((res) {
        if (!ctx.mounted) return;
        if (res['isSuccess'] == true && res['data'] is Map) {
          final d = Map<String, dynamic>.from(res['data'] as Map);
          if (lastNameCtl.text == initialLast) {
            lastNameCtl.text =
                (d['lastName'] ?? d['LastName'] ?? lastNameCtl.text).toString();
          }
          if (firstNameCtl.text == initialFirst) {
            firstNameCtl.text =
                (d['firstName'] ?? d['FirstName'] ?? firstNameCtl.text).toString();
          }
          if (phoneCtl.text.isEmpty) {
            phoneCtl.text = (d['phoneNumber'] ?? d['PhoneNumber'] ?? '').toString();
          }
          setDlg(() {
            profileLoaded = true;
            profileError = null;
          });
        } else {
          setDlg(() => profileError =
              (res['message'] ?? 'Không tải được thông tin tài khoản').toString());
        }
      });
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          if (!profileRequested) {
            profileRequested = true;
            loadProfile(ctx, setDlg);
          }
          return ScrollableAlertDialog(
            title: Text(tr('Thông tin tài khoản')),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: lastNameCtl,
                    decoration: InputDecoration(
                      labelText: tr('Họ'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: firstNameCtl,
                    decoration: InputDecoration(
                      labelText: tr('Tên'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: tr('Số điện thoại'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildInfoRow('Email', user?.email ?? 'N/A'),
                  _buildInfoRow('Vai trò', user?.role == null ? '—' : trRole(PermissionRoleOptions.displayNameOf(user!.role))),
                  if (!profileLoaded)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: profileError == null
                          ? Row(children: [
                              const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2)),
                              const SizedBox(width: 8),
                              Expanded(child: Text(tr('Đang tải thông tin tài khoản…'))),
                            ])
                          : Row(children: [
                              Icon(Icons.error_outline, size: 18, color: SboxColors.danger),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: Text(tr(profileError!),
                                      style: TextStyle(color: SboxColors.danger))),
                              TextButton(
                                onPressed: () {
                                  setDlg(() => profileError = null);
                                  loadProfile(ctx, setDlg);
                                },
                                child: Text(tr('Thử lại')),
                              ),
                            ]),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr(l.cancel)),
              ),
              TextButton(
                onPressed: saving
                    ? null
                    : () {
                        Navigator.pop(ctx);
                        _showChangePasswordDialog(context);
                      },
                child: Text(tr('Đổi mật khẩu')),
              ),
              FilledButton(
                onPressed: saving || !profileLoaded
                    ? null
                    : () async {
                        final first = firstNameCtl.text.trim();
                        final last = lastNameCtl.text.trim();
                        if (first.isEmpty && last.isEmpty) {
                          appNotification.showWarning(
                            title: 'Chưa nhập họ tên',
                            message: tr('Nhập họ hoặc tên'),
                          );
                          return;
                        }
                        setDlg(() => saving = true);
                        final res = await ApiService().updateOwnProfile(
                          firstName: first,
                          lastName: last,
                          phoneNumber: phoneCtl.text.trim(),
                        );
                        if (!ctx.mounted) return;
                        setDlg(() => saving = false);
                        if (res['isSuccess'] == true) {
                          final full =
                              '$last $first'.trim();
                          authProvider.applyLocalProfile(fullName: full);
                          if (ctx.mounted) Navigator.pop(ctx);
                          appNotification.showSuccess(
                            title: 'Đã lưu',
                            message: tr('Đã cập nhật thông tin tài khoản'),
                          );
                        } else {
                          appNotification.showError(
                            title: 'Không lưu được thông tin tài khoản',
                            message: (res['message'] ?? 'Kiểm tra kết nối rồi thử lại.')
                                .toString(),
                          );
                        }
                      },
                child: saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(tr('Lưu')),
              ),
            ],
          );
        },
      ),
    ).whenComplete(() {
      lastNameCtl.dispose();
      firstNameCtl.dispose();
      phoneCtl.dispose();
    });
  }

  void _showChangePasswordDialog(BuildContext context) {
    final l = AppLocalizations.of(context);
    final currentController = TextEditingController();
    final newController = TextEditingController();
    final confirmController = TextEditingController();
    var showCurrent = false;
    var showNew = false;
    var showConfirm = false;
    var isSaving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> submit() async {
            // Mật khẩu hiện tại giữ nguyên ký tự (mật khẩu có thể có khoảng trắng đầu / cuối).
            final current = currentController.text;
            final newPassword = newController.text;
            final confirm = confirmController.text;

            if (current.isEmpty) {
              appNotification.showWarning(
                title: 'Chưa nhập mật khẩu hiện tại',
                message: 'Nhập mật khẩu đang dùng để xác nhận.',
              );
              return;
            }
            if (newPassword.length < 6) {
              appNotification.showWarning(
                title: 'Mật khẩu quá ngắn',
                message: tr('Mật khẩu mới phải có ít nhất 6 ký tự'),
              );
              return;
            }
            if (newPassword == current) {
              appNotification.showWarning(
                title: 'Mật khẩu mới trùng mật khẩu cũ',
                message: 'Đặt mật khẩu khác mật khẩu đang dùng.',
              );
              return;
            }
            if (newPassword != confirm) {
              appNotification.showWarning(
                title: 'Hai mật khẩu không khớp',
                message: 'Nhập lại mật khẩu mới ở cả hai ô.',
              );
              return;
            }

            setDialogState(() => isSaving = true);
            try {
              final response = await ApiService().updateOwnPassword(
                currentPassword: current,
                newPassword: newPassword,
              );
              if (!ctx.mounted) return;
              if (response['isSuccess'] == true) {
                final bio = BiometricLoginService.instance;
                final me = await bio.lastLoginIdentity();
                await bio.updatePasswordIfEnabled(
                    storeCode: me.storeCode,
                    email: me.email,
                    password: newPassword);
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                appNotification.showSuccess(
                  title: 'Thành công',
                  message: tr('Đã đổi mật khẩu thành công'),
                );
              } else {
                appNotification.showError(
                  title: 'Không đổi được mật khẩu',
                  message:
                      response['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
                );
              }
            } catch (e) {
              if (ctx.mounted) {
                appNotification.showError(
                  title: 'Không đổi được mật khẩu',
                  message: AppErrorUtils.userMessage(e),
                );
              }
            } finally {
              if (ctx.mounted) {
                setDialogState(() => isSaving = false);
              }
            }
          }

          InputDecoration fieldDecoration({
            required String hint,
            required bool visible,
            required VoidCallback toggle,
          }) {
            return InputDecoration(
              hintText: tr(hint),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              suffixIcon: IconButton(
                icon: Icon(
                  visible ? Icons.visibility_off : Icons.visibility,
                  size: 20,
                ),
                onPressed: toggle,
              ),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            );
          }

          return ScrollableAlertDialog(
            title: Text(tr('Đổi mật khẩu')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('Nhập mật khẩu hiện tại và mật khẩu mới để cập nhật tài khoản của bạn.'),
                  style: TextStyle(color: SboxColors.slate500, fontSize: 13),
                ),
                const SizedBox(height: 16),
                Text(tr('Mật khẩu hiện tại'),
                    style: TextStyle(fontSize: 13, color: SboxColors.slate500)),
                const SizedBox(height: 6),
                TextField(
                  controller: currentController,
                  obscureText: !showCurrent,
                  enabled: !isSaving,
                  decoration: fieldDecoration(
                    hint: 'Nhập mật khẩu hiện tại',
                    visible: showCurrent,
                    toggle: () =>
                        setDialogState(() => showCurrent = !showCurrent),
                  ),
                ),
                const SizedBox(height: 12),
                Text(tr('Mật khẩu mới'),
                    style: TextStyle(fontSize: 13, color: SboxColors.slate500)),
                const SizedBox(height: 6),
                TextField(
                  controller: newController,
                  obscureText: !showNew,
                  enabled: !isSaving,
                  decoration: fieldDecoration(
                    hint: 'Tối thiểu 6 ký tự',
                    visible: showNew,
                    toggle: () => setDialogState(() => showNew = !showNew),
                  ),
                ),
                const SizedBox(height: 12),
                Text(tr('Xác nhận mật khẩu mới'),
                    style: TextStyle(fontSize: 13, color: SboxColors.slate500)),
                const SizedBox(height: 6),
                TextField(
                  controller: confirmController,
                  obscureText: !showConfirm,
                  enabled: !isSaving,
                  decoration: fieldDecoration(
                    hint: 'Nhập lại mật khẩu mới',
                    visible: showConfirm,
                    toggle: () =>
                        setDialogState(() => showConfirm = !showConfirm),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx),
                child: Text(tr(l.cancel)),
              ),
              FilledButton.icon(
                onPressed: isSaving ? null : submit,
                icon: isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.lock_reset, size: 18),
                label: Text(tr(isSaving ? 'Đang lưu...' : 'Lưu')),
              ),
            ],
          );
        },
      ),
    ).whenComplete(() {
      currentController.dispose();
      newController.dispose();
      confirmController.dispose();
    });
  }

  Widget _buildInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
              width: 80,
              child: Text(tr(label),
                  style:
                      const TextStyle(color: SboxColors.slate500, fontSize: 13))),
          Expanded(
              child: Text(tr(value),
                  style: const TextStyle(
                      fontWeight: FontWeight.w500, fontSize: 13))),
        ],
      ),
    );
  }

  void _showLogoutDialog(BuildContext context) {
    final l = AppLocalizations.of(context);
    showDialog(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        title: Text(tr(l.logout)),
        content: Text(tr(l.logoutConfirm)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr(l.cancel)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              Provider.of<AuthProvider>(context, listen: false).logout();
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr(l.logout)),
          ),
        ],
      ),
    );
  }
}
