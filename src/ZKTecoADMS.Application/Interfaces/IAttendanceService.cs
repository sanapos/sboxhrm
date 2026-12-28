using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Application.Interfaces;

public interface IAttendanceService 
{
    Task<IEnumerable<Attendance>> GetAttendanceByEmployeeAsync(Guid deviceId, Guid employeeId, DateTime? startDate, DateTime? endDate);
    Task<bool> LogExistsAsync(Guid deviceId, string pin, DateTime attendanceTime);
    /// <summary>Lưu các lần chấm mới; trả về đúng các dòng ĐÃ ghi (bỏ trùng / trùng gần ≤ 60 giây).</summary>
    Task<List<Attendance>> CreateAttendancesAsync(IEnumerable<Attendance> attendances);
    Task<bool> UpdateShiftAttendancesAsync(IEnumerable<Attendance> attendances, Device device);

    /// <summary>
    /// Re-evaluate late/early/day-completion penalties after an approved attendance correction.
    /// </summary>
    Task RecalculatePenaltiesForEmployeeDateAsync(
        Guid storeId, Guid employeeId, DateTime logicalWorkDate, CancellationToken cancellationToken = default);

    /// <summary>
    /// Các ngày công chứa những giờ chấm này của một nhân viên — ca đêm: giờ ra 06:02 thuộc ngày vào ca hôm trước.
    /// </summary>
    Task<List<DateTime>> WorkDatesOfPunchesAsync(
        Guid storeId, Guid employeeId, IEnumerable<DateTime> punchTimes, CancellationToken cancellationToken = default);

    /// <summary>
    /// Quét lại chấm công trong khoảng ngày và tạo phiếu phạt còn thiếu (idempotent).
    /// </summary>
    Task<int> BackfillPenaltyTicketsAsync(
        Guid storeId, DateTime fromDate, DateTime toDate, CancellationToken cancellationToken = default);
}
