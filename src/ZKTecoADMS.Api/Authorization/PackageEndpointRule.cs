using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Api.Authorization;

/// <summary>
/// Lớp chặn gói cho API không có trong bản đồ đường dẫn của <see cref="Middlewares.StorePackageModuleMiddleware"/>:
/// suy chức năng từ thuộc tính quyền gắn trên API. Trước đây API nào quên khai đường dẫn là mọi gói gọi được
/// (gói bán hàng tạo được Tăng ca, Phụ cấp lương, điểm trên Bản đồ nhân sự…).
/// Chỉ ép với chức năng NHÂN SỰ — phần dùng chung (tài khoản, phân quyền, chi nhánh, tài khoản nhận tiền, thông báo…)
/// gói nào cũng cần nên không chặn.
/// </summary>
public static class PackageEndpointRule
{
    /// <summary>Chức năng nhóm nhân sự nhưng gói bán hàng vẫn dùng.</summary>
    static readonly HashSet<string> SharedModules = new(StringComparer.OrdinalIgnoreCase)
    {
        "Payslip", "BankAccount", "NotificationSettings", "GoogleDrive",
    };

    /// <summary>API dùng chung cho cả thu chi / bán hàng dù quyền gắn là «Thu chi».</summary>
    static readonly string[] SharedPrefixes = ["/api/bankaccounts", "/api/transactioncategories"];

    /// <summary>Tên cũ của chức năng khác — không tự chọn được trong gói.</summary>
    static readonly Dictionary<string, string[]> Aliases = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Benefit"] = ["BonusPenalty", "SalarySettings"],
        ["Transaction"] = ["CashTransaction", "BonusPenalty"],
        ["Shift"] = ["ShiftSetup"],
        ["ShiftTemplate"] = ["ShiftSetup"],
        ["ShiftSalaryLevel"] = ["ShiftSetup"],
    };

    /// <summary>Có chức năng bên phải thì phải thiết lập được chức năng bên trái (gói cũ chưa tick riêng phần thiết lập).</summary>
    static readonly Dictionary<string, string[]> OpenedBy = new(StringComparer.OrdinalIgnoreCase)
    {
        ["SalarySettings"] = ["Payroll"],
        ["Insurance"] = ["Payroll"],
        ["Tax"] = ["Payroll"],
        ["Allowance"] = ["Payroll"],
        ["Holiday"] = ["Payroll", "ShiftSetup", "WorkSchedule", "Leave"],
        ["PenaltySetup"] = ["PenaltyTickets"],
        ["AttendanceCorrection"] = ["AttendanceApproval"],
        ["ShiftSwap"] = ["WorkSchedule"],
    };

    static bool IsHrModule(string module) =>
        !SharedModules.Contains(module)
        && FeatureModuleCatalog.All.FirstOrDefault(m => m.Code.Equals(module, StringComparison.OrdinalIgnoreCase)) is { } e
        && e.Category != FeatureModuleCatalog.CatApi
        && FeatureModuleCatalog.ProductLineOf(e.Category) == "hrm";

    /// <summary>Các nhóm chức năng API đòi hỏi: mỗi thuộc tính một nhóm, trong nhóm có một là đủ.</summary>
    public static IEnumerable<string[]> RequiredModules(Endpoint? endpoint)
    {
        if (endpoint == null) yield break;
        foreach (var a in endpoint.Metadata.OfType<TypeFilterAttribute>())
        {
            if (a is not (RequireModulePermissionAttribute or RequireAnyModulePermissionAttribute
                or RequireAnyActionOnModuleAttribute)) continue;
            switch (a.Arguments?.FirstOrDefault())
            {
                case string one: yield return [one]; break;
                case string[] many: yield return many; break;
            }
        }
    }

    /// <summary>Chức năng còn thiếu trong gói; null = được gọi.</summary>
    public static string? Missing(
        string path, bool read, IEnumerable<string[]> required, IReadOnlyCollection<string> allowed)
    {
        if (SharedPrefixes.Any(p => path.StartsWith(p, StringComparison.OrdinalIgnoreCase))) return null;
        foreach (var group in required)
        {
            var modules = group
                .SelectMany(m => Aliases.TryGetValue(m, out var real) ? real : [m])
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            if (modules.Count == 0 || modules.Any(m => !IsHrModule(m) || Included(m, allowed, read))) continue;
            // Gói có phần nhân sự: màn này đọc chéo dữ liệu màn khác (bảng lương đọc tăng ca…) — chỉ chặn thêm / sửa / xóa.
            // Thu chi nằm nhóm tài chính nhân sự nhưng cửa hàng bán hàng hay mua kèm, không tính là có phần nhân sự.
            if (read && allowed.Any(m => IsHrModule(m) && !m.Equals("CashTransaction", StringComparison.OrdinalIgnoreCase))) continue;
            return modules[0];
        }
        return null;
    }

    static bool Included(string module, IReadOnlyCollection<string> allowed, bool read)
    {
        if (StorePackageHelper.PackageIncludes(allowed, module)) return true;
        if (OpenedBy.TryGetValue(module, out var by) && by.Any(b => allowed.Contains(b, StringComparer.OrdinalIgnoreCase)))
            return true;
        if (!read) return false;
        var map = allowed.Distinct(StringComparer.Ordinal).ToDictionary(
            m => m, m => new ModulePermissionDto { Module = m, CanView = true }, StringComparer.Ordinal);
        return ModulePermissionImplicitGrants.TryGrant(module, ModulePermissionAction.View, map);
    }
}
