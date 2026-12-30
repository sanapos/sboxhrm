using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.HrDocuments.DeleteHrDocument;

public class DeleteHrDocumentHandler(
    IRepository<HrDocument> documentRepository,
    ILogger<DeleteHrDocumentHandler> logger
) : ICommandHandler<DeleteHrDocumentCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(
        DeleteHrDocumentCommand request,
        CancellationToken cancellationToken)
    {
        try
        {
            var document = await documentRepository.GetSingleAsync(
                filter: d => d.Id == request.DocumentId && d.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (document == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy tài liệu");
            }

            // Soft delete
            document.IsActive = false;
            document.UpdatedAt = DateTime.UtcNow;
            await documentRepository.UpdateAsync(document, cancellationToken);

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteHrDocument failed for {DocumentId}, store {StoreId}", request.DocumentId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa được tài liệu. Thử lại sau ít phút."));
        }
    }
}
