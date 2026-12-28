using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Chức năng mà API đang gọi đòi hỏi (các bộ lọc quyền ghi vào). <see cref="DataScopeService"/> dùng để chỉ mở dữ liệu
/// phòng ban theo ĐÚNG chức năng được cấp: cấp «Truyền thông · Xem» ở phòng B không kéo theo đơn nghỉ, tăng ca, lương
/// của phòng B.
/// </summary>
public sealed class RequestModuleScope
{
    /// <summary>Quyền «Phạm vi dữ liệu» đặt ở màn tài khoản — mở phòng ban cho mọi chức năng.</summary>
    public const string DataScopeModule = "DataScope";

    private readonly HashSet<string> _modules = new(StringComparer.Ordinal);

    public void Add(params string[] modules)
    {
        foreach (var m in modules)
            if (!string.IsNullOrWhiteSpace(m)) _modules.Add(m);
    }

    /// <summary>Dòng quyền phòng ban của chức năng <paramref name="granted"/> (có Xem) có mở dữ liệu phòng ban cho API này không.</summary>
    public bool Opens(string? granted)
    {
        if (string.IsNullOrWhiteSpace(granted)) return false;
        if (granted.Equals(DataScopeModule, StringComparison.OrdinalIgnoreCase)) return true;
        // API không gắn chức năng (trang chủ quản lý, trợ lý AI…): chỉ quyền Nhân viên mới mở danh sách người.
        if (_modules.Count == 0) return granted.Equals("Employee", StringComparison.OrdinalIgnoreCase);
        if (_modules.Contains(granted)) return true;
        var map = new Dictionary<string, ModulePermissionDto>(StringComparer.Ordinal)
        {
            [granted] = new() { Module = granted, CanView = true },
        };
        return _modules.Any(m => ModulePermissionImplicitGrants.TryGrant(m, ModulePermissionAction.View, map));
    }
}
