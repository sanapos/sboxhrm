using ZKTecoADMS.Application.DTOs.Meals;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using Mapster;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Meals.CreateMealMenu;

public class CreateMealMenuHandler(
    IRepository<MealMenu> menuRepository,
    IRepository<MealSession> sessionRepository,
    ISystemNotificationService notificationService,
    ILogger<CreateMealMenuHandler> logger
) : ICommandHandler<CreateMealMenuCommand, AppResponse<MealMenuDto>>
{
    public async Task<AppResponse<MealMenuDto>> Handle(CreateMealMenuCommand request, CancellationToken cancellationToken)
    {
        try
        {
            // Check for existing menu with same date + session + store (upsert)
            var existing = await menuRepository.GetSingleAsync(
                m => m.Date == request.Date.Date
                     && m.MealSessionId == request.MealSessionId
                     && m.StoreId == request.StoreId,
                includeProperties: ["Items"],
                cancellationToken: cancellationToken);

            MealMenu menu;
            if (existing != null)
            {
                // Update existing menu instead of creating duplicate
                existing.Note = request.Note;
                existing.IsActive = true;
                // Remove old items
                existing.Items.Clear();
                existing.Items = request.Items.Select((item, index) => new MealMenuItem
                {
                    MealMenuId = existing.Id,
                    DishName = item.DishName,
                    Description = item.Description,
                    Category = item.Category,
                    SortOrder = item.SortOrder > 0 ? item.SortOrder : index
                }).ToList();
                await menuRepository.UpdateAsync(existing, cancellationToken);
                menu = existing;
            }
            else
            {
                menu = new MealMenu
                {
                    Date = request.Date.Date,
                    DayOfWeek = request.Date.DayOfWeek,
                    MealSessionId = request.MealSessionId,
                    Note = request.Note,
                    StoreId = request.StoreId,
                    IsActive = true,
                    Items = request.Items.Select((item, index) => new MealMenuItem
                    {
                        DishName = item.DishName,
                        Description = item.Description,
                        Category = item.Category,
                        SortOrder = item.SortOrder > 0 ? item.SortOrder : index
                    }).ToList()
                };
                await menuRepository.AddAsync(menu, cancellationToken);
            }

            var result = menu.Adapt<MealMenuDto>();

            // Notify all employees about new menu
            var session = await sessionRepository.GetSingleAsync(
                s => s.Id == request.MealSessionId, cancellationToken: cancellationToken);
            var sessionName = session?.Name ?? "";
            var dishNames = string.Join(", ", request.Items.Select(i => i.DishName).Take(3));
            if (request.Items.Count > 3) dishNames += "...";

            try
            {
                await notificationService.CreateAndSendToStoreEmployeesAsync(
                    request.StoreId,
                    NotificationType.Info,
                    title: string.IsNullOrWhiteSpace(sessionName) ? $"🍽️ Thực đơn {request.Date:dd/MM}" : $"🍽️ Thực đơn {sessionName} · {request.Date:dd/MM}",
                    message: string.IsNullOrWhiteSpace(dishNames) ? "Chạm để xem thực đơn" : dishNames,
                    relatedEntityId: menu.Id,
                    relatedEntityType: "MealMenu",
                    categoryCode: "meal");
            }
            catch { /* notification failure should not block main flow */ }

            return AppResponse<MealMenuDto>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreateMealMenu failed for {MealSessionId}, store {StoreId}", request.MealSessionId, request.StoreId);
            return AppResponse<MealMenuDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu được thực đơn. Thử lại sau ít phút."));
        }
    }
}
