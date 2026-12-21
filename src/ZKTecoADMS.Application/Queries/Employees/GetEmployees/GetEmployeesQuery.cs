using MediatR;
using ZKTecoADMS.Application.DTOs.Employees;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Application.Queries.Employees.GetEmployees;

public class GetEmployeesQuery : IRequest<AppResponse<PagedResult<EmployeeDto>>>
{
    public Guid StoreId { get; set; }
    public PaginationRequest PaginationRequest {get;set;}
    
    public string? SearchTerm { get; set; }
    public string? EmploymentType { get; set; }
    public string? WorkStatus { get; set; }

    public Guid ManagerId { get; set; }

    /// <summary>
    /// Danh sách EmployeeId thuộc phạm vi quản lý (phòng ban + trực tiếp).
    /// Nếu null, dùng ManagerId truyền thống.
    /// </summary>
    public List<Guid>? SubordinateEmployeeIds { get; set; }

    public Guid? BranchId { get; set; }

    /// <summary>Resolved branch IDs (selected branch + optional descendants).</summary>
    public List<Guid>? BranchIds { get; set; }

    /// <summary>Khi lọc theo <see cref="BranchIds"/>: có gồm NV chưa gán chi nhánh (= trụ sở) không.</summary>
    public bool IncludeUnassigned { get; set; } = true;

    /// <summary>Ẩn NV đã nghỉ việc — dùng cho dropdown/picker.</summary>
    public bool ExcludeResigned { get; set; }
    /// <summary>
    /// NV đã xóa khỏi hồ sơ: «exclude» (mặc định — ẩn), «only» (chỉ những người đã xóa, để khôi phục),
    /// «all» (tất cả — chương trình tính lương tính lại kỳ cũ).
    /// </summary>
    public string? Archived { get; set; }
}
