/// Tải đủ mọi trang của một danh sách API, trả về như một phản hồi thường (`isSuccess` + `data` là danh sách).
///
/// * Trang 1 lỗi → trả nguyên phản hồi lỗi (nơi gọi xử lý như trước).
/// * Trang sau lỗi → ném lỗi: có được một phần rồi coi như đủ thì bảng lương thiếu dòng mà không ai biết.
/// * Bỏ dòng trùng `id` (có người thêm dòng đúng lúc đang tải thì trang sau bị đẩy lùi).
Future<Map<String, dynamic>> loadAllPages(
  Future<Map<String, dynamic>> Function(int page, int pageSize) fetch, {
  int pageSize = 1000,
  int maxPages = 200,
}) async {
  final all = <dynamic>[];
  final seen = <String>{};
  for (var page = 1; page <= maxPages; page++) {
    final res = await fetch(page, pageSize);
    if (res['isSuccess'] != true) {
      if (page == 1) return res;
      throw StateError('Tải trang $page không được: ${res['message'] ?? ''}');
    }
    final items = _itemsOf(res);
    for (final row in items) {
      final id = row is Map ? '${row['id'] ?? ''}' : '';
      if (id.isEmpty || seen.add(id)) all.add(row);
    }
    if (items.length < pageSize) return {'isSuccess': true, 'data': all};
  }
  throw StateError('Danh sách quá dài (hơn ${maxPages * pageSize} dòng)');
}

List<dynamic> _itemsOf(Map<String, dynamic> res) {
  final data = res['data'] ?? res['items'];
  if (data is List) return data;
  if (data is Map) return (data['items'] ?? data['data']) as List? ?? const [];
  return const [];
}
