/// Nhãn nhân viên trong danh sách và ô chọn: chỉ hiện TÊN để đọc được trên điện thoại;
/// mã nhân viên chỉ đi kèm khi trong cùng danh sách có người trùng tên (không kèm thì không chọn đúng người được).
class EmployeeLabels {
  EmployeeLabels(Iterable<(String name, String code)> people) {
    for (final (name, code) in people) {
      final n = name.trim();
      if (n.isNotEmpty) (_codes[n] ??= <String>{}).add(code.trim());
    }
  }

  /// Danh sách dạng Map từ API: đọc `fullName` / `lastName` + `firstName` / `employeeName` và `employeeCode`.
  factory EmployeeLabels.maps(Iterable<Map<String, dynamic>> people) =>
      EmployeeLabels([for (final e in people) (employeeNameOf(e), employeeCodeOf(e))]);

  final Map<String, Set<String>> _codes = {};

  bool isDuplicate(String name) => (_codes[name.trim()]?.length ?? 0) > 1;

  String of(String name, String code) {
    final n = name.trim(), c = code.trim();
    if (n.isEmpty) return c.isEmpty ? '—' : c;
    return isDuplicate(n) && c.isNotEmpty ? '$n · $c' : n;
  }

  String ofMap(Map<String, dynamic> e) => of(employeeNameOf(e), employeeCodeOf(e));
}

String employeeNameOf(Map<String, dynamic> e) {
  for (final k in const ['fullName', 'employeeName']) {
    final v = '${e[k] ?? ''}'.trim();
    if (v.isNotEmpty) return v;
  }
  return '${e['lastName'] ?? ''} ${e['firstName'] ?? ''}'.trim();
}

String employeeCodeOf(Map<String, dynamic> e) => '${e['employeeCode'] ?? ''}'.trim();
