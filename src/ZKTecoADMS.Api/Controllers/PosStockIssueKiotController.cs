using ZKTecoADMS.Application.Helpers;
using Microsoft.AspNetCore.Authorization;

using Microsoft.AspNetCore.Mvc;

using Microsoft.EntityFrameworkCore;

using ZKTecoADMS.Api.Authorization;

using ZKTecoADMS.Api.Controllers.Base;

using ZKTecoADMS.Application.Constants;

using ZKTecoADMS.Application.Models;

using ZKTecoADMS.Domain.Entities;

using ZKTecoADMS.Domain.Enums;

using ZKTecoADMS.Infrastructure;



namespace ZKTecoADMS.Api.Controllers;



[ApiController]

[Route("api/pos/stock/{kind}")]

[Authorize]

public class PosStockIssueKiotController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase

{

    public record UpdateStockIssueDto(

        string? Note, string? CategoryName, string? RecipientName, DateTime? IssuedAt);



    public record AddIssueLineInput(Guid ProductId, Guid? VariantId);



    public record UpdateIssueLineDto(Guid LineId, decimal? Qty, decimal? CostPrice, string? LineNote,
        List<string>? SerialNumbers = null);



    public record UpdateIssueLinesDto(List<UpdateIssueLineDto> Lines);



    public record StockIssueKiotLineDto(

        Guid Id, Guid ProductId, Guid? VariantId, string ProductCode, string ProductName,

        string? UnitName, decimal Qty, decimal CostPrice, decimal LineTotal, string? LineNote,
        bool RequiresSerial = false, List<string>? SerialNumbers = null);



    public record StockIssueKiotDto(

        Guid Id, string IssueNo, string Kind, string Status, string? Note,

        string? CategoryName, string? RecipientName,

        DateTime? IssuedAt, string? IssuedBy, DateTime? CompletedAt,

        decimal TotalQty, decimal TotalValue,

        DateTime CreatedAt, string? CreatedBy,

        List<StockIssueKiotLineDto> Lines);



    public record StockIssueKiotSummaryDto(

        Guid Id, string IssueNo, string Kind, string Status, string? Note,

        string? CategoryName, string? RecipientName,

        DateTime? IssuedAt, string? IssuedBy, DateTime? CompletedAt,

        decimal TotalQty, decimal TotalValue,

        DateTime CreatedAt, string? CreatedBy, int LineCount);



    [HttpPost]
    [StoreWriteQueue]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> CreateIssue(string kind)

    {

        if (!TryParseKind(kind, out var issueKind, out var prefix, out _) || issueKind == PosStockIssueKind.Generic)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        var issueNo = await NextIssueNoAsync(storeId, issueKind, prefix);

        var issue = new PosStockIssue

        {

            Id = Guid.NewGuid(),

            StoreId = storeId,

            IssueNo = issueNo,

            Kind = issueKind,

            Status = PosStockIssueStatus.Draft,

            IsActive = true,

            CreatedBy = CurrentUserEmail,

        };



        dbContext.PosStockIssues.Add(issue);

        await SaveWithFreshIssueNoAsync(issue, storeId, prefix);

        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(issue, []))));

    }



    [HttpGet]

    [RequirePosStockIssueKind(ModulePermissionAction.View)]

    public async Task<ActionResult<AppResponse<object>>> ListIssues(

        string kind,

        [FromQuery] string? search,

        [FromQuery] string? status,

        [FromQuery] string? statuses,

        [FromQuery] string? createdBy,

        [FromQuery] string? issuedBy,

        [FromQuery] DateTime? from,

        [FromQuery] DateTime? to,

        [FromQuery] string? sort,

        [FromQuery] int page = 1,

        [FromQuery] int pageSize = 50)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out _))

            return BadRequest(AppResponse<object>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        page = Math.Max(page, 1);

        pageSize = Math.Clamp(pageSize, 1, 200);



        var query = dbContext.PosStockIssues.AsNoTracking()

            .Include(i => i.Lines)

            .Where(i => i.StoreId == storeId && i.Kind == issueKind && i.Deleted == null && i.IsActive)
            .ApplyBranchScope(HttpContext.BranchContext());



        if (!string.IsNullOrWhiteSpace(search))

        {

            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»

            query = query.Where(i => VnSearch.Has(i.IssueNo, s) ||

                                     (i.Note != null && VnSearch.Has(i.Note, s)) ||

                                     (i.CategoryName != null && VnSearch.Has(i.CategoryName, s)) ||

                                     (i.RecipientName != null && VnSearch.Has(i.RecipientName, s)) ||

                                     i.Lines.Any(l => VnSearch.Has(l.ProductName, s) ||

                                         (l.ProductCode != null && VnSearch.Has(l.ProductCode, s))));

        }

        if (!string.IsNullOrWhiteSpace(statuses))

        {

            var statusList = statuses.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)

                .Select(s => Enum.TryParse<PosStockIssueStatus>(s, true, out var x) ? x : (PosStockIssueStatus?)null)

                .Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();

            if (statusList.Count > 0)

                query = query.Where(i => statusList.Contains(i.Status));

        }

        else if (!string.IsNullOrWhiteSpace(status) &&

                 Enum.TryParse<PosStockIssueStatus>(status, true, out var st))

            query = query.Where(i => i.Status == st);

        if (!string.IsNullOrWhiteSpace(createdBy))

            query = query.Where(i => i.CreatedBy != null && i.CreatedBy.Contains(createdBy.Trim()));

        if (!string.IsNullOrWhiteSpace(issuedBy))

            query = query.Where(i => i.IssuedBy != null && i.IssuedBy.Contains(issuedBy.Trim()));

        if (from.HasValue)

            query = query.Where(i => (i.IssuedAt ?? i.CreatedAt) >= from.Value.Date.AddHours(-7)); // ngày VN, cột lưu UTC

        if (to.HasValue)

            query = query.Where(i => (i.IssuedAt ?? i.CreatedAt) < to.Value.Date.AddDays(1).AddHours(-7));



        var total = await query.CountAsync();

        // sort: time_desc (mặc định) | time_asc | value_desc | value_asc | no_asc.
        var ordered = sort switch
        {
            "time_asc" => query.OrderBy(i => i.IssuedAt ?? i.CreatedAt),
            "value_desc" => query.OrderByDescending(i => i.TotalValue).ThenByDescending(i => i.IssuedAt ?? i.CreatedAt),
            "value_asc" => query.OrderBy(i => i.TotalValue).ThenByDescending(i => i.IssuedAt ?? i.CreatedAt),
            "no_asc" => query.OrderBy(i => i.IssueNo),
            _ => query.OrderByDescending(i => i.IssuedAt ?? i.CreatedAt),
        };
        var rows = await ordered

            .Skip((page - 1) * pageSize)

            .Take(pageSize)

            .ToListAsync();



        var items = rows.Select(MapSummary).ToList();

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, items }));

    }



    [HttpGet("{id:guid}")]

    [RequirePosStockIssueKind(ModulePermissionAction.View)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> GetIssue(string kind, Guid id)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out _))

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        var issue = await dbContext.PosStockIssues.AsNoTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (issue == null || PosBranchDocGuard.ReadDenied(HttpContext, issue.BranchId))

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));



        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(issue, issue.Lines.ToList()))));

    }



    [HttpPut("{id:guid}")]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> UpdateIssue(

        string kind, Guid id, [FromBody] UpdateStockIssueDto dto)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out _))

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        // .AsTracking(): sửa Note/CategoryName/RecipientName/IssuedAt rồi SaveChangesAsync
        // thẳng — thiếu tracking thì thay đổi bị âm thầm mất (global NoTracking).
        var issue = await dbContext.PosStockIssues
            .AsTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (issue == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));

        if (issue.Status != PosStockIssueStatus.Draft)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Chỉ sửa được phiếu tạm"));



        issue.Note = dto.Note?.Trim();

        issue.CategoryName = dto.CategoryName?.Trim();

        issue.RecipientName = dto.RecipientName?.Trim();

        if (dto.IssuedAt.HasValue) issue.IssuedAt = dto.IssuedAt;

        issue.UpdatedAt = DateTime.UtcNow;

        issue.UpdatedBy = CurrentUserEmail;

        await dbContext.SaveChangesAsync();

        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(issue, issue.Lines.ToList()))));

    }



    [HttpPost("{id:guid}/lines/add")]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> AddLines(

        string kind, Guid id, [FromBody] List<AddIssueLineInput> inputs)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out _))

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        // .AsTracking(): RecalcTotals ghi TotalQty/TotalValue lên issue, thiếu tracking
        // thì tổng bị âm thầm mất dù dòng hàng mới vẫn lưu được (AddRange tự tracked).
        // Khóa phiếu: hoàn thành phiếu ở máy khác chờ lần lưu này xong (và ngược lại) — không trừ kho theo số cũ.
        await using var lockTx = await LockIssueRowAsync(id);
        var issue = await dbContext.PosStockIssues
            .AsTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (issue == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));

        if (issue.Status != PosStockIssueStatus.Draft)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));

        if (inputs == null || inputs.Count == 0)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Không có dòng hàng"));



        var existingKeys = issue.Lines

            .Select(l => $"{l.ProductId}:{l.VariantId}")

            .ToHashSet();

        var added = new List<PosStockIssueLine>();

        string? firstError = null;



        foreach (var input in inputs)

        {

            var key = $"{input.ProductId}:{input.VariantId}";

            if (existingKeys.Contains(key)) continue;



            var (line, lineErr) = await BuildLineAsync(storeId, issue.Id, input.ProductId, input.VariantId);

            if (line == null) { firstError ??= lineErr; continue; }

            added.Add(line);

            existingKeys.Add(key);

        }



        if (added.Count == 0)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail(firstError ?? "Hàng đã có trong phiếu hoặc không hợp lệ"));



        // Snapshot TRƯỚC khi AddRange: EF Core tự fixup navigation (dòng mới có IssueId
        // khớp issue đang track + issue.Lines đã Include sẵn) khiến "added" bị nhét luôn
        // vào issue.Lines ngay khi AddRange chạy — Concat(added) sau đó sẽ đếm trùng.
        var linesBeforeAdd = issue.Lines.ToList();
        dbContext.PosStockIssueLines.AddRange(added);
        RecalcTotals(issue, linesBeforeAdd.Concat(added));

        issue.UpdatedAt = DateTime.UtcNow;

        issue.UpdatedBy = CurrentUserEmail;

        await dbContext.SaveChangesAsync();
        if (lockTx != null) await lockTx.CommitAsync();

        await dbContext.Entry(issue).Collection(i => i.Lines).LoadAsync();

        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(issue, issue.Lines.ToList()))));

    }



    [HttpDelete("{id:guid}/lines/{lineId:guid}")]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> RemoveLine(string kind, Guid id, Guid lineId)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out _))

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        // .AsTracking(): RecalcTotals ghi TotalQty/TotalValue lên issue sau khi xóa dòng.
        // Khóa phiếu: hoàn thành phiếu ở máy khác chờ lần lưu này xong (và ngược lại) — không trừ kho theo số cũ.
        await using var lockTx = await LockIssueRowAsync(id);
        var issue = await dbContext.PosStockIssues
            .AsTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (issue == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));

        if (issue.Status != PosStockIssueStatus.Draft)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));



        var line = issue.Lines.FirstOrDefault(l => l.Id == lineId);

        if (line == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy dòng hàng"));



        dbContext.PosStockIssueLines.Remove(line);

        var remaining = issue.Lines.Where(l => l.Id != lineId).ToList();

        RecalcTotals(issue, remaining);

        issue.UpdatedAt = DateTime.UtcNow;

        issue.UpdatedBy = CurrentUserEmail;

        await dbContext.SaveChangesAsync();
        if (lockTx != null) await lockTx.CommitAsync();

        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(issue, remaining))));

    }



    private async Task<Microsoft.EntityFrameworkCore.Storage.IDbContextTransaction?> LockIssueRowAsync(Guid id)
    {
        if (dbContext.Database.ProviderName != "Npgsql.EntityFrameworkCore.PostgreSQL"
            || dbContext.Database.CurrentTransaction != null)
            return null;
        var tx = await dbContext.Database.BeginTransactionAsync();
        await dbContext.Database.ExecuteSqlRawAsync("SELECT 1 FROM \"PosStockIssues\" WHERE \"Id\" = {0} FOR UPDATE", id);
        return tx;
    }

    [HttpPut("{id:guid}/lines")]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> UpdateLines(

        string kind, Guid id, [FromBody] UpdateIssueLinesDto dto)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out _))

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        // .AsTracking(): line.Qty/CostPrice/LineNote và issue.TotalQty/TotalValue đều bị
        // ghi trên entity untracked nếu thiếu dòng này — sửa số lượng "báo lỗi" vì server
        // trả 200 nhưng không lưu, GET lại vẫn ra số cũ.
        // Khóa phiếu: hoàn thành phiếu ở máy khác chờ lần lưu này xong (và ngược lại) — không trừ kho theo số cũ.
        await using var lockTx = await LockIssueRowAsync(id);
        var issue = await dbContext.PosStockIssues
            .AsTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (issue == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));

        if (issue.Status != PosStockIssueStatus.Draft)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));



        var lineMap = issue.Lines.ToDictionary(l => l.Id);

        foreach (var upd in dto.Lines ?? new List<UpdateIssueLineDto>())

        {

            if (!lineMap.TryGetValue(upd.LineId, out var line)) continue;

            if (upd.Qty.HasValue)

            {

                if (upd.Qty.Value < 0)

                    return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Số lượng không hợp lệ"));

                line.Qty = upd.Qty.Value;

            }

            if (upd.CostPrice.HasValue) line.CostPrice = upd.CostPrice.Value;

            if (upd.LineNote != null) line.LineNote = upd.LineNote.Trim();
            if (upd.SerialNumbers != null)
                line.SerialNumbersText = upd.SerialNumbers.Count == 0 ? null : PosSerialRegistry.Join(upd.SerialNumbers);

            line.UpdatedAt = DateTime.UtcNow;

            line.UpdatedBy = CurrentUserEmail;

        }



        RecalcTotals(issue, issue.Lines);

        issue.UpdatedAt = DateTime.UtcNow;

        issue.UpdatedBy = CurrentUserEmail;

        await dbContext.SaveChangesAsync();
        if (lockTx != null) await lockTx.CommitAsync();

        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(issue, issue.Lines.ToList()))));

    }



        [HttpPost("{id:guid}/complete")]
    [StoreWriteQueue]
    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> CompleteIssue(string kind, Guid id)
    {
        if (!TryParseKind(kind, out var issueKind, out _, out var noteFallback))
            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));

        var storeId = RequiredStoreId;
        // .AsTracking(): RecalcTotals + IssuedAt/IssuedBy ghi trên issue rồi SaveChangesAsync;
        // Status/CompletedAt được persist riêng qua ExecuteUpdateAsync (ổn), nhưng phần còn lại
        // cần entity tracked mới lưu được — thiếu dòng này thì "hoàn thành" xong tồn kho trừ đúng
        // nhưng IssuedAt/IssuedBy/TotalQty/TotalValue trên phiếu vẫn null/0.
        var issue = await dbContext.PosStockIssues
            .AsTracking()
            .Include(i => i.Lines)
            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&
                                      i.Kind == issueKind && i.Deleted == null);
        if (issue == null)
            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));
        if (issue.Status != PosStockIssueStatus.Draft)
            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Phiếu không ở trạng thái tạm"));
        if (issue.Lines.Count == 0 || !issue.Lines.Any(l => l.Qty > 0))
            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Phiếu không có dòng hàng hợp lệ"));

        RecalcTotals(issue, issue.Lines);

        await using var tx = await dbContext.Database.BeginTransactionAsync();
        try
        {
            var completedAt = DateTime.UtcNow;
            var (claimed, claimErr) = await PosDocStatusPersistHelper.SetStockIssueStatusAsync(
                dbContext, id, storeId, issueKind,
                PosStockIssueStatus.Draft, PosStockIssueStatus.Completed,
                CurrentUserEmail, completedAt, allowAlready: false);
            if (!claimed)
            {
                await tx.RollbackAsync();
                return Conflict(AppResponse<StockIssueKiotDto>.Fail(claimErr ?? "Phiếu đã được xử lý"));
            }
            // Máy khác vừa lưu dòng phiếu giữa lúc đọc phiếu và lúc chốt (sửa dòng khóa phiếu nên tới đây đã xong):
            // trước đây kho trừ theo số cũ còn phiếu ghi số mới.
            var dbLines = await dbContext.PosStockIssueLines.AsNoTracking()
                .Where(l => l.IssueId == id && l.StoreId == storeId)
                .Select(l => new { l.Id, l.Qty, l.CostPrice, l.VariantId, l.SerialNumbersText })
                .ToListAsync();
            var loadedLines = issue.Lines.ToDictionary(l => l.Id);
            if (dbLines.Count != loadedLines.Count || dbLines.Any(d => !loadedLines.TryGetValue(d.Id, out var l)
                    || l.Qty != d.Qty || l.CostPrice != d.CostPrice || l.VariantId != d.VariantId
                    || l.SerialNumbersText != d.SerialNumbersText))
            {
                await tx.RollbackAsync();
                return Conflict(AppResponse<StockIssueKiotDto>.Fail(
                    "Phiếu vừa được sửa ở máy khác — tải lại phiếu, kiểm tra rồi bấm hoàn thành lần nữa."));
            }

            issue.Status = PosStockIssueStatus.Completed;
            issue.CompletedAt = completedAt;
            issue.IssuedAt ??= DateTime.UtcNow;
            issue.IssuedBy ??= CurrentUserEmail;
            await PosPurchaseStockHelper.ApplyIssueStockAsync(
                dbContext, storeId, issue, issue.Lines.ToList(), CurrentUserEmail, noteFallback);
            await dbContext.SaveChangesAsync();
            await tx.CommitAsync();
        }
        catch (InvalidOperationException ex)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<StockIssueKiotDto>.Fail(ex.Message));
        }
        catch (DbUpdateConcurrencyException)
        {
            // Hàng vừa được bán / nhập ở máy khác (xmin đổi) — báo dễ hiểu thay vì lỗi 500.
            await tx.RollbackAsync();
            dbContext.ChangeTracker.Clear();
            return Conflict(AppResponse<StockIssueKiotDto>.Fail(
                "Tồn kho vừa thay đổi do có giao dịch khác cùng lúc — bấm hoàn thành phiếu lần nữa."));
        }
        catch
        {
            await tx.RollbackAsync();
            throw;
        }

        dbContext.ChangeTracker.Clear();

        var fresh = await dbContext.PosStockIssues.AsNoTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (fresh == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));



        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(fresh, fresh.Lines.ToList()))));

    }



    [HttpPost("{id:guid}/cancel")]
    [StoreWriteQueue]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> CancelIssue(string kind, Guid id)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out var noteFallback))

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        var issue = await dbContext.PosStockIssues

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (issue == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, issue.BranchId) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<StockIssueKiotDto>.Fail(branchDenied));

        if (issue.Status != PosStockIssueStatus.Completed)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Chỉ hủy được phiếu đã xuất — phiếu tạm dùng Xóa"));



        await using var tx = await dbContext.Database.BeginTransactionAsync();

        try

        {

            await PosPurchaseStockHelper.ReverseIssueStockAsync(

                dbContext, storeId, issue, issue.Lines.ToList(), CurrentUserEmail, noteFallback);

            await dbContext.SaveChangesAsync();



            var (statusOk, statusErr) = await PosDocStatusPersistHelper.SetStockIssueStatusAsync(

                dbContext, id, storeId, issueKind,

                PosStockIssueStatus.Completed, PosStockIssueStatus.Cancelled,

                CurrentUserEmail, allowAlready: false); // huỷ trùng → rollback, không hoàn kho lần 2

            if (!statusOk)

            {

                await tx.RollbackAsync();

                return BadRequest(AppResponse<StockIssueKiotDto>.Fail(statusErr!));

            }



            await tx.CommitAsync();

        }

        catch (InvalidOperationException ex)

        {

            await tx.RollbackAsync();

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail(ex.Message));

        }

        catch

        {

            await tx.RollbackAsync();

            throw;

        }



        dbContext.ChangeTracker.Clear();

        var fresh = await dbContext.PosStockIssues.AsNoTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (fresh == null)

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));



        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(fresh, fresh.Lines.ToList()))));

    }



    [HttpDelete("{id:guid}")]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<object>>> DeleteIssue(string kind, Guid id)

    {

        if (!TryParseKind(kind, out var issueKind, out _, out _))

            return BadRequest(AppResponse<object>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        var issue = await dbContext.PosStockIssues

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (issue == null)

            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu xuất"));
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, issue.BranchId) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(branchDenied));

        if (issue.Status == PosStockIssueStatus.Completed)

            return BadRequest(AppResponse<object>.Fail("Phiếu đã xuất — hãy Hủy trước khi xóa"));



        var (deleteOk, deleteErr) = await PosDocStatusPersistHelper.SoftDeleteStockIssueAsync(

            dbContext, id, storeId, issueKind, CurrentUserEmail);

        if (!deleteOk)

            return BadRequest(AppResponse<object>.Fail(deleteErr!));



        dbContext.ChangeTracker.Clear();

        return Ok(AppResponse<object>.Success(new { deleted = true }));

    }



    [HttpPost("{id:guid}/copy")]
    [StoreWriteQueue]

    [RequirePosStockIssueKind(ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockIssueKiotDto>>> CopyIssue(string kind, Guid id)

    {

        if (!TryParseKind(kind, out var issueKind, out var prefix, out _) || issueKind == PosStockIssueKind.Generic)

            return BadRequest(AppResponse<StockIssueKiotDto>.Fail("Loại phiếu không hợp lệ"));



        var storeId = RequiredStoreId;

        var src = await dbContext.PosStockIssues.AsNoTracking()

            .Include(i => i.Lines)

            .FirstOrDefaultAsync(i => i.Id == id && i.StoreId == storeId &&

                                      i.Kind == issueKind && i.Deleted == null);

        if (src == null || PosBranchDocGuard.ReadDenied(HttpContext, src.BranchId))

            return NotFound(AppResponse<StockIssueKiotDto>.Fail("Không tìm thấy phiếu xuất"));



        var issueNo = await NextIssueNoAsync(storeId, issueKind, prefix);

        var issue = new PosStockIssue

        {

            Id = Guid.NewGuid(),

            StoreId = storeId,

            IssueNo = issueNo,

            Kind = issueKind,

            Note = src.Note,

            CategoryName = src.CategoryName,

            RecipientName = src.RecipientName,

            Status = PosStockIssueStatus.Draft,

            IsActive = true,

            CreatedBy = CurrentUserEmail,

        };



        var lines = new List<PosStockIssueLine>();

        foreach (var l in src.Lines.InEntryOrder())

        {

            var (built, _) = await BuildLineAsync(storeId, issue.Id, l.ProductId, l.VariantId);

            if (built == null) continue;

            built.Qty = l.Qty;

            built.CostPrice = l.CostPrice;

            built.LineNote = l.LineNote;

            lines.Add(built);

        }



        RecalcTotals(issue, lines);

        dbContext.PosStockIssues.Add(issue);

        if (lines.Count > 0)

            dbContext.PosStockIssueLines.AddRange(lines);

        await SaveWithFreshIssueNoAsync(issue, storeId, prefix);

        return Ok(AppResponse<StockIssueKiotDto>.Success(await WithSerialFlagsAsync(MapIssue(issue, lines))));

    }



    private async Task<(PosStockIssueLine? Line, string? Error)> BuildLineAsync(

        Guid storeId, Guid issueId, Guid productId, Guid? variantId)

    {

        var p = await dbContext.PosProducts.AsNoTracking()

            .FirstOrDefaultAsync(x => x.Id == productId && x.StoreId == storeId && x.Deleted == null);

        if (p == null) return (null, "Không tìm thấy hàng hóa");

        // Dịch vụ không tồn kho → không xuất được (trừ món pha chế khai là dịch vụ có định lượng: xuất trừ NVL).
        // Combo: xuất trừ thành phần như lúc bán — combo chưa khai thành phần thì không có gì để trừ.
        if (p.ProductType == PosProductType.Service &&
            !await dbContext.PosProductRecipeLines.AsNoTracking()
                .AnyAsync(r => r.ParentProductId == p.Id && r.StoreId == storeId && r.Deleted == null))
            return (null, $"«{p.Name}» là dịch vụ — không quản lý tồn kho nên không xuất được");
        if (p.ProductType == PosProductType.Combo &&
            !await dbContext.PosProductComboLines.AsNoTracking()
                .AnyAsync(c => c.ComboProductId == p.Id && c.StoreId == storeId && c.Deleted == null))
            return (null, $"Combo «{p.Name}» chưa có thành phần — không xuất được");



        PosProductVariant? variant = null;

        if (variantId.HasValue)

        {

            variant = await dbContext.PosProductVariants.AsNoTracking()

                .FirstOrDefaultAsync(v => v.Id == variantId && v.ProductId == productId &&

                                          v.StoreId == storeId && v.Deleted == null);

            if (variant == null) return (null, "Hàng cùng loại không hợp lệ");

        }



        var cost = variant?.CostPrice ?? p.CostPrice;

        var unitName = PosPurchaseStockHelper.ParseUnitName(variant?.AttributeJson) ?? p.BaseUnitName;

        return (new PosStockIssueLine

        {

            Id = Guid.NewGuid(),

            StoreId = storeId,

            IssueId = issueId,

            ProductId = p.Id,

            VariantId = variant?.Id,

            ProductName = variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson)

                ? $"{p.Name} — {variant.Name}"

                : p.Name,

            ProductCode = variant?.SkuCode ?? p.ProductCode,

            UnitName = unitName,

            CostPrice = cost,

            Qty = 1,

            IsActive = true,

            CreatedBy = CurrentUserEmail,

        }, null);

    }



    private static void RecalcTotals(PosStockIssue issue, IEnumerable<PosStockIssueLine> lines)

    {

        var list = lines.ToList();

        issue.TotalQty = list.Sum(l => l.Qty);

        issue.TotalValue = list.Sum(l => l.Qty * l.CostPrice);

    }



    private static StockIssueKiotLineDto MapLine(PosStockIssueLine l) =>

        new(l.Id, l.ProductId, l.VariantId, l.ProductCode ?? "", l.ProductName, l.UnitName,

            l.Qty, l.CostPrice, l.Qty * l.CostPrice, l.LineNote,
            false, PosSerialRegistry.Parse(l.SerialNumbersText));



    /// <summary>Gắn cờ «bắt buộc seri» cho từng dòng để màn hình hiện nút chọn seri.</summary>
    private async Task<StockIssueKiotDto> WithSerialFlagsAsync(StockIssueKiotDto dto)
    {
        var ids = dto.Lines.Select(l => l.ProductId).Distinct().ToList();
        if (ids.Count == 0) return dto;
        var set = (await dbContext.PosProducts.AsNoTracking()
            .Where(p => ids.Contains(p.Id) && p.RequiresSerial).Select(p => p.Id).ToListAsync()).ToHashSet();
        return dto with { Lines = dto.Lines.Select(l => l with { RequiresSerial = set.Contains(l.ProductId) }).ToList() };
    }

    private static StockIssueKiotDto MapIssue(PosStockIssue issue, List<PosStockIssueLine> lines) =>

        new(issue.Id, issue.IssueNo, issue.Kind.ToString(), issue.Status.ToString(), issue.Note,

            issue.CategoryName, issue.RecipientName,

            issue.IssuedAt, issue.IssuedBy, issue.CompletedAt,

            issue.TotalQty, issue.TotalValue,

            issue.CreatedAt, issue.CreatedBy,

            lines.InEntryOrder().Select(MapLine).ToList());



    private static StockIssueKiotSummaryDto MapSummary(PosStockIssue issue)

    {

        var lines = issue.Lines.ToList();

        return new StockIssueKiotSummaryDto(

            issue.Id, issue.IssueNo, issue.Kind.ToString(), issue.Status.ToString(), issue.Note,

            issue.CategoryName, issue.RecipientName,

            issue.IssuedAt, issue.IssuedBy, issue.CompletedAt,

            issue.TotalQty, issue.TotalValue,

            issue.CreatedAt, issue.CreatedBy, lines.Count);

    }



    private async Task<string> NextIssueNoAsync(Guid storeId, PosStockIssueKind issueKind, string prefix)

    {

        // Chỉ lấy vài số lớn nhất (dài nhất rồi lớn nhất theo chữ) — trước đây tải MỌI số phiếu của cửa hàng.
        // Tính cả phiếu đã xóa — không cấp lại số của phiếu đã xóa (lịch sử đối soát có hai phiếu cùng số).
        var top = await dbContext.PosStockIssues.IgnoreQueryFilters().AsNoTracking()

            .Where(i => i.StoreId == storeId && i.Kind == issueKind && i.IssueNo.StartsWith(prefix))

            .OrderByDescending(i => i.IssueNo.Length).ThenByDescending(i => i.IssueNo)

            .Select(i => i.IssueNo)

            .Take(50)

            .ToListAsync();

        var max = 0L;

        foreach (var no in top)

        {

            var numPart = no.Length > prefix.Length ? no[prefix.Length..] : "";

            if (numPart.Length <= 9 && long.TryParse(numPart, out var n) && n > max) max = n;

        }

        return prefix + (max + 1).ToString("D6");

    }



    /// <summary>
    /// Lưu phiếu mới; hai máy cùng lấy một số phiếu → chỉ mục duy nhất (StoreId, IssueNo) báo trùng → lấy số mới, lưu lại.
    /// </summary>
    private async Task SaveWithFreshIssueNoAsync(PosStockIssue issue, Guid storeId, string prefix)
    {
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                await dbContext.SaveChangesAsync();
                return;
            }
            catch (DbUpdateException ex) when (attempt < 4 &&
                ex.InnerException is Npgsql.PostgresException { SqlState: "23505" } pg &&
                (pg.ConstraintName ?? "").Contains("IssueNo", StringComparison.OrdinalIgnoreCase))
            {
                issue.IssueNo = await NextIssueNoAsync(storeId, issue.Kind, prefix);
            }
        }
    }



    private static bool TryParseKind(

        string kind, out PosStockIssueKind issueKind, out string prefix, out string noteFallback)

    {

        switch (kind.Trim().ToLowerInvariant())

        {

            case "damage":

                issueKind = PosStockIssueKind.Damage;

                prefix = "XH";

                noteFallback = "Xuất hủy";

                return true;

            case "internal-use":

                issueKind = PosStockIssueKind.InternalUse;

                prefix = "XDNB";

                noteFallback = "Xuất dùng nội bộ";

                return true;

            // Phiếu xuất kho chung (POST api/pos/stock/issues cũ) — chỉ để xem / hủy; tạo mới vẫn qua endpoint cũ.
            case "issues":
            case "generic":
                issueKind = PosStockIssueKind.Generic;
                prefix = "XK";
                noteFallback = "Xuất kho";
                return true;

            default:

                issueKind = default;

                prefix = "";

                noteFallback = "";

                return false;

        }

    }

}

