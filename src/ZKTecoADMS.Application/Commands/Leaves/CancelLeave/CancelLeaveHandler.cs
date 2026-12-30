using Microsoft.AspNetCore.Identity;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Leaves.CancelLeave;

public class CancelLeaveHandler(
    IRepository<Leave> leaveRepository,
    IRepository<LeaveApprovalRecord> approvalRecordRepository,
    ISystemNotificationService notificationService,
    UserManager<ApplicationUser> userManager,
    INotificationTargetResolver targetResolver,
    ILogger<CancelLeaveHandler> logger
    )
    : ICommandHandler<CancelLeaveCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(CancelLeaveCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var leave = await leaveRepository.GetSingleAsync(
                filter: l => l.Id == request.LeaveId && l.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (leave == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy đơn nghỉ phép");
            }

            // Verify ownership (managers can cancel any)
            if (!request.IsManager && leave.EmployeeUserId != request.ApplicationUserId)
            {
                return AppResponse<bool>.Error("Bạn chỉ được hủy đơn nghỉ của chính mình");
            }

            // Only pending leaves can be cancelled
            if (leave.Status != LeaveStatus.Pending)
            {
                return AppResponse<bool>.Error("Chỉ hủy được đơn đang chờ duyệt");
            }

            leave.Status = LeaveStatus.Cancelled;
            await leaveRepository.UpdateAsync(leave, cancellationToken);

            // Cancel all pending approval records
            var approvalRecords = await approvalRecordRepository.GetAllAsync(
                filter: r => r.LeaveId == leave.Id && r.Status == ApprovalStatus.Pending,
                cancellationToken: cancellationToken);
            foreach (var record in approvalRecords)
            {
                record.Status = ApprovalStatus.Cancelled;
                record.ActionDate = DateTime.UtcNow;
                await approvalRecordRepository.UpdateAsync(record, cancellationToken);
            }

            // Báo những người đang chờ duyệt đơn này (và NV nếu người khác hủy hộ), trừ người vừa hủy. Trước đây chỉ báo quản lý
            // trực tiếp: nhân viên chưa khai quản lý thì quản lý chi nhánh và chủ vẫn tưởng còn đơn phải duyệt.
            try
            {
                var range = leave.StartDate.Date == leave.EndDate.Date
                    ? $"{leave.StartDate:dd/MM}"
                    : $"{leave.StartDate:dd/MM}–{leave.EndDate:dd/MM}";
                var cancelledBy = request.ApplicationUserId;

                var route = await targetResolver.RouteAsync(new RequestRouteQuery(
                    request.StoreId, leave.EmployeeId, leave.EmployeeUserId, Math.Max(1, leave.TotalApprovalLevels), ["Leave"],
                    DepartmentFillsLevels: true), cancellationToken);
                var waiting = route.Everyone.Append(leave.ManagerId)
                    .Where(id => id != Guid.Empty && id != cancelledBy && id != leave.EmployeeUserId).Distinct().ToList();
                if (waiting.Count > 0)
                {
                    var employeeUser = await userManager.FindByIdAsync(leave.EmployeeUserId.ToString());
                    var employeeName = NotificationPushFormatter.FormatUserDisplayName(employeeUser);
                    if (string.IsNullOrWhiteSpace(employeeName)) employeeName = "nhân viên";
                    await notificationService.CreateAndSendToUsersAsync(
                        waiting, NotificationType.Info,
                        "Đơn nghỉ phép đã hủy",
                        $"Đơn nghỉ {range} của {employeeName} · Không cần duyệt nữa",
                        relatedEntityId: leave.Id, relatedEntityType: "Leave",
                        fromUserId: cancelledBy, categoryCode: "leave", storeId: request.StoreId);
                }

                if (leave.EmployeeUserId != cancelledBy)
                {
                    await notificationService.CreateAndSendAsync(
                        leave.EmployeeUserId, NotificationType.Info,
                        "Đơn nghỉ phép đã hủy",
                        $"Đơn nghỉ {range} của bạn đã bị hủy",
                        relatedUrl: WorkSchedules.ScheduleNotifyText.Link(leave.StartDate, leave.EndDate, "leaves"),
                        relatedEntityId: leave.Id, relatedEntityType: "Leave",
                        fromUserId: cancelledBy, categoryCode: "leave", storeId: request.StoreId);
                }
            }
            catch { }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CancelLeave failed for {LeaveId}, store {StoreId}", request.LeaveId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa hủy xong đơn nghỉ. Tải lại danh sách rồi hủy lại nếu vẫn còn."));
        }
    }
}
