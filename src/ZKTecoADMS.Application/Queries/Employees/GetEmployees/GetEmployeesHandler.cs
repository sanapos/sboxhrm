using ZKTecoADMS.Application.Helpers;
using MediatR;
using ZKTecoADMS.Application.DTOs.Employees;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Queries.Employees.GetEmployees;

public class GetEmployeesHandler(
    IRepositoryPagedQuery<Employee> employeeRepository
    ) 
    : IRequestHandler<GetEmployeesQuery, AppResponse<PagedResult<EmployeeDto>>>
{
    public async Task<AppResponse<PagedResult<EmployeeDto>>> Handle(GetEmployeesQuery request, CancellationToken cancellationToken)
    {
        var subordinateIds = request.SubordinateEmployeeIds;
        var term = VnSearch.FoldText(request.SearchTerm);
        var archivedMode = (request.Archived ?? "").Trim().ToLowerInvariant();
        var archivedAll = archivedMode == "all";
        var archivedOnly = archivedMode == "only";

        var pagedResult = await employeeRepository.GetPagedResultWithProjectionAsync(
            request.PaginationRequest,
            filter: e => e.StoreId == request.StoreId &&
                    (subordinateIds == null || subordinateIds.Contains(e.Id)) &&
                    (request.BranchIds == null || request.BranchIds.Count == 0
                        || (!e.BranchId.HasValue && request.IncludeUnassigned)
                        || (e.BranchId.HasValue && request.BranchIds.Contains(e.BranchId.Value))) &&
                    // Không dấu + không phân biệt hoa thường; tìm được cả họ tên đầy đủ («nguyen van a»).
                    (term == "" ||
                    VnSearch.Fold(e.EmployeeCode).Contains(term) ||
                    VnSearch.Fold(e.LastName + " " + e.FirstName).Contains(term) ||
                    VnSearch.Fold(e.FirstName + " " + e.LastName).Contains(term) ||
                    (e.PersonalEmail != null && VnSearch.Fold(e.PersonalEmail).Contains(term)) ||
                    (e.CompanyEmail != null && VnSearch.Fold(e.CompanyEmail).Contains(term))) &&  
                    (string.IsNullOrEmpty(request.EmploymentType) || (int)e.EmploymentType == int.Parse(request.EmploymentType)) &&
                    (string.IsNullOrEmpty(request.WorkStatus) || (int)e.WorkStatus == int.Parse(request.WorkStatus)) &&
                    (!request.ExcludeResigned || e.WorkStatus != EmployeeWorkStatus.Resigned) &&
                    (archivedAll || (archivedOnly ? e.ArchivedAt != null : e.ArchivedAt == null)),
            projection: e => new EmployeeDto
            {
                Id = e.Id,
                EmployeeCode = e.EmployeeCode,
                FirstName = e.FirstName,
                LastName = e.LastName,
                Gender = e.Gender,
                DateOfBirth = e.DateOfBirth,
                PhotoUrl = e.PhotoUrl,
                NationalIdNumber = e.NationalIdNumber,
                NationalIdIssueDate = e.NationalIdIssueDate,
                NationalIdIssuePlace = e.NationalIdIssuePlace,
                PhoneNumber = e.PhoneNumber,
                PersonalEmail = e.PersonalEmail,
                CompanyEmail = e.CompanyEmail,
                PermanentAddress = e.PermanentAddress,
                TemporaryAddress = e.TemporaryAddress,
                EmergencyContactName = e.EmergencyContactName,
                EmergencyContactPhone = e.EmergencyContactPhone,
                MaritalStatus = e.MaritalStatus,
                Hometown = e.Hometown,
                EducationLevel = e.EducationLevel,
                BankName = e.BankName,
                BankAccountName = e.BankAccountName,
                BankAccountNumber = e.BankAccountNumber,
                IdCardFrontUrl = e.IdCardFrontUrl,
                IdCardBackUrl = e.IdCardBackUrl,
                DepartmentId = e.DepartmentId,
                Department = e.Department,
                Position = e.Position,
                Level = e.Level,
                EmploymentType = e.EmploymentType,
                JoinDate = e.JoinDate,
                ProbationEndDate = e.ProbationEndDate,
                ContractEndDate = e.ContractEndDate,
                WorkStatus = e.WorkStatus,
                DirectManagerEmployeeId = e.DirectManagerEmployeeId,
                DirectManagerName = e.DirectManagerEmployee != null
                    ? e.DirectManagerEmployee.LastName + " " + e.DirectManagerEmployee.FirstName
                    : null,
                ResignationDate = e.ResignationDate,
                ArchivedAt = e.ArchivedAt,
                ResignationReason = e.ResignationReason,
                Pin = e.DeviceUsers.OrderBy(x => x.CreatedAt).Select(x => x.Pin).FirstOrDefault(),
                CardNumber = e.DeviceUsers.OrderBy(x => x.CreatedAt).Select(x => x.CardNumber).FirstOrDefault(),
                DeviceId = e.DeviceUsers.OrderBy(x => x.CreatedAt).Select(x => x.DeviceId).FirstOrDefault(),
                ApplicationUserId = e.ApplicationUserId,
                HasAccount = e.ApplicationUserId != null,
                BranchId = e.BranchId,
                BranchName = e.Branch != null ? e.Branch.Name : null,
            },
            applyOrdering: q => q
                .OrderBy(e => e.WorkStatus == EmployeeWorkStatus.Resigned ? 1 : 0)
                .ThenBy(e => e.LastName)
                .ThenBy(e => e.FirstName)
                .ThenBy(e => e.EmployeeCode)
                .ThenBy(e => e.Id)
        );

        var result = new PagedResult<EmployeeDto>(pagedResult.Items, pagedResult.TotalCount, pagedResult.PageNumber, pagedResult.PageSize);

        
        return AppResponse<PagedResult<EmployeeDto>>.Success(result);
    }
}
