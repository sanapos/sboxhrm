using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/printers")]
[Authorize]
public partial class PosPrintersController(
    ZKTecoDbContext db,
    IPosPrintDispatchService dispatch,
    ILogger<PosPrintersController> logger) : AuthenticatedControllerBase
{
    public record PrinterDto(
        Guid Id, string Name, string ConnectionType, string? PrinterBrand, string PaperSize,
        string? TextMode, string? BluetoothAddress, string? BluetoothName,
        string? LanHost, int LanPort, string? UsbDeviceName,
        int FeedBeforeCut, bool PartialCut, bool OpenCashDrawer, bool OpenDrawerCashOnly,
        bool BeepOnPrint, bool IsDefault, bool RequiresAgent,
        bool IsDeviceLocal, string? OwnerDeviceId,
        string HealthStatus, DateTime? LastSeenAt, string? LastErrorMessage,
        int SortOrder, bool IsActive, List<string> DocumentTypes, int DefaultCopies,
        bool CutPerItem, int CashDrawerPin = 0, bool KitchenCopyAll = false,
        Guid? SharedFromPrinterId = null,
        /// <summary>Chi nhánh đặt máy (null = dùng chung mọi chi nhánh).</summary>
        Guid? BranchId = null,
        string? BranchName = null,
        /// <summary>Mã máy in (KitchenA … StampD) — đặt tường minh hoặc suy từ tên «Máy in báo bếp A».</summary>
        string? SlotCode = null,
        /// <summary>Máy chi nhánh KHÁC cùng mã: món gán máy đó in ra máy này khi bán ở chi nhánh này.</summary>
        List<Guid>? AliasPrinterIds = null);

    /// <summary>
    /// Trường null (app cũ / màn không có ô đó) = giữ giá trị đang lưu khi sửa; tạo mới thì lấy mặc định.
    /// Trước đây thiếu trường là ghi đè: «in đủ món mỗi phiếu», chân két, cắt từng món về tắt, mất máy mặc định.
    /// </summary>
    public record PrinterSaveDto(
        string Name,
        PosPrinterConnectionType ConnectionType,
        string? PrinterBrand,
        string PaperSize,
        string? TextMode,
        string? BluetoothAddress,
        string? BluetoothName,
        string? LanHost,
        int LanPort,
        string? UsbDeviceName,
        int FeedBeforeCut,
        bool PartialCut,
        bool? OpenCashDrawer,
        bool? OpenDrawerCashOnly,
        bool? BeepOnPrint,
        bool? IsDefault,
        int? SortOrder,
        bool? IsActive,
        bool? CutPerItem,
        int? CashDrawerPin = null,
        bool? KitchenCopyAll = null,
        /// <summary>Máy in tích hợp (Sunmi / iMin): mã thiết bị chứa máy in — mỗi thiết bị một máy riêng.</summary>
        string? OwnerDeviceId = null,
        /// <summary>null = giữ nguyên; "" = dùng chung mọi chi nhánh; "&lt;guid&gt;" = chỉ chi nhánh đó.</summary>
        string? BranchScope = null,
        /// <summary>null = giữ nguyên; "" = bỏ mã; KitchenA … StampD (hoặc «Bếp A», «Tem C» …) = đặt mã.</summary>
        string? SlotCode = null);

    /// <summary>Đồng bộ máy in nội bộ từ thiết bị POS → danh sách cửa hàng (để gán món).</summary>
    public record DeviceLocalPrinterUpsertDto(
        Guid? Id,
        string OwnerDeviceId,
        string Name,
        PosPrinterConnectionType ConnectionType,
        string? PrinterBrand,
        string PaperSize,
        string? TextMode,
        string? BluetoothAddress,
        string? BluetoothName,
        string? LanHost,
        int LanPort,
        string? UsbDeviceName,
        int FeedBeforeCut,
        bool PartialCut,
        bool? OpenCashDrawer,
        bool? OpenDrawerCashOnly,
        bool? BeepOnPrint,
        bool IsActive,
        List<string>? DocumentTypes,
        bool? CutPerItem,
        int? CashDrawerPin = null);

    public record RouteDto(string DocumentType, Guid PrinterId, int DefaultCopies);

    /// <param name="PrinterIds">
    /// Máy in đang hiện trên màn (phạm vi lưu): chỉ vai trò của các máy này được thay theo danh sách Routes.
    /// Vai trò máy khác (vd máy nội bộ thiết bị khác vừa đăng ký sau khi màn tải) giữ nguyên.
    /// </param>
    public record RoutesBulkDto(List<RouteDto> Routes, List<Guid>? PrinterIds = null);

    [HttpGet]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> List([FromQuery] bool allBranches = false)
    {
        var storeId = RequiredStoreId;
        await dispatch.EnsureDefaultRoutesAsync(storeId);
        // Không chạy orphan cleanup trên GET list — unshare→reshare tạo twin mới
        // rồi refreshConfig gọi List → cleanup xóa twin trước khi heartbeat gắn chip.

        var allPrinters = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null)
            .OrderBy(p => p.SortOrder).ThenBy(p => p.Name)
            .ToListAsync();
        var printers = FilterByBranch(allPrinters, allBranches);

        var routes = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive)
            .ToListAsync();

        var items = printers.Select(p =>
        {
            var types = routes.Where(r => r.PrinterId == p.Id).Select(r => r.DocumentType.ToString()).ToList();
            var copies = routes.FirstOrDefault(r => r.PrinterId == p.Id)?.DefaultCopies ?? 1;
            return ToDto(p, types, copies);
        }).ToList();
        items = await WithBranchInfoAsync(storeId, items, allPrinters);

        return Ok(AppResponse<object>.Success(items));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Get(Guid id)
    {
        var storeId = RequiredStoreId;
        var p = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (p == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy máy in"));

        var routes = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .Where(r => r.PrinterId == id && r.Deleted == null).ToListAsync();

        return Ok(AppResponse<object>.Success(ToDto(p,
            routes.Select(r => r.DocumentType.ToString()).ToList(),
            routes.FirstOrDefault()?.DefaultCopies ?? 1)));
    }

    /// <summary>
    /// «VID:PID:serial» của USB — bỏ /dev/bus/usb/… vì đổi mỗi lần cắm lại.
    /// </summary>
    static string UsbIdentity(string? raw)
    {
        var t = (raw ?? "").Trim();
        if (t.Length == 0) return "";
        var pipe = t.IndexOf('|');
        return (pipe > 0 ? t[..pipe] : t).ToLowerInvariant();
    }

    static bool SamePhysicalPort(PosStorePrinter a, PosStorePrinter b)
    {
        if (a.ConnectionType != b.ConnectionType) return false;
        switch (a.ConnectionType)
        {
            case PosPrinterConnectionType.Usb:
                var ua = UsbIdentity(a.UsbDeviceName);
                var ub = UsbIdentity(b.UsbDeviceName);
                return ua.Length > 0 && ub.Length > 0 && ua == ub;
            case PosPrinterConnectionType.Lan:
                return string.Equals((a.LanHost ?? "").Trim(), (b.LanHost ?? "").Trim(),
                           StringComparison.OrdinalIgnoreCase)
                       && a.LanPort == b.LanPort;
            case PosPrinterConnectionType.Bluetooth:
                return string.Equals((a.BluetoothAddress ?? "").Trim(),
                    (b.BluetoothAddress ?? "").Trim(), StringComparison.OrdinalIgnoreCase);
            case PosPrinterConnectionType.Sunmi:
            case PosPrinterConnectionType.Imin:
                // Máy in tích hợp: mỗi thiết bị một máy — chỉ «cùng máy» khi cùng thiết bị.
                return SameOwnerDevice(a.OwnerDeviceId, b.OwnerDeviceId);
            default:
                return false;
        }
    }

    static bool IsBuiltInPrinter(PosPrinterConnectionType t) =>
        t is PosPrinterConnectionType.Sunmi or PosPrinterConnectionType.Imin;

    static bool SameOwnerDevice(string? a, string? b)
    {
        var x = (a ?? "").Trim();
        var y = (b ?? "").Trim();
        return x.Length > 0 && string.Equals(x, y, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Bản cloud cùng cổng với máy nội bộ — gán món/A7 dùng ID này.</summary>
    async Task<PosStorePrinter?> FindCloudTwinOfAsync(PosStorePrinter local)
    {
        if (!local.IsDeviceLocal) return null;
        var candidates = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == local.StoreId && p.Deleted == null
                && p.IsActive && !p.IsDeviceLocal
                && p.ConnectionType == local.ConnectionType)
            .ToListAsync();
        // Bản «In hộ» tạo từ chính máy nội bộ này — liên kết tường minh, không cần đoán.
        var linked = candidates.FirstOrDefault(p => p.SharedFromPrinterId == local.Id);
        if (linked != null) return linked;
        var hit = candidates.FirstOrDefault(p => SamePhysicalPort(local, p));
        // Máy in tích hợp cùng tên trên mọi thiết bị («Máy in Sunmi (máy này)») — không ghép theo tên.
        if (hit != null || IsBuiltInPrinter(local.ConnectionType)) return hit;
        return candidates.FirstOrDefault(p =>
            string.Equals(p.Name.Trim(), local.Name.Trim(), StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>
    /// Máy in cloud đã có cùng cổng vật lý. Cắm lại USB làm đổi đường dẫn bus
    /// nên app từng tạo thêm bản ghi trùng tên: chip Agent trỏ bản cũ, món gán
    /// bản mới → job Queued tới hết hạn, không ra phiếu. Tái dùng bản ghi cũ.
    /// </summary>
    async Task<PosStorePrinter?> FindSamePhysicalPrinterAsync(
        Guid storeId, PrinterSaveDto dto)
    {
        // AsTracking: caller ghi đè bản ghi tìm được rồi SaveChanges.
        var candidates = await db.PosStorePrinters.AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null
                && !p.IsDeviceLocal && p.ConnectionType == dto.ConnectionType)
            .ToListAsync();

        PosStorePrinter? Match(IEnumerable<PosStorePrinter> list)
        {
            switch (dto.ConnectionType)
            {
                case PosPrinterConnectionType.Usb:
                    var usb = UsbIdentity(dto.UsbDeviceName);
                    if (usb.Length == 0) return null;
                    return list.FirstOrDefault(p => UsbIdentity(p.UsbDeviceName) == usb);
                case PosPrinterConnectionType.Lan:
                    var host = (dto.LanHost ?? "").Trim();
                    if (host.Length == 0) return null;
                    return list.FirstOrDefault(p =>
                        string.Equals((p.LanHost ?? "").Trim(), host, StringComparison.OrdinalIgnoreCase)
                        && p.LanPort == dto.LanPort);
                case PosPrinterConnectionType.Bluetooth:
                    var bt = (dto.BluetoothAddress ?? "").Trim();
                    if (bt.Length == 0) return null;
                    return list.FirstOrDefault(p =>
                        string.Equals((p.BluetoothAddress ?? "").Trim(), bt, StringComparison.OrdinalIgnoreCase));
                case PosPrinterConnectionType.Sunmi:
                case PosPrinterConnectionType.Imin:
                    // Trước đây lấy máy đầu tiên → máy in trong của mọi thiết bị gộp thành MỘT bản ghi cloud
                    // (chip Agent / gán món của thiết bị này in ra thiết bị khác). Không biết thiết bị → tạo mới.
                    return list.FirstOrDefault(p => SameOwnerDevice(p.OwnerDeviceId, dto.OwnerDeviceId));
                default:
                    return null;
            }
        }

        var hit = Match(candidates);
        if (hit != null) return hit;

        // Unshare soft-delete twin → reshare phải revive cùng GUID (tránh chip Agent stale + orphan cleanup).
        var softDeleted = await db.PosStorePrinters.IgnoreQueryFilters().AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted != null
                && !p.IsDeviceLocal && p.ConnectionType == dto.ConnectionType)
            .OrderByDescending(p => p.Deleted)
            .ToListAsync();
        hit = Match(softDeleted);
        if (hit == null) return null;
        hit.Deleted = null;
        hit.DeletedBy = null;
        hit.IsActive = true;
        hit.RequiresAgent = true;
        hit.UpdatedAt = DateTime.UtcNow;
        return hit;
    }

    [HttpPost]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> Create([FromBody] PrinterSaveDto dto)
    {
        var storeId = RequiredStoreId;
        if (dto.IsDefault == true)
            await ClearDefaultAsync(storeId);

        var existing = await FindSamePhysicalPrinterAsync(storeId, dto);
        if (existing != null)
        {
            // Cùng IP:cổng / USB / BT = cùng một máy in thật → cập nhật máy đó (không tạo bản trùng).
            // GIỮ tên + «máy mặc định» + thứ tự của máy sẵn có: trước đây đổi tên âm thầm (VD «Bếp» thành
            // «Quầy bar», món gán bếp in ra tên mới) và app gửi isDefault:false làm mất máy in mặc định.
            var oldName = existing.Name;
            var wasDeleted = existing.Deleted != null;
            if (await DenyBranchEditAsync(existing) is { } denyExisting) return denyExisting;
            var oldCodeExisting = PosPrinterSlots.CodeOf(existing.SlotCode, existing.Name);
            if (await ApplyBranchSlotAsync(existing, dto, isNew: false) is { } badExisting)
                return BadRequest(AppResponse<object>.Fail(badExisting));
            ApplySave(existing, dto with
            {
                // Máy đã xóa được khôi phục thì nhận tên mới người dùng vừa đặt.
                Name = wasDeleted ? dto.Name : oldName,
                IsDefault = dto.IsDefault == true ? true : null,
                SortOrder = null,
            }, CurrentUserId.ToString());
            await db.SaveChangesAsync();
            await AfterSlotSaveAsync(existing, oldCodeExisting);
            await dispatch.EnsureDefaultRoutesAsync(storeId);

            var types = await db.PosPrinterDocumentRoutes.AsNoTracking()
                .Where(r => r.PrinterId == existing.Id && r.Deleted == null && r.IsActive)
                .Select(r => r.DocumentType.ToString())
                .ToListAsync();
            var requestedName = (dto.Name ?? "").Trim();
            var mergeMsg = wasDeleted
                ? $"Khôi phục máy in đã xóa cùng địa chỉ (trước đây tên «{oldName}»)."
                : string.Equals(oldName, requestedName, StringComparison.OrdinalIgnoreCase) || requestedName.Length == 0
                    ? $"Máy in «{oldName}» đã có cùng địa chỉ — đã cập nhật thiết lập."
                    : $"Trùng địa chỉ với máy in «{oldName}» — đã cập nhật máy này (giữ tên «{oldName}») thay vì tạo máy mới. Một máy in thật có thể nhận cả món bếp và bar: gán thêm món vào máy này.";
            return Ok(AppResponse<object>.Create(true, ToDto(existing, types, 1), [mergeMsg]));
        }

        var entity = MapNew(dto, storeId, CurrentUserId.ToString());
        if (await ApplyBranchSlotAsync(entity, dto, isNew: true) is { } bad)
            return BadRequest(AppResponse<object>.Fail(bad));
        db.PosStorePrinters.Add(entity);
        await db.SaveChangesAsync();
        await AfterSlotSaveAsync(entity, null);
        await dispatch.EnsureDefaultRoutesAsync(storeId);

        return Ok(AppResponse<object>.Success(ToDto(entity, [], 1)));
    }

    [HttpPut("{id:guid}")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> Update(Guid id, [FromBody] PrinterSaveDto dto)
    {
        var storeId = RequiredStoreId;
        // AsTracking bắt buộc: DbContext chạy NoTracking toàn cục nên thiếu nó là
        // SaveChanges không ghi gì — sửa tên/IP/khổ giấy báo OK mà không lưu.
        var entity = await db.PosStorePrinters.AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy máy in"));
        if (await DenyBranchEditAsync(entity) is { } deny) return deny;

        if (dto.IsDefault == true && !entity.IsDefault)
            await ClearDefaultAsync(storeId);

        var wasActive = entity.IsActive;
        var oldCode = PosPrinterSlots.CodeOf(entity.SlotCode, entity.Name);
        if (await ApplyBranchSlotAsync(entity, dto, isNew: false) is { } bad)
            return BadRequest(AppResponse<object>.Fail(bad));
        ApplySave(entity, dto, CurrentUserId.ToString());
        await db.SaveChangesAsync();
        await AfterSlotSaveAsync(entity, oldCode);
        await dispatch.EnsureDefaultRoutesAsync(storeId);

        // Tắt «Hoạt động» làm máy in biến mất khỏi cấu hình app, nhưng gán SP
        // vẫn trỏ vào đó: món ra lệnh in cho một máy không tồn tại, chỉ rơi vào
        // hàng chờ chứ không ai in. Gỡ gán như khi xóa máy để món về máy mặc định.
        if (wasActive && !entity.IsActive)
            await ClearProductAssignmentsAsync(storeId, id);

        var routes = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .Where(r => r.PrinterId == id && r.Deleted == null).ToListAsync();

        return Ok(AppResponse<object>.Success(ToDto(entity,
            routes.Select(r => r.DocumentType.ToString()).ToList(),
            routes.FirstOrDefault()?.DefaultCopies ?? 1)));
    }

    [HttpDelete("{id:guid}")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> Delete(Guid id)
    {
        var storeId = RequiredStoreId;
        var now = DateTime.UtcNow;
        var by = CurrentUserId.ToString();
        var target = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (target != null && await DenyBranchEditAsync(target) is { } deny) return deny;

        // ExecuteUpdate + IgnoreQueryFilters — tránh soft-delete filter / tracker
        // khiến SaveChanges không ghi Deleted (list vẫn còn máy sau khi báo OK).
        var affected = await db.PosStorePrinters
            .IgnoreQueryFilters()
            .Where(p => p.Id == id && p.StoreId == storeId && p.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.Deleted, now)
                .SetProperty(p => p.DeletedBy, by)
                .SetProperty(p => p.IsActive, false)
                .SetProperty(p => p.IsDefault, false)
                .SetProperty(p => p.UpdatedAt, now)
                .SetProperty(p => p.UpdatedBy, by));

        if (affected == 0)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy máy in"));
        var printerName = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.Id == id).Select(p => p.Name).FirstOrDefaultAsync();
        ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Deleted(HttpContext, "PosStorePrinter", id, printerName);

        // Lệnh chưa in của máy vừa xóa → hủy (trước đây nằm «Chờ in» mãi → phiếu treo không bao giờ hết).
        var cancelledJobIds = await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.PrinterId == id && j.StoreId == storeId && j.Deleted == null
                && (j.Status == PosPrintJobStatus.Queued || j.Status == PosPrintJobStatus.Claimed))
            .Select(j => j.Id)
            .ToListAsync();
        await db.PosPrintJobs
            .Where(j => cancelledJobIds.Contains(j.Id)
                && (j.Status == PosPrintJobStatus.Queued || j.Status == PosPrintJobStatus.Claimed))
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, "PRINTER_DELETED")
                .SetProperty(j => j.ErrorMessage, "Máy in đã bị xóa")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, now));
        // Phiếu bếp máy chủ tự gửi (QR / online) vừa bị hủy theo máy in: trả món về «chưa báo bếp» và báo máy bán.
        // Trước đây món vẫn hiện «đã báo» dù phiếu không bao giờ in.
        try
        {
            await dispatch.RevertUnprintedKitchenAsync(cancelledJobIds);
        }
        catch
        {
            // Không trả được món không làm hỏng việc xóa máy in.
        }

        // Gỡ route chứng từ gắn máy.
        await db.PosPrinterDocumentRoutes
            .IgnoreQueryFilters()
            .Where(r => r.PrinterId == id && r.StoreId == storeId && r.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(x => x.Deleted, now)
                .SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.IsActive, false)
                .SetProperty(x => x.UpdatedAt, now)
                .SetProperty(x => x.UpdatedBy, by));

        await ClearProductAssignmentsAsync(storeId, id);
        await PrunePrinterIdFromAgentsAsync(storeId, id);

        // Detach tracker — tránh query sau vẫn «nhìn» entity cũ.
        foreach (var entry in db.ChangeTracker.Entries<PosStorePrinter>()
                     .Where(e => e.Entity.Id == id).ToList())
            entry.State = EntityState.Detached;

        await dispatch.EnsureDefaultRoutesAsync(storeId);
        return Ok(AppResponse<object>.Success(true));
    }

    /// <summary>Gỡ printerId khỏi AssignedPrinterIdsJson mọi Agent cửa hàng (sau unshare/xóa).</summary>
    async Task PrunePrinterIdFromAgentsAsync(Guid storeId, Guid printerId)
    {
        var agents = await db.PosPrintAgents.AsTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null)
            .ToListAsync();
        foreach (var a in agents)
        {
            var ids = ParsePrinterIdsJson(a.AssignedPrinterIdsJson);
            if (!ids.Remove(printerId)) continue;
            a.AssignedPrinterIdsJson = System.Text.Json.JsonSerializer.Serialize(ids);
            a.UpdatedAt = DateTime.UtcNow;
        }
        if (agents.Count > 0)
            await db.SaveChangesAsync();
    }

    static HashSet<Guid> ParsePrinterIdsJson(string? json)
    {
        var ids = new HashSet<Guid>();
        if (string.IsNullOrWhiteSpace(json)) return ids;
        try
        {
            foreach (var id in System.Text.Json.JsonSerializer.Deserialize<List<Guid>>(json) ?? [])
                ids.Add(id);
        }
        catch { /* ignore */ }
        return ids;
    }

    /// <summary>
    /// Bỏ gán DefaultPrinter / DefaultLabelPrinter trên SP + nhóm hàng khi máy in
    /// không còn phục vụ được (xóa hoặc tắt hoạt động). Còn gán thì phiếu bếp/tem
    /// của các món đó chạy vào một máy app không thấy — chỉ nằm hàng chờ.
    /// </summary>
    async Task ClearProductAssignmentsAsync(Guid storeId, Guid printerId)
    {
        var now = DateTime.UtcNow;

        await db.PosProducts
            .IgnoreQueryFilters()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.DefaultPrinterId == printerId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.DefaultPrinterId, (Guid?)null)
                .SetProperty(p => p.UpdatedAt, now));

        await db.PosProducts
            .IgnoreQueryFilters()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.DefaultLabelPrinterId == printerId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.DefaultLabelPrinterId, (Guid?)null)
                .SetProperty(p => p.UpdatedAt, now));

        await db.PosProductCategories
            .IgnoreQueryFilters()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.DefaultPrinterId == printerId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(c => c.DefaultPrinterId, (Guid?)null)
                .SetProperty(c => c.UpdatedAt, now));

        await db.PosProductCategories
            .IgnoreQueryFilters()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.DefaultLabelPrinterId == printerId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(c => c.DefaultLabelPrinterId, (Guid?)null)
                .SetProperty(c => c.UpdatedAt, now));
    }

    [HttpGet("routes")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetRoutes()
    {
        var storeId = RequiredStoreId;
        await dispatch.EnsureDefaultRoutesAsync(storeId);

        var routes = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive)
            .Select(r => new RouteDto(r.DocumentType.ToString(), r.PrinterId, r.DefaultCopies))
            .ToListAsync();

        return Ok(AppResponse<object>.Success(routes));
    }

    [HttpPut("routes")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> SaveRoutes([FromBody] RoutesBulkDto dto)
    {
        var storeId = RequiredStoreId;
        var incomingRoutes = dto.Routes ?? [];
        var printerIds = incomingRoutes.Select(r => r.PrinterId).Distinct().ToList();
        var validPrinters = await db.PosStorePrinters
            .Where(p => printerIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .Select(p => p.Id).ToListAsync();
        var scope = await RouteSaveScopeAsync(storeId, dto, printerIds);

        // Unique (StoreId, DocumentType, PrinterId) gồm cả bản soft-delete.
        // Bỏ tick Hóa đơn / Cuối ngày rồi tick lại → INSERT trùng 23505
        // → client «Không lưu được vai trò».
        var existing = await db.PosPrinterDocumentRoutes.AsTracking()
            .IgnoreQueryFilters()
            .Where(r => r.StoreId == storeId)
            .ToListAsync();

        var incoming = new HashSet<(PosPrintDocumentType DocumentType, Guid PrinterId)>();
        var now = DateTime.UtcNow;
        var by = CurrentUserId.ToString();
        foreach (var r in incomingRoutes)
        {
            if (!validPrinters.Contains(r.PrinterId)) continue;
            if (!Enum.TryParse<PosPrintDocumentType>(r.DocumentType, true, out var dt)) continue;

            incoming.Add((dt, r.PrinterId));
            var row = existing.FirstOrDefault(x => x.DocumentType == dt && x.PrinterId == r.PrinterId);
            if (row == null)
            {
                var created = new PosPrinterDocumentRoute
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    PrinterId = r.PrinterId,
                    DocumentType = dt,
                    DefaultCopies = Math.Clamp(r.DefaultCopies, 1, 10),
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = by,
                };
                db.PosPrinterDocumentRoutes.Add(created);
                existing.Add(created);
            }
            else
            {
                row.Deleted = null;
                row.DeletedBy = null;
                row.DefaultCopies = Math.Clamp(r.DefaultCopies, 1, 10);
                row.IsActive = true;
                row.UpdatedAt = now;
                row.UpdatedBy = by;
            }
        }

        foreach (var row in existing)
        {
            if (row.Deleted != null) continue;
            if (incoming.Contains((row.DocumentType, row.PrinterId))) continue;
            // Máy ngoài phạm vi màn đang lưu → không đụng (vai trò máy nội bộ thiết bị khác vừa đăng ký
            // sau khi màn tải từng bị xóa sạch: phiếu bếp của máy đó ngừng in).
            if (!scope.Contains(row.PrinterId)) continue;
            row.Deleted = now;
            row.DeletedBy = by;
            row.IsActive = false;
            row.UpdatedAt = now;
            row.UpdatedBy = by;
        }

        try
        {
            await db.SaveChangesAsync();
        }
        catch (DbUpdateException ex) when (IsRouteUniqueViolation(ex))
        {
            logger.LogWarning(ex,
                "Không lưu được vai trò máy in cửa hàng {StoreId}", storeId);
            return Conflict(AppResponse<object>.Fail(RouteConflictReason(ex)));
        }
        return Ok(AppResponse<object>.Success(true));
    }

    /// <summary>
    /// Máy được phép bị gỡ vai trò trong lần lưu này: app mới gửi PrinterIds (máy đang hiện trên màn) → các máy
    /// đó + máy có trong Routes. App cũ (không gửi) → máy cloud + máy nội bộ có trong Routes: vai trò máy nội bộ
    /// do chính thiết bị sở hữu đồng bộ (device-local), app cũ không biết máy nội bộ đăng ký sau khi tải màn.
    /// </summary>
    async Task<HashSet<Guid>> RouteSaveScopeAsync(Guid storeId, RoutesBulkDto dto, List<Guid> routePrinterIds)
    {
        var scope = new HashSet<Guid>(routePrinterIds);
        if (dto.PrinterIds != null)
        {
            scope.UnionWith(dto.PrinterIds);
            return scope;
        }
        var cloudIds = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.StoreId == storeId && !p.IsDeviceLocal)
            .Select(p => p.Id)
            .ToListAsync();
        scope.UnionWith(cloudIds);
        return scope;
    }

    /// Lưu vai trò chứng từ; đụng chỉ mục duy nhất thì dọn dòng vai trò CHẾT đang giữ chỗ rồi
    /// lưu lại một lần.
    /// Chỉ mục duy nhất của "PosPrinterDocumentRoutes" tính cả dòng đã xóa mềm, nên vai trò của
    /// một máy in ĐÃ BỎ vẫn chiếm chỗ; DB chưa chạy scripts/add_pos_print_multi_route.sql thì chỉ
    /// mục còn là (StoreId, DocumentType) — giữ chỗ cho cả cửa hàng. Gặp hai trường hợp đó, người
    /// dùng tick «Báo bếp» cho máy in nội bộ là 409 mãi không lưu được (máy POS Sunmi/iMin tự nhận
    /// vai báo bếp cũng vậy).
    /// Dòng chặn là vai trò máy in ĐANG DÙNG thì không đụng vào — trả 409 kèm lý do.
    /// Trả null nếu lưu được, ngược lại là câu báo cho người dùng.
    async Task<string?> SaveRoutesWithRecoveryAsync(
        Guid storeId,
        Guid printerId,
        HashSet<PosPrintDocumentType> wanted,
        DateTime now,
        string by)
    {
        string reason;
        try
        {
            await db.SaveChangesAsync();
            return null;
        }
        catch (DbUpdateException ex) when (IsRouteUniqueViolation(ex))
        {
            reason = RouteConflictReason(ex);
            logger.LogWarning(ex,
                "Vai trò máy in {PrinterId} (cửa hàng {StoreId}) đụng chỉ mục duy nhất {Constraint} — dọn dòng chết rồi thử lại",
                printerId, storeId, ConstraintNameOf(ex) ?? "?");
        }

        // Chính các dòng vừa Add gây 23505 — bỏ theo dõi để truy vấn lại sạch.
        foreach (var e in db.ChangeTracker.Entries<PosPrinterDocumentRoute>()
                     .Where(x => x.State == EntityState.Added)
                     .ToList())
        {
            e.State = EntityState.Detached;
        }

        var rows = await db.PosPrinterDocumentRoutes
            .AsTracking()
            .IgnoreQueryFilters()
            .Where(r => r.StoreId == storeId && wanted.Contains(r.DocumentType))
            .ToListAsync();

        var dead = rows
            .Where(r => r.PrinterId != printerId && (r.Deleted != null || !r.IsActive))
            .ToList();
        if (dead.Count == 0) return reason;
        db.PosPrinterDocumentRoutes.RemoveRange(dead);
        logger.LogWarning(
            "Dọn {Count} dòng vai trò chết của máy in đã bỏ (cửa hàng {StoreId}) để máy {PrinterId} nhận vai trò",
            dead.Count, storeId, printerId);

        // Xóa phải xong HẲN trước khi chèn: gộp cùng một SaveChanges thì Postgres có thể chạy
        // INSERT trước DELETE và lại 23505, dọn xong vẫn 409.
        await db.SaveChangesAsync();

        var mine = rows.Where(r => r.PrinterId == printerId).Select(r => r.DocumentType).ToHashSet();
        foreach (var dt in wanted.Where(d => !mine.Contains(d)))
        {
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                PrinterId = printerId,
                DocumentType = dt,
                DefaultCopies = 1,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = by,
            });
        }

        try
        {
            await db.SaveChangesAsync();
            return null;
        }
        catch (DbUpdateException ex) when (IsRouteUniqueViolation(ex))
        {
            logger.LogWarning(ex,
                "Dọn dòng chết rồi vẫn không lưu được vai trò máy in {PrinterId} (cửa hàng {StoreId})",
                printerId, storeId);
            return RouteConflictReason(ex);
        }
    }

    /// Constraint/chỉ mục đời cũ: MỘT loại chứng từ chỉ được một máy in trong cả cửa hàng.
    /// Máy chủ chưa chạy scripts/add_pos_print_multi_route.sql thì nó còn nguyên, nên gán vai trò
    /// cho máy in thứ hai là 23505 — người dùng bấm Lưu bao nhiêu lần cũng 409, không phải đụng
    /// tạm thời. Gặp thật trên sboxpos.com ngày 24/11/2026 (máy in trong của V2s xin vai Báo bếp).
    const string LegacySingleRouteConstraint = "PosPrinterDocumentRoutes_StoreId_DocumentType_key";
    const string LegacySingleRouteIndex = "IX_PosPrinterDocumentRoutes_StoreId_DocumentType";

    const string RouteConflictMessage = "Vai trò máy in đang được lưu từ máy khác — thử lại.";

    const string LegacyRouteConflictMessage =
        "Máy chủ chưa cho phép hai máy in cùng một loại chứng từ. Bỏ vai trò này ở máy in đang "
        + "giữ nó, hoặc nhờ quản trị chạy bước nâng cấp add_pos_print_multi_route trên máy chủ.";

    /// Báo đúng việc người dùng phải làm: thiếu bước nâng cấp máy chủ thì thử lại vô ích.
    static string RouteConflictReason(Exception ex) =>
        IsLegacySingleRouteViolation(ex) ? LegacyRouteConflictMessage : RouteConflictMessage;

    static string? ConstraintNameOf(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is Npgsql.PostgresException { ConstraintName: { Length: > 0 } name })
                return name;
        }
        return null;
    }

    static bool IsLegacySingleRouteViolation(Exception ex)
    {
        var name = ConstraintNameOf(ex);
        return name == LegacySingleRouteConstraint || name == LegacySingleRouteIndex;
    }

    static bool IsRouteUniqueViolation(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is Npgsql.PostgresException { SqlState: "23505" })
                return true;
            if (e.Message.Contains("IX_PosPrinterDocumentRoutes", StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    [HttpPost("{id:guid}/health")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ReportHealth(
        Guid id, [FromBody] HealthReportDto dto)
    {
        if (!Enum.TryParse<PosPrinterHealthStatus>(dto.Status, true, out var status))
            return BadRequest(AppResponse<object>.Fail("Trạng thái không hợp lệ"));

        var storeId = RequiredStoreId;
        var exists = await db.PosStorePrinters.AnyAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (!exists) return NotFound(AppResponse<object>.Fail("Không tìm thấy máy in"));

        // Trạng thái máy in quyết định máy bếp mặc định (máy «Lỗi» bị xếp cuối). Trước đây ai có quyền Xem cũng báo giả
        // «Lỗi» được → phiếu bếp chạy sang máy khác. Nay: người có quyền Sửa máy in, hoặc tài khoản đang chạy Agent
        // phục vụ đúng máy in này (Agent báo trạng thái bằng tài khoản thu ngân đã đăng nhập).
        if (!await HasModuleActionAsync("PosPrinters", ModulePermissionAction.Edit))
        {
            var uid = CurrentUserId.ToString();
            var idText = id.ToString();
            var servesPrinter = await db.PosPrintAgents.AsNoTracking()
                .AnyAsync(a => a.StoreId == storeId && a.Deleted == null && a.UserId != null
                    && a.UserId.ToLower() == uid.ToLower()
                    && a.AssignedPrinterIdsJson.ToLower().Contains(idText));
            if (!servesPrinter)
                return StatusCode(403, AppResponse<object>.Fail("Chỉ máy đang chạy Agent in của máy in này mới báo được trạng thái"));
        }

        await dispatch.SetPrinterHealthAsync(id, status, dto.ErrorMessage);
        return Ok(AppResponse<object>.Success(true));
    }

    public record HealthReportDto(string Status, string? ErrorMessage);

    static PrinterDto ToDto(PosStorePrinter p, List<string> docTypes, int copies) => new(
        p.Id, p.Name, p.ConnectionType.ToString(), p.PrinterBrand, p.PaperSize,
        p.TextMode, p.BluetoothAddress, p.BluetoothName, p.LanHost, p.LanPort, p.UsbDeviceName,
        p.FeedBeforeCut, p.PartialCut, p.OpenCashDrawer, p.OpenDrawerCashOnly, p.BeepOnPrint,
        p.IsDefault, p.RequiresAgent,
        p.IsDeviceLocal, p.OwnerDeviceId,
        p.HealthStatus.ToString(), p.LastSeenAt, p.LastErrorMessage,
        p.SortOrder, p.IsActive, docTypes, copies, p.CutPerItem, p.CashDrawerPin, p.KitchenCopyAll,
        p.SharedFromPrinterId, p.BranchId, null, PosPrinterSlots.CodeOf(p.SlotCode, p.Name));

    [HttpPost("device-local")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> UpsertDeviceLocal(
        [FromBody] DeviceLocalPrinterUpsertDto dto)
    {
        var storeId = RequiredStoreId;
        var owner = (dto.OwnerDeviceId ?? "").Trim();
        if (string.IsNullOrWhiteSpace(owner))
            return BadRequest(AppResponse<object>.Fail("Thiếu OwnerDeviceId"));
        if (string.IsNullOrWhiteSpace(dto.Name))
            return BadRequest(AppResponse<object>.Fail("Thiếu tên máy in"));

        PosStorePrinter? entity = null;
        if (dto.Id is Guid id)
        {
            entity = await db.PosStorePrinters.AsTracking()
                .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
            // Không biến máy cloud/Agent thành device-local (chip Agent từng ghi đè storePrinterId).
            // Mọi máy không phải device-local → tạo bản ghi mới thay vì hijack.
            if (entity != null && !entity.IsDeviceLocal)
                entity = null;
            // Máy nội bộ của THIẾT BỊ KHÁC (app sao chép danh sách / id cũ sau khi đổi máy): không chiếm bản ghi
            // của thiết bị kia (trước đây đổi chủ → máy kia mất máy in, gán món / vai trò chạy sang thiết bị này).
            if (entity != null && !string.IsNullOrWhiteSpace(entity.OwnerDeviceId) &&
                !string.Equals(entity.OwnerDeviceId.Trim(), owner, StringComparison.OrdinalIgnoreCase))
                entity = null;
        }

        // Không có id (máy nội bộ mới / app vừa cài lại mất danh sách): dùng lại bản ghi cũ của
        // CÙNG máy (OwnerDeviceId) với cùng kiểu & địa chỉ kết nối — trước đây mỗi lần thêm lại là
        // một máy in mới trên server, số máy in nhân lên sau mỗi lần cài lại app.
        if (entity == null)
        {
            var isLabel = string.Equals(dto.PrinterBrand, "label", StringComparison.OrdinalIgnoreCase);
            var host = (dto.LanHost ?? "").Trim().ToLowerInvariant();
            var port = dto.LanPort <= 0 ? 9100 : dto.LanPort;
            var mac = (dto.BluetoothAddress ?? "").Trim().ToUpperInvariant();
            // Cắm lại cổng khác: đường dẫn /dev/bus/usb/… đổi → so theo VID:PID:serial.
            var usb = UsbIdentity(dto.UsbDeviceName);
            var candidates = await db.PosStorePrinters.AsTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsDeviceLocal &&
                            p.OwnerDeviceId == owner && p.ConnectionType == dto.ConnectionType)
                .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
                .ToListAsync();
            entity = candidates.FirstOrDefault(p =>
                string.Equals(p.PrinterBrand, "label", StringComparison.OrdinalIgnoreCase) == isLabel &&
                dto.ConnectionType switch
                {
                    PosPrinterConnectionType.Lan => host.Length > 0 &&
                        (p.LanHost ?? "").Trim().ToLowerInvariant() == host &&
                        (p.LanPort <= 0 ? 9100 : p.LanPort) == port,
                    PosPrinterConnectionType.Bluetooth => mac.Length > 0 &&
                        (p.BluetoothAddress ?? "").Trim().ToUpperInvariant() == mac,
                    PosPrinterConnectionType.Usb => usb.Length > 0 &&
                        UsbIdentity(p.UsbDeviceName) == usb,
                    _ => true, // Sunmi / iMin tích hợp: mỗi máy một
                });
        }

        if (entity == null)
        {
            entity = new PosStorePrinter
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = CurrentUserId.ToString(),
            };
            db.PosStorePrinters.Add(entity);
        }

        entity.Name = dto.Name.Trim();
        entity.ConnectionType = dto.ConnectionType;
        entity.PrinterBrand = dto.PrinterBrand;
        entity.PaperSize = string.IsNullOrWhiteSpace(dto.PaperSize) ? "K80" : dto.PaperSize;
        entity.TextMode = dto.TextMode;
        entity.BluetoothAddress = dto.BluetoothAddress;
        entity.BluetoothName = dto.BluetoothName;
        entity.LanHost = dto.LanHost;
        entity.LanPort = dto.LanPort <= 0 ? 9100 : dto.LanPort;
        entity.UsbDeviceName = dto.UsbDeviceName;
        entity.FeedBeforeCut = dto.FeedBeforeCut <= 0 ? 1 : dto.FeedBeforeCut;
        entity.PartialCut = dto.PartialCut;
        entity.CutPerItem = dto.CutPerItem ?? entity.CutPerItem;
        entity.OpenCashDrawer = dto.OpenCashDrawer ?? false;
        entity.OpenDrawerCashOnly = dto.OpenDrawerCashOnly ?? true;
        entity.BeepOnPrint = dto.BeepOnPrint ?? false;
        entity.CashDrawerPin = dto.CashDrawerPin is 1 ? 1 : 0;
        entity.IsActive = dto.IsActive;
        entity.IsDeviceLocal = true;
        entity.OwnerDeviceId = owner;
        entity.RequiresAgent = false;
        entity.IsDefault = false;
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserId.ToString();

        await db.SaveChangesAsync();

        var wanted = new HashSet<PosPrintDocumentType>();
        foreach (var raw in dto.DocumentTypes ?? [])
        {
            if (Enum.TryParse<PosPrintDocumentType>(raw, true, out var dt))
                wanted.Add(dt);
        }

        var wantedAll = new HashSet<PosPrintDocumentType>(wanted);

        var existingRoutes = await db.PosPrinterDocumentRoutes
            .AsTracking()
            .IgnoreQueryFilters()
            .Where(r => r.PrinterId == entity.Id && r.StoreId == storeId)
            .ToListAsync();
        var now = DateTime.UtcNow;
        var by = CurrentUserId.ToString();
        foreach (var row in existingRoutes)
        {
            if (wanted.Contains(row.DocumentType))
            {
                row.Deleted = null;
                row.DeletedBy = null;
                row.IsActive = true;
                row.UpdatedAt = now;
                row.UpdatedBy = by;
                wanted.Remove(row.DocumentType);
                continue;
            }
            if (row.Deleted == null)
            {
                row.Deleted = now;
                row.DeletedBy = by;
                row.IsActive = false;
                row.UpdatedAt = now;
                row.UpdatedBy = by;
            }
        }
        foreach (var dt in wanted)
        {
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                PrinterId = entity.Id,
                DocumentType = dt,
                DefaultCopies = 1,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = by,
            });
        }
        var routeError = await SaveRoutesWithRecoveryAsync(storeId, entity.Id, wantedAll, now, by);
        if (routeError != null) return Conflict(AppResponse<object>.Fail(routeError));

        var types = (dto.DocumentTypes ?? [])
            .Where(t => Enum.TryParse<PosPrintDocumentType>(t, true, out _))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        return Ok(AppResponse<object>.Success(ToDto(entity, types, 1)));
    }

    static PosStorePrinter MapNew(PrinterSaveDto dto, Guid storeId, string? userId)
    {
        var requiresAgent = true;
        return new PosStorePrinter
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = dto.Name.Trim(),
            ConnectionType = dto.ConnectionType,
            PrinterBrand = dto.PrinterBrand,
            PaperSize = dto.PaperSize,
            TextMode = dto.TextMode,
            BluetoothAddress = dto.BluetoothAddress,
            BluetoothName = dto.BluetoothName,
            LanHost = dto.LanHost,
            LanPort = dto.LanPort,
            UsbDeviceName = dto.UsbDeviceName,
            FeedBeforeCut = dto.FeedBeforeCut,
            PartialCut = dto.PartialCut,
            CutPerItem = dto.CutPerItem ?? false,
            OpenCashDrawer = dto.OpenCashDrawer ?? false,
            OpenDrawerCashOnly = dto.OpenDrawerCashOnly ?? true,
            BeepOnPrint = dto.BeepOnPrint ?? false,
            CashDrawerPin = dto.CashDrawerPin is 1 ? 1 : 0,
            KitchenCopyAll = dto.KitchenCopyAll ?? false,
            IsDefault = dto.IsDefault ?? false,
            RequiresAgent = requiresAgent,
            SortOrder = dto.SortOrder ?? 0,
            IsActive = dto.IsActive ?? true,
            OwnerDeviceId = IsBuiltInPrinter(dto.ConnectionType) && !string.IsNullOrWhiteSpace(dto.OwnerDeviceId)
                ? dto.OwnerDeviceId.Trim()
                : null,
            HealthStatus = PosPrinterHealthStatus.Unknown,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = userId,
        };
    }

    static void ApplySave(PosStorePrinter entity, PrinterSaveDto dto, string? userId)
    {
        entity.Name = dto.Name.Trim();
        entity.ConnectionType = dto.ConnectionType;
        entity.PrinterBrand = dto.PrinterBrand;
        entity.PaperSize = dto.PaperSize;
        entity.TextMode = dto.TextMode;
        entity.BluetoothAddress = dto.BluetoothAddress;
        entity.BluetoothName = dto.BluetoothName;
        entity.LanHost = dto.LanHost;
        entity.LanPort = dto.LanPort;
        entity.UsbDeviceName = dto.UsbDeviceName;
        entity.FeedBeforeCut = dto.FeedBeforeCut;
        entity.PartialCut = dto.PartialCut;
        // Trường không gửi (null) = giữ giá trị đang lưu.
        entity.CutPerItem = dto.CutPerItem ?? entity.CutPerItem;
        entity.OpenCashDrawer = dto.OpenCashDrawer ?? entity.OpenCashDrawer;
        entity.OpenDrawerCashOnly = dto.OpenDrawerCashOnly ?? entity.OpenDrawerCashOnly;
        entity.BeepOnPrint = dto.BeepOnPrint ?? entity.BeepOnPrint;
        if (dto.CashDrawerPin.HasValue) entity.CashDrawerPin = dto.CashDrawerPin is 1 ? 1 : 0;
        entity.KitchenCopyAll = dto.KitchenCopyAll ?? entity.KitchenCopyAll;
        entity.IsDefault = dto.IsDefault ?? entity.IsDefault;
        entity.RequiresAgent = true;
        entity.SortOrder = dto.SortOrder ?? entity.SortOrder;
        entity.IsActive = dto.IsActive ?? entity.IsActive;
        if (IsBuiltInPrinter(dto.ConnectionType) && !string.IsNullOrWhiteSpace(dto.OwnerDeviceId))
            entity.OwnerDeviceId = dto.OwnerDeviceId.Trim();
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = userId;
    }

    async Task ClearDefaultAsync(Guid storeId)
    {
        await db.PosStorePrinters
            .Where(p => p.StoreId == storeId && p.IsDefault && p.Deleted == null)
            .ExecuteUpdateAsync(s => s.SetProperty(p => p.IsDefault, false));
    }
}
