import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';

/// Chỉ chủ tổng công ty và chủ đại lý được phân quyền; máy chủ bản cũ chưa có thì không hiện.
bool get canRuleNotices => session.can('user') && !session.staff && (session.me?.containsKey('notice_off') ?? false);

/// Loại tin [kind] đã tắt hẳn cho cấp của tài khoản này.
bool noticeOff(String kind) {
  final off = (session.me?['notice_off'] as List? ?? const []).cast<String>();
  return switch (kind) {
    'support' => off.contains('support') && (!session.hq || off.contains('support_dl')),
    'keys' => off.contains('keys') && (!session.dealerOwner || off.contains('keys_nv')),
    'alerts' => off.contains('alerts'),
    _ => false, // đăng nhập sai: tài khoản của chính mình luôn được báo
  };
}

/// Phân quyền thông báo: cấp nào được nhận loại nào.
class NoticeRulesScreen extends StatefulWidget {
  const NoticeRulesScreen({super.key});
  @override
  State<NoticeRulesScreen> createState() => _NoticeRulesScreenState();
}

class _NoticeRulesScreenState extends State<NoticeRulesScreen> {
  /// Đang gửi: hiện ngay trạng thái mới, khóa công tắc tới khi máy chủ trả lời.
  final _busy = <String, bool>{};

  Future<void> _set(String key, bool on, Future<void> Function() reload) async {
    setState(() => _busy[key] = on);
    try {
      await session.post('notice_rules', {'key': key, 'on': on});
      final me = await session.get('me');
      if (mounted) session.setMe(me);
    } on ApiError catch (e) {
      if (mounted) toast(context, e.message, bad: true);
    }
    await reload();
    if (mounted) setState(() => _busy.remove(key));
  }

  @override
  Widget build(BuildContext context) => Screen(
      'Phân quyền thông báo',
      DataView(
          path: 'notice_rules',
          builder: (context, d, reload) => [
                Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                    child: Text(
                        d['scope'] == 'hq'
                            ? 'Chọn cấp nào được nhận loại nào. Mỗi người vẫn chỉ nhận tin về máy mình được xem.'
                            : 'Chọn việc nhân viên của đại lý được nhận. Mỗi nhân viên vẫn chỉ nhận tin về máy giao cho mình.',
                        style: const TextStyle(color: C.mut, height: 1.45))),
                for (final s in jl(d['sections']))
                  ListPane(title: '${s['title']}', children: [
                    for (final x in jl(s['items']))
                      SwitchListTile(
                          value: _busy['${x['key']}'] ?? x['on'] == true,
                          onChanged: '${x['lock']}'.isNotEmpty || _busy.containsKey('${x['key']}') ? null : (v) => _set('${x['key']}', v, reload),
                          title: Text('${x['title']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text('${x['lock']}'.isNotEmpty ? '${x['lock']}' : '${x['sub']}', style: const TextStyle(color: C.mut))),
                  ]),
                const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                        'Áp dụng cho tin mới. Tắt ở đây thì không gửi về điện thoại và không vào hộp thông báo; mục Hỗ trợ vẫn hiện khách đang chờ. Ai bị dò mật khẩu thì chính người đó luôn được báo.',
                        style: TextStyle(color: C.mut, fontSize: 13, height: 1.45))),
              ]));
}
