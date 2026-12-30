using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.HrDocuments.CreateHrDocument;

public class CreateHrDocumentHandler(
    IRepository<HrDocument> documentRepository,
    IRepository<Employee> employeeRepository,
    ILogger<CreateHrDocumentHandler> logger
) : ICommandHandler<CreateHrDocumentCommand, AppResponse<Guid>>
{
    public async Task<AppResponse<Guid>> Handle(
        CreateHrDocumentCommand request,
        CancellationToken cancellationToken)
    {
        try
        {
            var employeeUserId = request.EmployeeUserId;
            if (request.EmployeeId.HasValue)
            {
                var employee = await employeeRepository.GetSingleAsync(
                    e => e.Id == request.EmployeeId.Value && e.StoreId == request.StoreId && e.Deleted == null,
                    cancellationToken: cancellationToken);
                if (employee == null)
                    return AppResponse<Guid>.Error("Không tìm thấy nhân viên");
                if (!employee.ApplicationUserId.HasValue)
                    return AppResponse<Guid>.Error(
                        "Nhân viên chưa có tài khoản đăng nhập. Vui lòng tạo tài khoản trước khi ghi nhận khen thưởng/kỷ luật.");
                employeeUserId = employee.ApplicationUserId.Value;
            }
            else if (employeeUserId == Guid.Empty)
            {
                return AppResponse<Guid>.Error("Thiếu thông tin nhân viên (employeeId hoặc employeeUserId).");
            }
            else
            {
                // EmployeeUserId phải là tài khoản của một nhân viên cửa hàng này (khóa ngoại AspNetUsers). App cũ
                // có chỗ gửi id hồ sơ nhân viên vào đây → trước đây lỗi 500; giờ nhận cả hai, id lạ thì báo lỗi.
                var target = await employeeRepository.GetSingleAsync(
                    e => e.StoreId == request.StoreId && e.Deleted == null
                         && (e.ApplicationUserId == employeeUserId || e.Id == employeeUserId),
                    cancellationToken: cancellationToken);
                if (target == null)
                    return AppResponse<Guid>.Error("Không tìm thấy nhân viên");
                if (!target.ApplicationUserId.HasValue)
                    return AppResponse<Guid>.Error(
                        "Nhân viên chưa có tài khoản đăng nhập. Vui lòng tạo tài khoản trước khi ghi nhận khen thưởng/kỷ luật.");
                employeeUserId = target.ApplicationUserId.Value;
            }

            var document = new HrDocument
            {
                Id = Guid.NewGuid(),
                StoreId = request.StoreId,
                EmployeeUserId = employeeUserId,
                Name = request.Name,
                Description = request.Description,
                DocumentType = request.DocumentType,
                FilePath = request.FilePath,
                FileName = request.FileName,
                ContentType = request.ContentType,
                FileSize = request.FileSize,
                EffectiveDate = request.EffectiveDate,
                ExpiryDate = request.ExpiryDate,
                DocumentNumber = request.DocumentNumber,
                IssuedBy = request.IssuedBy,
                Notes = request.Notes,
                UploadedByUserId = request.CurrentUserId,
                IsActive = true,
                CreatedAt = DateTime.UtcNow
            };

            await documentRepository.AddAsync(document, cancellationToken);

            return AppResponse<Guid>.Success(document.Id);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreateHrDocument failed for {EmployeeId}, store {StoreId}", request.EmployeeId, request.StoreId);
            return AppResponse<Guid>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu được tài liệu. Thử lại sau ít phút."));
        }
    }
}
