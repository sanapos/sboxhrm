using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Leaves;

/// <summary>
/// Phép duyệt SAU ngày nghỉ (xin bù, duyệt trễ): phiếu «Nghỉ không phép» / đi trễ của ngày đó đã lập từ trước, trước đây
/// không ai hủy → nhân viên có phép vẫn bị trừ lương. Hủy duyệt / rút ngày / xóa đơn thì tính lại các ngày hết phép.
/// </summary>
public class LeavePenaltySync(
    IAttendanceService attendanceService,
    IRepository<Employee> employeeRepository,
    IRepository<PenaltyTicket> penaltyTicketRepository,
    IRepository<PaymentTransaction> paymentTransactionRepository,
    IRepository<CashTransaction> cashTransactionRepository) : ILeavePenaltySync
{
    /// <summary>Đơn dài (thai sản): chỉ tính lại chừng này ngày gần nhất.</summary>
    const int MaxRecalcDays = 31;

    public async Task RunAsync(Leave leave, Guid storeId, (DateTime Start, DateTime End)? wasApprovedRange = null,
        bool removed = false, CancellationToken cancellationToken = default)
    {
        try
        {
            var employeeId = leave.EmployeeId ?? (await employeeRepository.GetSingleAsync(
                e => e.ApplicationUserId == leave.EmployeeUserId && e.StoreId == storeId,
                cancellationToken: cancellationToken))?.Id;
            if (employeeId is not Guid emp) return;

            var approvedNow = !removed && leave.Status == LeaveStatus.Approved;
            var from = leave.StartDate.Date;
            var to = leave.EndDate.Date;
            if (approvedNow)
                await CancelCoveredAsync(emp, storeId, from, to, leave.Id, cancellationToken);

            if (wasApprovedRange is not { } old) return;
            var today = VnTimeHelper.NowVn().Date;
            var days = new List<(Guid, DateTime)>();
            for (var d = old.End.Date < today ? old.End.Date : today; d >= old.Start.Date && days.Count < MaxRecalcDays; d = d.AddDays(-1))
                if (!approvedNow || d < from || d > to)
                    days.Add((emp, d));
            if (days.Count > 0)
                await SchedulePenaltyRecalc.RunAsync(attendanceService, storeId, days, cancellationToken);
        }
        catch
        {
            // Lỗi tính phạt không chặn việc duyệt / sửa đơn nghỉ.
        }
    }

    async Task CancelCoveredAsync(Guid employeeId, Guid storeId, DateTime from, DateTime to, Guid leaveId, CancellationToken ct)
    {
        var end = to.AddDays(1);
        var tickets = (await penaltyTicketRepository.GetAllAsync(
                t => t.EmployeeId == employeeId && t.StoreId == storeId
                     && t.ViolationDate >= from && t.ViolationDate < end
                     && t.Status != PenaltyTicketStatus.Cancelled,
                cancellationToken: ct))
            .Where(AutoPenaltyTickets.IsAuto)
            .ToList();
        foreach (var ticket in tickets)
        {
            // Đã thu tiền thật: không tự đảo sổ quỹ — quản lý tự quyết hoàn hay không.
            if (ticket.CashTransactionId is Guid cashId)
            {
                var cash = await cashTransactionRepository.GetByIdAsync(cashId, cancellationToken: ct);
                if (cash is { IsPaid: true, Deleted: null }) continue;
            }
            await AttendanceCorrectionPenaltyHelper.CancelPenaltyTicketAsync(
                ticket, $"{AutoPenaltyTickets.SystemCancelPrefix} do ngày này đã được duyệt nghỉ phép [Đơn:{leaveId}]",
                penaltyTicketRepository, paymentTransactionRepository, cashTransactionRepository, ct);
        }
    }
}
