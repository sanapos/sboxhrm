using ZKTecoADMS.Application.Interfaces;

namespace ZKTecoADMS.Tests;

/// <summary>Phạm vi dữ liệu giả cho test controller: người dùng quản lý mọi nhân viên (kiểm phạm vi luôn qua).</summary>
internal sealed class AllowAllDataScope : IDataScopeService
{
    public Task<List<Guid>> GetManagedDepartmentIdsAsync(Guid userId, Guid storeId) => Task.FromResult(new List<Guid>());
    public Task<List<Guid>> GetManagedBranchIdsAsync(Guid userId, Guid storeId) => Task.FromResult(new List<Guid>());
    public Task<List<Guid>> GetSubordinateEmployeeIdsAsync(Guid userId, Guid storeId) => Task.FromResult(new List<Guid>());
    public Task<List<Guid>> GetSubordinateUserIdsAsync(Guid userId, Guid storeId) => Task.FromResult(new List<Guid>());
    public Task<bool> CanAccessEmployeeDataAsync(Guid userId, Guid employeeId, Guid storeId) => Task.FromResult(true);
    public Task<bool> CanActOnBranchAsync(Guid userId, Guid storeId, Guid? branchId, BranchAction action) => Task.FromResult(true);
}
