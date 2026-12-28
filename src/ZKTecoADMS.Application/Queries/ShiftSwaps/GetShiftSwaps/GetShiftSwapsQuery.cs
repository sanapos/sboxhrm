using ZKTecoADMS.Application.DTOs.ShiftSwaps;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Queries.ShiftSwaps.GetShiftSwaps;

public record GetShiftSwapsQuery(
    Guid StoreId,
    Guid UserId,
    bool IsManager,
    PaginationRequest PaginationRequest,
    ShiftSwapStatus? Status = null,
    bool TargetUserIdOnly = false,
    // Tài khoản nhân viên người gọi quản lý (null = cả cửa hàng) — chỉ dùng khi IsManager.
    IReadOnlyCollection<Guid>? VisibleUserIds = null) : IQuery<AppResponse<PagedResult<ShiftSwapRequestDto>>>;
