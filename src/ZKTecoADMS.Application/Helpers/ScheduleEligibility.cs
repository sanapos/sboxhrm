using ZKTecoADMS.Application.Leaves;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Có xếp / đăng ký ca được cho nhân viên này ngày này không: người đã nghỉ việc, đã xóa hồ sơ hoặc đang nghỉ phép thì
/// không — trước đây vẫn xếp được nên ca đủ người trên lịch mà thực tế thiếu, còn người nghỉ phép bị đếm vừa nghỉ vừa có ca.
/// </summary>
public static class ScheduleEligibility
{
    public static string Name(Employee e)
    {
        var name = $"{e.LastName} {e.FirstName}".Trim();
        return name.Length > 0 ? name : e.EmployeeCode ?? "Nhân viên";
    }

    /// <summary>Đã nghỉ việc / xóa hồ sơ tính tới ngày này (còn làm tới hết ngày nghỉ việc thì vẫn xếp được).</summary>
    public static bool HasLeft(Employee e, DateTime day) =>
        e.Deleted != null
        || (e.ResignationDate is DateTime last ? day.Date > last.Date && e.WorkStatus == EmployeeWorkStatus.Resigned
            : e.WorkStatus == EmployeeWorkStatus.Resigned);

    public static string? LeftMessage(Employee e, DateTime day) => !HasLeft(e, day)
        ? null
        : e.ResignationDate is DateTime last
            ? $"{Name(e)} đã nghỉ việc từ {last:dd/MM/yyyy}"
            : $"{Name(e)} đã nghỉ việc";

    public static async Task<List<Leave>> ApprovedLeavesAsync(
        IRepository<Leave> leaves, Guid storeId, DateTime from, DateTime to, CancellationToken ct = default)
    {
        var start = from.Date;
        var end = to.Date.AddDays(1);
        return (await leaves.GetAllAsync(
            l => l.StoreId == storeId && l.Status == LeaveStatus.Approved && l.StartDate < end && l.EndDate >= start,
            cancellationToken: ct)).ToList();
    }

    /// <summary>Đã duyệt nghỉ trọn ca này (nghỉ nửa ca vẫn đi làm; đơn chỉ nghỉ ca khác thì ca này vẫn làm).</summary>
    public static bool OnLeave(IEnumerable<Leave> approved, Employee e, DateTime day, Guid? shiftId) =>
        approved.Any(l => !l.IsHalfShift
            && LeaveOwner.Is(l, e.Id, e.ApplicationUserId)
            && LeaveShiftOverlap.ConflictsWith(l, day, day, shiftId is Guid s ? [s] : []));

    /// <summary>Câu báo lỗi khi không xếp / đăng ký được; null = được.</summary>
    public static async Task<string?> ErrorAsync(
        IRepository<Leave> leaves, Guid storeId, Employee e, DateTime day, Guid? shiftId, CancellationToken ct = default)
    {
        if (LeftMessage(e, day) is { } left) return left;
        return OnLeave(await ApprovedLeavesAsync(leaves, storeId, day, day, ct), e, day, shiftId)
            ? $"{Name(e)} đã được duyệt nghỉ phép ngày {day:dd/MM/yyyy} — hủy đơn nghỉ trước nếu vẫn đi làm"
            : null;
    }
}
