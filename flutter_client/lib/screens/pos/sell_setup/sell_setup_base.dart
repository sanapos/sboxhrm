import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/app_tr.dart';
import '../../../models/pos_sell_industry.dart';
import '../../../providers/permission_provider.dart';
import '../../../services/api_service.dart';
import '../../../utils/pos_sell_settings_helper.dart';
import '../../../utils/settings_hub_catalog.dart';
import '../../../widgets/hrm_page_chrome.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/sbox/sbox_ui.dart';
import '../../../widgets/settings/settings_page.dart';
import '../../settings_hub_screen.dart';
import '../../../utils/pos_resource_words.dart';

/// Nền chung của các trang tách từ «Ngành hàng & cách bán» cũ (Màn hình bán hàng, Bàn phòng & tính giờ, Ca thu
/// ngân…): tải thiết lập bán hàng của cửa hàng, gạt là lưu ngay, lưu lỗi thì tải lại bản trên máy chủ.
/// Khóa lưu và quyền giữ nguyên như trang cũ — máy khác đang mở trang nào cũng không đè lên nhau
/// ([PosSellSettingsHelper.save] chỉ ghi trường vừa đổi).
mixin SellSetupMixin<T extends StatefulWidget> on State<T> {
  final sellHelper = PosSellSettingsHelper(ApiService());
  PosStoreSellSettingsDto? sell;
  bool sellLoading = true;
  bool sellSaving = false;
  String? sellError;

  /// Có quyền sửa một trong các mã này là sửa được (máy chủ kiểm theo từng nhóm thiết lập).
  List<String> get editModules => const ['SettingsHub'];

  bool canEditAny(List<String> modules) {
    try {
      final perm = Provider.of<PermissionProvider>(context, listen: false);
      return modules.any((m) => m == 'SettingsHub' ? perm.canEditPosSetup() : perm.canEdit(m));
    } catch (_) {
      return true; // dựng rời trong bài thử / ảnh hướng dẫn
    }
  }

  bool get canEditSell => canEditAny(editModules);

  /// Công tắc bấm được: có quyền và không đang lưu dở.
  bool get sellReady => canEditSell && !sellSaving;

  @override
  void initState() {
    super.initState();
    loadSell();
  }

  /// Gọi sau mỗi lần tải xong (trang con nạp thêm dữ liệu / điền ô nhập).
  void onSellLoaded(PosStoreSellSettingsDto s) {}

  Future<void> loadSell() async {
    setState(() {
      sellLoading = true;
      sellError = null;
    });
    final r = await sellHelper.load();
    if (!mounted) return;
    setState(() {
      sell = r.settings;
      sellError = r.error;
      sellLoading = false;
      if (r.settings != null) onSellLoaded(r.settings!);
    });
  }

  /// Số phiên bàn / phòng đang mở — còn phiên thì không cho tắt bàn / đổi ngành.
  Future<int> openResourceSessions() async {
    final res = await ApiService().getPosOpenResourceSessions();
    return res['data'] is List ? (res['data'] as List).length : 0;
  }

  Future<void> patchAndSave(PosStoreSellSettingsDto Function(PosStoreSellSettingsDto) patch) async {
    final s = sell;
    if (s == null || sellSaving) return;
    final next = patch(s);
    if (s.enableResources && !next.enableResources) {
      final open = await openResourceSessions();
      if (!mounted) return;
      if (open > 0) {
        NotificationOverlayManager().showError(
          title: 'Còn phiên đang mở',
          message: s.sellProfile.resourceNoun.isEmpty
              ? tr('Còn $open phiên đang mở. Đóng trước khi tắt tài nguyên phục vụ.')
              : posResourceText('Còn $open bàn đang mở. Đóng trước khi tắt tài nguyên phục vụ.', s.sellProfile.resourceNoun),
        );
        setState(() {});
        return;
      }
    }
    await saveSell(next);
  }

  /// Lưu [next]; true = máy chủ đã nhận. Lỗi thì báo nguyên câu của máy chủ rồi tải lại bản đang có trên đó.
  Future<bool> saveSell(PosStoreSellSettingsDto next, {bool applyDefaults = false}) async {
    if (sellSaving) return false;
    setState(() {
      sell = next;
      sellSaving = true;
    });
    final r = await sellHelper.save(next, applyDefaults: applyDefaults);
    if (!mounted) return false;
    setState(() {
      sellSaving = false;
      if (r.settings != null) sell = r.settings;
    });
    if (r.settings != null) return true;
    NotificationOverlayManager().showError(
      title: r.status == 403 ? 'Không có quyền' : 'Không lưu được thiết lập',
      // Máy chủ nói rõ nhóm thiết lập bị chặn («…không có quyền sửa thuế…») — hiện nguyên câu đó.
      message: (r.error ?? '').trim().isNotEmpty
          ? r.error!
          : r.status == 403
              ? 'Tài khoản không có quyền sửa bán hàng / hàng hóa.'
              : 'Kiểm tra kết nối rồi thử lại.',
    );
    await loadSell();
    return false;
  }

  /// Khung trang: trong Thiết lập SBOX chỉ vẽ thân, mở riêng thì có thanh tiêu đề + nút quay lại.
  /// [children] chỉ dựng khi đã tải xong thiết lập.
  Widget sellPage({
    required String title,
    required String subtitle,
    required IconData icon,
    required List<Widget> Function(PosStoreSellSettingsDto s) children,
    bool autoSave = true,
    bool dirty = false,
    VoidCallback? onSave,
    VoidCallback? onDiscard,
  }) {
    final s = sell;
    return sellPageShell(
      context,
      title: title,
      page: SettingsPage(
        title: title,
        subtitle: subtitle,
        icon: icon,
        loading: sellLoading,
        error: s == null ? (sellError ?? 'Không tải được thiết lập') : null,
        onRetry: loadSell,
        saving: sellSaving,
        autoSave: autoSave,
        dirty: dirty,
        onSave: onSave,
        onDiscard: onDiscard,
        children: [
          if (s != null) ...[
            if (!canEditSell) const SellSetupReadOnlyNote(),
            ...children(s),
          ],
        ],
      ),
    );
  }
}

/// Bọc trang thiết lập: nằm trong Thiết lập SBOX thì trả thân trần, ngoài ra có thanh tiêu đề riêng.
Widget sellPageShell(BuildContext context, {required String title, required Widget page}) {
  if (HrmPageChrome.isHubBody(context)) return page;
  return Scaffold(
    appBar: AppBar(title: Text(tr(title))),
    body: SafeArea(top: false, child: page),
  );
}

class SellSetupReadOnlyNote extends StatelessWidget {
  const SellSetupReadOnlyNote({super.key});

  @override
  Widget build(BuildContext context) => const SettingsNote(
        'Bạn chỉ có quyền xem. Liên hệ chủ cửa hàng / quản lý để thay đổi.',
        icon: Icons.lock_outline_rounded,
        tone: SboxTone.neutral,
      );
}

/// Dòng dẫn sang một mục khác của Thiết lập SBOX. Người dùng không thấy mục đó (quyền / gói) thì không hiện.
class SettingsItemLink extends StatelessWidget {
  const SettingsItemLink({super.key, required this.code, this.anchor, this.label, this.help, this.divider = true, this.linkAnchor});

  /// Mã mục đích ([SettingsHubItemDef.code]) và dòng cần tới trong trang đó.
  final String code;
  final String? anchor;

  /// Bỏ trống = tên mục.
  final String? label;
  final String? help;
  final bool divider;

  /// Mã neo của chính dòng dẫn này (ô tìm kiếm mở tới).
  final String? linkAnchor;

  @override
  Widget build(BuildContext context) {
    final item = SettingsHubCatalog.byCode(code);
    if (item == null || !SettingsHubScreen.canOpen(context, code)) return const SizedBox.shrink();
    return SettingsLinkTile(
      icon: item.icon,
      label: label ?? item.label,
      help: help ?? item.desc,
      divider: divider,
      anchor: linkAnchor,
      onTap: () => SettingsHubScreen.open(context, code, anchor: anchor),
    );
  }
}
