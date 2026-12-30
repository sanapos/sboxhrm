using Mapster;
using Microsoft.AspNetCore.Identity;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.DTOs.AttendanceCorrections;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>Áp dụng chỉnh công sau khi duyệt (dùng chung Create tự duyệt + Approve).</summary>
public sealed class AttendanceCorrectionApplyHelper(
    IRepository<AttendanceCorrectionRequest> correctionRepository,
    IRepository<ApprovalRecord> approvalRecordRepository,
    IRepository<Attendance> attendanceRepository,
    IRepository<Employee> employeeRepository,
    IRepository<Device> deviceRepository,
    IRepository<DeviceUser> deviceUserRepository,
    IAttendanceDeletePreparer attendanceDeletePreparer,
    IRepository<PenaltyTicket> penaltyTicketRepository,
    IRepository<PaymentTransaction> paymentTransactionRepository,
    IRepository<CashTransaction> cashTransactionRepository,
    UserManager<ApplicationUser> userManager,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService,
    ILogger logger)
{
    public async Task<AppResponse<AttendanceCorrectionRequestDto>> AutoApproveAndApplyAsync(
        Guid correctionId,
        Guid storeId,
        Guid approverUserId,
        string approverNote,
        CancellationToken cancellationToken = default)
    {
        var correction = await correctionRepository.GetSingleAsync(
            c => c.Id == correctionId && c.StoreId == storeId,
            includeProperties: [nameof(AttendanceCorrectionRequest.EmployeeUser)],
            cancellationToken: cancellationToken);

        if (correction == null)
            return AppResponse<AttendanceCorrectionRequestDto>.Error("Không tìm thấy yêu cầu chỉnh công");

        if (correction.Status == CorrectionStatus.Approved)
            return AppResponse<AttendanceCorrectionRequestDto>.Success(
                correction.Adapt<AttendanceCorrectionRequestDto>());

        var records = (await approvalRecordRepository.GetAllAsync(
            r => r.CorrectionRequestId == correctionId,
            cancellationToken: cancellationToken))
            .OrderBy(r => r.StepOrder)
            .ToList();

        var approver = await userManager.FindByIdAsync(approverUserId.ToString());
        var approverName = approver?.FullName ?? approver?.Email;

        foreach (var rec in records.Where(r => r.Status == ApprovalStatus.Pending))
        {
            rec.Status = ApprovalStatus.Approved;
            rec.ActualUserId = approverUserId;
            rec.ActualUserName = approverName;
            rec.Note = approverNote;
            rec.ActionDate = DateTime.UtcNow;
            await approvalRecordRepository.UpdateAsync(rec, cancellationToken);
        }

        correction.CurrentApprovalStep = records.Count > 0 ? records.Max(r => r.StepOrder) : 1;
        return await FinalizeApprovedAsync(correction, approverUserId, approverNote, cancellationToken);
    }

    public async Task<AppResponse<AttendanceCorrectionRequestDto>> FinalizeApprovedAsync(
        AttendanceCorrectionRequest correction,
        Guid approvedById,
        string? approverNote,
        CancellationToken cancellationToken = default)
    {
        correction.Status = CorrectionStatus.Approved;
        correction.ApprovedById = approvedById;
        correction.ApprovedDate = DateTime.UtcNow;
        if (!string.IsNullOrWhiteSpace(approverNote))
            correction.ApproverNote = approverNote;

        if (!await IsCorrectionAlreadyAppliedAsync(correction, cancellationToken))
        {
            var applyError = await TryApplyCorrectionAsync(correction, cancellationToken);
            if (applyError != null)
                return AppResponse<AttendanceCorrectionRequestDto>.Error(applyError);

            if (correction.AttendanceId.HasValue)
                await AttendanceCorrectionPenaltyHelper.CancelPenaltiesForAttendanceAsync(
                    correction.AttendanceId.Value, correction.Id,
                    penaltyTicketRepository, paymentTransactionRepository, cashTransactionRepository,
                    cancellationToken);
            var employee = await AttendanceCorrectionEmployeeResolver.ResolveEmployeeEntityAsync(
                employeeRepository, deviceUserRepository,
                correction.StoreId, correction.EmployeeCode, correction.EmployeeUserId, cancellationToken);
            await CorrectionPenaltySync.RunAsync(correction, employee, attendanceService,
                penaltyTicketRepository, paymentTransactionRepository, cashTransactionRepository, cancellationToken);
        }

        await correctionRepository.UpdateAsync(correction, cancellationToken);

        try
        {
            // Title có ngày được chỉnh; body = giờ được chỉnh (giờ chấm công là giờ tường VN, in thẳng).
            var day = (correction.NewDate ?? correction.OldDate)?.Date;
            var detail = DescribeCorrection(correction);
            if (correction.TotalApprovalLevels > 1)
                detail = string.IsNullOrEmpty(detail)
                    ? $"Đã duyệt qua {correction.TotalApprovalLevels} cấp"
                    : $"{detail} · qua {correction.TotalApprovalLevels} cấp";
            await notificationService.CreateAndSendAsync(
                correction.EmployeeUserId, NotificationType.Success,
                day.HasValue ? $"Chỉnh công {day.Value:dd/MM} đã duyệt" : "Chỉnh công đã duyệt",
                string.IsNullOrEmpty(detail) ? "Yêu cầu chỉnh công của bạn đã được duyệt" : detail,
                relatedEntityId: correction.Id, relatedEntityType: "AttendanceCorrection",
                fromUserId: approvedById, categoryCode: "approval", storeId: correction.StoreId);
        }
        catch { }

        return AppResponse<AttendanceCorrectionRequestDto>.Success(
            correction.Adapt<AttendanceCorrectionRequestDto>());
    }

    public async Task<bool> IsCorrectionAlreadyAppliedAsync(
        AttendanceCorrectionRequest correction,
        CancellationToken cancellationToken)
    {
        switch (correction.Action)
        {
            case CorrectionAction.Delete:
                var deleteTarget = await AttendanceLogResolveHelper.FindLogForCorrectionAsync(
                    attendanceRepository,
                    deviceUserRepository,
                    employeeRepository,
                    correction.StoreId,
                    correction.EmployeeCode,
                    pin: null,
                    correction.AttendanceId,
                    correction.OldDate,
                    correction.OldTime,
                    cancellationToken: cancellationToken);
                return deleteTarget == null;

            case CorrectionAction.Edit:
                if (!correction.AttendanceId.HasValue ||
                    !correction.NewDate.HasValue ||
                    !correction.NewTime.HasValue)
                    return false;
                var edited = await attendanceRepository.GetByIdAsync(
                    correction.AttendanceId.Value, cancellationToken: cancellationToken);
                if (edited == null)
                    return false;
                var expectedTime = correction.NewDate.Value.Date.Add(correction.NewTime.Value);
                // So đúng giá trị, không xét ghi chú [YC:…]: hoàn duyệt vẫn để lại ghi chú nên duyệt lại lần hai bị bỏ qua.
                // Phiếu chỉ đổi Vào / Ra (giữ giờ) cũng phải được áp dụng.
                return edited.AttendanceTime == expectedTime
                    && (string.IsNullOrWhiteSpace(correction.NewPunchType)
                        || edited.AttendanceState == ResolvePunchState(correction.NewPunchType));

            case CorrectionAction.Add:
                if (correction.AttendanceId.HasValue)
                {
                    var added = await attendanceRepository.GetByIdAsync(
                        correction.AttendanceId.Value, cancellationToken: cancellationToken);
                    if (added != null)
                        return true;
                }
                var marker = $"[YC:{correction.Id}]";
                var byNote = await attendanceRepository.GetSingleAsync(
                    a => a.Note != null && a.Note.Contains(marker),
                    cancellationToken: cancellationToken);
                return byNote != null;

            default:
                return false;
        }
    }

    /// <summary>null = success; otherwise error message.</summary>
    private async Task<string?> TryApplyCorrectionAsync(
        AttendanceCorrectionRequest correction,
        CancellationToken cancellationToken)
    {
        try
        {
            await ApplyCorrectionAsync(correction, cancellationToken);
            return null;
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Apply attendance correction failed for {CorrectionId}, store {StoreId}", correction.Id, correction.StoreId);
            return UserErrorText.For(ex, "Máy chủ chưa sửa được giờ chấm công theo yêu cầu này. Tải lại danh sách rồi duyệt lại.");
        }
    }

    private async Task ApplyCorrectionAsync(
        AttendanceCorrectionRequest correction,
        CancellationToken cancellationToken)
    {
        switch (correction.Action)
        {
            case CorrectionAction.Add:
                if (correction.NewDate.HasValue && correction.NewTime.HasValue)
                {
                    var employee = await AttendanceCorrectionEmployeeResolver.ResolveEmployeeEntityAsync(
                        employeeRepository,
                        deviceUserRepository,
                        correction.StoreId,
                        correction.EmployeeCode,
                        correction.EmployeeUserId,
                        cancellationToken);

                    if (correction.StoreId is not Guid addStoreId)
                        throw new InvalidOperationException("Phiếu sửa công chưa gắn cửa hàng");
                    var deviceUser = await CorrectionPunchTarget.ResolveAsync(
                        deviceRepository, deviceUserRepository, addStoreId, employee, correction.EmployeeCode,
                        preferredDeviceId: null, correction.ApprovedById ?? correction.EmployeeUserId, cancellationToken);
                    var deviceId = deviceUser.DeviceId;
                    var empName = employee != null
                        ? $"{employee.LastName} {employee.FirstName}".Trim()
                        : (correction.EmployeeCode ?? "NV");
                    if (string.IsNullOrWhiteSpace(empName))
                        empName = correction.EmployeeCode ?? "NV";

                    var pin = deviceUser.Pin;
                    string? workCode = empName.Length > 10 ? empName.Substring(0, 10) : empName;

                    var punchState = ResolvePunchState(correction.NewPunchType);

                    var newAttendance = new Attendance
                    {
                        Id = Guid.NewGuid(),
                        EmployeeId = deviceUser.Id, // chỉ FK DeviceUser, không gán Employee.Id
                        DeviceId = deviceId,
                        PIN = pin,
                        AttendanceTime = correction.NewDate.Value.Date.Add(correction.NewTime.Value),
                        VerifyMode = VerifyModes.Manual,
                        AttendanceState = punchState,
                        WorkCode = workCode,
                        Note = $"Duyệt thêm chấm công ({(punchState == AttendanceStates.CheckOut ? "giờ ra" : "giờ vào")}) [YC:{correction.Id}]",
                        CreatedAt = DateTime.UtcNow
                    };
                    await attendanceRepository.AddAsync(newAttendance, cancellationToken);
                    correction.AttendanceId = newAttendance.Id;
                }
                break;

            case CorrectionAction.Edit:
                if (!correction.AttendanceId.HasValue)
                    throw new InvalidOperationException("Thiếu mã bản ghi chấm công cần sửa");
                var attendanceEdit = await attendanceRepository.GetByIdAsync(
                    correction.AttendanceId.Value, cancellationToken: cancellationToken);
                if (attendanceEdit == null)
                    throw new InvalidOperationException("Không tìm thấy bản ghi chấm công cần sửa");
                var editChanged = false;
                if (correction.NewDate.HasValue && correction.NewTime.HasValue)
                {
                    attendanceEdit.AttendanceTime =
                        correction.NewDate.Value.Date.Add(correction.NewTime.Value);
                    editChanged = true;
                }
                // Phiếu chọn lại Vào/Ra → áp dụng luôn, tránh log giữ loại cũ (vd 07:48 vẫn là Ra).
                if (!string.IsNullOrWhiteSpace(correction.NewPunchType))
                {
                    attendanceEdit.AttendanceState = ResolvePunchState(correction.NewPunchType);
                    editChanged = true;
                }
                if (editChanged)
                {
                    attendanceEdit.Note = $"Điều chỉnh giờ chấm công [YC:{correction.Id}]";
                    await attendanceRepository.UpdateAsync(attendanceEdit, cancellationToken);
                }
                break;

            case CorrectionAction.Delete:
                var attendanceDel = await AttendanceLogResolveHelper.FindLogForCorrectionAsync(
                    attendanceRepository,
                    deviceUserRepository,
                    employeeRepository,
                    correction.StoreId,
                    correction.EmployeeCode,
                    pin: null,
                    correction.AttendanceId,
                    correction.OldDate,
                    correction.OldTime,
                    cancellationToken: cancellationToken);
                if (attendanceDel == null)
                    break;
                // Ghi đúng giờ / loại / máy của lượt bị xóa để hoàn duyệt trả lại y như cũ.
                correction.OldDate = attendanceDel.AttendanceTime.Date;
                correction.OldTime = attendanceDel.AttendanceTime.TimeOfDay;
                correction.OldType = attendanceDel.AttendanceState.ToString();
                correction.OldDevice = attendanceDel.DeviceId.ToString();

                await AttendanceCorrectionPenaltyHelper.CancelPenaltiesForAttendanceAsync(
                    attendanceDel.Id, correction.Id,
                    penaltyTicketRepository, paymentTransactionRepository, cashTransactionRepository,
                    cancellationToken);

                await attendanceDeletePreparer.PrepareForDeleteAsync(
                    attendanceDel.Id, cancellationToken);

                await attendanceRepository.DeleteAsync(attendanceDel, cancellationToken);
                // Lượt chấm không còn: giữ mã cũ thì lưu phiếu lỗi khóa ngoại → «lỗi» dù lượt chấm đã bị xóa thật.
                correction.AttendanceId = null;
                break;
        }
    }

    /// <summary>«Thêm giờ vào 08:00» / «Giờ vào 08:05 → 08:00» / «Xóa lượt ra 17:02».</summary>
    private static string DescribeCorrection(AttendanceCorrectionRequest c)
    {
        static string Hm(TimeSpan? t) => t.HasValue ? t.Value.ToString(@"hh\:mm") : string.Empty;
        static string Kind(string? punchType)
        {
            if (string.IsNullOrWhiteSpace(punchType)) return string.Empty;
            return string.Equals(punchType, "CheckOut", StringComparison.OrdinalIgnoreCase) || punchType == "1"
                ? "ra"
                : "vào";
        }

        var newKind = Kind(c.NewPunchType);
        var oldKind = Kind(c.OldType);
        string Join(params string[] parts) =>
            string.Join(" ", parts.Where(p => !string.IsNullOrWhiteSpace(p)));

        return c.Action switch
        {
            CorrectionAction.Add when c.NewTime.HasValue => Join("Thêm giờ", newKind, Hm(c.NewTime)),
            CorrectionAction.Edit when c.NewTime.HasValue && c.OldTime.HasValue =>
                $"{Join("Giờ", string.IsNullOrEmpty(newKind) ? oldKind : newKind)} {Hm(c.OldTime)} → {Hm(c.NewTime)}",
            CorrectionAction.Edit when c.NewTime.HasValue => Join("Sửa thành giờ", newKind, Hm(c.NewTime)),
            CorrectionAction.Delete when c.OldTime.HasValue => Join("Xóa lượt", oldKind, Hm(c.OldTime)),
            CorrectionAction.Delete => "Xóa lượt chấm công",
            _ => string.Empty,
        };
    }

    private static AttendanceStates ResolvePunchState(string? punchType)
    {
        if (string.Equals(punchType, "CheckOut", StringComparison.OrdinalIgnoreCase)
            || punchType == "1")
            return AttendanceStates.CheckOut;
        return AttendanceStates.CheckIn;
    }
}
