using ZKTecoADMS.Application.Helpers;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/stock/counts")]
[Authorize]
[MaskCostData("systemValue", "actualValue", "diffValue", "totalSystemValue", "totalActualValue", "totalDiffValue")]
public class PosStockCountsController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    /// <param name="SeedAllProducts">Cách cũ: true = tất cả hàng (khi không gửi <paramref name="Scope"/>).</param>
    /// <param name="Scope">
    /// Phạm vi tạo dòng: <c>all</c> (tất cả hàng quản lý tồn) · <c>categories</c> (theo nhóm hàng, gồm nhóm con) ·
    /// <c>products</c> (danh sách hàng) · <c>locations</c> (theo vị trí / kệ) · <c>in-stock</c> (chỉ hàng còn tồn) ·
    /// <c>empty</c> (phiếu trống, tự thêm). Null = theo <paramref name="SeedAllProducts"/>.
    /// </param>
    /// <param name="OnlyInStock">Chỉ giữ hàng có tồn ≠ 0 ở chi nhánh phiếu (kết hợp được với nhóm / vị trí).</param>
    /// <param name="IsBlind">Kiểm mù: nhân viên không thấy tồn sổ / chênh lệch.</param>
    public record CreateStockCountDto(
        string? Name, string? Note, bool SeedAllProducts = false,
        string? Scope = null, List<Guid>? CategoryIds = null, List<Guid>? ProductIds = null,
        List<Guid>? StorageLocationIds = null, bool OnlyInStock = false, bool IsBlind = false);

    /// <param name="IsBlind">Bật / tắt kiểm mù (phiếu tạm; chỉ người xem được tồn sổ mới đổi được). Null = giữ nguyên.</param>
    public record UpdateStockCountDto(string? Note, bool? IsBlind = null);

    /// <param name="Uncounted">
    /// Dòng chưa đếm khi cân bằng: <c>block</c> (mặc định — từ chối) · <c>zero</c> (coi là 0, trừ hết tồn) ·
    /// <c>keep</c> (coi như khớp tồn hiện tại, không đổi) · <c>remove</c> (bỏ các dòng đó khỏi phiếu).
    /// </param>
    public record CompleteCountDto(string? Uncounted = null);

    /// <param name="UnitId">ĐVT quy đổi (PosProductUnits) — số lượng nhân hệ số về đơn vị cơ bản.</param>
    /// <param name="ConversionRate">Hệ số khi không có <paramref name="UnitId"/> (bộ đọc file đã quy đổi sẵn).</param>
    public record ImportCountLineInput(
        Guid ProductId, Guid? VariantId, Guid? UnitId, decimal? ConversionRate, decimal Qty);

    /// <param name="Mode"><c>set</c> = đặt số đếm bằng số trong file · <c>add</c> = cộng thêm vào số đếm hiện có.</param>
    public record ImportCountLinesDto(string? Mode, List<ImportCountLineInput>? Lines);

    /// <param name="Updated">Dòng đã có trong phiếu được cập nhật số đếm.</param>
    /// <param name="Created">Dòng mới thêm vào phiếu.</param>
    /// <param name="Errors">Dòng bị bỏ qua (hàng không quản lý tồn, không tìm thấy, số âm…).</param>
    public record ImportCountResultDto(StockCountDto Count, int Updated, int Created, List<string> Errors);

    public record AddCountLineInput(Guid ProductId, Guid? VariantId);

    /// <param name="CheckBase">Máy gửi kèm số đếm nó đang thấy (<paramref name="BaseCountedQty"/>): số trên máy chủ đã khác
    /// (máy quét khác vừa cộng) thì từ chối thay vì ghi đè bằng số tuyệt đối cũ.</param>
    /// <param name="CountedSecondsAgo">Dòng được đếm lần đầu cách đây bao nhiêu giây (app giữ số gõ tay tới lúc lưu / cân
    /// bằng). Máy chủ lùi «tồn sổ lúc đếm» về đúng thời điểm đó; trống = app cũ, lấy tồn lúc lưu.</param>
    public record UpdateCountLineDto(Guid LineId, decimal? CountedQty, bool? IsChecked, bool CheckBase = false, decimal? BaseCountedQty = null,
        double? CountedSecondsAgo = null);

    public record UpdateCountLinesDto(List<UpdateCountLineDto> Lines);

    /// <param name="Codes">Mã quét theo thứ tự (trùng = quét nhiều lần = cộng nhiều lần).</param>
    /// <param name="BatchId">Mã lô do máy tạo, giữ nguyên khi gửi lại — lô đã cộng rồi thì máy chủ bỏ qua.</param>
    /// <param name="CodeSecondsAgo">Từng mã trong <paramref name="Codes"/> được quét cách đây bao nhiêu giây (lô nằm chờ vì
    /// mất mạng) — xem CountedSecondsAgo. Khác số phần tử với Codes thì bỏ qua.</param>
    public record ScanCountCodesDto(List<string>? Codes, string? DeviceName, string? BatchId = null,
        List<double>? CodeSecondsAgo = null);

    public record ScanCountMatchDto(Guid LineId, string ProductName, string? UnitName, decimal Added, decimal CountedQty);

    /// <param name="Unknown">Mã không khớp hàng nào (kèm số lần quét).</param>
    /// <param name="NotTracked">Mã khớp hàng không quản lý tồn (dịch vụ…) — bỏ qua.</param>
    /// <param name="AlreadyApplied">Lô (BatchId) này đã được cộng trước đó — lần gửi lại không cộng thêm.</param>
    public record ScanCountResultDto(
        StockCountDto Count, int ScannedCodes, int MatchedCodes,
        List<ScanCountMatchDto> Matches, Dictionary<string, int> Unknown, Dictionary<string, int> NotTracked,
        bool AlreadyApplied = false);

    /// <summary>Phiếu kiểm mù mà người xem không có quyền: SystemQty / DiffQty / DiffValue = null.</summary>
    public record StockCountLineDto(
        Guid Id, Guid ProductId, Guid? VariantId, string ProductCode, string ProductName,
        string? UnitName, decimal? SystemQty, decimal? CountedQty, bool IsChecked,
        decimal? DiffQty, decimal? DiffValue, decimal CostPrice);

    /// <param name="IsBlind">Phiếu kiểm mù.</param>
    /// <param name="SystemHidden">Người xem không được thấy tồn sổ / chênh lệch (các trường đó = null).</param>
    public record StockCountDto(
        Guid Id, string CountNo, string Name, string? Note, string Status,
        DateTime? CompletedAt, DateTime CreatedAt, string? CreatedBy, string? BalancedBy,
        decimal TotalActualQty, decimal TotalActualValue,
        decimal? TotalDiffQty, decimal? TotalDiffValue,
        decimal? QtyIncrease, decimal? QtyDecrease,
        List<StockCountLineDto> Lines,
        bool IsBlind = false, bool SystemHidden = false, Guid? BranchId = null);

    public record StockCountSummaryDto(
        Guid Id, string CountNo, string Name, string? Note, string Status,
        DateTime? CompletedAt, DateTime CreatedAt, string? CreatedBy, string? BalancedBy,
        int LineCount, int CheckedCount,
        decimal TotalActualQty, decimal TotalActualValue,
        decimal? TotalDiffQty, decimal? TotalDiffValue,
        decimal? QtyIncrease, decimal? QtyDecrease,
        bool IsBlind = false, bool SystemHidden = false);

    [HttpPost]
    [StoreWriteQueue]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> CreateCount([FromBody] CreateStockCountDto dto)
    {
        var storeId = RequiredStoreId;
        var scope = (dto.Scope ?? (dto.SeedAllProducts ? "all" : "empty")).Trim().ToLowerInvariant();
        var onlyInStock = dto.OnlyInStock || scope is "in-stock" or "instock";
        var categoryIds = (dto.CategoryIds ?? []).Distinct().ToList();
        var productIds = (dto.ProductIds ?? []).Distinct().ToList();
        var locationIds = (dto.StorageLocationIds ?? []).Distinct().ToList();
        switch (scope)
        {
            case "all" or "in-stock" or "instock" or "empty":
                break;
            case "categories" when categoryIds.Count == 0:
                return BadRequest(AppResponse<StockCountDto>.Fail("Chưa chọn nhóm hàng cần kiểm"));
            case "products" when productIds.Count == 0:
                return BadRequest(AppResponse<StockCountDto>.Fail("Chưa chọn hàng cần kiểm"));
            case "locations" when locationIds.Count == 0:
                return BadRequest(AppResponse<StockCountDto>.Fail("Chưa chọn vị trí / kệ cần kiểm"));
            case "categories" or "products" or "locations":
                break;
            default:
                return BadRequest(AppResponse<StockCountDto>.Fail("Phạm vi kiểm kê không hợp lệ"));
        }

        var countNo = await NextCountNoAsync(storeId);
        var count = new PosStockCount
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            CountNo = countNo,
            Name = string.IsNullOrWhiteSpace(dto.Name) ? countNo : dto.Name.Trim(),
            Note = dto.Note?.Trim(),
            Status = PosStockCountStatus.InProgress,
            IsBlind = dto.IsBlind,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };

        List<PosStockCountLine> lines;
        if (scope == "empty")
            lines = new List<PosStockCountLine>();
        else
        {
            IQueryable<PosProduct> FilterScope(IQueryable<PosProduct> q) => scope switch
            {
                "categories" => q.Where(p => p.CategoryId != null && categoryIds.Contains(p.CategoryId.Value)),
                "products" => q.Where(p => productIds.Contains(p.Id)),
                "locations" => q.Where(p => p.StorageLocationId != null && locationIds.Contains(p.StorageLocationId.Value)),
                _ => q,
            };
            if (scope == "categories")
                categoryIds = await ExpandCategoryTreeAsync(storeId, categoryIds);
            lines = await BuildAllProductLinesAsync(storeId, count.Id, FilterScope);
        }
        await RebaseSystemQtyToBranchAsync(storeId, count.BranchId, lines);
        // «Chỉ hàng còn tồn»: tồn ở chi nhánh phiếu kiểm (đã quy về chi nhánh ở bước trên) khác 0 — tồn âm cũng phải kiểm.
        if (onlyInStock)
            lines = lines.Where(l => l.SystemQty != 0).ToList();
        if (scope != "empty" && lines.Count == 0)
            return BadRequest(AppResponse<StockCountDto>.Fail(onlyInStock
                ? "Không có hàng nào còn tồn trong phạm vi đã chọn"
                : "Không có hàng quản lý tồn kho trong phạm vi đã chọn"));

        dbContext.PosStockCounts.Add(count);
        if (lines.Count > 0)
            dbContext.PosStockCountLines.AddRange(lines);
        await SaveWithFreshCountNoAsync(count, storeId);

        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(count, lines)));
    }

    /// <summary>Nhóm đã chọn + mọi nhóm con cháu (cây nhóm hàng).</summary>
    private async Task<List<Guid>> ExpandCategoryTreeAsync(Guid storeId, List<Guid> roots)
    {
        var all = await dbContext.PosProductCategories.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null)
            .Select(c => new { c.Id, c.ParentId })
            .ToListAsync();
        var children = all.Where(c => c.ParentId != null)
            .GroupBy(c => c.ParentId!.Value)
            .ToDictionary(g => g.Key, g => g.Select(c => c.Id).ToList());
        var result = new HashSet<Guid>(roots);
        var queue = new Queue<Guid>(roots);
        while (queue.Count > 0)
        {
            var id = queue.Dequeue();
            foreach (var child in children.GetValueOrDefault(id) ?? [])
                if (result.Add(child)) queue.Enqueue(child);
        }
        return result.ToList();
    }

    [HttpGet]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListCounts(
        [FromQuery] string? search,
        [FromQuery] string? status,
        [FromQuery] string? statuses,
        [FromQuery] string? createdBy,
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? sort,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);

        var query = dbContext.PosStockCounts.AsNoTracking()
            .Include(c => c.Lines)
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive)
            .ApplyBranchScope(HttpContext.BranchContext());

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            query = query.Where(c => VnSearch.Has(c.CountNo, s) ||
                                     VnSearch.Has(c.Name, s) ||
                                     (c.Note != null && VnSearch.Has(c.Note, s)) ||
                                     c.Lines.Any(l => VnSearch.Has(l.ProductName, s) ||
                                         (l.ProductCode != null && VnSearch.Has(l.ProductCode, s))));
        }
        if (!string.IsNullOrWhiteSpace(statuses))
        {
            var statusList = statuses.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(s => Enum.TryParse<PosStockCountStatus>(s, true, out var x) ? x : (PosStockCountStatus?)null)
                .Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();
            if (statusList.Count > 0)
                query = query.Where(c => statusList.Contains(c.Status));
        }
        else if (!string.IsNullOrWhiteSpace(status) &&
                 Enum.TryParse<PosStockCountStatus>(status, true, out var st))
            query = query.Where(c => c.Status == st);
        if (!string.IsNullOrWhiteSpace(createdBy))
            query = query.Where(c => c.CreatedBy != null && c.CreatedBy.Contains(createdBy.Trim()));
        if (from.HasValue) query = query.Where(c => c.CreatedAt >= from.Value.Date.AddHours(-7));
        if (to.HasValue) query = query.Where(c => c.CreatedAt < to.Value.Date.AddDays(1).AddHours(-7));

        var total = await query.CountAsync();
        // sort: time_desc (mặc định) | time_asc | no_asc.
        var ordered = sort switch
        {
            "time_asc" => query.OrderBy(c => c.CreatedAt),
            "no_asc" => query.OrderBy(c => c.CountNo),
            _ => query.OrderByDescending(c => c.CreatedAt),
        };
        var rows = await ordered
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .ToListAsync();

        var canSee = rows.Any(r => r.IsBlind) && await CanSeeBlindSystemAsync();
        var items = rows.Select(r => MapSummary(r, r.IsBlind && !canSee)).ToList();
        return Ok(AppResponse<object>.Success(new { total, page, pageSize, items }));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> GetCount(Guid id)
    {
        var storeId = RequiredStoreId;
        var count = await dbContext.PosStockCounts.AsNoTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null || PosBranchDocGuard.ReadDenied(HttpContext, count.BranchId))
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));

        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(count, count.Lines.ToList())));
    }

    [HttpPut("{id:guid}")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> UpdateCount(
        Guid id, [FromBody] UpdateStockCountDto dto)
    {
        var storeId = RequiredStoreId;
        var count = await dbContext.PosStockCounts.AsTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (count.Status != PosStockCountStatus.InProgress)
            return BadRequest(AppResponse<StockCountDto>.Fail("Chỉ sửa được phiếu tạm"));

        if (dto.IsBlind.HasValue && dto.IsBlind.Value != count.IsBlind)
        {
            // Tắt kiểm mù = lộ tồn sổ cho người đếm → chỉ người vốn được xem tồn sổ mới đổi.
            if (!await CanSeeBlindSystemAsync())
                return StatusCode(403, AppResponse<StockCountDto>.Fail(
                    "Chỉ chủ cửa hàng / quản lý mới bật / tắt được kiểm mù"));
            count.IsBlind = dto.IsBlind.Value;
        }
        count.Note = dto.Note?.Trim();
        count.UpdatedAt = DateTime.UtcNow;
        count.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(count, count.Lines.ToList())));
    }

    [HttpPost("{id:guid}/lines/add")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> AddLines(
        Guid id, [FromBody] List<AddCountLineInput> inputs)
    {
        var storeId = RequiredStoreId;
        if (inputs == null || inputs.Count == 0)
            return BadRequest(AppResponse<StockCountDto>.Fail("Không có dòng hàng"));

        // Khóa theo phiếu: hai máy cùng thêm một hàng không tạo hai dòng (bảng dòng không có chỉ mục duy nhất).
        await using var tx = await BeginCountLockAsync(id);
        var count = await dbContext.PosStockCounts
            .AsTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (count.Status != PosStockCountStatus.InProgress)
            return BadRequest(AppResponse<StockCountDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));

        var info = await LoadVariantInfoAsync(storeId,
            inputs.Where(i => i.VariantId.HasValue).Select(i => i.VariantId!.Value)
                .Concat(count.Lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value)));

        // ĐVT quy đổi (Thùng = 24 lon) dùng chung tồn hàng gốc → đếm vào DÒNG HÀNG GỐC (như quét mã thùng),
        // không tạo dòng riêng: hai dòng cùng so với cả tồn kho thì cân bằng bị trừ hai lần.
        var wanted = new List<(Guid Pid, Guid? Vid)>();
        var alreadyPresent = 0;
        foreach (var input in inputs)
        {
            Guid? vid = input.VariantId;
            if (vid.HasValue && info.TryGetValue(vid.Value, out var vi) && vi.UnitOnly && vi.ProductId == input.ProductId)
                vid = null;
            var exists = vid.HasValue
                ? count.Lines.Any(l => l.ProductId == input.ProductId && l.VariantId == vid)
                : FindSharedLine(count.Lines, input.ProductId, info) != null;
            if (exists) { alreadyPresent++; continue; }
            if (!wanted.Contains((input.ProductId, vid))) wanted.Add((input.ProductId, vid));
        }

        var built = await BuildLinesAsync(storeId, count.Id, wanted);
        var added = wanted.Select(k => built[k].Line).Where(l => l != null).Select(l => l!).ToList();
        var firstError = wanted.Select(k => built[k].Error).FirstOrDefault(e => e != null);

        if (added.Count == 0)
        {
            if (firstError != null || alreadyPresent == 0)
                return BadRequest(AppResponse<StockCountDto>.Fail(firstError ?? "Hàng đã có trong phiếu hoặc không hợp lệ"));
            // Hàng đã có sẵn (máy khác vừa thêm / chọn ĐVT quy đổi của hàng đã có) → trả phiếu hiện tại.
            await tx.CommitAsync();
            return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(count, count.Lines.ToList())));
        }
        await RebaseSystemQtyToBranchAsync(storeId, count.BranchId, added);

        dbContext.PosStockCountLines.AddRange(added);
        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();
        return Ok(AppResponse<StockCountDto>.Success(
            await MapCountAsync(count, count.Lines.Concat(added).DistinctBy(l => l.Id).ToList())));
    }

    [HttpDelete("{id:guid}/lines/{lineId:guid}")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> RemoveLine(Guid id, Guid lineId)
    {
        var storeId = RequiredStoreId;
        await using var tx = await BeginCountLockAsync(id);
        var count = await dbContext.PosStockCounts
            .AsTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (count.Status != PosStockCountStatus.InProgress)
            return BadRequest(AppResponse<StockCountDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));

        var line = count.Lines.FirstOrDefault(l => l.Id == lineId);
        if (line == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy dòng hàng"));

        var remaining = count.Lines.Where(l => l.Id != lineId).ToList();
        dbContext.PosStockCountLines.Remove(line);
        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();
        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(count, remaining)));
    }

    [HttpPut("{id:guid}/lines")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> UpdateLines(
        Guid id, [FromBody] UpdateCountLinesDto dto)
    {
        var storeId = RequiredStoreId;
        if ((dto.Lines ?? []).Any(u => u.CountedQty < 0))
            return BadRequest(AppResponse<StockCountDto>.Fail("Số lượng thực tế không được âm"));

        await using var tx = await BeginCountLockAsync(id);
        var count = await dbContext.PosStockCounts
            .AsTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (count.Status != PosStockCountStatus.InProgress)
            return BadRequest(AppResponse<StockCountDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));

        // Tồn sổ «lúc đếm»: chốt MỘT lần khi dòng được đếm lần đầu (số đếm đang trống). Sửa / quét thêm sau đó giữ
        // nguyên mốc — trước đây chốt lại mỗi lần đổi số nên hàng bán giữa hai lần quét bị «cộng bù» khi cân bằng.
        // Khi cân bằng chỉ cộng / trừ chênh lệch (đếm − tồn lúc đếm) vào tồn hiện tại.
        var updates = dto.Lines ?? new List<UpdateCountLineDto>();
        var lineMap = count.Lines.GroupBy(l => l.Id).ToDictionary(g => g.Key, g => g.First());
        // Kiểm mù: «đánh dấu khớp» không kèm số = chép tồn sổ vào số đếm → lộ tồn sổ cho người không được xem.
        if (await HideSystemAsync(count) && updates.Any(u =>
                u.IsChecked == true && !u.CountedQty.HasValue &&
                lineMap.TryGetValue(u.LineId, out var ml) && !ml.CountedQty.HasValue))
            return BadRequest(AppResponse<StockCountDto>.Fail(
                "Phiếu kiểm mù: hãy nhập số đếm thực tế cho dòng hàng (không đánh dấu «khớp» được)"));
        var firstCounted = updates
            .Where(u => u.CountedQty.HasValue || u.IsChecked == true)
            .Select(u => lineMap.GetValueOrDefault(u.LineId))
            .Where(l => l != null && !l.CountedQty.HasValue)
            .Select(l => l!)
            .Distinct()
            .ToList();
        // Số gõ tay nằm trong app tới lúc lưu: hàng bán xen giữa «đếm» và «lưu» phải nằm SAU mốc, nếu không đếm 46 / sổ 48
        // rồi bán 3 cái sẽ thành sổ 45, lệch +1 và cân bằng cộng ngược 3 cái đã bán vào kho.
        var countedAt = new Dictionary<Guid, DateTime>();
        foreach (var u in updates)
            if (CountedAtUtc(u.CountedSecondsAgo) is { } at) countedAt[u.LineId] = at;
        var liveQty = await LoadLiveSystemQtyAsync(storeId, firstCounted, count.BranchId, countedAt);

        // Hai máy cùng đếm một dòng: máy A gửi số tuyệt đối tính từ số cũ (10 + 1 = 11) trong khi đầu đọc RFID của máy B
        // vừa cộng 5 (15) → trước đây ghi 11, mất 5 cái, cân bằng xuất hủy hàng đang có thật.
        var stale = updates
            .Where(u => u.CheckBase && u.CountedQty.HasValue && lineMap.ContainsKey(u.LineId))
            .Select(u => (u, line: lineMap[u.LineId]))
            // Số trên máy chủ đã đúng bằng số đang gửi = lần gửi trước đã ghi, máy chỉ không nhận được trả lời.
            .Where(x => x.line.CountedQty != x.u.CountedQty)
            .Where(x => x.line.CountedQty.HasValue != x.u.BaseCountedQty.HasValue
                        || (x.line.CountedQty.HasValue && Math.Abs(x.line.CountedQty.Value - x.u.BaseCountedQty!.Value) > 0.00005m))
            .Select(x => $"«{x.line.ProductName}» (đang {x.line.CountedQty:0.####})")
            .ToList();
        if (stale.Count > 0)
            return Conflict(AppResponse<StockCountDto>.Fail(
                $"Máy khác vừa đếm {string.Join(", ", stale.Take(3))}{(stale.Count > 3 ? "…" : "")} — đã tải lại số mới, kiểm tra rồi lưu lại"));

        var applied = 0;
        var now = DateTime.UtcNow;
        foreach (var upd in updates)
        {
            if (!lineMap.TryGetValue(upd.LineId, out var line)) continue;

            var systemQty = !line.CountedQty.HasValue && liveQty.TryGetValue(line.Id, out var live)
                ? live
                : line.SystemQty;

            var counted = upd.CountedQty ?? (upd.IsChecked == true ? systemQty : line.CountedQty);
            var isChecked = upd.IsChecked ?? (counted.HasValue ? true : line.IsChecked);
            if (isChecked && !counted.HasValue)
                counted = systemQty;

            line.CountedQty = counted;
            line.IsChecked = isChecked;
            line.SystemQty = systemQty;
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
            applied++;
        }

        if (updates.Count > 0 && applied == 0)
            return BadRequest(AppResponse<StockCountDto>.Fail("Không khớp dòng hàng cần cập nhật"));

        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();
        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(count, count.Lines.ToList())));
    }

    /// <summary>
    /// Nhận một lô mã từ máy kiểm kho (barcode / QR / thẻ RFID) và cộng thẳng vào số đếm.
    /// Mỗi lần xuất hiện của mã = 1 đơn vị quét: mã hàng / SKU biến thể +1, mã vạch đơn vị (thùng)
    /// + hệ số quy đổi, thẻ RFID gắn với seri +1, thẻ SGTIN-96 → GTIN → mã vạch hàng.
    /// Hàng chưa có trong phiếu được thêm dòng. Dòng «chưa kiểm» bắt đầu đếm từ 0.
    /// <c>BatchId</c>: máy gửi lại cùng lô (mất mạng giữa chừng) → bỏ qua, không cộng đôi.
    /// </summary>
    [HttpPost("{id:guid}/scan")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ScanCountResultDto>>> ScanCodes(
        Guid id, [FromBody] ScanCountCodesDto dto)
    {
        // Lô quá lớn: từ chối cả lô (máy giữ lại, gửi lô nhỏ hơn) thay vì bỏ im lặng phần sau mã thứ 5.000.
        if (dto.Codes is { Count: > 5000 })
            return BadRequest(AppResponse<ScanCountResultDto>.Fail("Mỗi lần gửi tối đa 5.000 mã quét — chia nhỏ rồi gửi tiếp"));
        var storeId = RequiredStoreId;
        var ages = dto.CodeSecondsAgo?.Count == dto.Codes?.Count ? dto.CodeSecondsAgo : null;
        var scans = (dto.Codes ?? [])
            .Select((c, i) => (Code: (c ?? "").Trim(), Ago: ages?[i]))
            .Where(c => c.Code.Length is > 0 and <= 128)
            .Take(5000)
            .ToList();
        var codes = scans.Select(c => c.Code).ToList();
        if (codes.Count == 0)
            return BadRequest(AppResponse<ScanCountResultDto>.Fail("Chưa có mã quét"));
        // Lần quét ĐẦU của mỗi mã = lúc đếm của dòng hàng đó.
        var firstScan = scans.Where(c => CountedAtUtc(c.Ago) != null)
            .GroupBy(c => c.Code).ToDictionary(g => g.Key, g => CountedAtUtc(g.Max(x => x.Ago))!.Value);
        var batchId = string.IsNullOrWhiteSpace(dto.BatchId) ? null : dto.BatchId.Trim();
        if (batchId is { Length: > 64 }) batchId = batchId[..64];

        await using var tx = await BeginCountLockAsync(id);
        var count = await dbContext.PosStockCounts
            .AsTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<ScanCountResultDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (count.Status != PosStockCountStatus.InProgress)
            return BadRequest(AppResponse<ScanCountResultDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));

        if (batchId != null && SplitBatchIds(count.ScanBatchIds).Contains(batchId))
        {
            await tx.CommitAsync();
            return Ok(AppResponse<ScanCountResultDto>.Success(new ScanCountResultDto(
                await MapCountAsync(count, count.Lines.ToList()), codes.Count, 0, [],
                new Dictionary<string, int>(), new Dictionary<string, int>(), AlreadyApplied: true)));
        }

        var tally = codes.GroupBy(c => c).ToDictionary(g => g.Key, g => g.Count());
        var keysByCode = tally.Keys.ToDictionary(c => c, PosScanCodes.LookupKeys);
        var allKeys = keysByCode.Values.SelectMany(k => k).Distinct().ToList();

        var products = await dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null &&
                        ((p.Barcode != null && allKeys.Contains(p.Barcode)) || allKeys.Contains(p.ProductCode)))
            .Select(p => new { p.Id, p.Barcode, p.ProductCode, p.ProductType, p.IsActive })
            .ToListAsync();
        var variants = await dbContext.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null &&
                        ((v.Barcode != null && allKeys.Contains(v.Barcode)) || allKeys.Contains(v.SkuCode)))
            .Select(v => new { v.Id, v.ProductId, v.Barcode, v.SkuCode })
            .ToListAsync();
        var units = await dbContext.PosProductUnits.AsNoTracking()
            .Where(u => u.StoreId == storeId && u.Deleted == null && u.Barcode != null && allKeys.Contains(u.Barcode))
            .Select(u => new { u.ProductId, u.Barcode, u.ConversionRate })
            .ToListAsync();
        var serials = await dbContext.PosProductSerials.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null &&
                        ((x.TagCode != null && allKeys.Contains(x.TagCode)) || allKeys.Contains(x.SerialNumber)))
            .Select(x => new { x.ProductId, x.VariantId, x.TagCode, x.SerialNumber })
            .ToListAsync();

        // Thứ tự ưu tiên: biến thể (SKU riêng) → mã đơn vị (có hệ số) → hàng → seri / thẻ RFID.
        (Guid Pid, Guid? Vid, decimal Rate)? Resolve(string key)
        {
            var v = variants.FirstOrDefault(x => x.Barcode == key || x.SkuCode == key);
            if (v != null) return (v.ProductId, v.Id, 1m);
            var u = units.FirstOrDefault(x => x.Barcode == key);
            if (u != null) return (u.ProductId, null, u.ConversionRate <= 0 ? 1m : u.ConversionRate);
            var p = products.FirstOrDefault(x => x.Barcode == key || x.ProductCode == key);
            if (p != null) return (p.Id, null, 1m);
            var sr = serials.FirstOrDefault(x => x.TagCode == key || x.SerialNumber == key);
            if (sr != null) return (sr.ProductId, sr.VariantId, 1m);
            return null;
        }

        var trackByProduct = products.ToDictionary(p => p.Id, p => PosProductTypeRules.TracksInventory(p.ProductType));
        var extraIds = variants.Select(v => v.ProductId).Concat(units.Select(u => u.ProductId))
            .Concat(serials.Select(x => x.ProductId)).Where(pid => !trackByProduct.ContainsKey(pid)).Distinct().ToList();
        if (extraIds.Count > 0)
        {
            var extra = await dbContext.PosProducts.AsNoTracking()
                .Where(p => extraIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .Select(p => new { p.Id, p.ProductType })
                .ToListAsync();
            foreach (var p in extra) trackByProduct[p.Id] = PosProductTypeRules.TracksInventory(p.ProductType);
        }

        var unknown = new Dictionary<string, int>();
        var notTracked = new Dictionary<string, int>();
        var add = new Dictionary<(Guid Pid, Guid? Vid), decimal>();
        var scannedAt = new Dictionary<(Guid Pid, Guid? Vid), DateTime>();
        var matchedCodes = 0;
        foreach (var (code, times) in tally)
        {
            (Guid Pid, Guid? Vid, decimal Rate)? hit = null;
            foreach (var key in keysByCode[code])
            {
                hit = Resolve(key);
                if (hit != null) break;
            }
            if (hit == null || !trackByProduct.ContainsKey(hit.Value.Pid))
            {
                unknown[code] = times;
                continue;
            }
            if (!trackByProduct[hit.Value.Pid])
            {
                notTracked[code] = times;
                continue;
            }
            matchedCodes += times;
            var k = (hit.Value.Pid, hit.Value.Vid);
            add[k] = add.GetValueOrDefault(k) + hit.Value.Rate * times;
            if (firstScan.TryGetValue(code, out var at) && (!scannedAt.TryGetValue(k, out var prev) || at < prev)) scannedAt[k] = at;
        }

        // ĐVT quy đổi khai bằng biến thể (SKU «Thùng») dùng chung tồn hàng gốc → cộng vào dòng hàng gốc theo
        // đơn vị cơ bản, như mã vạch đơn vị (trước đây tạo dòng «Thùng» riêng → cân bằng trừ hai lần).
        var info = await LoadVariantInfoAsync(storeId,
            add.Keys.Where(k => k.Vid.HasValue).Select(k => k.Vid!.Value)
                .Concat(count.Lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value)));
        var addNorm = new Dictionary<(Guid Pid, Guid? Vid), decimal>();
        foreach (var (k, qty) in add)
        {
            var nk = k.Vid.HasValue && info.TryGetValue(k.Vid.Value, out var vi) && vi.UnitOnly ? (k.Pid, (Guid?)null) : k;
            var q = nk.Item2 == null && k.Vid.HasValue ? qty * info[k.Vid!.Value].Rate : qty;
            addNorm[nk] = addNorm.GetValueOrDefault(nk) + q;
            if (nk != k && scannedAt.TryGetValue(k, out var at) && (!scannedAt.TryGetValue(nk, out var prev) || at < prev)) scannedAt[nk] = at;
        }

        PosStockCountLine? Existing((Guid Pid, Guid? Vid) k, IEnumerable<PosStockCountLine> lines) =>
            k.Vid.HasValue
                ? lines.FirstOrDefault(l => l.ProductId == k.Pid && l.VariantId == k.Vid)
                : FindSharedLine(lines, k.Pid, info);

        var missing = addNorm.Keys.Where(k => Existing(k, count.Lines) == null).ToList();
        var built = await BuildLinesAsync(storeId, count.Id, missing);
        var newLines = missing.Select(k => built[k].Line).Where(l => l != null).Select(l => l!).ToList();
        await RebaseSystemQtyToBranchAsync(storeId, count.BranchId, newLines);

        var targets = new List<(PosStockCountLine Line, decimal Qty)>();
        var lineScannedAt = new Dictionary<Guid, DateTime>();
        foreach (var (k, qty) in addNorm)
        {
            var line = Existing(k, count.Lines.Concat(newLines));
            if (line == null) continue;
            if (scannedAt.TryGetValue(k, out var at) && (!lineScannedAt.TryGetValue(line.Id, out var prev) || at < prev)) lineScannedAt[line.Id] = at;
            // Dòng gốc theo đơn vị cơ bản; dòng ĐVT quy đổi (phiếu cũ) → đổi về ĐVT của dòng.
            targets.Add((line, k.Vid.HasValue ? qty : qty / LineRate(line, info)));
        }

        // Dòng đã có nhưng chưa đếm → lần đếm đầu: chốt tồn sổ «lúc đếm». Dòng đã đếm giữ nguyên mốc cũ.
        // Dòng vừa sinh từ mã quét đã lấy tồn hiện tại — chỉ tính lại khi biết giờ quét (mã nằm chờ mạng).
        var firstCounted = targets.Select(t => t.Line)
            .Where(l => !l.CountedQty.HasValue && (!newLines.Contains(l) || lineScannedAt.ContainsKey(l.Id))).Distinct().ToList();
        var live = await LoadLiveSystemQtyAsync(storeId, firstCounted, count.BranchId, lineScannedAt);

        var matches = new List<ScanCountMatchDto>();
        var now = DateTime.UtcNow;
        foreach (var (line, qty) in targets)
        {
            if (!line.CountedQty.HasValue && live.TryGetValue(line.Id, out var sys)) line.SystemQty = sys;
            line.CountedQty = (line.CountedQty ?? 0) + qty;
            line.IsChecked = true;
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
            matches.Add(new ScanCountMatchDto(line.Id, line.ProductName, line.UnitName, qty, line.CountedQty.Value));
        }
        if (newLines.Count > 0) dbContext.PosStockCountLines.AddRange(newLines);
        if (batchId != null) count.ScanBatchIds = AppendBatchId(count.ScanBatchIds, batchId);
        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();

        return Ok(AppResponse<ScanCountResultDto>.Success(new ScanCountResultDto(
            await MapCountAsync(count, count.Lines.Concat(newLines).DistinctBy(l => l.Id).ToList()),
            codes.Count, matchedCodes, matches, unknown, notTracked)));
    }

    /// <summary>
    /// Nhập số đếm từ file Excel / dán (đã đối chiếu hàng ở <c>api/pos/doc-lines/resolve</c>) trong MỘT lần gọi.
    /// <c>set</c>: số đếm = tổng số trong file của hàng đó · <c>add</c>: cộng thêm vào số đếm hiện có.
    /// Quy về đơn vị cơ bản theo ĐVT / hệ số; ĐVT quy đổi (thùng) đếm vào dòng hàng gốc như khi quét; hàng chưa có trong
    /// phiếu được thêm dòng (hàng không quản lý tồn bị bỏ qua); tồn sổ «lúc đếm» chỉ chốt ở lần đếm đầu của dòng.
    /// </summary>
    [HttpPost("{id:guid}/import-lines")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ImportCountResultDto>>> ImportLines(
        Guid id, [FromBody] ImportCountLinesDto dto)
    {
        var storeId = RequiredStoreId;
        var mode = (dto?.Mode ?? "set").Trim().ToLowerInvariant();
        if (mode is not ("set" or "add"))
            return BadRequest(AppResponse<ImportCountResultDto>.Fail("Cách nhập không hợp lệ (set / add)"));
        var inputs = (dto?.Lines ?? []).Where(l => l != null && l.ProductId != Guid.Empty).ToList();
        if (inputs.Count == 0)
            return BadRequest(AppResponse<ImportCountResultDto>.Fail("Không có dòng hàng để nhập"));
        // Trước đây bỏ im lặng các dòng sau dòng 5.000 → hàng đã đếm vẫn hiện «chưa kiểm».
        if (inputs.Count > MaxImportCountLines)
            return BadRequest(AppResponse<ImportCountResultDto>.Fail(
                $"Tệp có {inputs.Count} dòng, mỗi lần nhập tối đa {MaxImportCountLines} dòng — chia thành nhiều tệp"));

        await using var tx = await BeginCountLockAsync(id);
        var count = await dbContext.PosStockCounts
            .AsTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<ImportCountResultDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (count.Status != PosStockCountStatus.InProgress)
            return BadRequest(AppResponse<ImportCountResultDto>.Fail("Phiếu đã hoàn thành hoặc hủy"));

        var unitIds = inputs.Where(i => i.UnitId.HasValue).Select(i => i.UnitId!.Value).Distinct().ToList();
        var units = new Dictionary<Guid, (Guid ProductId, decimal Rate)>();
        if (unitIds.Count > 0)
        {
            var rows = await dbContext.PosProductUnits.AsNoTracking()
                .Where(u => unitIds.Contains(u.Id) && u.StoreId == storeId && u.Deleted == null)
                .Select(u => new { u.Id, u.ProductId, u.ConversionRate })
                .ToListAsync();
            foreach (var u in rows) units[u.Id] = (u.ProductId, u.ConversionRate);
        }
        var info = await LoadVariantInfoAsync(storeId,
            inputs.Where(i => i.VariantId.HasValue).Select(i => i.VariantId!.Value)
                .Concat(count.Lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value)));

        // Gom theo (hàng, biến thể) theo đơn vị cơ bản: «10 lon» + «2 thùng» cùng hàng = 58 lon trên dòng gốc.
        var errors = new List<string>();
        var qtyByKey = new Dictionary<(Guid Pid, Guid? Vid), decimal>();
        for (var i = 0; i < inputs.Count; i++)
        {
            var inp = inputs[i];
            if (inp.Qty < 0)
            {
                errors.Add($"Dòng {i + 1}: số lượng không được âm");
                continue;
            }
            var rate = 1m;
            Guid? vid = inp.VariantId;
            if (vid.HasValue && info.TryGetValue(vid.Value, out var vi) && vi.UnitOnly && vi.ProductId == inp.ProductId)
            {
                rate = vi.Rate > 0 ? vi.Rate : 1m;
                vid = null;
            }
            else if (inp.UnitId.HasValue)
            {
                if (!units.TryGetValue(inp.UnitId.Value, out var u) || u.ProductId != inp.ProductId)
                {
                    errors.Add($"Dòng {i + 1}: đơn vị tính không thuộc hàng này");
                    continue;
                }
                rate = u.Rate > 0 ? u.Rate : 1m;
            }
            else if (inp.ConversionRate is > 0)
                rate = inp.ConversionRate.Value;
            var key = (inp.ProductId, vid);
            qtyByKey[key] = qtyByKey.GetValueOrDefault(key) + inp.Qty * rate;
        }

        // Tra theo hàng (trước đây dò cả phiếu cho mỗi dòng nhập: 10.000 dòng là 100 triệu lần so).
        PosStockCountLine? Existing((Guid Pid, Guid? Vid) k, ILookup<Guid, PosStockCountLine> byProduct) =>
            k.Vid.HasValue
                ? byProduct[k.Pid].FirstOrDefault(l => l.VariantId == k.Vid)
                : FindSharedLine(byProduct[k.Pid], k.Pid, info);

        var current = count.Lines.ToLookup(l => l.ProductId);
        var missing = qtyByKey.Keys.Where(k => Existing(k, current) == null).ToList();
        var built = await BuildLinesAsync(storeId, count.Id, missing);
        var newLines = new List<PosStockCountLine>();
        foreach (var k in missing)
        {
            var (line, err) = built[k];
            if (line != null) newLines.Add(line);
            else if (err != null && !errors.Contains(err)) errors.Add(err);
        }
        await RebaseSystemQtyToBranchAsync(storeId, count.BranchId, newLines);

        var targets = new List<(PosStockCountLine Line, decimal Qty)>();
        var added = newLines.ToHashSet();
        var all = count.Lines.Concat(newLines).ToLookup(l => l.ProductId);
        foreach (var (k, qty) in qtyByKey)
        {
            var line = Existing(k, all);
            if (line == null) continue;
            // Dòng ĐVT quy đổi (phiếu cũ) → đổi số về ĐVT của dòng.
            targets.Add((line, k.Vid.HasValue ? qty : qty / LineRate(line, info)));
        }
        if (targets.Count == 0)
            return BadRequest(AppResponse<ImportCountResultDto>.Fail(
                errors.FirstOrDefault() ?? "Không có dòng hàng hợp lệ để nhập"));

        var firstCounted = targets.Select(t => t.Line)
            .Where(l => !l.CountedQty.HasValue && !added.Contains(l)).Distinct().ToList();
        var live = await LoadLiveSystemQtyAsync(storeId, firstCounted, count.BranchId);

        var now = DateTime.UtcNow;
        var updated = 0;
        foreach (var (line, qty) in targets)
        {
            if (!line.CountedQty.HasValue && live.TryGetValue(line.Id, out var sys)) line.SystemQty = sys;
            line.CountedQty = mode == "add" ? (line.CountedQty ?? 0) + qty : qty;
            line.IsChecked = true;
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
            if (!added.Contains(line)) updated++;
        }
        if (newLines.Count > 0) dbContext.PosStockCountLines.AddRange(newLines);
        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();

        return Ok(AppResponse<ImportCountResultDto>.Success(new ImportCountResultDto(
            await MapCountAsync(count, count.Lines.Concat(newLines).DistinctBy(l => l.Id).ToList()),
            updated, newLines.Count, errors)));
    }

    /// <summary>Tồn hiện tại (theo ĐVT dòng kiểm) của các dòng kiểm kê.</summary>
    async Task<Dictionary<Guid, decimal>> LoadLiveSystemQtyAsync(
        Guid storeId, List<PosStockCountLine> lines, Guid? countBranchId = null,
        IReadOnlyDictionary<Guid, DateTime>? countedAt = null)
    {
        var result = new Dictionary<Guid, decimal>();
        if (lines.Count == 0) return result;
        // Cửa hàng có chi nhánh → «tồn sổ» là tồn của chi nhánh phiếu kiểm, không phải tổng cửa hàng.
        var branchQty = await BranchQtyForLinesAsync(storeId, countBranchId, lines);
        var pids = lines.Select(l => l.ProductId).Distinct().ToList();
        var vids = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        var products = await dbContext.PosProducts.AsNoTracking()
            .Where(p => pids.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        var variants = vids.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => vids.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);
        var moves = await LoadMovesSinceAsync(storeId, lines, countBranchId, branchQty != null, countedAt);
        foreach (var l in lines)
        {
            if (!products.TryGetValue(l.ProductId, out var p)) continue;
            var pQty = branchQty != null ? branchQty.GetValueOrDefault((p.Id, (Guid?)null)) : p.OnHandQty;
            // Tồn lúc đếm = tồn bây giờ − biến động phát sinh sau lúc đếm (thẻ kho ghi theo đơn vị cơ bản).
            var after = moves.Count > 0 && countedAt != null && countedAt.TryGetValue(l.Id, out var at)
                ? moves.Where(m => m.ProductId == l.ProductId && m.At > at).ToList()
                : [];
            pQty -= after.Sum(m => m.Qty);
            if (l.VariantId.HasValue && variants.TryGetValue(l.VariantId.Value, out var v))
            {
                var vQty = branchQty != null ? branchQty.GetValueOrDefault((p.Id, (Guid?)v.Id)) : v.OnHandQty;
                vQty -= after.Where(m => m.VariantId == v.Id).Sum(m => m.Qty);
                result[l.Id] = PosVariantStockHelper.ResolveVariantDisplayQty(pQty, v.AttributeJson, vQty);
            }
            else
                result[l.Id] = pQty;
        }
        return result;
    }

    /// <summary>Đổi «cách đây n giây» của app thành giờ máy chủ (không dựa vào đồng hồ máy POS). Dưới 1 giây hoặc vô lý
    /// (âm, quá 30 ngày) → null: lấy tồn hiện tại như app cũ.</summary>
    internal static DateTime? CountedAtUtc(double? secondsAgo) =>
        secondsAgo is >= 1 and <= 30 * 86400 ? DateTime.UtcNow.AddSeconds(-secondsAgo.Value) : null;

    private readonly record struct StockMove(Guid ProductId, Guid? VariantId, decimal Qty, DateTime At);

    async Task<List<StockMove>> LoadMovesSinceAsync(Guid storeId, List<PosStockCountLine> lines, Guid? countBranchId,
        bool byBranch, IReadOnlyDictionary<Guid, DateTime>? countedAt)
    {
        var timed = countedAt == null ? [] : lines.Where(l => countedAt.ContainsKey(l.Id)).ToList();
        if (timed.Count == 0) return [];
        var from = timed.Min(l => countedAt![l.Id]);
        var pids = timed.Select(l => l.ProductId).Distinct().ToList();
        var q = dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.Deleted == null && t.CreatedAt > from && t.QtyChange != 0 && pids.Contains(t.ProductId));
        if (byBranch)
        {
            var ctx = HttpContext.BranchContext()!;
            var branch = countBranchId ?? ctx.CurrentBranchId ?? ctx.HeadquarterBranchId;
            var isHq = branch == ctx.HeadquarterBranchId;
            q = q.Where(t => t.BranchId == branch || (isHq && t.BranchId == null));
        }
        return (await q.Select(t => new { t.ProductId, t.VariantId, t.QtyChange, t.CreatedAt }).ToListAsync())
            .Select(t => new StockMove(t.ProductId, t.VariantId, t.QtyChange, t.CreatedAt)).ToList();
    }

    /// <summary>Tồn theo chi nhánh (null khi cửa hàng chưa dùng chi nhánh → dùng tổng như cũ).</summary>
    async Task<Dictionary<(Guid, Guid?), decimal>?> BranchQtyForLinesAsync(
        Guid storeId, Guid? countBranchId, List<PosStockCountLine> lines)
    {
        var ctx = HttpContext.BranchContext();
        if (ctx == null || !ctx.StoreUsesBranches) return null;
        var branch = countBranchId ?? ctx.CurrentBranchId ?? ctx.HeadquarterBranchId;
        if (branch == null) return null;
        var pids = lines.Select(l => l.ProductId).Distinct().ToList();
        return await BranchStockService.GetBranchQtyAsync(dbContext, storeId, branch.Value, ctx.HeadquarterBranchId, pids);
    }

    /// <summary>Dòng kiểm mới: tồn sổ = tồn của chi nhánh phiếu kiểm (thay cho tổng cửa hàng).</summary>
    async Task RebaseSystemQtyToBranchAsync(Guid storeId, Guid? countBranchId, List<PosStockCountLine> lines)
    {
        if (lines.Count == 0) return;
        var ctx = HttpContext.BranchContext();
        if (ctx == null || !ctx.StoreUsesBranches) return;
        var live = await LoadLiveSystemQtyAsync(storeId, lines, countBranchId);
        foreach (var l in lines)
            if (live.TryGetValue(l.Id, out var q)) l.SystemQty = q;
    }

    /// <summary>Lỗi tạm thời khi cân bằng (lô vừa bị bán bớt…) — làm lại từ đầu với dữ liệu mới.</summary>
    private sealed class CountBalanceRetryException(string message) : Exception(message);

    [HttpPost("{id:guid}/complete")]
    [StoreWriteQueue]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> CompleteCount(
        Guid id,
        [FromBody(EmptyBodyBehavior = Microsoft.AspNetCore.Mvc.ModelBinding.EmptyBodyBehavior.Allow)]
        CompleteCountDto? dto = null)
    {
        var storeId = RequiredStoreId;
        var uncounted = (dto?.Uncounted ?? "block").Trim().ToLowerInvariant();
        if (uncounted is not ("block" or "zero" or "keep" or "remove"))
            return BadRequest(AppResponse<StockCountDto>.Fail("Cách xử lý dòng chưa đếm không hợp lệ (block / zero / keep / remove)"));
        // Cân bằng đụng tồn (xmin) của nhiều hàng cùng lúc: máy khác bán đúng lúc đó → xung đột. Làm lại (đọc tồn mới)
        // vài lần trong giới hạn thời gian thay vì trả lỗi 500; vẫn không được thì báo dễ hiểu để bấm lại.
        var started = DateTime.UtcNow;
        for (var attempt = 1; ; attempt++)
        {
            dbContext.ChangeTracker.Clear();
            var canRetry = attempt < 4 && DateTime.UtcNow - started < TimeSpan.FromSeconds(20);
            try
            {
                var fail = await BalanceCountAsync(storeId, id, uncounted);
                if (fail != null) return fail;
                break;
            }
            catch (Exception ex) when (IsRetriableBalanceError(ex) && canRetry)
            {
                await Task.Delay(150 * attempt);
            }
            catch (Exception ex) when (IsRetriableBalanceError(ex))
            {
                dbContext.ChangeTracker.Clear();
                return Conflict(AppResponse<StockCountDto>.Fail(
                    "Tồn kho đang thay đổi liên tục (đang có bán / nhập hàng cùng lúc) — chờ ít giây rồi bấm «Cân bằng kho» lần nữa."));
            }
        }

        dbContext.ChangeTracker.Clear();
        var fresh = await dbContext.PosStockCounts.AsNoTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (fresh == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));

        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(fresh, fresh.Lines.ToList())));
    }

    private static bool IsRetriableBalanceError(Exception ex) =>
        ex is DbUpdateConcurrencyException or CountBalanceRetryException ||
        ex is Npgsql.PostgresException { SqlState: "40001" or "40P01" } ||
        ex.InnerException is Npgsql.PostgresException { SqlState: "40001" or "40P01" };

    /// <summary>Một lượt cân bằng trong transaction riêng. Trả kết quả lỗi nghiệp vụ, null khi thành công.</summary>
    private async Task<ActionResult<AppResponse<StockCountDto>>?> BalanceCountAsync(
        Guid storeId, Guid id, string uncountedMode = "block")
    {
        await using var tx = await BeginCountLockAsync(id);
        var count = await dbContext.PosStockCounts
            .AsTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (count.Status != PosStockCountStatus.InProgress)
            return BadRequest(AppResponse<StockCountDto>.Fail("Phiếu không ở trạng thái tạm"));
        if (count.Lines.Count == 0)
            return BadRequest(AppResponse<StockCountDto>.Fail("Phiếu trống"));

        var productIds = count.Lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await dbContext.PosProducts
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        var variantIds = count.Lines.Where(l => l.VariantId.HasValue)
            .Select(l => l.VariantId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await dbContext.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);
        var info = variants.Values.ToDictionary(v => v.Id, ToVariantInfo);

        // Gộp dòng trùng (2 máy cùng thêm) và dòng ĐVT quy đổi chung tồn hàng gốc (10 lon + 2 thùng) thành MỘT dòng
        // trước khi tính chênh lệch — trước đây mỗi dòng so với cả tồn kho nên chênh lệch bị cộng dồn.
        var lines = MergeDuplicateLines(count, info);

        foreach (var line in lines.Where(l => l.IsChecked && !l.CountedQty.HasValue))
            line.CountedQty = line.SystemQty;

        // Phiếu tạm lưu trước khi có kiểm tra: số âm sẽ đẩy tồn kho xuống âm khi cân bằng.
        var negative = lines.FirstOrDefault(l => l.CountedQty < 0);
        if (negative != null)
            return BadRequest(AppResponse<StockCountDto>.Fail(
                $"«{negative.ProductName}»: số lượng thực tế không được âm"));

        // Dòng chưa đếm (sau khi gộp dòng gốc + dòng ĐVT quy đổi): chặn (mặc định) / coi là 0 / coi như khớp / bỏ khỏi phiếu.
        var uncountedLines = lines.Where(l => !l.CountedQty.HasValue).ToList();
        if (uncountedLines.Count > 0)
        {
            switch (uncountedMode)
            {
                case "zero":
                case "keep":
                {
                    // Chưa đếm lần nào → chưa có mốc «lúc đếm»: chốt bằng tồn hiện tại lúc cân bằng.
                    var live = await LoadLiveSystemQtyAsync(storeId, uncountedLines, count.BranchId);
                    foreach (var l in uncountedLines)
                    {
                        if (live.TryGetValue(l.Id, out var sys)) l.SystemQty = sys;
                        l.CountedQty = uncountedMode == "zero" ? 0 : l.SystemQty;
                        l.IsChecked = true;
                        l.UpdatedAt = DateTime.UtcNow;
                        l.UpdatedBy = CurrentUserEmail;
                    }
                    break;
                }
                case "remove":
                {
                    foreach (var l in uncountedLines)
                        dbContext.PosStockCountLines.Remove(l);
                    lines = lines.Except(uncountedLines).ToList();
                    if (lines.Count == 0)
                        return BadRequest(AppResponse<StockCountDto>.Fail(
                            "Phiếu chưa có dòng nào được đếm — không thể cân bằng"));
                    break;
                }
                default:
                    return BadRequest(AppResponse<StockCountDto>.Fail(
                        $"Còn {uncountedLines.Count} dòng chưa nhập số lượng đếm — không thể cân bằng"));
            }
        }

        // Hàng quản lý theo seri: lệch tồn phải xử lý bằng «Kiểm kho theo mã» để sổ seri khớp tồn (một truy vấn cho cả phiếu).
        var serialCandidates = lines
            .Where(l => l.CountedQty!.Value != l.SystemQty &&
                        products.TryGetValue(l.ProductId, out var sp) && sp.RequiresSerial)
            .Select(l => l.ProductId).Distinct().ToList();
        if (serialCandidates.Count > 0)
        {
            var trackedSerial = await dbContext.PosProductSerials.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null && serialCandidates.Contains(x.ProductId))
                .Select(x => x.ProductId).Distinct().FirstOrDefaultAsync();
            if (trackedSerial != Guid.Empty)
                return BadRequest(AppResponse<StockCountDto>.Fail(
                    $"«{products[trackedSerial].Name}» quản lý theo seri — dùng «Kiểm kho theo mã» (quét seri / RFID) để cân bằng, không nhập số đếm tay"));
        }

        var completedAt = DateTime.UtcNow;
        var (claimed, claimErr) = await PosDocStatusPersistHelper.SetStockCountStatusAsync(
            dbContext, id, storeId,
            PosStockCountStatus.InProgress, PosStockCountStatus.Completed,
            CurrentUserEmail, completedAt, CurrentUserEmail, allowAlready: false);
        if (!claimed)
            return Conflict(AppResponse<StockCountDto>.Fail(claimErr ?? "Phiếu đã được xử lý"));

        count.Status = PosStockCountStatus.Completed;
        count.CompletedAt = completedAt;
        count.BalancedBy = CurrentUserEmail;

        // Hàng / biến thể đang có lô còn tồn (một truy vấn) — hàng không HSD và không lô thì phần thiếu ghi
        // «không lô» ngay, khỏi gọi FEFO 3–4 truy vấn cho từng dòng.
        var lotKeys = (await dbContext.PosStockLots.AsNoTracking()
                .Where(l => l.StoreId == storeId && productIds.Contains(l.ProductId) && l.Deleted == null &&
                            l.IsActive && l.Status == PosStockLotStatus.Active && l.QtyOnHand > 0)
                .Select(l => new { l.ProductId, l.VariantId })
                .Distinct()
                .ToListAsync())
            .Select(x => (x.ProductId, x.VariantId)).ToHashSet();

        var touchedProducts = new HashSet<Guid>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue)
                variants.TryGetValue(line.VariantId.Value, out variant);

            // Chênh lệch = số đếm − tồn sổ LÚC ĐẾM (chốt khi nhập số); áp lên tồn hiện tại để
            // hàng bán / nhập xảy ra giữa lúc đếm và lúc cân bằng vẫn được giữ nguyên.
            var liveSystem = variant != null
                ? PosVariantStockHelper.ResolveVariantDisplayQty(
                    p.OnHandQty, variant.AttributeJson, variant.OnHandQty)
                : p.OnHandQty;
            var counted = line.CountedQty!.Value;
            var diff = counted - line.SystemQty;
            if (diff == 0)
            {
                line.IsChecked = true;
                continue;
            }

            decimal qtyAfter;
            decimal txChangeBase;
            if (variant != null)
            {
                if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    txChangeBase = PosVariantStockHelper.StockDeltaInBase(variant, Math.Abs(diff));
                    if (diff < 0) txChangeBase = -txChangeBase;
                    p.OnHandQty += txChangeBase;
                    qtyAfter = p.OnHandQty;
                    p.UpdatedAt = DateTime.UtcNow;
                    p.UpdatedBy = CurrentUserEmail;
                }
                else
                {
                    variant.OnHandQty += diff;
                    qtyAfter = variant.OnHandQty;
                    txChangeBase = diff;
                    variant.UpdatedAt = DateTime.UtcNow;
                    variant.UpdatedBy = CurrentUserEmail;
                    touchedProducts.Add(p.Id);
                }
            }
            else
            {
                p.OnHandQty += diff;
                qtyAfter = p.OnHandQty;
                txChangeBase = diff;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = CurrentUserEmail;
            }

            var txNote = $"Kiểm kê: lúc đếm {line.SystemQty:N2} → thực tế {counted:N2} (tồn lúc cân {liveSystem:N2} → {liveSystem + diff:N2})";
            // Lô/HSD: thiếu → FEFO; thừa → tạo lô kiểm kê.
            if (txChangeBase < 0)
            {
                var need = Math.Abs(txChangeBase);
                List<LotAllocation> allocations;
                if (!p.TrackExpiry && !lotKeys.Contains((p.Id, variant?.Id)))
                {
                    var noLotCost = variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson) &&
                                    variant.CostPrice > 0
                        ? variant.CostPrice
                        : p.CostPrice;
                    allocations = [new LotAllocation(null, need, noLotCost)];
                }
                else
                {
                    // Kiểm kê là số thực tế — lô ghi thiếu hơn tồn sổ không được chặn cân bằng.
                    // Chi nhánh đã có lô riêng → chỉ trừ lô của chi nhánh phiếu kiểm.
                    var (allocs, lotErr) = await PosStockLotHelper.AllocateFefoAsync(
                        dbContext, storeId, p.Id, variant?.Id, need, p, CurrentUserEmail,
                        allowShortfall: true, branchId: count.BranchId, strictIfBranchHasLots: true);
                    if (lotErr != null)
                        throw new CountBalanceRetryException(lotErr);
                    allocations = allocs!;
                }
                foreach (var alloc in allocations)
                {
                    dbContext.PosStockTransactions.Add(new PosStockTransaction
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        ProductId = p.Id,
                        VariantId = variant?.Id,
                        LotId = alloc.LotId,
                        TransactionType = PosStockTransactionType.Adjust,
                        QtyChange = -alloc.Qty,
                        QtyAfter = qtyAfter,
                        UnitCost = alloc.UnitCost,
                        LineAmount = alloc.Qty * alloc.UnitCost,
                        ReferenceNo = count.CountNo,
                        StockCountId = count.Id,
                        Note = txNote,
                        IsActive = true,
                        CreatedBy = CurrentUserEmail,
                    });
                }
            }
            else
            {
                Guid? lotId = null;
                // Hàng thừa nhập theo giá vốn dòng kiểm kê (hoặc giá vốn hiện tại) — ghi giá trị lên thẻ kho.
                var surplusCost = line.CostPrice > 0 ? line.CostPrice : p.CostPrice;
                // Chỉ tạo lô KK cho hàng theo HSD / đang có lô (như nhánh kiểm thiếu) — trước đây điều kiện luôn đúng nên
                // hàng không quản lý lô cũng sinh lô KK, từ đó bán / xuất bị coi là hàng theo lô (FEFO, giá vốn theo lô).
                if (p.TrackExpiry || lotKeys.Contains((p.Id, variant?.Id)))
                {
                    var lot = PosStockLotHelper.CreateLotFromCountAdjust(
                        storeId, p.Id, variant?.Id, txChangeBase,
                        surplusCost,
                        count.CountNo, CurrentUserEmail, count.BranchId);
                    dbContext.PosStockLots.Add(lot);
                    lotId = lot.Id;
                }
                dbContext.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = p.Id,
                    VariantId = variant?.Id,
                    LotId = lotId,
                    TransactionType = PosStockTransactionType.Adjust,
                    QtyChange = txChangeBase,
                    QtyAfter = qtyAfter,
                    UnitCost = surplusCost,
                    LineAmount = txChangeBase * surplusCost,
                    ReferenceNo = count.CountNo,
                    StockCountId = count.Id,
                    Note = txNote,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                });
            }

            line.IsChecked = true;
        }

        await SyncParentStockFromVariantsAsync(products, touchedProducts);

        await dbContext.SaveChangesAsync();
        await tx.CommitAsync();
        return null;
    }

    /// <summary>
    /// Tồn hàng cha = tổng biến thể (size / màu) — làm một lượt cho mọi hàng vừa đổi thay vì 3 truy vấn mỗi hàng.
    /// Biến thể vừa cộng / trừ đang được theo dõi nên truy vấn trả đúng đối tượng đó (giá trị chưa lưu).
    /// </summary>
    private async Task SyncParentStockFromVariantsAsync(
        IReadOnlyDictionary<Guid, PosProduct> products, HashSet<Guid> touchedProducts)
    {
        if (touchedProducts.Count == 0) return;
        var ids = touchedProducts.ToList();
        var all = await dbContext.PosProductVariants.AsTracking()
            .Where(v => ids.Contains(v.ProductId))
            .ToListAsync();
        foreach (var g in all.GroupBy(v => v.ProductId))
        {
            var active = g.Where(v => v.Deleted == null && v.IsActive).ToList();
            if (active.Count == 0 || active.All(v => PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson)))
                continue;
            if (!products.TryGetValue(g.Key, out var p)) continue;
            p.OnHandQty = active.Sum(v => v.OnHandQty);
            p.BasePrice = active.Min(v => v.BasePrice);
            p.UpdatedAt = DateTime.UtcNow;
        }
    }

    /// <summary>
    /// Gộp các dòng cùng tồn: dòng trùng hệt (hàng, biến thể) và dòng hàng gốc + dòng ĐVT quy đổi (biến thể chỉ là
    /// đơn vị, dùng chung tồn hàng gốc). Số đếm quy về đơn vị cơ bản rồi cộng vào dòng có hệ số nhỏ nhất (thường là dòng
    /// hàng gốc); các dòng còn lại bị xóa. Trả danh sách dòng còn giữ.
    /// </summary>
    private List<PosStockCountLine> MergeDuplicateLines(
        PosStockCount count, IReadOnlyDictionary<Guid, VariantInfo> info)
    {
        var keep = new List<PosStockCountLine>();
        foreach (var g in count.Lines.GroupBy(l => (l.ProductId, IsSharedLine(l, info) ? null : l.VariantId)))
        {
            var list = g
                .OrderBy(l => LineRate(l, info))
                .ThenBy(l => l.VariantId.HasValue ? 1 : 0)
                .ThenBy(l => l.CreatedAt)
                .ThenBy(l => l.Id)
                .ToList();
            var primary = list[0];
            keep.Add(primary);
            if (list.Count == 1) continue;

            var primaryRate = LineRate(primary, info);
            var countedLines = list.Where(l => l.CountedQty.HasValue).ToList();
            if (countedLines.Count > 0)
            {
                // Mốc tồn «lúc đếm»: của chính dòng giữ lại nếu nó đã đếm, không thì của dòng đã đếm đầu tiên.
                if (!primary.CountedQty.HasValue)
                {
                    var src = countedLines[0];
                    primary.SystemQty = src.SystemQty * LineRate(src, info) / primaryRate;
                }
                var totalBase = countedLines.Sum(l => l.CountedQty!.Value * LineRate(l, info));
                primary.CountedQty = totalBase / primaryRate;
                primary.IsChecked = true;
            }
            else if (list.Any(l => l.IsChecked))
            {
                primary.IsChecked = true;
            }
            primary.UpdatedAt = DateTime.UtcNow;
            primary.UpdatedBy = CurrentUserEmail;

            foreach (var dup in list.Skip(1))
                dbContext.PosStockCountLines.Remove(dup);
        }
        return keep;
    }

    [HttpPost("{id:guid}/copy")]
    [StoreWriteQueue]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> CopyCount(Guid id)
    {
        var storeId = RequiredStoreId;
        var src = await dbContext.PosStockCounts.AsNoTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (src == null || PosBranchDocGuard.ReadDenied(HttpContext, src.BranchId))
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));

        var countNo = await NextCountNoAsync(storeId);
        var count = new PosStockCount
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            CountNo = countNo,
            Name = countNo,
            Note = src.Note,
            Status = PosStockCountStatus.InProgress,
            IsBlind = src.IsBlind,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };

        var keys = src.Lines.InEntryOrder().Select(l => (l.ProductId, l.VariantId)).Distinct().ToList();
        var built = await BuildLinesAsync(storeId, count.Id, keys);
        var lines = keys.Select(k => built[k].Line).Where(l => l != null).Select(l => l!).ToList();
        await RebaseSystemQtyToBranchAsync(storeId, count.BranchId, lines);

        dbContext.PosStockCounts.Add(count);
        if (lines.Count > 0)
            dbContext.PosStockCountLines.AddRange(lines);
        await SaveWithFreshCountNoAsync(count, storeId);
        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(count, lines)));
    }

    [HttpPost("{id:guid}/cancel")]
    [StoreWriteQueue]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<StockCountDto>>> CancelCount(Guid id)
    {
        var storeId = RequiredStoreId;
        var count = await dbContext.PosStockCounts
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, count.BranchId) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<StockCountDto>.Fail(branchDenied));
        if (count.Status != PosStockCountStatus.Completed)
            return BadRequest(AppResponse<StockCountDto>.Fail("Chỉ hủy được phiếu đã cân bằng kho — phiếu tạm dùng Xóa"));

        await using var tx = await dbContext.Database.BeginTransactionAsync();
        try
        {
            await PosPurchaseStockHelper.ReverseStockCountAdjustmentsAsync(
                dbContext, storeId, count, CurrentUserEmail);
            await dbContext.SaveChangesAsync();

            // allowAlready:false — hai lệnh hủy cùng lúc: lệnh sau đã đảo tồn trong giao dịch, thấy phiếu «đã hủy» thì phải
            // rollback, không được coi là thành công (trước đây đảo kiểm kê hai lần).
            var (statusOk, statusErr) = await PosDocStatusPersistHelper.SetStockCountStatusAsync(
                dbContext, id, storeId,
                PosStockCountStatus.Completed, PosStockCountStatus.Cancelled, CurrentUserEmail, allowAlready: false);
            if (!statusOk)
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<StockCountDto>.Fail(statusErr!));
            }

            await tx.CommitAsync();
        }
        catch (InvalidOperationException ex)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<StockCountDto>.Fail(ex.Message));
        }
        catch
        {
            await tx.RollbackAsync();
            throw;
        }

        dbContext.ChangeTracker.Clear();
        var fresh = await dbContext.PosStockCounts.AsNoTracking()
            .Include(c => c.Lines)
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (fresh == null)
            return NotFound(AppResponse<StockCountDto>.Fail("Không tìm thấy phiếu kiểm kê"));

        return Ok(AppResponse<StockCountDto>.Success(await MapCountAsync(fresh, fresh.Lines.ToList())));
    }

    [HttpDelete("{id:guid}")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> DeleteCount(Guid id)
    {
        var storeId = RequiredStoreId;
        var count = await dbContext.PosStockCounts
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (count == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu kiểm kê"));
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, count.BranchId) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(branchDenied));
        if (count.Status == PosStockCountStatus.Completed)
            return BadRequest(AppResponse<object>.Fail("Phiếu đã cân bằng — hãy Hủy trước khi xóa"));

        var (deleteOk, deleteErr) = await PosDocStatusPersistHelper.SoftDeleteStockCountAsync(
            dbContext, id, storeId, CurrentUserEmail);
        if (!deleteOk)
            return BadRequest(AppResponse<object>.Fail(deleteErr!));

        dbContext.ChangeTracker.Clear();
        return Ok(AppResponse<object>.Success(new { deleted = true }));
    }

    /// <param name="scope">Lọc thêm (nhóm hàng / danh sách hàng / vị trí); null = mọi hàng quản lý tồn.</param>
    private async Task<List<PosStockCountLine>> BuildAllProductLinesAsync(
        Guid storeId, Guid countId, Func<IQueryable<PosProduct>, IQueryable<PosProduct>>? scope = null)
    {
        var query = dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive &&
                        p.ProductType != PosProductType.Service &&
                        // Combo đóng gói sẵn có quản lý tồn gói vẫn phải kiểm kê được (báo cáo tồn có tính nó).
                        (p.ProductType != PosProductType.Combo || p.ComboTrackStock));
        if (scope != null) query = scope(query);
        var products = await query
            .OrderBy(p => p.Name)
            .ToListAsync();

        var productIds = products.Select(p => p.Id).ToList();
        var variants = await dbContext.PosProductVariants.AsNoTracking()
            .Where(v => productIds.Contains(v.ProductId) && v.StoreId == storeId &&
                        v.Deleted == null && v.IsActive)
            .ToListAsync();
        var variantsByProduct = variants.GroupBy(v => v.ProductId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var lines = new List<PosStockCountLine>();
        foreach (var p in products)
        {
            var pVariants = variantsByProduct.GetValueOrDefault(p.Id) ?? new List<PosProductVariant>();
            var sharedBase = pVariants.Count == 0 ||
                             pVariants.All(v => PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson));

            if (sharedBase)
            {
                // ĐVT quy đổi (biến thể «Thùng») dùng chung tồn hàng gốc → đếm trên DÒNG HÀNG GỐC (đơn vị cơ bản), như quét
                // mã thùng. Trước đây hàng có đúng một ĐVT quy đổi bị tạo dòng «Thùng» (tồn sổ = tồn / hệ số).
                lines.Add(BuildLineEntity(storeId, countId, p, null));
            }
            else
            {
                foreach (var v in pVariants)
                    lines.Add(BuildLineEntity(storeId, countId, p, v));
            }
        }
        return lines;
    }

    /// <summary>
    /// Dựng dòng kiểm cho nhiều (hàng, biến thể) bằng 2 truy vấn. Hàng không quản lý tồn (dịch vụ, combo) bị từ chối
    /// như khi quét mã — trước đây thêm tay vẫn vào phiếu rồi cân bằng ghi tồn cho dịch vụ.
    /// </summary>
    private async Task<Dictionary<(Guid Pid, Guid? Vid), (PosStockCountLine? Line, string? Error)>> BuildLinesAsync(
        Guid storeId, Guid countId, IReadOnlyCollection<(Guid Pid, Guid? Vid)> keys)
    {
        var result = new Dictionary<(Guid Pid, Guid? Vid), (PosStockCountLine? Line, string? Error)>();
        if (keys.Count == 0) return result;
        var pids = keys.Select(k => k.Pid).Distinct().ToList();
        var vids = keys.Where(k => k.Vid.HasValue).Select(k => k.Vid!.Value).Distinct().ToList();
        var products = await dbContext.PosProducts.AsNoTracking()
            .Where(x => pids.Contains(x.Id) && x.StoreId == storeId && x.Deleted == null)
            .ToDictionaryAsync(x => x.Id);
        var variants = vids.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => vids.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);
        // Hàng có biến thể thật (size / màu) phải kiểm theo từng biến thể: dòng «cả hàng» (quét mã vạch hàng cha, thêm tay,
        // nhập file) cân bằng vào tồn cha rồi bị đồng bộ lại = tổng biến thể ở lần sau → chênh lệch biến mất, thẻ kho lệch.
        var noVariantPids = keys.Where(k => !k.Vid.HasValue).Select(k => k.Pid).Distinct().ToList();
        var withRealVariants = noVariantPids.Count == 0
            ? new HashSet<Guid>()
            : (await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => noVariantPids.Contains(v.ProductId) && v.StoreId == storeId && v.Deleted == null && v.IsActive)
                .Select(v => new { v.ProductId, v.AttributeJson })
                .ToListAsync())
                .Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
                .Select(v => v.ProductId).ToHashSet();

        foreach (var k in keys.Distinct())
        {
            if (!products.TryGetValue(k.Pid, out var p))
            {
                result[k] = (null, "Không tìm thấy hàng hóa");
                continue;
            }
            if (!PosProductTypeRules.TracksInventory(p.ProductType)
                && !(p.ProductType == PosProductType.Combo && p.ComboTrackStock))
            {
                result[k] = (null,
                    $"«{p.Name}» là {PosProductTypeRules.DisplayName(p.ProductType).ToLowerInvariant()} — không quản lý tồn kho nên không kiểm kê được");
                continue;
            }
            if (!k.Vid.HasValue && withRealVariants.Contains(k.Pid))
            {
                result[k] = (null, $"«{p.Name}» có biến thể (size / màu…) — quét / chọn đúng biến thể để kiểm");
                continue;
            }
            PosProductVariant? variant = null;
            if (k.Vid.HasValue)
            {
                if (!variants.TryGetValue(k.Vid.Value, out variant) || variant.ProductId != k.Pid)
                {
                    result[k] = (null, "Hàng cùng loại không hợp lệ");
                    continue;
                }
            }
            result[k] = (BuildLineEntity(storeId, countId, p, variant), null);
        }
        return result;
    }

    private PosStockCountLine BuildLineEntity(
        Guid storeId, Guid countId, PosProduct p, PosProductVariant? variant)
    {
        var systemQty = variant != null
            ? PosVariantStockHelper.ResolveVariantDisplayQty(
                p.OnHandQty, variant.AttributeJson, variant.OnHandQty)
            : p.OnHandQty;
        var cost = variant?.CostPrice ?? p.CostPrice;
        var unitName = PosPurchaseStockHelper.ParseUnitName(variant?.AttributeJson) ?? p.BaseUnitName;
        return new PosStockCountLine
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            CountId = countId,
            ProductId = p.Id,
            VariantId = variant?.Id,
            ProductName = variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson)
                ? $"{p.Name} — {variant.Name}"
                : p.Name,
            ProductCode = variant?.SkuCode ?? p.ProductCode,
            UnitName = unitName,
            CostPrice = cost,
            SystemQty = systemQty,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };
    }

    private static StockCountLineDto MapLine(PosStockCountLine l, bool hideSystem)
    {
        var diff = l.CountedQty.HasValue ? l.CountedQty.Value - l.SystemQty : 0;
        return new StockCountLineDto(
            l.Id, l.ProductId, l.VariantId, l.ProductCode ?? "", l.ProductName, l.UnitName,
            hideSystem ? null : l.SystemQty, l.CountedQty, l.IsChecked,
            hideSystem ? null : diff, hideSystem ? null : diff * l.CostPrice, l.CostPrice);
    }

    private bool? _canSeeBlindSystem;

    /// <summary>
    /// Phiếu kiểm mù: chỉ chủ cửa hàng / quản lý (vai trò quản lý) CÓ quyền «Sửa» phiếu kiểm kê mới thấy tồn sổ, chênh lệch,
    /// giá trị lệch. Nhân viên / thu ngân (kể cả được cấp quyền sửa phiếu kiểm) chỉ thấy số mình đếm.
    /// </summary>
    private async Task<bool> CanSeeBlindSystemAsync()
    {
        if (_canSeeBlindSystem.HasValue) return _canSeeBlindSystem.Value;
        var ok = IsAdmin || (IsManager && await HasModuleActionAsync("PosStockCounts", ModulePermissionAction.Edit));
        _canSeeBlindSystem = ok;
        return ok;
    }

    private async Task<bool> HideSystemAsync(PosStockCount count) =>
        count.IsBlind && !await CanSeeBlindSystemAsync();

    private async Task<StockCountDto> MapCountAsync(PosStockCount count, List<PosStockCountLine> lines) =>
        MapCount(count, lines, await HideSystemAsync(count));

    private static (decimal totalActualQty, decimal totalActualValue, decimal totalDiffQty,
        decimal totalDiffValue, decimal qtyIncrease, decimal qtyDecrease)
        CalcTotals(IEnumerable<PosStockCountLine> lines)
    {
        decimal totalActualQty = 0, totalActualValue = 0, totalDiffQty = 0, totalDiffValue = 0;
        decimal qtyIncrease = 0, qtyDecrease = 0;
        foreach (var l in lines)
        {
            if (!l.CountedQty.HasValue) continue;
            totalActualQty += l.CountedQty.Value;
            totalActualValue += l.CountedQty.Value * l.CostPrice;
            var diff = l.CountedQty.Value - l.SystemQty;
            totalDiffQty += diff;
            totalDiffValue += diff * l.CostPrice;
            if (diff > 0) qtyIncrease += diff;
            else if (diff < 0) qtyDecrease += Math.Abs(diff);
        }
        return (totalActualQty, totalActualValue, totalDiffQty, totalDiffValue, qtyIncrease, qtyDecrease);
    }

    private static StockCountDto MapCount(PosStockCount count, List<PosStockCountLine> lines, bool hideSystem = false)
    {
        var t = CalcTotals(lines);
        return new StockCountDto(
            count.Id, count.CountNo, count.Name, count.Note, count.Status.ToString(),
            count.CompletedAt, count.CreatedAt, count.CreatedBy, count.BalancedBy,
            t.totalActualQty, t.totalActualValue,
            hideSystem ? null : t.totalDiffQty, hideSystem ? null : t.totalDiffValue,
            hideSystem ? null : t.qtyIncrease, hideSystem ? null : t.qtyDecrease,
            lines.InEntryOrder().Select(l => MapLine(l, hideSystem)).ToList(),
            count.IsBlind, hideSystem, count.BranchId);
    }

    private static StockCountSummaryDto MapSummary(PosStockCount count, bool hideSystem = false)
    {
        var lines = count.Lines.ToList();
        var t = CalcTotals(lines);
        return new StockCountSummaryDto(
            count.Id, count.CountNo, count.Name, count.Note, count.Status.ToString(),
            count.CompletedAt, count.CreatedAt, count.CreatedBy, count.BalancedBy,
            lines.Count, lines.Count(l => l.IsChecked || l.CountedQty.HasValue),
            t.totalActualQty, t.totalActualValue,
            hideSystem ? null : t.totalDiffQty, hideSystem ? null : t.totalDiffValue,
            hideSystem ? null : t.qtyIncrease, hideSystem ? null : t.qtyDecrease,
            count.IsBlind, hideSystem);
    }

    private async Task<string> NextCountNoAsync(Guid storeId)
    {
        const string prefix = "KK";
        // Chỉ lấy vài số lớn nhất (dài nhất rồi lớn nhất theo chữ) — trước đây tải mọi số phiếu của cửa hàng.
        // Tính cả phiếu đã xóa — không cấp lại số của phiếu đã xóa (lịch sử đối soát có hai phiếu cùng số).
        var top = await dbContext.PosStockCounts.IgnoreQueryFilters().AsNoTracking()
            .Where(c => c.StoreId == storeId && c.CountNo.StartsWith(prefix))
            .OrderByDescending(c => c.CountNo.Length).ThenByDescending(c => c.CountNo)
            .Select(c => c.CountNo)
            .Take(50)
            .ToListAsync();
        var max = 0L;
        foreach (var no in top)
        {
            var numPart = no.Length > 2 ? no[2..] : "";
            if (numPart.Length <= 9 && long.TryParse(numPart, out var n) && n > max) max = n;
        }
        return prefix + (max + 1).ToString("D6");
    }

    /// <summary>
    /// Lưu phiếu mới; hai máy cùng lấy một số phiếu → chỉ mục duy nhất (StoreId, CountNo) báo trùng → lấy số mới, lưu lại.
    /// </summary>
    private async Task SaveWithFreshCountNoAsync(PosStockCount count, Guid storeId)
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
                (pg.ConstraintName ?? "").Contains("CountNo", StringComparison.OrdinalIgnoreCase))
            {
                var old = count.CountNo;
                count.CountNo = await NextCountNoAsync(storeId);
                if (count.Name == old) count.Name = count.CountNo;
            }
        }
    }

    /// <summary>
    /// Transaction + khóa theo phiếu (pg_advisory_xact_lock): thêm dòng / quét / sửa số / cân bằng của cùng một phiếu
    /// từ nhiều máy chạy lần lượt — không tạo dòng trùng, không cộng lô quét vào phiếu đang cân bằng.
    /// </summary>
    private async Task<IDbContextTransaction> BeginCountLockAsync(Guid countId)
    {
        var tx = await dbContext.Database.BeginTransactionAsync();
        if (dbContext.Database.IsNpgsql())
        {
            var key = "stock-count:" + countId;
            await dbContext.Database.ExecuteSqlInterpolatedAsync($"SELECT pg_advisory_xact_lock(hashtextextended({key}, 0))");
        }
        return tx;
    }

    /// <summary>Biến thể: thuộc hàng nào, có phải ĐVT quy đổi (dùng chung tồn hàng gốc) và hệ số quy đổi.</summary>
    private sealed record VariantInfo(Guid ProductId, bool UnitOnly, decimal Rate);

    private static VariantInfo ToVariantInfo(PosProductVariant v)
    {
        var unitOnly = PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson);
        return new VariantInfo(v.ProductId, unitOnly,
            unitOnly ? PosVariantStockHelper.ParseConversionRate(v.AttributeJson) : 1m);
    }

    private async Task<Dictionary<Guid, VariantInfo>> LoadVariantInfoAsync(Guid storeId, IEnumerable<Guid> variantIds)
    {
        var ids = variantIds.Distinct().ToList();
        if (ids.Count == 0) return new Dictionary<Guid, VariantInfo>();
        var rows = await dbContext.PosProductVariants.AsNoTracking()
            .Where(v => ids.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
            .ToListAsync();
        return rows.ToDictionary(v => v.Id, ToVariantInfo);
    }

    /// <summary>Dòng đếm vào tồn hàng gốc: dòng không biến thể hoặc dòng ĐVT quy đổi.</summary>
    private static bool IsSharedLine(PosStockCountLine l, IReadOnlyDictionary<Guid, VariantInfo> info) =>
        !l.VariantId.HasValue || (info.TryGetValue(l.VariantId.Value, out var v) && v.UnitOnly);

    /// <summary>1 đơn vị của dòng = bao nhiêu đơn vị cơ bản.</summary>
    private static decimal LineRate(PosStockCountLine l, IReadOnlyDictionary<Guid, VariantInfo> info) =>
        l.VariantId.HasValue && info.TryGetValue(l.VariantId.Value, out var v) && v.UnitOnly && v.Rate > 0 ? v.Rate : 1m;

    /// <summary>Dòng đếm tồn hàng gốc của [productId]: ưu tiên dòng hàng gốc, rồi dòng ĐVT hệ số nhỏ nhất.</summary>
    private static PosStockCountLine? FindSharedLine(
        IEnumerable<PosStockCountLine> lines, Guid productId, IReadOnlyDictionary<Guid, VariantInfo> info) =>
        lines.Where(l => l.ProductId == productId && IsSharedLine(l, info))
            .OrderBy(l => l.VariantId.HasValue ? 1 : 0)
            .ThenBy(l => LineRate(l, info))
            .ThenBy(l => l.CreatedAt)
            .FirstOrDefault();

    private const int MaxRememberedScanBatches = 200;
    private const int MaxImportCountLines = 20_000;

    private static HashSet<string> SplitBatchIds(string? stored) =>
        (stored ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToHashSet();

    private static string AppendBatchId(string? stored, string batchId)
    {
        var list = (stored ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();
        list.Add(batchId);
        if (list.Count > MaxRememberedScanBatches) list = list.Skip(list.Count - MaxRememberedScanBatches).ToList();
        return string.Join('\n', list);
    }
}
