import 'dart:async';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../models/customer_display_models.dart';
import '../../models/pos_sell_industry.dart';
import '../../providers/auth_provider.dart';
import '../../services/api_service.dart';
import '../../services/customer_display_sync.dart';
import '../../utils/customer_display_media.dart';
import '../../utils/customer_display_promos.dart';
import '../../utils/image_compress.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_display_products_field.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/settings/settings_anchor.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Thiết lập màn hình phụ: ảnh trình chiếu · video · tùy chọn.
class PosCustomerDisplaySettingsScreen extends StatefulWidget {
  const PosCustomerDisplaySettingsScreen({
    super.key,
    this.embeddedInSettings = false,
  });

  /// Khi mở trong Settings hub đã có AppBar — không vẽ AppBar thứ hai.
  final bool embeddedInSettings;

  @override
  State<PosCustomerDisplaySettingsScreen> createState() =>
      _PosCustomerDisplaySettingsScreenState();
}

class _PosCustomerDisplaySettingsScreenState
    extends State<PosCustomerDisplaySettingsScreen> {
  final _api = ApiService();
  late final PosSellSettingsHelper _helper = PosSellSettingsHelper(_api);
  PosStoreSellSettingsDto? _settings;
  bool _loading = true;
  bool _saving = false;
  bool _uploading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  CustomerDisplayConfig get _cfg =>
      CustomerDisplayConfig.fromExtraJson(_settings?.extraJson);

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await _helper.load();
    if (!mounted) return;
    var settings = r.settings;
    // Đảm bảo có viewerCode để copy link máy khác.
    if (settings != null) {
      final cfg = CustomerDisplayConfig.fromExtraJson(settings.extraJson);
      final raw = settings.extraJson ?? '';
      if (!raw.contains('viewerCode') || cfg.viewerCode.length < 4) {
        final patched = settings.copyWith(
          extraJson: cfg.mergeIntoExtraJson(settings.extraJson),
        );
        final saved = await _helper.save(patched);
        if (saved.settings != null) settings = saved.settings;
      }
    }
    await _sync.ensureLocalLoaded();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _error = r.error;
      _loading = false;
    });
    if (settings != null) {
      CustomerDisplaySync.instance.applyConfig(
        CustomerDisplayConfig.fromExtraJson(settings.extraJson),
      );
    }
  }

  final _sync = CustomerDisplaySync.instance;
  bool _uploadingLogo = false;

  static String _localTargetLabel(CustomerDisplayLocalTarget t) {
    switch (t) {
      case CustomerDisplayLocalTarget.store:
        return 'Theo thiết lập cửa hàng';
      case CustomerDisplayLocalTarget.local:
        return 'Màn phụ gắn trên máy';
      case CustomerDisplayLocalTarget.window:
        return 'Chỉ mở bằng link trên TV / máy khác';
      case CustomerDisplayLocalTarget.off:
        return 'Không dùng màn khách';
    }
  }

  Future<void> _copyLink(String link) async {
    if (link.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: link));
    NotificationOverlayManager().showSuccess(
      title: tr('Đã sao chép link'),
      message: tr('Dán trên máy/TV khác → mở trình duyệt (không cần đăng nhập)'),
    );
  }

  Widget _linkTile(String title, String link, String hint) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.link, color: PosTheme.kiotBlue),
        title: Text(tr(title)),
        subtitle: Text(
          link.isEmpty ? tr('Bật màn phụ để tạo mã') : '$link\n${tr(hint)}',
          style: TextStyle(fontSize: 11, color: SboxColors.slate600),
        ),
        trailing: IconButton(
          tooltip: tr('Copy link'),
          onPressed: link.isEmpty ? null : () => _copyLink(link),
          icon: const Icon(Icons.copy, size: 20),
        ),
      );

  Future<void> _pickLogo() async {
    if (_uploadingLogo || !_cfg.enabled) return;
    final result = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    final files = result?.files ?? const <PlatformFile>[];
    final f = files.isEmpty ? null : files.first;
    final bytes = f?.bytes;
    if (f == null || bytes == null || bytes.isEmpty || !mounted) return;
    setState(() => _uploadingLogo = true);
    final res = await _api.uploadCustomerDisplayMedia(
      Uint8List.fromList(bytes).toList(),
      f.name.isNotEmpty ? f.name : 'logo_${DateTime.now().millisecondsSinceEpoch}.png',
    );
    if (!mounted) return;
    setState(() => _uploadingLogo = false);
    final data = res['data'];
    final path = res['isSuccess'] == true && data is Map ? (data['filePath'] ?? data['fileUrl'] ?? '').toString() : '';
    if (path.isEmpty) {
      NotificationOverlayManager().showError(
        title: tr('Logo cửa hàng'),
        message: res['message']?.toString() ?? tr('Không tải được ảnh lên máy chủ'),
      );
      return;
    }
    await _patchCd((c) => c.copyWith(logoUrl: path));
  }

  /// Trả true khi đã lưu lên máy chủ.
  Future<bool> _patchCd(
    CustomerDisplayConfig Function(CustomerDisplayConfig) fn,
  ) async {
    // Ảnh vừa tải xong mà thiết lập khác đang lưu → chờ, không bỏ mất ảnh.
    while (_saving && mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final s = _settings;
    if (s == null || !mounted) return false;
    final prev = CustomerDisplayConfig.fromExtraJson(s.extraJson);
    final next = fn(prev);
    final patched =
        s.copyWith(extraJson: next.mergeIntoExtraJson(s.extraJson));
    // Máy chủ giữ tối đa 4.000 ký tự thiết lập cho cả cửa hàng.
    final size = patched.extraJson?.length ?? 0;
    if (size > 4000 && size > (s.extraJson?.length ?? 0)) {
      NotificationOverlayManager().showError(
        title: tr('Không lưu được'),
        message: tr('Thiết lập đã đầy. Hãy bớt sản phẩm, ảnh hoặc video trình chiếu rồi thử lại'),
      );
      return false;
    }
    setState(() {
      _settings = patched;
      _saving = true;
    });
    final r = await _helper.save(patched);
    if (!mounted) return false;
    setState(() => _saving = false);
    if (r.settings != null) {
      setState(() => _settings = r.settings);
      CustomerDisplaySync.instance.applyConfig(
        CustomerDisplayConfig.fromExtraJson(r.settings!.extraJson),
      );
      unawaited(_refreshDisplay(
        productsChanged:
            next.useProductImages != prev.useProductImages || !listEquals(next.productIds, prev.productIds),
      ));
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được thiết lập',
        message: r.error ?? 'Kiểm tra kết nối rồi thử lại.',
      );
      await _load();
      return false;
    }
    return true;
  }

  /// Đưa thiết lập vừa lưu lên màn khách ngay.
  Future<void> _refreshDisplay({required bool productsChanged}) async {
    String resolve(String u) => resolveCustomerDisplayMediaUrl(_api, u);
    if (!productsChanged) return _sync.refreshMedia(resolve);
    final cfg = _sync.config;
    try {
      final items = await loadCustomerDisplayProductPromos(
        _api,
        cfg,
        storeId: Provider.of<AuthProvider>(context, listen: false).user?.storeId,
      );
      // Trong lúc tải đã đổi tiếp danh sách → lần đổi sau tự đẩy.
      if (!listEquals(cfg.productIds, _sync.config.productIds)) return;
      await _sync.refreshMedia(resolve, productItems: items);
    } catch (_) {
      await _sync.refreshMedia(resolve);
    }
  }

  Future<void> _pickAndUploadImages() async {
    if (_uploading || !_cfg.enabled) return;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: true,
      withData: true,
    );
    if (result == null || result.files.isEmpty || !mounted) return;

    setState(() => _uploading = true);
    final added = <String>[];
    String? lastErr;
    for (final f in result.files) {
      final bytes = f.bytes;
      if (bytes == null || bytes.isEmpty) continue;
      final name = (f.name.isNotEmpty)
          ? f.name
          : 'promo_${DateTime.now().millisecondsSinceEpoch}.jpg';
      // Màn khách tối đa 1080p: thu cạnh dài về 1920 trước khi gửi (ảnh chụp điện thoại 5–10 MB).
      final img = await prepareImageForUploadFast(Uint8List.fromList(bytes), maxEdge: 1920, jpegQuality: 88);
      final res = await _api.uploadCustomerDisplayMedia(
        img.bytes,
        identical(img.bytes, bytes) || img.bytes.length == bytes.length ? name : jpegFileName(name),
      );
      if (res['isSuccess'] == true && res['data'] is Map) {
        final data = res['data'] as Map;
        final path = (data['filePath'] ?? data['fileUrl'] ?? '').toString();
        if (path.isNotEmpty) added.add(path);
      } else {
        lastErr = res['message']?.toString();
      }
    }
    if (!mounted) return;

    if (added.isEmpty) {
      setState(() => _uploading = false);
      NotificationOverlayManager().showError(
        title: 'Không tải được ảnh lên',
        message: lastErr ?? tr('Kiểm tra kết nối rồi thử lại.'),
      );
      return;
    }
    final saved = await _patchCd(
      (c) => c.copyWith(promoImageUrls: [...c.promoImageUrls, ...added]),
    );
    if (mounted) setState(() => _uploading = false);
    if (!saved) return;
    NotificationOverlayManager().showSuccess(
      title: 'Đã thêm ảnh',
      message: added.length < result.files.length
          ? tr('${added.length}/${result.files.length} ảnh trình chiếu, ảnh còn lại không tải được')
          : tr('${added.length} ảnh trình chiếu'),
    );
  }

  Future<void> _removeVideoAt(int index) async {
    final list = [..._cfg.promoVideoUrls];
    if (index < 0 || index >= list.length) return;
    list.removeAt(index);
    await _patchCd((c) => c.copyWith(promoVideoUrls: list));
  }

  Future<void> _editImageUrls() async {
    final ctrl = TextEditingController(text: _cfg.promoImageUrls.join('\n'));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('URL / đường dẫn ảnh trình chiếu')),
        content: SizedBox(
          width: 440,
          child: TextField(
            controller: ctrl,
            minLines: 3,
            maxLines: 8,
            decoration: InputDecoration(
              hintText: tr(
                  'stores/.../customer-display/a.jpg\nhttps://...\nmỗi dòng một ảnh'),
              border: const OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final urls = ctrl.text
        .split(RegExp(r'[\r\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    await _patchCd((c) => c.copyWith(promoImageUrls: urls));
  }

  Future<void> _editVideoUrls() async {
    final ctrl = TextEditingController(text: _cfg.promoVideoUrls.join('\n'));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(tr('Link video (Drive / CDN)')),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('Dán link Google Drive hoặc URL .mp4 trực tiếp. '
                    'Không upload video lên server SBOX. Không dùng YouTube.'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate600),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                minLines: 3,
                maxLines: 6,
                decoration: InputDecoration(
                  hintText: tr(
                      'https://drive.google.com/file/d/xxxxx/view\n'
                      'https://cdn.../clip.mp4'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final urls = ctrl.text
        .split(RegExp(r'[\r\n]+'))
        .map((e) => CustomerDisplayConfig.normalizeExternalMediaUrl(e.trim()))
        .where((e) => e.isNotEmpty)
        .toList();
    await _patchCd((c) => c.copyWith(promoVideoUrls: urls));
  }

  Future<void> _removeImageAt(int index) async {
    final list = [..._cfg.promoImageUrls];
    if (index < 0 || index >= list.length) return;
    list.removeAt(index);
    await _patchCd((c) => c.copyWith(promoImageUrls: list));
  }

  @override
  Widget build(BuildContext context) {
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? Center(child: Text(tr(_error!)))
            : _buildBody();

    if (HrmPageChrome.hideOuterChrome(context)) {
      return ColoredBox(color: PosTheme.background, child: body);
    }

    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(tr('Màn hình phụ')),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: tr('Quay lại'),
          onPressed: () => Navigator.maybePop(context),
        ),
        actions: [
          if (_saving || _uploading)
            Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: PosTheme.kiotBlue),
                ),
              ),
            ),
        ],
      ),
      body: body,
    );
  }

  Widget _buildBody() {
    final cd = _cfg;
    final busy = _saving || _uploading;
    // Màn rộng (tablet ngang / desktop): giữ cột cài đặt ≤ 960px ở giữa — trước đây ô chọn kéo dài
    // cả màn, công tắc nằm tít mép phải cách nhãn ~1.700px.
    return LayoutBuilder(builder: (context, c) {
    final side = c.maxWidth > 992 ? (c.maxWidth - 960) / 2 : 16.0;
    return ListView(
      padding: EdgeInsets.fromLTRB(side, 16, side, 16),
      // Dựng sẵn cả trang: ô tìm của Thiết lập SBOX cuộn được tới dòng nằm dưới mép màn hình.
      cacheExtent: 4000,
      children: [
        Text(
          tr('Chờ khách: ảnh / video chiếu toàn màn · Có đơn: media | hóa đơn (màn dọc: media trên, hóa đơn dưới). '
              'Không có media → màn chào của cửa hàng.'),
          style: TextStyle(fontSize: 13, color: SboxColors.slate700),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: SboxColors.brand50,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: SboxColors.brand100),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Kích thước chuẩn trình chiếu'),
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 6),
              Text(
                tr('• Ảnh: ${CustomerDisplayMediaSpec.recommendedImage}\n'
                    '• Video: ${CustomerDisplayMediaSpec.recommendedVideo}\n'
                    '• ${CustomerDisplayMediaSpec.layoutNote}'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate800, height: 1.35),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SettingsAnchor(
          'Mở trên máy / TV khác',
          child: Text(
            tr('Mở trên máy / TV khác'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
          ),
        ),
        _linkTile(
          'Link của máy này',
          cd.enabled ? _sync.viewerBrowserLink : '',
          'Chỉ hiện hóa đơn của máy thu ngân này — mỗi quầy một link',
        ),
        _linkTile(
          'Link chung của cửa hàng',
          cd.enabled ? _sync.sharedBrowserLink : '',
          _sync.sharedLinkOwned
              ? 'Máy này đang giữ link chung'
              : 'Chỉ hiện đơn của MỘT máy: máy bán hàng đầu tiên (đổi sang máy khác khi máy đó ngừng bán 3 phút)',
        ),
        if (cd.enabled && !_sync.sharedLinkOwned)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () {
                      _sync.claimSharedLink();
                      NotificationOverlayManager().showSuccess(
                        title: tr('Link chung'),
                        message: tr('Lần bán hàng tới trên máy này sẽ hiện trên link chung'),
                      );
                    },
              icon: const Icon(Icons.push_pin_outlined, size: 18),
              label: Text(tr('Dùng link chung cho máy này')),
            ),
          ),
        Text(
          tr('Máy thu ngân phải đang mở bán hàng (để đẩy hóa đơn). '
              'Máy phụ chỉ cần mở link — không đăng nhập.'),
          style: TextStyle(fontSize: 11, color: SboxColors.slate600),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Bật màn hình phụ')),
          value: cd.enabled,
          onChanged:
              busy ? null : (v) => _patchCd((c) => c.copyWith(enabled: v)),
        ),
        SettingsAnchor(
          'Loại màn hình phụ',
          child: Text(
            tr('Loại màn hình phụ'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          tr(cd.target.hintVi),
          style: TextStyle(fontSize: 12, color: SboxColors.slate600),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<CustomerDisplayTarget>(
          isExpanded: true,
          value: cd.target,
          decoration: const InputDecoration(
            isDense: true,
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          ),
          items: [
            for (final t in CustomerDisplayTarget.values)
              DropdownMenuItem(
                value: t,
                child: Text(tr(t.labelVi), style: const TextStyle(fontSize: 13)),
              ),
          ],
          onChanged: busy || !cd.enabled
              ? null
              : (v) {
                  if (v == null) return;
                  _patchCd((c) => c.copyWith(target: v));
                },
        ),
        if (cd.target == CustomerDisplayTarget.t1Native)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              tr('Máy Android 6 (Sunmi T1, D1): màn khách dạng ảnh — chiếu ảnh khi chờ khách, không phát video. '
                  'Chọn «Màn phụ đầy đủ» nếu máy đủ mạnh và cần video.'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate700),
            ),
          ),
        const SizedBox(height: 12),
        Text(
          tr('Trên máy này'),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 4),
        Text(
          tr('Lưu riêng trên máy này. Cửa hàng có nhiều loại máy (máy có màn phụ, máy order cầm tay…) thì chọn từng máy'),
          style: TextStyle(fontSize: 12, color: SboxColors.slate600),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<CustomerDisplayLocalTarget>(
          isExpanded: true,
          value: _sync.localTarget,
          decoration: const InputDecoration(
            isDense: true,
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          ),
          items: [
            for (final t in CustomerDisplayLocalTarget.values)
              DropdownMenuItem(
                value: t,
                child: Text(tr(_localTargetLabel(t)), style: const TextStyle(fontSize: 13)),
              ),
          ],
          onChanged: busy
              ? null
              : (v) async {
                  if (v == null) return;
                  await _sync.setLocalTarget(v);
                  if (mounted) setState(() {});
                },
        ),
        SettingsAnchor(
          'Tự mở khi vào bán hàng',
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Tự mở khi vào bán hàng')),
            subtitle: Text(tr(cd.target == CustomerDisplayTarget.window
                ? 'Window: chỉ đẩy state — mở link trên máy/TV khác'
                : 'Máy có màn phụ gắn liền luôn tự mở. Bật để trình duyệt tự mở cửa sổ trên màn hình thứ 2')),
            value: cd.autoOpenOnPos,
            onChanged: busy || !cd.enabled
                ? null
                : (v) => _patchCd((c) => c.copyWith(autoOpenOnPos: v)),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Chiếu thêm ảnh sản phẩm khi chờ')),
          subtitle: Text(tr(cd.target == CustomerDisplayTarget.t1Native
              ? 'Màn phụ gọn: lấy ảnh trình chiếu / sản phẩm đầu tiên làm màn chào'
              : 'Lấy ảnh từ danh mục hàng hóa')),
          value: cd.useProductImages,
          onChanged: busy || !cd.enabled
              ? null
              : (v) => _patchCd((c) => c.copyWith(useProductImages: v)),
        ),
        if (cd.useProductImages)
          PosDisplayProductsField(
            ids: cd.productIds,
            enabled: !(busy || !cd.enabled),
            onChanged: (ids) => _patchCd((c) => c.copyWith(productIds: ids)),
          ),
        SettingsAnchor(
          'Thời gian đổi ảnh / video',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Thời gian đổi ảnh / video')),
            trailing: DropdownButton<int>(
              value: const {3, 5, 8, 10, 15, 20, 30}.contains(cd.idleSeconds)
                  ? cd.idleSeconds
                  : 8,
              items: [
                for (final s in [3, 5, 8, 10, 15, 20, 30])
                  DropdownMenuItem(value: s, child: Text(tr('$s giây'))),
              ],
              onChanged: busy || !cd.enabled
                  ? null
                  : (v) {
                      if (v == null) return;
                      _patchCd((c) => c.copyWith(idleSeconds: v));
                    },
            ),
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Logo cửa hàng')),
          subtitle: Text(
            tr('Màn chào, đầu hóa đơn, lời cảm ơn. Chưa có logo → chữ cái đầu tên cửa hàng'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (cd.logoUrl.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ClipOval(
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: CachedNetworkImage(
                      imageUrl: _api.getPublicFileUrl(cd.logoUrl),
                      fit: BoxFit.contain,
                      errorWidget: (_, __, ___) => const Icon(Icons.broken_image, size: 18),
                    ),
                  ),
                ),
              ),
            IconButton(
              tooltip: tr(cd.logoUrl.isEmpty ? 'Tải logo' : 'Đổi'),
              onPressed: busy || !cd.enabled || _uploadingLogo ? null : _pickLogo,
              icon: _uploadingLogo
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.upload_file, size: 20),
            ),
            if (cd.logoUrl.isNotEmpty)
              IconButton(
                tooltip: tr('Xóa'),
                onPressed: busy || !cd.enabled ? null : () => _patchCd((c) => c.copyWith(logoUrl: '')),
                icon: const Icon(Icons.delete_outline, size: 20),
              ),
          ]),
        ),
        SettingsAnchor(
          'Giữ màn «Thanh toán thành công»',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Giữ màn «Thanh toán thành công»')),
            subtitle: Text(
              tr('Sau khi thu tiền: báo thành công rồi lời cảm ơn, hết thời gian thì về màn chờ'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate600),
            ),
            trailing: DropdownButton<int>(
              value: const {3, 5, 8, 10, 15, 20}.contains(cd.paidHoldSeconds) ? cd.paidHoldSeconds : 8,
              items: [
                for (final s in [3, 5, 8, 10, 15, 20])
                  DropdownMenuItem(value: s, child: Text(tr('$s giây'))),
              ],
              onChanged: busy || !cd.enabled
                  ? null
                  : (v) {
                      if (v == null) return;
                      _patchCd((c) => c.copyWith(paidHoldSeconds: v));
                    },
            ),
          ),
        ),
        SettingsAnchor(
          'Bật tiếng video',
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Bật tiếng video')),
            subtitle: Text(tr(cd.target == CustomerDisplayTarget.t1Native
                ? 'Không áp dụng cho màn phụ gọn (máy Android 6 không phát video)'
                : 'Mặc định tắt. Trên trình duyệt / TV: nếu bị chặn tự phát có tiếng, màn phụ hiện nút «Chạm để bật tiếng»')),
            value: cd.videoSound,
            onChanged: busy || !cd.enabled
                ? null
                : (v) => _patchCd((c) => c.copyWith(videoSound: v)),
          ),
        ),
        const Divider(height: 28),
        SettingsAnchor(
          'Ảnh trình chiếu',
          child: Text(tr('Ảnh trình chiếu'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        ),
        const SizedBox(height: 4),
        Text(
          tr(cd.target == CustomerDisplayTarget.t1Native
              ? 'Bắt buộc cho T1 khi chờ khách — upload ảnh hoặc dán URL.'
              : 'Đây là chỗ nhập ảnh chiếu trên màn phụ. Upload từ máy hoặc dán URL.'),
          style: TextStyle(fontSize: 12, color: SboxColors.slate600),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: busy || !cd.enabled ? null : _pickAndUploadImages,
              icon: _uploading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.upload_file, size: 18),
              label: Text(tr('Upload ảnh')),
            ),
            OutlinedButton.icon(
              onPressed: busy || !cd.enabled ? null : _editImageUrls,
              icon: const Icon(Icons.link, size: 18),
              label: Text(tr('Sửa danh sách URL')),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (cd.promoImageUrls.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: SboxColors.slate100,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: SboxColors.slate300),
            ),
            child: Text(
              tr('Chưa có ảnh trình chiếu — nhấn «Upload ảnh» hoặc dán URL.'),
              style: TextStyle(color: SboxColors.slate700, fontSize: 13),
            ),
          )
        else
          SizedBox(
            height: 108,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: cd.promoImageUrls.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final raw = cd.promoImageUrls[i];
                final url = _api.getPublicFileUrl(raw);
                return Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 140,
                        height: 108,
                        child: url.isEmpty
                            ? Container(
                                color: SboxColors.slate200,
                                child: const Icon(Icons.broken_image),
                              )
                            : CachedNetworkImage(
                                imageUrl: url,
                                fit: BoxFit.cover,
                                errorWidget: (_, __, ___) => Container(
                                  color: SboxColors.slate200,
                                  alignment: Alignment.center,
                                  child: Text(tr('Lỗi ảnh'),
                                      style: const TextStyle(fontSize: 11)),
                                ),
                              ),
                      ),
                    ),
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Material(
                        color: SboxColors.textSecondary,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: busy ? null : () => _removeImageAt(i),
                          child: const Padding(
                            padding: EdgeInsets.all(4),
                            child: Icon(Icons.close,
                                size: 16, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        const Divider(height: 28),
        SettingsAnchor(
          'Video trình chiếu',
          child: Text(tr('Video trình chiếu (Google Drive)'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        ),
        const SizedBox(height: 4),
        Text(
          tr(cd.target == CustomerDisplayTarget.t1Native
              ? 'T1 DSKernel chưa phát video — vẫn lưu được để dùng khi đổi sang '
                  'Android Flutter / Window. Không upload video lên server SBOX.'
              : 'Không upload video lên server SBOX (nặng máy chủ). '
                  'Upload lên Google Drive rồi dán link vào đây.'),
          style: TextStyle(fontSize: 12, color: SboxColors.slate600),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: SboxColors.slate50,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: SboxColors.slate300),
          ),
          child: Text(
            tr('Hướng dẫn Drive:\n'
                '1. Upload file .mp4 (khuyến nghị 1280×720 H.264) lên Google Drive\n'
                '2. Chuột phải → Chia sẻ → «Bất kỳ ai có đường liên kết»\n'
                '3. Copy link (dạng /file/d/…/view) → dán vào «Thêm link video»\n'
                '4. Phần mềm tự đổi sang link phát trực tiếp\n'
                'Lưu ý: Web có thể bị CORS Drive — ưu tiên TV/Android hoặc CDN .mp4'),
            style: TextStyle(
                fontSize: 12, color: SboxColors.slate800, height: 1.4),
          ),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: busy || !cd.enabled ? null : _editVideoUrls,
          icon: const Icon(Icons.link, size: 18),
          label: Text(tr('Thêm / sửa link video')),
        ),
        const SizedBox(height: 12),
        if (cd.promoVideoUrls.isEmpty)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: SboxColors.slate100,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: SboxColors.slate300),
            ),
            child: Text(
              tr('Chưa có video — dùng hướng dẫn Drive phía trên.'),
              style: TextStyle(color: SboxColors.slate700, fontSize: 13),
            ),
          )
        else
          Column(
            children: [
              for (var i = 0; i < cd.promoVideoUrls.length; i++)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.movie_outlined,
                      color: PosTheme.kiotBlue),
                  title: Text(
                    tr(cd.promoVideoUrls[i].split('/').last),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    tr(cd.promoVideoUrls[i]),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 11, color: SboxColors.slate600),
                  ),
                  trailing: IconButton(
                    tooltip: tr('Xóa'),
                    onPressed: busy ? null : () => _removeVideoAt(i),
                    icon: const Icon(Icons.delete_outline, size: 20),
                  ),
                ),
            ],
          ),
      ],
    );
    });
  }
}
