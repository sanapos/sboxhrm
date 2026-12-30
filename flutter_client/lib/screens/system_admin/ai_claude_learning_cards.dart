import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'system_admin_helpers.dart';

/// Claude (Anthropic) dùng chung: bật thì mọi tính năng AI đang chạy bằng khóa chung (trợ lý, quét menu bằng ảnh,
/// đọc hóa đơn, mẫu Word…) dùng Claude; Claude lỗi thì tự quay về Gemini. Giọng nói vẫn dùng Gemini.
class SystemClaudeConfigCard extends StatefulWidget {
  const SystemClaudeConfigCard({super.key});

  @override
  State<SystemClaudeConfigCard> createState() => _SystemClaudeConfigCardState();
}

class _SystemClaudeConfigCardState extends State<SystemClaudeConfigCard> {
  final _api = ApiService();
  final _keyCtrl = TextEditingController();
  String _maskedKey = '';
  List<String> _models = const ['claude-opus-5-5'];
  List<String> _efforts = const ['low', 'medium', 'high'];
  String _model = 'claude-opus-5-5';
  String _effort = 'medium';
  bool _enabled = false;
  bool _configured = false;
  bool _loading = true;
  bool _saving = false;
  bool _testing = false;
  String? _testReply;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    super.dispose();
  }

  void _apply(Map d) {
    _maskedKey = (d['apiKey'] ?? '').toString();
    _models = ((d['models'] as List?) ?? _models).map((e) => e.toString()).toList();
    _efforts = ((d['efforts'] as List?) ?? _efforts).map((e) => e.toString()).toList();
    final m = (d['model'] ?? '').toString();
    _model = _models.contains(m) ? m : _models.first;
    final e = (d['effort'] ?? '').toString();
    _effort = _efforts.contains(e) ? e : 'medium';
    _enabled = d['enabled'] == true;
    _configured = d['isConfigured'] == true;
  }

  Future<void> _load() async {
    final res = await _api.getClaudeConfig();
    if (!mounted) return;
    setState(() {
      if (res['isSuccess'] == true && res['data'] is Map) _apply(res['data'] as Map);
      _loading = false;
    });
  }

  Future<void> _save({bool remove = false}) async {
    setState(() => _saving = true);
    final key = _keyCtrl.text.trim();
    final res = await _api.saveClaudeConfig({
      if (key.isNotEmpty) 'apiKey': key,
      if (remove) 'removeApiKey': true,
      'model': _model,
      'effort': _effort,
      'enabled': _enabled,
    });
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _apply(res['data'] as Map);
        _keyCtrl.clear();
      }
    });
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(context, remove ? tr('Đã xóa khóa Claude') : tr('Đã lưu cấu hình Claude'));
    } else {
      AdminHelpers.showApiError(context, res, 'Không lưu được cấu hình Claude');
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testReply = null;
    });
    final res = await _api.testClaudeConfig();
    if (!mounted) return;
    setState(() {
      _testing = false;
      final d = res['data'];
      _testReply = d is Map ? d['reply']?.toString() : null;
    });
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(context, tr('Kết nối Claude thành công ($_model)'));
    } else {
      AdminHelpers.showApiError(context, res, 'Không kết nối được Claude');
    }
  }

  String _modelLabel(String m) => switch (m) {
        'claude-opus-5-6' => tr('Claude Opus 5.6 — mới nhất, cùng giá Opus 5.5'),
        'claude-sonnet-5-6' => tr('Claude Sonnet 5.6 — mới nhất, rẻ bằng nửa Opus'),
        'claude-opus-5-5' => tr('Claude Opus 5.5 — mặc định, cân bằng'),
        'claude-sonnet-5-5' => tr('Claude Sonnet 5.5 — nhanh, rẻ bằng nửa Opus'),
        'claude-haiku-5-5' => tr('Claude Haiku 5.5 — nhanh nhất, rẻ nhất'),
        'claude-fable-5-2' => tr('Claude Fable 5.2 — mạnh nhất, chậm và đắt nhất'),
        _ => m,
      };

  String _effortLabel(String e) => switch (e) {
        'low' => tr('Nhanh, tiết kiệm'),
        'high' => tr('Kỹ nhất (chậm, tốn hơn)'),
        _ => tr('Cân bằng'),
      };

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 4),
      child: ExpansionTile(
        leading: const Icon(Icons.psychology_alt, color: SboxColors.violet),
        title: Text(tr('AI dùng chung (Claude)'), style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(_loading
            ? tr('Đang tải…')
            : !_configured
                ? tr('Chưa nhập khóa — đang dùng Gemini')
                : (_enabled ? tr('Đang bật · $_model') : tr('Đã có khóa · đang tắt'))),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Text(
            tr('Bật Claude thì trợ lý AI, quét menu bằng ảnh, đọc hóa đơn, mẫu Word… của mọi cửa hàng chưa có khóa riêng chạy bằng Claude; Claude lỗi hoặc hết lượt thì tự quay về Gemini. Giọng nói vẫn dùng Gemini.'),
            style: TextStyle(color: SboxColors.slate700, fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (_maskedKey.isNotEmpty)
            Row(
              children: [
                const Icon(Icons.lock, size: 16, color: SboxColors.slate500),
                const SizedBox(width: 8),
                Expanded(child: Text('${tr('Khóa')}: $_maskedKey', style: const TextStyle(fontFamily: 'monospace', fontSize: 13))),
                IconButton(
                  tooltip: tr('Xóa khóa này'),
                  onPressed: _saving ? null : () => _save(remove: true),
                  icon: const Icon(Icons.close, size: 18, color: SboxColors.dangerText),
                ),
              ],
            ),
          TextField(
            controller: _keyCtrl,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: InputDecoration(
              labelText: tr('Claude API key'),
              hintText: tr('sk-ant-… tạo ở console.anthropic.com › API Keys'),
              helperText: _maskedKey.isEmpty ? null : tr('Để trống = giữ khóa hiện tại'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _model,
            decoration: InputDecoration(labelText: tr('Model'), border: const OutlineInputBorder()),
            isExpanded: true,
            items: [for (final m in _models) DropdownMenuItem(value: m, child: Text(_modelLabel(m), overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() => _model = v ?? _models.first),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _effort,
            decoration: InputDecoration(labelText: tr('Mức suy nghĩ'), border: const OutlineInputBorder()),
            items: [for (final e in _efforts) DropdownMenuItem(value: e, child: Text(_effortLabel(e)))],
            onChanged: (v) => setState(() => _effort = v ?? 'medium'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Dùng Claude cho toàn hệ thống')),
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.save),
                label: Text(tr('Lưu')),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: _testing || !_configured ? null : _test,
                icon: _testing
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.bolt),
                label: Text(tr('Thử kết nối')),
              ),
            ],
          ),
          if (_testReply != null && _testReply!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerLeft, child: Text(_testReply!, style: const TextStyle(fontSize: 13))),
          ],
        ],
      ),
    );
  }
}

/// Trợ lý tự học: câu hỏi cách dùng mà trợ lý chưa trả lời chắc → AI soạn bài (chỉ từ tài liệu SBOX) → duyệt thì nạp
/// vào kho hướng dẫn ngay.
class SystemAiLearningCard extends StatefulWidget {
  const SystemAiLearningCard({super.key});

  @override
  State<SystemAiLearningCard> createState() => _SystemAiLearningCardState();
}

class _SystemAiLearningCardState extends State<SystemAiLearningCard> {
  final _api = ApiService();
  List<Map> _gaps = const [];
  List<Map> _articles = const [];
  int _openCount = 0;
  int _loaded = 0;
  String _writer = '';
  bool _loading = true;
  bool _drafting = false;
  bool _autoDraft = true;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await _api.getAiLearning();
    if (!mounted) return;
    setState(() {
      _loading = false;
      final d = res['data'];
      if (res['isSuccess'] == true && d is Map) {
        _gaps = ((d['gaps'] as List?) ?? const []).whereType<Map>().toList();
        _articles = ((d['articles'] as List?) ?? const []).whereType<Map>().toList();
        _openCount = (d['openCount'] as num?)?.toInt() ?? 0;
        _loaded = (d['loaded'] as num?)?.toInt() ?? 0;
        _writer = (d['writer'] ?? '').toString();
        _autoDraft = d['autoDraft'] != false;
      }
    });
  }

  Future<void> _draft() async {
    setState(() => _drafting = true);
    final res = await _api.draftAiLearning();
    if (!mounted) return;
    setState(() => _drafting = false);
    final d = res['data'];
    if (res['isSuccess'] == true && d is Map) {
      AdminHelpers.showSuccess(
          context, tr('AI đã soạn ${d['drafted'] ?? 0} bài · ${d['needsInfo'] ?? 0} câu cần bổ sung tài liệu'));
    } else {
      AdminHelpers.showApiError(context, res, 'AI chưa soạn được bài nháp');
    }
    await _load();
  }

  Future<void> _run(String id, Future<Map<String, dynamic>> Function() call, String ok) async {
    setState(() => _busy.add(id));
    final res = await call();
    if (!mounted) return;
    setState(() => _busy.remove(id));
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(context, ok);
    } else {
      AdminHelpers.showApiError(context, res, 'Không lưu được thay đổi');
    }
    await _load();
  }

  Future<void> _edit(Map a) async {
    final title = TextEditingController(text: a['title']?.toString() ?? '');
    final summary = TextEditingController(text: a['summary']?.toString() ?? '');
    final bullets = TextEditingController(
        text: ((a['bullets'] as List?) ?? const []).map((e) => e.toString()).join('\n'));
    final tip = TextEditingController(text: a['tip']?.toString() ?? '');
    final keywords = TextEditingController(text: a['keywords']?.toString() ?? '');
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Sửa bài')),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (label, ctrl, lines) in [
                  (tr('Tiêu đề'), title, 1),
                  (tr('Tóm tắt'), summary, 2),
                  (tr('Các bước (mỗi dòng một bước)'), bullets, 6),
                  (tr('Mẹo'), tip, 2),
                  (tr('Từ khóa tìm kiếm'), keywords, 3),
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: TextField(
                      controller: ctrl,
                      minLines: lines,
                      maxLines: lines + 4,
                      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Lưu'))),
        ],
      ),
    );
    if (save == true) {
      final id = a['id'].toString();
      await _run(
          id,
          () => _api.updateAiLearnedArticle(id, {
                'title': title.text.trim(),
                'summary': summary.text.trim(),
                'bullets': bullets.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
                'tip': tip.text.trim(),
                'keywords': keywords.text.trim(),
              }),
          tr('Đã lưu bài'));
    }
    for (final c in [title, summary, bullets, tip, keywords]) {
      c.dispose();
    }
  }

  Widget _articleTile(Map a) {
    final id = a['id'].toString();
    final approved = a['status'] == 'approved';
    final busy = _busy.contains(id);
    final questions = ((a['questions'] as List?) ?? const []).map((e) => e.toString()).toList();
    return Card(
      elevation: 0,
      color: approved ? SboxColors.slate50 : null,
      shape: RoundedRectangleBorder(
          side: BorderSide(color: SboxColors.slate200), borderRadius: BorderRadius.circular(8)),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(a['title']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w700))),
                Text(approved ? tr('Đã duyệt') : tr('Chờ duyệt'),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: approved ? SboxColors.payHover : const Color(0xFFC2410C))),
              ],
            ),
            if ((a['summary'] ?? '').toString().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(a['summary'].toString(), style: const TextStyle(fontSize: 13)),
              ),
            for (final b in ((a['bullets'] as List?) ?? const []))
              Padding(
                padding: const EdgeInsets.only(top: 2, left: 8),
                child: Text('• $b', style: const TextStyle(fontSize: 13)),
              ),
            if (questions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${tr('Câu hỏi gốc')}: ${questions.join(' · ')}',
                    style: TextStyle(fontSize: 12, color: SboxColors.slate500)),
              ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                if (!approved)
                  FilledButton.tonal(
                    onPressed: busy ? null : () => _run(id, () => _api.reviewAiLearnedArticle(id, true), tr('Đã duyệt — trợ lý dùng bài này ngay')),
                    child: Text(tr('Duyệt')),
                  ),
                OutlinedButton(onPressed: busy ? null : () => _edit(a), child: Text(tr('Sửa'))),
                TextButton(
                  onPressed: busy ? null : () => _run(id, () => _api.reviewAiLearnedArticle(id, false), tr('Đã bỏ bài')),
                  child: Text(approved ? tr('Gỡ khỏi kho') : tr('Bỏ'), style: const TextStyle(color: SboxColors.dangerText)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _gapTile(Map g) {
    final id = g['id'].toString();
    final needsInfo = g['status'] == 'needs_info';
    final busy = _busy.contains(id);
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        radius: 14,
        backgroundColor: SboxColors.slate100,
        child: Text('${g['askCount'] ?? 1}', style: const TextStyle(fontSize: 12)),
      ),
      title: Text(g['question']?.toString() ?? ''),
      subtitle: needsInfo
          ? Text('${tr('Cần bổ sung tài liệu')}: ${g['note'] ?? ''}', style: const TextStyle(color: Color(0xFFC2410C)))
          : null,
      trailing: Wrap(
        children: [
          if (needsInfo)
            IconButton(
              tooltip: tr('Cho AI soạn lại'),
              onPressed: busy ? null : () => _run(id, () => _api.setAiGapStatus(id, false), tr('Đã mở lại câu hỏi')),
              icon: const Icon(Icons.refresh, size: 18),
            ),
          IconButton(
            tooltip: tr('Bỏ qua câu này'),
            onPressed: busy ? null : () => _run(id, () => _api.setAiGapStatus(id, true), tr('Đã bỏ qua')),
            icon: const Icon(Icons.visibility_off_outlined, size: 18),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final drafts = _articles.where((a) => a['status'] != 'approved').length;
    return Card(
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 4),
      child: ExpansionTile(
        leading: const Icon(Icons.school_outlined, color: SboxColors.violet),
        title: Text(tr('Trợ lý tự học'), style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(_loading
            ? tr('Đang tải…')
            : tr('$_openCount câu chưa có bài · $drafts bài chờ duyệt · $_loaded bài đã học')),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Text(
            tr('Câu hỏi cách dùng mà trợ lý chưa trả lời chắc được tự ghi lại. Bấm «Nhờ AI soạn bài» để AI viết hướng dẫn chỉ từ tài liệu SBOX hiện có; kiểm tra, sửa rồi «Duyệt» thì trợ lý dùng ngay, không cần cập nhật phần mềm.'),
            style: TextStyle(color: SboxColors.slate700, fontSize: 13),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _drafting || _openCount == 0 ? null : _draft,
                icon: _drafting
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.auto_fix_high),
                label: Text(tr('Nhờ AI soạn bài')),
              ),
              const SizedBox(width: 12),
              if (_writer.isNotEmpty)
                Flexible(child: Text(tr('Người soạn: $_writer'), style: TextStyle(fontSize: 12, color: SboxColors.slate500))),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Tự soạn bài nháp mỗi ngày')),
            subtitle: Text(tr('Có câu bị chấm sai hoặc hỏi nhiều lần thì AI soạn sẵn, tối đa một lượt mỗi ngày. Bạn vẫn phải duyệt mới dùng.')),
            value: _autoDraft,
            onChanged: _busy.contains('auto')
                ? null
                : (v) {
                    setState(() => _autoDraft = v);
                    _run('auto', () => _api.setAiAutoDraft(v), v ? tr('Đã bật tự soạn bài nháp') : tr('Đã tắt tự soạn bài nháp'));
                  },
          ),
          if (_articles.isNotEmpty) ...[
            const SizedBox(height: 16),
            Align(alignment: Alignment.centerLeft, child: Text(tr('Bài AI soạn'), style: const TextStyle(fontWeight: FontWeight.w700))),
            const SizedBox(height: 8),
            for (final a in _articles) _articleTile(a),
          ],
          if (_gaps.isNotEmpty) ...[
            const SizedBox(height: 16),
            Align(
                alignment: Alignment.centerLeft,
                child: Text(tr('Câu hỏi chưa có bài (số lần hỏi)'), style: const TextStyle(fontWeight: FontWeight.w700))),
            for (final g in _gaps) _gapTile(g),
          ],
        ],
      ),
    );
  }
}
