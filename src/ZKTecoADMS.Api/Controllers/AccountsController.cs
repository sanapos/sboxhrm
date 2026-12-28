using ZKTecoADMS.Application.Authorization;
using Mapster;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Commands.Accounts.UpdateEmployeeAccount;
using ZKTecoADMS.Application.Commands.Accounts.UpdateUserProfile;
using ZKTecoADMS.Application.Commands.Accounts.UpdateUserPassword;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.DeviceUsers.GetDeviceUsersByManager;
using ZKTecoADMS.Application.Queries.Users.GetCurrentUserProfile;
using ZKTecoADMS.Application.Queries.Users.GetStoreAccounts;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Application.Commands.Accounts;
using ZKTecoADMS.Application.Commands.Accounts.BulkCreateEmployeeAccounts;
using ZKTecoADMS.Application.DTOs.Employees;
using ZKTecoADMS.Application.DTOs.Accounts;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.DTOs.SystemAdmin;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class AccountsController(IMediator mediator, UserManager<ApplicationUser> userManager, IDataScopeService dataScopeService, ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    Task<bool> IsStoreOwnerAsync(Guid userId, CancellationToken ct) =>
        dbContext.Stores.AnyAsync(s => s.Id == RequiredStoreId && s.OwnerId == userId, ct);

    /// <summary>
    /// Tài khoản của nhân viên ngoài phạm vi (chi nhánh, phòng ban) người đang xem. Trước đây chỉ kiểm cấp vai trò: quản lý
    /// chi nhánh A thấy và đặt lại được mật khẩu nhân viên chi nhánh B. Tài khoản chưa gắn hồ sơ nhân viên: giữ như cũ.
    /// </summary>
    async Task<HashSet<Guid>> OutOfScopeUserIdsAsync(CancellationToken ct)
    {
        if (await ScopedEmployeeIdsAsync() is not { } scoped) return [];
        var storeId = RequiredStoreId;
        return (await dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.ApplicationUserId != null && e.ApplicationUserId != CurrentUserId && !scoped.Contains(e.Id))
            .Select(e => e.ApplicationUserId!.Value).ToListAsync(ct)).ToHashSet();
    }

    /// <summary>null = được quản lý tài khoản đích (theo phạm vi nhân viên, cấp vai trò, chủ cửa hàng).</summary>
    async Task<string?> DenyManageAsync(ApplicationUser target, CancellationToken ct)
    {
        if (target.Id == CurrentUserId) return null;
        if ((await OutOfScopeUserIdsAsync(ct)).Contains(target.Id)) return ZKTecoADMS.Api.Services.ApprovalScopeGuard.OutOfScopeMessage;
        return AccountRolePolicy.CanManage(
            CurrentUserRole, await IsStoreOwnerAsync(CurrentUserId, ct),
            target.Role, await IsStoreOwnerAsync(target.Id, ct));
    }

    /// <summary>Đăng xuất mọi phiên của tài khoản (đổi vai trò / mật khẩu).</summary>
    Task RevokeSessionsAsync(Guid userId, CancellationToken ct) =>
        dbContext.UserRefreshTokens.Where(rt => rt.ApplicationUserId == userId).ExecuteDeleteAsync(ct);

    /// <summary>Kết quả kiểm tra phiên (20 giây) của tài khoản — xóa để thay đổi có hiệu lực ngay.</summary>
    void EvictAuthCheck(Guid userId) =>
        ZKTecoADMS.Infrastructure.Services.Auth.AuthSessionCache.Evict(
            HttpContext?.RequestServices?.GetService<Microsoft.Extensions.Caching.Memory.IMemoryCache>(), userId);

    /// <summary>
    /// Đổi SecurityStamp → mã truy cập đã cấp (còn vai trò / hồ sơ cũ, sống tới 60 phút) bị từ chối ngay ở
    /// OnTokenValidated. Gọi SAU khi đã lưu thay đổi tài khoản.
    /// </summary>
    async Task InvalidateAccessTokensAsync(Guid userId)
    {
        var fresh = await userManager.FindByIdAsync(userId.ToString());
        if (fresh != null) await userManager.UpdateSecurityStampAsync(fresh);
        EvictAuthCheck(userId);
    }

    /// <summary>
    /// Transaction + khóa PostgreSQL theo cửa hàng quanh «đếm suất tài khoản → tạo / mở khóa»: hai yêu cầu đồng thời
    /// không cùng thấy còn suất. Đã ở trong transaction / không phải PostgreSQL → null (chạy như cũ).
    /// </summary>
    async Task<Microsoft.EntityFrameworkCore.Storage.IDbContextTransaction?> LockAccountLimitAsync(CancellationToken ct)
    {
        if (dbContext.Database.CurrentTransaction != null
            || dbContext.Database.ProviderName != "Npgsql.EntityFrameworkCore.PostgreSQL")
            return null;
        var tx = await dbContext.Database.BeginTransactionAsync(ct);
        await dbContext.Database.ExecuteSqlRawAsync(
            "SELECT pg_advisory_xact_lock(hashtext({0}))", ["account-limit:" + RequiredStoreId], ct);
        return tx;
    }

    /// <summary>Chủ cửa hàng / quản trị nền tảng (không bị giới hạn bởi bảng quyền).</summary>
    async Task<bool> IsStoreAdminAsync(CancellationToken ct) =>
        ModulePermissionDefaults.IsSuperRole(CurrentUserRole) || await IsStoreOwnerAsync(CurrentUserId, ct);

    /// <summary>
    /// Hồ sơ là trưởng chi nhánh / trưởng phòng ban → gắn tài khoản vào hồ sơ này là nhận luôn phạm vi dữ liệu của
    /// chi nhánh / phòng ban đó (DataScopeService) — chỉ chủ cửa hàng được làm.
    /// </summary>
    async Task<string?> DenyManagerProfileLinkAsync(IEnumerable<Guid> employeeIds, CancellationToken ct)
    {
        var ids = employeeIds.Where(id => id != Guid.Empty).Distinct().ToList();
        if (ids.Count == 0 || await IsStoreAdminAsync(ct)) return null;
        var storeId = RequiredStoreId;
        var isManagerProfile =
            await dbContext.Branches.AnyAsync(b => b.StoreId == storeId && b.Deleted == null
                && b.ManagerId != null && ids.Contains(b.ManagerId.Value), ct)
            || await dbContext.Departments.AnyAsync(d => d.StoreId == storeId && d.Deleted == null
                && d.ManagerId != null && ids.Contains(d.ManagerId.Value), ct);
        return isManagerProfile
            ? "Hồ sơ này là trưởng chi nhánh / phòng ban — chỉ chủ cửa hàng mới gắn được tài khoản vào hồ sơ này."
            : null;
    }

    /// <summary>Vai trò mình được gán cho tài khoản khác — màn Tài khoản dùng để lọc lựa chọn và khóa thao tác.</summary>
    [HttpGet("role-policy")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetRolePolicy(CancellationToken cancellationToken)
    {
        var isOwner = await IsStoreOwnerAsync(CurrentUserId, cancellationToken);
        var ownerId = await dbContext.Stores.Where(s => s.Id == RequiredStoreId)
            .Select(s => s.OwnerId).FirstOrDefaultAsync(cancellationToken);
        return Ok(AppResponse<object>.Success(new
        {
            isOwner,
            ownerId,
            myRole = CurrentUserRole,
            // Chức danh riêng (bảng quyền tự đặt) được gán cho tài khoản khác qua PUT {id}/title.
            titles = (await RoleGrantGuard.AssignableTitlesAsync(dbContext, HttpContext.RequestServices,
                    CurrentUserId, CurrentUserRole, isOwner, RequiredStoreId))
                .Select(t => new { code = t.Code, name = t.Name }).ToList(),
            assignableRoles = AccountRolePolicy.AssignableRoles(CurrentUserRole, isOwner)
                .Where(r => !AccountRolePolicy.IsPlatformRole(r)).ToList(),
            ranks = Enum.GetNames<Roles>().ToDictionary(r => r, AccountRolePolicy.RankOf),
        }));
    }

    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<IEnumerable<AccountDto>>>> GetStoreAccounts(CancellationToken cancellationToken)
    {
        var query = new GetStoreAccountsQuery(RequiredStoreId);
        var result = await mediator.Send(query, cancellationToken);
        var hidden = await OutOfScopeUserIdsAsync(cancellationToken);
        if (result.Data != null && hidden.Count > 0) result.Data = result.Data.Where(a => !hidden.Contains(a.Id)).ToList();
        return Ok(result);
    }

    [HttpGet("DeviceUsers")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    public async Task<ActionResult<AppResponse<IEnumerable<AccountDto>>>> GetDeviceUsersByManager(CancellationToken cancellationToken)
    {
        List<Guid>? subordinateUserIds = null;
        if (!IsAdmin)
            subordinateUserIds = await dataScopeService.GetSubordinateUserIdsAsync(CurrentUserId, RequiredStoreId);
        var query = new GetDeviceUsersByManagerQuery(CurrentUserId, subordinateUserIds);
        var result = await mediator.Send(query, cancellationToken);
        return Ok(result);
    }
    
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.Create)]
    public async Task<AppResponse<AccountDto>> CreateEmployeeAccount([FromBody] CreateEmployeeAccountRequest request, CancellationToken cancellationToken)
    {
        var deny = AccountRolePolicy.CanAssign(CurrentUserRole, await IsStoreOwnerAsync(CurrentUserId, cancellationToken),
            request.Role ?? nameof(Roles.Employee));
        if (deny != null) return AppResponse<AccountDto>.Error(deny);
        request.Role = AccountRolePolicy.Canonical(request.Role ?? nameof(Roles.Employee));
        if (request.EmployeeId is Guid linkId
            && await DenyManagerProfileLinkAsync([linkId], cancellationToken) is { } denyLink)
            return AppResponse<AccountDto>.Error(denyLink);
        var command = request.Adapt<CreateEmployeeAccountCommand>();
        command.ManagerId = CurrentUserId;

        await using var limitTx = await LockAccountLimitAsync(cancellationToken);
        var created = await mediator.Send(command, cancellationToken);
        if (limitTx != null)
        {
            if (created.IsSuccess) await limitTx.CommitAsync(cancellationToken);
            else await limitTx.RollbackAsync(cancellationToken);
        }
        return created;
    }

    [HttpPost("bulk")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.Create)]
    public async Task<AppResponse<BulkCreateEmployeeAccountsResult>> BulkCreateEmployeeAccounts(
        [FromBody] BulkCreateEmployeeAccountsRequest request,
        CancellationToken cancellationToken)
    {
        var deny = AccountRolePolicy.CanAssign(CurrentUserRole, await IsStoreOwnerAsync(CurrentUserId, cancellationToken),
            string.IsNullOrWhiteSpace(request.Role) ? nameof(Roles.Employee) : request.Role.Trim());
        if (deny != null) return AppResponse<BulkCreateEmployeeAccountsResult>.Error(deny);
        request.Role = AccountRolePolicy.Canonical(string.IsNullOrWhiteSpace(request.Role) ? nameof(Roles.Employee) : request.Role);
        if (await DenyManagerProfileLinkAsync(request.EmployeeIds ?? [], cancellationToken) is { } denyLink)
            return AppResponse<BulkCreateEmployeeAccountsResult>.Error(denyLink);
        var command = new BulkCreateEmployeeAccountsCommand
        {
            EmployeeIds = request.EmployeeIds,
            Password = request.Password,
            Role = request.Role,
            ManagerId = CurrentUserId
        };
        // Không bọc transaction: handler bỏ qua lỗi từng nhân viên rồi chạy tiếp — trong transaction PostgreSQL một câu
        // lỗi làm hỏng mọi tài khoản sau đó.
        return await mediator.Send(command, cancellationToken);
    }

    [HttpPut("{userId}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.Edit)]
    public async Task<AppResponse<bool>> UpdateEmployeeAccount(Guid userId, [FromBody] UpdateEmployeeAccountRequest request, CancellationToken cancellationToken)
    {
        var target = await userManager.FindByIdAsync(userId.ToString());
        if (target == null || target.StoreId != RequiredStoreId)
            return AppResponse<bool>.Error("Không tìm thấy tài khoản.");
        var deny = await DenyManageAsync(target, cancellationToken);
        if (deny != null) return AppResponse<bool>.Error(deny);

        var roleChanged = !string.IsNullOrWhiteSpace(request.Role)
            && !string.Equals(request.Role, target.Role, StringComparison.OrdinalIgnoreCase);
        if (roleChanged)
        {
            if (target.Id == CurrentUserId)
                return AppResponse<bool>.Error("Không thể tự đổi vai trò của chính mình.");
            deny = AccountRolePolicy.CanAssign(CurrentUserRole, await IsStoreOwnerAsync(CurrentUserId, cancellationToken), request.Role);
            if (deny != null) return AppResponse<bool>.Error(deny);
            request.Role = AccountRolePolicy.Canonical(request.Role);
            roleChanged = !string.Equals(request.Role, target.Role, StringComparison.Ordinal);
        }
        else
        {
            request.Role = null; // giữ nguyên vai trò — không gỡ / gán lại Identity role
        }

        // Gắn hồ sơ nhân viên = nhận phạm vi dữ liệu của hồ sơ đó (trưởng chi nhánh / phòng ban). Không ai tự đổi hồ sơ
        // của chính mình (trừ chủ cửa hàng); gắn vào hồ sơ trưởng CN / PB chỉ chủ cửa hàng.
        var profileChanged = false;
        if (request.EmployeeId is Guid linkId && linkId != Guid.Empty)
        {
            var currentLink = await dbContext.Employees.AsNoTracking()
                .Where(e => e.ApplicationUserId == target.Id && e.Deleted == null)
                .Select(e => (Guid?)e.Id)
                .FirstOrDefaultAsync(cancellationToken);
            profileChanged = currentLink != linkId;
            if (profileChanged)
            {
                if (target.Id == CurrentUserId && !await IsStoreAdminAsync(cancellationToken))
                    return AppResponse<bool>.Error(
                        "Không thể tự đổi hồ sơ nhân viên gắn với tài khoản của chính mình — nhờ cấp trên thực hiện.");
                if (await DenyManagerProfileLinkAsync([linkId], cancellationToken) is { } denyLink)
                    return AppResponse<bool>.Error(denyLink);
            }
        }

        var command = request.Adapt<UpdateEmployeeAccountCommand>();
        command.UserId = userId;
        command.StoreId = RequiredStoreId;
        var result = await mediator.Send(command, cancellationToken);
        // Vai trò và mã hồ sơ nhân viên nằm trong token — đăng xuất để lần đăng nhập sau nhận giá trị mới, và đổi
        // SecurityStamp để mã truy cập đang dùng (vai trò cũ) bị từ chối ngay thay vì sống tới hết hạn.
        if (result.IsSuccess && (roleChanged || profileChanged))
        {
            if (target.Id != CurrentUserId)
                await RevokeSessionsAsync(userId, cancellationToken);
            await InvalidateAccessTokensAsync(userId);
        }

        return result;
    }

    public record SetAccountTitleRequest(string? Title);

    /// <summary>
    /// Gán chức danh riêng (bảng quyền tự đặt) cho tài khoản; <c>title</c> rỗng = trở lại theo vai trò. Vai trò giữ nguyên.
    /// Trước đây chủ tạo được chức danh nhưng không có chỗ nào gán cho nhân viên.
    /// </summary>
    [HttpPut("{userId:guid}/title")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.Edit)]
    public async Task<AppResponse<bool>> SetAccountTitle(
        Guid userId, [FromBody] SetAccountTitleRequest request, CancellationToken cancellationToken)
    {
        var target = await userManager.FindByIdAsync(userId.ToString());
        if (target == null || target.StoreId != RequiredStoreId)
            return AppResponse<bool>.Error("Không tìm thấy tài khoản.");
        if (target.Id == CurrentUserId)
            return AppResponse<bool>.Error("Không thể tự đổi chức danh của chính mình.");
        if (await DenyManageAsync(target, cancellationToken) is { } deny)
            return AppResponse<bool>.Error(deny);

        var title = string.IsNullOrWhiteSpace(request.Title) ? null : request.Title.Trim();
        if (title != null)
        {
            if (ModulePermissionDefaults.IsSuperRole(target.Role ?? ""))
                return AppResponse<bool>.Error("Tài khoản quản trị luôn có toàn quyền — không gán chức danh riêng.");
            var titles = await RoleGrantGuard.AssignableTitlesAsync(dbContext, HttpContext.RequestServices,
                CurrentUserId, CurrentUserRole, await IsStoreOwnerAsync(CurrentUserId, cancellationToken), RequiredStoreId);
            var match = titles.FirstOrDefault(t => t.Code.Equals(title, StringComparison.OrdinalIgnoreCase));
            if (match.Code == null)
                return AppResponse<bool>.Error(
                    "Không gán được chức danh này: chức danh không tồn tại hoặc có quyền vượt quá quyền của bạn.");
            title = match.Code;
        }
        if (string.Equals(target.PermissionRole, title, StringComparison.Ordinal))
            return AppResponse<bool>.Success(true);

        target.PermissionRole = title;
        var saved = await userManager.UpdateAsync(target);
        if (!saved.Succeeded)
            return AppResponse<bool>.Error(saved.Errors.Select(e => e.Description).ToList());
        // Quyền đổi → đăng nhập lại (như đổi vai trò), không chờ bộ nhớ đệm quyền hết hạn.
        await RevokeSessionsAsync(userId, cancellationToken);
        await InvalidateAccessTokensAsync(userId);
        return AppResponse<bool>.Success(true);
    }

    [HttpGet("profile")]
    public async Task<ActionResult<AppResponse<AccountDto>>> GetProfile(CancellationToken cancellationToken)
    {
        var query = new GetCurrentUserProfileQuery(CurrentUserId);
        var result = await mediator.Send(query, cancellationToken);
        return Ok(result);
    }

    /// <summary>
    /// Liên hệ đại lý hỗ trợ cửa hàng hiện tại (Zalo / SĐT).
    /// </summary>
    [HttpGet("store-agent-contact")]
    public async Task<ActionResult<AppResponse<StoreAgentContactDto?>>> GetStoreAgentContact(CancellationToken cancellationToken)
    {
        var store = await dbContext.Stores
            .AsNoTracking()
            .Include(s => s.Agent)
            .FirstOrDefaultAsync(s => s.Id == RequiredStoreId, cancellationToken);

        if (store?.Agent == null || !store.Agent.IsActive)
        {
            return Ok(AppResponse<StoreAgentContactDto?>.Success(null));
        }

        var agent = store.Agent;
        var zaloUrl = BuildAgentZaloUrl(agent.Phone);
        var dto = new StoreAgentContactDto(
            agent.Id,
            agent.Name,
            agent.Code,
            agent.Phone,
            agent.Email,
            agent.Address,
            zaloUrl
        );
        return Ok(AppResponse<StoreAgentContactDto?>.Success(dto));
    }

    private static string? BuildAgentZaloUrl(string? phone)
    {
        if (string.IsNullOrWhiteSpace(phone)) return null;
        var digits = new string(phone.Where(char.IsDigit).ToArray());
        if (digits.StartsWith("84") && digits.Length > 10)
            digits = digits[2..];
        if (digits.StartsWith('0') && digits.Length > 9)
            digits = digits[1..];
        return string.IsNullOrEmpty(digits) ? null : $"https://zalo.me/{digits}";
    }

    [HttpPut("profile")]
    public async Task<ActionResult<AppResponse<AccountDto>>> UpdateProfile([FromBody] UpdateProfileRequest request, CancellationToken cancellationToken)
    {
        var command = new UpdateUserProfileCommand
        {
            UserId = CurrentUserId,
            FirstName = request.FirstName,
            LastName = request.LastName,
            PhoneNumber = request.PhoneNumber
        };
        var result = await mediator.Send(command, cancellationToken);
        return Ok(result);
    }

    [HttpPut("profile/password")]
    public async Task<ActionResult<AppResponse<AccountDto>>> UpdatePassword([FromBody] UpdatePasswordRequest request, CancellationToken cancellationToken)
    {
        var command = new UpdateUserPasswordCommand
        {
            UserId = CurrentUserId,
            CurrentPassword = request.CurrentPassword,
            NewPassword = request.NewPassword
        };
        var result = await mediator.Send(command, cancellationToken);
        if (result.IsSuccess)
        {
            // Đổi mật khẩu = đăng xuất mọi máy khác. Máy đang đổi gửi kèm mã làm mới của nó để giữ phiên; app cũ
            // không gửi thì mọi phiên (kể cả máy này) phải đăng nhập lại bằng mật khẩu mới.
            var keep = string.IsNullOrWhiteSpace(request.KeepRefreshToken) ? null : request.KeepRefreshToken;
            await dbContext.UserRefreshTokens
                .Where(rt => rt.ApplicationUserId == CurrentUserId
                    && (keep == null || (rt.RefreshToken != keep && rt.PreviousRefreshToken != keep)))
                .ExecuteDeleteAsync(cancellationToken);
            EvictAuthCheck(CurrentUserId);
        }
        return Ok(result);
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteAccount(Guid id, CancellationToken cancellationToken)
    {
        var user = await userManager.FindByIdAsync(id.ToString());
        if (user == null || user.StoreId != RequiredStoreId)
        {
            return Ok(AppResponse<bool>.Error("Không tìm thấy tài khoản"));
        }

        // Don't allow deleting yourself or store owner
        if (user.Id == CurrentUserId)
        {
            return Ok(AppResponse<bool>.Error("Không thể xóa tài khoản của chính mình"));
        }
        var denyDelete = await DenyManageAsync(user, cancellationToken);
        if (denyDelete != null) return Ok(AppResponse<bool>.Error(denyDelete));

        var isOwner = await dbContext.Stores.AnyAsync(
            s => s.Id == RequiredStoreId && s.OwnerId == id,
            cancellationToken);
        if (isOwner)
        {
            return Ok(AppResponse<bool>.Error("Không thể xóa tài khoản chủ cửa hàng"));
        }

        // Tài khoản còn đơn từ / ca / suất ăn / hồ sơ… → không xóa (trước đây các dòng này bị XÓA theo tài khoản).
        var blocking = await UserAccountDeleteHelper.FindBlockingDataAsync(dbContext, user.Id, cancellationToken);
        if (blocking.Count > 0)
        {
            return Ok(AppResponse<bool>.Error(
                "Không thể xóa tài khoản vì còn dữ liệu nghiệp vụ: " + string.Join(", ", blocking) + ". "
                + "Hãy dùng «Khóa tài khoản» — tài khoản không đăng nhập được, dữ liệu được giữ và suất gói được trả lại."));
        }

        try
        {
            // Một transaction: gỡ liên kết lỗi giữa chừng thì không để lại tài khoản «nửa xóa».
            await using var tx = await dbContext.Database.BeginTransactionAsync(cancellationToken);

            // Gỡ / chuyển mọi FK trỏ tới user (giữ lịch sử nghiệp vụ: NULL hoặc gán cho người xóa).
            await UserAccountDeleteHelper.DetachReferencesAsync(
                dbContext,
                user.Id,
                CurrentUserId,
                cancellationToken);

            await dbContext.SaveChangesAsync(cancellationToken);

            var result = await userManager.DeleteAsync(user);
            if (!result.Succeeded)
            {
                await tx.RollbackAsync(cancellationToken);
                return Ok(AppResponse<bool>.Error(result.Errors.Select(e => e.Description).ToList()));
            }
            await tx.CommitAsync(cancellationToken);
        }
        catch (DbUpdateException ex)
        {
            var detail = ex.InnerException?.Message ?? ex.Message;
            return Ok(AppResponse<bool>.Error(
                "Không thể xóa tài khoản vì còn dữ liệu liên quan. "
                + "Hãy dùng «Khóa tài khoản» để giải phóng suất gói, hoặc thử lại sau. "
                + $"({detail})"));
        }
        EvictAuthCheck(user.Id);

        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Activate / deactivate a store login account.
    /// Deactivate sets IsActive=false + Identity lockout and frees a package seat.
    /// </summary>
    [HttpPatch("{id}/status")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> SetAccountStatus(
        Guid id,
        [FromBody] SetAccountStatusRequest request,
        CancellationToken cancellationToken,
        [FromServices] IStoreLicenseLimitService storeLicenseLimitService)
    {
        var user = await userManager.FindByIdAsync(id.ToString());
        if (user == null || user.StoreId != RequiredStoreId)
        {
            return Ok(AppResponse<bool>.Error("Không tìm thấy tài khoản"));
        }

        if (user.Id == CurrentUserId)
        {
            return Ok(AppResponse<bool>.Error("Không thể thay đổi trạng thái tài khoản của chính mình"));
        }
        var denyStatus = await DenyManageAsync(user, cancellationToken);
        if (denyStatus != null) return Ok(AppResponse<bool>.Error(denyStatus));

        var isOwner = await dbContext.Stores.AnyAsync(
            s => s.Id == RequiredStoreId && s.OwnerId == id,
            cancellationToken);
        if (isOwner)
        {
            return Ok(AppResponse<bool>.Error("Không thể vô hiệu hóa tài khoản chủ cửa hàng"));
        }

        if (request.IsActive == user.IsActive)
        {
            return Ok(AppResponse<bool>.Success(true));
        }

        if (request.IsActive)
        {
            // Đếm suất + mở khóa trong một khóa theo cửa hàng: hai yêu cầu cùng lúc không cùng lọt qua giới hạn gói.
            await using var limitTx = await LockAccountLimitAsync(cancellationToken);
            var limitCheck = await storeLicenseLimitService.CanAddUserAsync(RequiredStoreId, cancellationToken);
            if (!limitCheck.Ok)
            {
                return Ok(AppResponse<bool>.Error(
                    limitCheck.Error ?? "Cửa hàng đã đạt giới hạn tài khoản theo gói dịch vụ."));
            }

            user.IsActive = true;
            await userManager.SetLockoutEndDateAsync(user, null);
            await userManager.ResetAccessFailedCountAsync(user);
            var updateResult = await userManager.UpdateAsync(user);
            if (!updateResult.Succeeded)
            {
                return Ok(AppResponse<bool>.Error(updateResult.Errors.Select(e => e.Description).ToList()));
            }

            if (limitTx != null) await limitTx.CommitAsync(cancellationToken);
            EvictAuthCheck(user.Id);
            return Ok(AppResponse<bool>.Success(true));
        }

        // Deactivate: free seat + block login/refresh/JWT
        user.IsActive = false;
        await userManager.SetLockoutEnabledAsync(user, true);
        await userManager.SetLockoutEndDateAsync(user, DateTimeOffset.UtcNow.AddYears(100));
        var deactivateResult = await userManager.UpdateAsync(user);
        if (!deactivateResult.Succeeded)
        {
            return Ok(AppResponse<bool>.Error(deactivateResult.Errors.Select(e => e.Description).ToList()));
        }

        var refreshTokens = await dbContext.UserRefreshTokens
            .Where(rt => rt.ApplicationUserId == id)
            .ToListAsync(cancellationToken);
        if (refreshTokens.Count > 0)
        {
            dbContext.RemoveRange(refreshTokens);
            await dbContext.SaveChangesAsync(cancellationToken);
        }
        await ZKTecoADMS.Api.Services.DeviceTokenRegistry.RemoveUserAsync(dbContext, id, cancellationToken);
        EvictAuthCheck(user.Id); // khóa có hiệu lực ngay, không chờ hết 20 giây kiểm tra phiên

        return Ok(AppResponse<bool>.Success(true));
    }

    [HttpPatch("{id}/password")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("UserManagement", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> ResetUserPassword(Guid id, [FromBody] ResetUserPasswordRequest request, CancellationToken cancellationToken)
    {
        var user = await userManager.FindByIdAsync(id.ToString());
        if (user == null || user.StoreId != RequiredStoreId)
        {
            return Ok(AppResponse<bool>.Error("Không tìm thấy tài khoản"));
        }

        // Đặt lại mật khẩu không cần mật khẩu cũ — không dùng cho chính mình (ai chiếm được phiên là đổi được mật khẩu).
        if (user.Id == CurrentUserId)
            return Ok(AppResponse<bool>.Error(
                "Không đặt lại được mật khẩu của chính mình ở đây — vào Hồ sơ cá nhân › Đổi mật khẩu (cần mật khẩu hiện tại)."));

        var denyReset = await DenyManageAsync(user, cancellationToken);
        if (denyReset != null) return Ok(AppResponse<bool>.Error(denyReset));

        var token = await userManager.GeneratePasswordResetTokenAsync(user);
        var result = await userManager.ResetPasswordAsync(user, token, request.Password);
        if (!result.Succeeded)
        {
            return Ok(AppResponse<bool>.Error(result.Errors.Select(e => e.Description).ToList()));
        }

        // Mật khẩu do người khác đặt lại → đăng xuất các phiên cũ của tài khoản đó; ResetPassword đã đổi
        // SecurityStamp nên mã truy cập đang dùng cũng bị từ chối ngay (xóa kết quả kiểm tra phiên đang giữ).
        await RevokeSessionsAsync(user.Id, cancellationToken);
        await ZKTecoADMS.Api.Services.DeviceTokenRegistry.RemoveUserAsync(dbContext, user.Id, cancellationToken);
        EvictAuthCheck(user.Id);

        return Ok(AppResponse<bool>.Success(true));
    }

    private const string DataScopeModule = ZKTecoADMS.Infrastructure.Services.RequestModuleScope.DataScopeModule;
    private static readonly Guid DataScopePermissionId =
        Guid.Parse("11111111-1111-1111-1111-111111111130");

    /// <summary>
    /// Phạm vi chi nhánh / phòng ban tài khoản được xem dữ liệu.
    /// </summary>
    [HttpGet("{userId}/data-scope")]
    [Authorize(Policy = PolicyNames.AtLeastAdmin)]
    [RequireModulePermission("Role", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<UserDataScopeDto>>> GetUserDataScope(Guid userId)
    {
        var storeId = RequiredStoreId;
        var user = await dbContext.Users.AsNoTracking()
            .FirstOrDefaultAsync(u => u.Id == userId && u.StoreId == storeId);
        if (user == null)
            return NotFound(AppResponse<UserDataScopeDto>.Error("Không tìm thấy tài khoản"));

        var role = user.Role ?? "";
        var isAdmin = role.Equals(nameof(Roles.Admin), StringComparison.OrdinalIgnoreCase)
                      || role.Equals(nameof(Roles.Director), StringComparison.OrdinalIgnoreCase)
                      || role.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase);

        var employeeId = await dbContext.Employees.AsNoTracking()
            .Where(e => e.ApplicationUserId == userId && e.StoreId == storeId)
            .Select(e => e.Id)
            .FirstOrDefaultAsync();

        var inheritedBranches = employeeId == Guid.Empty
            ? new List<Guid>()
            : await dbContext.Branches.AsNoTracking()
                .Where(b => b.ManagerId == employeeId && b.StoreId == storeId && b.Deleted == null)
                .Select(b => b.Id)
                .ToListAsync();

        var inheritedDepts = employeeId == Guid.Empty
            ? new List<Guid>()
            : await dbContext.Departments.AsNoTracking()
                .Where(d => d.ManagerId == employeeId && d.StoreId == storeId && d.Deleted == null)
                .Select(d => d.Id)
                .ToListAsync();

        var branchPerms = await dbContext.BranchPermissions.AsNoTracking()
            .Where(bp => bp.UserId == userId &&
                         (bp.StoreId == storeId || bp.StoreId == null) &&
                         bp.IsActive && bp.CanView)
            .Select(bp => new { bp.BranchId, bp.IncludeChildren })
            .ToListAsync();

        var dataScopePermId = await dbContext.Permissions.AsNoTracking()
            .Where(p => p.Module == DataScopeModule)
            .Select(p => (Guid?)p.Id)
            .FirstOrDefaultAsync();

        var allDepartments = false;
        var includeChildDepartments = true;
        var departmentIds = new List<Guid>();
        if (dataScopePermId != null)
        {
            var deptPerms = await dbContext.DepartmentPermissions.AsNoTracking()
                .Where(dp => dp.UserId == userId &&
                             dp.PermissionId == dataScopePermId &&
                             (dp.StoreId == storeId || dp.StoreId == null) &&
                             dp.IsActive && dp.CanView)
                .Select(dp => new { dp.DepartmentId, dp.IncludeChildren })
                .ToListAsync();
            allDepartments = deptPerms.Any(p => p.DepartmentId == null);
            includeChildDepartments = deptPerms.Count == 0 || deptPerms.Any(p => p.IncludeChildren);
            departmentIds = deptPerms.Where(p => p.DepartmentId.HasValue)
                .Select(p => p.DepartmentId!.Value).Distinct().ToList();
        }

        var dto = new UserDataScopeDto
        {
            UserId = user.Id,
            UserName = user.UserName,
            FullName = user.FullName,
            Role = role,
            IsAdmin = isAdmin,
            AllBranches = branchPerms.Any(p => p.BranchId == null),
            IncludeChildBranches = !branchPerms.Any() || branchPerms.Any(p => p.IncludeChildren),
            BranchIds = branchPerms.Where(p => p.BranchId.HasValue).Select(p => p.BranchId!.Value).Distinct().ToList(),
            InheritedBranchIds = inheritedBranches,
            AllDepartments = allDepartments,
            IncludeChildDepartments = includeChildDepartments,
            DepartmentIds = departmentIds,
            InheritedDepartmentIds = inheritedDepts,
        };

        return Ok(AppResponse<UserDataScopeDto>.Success(dto));
    }

    /// <summary>
    /// Gán chi nhánh / phòng ban tài khoản được xem dữ liệu (cộng với quyền trưởng CN/PB).
    /// </summary>
    [HttpPut("{userId}/data-scope")]
    [Authorize(Policy = PolicyNames.AtLeastAdmin)]
    [RequireModulePermission("Role", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<bool>>> UpdateUserDataScope(
        Guid userId, [FromBody] UpdateUserDataScopeRequest request)
    {
        var storeId = RequiredStoreId;
        var user = await dbContext.Users.AsNoTracking()
            .FirstOrDefaultAsync(u => u.Id == userId && u.StoreId == storeId);
        if (user == null)
            return NotFound(AppResponse<bool>.Error("Không tìm thấy tài khoản"));
        var denyScope = await DenyManageAsync(user, HttpContext.RequestAborted);
        if (denyScope != null) return Ok(AppResponse<bool>.Error(denyScope));

        var granter = CurrentUserId.ToString();
        var dataScopePermId = await EnsureDataScopePermissionIdAsync();

        var oldBranches = await dbContext.BranchPermissions
            .Where(bp => bp.UserId == userId && (bp.StoreId == storeId || bp.StoreId == null))
            .ToListAsync();
        dbContext.BranchPermissions.RemoveRange(oldBranches);
        // Giữ quyền Thêm/Sửa/Xóa đã đặt ở màn Chi nhánh cho chi nhánh vẫn còn trong phạm vi; chi nhánh mới mặc định
        // được ghi (quyền thao tác do vai trò quyết định). Trước đây dòng mới để Thêm/Sửa/Xóa = false → tài khoản
        // được gán chi nhánh không tạo được đơn / phiếu / chấm công ở chính chi nhánh đó.
        var oldFlags = oldBranches
            .GroupBy(bp => bp.BranchId ?? Guid.Empty)
            .ToDictionary(g => g.Key, g => (Create: g.Any(x => x.CanCreate), Edit: g.Any(x => x.CanEdit), Delete: g.Any(x => x.CanDelete)));
        BranchPermission Scoped(Guid? branchId)
        {
            var p = NewBranchPermission(userId, branchId, storeId, request.IncludeChildBranches, granter);
            if (oldFlags.TryGetValue(branchId ?? Guid.Empty, out var f))
                (p.CanCreate, p.CanEdit, p.CanDelete) = f;
            return p;
        }

        var oldDepts = await dbContext.DepartmentPermissions
            .Where(dp => dp.UserId == userId &&
                         dp.PermissionId == dataScopePermId &&
                         (dp.StoreId == storeId || dp.StoreId == null))
            .ToListAsync();
        dbContext.DepartmentPermissions.RemoveRange(oldDepts);

        if (request.AllBranches)
        {
            dbContext.BranchPermissions.Add(Scoped(null));
        }
        else
        {
            var branchIds = request.BranchIds.Distinct().ToList();
            var validBranchIds = await dbContext.Branches.AsNoTracking()
                .Where(b => b.StoreId == storeId && b.Deleted == null && branchIds.Contains(b.Id))
                .Select(b => b.Id)
                .ToListAsync();
            foreach (var id in validBranchIds)
            {
                dbContext.BranchPermissions.Add(Scoped(id));
            }
        }

        if (request.AllDepartments)
        {
            dbContext.DepartmentPermissions.Add(NewDeptDataScope(
                userId, null, dataScopePermId, storeId, request.IncludeChildDepartments, granter));
        }
        else
        {
            var deptIds = request.DepartmentIds.Distinct().ToList();
            var validDeptIds = await dbContext.Departments.AsNoTracking()
                .Where(d => d.StoreId == storeId && d.Deleted == null && deptIds.Contains(d.Id))
                .Select(d => d.Id)
                .ToListAsync();
            foreach (var id in validDeptIds)
            {
                dbContext.DepartmentPermissions.Add(NewDeptDataScope(
                    userId, id, dataScopePermId, storeId, request.IncludeChildDepartments, granter));
            }
        }

        await dbContext.SaveChangesAsync();
        // Middleware giữ phạm vi chi nhánh 60 giây — xóa để phạm vi mới có hiệu lực ngay.
        HttpContext.RequestServices.GetService<Microsoft.Extensions.Caching.Memory.IMemoryCache>()
            ?.Remove($"branch-scope:{storeId}:{userId}");
        return Ok(AppResponse<bool>.Success(true));
    }

    private async Task<Guid> EnsureDataScopePermissionIdAsync()
    {
        var existing = await dbContext.Permissions.AsNoTracking()
            .Where(p => p.Module == DataScopeModule)
            .Select(p => p.Id)
            .FirstOrDefaultAsync();
        if (existing != Guid.Empty) return existing;

        dbContext.Permissions.Add(new Permission
        {
            Id = DataScopePermissionId,
            Module = DataScopeModule,
            ModuleDisplayName = "Phạm vi dữ liệu",
            Description = "Chi nhánh / phòng ban tài khoản được xem dữ liệu",
            DisplayOrder = 999,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = "system",
        });
        await dbContext.SaveChangesAsync();
        return DataScopePermissionId;
    }

    private static BranchPermission NewBranchPermission(
        Guid userId, Guid? branchId, Guid storeId, bool includeChildren, string granter) =>
        new()
        {
            Id = Guid.NewGuid(),
            UserId = userId,
            BranchId = branchId,
            StoreId = storeId,
            IncludeChildren = includeChildren,
            CanView = true,
            CanCreate = true,
            CanEdit = true,
            CanDelete = true,
            IsActive = true,
            GrantedBy = granter,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = granter,
        };

    private static DepartmentPermission NewDeptDataScope(
        Guid userId, Guid? departmentId, Guid permissionId, Guid storeId,
        bool includeChildren, string granter) =>
        new()
        {
            Id = Guid.NewGuid(),
            UserId = userId,
            DepartmentId = departmentId,
            PermissionId = permissionId,
            StoreId = storeId,
            IncludeChildren = includeChildren,
            CanView = true,
            IsActive = true,
            GrantedBy = granter,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = granter,
        };
}

public class SetAccountStatusRequest
{
    public bool IsActive { get; set; }
}

public class UpdateEmployeeAccountRequest
{
    public required string Email { get; set; }
    public required string FirstName { get; set; }
    public required string LastName { get; set; }
    public string? PhoneNumber { get; set; }
    public string? UserName { get; set; }
    public string? Role { get; set; }
    public Guid? EmployeeId { get; set; }
}

public class UpdateProfileRequest
{
    public string? FirstName { get; set; }
    public string? LastName { get; set; }
    public string? PhoneNumber { get; set; }
}

public class UpdatePasswordRequest
{
    public required string CurrentPassword { get; set; }
    public required string NewPassword { get; set; }
    /// <summary>Mã làm mới của máy đang đổi mật khẩu — giữ phiên này, đăng xuất các máy khác.</summary>
    public string? KeepRefreshToken { get; set; }
}

public class ResetUserPasswordRequest
{
    public required string Password { get; set; }
}
