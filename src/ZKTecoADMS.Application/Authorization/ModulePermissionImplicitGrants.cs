using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;

namespace ZKTecoADMS.Application.Authorization;

/// <summary>
/// Cross-module permission aliases (UI module codes vs API module codes).
/// Evaluated when direct module permission is missing.
/// </summary>
public static class ModulePermissionImplicitGrants
{
    private static readonly HashSet<string> PayrollReadModules = new(StringComparer.Ordinal)
    {
        "Employee", "Attendance", "AttendanceSummary", "AttendanceByShift", "Leave",
        "SalarySettings", "Insurance", "Tax", "PenaltySetup", "Allowance", "Holiday",
        "AdvanceRequests", "Transaction", "PenaltyTickets", "KPI", "Production",
        "ShiftSalaryLevel", "WorkSchedule", "ShiftSetup", "Benefit", "BonusPenalty",
        "SystemSettings"
    };

    private static readonly HashSet<string> AttendanceReadModules = new(StringComparer.Ordinal)
    {
        "Attendance", "AttendanceSummary", "AttendanceByShift", "LateEarlyReport", "TravelHoursReport"
    };

    private static readonly HashSet<string> ApprovalAttendanceModules = new(StringComparer.Ordinal)
    {
        "AttendanceCorrection", "AttendanceApproval"
    };

    private static readonly HashSet<string> ApprovalScheduleModules = new(StringComparer.Ordinal)
    {
        "WorkSchedule", "ScheduleApproval"
    };

    private static readonly HashSet<string> FinancialTransactionModules = new(StringComparer.Ordinal)
    {
        "Transaction", "CashTransaction", "BonusPenalty"
    };

    private static readonly HashSet<string> ShiftSetupModules = new(StringComparer.Ordinal)
    {
        "ShiftSetup", "ShiftTemplate", "Shift"
    };

    private static readonly HashSet<string> LegacyReportModules = new(StringComparer.Ordinal)
    {
        "Report"
    };

    private static readonly string[] ModernReportModules =
    [
        "AttendanceReport", "LateEarlyReport", "LeaveReport",
        "CashReport", "PenaltyReport", "AdvanceReport", "BusinessTripReport", "AssetReport"
    ];

    private static readonly string[] DashboardWidgetModules =
    [
        "DashboardAttendanceOverview", "DashboardHrInsights", "DashboardTodaySchedule",
        "DashboardRealtimeAttendance", "DashboardAbsent", "DashboardLateEarly",
        "DashboardKpiPanel", "DashboardInternalNews"
    ];

    /// <summary>Submodule POS — quyền gộp từ PosProducts (cùng action).</summary>
    private static readonly string[] PosSubmoduleCodes =
    [
        "PosSell", "PosSaleOrders", "PosSaleReturns", "PosPurchaseReceipts", "PosPurchaseReturns",
        "PosStockCounts", "PosDamageIssues", "PosInternalUseIssues", "PosPrintTemplates",
        "PosCustomers", "PosWarranty", "PosCashierShift",
    ];

    public static bool TryGrant(
        string module,
        ModulePermissionAction action,
        IReadOnlyDictionary<string, ModulePermissionDto> map)
    {
        if (string.IsNullOrWhiteSpace(module) || map.Count == 0)
            return false;

        if (PayrollReadModules.Contains(module) &&
            (action is ModulePermissionAction.View or ModulePermissionAction.Export))
        {
            if (HasAction(map, "Payroll", action))
                return true;
        }

        if (AttendanceReadModules.Contains(module) &&
            action is ModulePermissionAction.View or ModulePermissionAction.Export)
        {
            foreach (var alt in AttendanceReadModules)
            {
                if (HasAction(map, alt, action))
                    return true;
            }
        }

        if (module.Equals("AttendanceReport", StringComparison.Ordinal) &&
            action is ModulePermissionAction.View or ModulePermissionAction.Export)
        {
            foreach (var alt in AttendanceReadModules.Append("AttendanceReport"))
            {
                if (HasAction(map, alt, action))
                    return true;
            }
        }

        if (ApprovalAttendanceModules.Contains(module))
        {
            if (HasAction(map, "AttendanceApproval", action) ||
                HasAction(map, "AttendanceCorrection", action))
                return true;
        }

        if (ApprovalScheduleModules.Contains(module))
        {
            if (HasAction(map, "ScheduleApproval", action) ||
                HasAction(map, "WorkSchedule", action))
                return true;
        }

        // Sổ quỹ (thu chi cả cửa hàng) KHÔNG suy ra từ quyền xem thưởng/phạt — nhân viên xem thưởng/phạt
        // của mình không được thấy sổ quỹ. Chiều ngược lại (có sổ quỹ → xem thưởng/phạt) vẫn giữ.
        if (FinancialTransactionModules.Contains(module) && !module.Equals("CashTransaction", StringComparison.Ordinal))
        {
            foreach (var alt in FinancialTransactionModules)
            {
                if (alt != module && HasAction(map, alt, action))
                    return true;
            }
        }

        // Thu chi: màn sổ quỹ cần XEM tài khoản NH. Chỉ suy quyền xem / xuất — thêm / sửa / xóa tài khoản
        // nhận tiền (đổi STK mặc định, VA Tingee) phải có quyền «Tài khoản ngân hàng» riêng: trước đây thu ngân
        // (Sổ quỹ · Tạo) thêm được tài khoản mặc định mới → tiền khách chuyển về tài khoản khác.
        if (module.Equals("BankAccount", StringComparison.Ordinal) &&
            action is ModulePermissionAction.View or ModulePermissionAction.Export &&
            HasAction(map, "CashTransaction", action))
            return true;

        if (module.Equals("CashTransaction", StringComparison.Ordinal) &&
            HasAction(map, "BankAccount", action))
            return true;

        if (ShiftSetupModules.Contains(module))
        {
            foreach (var alt in ShiftSetupModules)
            {
                if (alt != module && HasAction(map, alt, action))
                    return true;
            }
        }

        if (LegacyReportModules.Contains(module) && action == ModulePermissionAction.View)
        {
            foreach (var report in ModernReportModules)
            {
                if (HasAction(map, report, ModulePermissionAction.View))
                    return true;
            }
        }

        if (module.Equals("Benefit", StringComparison.Ordinal) &&
            HasAction(map, "BonusPenalty", action))
            return true;

        if (module.Equals("Salary", StringComparison.Ordinal) &&
            HasAction(map, "SalarySettings", action))
            return true;

        if (module.Equals("AssetReport", StringComparison.Ordinal) &&
            action is ModulePermissionAction.View or ModulePermissionAction.Export)
        {
            if (HasAction(map, "Asset", action))
                return true;
        }

        if (DashboardWidgetModules.Contains(module) &&
            action == ModulePermissionAction.View &&
            HasAction(map, "Dashboard", action))
            return true;

        if (module.Equals("Dashboard", StringComparison.Ordinal) &&
            action == ModulePermissionAction.View)
        {
            foreach (var w in DashboardWidgetModules)
            {
                if (HasAction(map, w, action))
                    return true;
            }
        }

        // Employee self-service: đăng ký thiết bị mobile → được chấm công (punch, lịch sử, vị trí).
        if (module.Equals("MobileAttendance", StringComparison.Ordinal))
        {
            if (HasAction(map, "MobileDeviceRegistration", ModulePermissionAction.View))
            {
                if (action is ModulePermissionAction.View or ModulePermissionAction.Create)
                    return true;
            }

            if (action is ModulePermissionAction.View or ModulePermissionAction.Approve &&
                HasAction(map, "MobileAttendanceApproval", action))
                return true;
        }

        // Cài đặt CC mobile: quản lý thường chỉ được gán «Chấm công mobile», không tách module đăng ký thiết bị.
        if (module.Equals("MobileDeviceRegistration", StringComparison.Ordinal))
        {
            if (action == ModulePermissionAction.View &&
                HasAction(map, "MobileAttendance", ModulePermissionAction.View))
                return true;

            if (action is ModulePermissionAction.Create or ModulePermissionAction.Edit
                    or ModulePermissionAction.Delete or ModulePermissionAction.Approve &&
                HasAction(map, "MobileAttendance", ModulePermissionAction.Edit))
                return true;
        }

        // Thông báo cá nhân: xem được thì được xóa thông báo của chính mình (API kiểm tra TargetUserId).
        if (module.Equals("Notification", StringComparison.Ordinal) &&
            action == ModulePermissionAction.Delete &&
            HasAction(map, "Notification", ModulePermissionAction.View))
            return true;

        // POS: thu ngân / order (PosSell) được xem hàng hóa phục vụ bán — không mirror Create/Edit.
        if (module.Equals("PosProducts", StringComparison.Ordinal) &&
            action is ModulePermissionAction.View or ModulePermissionAction.Export)
        {
            if (HasAction(map, "PosSell", ModulePermissionAction.View))
                return true;
            foreach (var sub in PosSubmoduleCodes)
            {
                if (HasAction(map, sub, ModulePermissionAction.View))
                    return true;
            }
        }

        // POS: thu ngân được xem mẫu in hóa đơn khi bán.
        if (module.Equals("PosPrintTemplates", StringComparison.Ordinal) &&
            action == ModulePermissionAction.View &&
            (HasAction(map, "PosSell", ModulePermissionAction.View) ||
             HasAction(map, "PosProducts", ModulePermissionAction.View)))
            return true;

        // Trả hàng, Khách hàng, Bảo hành, Ca thu ngân: KHÔNG suy từ quyền Bán (chốt 14/12/2026) — bỏ tick là chặn thật.
        // Mẫu Thu ngân / Phục vụ tick sẵn các ô cần; màn bán tự ẩn / báo rõ mục thiếu quyền.
        // Riêng GET /api/pos/cashier-shifts/current (ca đang mở của chính mình) nhận cả quyền Bán — xem controller.

        // Máy in cloud: xem thiết lập khi đã có SettingsHub / máy in thiết bị (gói vẫn tick riêng).
        if (module.Equals("PosStorePrinters", StringComparison.Ordinal) &&
            action == ModulePermissionAction.View &&
            (HasAction(map, "SettingsHub", ModulePermissionAction.View) ||
             HasAction(map, "PosPrinters", ModulePermissionAction.View)))
            return true;

        // API /api/pos/printers vẫn Require PosPrinters; Super Admin tick PosStorePrinters.
        // Không alias thì tick Hóa đơn / Cuối ngày → 403 «Không lưu được vai trò».
        if (module.Equals("PosPrinters", StringComparison.Ordinal) &&
            HasAction(map, "PosStorePrinters", action))
            return true;
        if (module.Equals("PosStorePrinters", StringComparison.Ordinal) &&
            HasAction(map, "PosPrinters", action))
            return true;

        // POS: có quyền trên PosProducts (kho/SP) → submodule cùng action (QL hàng được bán/nhập…).
        // Không ngược lại: PosSell Create không còn cấp PosProducts Create.
        // Xem/xuất: chỉ khi là người QUẢN LÝ hàng (có Tạo/Sửa) — Xem hàng hóa là quyền mọi người bán đều có,
        // không được kéo theo phiếu nhập (giá vốn), kiểm kho, ca thu ngân… của cả cửa hàng.
        // Mẫu in: chỉ suy quyền Xem/Xuất — Tạo/Sửa/Xóa mẫu (HTML chạy trong trình soạn của chủ) phải tick riêng.
        // Trước đây quyền Sửa hàng hóa (Thủ kho) kéo theo sửa / đặt mặc định / AI sửa mẫu in, bỏ tick không chặn được.
        // Bán hàng (chốt 27/12/2026): quản lý hàng chỉ kéo theo XEM màn bán; lưu / sửa / hủy đơn phải tick «Bán hàng» —
        // trước đây thủ kho bỏ tick Bán hàng vẫn lưu được đơn bán tạm.
        if (PosSubmoduleCodes.Contains(module) && HasAction(map, "PosProducts", action)
            && !(module.Equals("PosSell", StringComparison.Ordinal)
                 && action is not (ModulePermissionAction.View or ModulePermissionAction.Export))
            && (action is not (ModulePermissionAction.View or ModulePermissionAction.Export) || ManagesPosProducts(map))
            && !(module.Equals("PosPrintTemplates", StringComparison.Ordinal)
                 && action is not (ModulePermissionAction.View or ModulePermissionAction.Export)))
            return true;

        // Báo cáo POS: hub cũ, hoặc từng báo cáo tách, hoặc PosProducts (kho).
        if (module.Equals("PosSalesReport", StringComparison.Ordinal) &&
            action is ModulePermissionAction.View or ModulePermissionAction.Export)
        {
            if (HasAction(map, "PosSalesReport", action))
                return true;
            // Báo cáo doanh thu: chỉ người quản lý hàng (Tạo/Sửa), không phải mọi người bán có Xem hàng hóa.
            if (HasAction(map, "PosProducts", action) && ManagesPosProducts(map))
                return true;
            if (HasAction(map, "PosReportRevenue", action)
                || HasAction(map, "PosReportPayment", action)
                || HasAction(map, "PosReportStaffRevenue", action)
                || HasAction(map, "PosReportStaffCommission", action)
                || HasAction(map, "PosReportProfit", action))
                return true;
        }

        return false;
    }

    private static bool ManagesPosProducts(IReadOnlyDictionary<string, ModulePermissionDto> map) =>
        HasAction(map, "PosProducts", ModulePermissionAction.Create)
        || HasAction(map, "PosProducts", ModulePermissionAction.Edit);

    private static bool HasAction(
        IReadOnlyDictionary<string, ModulePermissionDto> map,
        string module,
        ModulePermissionAction action)
    {
        if (!map.TryGetValue(module, out var perm))
            return false;

        return action switch
        {
            ModulePermissionAction.View => perm.CanView,
            ModulePermissionAction.Create => perm.CanCreate,
            ModulePermissionAction.Edit => perm.CanEdit,
            ModulePermissionAction.Delete => perm.CanDelete,
            ModulePermissionAction.Export => perm.CanExport,
            ModulePermissionAction.Approve => perm.CanApprove,
            _ => false
        };
    }
}
