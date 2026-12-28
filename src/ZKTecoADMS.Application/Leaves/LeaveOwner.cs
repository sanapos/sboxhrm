using System.Linq.Expressions;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Leaves;

/// <summary>
/// Đơn nghỉ là CỦA AI. Đơn tạo hộ nhân viên không có tài khoản mang <c>EmployeeId</c> của nhân viên nhưng
/// <c>EmployeeUserId</c> là tài khoản người tạo (cột bắt buộc) → khớp theo tài khoản thì nhân viên bị coi là không có
/// phép (tính vắng, bị phạt), còn quản lý tạo hộ lại được tính nghỉ. Quy tắc: có <c>EmployeeId</c> thì chỉ theo
/// <c>EmployeeId</c>; đơn cũ thiếu <c>EmployeeId</c> mới xét tài khoản.
/// </summary>
public static class LeaveOwner
{
    public static bool Is(Guid? leaveEmployeeId, Guid leaveUserId, Guid employeeId, Guid? employeeUserId) =>
        leaveEmployeeId.HasValue
            ? leaveEmployeeId.Value == employeeId
            : employeeUserId.HasValue && employeeUserId.Value == leaveUserId;

    public static bool Is(Leave leave, Guid employeeId, Guid? employeeUserId) =>
        Is(leave.EmployeeId, leave.EmployeeUserId, employeeId, employeeUserId);

    /// <summary>Điều kiện truy vấn: đơn của các nhân viên này (kèm tài khoản của họ cho đơn cũ).</summary>
    public static Expression<Func<Leave, bool>> In(IReadOnlyCollection<Guid> employeeIds, IReadOnlyCollection<Guid> userIds)
    {
        var emps = employeeIds as List<Guid> ?? employeeIds.ToList();
        var users = userIds as List<Guid> ?? userIds.ToList();
        return l => l.EmployeeId != null
            ? emps.Contains(l.EmployeeId.Value)
            : users.Contains(l.EmployeeUserId);
    }

    /// <summary>Nhân viên của đơn: EmployeeId, hoặc tra theo tài khoản (đơn cũ). Không rõ → null.</summary>
    public static Guid? EmployeeIdOf(Guid? leaveEmployeeId, Guid leaveUserId, IReadOnlyDictionary<Guid, Guid> employeeByUser) =>
        leaveEmployeeId ?? (employeeByUser.TryGetValue(leaveUserId, out var id) ? id : null);

    /// <summary>
    /// Tên nhân viên khi đơn được tạo hộ người KHÔNG có tài khoản (thông báo phải nói đơn của ai, trước đây ghi tên
    /// quản lý đã tạo hộ); null = chủ đơn chính là tài khoản nhận thông báo.
    /// </summary>
    public static async Task<string?> OnBehalfNameAsync(
        IRepository<Employee> employees, Leave leave, CancellationToken ct = default)
    {
        if (leave.EmployeeId is not Guid id) return null;
        var emp = await employees.GetByIdAsync(id, cancellationToken: ct);
        if (emp == null || emp.ApplicationUserId == leave.EmployeeUserId) return null;
        var name = $"{emp.LastName} {emp.FirstName}".Trim();
        return name.Length > 0 ? name : emp.EmployeeCode;
    }
}
