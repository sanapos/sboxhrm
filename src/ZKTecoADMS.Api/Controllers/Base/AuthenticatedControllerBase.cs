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
    /// Trưởng phòng chỉ thấy phòng mình và cấp dưới — không cộng nhân viên cùng chi nhánh (chốt 27/12/2026): phần lớn
    /// trưởng phòng chưa gán chi nhánh nên được tính là trụ sở, xem được SĐT và số tài khoản của mọi phòng khác.
    /// </summary>
    protected bool IsDepartmentHead =>
        CurrentUserRole.Equals(nameof(Roles.DepartmentHead), StringComparison.OrdinalIgnoreCase);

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
    /// Hồ sơ nhân viên (Employee.Id) được xem dữ liệu lương / cá nhân — cùng luật <see cref="PayslipVisibleUserIdsAsync"/>:
    /// null = cả cửa hàng; Quản lý / Trưởng phòng = hồ sơ của mình + cấp dưới; còn lại = hồ sơ của mình.
    /// </summary>
    protected async Task<HashSet<Guid>?> VisibleEmployeeIdsAsync()
    {
        if (SeesWholeStore) return null;
        var storeId = RequiredStoreId;
        var db = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
        var me = CurrentUserId;
        var allowed = (await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.ToListAsync(
                db.Employees.Where(e => e.StoreId == storeId && e.ApplicationUserId == me).Select(e => e.Id)))
            .ToHashSet();
        if (IsManager)
        {
            var scope = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Application.Interfaces.IDataScopeService>();
            foreach (var id in await scope.GetSubordinateEmployeeIdsAsync(CurrentUserId, storeId))
                allowed.Add(id);
        }
        return allowed;
    }

    /// <summary>
    /// Phạm vi XEM danh sách và báo cáo nhân sự, cùng luật màn Nhân viên. null = cả cửa hàng.
    /// Trưởng phòng: hồ sơ của mình, phòng mình và cấp dưới. Người bị giới hạn chi nhánh (quản lý chi nhánh): mình, cấp dưới
    /// và nhân viên các chi nhánh được phép — trước đây chỉ màn Nhân viên lọc theo chi nhánh, còn chuyên cần, phiếu phạt,
    /// ứng lương, bản đồ, tài khoản trả về người của mọi chi nhánh.
    /// </summary>
    protected async Task<List<Guid>?> ScopedEmployeeIdsAsync()
    {
        if (_scopedEmployees is { } cached) return cached.Ids;
        List<Guid>? ids = null;
        if (IsDepartmentHead) ids = [.. await VisibleEmployeeIdsAsync() ?? []];
        else if (!SeesWholeStore
                 && BranchScopeExtensions.BranchContext(HttpContext) is { StoreUsesBranches: true, AllowedBranchIds: { } allowed } bctx)
        {
            var storeId = RequiredStoreId;
            var list = allowed.ToList();
            var hq = bctx.HeadquarterBranchId ?? Guid.Empty;
            var db = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
            var set = await VisibleEmployeeIdsAsync() ?? [];
            set.UnionWith(await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.ToListAsync(
                db.Employees.Where(e => e.StoreId == storeId && list.Contains(e.BranchId ?? hq)).Select(e => e.Id)));
            ids = [.. set];
        }
        _scopedEmployees = new(ids);
        return ids;
    }

    private sealed record ScopedEmployees(List<Guid>? Ids);
    private ScopedEmployees? _scopedEmployees;

    /// <summary>Như <see cref="ScopedEmployeeIdsAsync"/>, cho bảng ghi nhân viên bằng chữ (Id, mã NV hoặc tài khoản).</summary>
    protected async Task<List<string>?> ScopedEmployeeKeysAsync()
    {
        if (await ScopedEmployeeIdsAsync() is not { } ids) return null;
        var db = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
        var rows = await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.ToListAsync(
            db.Employees.Where(e => ids.Contains(e.Id)).Select(e => new { e.Id, e.EmployeeCode, e.ApplicationUserId }));
        return rows.SelectMany(e => new[] { e.Id.ToString(), e.EmployeeCode, e.ApplicationUserId?.ToString() })
            .Where(k => !string.IsNullOrWhiteSpace(k)).Select(k => k!).ToList();
    }

    /// <summary>
    /// Phạm vi danh sách / thao tác ĐƠN CẦN DUYỆT (chấm công, tăng ca, ứng lương, lịch làm, ca) — cùng luật
    /// <see cref="Services.ApprovalScopeGuard"/>: QL có cấp dưới → mình + cấp dưới; QL chưa khai cấp dưới → cả cửa hàng
    /// nhưng chỉ trong chi nhánh được giao (cửa hàng nhỏ không khai cấp dưới vẫn duyệt được); còn lại như
    /// <see cref="VisibleEmployeeIdsAsync"/>. Lương / phép năm vẫn theo luật chặt của <see cref="VisibleEmployeeIdsAsync"/>.
    /// Trả (Employee.Id, ApplicationUserId) — null = không giới hạn.
    /// </summary>
    protected async Task<(HashSet<Guid>? EmployeeIds, HashSet<Guid>? UserIds)> ApprovalScopeAsync()
    {
        if (_approvalScope is { } cached) return cached;
        var emps = await VisibleEmployeeIdsAsync();
        if (emps == null) return (_approvalScope = (null, null)).Value;
        var storeId = RequiredStoreId;
        var db = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
        var me = CurrentUserId;
        var self = (await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.ToListAsync(
                db.Employees.Where(e => e.StoreId == storeId && e.ApplicationUserId == me).Select(e => e.Id)))
            .ToHashSet();
        if (IsManager && !emps.Any(id => !self.Contains(id)))
        {
            var bctx = BranchScopeExtensions.BranchContext(HttpContext);
            if (bctx is not { StoreUsesBranches: true, AllowedBranchIds: { } allowed })
                return (_approvalScope = (null, null)).Value;
            var list = allowed.ToList();
            var hq = bctx.HeadquarterBranchId ?? Guid.Empty;
            foreach (var id in await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.ToListAsync(
                         db.Employees.Where(e => e.StoreId == storeId && e.Deleted == null && list.Contains(e.BranchId ?? hq))
                             .Select(e => e.Id)))
                emps.Add(id);
        }
        var users = (await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.ToListAsync(
                db.Employees.Where(e => e.StoreId == storeId && emps.Contains(e.Id) && e.ApplicationUserId != null)
                    .Select(e => e.ApplicationUserId!.Value)))
            .ToHashSet();
        users.Add(me);
        return (_approvalScope = (emps, users)).Value;
    }

    private (HashSet<Guid>? EmployeeIds, HashSet<Guid>? UserIds)? _approvalScope;

    /// <summary>
    /// Chốt lương cho nhân viên ngoài phạm vi (luật lương chặt: mình + cấp dưới; Admin / Giám đốc / Kế toán cả cửa hàng).
    /// Trả lời lỗi hoặc null = được.
    /// </summary>
    protected async Task<string?> DenyPayrollItemsAsync(ZKTecoADMS.Application.DTOs.Payslips.FinalizePayrollRequest request)
    {
        if (SeesWholeStore) return null;
        var emps = await VisibleEmployeeIdsAsync() ?? [];
        var users = await PayslipVisibleUserIdsAsync() ?? [];
        var bad = request.Items.Count(i =>
            !(i.EmployeeId is Guid e ? emps.Contains(e) : i.EmployeeUserId is Guid u && users.Contains(u)));
        return bad == 0 ? null : $"Có {bad} nhân viên ngoài phạm vi bạn quản lý — không chốt lương được";
    }

    protected async Task<HashSet<Guid>?> ApprovalVisibleEmployeeIdsAsync() => (await ApprovalScopeAsync()).EmployeeIds;

    protected async Task<HashSet<Guid>?> ApprovalVisibleUserIdsAsync() => (await ApprovalScopeAsync()).UserIds;

    /// <summary>
    /// Kiểm một quyền chức năng trong thân API (khi điều kiện tùy dữ liệu, không đặt được attribute).
    /// Chủ cửa hàng luôn có.
    /// </summary>
    protected async Task<bool> HasModuleActionAsync(string module,
        ZKTecoADMS.Application.Constants.ModulePermissionAction action, CancellationToken ct = default)
    {
        // Chỉ vai trò bỏ qua bảng quyền (chủ / nền tảng). Giám đốc theo bảng quyền như thuộc tính RequireModulePermission —
        // trước đây IsAdmin gồm cả Giám đốc nên các bước kiểm trong mã cho Giám đốc qua hết (ghi thiết lập, tạo tài khoản
        // bếp… dù chủ không cấp).
        if (ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole)) return true;
        var svc = HttpContext.RequestServices
            .GetService<ZKTecoADMS.Application.Interfaces.IModulePermissionService>();
        if (svc == null) return false;
        return await svc.HasPermissionAsync(CurrentUserId, CurrentUserRole, CurrentStoreId, module, action, ct);
    }

    /// <summary>
    /// Chạy một thao tác ghi LẦN LƯỢT theo khóa (cùng cửa hàng), trong một giao dịch: bấm duyệt 2 lần / 2 quản lý cùng lúc
    /// thì người sau thấy kết quả của người trước, thay vì cả hai cùng thấy «chờ duyệt» rồi cùng trừ phép, cùng thêm công.
    /// Kết quả không thành công → bỏ phần đã ghi dở.
    /// </summary>
    protected async Task<TResult> SerializedAsync<TResult>(string key, Func<Task<TResult>> run, Func<TResult, bool>? succeeded = null)
        where TResult : class
    {
        var db = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
        if (db.Database.ProviderName != "Npgsql.EntityFrameworkCore.PostgreSQL" || db.Database.CurrentTransaction != null)
            return await run();
        await using var tx = await db.Database.BeginTransactionAsync();
        var lockKey = $"{key}:{RequiredStoreId}";
        await Microsoft.EntityFrameworkCore.RelationalDatabaseFacadeExtensions.ExecuteSqlInterpolatedAsync(
            db.Database, $"SELECT pg_advisory_xact_lock(hashtextextended({lockKey}, 0))");
        var result = await run();
        var ok = succeeded?.Invoke(result)
                 ?? result.GetType().GetProperty("IsSuccess")?.GetValue(result) as bool?
                 ?? false;
        if (ok) await tx.CommitAsync();
        else await tx.RollbackAsync();
        return result;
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
        {
            cache.Remove(StoreLicenseHelper.AccessCacheKey(id));
            cache.Remove($"pkgmods:{id}"); // chức năng của gói (StorePackageModuleMiddleware) — đổi gói có hiệu lực ngay
        }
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

    private const string SignInAgain = "Phiên đăng nhập không còn dùng được. Đăng xuất rồi đăng nhập lại.";

    private Guid GetCurrentUserId()
    {
        var userIdClaim = User.FindFirst("id")?.Value ?? User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdClaim) || !Guid.TryParse(userIdClaim, out var userId))
        {
            throw new UnauthorizedException(SignInAgain);
        }
        return userId;
    }
    
    private string GetCurrentUserRole()
    {
        var roleClaim = User.FindFirst(ClaimTypes.Role)?.Value;
        if (string.IsNullOrEmpty(roleClaim))
        {
            throw new UnauthorizedException(SignInAgain);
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
            throw new UnauthorizedException("Tài khoản này chưa thuộc cửa hàng nào. Đăng nhập bằng tài khoản của cửa hàng rồi thử lại.");
        }
        return storeId.Value;
    }
} 