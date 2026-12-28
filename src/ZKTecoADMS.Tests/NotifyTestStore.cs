using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>Cửa hàng mẫu cho các test thông báo: chi nhánh, tài khoản kèm hồ sơ nhân viên, bảng quyền theo vai trò.</summary>
public sealed class NotifyTestStore
{
    public sealed record Staff(Guid User, Guid Employee);

    readonly Dictionary<string, Guid> _modules = [];
    int _seq;

    public NotifyTestStore()
    {
        Db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking).Options);
        Db.Stores.Add(new Store { Id = Id, Name = "Cửa hàng mẫu", Code = "mau", IsActive = true });
        Db.SaveChanges();
    }

    public Guid Id { get; } = Guid.NewGuid();
    public ZKTecoDbContext Db { get; }

    public Guid Branch(string name, bool headquarter = false, Guid? parent = null, Guid? manager = null)
    {
        var branch = new Branch
        {
            Id = Guid.NewGuid(), StoreId = Id, Code = name, Name = name, IsHeadquarter = headquarter, ParentBranchId = parent,
            ManagerId = manager, IsActive = true, SortOrder = ++_seq,
        };
        Db.Branches.Add(branch);
        Db.SaveChanges();
        return branch.Id;
    }

    public Guid Department(string name, Guid? head = null, Guid? parent = null)
    {
        var department = new Department
        {
            Id = Guid.NewGuid(), StoreId = Id, Code = name, Name = name, ManagerId = head, ParentDepartmentId = parent, IsActive = true,
        };
        Db.Departments.Add(department);
        Db.SaveChanges();
        return department.Id;
    }

    /// <summary>Tài khoản không có hồ sơ nhân viên.</summary>
    public Guid Account(Roles role, bool active = true, string? title = null, Guid? store = null)
    {
        var id = Guid.NewGuid();
        Db.Users.Add(new ApplicationUser
        {
            Id = id, StoreId = store ?? Id, Email = $"{role}{++_seq}@test", UserName = $"{role}{_seq}@test", IsActive = active,
            Role = role.ToString(), PermissionRole = title, FirstName = _seq.ToString(), LastName = role.ToString(),
            CreatedAt = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddMinutes(_seq),
        });
        Db.SaveChanges();
        return id;
    }

    /// <summary>Tài khoản kèm hồ sơ nhân viên; <paramref name="boss"/>, <paramref name="department"/> theo hồ sơ.</summary>
    public Staff Person(Roles role, Guid? branch = null, Guid? boss = null, Guid? department = null, bool active = true, string? title = null)
    {
        var user = Account(role, active, title);
        return new Staff(user, Profile(user, branch, boss, department));
    }

    public Guid Profile(Guid? user, Guid? branch = null, Guid? boss = null, Guid? department = null)
    {
        var employee = new Employee
        {
            Id = Guid.NewGuid(), StoreId = Id, EmployeeCode = $"NV{++_seq}", FirstName = $"{_seq}", LastName = "Nhân viên",
            ApplicationUserId = user, BranchId = branch, DirectManagerEmployeeId = boss, DepartmentId = department,
            WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
        };
        Db.Employees.Add(employee);
        Db.SaveChanges();
        return employee.Id;
    }

    /// <summary>Đứng tên cửa hàng.</summary>
    public void OwnedBy(Guid user) => Edit(() => Db.Stores.AsTracking().Single(s => s.Id == Id).OwnerId = user);

    public void Lock(Guid user) => Edit(() => Db.Users.AsTracking().Single(u => u.Id == user).IsActive = false);

    public void ManagedBy(Guid branch, Guid employee) => Edit(() => Db.Branches.AsTracking().Single(b => b.Id == branch).ManagerId = employee);

    /// <summary>Dòng quyền của một vai trò / chức danh; <paramref name="common"/> = dòng dùng chung mọi cửa hàng.</summary>
    public void Grant(string role, string module, bool view = true, bool approve = false, bool create = false, bool edit = false,
        bool common = false, bool active = true)
    {
        Db.RolePermissions.Add(new RolePermission
        {
            Id = Guid.NewGuid(), StoreId = common ? null : Id, RoleName = role, RoleDisplayName = role, PermissionId = ModuleId(module),
            CanView = view, CanApprove = approve, CanCreate = create, CanEdit = edit, IsActive = active,
        });
        Db.SaveChanges();
    }

    /// <summary>Quyền mặc định của mọi vai trò cho các chức năng cần thử.</summary>
    public void GrantDefaults(params string[] modules)
    {
        foreach (var role in new[]
                 {
                     Roles.Director, Roles.Manager, Roles.DepartmentHead, Roles.Accountant, Roles.Cashier, Roles.Waiter, Roles.Kitchen,
                     Roles.Employee,
                 })
            foreach (var module in modules)
            {
                var (view, create, edit, _, _, approve) = ModulePermissionDefaults.Get(role.ToString(), module);
                Grant(role.ToString(), module, view, approve, create, edit);
            }
    }

    public Guid ModuleId(string module)
    {
        if (_modules.TryGetValue(module, out var id)) return id;
        id = _modules[module] = Guid.NewGuid();
        Db.Permissions.Add(new Permission { Id = id, Module = module, ModuleDisplayName = module });
        Db.SaveChanges();
        return id;
    }

    void Edit(Action change)
    {
        change();
        Db.SaveChanges();
        Db.ChangeTracker.Clear();
    }

    /// <summary>Gọi API với tư cách một tài khoản của cửa hàng này.</summary>
    public T As<T>(T controller, Guid user, Roles role) where T : ControllerBase
    {
        controller.ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(
                [
                    new Claim(ClaimTypeNames.StoreId, Id.ToString()), new Claim("id", user.ToString()),
                    new Claim(ClaimTypes.Email, "test@sbox.vn"), new Claim(ClaimTypes.Role, role.ToString()),
                ], "test")),
            },
        };
        return controller;
    }
}
