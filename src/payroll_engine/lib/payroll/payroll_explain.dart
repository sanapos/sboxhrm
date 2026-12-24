/// Diễn giải bảng lương bằng lời — dựng TỪ CHÍNH số bộ tính lương đã ra (dòng `calcEmployeePayroll`
/// khi `explainMode = true`), không tính lại tiền. Trợ lý AI chỉ kể lại các dòng này cho khách hiểu.
library;

import 'package:intl/intl.dart';

import '../models/employee.dart';
import '../utils/allowance_calculator.dart';
import 'payroll_engine.dart';

final NumberFormat _vnd = NumberFormat('#,##0', 'en_US');
final NumberFormat _dec = NumberFormat('#,##0.##', 'en_US');

/// 1234567 → «1.234.567 đ» (chấm ngăn nghìn như người Việt quen đọc).
String money(num v) => '${_vnd.format(v.round()).replaceAll(',', '.')} đ';

/// 24.5 → «24,5».
String qty(num v) {
  final s = _dec.format(v);
  return s.replaceAll(',', '\u0001').replaceAll('.', ',').replaceAll('\u0001', '.');
}

double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
int _i(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
bool _b(Object? v) => v == true || '$v'.toLowerCase() == 'true';

String _day(Object? iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  return d == null ? '' : DateFormat('dd/MM').format(d);
}

/// Một dòng diễn giải: [group] = thu_nhap | khau_tru | tong.
Map<String, dynamic> _step(String group, String label, String formula, num amount, {String? note}) => {
      'group': group,
      'label': label,
      'formula': formula,
      'amount': amount.round(),
      if (note != null && note.isNotEmpty) 'note': note,
    };

/// Diễn giải lương của MỘT dòng bảng lương (đã tính với `explainMode = true`).
Map<String, dynamic> explainPayrollRow(
  Map<String, dynamic> row, {
  required DateTime from,
  required DateTime to,
  DateTime? today,
}) {
  final steps = <Map<String, dynamic>>[];
  final notes = <String>[];
  final calc = (row['calc'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
  final segs = [
    for (final s in (row['salarySegments'] as List? ?? const [])) (s as Map).cast<String, dynamic>(),
  ];
  final noProfile = _b(row['noSalaryProfile']);

  if (noProfile) {
    notes.add('Nhân viên chưa được gán hồ sơ lương nên không có lương chính (chỉ còn các khoản áp chung như phụ cấp). '
        'Vào Thiết lập lương → chọn nhân viên → gán hồ sơ lương rồi xem lại.');
  }

  // ── Lương chính theo từng đoạn hồ sơ ──
  final multi = segs.length > 1;
  if (multi) {
    notes.add('Hồ sơ lương đổi giữa kỳ nên mỗi khoảng ngày tính theo hồ sơ áp dụng lúc đó rồi cộng lại.');
  }
  for (final sg in noProfile ? const <Map<String, dynamic>>[] : segs) {
    final c = (sg['calc'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    if (c.isEmpty) continue;
    final prefix = multi ? 'Từ ${_day(sg['from'])} đến ${_day(sg['to'])}: ' : '';
    final profile = '${c['profileName'] ?? ''}'.trim();
    _explainSegment(steps, notes, sg, c, prefix: prefix, profile: profile);
  }

  // ── Công tác, phụ cấp, thưởng, KPI ──
  final travel = _d(row['travelSalary']);
  if (travel > 0) {
    steps.add(_step('thu_nhap', 'Lương đi công tác', '${qty(_d(row['travelHours']))} giờ công tác theo hồ sơ lương', travel));
  }
  final items = [
    for (final a in (calc['allowanceItems'] as List? ?? const [])) (a as Map).cast<String, dynamic>(),
  ];
  List<Map<String, dynamic>> itemsOf(int type) => items.where((a) => _i(a['type']) == type && _d(a['amount']) > 0).toList();
  final allowance = _d(row['totalAllowance']);
  if (allowance > 0) {
    final parts = <String>[];
    final fixed = _d(row['allowanceFixed']);
    if (fixed > 0) {
      final named = itemsOf(0);
      parts.add(named.isEmpty
          ? '${money(fixed)} cố định mỗi tháng'
          : named.map((a) => '${a['name']} ${money(_d(a['amount']))}').join(' + '));
    }
    final daily = _d(row['allowanceDailyEarned']);
    if (daily > 0) {
      final named = itemsOf(1);
      final label = named.isEmpty ? '' : '${named.map((a) => a['name']).join(', ')} ';
      parts.add('$label${money(_d(row['allowanceDaily']))}/ngày × ${qty(_d(row['allowanceDays']))} ngày đủ điều kiện');
    }
    final hourlyRate = _d(calc['hourlyAllowanceRate']);
    if (hourlyRate > 0) parts.add('${money(hourlyRate)}/giờ × ${qty(_d(row['totalHours']))} giờ');
    final shift = _d(row['allowanceShift']);
    if (shift > 0) parts.add('${money(shift)} phụ cấp theo ca (${_i(row['allowanceShiftCount'])} ca)');
    final lvl = _d(calc['shiftLevelAllowance']);
    if (lvl > 0) parts.add('${money(lvl)} phụ cấp trong bậc lương ca');
    steps.add(_step('thu_nhap', 'Phụ cấp', parts.isEmpty ? 'Theo danh mục phụ cấp' : parts.join(' + '), allowance));
  }
  final perEvent = itemsOf(3);
  if (perEvent.isNotEmpty) {
    notes.add('Khoản «${perEvent.map((a) => a['name']).join('», «')}» tính theo lần nên không tự cộng vào lương — '
        'muốn trả thì lập phiếu thưởng (chọn trả vào lương) cho từng lần.');
  }
  final misses = (row['allowanceMisses'] as List? ?? const []).map((e) => '$e').toList();
  if (misses.isNotEmpty) {
    notes.add('Có ${misses.length} ngày / ca không được phụ cấp vì làm chưa đủ thời gian yêu cầu'
        '${misses.length <= 4 ? ': ${misses.join('; ')}' : ' (vd: ${misses.take(3).join('; ')}…)'}.');
  }
  final bonus = _d(row['bonus']);
  if (bonus > 0) steps.add(_step('thu_nhap', 'Thưởng', 'Phiếu thưởng đã duyệt, chọn trả vào lương', bonus));
  final kpi = _d(row['kpiSalary']);
  if (kpi > 0) steps.add(_step('thu_nhap', 'Lương KPI', 'Theo chỉ tiêu KPI đã duyệt của kỳ', kpi));
  final commission = _d(row['commission']);
  if (commission > 0) {
    steps.add(_step('thu_nhap', 'Hoa hồng', 'Doanh số ${money(_d(calc['salesAmount']))} theo cách tính hoa hồng của cửa hàng', commission));
  }
  final production = _d(row['productionAmount']);
  if (production > 0) steps.add(_step('thu_nhap', 'Lương sản phẩm', 'Tổng tiền sản phẩm / khoán đã ghi nhận trong kỳ', production));
  final leavePayout = _d(row['leavePayout']);
  if (leavePayout > 0) steps.add(_step('thu_nhap', 'Thanh toán phép', 'Tiền phép năm chưa nghỉ được trả vào lương', leavePayout));

  final total = _d(row['totalSalary']);
  steps.add(_step('tong', 'Tổng thu nhập', 'Cộng các khoản trên', total));

  // ── Khấu trừ ──
  final ins = _d(row['totalInsurance']);
  final socialType = '${calc['socialInsType'] ?? row['socialInsType'] ?? '0'}';
  if (_b(row['insuranceSkipped'])) {
    notes.add('Không trừ bảo hiểm tháng này: nhân viên không làm / không hưởng lương từ 14 ngày trở lên '
        '(${qty(_d(row['unpaidWorkDays']))} ngày), theo quy định BHXH.');
  } else if (ins > 0) {
    final parts = <String>['${qty(_d(calc['bhxhRate']))}% BHXH'];
    if (_d(row['bhytPart']) > 0) parts.add('${qty(_d(calc['bhytRate']))}% BHYT');
    if (_d(row['bhtnPart']) > 0) parts.add('${qty(_d(calc['bhtnRate']))}% BHTN');
    if (_d(row['unionFeePart']) > 0) parts.add('${qty(_d(calc['unionFeeRate']))}% đoàn phí');
    steps.add(_step('khau_tru', 'Bảo hiểm',
        'Mức lương đóng bảo hiểm ${money(_d(row['insuranceSalary']))} × (${parts.join(' + ')})', ins,
        note: _b(calc['hasHealthInsurance']) ? 'Nhân viên đã có BHYT nơi khác nên không trừ BHYT.' : null));
  } else if (!noProfile && socialType == '0') {
    notes.add('Hồ sơ lương đang để «không đóng bảo hiểm» nên không trừ BHXH / BHYT / BHTN.');
  }

  final pit = _d(row['pit']);
  final dependents = _i(calc['dependents']);
  final personal = _d(calc['personalDeduction']);
  final perDependent = _d(calc['dependentDeduction']);
  final deductions = '${money(personal)} giảm trừ bản thân'
      '${dependents > 0 ? ' − $dependents người phụ thuộc × ${money(perDependent)}' : ''}';
  final taxMethod = '${calc['taxMethod'] ?? ''}';
  final flatRate = taxMethod == 'flat10' ? 10 : (taxMethod == 'nonresident20' ? 20 : 0);
  // Phần tăng ca / làm đêm trả cao hơn giờ thường không chịu thuế; đoàn phí không được trừ khi tính thuế.
  final exempt = _d(calc['pitExemptOvertime']);
  final exemptText = exempt > 0 ? ' − ${money(exempt)} tăng ca, làm đêm được miễn thuế' : '';
  if (pit > 0) {
    final income = 'Thu nhập ${money(_d(calc['grossIncome']))}';
    final formula = flatRate > 0
        ? '$income$exemptText = ${money(_d(row['taxableIncome']))} × $flatRate%, không giảm trừ gia cảnh'
        : '$income − bảo hiểm ${money(ins - _d(row['unionFeePart']))}$exemptText − $deductions '
            '= ${money(_d(row['taxableIncome']))} chịu thuế, tính theo biểu thuế lũy tiến';
    steps.add(_step('khau_tru', 'Thuế thu nhập cá nhân', formula, pit));
  } else if (!noProfile && total > 0) {
    notes.add(flatRate > 0
        ? 'Không khấu trừ thuế TNCN: thu nhập kỳ này chưa tới mức phải khấu trừ $flatRate%.'
        : 'Không phải nộp thuế TNCN: thu nhập sau khi trừ bảo hiểm và $deductions chưa vượt mức chịu thuế.');
  }

  final penaltyTx = _d(row['penaltyTransactions']);
  final ticket = _d(row['latePenalty']);
  if (penaltyTx + ticket > 0) {
    steps.add(_step('khau_tru', 'Phạt',
        'Phiếu phạt đã duyệt và chọn trừ vào lương (phiếu chờ duyệt hoặc đã thu tiền mặt không trừ)', penaltyTx + ticket));
  }
  final lateCount = _i(row['lateCount']);
  final lateMinutes = _i(row['lateMinutes']);
  final earlyCount = _i(row['earlyCount']);
  if ((lateCount > 0 || earlyCount > 0) && ticket <= 0) {
    notes.add('Có ${lateCount > 0 ? 'đi trễ $lateCount lần ($lateMinutes phút)' : ''}'
        '${lateCount > 0 && earlyCount > 0 ? ', ' : ''}'
        '${earlyCount > 0 ? 'về sớm $earlyCount lần (${_i(row['earlyMinutes'])} phút)' : ''} nhưng chưa có phiếu phạt được duyệt nên '
        'không bị trừ tiền. Bảng mức phạt trong Thiết lập không tự trừ lương — phải lập và duyệt phiếu phạt.');
  }
  final advance = _d(row['advance']);
  if (advance > 0) steps.add(_step('khau_tru', 'Tạm ứng', 'Tiền đã ứng / trả góp ứng lương tính vào kỳ này', advance));

  final totalDeduction = _d(row['totalDeduction']);
  final net = _d(row['netSalary']);
  steps.add(_step('tong', 'Thực lĩnh', '${money(total)} thu nhập − ${money(totalDeduction)} khấu trừ', net));

  if (!noProfile && _d(row['workDays']) <= 0 && _d(row['totalHours']) <= 0 && _i(row['totalShifts']) <= 0) {
    notes.add('Kỳ này không ghi nhận ngày công nào (không có chấm công khớp ca) nên lương chính = 0 đ. '
        'Kiểm tra máy chấm công / chấm công bù nếu nhân viên có đi làm.');
  }
  final absent = _i(row['absentDays']);
  if (absent > 0) notes.add('Vắng $absent ngày làm việc không chấm công và không có đơn nghỉ.');
  final now = today ?? DateTime.now();
  final todayDay = DateTime(now.year, now.month, now.day);
  if (!DateTime(to.year, to.month, to.day).isBefore(todayDay)) {
    notes.add('Kỳ lương chưa kết thúc — đây là số tạm tính đến hôm nay, còn thay đổi khi chấm công tiếp.');
  }

  return {
    'employee': row['name'],
    'code': row['code'],
    'department': row['department'],
    'position': row['position'],
    'period': '${DateFormat('dd/MM/yyyy').format(from)} – ${DateFormat('dd/MM/yyyy').format(to)}',
    'salaryType': row['salaryType'],
    'profile': segs.isEmpty ? null : ((segs.last['calc'] as Map?)?['profileName']),
    'workDays': row['workDays'],
    'standardDays': row['standardDays'],
    'totalSalary': total.round(),
    'totalDeduction': totalDeduction.round(),
    'netSalary': net.round(),
    'steps': steps,
    'notes': notes,
  };
}

void _explainSegment(
  List<Map<String, dynamic>> steps,
  List<String> notes,
  Map<String, dynamic> sg,
  Map<String, dynamic> c, {
  required String prefix,
  required String profile,
}) {
  final rateType = _i(sg['rateType']);
  final base = _d(sg['baseSalary']);
  final work = _d(sg['workSalaryOnly']);
  final std = _d(sg['standardWorkDays']);
  final billable = _d(sg['billableWorkDays']);
  final credit = _d(sg['paidDaysCredit']);
  final holidayCredit = _d(c['holidayCredit']);
  final leaveCredit = _d(c['leaveCredit']);
  final stdHours = _d(c['standardDayHours']);
  final source = profile.isEmpty ? '' : 'Hồ sơ «$profile»';
  String creditText() {
    final p = <String>[];
    if (holidayCredit > 0) p.add('${qty(holidayCredit)} ngày lễ');
    if (leaveCredit > 0) p.add('${qty(leaveCredit)} ngày nghỉ có lương');
    return p.join(' + ');
  }

  switch (rateType) {
    case 1: // Tháng
      final fixed = c['standardMode'] == 'fixed';
      final stdText = fixed
          ? 'công chuẩn cố định ${qty(std)} ngày'
          : 'công chuẩn ${qty(std)} ngày (số ngày trong tháng trừ ngày nghỉ hằng tuần)';
      steps.add(_step('thu_nhap', '${prefix}Lương chính (lương tháng)',
          '${money(base)} ÷ ${qty(std)} công chuẩn × ${qty(billable)} công tính lương', work,
          note: [source, stdText].where((x) => x.isNotEmpty).join(', ')));
      final raw = _d(c['rawWorkDays']);
      if (credit > 0) {
        notes.add('${prefix}Công tính lương gồm ${qty(raw - credit)} công đi làm + ${creditText()} được trả như ngày công.');
      }
      if (fixed && raw < std && billable >= std) {
        notes.add('${prefix}Đi ${qty(raw)} công, ít hơn công chuẩn ${qty(std)}, nhưng hồ sơ để «không trừ khi thiếu công» nên vẫn trả đủ.');
      } else if (fixed && raw > std && billable <= std) {
        notes.add('${prefix}Đi ${qty(raw)} công, nhiều hơn công chuẩn ${qty(std)}, nhưng hồ sơ để «không cộng công dư» nên chỉ trả ${qty(std)} công.');
      }
      final completion = _d(sg['completionSalaryEarned']);
      if (completion > 0) {
        steps.add(_step('thu_nhap', '${prefix}Lương hoàn thành',
            '${money(_d(sg['completionSalary']))} ÷ ${qty(std)} công chuẩn × ${qty(billable)} công', completion));
      }
      break;
    case 0: // Giờ
      final hours = _d(sg['hourlyPaidHours']);
      steps.add(_step('thu_nhap', '${prefix}Lương chính (lương giờ)',
          '${qty(hours)} giờ làm × ${money(base)}/giờ'
              '${credit > 0 ? ' + ${creditText()} × ${qty(stdHours)} giờ × ${money(base)}' : ''}',
          work,
          note: source));
      break;
    case 2: // Ngày
      final days = _d(sg['workDays']);
      steps.add(_step('thu_nhap', '${prefix}Lương chính (lương ngày)',
          '${money(base)}/ngày × ${qty(days)} công${credit > 0 ? ' + ${creditText()}' : ''}', work,
          note: source));
      break;
    case 3: // Ca
      final shifts = _i(sg['totalShifts']);
      final overnight = _i(sg['overnightShifts']);
      final coef = _d(c['shiftNightCoefficient']);
      if (_i(c['shiftSalaryType']) == 0) {
        final rate = _d(c['fixedShiftRate']);
        var f = '${money(rate)}/ca × $shifts ca';
        if (coef > 1 && overnight > 0) f += ' (trong đó $overnight ca qua đêm nhân hệ số ${qty(coef)})';
        if (credit > 0) f += ' + ${creditText()} × ${money(rate)}';
        steps.add(_step('thu_nhap', '${prefix}Lương chính (lương theo ca, cố định)', f, work, note: source));
      } else {
        steps.add(_step('thu_nhap', '${prefix}Lương chính (lương theo bậc ca)',
            '$shifts ca, mỗi ca tính theo bậc lương đã cài cho ca đó'
                '${credit > 0 ? ' + ${creditText()}' : ''}',
            work,
            note: [source, 'Đơn giá từng ca xem ở Thiết lập lương → Bậc lương ca'].where((x) => x.isNotEmpty).join('. ')));
      }
      break;
  }

  // ── Tăng ca ──
  final ot = _d(sg['otSalary']);
  final hW = _d(sg['otHoursWeekday']), hR = _d(sg['otHoursWeekend']), hH = _d(sg['otHoursHoliday']);
  if (ot > 0 || hW + hR + hH > 0) {
    final parts = <String>[];
    final hourlyType = _i(c['hourlyOtType']);
    final dayType = _i(c['holidayOtType']);
    if (hourlyType == 0) {
      final fixedRate = money(_d(c['hourlyOtFixedRate']));
      final h = hW + (dayType != 0 ? hR + hH : 0);
      if (h > 0) parts.add('${qty(h)} giờ × $fixedRate/giờ (đơn giá tăng ca cố định)');
    } else {
      final r = money(_d(c['otHourlyRate']));
      if (hW > 0) parts.add('${qty(hW)} giờ ngày thường × $r × ${qty(_d(c['otRateWeekday']))}');
      if (dayType != 0 && hR > 0) parts.add('${qty(hR)} giờ ngày nghỉ × $r × ${qty(_d(c['otRateWeekend']))}');
      if (dayType != 0 && hH > 0) parts.add('${qty(hH)} giờ ngày lễ × $r × ${qty(_d(c['otRateHoliday']))}');
    }
    if (dayType == 0 && _i(c['holidayOtDays']) > 0) {
      parts.add('${_i(c['holidayOtDays'])} ngày làm ngày nghỉ/lễ × ${money(_d(c['holidayOtDailyRate']))}/ngày');
    }
    final notesOt = <String>[];
    if (hourlyType == 1) {
      notesOt.add(_b(c['otRateFromProfile'])
          ? 'Hệ số lấy theo hồ sơ lương'
          : 'Hệ số lấy theo Thiết lập lương chung của cửa hàng');
    }
    if ((rateType == 0 || rateType == 3) && hourlyType == 1) {
      notesOt.add('lương ${rateType == 0 ? 'giờ' : 'ca'} đã trả 100% cho giờ này trong lương chính nên tiền tăng ca chỉ cộng phần chênh của hệ số');
    }
    steps.add(_step('thu_nhap', '${prefix}Tăng ca', parts.isEmpty ? 'Theo giờ tăng ca được duyệt' : parts.join(' + '), ot,
        note: notesOt.join('; ')));
  }

  // ── Phụ cấp làm đêm ──
  final night = _d(sg['nightPremium']);
  if (night > 0) {
    final basis = c['nightBasis'] == 'hours' ? 'giờ làm trong khung 22:00–06:00' : 'giờ làm của ca qua đêm';
    steps.add(_step('thu_nhap', '${prefix}Phụ cấp làm đêm',
        '${qty(_d(sg['nightHours']))} $basis × ${money(_d(c['nightRate']))}/giờ × ${qty(_d(c['nightPercent']))}%', night));
  }
}

// ═════════════════════════ Tổng quan thiết lập lương ═════════════════════════

const _rateLabels = {0: 'Lương theo giờ', 1: 'Lương tháng', 2: 'Lương theo ngày', 3: 'Lương theo ca'};

String _profileSummary(Map<String, dynamic> b) {
  final rt = PayrollEngine.parseRateType(b['rateType'] ?? b['RateType']);
  final rate = _d(b['rate']);
  final parts = <String>[];
  switch (rt) {
    case 0:
      parts.add('${money(rate)}/giờ, trả theo giờ làm thực tế');
      break;
    case 1:
      final mode = '${b['standardWorkMode'] ?? ''}'.toLowerCase();
      if (mode.isEmpty || mode == 'auto' || mode == '0') {
        parts.add('${money(rate)}/tháng chia cho công chuẩn (số ngày trong tháng trừ ngày nghỉ hằng tuần), nhân với số công đi làm');
      } else {
        final n = _i(b['fixedStandardWorkDays']) > 0 ? _i(b['fixedStandardWorkDays']) : int.tryParse(mode.replaceAll(RegExp(r'[^0-9]'), '')) ?? 26;
        final deduct = b['deductIfBelowFixedStandard'] != false;
        final add = b['addIfAboveFixedStandard'] == true;
        parts.add('${money(rate)}/tháng chia cho $n công chuẩn, nhân với số công đi làm'
            '${deduct ? '' : ' (thiếu công vẫn trả đủ)'}${add ? ' (dư công được cộng)' : ' (dư công không cộng)'}');
      }
      final completion = _d(b['completionSalary']);
      if (completion > 0) parts.add('thêm lương hoàn thành ${money(completion)}/tháng theo công');
      break;
    case 2:
      parts.add('${money(rate)}/ngày công');
      break;
    case 3:
      parts.add(_i(b['shiftSalaryType']) == 0
          ? '${money(_d(b['fixedShiftRate']))}/ca, nhân số ca làm'
          : 'mỗi ca một mức theo bậc lương ca');
      break;
  }
  final ot = <String>[];
  for (final (k, l) in [('otRateWeekday', 'ngày thường'), ('otRateWeekend', 'ngày nghỉ'), ('otRateHoliday', 'ngày lễ')]) {
    final v = _d(b[k] ?? b[k.replaceFirst('ot', 'OT')]);
    if (v > 0) ot.add('$l ×${qty(v)}');
  }
  if (_i(b['hourlyOvertimeType'] ?? 1) == 0) {
    parts.add('tăng ca ${money(_d(b['hourlyOvertimeFixedRate']))}/giờ cố định');
  } else if (ot.isNotEmpty) {
    parts.add('tăng ca ${ot.join(', ')}');
  } else {
    parts.add('tăng ca theo hệ số chung của cửa hàng');
  }
  final ins = '${b['socialInsuranceType'] ?? 0}';
  parts.add(ins == '0' || ins.toLowerCase() == 'none' ? 'không đóng bảo hiểm' : 'có đóng bảo hiểm');
  return parts.join('; ');
}

String _employeeName(Employee e) => e.fullName.trim().isEmpty ? e.employeeCode : e.fullName.trim();

List<String> _idsOf(Object? raw) {
  if (raw == null) return const [];
  if (raw is List) return raw.map((e) => '$e'.toLowerCase()).toList();
  final s = '$raw'.trim();
  if (s.isEmpty || s == 'null') return const [];
  return s.replaceAll(RegExp(r'[\[\]"\s]'), '').split(',').where((x) => x.isNotEmpty).map((x) => x.toLowerCase()).toList();
}

/// Tổng quan: mỗi hồ sơ lương tính thế nào và đang áp cho ai; phụ cấp, bậc lương ca, thiết lập chung, cảnh báo.
Map<String, dynamic> salarySetupOverview(PayrollEngine e) {
  final byProfile = <String, Map<String, dynamic>>{};
  final noProfile = <String>[];
  final nameById = {for (final emp in e.employees) emp.id.toLowerCase(): _employeeName(emp)};
  for (final emp in e.employees) {
    final entry = e.employeeSalaryProfiles.where((x) => x['employeeId'] == emp.id).firstOrNull;
    final raw = entry?['profile'];
    final benefit = raw is Map ? (raw['benefit'] ?? raw['Benefit']) : null;
    if (benefit is! Map) {
      noProfile.add(_employeeName(emp));
      continue;
    }
    final b = benefit.cast<String, dynamic>();
    final id = '${b['id'] ?? b['name']}';
    byProfile.putIfAbsent(id, () => {
          'name': '${b['name'] ?? ''}',
          'type': _rateLabels[PayrollEngine.parseRateType(b['rateType'] ?? b['RateType'])],
          'howPaid': _profileSummary(b),
          'employees': <String>[],
        });
    (byProfile[id]!['employees'] as List<String>).add(_employeeName(emp));
  }
  for (final p in byProfile.values) {
    final list = p['employees'] as List<String>;
    p['employeeCount'] = list.length;
    if (list.length > 30) p['employees'] = [...list.take(30), '… và ${list.length - 30} người khác'];
  }

  String targets(Object? ids) {
    final list = _idsOf(ids);
    if (ids == null) return 'tất cả nhân viên';
    if (list.isEmpty) return 'chưa gán ai';
    final names = list.map((x) => nameById[x]).whereType<String>().toList();
    if (names.isEmpty) return '${list.length} nhân viên (không thuộc phạm vi đang xem)';
    return names.length > 15 ? '${names.take(15).join(', ')} và ${names.length - 15} người khác' : names.join(', ');
  }

  final shiftName = {for (final s in e.shifts) '${s['id']}'.toLowerCase(): '${s['name'] ?? ''}'};
  const allowanceTypes = {0: 'cố định mỗi tháng', 1: 'theo ngày công', 2: 'theo giờ làm', 3: 'theo lần', 4: 'theo ca'};
  final allowances = [
    for (final a in e.allowanceSettings)
      if (a['isActive'] != false)
        {
          'name': a['name'],
          'amount': money(_d(a['amount'])),
          'kind': allowanceTypes[AllowanceCalculator.parseType(a['type'])],
          'appliesTo': targets(a['employeeIds']),
          if (AllowanceCalculator.shiftIdsOf(a).isNotEmpty)
            'shifts': AllowanceCalculator.shiftIdsOf(a).map((x) => shiftName[x.toLowerCase()] ?? x).join(', '),
          if (_d(a['minWorkPercent']) > 0) 'condition': 'làm tối thiểu ${qty(_d(a['minWorkPercent']))}% thời gian ca',
          if (_d(a['minWorkHours']) > 0) 'condition': 'làm tối thiểu ${qty(_d(a['minWorkHours']))} giờ',
        },
  ];
  final shiftLevels = [
    for (final l in e.shiftSalaryLevels)
      if (l['isActive'] != false)
        {
          'shift': shiftName['${l['shiftTemplateId']}'.toLowerCase()] ?? '',
          'level': l['levelName'],
          'pay': switch ('${l['rateType']}'.toLowerCase()) {
            'hourly' => '${money(_d(l['hourlyRate']))}/giờ',
            'multiplier' => 'hệ số ×${qty(_d(l['multiplier']))} đơn giá ca',
            _ => '${money(_d(l['fixedRate']))}/ca',
          },
          if (_d(l['shiftAllowance']) > 0) 'allowance': money(_d(l['shiftAllowance'])),
          'appliesTo': targets(l['employeeIds']),
        },
  ];

  final s = e.salarySettings;
  final pol = e.policy;
  final storeRules = <String>[
    'Chính sách: ${pol.isLaw ? 'theo luật lao động (hệ số tăng ca không thấp hơn 1,5 / 2 / 3)' : 'tùy chỉnh của cửa hàng'}',
    'Giờ chuẩn ${qty(_d(s['standardWorkHours'] ?? 8))} giờ/ngày, ${qty(_d(s['standardWorkDays'] ?? 26))} ngày công/tháng',
    'Hệ số tăng ca chung: ngày thường ×${qty(_d(s['overtimeRate'] ?? 1.5))}, ngày nghỉ ×${qty(_d(s['weekendRate'] ?? 2))}, ngày lễ ×${qty(_d(s['holidayRate'] ?? 3))} (hồ sơ lương có hệ số riêng thì dùng hệ số riêng)',
    if (pol.nightPremiumEnabled)
      'Phụ cấp làm đêm ${qty(pol.nightPremiumPercent)}% ${pol.nightBasis == NightBasis.nightHours ? 'cho giờ làm 22:00–06:00' : 'cho cả ca qua đêm'}',
    if (pol.bhxh14DayRule) 'Không trừ bảo hiểm tháng nhân viên nghỉ không lương từ 14 ngày trở lên',
    'Đi trễ / về sớm chỉ bị trừ tiền khi có phiếu phạt được duyệt (bảng mức phạt không tự trừ lương)',
    'Giới hạn đi trễ của ca không loại ca khỏi công: trễ quá giới hạn vẫn được tính công và ghi đủ số phút trễ',
  ];

  final warnings = <String>[
    if (noProfile.isNotEmpty)
      '${noProfile.length} nhân viên chưa có hồ sơ lương nên lương = 0 đ: '
          '${noProfile.take(15).join(', ')}${noProfile.length > 15 ? '…' : ''}',
    ...e.configWarnings(),
  ];

  return {
    'profiles': byProfile.values.toList(),
    'employeesWithoutProfile': noProfile,
    'allowances': allowances,
    'shiftSalaryLevels': shiftLevels,
    'storeRules': storeRules,
    'warnings': warnings,
  };
}

const _vnFrom = 'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
const _vnTo = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';

/// Chữ thường, bỏ dấu tiếng Việt, gộp khoảng trắng — so tên nhân viên.
String foldVn(String s) {
  final b = StringBuffer();
  for (final ch in s.toLowerCase().trim().split('')) {
    final i = _vnFrom.indexOf(ch);
    b.write(i >= 0 ? _vnTo[i] : ch);
  }
  return b.toString().replaceAll(RegExp(r'\s+'), ' ');
}

// ═════════════════════════ Rà thiết lập lương ═════════════════════════

/// Một điều cần sửa / cần biết về thiết lập lương. [level] = loi (ra sai tiền) | canh_bao | luu_y.
Map<String, dynamic> _issue(String level, String title, String detail, {List<String>? employees, String? fix}) => {
      'level': level,
      'title': title,
      'detail': detail,
      if (employees != null && employees.isNotEmpty)
        'employees': employees.length > 15 ? [...employees.take(15), '… và ${employees.length - 15} người khác'] : employees,
      if (fix != null) 'fix': fix,
    };

/// Rà thiết lập lương của kỳ đang xem: những chỗ khách hay hiểu sai / làm ra sai tiền. [rows] = dòng bảng lương
/// đã tính với `explainMode = true` cho mọi nhân viên người hỏi được xem.
List<Map<String, dynamic>> salarySetupCheck(PayrollEngine e, List<Map<String, dynamic>> rows) {
  final out = <Map<String, dynamic>>[];
  String nameOf(Map<String, dynamic> r) => '${r['name'] ?? r['code'] ?? ''}';

  // 1. Chưa có hồ sơ lương.
  final noProfile = rows.where((r) => _b(r['noSalaryProfile'])).map(nameOf).toList();
  if (noProfile.isNotEmpty) {
    out.add(_issue('loi', '${noProfile.length} nhân viên chưa có hồ sơ lương',
        'Người chưa gán hồ sơ lương thì bảng lương ra 0 đ lương chính (chỉ còn phụ cấp áp chung).',
        employees: noProfile, fix: 'Thiết lập lương → Hồ sơ lương → gán hồ sơ cho từng nhân viên.'));
  }

  // 4. Ca qua đêm chưa đặt loại «Qua đêm».
  for (final w in e.configWarnings()) {
    out.add(_issue('loi', 'Ca qua đêm chưa đặt đúng loại', w, fix: 'Thiết lập ca làm việc → sửa ca → loại «Qua đêm».'));
  }

  // Hồ sơ đang dùng (gắn với nhân viên trong kỳ).
  final profiles = <String, Map<String, dynamic>>{};
  final profileUsers = <String, List<String>>{};
  final empName = {for (final emp in e.employees) emp.id.toLowerCase(): _employeeName(emp)};
  for (final entry in e.employeeSalaryProfiles) {
    final raw = entry['profile'];
    final benefit = raw is Map ? (raw['benefit'] ?? raw['Benefit']) : null;
    if (benefit is! Map) continue;
    final b = benefit.cast<String, dynamic>();
    final id = '${b['id'] ?? b['name']}';
    profiles[id] = b;
    (profileUsers[id] ??= []).add(empName['${entry['employeeId']}'.toLowerCase()] ?? '');
  }

  // 5. Hệ số tăng ca thấp hơn luật khi đang chọn chính sách «theo luật».
  if (e.policy.isLaw) {
    for (final b in profiles.values) {
      if (_i(b['hourlyOvertimeType'] ?? 1) == 0) continue; // tăng ca tiền cố định / giờ
      final low = <String>[];
      for (final (k, label, min) in [('otRateWeekday', 'ngày thường', 1.5), ('otRateWeekend', 'ngày nghỉ', 2.0), ('otRateHoliday', 'ngày lễ', 3.0)]) {
        final v = _d(b[k] ?? b[k.replaceFirst('ot', 'OT')]);
        if (v > 0 && v < min) low.add('$label ×${qty(v)} (luật tối thiểu ×${qty(min)})');
      }
      if (low.isNotEmpty) {
        out.add(_issue('canh_bao', 'Hồ sơ «${b['name']}» có hệ số tăng ca thấp hơn luật',
            'Cửa hàng chọn chính sách theo luật lao động nhưng hồ sơ đặt ${low.join(', ')}.',
            employees: profileUsers['${b['id'] ?? b['name']}'],
            fix: 'Sửa hệ số tăng ca trong hồ sơ, hoặc đổi chính sách sang «tùy chỉnh» nếu cửa hàng thỏa thuận khác.'));
      }
    }
  }

  // 6. Lương tháng, công chuẩn «Tự động»: đơn giá ngày đổi theo tháng.
  for (final entry in profiles.entries) {
    final b = entry.value;
    if (PayrollEngine.parseRateType(b['rateType'] ?? b['RateType']) != 1) continue;
    final mode = '${b['standardWorkMode'] ?? ''}'.toLowerCase();
    if (!(mode.isEmpty || mode == 'auto' || mode == '0')) continue;
    final users = profileUsers[entry.key] ?? const <String>[];
    final row = rows.where((r) => users.contains(nameOf(r)) && _d(r['standardDays']) > 0).firstOrNull;
    final std = row == null ? 0.0 : _d(row['standardDays']);
    final rate = _d(b['rate']);
    out.add(_issue('luu_y', 'Hồ sơ «${b['name']}»: công chuẩn tự động theo tháng',
        'Công chuẩn = số ngày trong tháng trừ ngày nghỉ hằng tuần, nên tháng 31 ngày và tháng 30 ngày có đơn giá ngày khác nhau'
            '${std > 0 ? '. Kỳ này: ${money(rate)} ÷ ${qty(std)} công = ${money(rate / std)}/ngày công' : ''}.',
        fix: 'Muốn đơn giá ngày cố định thì chọn công chuẩn cố định (vd 26 ngày) trong hồ sơ.'));
  }

  // 7. Phụ cấp có điều kiện: ai bị mất phụ cấp kỳ này.
  final missed = <String>[];
  for (final r in rows) {
    final m = (r['allowanceMisses'] as List? ?? const []).length;
    if (m > 0) missed.add('${nameOf(r)} ($m ngày/ca)');
  }
  if (missed.isNotEmpty) {
    out.add(_issue('luu_y', '${missed.length} nhân viên không được một phần phụ cấp',
        'Phụ cấp có điều kiện làm đủ % thời gian ca / số giờ tối thiểu — ngày, ca làm chưa đủ thì không được phụ cấp đó.',
        employees: missed));
  }

  // 8. Lương đóng bảo hiểm thấp hơn lương tối thiểu vùng; đi làm đủ 14 ngày mà không đóng bảo hiểm.
  final region = _i(e.insuranceSettings['defaultRegion']).clamp(1, 4);
  const regionDefaults = {1: 4960000.0, 2: 4410000.0, 3: 3860000.0, 4: 3450000.0};
  final regionMin = _d(e.insuranceSettings['minSalaryRegion$region']) > 0
      ? _d(e.insuranceSettings['minSalaryRegion$region'])
      : regionDefaults[region]!;
  final lowIns = <String>[];
  final noIns = <String>[];
  for (final r in rows) {
    if (_b(r['noSalaryProfile'])) continue;
    final insSalary = _d(r['insuranceSalary']);
    final calc = (r['calc'] as Map?) ?? const {};
    final type = '${calc['socialInsType'] ?? r['socialInsType'] ?? '0'}';
    if (insSalary > 0 && insSalary < regionMin) lowIns.add('${nameOf(r)} (${money(insSalary)})');
    if ((type == '0' || type.toLowerCase() == 'none') && _d(r['workDays']) >= 14) noIns.add(nameOf(r));
  }
  if (lowIns.isNotEmpty) {
    out.add(_issue('canh_bao', 'Lương đóng bảo hiểm thấp hơn lương tối thiểu vùng $region (${money(regionMin)})',
        'Mức đóng BHXH không được thấp hơn lương tối thiểu vùng.', employees: lowIns,
        fix: 'Sửa «Lương đóng bảo hiểm» trong hồ sơ lương hoặc chọn đóng theo lương tối thiểu vùng.'));
  }
  if (noIns.isNotEmpty) {
    out.add(_issue('luu_y', '${noIns.length} nhân viên đi làm từ 14 ngày nhưng hồ sơ không đóng bảo hiểm',
        'Người làm theo hợp đồng từ 1 tháng trở lên thuộc diện đóng BHXH bắt buộc. Bỏ qua nếu là thời vụ / thử việc.',
        employees: noIns));
  }

  // 9. Đổi hồ sơ lương giữa kỳ.
  final changed = <String>[];
  for (final r in rows) {
    final segs = (r['salarySegments'] as List? ?? const []);
    if (segs.length > 1) {
      final names = [for (final s in segs) '${((s as Map)['calc'] as Map?)?['profileName'] ?? ''}'];
      changed.add('${nameOf(r)}: ${names.join(' → ')}');
    }
  }
  if (changed.isNotEmpty) {
    out.add(_issue('luu_y', '${changed.length} nhân viên đổi hồ sơ lương giữa kỳ',
        'Bảng lương tách thành từng đoạn ngày, đoạn nào tính theo hồ sơ đó.', employees: changed));
  }

  // 2 + 3. Đi trễ / về sớm: bảng phạt không tự trừ, trễ quá giới hạn vẫn tính công.
  final late = rows.where((r) => _i(r['lateMinutes']) + _i(r['earlyMinutes']) > 0 && _d(r['latePenalty']) <= 0).toList();
  if (late.isNotEmpty) {
    out.add(_issue('luu_y', '${late.length} nhân viên đi trễ / về sớm nhưng chưa bị trừ tiền',
        'Bảng mức phạt không tự trừ lương — chỉ phiếu phạt ĐÃ DUYỆT có chọn trừ vào lương mới bị trừ. '
            'Trễ quá «giới hạn trễ» của ca vẫn được tính công và ghi đủ số phút trễ.',
        employees: [for (final r in late) '${nameOf(r)} (trễ ${_i(r['lateMinutes'])}′, sớm ${_i(r['earlyMinutes'])}′)'],
        fix: 'Muốn trừ: nhờ trợ lý «phạt đi trễ ngày …» hoặc lập phiếu phạt rồi duyệt.'));
  }

  // Không có ngày công nào.
  final zero = rows
      .where((r) => !_b(r['noSalaryProfile']) && _d(r['workDays']) <= 0 && _d(r['totalHours']) <= 0 && _i(r['totalShifts']) <= 0)
      .map(nameOf)
      .toList();
  if (zero.isNotEmpty) {
    out.add(_issue('canh_bao', '${zero.length} nhân viên không có ngày công nào trong kỳ',
        'Không có chấm công khớp ca nên lương chính = 0 đ.', employees: zero,
        fix: 'Kiểm tra máy chấm công, lịch làm việc, hoặc chấm công bù.'));
  }
  return out;
}
