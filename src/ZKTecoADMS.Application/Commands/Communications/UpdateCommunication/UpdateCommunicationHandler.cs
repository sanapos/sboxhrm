using System.Text.Json;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Communications.UpdateCommunication;

public class UpdateCommunicationHandler(
    IRepository<InternalCommunication> communicationRepository,
    ILogger<UpdateCommunicationHandler> logger
) : ICommandHandler<UpdateCommunicationCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(
        UpdateCommunicationCommand request,
        CancellationToken cancellationToken)
    {
        try
        {
            var communication = await communicationRepository.GetByIdAsync(request.Id, cancellationToken: cancellationToken);
            
            if (communication == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy bài truyền thông");
            }

            if (communication.StoreId != request.StoreId)
            {
                return AppResponse<bool>.Error("Bạn không có quyền chỉnh sửa bài viết này");
            }

            // Update fields if provided
            if (!string.IsNullOrEmpty(request.Title))
                communication.Title = request.Title;
            
            if (!string.IsNullOrEmpty(request.Content))
                communication.Content = request.Content;
            
            if (request.Summary != null)
                communication.Summary = request.Summary;
            
            if (request.ThumbnailUrl != null)
                communication.ThumbnailUrl = request.ThumbnailUrl;
            
            if (request.AttachedImages != null)
                communication.AttachedImages = request.AttachedImages.Any() 
                    ? JsonSerializer.Serialize(request.AttachedImages) 
                    : null;
            
            if (request.Type.HasValue)
                communication.Type = request.Type.Value;
            
            if (request.Priority.HasValue)
                communication.Priority = request.Priority.Value;
            
            if (request.Status.HasValue)
            {
                communication.Status = request.Status.Value;
                if (request.Status.Value == CommunicationStatus.Published && !communication.PublishedAt.HasValue)
                {
                    communication.PublishedAt = DateTime.UtcNow;
                }
            }
            
            if (request.TargetDepartmentId.HasValue)
                communication.TargetDepartmentId = request.TargetDepartmentId;
            
            if (request.PublishedAt.HasValue)
                communication.PublishedAt = request.PublishedAt;
            
            if (request.ExpiresAt.HasValue)
                communication.ExpiresAt = request.ExpiresAt;
            
            if (request.IsPinned.HasValue)
                communication.IsPinned = request.IsPinned.Value;
            
            if (request.Tags != null)
                communication.Tags = request.Tags;

            if (request.IsPublicShareEnabled.HasValue)
            {
                communication.IsPublicShareEnabled = request.IsPublicShareEnabled.Value;
                if (request.IsPublicShareEnabled.Value)
                {
                    if (string.IsNullOrEmpty(communication.PublicShareToken))
                        communication.PublicShareToken = CommunicationShareTokenHelper.Generate();
                }
                else
                {
                    communication.PublicShareToken = null;
                }
            }

            communication.UpdatedAt = DateTime.UtcNow;

            await communicationRepository.UpdateAsync(communication, cancellationToken);

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UpdateCommunication failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu được bài viết. Thử lại sau ít phút."));
        }
    }
}
