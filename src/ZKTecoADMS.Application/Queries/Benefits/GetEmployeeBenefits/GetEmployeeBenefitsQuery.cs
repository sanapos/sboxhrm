
using ZKTecoADMS.Application.DTOs.Benefits;

namespace ZKTecoADMS.Application.Queries.Benefits.GetEmployeeBenefits;

public class GetEmployeeBenefitsQuery : IQuery<AppResponse<IEnumerable<EmployeeBenefitDto>>>
{
    public Guid ManagerId { get; set; }
    public Guid? StoreId { get; set; }

    /// <summary>
    /// Quản lý / Trưởng phòng: chỉ hồ sơ lương của chính mình + cấp dưới (null = cả cửa hàng). Kèm theo đó che CCCD,
    /// địa chỉ, tài khoản ngân hàng — màn hồ sơ lương không cần, trước đây trả đủ cho mọi người kể cả chủ cửa hàng.
    /// </summary>
    public HashSet<Guid>? AllowedEmployeeIds { get; set; }
}