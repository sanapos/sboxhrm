/// Logic thuần (không I/O) của luồng báo bếp nhiều máy in — tách riêng để kiểm thử.
library;

/// Một máy in lỗi trong lần gửi: gom các món của máy đó để tạo một phiếu treo.
class KitchenFailedGroup<T> {
  KitchenFailedGroup({
    required this.printerId,
    required this.printerName,
    required this.errorMessage,
  });

  final String printerId;
  final String printerName;
  final String errorMessage;
  final List<T> lines = [];
}

/// Gom lỗi theo máy in (mỗi máy một phiếu treo, không sinh nhiều phiếu trùng mã).
class KitchenFailureCollector<T> {
  final _groups = <String, KitchenFailedGroup<T>>{};

  bool get isEmpty => _groups.isEmpty;

  Iterable<KitchenFailedGroup<T>> get groups => _groups.values;

  void add({
    required String printerId,
    required String printerName,
    required List<T> lines,
    required String errorMessage,
  }) {
    final key = printerId.trim().toLowerCase();
    final g = _groups.putIfAbsent(
      key,
      () => KitchenFailedGroup<T>(
        printerId: printerId,
        printerName: printerName,
        errorMessage: errorMessage,
      ),
    );
    for (final l in lines) {
      if (!g.lines.contains(l)) g.lines.add(l);
    }
  }
}

/// «Cắt từng món»: in lần lượt từng món, kết quả chung chỉ đúng khi MỌI món in được.
///
/// Trước đây một món in được là cả lần gửi «thành công» — món lỗi không vào phiếu treo.
Future<({bool allOk, int okCount})> runKitchenCutPerItem<T>(
  List<T> items,
  Future<bool> Function(T item, int index) printOne,
) async {
  var okCount = 0;
  for (var i = 0; i < items.length; i++) {
    bool ok;
    try {
      ok = await printOne(items[i], i);
    } catch (_) {
      ok = false;
    }
    if (ok) okCount++;
  }
  return (allOk: okCount == items.length, okCount: okCount);
}
