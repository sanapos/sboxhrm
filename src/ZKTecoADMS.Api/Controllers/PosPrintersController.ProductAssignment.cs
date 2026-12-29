using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Gán máy in theo sản phẩm / nhóm — tách lane phiếu bếp vs tem.</summary>
public partial class PosPrintersController
{
    public record ProductPrinterMapItem(
        Guid ProductId,
        Guid? ProductPrinterId,
        Guid? CategoryId,
        Guid? CategoryPrinterId,
        Guid? ProductLabelPrinterId = null,
        Guid? CategoryLabelPrinterId = null);

    public record ProductPrinterCategoryDto(
        Guid Id,
        string Name,
        Guid? ParentId,
        Guid? PrinterId,
        string? PrinterName,
        int ProductCount,
        Guid? LabelPrinterId = null,
        string? LabelPrinterName = null);

    public record ProductPrinterProductDto(
        Guid Id,
        string ProductCode,
        string Name,
        Guid? CategoryId,
        string? CategoryName,
        Guid? PrinterId,
        string? PrinterName,
        Guid? CategoryPrinterId,
        string? CategoryPrinterName,
        Guid? LabelPrinterId = null,
        string? LabelPrinterName = null,
        Guid? CategoryLabelPrinterId = null,
        string? CategoryLabelPrinterName = null,
        bool IsActive = true);

    public record ProductPrinterSetDto
    {
        public Guid? PrinterId { get; set; }
        /// <summary>Khi bỏ gán (PrinterId null): true = bỏ gán tem, false = bỏ gán phiếu bếp.</summary>
        public bool? ForLabel { get; set; }
    }

    public record ProductPrinterApplyDto(bool IncludeChildCategories = true, bool OverwriteExisting = false);

    public record PrinterProductSummaryDto(
        Guid PrinterId,
        string PrinterName,
        int ProductCount,
        bool IsDeviceLocal = false,
        string? OwnerDeviceId = null,
        bool IsLabel = false,
        List<string>? DocumentTypes = null,
        /// <summary>Có Agent online nhận lệnh cho máy này — gán món vào máy
        /// không ai phục vụ thì phiếu chỉ nằm hàng đợi rồi hết hạn.</summary>
        bool HasOnlineAgent = false,
        /// <summary>Máy còn trong chip AssignedPrinterIds của ≥1 Agent (kể cả offline).</summary>
        bool ListedByAgent = false);

    public record PrinterAssignedProductDto(
        Guid Id,
        string ProductCode,
        string Name,
        Guid? CategoryId,
        string? CategoryName,
        Guid? DefaultPrinterId = null,
        string? DefaultPrinterName = null,
        bool IsActive = true);

    public class PrinterAssignProductsDto
    {
        public List<Guid>? ProductIds { get; set; }
        public List<Guid>? CategoryIds { get; set; }
        public bool AllProducts { get; set; }
        public bool IncludeChildCategories { get; set; } = true;
        public bool ForceReassign { get; set; }
        /// <summary>
        /// true = gán lane tem (DefaultLabelPrinterId). false = lane phiếu bếp.
        /// null = suy ra từ PrinterBrand / khổ tem / document types.
        /// </summary>
        public bool? ForLabel { get; set; }
    }

    public class PrinterCopyAssignmentsDto
    {
        public Guid SourcePrinterId { get; set; }
        public bool? ForLabel { get; set; }
        public bool CopyCategories { get; set; } = true;
    }

    public record ProductPrinterConflictDto(
        Guid ProductId,
        string ProductName,
        string ProductCode,
        Guid CurrentPrinterId,
        string CurrentPrinterName);


    /// <summary>
    /// Loại chứng từ đã cấu hình là nguồn tin cậy nhất — hãng/khổ giấy chỉ là suy đoán.
    /// Trước đây brand="label" thắng trước, nên máy khổ tem cấu hình in Báo kho vẫn bị
    /// xếp lane tem: màn gán hiện "Báo kho / xuất kho" nhưng server đọc/ghi lane tem →
    /// gán xong không thấy SP trong danh sách, gán lại thì báo trùng máy khác.
    /// </summary>
    bool IsLabelPrinterEntity(PosStorePrinter p)
    {
        var routes = p.DocumentRoutes?
            .Where(r => r.Deleted == null)
            .Select(r => r.DocumentType.ToString())
            .ToHashSet(StringComparer.OrdinalIgnoreCase) ?? [];
        var labelish = routes.Any(t =>
            t.Equals("KitchenLabel", StringComparison.OrdinalIgnoreCase) ||
            t.Equals("BarcodeLabel", StringComparison.OrdinalIgnoreCase) ||
            t.Equals("ScaleLabel", StringComparison.OrdinalIgnoreCase) ||
            t.Equals("SpecLabel", StringComparison.OrdinalIgnoreCase));
        var kitchenish = routes.Any(t =>
            t.Equals("KitchenSlip", StringComparison.OrdinalIgnoreCase) ||
            t.Equals("KitchenVoid", StringComparison.OrdinalIgnoreCase) ||
            t.Equals("SaleInvoice", StringComparison.OrdinalIgnoreCase) ||
            t.Equals("StockIssue", StringComparison.OrdinalIgnoreCase));
        if (labelish || kitchenish) return labelish && !kitchenish;

        if (PosPrinterKind.IsLabelBrand(p.PrinterBrand)) return true;
        if (PosPrinterKind.LooksLikeLabelPaper(p.PaperSize)) return true;
        return false;
    }

    async Task<bool> ResolveAssignForLabelAsync(
        Guid printerId, Guid storeId, bool? dtoForLabel)
    {
        if (dtoForLabel.HasValue) return dtoForLabel.Value;
        var printer = await db.PosStorePrinters.AsNoTracking()
            .Include(p => p.DocumentRoutes)
            .FirstOrDefaultAsync(p =>
                p.Id == printerId && p.StoreId == storeId && p.Deleted == null);
        return printer != null && IsLabelPrinterEntity(printer);
    }

    [HttpGet("product-assignment/printers/summary")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<PrinterProductSummaryDto>>>> GetPrinterProductSummary(
        [FromQuery] bool includeLocal = false,
        // Mặc định KHÔNG dọn: chip Agent lưu trên server có thể rỗng / cũ (Agent tắt, cài lại)
        // → xoá nhầm máy cloud đang dùng (demopos 07/10 mất 3 máy của T1).
        [FromQuery] bool autoCleanup = false,
        [FromQuery] string? ownerDeviceId = null)
    {
        var storeId = RequiredStoreId;
        if (autoCleanup)
            await CleanupAgentOrphanPrintersCoreAsync(storeId);
        // Chỉ máy còn hoạt động — máy đã xóa/tắt không hiện ở màn gán món.
        var printers = await db.PosStorePrinters.AsNoTracking()
            .Include(p => p.DocumentRoutes)
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive)
            .OrderBy(p => p.SortOrder).ThenBy(p => p.Name)
            .ToListAsync();
        var servedByAgent = await OnlineAgentPrinterIdsAsync(storeId);
        // Chip Agent (online + offline gần đây): máy không còn trong list Agent
        // và 0 món → client có thể ẩn / dọn.
        var listedByAgent = await AnyAgentPrinterIdsAsync(storeId);
        var cloud = printers.Where(p => !p.IsDeviceLocal).ToList();
        // Máy cloud chưa gán chip Agent: không hiện trong gán món / KDS.
        var visible = new List<PosStorePrinter>(
            cloud.Where(p => listedByAgent.Contains(p.Id) || servedByAgent.Contains(p.Id)));
        var owner = (ownerDeviceId ?? "").Trim();
        foreach (var local in printers.Where(p => p.IsDeviceLocal))
        {
            // Máy nội bộ: chỉ máy của thiết bị đang gán — không lẫn máy POS khác.
            if (owner.Length > 0)
            {
                if (string.Equals(local.OwnerDeviceId, owner, StringComparison.OrdinalIgnoreCase))
                    visible.Add(local);
                continue;
            }
            if (includeLocal || !cloud.Any(c => SamePhysicalPort(local, c)))
                visible.Add(local);
        }

        var kitchenCounts = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && p.DefaultPrinterId != null)
            .GroupBy(p => p.DefaultPrinterId!.Value)
            .Select(g => new { PrinterId = g.Key, Count = g.Count() })
            .ToListAsync();
        var labelCounts = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && p.DefaultLabelPrinterId != null)
            .GroupBy(p => p.DefaultLabelPrinterId!.Value)
            .Select(g => new { PrinterId = g.Key, Count = g.Count() })
            .ToListAsync();
        var kitchenMap = kitchenCounts.ToDictionary(x => x.PrinterId, x => x.Count);
        var labelMap = labelCounts.ToDictionary(x => x.PrinterId, x => x.Count);

        var items = visible.Select(p =>
        {
            var isLabel = IsLabelPrinterEntity(p);
            var docTypes = p.DocumentRoutes?
                .Where(r => r.Deleted == null)
                .Select(r => r.DocumentType.ToString())
                .Distinct()
                .OrderBy(x => x)
                .ToList() ?? [];
            var count = isLabel
                ? labelMap.GetValueOrDefault(p.Id)
                : kitchenMap.GetValueOrDefault(p.Id);
            return new PrinterProductSummaryDto(
                p.Id,
                p.IsDeviceLocal ? $"[Nội bộ] {p.Name}" : p.Name,
                count,
                p.IsDeviceLocal,
                p.OwnerDeviceId,
                isLabel,
                docTypes,
                servedByAgent.Contains(p.Id),
                listedByAgent.Contains(p.Id));
        }).ToList();
        return Ok(AppResponse<List<PrinterProductSummaryDto>>.Success(items));
    }


    /// <summary>
    /// May cloud khong con trong AssignedPrinterIds cua bat ky Agent nao:
    /// go gan mon (ve tu do) + soft-delete may. Khong dung may noi bo (IsDeviceLocal).
    /// Chi chay khi store co it nhat 1 Agent dang khai bao chip may (tranh xoa het khi chua sync Agent).
    /// </summary>
    [HttpPost("product-assignment/printers/cleanup-agent-orphans")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> CleanupAgentOrphanPrinters()
    {
        var storeId = RequiredStoreId;
        var result = await CleanupAgentOrphanPrintersCoreAsync(storeId);
        return Ok(AppResponse<object>.Success(result));
    }

    async Task<object> CleanupAgentOrphanPrintersCoreAsync(Guid storeId)
    {
        var agentCount = await db.PosPrintAgents.AsNoTracking()
            .CountAsync(a => a.StoreId == storeId && a.Deleted == null);
        if (agentCount == 0)
        {
            return new
            {
                skipped = true,
                reason = "no_agents",
                deletedPrinters = 0,
                freedProducts = 0,
                freedCategories = 0,
            };
        }

        var listed = await AnyAgentPrinterIdsAsync(storeId);
        var liveIds = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null)
            .Select(p => p.Id)
            .ToListAsync();
        var liveSet = liveIds.ToHashSet();
        // Bỏ GUID đã soft-delete khỏi «chip bảo vệ» — tránh P1 chết chặn P2 sống.
        listed.RemoveWhere(id => !liveSet.Contains(id));

        // listed rỗng: KHÔNG xóa hết cloud (Agent vừa unshare / offline để lại JSON rỗng
        // hoặc poison đã bị lọc). Chỉ xóa máy cloud không nằm trong chip live.
        if (listed.Count == 0)
        {
            return new
            {
                skipped = true,
                reason = "no_live_agent_chips",
                deletedPrinters = 0,
                freedProducts = 0,
                freedCategories = 0,
            };
        }

        var graceBefore = DateTime.UtcNow.AddMinutes(-3);
        var orphans = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && !p.IsDeviceLocal)
            .ToListAsync();
        orphans = orphans.Where(p =>
            !listed.Contains(p.Id) && p.CreatedAt < graceBefore).ToList();
        // Bản «In hộ» của máy nội bộ còn sống: thiết bị chỉ tạm vắng (đóng app / đăng xuất / đổi ca) —
        // xóa là mất vai trò + món gán, thiết bị quay lại cũng không tự chia sẻ lại được.
        var liveSources = orphans
            .Where(p => p.SharedFromPrinterId != null)
            .Select(p => p.SharedFromPrinterId!.Value)
            .ToList();
        if (liveSources.Count > 0)
        {
            var alive = (await db.PosStorePrinters.AsNoTracking()
                    .Where(p => liveSources.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                    .Select(p => p.Id)
                    .ToListAsync())
                .ToHashSet();
            orphans = orphans
                .Where(p => p.SharedFromPrinterId is not { } src || !alive.Contains(src))
                .ToList();
        }
        // Máy LAN dùng chung (thường tạo trên web) mà máy POS in thẳng qua máy nội bộ cùng IP:cổng — không cần Agent
        // nên không bao giờ nằm trong chip Agent. Trước đây bị coi là «không còn trên Agent» → xóa máy + gỡ gán món,
        // phiếu bếp các POS mất máy. (Mọi máy dùng chung đều RequiresAgent = true nên không lọc được theo cờ đó.)
        if (orphans.Any(p => p.ConnectionType == PosPrinterConnectionType.Lan))
        {
            var directLan = await db.PosStorePrinters.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsDeviceLocal
                    && p.ConnectionType == PosPrinterConnectionType.Lan && p.LanHost != null && p.LanHost != "")
                .ToListAsync();
            orphans = orphans
                .Where(p => p.ConnectionType != PosPrinterConnectionType.Lan
                    || string.IsNullOrWhiteSpace(p.LanHost)
                    || !directLan.Any(l => SamePhysicalPort(l, p)))
                .ToList();
        }
        // Ưu tiên soft-delete active; inactive orphan cũng xóa để sạch danh sách.
        if (orphans.Count == 0)
        {
            return new
            {
                skipped = false,
                deletedPrinters = 0,
                freedProducts = 0,
                freedCategories = 0,
                names = Array.Empty<string>(),
            };
        }

        var now = DateTime.UtcNow;
        var by = CurrentUserId.ToString();
        var freedProducts = 0;
        var freedCategories = 0;
        var names = new List<string>();

        foreach (var p in orphans)
        {
            var kitchen = await db.PosProducts.IgnoreQueryFilters()
                .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.DefaultPrinterId == p.Id);
            var label = await db.PosProducts.IgnoreQueryFilters()
                .CountAsync(x => x.StoreId == storeId && x.Deleted == null && x.DefaultLabelPrinterId == p.Id);
            var catK = await db.PosProductCategories.IgnoreQueryFilters()
                .CountAsync(c => c.StoreId == storeId && c.Deleted == null && c.DefaultPrinterId == p.Id);
            var catL = await db.PosProductCategories.IgnoreQueryFilters()
                .CountAsync(c => c.StoreId == storeId && c.Deleted == null && c.DefaultLabelPrinterId == p.Id);

            await ClearProductAssignmentsAsync(storeId, p.Id);
            freedProducts += kitchen + label;
            freedCategories += catK + catL;

            await db.PosStorePrinters.IgnoreQueryFilters()
                .Where(x => x.Id == p.Id && x.StoreId == storeId && x.Deleted == null)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(x => x.Deleted, now)
                    .SetProperty(x => x.DeletedBy, by)
                    .SetProperty(x => x.IsActive, false)
                    .SetProperty(x => x.IsDefault, false)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by));

            await db.PosPrinterDocumentRoutes.IgnoreQueryFilters()
                .Where(r => r.PrinterId == p.Id && r.StoreId == storeId && r.Deleted == null)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(x => x.Deleted, now)
                    .SetProperty(x => x.DeletedBy, by)
                    .SetProperty(x => x.IsActive, false)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by));

            names.Add(p.Name);
        }

        foreach (var entry in db.ChangeTracker.Entries<PosStorePrinter>()
                     .Where(e => orphans.Any(o => o.Id == e.Entity.Id)).ToList())
            entry.State = EntityState.Detached;

        await dispatch.EnsureDefaultRoutesAsync(storeId);

        return new
        {
            skipped = false,
            deletedPrinters = orphans.Count,
            freedProducts,
            freedCategories,
            names,
        };
    }

    /// <summary>PrinterId đang được ít nhất một Agent online nhận lệnh.</summary>
    async Task<HashSet<Guid>> OnlineAgentPrinterIdsAsync(Guid storeId)
    {
        var staleBefore = DateTime.UtcNow.AddSeconds(-90);
        var jsons = await db.PosPrintAgents.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null && a.IsOnline
                && a.LastHeartbeatAt != null && a.LastHeartbeatAt >= staleBefore)
            .Select(a => a.AssignedPrinterIdsJson)
            .ToListAsync();
        return ParseAgentPrinterIds(jsons);
    }

    /// <summary>PrinterId xuất hiện trên chip của bất kỳ Agent nào (kể cả offline).</summary>
    async Task<HashSet<Guid>> AnyAgentPrinterIdsAsync(Guid storeId)
    {
        var jsons = await db.PosPrintAgents.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null)
            .Select(a => a.AssignedPrinterIdsJson)
            .ToListAsync();
        return ParseAgentPrinterIds(jsons);
    }

    static HashSet<Guid> ParseAgentPrinterIds(IEnumerable<string?> jsons)
    {
        var ids = new HashSet<Guid>();
        foreach (var json in jsons)
        {
            if (string.IsNullOrWhiteSpace(json)) continue;
            try
            {
                foreach (var id in System.Text.Json.JsonSerializer
                             .Deserialize<List<Guid>>(json) ?? [])
                {
                    ids.Add(id);
                }
            }
            catch { /* JSON hỏng → bỏ qua agent đó */ }
        }
        return ids;
    }

    [HttpGet("product-assignment/printers/{printerId:guid}/products")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetPrinterProducts(
        Guid printerId,
        [FromQuery] string? search = null,
        [FromQuery] Guid? categoryId = null,
        [FromQuery] bool assignedOnly = true,
        [FromQuery] bool? forLabel = null,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var storeId = RequiredStoreId;
        var printer = await db.PosStorePrinters.AsNoTracking()
            .Include(p => p.DocumentRoutes)
            .FirstOrDefaultAsync(p => p.Id == printerId && p.StoreId == storeId && p.Deleted == null);
        if (printer == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy máy in"));
        // Client gửi lane nó đang mở — phải đọc đúng lane đã ghi lúc gán,
        // không thì SP vừa gán biến mất khỏi danh sách.
        var lane = forLabel ?? IsLabelPrinterEntity(printer);

        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 10, 200);

        var query = db.PosProducts.AsNoTracking()
            .Include(p => p.Category)
            .Include(p => p.DefaultPrinter)
            .Include(p => p.DefaultLabelPrinter)
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive);

        if (assignedOnly)
        {
            query = lane
                ? query.Where(p => p.DefaultLabelPrinterId == printerId)
                : query.Where(p => p.DefaultPrinterId == printerId);
        }
        if (categoryId.HasValue)
            query = query.Where(p => p.CategoryId == categoryId);
        if (!string.IsNullOrWhiteSpace(search))
        {
            // Không dấu như màn bán / danh sách hàng: «tra sua» khớp «Trà sữa».
            var s = VnSearch.FoldText(search);
            query = query.Where(p =>
                VnSearch.Has(p.Name, s) ||
                VnSearch.Has(p.ProductCode, s) ||
                (p.Barcode != null && VnSearch.Has(p.Barcode, s)));
        }

        var total = await query.CountAsync();
        var inactiveAssigned = 0;
        if (assignedOnly)
        {
            inactiveAssigned = lane
                ? await db.PosProducts.AsNoTracking().CountAsync(p =>
                    p.StoreId == storeId && p.Deleted == null && !p.IsActive &&
                    p.DefaultLabelPrinterId == printerId)
                : await db.PosProducts.AsNoTracking().CountAsync(p =>
                    p.StoreId == storeId && p.Deleted == null && !p.IsActive &&
                    p.DefaultPrinterId == printerId);
        }
        var items = await query
            .OrderBy(p => p.Name)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(p => new PrinterAssignedProductDto(
                p.Id,
                p.ProductCode,
                p.Name,
                p.CategoryId,
                p.Category != null ? p.Category.Name : null,
                lane ? p.DefaultLabelPrinterId : p.DefaultPrinterId,
                lane
                    ? (p.DefaultLabelPrinter != null ? p.DefaultLabelPrinter.Name : null)
                    : (p.DefaultPrinter != null ? p.DefaultPrinter.Name : null),
                p.IsActive))
            .ToListAsync();

        return Ok(AppResponse<object>.Success(new {
            total, page, pageSize, items, forLabel = lane,
            inactiveAssigned,
        }));
    }

    [HttpPost("product-assignment/printers/{printerId:guid}/assign")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> AssignProductsToPrinter(
        Guid printerId, [FromBody] PrinterAssignProductsDto dto)
    {
        if (dto == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu dữ liệu"));

        var storeId = RequiredStoreId;
        var printer = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == printerId && p.StoreId == storeId && p.Deleted == null);
        if (printer == null) return BadRequest(AppResponse<object>.Fail("Máy in không hợp lệ"));
        // Như gán từng món: máy đã tắt thì phiếu bếp các món này không ai in.
        if (!printer.IsActive)
            return BadRequest(AppResponse<object>.Fail("Máy in đang tắt — bật lại máy in trước khi gán món."));
        if (printer.IsDeviceLocal)
        {
            return BadRequest(AppResponse<object>.Fail(
                "Máy in này cài riêng trên một máy bán hàng: gán món ngay trên máy đó (Thiết lập SBOX › Máy in › «Trên máy này»)."));
        }
        var forLabel = await ResolveAssignForLabelAsync(printerId, storeId, dto.ForLabel);
        var laneName = forLabel ? "tem" : "phiếu bếp";

        var targetIds = await ResolveAssignProductIdsAsync(storeId, dto);
        if (targetIds.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chưa chọn sản phẩm"));

        var idList = targetIds.ToList();

        int alreadyAssigned;
        List<ProductPrinterConflictDto> conflicts;
        if (forLabel)
        {
            alreadyAssigned = await db.PosProducts.AsNoTracking()
                .CountAsync(p => p.StoreId == storeId && p.Deleted == null &&
                                 idList.Contains(p.Id) && p.DefaultLabelPrinterId == printerId);
            conflicts = await db.PosProducts.AsNoTracking()
                .Include(p => p.DefaultLabelPrinter)
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            idList.Contains(p.Id) &&
                            p.DefaultLabelPrinterId != null &&
                            p.DefaultLabelPrinterId != printerId)
                .Select(p => new ProductPrinterConflictDto(
                    p.Id,
                    p.Name,
                    p.ProductCode,
                    p.DefaultLabelPrinterId!.Value,
                    p.DefaultLabelPrinter != null ? p.DefaultLabelPrinter.Name : "Máy tem khác"))
                .ToListAsync();
        }
        else
        {
            alreadyAssigned = await db.PosProducts.AsNoTracking()
                .CountAsync(p => p.StoreId == storeId && p.Deleted == null &&
                                 idList.Contains(p.Id) && p.DefaultPrinterId == printerId);
            conflicts = await db.PosProducts.AsNoTracking()
                .Include(p => p.DefaultPrinter)
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            idList.Contains(p.Id) &&
                            p.DefaultPrinterId != null &&
                            p.DefaultPrinterId != printerId)
                .Select(p => new ProductPrinterConflictDto(
                    p.Id,
                    p.Name,
                    p.ProductCode,
                    p.DefaultPrinterId!.Value,
                    p.DefaultPrinter != null ? p.DefaultPrinter.Name : "Máy khác"))
                .ToListAsync();
        }

        if (conflicts.Count > 0 && !dto.ForceReassign)
        {
            var freeCount = idList.Count - alreadyAssigned - conflicts.Count;
            return Ok(AppResponse<object>.Success(new
            {
                needsConfirm = true,
                forLabel,
                updated = 0,
                alreadyAssigned,
                conflictCount = conflicts.Count,
                freeCount = Math.Max(0, freeCount),
                conflicts,
                message =
                    $"{conflicts.Count} sản phẩm đã gán máy {laneName} khác — mỗi món chỉ 1 máy {laneName}. " +
                    "Bỏ chọn món đó, hoặc xác nhận chuyển máy.",
            }));
        }

        int updated;
        if (forLabel)
        {
            updated = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            idList.Contains(p.Id) && p.DefaultLabelPrinterId != printerId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultLabelPrinterId, printerId)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
        }
        else
        {
            updated = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            idList.Contains(p.Id) && p.DefaultPrinterId != printerId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultPrinterId, printerId)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
        }

        if (updated == 0 && alreadyAssigned == 0)
            return BadRequest(AppResponse<object>.Fail("Không tìm thấy sản phẩm hợp lệ"));

        return Ok(AppResponse<object>.Success(new
        {
            needsConfirm = false,
            forLabel,
            updated,
            alreadyAssigned,
            conflictCount = 0,
            total = updated + alreadyAssigned,
            requested = targetIds.Count,
            reassigned = dto.ForceReassign ? updated : 0,
        }));
    }

    /// <summary>
    /// Copy/chuyển gán món từ máy nguồn (thường là máy nội bộ) sang máy đích (Agent).
    /// Mỗi món chỉ 1 máy/lane — đây là chuyển DefaultPrinterId, không nhân đôi.
    /// </summary>
    [HttpPost("product-assignment/printers/{printerId:guid}/copy-from")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> CopyProductAssignmentsFromPrinter(
        Guid printerId, [FromBody] PrinterCopyAssignmentsDto dto)
    {
        if (dto == null || dto.SourcePrinterId == Guid.Empty)
            return BadRequest(AppResponse<object>.Fail("Chưa chọn máy nguồn"));

        var storeId = RequiredStoreId;
        var target = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == printerId && p.StoreId == storeId && p.Deleted == null);
        if (target == null) return BadRequest(AppResponse<object>.Fail("Máy in đích không hợp lệ"));
        if (target.IsDeviceLocal)
        {
            var twin = await FindCloudTwinOfAsync(target);
            if (twin != null)
            {
                printerId = twin.Id;
                target = twin;
            }
        }

        var source = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(p =>
                p.Id == dto.SourcePrinterId && p.StoreId == storeId && p.Deleted == null);
        if (source == null) return BadRequest(AppResponse<object>.Fail("Máy in nguồn không hợp lệ"));

        var sourceIds = await CollectPrinterIdFamilyAsync(source, storeId);
        if (sourceIds.Contains(printerId))
        {
            return Ok(AppResponse<object>.Success(new
            {
                alreadySame = true,
                forLabel = false,
                productsCopied = 0,
                categoriesCopied = 0,
                message = "Hai mục này là cùng một máy in — đã dùng chung danh sách gán món.",
            }));
        }

        var forLabel = await ResolveAssignForLabelAsync(printerId, storeId, dto.ForLabel);
        int productsCopied;
        int categoriesCopied = 0;
        if (forLabel)
        {
            productsCopied = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            p.DefaultLabelPrinterId != null &&
                            sourceIds.Contains(p.DefaultLabelPrinterId.Value) &&
                            p.DefaultLabelPrinterId != printerId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultLabelPrinterId, printerId)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
            if (dto.CopyCategories)
            {
                categoriesCopied = await db.PosProductCategories
                    .Where(c => c.StoreId == storeId && c.Deleted == null &&
                                c.DefaultLabelPrinterId != null &&
                                sourceIds.Contains(c.DefaultLabelPrinterId.Value) &&
                                c.DefaultLabelPrinterId != printerId)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(c => c.DefaultLabelPrinterId, printerId)
                        .SetProperty(c => c.UpdatedAt, DateTime.UtcNow)
                        .SetProperty(c => c.UpdatedBy, CurrentUserEmail));
            }
        }
        else
        {
            productsCopied = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            p.DefaultPrinterId != null &&
                            sourceIds.Contains(p.DefaultPrinterId.Value) &&
                            p.DefaultPrinterId != printerId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultPrinterId, printerId)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
            if (dto.CopyCategories)
            {
                categoriesCopied = await db.PosProductCategories
                    .Where(c => c.StoreId == storeId && c.Deleted == null &&
                                c.DefaultPrinterId != null &&
                                sourceIds.Contains(c.DefaultPrinterId.Value) &&
                                c.DefaultPrinterId != printerId)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(c => c.DefaultPrinterId, printerId)
                        .SetProperty(c => c.UpdatedAt, DateTime.UtcNow)
                        .SetProperty(c => c.UpdatedBy, CurrentUserEmail));
            }
        }

        return Ok(AppResponse<object>.Success(new
        {
            alreadySame = false,
            forLabel,
            productsCopied,
            categoriesCopied,
            sourcePrinterId = source.Id,
            targetPrinterId = printerId,
            message = productsCopied == 0 && categoriesCopied == 0
                ? "Máy nguồn chưa có món gán (hoặc đã nằm trên máy đích)."
                : $"Đã chuyển {productsCopied} món" +
                  (categoriesCopied > 0 ? $" và {categoriesCopied} nhóm" : "") +
                  " sang máy Agent.",
        }));
    }

    async Task<List<Guid>> CollectPrinterIdFamilyAsync(PosStorePrinter printer, Guid storeId)
    {
        var ids = new HashSet<Guid> { printer.Id };
        if (printer.IsDeviceLocal)
        {
            var twin = await FindCloudTwinOfAsync(printer);
            if (twin != null) ids.Add(twin.Id);
        }
        else
        {
            var locals = await db.PosStorePrinters.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsDeviceLocal
                    && p.ConnectionType == printer.ConnectionType)
                .ToListAsync();
            foreach (var local in locals)
            {
                // Máy in tích hợp (Sunmi / iMin) mọi thiết bị trùng tên — chỉ ghép khi cùng thiết bị.
                if (local.Id == printer.SharedFromPrinterId ||
                    SamePhysicalPort(local, printer) ||
                    (!IsBuiltInPrinter(printer.ConnectionType) &&
                     string.Equals(local.Name.Trim(), printer.Name.Trim(),
                         StringComparison.OrdinalIgnoreCase)))
                {
                    ids.Add(local.Id);
                }
            }
        }
        return ids.ToList();
    }

    /// <summary>Go gan cac mon ngung ban (IsActive=false) khoi may — don rac sau khi gan ca cua hang cu.</summary>
    [HttpPost("product-assignment/printers/{printerId:guid}/unassign-inactive")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> UnassignInactiveProductsFromPrinter(
        Guid printerId, [FromQuery] bool? forLabel = null)
    {
        var storeId = RequiredStoreId;
        // Client gửi lane đang mở (như gán / xem danh sách) — trước tự suy theo máy nên gỡ nhầm lane.
        var lane = await ResolveAssignForLabelAsync(printerId, storeId, forLabel);
        int updated;
        if (lane)
        {
            updated = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null && !p.IsActive &&
                            p.DefaultLabelPrinterId == printerId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultLabelPrinterId, (Guid?)null)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
        }
        else
        {
            updated = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null && !p.IsActive &&
                            p.DefaultPrinterId == printerId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultPrinterId, (Guid?)null)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
        }
        return Ok(AppResponse<object>.Success(new { updated, forLabel = lane }));
    }
    [HttpPost("product-assignment/printers/{printerId:guid}/unassign")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> UnassignProductsFromPrinter(
        Guid printerId, [FromBody] PrinterAssignProductsDto dto)
    {
        if (dto == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu dữ liệu"));

        var storeId = RequiredStoreId;
        // Gỡ đúng lane client gửi (dto.ForLabel) — trước bỏ qua, tự suy theo máy: món lỡ gán vào
        // lane tem của máy phiếu bếp không gỡ được.
        var forLabel = await ResolveAssignForLabelAsync(printerId, storeId, dto.ForLabel);
        var targetIds = await ResolveAssignProductIdsAsync(storeId, dto, activeOnly: false);
        if (targetIds.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chưa chọn sản phẩm"));

        var idList = targetIds.ToList();
        int updated;
        if (forLabel)
        {
            updated = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            p.DefaultLabelPrinterId == printerId && idList.Contains(p.Id))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultLabelPrinterId, (Guid?)null)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
        }
        else
        {
            updated = await db.PosProducts
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            p.DefaultPrinterId == printerId && idList.Contains(p.Id))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultPrinterId, (Guid?)null)
                    .SetProperty(p => p.UpdatedAt, DateTime.UtcNow)
                    .SetProperty(p => p.UpdatedBy, CurrentUserEmail));
        }

        return Ok(AppResponse<object>.Success(new { updated, forLabel }));
    }

    /// <param name="activeOnly">
    /// true = chi hang dang ban (gan mon). false = ca mon ngung ban (go gan / don dep).
    /// </param>
    async Task<HashSet<Guid>> ResolveAssignProductIdsAsync(
        Guid storeId, PrinterAssignProductsDto dto, bool activeOnly = true)
    {
        var ids = new HashSet<Guid>();
        if (dto.ProductIds is { Count: > 0 })
        {
            var q = db.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && dto.ProductIds.Contains(p.Id));
            if (activeOnly) q = q.Where(p => p.IsActive);
            var validProductIds = await q.Select(p => p.Id).ToListAsync();
            foreach (var id in validProductIds) ids.Add(id);
        }

        if (dto.CategoryIds is { Count: > 0 })
        {
            var categoryIds = new HashSet<Guid>();
            foreach (var cid in dto.CategoryIds)
            {
                categoryIds.Add(cid);
                if (dto.IncludeChildCategories)
                {
                    foreach (var child in await GetProductAssignmentDescendantCategoryIdsAsync(storeId, cid))
                        categoryIds.Add(child);
                }
            }

            var q = db.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null &&
                            p.CategoryId != null && categoryIds.Contains(p.CategoryId.Value));
            if (activeOnly) q = q.Where(p => p.IsActive);
            var fromCats = await q.Select(p => p.Id).ToListAsync();
            foreach (var id in fromCats) ids.Add(id);
        }

        if (dto.AllProducts)
        {
            var q = db.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null);
            if (activeOnly) q = q.Where(p => p.IsActive);
            var all = await q.Select(p => p.Id).ToListAsync();
            foreach (var id in all) ids.Add(id);
        }

        return ids;
    }

    [HttpGet("product-assignment/map")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ProductPrinterMapItem>>>> GetProductAssignmentMap()
    {
        var storeId = RequiredStoreId;
        var items = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive)
            .Select(p => new ProductPrinterMapItem(
                p.Id,
                p.DefaultPrinterId,
                p.CategoryId,
                p.Category != null ? p.Category.DefaultPrinterId : null,
                p.DefaultLabelPrinterId,
                p.Category != null ? p.Category.DefaultLabelPrinterId : null))
            .ToListAsync();
        // Gán vào máy đã tắt / đã xóa (dọn máy cũ, xóa máy) → bỏ gán khi trả về để món rơi về máy bếp
        // mặc định thay vì gửi lệnh vào máy không Agent nào nhận (treo «Chờ in»).
        var live = (await db.PosStorePrinters.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive)
                .Select(x => x.Id)
                .ToListAsync())
            .ToHashSet();
        Guid? ok(Guid? id) => id is { } g && live.Contains(g) ? g : null;
        items = items.Select(i => i with
        {
            ProductPrinterId = ok(i.ProductPrinterId),
            CategoryPrinterId = ok(i.CategoryPrinterId),
            ProductLabelPrinterId = ok(i.ProductLabelPrinterId),
            CategoryLabelPrinterId = ok(i.CategoryLabelPrinterId),
        }).ToList();
        return Ok(AppResponse<List<ProductPrinterMapItem>>.Success(items));
    }

    [HttpGet("product-assignment/categories")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ProductPrinterCategoryDto>>>> GetProductAssignmentCategories()
    {
        var storeId = RequiredStoreId;
        var items = await db.PosProductCategories.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null)
            .OrderBy(c => c.SortOrder).ThenBy(c => c.Name)
            .Select(c => new ProductPrinterCategoryDto(
                c.Id,
                c.Name,
                c.ParentId,
                c.DefaultPrinterId,
                c.DefaultPrinter != null ? c.DefaultPrinter.Name : null,
                c.Products.Count(p => p.Deleted == null && p.IsActive),
                c.DefaultLabelPrinterId,
                c.DefaultLabelPrinter != null ? c.DefaultLabelPrinter.Name : null))
            .ToListAsync();
        return Ok(AppResponse<List<ProductPrinterCategoryDto>>.Success(items));
    }

    [HttpGet("product-assignment/products")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetProductAssignmentProducts(
        [FromQuery] string? search,
        [FromQuery] Guid? categoryId,
        [FromQuery] bool unassignedOnly = false,
        [FromQuery] bool forLabel = false,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        [FromQuery] string? ownerDeviceId = null,
        [FromQuery] bool deviceLocalOnly = false)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 10, 200);

        var query = db.PosProducts.AsNoTracking()
            .Include(p => p.Category!).ThenInclude(c => c!.DefaultPrinter)
            .Include(p => p.Category!).ThenInclude(c => c!.DefaultLabelPrinter)
            .Include(p => p.DefaultPrinter)
            .Include(p => p.DefaultLabelPrinter)
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive);

        if (categoryId.HasValue)
            query = query.Where(p => p.CategoryId == categoryId);
        if (unassignedOnly)
        {
            query = forLabel
                ? query.Where(p => p.DefaultLabelPrinterId == null &&
                    (p.Category == null || p.Category.DefaultLabelPrinterId == null))
                : query.Where(p => p.DefaultPrinterId == null &&
                    (p.Category == null || p.Category.DefaultPrinterId == null));
        }
        if (!string.IsNullOrWhiteSpace(search))
        {
            // Không dấu như màn bán / danh sách hàng: «tra sua» khớp «Trà sữa».
            var s = VnSearch.FoldText(search);
            query = query.Where(p =>
                VnSearch.Has(p.Name, s) ||
                VnSearch.Has(p.ProductCode, s) ||
                (p.Barcode != null && VnSearch.Has(p.Barcode, s)));
        }

        var total = await query.CountAsync();
        var items = await query
            .OrderBy(p => p.Name)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(p => new ProductPrinterProductDto(
                p.Id,
                p.ProductCode,
                p.Name,
                p.CategoryId,
                p.Category != null ? p.Category.Name : null,
                p.DefaultPrinterId,
                p.DefaultPrinter != null ? p.DefaultPrinter.Name : null,
                p.Category != null ? p.Category.DefaultPrinterId : null,
                p.Category != null && p.Category.DefaultPrinter != null
                    ? p.Category.DefaultPrinter.Name
                    : null,
                p.DefaultLabelPrinterId,
                p.DefaultLabelPrinter != null ? p.DefaultLabelPrinter.Name : null,
                p.Category != null ? p.Category.DefaultLabelPrinterId : null,
                p.Category != null && p.Category.DefaultLabelPrinter != null
                    ? p.Category.DefaultLabelPrinter.Name
                    : null,
                p.IsActive))
            .ToListAsync();

        var owner = (ownerDeviceId ?? "").Trim();
        if (owner.Length > 0 || deviceLocalOnly)
        {
            var printers = await db.PosStorePrinters.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null)
                .Select(p => new { p.Id, p.IsDeviceLocal, p.OwnerDeviceId })
                .ToListAsync();
            var map = printers.ToDictionary(p => p.Id);
            bool keep(Guid? id)
            {
                if (id == null) return true;
                if (!map.TryGetValue(id.Value, out var pr)) return false;
                var mine = pr.IsDeviceLocal &&
                    !string.IsNullOrWhiteSpace(pr.OwnerDeviceId) &&
                    string.Equals(pr.OwnerDeviceId, owner, StringComparison.OrdinalIgnoreCase);
                if (deviceLocalOnly) return mine;
                return !pr.IsDeviceLocal || mine;
            }
            items = items.Select(p => p with
            {
                PrinterId = keep(p.PrinterId) ? p.PrinterId : null,
                PrinterName = keep(p.PrinterId) ? p.PrinterName : null,
                CategoryPrinterId = keep(p.CategoryPrinterId) ? p.CategoryPrinterId : null,
                CategoryPrinterName = keep(p.CategoryPrinterId) ? p.CategoryPrinterName : null,
                LabelPrinterId = keep(p.LabelPrinterId) ? p.LabelPrinterId : null,
                LabelPrinterName = keep(p.LabelPrinterId) ? p.LabelPrinterName : null,
                CategoryLabelPrinterId = keep(p.CategoryLabelPrinterId) ? p.CategoryLabelPrinterId : null,
                CategoryLabelPrinterName = keep(p.CategoryLabelPrinterId) ? p.CategoryLabelPrinterName : null,
            }).ToList();
        }

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, items, forLabel }));
    }

    [HttpPut("product-assignment/categories/{id:guid}")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> SetProductAssignmentCategoryPrinter(
        Guid id, [FromBody] ProductPrinterSetDto dto)
    {
        if (dto == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu dữ liệu"));

        var storeId = RequiredStoreId;
        var cat = await db.PosProductCategories.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (cat == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy nhóm hàng"));

        var forLabel = dto.ForLabel == true;
        if (dto.PrinterId.HasValue)
        {
            var entity = await db.PosStorePrinters.AsNoTracking()
                .FirstOrDefaultAsync(p => p.Id == dto.PrinterId && p.StoreId == storeId && p.Deleted == null && p.IsActive);
            if (entity == null)
                return BadRequest(AppResponse<object>.Fail("Máy in không hợp lệ"));
            if (entity.IsDeviceLocal)
            {
                var twin = await FindCloudTwinOfAsync(entity);
                if (twin != null)
                {
                    dto.PrinterId = twin.Id;
                    entity = twin;
                }
            }
            forLabel = PosPrinterKind.IsLabelBrand(entity.PrinterBrand);
        }

        if (forLabel)
        {
            var previous = cat.DefaultLabelPrinterId;
            cat.DefaultLabelPrinterId = dto.PrinterId;
            cat.UpdatedAt = DateTime.UtcNow;
            cat.UpdatedBy = CurrentUserEmail;
            var applied = await PropagateCategoryPrinterToProductsAsync(
                storeId, id, previous, dto.PrinterId, includeChildCategories: true, forLabel: true);
            await db.SaveChangesAsync();
            return Ok(AppResponse<object>.Success(new
            {
                forLabel = true,
                printerId = cat.DefaultLabelPrinterId,
                appliedProducts = applied,
            }));
        }
        else
        {
            var previousPrinterId = cat.DefaultPrinterId;
            cat.DefaultPrinterId = dto.PrinterId;
            cat.UpdatedAt = DateTime.UtcNow;
            cat.UpdatedBy = CurrentUserEmail;
            var applied = await PropagateCategoryPrinterToProductsAsync(
                storeId, id, previousPrinterId, dto.PrinterId, includeChildCategories: true, forLabel: false);
            await db.SaveChangesAsync();
            return Ok(AppResponse<object>.Success(new
            {
                forLabel = false,
                printerId = cat.DefaultPrinterId,
                appliedProducts = applied,
            }));
        }
    }

    [HttpPost("product-assignment/categories/{id:guid}/apply")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> ApplyProductAssignmentCategoryPrinter(
        Guid id, [FromBody] ProductPrinterApplyDto dto)
    {
        var storeId = RequiredStoreId;
        var cat = await db.PosProductCategories.AsNoTracking()
            .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
        if (cat == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy nhóm hàng"));
        if (!cat.DefaultPrinterId.HasValue && !cat.DefaultLabelPrinterId.HasValue)
            return BadRequest(AppResponse<object>.Fail("Nhóm hàng chưa gán máy in"));

        var appliedKitchen = 0;
        var appliedLabel = 0;
        if (cat.DefaultPrinterId.HasValue)
        {
            appliedKitchen = await PropagateCategoryPrinterToProductsAsync(
                storeId, id, null, cat.DefaultPrinterId,
                includeChildCategories: dto.IncludeChildCategories,
                overwriteExisting: dto.OverwriteExisting,
                forLabel: false);
        }
        if (cat.DefaultLabelPrinterId.HasValue)
        {
            appliedLabel = await PropagateCategoryPrinterToProductsAsync(
                storeId, id, null, cat.DefaultLabelPrinterId,
                includeChildCategories: dto.IncludeChildCategories,
                overwriteExisting: dto.OverwriteExisting,
                forLabel: true);
        }

        await db.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new
        {
            updated = appliedKitchen + appliedLabel,
            kitchen = appliedKitchen,
            label = appliedLabel,
        }));
    }

    [HttpPut("product-assignment/products/{id:guid}")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> SetProductAssignmentProductPrinter(
        Guid id, [FromBody] ProductPrinterSetDto dto)
    {
        var storeId = RequiredStoreId;
        if (dto == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu dữ liệu"));

        var product = await db.PosProducts.AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (product == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa"));

        var forLabel = dto.ForLabel == true;
        if (dto.PrinterId.HasValue)
        {
            var entity = await db.PosStorePrinters.AsNoTracking()
                .FirstOrDefaultAsync(p => p.Id == dto.PrinterId && p.StoreId == storeId && p.Deleted == null && p.IsActive);
            if (entity == null)
                return BadRequest(AppResponse<object>.Fail("Máy in không hợp lệ"));
            if (entity.IsDeviceLocal)
            {
                var twin = await FindCloudTwinOfAsync(entity);
                if (twin != null)
                {
                    dto.PrinterId = twin.Id;
                    entity = twin;
                }
            }
            forLabel = PosPrinterKind.IsLabelBrand(entity.PrinterBrand);
        }

        if (forLabel)
            product.DefaultLabelPrinterId = dto.PrinterId;
        else
            product.DefaultPrinterId = dto.PrinterId;
        product.UpdatedAt = DateTime.UtcNow;
        product.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { forLabel }));
    }

    async Task<int> PropagateCategoryPrinterToProductsAsync(
        Guid storeId,
        Guid categoryId,
        Guid? previousCategoryPrinterId,
        Guid? newCategoryPrinterId,
        bool includeChildCategories = true,
        bool overwriteExisting = false,
        bool forLabel = false)
    {
        var categoryIds = new List<Guid> { categoryId };
        if (includeChildCategories)
            categoryIds.AddRange(await GetProductAssignmentDescendantCategoryIdsAsync(storeId, categoryId,
                forLabel ? c => c.DefaultLabelPrinterId != null : c => c.DefaultPrinterId != null));

        var products = await db.PosProducts.AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive &&
                        p.CategoryId != null && categoryIds.Contains(p.CategoryId.Value))
            .ToListAsync();

        var updated = 0;
        foreach (var p in products)
        {
            if (forLabel)
            {
                if (overwriteExisting)
                {
                    if (p.DefaultLabelPrinterId == newCategoryPrinterId) continue;
                    p.DefaultLabelPrinterId = newCategoryPrinterId;
                }
                else if (p.DefaultLabelPrinterId == null ||
                         (previousCategoryPrinterId.HasValue &&
                          p.DefaultLabelPrinterId == previousCategoryPrinterId))
                {
                    p.DefaultLabelPrinterId = newCategoryPrinterId;
                }
                else continue;
            }
            else
            {
                if (overwriteExisting)
                {
                    if (p.DefaultPrinterId == newCategoryPrinterId) continue;
                    p.DefaultPrinterId = newCategoryPrinterId;
                }
                else if (p.DefaultPrinterId == null ||
                         (previousCategoryPrinterId.HasValue &&
                          p.DefaultPrinterId == previousCategoryPrinterId))
                {
                    p.DefaultPrinterId = newCategoryPrinterId;
                }
                else continue;
            }

            p.UpdatedAt = DateTime.UtcNow;
            p.UpdatedBy = CurrentUserEmail;
            updated++;
        }

        return updated;
    }

    /// <param name="hasOwnPrinter">Nhóm con có máy in riêng → bỏ qua cả nhánh đó (trước đây gán nhóm cha «Đồ uống» = Bếp
    /// ghi đè món trống của nhóm con «Bia» đang gán Bar → bia in ra Bếp).</param>
    async Task<List<Guid>> GetProductAssignmentDescendantCategoryIdsAsync(Guid storeId, Guid parentId,
        Func<ZKTecoADMS.Domain.Entities.PosProductCategory, bool>? hasOwnPrinter = null)
    {
        var all = await db.PosProductCategories.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null)
            .ToListAsync();

        var result = new List<Guid>();
        void Walk(Guid pid)
        {
            foreach (var c in all.Where(x => x.ParentId == pid))
            {
                if (hasOwnPrinter != null && hasOwnPrinter(c)) continue;
                result.Add(c.Id);
                Walk(c.Id);
            }
        }
        Walk(parentId);
        return result;
    }
}
