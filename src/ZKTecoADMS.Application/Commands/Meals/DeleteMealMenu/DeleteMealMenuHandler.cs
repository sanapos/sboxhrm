using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Meals.DeleteMealMenu;

public class DeleteMealMenuHandler(
    IRepository<MealMenu> menuRepository,
    IRepository<MealMenuItem> itemRepository,
    ISystemNotificationService notificationService,
    ILogger<DeleteMealMenuHandler> logger
) : ICommandHandler<DeleteMealMenuCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(DeleteMealMenuCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var menu = await menuRepository.GetSingleAsync(
                m => m.Id == request.Id && m.StoreId == request.StoreId,
                includeProperties: ["Items", "MealSession"],
                cancellationToken: cancellationToken);

            if (menu == null)
                return AppResponse<bool>.Error("Menu not found");

            var sessionName = menu.MealSession?.Name ?? "";
            var menuDate = menu.Date;

            // Delete items first
            foreach (var item in menu.Items.ToList())
                await itemRepository.DeleteAsync(item, cancellationToken);

            await menuRepository.DeleteAsync(menu, cancellationToken);

            try
            {
                await notificationService.CreateAndSendToStoreEmployeesAsync(
                    request.StoreId,
                    NotificationType.Warning,
                    title: "Đã xóa thực đơn",
                    message: string.IsNullOrWhiteSpace(sessionName) ? $"Thực đơn ngày {menuDate:dd/MM} đã bị xóa" : $"Thực đơn {sessionName} ngày {menuDate:dd/MM} đã bị xóa",
                    relatedEntityType: "MealMenu",
                    categoryCode: "meal");
            }
            catch { /* notification failure should not block main flow */ }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteMealMenu failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa xong thực đơn. Tải lại rồi xóa lại nếu vẫn còn."));
        }
    }
}
