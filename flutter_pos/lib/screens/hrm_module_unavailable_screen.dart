import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/hrm_page_chrome.dart';
import '../widgets/pos/pos_theme.dart';
import 'package:sbox_pos/l10n/app_tr.dart';
import '../theme/sbox_tokens.dart';

/// Chức năng không có màn trong app này: nói rõ làm ở đâu.
class HrmModuleUnavailableScreen extends StatelessWidget {
  /// Module HRM chưa có trong app POS độc lập — hướng người dùng sang SBOX HRM.
  const HrmModuleUnavailableScreen({
    super.key,
    required this.title,
    this.description,
  })  : icon = Icons.groups_outlined,
        path = null,
        hrm = true;

  /// Thiết lập của cửa hàng làm trên web: [path] = đường đi tới đúng mục ở đó.
  const HrmModuleUnavailableScreen.web({
    super.key,
    required this.title,
    required this.icon,
    required String this.path,
    this.hrm = false,
  }) : description = null;

  final String title;
  final String? description;
  final IconData icon;
  final String? path;

  /// Thuộc SBOX HRM (nhân sự, lương); false = SBOX POS.
  final bool hrm;

  String get _site => hrm ? 'sboxhrm.com' : 'sboxpos.com';

  String get _text => path == null
      ? tr(description ??
          'Chức năng HRM dùng chung được cấu hình trên ứng dụng SBOX HRM. App POS tập trung bán hàng, kho và thiết lập cửa hàng.')
      : tr(hrm
          ? 'Mục này không có trên máy bán hàng. Dùng máy tính hoặc điện thoại mở sboxhrm.com, đăng nhập cùng tài khoản rồi vào:'
          : 'Mục này không có trên máy bán hàng này. Dùng máy tính hoặc điện thoại mở sboxpos.com (hoặc app SBOX POS), đăng nhập cùng tài khoản rồi vào:');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PosTheme.background,
      // Nằm trong Thiết lập SBOX thì trang đó đã có thanh tiêu đề.
      appBar: HrmPageChrome.isHubBody(context)
          ? null
          : AppBar(
              title: Text(tr(title)),
              backgroundColor: SboxColors.appBarBg(Colors.white),
              foregroundColor: SboxColors.appBarFg(PosTheme.textPrimary),
              elevation: 0,
            ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: PosTheme.kiotBlueLight,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Icon(icon, size: 36, color: PosTheme.kiotBlue),
                ),
                const SizedBox(height: 16),
                Text(
                  tr(title),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: PosTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _text,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.4,
                    color: PosTheme.textSecondary,
                  ),
                ),
                if (path != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    path!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: PosTheme.textPrimary),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () async {
                    final uri = Uri.parse('https://$_site');
                    if (await canLaunchUrl(uri)) {
                      await launchUrl(uri, mode: LaunchMode.externalApplication);
                    }
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: PosTheme.kiotBlue,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(hrm ? tr('Mở SBOX HRM') : tr('Mở sboxpos.com')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
