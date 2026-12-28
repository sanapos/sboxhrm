using ZKTecoADMS.Application.DTOs.Leaves;

namespace ZKTecoADMS.Application.Queries.Leaves.GetPendingLeaves;

public record GetPendingLeavesQuery(Guid StoreId, Guid UserId, bool IsManager, PaginationRequest PaginationRequest, List<Guid>? SubordinateUserIds = null, List<Guid>? SubordinateEmployeeIds = null) : IQuery<AppResponse<PagedResult<LeaveDto>>>;
