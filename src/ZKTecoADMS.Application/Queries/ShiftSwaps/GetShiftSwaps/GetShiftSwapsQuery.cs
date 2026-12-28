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
    IReadOnlyCollection<Guid>? VisibleUserIds = null,
    // Hàng chờ duyệt: duyệt đổi ca cần quản lý CẢ HAI người, thiếu một người thì bấm duyệt luôn bị từ chối.
    bool ApprovableOnly = false) : IQuery<AppResponse<PagedResult<ShiftSwapRequestDto>>>;
