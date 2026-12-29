import 'package:flutter/material.dart';
import 'package:sbox_pos/theme/sbox_tokens.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_tr.dart';
import '../pos/pos_vnd_thousands_formatter.dart';
import '../sbox/sbox_ui.dart';
import 'settings_anchor.dart';

/// Chặn rời trang thiết lập khi còn thay đổi chưa lưu (nút back của Thiết lập SBOX, chuyển mục).
class SettingsLeaveGuard {
  SettingsLeaveGuard._();

  static Future<bool> Function()? _confirm;

  static void set(Future<bool> Function()? confirm) => _confirm = confirm;

  static bool get active => _confirm != null;

  /// Thiết lập SBOX mở thành trang riêng tự xử lý nút Back của máy (hỏi qua [canLeave] rồi về danh sách)
  /// — trang con không hỏi lần nữa.
  static bool hostHandlesBack = false;

  /// true = được rời trang.
  static Future<bool> canLeave() async {
    final f = _confirm;
    if (f == null) return true;
    final ok = await f();
    if (ok) _confirm = null;
    return ok;
  }
}

/// Khung chuẩn cho mọi trang thiết lập: tiêu đề + mô tả, các khối, thanh «Lưu» cố định khi có thay đổi,
/// hỏi trước khi rời trang chưa lưu, nút khôi phục mặc định (tùy chọn).
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.icon,
    this.dirty = false,
    this.saving = false,
    this.loading = false,
    this.error,
    this.onRetry,
    this.onSave,
    this.onDiscard,
    this.onResetDefaults,
    this.headerActions = const [],
    this.maxWidth = 920,
    this.autoSave = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final List<Widget> children;
  final bool dirty;
  final bool saving;
  final bool loading;
  final String? error;
  final VoidCallback? onRetry;
  final VoidCallback? onSave;
  final VoidCallback? onDiscard;
  final VoidCallback? onResetDefaults;
  final List<Widget> headerActions;
  final double maxWidth;

  /// Trang gạt công tắc là lưu ngay (không có thanh «Lưu»): ghi rõ ở đầu trang để khách khỏi đi tìm nút Lưu.
  final bool autoSave;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncGuard();
  }

  /// Bàn phím bật / tắt → dựng lại để ẩn / hiện thanh Lưu.
  @override
  void didChangeMetrics() {
    if (mounted && widget.dirty) setState(() {});
  }

  @override
  void didUpdateWidget(covariant SettingsPage old) {
    super.didUpdateWidget(old);
    if (old.dirty != widget.dirty) _syncGuard();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (widget.dirty) SettingsLeaveGuard.set(null);
    super.dispose();
  }

  void _syncGuard() => SettingsLeaveGuard.set(widget.dirty ? _confirmLeave : null);

  Future<bool> _confirmLeave() async {
    if (!mounted) return true;
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Bỏ thay đổi chưa lưu?')),
        content: Text(tr('Các thay đổi trên trang «${widget.title}» chưa được lưu.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Ở lại'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Bỏ thay đổi'))),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _confirmReset() async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Khôi phục mặc định?')),
        content: Text(tr('Các giá trị trên trang sẽ về mặc định. Bấm «Lưu» để áp dụng.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Khôi phục'))),
        ],
      ),
    );
    if (r == true) widget.onResetDefaults?.call();
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.of(context).size.width < 640;
    Widget body;
    if (widget.loading) {
      body = const SboxLoading(message: 'Đang tải thiết lập…');
    } else if (widget.error != null) {
      body = SboxEmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Không tải được thiết lập',
        message: widget.error,
        action: widget.onRetry == null ? null : SboxButton.secondary(label: 'Thử lại', icon: Icons.refresh_rounded, onPressed: widget.onRetry),
      );
    } else {
      final iconOnlyActions = widget.headerActions.every((w) => w is IconButton || w is PopupMenuButton);
      // Điện thoại: tên trang đã ở thanh trên — không lặp tiêu đề / biểu tượng, chỉ mô tả ngắn + nút.
      final header = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (widget.icon != null && !narrow) ...[
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.brand50, borderRadius: BorderRadius.circular(12)),
            child: Icon(widget.icon, color: SboxColors.isBoss ? SboxColors.iconOnBox : SboxColors.brand600),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (!narrow)
              Text(tr(widget.title), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: SboxColors.slate900)),
            if (widget.subtitle != null)
              Text(tr(widget.subtitle!), style: TextStyle(color: SboxColors.slate500, fontSize: narrow ? 12.5 : null)),
            // Điện thoại: nút có chữ xuống dưới tiêu đề, không bóp tiêu đề thành cột hẹp.
            if (narrow && !iconOnlyActions && widget.headerActions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(spacing: 4, runSpacing: 4, children: widget.headerActions),
              ),
          ]),
        ),
        if (widget.autoSave)
          Padding(padding: const EdgeInsets.only(left: 8, top: 2), child: SettingsAutoSaveTag(saving: widget.saving)),
        if (!narrow || iconOnlyActions) ...widget.headerActions,
        if (widget.onResetDefaults != null)
          narrow
              ? IconButton(tooltip: tr('Khôi phục mặc định'), onPressed: _confirmReset, icon: const Icon(Icons.restart_alt_rounded))
              : TextButton.icon(onPressed: _confirmReset, icon: const Icon(Icons.restart_alt_rounded, size: 18), label: Text(tr('Khôi phục mặc định'))),
      ]);
      body = ListView(
        padding: EdgeInsets.fromLTRB(narrow ? 12 : 24, 16, narrow ? 12 : 24, 110),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: widget.maxWidth),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                header,
                const SizedBox(height: 16),
                for (final c in widget.children) ...[c, const SizedBox(height: 14)],
              ]),
            ),
          ),
        ],
      );
    }
    // Bàn phím đang mở: thanh Lưu nổi lên ngay trên bàn phím và che đúng ô đang gõ (ô cuối form,
    // vd «Điều khoản báo giá») → ẩn tạm, đóng bàn phím là hiện lại. Đọc từ View: Scaffold đã gỡ
    // inset bàn phím khỏi MediaQuery của thân trang nên viewInsetsOf ở đây luôn 0.
    final showBar = widget.dirty && View.of(context).viewInsets.bottom <= 0;
    return PopScope(
      canPop: !widget.dirty || SettingsLeaveGuard.hostHandlesBack,
      // Flutter 3.22 (A6): chưa có onPopInvokedWithResult.
      onPopInvoked: (didPop) async {
        if (didPop || !widget.dirty || SettingsLeaveGuard.hostHandlesBack) return;
        if (await _confirmLeave() && context.mounted) {
          SettingsLeaveGuard.set(null);
          Navigator.of(context).maybePop();
        }
      },
      child: ColoredBox(
        color: SboxColors.slate50,
        child: Stack(children: [
          Positioned.fill(child: body),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              ignoring: !showBar,
              child: ExcludeSemantics(
                excluding: !showBar,
                child: AnimatedSlide(
                  offset: showBar ? Offset.zero : const Offset(0, 1.2),
                  duration: const Duration(milliseconds: 180),
                  child: _saveBar(narrow),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _saveBar(bool narrow) => SafeArea(
        top: false,
        child: Container(
          margin: EdgeInsets.fromLTRB(narrow ? 8 : 24, 0, narrow ? 8 : 24, 12),
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
          decoration: BoxDecoration(
            color: SboxColors.slate900,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.18), blurRadius: 16, offset: const Offset(0, 4))],
          ),
          child: Row(children: [
            const Icon(Icons.edit_note_rounded, color: Colors.white70),
            const SizedBox(width: 10),
            Expanded(
              child: Text(tr('Có thay đổi chưa lưu'),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            ),
            if (widget.onDiscard != null)
              TextButton(
                onPressed: widget.saving ? null : widget.onDiscard,
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                child: Text(tr('Hủy')),
              ),
            const SizedBox(width: 6),
            SboxButton(label: 'Lưu', icon: Icons.check_rounded, loading: widget.saving, onPressed: widget.saving ? null : widget.onSave),
          ]),
        ),
      );
}

/// Một khối thiết lập: tiêu đề + mô tả + nội dung.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.icon,
    this.trailing,
    this.anchor,
    this.thisDevice = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final List<Widget> children;

  /// Mã để ô tìm kiếm mở tới đúng khối này (xem [SettingsAnchor]). Bỏ trống = tên khối.
  final String? anchor;

  /// Khối này chỉ lưu trên máy đang mở, máy khác không đổi theo.
  final bool thisDevice;

  @override
  Widget build(BuildContext context) => SettingsAnchor(anchor ?? title, child: _card(context));

  Widget _card(BuildContext context) {
    // Điện thoại: nút rộng (Lưu bản tin, Kiểm tra…) xuống dưới mô tả — để cùng hàng thì mô tả bị ép còn nửa bề ngang.
    final below = trailing != null &&
        MediaQuery.of(context).size.width < 640 &&
        !SettingsTile.isCompact(trailing!);
    return SboxCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        settingsSwitchLabel(trailing, Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (icon != null) ...[
            Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 20, color: SboxColors.brand600)),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(title), style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: SboxColors.slate900)),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(tr(subtitle!), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
                ),
              if (thisDevice) const Padding(padding: EdgeInsets.only(top: 6), child: SettingsDeviceTag()),
              if (below) Padding(padding: const EdgeInsets.only(top: 8), child: trailing!),
            ]),
          ),
          if (trailing != null && !below) trailing!,
        ])),
        const SizedBox(height: 6),
        ...children,
      ]),
    );
  }
}

/// «Tự lưu khi đổi» (→ «Đang lưu…» trong lúc gửi lên máy chủ): trang không có nút Lưu.
class SettingsAutoSaveTag extends StatelessWidget {
  const SettingsAutoSaveTag({super.key, this.saving = false});

  final bool saving;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        if (saving)
          const SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2))
        else
          const Icon(Icons.cloud_done_outlined, size: 16, color: SboxColors.slate400),
        const SizedBox(width: 5),
        Text(tr(saving ? 'Đang lưu…' : 'Tự lưu khi đổi'),
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.slate500)),
      ]);
}

/// Nhãn «Chỉ máy này»: thiết lập lưu trên máy đang mở, không đồng bộ sang máy khác của cửa hàng.
class SettingsDeviceTag extends StatelessWidget {
  const SettingsDeviceTag({super.key});

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.fromLTRB(7, 2, 9, 2),
          decoration: BoxDecoration(color: SboxColors.slate100, borderRadius: BorderRadius.circular(99)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.smartphone_rounded, size: 13, color: SboxColors.slate600),
            const SizedBox(width: 4),
            Text(tr('Chỉ máy này'), style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: SboxColors.slate600)),
          ]),
        ),
      );
}

/// Trình đọc màn hình đọc công tắc kèm nhãn của nó (trước chỉ đọc «công tắc, đang bật»).
Widget settingsSwitchLabel(Widget? control, Widget row) => control is Switch ? MergeSemantics(child: row) : row;

/// Một dòng thiết lập: nhãn + giải thích bên trái, ô điều khiển bên phải.
/// Điện thoại: công tắc / ô nhỏ vẫn cùng hàng; chỉ ô rộng (ô nhập, nút chọn nhiều giá trị) mới xuống dòng.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.label,
    required this.control,
    this.help,
    this.divider = true,
    this.inline,
    this.anchor,
    this.thisDevice = false,
  });

  final String label;
  final String? help;
  final Widget control;
  final bool divider;

  /// Ép cùng hàng (true) / xuống dòng (false) trên điện thoại; mặc định tự đoán theo loại ô.
  final bool? inline;

  /// Mã để ô tìm kiếm mở tới đúng dòng này (xem [SettingsAnchor]). Bỏ trống = nhãn của dòng.
  final String? anchor;

  /// Chỉ lưu trên máy đang mở, máy khác không đổi theo.
  final bool thisDevice;

  static bool isCompact(Widget w) =>
      w is Switch ||
      w is Checkbox ||
      w is Radio ||
      w is IconButton ||
      w is Icon ||
      w is Text ||
      w is PopupMenuButton ||
      (w is SizedBox && w.width != null && w.width! <= 150) ||
      (w is SettingsMoneyField && w.width <= 150);

  @override
  Widget build(BuildContext context) => SettingsAnchor(anchor ?? label, outset: 8, child: _tile(context));

  Widget _tile(BuildContext context) {
    // Hàng nút chọn (Wrap) luôn xuống dòng dưới nhãn: đặt cùng hàng thì Wrap đòi đủ bề ngang cho mọi nút,
    // nhãn còn ~0 điểm → mỗi dòng một chữ cái (vỡ chữ «Người nhận» ở Trợ lý AI → Bản tin sáng).
    final narrow = control is Wrap || (MediaQuery.of(context).size.width < 640 && !(inline ?? isCompact(control)));
    final text = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(tr(label), style: const TextStyle(fontWeight: FontWeight.w700, color: SboxColors.slate800)),
      if (help != null)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(tr(help!), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
        ),
      if (thisDevice) const Padding(padding: EdgeInsets.only(top: 6), child: SettingsDeviceTag()),
    ]);
    final row = narrow
        ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [text, const SizedBox(height: 8), Align(alignment: Alignment.centerLeft, child: control)])
        : Row(children: [Expanded(child: text), const SizedBox(width: 16), control]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (divider) const Divider(height: 1, color: SboxColors.divider),
      _tapToSwitch(Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: settingsSwitchLabel(control, row))),
    ]);
  }

  /// Chạm vào chữ cũng gạt công tắc: nút gạt nhỏ, khó bấm trúng trên điện thoại.
  Widget _tapToSwitch(Widget row) {
    final c = control;
    if (c is! Switch || c.onChanged == null) return row;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true, // trình đọc màn hình đã gộp nhãn với công tắc
      onTap: () => c.onChanged!(!c.value),
      child: row,
    );
  }
}

/// Hộp giải thích / ví dụ trong một khối.
class SettingsNote extends StatelessWidget {
  const SettingsNote(this.text, {super.key, this.icon = Icons.lightbulb_outline_rounded, this.tone = SboxTone.brand});

  final String text;
  final IconData icon;
  final SboxTone tone;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: tone.bg, borderRadius: BorderRadius.circular(10)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: tone.fg),
          const SizedBox(width: 8),
          Expanded(child: Text(tr(text), style: TextStyle(fontSize: 12.5, color: tone.fg, height: 1.4))),
        ]),
      );
}

/// Chọn 1 trong vài giá trị dạng nút.
class SettingsSegment<T> extends StatelessWidget {
  const SettingsSegment({super.key, required this.value, required this.options, required this.onChanged});

  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<T>(
        showSelectedIcon: false,
        // Điện thoại: chữ tự thu nhỏ để mọi lựa chọn nằm trên 1 hàng (không cắt «…»).
        segments: [
          for (final o in options)
            ButtonSegment(value: o.$1, label: FittedBox(fit: BoxFit.scaleDown, child: Text(tr(o.$2), maxLines: 1, softWrap: false))),
        ],
        selected: {value},
        onSelectionChanged: (s) => onChanged(s.first),
      );
}

/// Chọn 1 giá trị trong danh sách dài (chữ dài tự cắt, không tràn ô trên điện thoại).
class SettingsDropdown<T> extends StatelessWidget {
  const SettingsDropdown({super.key, required this.value, required this.options, required this.onChanged, this.width = 320});

  final T value;
  final List<(T, String)> options;

  /// null = khóa (chỉ xem / đang lưu).
  final ValueChanged<T>? onChanged;
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        child: InputDecorator(
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              isExpanded: true,
              isDense: true,
              value: value,
              items: [
                for (final o in options)
                  DropdownMenuItem<T>(value: o.$1, child: Text(tr(o.$2), maxLines: 1, overflow: TextOverflow.ellipsis)),
              ],
              // Bấm ra ngoài trả null dù kiểu T không nhận null — chỉ báo khi thật sự có lựa chọn.
              onChanged: onChanged == null ? null : (v) => v is T ? onChanged!(v) : null,
            ),
          ),
        ),
      );
}

/// Ô nhập số tiền (có dấu chấm ngăn cách nghìn).
class SettingsMoneyField extends StatelessWidget {
  const SettingsMoneyField({super.key, required this.controller, required this.onChanged, this.enabled = true, this.width = 180});

  final TextEditingController controller;
  final ValueChanged<double> onChanged;
  final bool enabled;
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        child: TextField(
          controller: controller,
          enabled: enabled,
          textAlign: TextAlign.right,
          keyboardType: TextInputType.number,
          inputFormatters: [PosVndThousandsFormatter()],
          decoration: InputDecoration(isDense: true, suffixText: '₫', border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
          onChanged: (v) => onChanged(PosVndThousandsFormatter.parse(v)),
        ),
      );
}

/// Ô nhập phần trăm (cho phép số thập phân, dấu phẩy hoặc chấm).
class SettingsPercentField extends StatelessWidget {
  const SettingsPercentField({super.key, required this.controller, required this.onChanged, this.enabled = true, this.width = 110});

  final TextEditingController controller;
  final ValueChanged<double?> onChanged;
  final bool enabled;
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        child: TextField(
          controller: controller,
          enabled: enabled,
          textAlign: TextAlign.right,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
          decoration: InputDecoration(isDense: true, suffixText: '%', border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
          onChanged: (v) => onChanged(double.tryParse(v.replaceAll(',', '.'))),
        ),
      );
}

String settingsMoney(num v) => PosVndThousandsFormatter.format(v).isEmpty ? '0' : PosVndThousandsFormatter.format(v);

String settingsNum(num v) {
  final d = v.toDouble();
  return d == d.roundToDouble() ? d.toInt().toString() : d.toString().replaceAll('.', ',');
}

/// Hướng dẫn gập / mở — thay khối chữ dài đầu trang (mặc định gập, 1 dòng tóm tắt).
class SettingsHelp extends StatelessWidget {
  const SettingsHelp({super.key, required this.summary, required this.steps, this.initiallyExpanded = false});

  final String summary;
  final List<String> steps;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    // Material (không phải Container tô màu): ExpansionTile vẽ nền / hiệu ứng chạm lên Material gần nhất.
    return Material(
      color: SboxColors.brand50,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          dense: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          leading: const Icon(Icons.lightbulb_outline_rounded, size: 20, color: SboxColors.brand700),
          title: Text(tr(summary), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: SboxColors.brand800)),
          children: [
            for (var i = 0; i < steps.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                    child: Text('${i + 1}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: SboxColors.brand700)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(tr(steps[i]), style: const TextStyle(fontSize: 12.5, height: 1.4, color: SboxColors.slate700))),
                ]),
              ),
          ],
        ),
      ),
    );
  }
}

/// Dòng mở sang màn khác trong 1 khối thiết lập (lịch sử, danh sách…).
class SettingsLinkTile extends StatelessWidget {
  const SettingsLinkTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.help,
    this.divider = true,
    this.anchor,
  });

  final IconData icon;
  final String label;
  final String? help;
  final VoidCallback onTap;
  final bool divider;

  /// Mã để ô tìm kiếm mở tới đúng dòng này (xem [SettingsAnchor]). Bỏ trống = nhãn của dòng.
  final String? anchor;

  @override
  Widget build(BuildContext context) {
    return SettingsAnchor(anchor ?? label, outset: 8, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (divider) const Divider(height: 1, color: SboxColors.divider),
      InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(children: [
            Icon(icon, size: 20, color: SboxColors.brand600),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(label), style: const TextStyle(fontWeight: FontWeight.w700, color: SboxColors.slate800)),
                if (help != null)
                  Text(tr(help!), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
              ]),
            ),
            const Icon(Icons.chevron_right_rounded, color: SboxColors.slate400),
          ]),
        ),
      ),
    ]));
  }
}
