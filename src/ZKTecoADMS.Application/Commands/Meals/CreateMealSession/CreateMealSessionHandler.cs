using ZKTecoADMS.Application.DTOs.Meals;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using Mapster;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Meals.CreateMealSession;

public class CreateMealSessionHandler(
    IRepository<MealSession> mealSessionRepository,
    IRepository<MealSessionShift> mealSessionShiftRepository,
    ISystemNotificationService notificationService,
    ILogger<CreateMealSessionHandler> logger
) : ICommandHandler<CreateMealSessionCommand, AppResponse<MealSessionDto>>
{
    public async Task<AppResponse<MealSessionDto>> Handle(CreateMealSessionCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var mealSession = new MealSession
            {
                Name = request.Name,
                StartTime = request.StartTime,
                EndTime = request.EndTime,
                Description = request.Description,
                PricePerMeal = request.PricePerMeal,
                StoreId = request.StoreId,
                IsActive = true
            };

            await mealSessionRepository.AddAsync(mealSession, cancellationToken);

            if (request.ShiftTemplateIds.Count > 0)
            {
                var shifts = request.ShiftTemplateIds.Select(stId => new MealSessionShift
                {
                    MealSessionId = mealSession.Id,
                    ShiftTemplateId = stId
                }).ToList();

                await mealSessionShiftRepository.AddRangeAsync(shifts, cancellationToken);
            }

            var result = mealSession.Adapt<MealSessionDto>();

            try
            {
                await notificationService.CreateAndSendToStoreEmployeesAsync(
                    request.StoreId,
                    NotificationType.Info,
                    title: "Buổi ăn mới",
                    message: $"Đã thêm buổi ăn \"{mealSession.Name}\" ({mealSession.StartTime:hh\\:mm} - {mealSession.EndTime:hh\\:mm})",
                    relatedEntityId: mealSession.Id,
                    relatedEntityType: "MealSession",
                    categoryCode: "meal");
            }
            catch { /* notification failure should not block main flow */ }

            return AppResponse<MealSessionDto>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreateMealSession failed for store {StoreId}", request.StoreId);
            return AppResponse<MealSessionDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu xong buổi ăn. Tải lại danh sách, chưa thấy buổi ăn thì thêm lại."));
        }
    }
}
