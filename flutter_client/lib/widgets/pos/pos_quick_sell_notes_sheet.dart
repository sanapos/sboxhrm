import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/pos_quick_sell_note.dart';
import '../../services/api_service.dart';
import '../../utils/pos_qty_rules.dart';
import '../notification_overlay.dart';
import 'pos_quick_sell_note_editor.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';

/// Một món đang có trên giỏ — dùng để lưu giỏ hiện tại thành mục sổ tay.
class PosQuickSellCartItem {
  const PosQuickSellCartItem({
    required this.productId,
    required this.productName,
    required this.qty,
    this.price = 0,
    this.variantId,
    this.unitId,
    this.variantName,
    this.unitName,
  });

  final String productId;
  final String productName;
  final double qty;
  final double price;

  /// Loại hàng / đơn vị của dòng giỏ — lưu cùng món, bấm sổ ra đúng «Thùng», đúng «Size L».
  final String? variantId;
  final String? unitId;
  final String? variantName;
  final String? unitName;
}

/// Sổ tay bán hàng nhanh: danh sách mục đã lưu, bấm một mục là cả danh sách món vào giỏ.
/// Trả về mục được chọn (null = đóng mà không chọn).
class PosQuickSellNotesSheet extends StatefulWidget {
  const PosQuickSellNotesSheet({
    super.key,
    required this.api,
    this.cartItems = const [],
    this.canCreate = true,
    this.canEdit = true,
    this.canDelete = true,
    this.loadNotes,
  });

  final ApiService api;

  /// Chỉ dùng cho test: thay lời gọi API đọc danh sách sổ tay.
  final Future<Map<String, dynamic>> Function()? loadNotes;

  /// Giỏ hiện tại — có món thì hiện nút «Lưu giỏ này thành sổ».
  final List<PosQuickSellCartItem> cartItems;

  /// Tài khoản được tạo sổ tay mới (quyền Thêm «Bán hàng»).
  final bool canCreate;

  /// Tài khoản được sửa sổ tay (quyền Sửa «Bán hàng»).
  final bool canEdit;

  /// Tài khoản được xóa sổ tay (máy chủ đòi quyền Xóa «Bán hàng» — thu ngân / phục vụ mặc định không có).
  final bool canDelete;

  static Future<PosQuickSellNote?> show(
    BuildContext context, {
    required ApiService api,
    List<PosQuickSellCartItem> cartItems = const [],
    bool canCreate = true,
    bool canEdit = true,
    bool canDelete = true,
    Future<Map<String, dynamic>> Function()? loadNotes,
  }) {
    return showModalBottomSheet<PosQuickSellNote>(
      context: context,
      isScrollControlled: true,
      // Vuốt tìm mục mà bảng trôi theo tay rồi đóng mất — chỉ đóng bằng nút X hoặc chạm ra ngoài.
      enableDrag: false,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 960),
      builder: (_) => PosQuickSellNotesSheet(
        api: api,
        cartItems: cartItems,
        canCreate: canCreate,
        canEdit: canEdit,
        canDelete: canDelete,
        loadNotes: loadNotes,
      ),
    );
  }

  @override
  State<PosQuickSellNotesSheet> createState() => _PosQuickSellNotesSheetState();
}

class _PosQuickSellNotesSheetState extends State<PosQuickSellNotesSheet> {
  final _money = NumberFormat('#,###', 'vi_VN');
  bool _loading = true;
  bool _saving = false;
  String? _error;
  List<PosQuickSellNote> _notes = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final res = await (widget.loadNotes ?? widget.api.getPosQuickSellNotes)();
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      setState(() {
        _loading = false;
        _error = (res['message'] ?? 'Không tải được sổ tay').toString();
      });
      return;
    }
    final data = res['data'];
    setState(() {
      _loading = false;
      _notes = data is List
          ? data
              .whereType<Map>()
              .map((e) => PosQuickSellNote.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : <PosQuickSellNote>[];
    });
  }

  Future<void> _saveCartAsNote() async {
    final items = widget.cartItems;
    if (items.isEmpty) return;
    // Giỏ có 2 dòng cùng món + loại + đơn vị (khác topping / ghi chú) → gộp số lượng. Khác loại / đơn vị là món
    // riêng: trước đây «Trà sữa L» + «Trà sữa M» thành «Trà sữa ×2», «Bia thùng» bấm lại ra lon.
    final merged = <String, PosQuickSellNoteItem>{};
    for (final c in items) {
      final item = PosQuickSellNoteItem(
        productId: c.productId,
        productName: c.productName,
        qty: c.qty <= 0 ? 1 : c.qty,
        price: c.price,
        variantId: c.variantId,
        unitId: c.unitId,
        variantName: c.variantName,
        unitName: c.unitName,
      );
      final old = merged[item.mergeKey];
      merged[item.mergeKey] = old == null ? item : old.copyWith(qty: old.qty + item.qty);
    }
    final draft = PosQuickSellNote(name: '', items: merged.values.toList());
    await _editAndSave(draft, title: 'Lưu giỏ này thành sổ', unsaved: true);
  }

  Future<void> _createEmpty() =>
      _editAndSave(const PosQuickSellNote(name: '', items: []), title: 'Thêm mục sổ tay');

  Future<void> _edit(PosQuickSellNote note) => _editAndSave(note, title: 'Sửa mục sổ tay');

  /// Lưu lỗi (mất mạng, máy chủ từ chối) thì mở lại đúng bản đang soạn, không bắt chọn lại cả danh sách món.
  Future<void> _editAndSave(PosQuickSellNote note,
      {required String title, bool unsaved = false}) async {
    PosQuickSellNote? draft = note;
    while (draft != null && mounted) {
      draft = await PosQuickSellNoteEditor.show(
        context,
        api: widget.api,
        note: draft,
        title: title,
        unsaved: unsaved,
      );
      if (draft == null || !mounted || await _persist(draft)) return;
      unsaved = true;
    }
  }

  /// false = máy chủ chưa lưu.
  Future<bool> _persist(PosQuickSellNote note) async {
    setState(() => _saving = true);
    final body = note.toUpsertJson();
    final res = note.id.isEmpty
        ? await widget.api.createPosQuickSellNote(body)
        : await widget.api.updatePosQuickSellNote(note.id, body);
    if (!mounted) return true;
    setState(() => _saving = false);
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: tr('Không lưu được'),
        message: (res['message'] ?? 'Kiểm tra kết nối rồi thử lại.').toString(),
      );
      return false;
    }
    NotificationOverlayManager().showSuccess(
      title: tr('Đã lưu sổ tay'),
      message: note.name,
    );
    await _load();
    return true;
  }

  Future<void> _delete(PosQuickSellNote note) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa mục sổ tay?')),
        content: Text(tr('«${note.name}» sẽ bị xóa khỏi sổ tay. Món trong danh mục không bị ảnh hưởng.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SboxColors.dangerText),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    final res = await widget.api.deletePosQuickSellNote(note.id);
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: tr('Không xóa được'),
        message: (res['message'] ?? 'Kiểm tra kết nối rồi thử lại.').toString(),
      );
      return;
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(minHeight: height * 0.5, maxHeight: height * 0.9),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          // Ít mục: danh sách ở trên, hàng nút vẫn nằm sát đáy bảng.
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _header(),
                  if (_saving) const LinearProgressIndicator(minHeight: 2),
                  Flexible(child: _body()),
                ],
              ),
            ),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        children: [
          const Icon(Icons.menu_book_outlined, size: 20, color: PosTheme.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tr('Sổ tay bán nhanh'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                Text(
                  tr('Bấm một mục để thêm cả danh sách món vào đơn'),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: tr('Đóng'),
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr(_error!), textAlign: TextAlign.center,
                style: TextStyle(color: SboxColors.dangerText)),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(tr('Thử lại')),
            ),
          ],
        ),
      );
    }
    if (_notes.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_book_outlined, size: 40, color: SboxColors.slate400),
            const SizedBox(height: 10),
            Text(
              tr('Chưa có mục nào'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              tr('Gom những món hay bán cùng nhau thành một mục rồi đặt tên chung. Lần sau bấm một cái là cả danh sách vào đơn.'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: SboxColors.slate600),
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth >= 640 ? 2 : 1;
        return ListView.separated(
          shrinkWrap: true,
          physics: const PosSteadyScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          itemCount: (_notes.length / columns).ceil(),
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, row) {
            final first = row * columns;
            if (columns == 1) return _noteCard(_notes[first]);
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _noteCard(_notes[first])),
                  const SizedBox(width: 8),
                  Expanded(
                    child: first + 1 < _notes.length
                        ? _noteCard(_notes[first + 1])
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _noteCard(PosQuickSellNote note) {
    final empty = note.items.isEmpty;
    final summary = note.items
        .map((i) => '${i.displayName}${i.qty > 1 ? ' ×${PosQtyRules.format(i.qty)}' : ''}')
        .join(', ');
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: empty ? null : () => Navigator.pop(context, note),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: PosTheme.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      note.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                    if ((note.description ?? '').isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        note.description!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      empty ? tr('Chưa có món — bấm ⋮ để thêm') : summary,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: empty ? SboxColors.dangerText : SboxColors.slate700,
                      ),
                    ),
                    if (!empty) ...[
                      const SizedBox(height: 4),
                      Text(
                        tr('${note.items.length} món · ${PosQtyRules.format(note.totalQty)} phần'
                            '${note.estimatedTotal > 0 ? ' · tạm tính ${_money.format(note.estimatedTotal)}đ' : ''}'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: SboxColors.slate500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.canEdit || widget.canDelete)
                PopupMenuButton<String>(
                  tooltip: tr('Tùy chọn'),
                  icon: const Icon(Icons.more_vert, size: 20),
                  onSelected: (v) {
                    if (v == 'edit') _edit(note);
                    if (v == 'delete') _delete(note);
                  },
                  itemBuilder: (_) => [
                    if (widget.canEdit) PopupMenuItem(value: 'edit', child: Text(tr('Sửa'))),
                    if (widget.canDelete) PopupMenuItem(value: 'delete', child: Text(tr('Xóa'))),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _footer() {
    if (!widget.canCreate) return const SizedBox.shrink();
    final hasCart = widget.cartItems.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _saving ? null : _createEmpty,
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Mục mới')),
            ),
          ),
          if (hasCart) ...[
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                onPressed: _saving ? null : _saveCartAsNote,
                icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                label: Text(tr('Lưu giỏ này')),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
