import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/pos_print_template.dart';
import '../services/api_service.dart';
import '../services/pos_network_monitor.dart';

/// Mẫu in lưu trên máy — mất mạng (bán offline) vẫn in đúng mẫu cửa hàng ngay sau khi mở lại app.
const _tplDiskPrefix = 'pos_tpl_cache_v1_';

/// Bỏ mẫu in lưu trên máy khi máy chuyển sang cửa hàng khác (khóa không gắn mã cửa hàng).
Future<void> clearPosPrintTemplateDiskCache() async {
  final prefs = await SharedPreferences.getInstance();
  for (final k in prefs.getKeys().where((k) => k.startsWith(_tplDiskPrefix)).toList()) {
    await prefs.remove(k);
  }
}

Future<List<PosPrintTemplate>> _readDiskTemplates(String documentType) async {
  try {
    final raw = (await SharedPreferences.getInstance()).getString(_tplDiskPrefix + documentType);
    if (raw == null || raw.isEmpty) return const [];
    return parsePosPrintTemplatesResponse({'isSuccess': true, 'data': jsonDecode(raw)})
        .where((t) => t.isActive)
        .toList();
  } catch (_) {
    return const [];
  }
}

List<PosPrintTemplate> parsePosPrintTemplatesResponse(Map<String, dynamic> res) {
  if (res['isSuccess'] == true && res['data'] is List) {
    return (res['data'] as List)
        .map((e) => PosPrintTemplate.fromJson(e as Map<String, dynamic>))
        .toList();
  }
  return [];
}

/// Mẫu khổ [templatePaper] in được trên máy khổ [printerPaper] không (mẫu hẹp hơn vẫn in được).
bool posPrintTemplateFitsPaper(String templatePaper, String printerPaper) {
  final t = templatePaper.trim().toUpperCase();
  final p = printerPaper.trim().toUpperCase();
  if (t == p) return true;
  return p == PosPrintPaperSizes.k80.toUpperCase() && t == PosPrintPaperSizes.k58.toUpperCase();
}

/// Chọn mẫu đúng khổ máy (K58/K80). Mặc định store K80 không dùng cho máy 58mm.
PosPrintTemplate? pickPosPrintTemplateForPaper(
  List<PosPrintTemplate> list, {
  String? paperSize,
  String? templateId,
}) {
  if (list.isEmpty) return null;
  DateTime stamp(PosPrintTemplate t) =>
      t.updatedAt ?? t.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
  final want = (paperSize ?? '').trim().toUpperCase();
  // Mẫu người dùng đã chọn được ưu tiên khi in vừa khổ máy (K58 in được trên máy 80 mm, K80 thì
  // không in trên máy 58 mm). Trước đây biết khổ máy là bỏ qua mẫu đã chọn: C20 chọn «HĐ K58» mà
  // máy 80 mm vẫn in mẫu K80 — chọn mẫu như không có tác dụng.
  if (templateId != null && templateId.isNotEmpty) {
    final hit = list.where((t) => t.id == templateId).firstOrNull;
    if (hit != null && (want.isEmpty || posPrintTemplateFitsPaper(hit.paperSize, want))) return hit;
  }
  if (want.isNotEmpty) {
    final sized = list
        .where((t) => t.paperSize.trim().toUpperCase() == want)
        .toList();
    if (sized.isNotEmpty) {
      final defs = sized.where((t) => t.isDefault).toList();
      final pool = defs.isNotEmpty ? defs : sized;
      pool.sort((a, b) => stamp(b).compareTo(stamp(a)));
      return pool.first;
    }
  }
  if (templateId != null && templateId.isNotEmpty) {
    final hit = list.where((t) => t.id == templateId).firstOrNull;
    if (hit != null) return hit;
  }
  final defaults = list.where((t) => t.isDefault).toList();
  final pool = defaults.isNotEmpty ? defaults : list;
  final sorted = [...pool]..sort((a, b) => stamp(b).compareTo(stamp(a)));
  return sorted.first;
}

class _TplCacheEntry {
  _TplCacheEntry(this.list, this.epoch) : at = DateTime.now();
  final List<PosPrintTemplate> list;
  final int epoch;
  final DateTime at;
}

final _tplCache = <String, _TplCacheEntry>{};
final _tplInflight = <String, Future<List<PosPrintTemplate>?>>{};

/// Sau thời gian này lần in tiếp vẫn dùng bản đệm nhưng tải lại ở nền.
const _tplFreshFor = Duration(seconds: 30);

/// Tải danh sách mẫu in; tự seed mặc định nếu chưa có.
/// Có bộ nhớ đệm: in bill không phải chờ API mẫu in mỗi lần (bản đệm cũ → trả ngay, tải lại ở nền).
Future<List<PosPrintTemplate>> loadPosPrintTemplates(
  ApiService api,
  String documentType,
) async {
  final hit = _tplCache[documentType];
  if (hit != null && hit.epoch == posPrintTemplatesEpoch && hit.list.isNotEmpty) {
    if (DateTime.now().difference(hit.at) > _tplFreshFor) {
      unawaited(_fetchPosPrintTemplates(api, documentType).catchError((_) => hit.list as List<PosPrintTemplate>?));
    }
    return hit.list;
  }
  // Mất kết nối máy chủ: dùng mẫu đã lưu trên máy ngay, không chờ hết giờ.
  if (!PosNetworkMonitor.instance.reachable.value) {
    final disk = await _readDiskTemplates(documentType);
    if (disk.isNotEmpty) return disk;
  }
  final fetched = await _fetchPosPrintTemplates(api, documentType);
  // Máy chủ trả lời (kể cả danh sách rỗng) là đúng — chỉ dùng bản lưu trên máy khi KHÔNG gọi được máy chủ.
  // Trước đây rỗng cũng lấy bản trên máy: màn «Mẫu in» hiện mẫu đã bị xóa, bấm Lưu báo «Không tìm thấy mẫu in»,
  // còn lúc in lại dùng mẫu dựng sẵn ⇒ tem in ra khác mẫu thấy trong thiết lập.
  if (fetched != null) return fetched;
  return _readDiskTemplates(documentType);
}

final Map<String, String> _tplDiskLast = {};

Future<List<PosPrintTemplate>?> _fetchPosPrintTemplates(ApiService api, String documentType) {
  final running = _tplInflight[documentType];
  if (running != null) return running;
  final epoch = posPrintTemplatesEpoch;
  final f = _loadPosPrintTemplatesFromApi(api, documentType).then((list) {
    if (list != null && list.isNotEmpty) _tplCache[documentType] = _TplCacheEntry(list, epoch);
    if (list != null && list.isEmpty) _tplCache.remove(documentType);
    return list;
  }).whenComplete(() {
    _tplInflight.remove(documentType);
  });
  _tplInflight[documentType] = f;
  return f;
}

/// null = không gọi được máy chủ (dùng bản trên máy); danh sách (có thể rỗng) = máy chủ đã trả lời.
Future<List<PosPrintTemplate>?> _loadPosPrintTemplatesFromApi(
  ApiService api,
  String documentType,
) async {
  var res = await api.getPosPrintTemplates(documentType: documentType);
  if (res['isSuccess'] != true) return null;
  var templates = parsePosPrintTemplatesResponse(res);
  if (res['data'] is List) {
    // Làm mới nền mỗi ~30s khi in: chỉ ghi prefs khi mẫu thật sự đổi (ghi prefs = ghi lại cả tệp XML).
    final encoded = jsonEncode(res['data']);
    if (_tplDiskLast[documentType] != encoded) {
      _tplDiskLast[documentType] = encoded;
      unawaited(SharedPreferences.getInstance()
          .then((p) => p.setString(_tplDiskPrefix + documentType, encoded))
          .catchError((_) => false));
    }
  }

  if (templates.isEmpty) {
    await api.seedPosPrintTemplates(documentType: documentType);
    res = await api.getPosPrintTemplates(documentType: documentType);
    templates = parsePosPrintTemplatesResponse(res);
  }

  templates = templates.where((t) => t.isActive).toList();
  if (PosPrintPaperSizes.isLabelDoc(documentType)) {
    templates = templates
        .where((t) => PosPrintPaperSizes.isLabelSize(t.paperSize))
        .toList();
  }

  return templates;
}
