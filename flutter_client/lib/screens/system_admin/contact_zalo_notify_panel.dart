import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';

import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import 'system_admin_helpers.dart';

/// Nút ở đầu tab «Lead tư vấn»: trạng thái báo Zalo + mở bảng cấu hình.
class ContactZaloNotifyButton extends StatefulWidget {
  const ContactZaloNotifyButton({super.key});

  @override
  State<ContactZaloNotifyButton> createState() => _ContactZaloNotifyButtonState();
}

class _ContactZaloNotifyButtonState extends State<ContactZaloNotifyButton> {
  final _api = ApiService();
  bool? _ready;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final res = await _api.getContactNotify();
    if (!mounted) return;
    final d = res['data'];
    setState(() => _ready = d is Map && d['ready'] == true && d['enabled'] == true);
  }

  Future<void> _open() async {
    await AppResponsiveDialog.show<void>(
      context: context,
      title: tr('Báo liên hệ tư vấn qua Zalo'),
      icon: Icons.notifications_active_outlined,
      maxWidth: 600,
      child: const ContactZaloNotifyPanel(),
    );
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final on = _ready == true;
    return OutlinedButton.icon(
      onPressed: _open,
      icon: Icon(on ? Icons.notifications_active : Icons.notifications_off_outlined,
          size: 18, color: on ? SboxColors.success : SboxColors.slate500),
      label: Text(_ready == null ? tr('Báo Zalo') : (on ? tr('Báo Zalo: đang bật') : tr('Báo Zalo: chưa bật'))),
    );
  }
}

/// Cấu hình nhận thông báo «khách cần tư vấn» qua Zalo Bot cá nhân của chủ hệ thống.
class ContactZaloNotifyPanel extends StatefulWidget {
  const ContactZaloNotifyPanel({super.key});

  @override
  State<ContactZaloNotifyPanel> createState() => _ContactZaloNotifyPanelState();
}

class _ContactZaloNotifyPanelState extends State<ContactZaloNotifyPanel> {
  final _api = ApiService();
  final _tokenCtrl = TextEditingController();
  final _chatCtrl = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  bool _enabled = false;
  bool _hasToken = false;
  String _maskedToken = '';
  String? _botName;
  List<Map> _chats = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tokenCtrl.dispose();
    _chatCtrl.dispose();
    super.dispose();
  }

  void _apply(Map d) {
    _enabled = d['enabled'] == true;
    _hasToken = d['hasToken'] == true;
    _maskedToken = (d['token'] ?? '').toString();
    final bn = (d['botName'] ?? '').toString();
    _botName = bn.isEmpty ? null : bn;
    _chatCtrl.text = (d['chatId'] ?? '').toString();
  }

  Future<void> _load() async {
    final res = await _api.getContactNotify();
    if (!mounted) return;
    setState(() {
      if (res['isSuccess'] == true && res['data'] is Map) _apply(res['data'] as Map);
      _loading = false;
    });
  }

  Future<void> _save({bool removeToken = false}) async {
    setState(() => _busy = true);
    final token = _tokenCtrl.text.trim();
    final res = await _api.saveContactNotify({
      if (token.isNotEmpty) 'botToken': token,
      if (removeToken) 'removeToken': true,
      'chatId': _chatCtrl.text.trim(),
      'enabled': _enabled,
    });
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _apply(res['data'] as Map);
        _tokenCtrl.clear();
      }
    });
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(context, removeToken ? tr('Đã xóa token bot') : tr('Đã lưu cấu hình báo Zalo'));
    } else {
      AdminHelpers.showApiError(context, res, 'Không lưu được cấu hình báo Zalo');
    }
  }

  Future<void> _detect() async {
    setState(() {
      _busy = true;
      _chats = const [];
    });
    final res = await _api.detectContactNotifyChat();
    if (!mounted) return;
    setState(() => _busy = false);
    final d = res['data'];
    if (res['isSuccess'] == true && d is Map && d['chats'] is List) {
      final chats = (d['chats'] as List).whereType<Map>().toList();
      setState(() {
        _chats = chats;
        if (chats.length == 1) _chatCtrl.text = (chats.first['chatId'] ?? '').toString();
      });
      AdminHelpers.showSuccess(
          context, chats.length == 1 ? tr('Đã lấy chat id — bấm Lưu') : tr('Chọn đúng cuộc trò chuyện của bạn rồi bấm Lưu'));
    } else {
      AdminHelpers.showApiError(context, res, 'Không lấy được chat id');
    }
  }

  Future<void> _test() async {
    setState(() => _busy = true);
    final res = await _api.testContactNotify();
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(context, tr('Đã gửi tin thử — mở Zalo để xem'));
    } else {
      AdminHelpers.showApiError(context, res, 'Không gửi được tin thử');
    }
  }

  Widget _step(String n, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 22, child: Text('$n.', style: const TextStyle(fontWeight: FontWeight.w700))),
          Expanded(child: Text(text, style: TextStyle(color: SboxColors.slate700, fontSize: 13))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          tr('Khách gửi form tư vấn (trang sboxpos.com / sboxhrm.com, form trong app, tải tài liệu) thì bot nhắn ngay cho bạn trên Zalo: tên, SĐT, cửa hàng, gói quan tâm.'),
          style: TextStyle(color: SboxColors.slate700, fontSize: 13),
        ),
        const SizedBox(height: 10),
        _step('1', tr('Tạo bot ở Zalo Bot Platform (bot.zapps.me), copy token bot dán vào ô dưới rồi bấm Lưu.')),
        _step('2', tr('Mở Zalo, tìm bot của bạn và nhắn một tin bất kỳ (ví dụ «hi»).')),
        _step('3', tr('Bấm «Lấy chat id», bật «Nhận thông báo», Lưu rồi bấm «Gửi thử».')),
        const SizedBox(height: 12),
        if (_hasToken)
          Row(children: [
            const Icon(Icons.lock, size: 16, color: SboxColors.slate500),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${tr('Token')}: $_maskedToken${_botName == null ? '' : ' · $_botName'}',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              ),
            ),
            IconButton(
              tooltip: tr('Xóa token bot'),
              onPressed: _busy ? null : () => _save(removeToken: true),
              icon: const Icon(Icons.close, size: 18, color: SboxColors.dangerText),
            ),
          ]),
        TextField(
          controller: _tokenCtrl,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          decoration: InputDecoration(
            labelText: tr('Token bot Zalo'),
            helperText: _hasToken ? tr('Để trống = giữ token hiện tại') : null,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _chatCtrl,
              decoration: InputDecoration(labelText: tr('Chat id nhận thông báo'), border: const OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _busy || !_hasToken ? null : _detect,
            icon: const Icon(Icons.search, size: 18),
            label: Text(tr('Lấy chat id')),
          ),
        ]),
        if (_chats.length > 1)
          Wrap(spacing: 8, children: [
            for (final c in _chats)
              ActionChip(
                label: Text('${c['name'] ?? c['chatId']} · «${c['text'] ?? ''}»'),
                onPressed: () => setState(() => _chatCtrl.text = (c['chatId'] ?? '').toString()),
              ),
          ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Nhận thông báo khi có khách cần tư vấn')),
          value: _enabled,
          onChanged: (v) => setState(() => _enabled = v),
        ),
        Wrap(spacing: 12, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: _busy ? null : _save,
            icon: _busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save),
            label: Text(tr('Lưu')),
          ),
          OutlinedButton.icon(
            onPressed: _busy || !_hasToken ? null : _test,
            icon: const Icon(Icons.send),
            label: Text(tr('Gửi thử')),
          ),
        ]),
      ],
    );
  }
}
