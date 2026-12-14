import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../l10n/app_tr.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import '../theme/sbox_tokens.dart';
import '../utils/pos_einvoice_qr.dart';

/// Ghép máy bếp (SBOX KDS) bằng mã — không cần mật khẩu chủ trên máy bếp.
///
/// - Máy bếp: [showKdsPairDeviceDialog] (nút «Ghép máy bằng mã» ở màn đăng nhập app KDS). Nhập mã 8 số; máy có đầu
///   đọc mã vạch / QR kiểu bàn phím thì quét QR thẳng vào ô (nội dung `sboxpair:...`). App KDS không xin quyền
///   camera nên không mở camera quét.
/// - Quản lý: [showAddKitchenDeviceDialog] (Thiết bị truy cập › «Thêm máy bếp (KDS)»): chọn tài khoản Bếp / tạo
///   nhanh, chi nhánh, trạm → hiện QR + mã số + đồng hồ hết hạn.

/// Trả true khi đã ghép xong (đã đăng nhập tài khoản Bếp).
Future<bool> showKdsPairDeviceDialog(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _KdsPairDeviceDialog(),
    ) ==
    true;

class _KdsPairDeviceDialog extends StatefulWidget {
  const _KdsPairDeviceDialog();

  @override
  State<_KdsPairDeviceDialog> createState() => _KdsPairDeviceDialogState();
}

class _KdsPairDeviceDialogState extends State<_KdsPairDeviceDialog> {
  final _ctl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final input = _ctl.text.trim();
    if (_busy) return;
    final isQr = input.toLowerCase().startsWith('sboxpair:');
    if (!isQr && input.replaceAll(RegExp(r'\D'), '').length != 8) {
      setState(() => _error = tr('Nhập đủ 8 chữ số của mã ghép.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final auth = context.read<AuthProvider>();
    final ok = await auth.pairKitchenDevice(input);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
      return;
    }
    final err = auth.error;
    setState(() {
      _busy = false;
      // Lỗi mạng của AuthProvider kèm nguyên văn exception → câu ngắn dễ hiểu; lỗi máy chủ thì dịch.
      _error = err == null || err.isEmpty
          ? tr('Ghép máy không thành công.')
          : err.startsWith('Không thể kết nối đến server')
              ? tr('Không kết nối được máy chủ — kiểm tra mạng rồi thử lại.')
              : tr(err);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      // Màn bếp nằm ngang mở bàn phím: nội dung cuộn được, không tràn.
      scrollable: true,
      title: Text(tr('Ghép máy bếp bằng mã')),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            tr('Trên máy quản lý (POS / web / BOSS): Thiết lập SBOX › Thiết bị truy cập › «Thêm máy bếp (KDS)». Nhập mã 8 số hiện trên đó, hoặc quét mã QR bằng đầu đọc mã của máy bếp.'),
            style: const TextStyle(fontSize: 13, color: SboxColors.slate600),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _ctl,
            autofocus: true,
            enabled: !_busy,
            // Bàn phím số cho mã 8 số; đầu đọc QR kiểu bàn phím vẫn gõ được «sboxpair:…» (phím cứng không bị lọc).
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: [LengthLimitingTextInputFormatter(400)],
            style: const TextStyle(fontSize: 22, letterSpacing: 3, fontWeight: FontWeight.w600),
            decoration: InputDecoration(
              labelText: tr('Mã ghép'),
              hintText: '1234 5678',
              border: const OutlineInputBorder(),
              errorText: _error,
              errorMaxLines: 3,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(tr('Đóng')),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _submit,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.link_rounded, size: 18),
          label: Text(tr('Ghép máy')),
        ),
      ],
    );
  }
}

// ── Quản lý: tạo mã ghép ────────────────────────────────────────────────────

Future<void> showAddKitchenDeviceDialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => const _AddKitchenDeviceDialog(),
    );

class _AddKitchenDeviceDialog extends StatefulWidget {
  const _AddKitchenDeviceDialog();

  @override
  State<_AddKitchenDeviceDialog> createState() => _AddKitchenDeviceDialogState();
}

class _Opt {
  const _Opt(this.id, this.name);
  final String id;
  final String name;
}

class _AddKitchenDeviceDialogState extends State<_AddKitchenDeviceDialog> {
  static const _newAccount = '__new__';
  final _api = ApiService();
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<_Opt> _accounts = [];
  List<_Opt> _branches = [];
  List<_Opt> _stations = [];
  String _account = _newAccount;
  String _branch = '';
  String _station = '';

  // Mã đã tạo
  String? _pairingId;
  String? _code;
  String? _qr;
  DateTime? _expiresAt;
  String? _accountLabel;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _tick?.cancel();
    // Đóng hộp (nút Đóng / chạm ngoài / Back) khi mã còn hạn: hủy mã — không ai còn thấy mã để dùng, để nguyên thì
    // mã vẫn ghép được 10 phút. Mã đã dùng thì máy chủ bỏ qua.
    final id = _pairingId;
    if (id != null && id.isNotEmpty && _code != null && _remaining > Duration.zero) {
      unawaited(_api.cancelStoreDevicePairing(id));
    }
    super.dispose();
  }

  List<_Opt> _opts(dynamic raw, {String nameKey = 'name'}) => [
        for (final e in (raw is List ? raw : const []))
          if (e is Map && '${e['id'] ?? ''}'.isNotEmpty) _Opt('${e['id']}', '${e[nameKey] ?? e['name'] ?? ''}'),
      ];

  Future<void> _load() async {
    final res = await _api.getStoreDevicePairingOptions();
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      setState(() {
        _loading = false;
        _error = res['message']?.toString() ?? tr('Không tải được dữ liệu.');
      });
      return;
    }
    final d = res['data'] as Map;
    setState(() {
      _accounts = _opts(d['kitchenAccounts'], nameKey: 'displayName');
      _branches = _opts(d['branches']);
      _stations = _opts(d['stations']);
      _account = _accounts.isEmpty ? _newAccount : _accounts.first.id;
      _loading = false;
    });
  }

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final res = await _api.createStoreDevicePairing(
      kitchenUserId: _account == _newAccount ? null : _account,
      createKitchenAccount: _account == _newAccount,
      branchId: _branch,
      stationPrinterId: _station,
    );
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      setState(() {
        _busy = false;
        _error = res['message']?.toString() ?? tr('Không tạo được mã ghép.');
      });
      return;
    }
    final d = res['data'] as Map;
    final secs = d['expiresInSeconds'] is num ? (d['expiresInSeconds'] as num).toInt() : 600;
    _tick?.cancel();
    setState(() {
      _busy = false;
      _pairingId = '${d['id'] ?? ''}';
      _code = '${d['code'] ?? ''}';
      _qr = ApiService.devicePairingQr('${d['token'] ?? ''}');
      _expiresAt = DateTime.now().add(Duration(seconds: secs));
      _accountLabel = '${d['kitchenDisplayName'] ?? d['kitchenUserName'] ?? ''}';
      if (d['accountCreated'] == true) {
        // Tài khoản vừa tạo nhanh: lần tạo mã sau chọn lại đúng tài khoản này (không tạo thêm).
        final id = '${d['kitchenUserId'] ?? ''}';
        if (id.isNotEmpty && _accounts.every((a) => a.id != id)) {
          _accounts = [..._accounts, _Opt(id, _accountLabel ?? id)];
          _account = id;
        }
      }
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (_remaining <= Duration.zero) _tick?.cancel();
    });
  }

  Duration get _remaining {
    final e = _expiresAt;
    if (e == null) return Duration.zero;
    final r = e.difference(DateTime.now());
    return r.isNegative ? Duration.zero : r;
  }

  Future<void> _cancelCode() async {
    final id = _pairingId;
    if (id != null && id.isNotEmpty) unawaited(_api.cancelStoreDevicePairing(id));
    _tick?.cancel();
    setState(() {
      _pairingId = null;
      _code = null;
      _qr = null;
      _expiresAt = null;
    });
  }

  Widget _dropdown(String label, String value, List<DropdownMenuItem<String>> items, ValueChanged<String> onChanged) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: DropdownButtonFormField<String>(
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: tr(label), border: const OutlineInputBorder(), isDense: true),
          items: items,
          onChanged: _busy ? null : (v) => onChanged(v ?? ''),
        ),
      );

  Widget _form() => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          tr('Máy bếp nhập mã số hoặc quét QR là vào thẳng màn bếp bằng tài khoản vai «Bếp / Bar» — không cần mật khẩu chủ. Mã dùng một lần, hết hạn sau 10 phút.'),
          style: const TextStyle(fontSize: 13, color: SboxColors.slate600),
        ),
        const SizedBox(height: 14),
        _dropdown('Tài khoản bếp', _account, [
          for (final a in _accounts) DropdownMenuItem(value: a.id, child: Text(a.name, overflow: TextOverflow.ellipsis)),
          DropdownMenuItem(value: _newAccount, child: Text(tr('+ Tạo nhanh tài khoản bếp'))),
        ], (v) => setState(() => _account = v)),
        if (_branches.length > 1)
          _dropdown('Chi nhánh', _branch, [
            DropdownMenuItem(value: '', child: Text(tr('Theo chi nhánh đang chọn'))),
            for (final b in _branches) DropdownMenuItem(value: b.id, child: Text(b.name, overflow: TextOverflow.ellipsis)),
          ], (v) => setState(() => _branch = v)),
        _dropdown('Trạm bếp', _station, [
          DropdownMenuItem(value: '', child: Text(tr('Tất cả món'))),
          for (final s in _stations) DropdownMenuItem(value: s.id, child: Text(s.name, overflow: TextOverflow.ellipsis)),
        ], (v) => setState(() => _station = v)),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_error!, style: const TextStyle(color: SboxColors.danger, fontSize: 13)),
          ),
      ]);

  Widget _codeView() {
    final left = _remaining;
    final expired = left <= Duration.zero;
    final mm = left.inMinutes.toString().padLeft(2, '0');
    final ss = (left.inSeconds % 60).toString().padLeft(2, '0');
    final code = _code ?? '';
    final spaced = code.length == 8 ? '${code.substring(0, 4)} ${code.substring(4)}' : code;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if ((_accountLabel ?? '').isNotEmpty)
        Text(tr('Tài khoản: $_accountLabel'), style: const TextStyle(fontSize: 13, color: SboxColors.slate600)),
      const SizedBox(height: 10),
      Opacity(
        opacity: expired ? 0.25 : 1,
        child: Container(
          color: Colors.white,
          padding: const EdgeInsets.all(8),
          child: SvgPicture.string(posQrSvg(_qr ?? '', size: 200), width: 200, height: 200),
        ),
      ),
      const SizedBox(height: 10),
      SelectableText(spaced,
          style: TextStyle(
              fontSize: 30,
              letterSpacing: 4,
              fontWeight: FontWeight.w700,
              color: expired ? SboxColors.slate400 : SboxColors.slate900)),
      const SizedBox(height: 6),
      Text(
        expired ? tr('Mã đã hết hạn — tạo mã mới.') : tr('Hết hạn sau $mm:$ss'),
        style: TextStyle(fontSize: 13, color: expired ? SboxColors.danger : SboxColors.slate600),
      ),
      const SizedBox(height: 6),
      Text(
        tr('Trên máy bếp (app SBOX KDS): màn đăng nhập › «Ghép máy bằng mã».'),
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final hasCode = _code != null;
    return AlertDialog(
      title: Text(tr('Thêm máy bếp (KDS)')),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(child: hasCode ? _codeView() : _form()),
      ),
      actions: [
        if (hasCode) TextButton(onPressed: _cancelCode, child: Text(tr('Hủy mã'))),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(tr('Đóng'))),
        if (!_loading && (!hasCode || _remaining <= Duration.zero))
          FilledButton.icon(
            onPressed: _busy
                ? null
                : () {
                    if (hasCode) {
                      setState(() {
                        _code = null;
                        _qr = null;
                      });
                    }
                    unawaited(_create());
                  },
            icon: _busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.qr_code_2_rounded, size: 18),
            label: Text(tr(hasCode ? 'Tạo mã mới' : 'Tạo mã ghép')),
          ),
      ],
    );
  }
}
