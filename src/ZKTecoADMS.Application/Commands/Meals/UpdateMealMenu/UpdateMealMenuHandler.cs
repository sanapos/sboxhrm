using ZKTecoADMS.Application.DTOs.Meals;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using Mapster;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Meals.UpdateMealMenu;

public class UpdateMealMenuHandler(
    IRepository<MealMenu> menuRepository,
    IRepository<MealMenuItem> itemRepository,
    ISystemNotificationService notificationService,
    ILogger<UpdateMealMenuHandler> logger
) : ICommandHandler<UpdateMealMenuCommand, AppResponse<MealMenuDto>>
{
    public async Task<AppResponse<MealMenuDto>> Handle(UpdateMealMenuCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var menu = await menuRepository.GetSingleAsync(
                m => m.Id == request.Id && m.StoreId == request.StoreId,
                includeProperties: ["Items"],
                cancellationToken: cancellationToken);

            if (menu == null)
                return AppResponse<MealMenuDto>.Error("Menu not found");

            menu.Note = request.Note;

            // Remove old items
            foreach (var item in menu.Items.ToList())
                await itemRepository.DeleteAsync(item, cancellationToken);

            // Add new items
            menu.Items = request.Items.Select((item, index) => new MealMenuItem
            {
                MealMenuId = menu.Id,
                DishName = item.DishName,
                Description = item.Description,
                Category = item.Category,
                SortOrder = item.SortOrder > 0 ? item.SortOrder : index
            }).ToList();

            await menuRepository.UpdateAsync(menu, cancellationToken);

            var result = menu.Adapt<MealMenuDto>();

            var dishNames = string.Join(", ", request.Items.Select(i => i.DishName).Take(3));
            if (request.Items.Count > 3) dishNames += "...";

            try
            {
                await notificationService.CreateAndSendToStoreEmployeesAsync(
                    request.StoreId,
                    NotificationType.Info,
                    title: "Cập nhật thực đơn",
                    message: $"Thực đơn ngày {menu.Date:dd/MM} đã cập nhật: {dishNames}",
                    relatedEntityId: menu.Id,
                    relatedEntityType: "MealMenu",
                    categoryCode: "meal");
            }
            catch { /* notification failure should not block main flow */ }

            return AppResponse<MealMenuDto>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UpdateMealMenu failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<MealMenuDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu xong thực đơn. Tải lại xem đủ món chưa rồi lưu lại."));
        }
    }
}
