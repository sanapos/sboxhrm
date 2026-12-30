using ZKTecoADMS.Application.DTOs.Settings;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Queries.Settings;

// Get Penalty Settings Query
public record GetPenaltySettingsQuery(Guid StoreId) : IQuery<AppResponse<PenaltySettingDto>>;

public class GetPenaltySettingsHandler(
    IRepository<PenaltySetting> repository,
    ILogger<GetPenaltySettingsHandler> logger
) : IQueryHandler<GetPenaltySettingsQuery, AppResponse<PenaltySettingDto>>
{
    public async Task<AppResponse<PenaltySettingDto>> Handle(GetPenaltySettingsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // Filter by StoreId for multi-tenant data isolation
            var settings = await repository.GetSingleAsync(
                s => s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            
            if (settings == null)
            {
                settings = new PenaltySetting { StoreId = request.StoreId };
                settings = await repository.AddAsync(settings, cancellationToken);
            }
            
            return AppResponse<PenaltySettingDto>.Success(settings.Adapt<PenaltySettingDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetPenaltySettings failed for store {StoreId}", request.StoreId);
            return AppResponse<PenaltySettingDto>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được thiết lập phạt. Thử lại sau ít phút."));
        }
    }
}

// Get Insurance Settings Query
public record GetInsuranceSettingsQuery(Guid StoreId) : IQuery<AppResponse<InsuranceSettingDto>>;

public class GetInsuranceSettingsHandler(
    IRepository<InsuranceSetting> repository,
    ILogger<GetInsuranceSettingsHandler> logger
) : IQueryHandler<GetInsuranceSettingsQuery, AppResponse<InsuranceSettingDto>>
{
    public async Task<AppResponse<InsuranceSettingDto>> Handle(GetInsuranceSettingsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // Filter by StoreId for multi-tenant data isolation
            var settings = await repository.GetSingleAsync(
                s => s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            
            if (settings == null)
            {
                // Return default settings
                settings = new InsuranceSetting();
            }
            
            return AppResponse<InsuranceSettingDto>.Success(settings.Adapt<InsuranceSettingDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetInsuranceSettings failed for store {StoreId}", request.StoreId);
            return AppResponse<InsuranceSettingDto>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được thiết lập bảo hiểm. Thử lại sau ít phút."));
        }
    }
}

// Get Tax Settings Query
public record GetTaxSettingsQuery(Guid StoreId) : IQuery<AppResponse<TaxSettingDto>>;

public class GetTaxSettingsHandler(
    IRepository<TaxSetting> repository,
    ILogger<GetTaxSettingsHandler> logger
) : IQueryHandler<GetTaxSettingsQuery, AppResponse<TaxSettingDto>>
{
    public async Task<AppResponse<TaxSettingDto>> Handle(GetTaxSettingsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // Filter by StoreId for multi-tenant data isolation
            var settings = await repository.GetSingleAsync(
                s => s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            
            if (settings == null)
            {
                // Return default settings
                settings = new TaxSetting();
            }
            
            return AppResponse<TaxSettingDto>.Success(settings.Adapt<TaxSettingDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetTaxSettings failed for store {StoreId}", request.StoreId);
            return AppResponse<TaxSettingDto>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được thiết lập thuế. Thử lại sau ít phút."));
        }
    }
}

// Calculate Tax Query
public record CalculateTaxQuery(
    Guid StoreId,
    decimal GrossIncome,
    decimal InsuranceSalary,
    int NumberOfDependents) : IQuery<AppResponse<TaxCalculationDto>>;

public class CalculateTaxHandler(
    IRepository<TaxSetting> taxRepository,
    IRepository<InsuranceSetting> insuranceRepository,
    ILogger<CalculateTaxHandler> logger
) : IQueryHandler<CalculateTaxQuery, AppResponse<TaxCalculationDto>>
{
    public async Task<AppResponse<TaxCalculationDto>> Handle(CalculateTaxQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // Filter by StoreId for multi-tenant data isolation
            var taxSettings = await taxRepository.GetSingleAsync(
                s => s.StoreId == request.StoreId,
                cancellationToken: cancellationToken) ?? new TaxSetting();
            var insuranceSettings = await insuranceRepository.GetSingleAsync(
                s => s.StoreId == request.StoreId,
                cancellationToken: cancellationToken) ?? new InsuranceSetting();

            // Calculate insurance deductions
            var insuranceSalary = Math.Min(request.InsuranceSalary, insuranceSettings.MaxInsuranceSalary);
            var bhxh = insuranceSalary * insuranceSettings.BhxhEmployeeRate / 100;
            var bhyt = insuranceSalary * insuranceSettings.BhytEmployeeRate / 100;
            var bhtn = insuranceSalary * insuranceSettings.BhtnEmployeeRate / 100;
            var totalInsurance = bhxh + bhyt + bhtn;

            // Calculate deductions
            var personalDeduction = taxSettings.PersonalDeduction;
            var dependentDeduction = taxSettings.DependentDeduction * request.NumberOfDependents;
            
            // Calculate taxable income
            var taxableIncome = request.GrossIncome - totalInsurance - personalDeduction - dependentDeduction;
            taxableIncome = Math.Max(0, taxableIncome);

            // Calculate tax using progressive brackets (5 bậc 2026 / tương thích 7 bậc cũ)
            var totalTax = PitTaxCalculator.Calculate(taxSettings, taxableIncome);
            var taxBrackets = new List<TaxBracketCalculationDto>();
            if (totalTax > 0)
            {
                taxBrackets.Add(new TaxBracketCalculationDto
                {
                    Level = 0,
                    TaxRate = 0,
                    TaxableAmount = taxableIncome,
                    TaxAmount = totalTax
                });
            }
            
            var result = new TaxCalculationDto
            {
                GrossIncome = request.GrossIncome,
                TotalInsurance = totalInsurance,
                PersonalDeduction = personalDeduction,
                DependentDeduction = dependentDeduction,
                TaxableIncome = taxableIncome,
                TaxAmount = totalTax,
                NetIncome = request.GrossIncome - totalInsurance - totalTax,
                TaxBrackets = taxBrackets
            };

            return AppResponse<TaxCalculationDto>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CalculateTax failed for store {StoreId}", request.StoreId);
            return AppResponse<TaxCalculationDto>.Error(UserErrorText.For(ex, "Máy chủ chưa tính được thuế. Thử lại sau ít phút."));
        }
    }
}
