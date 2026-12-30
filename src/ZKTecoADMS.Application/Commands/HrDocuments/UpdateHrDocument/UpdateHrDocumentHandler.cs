using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.HrDocuments.UpdateHrDocument;

public class UpdateHrDocumentHandler(
    IRepository<HrDocument> documentRepository,
    ILogger<UpdateHrDocumentHandler> logger
) : ICommandHandler<UpdateHrDocumentCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(
        UpdateHrDocumentCommand request,
        CancellationToken cancellationToken)
    {
        try
        {
            var document = await documentRepository.GetSingleAsync(
                filter: d => d.Id == request.DocumentId && d.StoreId == request.StoreId && d.IsActive,
                cancellationToken: cancellationToken);

            if (document == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy tài liệu");
            }

            document.Name = request.Name;
            document.Description = request.Description;
            document.DocumentType = request.DocumentType;
            document.EffectiveDate = request.EffectiveDate;
            document.ExpiryDate = request.ExpiryDate;
            document.DocumentNumber = request.DocumentNumber;
            document.IssuedBy = request.IssuedBy;
            document.Notes = request.Notes;
            document.UpdatedAt = DateTime.UtcNow;

            await documentRepository.UpdateAsync(document, cancellationToken);

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UpdateHrDocument failed for {DocumentId}, store {StoreId}", request.DocumentId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu được tài liệu. Thử lại sau ít phút."));
        }
    }
}
