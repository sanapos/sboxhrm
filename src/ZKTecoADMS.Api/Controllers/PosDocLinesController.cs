using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Nhập hàng loạt dòng hàng cho chứng từ kho (phiếu nhập, trả NCC, kiểm kho, xuất kho, chuyển kho): đối chiếu mã dán từ
/// Excel / đọc file, và file mẫu. Chỉ đọc — không ghi gì; màn soạn phiếu thêm các dòng hợp lệ vào phiếu đang soạn.
/// Quyền: cùng chức năng với chứng từ tương ứng (xem <see cref="ModulesFor"/>).
/// </summary>
[ApiController]
[Route("api/pos/doc-lines")]
[Authorize]
public class PosDocLinesController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public sealed record ResolveRequest(
        string? Purpose, Guid? BranchId, Guid? SupplierId, List<PosDocLineInput>? Lines, string? IssueKind = null);

    /// <summary>Chức năng phân quyền của chứng từ ứng với mục đích (đủ MỘT là được).</summary>
    internal static string[] ModulesFor(string purpose, string? issueKind) => purpose switch
    {
        PosDocLinePurpose.Purchase => ["PosPurchaseReceipts"],
        PosDocLinePurpose.PurchaseReturn => ["PosPurchaseReturns"],
        PosDocLinePurpose.Count => ["PosStockCounts"],
        PosDocLinePurpose.Transfer or PosDocLinePurpose.Opening => ["PosProducts"],
        PosDocLinePurpose.Issue => (issueKind ?? "").Trim().ToLowerInvariant() switch
        {
            "damage" or "huy" or "xuathuy" => ["PosDamageIssues"],
            "internal-use" or "internaluse" or "noibo" => ["PosInternalUseIssues"],
            _ => ["PosDamageIssues", "PosInternalUseIssues", "PosProducts"],
        },
        _ => [],
    };

    /// <summary>Hành động cần để soạn chứng từ: chuyển kho tạo phiếu bằng quyền «Thêm» hàng hóa, còn lại «Sửa».</summary>
    static ModulePermissionAction EditActionFor(string purpose) =>
        purpose == PosDocLinePurpose.Transfer ? ModulePermissionAction.Create : ModulePermissionAction.Edit;

    async Task<bool> AllowedAsync(string purpose, string? issueKind, ModulePermissionAction action)
    {
        foreach (var m in ModulesFor(purpose, issueKind))
            if (await HasModuleActionAsync(m, action, HttpContext.RequestAborted)) return true;
        return false;
    }

    ActionResult Forbidden(string purpose) => StatusCode(403, AppResponse<object>.Fail(
        $"Tài khoản không có quyền soạn {PosDocLineExcel.PurposeLabel(purpose)}"));

    /// <summary>Chi nhánh dùng để tính tồn: phải nằm trong phạm vi người dùng; null = toàn cửa hàng.</summary>
    string? BranchDenied(Guid? branchId)
    {
        if (branchId == null) return null;
        var ctx = HttpContext.BranchContext();
        return ctx != null && !ctx.CanAccess(branchId) ? "Bạn không có quyền xem kho chi nhánh này" : null;
    }

    /// <summary>Kiểm kho: người không được xem tồn sổ của phiếu kiểm mù không thấy tồn (cùng luật màn kiểm kho).</summary>
    async Task<bool> CanSeeCountSystemAsync() =>
        IsAdmin || (IsManager && await HasModuleActionAsync("PosStockCounts", ModulePermissionAction.Edit));

    async Task<ActionResult<AppResponse<PosDocLinesResult>>> RunAsync(
        string purpose, Guid? branchId, Guid? supplierId, List<PosDocLineInput> inputs,
        List<PosDocLineResolved>? preErrors = null)
    {
        var storeId = RequiredStoreId;
        var canViewCost = await CanViewCostAsync();
        var result = await PosDocLineResolver.ResolveAsync(
            db, storeId, purpose, branchId, supplierId, inputs, canViewCost, HttpContext.RequestAborted);
        var lines = result.Lines;
        if (purpose == PosDocLinePurpose.Count && !await CanSeeCountSystemAsync())
            lines = lines.Select(l => l with { OnHand = 0 }).ToList();
        if (preErrors is { Count: > 0 })
            lines = [.. lines.Concat(preErrors).OrderBy(l => l.Row)];
        return Ok(AppResponse<PosDocLinesResult>.Success(
            new PosDocLinesResult(lines, lines.Count(l => l.Ok), lines.Count(l => !l.Ok))));
    }

    /// <summary>Đối chiếu các dòng dán từ Excel (tối đa 5.000 dòng).</summary>
    [HttpPost("resolve")]
    public async Task<ActionResult<AppResponse<PosDocLinesResult>>> Resolve([FromBody] ResolveRequest req)
    {
        var purpose = PosDocLinePurpose.Normalize(req?.Purpose);
        if (purpose == null || purpose == PosDocLinePurpose.Opening)
            return BadRequest(AppResponse<PosDocLinesResult>.Fail("Loại chứng từ không hợp lệ"));
        if (!await AllowedAsync(purpose, req!.IssueKind, EditActionFor(purpose))) return Forbidden(purpose);
        var lines = req.Lines ?? [];
        if (lines.Count == 0) return BadRequest(AppResponse<PosDocLinesResult>.Fail("Chưa có dòng hàng nào"));
        if (lines.Count > PosDocLineResolver.MaxLines)
            return BadRequest(AppResponse<PosDocLinesResult>.Fail(
                $"Tối đa {PosDocLineResolver.MaxLines:N0} dòng mỗi lần (đang có {lines.Count:N0})"));
        if (BranchDenied(req.BranchId) is { } denied) return StatusCode(403, AppResponse<PosDocLinesResult>.Fail(denied));
        return await RunAsync(purpose, req.BranchId, req.SupplierId, lines);
    }

    /// <summary>Đọc file .xlsx / .csv theo tên cột tiếng Việt rồi đối chiếu như <see cref="Resolve"/> (Row = số dòng Excel).</summary>
    [HttpPost("parse-excel")]
    [RequestSizeLimit(20_000_000)]
    public async Task<ActionResult<AppResponse<PosDocLinesResult>>> ParseExcel(
        IFormFile? file, [FromQuery] string? purpose, [FromQuery] Guid? branchId, [FromQuery] Guid? supplierId,
        [FromQuery] string? issueKind)
    {
        var p = PosDocLinePurpose.Normalize(purpose);
        if (p == null || p == PosDocLinePurpose.Opening)
            return BadRequest(AppResponse<PosDocLinesResult>.Fail("Loại chứng từ không hợp lệ"));
        if (!await AllowedAsync(p, issueKind, EditActionFor(p))) return Forbidden(p);
        if (file == null || file.Length == 0) return BadRequest(AppResponse<PosDocLinesResult>.Fail("Chưa chọn file"));
        if (BranchDenied(branchId) is { } denied) return StatusCode(403, AppResponse<PosDocLinesResult>.Fail(denied));

        var bytes = await ReadAllAsync(file);
        var parsed = PosDocLineExcel.Parse(bytes, file.FileName, p);
        if (parsed.FatalError != null) return BadRequest(AppResponse<PosDocLinesResult>.Fail(parsed.FatalError));
        return await RunAsync(p, branchId, supplierId, parsed.Lines, parsed.Errors);
    }

    /// <summary>File mẫu .xlsx theo chứng từ: cột phù hợp, dòng tiêu đề tô màu, 2 dòng ví dụ, sheet hướng dẫn.</summary>
    [HttpGet("template")]
    public async Task<IActionResult> Template([FromQuery] string? purpose, [FromQuery] string? issueKind)
    {
        var p = PosDocLinePurpose.Normalize(purpose);
        if (p == null || p == PosDocLinePurpose.Opening)
            return BadRequest(AppResponse<object>.Fail("Loại chứng từ không hợp lệ"));
        if (!await AllowedAsync(p, issueKind, ModulePermissionAction.View)) return Forbidden(p);
        return File(PosDocLineExcel.BuildTemplate(p), PosDocLineExcel.XlsxMime,
            $"Mau_{PosDocLineExcel.PurposeFileTag(p)}_DongHang.xlsx");
    }

    internal static async Task<byte[]> ReadAllAsync(IFormFile file)
    {
        await using var s = file.OpenReadStream();
        using var ms = new MemoryStream();
        await s.CopyToAsync(ms);
        return ms.ToArray();
    }
}
