using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.Leaves;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Queries.Leaves.GetPendingLeaves;

public class GetPendingLeavesHandler(
    IRepositoryPagedQuery<Leave> repository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    IRepository<Employee> employeeRepository)
    : IQueryHandler<GetPendingLeavesQuery, AppResponse<PagedResult<LeaveDto>>>
{
    public async Task<AppResponse<PagedResult<LeaveDto>>> Handle(GetPendingLeavesQuery request, CancellationToken cancellationToken)
    {
        var subEmployees = request.SubordinateEmployeeIds ?? [];
        var myIds = request.IsManager ? [] : (await employeeRepository.GetAllAsync(
                filter: e => e.ApplicationUserId == request.UserId && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken))
            .Select(e => e.Id).ToList();
        var pagedResult = await repository.GetPagedResultWithIncludesAsync(
            request.PaginationRequest,
            filter: l  => l.StoreId == request.StoreId && l.Status == LeaveStatus.Pending &&
                         (request.IsManager
                             ? (request.SubordinateUserIds == null
                                || (l.EmployeeId != null ? subEmployees.Contains(l.EmployeeId.Value) : request.SubordinateUserIds.Contains(l.EmployeeUserId))
                                || l.ApprovalRecords.Any(r => r.AssignedUserId == request.UserId && r.Status == ApprovalStatus.Pending))
                             : l.EmployeeId != null ? myIds.Contains(l.EmployeeId.Value) : l.EmployeeUserId == request.UserId),
            includes: q => q.Include(l => l.EmployeeUser).Include(l => l.ApprovalRecords),
            cancellationToken: cancellationToken
        );

        var dtos = pagedResult.Items.Adapt<List<LeaveDto>>();

        var shiftIds = dtos.Where(d => d.ShiftId != Guid.Empty).Select(d => d.ShiftId).Distinct().ToList();
        var replacementIds = dtos.Where(d => d.ReplacementEmployeeId.HasValue).Select(d => d.ReplacementEmployeeId!.Value).Distinct().ToList();

        var shiftTemplates = shiftIds.Any()
            ? await shiftTemplateRepository.GetAllAsync(filter: s => shiftIds.Contains(s.Id), cancellationToken: cancellationToken)
            : [];
        var replacementEmployees = replacementIds.Any()
            ? await employeeRepository.GetAllAsync(filter: e => replacementIds.Contains(e.Id), cancellationToken: cancellationToken)
            : [];

        var shiftMap = shiftTemplates.ToDictionary(s => s.Id, s => s.Name);
        var empMap = replacementEmployees.ToDictionary(e => e.Id, e => $"{e.LastName} {e.FirstName}".Trim());

        // Resolve all shift IDs for multi-shift support
        var allShiftIds = dtos.SelectMany(d => d.ShiftIds).Distinct().ToList();
        var extraShiftIds = allShiftIds.Except(shiftIds).ToList();
        if (extraShiftIds.Any())
        {
            var extraShifts = await shiftTemplateRepository.GetAllAsync(filter: s => extraShiftIds.Contains(s.Id), cancellationToken: cancellationToken);
            foreach (var s in extraShifts) shiftMap.TryAdd(s.Id, s.Name);
        }

        foreach (var dto in dtos)
        {
            if (shiftMap.TryGetValue(dto.ShiftId, out var shiftName)) dto.ShiftName = shiftName;
            dto.ShiftNames = dto.ShiftIds.Where(id => shiftMap.ContainsKey(id)).Select(id => shiftMap[id]).ToList();
            if (!dto.ShiftNames.Any() && dto.ShiftName != null) dto.ShiftNames = [dto.ShiftName];
            if (dto.ReplacementEmployeeId.HasValue && empMap.TryGetValue(dto.ReplacementEmployeeId.Value, out var repName))
                dto.ReplacementEmployeeName = repName;
        }

        // Resolve EmployeeName from Employee table when EmployeeId is set
        var leaveEmployeeIds = dtos.Where(d => d.EmployeeId.HasValue).Select(d => d.EmployeeId!.Value).Distinct().ToList();
        if (leaveEmployeeIds.Any())
        {
            var leaveEmployees = await employeeRepository.GetAllAsync(filter: e => leaveEmployeeIds.Contains(e.Id), cancellationToken: cancellationToken);
            var leaveEmpMap = leaveEmployees.ToDictionary(e => e.Id, e => $"{e.LastName} {e.FirstName}".Trim());
            foreach (var dto in dtos)
            {
                if (dto.EmployeeId.HasValue && leaveEmpMap.TryGetValue(dto.EmployeeId.Value, out var empName))
                    dto.EmployeeName = empName;
            }
        }

        return AppResponse<PagedResult<LeaveDto>>.Success(new PagedResult<LeaveDto>(dtos, pagedResult.TotalCount, pagedResult.PageNumber, pagedResult.PageSize));
    }
}
