import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/pos_print_template.dart';
import '../../models/pos_print_template_v2.dart';
import '../../utils/pos_print_template_compiler.dart';
import '../../utils/pos_print_template_v2_codec.dart';
import '../../utils/pos_print_template_v2_presets.dart';
import '../../utils/pos_store_logo.dart';
import '../../utils/responsive_helper.dart';
import '../../widgets/pos/pos_print_template_preview.dart';
import '../../utils/pos_printer_transport.dart';
import 'pos_print_exact_preview.dart';
import 'pos_print_template_ai_sheet.dart';
import 'pos_print_template_tools.dart';
import '../../widgets/pos/pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Trình soạn mẫu in V2 — block-based, chỉnh cỡ chữ / đậm / căn + mã nguồn.
class PosPrintTemplateV2Editor extends StatefulWidget {
  const PosPrintTemplateV2Editor({
    super.key,
    required this.template,
    required this.onChanged,
    this.readOnly = false,
    this.compact,
    this.onLegacyHtml,
  });

  final PosPrintTemplateV2 template;
  final ValueChanged<PosPrintTemplateV2> onChanged;
  final bool readOnly;

  /// Mobile / màn hẹp: tab Khối · Chỉnh · Xem trước · Mã nguồn.
  final bool? compact;

  /// Khi người dùng áp dụng HTML thuần (legacy) thay vì JSON V2.
  final ValueChanged<String>? onLegacyHtml;

  @override
  State<PosPrintTemplateV2Editor> createState() => _PosPrintTemplateV2EditorState();
}

class _PosPrintTemplateV2EditorState extends State<PosPrintTemplateV2Editor>
    with SingleTickerProviderStateMixin {
  int _selectedIndex = 0;
  TabController? _mobileTabs;
  /// desktop: 0 = trực quan, 1 = mã nguồn
  int _desktopMode = 0;
  /// Lịch sử chỉnh sửa (hoàn tác / làm lại) — tối đa 60 bước.
  final List<PosPrintTemplateV2> _undo = [];
  final List<PosPrintTemplateV2> _redo = [];
  /// Thu phóng khung xem trước (1 = vừa khung).
  double _zoom = 1.0;
  /// Máy đang chạy là Sunmi cầm tay (V2s…): đầu in chỉ 58 mm — mẫu K80 bị dàn lại khi in.
  bool _handheld58 = false;
  /// Xem trước theo khổ máy này in (58 mm) thay vì khổ mẫu.
  bool _previewAsDevice = false;

  // Tab điện thoại: xem trước đứng đầu (thấy ngay kết quả), chạm dòng để sửa.
  static const _tabPreview = 0;
  /// Màn ngang thấp (C20 / T1, trình soạn trong Thiết lập): xem trước cố định bên trái, tab bên phải.
  bool _split = false;
  int get _tabEdit => _split ? 1 : 2;

  PosPrintTemplateV2 get _tpl => widget.template;

  bool _isCompact(BuildContext context) =>
      widget.compact ?? Responsive.isCompactViewport(context);

  @override
  void initState() {
    super.initState();
    _detectHandheld();
    // Logo cửa hàng cho khối «Logo cửa hàng» trong bản xem trước.
    PosStoreLogo.changes.addListener(_onStoreLogoChanged);
    unawaited(PosStoreLogo.ensureLoaded());
  }

  void _onStoreLogoChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _detectHandheld() async {
    final sunmi = await PosPrinterTransport.isSunmiDevice();
    if (!sunmi) return;
    final cutter = await PosPrinterTransport.sunmiHasAutoCutter();
    if (!mounted || cutter) return;
    setState(() {
      _handheld58 = true;
      _previewAsDevice = true;
    });
  }

  /// Khổ in thật để xem trước: mẫu K80 trên máy cầm tay in ra 58 mm.
  int? get _previewPaperMm =>
      _previewAsDevice && _handheld58 && _tpl.paperSize == PosPrintPaperSizes.k80 ? 58 : null;

  Future<void> _openAi() async {
    final r = await showPosPrintTemplateAiSheet(context, template: _tpl);
    if (r == null || !mounted) return;
    _update(r.template);
    setState(() => _selectedIndex = _selectedIndex.clamp(0, (r.template.blocks.length - 1).clamp(0, 999)));
    if (!_split) _mobileTabs?.animateTo(_tabPreview);
    final msg = [r.summary, ...r.warnings].join('\n');
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(tr('AI: $msg')),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(label: tr('Hoàn tác'), onPressed: _undoEdit),
      ));
  }

  /// Chạm dòng trên bản xem trước: điện thoại mở luôn bảng sửa khối đó.
  void _onPreviewTap(int i) {
    if (_split) {
      _selectBlock(i, openProperties: true);
      return;
    }
    _selectBlock(i);
    if (_isCompact(context)) _openExpandedPropertiesEditor();
  }

  Future<void> _confirmRestorePreset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Khôi phục mẫu gốc?')),
        content: Text(tr('Mọi khối đang soạn được thay bằng mẫu chuẩn của khổ này. Sai thì bấm Hoàn tác (Ctrl+Z).')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Khôi phục'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _update(PosPrintTemplateV2Presets.build(
      documentType: _tpl.documentType,
      paperSize: _tpl.paperSize,
      printerProfile: _tpl.printerProfile,
    ));
  }

  Widget _aiButton({bool compact = false}) => widget.readOnly
      ? const SizedBox.shrink()
      : FilledButton.tonalIcon(
          key: const ValueKey('print-tpl-ai'),
          onPressed: _openAi,
          icon: const Icon(Icons.auto_awesome, size: 18),
          label: Text(tr(compact ? 'AI' : 'AI sửa nhanh')),
          style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14, vertical: 8),
          ),
        );

  @override
  void didUpdateWidget(covariant PosPrintTemplateV2Editor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selectedIndex >= _tpl.blocks.length) {
      _selectedIndex = (_tpl.blocks.length - 1).clamp(0, 999);
    }
  }

  @override
  void dispose() {
    PosStoreLogo.changes.removeListener(_onStoreLogoChanged);
    _mobileTabs?.dispose();
    super.dispose();
  }

  void _update(PosPrintTemplateV2 t) {
    if (t.encode() == _tpl.encode()) return;
    _undo.add(_tpl);
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
    widget.onChanged(t);
  }

  void _undoEdit() {
    if (_undo.isEmpty || widget.readOnly) return;
    _redo.add(_tpl);
    final prev = _undo.removeLast();
    widget.onChanged(prev);
    setState(() => _selectedIndex = _selectedIndex.clamp(0, (prev.blocks.length - 1).clamp(0, 999)));
  }

  void _redoEdit() {
    if (_redo.isEmpty || widget.readOnly) return;
    _undo.add(_tpl);
    final next = _redo.removeLast();
    widget.onChanged(next);
    setState(() => _selectedIndex = _selectedIndex.clamp(0, (next.blocks.length - 1).clamp(0, 999)));
  }

  void _duplicateBlock(int i) {
    if (i < 0 || i >= _tpl.blocks.length) return;
    final blocks = List<PosPrintBlock>.from(_tpl.blocks)..insert(i + 1, _tpl.blocks[i]);
    _update(_tpl.copyWith(blocks: blocks));
    setState(() => _selectedIndex = i + 1);
  }

  /// Thanh công cụ định dạng cho khối đang chọn.
  Widget _formatToolbar(int i) {
    final blocks = _tpl.blocks;
    if (blocks.isEmpty) return const SizedBox.shrink();
    final idx = i.clamp(0, blocks.length - 1);
    return PosPrintFormatToolbar(
      block: blocks[idx],
      readOnly: widget.readOnly,
      onChanged: (b) => _updateBlock(idx, b),
      onUndo: _undo.isEmpty ? null : _undoEdit,
      onRedo: _redo.isEmpty ? null : _redoEdit,
      onMoveUp: idx > 0 ? () => _moveBlock(idx, -1) : null,
      onMoveDown: idx < blocks.length - 1 ? () => _moveBlock(idx, 1) : null,
      onDuplicate: () => _duplicateBlock(idx),
      onDelete: blocks.length > 1 ? () => _removeBlock(idx) : null,
    );
  }

  void _selectBlock(int i, {bool openProperties = false}) {
    setState(() => _selectedIndex = i.clamp(0, _tpl.blocks.length - 1));
    if (openProperties && _mobileTabs != null) {
      _mobileTabs!.animateTo(_tabEdit);
    }
  }

  void _updateBlock(int i, PosPrintBlock block) {
    var blocks = List<PosPrintBlock>.from(_tpl.blocks);
    blocks[i] = block;
    if (block.type == PosPrintBlockType.vietQr &&
        block.qrPlacement != PosPrintQrPlacement.custom) {
      blocks = _blocksWithQrPlacement(blocks, i, block.qrPlacement);
      i = blocks.indexWhere((b) => b.type == PosPrintBlockType.vietQr);
    }
    _update(_tpl.copyWith(blocks: blocks));
    setState(() => _selectedIndex = i.clamp(0, blocks.length - 1));
  }

  List<PosPrintBlock> _blocksWithQrPlacement(
    List<PosPrintBlock> blocks,
    int qrIndex,
    PosPrintQrPlacement placement,
  ) {
    if (placement == PosPrintQrPlacement.custom) return blocks;
    final qr = blocks.removeAt(qrIndex);
    final totalsIdx = blocks.indexWhere((b) => b.type == PosPrintBlockType.totals);
    if (totalsIdx < 0) {
      blocks.add(qr);
      return blocks;
    }
    if (placement == PosPrintQrPlacement.aboveTotals) {
      blocks.insert(totalsIdx, qr);
    } else {
      blocks.insert(totalsIdx + 1, qr);
    }
    return blocks;
  }

  /// Khối «Logo cửa hàng»: lấy logo ở Thiết lập SBOX › Thông tin cửa hàng, đặt đầu phiếu.
  void _addStoreLogoBlock() {
    const block = PosPrintBlock(
      type: PosPrintBlockType.image,
      storeLogo: true,
      imageWidthPct: 50,
      style: PosPrintTextStyle(align: PosPrintTextAlign.center),
    );
    _update(_tpl.copyWith(blocks: [block, ..._tpl.blocks]));
    setState(() => _selectedIndex = 0);
    _mobileTabs?.animateTo(_tabEdit);
    // Nạp logo thật cho bản xem trước (máy chưa từng in thì bộ đệm còn trống).
    unawaited(PosStoreLogo.ensureLoaded());
  }

  void _addBlock(PosPrintBlockType type, {List<String>? fields, bool qr = false}) {
    final block = switch (type) {
      PosPrintBlockType.text => PosPrintBlock(type: PosPrintBlockType.text, text: tr('Dòng mới')),
      PosPrintBlockType.field => PosPrintBlock(
        type: PosPrintBlockType.field,
        field: _tpl.documentType == PosPrintDocumentTypes.kitchenLabel ||
                PosPrintDocumentTypes.isProductLabel(_tpl.documentType)
            ? 'Ten_Hang_Hoa'
            : 'Ghi_Chu',
        style: const PosPrintTextStyle(bold: true, fontSize: 28),
      ),
      PosPrintBlockType.pair => const PosPrintBlock(
          type: PosPrintBlockType.pair,
          leftField: 'Ma_Don_Hang',
          rightField: 'Ngay',
        ),
      PosPrintBlockType.divider => const PosPrintBlock(type: PosPrintBlockType.divider),
      PosPrintBlockType.lineItems => PosPrintBlock(
          type: PosPrintBlockType.lineItems,
          fields: fields,
        ),
      PosPrintBlockType.lineItemsKitchen =>
        const PosPrintBlock(type: PosPrintBlockType.lineItemsKitchen),
      PosPrintBlockType.totals => PosPrintBlock(
          type: PosPrintBlockType.totals,
          fields: const [
            'Tong_Tien_Hang',
            'Chiet_Khau_Hoa_Don',
            'Tien_Thue',
            'Phu_Thu',
            'Phi_Giao_Hang',
            'Tong_Cong',
          ],
        ),
      PosPrintBlockType.spacer => const PosPrintBlock(type: PosPrintBlockType.spacer),
      PosPrintBlockType.vietQr => const PosPrintBlock(type: PosPrintBlockType.vietQr),
      PosPrintBlockType.barcode => qr
          // QR nội dung tự soạn: mặc định mã hàng + tên + thông số (sửa ở bảng thuộc tính).
          ? const PosPrintBlock(
              type: PosPrintBlockType.barcode,
              field: 'Ma_Vach',
              barcodeQr: true,
              codeContent: '{Ma_Hang} - {Ten_Hang_Hoa}\n{Thong_So}',
              barcodeHeight: 60,
              barcodeShowText: false,
            )
          : const PosPrintBlock(
              type: PosPrintBlockType.barcode,
              field: 'Ma_Vach',
              barcodeHeight: 60,
              barcodeShowText: true,
            ),
      PosPrintBlockType.image => const PosPrintBlock(
          type: PosPrintBlockType.image,
          style: PosPrintTextStyle(align: PosPrintTextAlign.center),
        ),
    };
    final nextIndex = _tpl.blocks.length;
    _update(_tpl.copyWith(blocks: [..._tpl.blocks, block]));
    setState(() => _selectedIndex = nextIndex);
    _mobileTabs?.animateTo(_tabEdit);
  }


  void _addProductNameBlock() {
    final isLabelDoc = _tpl.documentType == PosPrintDocumentTypes.kitchenLabel ||
        PosPrintDocumentTypes.isProductLabel(_tpl.documentType);
    if (isLabelDoc) {
      const block = PosPrintBlock(
        type: PosPrintBlockType.field,
        field: 'Ten_Hang_Hoa',
        style: PosPrintTextStyle(bold: true, fontSize: 28),
      );
      final nextIndex = _tpl.blocks.length;
      _update(_tpl.copyWith(blocks: [..._tpl.blocks, block]));
      setState(() => _selectedIndex = nextIndex);
      _mobileTabs?.animateTo(_tabEdit);
      return;
    }
    _addBlock(
      PosPrintBlockType.lineItems,
      fields: const ['Ten_Hang_Hoa'],
    );
  }




  void _removeBlock(int i) {
    if (_tpl.blocks.length <= 1) return;
    final blocks = List<PosPrintBlock>.from(_tpl.blocks)..removeAt(i);
    _update(_tpl.copyWith(blocks: blocks));
    setState(() => _selectedIndex = (i - 1).clamp(0, blocks.length - 1));
  }

  void _moveBlock(int i, int delta) {
    final j = i + delta;
    if (j < 0 || j >= _tpl.blocks.length) return;
    final blocks = List<PosPrintBlock>.from(_tpl.blocks);
    final tmp = blocks[i];
    blocks[i] = blocks[j];
    blocks[j] = tmp;
    _update(_tpl.copyWith(blocks: blocks));
    setState(() => _selectedIndex = j);
  }

  @override
  Widget build(BuildContext context) {
    final body = !_isCompact(context)
        ? _buildDesktopLayout(context)
        : LayoutBuilder(builder: (context, c) {
            final split = c.maxWidth >= 760;
            if (split != _split) {
              _split = split;
              // Số tab đổi (có / không tab xem trước): bỏ bộ điều khiển cũ sau khung này.
              final old = _mobileTabs;
              _mobileTabs = null;
              if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
            }
            if (!split) return _buildMobileShell(context);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: (c.maxWidth * 0.42).clamp(320.0, 460.0), child: _buildPreviewPanel(compact: true)),
                const VerticalDivider(width: 1),
                Expanded(child: _buildMobileShell(context, withPreview: false)),
              ],
            );
          });
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoEdit,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redoEdit,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): _redoEdit,
      },
      child: Focus(autofocus: true, child: body),
    );
  }

  Widget _buildMobileShell(BuildContext context, {bool withPreview = true}) {
    final tabs = _mobileTabs ??= TabController(length: withPreview ? 4 : 3, vsync: this);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.white,
          child: Row(
            children: [
              Expanded(
                child: TabBar(
                  controller: tabs,
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  labelColor: PosTheme.edgeBlue,
                  unselectedLabelColor: PosTheme.textSecondary,
                  indicatorColor: PosTheme.edgeBlue,
                  labelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  tabs: [
                    if (withPreview) Tab(text: tr('Xem trước')),
                    Tab(text: tr('Khối')),
                    Tab(text: tr('Chỉnh sửa')),
                    Tab(text: tr('Mã nguồn')),
                  ],
                ),
              ),
              Padding(padding: const EdgeInsets.only(right: 6), child: _aiButton(compact: true)),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: tabs,
            children: [
              if (withPreview) _buildPreviewPanel(compact: true),
              _buildMobileBlocksTab(context),
              _buildMobilePropertiesTab(context),
              _SourceCodePanel(
                template: _tpl,
                readOnly: widget.readOnly,
                onApplyV2: (v) => _update(v),
                onApplyLegacyHtml: widget.onLegacyHtml,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMobileBlocksTab(BuildContext context) {
    final blocks = _tpl.blocks;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _buildSettingsCard(fullWidth: true)),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Text(tr('Danh sách khối (${blocks.length})'),
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                const Spacer(),
                if (!widget.readOnly)
                  TextButton.icon(
                    onPressed: () => _showAddBlockSheet(context),
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(tr('Thêm')),
                  ),
              ],
            ),
          ),
        ),
        if (blocks.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text(tr('Chưa có khối nội dung'))),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            sliver: SliverList.separated(
              itemCount: blocks.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (_, i) => _mobileBlockTile(blocks, i),
            ),
          ),
      ],
    );
  }

  Widget _mobileBlockTile(List<PosPrintBlock> blocks, int i) {
    final b = blocks[i];
    final selected = i == _selectedIndex;
    return Material(
      color: selected ? PosTheme.edgeBlueLight : Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _selectBlock(i, openProperties: true),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? PosTheme.edgeBlue : PosTheme.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: selected ? PosTheme.edgeBlue : SboxColors.slate200,
                foregroundColor: selected ? Colors.white : PosTheme.textSecondary,
                child: Text(tr('${i + 1}'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr(_blockLabel(b)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: selected ? PosTheme.edgeBlue : PosTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      tr(_blockMeta(b)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              if (!widget.readOnly)
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert, size: 20),
                  onSelected: (a) {
                    if (a == 'del') _removeBlock(i);
                    if (a == 'up') _moveBlock(i, -1);
                    if (a == 'down') _moveBlock(i, 1);
                    if (a == 'edit') _selectBlock(i, openProperties: true);
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'edit', child: Text(tr('Chỉnh sửa'))),
                    PopupMenuItem(value: 'up', child: Text(tr('Lên'))),
                    PopupMenuItem(value: 'down', child: Text(tr('Xuống'))),
                    PopupMenuItem(value: 'del', child: Text(tr('Xóa'))),
                  ],
                )
              else
                Icon(Icons.chevron_right, color: PosTheme.textSecondary.withOpacity(0.6)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobilePropertiesTab(BuildContext context) {
    final blocks = _tpl.blocks;
    if (blocks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.view_list_outlined, size: 48, color: SboxColors.slate400),
              const SizedBox(height: 12),
              Text(tr('Chưa có khối để chỉnh'),
                style: TextStyle(fontWeight: FontWeight.w600),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(tr('Vào tab «Khối» để thêm hoặc chọn một khối.'),
                style: TextStyle(color: PosTheme.textSecondary),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final i = _selectedIndex.clamp(0, blocks.length - 1);
    final sel = blocks[i];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                    onPressed: i > 0 ? () => setState(() => _selectedIndex = i - 1) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          tr(_blockLabel(sel)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                        ),
                        Text(tr('Khối ${i + 1}/${blocks.length}'),
                          style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                    onPressed: i < blocks.length - 1 ? () => setState(() => _selectedIndex = i + 1) : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Row(
                  children: [
                    Expanded(child: _expandEditorButton()),
                    if (!widget.readOnly) _deleteBlockButton(i),
                  ],
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        _formatToolbar(i),
        const Divider(height: 1),
        Expanded(
          child: _BlockPropertiesPanel(
            key: ValueKey('block_props_${i}_${sel.type.name}'),
            block: sel,
            paperSize: _tpl.paperSize,
            documentType: _tpl.documentType,
            readOnly: widget.readOnly,
            onChanged: (b) => _updateBlock(i, b),
          ),
        ),
      ],
    );
  }

  Future<void> _openExpandedPropertiesEditor() async {
    if (_tpl.blocks.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        return _ExpandedBlockEditorSheet(
          initialIndex: _selectedIndex,
          initialTemplate: _tpl,
          readOnly: widget.readOnly,
          onBlockChanged: (index, block) {
            setState(() => _selectedIndex = index);
            _updateBlock(index, block);
          },
          onIndexChanged: (index) {
            setState(() => _selectedIndex = index);
          },
          syncTemplate: () => widget.template,
          syncIndex: () => _selectedIndex,
          onMoveBlock: _moveBlock,
          onAddBlock: _showAddBlockSheet,
          onRemoveBlock: _removeBlock,
        );
      },
    );
  }

  Future<void> _showAddBlockSheet(BuildContext context) async {
    final types = <(String, PosPrintBlockType)>[
      ('Văn bản', PosPrintBlockType.text),
      ('Trường dữ liệu', PosPrintBlockType.field),
      ('Cặp trái — phải', PosPrintBlockType.pair),
      ('Đường kẻ', PosPrintBlockType.divider),
      ('Danh sách hàng', PosPrintBlockType.lineItems),
      ('Hàng bếp', PosPrintBlockType.lineItemsKitchen),
      ('Tổng tiền', PosPrintBlockType.totals),
      ('Mã VietQR', PosPrintBlockType.vietQr),
      ('Mã vạch', PosPrintBlockType.barcode),
      ('Ảnh / logo', PosPrintBlockType.image),
      ('Khoảng trống', PosPrintBlockType.spacer),
    ];

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          children: [
            Padding(
              padding: EdgeInsets.all(12),
              child: Text(tr('Thêm khối nội dung'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            ),
            for (final t in types)
              ListTile(
                leading: Icon(_blockIcon(t.$2), color: PosTheme.edgeBlue),
                title: Text(tr(t.$1)),
                onTap: () {
                  Navigator.pop(ctx);
                  _addBlock(t.$2);
                },
              ),
            ListTile(
              leading: const Icon(Icons.storefront_outlined, color: PosTheme.edgeBlue),
              title: Text(tr('Logo cửa hàng')),
              subtitle: Text(tr('Lấy logo ở Thiết lập SBOX › Thông tin cửa hàng')),
              onTap: () {
                Navigator.pop(ctx);
                _addStoreLogoBlock();
              },
            ),
            ListTile(
              leading: const Icon(Icons.qr_code_2, color: PosTheme.edgeBlue),
              title: Text(tr('Mã QR tự soạn')),
              subtitle: Text(tr('Link, thông số… chèn được trường {Ma_Hang}')),
              onTap: () {
                Navigator.pop(ctx);
                _addBlock(PosPrintBlockType.barcode, qr: true);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopLayout(BuildContext context) {
    final blocks = _tpl.blocks;
    final sel = blocks.isEmpty ? null : blocks[_selectedIndex.clamp(0, blocks.length - 1)];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSettingsCard(fullWidth: false),
        const SizedBox(height: 8),
        Row(
          children: [
            SegmentedButton<int>(
            segments: [
              ButtonSegment(value: 0, label: Text(tr('Trực quan')), icon: Icon(Icons.view_quilt_outlined, size: 18)),
              ButtonSegment(value: 1, label: Text(tr('Mã nguồn')), icon: Icon(Icons.code, size: 18)),
            ],
              selected: {_desktopMode},
              onSelectionChanged: (s) => setState(() => _desktopMode = s.first),
            ),
            const SizedBox(width: 10),
            _aiButton(),
            const SizedBox(width: 10),
            if (!widget.readOnly)
              Expanded(
                child: Text(
                  tr('Bấm vào dòng trên bản xem trước để chọn khối · Ctrl+Z hoàn tác'),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: _desktopMode == 1
              ? Card(
                  margin: EdgeInsets.zero,
                  child: _SourceCodePanel(
                    template: _tpl,
                    readOnly: widget.readOnly,
                    onApplyV2: (v) => _update(v),
                    onApplyLegacyHtml: widget.onLegacyHtml,
                  ),
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 220,
                      child: Card(
                        margin: EdgeInsets.zero,
                        child: LayoutBuilder(builder: (context, box) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: EdgeInsets.all(10),
                              child: Text(tr('Khối nội dung'), style: TextStyle(fontWeight: FontWeight.w600)),
                            ),
                            Expanded(
                              child: ReorderableListView.builder(
                                buildDefaultDragHandles: !widget.readOnly,
                                itemCount: blocks.length,
                                onReorder: widget.readOnly
                                    ? (_, __) {}
                                    : (oldIndex, newIndex) {
                                        if (newIndex > oldIndex) newIndex--;
                                        final list = List<PosPrintBlock>.from(blocks);
                                        final item = list.removeAt(oldIndex);
                                        list.insert(newIndex, item);
                                        _update(_tpl.copyWith(blocks: list));
                                        setState(() => _selectedIndex = newIndex);
                                      },
                                itemBuilder: (_, i) {
                                  final b = blocks[i];
                                  final selected = i == _selectedIndex;
                                  return ListTile(
                                    key: ValueKey('block_${i}_${b.type.name}'),
                                    selected: selected,
                                    dense: true,
                                    title: Text(tr(_blockLabel(b)), style: const TextStyle(fontSize: 13)),
                                    subtitle: Text(
                                      tr(_blockMeta(b)),
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                    onTap: () => _selectBlock(i),
                                    trailing: widget.readOnly
                                        ? null
                                        : PopupMenuButton<String>(
                                            onSelected: (a) {
                                              if (a == 'del') _removeBlock(i);
                                              if (a == 'up') _moveBlock(i, -1);
                                              if (a == 'down') _moveBlock(i, 1);
                                            },
                                            itemBuilder: (_) => [
                                              PopupMenuItem(value: 'up', child: Text(tr('Lên'))),
                                              PopupMenuItem(value: 'down', child: Text(tr('Xuống'))),
                                              PopupMenuItem(value: 'del', child: Text(tr('Xóa'))),
                                            ],
                                          ),
                                  );
                                },
                              ),
                            ),
                            if (!widget.readOnly)
                              ConstrainedBox(
                                // Cửa sổ thấp: các nút thêm khối tự cuộn, danh sách khối phía trên vẫn còn chỗ.
                                constraints: BoxConstraints(maxHeight: box.maxHeight * 0.45),
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(8),
                                  child: Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      _addChip('Chữ', PosPrintBlockType.text),
                                      _addChip('Trường', PosPrintBlockType.field),
                                      _addChip('Cặp', PosPrintBlockType.pair),
                                      _addChip('Kẻ', PosPrintBlockType.divider),
                                      _addChip('Hàng', PosPrintBlockType.lineItems),
                                      _addChip('Tổng', PosPrintBlockType.totals),
                                      _addChip('QR', PosPrintBlockType.vietQr),
                                      _addChip('Barcode', PosPrintBlockType.barcode),
                                      ActionChip(
                                        label: Text(tr('QR tự soạn'), style: const TextStyle(fontSize: 11)),
                                        onPressed: () => _addBlock(PosPrintBlockType.barcode, qr: true),
                                      ),
                                      ActionChip(
                                        avatar: const Icon(Icons.storefront_outlined, size: 14),
                                        label: Text(tr('Logo cửa hàng'), style: const TextStyle(fontSize: 11)),
                                        onPressed: _addStoreLogoBlock,
                                      ),
                                      _addChip('Ảnh', PosPrintBlockType.image),
                                      _addChip('Khoảng trống', PosPrintBlockType.spacer),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        )),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 3,
                      child: Card(
                        margin: EdgeInsets.zero,
                        child: sel == null
                            ? Center(child: Text(tr('Chưa có khối')))
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            tr(_blockLabel(sel)),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        _expandEditorButton(compact: true),
                                        if (!widget.readOnly)
                                          _deleteBlockButton(_selectedIndex),
                                      ],
                                    ),
                                  ),
                                  const Divider(height: 1),
                                  _formatToolbar(_selectedIndex),
                                  const Divider(height: 1),
                                  Expanded(
                                    child: _BlockPropertiesPanel(
                                      key: ValueKey(
                                          'desk_props_${_selectedIndex}_${sel.type.name}'),
                                      block: sel,
                                      paperSize: _tpl.paperSize,
                                      documentType: _tpl.documentType,
                                      readOnly: widget.readOnly,
                                      onChanged: (b) =>
                                          _updateBlock(_selectedIndex, b),
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(flex: 2, child: _buildPreviewPanel(compact: false)),
                  ],
                ),
        ),
      ],
    );
  }

  List<DropdownMenuItem<String>> _paperSizeItems() {
    final doc = _tpl.documentType;
    if (doc == PosPrintDocumentTypes.kitchenLabel) {
      return PosPrintPaperSizes.kitchenLabelSizes
          .map((k) => DropdownMenuItem(
                value: k,
                child: Text(tr(PosPrintPaperSizes.displayLabel(k))),
              ))
          .toList();
    }
    if (PosPrintDocumentTypes.isProductLabel(doc)) {
      // Chỉ khổ tem — không K58/K80/A4/A5; thêm khổ tùy chỉnh (rộng × cao mm).
      final ids = [
        ...PosPrintPaperSizes.productLabelSizes,
        if (!PosPrintPaperSizes.productLabelSizes.contains(_tpl.paperSize) &&
            PosPrintPaperSizes.customLabelDims(_tpl.paperSize) != null)
          _tpl.paperSize,
      ];
      return [
        for (final id in ids)
          DropdownMenuItem(
            value: id,
            child: Text(
              tr(PosPrintPaperSizes.displayLabel(id)),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        DropdownMenuItem(
          value: _kCustomPaper,
          child: Text(tr('Khổ tùy chỉnh… (nhập rộng × cao mm)'), overflow: TextOverflow.ellipsis),
        ),
      ];
    }
    return PosPrintPaperSizes.receiptSizes
        .map((k) => DropdownMenuItem(
              value: k,
              child: Text(tr(PosPrintPaperSizes.displayLabel(k))),
            ))
        .toList();
  }

  static const _kCustomPaper = '__custom__';

  /// Hỏi khổ tem tùy chỉnh (mm) → id `roll_1_{W}x{H}`.
  Future<String?> _askCustomPaper() async {
    final cur = PosPrintPaperSizes.customLabelDims(_tpl.paperSize) ??
        (PosPrintPaperSizes.widthMm(_tpl.paperSize), PosPrintPaperSizes.heightMm(_tpl.paperSize));
    String f(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
    final wCtrl = TextEditingController(text: f(cur.$1));
    final hCtrl = TextEditingController(text: f(cur.$2));
    String? error;
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          double? parse(TextEditingController c) => double.tryParse(c.text.trim().replaceAll(',', '.'));
          void submit() {
            final w = parse(wCtrl);
            final h = parse(hCtrl);
            if (w == null || h == null || w < 10 || w > 200 || h < 8 || h > 300) {
              setLocal(() => error = tr('Rộng 10–200 mm, cao 8–300 mm'));
              return;
            }
            Navigator.pop(ctx, PosPrintPaperSizes.customLabelId(w, h));
          }

          return AlertDialog(
            title: Text(tr('Khổ tem tùy chỉnh')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('custom-paper-w'),
                      controller: wCtrl,
                      autofocus: true,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(labelText: tr('Rộng (mm)'), border: const OutlineInputBorder()),
                    ),
                  ),
                  const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('×')),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('custom-paper-h'),
                      controller: hCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(labelText: tr('Cao (mm)'), border: const OutlineInputBorder()),
                      onSubmitted: (_) => submit(),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                Text(
                  error ?? tr('Đo đúng 1 con tem trên cuộn (không tính khe). Máy in tem cài cùng khổ.'),
                  style: TextStyle(fontSize: 12, color: error == null ? SboxColors.textSecondary : Colors.red),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
              FilledButton(onPressed: submit, child: Text(tr('Áp dụng'))),
            ],
          );
        },
      ),
    );
    wCtrl.dispose();
    hCtrl.dispose();
    return id;
  }

  String _resolvedPaperValue(List<DropdownMenuItem<String>> items) {
    final keys = items.map((e) => e.value).whereType<String>().toSet();
    if (keys.contains(_tpl.paperSize)) return _tpl.paperSize;
    // Map Label50x30 ↔ roll_1_50x30 khi mở mẫu cũ.
    if (PosPrintDocumentTypes.isProductLabel(_tpl.documentType)) {
      if (_tpl.paperSize == PosPrintPaperSizes.label50x30 &&
          keys.contains('roll_1_50x30')) {
        return 'roll_1_50x30';
      }
      if (_tpl.paperSize == PosPrintPaperSizes.label40x30 &&
          keys.contains('roll_1_40x30')) {
        return 'roll_1_40x30';
      }
      return keys.contains('roll_1_50x30')
          ? 'roll_1_50x30'
          : (keys.firstOrNull ?? _tpl.paperSize);
    }
    if (_tpl.documentType == PosPrintDocumentTypes.kitchenLabel) {
      return keys.contains(PosPrintPaperSizes.label50x30)
          ? PosPrintPaperSizes.label50x30
          : (keys.firstOrNull ?? PosPrintPaperSizes.label50x30);
    }
    return keys.contains(PosPrintPaperSizes.k80)
        ? PosPrintPaperSizes.k80
        : (keys.firstOrNull ?? _tpl.paperSize);
  }

  Widget _buildSettingsCard({required bool fullWidth}) {
    final paperItems = _paperSizeItems();
    final paperValue = _resolvedPaperValue(paperItems);
    final isLabel = PosPrintPaperSizes.isLabelDoc(_tpl.documentType);
    final paperHint = PosPrintDocumentTypes.isProductLabel(_tpl.documentType)
        ? tr(switch (_tpl.documentType) {
            PosPrintDocumentTypes.scaleLabel => 'Tem cân — cùng danh sách khổ khi Cân & in tem',
            PosPrintDocumentTypes.specLabel =>
              'Tem thông số / tự soạn — chọn «Khổ tùy chỉnh…» để nhập rộng × cao mm',
            _ => 'Tem sản phẩm — cùng danh sách khi In tem hàng hóa',
          })
        : (_tpl.documentType == PosPrintDocumentTypes.kitchenLabel
            ? tr('Tem báo bếp / tem ly: 50×30, 40×30, 35×22×2/3, 60×40… (không K58/K80)')
            : tr('${PosPrintDocumentTypes.all[_tpl.documentType] ?? _tpl.documentType} · ${PosPrintPaperSizes.categoryLabel(_tpl.documentType)}'));
    final paperField = DropdownButtonFormField<String>(
      value: paperValue,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr(isLabel ? 'Khổ tem' : 'Khổ giấy phiếu'),
        isDense: true,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        suffixIcon: Tooltip(
          message: paperHint,
          child: const Icon(Icons.info_outline, size: 18),
        ),
      ),
      items: paperItems,
      onChanged: widget.readOnly
          ? null
          : (v) async {
              if (v == null) return;
              if (v == _kCustomPaper) {
                final id = await _askCustomPaper();
                if (id == null || !mounted) {
                  setState(() {}); // trả dropdown về khổ cũ
                  return;
                }
                _update(_tpl.copyWith(paperSize: id));
                return;
              }
              _update(_tpl.copyWith(paperSize: v));
            },
    );

    final printerField = DropdownButtonFormField<String>(
      value: _tpl.printerProfile,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr('Máy in'),
        isDense: true,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      ),
      items: PosPrintPrinterProfiles.labels.entries
          .map((e) => DropdownMenuItem(value: e.key, child: Text(tr(e.value))))
          .toList(),
      onChanged: widget.readOnly
          ? null
          : (v) {
              if (v == null) return;
              _update(_tpl.copyWith(printerProfile: v));
            },
    );

    final frameField = DropdownButtonFormField<PosPrintFrameStyle>(
      value: _tpl.frameStyle,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr('Khung bao'),
        isDense: true,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        // Bỏ dòng gợi ý «chỉnh lề bên dưới»: «Không khung» thì không có lề khung bên dưới, và dòng
        // này làm ô cao hơn hai ô cạnh bên (bản rộng) / thụt lệch nhãn thanh trượt (bản hẹp).
      ),
      items: [
        DropdownMenuItem(
          value: PosPrintFrameStyle.none,
          child: Text(tr('Không khung')),
        ),
        DropdownMenuItem(
          value: PosPrintFrameStyle.rectangle,
          child: Text(tr('Chữ nhật')),
        ),
        DropdownMenuItem(
          value: PosPrintFrameStyle.rounded,
          child: Text(tr('Bo góc')),
        ),
      ],
      onChanged: widget.readOnly
          ? null
          : (v) {
              if (v == null) return;
              _update(_tpl.copyWith(frameStyle: v));
            },
    );

    Widget frameGapSlider({
      required String label,
      required double value,
      required double min,
      required double max,
      required ValueChanged<double> onChanged,
    }) {
      final px = PosPrintPaperSizes.mmToPrintPx(_tpl.paperSize, value);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(tr(label),
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ),
              Text(
                tr('${value.toStringAsFixed(1)} mm · $px px'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate700),
              ),
            ],
          ),
          Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: ((max - min) * 2).round(),
            label: '${value.toStringAsFixed(1)} mm',
            onChanged: widget.readOnly ? null : onChanged,
          ),
        ],
      );
    }

    final frameGaps = _tpl.frameStyle == PosPrintFrameStyle.none
        ? const SizedBox.shrink()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 4),
              frameGapSlider(
                label: 'Lề mép giấy → viền',
                value: _tpl.frameMarginMm.clamp(0.5, 8.0),
                min: 0.5,
                max: 8.0,
                onChanged: (v) => _update(_tpl.copyWith(frameMarginMm: v)),
              ),
              frameGapSlider(
                label: 'Lề viền → chữ',
                value: _tpl.frameInsetMm.clamp(1.0, 12.0),
                min: 1.0,
                max: 12.0,
                onChanged: (v) => _update(_tpl.copyWith(frameInsetMm: v)),
              ),
            ],
          );

    final isLabelPaper = PosPrintPaperSizes.isLabelSize(_tpl.paperSize);
    final sidePad = _tpl.frameStyle != PosPrintFrameStyle.none || isLabelPaper
        ? const SizedBox.shrink()
        : frameGapSlider(
            label: 'Lề trái / phải nội dung',
            value: (_tpl.sidePaddingMm ?? 1.1).clamp(0.0, 10.0),
            min: 0.0,
            max: 10.0,
            onChanged: (v) => _update(_tpl.copyWith(sidePaddingMm: double.parse(v.toStringAsFixed(1)))),
          );

    final restoreBtn = !widget.readOnly
        ? OutlinedButton.icon(
            onPressed: _confirmRestorePreset,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(tr('Khôi phục mẫu gốc')),
          )
        : null;

    return Card(
      margin: fullWidth ? const EdgeInsets.fromLTRB(8, 6, 8, 2) : EdgeInsets.zero,
      elevation: fullWidth ? 0 : 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: fullWidth ? const BorderSide(color: PosTheme.border) : BorderSide.none,
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: fullWidth
            ? ExpansionTile(
                key: const PageStorageKey('print-tpl-settings'),
                tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                childrenPadding: EdgeInsets.zero,
                shape: const Border(),
                collapsedShape: const Border(),
                leading: const Icon(Icons.tune, size: 20),
                title: Text(tr('Khổ giấy · máy in · khung'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                subtitle: Text(
                  tr('${PosPrintPaperSizes.displayLabel(_tpl.paperSize)} · ${PosPrintPrinterProfiles.labels[_tpl.printerProfile] ?? _tpl.printerProfile}'),
                  style: const TextStyle(fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                children: [
                  // Nhãn nổi «Khổ giấy phiếu» nằm trên viền ô — sát mép trên thì bị cắt nửa chữ.
                  const SizedBox(height: 8),
                  paperField,
                  const SizedBox(height: 8),
                  printerField,
                  const SizedBox(height: 8),
                  frameField,
                  const SizedBox(height: 8),
                  frameGaps,
                  sidePad,
                  if (restoreBtn != null) ...[
                    const SizedBox(height: 8),
                    restoreBtn,
                  ],
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: paperField),
                      const SizedBox(width: 8),
                      Expanded(child: printerField),
                      const SizedBox(width: 8),
                      Expanded(child: frameField),
                      if (restoreBtn != null) ...[
                        const SizedBox(width: 8),
                        restoreBtn,
                      ],
                    ],
                  ),
                  frameGaps,
                  sidePad,
                ],
              ),
      ),
    );
  }

  Widget _buildPreviewPanel({required bool compact}) {
    return Card(
      margin: compact ? EdgeInsets.zero : EdgeInsets.zero,
      shape: compact
          ? const RoundedRectangleBorder()
          : RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact)
            Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  Text(tr('Xem trước'), style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(width: 8),
                  if (posPrintHasExactPreview(_tpl.paperSize)) ...[
                    IconButton(
                      tooltip: tr('Thu nhỏ'),
                      visualDensity: VisualDensity.compact,
                      onPressed: _zoom <= 0.6 ? null : () => setState(() => _zoom = (_zoom - 0.2).clamp(0.6, 3.0)),
                      icon: const Icon(Icons.zoom_out, size: 18),
                    ),
                    InkWell(
                      onTap: () => setState(() => _zoom = 1.0),
                      child: Text('${(_zoom * 100).round()}%', style: const TextStyle(fontSize: 12)),
                    ),
                    IconButton(
                      tooltip: tr('Phóng to'),
                      visualDensity: VisualDensity.compact,
                      onPressed: _zoom >= 3.0 ? null : () => setState(() => _zoom = (_zoom + 0.2).clamp(0.6, 3.0)),
                      icon: const Icon(Icons.zoom_in, size: 18),
                    ),
                  ],
                  const Spacer(),
                  Flexible(
                    child: Text(
                      tr('${PosPrintDocumentTypes.all[_tpl.documentType] ?? _tpl.documentType} · ${PosPrintPaperSizes.displayLabel(_tpl.paperSize)}'),
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(compact ? 8 : 0, 0, compact ? 8 : 0, compact ? 8 : 0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: SboxColors.slate50,
                  borderRadius: BorderRadius.circular(compact ? 8 : 0),
                  border: compact ? Border.all(color: PosTheme.border) : null,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(compact ? 8 : 0),
                  child: posPrintHasExactPreview(_tpl.paperSize)
                      // Ảnh in thật — cùng bộ vẽ gửi máy in (khớp cỡ chữ, cột, lề, khung).
                      ? PosPrintExactPreview(
                          template: _tpl,
                          zoom: _zoom,
                          printWidthMm: _previewPaperMm,
                          selectedBlockIndex: _selectedIndex,
                          onSelectBlock: widget.readOnly ? null : _onPreviewTap,
                        )
                      : buildPosPrintTemplatePreview(
                          _tpl,
                          selectedBlockIndex: _selectedIndex,
                          onSelectBlock: widget.readOnly ? null : _onPreviewTap,
                        ),
                ),
              ),
            ),
          ),
          if (_handheld58 && _tpl.paperSize == PosPrintPaperSizes.k80) _handheldNote(),
        ],
      ),
    );
  }

  /// Máy cầm tay chỉ in 58 mm — cho xem đúng bản in ở máy này hoặc theo khổ mẫu.
  Widget _handheldNote() {
    return Container(
      color: const Color(0xFFFFF7E6),
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
      child: Row(children: [
        const Icon(Icons.info_outline, size: 16, color: Color(0xFFB45309)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            tr(_previewAsDevice
                ? 'Máy này in khổ 58 mm và dùng mẫu K58 khi in. Sửa mẫu K80 này không đổi bản in ở máy này.'
                : 'Đang xem khổ 80 mm của mẫu — máy này chỉ in 58 mm.'),
            style: const TextStyle(fontSize: 12, color: Color(0xFF92400E)),
          ),
        ),
        TextButton(
          onPressed: () => setState(() => _previewAsDevice = !_previewAsDevice),
          child: Text(tr(_previewAsDevice ? 'Xem khổ 80' : 'Xem khổ máy này')),
        ),
      ]),
    );
  }

  Widget _addChip(
    String label,
    PosPrintBlockType type, {
    List<String>? fields,
  }) =>
      ActionChip(
        label: Text(tr(label), style: const TextStyle(fontSize: 11)),
        onPressed: () => _addBlock(type, fields: fields),
      );

  Widget _expandEditorButton({bool compact = false}) {
    return FilledButton.tonalIcon(
      onPressed: () => _openExpandedPropertiesEditor(),
      icon: const Icon(Icons.open_in_full, size: 18),
      label: Text(tr(compact ? 'Phóng to chỉnh' : 'Phóng to chỉnh sửa')),
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
    );
  }

  Widget _deleteBlockButton(int i) {
    final can = !widget.readOnly && _tpl.blocks.length > 1;
    return IconButton(
      tooltip: tr(can ? 'Xóa khối này' : 'Cần giữ ít nhất 1 khối'),
      onPressed: can ? () => _removeBlock(i) : null,
      icon: Icon(
        Icons.delete_outline,
        color: can ? Colors.red.shade700 : SboxColors.slate500,
      ),
    );
  }

  /// Nhãn dễ hiểu của mã trường (vd Dia_Chi_Chi_Nhanh → «Địa chỉ chi nhánh»).
  static final Map<String, String> _tokenLabels = {
    for (final e in [
      ...PosPrintTokens.totals,
      ...PosPrintTokens.label,
      ...PosPrintTokens.line,
      ...PosPrintTokens.customer,
      ...PosPrintTokens.order,
      ...PosPrintTokens.store,
    ])
      e.$1: e.$2,
  };

  static String _tokenLabel(String? key) => _tokenLabels[key] ?? key ?? '?';

  static String _blockLabel(PosPrintBlock b) => switch (b.type) {
        PosPrintBlockType.text => (b.text ?? '').trim().isEmpty ? 'Dòng trống' : tr(b.text!),
        PosPrintBlockType.field => _tokenLabel(b.field),
        PosPrintBlockType.pair => '${_tokenLabel(b.leftField)} | ${_tokenLabel(b.rightField)}',
        PosPrintBlockType.divider => '━━━',
        PosPrintBlockType.lineItems =>
          b.usesCustomLineFields ? 'Tên hàng' : 'Danh sách hàng',
        PosPrintBlockType.lineItemsKitchen => 'Hàng bếp',
        PosPrintBlockType.totals => 'Tổng cộng',
        PosPrintBlockType.spacer => 'Khoảng trống',
        PosPrintBlockType.vietQr => 'VietQR',
        PosPrintBlockType.barcode => (b.codeContent ?? '').trim().isNotEmpty
            ? '${b.barcodeQr ? 'QR' : 'Barcode'}: ${b.codeContent!.replaceAll('\n', ' ')}'
            : '${b.barcodeQr ? 'QR' : 'Barcode'} {${b.field ?? 'Ma_Vach'}}',
        PosPrintBlockType.image => b.storeLogo
            ? 'Logo cửa hàng'
            : (b.imageData == null ? 'Ảnh (chưa chọn)' : 'Ảnh / logo'),
      };

  static String _blockMeta(PosPrintBlock b) {
    if (b.type == PosPrintBlockType.barcode) {
      return '${b.barcodeQr ? 'Cỡ' : 'Cao'} ${b.barcodeHeight} · ${b.barcodeShowText ? 'Hiện chữ' : 'Ẩn chữ'}';
    }
    if (b.type == PosPrintBlockType.image) {
      final a = switch (b.style.align) {
        PosPrintTextAlign.center => 'Giữa',
        PosPrintTextAlign.right => 'Phải',
        _ => 'Trái',
      };
      return 'Rộng ${b.imageWidthPct}% · $a';
    }
    final align = switch (b.style.align) {
      PosPrintTextAlign.center => 'Giữa',
      PosPrintTextAlign.right => 'Phải',
      _ => 'Trái',
    };
    return 'Cỡ ${b.style.fontSize.toInt()} · $align${b.style.bold ? ' · Đậm' : ''}';
  }

  static IconData _blockIcon(PosPrintBlockType t) => switch (t) {
        PosPrintBlockType.text => Icons.text_fields,
        PosPrintBlockType.field => Icons.data_object_outlined,
        PosPrintBlockType.pair => Icons.view_column_outlined,
        PosPrintBlockType.divider => Icons.horizontal_rule,
        PosPrintBlockType.lineItems => Icons.list_alt_outlined,
        PosPrintBlockType.lineItemsKitchen => Icons.soup_kitchen_outlined,
        PosPrintBlockType.totals => Icons.payments_outlined,
        PosPrintBlockType.spacer => Icons.space_bar,
        PosPrintBlockType.vietQr => Icons.qr_code_2,
        PosPrintBlockType.barcode => Icons.view_week,
        PosPrintBlockType.image => Icons.image_outlined,
      };
}

/// Near-fullscreen properties editor — keeps edits in sync via [onBlockChanged].
class _ExpandedBlockEditorSheet extends StatefulWidget {
  const _ExpandedBlockEditorSheet({
    required this.initialIndex,
    required this.initialTemplate,
    required this.readOnly,
    required this.onBlockChanged,
    required this.onIndexChanged,
    required this.syncTemplate,
    this.syncIndex,
    this.onMoveBlock,
    this.onAddBlock,
    this.onRemoveBlock,
  });

  final int initialIndex;
  final PosPrintTemplateV2 initialTemplate;
  final bool readOnly;
  final void Function(int index, PosPrintBlock block) onBlockChanged;
  final ValueChanged<int> onIndexChanged;
  final PosPrintTemplateV2 Function() syncTemplate;
  final int Function()? syncIndex;
  final void Function(int index, int delta)? onMoveBlock;
  final Future<void> Function(BuildContext context)? onAddBlock;
  final void Function(int index)? onRemoveBlock;

  @override
  State<_ExpandedBlockEditorSheet> createState() =>
      _ExpandedBlockEditorSheetState();
}

class _ExpandedBlockEditorSheetState extends State<_ExpandedBlockEditorSheet> {
  late int _index;
  late PosPrintTemplateV2 _tpl;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.initialTemplate.blocks.length - 1);
    _tpl = widget.initialTemplate;
  }

  void _refreshFromParent({int? preferIndex}) {
    final synced = widget.syncTemplate();
    setState(() {
      _tpl = synced;
      if (_tpl.blocks.isEmpty) {
        _index = 0;
      } else {
        final raw = preferIndex ?? widget.syncIndex?.call() ?? _index;
        _index = raw.clamp(0, _tpl.blocks.length - 1);
      }
    });
  }

  void _goTo(int next) {
    if (_tpl.blocks.isEmpty) return;
    final i = next.clamp(0, _tpl.blocks.length - 1);
    setState(() => _index = i);
    widget.onIndexChanged(i);
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _tpl.blocks;
    if (blocks.isEmpty) {
      return const SizedBox.shrink();
    }
    final i = _index.clamp(0, blocks.length - 1);
    final sel = blocks[i];
    final height = MediaQuery.sizeOf(context).height * 0.92;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 600;

    final props = _BlockPropertiesPanel(
      key: ValueKey('expanded_props_${i}_${sel.type.name}'),
      block: sel,
      paperSize: _tpl.paperSize,
      documentType: _tpl.documentType,
      readOnly: widget.readOnly,
      onChanged: (b) {
        widget.onBlockChanged(i, b);
        // Parent may reorder (QR); pull latest after frame.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _refreshFromParent();
        });
      },
    );

    final preview = DecoratedBox(
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        border: Border(left: wide ? BorderSide(color: SboxColors.slate300) : BorderSide.none),
      ),
      // Cùng ảnh in thật như khung xem trước chính (khổ nhiệt / tem).
      child: posPrintHasExactPreview(_tpl.paperSize)
          ? PosPrintExactPreview(
              template: _tpl,
              selectedBlockIndex: i,
              onSelectBlock: widget.readOnly ? null : _goTo,
            )
          : buildPosPrintTemplatePreview(
              _tpl,
              selectedBlockIndex: i,
              onSelectBlock: widget.readOnly ? null : _goTo,
            ),
    );

    return SizedBox(
      height: height,
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        appBar: AppBar(
          title: Text(
            tr(_PosPrintTemplateV2EditorState._blockLabel(sel)),
            overflow: TextOverflow.ellipsis,
          ),
          leading: IconButton(
            tooltip: tr('Thu gọn'),
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
          actions: [
            if (!widget.readOnly) ...[
              IconButton(
                tooltip: tr('Đưa khối lên'),
                onPressed: i <= 0
                    ? null
                    : () {
                        widget.onMoveBlock?.call(i, -1);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!mounted) return;
                          _refreshFromParent(preferIndex: i - 1);
                          widget.onIndexChanged(_index);
                        });
                      },
                icon: const Icon(Icons.arrow_upward),
              ),
              IconButton(
                tooltip: tr('Đưa khối xuống'),
                onPressed: i >= blocks.length - 1
                    ? null
                    : () {
                        widget.onMoveBlock?.call(i, 1);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!mounted) return;
                          _refreshFromParent(preferIndex: i + 1);
                          widget.onIndexChanged(_index);
                        });
                      },
                icon: const Icon(Icons.arrow_downward),
              ),
              IconButton(
                tooltip: tr('Thêm khối / trường dữ liệu'),
                onPressed: widget.onAddBlock == null
                    ? null
                    : () async {
                        await widget.onAddBlock!(context);
                        if (!mounted) return;
                        _refreshFromParent();
                        widget.onIndexChanged(_index);
                      },
                icon: const Icon(Icons.add),
              ),
              IconButton(
                tooltip: tr('Xóa khối này'),
                onPressed: widget.readOnly ||
                        widget.onRemoveBlock == null ||
                        blocks.length <= 1
                    ? null
                    : () {
                        widget.onRemoveBlock!(i);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!mounted) return;
                          _refreshFromParent();
                          if (_tpl.blocks.isEmpty) {
                            Navigator.of(context).pop();
                            return;
                          }
                          widget.onIndexChanged(
                            _index.clamp(0, _tpl.blocks.length - 1),
                          );
                        });
                      },
                icon: Icon(Icons.delete_outline, color: Colors.red.shade700),
              ),
            ],
            IconButton(
              tooltip: tr('Khối trước'),
              onPressed: i > 0 ? () => _goTo(i - 1) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Center(
              child: Text(
                tr('${i + 1}/${blocks.length}'),
                style: const TextStyle(fontSize: 13),
              ),
            ),
            IconButton(
              tooltip: tr('Khối sau'),
              onPressed: i < blocks.length - 1 ? () => _goTo(i + 1) : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        body: wide
            ? Row(
                children: [
                  Expanded(
                    flex: 45,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(context).bottom,
                      ),
                      child: props,
                    ),
                  ),
                  Expanded(flex: 55, child: preview),
                ],
              )
            : Column(
                children: [
                  Expanded(flex: 2, child: preview),
                  Expanded(
                    flex: 3,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(context).bottom,
                      ),
                      child: props,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _BlockPropertiesPanel extends StatefulWidget {
  const _BlockPropertiesPanel({
    super.key,
    required this.block,
    required this.paperSize,
    required this.onChanged,
    required this.readOnly,
    this.documentType,
  });

  final PosPrintBlock block;
  final String paperSize;
  final String? documentType;
  final ValueChanged<PosPrintBlock> onChanged;
  final bool readOnly;

  @override
  State<_BlockPropertiesPanel> createState() => _BlockPropertiesPanelState();
}

class _BlockPropertiesPanelState extends State<_BlockPropertiesPanel> {
  late TextEditingController _textCtrl;
  late TextEditingController _labelCtrl;
  late TextEditingController _qrTitleCtrl;
  late TextEditingController _qrCaptionCtrl;
  late TextEditingController _codeCtrl;
  late TextEditingController _leftLabelCtrl;
  late TextEditingController _rightLabelCtrl;
  late Map<String, TextEditingController> _totalLabelCtrls;
  late Map<String, TextEditingController> _colLabelCtrls;

  static const _totalKeys = [
    'Tong_Tien_Hang',
    'Chiet_Khau_Hoa_Don',
    'Tien_Thue',
    'Phu_Thu',
    'Phi_Giao_Hang',
    'Tong_Cong',
    'Khach_Can_Tra',
    'Khach_Thanh_Toan',
    'Tien_Thua',
    'Con_Lai',
    'Hinh_Thuc_Thanh_Toan',
  ];

  static const _colKeys = ['Ten_Hang_Hoa', 'Don_Gia', 'So_Luong', 'Thanh_Tien'];

  PosPrintBlock _withLineField(PosPrintBlock block, String key, bool on) {
    final next = List<String>.from(block.fields ?? const ['Ten_Hang_Hoa', 'So_Luong']);
    if (!next.contains('Ten_Hang_Hoa')) next.insert(0, 'Ten_Hang_Hoa');
    next.remove(key);
    if (on) next.add(key);
    return block.copyWith(fields: next, showColumnHeader: false);
  }

  @override
  void initState() {
    super.initState();
    // Ô sửa hiện đúng chữ đã lưu (không dịch): trước đây hiện tr(chữ) rồi lưu tr(chữ gõ) → người dùng giao diện
    // tiếng Anh / Hàn sửa một ký tự là «Cảm ơn quý khách!» bị lưu thành chữ nước ngoài, in ra hóa đơn.
    _textCtrl = TextEditingController(text: widget.block.text ?? '');
    _labelCtrl = TextEditingController(text: widget.block.label ?? '');
    _qrTitleCtrl = TextEditingController(text: widget.block.qrTitle ?? '');
    _qrCaptionCtrl = TextEditingController(text: widget.block.qrCaption);
    _codeCtrl = TextEditingController(text: widget.block.codeContent ?? '');
    _leftLabelCtrl = TextEditingController(
      text: widget.block.fieldLabels?[widget.block.leftField ?? ''] ?? '',
    );
    _rightLabelCtrl = TextEditingController(
      text: widget.block.fieldLabels?[widget.block.rightField ?? ''] ?? '',
    );
    _totalLabelCtrls = {
      for (final k in _totalKeys)
        k: TextEditingController(
          text: widget.block.fieldLabels?[k] ??
              PosPrintTemplateCompiler.defaultTotalLabels[k] ??
              k,
        ),
    };
    _colLabelCtrls = {
      for (final k in _colKeys)
        k: TextEditingController(
          text: widget.block.fieldLabels?[k] ??
              PosPrintTemplateCompiler.defaultColumnLabels[k] ??
              k,
        ),
    };
  }

  @override
  void didUpdateWidget(covariant _BlockPropertiesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.block.text != oldWidget.block.text && widget.block.text != _textCtrl.text) {
      _textCtrl.text = widget.block.text ?? '';
    }
    if (widget.block.label != oldWidget.block.label &&
        (widget.block.label ?? '') != _labelCtrl.text) {
      _labelCtrl.text = widget.block.label ?? '';
    }
    if (widget.block.qrTitle != oldWidget.block.qrTitle &&
        widget.block.qrTitle != _qrTitleCtrl.text) {
      _qrTitleCtrl.text = widget.block.qrTitle ?? '';
    }
    if (widget.block.qrCaption != oldWidget.block.qrCaption &&
        widget.block.qrCaption != _qrCaptionCtrl.text) {
      _qrCaptionCtrl.text = widget.block.qrCaption;
    }
    if (widget.block.codeContent != oldWidget.block.codeContent &&
        (widget.block.codeContent ?? '') != _codeCtrl.text) {
      _codeCtrl.text = widget.block.codeContent ?? '';
    }
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _labelCtrl.dispose();
    _qrTitleCtrl.dispose();
    _qrCaptionCtrl.dispose();
    _codeCtrl.dispose();
    _leftLabelCtrl.dispose();
    _rightLabelCtrl.dispose();
    for (final c in _totalLabelCtrls.values) {
      c.dispose();
    }
    for (final c in _colLabelCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String> _mergeFieldLabels(Map<String, String> patch) {
    final next = Map<String, String>.from(widget.block.fieldLabels ?? {});
    for (final e in patch.entries) {
      final v = e.value.trim();
      if (v.isEmpty) {
        next.remove(e.key);
      } else {
        next[e.key] = v;
      }
    }
    return next;
  }

  void _emitTotalsFields(List<String> fields) {
    final labels = <String, String>{};
    for (final k in fields) {
      final v = _totalLabelCtrls[k]?.text.trim() ?? '';
      final def = PosPrintTemplateCompiler.defaultTotalLabels[k] ?? k;
      if (v.isNotEmpty && v != def) labels[k] = v;
    }
    // Giữ nhãn cột nếu có
    for (final k in _colKeys) {
      final existing = widget.block.fieldLabels?[k];
      if (existing != null && existing.trim().isNotEmpty) {
        labels[k] = existing.trim();
      }
    }
    widget.onChanged(widget.block.copyWith(
      fields: fields,
      fieldLabels: labels,
      clearFieldLabels: labels.isEmpty,
    ));
  }

  void _moveTotalField(String key, int delta) {
    final cur = List<String>.from(widget.block.fields ?? const []);
    final i = cur.indexOf(key);
    final j = i + delta;
    if (i < 0 || j < 0 || j >= cur.length) return;
    final tmp = cur[i];
    cur[i] = cur[j];
    cur[j] = tmp;
    _emitTotalsFields(cur);
  }

  @override
  Widget build(BuildContext context) {
    final block = widget.block;
    final readOnly = widget.readOnly;
    final onChanged = widget.onChanged;

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        Text(tr(_typeLabel(block.type)), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        if (widget.documentType == PosPrintDocumentTypes.kitchenLabel &&
            PosPrintTemplateCompiler.kitchenLabelHidesBlock(block)) ...[
          const SizedBox(height: 8),
          Material(
            color: const Color(0xFFFFF3BF),
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(
                tr('Khối này không in trên tem — SL/ĐVT đã gộp cạnh tên món. Chọn khối «Tên hàng» để bật SL, hoặc xóa khối thừa.'),
                style: TextStyle(fontSize: 12, color: Colors.brown.shade800),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        if (block.type == PosPrintBlockType.text)
          TextField(
            readOnly: readOnly,
            controller: _textCtrl,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: tr('Nội dung'),
              hintText: tr('Hỗ trợ {Token} — vd. HÓA ĐƠN BÁN HÀNG'),
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => onChanged(block.copyWith(text: v)),
          ),
        if (block.type == PosPrintBlockType.field) ...[
          _tokenField('Trường dữ liệu', block.field, (v) => onChanged(block.copyWith(field: v))),
          const SizedBox(height: 12),
          TextField(
            readOnly: readOnly,
            controller: _labelCtrl,
            decoration: InputDecoration(
              labelText: tr('Nhãn hiển thị (tuỳ chọn)'),
              hintText: tr('vd. KH:, Số HĐ:, Đơn hàng:'),
              border: OutlineInputBorder(),
              helperText: tr('Để trống = chỉ in giá trị'),
            ),
            onChanged: (v) => onChanged(block.copyWith(
              label: v.trim().isEmpty ? null : v,
              clearLabel: v.trim().isEmpty,
            )),
          ),
          if (block.field == 'Ten_Hang_Hoa') ...[
            const SizedBox(height: 8),
            Text(
              tr('Tem: tên chiếm ~3/4 khổ, SL góc phải. Ghi chú in trong ().'),
              style: const TextStyle(fontSize: 11, color: SboxColors.textSecondary),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Số lượng')),
              value: block.showsLineField('So_Luong'),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(_withLineField(block, 'So_Luong', v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Đơn vị tính')),
              value: block.showsLineField('Don_Vi_Tinh'),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(_withLineField(block, 'Don_Vi_Tinh', v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Ghi chú (trong ngoặc)')),
              value: block.showsLineField('Ghi_Chu'),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(_withLineField(block, 'Ghi_Chu', v)),
            ),
          ],
        ],
        if (block.type == PosPrintBlockType.pair) ...[
          _tokenField('Trái', block.leftField, (v) => onChanged(block.copyWith(leftField: v))),
          const SizedBox(height: 8),
          TextField(
            readOnly: readOnly,
            controller: _leftLabelCtrl,
            decoration: InputDecoration(
              labelText: tr('Nhãn bên trái'),
              hintText: tr('vd. Số HĐ:'),
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) {
              final key = block.leftField ?? '';
              if (key.isEmpty) return;
              onChanged(block.copyWith(
                fieldLabels: _mergeFieldLabels({key: v}),
              ));
            },
          ),
          const SizedBox(height: 12),
          _tokenField('Phải', block.rightField, (v) => onChanged(block.copyWith(rightField: v))),
          const SizedBox(height: 8),
          TextField(
            readOnly: readOnly,
            controller: _rightLabelCtrl,
            decoration: InputDecoration(
              labelText: tr('Nhãn bên phải'),
              hintText: tr('vd. Ngày:'),
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) {
              final key = block.rightField ?? '';
              if (key.isEmpty) return;
              onChanged(block.copyWith(
                fieldLabels: _mergeFieldLabels({key: v}),
              ));
            },
          ),
        ],
        if (block.type == PosPrintBlockType.totals)
          ..._totalsEditor(block, readOnly),
        if (block.type == PosPrintBlockType.lineItems) ...[
          if (!PosPrintPaperSizes.isLabelDoc(widget.documentType ?? '') &&
              !PosPrintPaperSizes.isLabelSize(widget.paperSize))
            PosPrintItemTableEditor(
              block: block,
              paperSize: widget.paperSize,
              documentType: widget.documentType,
              onChanged: onChanged,
              readOnly: readOnly,
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Tùy chọn cột hàng')),
            subtitle: Text(
              tr('Tên hàng luôn in. Bật từng mục: số lượng, ĐVT, đơn giá, ghi chú'),
            ),
            value: block.usesCustomLineFields,
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(
                      fields: v ? const ['Ten_Hang_Hoa'] : null,
                      clearFields: !v,
                      showColumnHeader: v ? false : block.showColumnHeader,
                    )),
          ),
          if (block.usesCustomLineFields) ...[
            const SizedBox(height: 4),
            Text(tr('Hiện trên mỗi dòng'),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(tr('Số lượng')),
              value: block.showsLineField('So_Luong'),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(_withLineField(block, 'So_Luong', v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(tr('Đơn vị tính')),
              value: block.showsLineField('Don_Vi_Tinh'),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(_withLineField(block, 'Don_Vi_Tinh', v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(tr('Đơn giá')),
              value: block.showsLineField('Don_Gia'),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(_withLineField(block, 'Don_Gia', v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(tr('Ghi chú / topping')),
              value: block.showsLineField('Ghi_Chu'),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(_withLineField(block, 'Ghi_Chu', v)),
            ),
          ],
          if (!block.usesCustomLineFields) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Hiện tiêu đề cột')),
            subtitle: Text(tr('Tên hàng / SL / Đơn giá / Thanh toán — chỉnh riêng cỡ chữ, đậm')),
            value: block.showColumnHeader,
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(
                      showColumnHeader: v,
                      rightStyle: v
                          ? (block.rightStyle ??
                              block.style.copyWith(
                                fontSize: (block.style.fontSize - 4).clamp(14, 48),
                                bold: false,
                              ))
                          : block.rightStyle,
                    )),
          ),
          if (block.showColumnHeader) ...[
            const SizedBox(height: 8),
            Text(tr(
                'Cỡ chữ tiêu đề cột: ${(block.rightStyle ?? block.style).fontSize.toInt()}')),
            Slider(
              value: (block.rightStyle ?? block.style).fontSize.clamp(14, 48),
              min: 14,
              max: 48,
              divisions: 17,
              label: (block.rightStyle ?? block.style).fontSize.toInt().toString(),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(block.copyWith(
                        rightStyle: (block.rightStyle ?? block.style)
                            .copyWith(fontSize: v),
                      )),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Tiêu đề cột in đậm')),
              subtitle: Text(tr('Không ảnh hưởng cỡ / đậm của từng hàng hóa')),
              value: (block.rightStyle ?? block.style).bold,
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(block.copyWith(
                        rightStyle: (block.rightStyle ?? block.style)
                            .copyWith(bold: v),
                      )),
            ),
            const SizedBox(height: 8),
            ..._colKeys.map((key) {
              final def = PosPrintTemplateCompiler.defaultColumnLabels[key] ?? key;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  readOnly: readOnly,
                  controller: _colLabelCtrls[key],
                  decoration: InputDecoration(
                    labelText: tr(def),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    final labels = _mergeFieldLabels({key: v});
                    // Đồng bộ nhãn totals đã tùy chỉnh
                    for (final tk in _totalKeys) {
                      final t = _totalLabelCtrls[tk]?.text.trim() ?? '';
                      final d = PosPrintTemplateCompiler.defaultTotalLabels[tk] ?? tk;
                      if (t.isNotEmpty && t != d) labels[tk] = t;
                    }
                    onChanged(block.copyWith(
                      fieldLabels: labels,
                      clearFieldLabels: labels.isEmpty,
                    ));
                  },
                ),
              );
            }),
          ],
          ],
        ],
        if (block.type == PosPrintBlockType.barcode) ...[
          SegmentedButton<bool>(
            segments: [
              ButtonSegment(value: false, icon: const Icon(Icons.view_week, size: 16), label: Text(tr('Mã vạch'))),
              ButtonSegment(value: true, icon: const Icon(Icons.qr_code_2, size: 16), label: Text(tr('Mã QR'))),
            ],
            selected: {block.barcodeQr},
            onSelectionChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(barcodeQr: v.first)),
          ),
          const SizedBox(height: 12),
          TextField(
            readOnly: readOnly,
            controller: _codeCtrl,
            minLines: 1,
            maxLines: block.barcodeQr ? 4 : 1,
            decoration: InputDecoration(
              labelText: tr('Nội dung mã tự soạn (tuỳ chọn)'),
              hintText: tr(block.barcodeQr
                  ? 'vd. https://shop.vn/sp/{Ma_Hang} hoặc {Ten_Hang_Hoa}\n{Thong_So}'
                  : 'vd. {Ma_Hang}-{Kich_Thuoc}'),
              helperText: tr('Trống = lấy theo «Nguồn mã» bên dưới. Chèn trường bằng {Ten_Truong}.'),
              helperMaxLines: 2,
              border: const OutlineInputBorder(),
            ),
            onChanged: (v) => onChanged(block.copyWith(
              codeContent: v,
              clearCodeContent: v.trim().isEmpty,
            )),
          ),
          const SizedBox(height: 8),
          _tokenField(
            'Chèn trường vào nội dung',
            null,
            (v) {
              final sel = _codeCtrl.selection;
              final t = _codeCtrl.text;
              final at = sel.isValid ? sel.end : t.length;
              final next = '${t.substring(0, at)}{$v}${t.substring(at)}';
              _codeCtrl.value = TextEditingValue(
                text: next,
                selection: TextSelection.collapsed(offset: at + v.length + 2),
              );
              onChanged(block.copyWith(codeContent: next));
            },
          ),
          const SizedBox(height: 12),
          _tokenField(
            'Nguồn mã (khi không tự soạn)',
            block.field ?? 'Ma_Vach',
            (v) => onChanged(block.copyWith(field: v)),
          ),
          const SizedBox(height: 12),
          Text(tr(block.barcodeQr
              ? 'Cỡ QR: ${block.barcodeHeight} (120 = lấp hết phần trống của tem)'
              : 'Chiều cao vạch: ${block.barcodeHeight}')),
          Slider(
            value: block.barcodeHeight.clamp(40, 120).toDouble(),
            min: 40,
            max: 120,
            divisions: 8,
            label: '${block.barcodeHeight}',
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(barcodeHeight: v.round())),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(block.barcodeQr ? 'In nội dung dưới QR' : 'Hiện chữ mã dưới barcode')),
            value: block.barcodeShowText,
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(barcodeShowText: v)),
          ),
        ],
        if (block.type == PosPrintBlockType.vietQr) ...[
          DropdownButtonFormField<PosPrintQrPlacement>(
            value: block.qrPlacement,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: tr('Vị trí so với tổng cộng'),
              border: OutlineInputBorder(),
            ),
            items: [
              DropdownMenuItem(
                value: PosPrintQrPlacement.aboveTotals,
                child: Text(tr('Trên tổng cộng')),
              ),
              DropdownMenuItem(
                value: PosPrintQrPlacement.belowTotals,
                child: Text(tr('Dưới tổng cộng')),
              ),
              DropdownMenuItem(
                value: PosPrintQrPlacement.custom,
                child: Text(tr('Tùy chỉnh (kéo thả khối)')),
              ),
            ],
            onChanged: readOnly
                ? null
                : (v) {
                    if (v != null) onChanged(block.copyWith(qrPlacement: v));
                  },
          ),
          const SizedBox(height: 12),
          // Cùng khoảng với trình biên dịch mẫu — mẫu cũ lưu 160 vẫn in ở cỡ 300.
          Text(tr('Kích thước QR: ${block.qrSize.clamp(300, 400)}px')),
          Slider(
            value: block.qrSize.clamp(300, 400).toDouble(),
            min: 300,
            max: 400,
            divisions: 5,
            label: '${block.qrSize.clamp(300, 400)}px',
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(qrSize: v.round())),
          ),
          TextField(
            readOnly: readOnly,
            controller: _qrTitleCtrl,
            decoration: InputDecoration(
              labelText: tr('Dòng trên mã QR (tuỳ chọn)'),
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => onChanged(
              block.copyWith(
                qrTitle: v.trim().isEmpty ? null : v,
                clearQrTitle: v.trim().isEmpty,
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            readOnly: readOnly,
            controller: _qrCaptionCtrl,
            decoration: InputDecoration(
              labelText: tr('Dòng dưới mã QR'),
              hintText: tr('Quét VietQR thanh toán'),
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => onChanged(block.copyWith(qrCaption: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Hiện số tiền dưới QR')),
            value: block.qrShowAmount,
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(qrShowAmount: v)),
          ),
        ],
        if (block.type == PosPrintBlockType.image) ...[
          const SizedBox(height: 12),
          PosPrintImageBlockEditor(
            block: block,
            paperSize: widget.paperSize,
            readOnly: readOnly,
            onChanged: onChanged,
          ),
        ],
        if (block.type != PosPrintBlockType.divider &&
            block.type != PosPrintBlockType.vietQr &&
            block.type != PosPrintBlockType.barcode &&
            block.type != PosPrintBlockType.image &&
            block.type != PosPrintBlockType.spacer) ...[
          const SizedBox(height: 16),
          if (block.type == PosPrintBlockType.lineItems ||
              block.type == PosPrintBlockType.lineItemsKitchen ||
              block.type == PosPrintBlockType.totals)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                tr(block.type == PosPrintBlockType.lineItems
                    ? 'Cỡ chữ / đậm bên dưới áp dụng cho từng hàng hóa — tiêu đề cột chỉnh riêng phía trên'
                    : 'Áp dụng cho toàn bộ dòng trong bảng in'),
                style: TextStyle(fontSize: 12, color: PosTheme.textSecondary),
              ),
            ),
          Text(tr(block.type == PosPrintBlockType.lineItems
              ? 'Cỡ chữ hàng hóa: ${block.style.fontSize.toInt()}'
              : 'Cỡ chữ: ${block.style.fontSize.toInt()}')),
          Slider(
            value: block.style.fontSize.clamp(kPosPrintMinFont, kPosPrintMaxFont),
            min: kPosPrintMinFont,
            max: kPosPrintMaxFont,
            divisions: ((kPosPrintMaxFont - kPosPrintMinFont) / 2).round(),
            label: block.style.fontSize.toInt().toString(),
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(style: block.style.copyWith(fontSize: v.roundToDouble()))),
          ),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final p in kPosPrintFontPresets)
              ChoiceChip(
                label: Text('${tr(p.$1)} ${p.$2.toInt()}', style: const TextStyle(fontSize: 12)),
                selected: block.style.fontSize == p.$2,
                onSelected: readOnly
                    ? null
                    : (_) => onChanged(block.copyWith(style: block.style.copyWith(fontSize: p.$2))),
              ),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('In chữ HOA')),
            value: block.style.uppercase,
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(style: block.style.copyWith(uppercase: v))),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(block.type == PosPrintBlockType.lineItems
                ? 'Hàng hóa in đậm'
                : 'In đậm')),
            value: block.style.bold,
            onChanged: readOnly
                ? null
                : (v) => onChanged(block.copyWith(style: block.style.copyWith(bold: v))),
          ),
          if (block.type == PosPrintBlockType.totals) ...[
            const SizedBox(height: 8),
            Text(tr(
                'Cỡ chữ Tổng cộng: ${(block.rightStyle ?? block.style).fontSize.toInt()}')),
            Slider(
              value: (block.rightStyle ?? block.style).fontSize.clamp(14, 48),
              min: 14,
              max: 48,
              divisions: 17,
              label: (block.rightStyle ?? block.style).fontSize.toInt().toString(),
              onChanged: readOnly
                  ? null
                  : (v) => onChanged(block.copyWith(
                        rightStyle: (block.rightStyle ?? block.style)
                            .copyWith(fontSize: v),
                      )),
            ),
          ],
          if (block.type != PosPrintBlockType.lineItems &&
              block.type != PosPrintBlockType.lineItemsKitchen &&
              block.type != PosPrintBlockType.totals) ...[
            const SizedBox(height: 4),
            Text(tr('Căn lề'), style: TextStyle(fontWeight: FontWeight.w500)),
            const SizedBox(height: 8),
            SegmentedButton<PosPrintTextAlign>(
              segments: const [
                ButtonSegment(value: PosPrintTextAlign.left, icon: Icon(Icons.format_align_left, size: 18)),
                ButtonSegment(value: PosPrintTextAlign.center, icon: Icon(Icons.format_align_center, size: 18)),
                ButtonSegment(value: PosPrintTextAlign.right, icon: Icon(Icons.format_align_right, size: 18)),
              ],
              selected: {block.style.align},
              onSelectionChanged: readOnly
                  ? null
                  : (s) => onChanged(block.copyWith(style: block.style.copyWith(align: s.first))),
            ),
          ],
        ],
        if (block.type == PosPrintBlockType.divider) ...[
          const SizedBox(height: 8),
          Text(
            tr('Đường kẻ ngang đặc, bằng chiều rộng khổ giấy (không dùng =====).'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate700),
          ),
        ],
        if (block.type == PosPrintBlockType.spacer) ...[
          const SizedBox(height: 12),
          Text(tr('Chiều cao khoảng trống: ${(block.height / posPrintDotsPerMm(widget.paperSize)).toStringAsFixed(1)} mm')),
          Slider(
            value: block.height.clamp(4, 160),
            min: 4,
            max: 160,
            divisions: 39,
            onChanged: readOnly ? null : (v) => onChanged(block.copyWith(height: v.roundToDouble())),
          ),
        ],
        if (block.type != PosPrintBlockType.vietQr &&
            block.type != PosPrintBlockType.barcode &&
            block.type != PosPrintBlockType.spacer) ...[
          const Divider(height: 28),
          PosPrintLayoutEditor(
            block: block,
            paperSize: widget.paperSize,
            readOnly: readOnly,
            onChanged: onChanged,
          ),
        ],
        const SizedBox(height: 24),
      ],
    );
  }

  List<Widget> _totalsEditor(PosPrintBlock block, bool readOnly) {
    final selectedKeys = List<String>.from(block.fields ?? const []);
    final unselectedKeys =
        _totalKeys.where((k) => !selectedKeys.contains(k)).toList();

    Widget totalRow(String key, {required bool selected}) {
      final def = PosPrintTemplateCompiler.defaultTotalLabels[key] ?? key;
      final idx = selectedKeys.indexOf(key);
      final ctrl = _totalLabelCtrls.putIfAbsent(
        key,
        () => TextEditingController(
          text: block.fieldLabels?[key] ?? def,
        ),
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: selected,
              onChanged: readOnly
                  ? null
                  : (v) {
                      final cur = List<String>.from(block.fields ?? const []);
                      if (v == true) {
                        if (!cur.contains(key)) cur.add(key);
                      } else {
                        cur.remove(key);
                      }
                      _emitTotalsFields(cur);
                    },
            ),
            Expanded(
              child: selected
                  ? TextField(
                      readOnly: readOnly,
                      controller: ctrl,
                      decoration: InputDecoration(
                        labelText: tr(def),
                        isDense: true,
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) {
                        _emitTotalsFields(
                          List<String>.from(block.fields ?? const []),
                        );
                      },
                    )
                  : Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(tr(def), style: const TextStyle(fontSize: 14)),
                    ),
            ),
            if (selected && !readOnly) ...[
              IconButton(
                tooltip: tr('Lên'),
                visualDensity: VisualDensity.compact,
                onPressed: idx <= 0 ? null : () => _moveTotalField(key, -1),
                icon: const Icon(Icons.arrow_upward, size: 18),
              ),
              IconButton(
                tooltip: tr('Xuống'),
                visualDensity: VisualDensity.compact,
                onPressed: idx < 0 || idx >= selectedKeys.length - 1
                    ? null
                    : () => _moveTotalField(key, 1),
                icon: const Icon(Icons.arrow_downward, size: 18),
              ),
            ],
          ],
        ),
      );
    }

    return [
      Text(tr('Dòng tổng & nhãn hiển thị'),
          style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Text(
        tr('Thêm trường, sửa nhãn, đưa lên/xuống. Số 0 không in ra giấy.'),
        style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
      ),
      const SizedBox(height: 8),
      for (final key in selectedKeys) totalRow(key, selected: true),
      if (unselectedKeys.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(tr('Thêm trường dữ liệu'),
            style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        for (final key in unselectedKeys) totalRow(key, selected: false),
      ],
    ];
  }

  Widget _tokenField(String label, String? value, ValueChanged<String> onField) {
    final tokenEntries = <(String, String)>[
      // Tem cân: trường riêng lên đầu (khối lượng, đơn giá/kg, thành tiền, ngày giờ in, HSD…).
      if (widget.documentType == PosPrintDocumentTypes.scaleLabel) ...PosPrintTokens.scaleLabel,
      // Tem thông số / tự soạn: trường thông số hàng lên đầu.
      if (widget.documentType == PosPrintDocumentTypes.specLabel ||
          widget.documentType == PosPrintDocumentTypes.barcodeLabel)
        ...PosPrintTokens.specLabel,
      ...PosPrintTokens.store,
      ...PosPrintTokens.order,
      ...PosPrintTokens.customer,
      ...PosPrintTokens.line,
      ...PosPrintTokens.label,
      ...PosPrintTokens.totals,
      ('SDT', 'SĐT'),
      ('Gio', 'Giờ'),
    ];
    final tokens = tokenEntries.map((e) => e.$1).toSet().toList();
    // Nhãn đầu tiên thắng (tem cân: «Mã cân (EAN-13)», «Thành tiền»… không bị nhãn chung ghi đè).
    final labels = <String, String>{};
    for (final e in tokenEntries) {
      labels.putIfAbsent(e.$1, () => e.$2);
    }
    // value null: ô chọn để chèn (không giữ lựa chọn) — chọn lại cùng trường vẫn chèn được.
    final current = value == null ? null : (tokens.contains(value) ? value : tokens.first);
    return DropdownButtonFormField<String>(
      key: value == null ? UniqueKey() : null,
      value: current,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr(label),
        border: const OutlineInputBorder(),
        // Mã trường viết đủ ở dòng riêng — trước đây «Tên cửa hàng (Ten_Cua…» bị cụt trong ô hẹp.
        helperText: '{$current}',
        helperMaxLines: 2,
      ),
      itemHeight: null,
      selectedItemBuilder: (_) => [
        for (final t in tokens)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(tr(labels[t] ?? t), maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      items: tokens
          .map((t) => DropdownMenuItem(
                value: t,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr(labels[t] ?? t)),
                      Text('{$t}', style: const TextStyle(fontSize: 11, color: SboxColors.textSecondary)),
                    ],
                  ),
                ),
              ))
          .toList(),
      onChanged: widget.readOnly ? null : (v) => onField(v ?? tokens.first),
    );
  }

  static String _typeLabel(PosPrintBlockType t) => switch (t) {
        PosPrintBlockType.text => 'Văn bản',
        PosPrintBlockType.field => 'Trường dữ liệu',
        PosPrintBlockType.pair => 'Cặp nhãn — giá trị',
        PosPrintBlockType.divider => 'Đường kẻ',
        PosPrintBlockType.lineItems => 'Danh sách hàng hóa',
        PosPrintBlockType.lineItemsKitchen => 'Danh sách bếp',
        PosPrintBlockType.totals => 'Khối tổng tiền',
        PosPrintBlockType.spacer => 'Khoảng trống',
        PosPrintBlockType.vietQr => 'Mã VietQR thanh toán',
        PosPrintBlockType.image => 'Ảnh / logo',
        PosPrintBlockType.barcode => 'Mã vạch (barcode)',
      };
}

/// Tab / panel sửa mã JSON V2 hoặc HTML thuần.
class _SourceCodePanel extends StatefulWidget {
  const _SourceCodePanel({
    required this.template,
    required this.readOnly,
    required this.onApplyV2,
    this.onApplyLegacyHtml,
  });

  final PosPrintTemplateV2 template;
  final bool readOnly;
  final ValueChanged<PosPrintTemplateV2> onApplyV2;
  final ValueChanged<String>? onApplyLegacyHtml;

  @override
  State<_SourceCodePanel> createState() => _SourceCodePanelState();
}

class _SourceCodePanelState extends State<_SourceCodePanel>
    with SingleTickerProviderStateMixin {
  late TabController _tabs;
  late TextEditingController _jsonCtrl;
  late TextEditingController _htmlCtrl;
  String? _error;
  String? _info;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _jsonCtrl = TextEditingController(text: _prettyJson(widget.template));
    _htmlCtrl = TextEditingController(
      text: PosPrintTemplateCompiler.renderSamplePreview(widget.template),
    );
  }

  @override
  void didUpdateWidget(covariant _SourceCodePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.template != widget.template) {
      // Chỉ sync khi người dùng không đang gõ lệch (so khớp encode).
      final cur = _tryParseJson(_jsonCtrl.text);
      if (cur == null || cur.encode() != widget.template.encode()) {
        _jsonCtrl.text = _prettyJson(widget.template);
      }
      if (_tabs.index == 1) {
        _htmlCtrl.text =
            PosPrintTemplateCompiler.renderSamplePreview(widget.template);
      }
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _jsonCtrl.dispose();
    _htmlCtrl.dispose();
    super.dispose();
  }

  static String _prettyJson(PosPrintTemplateV2 t) {
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(t.toJson());
  }

  PosPrintTemplateV2? _tryParseJson(String raw) {
    var s = raw.trim();
    if (s.startsWith(kPosPrintTemplateV2Marker)) {
      s = s.substring(kPosPrintTemplateV2Marker.length).trim();
    }
    try {
      final map = jsonDecode(s);
      if (map is Map<String, dynamic>) {
        return PosPrintTemplateV2.fromJson(map);
      }
      if (map is Map) {
        return PosPrintTemplateV2.fromJson(Map<String, dynamic>.from(map));
      }
    } catch (_) {}
    return PosPrintTemplateV2Codec.tryParse(raw);
  }

  void _applyJson() {
    final parsed = _tryParseJson(_jsonCtrl.text);
    if (parsed == null) {
      setState(() {
        _error = 'JSON không hợp lệ. Kiểm tra cú pháp hoặc dùng mẫu V2.';
        _info = null;
      });
      return;
    }
    widget.onApplyV2(parsed);
    setState(() {
      _error = null;
      _info = 'Đã áp dụng JSON V2 vào mẫu in.';
      _htmlCtrl.text = PosPrintTemplateCompiler.renderSamplePreview(parsed);
    });
  }

  void _applyLegacyHtml() {
    final html = _htmlCtrl.text.trim();
    if (html.isEmpty) {
      setState(() {
        _error = 'HTML trống.';
        _info = null;
      });
      return;
    }
    if (widget.onApplyLegacyHtml == null) {
      setState(() {
        _error = 'Màn hình hiện tại không hỗ trợ lưu HTML thuần.';
        _info = null;
      });
      return;
    }
    widget.onApplyLegacyHtml!(html);
    setState(() {
      _error = null;
      _info =
          'Đã chuyển sang HTML thuần. In nhiệt Sunmi/ESC nên dùng JSON V2; HTML phù hợp in trình duyệt / A4.';
    });
  }

  void _refreshCompiledHtml() {
    setState(() {
      _htmlCtrl.text =
          PosPrintTemplateCompiler.renderSamplePreview(widget.template);
      _info = 'Đã làm mới HTML biên dịch từ khối hiện tại.';
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.white,
          child: TabBar(
            controller: _tabs,
            labelColor: PosTheme.edgeBlue,
            unselectedLabelColor: PosTheme.textSecondary,
            tabs: [
              Tab(text: tr('JSON V2')),
              Tab(text: tr('HTML')),
            ],
          ),
        ),
        if (_error != null)
          Material(
            color: SboxColors.dangerSoft,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(tr(_error!), style: const TextStyle(color: SboxColors.dangerText, fontSize: 13)),
            ),
          ),
        if (_info != null)
          Material(
            color: SboxColors.successSoft,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(tr(_info!), style: const TextStyle(color: SboxColors.successText, fontSize: 13)),
            ),
          ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _buildJsonTab(),
              _buildHtmlTab(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildJsonTab() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Sửa cấu trúc mẫu (blocks, fieldLabels, style). Marker <!--POS_TEMPLATE_V2--> tự thêm khi lưu.'),
            style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              readOnly: widget.readOnly,
              controller: _jsonCtrl,
              maxLines: null,
              expands: true,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.35),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.all(12),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!widget.readOnly)
                FilledButton.icon(
                  onPressed: _applyJson,
                  icon: const Icon(Icons.check, size: 18),
                  label: Text(tr('Áp dụng JSON')),
                ),
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _jsonCtrl.text));
                  setState(() {
                    _info = 'Đã copy JSON.';
                    _error = null;
                  });
                },
                icon: const Icon(Icons.copy, size: 18),
                label: Text(tr('Copy')),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() {
                    _jsonCtrl.text = _prettyJson(widget.template);
                    _error = null;
                    _info = 'Đã khôi phục từ mẫu hiện tại.';
                  });
                },
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(tr('Tải lại')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHtmlTab() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('HTML biên dịch (xem/sửa). Token: {Ma_Don_Hang}, {Tong_Cong}… · vòng hàng: <!--BEGIN_ITEMS-->…<!--END_ITEMS-->'),
            style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              readOnly: widget.readOnly,
              controller: _htmlCtrl,
              maxLines: null,
              expands: true,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.35),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.all(12),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _refreshCompiledHtml,
                icon: const Icon(Icons.sync, size: 18),
                label: Text(tr('Từ khối V2')),
              ),
              if (!widget.readOnly && widget.onApplyLegacyHtml != null)
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: SboxColors.warningText),
                  onPressed: _applyLegacyHtml,
                  icon: const Icon(Icons.html, size: 18),
                  label: Text(tr('Lưu HTML thuần')),
                ),
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _htmlCtrl.text));
                  setState(() {
                    _info = 'Đã copy HTML.';
                    _error = null;
                  });
                },
                icon: const Icon(Icons.copy, size: 18),
                label: Text(tr('Copy')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
