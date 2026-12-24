/// Chương trình tính lương chạy trên máy chủ (API C# gọi khi xem / chốt bảng lương).
///
/// Đầu vào (stdin, JSON — token không đưa lên dòng lệnh để khỏi lộ qua danh sách tiến trình):
///   {"baseUrl": "http://127.0.0.1:7070", "token": "...", "from": "2026-08-01", "to": "2026-08-31",
///    "employeeRole": false, "branchId": null, "headquarterId": null, "withSnapshots": false,
///    "finalize": false, "employeeIds": null, "branchHeader": null}
/// finalize=true: thêm "finalize": {request: {year, month, periodStart, periodEnd, items}, skipped: [...]}
///   — yêu cầu chốt lương dựng từ số máy chủ tự tính (employeeIds rỗng = mọi NV trong bảng).
/// Đầu ra (stdout, JSON): {"ok": true, "rows": [...], "notConfiguredSalaryCount": n,
///    "snapshots": {"<mã NV>": {...}}, "requests": n, "elapsedMs": n}
///
/// "mode": "explain" + "employeeIds" (mã / id NV, tối đa vài người): chỉ tính những NV đó,
///   trả {"ok": true, "explain": [{employee, steps, notes, netSalary…}]} — diễn giải cho trợ lý AI.
/// "mode": "setup": trả {"ok": true, "setup": {profiles, allowances, shiftSalaryLevels, storeRules, warnings}}
///   — hồ sơ lương tính thế nào, áp cho ai (không tính bảng lương).
/// "mode": "check": tính bảng lương rồi trả {"ok": true, "check": {employeeCount, issues: [{level, title, detail,
///   employees, fix}]}} — rà thiết lập lương (chỗ làm ra sai tiền / khách hay hiểu sai).
library;

import 'dart:convert';
import 'dart:io';

import 'package:payroll_engine/http_payroll_api.dart';
import 'package:payroll_engine/payroll/payroll_engine.dart';
import 'package:payroll_engine/payroll/payroll_explain.dart';
import 'package:payroll_engine/payroll/payroll_finalize.dart';

DateTime _day(String s) {
  final d = DateTime.parse(s);
  return DateTime(d.year, d.month, d.day);
}

/// Như BranchFilterHelper.branchMatches của app: NV chưa gán chi nhánh thuộc trụ sở.
bool _inBranch(String? itemBranchId, String? selected, String? headquarterId) {
  if (selected == null || selected.isEmpty) return true;
  final bid = itemBranchId?.trim();
  if (bid == null || bid.isEmpty || bid == 'null') {
    return headquarterId == null || headquarterId.isEmpty || headquarterId == selected;
  }
  return bid == selected;
}

Future<void> _done(HttpPayrollApi api, Stopwatch sw, Map<String, dynamic> body) async {
  stdout.write(jsonEncode({'ok': true, ...body, 'requests': api.requestCount, 'elapsedMs': sw.elapsedMilliseconds},
      toEncodable: (o) => o is DateTime ? o.toIso8601String() : o.toString()));
  await stdout.flush();
  api.close();
  exit(0);
}

Future<void> main(List<String> args) async {
  final sw = Stopwatch()..start();
  HttpPayrollApi? api;
  try {
    final input = jsonDecode(await stdin.transform(utf8.decoder).join()) as Map<String, dynamic>;
    api = HttpPayrollApi(
      baseUrl: input['baseUrl'] as String,
      token: input['token'] as String,
      branchHeader: input['branchHeader'] as String?,
    );
    final engine = PayrollEngine(api: api, isEmployeeRole: input['employeeRole'] == true)
      ..fromDate = _day(input['from'] as String)
      ..toDate = _day(input['to'] as String);
    await engine.loadPayrollData();

    final mode = input['mode'] as String?;
    if (mode == 'setup') {
      _done(api, sw, {'setup': salarySetupOverview(engine)});
      return;
    }
    if (mode == 'check') {
      engine.explainMode = true;
      final rows = engine.computeRows();
      _done(api, sw, {
        'check': {
          'employeeCount': rows.length,
          'issues': salarySetupCheck(engine, rows),
        },
      });
      return;
    }
    if (mode == 'explain') {
      final ids = ((input['employeeIds'] as List?) ?? const []).map((e) => '$e'.toLowerCase()).toSet();
      final search = foldVn('${input['employee'] ?? ''}');
      // Tìm theo tên / mã trong đúng danh sách NV người hỏi được xem (đã nạp bằng quyền của họ).
      var picked = engine.employees
          .where((e) => ids.contains(e.id.toLowerCase()) || ids.contains(e.employeeCode.toLowerCase()))
          .toList();
      if (picked.isEmpty && search.isNotEmpty) {
        final exact = engine.employees
            .where((e) => foldVn(e.fullName) == search || foldVn(e.employeeCode) == search)
            .toList();
        picked = exact.isNotEmpty
            ? exact
            : engine.employees
                .where((e) => ' ${foldVn(e.fullName)} '.contains(' $search ') || foldVn(e.employeeCode).contains(search))
                .toList();
        if (picked.isEmpty) {
          picked = engine.employees.where((e) => foldVn(e.fullName).contains(search)).toList();
        }
      }
      if (picked.isEmpty && search.isEmpty && ids.isEmpty && engine.employees.length == 1) {
        picked = engine.employees; // nhân viên tự hỏi lương của mình
      }
      if (picked.length > 3) {
        _done(api, sw, {
          'explain': const [],
          'candidates': [for (final e in picked.take(20)) '${e.fullName} (${e.employeeCode})'],
          'message': 'Có ${picked.length} nhân viên khớp — hỏi lại người dùng muốn xem ai.',
        });
        return;
      }
      final codes = picked.map((e) => e.employeeCode).toSet();
      engine.explainMode = true;
      final rows = picked.isEmpty ? const <Map<String, dynamic>>[] : engine.computeRows(includeEmployee: (e) => codes.contains(e.employeeCode));
      _done(api, sw, {
        'explain': [
          for (final r in rows) explainPayrollRow(r, from: engine.fromDate, to: engine.toDate),
        ],
        if (picked.isEmpty) 'message': 'Không tìm thấy nhân viên «${input['employee'] ?? ''}» trong phạm vi tài khoản được xem.',
      });
      return;
    }

    final branchId = input['branchId'] as String?;
    final hq = input['headquarterId'] as String?;
    final rows = engine.computeRows(
      includeEmployee: branchId == null || branchId.isEmpty ? null : (e) => _inBranch(e.branchId, branchId, hq),
    )..sort((a, b) => '${a['code']}'.compareTo('${b['code']}'));

    final snapshots = <String, dynamic>{};
    if (input['withSnapshots'] == true) {
      for (final r in rows) {
        final code = '${r['code']}';
        snapshots[code] = engine.buildAttendanceSnapshot(code, r);
      }
    }

    Map<String, dynamic>? finalize;
    if (input['finalize'] == true) {
      final errs = [...api.failures, ...engine.loadErrors];
      if (errs.isNotEmpty) {
        throw StateError('Không tải đủ dữ liệu tính lương (${errs.length} lỗi, ví dụ: ${errs.first}) — '
            'chưa chốt, thử lại sau ít phút');
      }
      final ids = (input['employeeIds'] as List?)?.map((e) => '$e'.toLowerCase()).toSet() ?? const <String>{};
      final pick = ids.isEmpty
          ? rows
          : rows.where((r) => ids.contains('${r['employeeId']}'.toLowerCase()) || ids.contains('${r['code']}'.toLowerCase())).toList();
      final batch = buildPayrollFinalizeBatch(engine, pick);
      finalize = {'request': batch.request, 'skipped': batch.skipped};
    }

    stdout.write(jsonEncode({
      'ok': true,
      'rows': rows,
      'notConfiguredSalaryCount': engine.notConfiguredSalaryCount,
      'warnings': engine.configWarnings(),
      if (snapshots.isNotEmpty) 'snapshots': snapshots,
      if (finalize != null) 'finalize': finalize,
      'requests': api.requestCount,
      'elapsedMs': sw.elapsedMilliseconds,
    }, toEncodable: (o) => o is DateTime ? o.toIso8601String() : o.toString()));
    await stdout.flush();
    api.close();
    exit(0);
  } catch (e, st) {
    stdout.write(jsonEncode({'ok': false, 'error': '$e', 'stack': '$st'.split('\n').take(8).join('\n')}));
    await stdout.flush();
    api?.close();
    exit(1);
  }
}
