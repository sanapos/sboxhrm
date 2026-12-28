import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/screens/attendance_approval_screen.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/schedule_tools.dart';
import 'package:zkteco_flutter_client/utils/attendance_leave_lookup.dart';

/// Đơn nghỉ / phiếu sửa công tạo hộ nhân viên CHƯA có tài khoản mang tài khoản của người tạo (quản lý):
/// app phải nhận đúng nhân viên, không gán sang quản lý.
void main() {
  const manager = {'id': 'e-ql', 'employeeCode': 'QL1', 'applicationUserId': 'u-ql', 'branchId': 'b1'};
  const staff = {'id': 'e-nv', 'employeeCode': 'NV6', 'applicationUserId': null, 'branchId': 'b2'};
  final people = [Map<String, dynamic>.from(manager), Map<String, dynamic>.from(staff)];
  final day = DateTime(2026, 12, 9);
  Map<String, dynamic> leave({String? employeeId = 'e-nv', bool countAsWork = false}) => {
        'id': 'l', 'employeeId': employeeId, 'employeeUserId': 'u-ql', 'status': 'Approved', 'countAsWork': countAsWork,
        'startDate': '2026-12-09T00:00:00', 'endDate': '2026-12-09T00:00:00',
      };

  AbsenceCellKind kind(AttendanceLeaveLookup l, {String? code, String? userId, String? hrId}) => l.classify(
      day: day, employeeCode: code, employeeUserId: userId, hrEmployeeId: hrId, displayEmployeeId: null, isHoliday: false, isWeeklyOff: false);

  test('Đơn tạo hộ là của nhân viên, không phải của quản lý', () {
    expect(AttendanceLeaveLookup.leaveBelongsTo(leave(), employeeId: 'E-NV'), isTrue);
    expect(AttendanceLeaveLookup.leaveBelongsTo(leave(), employeeId: 'e-ql', userId: 'u-ql'), isFalse);
    // Đơn cũ chưa ghi employeeId: so tài khoản.
    expect(AttendanceLeaveLookup.leaveBelongsTo(leave(employeeId: null), employeeId: 'e-ql', userId: 'u-ql'), isTrue);
    expect(AttendanceLeaveLookup.leaveBelongsTo(leave(employeeId: null), employeeId: 'e-nv'), isFalse);
  });

  test('Bảng công: ngày phép tạo hộ chỉ hiện ở nhân viên nghỉ', () {
    final lookup = AttendanceLeaveLookup.fromLeaves([leave()], employeesList: people);
    expect(kind(lookup, code: 'NV6', hrId: 'e-nv'), AbsenceCellKind.approvedLeave);
    expect(kind(lookup, code: 'QL1', userId: 'u-ql', hrId: 'e-ql'), AbsenceCellKind.unpaidAbsent);
  });

  test('Đơn «vẫn tính công» cũng hiện Phép, không hiện Vắng', () {
    final lookup = AttendanceLeaveLookup.fromLeaves([leave(countAsWork: true)], employeesList: people);
    expect(kind(lookup, code: 'NV6', hrId: 'e-nv'), AbsenceCellKind.approvedLeave);
  });

  test('Nhân viên xem công của mình (không có danh sách nhân viên) vẫn thấy phép', () {
    final own = {...leave(employeeId: 'e-me'), 'employeeUserId': 'u-me'};
    expect(kind(AttendanceLeaveLookup.fromLeaves([own]), userId: 'u-me'), AbsenceCellKind.approvedLeave);
  });

  test('Phiếu sửa công tạo hộ: lấy nhân viên theo mã', () {
    expect(AttendanceApprovalScreen.employeeOf({'employeeCode': 'NV6', 'employeeUserId': 'u-ql'}, people)?['id'], 'e-nv');
    expect(AttendanceApprovalScreen.employeeOf({'employeeCode': '', 'employeeUserId': 'u-ql'}, people)?['id'], 'e-ql');
    expect(AttendanceApprovalScreen.employeeOf({'employeeCode': 'X', 'employeeUserId': null}, people), isNull);
  });

  test('Xếp ca hàng loạt: đếm lịch tạo thật, giữ lý do bị bỏ qua', () {
    final r = bulkScheduleResult({
      'isSuccess': true,
      'data': [{'id': '1'}, {'id': '2'}],
      'warnings': ['NV A: 09/12 — nghỉ phép đã duyệt'],
    });
    expect((r.created, r.skipped.length), (2, 1));
    expect(bulkScheduleResult({'isSuccess': true, 'data': null}), isA<({int created, List<String> skipped})>());
  });

  test('Lý do bỏ qua: cùng người, cùng lý do thì gom ngày', () {
    expect(
        mergeSkipReasons(['Hồ Hà: 28/12 — ca đã đủ người', 'Hồ Hà: 29/12 — ca đã đủ người', 'Lê Cúc: 29/12 — nghỉ phép đã duyệt', 'Lỗi mạng']),
        ['Hồ Hà: 28/12, 29/12 — ca đã đủ người', 'Lê Cúc: 29/12 — nghỉ phép đã duyệt', 'Lỗi mạng']);
  });
}
