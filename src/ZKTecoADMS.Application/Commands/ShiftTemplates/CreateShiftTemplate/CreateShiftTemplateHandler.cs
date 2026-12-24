using ZKTecoADMS.Application.DTOs.Shifts;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Commands.ShiftTemplates.CreateShiftTemplate;

public class CreateShiftTemplateHandler(IRepository<ShiftTemplate> repository) 
    : ICommandHandler<CreateShiftTemplateCommand, AppResponse<ShiftTemplateDto>>
{
    public async Task<AppResponse<ShiftTemplateDto>> Handle(CreateShiftTemplateCommand request, CancellationToken cancellationToken)
    {
        try
        {
            // Hai ca trùng tên làm xếp lịch / báo cáo / trợ lý AI chọn nhầm ca.
            var name = (request.Name ?? "").Trim();
            if (name.Length == 0) return AppResponse<ShiftTemplateDto>.Error("Tên ca không được để trống");
            var sameName = await repository.GetAllAsync(
                t => t.StoreId == request.StoreId && t.Name.ToLower() == name.ToLower(), cancellationToken: cancellationToken);
            if (sameName.Any())
                return AppResponse<ShiftTemplateDto>.Error($"Đã có ca tên «{name}» — đặt tên khác hoặc sửa ca đang có.");

            var shiftTemplate = new ShiftTemplate
            {
                ManagerId = request.ManagerId,
                StoreId = request.StoreId,
                Name = name,
                Code = request.Code,
                StartTime = request.StartTime,
                EndTime = request.EndTime,
                MaximumAllowedLateMinutes = request.MaximumAllowedLateMinutes,
                MaximumAllowedEarlyLeaveMinutes = request.MaximumAllowedEarlyLeaveMinutes,
                BreakTimeMinutes = request.BreakTimeMinutes,
                LunchBreakStartTime = request.LunchBreakStartTime,
                LunchBreakEndTime = request.LunchBreakEndTime,
                EarlyCheckInMinutes = request.EarlyCheckInMinutes,
                LateGraceMinutes = request.LateGraceMinutes,
                EarlyLeaveGraceMinutes = request.EarlyLeaveGraceMinutes,
                OvertimeMinutesThreshold = request.OvertimeMinutesThreshold,
                EarlyOvertimeMinutesThreshold = request.EarlyOvertimeMinutesThreshold,
                ShiftType = request.ShiftType,
                Description = request.Description,
                IsActive = request.IsActive
            };

            var createdTemplate = await repository.AddAsync(shiftTemplate, cancellationToken);
            
            // Load the manager relationship
            var templateWithManager = await repository.GetSingleAsync(
                t => t.Id == createdTemplate.Id,
                includeProperties: new[] { nameof(ShiftTemplate.Manager) },
                cancellationToken: cancellationToken);
            
            var templateDto = new ShiftTemplateDto
            {
                Id = templateWithManager!.Id,
                ManagerId = templateWithManager.ManagerId,
                ManagerName = templateWithManager.Manager?.UserName ?? string.Empty,
                Name = templateWithManager.Name,
                Code = templateWithManager.Code,
                StartTime = templateWithManager.StartTime,
                EndTime = templateWithManager.EndTime,
                MaximumAllowedLateMinutes = templateWithManager.MaximumAllowedLateMinutes,
                MaximumAllowedEarlyLeaveMinutes = templateWithManager.MaximumAllowedEarlyLeaveMinutes,
                BreakTimeMinutes = templateWithManager.BreakTimeMinutes,
                LunchBreakStartTime = templateWithManager.LunchBreakStartTime,
                LunchBreakEndTime = templateWithManager.LunchBreakEndTime,
                EarlyCheckInMinutes = templateWithManager.EarlyCheckInMinutes,
                LateGraceMinutes = templateWithManager.LateGraceMinutes,
                EarlyLeaveGraceMinutes = templateWithManager.EarlyLeaveGraceMinutes,
                OvertimeMinutesThreshold = templateWithManager.OvertimeMinutesThreshold,
                EarlyOvertimeMinutesThreshold = templateWithManager.EarlyOvertimeMinutesThreshold,
                ShiftType = templateWithManager.ShiftType,
                Description = templateWithManager.Description,
                IsActive = templateWithManager.IsActive,
                CreatedAt = templateWithManager.CreatedAt,
                UpdatedAt = templateWithManager.UpdatedAt
            };

            return AppResponse<ShiftTemplateDto>.Success(templateDto);
        }
        catch (ArgumentException ex)
        {
            return AppResponse<ShiftTemplateDto>.Error(ex.Message);
        }
    }
}
