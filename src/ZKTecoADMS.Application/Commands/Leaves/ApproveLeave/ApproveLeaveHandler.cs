using ZKTecoADMS.Application.Leaves;
using Microsoft.AspNetCore.Identity;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Leaves.ApproveLeave;

public class ApproveLeaveHandler(
    IRepository<Leave> leaveRepository,
    IRepository<LeaveApprovalRecord> approvalRecordRepository,
    UserManager<ApplicationUser> userManager,
    ISystemNotificationService notificationService,
    INotificationTargetResolver targetResolver,
    IAnnualLeaveBalanceService annualLeaveBalance,
    IRepository<Employee> employeeRepository,
    ILeavePenaltySync penaltySync,
    ILogger<ApproveLeaveHandler> logger
    )
    : ICommandHandler<ApproveLeaveCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(ApproveLeaveCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var leave = await leaveRepository.GetSingleAsync(
                filter: l => l.Id == request.LeaveId && l.StoreId == request.StoreId,
                includeProperties: [nameof(Leave.EmployeeUser)],
                cancellationToken: cancellationToken);

            if (leave == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy đơn nghỉ phép");
            }

            if (request.CountAsWork.HasValue)
            {
                leave.CountAsWork = request.CountAsWork.Value;
            }

            if (leave.Status != LeaveStatus.Pending)
            {
                return AppResponse<bool>.Error("Đơn này không còn ở trạng thái chờ duyệt");
            }

            // Get approval records ordered by step
            var approvalRecords = (await approvalRecordRepository.GetAllAsync(
                filter: r => r.LeaveId == leave.Id,
                cancellationToken: cancellationToken))
                .OrderBy(r => r.StepOrder).ToList();

            // Get approver info
            var approver = await userManager.FindByIdAsync(request.ApprovedByUserId.ToString());
            var approverName = approver?.FullName ?? approver?.Email ?? "Unknown";

            if (approvalRecords.Count == 0)
            {
                var finalizeLegacy = await FinalizeApprovalAsync(
                    leave, request, cancellationToken);
                if (!finalizeLegacy.IsSuccess)
                    return finalizeLegacy;
            }
            else
            {
                // Find current pending step
                var currentStep = approvalRecords.FirstOrDefault(r => r.Status == ApprovalStatus.Pending);
                if (currentStep == null)
                {
                    return AppResponse<bool>.Error("Không có bước duyệt nào đang chờ");
                }

                // Bước gán cho người cụ thể: người đó, chủ hoặc giám đốc duyệt (cùng luật với sửa công, lịch làm).
                // Bước không gán = nhiều quản lý chi nhánh cùng phụ trách, phạm vi do ApprovalScopeGuard kiểm.
                var approverRole = approver?.Role ?? "";
                var isAdmin = approverRole is nameof(Roles.Admin) or nameof(Roles.SuperAdmin);
                if (currentStep.AssignedUserId.HasValue && currentStep.AssignedUserId != request.ApprovedByUserId
                    && !isAdmin && approverRole != nameof(Roles.Director))
                {
                    return AppResponse<bool>.Error(
                        $"Bước {currentStep.StepOrder} ({currentStep.StepName}) được gán cho {currentStep.AssignedUserName}. " +
                        $"Chỉ người được gán, giám đốc hoặc chủ cửa hàng mới có thể phê duyệt bước này.");
                }
                // Một người không duyệt liền hai cấp, trừ chủ hoặc khi chính họ được gán cả hai cấp.
                if (!isAdmin && currentStep.AssignedUserId != request.ApprovedByUserId
                    && approvalRecords.Any(r => r.Status == ApprovalStatus.Approved && r.ActualUserId == request.ApprovedByUserId))
                    return AppResponse<bool>.Error("Bạn đã duyệt một cấp của đơn này. Cấp tiếp theo cần người khác duyệt.");

                // Mark step as approved
                currentStep.Status = ApprovalStatus.Approved;
                currentStep.ActualUserId = request.ApprovedByUserId;
                currentStep.ActualUserName = approverName;
                currentStep.ActionDate = DateTime.UtcNow;
                currentStep.Note = "Đã phê duyệt";
                await approvalRecordRepository.UpdateAsync(currentStep, cancellationToken);

                leave.CurrentApprovalStep = currentStep.StepOrder;
                leave.UpdatedAt = DateTime.UtcNow;

                // Check if this was the last step
                var nextStep = approvalRecords.FirstOrDefault(r => r.StepOrder > currentStep.StepOrder && r.Status == ApprovalStatus.Pending);

                if (nextStep == null)
                {
                    var finalize = await FinalizeApprovalAsync(
                        leave, request, cancellationToken);
                    if (!finalize.IsSuccess)
                    {
                        // Bước cuối đã lưu «Đã duyệt» trước khi trừ phép: trả lại «Chờ» để duyệt lại được
                        // sau khi bổ sung phép — nếu không đơn kẹt ở chờ duyệt mà không còn bước nào để duyệt.
                        currentStep.Status = ApprovalStatus.Pending;
                        currentStep.ActualUserId = null;
                        currentStep.ActualUserName = null;
                        currentStep.ActionDate = null;
                        currentStep.Note = null;
                        await approvalRecordRepository.UpdateAsync(currentStep, cancellationToken);
                        return finalize;
                    }
                }
                else
                {
                    // More steps remaining - notify next approver
                    await leaveRepository.UpdateAsync(leave, cancellationToken);

                    try
                    {
                        var range = FormatRange(leave.StartDate, leave.EndDate);
                        var approverDisplay = NotificationPushFormatter.FormatUserDisplayName(approver);
                        if (string.IsNullOrWhiteSpace(approverDisplay)) approverDisplay = "Quản lý";

                        var nextApprovers = await targetResolver.NextApproversAsync(nextStep.AssignedUserId,
                            new RequestRouteQuery(request.StoreId, leave.EmployeeId, leave.EmployeeUserId, ApproveModules: ["Leave"]), cancellationToken);
                        if (nextApprovers.Count > 0)
                        {
                            // Người gửi = NV xin nghỉ (trước đây là người duyệt trước → đọc thành «Hoa: …» như Hoa xin nghỉ).
                            var employeeName = await LeaveOwner.OnBehalfNameAsync(employeeRepository, leave, cancellationToken)
                                ?? NotificationPushFormatter.FormatUserDisplayName(leave.EmployeeUser);
                            if (string.IsNullOrWhiteSpace(employeeName)) employeeName = "Nhân viên";
                            await notificationService.CreateAndSendToUsersAsync(
                                nextApprovers, NotificationType.ApprovalRequired,
                                "Cần duyệt nghỉ phép",
                                $"{employeeName} xin nghỉ {range} · Bước {nextStep.StepOrder}/{leave.TotalApprovalLevels} · {approverDisplay} đã duyệt bước {currentStep.StepOrder}",
                                relatedEntityId: leave.Id, relatedEntityType: "Leave",
                                fromUserId: leave.EmployeeUserId, categoryCode: "leave", storeId: request.StoreId);
                        }

                        // Progress notification to employee
                        await notificationService.CreateAndSendAsync(
                            leave.EmployeeUserId, NotificationType.Info,
                            $"Nghỉ phép: xong bước {currentStep.StepOrder}/{leave.TotalApprovalLevels}",
                            $"Nghỉ {range} · {approverDisplay} đã duyệt, chờ bước {nextStep.StepOrder}",
                            relatedUrl: WorkSchedules.ScheduleNotifyText.Link(leave.StartDate, leave.EndDate, "leaves"),
                            relatedEntityId: leave.Id, relatedEntityType: "Leave",
                            fromUserId: request.ApprovedByUserId, categoryCode: "approval", storeId: request.StoreId);
                    }
                    catch { }
                }
            }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "ApproveLeave failed for {LeaveId}, store {StoreId}", request.LeaveId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa ghi xong lần duyệt này. Tải lại danh sách xem trạng thái rồi duyệt lại nếu cần."));
        }
    }

    private async Task<AppResponse<bool>> FinalizeApprovalAsync(
        Leave leave,
        ApproveLeaveCommand request,
        CancellationToken cancellationToken)
    {
        var deduct = await annualLeaveBalance.TryApplyDeductionAsync(leave, cancellationToken);
        if (!deduct.IsSuccess)
            return AppResponse<bool>.Error(deduct.Message ?? "Không thể trừ phép năm.");

        leave.Status = LeaveStatus.Approved;
        leave.UpdatedAt = DateTime.UtcNow;
        await leaveRepository.UpdateAsync(leave, cancellationToken);
        await penaltySync.RunAsync(leave, request.StoreId, cancellationToken: cancellationToken);

        try
        {
            // Trước đây ~150 ký tự, thiếu «.» trước «Đã trừ»; số phép còn lại nằm cuối bị cắt trên banner.
            var daysUsed = leave.AnnualLeaveDaysDeducted;
            var balanceNote = daysUsed > 0
                ? $" · Trừ {daysUsed:0.##} ngày phép năm, còn {deduct.Data:0.##} ngày"
                : string.Empty;
            var behalf = await LeaveOwner.OnBehalfNameAsync(employeeRepository, leave, cancellationToken);
            await notificationService.CreateAndSendAsync(
                leave.EmployeeUserId, NotificationType.Success,
                "Đơn nghỉ phép đã duyệt",
                (behalf != null ? $"{behalf} · " : "") + $"Nghỉ {FormatRange(leave.StartDate, leave.EndDate)}{balanceNote}",
                relatedUrl: WorkSchedules.ScheduleNotifyText.Link(leave.StartDate, leave.EndDate, "leaves"),
                relatedEntityId: leave.Id, relatedEntityType: "Leave",
                fromUserId: request.ApprovedByUserId, categoryCode: "approval",
                storeId: request.StoreId);
        }
        catch { }

        return AppResponse<bool>.Success(true);
    }

    /// <summary>«12/11» (một ngày) hoặc «12/11–13/11».</summary>
    private static string FormatRange(DateTime start, DateTime end) =>
        start.Date == end.Date ? $"{start:dd/MM}" : $"{start:dd/MM}–{end:dd/MM}";
}
