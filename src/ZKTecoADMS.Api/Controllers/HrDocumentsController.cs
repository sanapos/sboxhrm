using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Commands.HrDocuments.CreateHrDocument;
using ZKTecoADMS.Application.Commands.HrDocuments.UpdateHrDocument;
using ZKTecoADMS.Application.Commands.HrDocuments.DeleteHrDocument;
using ZKTecoADMS.Application.Queries.HrDocuments.GetHrDocuments;
using ZKTecoADMS.Application.Queries.HrDocuments.GetExpiringDocuments;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.HrDocuments;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/hr-documents")]
public class HrDocumentsController(IMediator mediator, ZKTecoADMS.Infrastructure.ZKTecoDbContext db) : AuthenticatedControllerBase
{
    private const string OutOfScope = ZKTecoADMS.Api.Services.ApprovalScopeGuard.OutOfScopeMessage;

    /// <summary>
    /// Giấy tờ nhân sự (hợp đồng, CCCD…) theo luật hồ sơ chặt: Admin / Giám đốc / Kế toán cả cửa hàng;
    /// QL / Trưởng phòng mình + cấp dưới; còn lại chỉ của mình. Trả id tài khoản ∪ id hồ sơ (null = cả cửa hàng).
    /// Trước đây API không lọc: ai có quyền xem đều thấy / sửa giấy tờ của mọi nhân viên.
    /// </summary>
    private async Task<HashSet<Guid>?> OwnerScopeAsync()
    {
        if (await VisibleEmployeeIdsAsync() is not { } emps) return null;
        var owners = new HashSet<Guid>(emps) { CurrentUserId };
        foreach (var u in await PayslipVisibleUserIdsAsync() ?? []) owners.Add(u);
        return owners;
    }

    private async Task<bool> DocumentInScopeAsync(Guid id)
    {
        if (await OwnerScopeAsync() is not { } owners) return true;
        var storeId = RequiredStoreId;
        var owner = await db.HrDocuments.AsNoTracking()
            .Where(d => d.Id == id && d.StoreId == storeId)
            .Select(d => (Guid?)d.EmployeeUserId).FirstOrDefaultAsync();
        return owner is not Guid o || owners.Contains(o);
    }

    /// <summary>
    /// Lấy danh sách tài liệu HR
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("HrDocument", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<HrDocumentDto>>>> GetHrDocuments(
        [FromQuery] PaginationRequest request,
        [FromQuery] Guid? employeeUserId = null,
        [FromQuery] Guid? employeeId = null,
        [FromQuery] HrDocumentType? documentType = null,
        [FromQuery] bool? expiredOnly = null,
        [FromQuery] bool? expiringOnly = null,
        [FromQuery] string? searchTerm = null)
    {
        var query = new GetHrDocumentsQuery(
            RequiredStoreId,
            request,
            employeeUserId,
            employeeId,
            documentType,
            expiredOnly,
            expiringOnly,
            searchTerm,
            await OwnerScopeAsync());
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>
    /// Lấy danh sách tài liệu sắp hết hạn
    /// </summary>
    [HttpGet("expiring")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("HrDocument", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ExpiringDocumentDto>>>> GetExpiringDocuments(
        [FromQuery] int daysAhead = 30)
    {
        var query = new GetExpiringDocumentsQuery(RequiredStoreId, daysAhead, await OwnerScopeAsync());
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>
    /// Tạo tài liệu mới
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("HrDocument", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<Guid>>> CreateHrDocument(
        [FromBody] CreateHrDocumentDto request)
    {
        if (await OwnerScopeAsync() is { } owners
            && !(owners.Contains(request.EmployeeUserId) || (request.EmployeeId is Guid eid && owners.Contains(eid))))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<Guid>.Fail(OutOfScope));
        var command = new CreateHrDocumentCommand(
            RequiredStoreId,
            CurrentUserId,
            request.EmployeeUserId,
            request.EmployeeId,
            request.Name,
            request.Description,
            request.DocumentType,
            request.FilePath,
            request.FileName,
            request.ContentType,
            request.FileSize,
            request.EffectiveDate,
            request.ExpiryDate,
            request.DocumentNumber,
            request.IssuedBy,
            request.Notes);

        var result = await mediator.Send(command);
        return Ok(result);
    }

    /// <summary>
    /// Cập nhật tài liệu
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("HrDocument", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> UpdateHrDocument(
        Guid id,
        [FromBody] UpdateHrDocumentDto request)
    {
        if (!await DocumentInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(OutOfScope));
        var command = new UpdateHrDocumentCommand(
            RequiredStoreId,
            id,
            request.Name,
            request.Description,
            request.DocumentType,
            request.EffectiveDate,
            request.ExpiryDate,
            request.DocumentNumber,
            request.IssuedBy,
            request.Notes);

        var result = await mediator.Send(command);
        return Ok(result);
    }

    /// <summary>
    /// Xóa tài liệu
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("HrDocument", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteHrDocument(Guid id)
    {
        if (!await DocumentInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(OutOfScope));
        var command = new DeleteHrDocumentCommand(RequiredStoreId, id);
        var result = await mediator.Send(command);
        return Ok(result);
    }
}

