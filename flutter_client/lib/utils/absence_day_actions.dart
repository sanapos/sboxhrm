import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../screens/shift_hub/shift_hub_sheets.dart';
import '../services/api_service.dart';
import '../widgets/leave_request_form.dart';
import '../widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
  /// Menu khi bấm ô **Vắng** (không phép): thêm công, tạo đơn nghỉ hoặc phạt nghỉ không phép.
class AbsenceDayActions {
  AbsenceDayActions._();

  static String? _resolveHrEmployeeId(
    List<dynamic> employees, {
    String? employeeCode,
    String? applicationUserId,
    String? displayEmployeeId,
  }) {
    for (final raw in employees) {
      if (raw is! Map) continue;
      final e = Map<String, dynamic>.from(raw);
      final code = e['employeeCode']?.toString() ?? '';
      final appId = e['applicationUserId']?.toString() ?? '';
      final id = e['id']?.toString() ?? '';
      if (employeeCode != null &&
          employeeCode.isNotEmpty &&
          (code == employeeCode || id == employeeCode)) {
        return id;
      }
      if (displayEmployeeId != null &&
          displayEmployeeId.isNotEmpty &&
          (code == displayEmployeeId || id == displayEmployeeId)) {
        return id;
      }
      if (applicationUserId != null &&
          applicationUserId.isNotEmpty &&
          appId == applicationUserId) {
        return id;
      }
    }
    return null;
  }

  static Future<void> showForAbsentDay({
    required BuildContext context,
    required ApiService api,
    required String employeeName,
    required String employeeCode,
    required String displayEmployeeId,
    required String? applicationUserId,
    required String? hrEmployeeId,
    required DateTime date,
    List<dynamic>? employees,
    VoidCallback? onCompleted,
    /// Mở dialog thêm chấm công thủ công (tổng hợp / theo ca).
    VoidCallback? onAddWork,
  }) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                trName(employeeName),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                tr('Mã: $employeeCode · ${DateFormat('dd/MM/yyyy').format(date)}'),
                style: TextStyle(fontSize: 13, color: SboxColors.slate600),
              ),
              const SizedBox(height: 8),
              Text(tr('Ngày vắng (chưa có phép duyệt). Chọn xử lý:'),
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              if (onAddWork != null)
                ListTile(
                  leading:
                      const Icon(Icons.add_circle, color: SboxColors.brand600),
                  title: Text(tr('Thêm công')),
                  subtitle: Text(tr('Bổ sung giờ vào/ra thủ công')),
                  onTap: () => Navigator.pop(ctx, 'addWork'),
                ),
              ListTile(
                leading: const Icon(Icons.beach_access, color: (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0891B2))),
                title: Text(tr('Tạo phiếu nghỉ phép')),
                subtitle: Text(tr('Bổ sung đơn nghỉ cho ngày này')),
                onTap: () => Navigator.pop(ctx, 'leave'),
              ),
              ListTile(
                leading: const Icon(Icons.gavel, color: SboxColors.danger),
                title: Text(tr('Nghỉ không phép')),
                subtitle: Text(tr('Tạo phiếu phạt nghỉ không phép')),
                onTap: () => Navigator.pop(ctx, 'unauthorized'),
              ),
            ],
          ),
        ),
      ),
    );

    if (!context.mounted || choice == null) return;

    if (choice == 'addWork') {
      onAddWork?.call();
      return;
    }

    List<dynamic> empList = employees ?? [];
    if (empList.isEmpty) {
      try {
        final raw = await api.getEmployeesForSelect(pageSize: 500);
        empList = raw;
      } catch (_) {}
    }

    final hrId = hrEmployeeId ??
        _resolveHrEmployeeId(
          empList,
          employeeCode: employeeCode,
          applicationUserId: applicationUserId,
          displayEmployeeId: displayEmployeeId,
        );

    if (choice == 'leave') {
      await _createLeave(
        context,
        api: api,
        employees: empList,
        hrEmployeeId: hrId,
        employeeName: employeeName,
        employeeCode: employeeCode,
        date: date,
        onCompleted: onCompleted,
      );
    } else if (choice == 'unauthorized') {
      await _createUnauthorizedPenalty(
        context,
        api: api,
        hrEmployeeId: hrId,
        employeeName: employeeName,
        date: date,
        onCompleted: onCompleted,
      );
    }
  }

  static Future<void> _createLeave(
    BuildContext context, {
    required ApiService api,
    required List<dynamic> employees,
    required String? hrEmployeeId,
    required String employeeName,
    required String employeeCode,
    required DateTime date,
    VoidCallback? onCompleted,
  }) async {
    if (hrEmployeeId == null || hrEmployeeId.isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Không tạo được đơn nghỉ',
        message: 'Chưa thấy hồ sơ của nhân viên này. Tải lại dữ liệu rồi thử lại.',
      );
      return;
    }

    // Form chung của Ca làm việc (tạo hộ, duyệt luôn, vẫn tính công, người thay ca) — lấy ca mẫu,
    // ca đã xếp ngày đó và danh sách người thay từ bảng xếp ca. Không có quyền Ca làm việc → form cũ.
    final board = await api.getShiftHubBoard(from: date, to: date);
    if (!context.mounted) return;
    if (board['isSuccess'] == true && board['data'] is Map) {
      final d = Map<String, dynamic>.from(board['data'] as Map);
      final templates = [
        for (final t in (d['templates'] as List? ?? const []))
          if (t is Map && t['active'] != false) Map<String, dynamic>.from(t),
      ];
      final emps = [
        for (final x in (d['employees'] as List? ?? const []))
          if (x is Map) Map<String, dynamic>.from(x),
      ];
      final me = emps.where((x) => x['id']?.toString().toLowerCase() == hrEmployeeId.toLowerCase()).firstOrNull;
      final cell = (me?['cells'] as Map?)?[DateFormat('yyyy-MM-dd').format(date)];
      if (templates.isNotEmpty) {
        final ok = await showLeaveRequestSheet(
          context,
          date: date,
          templates: templates,
          scheduledShiftId: cell is Map && cell['isDayOff'] != true ? cell['shiftId']?.toString() : null,
          employeeId: hrEmployeeId,
          managerMode: true,
          employeeName: employeeName,
          candidates: [
            for (final x in emps) {'id': x['id'].toString(), 'name': x['name'] ?? '', 'department': x['department'] ?? ''},
          ],
        );
        if (ok) onCompleted?.call();
        return;
      }
    }

    final auth = context.read<AuthProvider>();
    final perm = context.read<PermissionProvider>();
    final role = auth.user?.role ?? '';
    final isManager = role == 'Admin' ||
        role == 'Manager' ||
        role == 'SuperAdmin' ||
        role == 'Agent' ||
        role == 'Director' ||
        role == 'DepartmentHead' ||
        perm.canApprove('Leave') ||
        perm.canCreate('Leave');

    List<dynamic> shifts = [];
    try {
      shifts = await api.getShifts();
    } catch (_) {}

    final dayStr = DateFormat('yyyy-MM-dd').format(date);
    final ok = await LeaveRequestFormDialog.show(
      context,
      shifts: shifts,
      employees: employees,
      apiService: api,
      currentUserId: auth.user?.id,
      isManager: isManager,
      aiPrefill: {
        'date': dayStr,
        'endDate': dayStr,
        'startDate': dayStr,
        'employeeId': hrEmployeeId,
        'employeeCode': employeeCode,
        'reason':
            'Bổ sung phép — vắng ngày ${DateFormat('dd/MM/yyyy').format(date)} ($employeeName)',
      },
    );

    if (ok == true) {
      onCompleted?.call();
    }
  }

  static Future<void> _createUnauthorizedPenalty(
    BuildContext context, {
    required ApiService api,
    required String? hrEmployeeId,
    required String employeeName,
    required DateTime date,
    VoidCallback? onCompleted,
  }) async {
    if (hrEmployeeId == null || hrEmployeeId.isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Không tạo được phiếu phạt',
        message: 'Chưa thấy hồ sơ của nhân viên này. Tải lại dữ liệu rồi thử lại.',
      );
      return;
    }

    double defaultAmount = 200000;
    try {
      final settings = await api.getPenaltySettings();
      if (settings['isSuccess'] == true && settings['data'] is Map) {
        final data = settings['data'] as Map;
        final v = data['unauthorizedLeaveDeduction'] ??
            data['UnauthorizedLeavePenalty'];
        if (v is num) defaultAmount = v.toDouble();
      }
    } catch (_) {}

    final amountCtrl =
        TextEditingController(text: defaultAmount.toStringAsFixed(0));
    final descCtrl = TextEditingController(
      text:
          tr('Nghỉ không phép — ${DateFormat('dd/MM/yyyy').format(date)} ($employeeName)'),
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Nghỉ không phép')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$employeeName · ${DateFormat('dd/MM/yyyy').format(date)}'),
            const SizedBox(height: 12),
            TextField(
              controller: amountCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: tr('Số tiền phạt'),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: descCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: tr('Ghi chú'),
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Tạo phiếu phạt')),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) {
      amountCtrl.dispose();
      descCtrl.dispose();
      return;
    }

    final amountText = amountCtrl.text;
    final description =
        descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim();
    amountCtrl.dispose();
    descCtrl.dispose();

    final amount = double.tryParse(amountText.replaceAll(',', ''));
    if (amount == null || amount <= 0) {
      NotificationOverlayManager().showWarning(
        title: 'Số tiền phạt chưa đúng',
        message: 'Nhập số tiền phạt lớn hơn 0.',
      );
      return;
    }

    final result = await api.createPenaltyTicket({
      'employeeId': hrEmployeeId,
      'type': 'UnauthorizedLeave',
      'amount': amount,
      'violationDate': DateTime(date.year, date.month, date.day)
          .toIso8601String(),
      'description': description,
    });

    if (!context.mounted) return;

    if (result['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: 'Thành công',
        message: tr('Đã ghi nhận nghỉ không phép'),
      );
      onCompleted?.call();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không tạo được phiếu phạt',
        message: result['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }
}
