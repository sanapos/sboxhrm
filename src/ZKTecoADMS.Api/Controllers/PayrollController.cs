using System.Text.Json;
using MediatR;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Commands.Payslips.FinalizePayroll;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Payslips;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Bảng lương do MÁY CHỦ tính (cùng công thức với app — gói payroll_engine) và chốt lương bằng số máy chủ tính.
/// Trước đây app tự tính rồi gửi số lên chốt: mỗi máy / phiên bản app có thể ra số khác nhau,
/// và ai gọi được API chốt lương đều ghi được bất kỳ số nào vào phiếu lương.
/// </summary>
[ApiController]
[Authorize]
[Route("api/payroll")]
public class PayrollController(PayrollEngineRunner engine, IMediator mediator) : AuthenticatedControllerBase
{
    public sealed record FinalizeServerRequest(
        DateTime From,
        DateTime To,
        List<string>? EmployeeIds = null,
        string? BranchId = null,
        string? HeadquarterId = null,
        bool OverwriteExisting = true);

    /// <summary>Bảng lương kỳ [from, to] — tính trên máy chủ.</summary>
    [HttpGet("summary")]
    [RequireModulePermission("Payroll", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Summary(
        [FromQuery] DateTime from, [FromQuery] DateTime to,
        [FromQuery] string? branchId, [FromQuery] string? headquarterId, CancellationToken ct)
    {
        var err = ValidatePeriod(from, to);
        if (err != null) return Ok(AppResponse<object>.Fail(err));
        try
        {
            using var doc = await engine.RunAsync(Input(from, to, branchId, headquarterId), ct);
            var root = doc.RootElement;
            return Ok(AppResponse<object>.Success(new
            {
                rows = root.GetProperty("rows").Clone(),
                notConfiguredSalaryCount = root.TryGetProperty("notConfiguredSalaryCount", out var n) ? n.GetInt32() : 0,
                warnings = root.TryGetProperty("warnings", out var w) ? w.Clone() : default(JsonElement?),
                computedAt = DateTime.UtcNow,
                engine = "server",
            }));
        }
        catch (PayrollEngineException ex)
        {
            return Ok(AppResponse<object>.Fail(ex.Message));
        }
    }

    /// <summary>Chốt lương bằng số máy chủ tự tính (người dùng bấm «Chốt lương»).</summary>
    [HttpPost("finalize")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    // Chốt lương = ghi phiếu lương → quyền «Duyệt» bảng lương (trước đây «Xuất»: ai xuất Excel được cũng chốt được).
    [RequireModulePermission("Payroll", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<FinalizePayrollResultDto>>> Finalize(
        [FromBody] FinalizeServerRequest body, CancellationToken ct)
    {
        var err = ValidatePeriod(body.From, body.To);
        if (err != null) return Ok(AppResponse<FinalizePayrollResultDto>.Error(err));
        try
        {
            var (request, skipped) = await ComputeFinalizeAsync(
                body.From, body.To, body.EmployeeIds, body.BranchId, body.HeadquarterId, ct);
            request.OverwriteExisting = body.OverwriteExisting;
            if (await DenyPayrollItemsAsync(request) is { } denied)
                return StatusCode(StatusCodes.Status403Forbidden, AppResponse<FinalizePayrollResultDto>.Error(denied));
            if (request.Items.Count == 0)
                return Ok(AppResponse<FinalizePayrollResultDto>.Error(skipped.Count > 0
                    ? $"Không có nhân viên hợp lệ để chốt ({skipped.Count} NV chưa có bảng lương)"
                    : "Không có nhân viên để chốt lương"));
            var result = await mediator.Send(new FinalizePayrollCommand(RequiredStoreId, CurrentUserId, request), ct);
            if (result.IsSuccess && result.Data != null && skipped.Count > 0)
                result.Data.Errors.Add($"{skipped.Count} NV chưa có bảng lương — bỏ qua: {string.Join(", ", skipped.Take(5))}{(skipped.Count > 5 ? "…" : "")}");
            return result.IsSuccess ? Ok(result) : BadRequest(result);
        }
        catch (PayrollEngineException ex)
        {
            return Ok(AppResponse<FinalizePayrollResultDto>.Error(ex.Message));
        }
    }

    /// <summary>
    /// Diễn giải lương của một nhân viên (tìm theo tên / mã trong phạm vi người xem được): từng bước «công thức → số tiền»
    /// dựng từ chính số bộ tính lương ra, kèm các điều cần biết. Dùng cho trợ lý AI giải thích lương cho khách.
    /// Không truyền kỳ → tháng hiện tại. Nhân viên tự hỏi → chỉ ra lương của chính mình (bộ tính nạp dữ liệu bằng quyền của họ).
    /// </summary>
    [HttpGet("explain")]
    [RequireModulePermission("Payroll", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Explain(
        [FromQuery] string? employee, [FromQuery] DateTime? from, [FromQuery] DateTime? to,
        [FromQuery] int? year, [FromQuery] int? month, CancellationToken ct)
    {
        var (f, t) = ResolvePeriod(from, to, year, month);
        var err = ValidatePeriod(f, t);
        if (err != null) return Ok(AppResponse<object>.Fail(err));
        if (!IsEmployee && string.IsNullOrWhiteSpace(employee))
            return Ok(AppResponse<object>.Fail("Cần tên hoặc mã nhân viên muốn xem diễn giải lương"));
        try
        {
            using var doc = await engine.RunAsync(
                Input(f, t, null, null) with { Mode = "explain", Employee = employee?.Trim() }, ct);
            var root = doc.RootElement;
            return Ok(AppResponse<object>.Success(new
            {
                period = new { from = f.ToString("yyyy-MM-dd"), to = t.ToString("yyyy-MM-dd") },
                employees = root.GetProperty("explain").Clone(),
                candidates = root.TryGetProperty("candidates", out var c) ? c.Clone() : default(JsonElement?),
                message = root.TryGetProperty("message", out var m) ? m.GetString() : null,
            }));
        }
        catch (PayrollEngineException ex)
        {
            return Ok(AppResponse<object>.Fail(ex.Message));
        }
    }

    /// <summary>
    /// Tổng quan thiết lập lương: mỗi hồ sơ lương tính thế nào và đang áp cho ai, nhân viên chưa có hồ sơ, phụ cấp,
    /// bậc lương ca, quy tắc chung của cửa hàng và cảnh báo cấu hình. Dùng cho trợ lý AI phân tích thiết lập.
    /// </summary>
    [HttpGet("setup")]
    [RequireModulePermission("Payroll", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Setup(
        [FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] int? year, [FromQuery] int? month, CancellationToken ct)
    {
        var (f, t) = ResolvePeriod(from, to, year, month);
        var err = ValidatePeriod(f, t);
        if (err != null) return Ok(AppResponse<object>.Fail(err));
        try
        {
            using var doc = await engine.RunAsync(Input(f, t, null, null) with { Mode = "setup" }, ct);
            return Ok(AppResponse<object>.Success(doc.RootElement.GetProperty("setup").Clone()));
        }
        catch (PayrollEngineException ex)
        {
            return Ok(AppResponse<object>.Fail(ex.Message));
        }
    }

    /// <summary>
    /// Rà thiết lập lương của kỳ: những chỗ làm ra sai tiền hoặc khách hay hiểu sai (chưa có hồ sơ, ca qua đêm sai loại,
    /// hệ số tăng ca dưới luật, công chuẩn tự động, phụ cấp có điều kiện, bảo hiểm dưới lương vùng, đổi hồ sơ giữa kỳ,
    /// đi trễ chưa có phiếu phạt, không có ngày công) + hồ sơ trùng nhau / không ai dùng.
    /// </summary>
    [HttpGet("check")]
    [RequireModulePermission("Payroll", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Check(
        [FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] int? year, [FromQuery] int? month,
        [FromServices] ZKTecoDbContext db, CancellationToken ct)
    {
        var (f, t) = ResolvePeriod(from, to, year, month);
        var err = ValidatePeriod(f, t);
        if (err != null) return Ok(AppResponse<object>.Fail(err));
        try
        {
            using var doc = await engine.RunAsync(Input(f, t, null, null) with { Mode = "check" }, ct);
            var check = doc.RootElement.GetProperty("check");
            var issues = check.GetProperty("issues").EnumerateArray().Select(x => x.Clone()).ToList();
            if (!IsEmployee)
                issues.AddRange((await ProfileIssuesAsync(db, ct)).Select(x => System.Text.Json.JsonSerializer.SerializeToElement(x)));
            // Nặng trước: lỗi → cảnh báo → lưu ý (giữ thứ tự gốc trong cùng mức).
            static int Rank(System.Text.Json.JsonElement x) =>
                x.TryGetProperty("level", out var l) ? l.GetString() switch { "loi" => 0, "canh_bao" => 1, _ => 2 } : 2;
            issues = issues.OrderBy(Rank).ToList();
            return Ok(AppResponse<object>.Success(new
            {
                period = new { from = f.ToString("yyyy-MM-dd"), to = t.ToString("yyyy-MM-dd") },
                employeeCount = check.GetProperty("employeeCount").GetInt32(),
                issueCount = issues.Count,
                issues,
            }));
        }
        catch (PayrollEngineException ex)
        {
            return Ok(AppResponse<object>.Fail(ex.Message));
        }
    }

    /// <summary>Hồ sơ lương giống hệt nhau (khác tên) và hồ sơ không còn ai dùng — gợi ý gộp / xóa.</summary>
    async Task<List<object>> ProfileIssuesAsync(ZKTecoDbContext db, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var today = DateTime.UtcNow.Date;
        var profiles = await db.Benefits.AsNoTracking().Where(b => b.StoreId == storeId && b.Deleted == null)
            .Select(b => new
            {
                b.Id, b.Name, b.RateType, b.Rate, b.StandardWorkMode, b.FixedStandardWorkDays, b.FixedShiftRate,
                b.DailyFixedRate, b.CompletionSalary, b.OTRateWeekday, b.OTRateWeekend, b.OTRateHoliday,
                b.SocialInsuranceType, b.InsuranceSalary, b.ShiftSalaryType, b.HourlyOvertimeType, b.HourlyOvertimeFixedRate,
                Users = b.EmployeeBenefits.Count(x => x.Deleted == null && (x.EndDate == null || x.EndDate >= today)
                                                      && x.Employee.Deleted == null),
            })
            .ToListAsync(ct);
        var list = new List<object>();
        var dupes = profiles.GroupBy(p => (p.RateType, p.Rate, p.StandardWorkMode, p.FixedStandardWorkDays, p.FixedShiftRate,
                p.DailyFixedRate, p.CompletionSalary, p.OTRateWeekday, p.OTRateWeekend, p.OTRateHoliday, p.SocialInsuranceType,
                p.InsuranceSalary, p.ShiftSalaryType, p.HourlyOvertimeType, p.HourlyOvertimeFixedRate))
            .Where(g => g.Count() > 1);
        foreach (var g in dupes)
        {
            list.Add(new
            {
                level = "luu_y",
                title = "Hồ sơ lương giống hệt nhau: " + string.Join(", ", g.Select(p => $"«{p.Name}»")),
                detail = "Cùng kiểu lương, mức lương, công chuẩn, tăng ca và bảo hiểm — chỉ khác tên. "
                         + string.Join("; ", g.Select(p => $"«{p.Name}» {p.Users} người")) + ".",
                fix = "Gộp về một hồ sơ (gán lại nhân viên) cho dễ quản lý; giữ riêng chỉ khi sắp đổi mức lương cho một nhóm.",
            });
        }
        var unused = profiles.Where(p => p.Users == 0).Select(p => p.Name).ToList();
        if (unused.Count > 0)
            list.Add(new
            {
                level = "luu_y",
                title = $"{unused.Count} hồ sơ lương không còn ai dùng",
                detail = "Không nhân viên nào đang gán: " + string.Join(", ", unused.Take(15).Select(n => $"«{n}»"))
                         + (unused.Count > 15 ? "…" : "") + ".",
                fix = "Xóa hoặc ngừng dùng nếu không cần nữa.",
            });
        return list;
    }

    /// <summary>Kỳ lương từ from/to, hoặc year/month, mặc định tháng hiện tại (giờ VN).</summary>
    static (DateTime From, DateTime To) ResolvePeriod(DateTime? from, DateTime? to, int? year, int? month)
    {
        if (from is { } a && to is { } b) return (a.Date, b.Date);
        var now = AiAssistantVnTime.NowVn();
        var y = year is >= 2000 and <= 2100 ? year.Value : now.Year;
        var mo = month is >= 1 and <= 12 ? month.Value : now.Month;
        var start = new DateTime(y, mo, 1);
        if (from is { } only) start = only.Date;
        return (start, to?.Date ?? start.AddMonths(1).AddDays(-1));
    }

    Task<(FinalizePayrollRequest Request, List<string> Skipped)> ComputeFinalizeAsync(
        DateTime from, DateTime to, IReadOnlyCollection<string>? employeeIds,
        string? branchId, string? headquarterId, CancellationToken ct) =>
        engine.ComputeFinalizeAsync(Input(from, to, branchId, headquarterId) with { EmployeeIds = employeeIds }, ct);

    PayrollEngineInput Input(DateTime from, DateTime to, string? branchId, string? headquarterId) =>
        PayrollEngineRunner.InputFor(HttpContext, IsEmployee, from, to, branchId, headquarterId);

    static string? ValidatePeriod(DateTime from, DateTime to)
    {
        if (from == default || to == default) return "Thiếu kỳ lương";
        if (to.Date < from.Date) return "Kỳ lương không hợp lệ";
        if ((to.Date - from.Date).TotalDays > 62) return "Kỳ lương tối đa 2 tháng";
        return null;
    }
}
