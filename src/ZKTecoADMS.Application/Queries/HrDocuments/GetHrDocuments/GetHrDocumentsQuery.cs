using ZKTecoADMS.Application.DTOs.HrDocuments;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Queries.HrDocuments.GetHrDocuments;

public record GetHrDocumentsQuery(
    Guid StoreId,
    PaginationRequest PaginationRequest,
    Guid? EmployeeUserId = null,
    Guid? EmployeeId = null,
    HrDocumentType? DocumentType = null,
    bool? ExpiredOnly = null,
    bool? ExpiringOnly = null,
    string? SearchTerm = null,
    // Phạm vi người xem (null = cả cửa hàng): id tài khoản + id hồ sơ NV được phép (EmployeeUserId lưu một trong hai).
    HashSet<Guid>? AllowedOwnerIds = null
) : IQuery<AppResponse<PagedResult<HrDocumentDto>>>;
