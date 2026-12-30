using ZKTecoADMS.Application.DTOs.Departments;
using ZKTecoADMS.Domain.Entities;
using System.Text.Json;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Queries.Departments.GetDepartmentsForSelect;

public class GetDepartmentsForSelectHandler(
    IRepository<Department> departmentRepository,
    ILogger<GetDepartmentsForSelectHandler> logger
) : IQueryHandler<GetDepartmentsForSelectQuery, AppResponse<List<DepartmentSelectDto>>>
{
    public async Task<AppResponse<List<DepartmentSelectDto>>> Handle(
        GetDepartmentsForSelectQuery request, 
        CancellationToken cancellationToken)
    {
        try
        {
            var departments = await departmentRepository.GetAllAsync(
                filter: d => d.StoreId == request.StoreId && d.IsActive,
                orderBy: q => q.OrderBy(d => d.Level).ThenBy(d => d.SortOrder).ThenBy(d => d.Name),
                cancellationToken: cancellationToken);

            var dtos = departments.Select(d => new DepartmentSelectDto
            {
                Id = d.Id,
                Code = d.Code,
                Name = d.Name,
                Level = d.Level,
                ParentDepartmentId = d.ParentDepartmentId,
                Positions = !string.IsNullOrEmpty(d.Positions)
                    ? JsonSerializer.Deserialize<List<string>>(d.Positions)
                    : null
            }).ToList();

            return AppResponse<List<DepartmentSelectDto>>.Success(dtos);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetDepartmentsForSelect failed for store {StoreId}", request.StoreId);
            return AppResponse<List<DepartmentSelectDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được danh sách phòng ban. Thử lại sau ít phút."));
        }
    }
}
