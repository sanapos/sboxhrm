using Microsoft.Extensions.DependencyInjection;
﻿using ZKTecoADMS.Domain.Exceptions;
using Microsoft.AspNetCore.Authorization;
using System.Security.Claims;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers.Base;

[Authorize]
public abstract class AuthenticatedControllerBase : ControllerBase
{
    protected Guid CurrentUserId => GetCurrentUserId();
    
    protected string CurrentUserRole => GetCurrentUserRole();

    protected Guid? EmployeeId => GetEmployeeId();
    
    protected Guid? ManagerId => GetManagerId();
    
    /// <summary>
    /// Lấy StoreId của user hiện tại từ JWT token
    /// </summary>
    protected Guid? CurrentStoreId => GetCurrentStoreId();
    
    /// <summary>
    /// Lấy StoreId bắt buộc - throw exception nếu không có
    /// </summary>
    protected Guid RequiredStoreId => GetRequiredStoreId();

    /// <summary>
    /// Chi nhánh đang thao tác (null nếu cửa hàng chưa dùng chi nhánh). Gán cho chứng từ mới TRƯỚC khi lưu để các bước
    /// trừ / nhập kho, lô, seri trong cùng yêu cầu biết đúng chi nhánh (interceptor chỉ gán khi lưu).
    /// </summary>
    protected Guid? WorkBranchId =>
        BranchScopeExtensions.BranchContext(HttpContext) is { StoreUsesBranches: true } b
            ? (b.CurrentBranchId ?? b.HeadquarterBranchId) : null;

    protected bool IsAdmin => CurrentUserRole.Equals(nameof(Roles.Admin), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.Director), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase);
    
    protected bool IsManager => IsAdmin
        || CurrentUserRole.Equals(nameof(Roles.Manager), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.DepartmentHead), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.Agent), StringComparison.OrdinalIgnoreCase);
    
    /// <summary>
    /// Nhân viên tự phục vụ — chỉ thấy dữ liệu của mình: Nhân viên, Thu ngân, Phục vụ, Người dùng.
    /// (Trước đây chỉ Employee → thu ngân / phục vụ rơi vào nhánh «phạm vi quản lý»: thấy phiếu ứng / phạt
    /// của cả cửa hàng nhưng không thấy hồ sơ của chính mình.)
    /// </summary>
    protected bool IsEmployee =>
        CurrentUserRole.Equals(nameof(Roles.Employee), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.Cashier), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.Waiter), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.Kitchen), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.User), StringComparison.OrdinalIgnoreCase);

    /// <summary>Xem dữ liệu nhân sự cả cửa hàng (đọc): Admin / Giám đốc và Kế toán (tính lương cho mọi người).</summary>
    protected bool SeesWholeStore => IsAdmin || IsAccountant;

    /// <summary>Được xem / sửa giá vốn (quyền «Xem giá vốn & lợi nhuận» — PosViewCost).</summary>
    protected async Task<bool> CanViewCostAsync()
    {
        // Cùng luật với MaskCostDataAttribute: chỉ chủ cửa hàng / quản trị nền tảng bỏ qua quyền; Giám đốc theo ô
        // «Xem giá vốn» (trước đây Giám đốc sửa được giá vốn nhưng API đọc lại bị che giá vốn).
        if (ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole)) return true;
        var svc = HttpContext.RequestServices
            .GetRequiredService<ZKTecoADMS.Application.Interfaces.IModulePermissionService>();
        Guid? storeId = Guid.TryParse(User.FindFirst("storeId")?.Value, out var sid) ? sid : null;
        return await svc.HasPermissionAsync(CurrentUserId, CurrentUserRole, storeId,
            "PosViewCost", ZKTecoADMS.Application.Constants.ModulePermissionAction.View);
    }

    protected bool IsAccountant =>
        CurrentUserRole.Equals(nameof(Roles.Accountant), StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Ai được xem phiếu lương của ai (chốt 14/12/2026): Admin / Giám đốc / Kế toán — cả cửa hàng;
    /// Quản lý / Trưởng phòng — chính mình + nhân viên CẤP DƯỚI (báo cáo trực tiếp, cây cấp dưới, phòng ban quản lý),
    /// không phải cả cửa hàng hay cả chi nhánh; còn lại — chỉ của mình.
    /// Trả null = cả cửa hàng; ngược lại là tập ApplicationUserId được xem.
    /// </summary>
    protected async Task<HashSet<Guid>?> PayslipVisibleUserIdsAsync()
    {
        if (SeesWholeStore) return null;
        var allowed = new HashSet<Guid> { CurrentUserId };
        if (IsManager)
        {
            var scope = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Application.Interfaces.IDataScopeService>();
            foreach (var id in await scope.GetSubordinateUserIdsAsync(CurrentUserId, RequiredStoreId))
                allowed.Add(id);
        }
        return allowed;
    }

    /// <summary>
    /// Kiểm một quyền chức năng trong thân API (khi điều kiện tùy dữ liệu, không đặt được attribute).
    /// Chủ cửa hàng luôn có.
    /// </summary>
    protected async Task<bool> HasModuleActionAsync(string module,
        ZKTecoADMS.Application.Constants.ModulePermissionAction action, CancellationToken ct = default)
    {
        if (IsAdmin) return true;
        var svc = HttpContext.RequestServices
            .GetService<ZKTecoADMS.Application.Interfaces.IModulePermissionService>();
        if (svc == null) return false;
        return await svc.HasPermissionAsync(CurrentUserId, CurrentUserRole, CurrentStoreId, module, action, ct);
    }

    /// <summary>
    /// Lý do không được duyệt / từ chối / bỏ duyệt / chi đơn này (nhân viên ngoài phạm vi quản lý, hoặc đơn của chính
    /// mình); null = được phép. Thao tác hàng loạt gọi cho từng đơn (đơn bị chặn tính là thất bại). Xem
    /// <see cref="Services.ApprovalScopeGuard"/>.
    /// </summary>
    protected Task<string?> DenyApprovalAsync(Services.ApprovalScopeGuard.Kind kind, Guid id) =>
        HttpContext.RequestServices.GetRequiredService<Services.ApprovalScopeGuard>()
            .DenyAsync(kind, id, CurrentUserId, RequiredStoreId, CurrentUserRole, HttpContext.RequestAborted);

    /// <summary>QL / kế toán / admin — xem & thao tác hồ sơ công tác của người khác trong store.</summary>
    protected bool IsBusinessTripPrivileged => IsManager || IsAdmin || IsAccountant;
    
    protected string? CurrentUserEmail => User.FindFirst(ClaimTypes.Email)?.Value;

    /// <summary>
    /// Tên hiện cho người khác thấy khi tài khoản này giữ một đơn / bàn («Bàn đang mở trên …»): họ tên trong token,
    /// thiếu thì email, cuối cùng là 8 ký tự đầu mã tài khoản. Trước đây ghi thẳng email đăng nhập
    /// («qa.cashier.db017c@…») thay vì tên nhân viên.
    /// </summary>
    protected string LockDisplayName => LockDisplayNameOf(
        User.FindFirst(ClaimTypes.Name)?.Value, CurrentUserEmail, CurrentUserId);

    internal static string LockDisplayNameOf(string? fullName, string? email, Guid userId)
    {
        var name = string.Join(' ', (fullName ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries));
        if (name.Length > 0) return name;
        if (!string.IsNullOrWhiteSpace(email)) return email.Trim();
        return userId.ToString("N")[..8];
    }

    /// <summary>SuperAdmin được phép gia hạn vượt giới hạn 3 lần/shop.</summary>
    protected const string StoreRenewalBypassEmail = "sanapos.vn@gmail.com";

    protected const int MaxStoreRenewals = 3;

    protected bool CanBypassStoreRenewalLimit =>
        CurrentUserRole.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase)
        && string.Equals(CurrentUserEmail, StoreRenewalBypassEmail, StringComparison.OrdinalIgnoreCase);

    /// <summary>Khoá / mở / gia hạn / bật-tắt cửa hàng có hiệu lực ngay với StoreLicenseMiddleware (cache 60s).</summary>
    protected void InvalidateStoreAccessCache(IEnumerable<Guid> storeIds)
    {
        var cache = HttpContext?.RequestServices.GetService(typeof(IMemoryCache)) as IMemoryCache;
        if (cache == null) return;
        foreach (var id in storeIds)
            cache.Remove(StoreLicenseHelper.AccessCacheKey(id));
    }

    protected void InvalidateStoreAccessCache(Guid storeId) => InvalidateStoreAccessCache([storeId]);

    protected bool IsStoreRenewalLimitReached(int renewalCount) =>
        renewalCount >= MaxStoreRenewals && !CanBypassStoreRenewalLimit;

    /// <summary>Chỉ sanapos.vn@gmail.com — nhập số ngày gia hạn tùy ý.</summary>
    protected bool CanUseCustomStoreRenewalDays => CanBypassStoreRenewalLimit;

    protected bool TryValidateRenewalDays(int days, out string errorMessage)
    {
        if (days <= 0)
        {
            errorMessage = "Số ngày gia hạn phải lớn hơn 0";
            return false;
        }

        if (!StoreRenewalHelper.IsAllowedRenewalDays(days, CanUseCustomStoreRenewalDays))
        {
            errorMessage = StoreRenewalHelper.PresetOnlyMessage;
            return false;
        }

        errorMessage = string.Empty;
        return true;
    }

    protected bool IsCrossStoreNotificationUser =>
        CurrentUserRole.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase)
        || CurrentUserRole.Equals(nameof(Roles.Agent), StringComparison.OrdinalIgnoreCase);

    private Guid GetCurrentUserId()
    {
        var userIdClaim = User.FindFirst("id")?.Value ?? User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdClaim) || !Guid.TryParse(userIdClaim, out var userId))
        {
            throw new UnauthorizedException("User ID not found in token.");
        }
        return userId;
    }
    
    private string GetCurrentUserRole()
    {
        var roleClaim = User.FindFirst(ClaimTypes.Role)?.Value;
        if (string.IsNullOrEmpty(roleClaim))
        {
            throw new UnauthorizedException("User role not found in token.");
        }
        return roleClaim;
    }

    private Guid? GetEmployeeId()
    {
        var employeeIdClaim = User.FindFirst(ClaimTypeNames.EmployeeId)?.Value;
        if (string.IsNullOrEmpty(employeeIdClaim) || !Guid.TryParse(employeeIdClaim, out var employeeId))
        {
            return null;
        }
        return employeeId;
    }

    private Guid? GetManagerId()
    {
        var managerIdClaim = User.FindFirst(ClaimTypeNames.ManagerId)?.Value;
        if (string.IsNullOrEmpty(managerIdClaim) || !Guid.TryParse(managerIdClaim, out var managerId))
        {
            return null;
        }
        return managerId;
    }
    
    protected Guid? GetCurrentStoreId()
    {
        var storeIdClaim = User.FindFirst(ClaimTypeNames.StoreId)?.Value;
        if (string.IsNullOrEmpty(storeIdClaim) || !Guid.TryParse(storeIdClaim, out var storeId))
        {
            return null;
        }
        return storeId;
    }
    
    private Guid GetRequiredStoreId()
    {
        var storeId = GetCurrentStoreId();
        if (!storeId.HasValue)
        {
            throw new UnauthorizedException("Store ID not found in token. User must belong to a store.");
        }
        return storeId.Value;
    }
} 