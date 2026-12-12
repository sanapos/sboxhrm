using ZKTecoADMS.Application.Authorization;
using Microsoft.AspNetCore.Identity;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Commands.Accounts;
public class CreateEmployeeAccountHandler(
    UserManager<ApplicationUser> userManager,
    IRepository<Employee> employeeRepository,
    ISystemNotificationService notificationService,
    IStoreLicenseLimitService storeLicenseLimitService
) : ICommandHandler<CreateEmployeeAccountCommand, AppResponse<AccountDto>>
{
    public async Task<AppResponse<AccountDto>> Handle(CreateEmployeeAccountCommand request, CancellationToken cancellationToken)
    {
        var employeeId = request.EmployeeId.HasValue && request.EmployeeId != Guid.Empty
            ? request.EmployeeId
            : null;

        // Validate manager exists if ManagerId is provided
        var manager = await userManager.FindByIdAsync(request.ManagerId.ToString());
        if (manager == null)
        {
            return AppResponse<AccountDto>.Error("Không tìm thấy tài khoản quản lý.");
        }

        // Optionally: Verify the manager has at least Manager role
        // Quyền tạo đã kiểm ở API (UserManagement.Create + cấp vai trò); ở đây chỉ chặn tài khoản cấp thấp.
        var isManager = AccountRolePolicy.RankOf(manager.Role) >= AccountRolePolicy.RankOf(nameof(Roles.DepartmentHead));
        var isAdmin = false;
        if (!isManager && !isAdmin)
        {
            return AppResponse<AccountDto>.Error("Bạn không có quyền tạo tài khoản.");
        }

        Employee? employee = null;
        if (employeeId.HasValue)
        {
            employee = await employeeRepository.GetByIdAsync(employeeId.Value);
            var denyLink = EmployeeAccountLink.Deny(employee, manager.StoreId);
            if (denyLink != null)
            {
                return AppResponse<AccountDto>.Error(denyLink);
            }
        }

        if (manager.StoreId.HasValue)
        {
            var limitCheck = await storeLicenseLimitService.CanAddUserAsync(
                manager.StoreId.Value, cancellationToken);
            if (!limitCheck.Ok)
            {
                return AppResponse<AccountDto>.Error(limitCheck.Error!);
            }
        }

        var duplicate = await AccountContactGuard.DenyDuplicateAsync(userManager, manager.StoreId, null,
            request.UserName, request.Email, request.PhoneNumber, cancellationToken);
        if (duplicate != null)
        {
            return AppResponse<AccountDto>.Error(duplicate);
        }

        var newUser = new ApplicationUser
        {
            UserName = request.UserName,
            Email = request.Email,
            FirstName = request.FirstName,
            LastName = request.LastName,
            PhoneNumber = request.PhoneNumber,
            CreatedAt = DateTime.Now,
            EmailConfirmed = true,
            PhoneNumberConfirmed = true,
            ManagerId  = request.ManagerId,
            StoreId = manager.StoreId,
            Role = request.Role ?? nameof(Roles.Employee),
            IsActive = true
        };
        UserPasswordVisibility.RememberPassword(newUser, request.Password);

        var result = await userManager.CreateAsync(newUser, request.Password);

        if (!result.Succeeded)
        {
            return AppResponse<AccountDto>.Error(result.Errors.Select(e => e.Description).ToList());
        }

        var roleName = request.Role ?? nameof(Roles.Employee);
        if (!Enum.TryParse<Roles>(roleName, ignoreCase: true, out _))
        {
            return AppResponse<AccountDto>.Error($"Vai trò '{roleName}' không hợp lệ.");
        }
        var roleResult = await userManager.AddToRoleAsync(newUser, roleName);
        if (!roleResult.Succeeded)
        {
            return AppResponse<AccountDto>.Error(roleResult.Errors.Select(e => e.Description).ToList());
        }

        if (employee != null)
        {
            employee.ApplicationUserId = newUser.Id;
            await employeeRepository.UpdateAsync(employee);
        }

        try
        {
            await notificationService.CreateAndSendAsync(
                targetUserId: newUser.Id,
                type: NotificationType.Success,
                // «Chào mừng bạn đến SBOX» / «Tên đăng nhập: nv001 · Nguyễn Văn An» (họ trước tên, như mọi chỗ khác).
                title: "Chào mừng bạn đến SBOX",
                message: string.IsNullOrWhiteSpace(newUser.FullName)
                    ? $"Tên đăng nhập: {newUser.UserName}"
                    : $"Tên đăng nhập: {newUser.UserName} · {newUser.FullName.Trim()}",
                relatedEntityId: newUser.Id,
                relatedEntityType: "Account",
                categoryCode: "account",
                storeId: manager.StoreId);
        }
        catch { }

        return AppResponse<AccountDto>.Success(new AccountDto
        {
            Id = newUser.Id,
            Email = request.Email,
            UserName = newUser.UserName!,
            FirstName = request.FirstName,
            LastName = request.LastName,
            PhoneNumber = request.PhoneNumber,
            ManagerId = request.ManagerId,
            EmployeeId = employeeId,
            ManagerName = manager.GetFullName(),
            Roles = [request.Role ?? nameof(Roles.Employee)],
            CreatedAt = newUser.CreatedAt
        });
    }
}