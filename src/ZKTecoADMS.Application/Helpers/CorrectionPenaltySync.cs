using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Sửa công (duyệt / hoàn duyệt) xong thì lập lại phiếu phạt của MỌI ngày công bị đổi: dời lượt sang ngày khác đổi cả hai
/// ngày; xóa lượt vào sớm thì phiếu đi trễ phải có lại; giờ ra ca đêm thuộc ngày vào ca. Trước đây chỉ tính ngày mới và bỏ
/// qua hẳn phiếu xóa.
/// </summary>
public static class CorrectionPenaltySync
{
    /// <summary>Giờ chấm cũ + mới của phiếu.</summary>
    public static List<DateTime> PunchTimes(AttendanceCorrectionRequest c)
    {
        var times = new List<DateTime>();
        if (c.Action != CorrectionAction.Add && c.OldDate is DateTime od) times.Add(od.Date + (c.OldTime ?? TimeSpan.FromHours(12)));
        if (c.Action != CorrectionAction.Delete && c.NewDate is DateTime nd) times.Add(nd.Date + (c.NewTime ?? TimeSpan.FromHours(12)));
        return times;
    }

    public static async Task RunAsync(
        AttendanceCorrectionRequest correction,
        Employee? employee,
        IAttendanceService attendanceService,
        IRepository<PenaltyTicket> penaltyTickets,
        IRepository<PaymentTransaction> payments,
        IRepository<CashTransaction> cashTransactions,
        CancellationToken ct = default)
    {
        if (employee == null || correction.StoreId is not Guid storeId) return;
        var times = PunchTimes(correction);
        var days = await attendanceService.WorkDatesOfPunchesAsync(storeId, employee.Id, times, ct)
                   ?? times.Select(t => t.Date).Distinct().ToList();
        foreach (var day in days)
            await AttendanceCorrectionPenaltyHelper.CancelDayLevelPenaltiesAsync(
                employee.Id, day, correction.Id, penaltyTickets, payments, cashTransactions, ct);
        await SchedulePenaltyRecalc.RunAsync(attendanceService, storeId, days.Select(d => (employee.Id, d)), ct);
    }
}
