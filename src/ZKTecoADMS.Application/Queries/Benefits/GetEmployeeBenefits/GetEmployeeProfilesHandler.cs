using ZKTecoADMS.Application.Helpers;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.Benefits;

namespace ZKTecoADMS.Application.Queries.Benefits.GetEmployeeBenefits;

public class GetEmployeeProfilesHandler(
    IRepository<EmployeeBenefit> employeeBenefitRepository,
    IRepository<Employee> employeeRepository
    ) : IQueryHandler<GetEmployeeBenefitsQuery, AppResponse<IEnumerable<EmployeeBenefitDto>>>
{

    public async Task<AppResponse<IEnumerable<EmployeeBenefitDto>>> Handle(GetEmployeeBenefitsQuery request, CancellationToken cancellationToken)
    {
        var storeId = request.StoreId;
        var employees = await employeeRepository.GetAllAsync(
            filter: e => storeId != null
                ? e.StoreId == storeId || e.ManagerId == request.ManagerId
                : e.ManagerId == request.ManagerId,
            cancellationToken: cancellationToken);
        if (request.AllowedEmployeeIds != null)
            employees = employees.Where(e => request.AllowedEmployeeIds.Contains(e.Id)).ToList();
        var employeeIds = employees.Select(e => e.Id).ToList();
        
        var employeeBenefits = await employeeBenefitRepository.GetAllWithIncludeAsync(
            filter: e => employeeIds.Contains(e.EmployeeId),
            includes: query => query.Include(q => q.Employee).Include(q => q.Benefit),
            cancellationToken: cancellationToken
        );

        var today = BenefitTimeline.VnToday();
        var byEmployee = employeeBenefits.GroupBy(eb => eb.EmployeeId).ToDictionary(g => g.Key, g => g.ToList());
        var employeeBenefitDtos = employees.Select(e => {
            byEmployee.TryGetValue(e.Id, out var versions);
            var benefit = versions == null ? null : BenefitTimeline.PickCurrent(versions, today);
            var upcoming = versions == null ? null : BenefitTimeline.PickUpcoming(versions, today);

            if (benefit == null) {
                benefit = new EmployeeBenefit
                {
                    Employee = e,
                    EmployeeId = e.Id,
                    IsActive = false,
                    Id = Guid.NewGuid()
                };
            }

            var dto = benefit.Adapt<EmployeeBenefitDto>();
            if (upcoming != null && upcoming.Id != benefit.Id) dto.Upcoming = upcoming.Adapt<EmployeeBenefitDto>();
            if (request.AllowedEmployeeIds != null)
            {
                MaskPersonal(dto.Employee);
                MaskPersonal(dto.Upcoming?.Employee);
            }
            return dto;
        });

        return AppResponse<IEnumerable<EmployeeBenefitDto>>.Success(employeeBenefitDtos);
    }

    private static void MaskPersonal(ZKTecoADMS.Application.DTOs.Employees.EmployeeDto? e)
    {
        if (e == null) return;
        e.NationalIdNumber = null;
        e.NationalIdIssueDate = null;
        e.NationalIdIssuePlace = null;
        e.PermanentAddress = null;
        e.TemporaryAddress = null;
        e.BankName = null;
        e.BankAccountName = null;
        e.BankAccountNumber = null;
    }
}