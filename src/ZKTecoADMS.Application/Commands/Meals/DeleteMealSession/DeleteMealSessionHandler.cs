using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Meals.DeleteMealSession;

public class DeleteMealSessionHandler(
    IRepository<MealSession> repository,
    ISystemNotificationService notificationService,
    ILogger<DeleteMealSessionHandler> logger
) : ICommandHandler<DeleteMealSessionCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(DeleteMealSessionCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var session = await repository.GetSingleAsync(
                s => s.Id == request.Id && s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (session == null)
                return AppResponse<bool>.Error("Meal session not found");

            var sessionName = session.Name;
            await repository.DeleteAsync(session, cancellationToken);

            try
            {
                await notificationService.CreateAndSendToStoreEmployeesAsync(
                    request.StoreId,
                    NotificationType.Warning,
                    title: "Đã xóa buổi ăn",
                    message: $"Buổi ăn \"{sessionName}\" đã bị xóa",
                    relatedEntityType: "MealSession",
                    categoryCode: "meal");
            }
            catch { /* notification failure should not block main flow */ }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteMealSession failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa được buổi ăn. Thử lại sau ít phút."));
        }
    }
}
