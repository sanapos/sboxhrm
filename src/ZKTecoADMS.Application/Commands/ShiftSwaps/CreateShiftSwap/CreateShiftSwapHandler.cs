using Microsoft.AspNetCore.Identity;
using ZKTecoADMS.Application.DTOs.ShiftSwaps;
using ScheduleNotifyText = ZKTecoADMS.Application.Commands.WorkSchedules.ScheduleNotifyText;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.ShiftSwaps.CreateShiftSwap;

public class CreateShiftSwapHandler(
    IRepository<ShiftSwapRequest> shiftSwapRepository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    IRepository<ShiftStaffingQuota> quotaRepository,
    UserManager<ApplicationUser> userManager,
    ISystemNotificationService notificationService,
    IRepository<Leave> leaveRepository,
    ILogger<CreateShiftSwapHandler> logger
) : ICommandHandler<CreateShiftSwapCommand, AppResponse<ShiftSwapRequestDto>>
{
    public async Task<AppResponse<ShiftSwapRequestDto>> Handle(
        CreateShiftSwapCommand request,
        CancellationToken cancellationToken)
    {
        try
        {
            // Validate requester and target are different
            if (request.RequesterUserId == request.TargetUserId)
            {
                return AppResponse<ShiftSwapRequestDto>.Error("Không thể đổi ca với chính mình");
            }

            // Không đổi ca đã qua (giờ Việt Nam)
            var vnToday = DateTime.UtcNow.AddHours(7).Date;
            if (request.RequesterDate.Date < vnToday || request.TargetDate.Date < vnToday)
                return AppResponse<ShiftSwapRequestDto>.Error("Không thể đổi ca của ngày đã qua");

            var requesterShift = await shiftTemplateRepository.GetSingleAsync(
                filter: s => s.Id == request.RequesterShiftId,
                cancellationToken: cancellationToken);
            if (requesterShift == null)
            {
                return AppResponse<ShiftSwapRequestDto>.Error("Ca làm việc của bạn không tồn tại");
            }

            var targetShift = await shiftTemplateRepository.GetSingleAsync(
                filter: s => s.Id == request.TargetShiftId,
                cancellationToken: cancellationToken);
            if (targetShift == null)
            {
                return AppResponse<ShiftSwapRequestDto>.Error("Ca làm việc muốn đổi không tồn tại");
            }

            var requesterEmployee = await ShiftSwapScheduleHelper.FindEmployeeByUserAsync(
                employeeRepository, request.StoreId, request.RequesterUserId, cancellationToken);
            var targetEmployee = await ShiftSwapScheduleHelper.FindEmployeeByUserAsync(
                employeeRepository, request.StoreId, request.TargetUserId, cancellationToken);
            if (requesterEmployee == null)
                return AppResponse<ShiftSwapRequestDto>.Error("Không tìm thấy hồ sơ nhân viên của bạn để đổi ca");
            if (targetEmployee == null)
                return AppResponse<ShiftSwapRequestDto>.Error("Không tìm thấy hồ sơ nhân viên muốn đổi ca");

            var requesterSchedule = await ShiftSwapScheduleHelper.FindAssignedShiftAsync(
                workScheduleRepository, request.StoreId, requesterEmployee.Id,
                request.RequesterDate, request.RequesterShiftId, cancellationToken);
            if (requesterSchedule == null)
                return AppResponse<ShiftSwapRequestDto>.Error(
                    $"Bạn chưa được xếp «{FormatShiftName(requesterShift)}» ngày {request.RequesterDate:dd/MM/yyyy}");

            var targetSchedule = await ShiftSwapScheduleHelper.FindAssignedShiftAsync(
                workScheduleRepository, request.StoreId, targetEmployee.Id,
                request.TargetDate, request.TargetShiftId, cancellationToken);
            if (targetSchedule == null)
                return AppResponse<ShiftSwapRequestDto>.Error(
                    $"Đồng nghiệp chưa được xếp «{FormatShiftName(targetShift)}» ngày {request.TargetDate:dd/MM/yyyy}");

            if (await ShiftSwapScheduleHelper.EligibilityErrorAsync(leaveRepository, request.StoreId,
                    requesterEmployee, request.TargetDate, request.TargetShiftId,
                    targetEmployee, request.RequesterDate, request.RequesterShiftId, cancellationToken) is { } notEligible)
                return AppResponse<ShiftSwapRequestDto>.Error(notEligible);

            var quotaError = await ScheduleStaffingQuotaHelper.GetSwapQuotaMessageAsync(
                quotaRepository, workScheduleRepository, requesterEmployee, targetEmployee,
                request.RequesterDate, request.RequesterShiftId,
                request.TargetDate, request.TargetShiftId, request.StoreId, cancellationToken);
            if (quotaError != null)
                return AppResponse<ShiftSwapRequestDto>.Error(quotaError);

            var reqDay = request.RequesterDate.Date;
            var tgtDay = request.TargetDate.Date;
            var reqDayEnd = reqDay.AddDays(1);
            var tgtDayEnd = tgtDay.AddDays(1);
            var existingRequest = await shiftSwapRepository.GetSingleAsync(
                filter: r => r.StoreId == request.StoreId
                    && r.RequesterUserId == request.RequesterUserId
                    && r.TargetUserId == request.TargetUserId
                    && r.RequesterDate >= reqDay && r.RequesterDate < reqDayEnd
                    && r.TargetDate >= tgtDay && r.TargetDate < tgtDayEnd
                    && (r.Status == ShiftSwapStatus.Pending || r.Status == ShiftSwapStatus.TargetAccepted),
                cancellationToken: cancellationToken);

            if (existingRequest != null)
            {
                return AppResponse<ShiftSwapRequestDto>.Error("Đã có yêu cầu đổi ca tương tự đang chờ xử lý");
            }

            // Get user names for response
            var requester = await userManager.FindByIdAsync(request.RequesterUserId.ToString());
            var target = await userManager.FindByIdAsync(request.TargetUserId.ToString());

            var swapRequest = new ShiftSwapRequest
            {
                Id = Guid.NewGuid(),
                StoreId = request.StoreId,
                RequesterUserId = request.RequesterUserId,
                TargetUserId = request.TargetUserId,
                RequesterDate = request.RequesterDate.Date,
                RequesterShiftId = request.RequesterShiftId,
                TargetDate = request.TargetDate.Date,
                TargetShiftId = request.TargetShiftId,
                Reason = request.Reason,
                Status = ShiftSwapStatus.Pending,
                TargetAccepted = false,
                IsActive = true,
                CreatedAt = DateTime.UtcNow
            };

            await shiftSwapRepository.AddAsync(swapRequest, cancellationToken);

            try
            {
                // «Nguyễn Văn An muốn đổi ca» / «Bạn nhận Ca Sáng 12/11, nhường Ca Chiều 14/11 · Chạm để trả lời»
                var requesterName = NotificationPushFormatter.FormatUserDisplayName(requester);
                var title = string.IsNullOrWhiteSpace(requesterName)
                    ? "Đồng nghiệp muốn đổi ca với bạn"
                    : $"{requesterName} muốn đổi ca";
                var body = $"Bạn nhận {ScheduleNotifyText.ShiftOnDay(requesterShift, request.RequesterDate)}, " +
                           $"nhường {ScheduleNotifyText.ShiftOnDay(targetShift, request.TargetDate)}";
                var reason = request.Reason?.Trim();
                body += string.IsNullOrEmpty(reason) ? " · Chạm để trả lời" : $" · Lý do: {reason}";
                await notificationService.CreateAndSendAsync(
                    request.TargetUserId, NotificationType.ApprovalRequired,
                    title,
                    body,
                    relatedUrl: ScheduleNotifyText.Link(request.RequesterDate), relatedEntityId: swapRequest.Id, relatedEntityType: "ShiftSwap",
                    fromUserId: request.RequesterUserId, categoryCode: "shift", storeId: request.StoreId);
            }
            catch { /* Notification failure should not affect main operation */ }

            var dto = new ShiftSwapRequestDto
            {
                Id = swapRequest.Id,
                StoreId = swapRequest.StoreId,
                RequesterUserId = swapRequest.RequesterUserId,
                RequesterName = requester != null ? $"{requester.LastName} {requester.FirstName}" : "N/A",
                RequesterDate = swapRequest.RequesterDate,
                RequesterShiftId = swapRequest.RequesterShiftId,
                RequesterShiftName = FormatShiftName(requesterShift),
                TargetUserId = swapRequest.TargetUserId,
                TargetName = target != null ? $"{target.LastName} {target.FirstName}" : "N/A",
                TargetDate = swapRequest.TargetDate,
                TargetShiftId = swapRequest.TargetShiftId,
                TargetShiftName = FormatShiftName(targetShift),
                Reason = swapRequest.Reason,
                Status = swapRequest.Status,
                StatusText = GetStatusText(swapRequest.Status),
                TargetAccepted = swapRequest.TargetAccepted,
                CreatedAt = swapRequest.CreatedAt
            };

            return AppResponse<ShiftSwapRequestDto>.Success(dto);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreateShiftSwap failed for {RequesterUserId}, store {StoreId}", request.RequesterUserId, request.StoreId);
            return AppResponse<ShiftSwapRequestDto>.Error(UserErrorText.For(ex, "Máy chủ chưa gửi xong yêu cầu đổi ca. Tải lại danh sách, chưa thấy yêu cầu thì gửi lại."));
        }
    }

    private static string GetStatusText(ShiftSwapStatus status)
    {
        return status switch
        {
            ShiftSwapStatus.Pending => "Chờ xác nhận",
            ShiftSwapStatus.TargetAccepted => "Chờ quản lý duyệt",
            ShiftSwapStatus.Approved => "Đã duyệt",
            ShiftSwapStatus.RejectedByTarget => "Đồng nghiệp từ chối",
            ShiftSwapStatus.RejectedByManager => "Quản lý từ chối",
            ShiftSwapStatus.Cancelled => "Đã hủy",
            _ => "Không xác định"
        };
    }

    private static string FormatShiftName(ShiftTemplate shift)
    {
        if (!string.IsNullOrWhiteSpace(shift.Name))
            return shift.Name;
        return $"{shift.StartTime:hh\\:mm} - {shift.EndTime:hh\\:mm}";
    }
}
