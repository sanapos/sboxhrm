using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.DTOs.Leaves;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Leaves;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Commands.Leaves.CreateLeave;

public class CreateLeaveHandler(
    IRepository<Leave> leaveRepository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    IRepository<LeaveApprovalRecord> approvalRecordRepository,
    IRepository<Employee> employeeRepository,
    IRepository<AppSettings> appSettingsRepository,
    UserManager<ApplicationUser> userManager,
    ISystemNotificationService notificationService,
    IAnnualLeaveBalanceService annualLeaveBalance,
    ILogger<CreateLeaveHandler> logger,
    INotificationTargetResolver targetResolver,
    ILeavePenaltySync penaltySync,
    DbContext dbContext
    ) : ICommandHandler<CreateLeaveCommand, AppResponse<LeaveDto>>
{
    public async Task<AppResponse<LeaveDto>> Handle(CreateLeaveCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var legalError = LeaveLegalDefaults.Validate(
                request.Type,
                LeaveLegalDefaults.ResolveSickLeaveMode(request.Type, request.SickLeaveMode),
                request.BhxhDocumentNote);
            if (legalError != null)
                return AppResponse<LeaveDto>.Error(legalError);

            if (request.StartDate > request.EndDate)
            {
                return AppResponse<LeaveDto>.Error("Ngày bắt đầu phải trước ngày kết thúc");
            }

            if (request.ShiftId == Guid.Empty)
            {
                return AppResponse<LeaveDto>.Error("Vui lòng chọn ca làm việc");
            }

            var shiftTemplate = await shiftTemplateRepository.GetSingleAsync(
                filter: s => s.Id == request.ShiftId && s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (shiftTemplate == null)
            {
                return AppResponse<LeaveDto>.Error("Ca làm việc không hợp lệ hoặc không tồn tại");
            }
            if (!shiftTemplate.IsActive)
            {
                return AppResponse<LeaveDto>.Error("Ca làm việc đã bị vô hiệu hóa, không thể tạo đơn nghỉ phép");
            }

            var shiftIds = request.ShiftIds != null && request.ShiftIds.Count > 0
                ? new List<Guid>(request.ShiftIds)
                : new List<Guid> { shiftTemplate.Id };

            // Nhân viên tự gửi đơn: app chỉ gửi EmployeeId khi quản lý tạo hộ → đơn thiếu EmployeeId,
            // màn Nghỉ phép (lọc theo chi nhánh qua EmployeeId) không hiện đơn của chính họ.
            var owner = request.EmployeeId is Guid ownerId
                ? await employeeRepository.GetSingleAsync(
                    e => e.Id == ownerId && e.StoreId == request.StoreId, cancellationToken: cancellationToken)
                : await employeeRepository.GetSingleAsync(
                    e => e.ApplicationUserId == request.EmployeeUserId && e.StoreId == request.StoreId,
                    cancellationToken: cancellationToken);
            if (request.EmployeeId.HasValue && owner == null)
                return AppResponse<LeaveDto>.Error("Không tìm thấy nhân viên của đơn nghỉ");
            var employeeId = owner?.Id;
            // Nhân viên có tài khoản thì đơn mang đúng tài khoản của họ (nhận thông báo, xem được trong «Đơn của tôi»).
            if (owner?.ApplicationUserId is Guid ownerUser && ownerUser != request.EmployeeUserId)
                request = request with { EmployeeUserId = ownerUser };
            var ownerIds = employeeId.HasValue ? new List<Guid> { employeeId.Value } : [];
            // Tạo hộ người không có tài khoản: EmployeeUserId là người tạo — không so đơn cũ theo tài khoản đó.
            var ownerUsers = owner == null || owner.ApplicationUserId.HasValue ? new List<Guid> { request.EmployeeUserId } : [];

            var dayFrom = request.StartDate.Date;
            var dayTo = request.EndDate.Date.AddDays(1);
            var overlapping = await leaveRepository.GetAllAsync(
                filter: l => (l.EmployeeId != null ? ownerIds.Contains(l.EmployeeId.Value) : ownerUsers.Contains(l.EmployeeUserId)) &&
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
                    "Đã có đơn nghỉ phép trùng ngày và ca trong khoảng thời gian này. " +
                    "Vui lòng chọn ngày/ca khác hoặc hủy đơn cũ.");
            }

            // Read approval levels from settings
            int totalLevels = 1;
            try
            {
                var setting = await appSettingsRepository.GetSingleAsync(
                    s => s.StoreId == request.StoreId && s.Key == "leave_approval_levels",
                    cancellationToken: cancellationToken);
                if (setting != null && int.TryParse(setting.Value, out var lvl) && lvl >= 1)
                    totalLevels = lvl;
            }
            catch { /* fallback to 1 */ }

            logger.LogWarning("[CreateLeave] request.ShiftIds={ReqShiftIds}, resolved shiftIds={ShiftIds}",
                request.ShiftIds != null ? string.Join(",", request.ShiftIds) : "null",
                string.Join(",", shiftIds));

            var leave = new Leave
            {
                EmployeeUserId = request.EmployeeUserId,
                ManagerId = request.ManagerId,
                Type = request.Type,
                ShiftId = shiftTemplate.Id,
                ShiftIds = shiftIds,
                StartDate = request.StartDate,
                EndDate = request.EndDate,
                IsHalfShift = request.IsHalfShift,
                Reason = request.Reason ?? string.Empty,
                Status = LeaveStatus.Pending,
                StoreId = request.StoreId,
                ReplacementEmployeeId = request.ReplacementEmployeeId,
                EmployeeId = employeeId,
                TotalApprovalLevels = totalLevels,
                CurrentApprovalStep = 0,
                CountAsWork = request.CountAsWork,
                BhxhDocumentNote = string.IsNullOrWhiteSpace(request.BhxhDocumentNote)
                    ? null
                    : request.BhxhDocumentNote.Trim(),
            };
            LeaveLegalDefaults.Apply(leave, request.SickLeaveMode);

            // Phép năm: không cho gửi đơn vượt số phép còn có thể xin.
            var annualError = await annualLeaveBalance.CheckRequestAsync(leave, cancellationToken);
            if (annualError != null)
                return AppResponse<LeaveDto>.Error(annualError);

            logger.LogWarning("[CreateLeave] Before AddAsync: leave.ShiftIds.Count={Count}, values={Values}",
                leave.ShiftIds.Count, string.Join(",", leave.ShiftIds));

            var createdLeave = await leaveRepository.AddAsync(leave, cancellationToken);

            // Force update ShiftIds via raw SQL (workaround for EF Core/Npgsql array issue)
            if (shiftIds.Count > 0)
            {
                var shiftIdsArray = shiftIds.ToArray();
                await dbContext.Database.ExecuteSqlRawAsync(
                    @"UPDATE ""Leaves"" SET ""ShiftIds"" = {0} WHERE ""Id"" = {1}",
                    shiftIdsArray, createdLeave.Id);
                logger.LogWarning("[CreateLeave] Raw SQL updated ShiftIds for LeaveId={LeaveId} with {Count} shifts",
                    createdLeave.Id, shiftIdsArray.Length);
            }

            // Các cấp duyệt: quản lý trực tiếp còn hoạt động → trưởng phòng → quản lý chi nhánh → chủ.
            var route = await targetResolver.RouteAsync(new RequestRouteQuery(
                request.StoreId, employeeId, request.EmployeeUserId, totalLevels, ["Leave"], DepartmentFillsLevels: true),
                cancellationToken);
            var approvalRecords = route.Steps.Select(step => new LeaveApprovalRecord
            {
                StepOrder = step.Order,
                StepName = step.Name,
                AssignedUserId = step.AssignedUserId,
                AssignedUserName = step.AssignedUserName,
                Status = ApprovalStatus.Pending,
            }).ToList();

            foreach (var record in approvalRecords)
            {
                record.LeaveId = createdLeave.Id;
                record.StoreId = request.StoreId;
                await approvalRecordRepository.AddAsync(record, cancellationToken);
            }

            if (request.AutoApprove)
            {
                var deduct = await annualLeaveBalance.TryApplyDeductionAsync(
                    createdLeave, cancellationToken);
                if (!deduct.IsSuccess)
                    return AppResponse<LeaveDto>.Error(deduct.Message ?? "Không thể trừ phép năm.");

                createdLeave.Status = LeaveStatus.Approved;
                createdLeave.CurrentApprovalStep = totalLevels;
                createdLeave.UpdatedAt = DateTime.UtcNow;
                await leaveRepository.UpdateAsync(createdLeave, cancellationToken);

                var savedRecords = (await approvalRecordRepository.GetAllAsync(
                    filter: r => r.LeaveId == createdLeave.Id,
                    cancellationToken: cancellationToken)).ToList();
                foreach (var record in savedRecords)
                {
                    record.Status = ApprovalStatus.Approved;
                    record.ActionDate = DateTime.UtcNow;
                    record.Note = "Duyệt luôn khi tạo";
                    await approvalRecordRepository.UpdateAsync(record, cancellationToken);
                }
                await penaltySync.RunAsync(createdLeave, request.StoreId, cancellationToken: cancellationToken);
            }

            var leaveDto = createdLeave.Adapt<LeaveDto>();

            // Báo người duyệt, quản lý cấp trên, chủ và giám đốc.
            try
            {
                var allApproverIds = route.Everyone;

                if (!request.AutoApprove && allApproverIds.Any())
                {
                    var employeeUser = await userManager.FindByIdAsync(request.EmployeeUserId.ToString());
                    var employeeName = await LeaveOwner.OnBehalfNameAsync(employeeRepository, createdLeave, cancellationToken) is { } behalf
                        ? behalf
                        : employeeUser != null
                        ? $"{employeeUser.LastName} {employeeUser.FirstName}".Trim()
                        : "Nhân viên";
                    if (string.IsNullOrWhiteSpace(employeeName))
                        employeeName = employeeUser?.UserName ?? "Nhân viên";

                    // Người duyệt cần biết loại nghỉ + lý do; «(n cấp duyệt)» thừa với họ.
                    var range = request.StartDate.Date == request.EndDate.Date
                        ? $"{request.StartDate:dd/MM}"
                        : $"{request.StartDate:dd/MM}–{request.EndDate:dd/MM}";
                    var reason = (request.Reason ?? string.Empty).Trim();
                    if (reason.Length > 40) reason = reason[..40].TrimEnd() + "…";
                    await notificationService.CreateAndSendToUsersAsync(
                        allApproverIds, NotificationType.ApprovalRequired,
                        "Đơn nghỉ phép mới",
                        $"{employeeName} xin nghỉ {range} · {LeaveTypeLabel(request.Type)}" +
                        (reason.Length > 0 ? $" · Lý do: {reason}" : ""),
                        relatedEntityId: createdLeave.Id, relatedEntityType: "Leave",
                        fromUserId: request.EmployeeUserId, categoryCode: "leave", storeId: request.StoreId);
                }
            }
            catch { /* Notification failure should not affect main operation */ }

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

    private static string LeaveTypeLabel(LeaveType type) => type switch
    {
        LeaveType.AnnualLeave => "Phép năm",
        LeaveType.Holiday => "Nghỉ lễ",
        LeaveType.PersonalPaid => "Việc riêng có lương",
        LeaveType.PersonalUnpaid => "Nghỉ không lương",
        LeaveType.SickLeave => "Nghỉ ốm",
        LeaveType.MaternityLeave => "Thai sản",
        LeaveType.CompensatoryLeave => "Nghỉ bù",
        LeaveType.LongTermLeave => "Nghỉ dài hạn",
        _ => "Nghỉ",
    };
}
