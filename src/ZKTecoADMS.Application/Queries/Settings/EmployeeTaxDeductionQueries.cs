using ZKTecoADMS.Application.DTOs.Settings;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Queries.Settings;

// Get all EmployeeTaxDeductions for a store
public record GetEmployeeTaxDeductionsQuery(Guid StoreId, Guid UserId) : IQuery<AppResponse<List<EmployeeTaxDeductionDto>>>;

public class GetEmployeeTaxDeductionsHandler(
    IRepository<EmployeeTaxDeduction> repository,
    IRepository<Employee> employeeRepository,
    ILogger<GetEmployeeTaxDeductionsHandler> logger
) : IQueryHandler<GetEmployeeTaxDeductionsQuery, AppResponse<List<EmployeeTaxDeductionDto>>>
{
    public async Task<AppResponse<List<EmployeeTaxDeductionDto>>> Handle(GetEmployeeTaxDeductionsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // Tất cả NV đang làm việc của cửa hàng (không lọc ManagerId —
            // admin/HR cần thấy đủ danh sách để khai NPT).
            var employees = await employeeRepository.GetAllAsync(
                filter: e => e.StoreId == request.StoreId && e.WorkStatus == EmployeeWorkStatus.Active,
                cancellationToken: cancellationToken);

            // Get existing deduction records for this store
            var deductions = await repository.GetAllAsync(
                filter: e => e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            var deductionMap = deductions.ToDictionary(d => d.EmployeeId);

            var result = employees.Select(emp =>
            {
                if (deductionMap.TryGetValue(emp.Id, out var ded))
                {
                    var dto = ded.Adapt<EmployeeTaxDeductionDto>();
                    dto.EmployeeName = $"{emp.LastName} {emp.FirstName}".Trim();
                    dto.EmployeeCode = emp.EmployeeCode;
                    return dto;
                }
                return new EmployeeTaxDeductionDto
                {
                    EmployeeId = emp.Id,
                    EmployeeName = $"{emp.LastName} {emp.FirstName}".Trim(),
                    EmployeeCode = emp.EmployeeCode,
                    NumberOfDependents = 0,
                    MandatoryInsurance = 0,
                    OtherExemptions = 0,
                };
            })
            .OrderBy(e => e.EmployeeCode)
            .ToList();

            return AppResponse<List<EmployeeTaxDeductionDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetEmployeeTaxDeductions failed for {UserId}, store {StoreId}", request.UserId, request.StoreId);
            return AppResponse<List<EmployeeTaxDeductionDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được giảm trừ gia cảnh. Thử lại sau ít phút."));
        }
    }
}
