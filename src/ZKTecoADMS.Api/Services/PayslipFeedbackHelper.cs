using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Nhân viên xác nhận «đã đúng» / khiếu nại phiếu lương của CHÍNH MÌNH (app SBOX Nhân Viên, màn Phiếu lương).
/// Khiếu nại gửi thông báo tới người được xem Bảng lương (quyền module «Payroll») + người đã chốt phiếu.
/// Quản lý thấy trạng thái trong danh sách phiếu lương (<c>PayslipDto.EmployeeFeedback</c>).
/// </summary>
public static class PayslipFeedbackHelper
{
    public const int None = 0;
    public const int Confirmed = 1;
    public const int Disputed = 2;

    public const int MinReasonLength = 5;

    public sealed record Result(string? Error, Payslip? Payslip, string EmployeeName)
    {
        public bool Ok => Error == null;
    }

    /// <summary>Ghi phản hồi. <paramref name="dispute"/> = false là xác nhận đúng.</summary>
    public static async Task<Result> ApplyAsync(
        ZKTecoDbContext db, Guid storeId, Guid userId, Guid payslipId, bool dispute, string? reason,
        CancellationToken ct = default)
    {
        var note = (reason ?? "").Trim();
        if (dispute && note.Length < MinReasonLength)
            return new Result($"Vui lòng ghi rõ nội dung khiếu nại (ít nhất {MinReasonLength} ký tự)", null, "");
        if (note.Length > 1000) note = note[..1000];

        var p = await db.Payslips.AsTracking()
            .Include(x => x.Employee)
            .FirstOrDefaultAsync(x => x.Id == payslipId && x.StoreId == storeId, ct);
        // Chỉ phiếu của chính mình — phiếu người khác trả cùng lỗi «không tìm thấy» (không lộ phiếu có tồn tại).
        if (p == null || (p.EmployeeUserId != userId && p.Employee?.ApplicationUserId != userId))
            return new Result("Không tìm thấy phiếu lương của bạn", null, "");
        if (p.Status is PayslipStatus.Draft or PayslipStatus.Cancelled)
            return new Result("Phiếu lương chưa chốt hoặc đã hủy", null, "");
        if (dispute && p.EmployeeFeedbackStatus == Disputed)
            return new Result("Phiếu lương này đã được khiếu nại — chờ quản lý xử lý", null, "");

        var name = p.Employee != null ? $"{p.Employee.LastName} {p.Employee.FirstName}".Trim() : "";
        if (!dispute && p.EmployeeFeedbackStatus == Confirmed)
            return new Result(null, p, name); // bấm lại: không đổi gì

        p.EmployeeFeedbackStatus = dispute ? Disputed : Confirmed;
        p.EmployeeFeedbackNote = dispute ? note : null;
        p.EmployeeFeedbackAt = DateTime.UtcNow;
        await db.SaveChangesAsync(ct);
        return new Result(null, p, name);
    }

    /// <summary>
    /// Người nhận thông báo khiếu nại: tài khoản đang hoạt động của cửa hàng được xem Bảng lương (chủ / giám đốc / quản lý
    /// / trưởng bộ phận / kế toán — theo quyền thật) và người đã chốt phiếu. Không gồm chính người khiếu nại.
    /// </summary>
    public static async Task<List<Guid>> RecipientsAsync(
        ZKTecoDbContext db, IModulePermissionService? perms, Guid storeId, Payslip payslip, Guid exceptUserId,
        CancellationToken ct = default)
    {
        string[] roles =
        [
            nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.Manager),
            nameof(Roles.DepartmentHead), nameof(Roles.Accountant),
        ];
        var candidates = await db.Users.AsNoTracking()
            .Where(u => u.StoreId == storeId && u.IsActive && u.Id != exceptUserId && roles.Contains(u.Role))
            .Select(u => new { u.Id, u.Role })
            .ToListAsync(ct);
        var result = new List<Guid>();
        foreach (var u in candidates)
        {
            var ok = perms == null
                ? u.Role is nameof(Roles.Admin) or nameof(Roles.Director)
                : await perms.HasPermissionAsync(u.Id, u.Role ?? "", storeId, "Payroll", ModulePermissionAction.View, ct);
            if (ok) result.Add(u.Id);
        }
        foreach (var by in new[] { payslip.ApprovedByUserId, payslip.GeneratedByUserId })
            if (by is Guid g && g != exceptUserId && !result.Contains(g)
                && await db.Users.AsNoTracking().AnyAsync(u => u.Id == g && u.StoreId == storeId && u.IsActive, ct))
                result.Add(g);
        return result;
    }
}
