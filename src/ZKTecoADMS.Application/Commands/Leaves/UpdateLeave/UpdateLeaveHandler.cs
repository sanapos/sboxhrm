using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.Leaves;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Leaves;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Commands.Leaves.UpdateLeave;

public class UpdateLeaveHandler(
    IRepository<Leave> leaveRepository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    DbContext dbContext,
    ISystemNotificationService notificationService,
    INotificationTargetResolver targetResolver,
    IAnnualLeaveBalanceService annualLeaveBalance
    ) : ICommandHandler<UpdateLeaveCommand, AppResponse<LeaveDto>>
{
    public async Task<AppResponse<LeaveDto>> Handle(UpdateLeaveCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var leave = await leaveRepository.GetSingleAsync(
                filter: l => l.Id == request.LeaveId && l.StoreId == request.StoreId,
                includeProperties: [nameof(Leave.EmployeeUser)],
                cancellationToken: cancellationToken);
            if (leave == null)
            {
                return AppResponse<LeaveDto>.Error("Đơn nghỉ phép không tồn tại");
            }

            // Permission check: Regular users can only edit their own pending leaves
            if (!request.IsManager)
            {
                if (leave.EmployeeUserId != request.CurrentUserId)
                {
                    return AppResponse<LeaveDto>.Error("Bạn chỉ có thể sửa đơn nghỉ phép của mình");
                }

                if (leave.Status != LeaveStatus.Pending)
                {
                    return AppResponse<LeaveDto>.Error("Chỉ có thể sửa đơn đang chờ duyệt");
                }
            }
            // Managers can edit any leave regardless of status

            var sickMode = request.SickLeaveMode ?? leave.SickLeaveMode;
            var legalError = LeaveLegalDefaults.Validate(request.Type, sickMode, request.BhxhDocumentNote);
            if (legalError != null)
                return AppResponse<LeaveDto>.Error(legalError);

            if (request.StartDate > request.EndDate)
                return AppResponse<LeaveDto>.Error("Ngày bắt đầu phải trước ngày kết thúc");

            if (request.ShiftId == Guid.Empty)
            {
                return AppResponse<LeaveDto>.Error("Vui lòng chọn ca làm việc");
            }

            // Validate the new shift template
            var shiftTemplate = await shiftTemplateRepository.GetSingleAsync(
                filter: s => s.Id == request.ShiftId && s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (shiftTemplate == null)
            {
                return AppResponse<LeaveDto>.Error("Ca làm việc không hợp lệ hoặc không tồn tại");
            }

            if (!shiftTemplate.IsActive)
            {
                return AppResponse<LeaveDto>.Error("Ca làm việc đã bị vô hiệu hóa");
            }

            var shiftIds = request.ShiftIds != null && request.ShiftIds.Count > 0
                ? new List<Guid>(request.ShiftIds)
                : new List<Guid> { shiftTemplate.Id };

            var dayFrom = request.StartDate.Date;
            var dayTo = request.EndDate.Date.AddDays(1);
            var overlapping = await leaveRepository.GetAllAsync(
                filter: l => l.Id != leave.Id &&
                             l.EmployeeUserId == leave.EmployeeUserId &&
                             l.StoreId == request.StoreId &&
                             l.Status != LeaveStatus.Rejected && l.Status != LeaveStatus.Cancelled && // đơn đã huỷ không chặn đơn mới
                             // So theo NGÀY: đơn lưu kèm giờ lúc tạo (vd 19:31 và 22:04 cùng ngày) vẫn là trùng.
                             l.StartDate < dayTo &&
                             l.EndDate >= dayFrom,
                cancellationToken: cancellationToken);

            if (overlapping != null && overlapping.Any(l =>
                    LeaveShiftOverlap.ConflictsWith(l, request.StartDate, request.EndDate, shiftIds)))
            {
                return AppResponse<LeaveDto>.Error(
                    "Đã có đơn nghỉ phép trùng ngày và ca trong khoảng thời gian này.");
            }

            var wasApproved = leave.Status == LeaveStatus.Approved;
            var hadBalanceApplied = leave.AnnualBalanceApplied;

            // Update leave properties
            leave.ShiftId = shiftTemplate.Id;
            leave.ShiftIds = shiftIds;
            leave.StartDate = request.StartDate;
            leave.EndDate = request.EndDate;
            leave.Type = request.Type;
            leave.IsHalfShift = request.IsHalfShift;
            leave.Reason = request.Reason;
            leave.ReplacementEmployeeId = request.ReplacementEmployeeId;
            // App không gửi EmployeeId khi sửa đơn → trước đây xóa mất nhân viên của đơn: đơn tạo hộ nhân viên không có
            // tài khoản (EmployeeUserId = người tạo) chuyển phép năm / ngày nghỉ sang chính quản lý.
            if (request.EmployeeId.HasValue) leave.EmployeeId = request.EmployeeId;
            leave.UpdatedAt = DateTime.UtcNow;

            // Managers can update status
            if (request.IsManager && request.Status.HasValue)
            {
                leave.Status = request.Status.Value;
            }

            if (request.IsManager && request.CountAsWork.HasValue)
            {
                leave.CountAsWork = request.CountAsWork.Value;
            }

            if (request.BhxhDocumentNote != null)
            {
                leave.BhxhDocumentNote = string.IsNullOrWhiteSpace(request.BhxhDocumentNote)
                    ? null
                    : request.BhxhDocumentNote.Trim();
            }

            LeaveLegalDefaults.Apply(leave, request.SickLeaveMode);

            if (wasApproved && hadBalanceApplied)
                await annualLeaveBalance.RestoreAsync(leave, cancellationToken);

            await leaveRepository.UpdateAsync(leave, cancellationToken);

            if (leave.Status == LeaveStatus.Approved)
            {
                var deduct = await annualLeaveBalance.TryApplyDeductionAsync(
                    leave, cancellationToken);
                if (!deduct.IsSuccess)
                {
                    // Đơn đã lưu ngày mới + phép cũ đã hoàn lại: không để «Đã duyệt» mà không trừ phép → về chờ duyệt.
                    leave.Status = LeaveStatus.Pending;
                    await leaveRepository.UpdateAsync(leave, cancellationToken);
                    return AppResponse<LeaveDto>.Error(
                        (deduct.Message ?? "Không thể trừ phép năm.") + " Đơn đã chuyển về chờ duyệt.");
                }
                await leaveRepository.UpdateAsync(leave, cancellationToken);
            }

            // Force update ShiftIds via raw SQL (workaround for EF Core/Npgsql array issue)
            if (shiftIds.Count > 0)
            {
                var shiftIdsArray = shiftIds.ToArray();
                await dbContext.Database.ExecuteSqlRawAsync(
                    @"UPDATE ""Leaves"" SET ""ShiftIds"" = {0} WHERE ""Id"" = {1}",
                    shiftIdsArray, leave.Id);
            }
            
            var leaveDto = leave.Adapt<LeaveDto>();

            // Notify per the org chart so managers/admins in the chain stay in the loop.
            // - Manager edited it: notify the employee + admin chain (so other approvers know)
            // - Employee edited it: notify dept managers (2 levels) + admins
            try
            {
                // Không viết «Quản lý đã… / Nhân viên đã…»: formatter đã thêm tên người gửi ở đầu body.
                var dateRange = leave.StartDate.Date == leave.EndDate.Date
                    ? $"{leave.StartDate:dd/MM}"
                    : $"{leave.StartDate:dd/MM}–{leave.EndDate:dd/MM}";
                var employeeName = NotificationPushFormatter.FormatUserDisplayName(leave.EmployeeUser);
                if (string.IsNullOrWhiteSpace(employeeName)) employeeName = "Nhân viên";
                // Đơn tạo hộ mang tài khoản người tạo → tìm quản lý theo nhân viên của đơn.
                var managers = (await targetResolver.RouteAsync(new RequestRouteQuery(
                        request.StoreId, leave.EmployeeId, leave.EmployeeUserId, ApproveModules: ["Leave"]), cancellationToken))
                    .Everyone.Where(id => id != request.CurrentUserId).ToList();
                if (request.IsManager && leave.EmployeeUserId != request.CurrentUserId)
                {
                    var targets = managers.Append(leave.EmployeeUserId).Distinct().ToList();

                    // NV nhận «đơn của bạn», quản lý khác nhận kèm tên NV (trước đây cùng một câu, không biết đơn của ai).
                    if (targets.Contains(leave.EmployeeUserId))
                    {
                        await notificationService.CreateAndSendAsync(
                            leave.EmployeeUserId, NotificationType.Info,
                            "Đơn nghỉ phép đã được sửa",
                            $"Đơn nghỉ của bạn nay là {dateRange}",
                            relatedUrl: WorkSchedules.ScheduleNotifyText.Link(leave.StartDate, leave.EndDate, "leaves"),
                            relatedEntityId: leave.Id, relatedEntityType: "Leave",
                            fromUserId: request.CurrentUserId, categoryCode: "leave", storeId: request.StoreId);
                    }

                    var managerTargets = targets.Where(id => id != leave.EmployeeUserId).ToList();
                    if (managerTargets.Count > 0)
                    {
                        await notificationService.CreateAndSendToUsersAsync(
                            managerTargets, NotificationType.Info,
                            "Đơn nghỉ phép đã được sửa",
                            $"Đơn nghỉ của {employeeName} nay là {dateRange}",
                            relatedEntityId: leave.Id, relatedEntityType: "Leave",
                            fromUserId: request.CurrentUserId, categoryCode: "leave", storeId: request.StoreId);
                    }
                }
                else if (!request.IsManager)
                {
                    if (managers.Count > 0)
                    {
                        await notificationService.CreateAndSendToUsersAsync(
                            managers, NotificationType.Info,
                            "Đơn nghỉ phép đã được sửa",
                            $"{employeeName} sửa đơn nghỉ, nay là {dateRange} · Cần kiểm tra lại",
                            relatedEntityId: leave.Id, relatedEntityType: "Leave",
                            fromUserId: request.CurrentUserId, categoryCode: "leave", storeId: request.StoreId);
                    }
                }
            }
            catch { /* notification is best-effort */ }

            return AppResponse<LeaveDto>.Success(leaveDto);
        }
        catch (ArgumentException ex)
        {
            return AppResponse<LeaveDto>.Error(ex.Message);
        }
        catch (InvalidOperationException ex)
        {
            return AppResponse<LeaveDto>.Error(ex.Message);
        }
    }
}
