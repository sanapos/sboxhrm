using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Communications.DeleteCommunication;

public class DeleteCommunicationHandler(
    IRepository<InternalCommunication> communicationRepository,
    ILogger<DeleteCommunicationHandler> logger
) : ICommandHandler<DeleteCommunicationCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(
        DeleteCommunicationCommand request,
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
                return AppResponse<bool>.Error("Bạn không có quyền xóa bài viết này");
            }

            await communicationRepository.DeleteAsync(communication, cancellationToken);

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteCommunication failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa được bài viết. Thử lại sau ít phút."));
        }
    }
}
