using ZKTecoADMS.Application.DTOs.Settings;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Settings;

// Create or Update EmployeeTaxDeduction Command
public record CreateOrUpdateEmployeeTaxDeductionCommand(
    Guid StoreId,
    Guid EmployeeId,
    int NumberOfDependents,
    decimal MandatoryInsurance,
    decimal OtherExemptions,
    string? DependentRegistrationFormUrl = null,
    string? DependentDocumentsJson = null,
    string? TaxMethod = null) : ICommand<AppResponse<EmployeeTaxDeductionDto>>;

public class CreateOrUpdateEmployeeTaxDeductionHandler(
    IRepository<EmployeeTaxDeduction> repository,
    IRepository<Employee> employeeRepository,
    ILogger<CreateOrUpdateEmployeeTaxDeductionHandler> logger
) : ICommandHandler<CreateOrUpdateEmployeeTaxDeductionCommand, AppResponse<EmployeeTaxDeductionDto>>
{
    static string? NormalizeTaxMethod(string? m) => (m ?? "").Trim().ToLowerInvariant() switch
    {
        "flat10" => "flat10",
        "nonresident20" => "nonresident20",
        _ => null, // lũy tiến
    };

    public async Task<AppResponse<EmployeeTaxDeductionDto>> Handle(CreateOrUpdateEmployeeTaxDeductionCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var employee = await employeeRepository.GetSingleAsync(
                e => e.Id == request.EmployeeId && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (employee == null)
                return AppResponse<EmployeeTaxDeductionDto>.Error("Không tìm thấy nhân viên");

            var existing = await repository.GetSingleAsync(
                e => e.EmployeeId == request.EmployeeId && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (existing != null)
            {
                existing.NumberOfDependents = request.NumberOfDependents;
                existing.MandatoryInsurance = request.MandatoryInsurance;
                existing.OtherExemptions = request.OtherExemptions;
                if (request.TaxMethod != null) existing.TaxMethod = NormalizeTaxMethod(request.TaxMethod);
                if (request.DependentRegistrationFormUrl != null)
                    existing.DependentRegistrationFormUrl = string.IsNullOrWhiteSpace(request.DependentRegistrationFormUrl)
                        ? null
                        : request.DependentRegistrationFormUrl.Trim();
                if (request.DependentDocumentsJson != null)
                    existing.DependentDocumentsJson = string.IsNullOrWhiteSpace(request.DependentDocumentsJson)
                        ? null
                        : request.DependentDocumentsJson;
                await repository.UpdateAsync(existing, cancellationToken);
            }
            else
            {
                existing = new EmployeeTaxDeduction
                {
                    EmployeeId = request.EmployeeId,
                    NumberOfDependents = request.NumberOfDependents,
                    MandatoryInsurance = request.MandatoryInsurance,
                    OtherExemptions = request.OtherExemptions,
                    TaxMethod = NormalizeTaxMethod(request.TaxMethod),
                    DependentRegistrationFormUrl = string.IsNullOrWhiteSpace(request.DependentRegistrationFormUrl)
                        ? null
                        : request.DependentRegistrationFormUrl.Trim(),
                    DependentDocumentsJson = string.IsNullOrWhiteSpace(request.DependentDocumentsJson)
                        ? null
                        : request.DependentDocumentsJson,
                    StoreId = request.StoreId
                };
                existing = await repository.AddAsync(existing, cancellationToken);
            }

            var dto = existing.Adapt<EmployeeTaxDeductionDto>();
            dto.EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim();
            dto.EmployeeCode = employee.EmployeeCode;
            return AppResponse<EmployeeTaxDeductionDto>.Success(dto);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreateOrUpdateEmployeeTaxDeduction failed for {EmployeeId}, store {StoreId}", request.EmployeeId, request.StoreId);
            return AppResponse<EmployeeTaxDeductionDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu được giảm trừ gia cảnh. Thử lại sau ít phút."));
        }
    }
}
