import 'package:flutter/material.dart';

import '../l10n/app_tr.dart';
import '../services/api_service.dart';
import '../widgets/sbox/sbox_ui.dart';
import '../widgets/settings/settings_page.dart';

/// «Điều trợ lý đã học» của cửa hàng: tên gọi riêng của món, quy định đã dạy, góp ý chờ duyệt, câu bị chấm chưa đúng.
class AiLearnedSection extends StatefulWidget {
  const AiLearnedSection({super.key, required this.api});

  final ApiService api;

  @override
  State<AiLearnedSection> createState() => _AiLearnedSectionState();
}

class _AiLearnedSectionState extends State<AiLearnedSection> {
  static const _collapsed = 8;

  List<Map<String, dynamic>> _items = const [], _wrong = const [];
  int _good = 0, _bad = 0;
  bool _canEdit = false, _loading = true, _all = false, _showWrong = false;
  String? _error;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  static List<Map<String, dynamic>> _rows(dynamic v) =>
      ((v as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();

  Future<void> _load() async {
    final r = await widget.api.getAiMemories();
    if (!mounted) return;
    final d = r['data'];
    setState(() {
      _loading = false;
      if (r['isSuccess'] == true && d is Map) {
        _error = null;
        _items = _rows(d['items']);
        _wrong = _rows(d['wrong']);
        _good = (d['good'] as num?)?.toInt() ?? 0;
        _bad = (d['bad'] as num?)?.toInt() ?? 0;
        _canEdit = d['canEdit'] == true;
      } else {
        _error = (r['message'] ?? 'Không tải được').toString();
      }
    });
  }

  void _toast(String text, {bool bad = false}) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(tr(text)), backgroundColor: bad ? SboxColors.danger : null, behavior: SnackBarBehavior.floating));

  Future<void> _run(String id, Future<Map<String, dynamic>> Function() call, String done) async {
    setState(() => _busy.add(id));
    final r = await call();
    if (!mounted) return;
    setState(() => _busy.remove(id));
    if (r['isSuccess'] == true) {
      _toast(done);
      await _load();
    } else {
      _toast((r['message'] ?? 'Không lưu được').toString(), bad: true);
    }
  }

  Future<void> _edit({Map<String, dynamic>? item, String phrase = '', String meaning = ''}) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _TeachDialog(
        api: widget.api,
        id: item?['id']?.toString(),
        phrase: item?['phrase']?.toString() ?? phrase,
        meaning: item?['meaning']?.toString() ?? meaning,
        // Tên gọi của món: tên hàng lấy từ danh mục, chỉ đổi được chữ người ta hay gọi.
        lockMeaning: item?['kind'] == 'alias',
      ),
    );
    if (saved != true || !mounted) return;
    _toast('Trợ lý đã nhớ, dùng ngay từ câu hỏi tiếp theo');
    await _load();
  }

  Future<void> _delete(Map<String, dynamic> m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa điều này?')),
        content: Text('«${m['phrase']}» = ${m['meaning']}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final id = m['id'].toString();
    await _run(id, () => widget.api.deleteAiMemory(id), 'Trợ lý đã quên điều này');
  }

  static String _source(Map<String, dynamic> m) => switch (m['source']) {
        'confirmed' => 'Tự học khi xác nhận phiếu',
        'feedback' => 'Góp ý câu trả lời',
        'taught' => 'Dạy qua trợ lý',
        _ => 'Nhập tay',
      };

  Widget _tile(Map<String, dynamic> m) {
    final id = m['id'].toString();
    final pending = m['status'] == 'pending';
    final busy = _busy.contains(id);
    final uses = (m['useCount'] as num?)?.toInt() ?? 0;
    final by = m['by']?.toString() ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: pending ? SboxTone.warning.bg : SboxColors.slate50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.border),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.rich(TextSpan(children: [
              TextSpan(text: '«${m['phrase']}»', style: const TextStyle(fontWeight: FontWeight.w700)),
              TextSpan(text: ': ${m['meaning']}'),
            ]), style: const TextStyle(fontSize: 13.5, color: SboxColors.slate900, height: 1.35)),
            const SizedBox(height: 2),
            Text(
              [
                if (pending) tr('Chờ duyệt'),
                tr(_source(m)),
                if (by.isNotEmpty) by,
                if (uses > 1) tr('đã dùng $uses lần'),
              ].join(' · '),
              style: TextStyle(fontSize: 11.5, color: pending ? SboxTone.warning.fg : SboxColors.slate600),
            ),
          ]),
        ),
        if (busy)
          const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
        else if (_canEdit) ...[
          if (pending)
            IconButton(
              tooltip: tr('Duyệt'),
              onPressed: () => _run(id, () => widget.api.approveAiMemory(id), 'Đã duyệt, trợ lý dùng ngay'),
              icon: const Icon(Icons.check_circle_outline_rounded, size: 20, color: SboxColors.success),
            ),
          IconButton(tooltip: tr('Sửa'), onPressed: () => _edit(item: m), icon: const Icon(Icons.edit_outlined, size: 18)),
          IconButton(tooltip: tr('Xóa'), onPressed: () => _delete(m), icon: const Icon(Icons.close_rounded, size: 18)),
        ],
      ]),
    );
  }

  Widget _wrongTile(Map<String, dynamic> w) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(w['question']?.toString() ?? '', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              Text(w['answer']?.toString() ?? '',
                  maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
            ]),
          ),
          const SizedBox(width: 8),
          SboxButton.secondary(
            label: 'Dạy lại',
            icon: Icons.school_outlined,
            onPressed: () => _edit(phrase: w['question']?.toString() ?? '', meaning: w['correction']?.toString() ?? ''),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    // Chưa có câu sửa thì mới cần dạy lại; đã có câu sửa thì nó nằm ở danh sách trên rồi.
    final wrong = _wrong.where((w) => (w['correction']?.toString() ?? '').isEmpty).toList();
    final shown = _all ? _items : _items.take(_collapsed).toList();
    return SettingsSection(
      title: 'Điều trợ lý đã học',
      subtitle: 'Tên gọi riêng của món và quy định của cửa hàng. Trợ lý tự học thêm khi bạn xác nhận phiếu hoặc bấm «Chưa đúng» ở câu trả lời. Sửa hoặc xóa có hiệu lực ngay',
      icon: Icons.school_outlined,
      children: [
        if (_loading)
          const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator())
        else if (_error != null)
          SettingsNote(_error!, icon: Icons.error_outline_rounded, tone: SboxTone.danger)
        else ...[
          if (_good + _bad > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 10),
              child: Text(tr('30 ngày qua: $_good câu trả lời đúng · $_bad câu chưa đúng'),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: SboxColors.slate700)),
            ),
          if (_items.isEmpty)
            const SettingsNote('Chưa học gì. Thử nói với trợ lý: «nhớ giúp tôi, ts là trà sữa».', tone: SboxTone.neutral),
          for (final m in shown) _tile(m),
          if (_items.length > _collapsed)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _all = !_all),
                child: Text(_all ? tr('Thu gọn') : tr('Xem tất cả ${_items.length} điều')),
              ),
            ),
          if (_canEdit)
            Align(
              alignment: Alignment.centerRight,
              child: SboxButton.secondary(label: 'Dạy thêm', icon: Icons.add_rounded, onPressed: () => _edit()),
            ),
          if (_canEdit && wrong.isNotEmpty) ...[
            TextButton.icon(
              style: TextButton.styleFrom(alignment: Alignment.centerLeft),
              onPressed: () => setState(() => _showWrong = !_showWrong),
              icon: Icon(_showWrong ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
              label: Text(tr('Câu bị chấm chưa đúng (${wrong.length})')),
            ),
            if (_showWrong)
              for (final w in wrong) _wrongTile(w),
          ],
        ],
      ],
    );
  }
}

class _TeachDialog extends StatefulWidget {
  const _TeachDialog({required this.api, this.id, this.phrase = '', this.meaning = '', this.lockMeaning = false});

  final ApiService api;
  final String? id;
  final String phrase, meaning;
  final bool lockMeaning;

  @override
  State<_TeachDialog> createState() => _TeachDialogState();
}

class _TeachDialogState extends State<_TeachDialog> {
  late final _phrase = TextEditingController(text: widget.phrase);
  late final _meaning = TextEditingController(text: widget.meaning);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _phrase.dispose();
    _meaning.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final r = await widget.api.saveAiMemory(id: widget.id, phrase: _phrase.text.trim(), meaning: _meaning.text.trim());
    if (!mounted) return;
    if (r['isSuccess'] == true) {
      Navigator.pop(context, true);
      return;
    }
    // Lỗi thì giữ nguyên bảng và chữ đã nhập.
    setState(() {
      _saving = false;
      _error = (r['message'] ?? 'Không lưu được').toString();
    });
  }

  @override
  Widget build(BuildContext context) {
    final ready = _phrase.text.trim().length >= 2 && _meaning.text.trim().isNotEmpty;
    return AlertDialog(
      scrollable: true,
      title: Text(tr(widget.id == null ? 'Dạy trợ lý' : 'Sửa điều đã học')),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: _phrase,
            autofocus: widget.phrase.isEmpty,
            maxLength: 200,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: tr('Khi nghe / hỏi về'),
              hintText: tr('Ví dụ: ts, khách sỉ, giờ mở cửa'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _meaning,
            enabled: !widget.lockMeaning,
            minLines: 2,
            maxLines: 5,
            maxLength: 500,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: tr('Trợ lý cần hiểu là'),
              hintText: tr('Ví dụ: Trà sữa trân châu'),
              helperText: tr(widget.lockMeaning ? 'Tên món lấy từ danh mục hàng hóa' : 'Tên gọi của món: gõ đúng tên món trong danh mục'),
              helperMaxLines: 2,
              border: const OutlineInputBorder(),
            ),
          ),
          if (_error != null) SettingsNote(_error!, icon: Icons.error_outline_rounded, tone: SboxTone.danger),
        ]),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: Text(tr('Hủy'))),
        FilledButton(
          onPressed: _saving || !ready ? null : _save,
          child: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(tr('Lưu')),
        ),
      ],
    );
  }
}
