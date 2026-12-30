import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/employee_label.dart';

void main() {
  test('Chỉ hiện tên; người trùng tên mới kèm mã', () {
    final l = EmployeeLabels([
      ('Nguyễn Thị Phương Thảo', '1001'),
      ('Trần Hoàng Bảo Ngọc', '1002'),
      ('Trần Hoàng Bảo Ngọc', '1003'),
    ]);
    expect(l.of('Nguyễn Thị Phương Thảo', '1001'), 'Nguyễn Thị Phương Thảo');
    expect(l.of('Trần Hoàng Bảo Ngọc', '1003'), 'Trần Hoàng Bảo Ngọc · 1003');
  });

  test('Cùng một người xuất hiện nhiều dòng thì không tính là trùng tên', () {
    final l = EmployeeLabels([('Lê An', '1'), ('Lê An', '1'), (' Lê An ', '1')]);
    expect(l.isDuplicate('Lê An'), isFalse);
    expect(l.of('Lê An', '1'), 'Lê An');
  });

  test('Chưa có tên thì hiện mã, không có cả hai thì gạch ngang', () {
    final l = EmployeeLabels(const []);
    expect(l.of('', '1005'), '1005');
    expect(l.of(' ', ''), '—');
  });

  test('Đọc tên từ các dạng dữ liệu của máy chủ', () {
    final l = EmployeeLabels.maps([
      {'lastName': 'Võ Quốc', 'firstName': 'Khánh', 'employeeCode': '7'},
      {'fullName': 'Võ Quốc Khánh', 'employeeCode': '8'},
      {'employeeName': 'Bùi Nhung', 'employeeCode': 9},
    ]);
    expect(l.ofMap({'lastName': 'Võ Quốc', 'firstName': 'Khánh', 'employeeCode': '7'}), 'Võ Quốc Khánh · 7');
    expect(l.ofMap({'employeeName': 'Bùi Nhung', 'employeeCode': 9}), 'Bùi Nhung');
  });
}
