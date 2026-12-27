import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';

/// Màu theo trang web CLOUD SBOX: nền xám rất nhạt, thẻ trắng, nhấn xanh cyan.
class C {
  static const bg = Color(0xFFF4F5F7), card = Colors.white, line = Color(0xFFE4E8EC);
  static const acc = Color(0xFF28BDBF), accInk = Color(0xFF147A7C), accBg = Color(0xFFE4F5F5);
  static const ink = Color(0xFF17202A), mut = Color(0xFF5C6975);
  static const ok = Color(0xFF0F7A59), okBg = Color(0xFFE2F6EE);
  static const warn = Color(0xFF9A5F00), warnBg = Color(0xFFFFF3DD);
  static const bad = Color(0xFFC62F27), badBg = Color(0xFFFDECEA);
  static const clone = Color(0xFF6D32D0), cloneBg = Color(0xFFF1E9FE);
}

/// Thanh trạng thái và thanh điều hướng cùng nền với app, biểu tượng tối.
const systemBars = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent, statusBarIconBrightness: Brightness.dark, statusBarBrightness: Brightness.light,
    systemNavigationBarColor: C.bg, systemNavigationBarIconBrightness: Brightness.dark, systemNavigationBarDividerColor: C.bg);

ThemeData appTheme() {
  final cs = ColorScheme.fromSeed(seedColor: C.acc, surface: C.card).copyWith(primary: C.accInk, onPrimary: Colors.white, error: C.bad);
  final r = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  const size = Size(48, 48);
  return ThemeData(
    colorScheme: cs,
    scaffoldBackgroundColor: C.bg,
    dividerTheme: const DividerThemeData(color: C.line, space: 1, thickness: 1),
    appBarTheme: const AppBarTheme(
        backgroundColor: C.bg, foregroundColor: C.ink, elevation: 0, scrolledUnderElevation: 0, centerTitle: false,
        titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: C.ink), systemOverlayStyle: systemBars),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: size, shape: r)),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: size, shape: r, side: const BorderSide(color: C.line), foregroundColor: C.ink)),
    navigationBarTheme: const NavigationBarThemeData(backgroundColor: C.bg, indicatorColor: C.accBg, elevation: 0, height: 64),
    navigationRailTheme: const NavigationRailThemeData(backgroundColor: C.bg, indicatorColor: C.accBg),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: C.card, surfaceTintColor: Colors.transparent),
    dialogTheme: const DialogThemeData(backgroundColor: C.card, surfaceTintColor: Colors.transparent),
    inputDecorationTheme: InputDecorationTheme(
        filled: true, fillColor: C.card, contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: C.line)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: C.line)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: C.accInk, width: 1.6))),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

// ---- chữ ----
DateTime _vn(int t) => DateTime.fromMillisecondsSinceEpoch(t * 1000, isUtc: true).add(const Duration(hours: 7));
String _pad(int n) => n.toString().padLeft(2, '0');

/// Giờ Việt Nam, giống trang web, không phụ thuộc múi giờ của điện thoại.
String when(Object? t) {
  if (t is! int || t == 0) return '—';
  final d = _vn(t);
  return '${_pad(d.day)}/${_pad(d.month)}/${d.year} ${_pad(d.hour)}:${_pad(d.minute)}';
}

String ago(Object? t) {
  if (t is! int || t == 0) return '—';
  final d = DateTime.now().millisecondsSinceEpoch ~/ 1000 - t;
  if (d < 60) return 'vừa xong';
  if (d < 3600) return '${d ~/ 60} phút trước';
  if (d < 86400) return '${d ~/ 3600} giờ trước';
  return '${d ~/ 86400} ngày trước';
}

String fileSize(num n) => n >= 1e9 ? '${(n / 1e9).toStringAsFixed(1)} GB' : '${(n / 1e6).round()} MB';
String orDash(Object? s) => (s == null || '$s'.isEmpty) ? '—' : '$s';
List<Json> jl(Object? v) => (v as List? ?? const []).cast<Json>();

// ---- khối dựng sẵn ----
class Pane extends StatelessWidget {
  const Pane({super.key, this.title, this.trailing, required this.children, this.border, this.pad = const EdgeInsets.fromLTRB(16, 12, 16, 14)});
  final String? title;
  final Widget? trailing;
  final List<Widget> children;
  final Color? border;
  final EdgeInsets pad;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(16), border: Border.all(color: border ?? C.line)),
        clipBehavior: Clip.antiAlias,
        // Material riêng để vệt chạm của ListTile hiện đúng trên nền thẻ.
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            // Nút cạnh tiêu đề cao 48 để dễ bấm: bớt lề trên cho tiêu đề các thẻ thẳng nhau.
            padding: trailing == null ? pad : pad.copyWith(top: 2),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (title != null)
                Padding(
                  padding: EdgeInsets.fromLTRB(pad.left == 0 ? 16 : 0, 0, pad.right == 0 ? 16 : 0, trailing == null ? 10 : 0),
                  child: Row(children: [
                    Expanded(child: Text(title!, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
                    ?trailing,
                  ]),
                ),
              ...children,
            ]),
          ),
        ),
      );
}

/// Thẻ chứa các dòng ListTile sát mép.
class ListPane extends StatelessWidget {
  const ListPane({super.key, this.title, this.trailing, required this.children, this.empty});
  final String? title;
  final Widget? trailing;
  final List<Widget> children;
  final String? empty;
  @override
  Widget build(BuildContext context) => Pane(title: title, trailing: trailing, pad: EdgeInsets.fromLTRB(0, title == null ? 4 : 14, 0, 4), children: [
        if (children.isEmpty) Empty(empty ?? 'Chưa có gì.'),
        for (var i = 0; i < children.length; i++) ...[if (i > 0) const Divider(indent: 16, endIndent: 16), children[i]],
      ]);
}

class Empty extends StatelessWidget {
  const Empty(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22), child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: C.mut, height: 1.45)));
}

class Tag extends StatelessWidget {
  const Tag(this.text, this.fg, this.bg, {super.key});
  const Tag.ok(this.text, {super.key}) : fg = C.ok, bg = C.okBg;
  const Tag.warn(this.text, {super.key}) : fg = C.warn, bg = C.warnBg;
  const Tag.bad(this.text, {super.key}) : fg = C.bad, bg = C.badBg;
  const Tag.info(this.text, {super.key}) : fg = C.accInk, bg = C.accBg;
  final String text;
  final Color fg, bg;
  factory Tag.device(String st) => switch (st) {
        'active' => const Tag.ok('Đã kích hoạt'),
        'pending' => const Tag.warn('Chờ kích hoạt'),
        'blocked' => const Tag.bad('Đã khóa'),
        'clone' => const Tag('Nghi sao chép', C.clone, C.cloneBg),
        _ => Tag(st, C.mut, C.bg),
      };
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w700)));
}

/// Máy đang nối mạng: gọi về máy chủ trong 6 phút gần nhất. Máy chủ bản cũ chưa trả `online` thì tính theo giờ điện thoại.
bool isOnline(Json d) => d['online'] as bool? ?? DateTime.now().millisecondsSinceEpoch ~/ 1000 - (d['last_seen'] as int? ?? 0) < 360;

class Online extends StatelessWidget {
  const Online(this.on, {super.key});
  final bool on;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, spacing: 5, children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: on ? C.ok : null, border: on ? null : Border.all(color: C.mut, width: 1.5))),
        Text(on ? 'Online' : 'Offline', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? C.ok : C.mut)),
      ]);
}

class Alert extends StatelessWidget {
  const Alert(this.text, {super.key, this.bad = false, this.onTap});
  final String text;
  final bool bad;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
          color: bad ? C.badBg : C.warnBg,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(children: [
                Icon(Icons.warning_amber_rounded, color: bad ? C.bad : C.warn),
                const SizedBox(width: 10),
                Expanded(child: Text(text, style: TextStyle(color: bad ? C.bad : C.warn, fontWeight: FontWeight.w600, height: 1.35))),
                if (onTap != null) Icon(Icons.chevron_right, color: bad ? C.bad : C.warn),
              ]),
            ),
          ),
        ),
      );
}

class Kv extends StatelessWidget {
  const Kv(this.k, this.v, {super.key, this.copy = false, this.mono = false});
  final String k;
  final String v;
  final bool copy, mono;
  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 118, child: Text(k, style: const TextStyle(color: C.mut))),
        const SizedBox(width: 8),
        Expanded(child: Text(v, style: TextStyle(fontWeight: FontWeight.w600, fontFamily: mono ? 'monospace' : null, fontFamilyFallback: mono ? const ['Menlo'] : null))),
        if (copy && v != '—') const Padding(padding: EdgeInsets.only(left: 6, top: 1), child: Icon(Icons.copy, size: 16, color: C.mut)),
      ]),
    );
    if (!copy || v == '—') return row;
    return InkWell(onTap: () => copyText(context, v), child: row);
  }
}

class Kpi extends StatelessWidget {
  const Kpi(this.n, this.label, {super.key, this.color = C.ink, this.onTap});
  final Object n;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: C.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: C.line)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('$n', style: TextStyle(fontSize: 26, height: 1.1, fontWeight: FontWeight.w800, color: color)),
              const SizedBox(height: 4),
              Text(label, style: const TextStyle(color: C.mut, fontSize: 13)),
            ]),
          ),
        ),
      );
}

/// Lưới ô số: 2 cột trên điện thoại, 4 cột trên máy rộng. Ô cùng hàng cao bằng nhau.
class KpiGrid extends StatelessWidget {
  const KpiGrid(this.items, {super.key});
  final List<Widget> items;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: LayoutBuilder(builder: (_, c) {
          final n = c.maxWidth >= 600 ? 4 : 2;
          return Column(spacing: 10, children: [
            for (var i = 0; i < items.length; i += n)
              IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
                  for (var j = i; j < i + n; j++) Expanded(child: j < items.length ? items[j] : const SizedBox()),
                ]),
              ),
          ]);
        }),
      );
}

// ---- tải dữ liệu ----
/// Tải một mục của máy chủ: chờ, lỗi + thử lại, kéo xuống để làm mới, giữ dữ liệu cũ khi làm mới lỗi.
class DataView extends StatefulWidget {
  const DataView({super.key, required this.path, this.query = const {}, required this.builder, this.every, this.onData});
  final String path;
  final Map<String, String?> query;
  final List<Widget> Function(BuildContext context, Json data, Future<void> Function() reload) builder;

  /// Tự làm mới khi màn đang mở (dữ liệu thay đổi từ phía máy POS).
  final Duration? every;
  final void Function(Json)? onData;
  @override
  State<DataView> createState() => DataViewState();
}

class DataViewState extends State<DataView> with WidgetsBindingObserver {
  Json? data;
  Object? error;
  int _seq = 0;
  bool _alive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reload();
    if (widget.every != null) _loop();
  }

  @override
  void dispose() {
    _alive = false;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _loop() async {
    while (_alive) {
      await Future<void>.delayed(widget.every!);
      if (!_alive || !mounted) return;
      final front = WidgetsBinding.instance.lifecycleState;
      if (front != null && front != AppLifecycleState.resumed) continue;
      if (!(ModalRoute.of(context)?.isCurrent ?? true) || !TickerMode.valuesOf(context).enabled) continue;
      await reload(quiet: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) reload(quiet: true);
  }

  @override
  void didUpdateWidget(DataView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path || '${oldWidget.query}' != '${widget.query}') {
      data = null;
      reload();
    }
  }

  Future<void> reload({bool quiet = false}) async {
    final seq = ++_seq;
    if (data == null && error != null) setState(() => error = null);
    try {
      final d = await session.get(widget.path, widget.query);
      if (!mounted || seq != _seq) return; // câu trả lời cũ về trễ: bỏ
      setState(() {
        data = d;
        error = null;
      });
      widget.onData?.call(d);
    } catch (e) {
      if (!mounted || seq != _seq) return;
      if (data != null) {
        if (!quiet) toast(context, '$e', bad: true);
      } else {
        setState(() => error = e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (d == null && error == null) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: reload,
      child: PageList(children: d == null ? [LoadError('$error', reload)] : widget.builder(context, d, reload)),
    );
  }
}

class LoadError extends StatelessWidget {
  const LoadError(this.text, this.retry, {super.key});
  final String text;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 80),
        child: Column(spacing: 16, children: [
          const Icon(Icons.cloud_off_outlined, size: 44, color: C.mut),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(height: 1.4)),
          FilledButton(onPressed: retry, child: const Text('Thử lại')),
        ]),
      );
}

/// Danh sách cuộn, nội dung rộng tối đa 760 và căn giữa trên máy tính bảng.
class PageList extends StatelessWidget {
  const PageList({super.key, required this.children, this.controller});
  final List<Widget> children;
  final ScrollController? controller;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final side = c.maxWidth > 792 ? (c.maxWidth - 760) / 2 : 16.0;
        return ListView(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.fromLTRB(side, 8, side, 24 + MediaQuery.paddingOf(context).bottom),
          children: children,
        );
      });
}

class Screen extends StatelessWidget {
  const Screen(this.title, this.body, {super.key, this.actions, this.fab});
  final String title;
  final Widget body;
  final List<Widget>? actions;
  final Widget? fab;
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: Text(title), actions: actions), body: SafeArea(top: false, bottom: false, child: body), floatingActionButton: fab);
}

Future<T?> open<T>(BuildContext context, Widget w) => Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => w));

// ---- thông báo, hỏi lại, thao tác ----
void toast(BuildContext context, String text, {bool bad = false}) {
  final m = ScaffoldMessenger.of(context);
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(content: Text(text), backgroundColor: bad ? C.bad : C.ink, duration: Duration(seconds: bad ? 6 : 3)));
}

void copyText(BuildContext context, String s) {
  Clipboard.setData(ClipboardData(text: s));
  toast(context, 'Đã sao chép');
}

Future<bool> ask(BuildContext context, String title, String text, {String yes = 'Đồng ý', bool danger = false}) async =>
    await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
        content: Text(text, style: const TextStyle(height: 1.45)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Không')),
          FilledButton(
              style: danger ? FilledButton.styleFrom(backgroundColor: C.bad) : null, onPressed: () => Navigator.pop(d, true), child: Text(yes)),
        ],
      ),
    ) ??
    false;

/// Gửi một thao tác: khoá màn trong lúc chờ (không bấm được hai lần), báo kết quả. Trả null nếu không thành công.
Future<Json?> act(BuildContext context, String path, Json body, {String? done, bool quiet = false}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final wait = DialogRoute<void>(
      context: context, barrierDismissible: false, builder: (_) => const PopScope(canPop: false, child: Center(child: CircularProgressIndicator(color: Colors.white))));
  nav.push(wait);
  Json? r;
  Object? err;
  try {
    r = await session.act(path, body);
  } catch (e) {
    err = e;
  }
  if (wait.isActive) nav.removeRoute(wait);
  if (!context.mounted) return r;
  if (err != null) {
    // Hộp thoại chứ không phải thanh thông báo: tấm nhập liệu đang mở sẽ che mất thanh ở dưới.
    if (session.signedIn) {
      await showDialog<void>(
          context: context,
          builder: (d) => AlertDialog(
              title: Text(err is ApiError && err.unsure ? 'Chưa rõ kết quả' : 'Chưa làm được', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              content: Text('$err', style: const TextStyle(height: 1.45)),
              actions: [FilledButton(onPressed: () => Navigator.pop(d), child: const Text('Đóng'))]));
    }
    return null;
  }
  final msg = '${r!['msg'] ?? ''}';
  if (!quiet) toast(context, done ?? (msg.isEmpty ? 'Đã lưu' : msg));
  return r;
}

// ---- biểu mẫu trong tấm trượt ----
class F {
  const F(this.key, this.label, {this.value = '', this.hint, this.number = false, this.secret = false, this.min = 0, this.upper = false,
      this.required = false, this.options, this.check = false, this.on = false, this.help, this.match, this.matchError, this.phone = false});
  final String key, label, value;
  final String? hint, help;
  final bool number, secret, upper, required, check, on, phone;
  final int min;
  final List<(String, String)>? options;
  final String? match, matchError;
}

/// Tấm nhập liệu. onSubmit trả true thì đóng; lỗi thì giữ nguyên những gì đã gõ.
Future<bool> formSheet(BuildContext context, String title, List<F> fields, String submit, Future<bool> Function(BuildContext context, Json values) onSubmit,
        {String? note, bool danger = false}) async =>
    await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        constraints: const BoxConstraints(maxWidth: 640),
        builder: (_) => _FormSheet(title, fields, submit, onSubmit, note, danger)) ??
    false;

class _FormSheet extends StatefulWidget {
  const _FormSheet(this.title, this.fields, this.submit, this.onSubmit, this.note, this.danger);
  final String title, submit;
  final List<F> fields;
  final Future<bool> Function(BuildContext, Json) onSubmit;
  final String? note;
  final bool danger;
  @override
  State<_FormSheet> createState() => _FormSheetState();
}

class _FormSheetState extends State<_FormSheet> {
  final _form = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _text = {
    for (final f in widget.fields) if (!f.check && f.options == null) f.key: TextEditingController(text: f.value)
  };
  late final Json _other = {
    for (final f in widget.fields) if (f.check) f.key: f.on else if (f.options != null) f.key: f.value
  };
  final Set<String> _show = {};

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _go() async {
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final v = {..._other, for (final e in _text.entries) e.key: e.value.text.trim()};
    if (await widget.onSubmit(context, v) && mounted) Navigator.pop(context, true);
  }

  String? _check(F f, String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return f.required ? 'Chưa nhập' : null;
    if (f.number && int.tryParse(s) == null) return 'Chỉ nhập số';
    if (s.length < f.min) return 'Ít nhất ${f.min} ký tự';
    if (f.match != null && !RegExp('^(?:${f.match})\$').hasMatch(s)) return f.matchError ?? 'Chưa đúng';
    return null;
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Form(
            key: _form,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              Text(widget.title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              if (widget.note != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(widget.note!, style: const TextStyle(color: C.mut, height: 1.4))),
              const SizedBox(height: 14),
              for (final f in widget.fields) _field(f),
              const SizedBox(height: 6),
              FilledButton(style: widget.danger ? FilledButton.styleFrom(backgroundColor: C.bad) : null, onPressed: _go, child: Text(widget.submit)),
            ]),
          ),
        ),
      );

  Widget _field(F f) {
    if (f.check) {
      return CheckboxListTile(
          value: _other[f.key] as bool, onChanged: (v) => setState(() => _other[f.key] = v ?? false), title: Text(f.label), subtitle: f.help == null ? null : Text(f.help!),
          controlAffinity: ListTileControlAffinity.leading, contentPadding: EdgeInsets.zero);
    }
    if (f.options != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: DropdownButtonFormField<String>(
            initialValue: _other[f.key] as String, isExpanded: true, decoration: InputDecoration(labelText: f.label, helperText: f.help, helperMaxLines: 3),
            items: [for (final (k, l) in f.options!) DropdownMenuItem(value: k, child: Text(l, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => _other[f.key] = v ?? ''),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextFormField(
        controller: _text[f.key],
        keyboardType: f.number ? const TextInputType.numberWithOptions(signed: true) : f.phone ? TextInputType.phone : null,
        obscureText: f.secret && !_show.contains(f.key),
        autocorrect: !f.secret && !f.upper,
        enableSuggestions: !f.secret,
        textCapitalization: f.upper ? TextCapitalization.characters : TextCapitalization.none,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
            labelText: f.label, hintText: f.hint, helperText: f.help, helperMaxLines: 3,
            suffixIcon: !f.secret
                ? null
                : IconButton(
                    tooltip: 'Hiện mật khẩu', icon: Icon(_show.contains(f.key) ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    onPressed: () => setState(() => _show.contains(f.key) ? _show.remove(f.key) : _show.add(f.key)))),
        validator: (v) => _check(f, v),
      ),
    );
  }
}

/// Chọn một mục trong danh sách dài (đại lý, nhân viên).
Future<String?> pick(BuildContext context, String title, List<(String, String)> items, {String? current}) => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (d) => DraggableScrollableSheet(
        expand: false,
        // Cầm ngang thì màn thấp: mở cao hết để thấy được nhiều dòng.
        initialChildSize: MediaQuery.orientationOf(d) == Orientation.landscape && MediaQuery.sizeOf(d).height < 600 ? .95 : items.length > 6 ? .7 : .45,
        maxChildSize: .95,
        builder: (_, sc) => ListView(controller: sc, children: [
          Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700))),
          for (final (k, l) in items)
            ListTile(title: Text(l), trailing: k == (current ?? '') ? const Icon(Icons.check, color: C.accInk) : null, onTap: () => Navigator.pop(d, k)),
        ]),
      ),
    );
