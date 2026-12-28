using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Chặn duyệt / từ chối / bỏ duyệt / chi đơn của nhân viên NGOÀI phạm vi quản lý — trước đây API duyệt chỉ kiểm quyền
/// chức năng, nên Trưởng phòng A gọi thẳng API vẫn duyệt được đơn phòng B.
/// Quy tắc (theo thứ tự):
///  1. Tài khoản toàn quyền (Admin / SuperAdmin / Agent) → được, kể cả đơn của chính mình.
///  2. Đơn của chính người duyệt → không được tự duyệt.
///  3. Giám đốc / Kế toán (xem cả cửa hàng) → được.
///  4. Người được giao duyệt đơn này (bước trong chuỗi duyệt, hoặc quản lý ghi trên đơn) → được, dù không phải cấp trên.
///  5. Người duyệt CHƯA được giao phạm vi nào (không cấp dưới, phòng ban, chi nhánh) → được như trước (cửa hàng nhỏ
///     chỉ có chủ + một quản lý chưa phân phòng ban vẫn duyệt bình thường; phân phạm vi xong mới bị giới hạn).
///     Đã bị giới hạn chi nhánh thì KHÔNG áp dụng, kể cả khi chi nhánh đó chưa có nhân viên khác.
///  6. Còn lại: nhân viên phải thuộc phạm vi (cấp dưới + phòng ban / chi nhánh được giao), cùng quy tắc màn Nhân viên.
/// </summary>
public sealed class ApprovalScopeGuard(ZKTecoDbContext db, IDataScopeService dataScope, IHttpContextAccessor http)
{
    public enum Kind { Leave, Advance, Overtime, AttendanceCorrection, Penalty, MobilePunch, MobileDevice, MobileDeviceChange, ShiftSwapRequester, ShiftSwapTarget }

    public const string OutOfScopeMessage = "Nhân viên này không thuộc phạm vi bạn quản lý";
    public const string OwnRequestMessage = "Không thể tự duyệt đơn của chính mình";

    /// <summary>Người có đơn + người duyệt có được giao xử lý đơn này không.</summary>
    public sealed record Target(Guid? EmployeeId, Guid? UserId, bool AssignedToApprover);

    /// <summary>Lý do chặn (null = được phép). Không tìm thấy đơn → null, để API trả lỗi «không tìm thấy» như cũ.</summary>
    public async Task<string?> DenyAsync(Kind kind, Guid id, Guid approverUserId, Guid storeId, string role, CancellationToken ct = default)
    {
        if (ModulePermissionDefaults.IsSuperRole(role)) return null;
        var target = await TargetAsync(kind, id, storeId, approverUserId, ct);
        if (target == null) return null;
        var (scope, selfEmployeeId) = await ApproverAsync(approverUserId, storeId, role, ct);
        return Decide(role, approverUserId, selfEmployeeId, target, scope);
    }

    /// <summary>
    /// Như <see cref="DenyAsync"/> nhưng theo mã NV chấm công mobile (QL cấp thẳng thiết bị — chưa có bản ghi để duyệt).
    /// </summary>
    public async Task<string?> DenyForMobileEmployeeAsync(string? employeeKey, Guid approverUserId, Guid storeId, string role, CancellationToken ct = default)
    {
        if (ModulePermissionDefaults.IsSuperRole(role)) return null;
        var target = await MobileTargetAsync(employeeKey, storeId, ct);
        if (target == null) return null;
        var (scope, selfEmployeeId) = await ApproverAsync(approverUserId, storeId, role, ct);
        return Decide(role, approverUserId, selfEmployeeId, target, scope);
    }

    (AiAssistantScope, Guid?)? _approver;

    /// <summary>Phạm vi + hồ sơ nhân viên của người duyệt (tính một lần mỗi yêu cầu — duyệt lô không truy vấn lại).</summary>
    async Task<(AiAssistantScope Scope, Guid? SelfEmployeeId)> ApproverAsync(Guid approverUserId, Guid storeId, string role, CancellationToken ct)
    {
        if (_approver is { } cached) return cached;
        // Cùng luật danh sách đơn (AuthenticatedControllerBase.ApprovalScopeAsync): đã có cấp dưới / phòng ban / chi nhánh
        // được giao → chỉ những người đó. Chi nhánh mặc định (chưa gán = trụ sở) chỉ xét khi chưa được giao ai — nếu không
        // cửa hàng một trụ sở coi mọi nhân viên đều trong phạm vi, quản lý bếp hủy được đơn của phục vụ.
        var scope = await AiAssistantScope.ResolveAsync(db, dataScope, null, approverUserId, storeId, role, ct);
        if (!scope.ManagesOthers)
            scope = await AiAssistantScope.ResolveAsync(db, dataScope, http.HttpContext, approverUserId, storeId, role, ct);
        var self = scope.SelfEmployeeId ?? await db.Employees.AsNoTracking()
            .Where(e => e.ApplicationUserId == approverUserId && e.StoreId == storeId && e.Deleted == null)
            .Select(e => (Guid?)e.Id).FirstOrDefaultAsync(ct);
        _approver = (scope, self);
        return (scope, self);
    }

    /// <summary>Quyết định thuần (không truy vấn) — tách riêng để kiểm thử.</summary>
    public static string? Decide(string role, Guid approverUserId, Guid? approverEmployeeId, Target target, AiAssistantScope scope)
    {
        if (ModulePermissionDefaults.IsSuperRole(role)) return null;
        if ((target.UserId is Guid u && u == approverUserId)
            || (target.EmployeeId is Guid e && approverEmployeeId is Guid se && e == se))
            return OwnRequestMessage;
        if (AiAssistantScope.IsWholeStoreRole(role) || scope.WholeStore) return null;
        if (target.AssignedToApprover) return null;
        if (!scope.ManagesOthers && !scope.BranchLimited) return null;
        var inScope = (target.EmployeeId is Guid te && scope.HasEmployee(te)) || (target.UserId is Guid tu && scope.HasUser(tu));
        return inScope ? null : OutOfScopeMessage;
    }

    async Task<Target?> TargetAsync(Kind kind, Guid id, Guid storeId, Guid approver, CancellationToken ct) => kind switch
    {
        Kind.Leave => await db.Leaves.AsNoTracking()
            .Where(l => l.Id == id && l.StoreId == storeId)
            // Đơn tạo hộ nhân viên không có tài khoản mang tài khoản NGƯỜI TẠO: có EmployeeId thì chỉ xét nhân viên đó,
            // nếu không quản lý bị báo «đơn của chính mình», không duyệt được.
            .Select(l => new Target(l.EmployeeId, l.EmployeeId != null ? (Guid?)null : l.EmployeeUserId,
                l.ManagerId == approver || db.LeaveApprovalRecords.Any(r => r.LeaveId == l.Id && r.AssignedUserId == approver)))
            .FirstOrDefaultAsync(ct),
        Kind.Advance => await db.AdvanceRequests.AsNoTracking()
            .Where(a => a.Id == id && a.StoreId == storeId)
            .Select(a => new Target(a.EmployeeId, a.EmployeeUserId,
                db.AdvanceApprovalRecords.Any(r => r.AdvanceRequestId == a.Id && r.AssignedUserId == approver)))
            .FirstOrDefaultAsync(ct),
        Kind.Overtime => await db.Overtimes.AsNoTracking()
            .Where(o => o.Id == id && o.StoreId == storeId)
            .Select(o => new Target(null, o.EmployeeUserId, o.ManagerId == approver))
            .FirstOrDefaultAsync(ct),
        // Phiếu tạo hộ nhân viên không có tài khoản mang tài khoản NGƯỜI TẠO → xét theo mã nhân viên trên phiếu.
        Kind.AttendanceCorrection => await db.AttendanceCorrectionRequests.AsNoTracking()
            .Where(c => c.Id == id && c.StoreId == storeId)
            .Select(c => new
            {
                c.EmployeeUserId,
                Emp = db.Employees.Where(e => e.StoreId == storeId && e.Deleted == null
                        && c.EmployeeCode != null && c.EmployeeCode != "" && e.EmployeeCode == c.EmployeeCode)
                    .Select(e => new { e.Id, e.ApplicationUserId }).FirstOrDefault(),
                Assigned = db.ApprovalRecords.Any(r => r.CorrectionRequestId == c.Id && r.AssignedUserId == approver),
            })
            .FirstOrDefaultAsync(ct) is { } cr
                ? cr.Emp != null ? new Target(cr.Emp.Id, cr.Emp.ApplicationUserId, cr.Assigned) : new Target(null, cr.EmployeeUserId, cr.Assigned)
                : null,
        Kind.Penalty => await db.PenaltyTickets.AsNoTracking()
            .Where(t => t.Id == id && t.StoreId == storeId && t.Deleted == null)
            .Select(t => new Target(t.EmployeeId, null, false))
            .FirstOrDefaultAsync(ct),
        Kind.MobilePunch => await MobileTargetAsync(await db.MobileAttendanceRecords.AsNoTracking()
            .Where(r => r.Id == id && r.StoreId == storeId)
            .Select(r => r.OdooEmployeeId).FirstOrDefaultAsync(ct), storeId, ct),
        // Đổi ca: kiểm cả người xin đổi lẫn người nhận ca (quản lý chi nhánh A không duyệt đổi ca của chi nhánh B).
        Kind.ShiftSwapRequester => await MobileTargetAsync((await db.ShiftSwapRequests.AsNoTracking()
            .Where(s => s.Id == id && s.StoreId == storeId)
            .Select(s => (Guid?)s.RequesterUserId).FirstOrDefaultAsync(ct))?.ToString(), storeId, ct),
        Kind.ShiftSwapTarget => await MobileTargetAsync((await db.ShiftSwapRequests.AsNoTracking()
            .Where(s => s.Id == id && s.StoreId == storeId)
            .Select(s => (Guid?)s.TargetUserId).FirstOrDefaultAsync(ct))?.ToString(), storeId, ct),
        Kind.MobileDevice => await MobileTargetAsync(await db.AuthorizedMobileDevices.AsNoTracking()
            .Where(d => d.Id == id && d.StoreId == storeId)
            .Select(d => d.EmployeeId).FirstOrDefaultAsync(ct), storeId, ct),
        _ => await MobileTargetAsync(await db.DeviceChangeRequests.AsNoTracking()
            .Where(r => r.Id == id && r.StoreId == storeId)
            .Select(r => r.EmployeeId).FirstOrDefaultAsync(ct), storeId, ct),
    };

    /// <summary>
    /// Chấm công mobile lưu NV bằng chuỗi (Employee.Id / ApplicationUserId / mã NV) → quy về Employee + User.
    /// </summary>
    async Task<Target?> MobileTargetAsync(string? employeeKey, Guid storeId, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(employeeKey)) return null;
        var key = employeeKey.Trim();
        Guid? keyGuid = Guid.TryParse(key, out var g) ? g : null;
        var emp = await db.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null
                && ((keyGuid != null && (e.Id == keyGuid || e.ApplicationUserId == keyGuid)) || e.EmployeeCode == key))
            .Select(e => new { e.Id, e.ApplicationUserId })
            .FirstOrDefaultAsync(ct);
        return emp != null
            ? new Target(emp.Id, emp.ApplicationUserId, false)
            : new Target(null, keyGuid, false);
    }
}
