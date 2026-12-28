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
    IRepository<Department> departmentRepository,
    IRepository<AppSettings> appSettingsRepository,
    UserManager<ApplicationUser> userManager,
    ISystemNotificationService notificationService,
    IAnnualLeaveBalanceService annualLeaveBalance,
    ILogger<CreateLeaveHandler> logger,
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

            // Build approval chain
            var approvalRecords = await BuildApprovalChainAsync(
                owner, request.EmployeeUserId, request.ManagerId, request.StoreId, totalLevels, cancellationToken);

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

            // Notify all approvers + Admin in the chain
            try
            {
                var allApproverIds = approvalRecords
                    .Where(r => r.AssignedUserId.HasValue)
                    .Select(r => r.AssignedUserId!.Value)
                    .Distinct()
                    .ToList();

                // Always notify Admin users (so they see all leave requests)
                var adminUsers = await userManager.Users
                    .Where(u => u.IsActive && (u.Role == "Admin" || u.Role == "SuperAdmin") && u.StoreId == request.StoreId && u.Id != request.EmployeeUserId)
                    .Select(u => u.Id)
                    .ToListAsync(cancellationToken);
                foreach (var adminId in adminUsers)
                {
                    if (!allApproverIds.Contains(adminId))
                        allApproverIds.Add(adminId);
                }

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

    private async Task<List<LeaveApprovalRecord>> BuildApprovalChainAsync(
        Employee? employee, Guid employeeUserId, Guid managerId, Guid storeId, int totalLevels, CancellationToken ct)
    {
        var records = new List<LeaveApprovalRecord>();

        // Build manager chain - walk up via DirectManagerEmployeeId first (most explicit)
        var managerChain = new List<(Guid UserId, string Name)>();
        // Bỏ qua chính người nghỉ. Đơn tạo hộ người không có tài khoản: EmployeeUserId là quản lý tạo hộ — quản lý đó
        // vẫn là người duyệt (trước đây bị bỏ qua nên đơn luôn dồn về chủ cửa hàng).
        var visitedUserIds = new HashSet<Guid>();
        if (employee == null || employee.ApplicationUserId.HasValue) visitedUserIds.Add(employeeUserId);

        // === Source 1: Walk up DirectManagerEmployeeId chain (explicitly configured per-employee) ===
        if (employee?.DirectManagerEmployeeId != null)
        {
            var currentEmp = employee;
            while (currentEmp?.DirectManagerEmployeeId != null && managerChain.Count < totalLevels)
            {
                var mgrEmp = await employeeRepository.GetSingleAsync(
                    e => e.Id == currentEmp.DirectManagerEmployeeId.Value, cancellationToken: ct);
                if (mgrEmp?.ApplicationUserId == null) break;
                if (visitedUserIds.Contains(mgrEmp.ApplicationUserId.Value)) break; // prevent cycles

                var mgrUser = await userManager.FindByIdAsync(mgrEmp.ApplicationUserId.Value.ToString());
                if (mgrUser == null || !mgrUser.IsActive) break;

                managerChain.Add((mgrUser.Id, mgrUser.FullName ?? mgrUser.Email ?? "Manager"));
                visitedUserIds.Add(mgrUser.Id);
                currentEmp = mgrEmp;
            }
        }

        // === Source 2: Department.ManagerId (department head, if not already in chain) ===
        if (managerChain.Count < totalLevels && employee?.DepartmentId != null)
        {
            var dept = await departmentRepository.GetSingleAsync(
                d => d.Id == employee.DepartmentId.Value, cancellationToken: ct);
            if (dept?.ManagerId != null)
            {
                var deptMgr = await employeeRepository.GetSingleAsync(
                    e => e.Id == dept.ManagerId.Value, cancellationToken: ct);
                if (deptMgr?.ApplicationUserId != null && !visitedUserIds.Contains(deptMgr.ApplicationUserId.Value))
                {
                    var mgrUser = await userManager.FindByIdAsync(deptMgr.ApplicationUserId.Value.ToString());
                    if (mgrUser != null && mgrUser.IsActive)
                    {
                        managerChain.Add((mgrUser.Id, mgrUser.FullName ?? mgrUser.Email ?? "Manager"));
                        visitedUserIds.Add(mgrUser.Id);
                    }
                }
            }
        }

        // === Source 3: Employee.ManagerId (FK → ApplicationUser, often store owner - only if non-Admin) ===
        if (managerChain.Count < totalLevels && employee != null &&
            employee.ManagerId != Guid.Empty && !visitedUserIds.Contains(employee.ManagerId))
        {
            var mgrUser = await userManager.FindByIdAsync(employee.ManagerId.ToString());
            if (mgrUser != null && mgrUser.IsActive && mgrUser.Role != "Admin")
            {
                managerChain.Add((mgrUser.Id, mgrUser.FullName ?? mgrUser.Email ?? "Manager"));
                visitedUserIds.Add(mgrUser.Id);
            }
        }

        // === Source 4: ManagerId from controller (JWT claim) - only if non-Admin ===
        if (managerChain.Count < totalLevels && managerId != Guid.Empty && !visitedUserIds.Contains(managerId))
        {
            var mgrUser = await userManager.FindByIdAsync(managerId.ToString());
            if (mgrUser != null && mgrUser.IsActive && mgrUser.Role != "Admin")
            {
                managerChain.Add((mgrUser.Id, mgrUser.FullName ?? mgrUser.Email ?? "Manager"));
                visitedUserIds.Add(mgrUser.Id);
            }
        }

        // Admin fallback for remaining levels
        var admins = await userManager.Users
            .Where(u => u.IsActive && u.Role == "Admin" && u.StoreId == storeId && u.Id != employeeUserId)
            .ToListAsync(ct);
        var adminFirst = admins.FirstOrDefault();

        var levelNames = new[] { "Quản lý trực tiếp", "Quản lý cấp cao", "Admin", "Cấp 4", "Cấp 5" };

        for (int level = 1; level <= totalLevels; level++)
        {
            Guid? assignedUserId = null;
            string? assignedUserName = null;

            if (level - 1 < managerChain.Count)
            {
                assignedUserId = managerChain[level - 1].UserId;
                assignedUserName = managerChain[level - 1].Name;
            }
            else if (adminFirst != null)
            {
                assignedUserId = adminFirst.Id;
                assignedUserName = adminFirst.FullName ?? adminFirst.Email;
            }

            records.Add(new LeaveApprovalRecord
            {
                StepOrder = level,
                StepName = level <= levelNames.Length ? levelNames[level - 1] : $"Cấp {level}",
                AssignedUserId = assignedUserId,
                AssignedUserName = assignedUserName,
                Status = ApprovalStatus.Pending
            });
        }

        return records;
    }
}
