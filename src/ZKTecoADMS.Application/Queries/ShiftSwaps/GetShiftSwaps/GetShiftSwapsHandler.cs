using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.ShiftSwaps;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Queries.ShiftSwaps.GetShiftSwaps;

public class GetShiftSwapsHandler(
    IRepository<ShiftSwapRequest> shiftSwapRepository,
    ILogger<GetShiftSwapsHandler> logger
) : IQueryHandler<GetShiftSwapsQuery, AppResponse<PagedResult<ShiftSwapRequestDto>>>
{
    public async Task<AppResponse<PagedResult<ShiftSwapRequestDto>>> Handle(
        GetShiftSwapsQuery request,
        CancellationToken cancellationToken)
    {
        try
        {
            var all = request.IsManager && request.VisibleUserIds == null;
            var seen = request.IsManager ? request.VisibleUserIds?.ToList() ?? [] : [];
            var swapRequests = await shiftSwapRepository.GetAllWithIncludeAsync(
                filter: r => r.StoreId == request.StoreId
                    && r.IsActive
                    && (!request.Status.HasValue || r.Status == request.Status.Value)
                    && (request.TargetUserIdOnly
                        ? r.TargetUserId == request.UserId
                        : request.ApprovableOnly
                        ? (all || (seen.Contains(r.RequesterUserId) && seen.Contains(r.TargetUserId)))
                        : (all || r.RequesterUserId == request.UserId || r.TargetUserId == request.UserId
                            || seen.Contains(r.RequesterUserId) || seen.Contains(r.TargetUserId))),
                orderBy: q => q.OrderByDescending(r => r.CreatedAt),
                includes: q => q
                    .Include(r => r.RequesterUser)
                    .Include(r => r.TargetUser)
                    .Include(r => r.RequesterShift)
                    .Include(r => r.TargetShift)
                    .Include(r => r.ApprovedByManager)!,
                skip: (request.PaginationRequest.PageNumber - 1) * request.PaginationRequest.PageSize,
                take: request.PaginationRequest.PageSize,
                cancellationToken: cancellationToken);

            var totalCount = await shiftSwapRepository.CountAsync(
                filter: r => r.StoreId == request.StoreId
                    && r.IsActive
                    && (!request.Status.HasValue || r.Status == request.Status.Value)
                    && (request.TargetUserIdOnly
                        ? r.TargetUserId == request.UserId
                        : request.ApprovableOnly
                        ? (all || (seen.Contains(r.RequesterUserId) && seen.Contains(r.TargetUserId)))
                        : (all || r.RequesterUserId == request.UserId || r.TargetUserId == request.UserId
                            || seen.Contains(r.RequesterUserId) || seen.Contains(r.TargetUserId))),
                cancellationToken: cancellationToken);

            var dtos = swapRequests.Select(r => new ShiftSwapRequestDto
            {
                Id = r.Id,
                StoreId = r.StoreId,
                RequesterUserId = r.RequesterUserId,
                RequesterName = r.RequesterUser != null 
                    ? $"{r.RequesterUser.LastName} {r.RequesterUser.FirstName}" 
                    : "N/A",
                RequesterDate = r.RequesterDate,
                RequesterShiftId = r.RequesterShiftId,
                RequesterShiftName = FormatShiftName(r.RequesterShift),
                TargetUserId = r.TargetUserId,
                TargetName = r.TargetUser != null 
                    ? $"{r.TargetUser.LastName} {r.TargetUser.FirstName}" 
                    : "N/A",
                TargetDate = r.TargetDate,
                TargetShiftId = r.TargetShiftId,
                TargetShiftName = FormatShiftName(r.TargetShift),
                Reason = r.Reason,
                Status = r.Status,
                StatusText = GetStatusText(r.Status),
                TargetAccepted = r.TargetAccepted,
                TargetResponseDate = r.TargetResponseDate,
                ApprovedByManagerId = r.ApprovedByManagerId,
                ApprovedByManagerName = r.ApprovedByManager != null 
                    ? $"{r.ApprovedByManager.LastName} {r.ApprovedByManager.FirstName}" 
                    : null,
                ManagerApprovalDate = r.ManagerApprovalDate,
                RejectionReason = r.RejectionReason,
                Note = r.Note,
                CreatedAt = r.CreatedAt,
                UpdatedAt = r.UpdatedAt
            }).ToList();

            var pagedResult = new PagedResult<ShiftSwapRequestDto>(
                dtos,
                totalCount,
                request.PaginationRequest.PageNumber,
                request.PaginationRequest.PageSize);

            return AppResponse<PagedResult<ShiftSwapRequestDto>>.Success(pagedResult);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetShiftSwaps failed for {UserId}, store {StoreId}", request.UserId, request.StoreId);
            return AppResponse<PagedResult<ShiftSwapRequestDto>>.Error(
                UserErrorText.For(ex, "Máy chủ chưa tải được yêu cầu đổi ca. Thử lại sau ít phút."));
        }
    }

    private static string GetStatusText(ShiftSwapStatus status)
    {
        return status switch
        {
            ShiftSwapStatus.Pending => "Chờ xác nhận",
            ShiftSwapStatus.TargetAccepted => "Chờ quản lý duyệt",
            ShiftSwapStatus.Approved => "Đã duyệt",
            ShiftSwapStatus.RejectedByTarget => "Đồng nghiệp từ chối",
            ShiftSwapStatus.RejectedByManager => "Quản lý từ chối",
            ShiftSwapStatus.Cancelled => "Đã hủy",
            _ => "Không xác định"
        };
    }

    private static string FormatShiftName(ShiftTemplate? shift)
    {
        if (shift == null)
            return "N/A";
        if (!string.IsNullOrWhiteSpace(shift.Name))
            return shift.Name;
        return $"{shift.StartTime:hh\\:mm} - {shift.EndTime:hh\\:mm}";
    }
}
