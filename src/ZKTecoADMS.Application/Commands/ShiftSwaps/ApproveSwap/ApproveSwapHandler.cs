using ScheduleNotifyText = ZKTecoADMS.Application.Commands.WorkSchedules.ScheduleNotifyText;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.ShiftSwaps.ApproveSwap;

public class ApproveSwapHandler(
    IRepository<ShiftSwapRequest> shiftSwapRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    IRepository<ShiftStaffingQuota> quotaRepository,
    ISystemNotificationService notificationService,
    IRepository<Leave> leaveRepository,
    ILogger<ApproveSwapHandler> logger
) : ICommandHandler<ApproveSwapCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(
        ApproveSwapCommand request,
        CancellationToken cancellationToken)
    {
        try
        {
            var swapRequest = await shiftSwapRepository.GetSingleAsync(
                filter: r => r.Id == request.SwapRequestId && r.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (swapRequest == null)
                return AppResponse<bool>.Error("Yêu cầu đổi ca không tồn tại");

            if (swapRequest.Status != ShiftSwapStatus.TargetAccepted)
                return AppResponse<bool>.Error("Yêu cầu đổi ca chưa được đồng nghiệp chấp nhận");

            if (request.ManagerId == swapRequest.RequesterUserId || request.ManagerId == swapRequest.TargetUserId)
                return AppResponse<bool>.Error("Bạn là một bên của yêu cầu đổi ca này nên không thể tự duyệt");

            if (request.Approve)
            {
                var vnToday = DateTime.UtcNow.AddHours(7).Date;
                if (swapRequest.RequesterDate.Date < vnToday || swapRequest.TargetDate.Date < vnToday)
                    return AppResponse<bool>.Error("Ca đổi đã qua ngày, không thể duyệt — hãy từ chối yêu cầu này");

                var swapped = await SwapWorkSchedules(swapRequest, cancellationToken);
                if (!swapped.IsSuccess)
                    return swapped;

                swapRequest.Status = ShiftSwapStatus.Approved;
                swapRequest.ApprovedByManagerId = request.ManagerId;
                swapRequest.ManagerApprovalDate = DateTime.UtcNow;
                swapRequest.Note = request.Note;
            }
            else
            {
                swapRequest.Status = ShiftSwapStatus.RejectedByManager;
                swapRequest.RejectionReason = request.RejectionReason;
                swapRequest.ApprovedByManagerId = request.ManagerId;
                swapRequest.ManagerApprovalDate = DateTime.UtcNow;
            }

            swapRequest.UpdatedAt = DateTime.UtcNow;
            await shiftSwapRepository.UpdateAsync(swapRequest, cancellationToken);

            try
            {
                // Mỗi bên một câu, theo góc nhìn của mình (trước đây người được đổi cũng nhận «Yêu cầu đổi ca của bạn…»).
                // Người gửi = quản lý → formatter thêm «Lê Thị Hoa: » trước body.
                // Duyệt:    «Đổi ca với Trần Thị Bình đã duyệt» / «Bạn chuyển sang Ca Chiều 14/11, thay cho Ca Sáng 12/11»
                // Từ chối:  «Đổi ca với Trần Thị Bình bị từ chối» / «Bạn giữ Ca Sáng 12/11 như cũ · Lý do: Đủ người»
                var info = await shiftSwapRepository.GetSingleAsync(
                    r => r.Id == swapRequest.Id,
                    includeProperties: [
                        nameof(ShiftSwapRequest.RequesterUser), nameof(ShiftSwapRequest.TargetUser),
                        nameof(ShiftSwapRequest.RequesterShift), nameof(ShiftSwapRequest.TargetShift)
                    ],
                    cancellationToken: cancellationToken);
                var requesterSlot = ScheduleNotifyText.ShiftOnDay(info?.RequesterShift, swapRequest.RequesterDate);
                var targetSlot = ScheduleNotifyText.ShiftOnDay(info?.TargetShift, swapRequest.TargetDate);
                var requesterName = NotificationPushFormatter.FormatUserDisplayName(info?.RequesterUser);
                var targetName = NotificationPushFormatter.FormatUserDisplayName(info?.TargetUser);
                var reason = request.RejectionReason?.Trim();
                var notifType = request.Approve ? NotificationType.Success : NotificationType.Warning;
                var result = request.Approve ? "đã duyệt" : "bị từ chối";

                string Title(string otherName) => string.IsNullOrWhiteSpace(otherName)
                    ? $"Đổi ca {result}"
                    : $"Đổi ca với {otherName} {result}";
                string Body(string mySlot, string theirSlot) => request.Approve
                    ? $"Bạn chuyển sang {theirSlot}, thay cho {mySlot}"
                    : string.IsNullOrEmpty(reason)
                        ? $"Bạn giữ {mySlot} như cũ"
                        : $"Bạn giữ {mySlot} như cũ · Lý do: {reason}";
                // Duyệt → ngày của ca mới nhận; từ chối → ngày của ca đang giữ.
                string Link(DateTime mine, DateTime theirs) => ScheduleNotifyText.Link(request.Approve ? theirs : mine);

                await notificationService.CreateAndSendAsync(
                    swapRequest.RequesterUserId, notifType,
                    Title(targetName), Body(requesterSlot, targetSlot),
                    relatedUrl: Link(swapRequest.RequesterDate, swapRequest.TargetDate),
                    relatedEntityId: swapRequest.Id, relatedEntityType: "ShiftSwap",
                    fromUserId: request.ManagerId, categoryCode: "shift", storeId: request.StoreId);
                await notificationService.CreateAndSendAsync(
                    swapRequest.TargetUserId, notifType,
                    Title(requesterName), Body(targetSlot, requesterSlot),
                    relatedUrl: Link(swapRequest.TargetDate, swapRequest.RequesterDate),
                    relatedEntityId: swapRequest.Id, relatedEntityType: "ShiftSwap",
                    fromUserId: request.ManagerId, categoryCode: "shift", storeId: request.StoreId);
            }
            catch { }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "ApproveSwap failed for {SwapRequestId}, store {StoreId}", request.SwapRequestId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa ghi xong lần duyệt này. Tải lại danh sách xem trạng thái rồi duyệt lại nếu cần."));
        }
    }

    private async Task<AppResponse<bool>> SwapWorkSchedules(
        ShiftSwapRequest swapRequest,
        CancellationToken cancellationToken)
    {
        var requesterEmployee = await ShiftSwapScheduleHelper.FindEmployeeByUserAsync(
            employeeRepository, swapRequest.StoreId, swapRequest.RequesterUserId, cancellationToken);
        var targetEmployee = await ShiftSwapScheduleHelper.FindEmployeeByUserAsync(
            employeeRepository, swapRequest.StoreId, swapRequest.TargetUserId, cancellationToken);

        if (requesterEmployee == null || targetEmployee == null)
            return AppResponse<bool>.Error("Không tìm thấy hồ sơ nhân viên để hoán đổi lịch");

        if (await ShiftSwapScheduleHelper.EligibilityErrorAsync(leaveRepository, swapRequest.StoreId,
                requesterEmployee, swapRequest.TargetDate, swapRequest.TargetShiftId,
                targetEmployee, swapRequest.RequesterDate, swapRequest.RequesterShiftId, cancellationToken) is { } notEligible)
            return AppResponse<bool>.Error(notEligible);

        var requesterSchedule = await ShiftSwapScheduleHelper.FindAssignedShiftAsync(
            workScheduleRepository, swapRequest.StoreId, requesterEmployee.Id,
            swapRequest.RequesterDate, swapRequest.RequesterShiftId, cancellationToken);
        var targetSchedule = await ShiftSwapScheduleHelper.FindAssignedShiftAsync(
            workScheduleRepository, swapRequest.StoreId, targetEmployee.Id,
            swapRequest.TargetDate, swapRequest.TargetShiftId, cancellationToken);

        if (requesterSchedule == null || targetSchedule == null)
            return AppResponse<bool>.Error(
                "Không hoán đổi được: một trong hai người không còn ca đã xếp trên lịch");

        var requesterAlreadyHasTarget = await ShiftSwapScheduleHelper.FindAssignedShiftAsync(
            workScheduleRepository, swapRequest.StoreId, requesterEmployee.Id,
            swapRequest.TargetDate, swapRequest.TargetShiftId, cancellationToken);
        if (requesterAlreadyHasTarget != null && requesterAlreadyHasTarget.Id != requesterSchedule.Id)
            return AppResponse<bool>.Error("Người yêu cầu đã có ca đích trong ngày đó");

        var targetAlreadyHasRequester = await ShiftSwapScheduleHelper.FindAssignedShiftAsync(
            workScheduleRepository, swapRequest.StoreId, targetEmployee.Id,
            swapRequest.RequesterDate, swapRequest.RequesterShiftId, cancellationToken);
        if (targetAlreadyHasRequester != null && targetAlreadyHasRequester.Id != targetSchedule.Id)
            return AppResponse<bool>.Error("Đồng nghiệp đã có ca của người yêu cầu trong ngày đó");

        var quotaError = await ScheduleStaffingQuotaHelper.GetSwapQuotaMessageAsync(
            quotaRepository, workScheduleRepository, requesterEmployee, targetEmployee,
            swapRequest.RequesterDate, swapRequest.RequesterShiftId,
            swapRequest.TargetDate, swapRequest.TargetShiftId, swapRequest.StoreId, cancellationToken);
        if (quotaError != null)
            return AppResponse<bool>.Error(quotaError);

        // Ca mới không được chồng giờ với ca khác người đó đã có (VD đổi lấy ca Chiều 13–21h trong khi đã có ca Tối
        // 17–22h cùng ngày → một người hai ca cùng lúc, chấm công / lương tính đôi).
        var overlapError = await OverlapErrorAsync(requesterEmployee.Id, requesterSchedule.Id,
                               swapRequest.TargetDate, swapRequest.TargetShiftId, "Người yêu cầu", swapRequest.StoreId, cancellationToken)
                           ?? await OverlapErrorAsync(targetEmployee.Id, targetSchedule.Id,
                               swapRequest.RequesterDate, swapRequest.RequesterShiftId, "Đồng nghiệp", swapRequest.StoreId, cancellationToken);
        if (overlapError != null)
            return AppResponse<bool>.Error(overlapError);

        // Giờ ghi đè (StartTime/EndTime) thuộc ca cũ → bỏ để ca mới dùng giờ của mẫu ca.
        requesterSchedule.Date = swapRequest.TargetDate.Date;
        requesterSchedule.ShiftId = swapRequest.TargetShiftId;
        requesterSchedule.StartTime = null;
        requesterSchedule.EndTime = null;
        requesterSchedule.UpdatedAt = DateTime.UtcNow;
        targetSchedule.Date = swapRequest.RequesterDate.Date;
        targetSchedule.ShiftId = swapRequest.RequesterShiftId;
        targetSchedule.StartTime = null;
        targetSchedule.EndTime = null;
        targetSchedule.UpdatedAt = DateTime.UtcNow;
        // Một lần SaveChanges — không còn cảnh một người đổi được, người kia không.
        await workScheduleRepository.UpdateRangeAsync([requesterSchedule, targetSchedule], cancellationToken);
        await SettleDayOffAsync(swapRequest.StoreId, requesterEmployee.Id, swapRequest.TargetDate, swapRequest.RequesterDate, cancellationToken);
        await SettleDayOffAsync(swapRequest.StoreId, targetEmployee.Id, swapRequest.RequesterDate, swapRequest.TargetDate, cancellationToken);

        return AppResponse<bool>.Success(true);
    }

    /// <summary>
    /// Đổi ca khác ngày: ngày nhận ca có dòng «Nghỉ» thì chuyển dòng nghỉ sang ngày vừa nhường ca; ngày nhường ca không
    /// còn gì thì đánh dấu nghỉ — trước đây ngày nhận vừa nghỉ vừa có ca (không tính công), ngày nhường bị tính vắng.
    /// </summary>
    private async Task SettleDayOffAsync(Guid storeId, Guid employeeId, DateTime gained, DateTime given, CancellationToken ct)
    {
        var gain = gained.Date;
        var give = given.Date;
        if (gain == give) return;
        var gainEnd = gain.AddDays(1);
        var giveEnd = give.AddDays(1);
        var rows = (await workScheduleRepository.GetAllAsync(
            ws => ws.StoreId == storeId && ws.EmployeeUserId == employeeId
                  && ((ws.Date >= gain && ws.Date < gainEnd) || (ws.Date >= give && ws.Date < giveEnd)),
            cancellationToken: ct)).ToList();
        var offs = rows.Where(r => r.Date.Date == gain && r.IsDayOff).ToList();
        if (rows.All(r => r.Date.Date != give))
        {
            if (offs.Count > 0)
            {
                offs[0].Date = give;
                offs[0].UpdatedAt = DateTime.UtcNow;
                await workScheduleRepository.UpdateAsync(offs[0], ct);
                offs.RemoveAt(0);
            }
            else
                await workScheduleRepository.AddAsync(new WorkSchedule
                {
                    StoreId = storeId, EmployeeUserId = employeeId, Date = give, IsDayOff = true, Note = "Nghỉ do đổi ca",
                }, ct);
        }
        foreach (var off in offs)
            await workScheduleRepository.DeleteAsync(off, ct);
    }

    private static (DateTime Start, DateTime End)? Interval(DateTime day, TimeSpan? start, TimeSpan? end, ShiftTemplate? shift)
    {
        var st = start ?? shift?.StartTime;
        var et = end ?? shift?.EndTime;
        if (st == null || et == null) return null;
        var s = day.Date + st.Value;
        var e = day.Date + et.Value;
        if (e <= s) e = e.AddDays(1); // ca qua đêm
        return (s, e);
    }

    private async Task<string?> OverlapErrorAsync(
        Guid employeeId, Guid movingScheduleId, DateTime newDate, Guid newShiftId, string who,
        Guid storeId, CancellationToken ct)
    {
        var from = newDate.Date.AddDays(-1);
        var to = newDate.Date.AddDays(2);
        var others = await workScheduleRepository.GetAllAsync(
            ws => ws.StoreId == storeId && ws.EmployeeUserId == employeeId && !ws.IsDayOff
                  && ws.Date >= from && ws.Date < to && ws.Id != movingScheduleId,
            includeProperties: [nameof(WorkSchedule.Shift)],
            cancellationToken: ct);
        var template = others.FirstOrDefault(o => o.ShiftId == newShiftId)?.Shift;
        if (template == null)
        {
            var anyWithTemplate = await workScheduleRepository.GetAllAsync(
                ws => ws.StoreId == storeId && ws.ShiftId == newShiftId, includeProperties: [nameof(WorkSchedule.Shift)], take: 1, cancellationToken: ct);
            template = anyWithTemplate.FirstOrDefault()?.Shift;
        }
        var mine = Interval(newDate, null, null, template);
        if (mine == null) return null;
        foreach (var o in others)
        {
            var iv = Interval(o.Date, o.StartTime, o.EndTime, o.Shift);
            if (iv == null) continue;
            if (iv.Value.Start < mine.Value.End && mine.Value.Start < iv.Value.End)
                return $"{who} đã có ca {o.Shift?.Name ?? ""} {iv.Value.Start:HH:mm}–{iv.Value.End:HH:mm} ngày {o.Date:dd/MM} trùng giờ với ca sau khi đổi";
        }
        return null;
    }
}
