using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Commands.SalaryProfiles.AssignSalaryProfile.SalaryProfileStrategies;
using ZKTecoADMS.Application.DTOs.Benefits;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Commands.Benefits.AssignEmployee;

public class AssignBenefitHandler(
    IRepository<EmployeeBenefit> employeeBenefitRepository,
    IRepository<Benefit> benefitRepository,
    IRepository<Employee> employeeRepository,
    BenefitAssignmentStrategyFactory strategyFactory,
    ISystemNotificationService notificationService,
    INotificationTargetResolver targetResolver,
    IRepository<SalaryProfileRevision> revisionRepository) 
    : ICommandHandler<AssignBenefitCommand, AppResponse<EmployeeBenefitDto>>
{
    public async Task<AppResponse<EmployeeBenefitDto>> Handle(AssignBenefitCommand request, CancellationToken cancellationToken)
    {
        // Validate employee exists
        var employee = await employeeRepository.GetByIdAsync(request.EmployeeId, cancellationToken: cancellationToken);
        if (employee == null)
        {
            return AppResponse<EmployeeBenefitDto>.Error("Employee not found");
        }

        // Validate benefit exists
        var benefit = await benefitRepository.GetByIdAsync(request.BenefitId, cancellationToken: cancellationToken);
        if (benefit == null)
        {
            return AppResponse<EmployeeBenefitDto>.Error("Benefit not found");
        }

        if (!benefit.IsActive)
        {
            return AppResponse<EmployeeBenefitDto>.Error("Benefit is not active");
        }

        // Sync employee's EmploymentType with the benefit's RateType
        // EmploymentType only has Hourly(0) and Monthly(1), map Daily/Shift to Monthly
        var targetEmploymentType = (int)benefit.RateType <= 1 
            ? (EmploymentType)(int)benefit.RateType 
            : EmploymentType.Monthly;
        if (employee.EmploymentType != targetEmploymentType && request.EffectiveDate.Date <= BenefitTimeline.VnToday())
        {
            employee.EmploymentType = targetEmploymentType;
            await employeeRepository.UpdateAsync(employee, cancellationToken);
        }

        // Get the appropriate strategy for the benefit type
        var strategy = strategyFactory.GetStrategy(benefit.RateType);
        
        // Validate the assignment using the strategy
        var (isValid, errorMessage) = await strategy.ValidateAssignmentAsync(benefit, employee, cancellationToken);
        if (!isValid)
        {
            return AppResponse<EmployeeBenefitDto>.Error(errorMessage ?? "Validation failed");
        }

        var employeeBenefit = await strategy.ConfigEmployeeBenefitAsync(benefit, employee);
        if (employeeBenefit == null)
        {
            return AppResponse<EmployeeBenefitDto>.Error("Failed to configure employee benefit");
        }

        // Lịch sử theo ngày hiệu lực: bản đang chạy kết thúc cuối ngày hôm trước,
        // bản bắt đầu từ ngày đó trở đi bị thay thế. Không xóa dữ liệu bảng lương cũ.
        var effective = request.EffectiveDate.Date;
        employeeBenefit.EffectiveDate = effective;
        employeeBenefit.EndDate = null;
        employeeBenefit.Notes = request.Notes;

        var existing = await employeeBenefitRepository.GetAllAsync(
            eb => eb.EmployeeId == request.EmployeeId,
            cancellationToken: cancellationToken);
        var plan = BenefitTimeline.PlanNewVersion(existing, effective);

        // Bản sau ngày hiệu lực đã lên lịch trước → bản mới kéo tới hết (sẽ không còn bản sau).
        foreach (var r in plan.Replaced)
        {
            // Phiên bản bị thay (đổi lương trùng / trước ngày của nó): giữ bản chụp trong lịch sử trước khi xóa.
            var old = await benefitRepository.GetByIdAsync(r.BenefitId, cancellationToken: cancellationToken);
            if (old != null)
            {
                await revisionRepository.AddAsync(SalaryRevisionLog.New(
                    old.StoreId, r.EmployeeId, old.Id, r, "replaced",
                    SalaryRevisionLog.Snapshot(old), SalaryRevisionLog.Snapshot(benefit), request.ChangedBy),
                    cancellationToken);
            }
            await employeeBenefitRepository.DeleteAsync(r, cancellationToken);
        }
        foreach (var e in plan.Ended)
        {
            e.EndDate = BenefitTimeline.EndBefore(effective);
            e.IsActive = e.EffectiveDate.Date <= BenefitTimeline.VnToday() && e.EndDate >= BenefitTimeline.VnToday();
            await employeeBenefitRepository.UpdateAsync(e, cancellationToken);
        }

        // Đổi lương không reset quỹ phép: giữ số phép còn lại của bản trước.
        if (plan.Previous?.BalancedPaidLeaveDays != null)
        {
            employeeBenefit.BalancedPaidLeaveDays = plan.Previous.BalancedPaidLeaveDays;
            employeeBenefit.BalancedUnpaidLeaveDays = plan.Previous.BalancedUnpaidLeaveDays ?? employeeBenefit.BalancedUnpaidLeaveDays;
        }
        employeeBenefit.IsActive = effective <= BenefitTimeline.VnToday();

        await employeeBenefitRepository.AddAsync(employeeBenefit, cancellationToken);

        // Send notification to employee and admins
        try
        {
            var employeeName = $"{employee.LastName} {employee.FirstName}".Trim();
            // «25.000đ/giờ» thay cho «bảng lương theo giờ với mức 25.000đ» (thiếu đơn vị, dễ hiểu nhầm).
            var rateUnits = new Dictionary<SalaryRateType, string>
            {
                { SalaryRateType.Hourly, "/giờ" },
                { SalaryRateType.Monthly, "/tháng" },
                { SalaryRateType.Daily, "/ngày" },
                { SalaryRateType.Shift, "/ca" }
            };
            var rateText = $"{benefit.Rate:N0}đ{rateUnits.GetValueOrDefault(benefit.RateType, "")}";
            var effectiveText = $"Áp dụng từ {effective:dd/MM/yyyy}";

            // Notify the employee
            if (employee.ApplicationUserId.HasValue)
            {
                await notificationService.CreateAndSendAsync(
                    employee.ApplicationUserId.Value, NotificationType.Info,
                    "Mức lương mới",
                    $"{rateText} · {effectiveText}",
                    relatedEntityId: benefit.Id, relatedEntityType: "Benefit",
                    fromUserId: null, categoryCode: "employee", storeId: employee.StoreId);
            }

            // Chủ và giám đốc của cửa hàng này (trước đây nạp mọi tài khoản chủ của cả hệ thống, và bỏ sót chủ đang dùng cửa hàng khác).
            var adminIds = (await targetResolver.ResolveManagersAsync(null, employee.StoreId, cancellationToken: cancellationToken))
                .Where(id => id != employee.ApplicationUserId).ToList();
            if (adminIds.Count > 0)
            {
                await notificationService.CreateAndSendToUsersAsync(
                    adminIds, NotificationType.Info,
                    "Thiết lập lương nhân viên",
                    $"{employeeName}: {rateText} · {effectiveText}",
                    relatedEntityId: benefit.Id, relatedEntityType: "Benefit",
                    fromUserId: null, categoryCode: "employee", storeId: employee.StoreId);
            }
        }
        catch { /* Don't fail the operation if notification fails */ }

        return AppResponse<EmployeeBenefitDto>.Success(employeeBenefit.Adapt<EmployeeBenefitDto>());
    }
}
