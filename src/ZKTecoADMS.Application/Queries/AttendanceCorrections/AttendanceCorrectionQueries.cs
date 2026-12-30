using System.Linq.Expressions;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.AttendanceCorrections;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Queries.AttendanceCorrections;

// Get All Attendance Corrections Query (for Admin/Manager)
public record GetAttendanceCorrectionsQuery(
    Guid StoreId,
    int Page = 1,
    int PageSize = 10,
    Guid? EmployeeUserId = null,
    CorrectionStatus? Status = null,
    DateTime? FromDate = null,
    DateTime? ToDate = null,
    bool FilterByWorkDate = false,
    Guid? PendingForApproverId = null,
    CorrectionAction? Action = null,
    // Phạm vi quản lý (null = cả cửa hàng): nhân viên được xem + tài khoản của họ.
    IReadOnlyCollection<Guid>? VisibleEmployeeIds = null,
    IReadOnlyCollection<Guid>? VisibleUserIds = null,
    Guid? ViewerUserId = null) : IQuery<AppResponse<PagedResult<AttendanceCorrectionRequestDto>>>;

public class GetAttendanceCorrectionsHandler(
    IRepository<AttendanceCorrectionRequest> correctionRepository,
    IRepository<Employee> employeeRepository,
    ILogger<GetAttendanceCorrectionsHandler> logger
) : IQueryHandler<GetAttendanceCorrectionsQuery, AppResponse<PagedResult<AttendanceCorrectionRequestDto>>>
{
    public async Task<AppResponse<PagedResult<AttendanceCorrectionRequestDto>>> Handle(GetAttendanceCorrectionsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // Phiếu tạo hộ nhân viên không có tài khoản mang tài khoản người tạo → xét theo MÃ nhân viên trước, tài khoản
            // chỉ dùng khi mã trên phiếu không phải mã nhân viên nào (phiếu cũ ghi số PIN).
            var scoped = request.VisibleEmployeeIds != null;
            var seen = request.VisibleEmployeeIds?.ToHashSet() ?? [];
            var users = request.VisibleUserIds?.ToList() ?? [];
            var codes = scoped
                ? (await employeeRepository.GetAllAsync(
                    e => e.StoreId == request.StoreId && e.EmployeeCode != null && e.EmployeeCode != "",
                    cancellationToken: cancellationToken)).Select(e => (e.Id, Code: e.EmployeeCode!)).ToList()
                : [];
            var inCodes = codes.Where(x => seen.Contains(x.Id)).Select(x => x.Code).ToList();
            var outCodes = codes.Where(x => !seen.Contains(x.Id)).Select(x => x.Code).Except(inCodes).ToList();
            var viewer = request.ViewerUserId ?? Guid.Empty;

            // Always filter by StoreId for multi-tenant data isolation
            Expression<Func<AttendanceCorrectionRequest, bool>> filter = a =>
                a.StoreId == request.StoreId &&
                (!scoped ||
                    inCodes.Contains(a.EmployeeCode!) ||
                    (users.Contains(a.EmployeeUserId) && !outCodes.Contains(a.EmployeeCode!)) ||
                    a.ApprovalRecords.Any(r => r.AssignedUserId == viewer)) &&
                (!request.EmployeeUserId.HasValue || a.EmployeeUserId == request.EmployeeUserId.Value) &&
                (!request.Status.HasValue || a.Status == request.Status.Value) &&
                (!request.Action.HasValue || a.Action == request.Action.Value) &&
                (!request.PendingForApproverId.HasValue ||
                    (a.Status == CorrectionStatus.Pending &&
                     a.ApprovalRecords.Any(r =>
                         r.Status == ApprovalStatus.Pending &&
                         r.AssignedUserId == request.PendingForApproverId.Value))) &&
                (!request.FromDate.HasValue ||
                    (request.FilterByWorkDate
                        ? (a.NewDate ?? a.OldDate) >= request.FromDate.Value
                        : a.CreatedAt >= request.FromDate.Value)) &&
                (!request.ToDate.HasValue ||
                    (request.FilterByWorkDate
                        ? (a.NewDate ?? a.OldDate) <= request.ToDate.Value
                        : a.CreatedAt <= request.ToDate.Value));

            var totalCount = await correctionRepository.CountAsync(filter, cancellationToken);

            var items = await correctionRepository.GetAllWithIncludeAsync(
                filter: filter,
                orderBy: q => q.OrderByDescending(a => a.CreatedAt),
                includes: q => q.Include(a => a.EmployeeUser).Include(a => a.ApprovedBy).Include(a => a.ApprovalRecords),
                skip: (request.Page - 1) * request.PageSize,
                take: request.PageSize,
                cancellationToken: cancellationToken);

            var result = new PagedResult<AttendanceCorrectionRequestDto>(
                items.Adapt<List<AttendanceCorrectionRequestDto>>(),
                totalCount,
                request.Page,
                request.PageSize);

            return AppResponse<PagedResult<AttendanceCorrectionRequestDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetAttendanceCorrections failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<PagedResult<AttendanceCorrectionRequestDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được danh sách chỉnh công. Thử lại sau ít phút."));
        }
    }
}

// Get Attendance Correction by Id Query
public record GetAttendanceCorrectionByIdQuery(Guid StoreId, Guid Id) : IQuery<AppResponse<AttendanceCorrectionRequestDto>>;

public class GetAttendanceCorrectionByIdHandler(
    IRepository<AttendanceCorrectionRequest> correctionRepository,
    ILogger<GetAttendanceCorrectionByIdHandler> logger
) : IQueryHandler<GetAttendanceCorrectionByIdQuery, AppResponse<AttendanceCorrectionRequestDto>>
{
    public async Task<AppResponse<AttendanceCorrectionRequestDto>> Handle(GetAttendanceCorrectionByIdQuery request, CancellationToken cancellationToken)
    {
        try
        {
            var correction = await correctionRepository.GetSingleAsync(
                a => a.Id == request.Id && a.StoreId == request.StoreId,
                includeProperties: ["EmployeeUser", "ApprovedBy", "ApprovalRecords"],
                cancellationToken: cancellationToken);
            
            if (correction == null)
            {
                return AppResponse<AttendanceCorrectionRequestDto>.Error("Không tìm thấy đơn sửa công");
            }

            return AppResponse<AttendanceCorrectionRequestDto>.Success(correction.Adapt<AttendanceCorrectionRequestDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetAttendanceCorrectionById failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<AttendanceCorrectionRequestDto>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được yêu cầu chỉnh công này. Thử lại sau ít phút."));
        }
    }
}

// Get My Attendance Corrections Query (for Employee)
public record GetMyAttendanceCorrectionsQuery(
    Guid StoreId,
    Guid EmployeeUserId,
    int Page = 1,
    int PageSize = 10,
    CorrectionStatus? Status = null) : IQuery<AppResponse<PagedResult<AttendanceCorrectionRequestDto>>>;

public class GetMyAttendanceCorrectionsHandler(
    IRepository<AttendanceCorrectionRequest> correctionRepository,
    ILogger<GetMyAttendanceCorrectionsHandler> logger
) : IQueryHandler<GetMyAttendanceCorrectionsQuery, AppResponse<PagedResult<AttendanceCorrectionRequestDto>>>
{
    public async Task<AppResponse<PagedResult<AttendanceCorrectionRequestDto>>> Handle(GetMyAttendanceCorrectionsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // Always filter by StoreId for multi-tenant data isolation
            Expression<Func<AttendanceCorrectionRequest, bool>> filter = a => 
                a.StoreId == request.StoreId &&
                a.EmployeeUserId == request.EmployeeUserId &&
                (!request.Status.HasValue || a.Status == request.Status.Value);

            var totalCount = await correctionRepository.CountAsync(filter, cancellationToken);

            var items = await correctionRepository.GetAllWithIncludeAsync(
                filter: filter,
                orderBy: q => q.OrderByDescending(a => a.CreatedAt),
                includes: q => q.Include(a => a.EmployeeUser).Include(a => a.ApprovedBy).Include(a => a.ApprovalRecords),
                skip: (request.Page - 1) * request.PageSize,
                take: request.PageSize,
                cancellationToken: cancellationToken);

            var result = new PagedResult<AttendanceCorrectionRequestDto>(
                items.Adapt<List<AttendanceCorrectionRequestDto>>(),
                totalCount,
                request.Page,
                request.PageSize);

            return AppResponse<PagedResult<AttendanceCorrectionRequestDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetMyAttendanceCorrections failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<PagedResult<AttendanceCorrectionRequestDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được danh sách chỉnh công. Thử lại sau ít phút."));
        }
    }
}
