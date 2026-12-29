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

/// «Phiếu tổng» (máy bật nhận mọi món): thêm bản sao ĐỦ món của lần gửi vào nhóm của máy đó.
///
/// Không bỏ món chưa gán nữa — đường bếp mặc định chỉ in MỘT máy, nên máy tổng không chắc đã nhận
/// các món đó. Chống in đôi trên cùng máy làm ở đường mặc định ([kitchenDefaultCovered]).
Map<String, List<T>> mergeKitchenCopyAll<T>({
  required Map<String, List<T>> assigned,
  required List<T> allLines,
  required Iterable<String> copyPrinterIds,
}) {
  final out = <String, List<T>>{
    for (final e in assigned.entries) e.key: [...e.value],
  };
  for (final id in copyPrinterIds) {
    if (id.trim().isEmpty || allLines.isEmpty) continue;
    // Gán món theo id có thể khác hoa/thường với id máy tổng.
    final existingKey = out.keys
        .where((k) => k.toLowerCase() == id.toLowerCase())
        .firstOrNull;
    final group = out.putIfAbsent(existingKey ?? id, () => []);
    for (final l in allLines) {
      if (!group.contains(l)) group.add(l);
    }
  }
  return out;
}

/// Máy đường bếp mặc định chọn trùng máy «phiếu tổng» đã nhận đủ món → không in lần hai.
bool kitchenDefaultCovered(String? printerId, Set<String> coveredLower) {
  final id = (printerId ?? '').trim().toLowerCase();
  return id.isNotEmpty && coveredLower.contains(id);
}

/// Câu báo khi món gán máy nội bộ của thiết bị khác mà máy đó chưa chia sẻ cloud.
String kitchenUnreachablePrinterMessage(String printerName) =>
    'Máy in «$printerName» cài ở máy khác và chưa chia sẻ. Ở máy đó vào Thiết lập SBOX › Máy in › Máy in cloud, bật «Chia sẻ máy in của thiết bị này», hoặc chọn máy in khác.';

/// Cửa hàng chỉ có máy in bếp gắn riêng ở thiết bị khác (chưa chia sẻ): lệnh gửi lên máy chủ không máy nào nhận.
const kitchenNoSharedPrinterMessage =
    'Máy này chưa có máy in Báo bếp, máy in ở thiết bị khác chưa chia sẻ nên phiếu bếp không in được. Thêm máy in có vai trò «Báo bếp» trên máy này, hoặc bật «Dùng cho máy khác» ở thiết bị đang cắm máy in.';
