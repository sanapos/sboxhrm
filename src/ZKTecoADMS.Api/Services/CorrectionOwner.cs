using System.Linq.Expressions;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Phiếu bổ sung chấm công là CỦA AI: phiếu tạo hộ nhân viên không có tài khoản mang tài khoản người tạo nhưng ghi mã nhân
/// viên → có mã thì theo mã, không có mã mới theo tài khoản (cùng ý với LeaveOwner của đơn nghỉ).
/// </summary>
public static class CorrectionOwner
{
    /// <summary>Điều kiện truy vấn: phiếu của các nhân viên / tài khoản này; null = cả cửa hàng.</summary>
    public static Expression<Func<AttendanceCorrectionRequest, bool>> In(
        ZKTecoDbContext db, IReadOnlyCollection<Guid>? employeeIds, IReadOnlyCollection<Guid>? userIds)
    {
        if (employeeIds == null || userIds == null) return _ => true;
        var emps = employeeIds.ToList();
        var users = userIds.ToList();
        return c => c.EmployeeCode != null && c.EmployeeCode != ""
            ? db.Employees.Any(e => e.StoreId == c.StoreId && e.EmployeeCode == c.EmployeeCode && emps.Contains(e.Id))
            : users.Contains(c.EmployeeUserId);
    }
}
