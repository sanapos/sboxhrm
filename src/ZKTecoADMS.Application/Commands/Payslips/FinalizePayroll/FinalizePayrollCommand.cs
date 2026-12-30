using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.DTOs.Payslips;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Application.Commands.Payslips.FinalizePayroll;

public record FinalizePayrollCommand(
    Guid StoreId,
    Guid UserId,
    FinalizePayrollRequest Request
) : ICommand<AppResponse<FinalizePayrollResultDto>>;

public class FinalizePayrollHandler(
    IPayslipRepository payslipRepository,
    IRepository<Benefit> benefitRepository,
    IRepository<Employee> employeeRepository,
    IRepository<CashTransaction> cashTransactionRepository,
    IRepository<TransactionCategory> categoryRepository,
    IRepository<PayslipAttendanceSnapshot> snapshotRepository,
    ISystemNotificationService notificationService,
    IPayslipPaymentService paymentService,
    ILogger<FinalizePayrollHandler> logger
) : ICommandHandler<FinalizePayrollCommand, AppResponse<FinalizePayrollResultDto>>
{
    public async Task<AppResponse<FinalizePayrollResultDto>> Handle(
        FinalizePayrollCommand command,
        CancellationToken cancellationToken)
    {
        var req = command.Request;
        if (req.Items.Count == 0)
            return AppResponse<FinalizePayrollResultDto>.Error("Danh sách nhân viên chốt lương trống");

        if (req.Month is < 1 or > 12)
            return AppResponse<FinalizePayrollResultDto>.Error("Tháng kỳ lương không hợp lệ");

        var result = new FinalizePayrollResultDto();
        var now = DateTime.UtcNow;

        foreach (var item in req.Items)
        {
            Employee? employee = null;
            try
            {
                employee = await ResolveEmployeeAsync(
                    command.StoreId, item, cancellationToken);
                if (employee == null)
                {
                    result.Skipped++;
                    result.Errors.Add(
                        $"Bỏ qua NV (employeeId={item.EmployeeId}): không tìm thấy hồ sơ nhân viên");
                    continue;
                }

                if (item.SalaryProfileId == Guid.Empty)
                {
                    result.Skipped++;
                    result.Errors.Add($"NV {employee.EmployeeCode}: thiếu bảng lương");
                    continue;
                }

                var benefit = await benefitRepository.GetByIdAsync(
                    item.SalaryProfileId, cancellationToken: cancellationToken);
                // Bảng lương phải thuộc cửa hàng (hoặc dùng chung) — không gắn phiếu vào bảng lương cửa hàng khác.
                if (benefit == null || (benefit.StoreId != null && benefit.StoreId != command.StoreId))
                {
                    result.Skipped++;
                    result.Errors.Add($"NV {employee.EmployeeCode}: bảng lương không tồn tại");
                    continue;
                }

                var existing = await payslipRepository.GetByEmployeeAndPeriodAsync(
                    command.StoreId, employee.Id, req.Year, req.Month, cancellationToken);

                if (existing != null && !req.OverwriteExisting)
                {
                    result.Skipped++;
                    continue;
                }

                var notes = string.IsNullOrWhiteSpace(item.Notes)
                    ? $"Chốt từ Tổng hợp lương ({req.PeriodStart:dd/MM/yyyy} - {req.PeriodEnd:dd/MM/yyyy})"
                    : item.Notes;

                Payslip payslip;
                var paidBefore = existing?.PaidAmount ?? 0;
                if (existing != null)
                {
                    existing.StoreId = command.StoreId;
                    existing.EmployeeId = employee.Id;
                    existing.EmployeeUserId = employee.ApplicationUserId;
                    ApplyValues(existing, item, req, notes, command.UserId, now);
                    await payslipRepository.UpdateAsync(existing, cancellationToken);
                    payslip = existing;
                    result.Updated++;
                }
                else
                {
                    payslip = new Payslip
                    {
                        Id = Guid.NewGuid(),
                        StoreId = command.StoreId,
                        EmployeeId = employee.Id,
                        EmployeeUserId = employee.ApplicationUserId,
                        SalaryProfileId = item.SalaryProfileId,
                        Year = req.Year,
                        Month = req.Month,
                        PeriodStart = req.PeriodStart,
                        PeriodEnd = req.PeriodEnd,
                        Currency = "VND",
                        Status = PayslipStatus.Approved,
                        GeneratedDate = now,
                        GeneratedByUserId = command.UserId,
                        ApprovedDate = now,
                        ApprovedByUserId = command.UserId,
                    };
                    ApplyValues(payslip, item, req, notes, command.UserId, now);
                    await payslipRepository.CreateAsync(payslip, cancellationToken);
                    result.Created++;
                }

                // Phiếu chi chờ = thực lĩnh − đã trả. Phiếu đã trả mà chốt lại tăng → phiếu chi bổ sung; giảm → báo trả thừa.
                var state = await paymentService.SyncAsync(
                    payslip.Id, command.StoreId, command.UserId, ensurePending: true, cancellationToken);
                result.PayslipIds.Add(payslip.Id);
                if (state != null && paidBefore > 0)
                {
                    var who = $"{employee.LastName} {employee.FirstName}".Trim();
                    if (state.PaidAmount > state.NetSalary)
                        result.Warnings.Add(
                            $"{who}: đã trả {state.PaidAmount:N0}đ, thực lĩnh mới {state.NetSalary:N0}đ — trả thừa {state.PaidAmount - state.NetSalary:N0}đ, lập phiếu thu hoàn trong Thu chi.");
                    else if (state.Remaining > 0)
                        result.Warnings.Add(
                            $"{who}: đã trả {state.PaidAmount:N0}đ, thực lĩnh mới {state.NetSalary:N0}đ — tạo phiếu chi bổ sung {state.Remaining:N0}đ.");
                }

                await PayslipAttendanceSnapshotHelper.SaveSnapshotAsync(
                    snapshotRepository,
                    payslip.Id,
                    command.StoreId,
                    command.UserId,
                    req.PeriodStart,
                    req.PeriodEnd,
                    item.AttendanceSnapshot,
                    cancellationToken);

                await TryNotifyEmployeeAsync(
                    employee,
                    payslip,
                    req,
                    command.UserId,
                    command.StoreId);
            }
            catch (DbUpdateException ex)
            {
                result.Skipped++;
                var detail = ex.InnerException?.Message ?? ex.Message;
                result.Errors.Add($"Lỗi lưu phiếu (có thể đã tồn tại cùng kỳ): {detail}");
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "Finalize payslip failed for employee {EmployeeId}, store {StoreId}", item.EmployeeId, command.StoreId);
                result.Skipped++;
                var who = employee == null ? "Một nhân viên" : $"NV {employee.EmployeeCode}";
                result.Errors.Add($"{who}: {UserErrorText.For(ex, "máy chủ chưa chốt xong phiếu lương. Mở lại bảng lương xem rồi chốt lại.")}");
            }
        }

        if (result.Created == 0 && result.Updated == 0 && result.Skipped > 0)
        {
            return AppResponse<FinalizePayrollResultDto>.Error(
                $"Không chốt được phiếu nào ({result.Skipped} bỏ qua). " +
                string.Join("; ", result.Errors.Take(3)));
        }

        return AppResponse<FinalizePayrollResultDto>.Success(result);
    }

    private async Task<Employee?> ResolveEmployeeAsync(
        Guid storeId,
        FinalizePayrollItemDto item,
        CancellationToken cancellationToken)
    {
        if (item.EmployeeId is { } employeeId && employeeId != Guid.Empty)
        {
            return await employeeRepository.GetSingleAsync(
                filter: e => e.Id == employeeId &&
                             (e.StoreId == storeId || e.StoreId == null),
                cancellationToken: cancellationToken);
        }

        if (item.EmployeeUserId is { } uid && uid != Guid.Empty)
        {
            return await employeeRepository.GetSingleAsync(
                filter: e => e.ApplicationUserId == uid &&
                             (e.StoreId == storeId || e.StoreId == null),
                cancellationToken: cancellationToken);
        }

        return null;
    }

    private static void ApplyValues(
        Payslip payslip,
        FinalizePayrollItemDto item,
        FinalizePayrollRequest req,
        string notes,
        Guid userId,
        DateTime now)
    {
        // Chốt lại với số tiền khác: phản hồi cũ của nhân viên (xác nhận / khiếu nại) không còn đúng → chờ xem lại.
        if (payslip.EmployeeFeedbackStatus != 0 &&
            (payslip.NetSalary != item.NetSalary || payslip.GrossSalary != item.GrossSalary))
        {
            payslip.EmployeeFeedbackStatus = 0;
            payslip.EmployeeFeedbackAt = null;
        }
        payslip.PeriodStart = req.PeriodStart;
        payslip.PeriodEnd = req.PeriodEnd;
        payslip.RegularWorkUnits = item.RegularWorkUnits;
        payslip.OvertimeUnits = item.OvertimeUnits;
        payslip.BaseSalary = item.BaseSalary;
        payslip.OvertimePay = item.OvertimePay;
        payslip.Bonus = item.Bonus;
        payslip.Deductions = item.Deductions;
        payslip.Allowances = item.Allowances;
        payslip.SocialInsurance = item.SocialInsurance;
        payslip.HealthInsurance = item.HealthInsurance;
        payslip.UnemploymentInsurance = item.UnemploymentInsurance;
        payslip.Tax = item.Tax;
        payslip.GrossSalary = item.GrossSalary;
        payslip.NetSalary = item.NetSalary;
        payslip.TravelHours = item.TravelHours;
        payslip.TravelSalary = item.TravelSalary;
        payslip.Notes = notes;
        payslip.Currency = "VND";
        if (payslip.Status != PayslipStatus.Paid)
        {
            payslip.Status = PayslipStatus.Approved;
            payslip.PaidDate = null;
        }
        payslip.GeneratedDate = now;
        payslip.GeneratedByUserId = userId;
        payslip.ApprovedDate = now;
        payslip.ApprovedByUserId = userId;
    }

    private async Task TryNotifyEmployeeAsync(
        Employee employee,
        Payslip payslip,
        FinalizePayrollRequest req,
        Guid fromUserId,
        Guid storeId)
    {
        try
        {
            // Trước đây ~150 ký tự, «đã chốt» lặp ở title + body, tiền in «VND». Nay: «8.500.000đ».
            var net = payslip.NetSalary.ToString("N0");
            var title = $"Lương tháng {req.Month}/{req.Year} đã chốt";
            if (!employee.ApplicationUserId.HasValue)
            {
                // Không có tài khoản app → chỉ Zalo (nếu đã liên kết bằng bảng mã).
                await notificationService.NotifyEmployeesWithoutAccountAsync(storeId, [employee.Id],
                    title,
                    $"Thực lĩnh {net}đ",
                    "payroll");
                return;
            }
            await notificationService.CreateAndSendAsync(
                employee.ApplicationUserId.Value,
                NotificationType.Success,
                title,
                $"Thực lĩnh {net}đ · Xem chi tiết trong Phiếu lương",
                relatedEntityId: payslip.Id,
                relatedEntityType: "Payslip",
                fromUserId: fromUserId,
                categoryCode: "payroll",
                storeId: storeId);
        }
        catch
        {
            // Notification failure must not block payroll finalize
        }
    }
}
