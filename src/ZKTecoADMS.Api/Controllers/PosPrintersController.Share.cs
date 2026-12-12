using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// «Dùng máy in nội bộ này cho máy khác» (In hộ): một lần bấm thay cho 5–6 bước tay ở tab Máy in cloud
/// (bật chia sẻ → chọn chip → tạo bản cloud → tick vai trò bản cloud → gán lại món).
/// </summary>
public partial class PosPrintersController
{
    /// <param name="OwnerDeviceId">Thiết bị đang cắm máy in (phải là chủ bản nội bộ).</param>
    /// <param name="DocumentTypes">
    /// Vai trò cho máy khác: SaleInvoice (hóa đơn + tạm tính), KitchenSlip (+ KitchenVoid), KitchenLabel
    /// (+ BarcodeLabel với máy tem). Rỗng = thôi in hộ.
    /// </param>
    /// <param name="ReplaceExisting">Hóa đơn: gỡ vai Hóa đơn của các máy in dùng chung khác (chỉ còn máy này).</param>
    /// <param name="DeviceKitchenProductIds">Món gán riêng trên thiết bị cho máy này (lane phiếu bếp).</param>
    /// <param name="DeviceLabelProductIds">Món gán riêng trên thiết bị cho máy này (lane tem).</param>
    public record ShareLocalPrinterDto(
        string OwnerDeviceId,
        List<string>? DocumentTypes,
        bool ReplaceExisting = true,
        List<Guid>? DeviceKitchenProductIds = null,
        List<Guid>? DeviceLabelProductIds = null);

    /// <summary>Vai trò do «In hộ» quản lý trên bản cloud — vai trò khác (Cuối ngày…) tick tay thì giữ nguyên.</summary>
    static readonly PosPrintDocumentType[] ShareManagedTypes =
    [
        PosPrintDocumentType.SaleInvoice,
        PosPrintDocumentType.KitchenSlip,
        PosPrintDocumentType.KitchenVoid,
        PosPrintDocumentType.KitchenLabel,
        PosPrintDocumentType.BarcodeLabel,
    ];

    internal static HashSet<PosPrintDocumentType> ExpandShareTypes(IEnumerable<string>? raw, bool isLabelPrinter)
    {
        var wanted = new HashSet<PosPrintDocumentType>();
        foreach (var r in raw ?? [])
        {
            if (!Enum.TryParse<PosPrintDocumentType>(r, true, out var dt)) continue;
            switch (dt)
            {
                case PosPrintDocumentType.SaleInvoice when !isLabelPrinter:
                    wanted.Add(PosPrintDocumentType.SaleInvoice);
                    break;
                case PosPrintDocumentType.KitchenSlip or PosPrintDocumentType.KitchenVoid when !isLabelPrinter:
                    wanted.Add(PosPrintDocumentType.KitchenSlip);
                    wanted.Add(PosPrintDocumentType.KitchenVoid);
                    break;
                case PosPrintDocumentType.KitchenLabel or PosPrintDocumentType.BarcodeLabel:
                    wanted.Add(PosPrintDocumentType.KitchenLabel);
                    if (isLabelPrinter) wanted.Add(PosPrintDocumentType.BarcodeLabel);
                    break;
            }
        }
        return wanted;
    }

    [HttpPost("{id:guid}/share")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> ShareLocal(Guid id, [FromBody] ShareLocalPrinterDto dto)
    {
        var storeId = RequiredStoreId;
        // Tuần tự theo cửa hàng: bấm Lưu 2 lần (mạng chậm) từng tạo 2 bản cloud cho cùng máy nội bộ;
        // 2 thiết bị cùng bật «Hóa đơn» + thay máy cũ thì xóa route của nhau → cửa hàng mất máy hóa đơn.
        await db.Database.OpenConnectionAsync();
        var lockKey = ShareLockKey(storeId);
        try
        {
            await db.Database.ExecuteSqlInterpolatedAsync($"SELECT pg_advisory_lock({lockKey})");
            try
            {
                return await ShareLocalCoreAsync(storeId, id, dto);
            }
            finally
            {
                await db.Database.ExecuteSqlInterpolatedAsync($"SELECT pg_advisory_unlock({lockKey})");
            }
        }
        finally
        {
            await db.Database.CloseConnectionAsync();
        }
    }

    /// <summary>Khóa advisory riêng cho «In hộ» của một cửa hàng (không trùng khóa claim lệnh in).</summary>
    static long ShareLockKey(Guid storeId)
    {
        var b = storeId.ToByteArray();
        return BitConverter.ToInt64(b, 0) ^ BitConverter.ToInt64(b, 8) ^ 0x5348415245L; // "SHARE"
    }

    async Task<ActionResult<AppResponse<object>>> ShareLocalCoreAsync(Guid storeId, Guid id, ShareLocalPrinterDto? dto)
    {
        var owner = (dto?.OwnerDeviceId ?? "").Trim();
        if (dto == null || owner.Length == 0)
            return BadRequest(AppResponse<object>.Fail("Thiếu mã thiết bị"));

        var local = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (local == null || !local.IsDeviceLocal)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy máy in nội bộ — đồng bộ lại máy in rồi thử lại"));
        if (!string.Equals((local.OwnerDeviceId ?? "").Trim(), owner, StringComparison.OrdinalIgnoreCase))
            return BadRequest(AppResponse<object>.Fail("Máy in này thuộc thiết bị khác — chỉ bật «In hộ» trên thiết bị đang cắm máy in"));

        var isLabel = PosPrinterKind.IsLabelBrand(local.PrinterBrand);
        var wanted = ExpandShareTypes(dto.DocumentTypes, isLabel);
        var now = DateTime.UtcNow;
        var by = CurrentUserId.ToString();

        var twin = await FindShareTwinAsync(local, owner);

        // ── Thôi in hộ: tắt bản cloud (không xóa), trả món về bản nội bộ để bật lại vẫn còn ─────────
        if (wanted.Count == 0)
        {
            // Mọi bản còn sống liên kết với máy nội bộ này (dữ liệu cũ có thể có hơn một bản).
            var linkedIds = await db.PosStorePrinters.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && !p.IsDeviceLocal
                    && p.SharedFromPrinterId == local.Id)
                .Select(p => p.Id)
                .ToListAsync();
            if (linkedIds.Count == 0)
                return Ok(AppResponse<object>.Success(new { cloudPrinterId = (Guid?)null, documentTypes = Array.Empty<string>() }));
            foreach (var lid in linkedIds)
                await StopSharingTwinAsync(storeId, lid, local.Id, now, by);
            await dispatch.EnsureDefaultRoutesAsync(storeId);
            return Ok(AppResponse<object>.Success(new
            {
                cloudPrinterId = (Guid?)(twin != null && linkedIds.Contains(twin.Id) ? twin.Id : linkedIds[0]),
                stopped = true,
                documentTypes = Array.Empty<string>(),
            }));
        }
        return await ShareOnAsync(storeId, local, owner, twin, wanted, dto, now, by);
    }

    async Task StopSharingTwinAsync(Guid storeId, Guid twinId, Guid localId, DateTime now, string by)
    {
        await MoveAssignmentsAsync(storeId, twinId, localId, kitchen: true, label: true, now, by);
        await db.PosStorePrinters
            .Where(p => p.Id == twinId && p.StoreId == storeId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.IsActive, false)
                .SetProperty(p => p.IsDefault, false)
                .SetProperty(p => p.UpdatedAt, now)
                .SetProperty(p => p.UpdatedBy, by));
        await db.PosPrinterDocumentRoutes
            .IgnoreQueryFilters()
            .Where(r => r.PrinterId == twinId && r.StoreId == storeId && r.Deleted == null
                && ShareManagedTypes.Contains(r.DocumentType))
            .ExecuteUpdateAsync(s => s
                .SetProperty(x => x.Deleted, now)
                .SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.IsActive, false)
                .SetProperty(x => x.UpdatedAt, now)
                .SetProperty(x => x.UpdatedBy, by));
        await PrunePrinterIdFromAgentsAsync(storeId, twinId);
    }

    async Task<ActionResult<AppResponse<object>>> ShareOnAsync(
        Guid storeId, PosStorePrinter local, string owner, PosStorePrinter? twin,
        HashSet<PosPrintDocumentType> wanted, ShareLocalPrinterDto dto, DateTime now, string by)
    {
        // ── Tạo / hồi sinh / cập nhật bản cloud từ bản nội bộ ───────────────────────────────────────
        var wasLive = twin != null && twin.Deleted == null && twin.IsActive;
        PosStorePrinter entity;
        if (twin == null)
        {
            entity = new PosStorePrinter
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                Name = StripLocalName(local.Name),
                SortOrder = local.SortOrder,
                HealthStatus = PosPrinterHealthStatus.Unknown,
                CreatedAt = now,
                CreatedBy = by,
            };
            db.PosStorePrinters.Add(entity);
        }
        else
        {
            entity = await db.PosStorePrinters.IgnoreQueryFilters().AsTracking()
                .FirstAsync(p => p.Id == twin.Id);
            entity.Deleted = null;
            entity.DeletedBy = null;
        }
        // Đổi tên máy nội bộ khi đang in hộ → máy khác thấy đúng tên mới.
        entity.Name = StripLocalName(local.Name);
        CopyPrintSettings(local, entity);
        entity.IsDeviceLocal = false;
        entity.RequiresAgent = true;
        entity.OwnerDeviceId = owner;
        entity.SharedFromPrinterId = local.Id;
        entity.IsActive = true;
        entity.UpdatedAt = now;
        entity.UpdatedBy = by;
        await db.SaveChangesAsync();
        var cloudId = entity.Id;

        // ── Hóa đơn «thay máy cũ»: gỡ vai Hóa đơn của các máy in dùng chung khác ────────────────────
        // Làm TRƯỚC khi lưu vai trò: CSDL còn chỉ mục cũ (StoreId, DocumentType) thì route Hóa đơn của máy cũ
        // làm lưu route mới báo trùng (409) và «thay máy cũ» không bao giờ chạy tới.
        var replaced = new List<string>();
        if (dto.ReplaceExisting && wanted.Contains(PosPrintDocumentType.SaleInvoice))
        {
            var others = await db.PosPrinterDocumentRoutes.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive
                    && r.DocumentType == PosPrintDocumentType.SaleInvoice
                    && r.PrinterId != cloudId)
                .Join(db.PosStorePrinters.AsNoTracking()
                        .Where(p => p.StoreId == storeId && p.Deleted == null && !p.IsDeviceLocal),
                    r => r.PrinterId, p => p.Id, (r, p) => new { r.Id, p.Name })
                .ToListAsync();
            if (others.Count > 0)
            {
                var routeIds = others.Select(o => o.Id).ToList();
                await db.PosPrinterDocumentRoutes
                    .IgnoreQueryFilters()
                    .Where(r => routeIds.Contains(r.Id))
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(x => x.Deleted, now)
                        .SetProperty(x => x.DeletedBy, by)
                        .SetProperty(x => x.IsActive, false)
                        .SetProperty(x => x.UpdatedAt, now)
                        .SetProperty(x => x.UpdatedBy, by));
                replaced.AddRange(others.Select(o => o.Name).Distinct());
            }
        }

        // ── Vai trò bản cloud: đúng các loại đã chọn trong nhóm «In hộ» quản lý ─────────────────────
        var routes = await db.PosPrinterDocumentRoutes.AsTracking()
            .IgnoreQueryFilters()
            .Where(r => r.StoreId == storeId && r.PrinterId == cloudId)
            .ToListAsync();
        var toAdd = new HashSet<PosPrintDocumentType>(wanted);
        foreach (var row in routes)
        {
            if (wanted.Contains(row.DocumentType))
            {
                toAdd.Remove(row.DocumentType);
                if (row.Deleted != null || !row.IsActive)
                {
                    row.Deleted = null;
                    row.DeletedBy = null;
                    row.IsActive = true;
                    row.UpdatedAt = now;
                    row.UpdatedBy = by;
                }
            }
            else if (row.Deleted == null && ShareManagedTypes.Contains(row.DocumentType))
            {
                row.Deleted = now;
                row.DeletedBy = by;
                row.IsActive = false;
                row.UpdatedAt = now;
                row.UpdatedBy = by;
            }
        }
        foreach (var dt in toAdd)
        {
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                PrinterId = cloudId,
                DocumentType = dt,
                DefaultCopies = 1,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = by,
            });
        }
        var routeError = await SaveRoutesWithRecoveryAsync(storeId, cloudId, wanted, now, by);
        if (routeError != null)
        {
            // Bản cloud vừa tạo / hồi sinh mà không có vai trò thì đừng để sống (EnsureDefaultRoutes sẽ tự gán
            // mọi loại chứng từ cho nó nếu là máy cloud duy nhất).
            if (!wasLive)
                await db.PosStorePrinters.Where(p => p.Id == cloudId && p.StoreId == storeId)
                    .ExecuteUpdateAsync(x => x.SetProperty(p => p.IsActive, false).SetProperty(p => p.UpdatedAt, now));
            return Conflict(AppResponse<object>.Fail(routeError));
        }

        // ── Món: «chỉ món của máy này» — chuyển gán của bản nội bộ sang bản cloud (và ngược lại khi bỏ vai) ─
        var wantKitchen = wanted.Contains(PosPrintDocumentType.KitchenSlip);
        var wantLabel = wanted.Contains(PosPrintDocumentType.KitchenLabel);
        var movedKitchen = wantKitchen
            ? await MoveAssignmentsAsync(storeId, local.Id, cloudId, kitchen: true, label: false, now, by)
            : await MoveAssignmentsAsync(storeId, cloudId, local.Id, kitchen: true, label: false, now, by);
        var movedLabel = wantLabel
            ? await MoveAssignmentsAsync(storeId, local.Id, cloudId, kitchen: false, label: true, now, by)
            : await MoveAssignmentsAsync(storeId, cloudId, local.Id, kitchen: false, label: true, now, by);
        if (wantKitchen)
            movedKitchen += await AdoptDeviceProductsAsync(storeId, dto.DeviceKitchenProductIds, local.Id, cloudId, label: false, now, by);
        if (wantLabel)
            movedLabel += await AdoptDeviceProductsAsync(storeId, dto.DeviceLabelProductIds, local.Id, cloudId, label: true, now, by);

        // ── Gắn bản cloud vào Agent của thiết bị (nếu đã có) — máy khác thấy «có người nhận» ngay ────
        await AddPrinterIdToDeviceAgentAsync(storeId, owner, cloudId);
        await dispatch.EnsureDefaultRoutesAsync(storeId);

        return Ok(AppResponse<object>.Success(new
        {
            cloudPrinterId = (Guid?)cloudId,
            stopped = false,
            documentTypes = wanted.Select(w => w.ToString()).OrderBy(x => x).ToList(),
            replacedPrinters = replaced,
            movedKitchen,
            movedLabel,
        }));
    }

    /// <summary>
    /// Bản cloud của máy nội bộ: theo liên kết <see cref="PosStorePrinter.SharedFromPrinterId"/>, không có thì bản cloud
    /// cùng cổng vật lý (chip chia sẻ đời trước). Gồm cả bản đã tắt / xóa mềm để hồi sinh đúng GUID.
    /// </summary>
    async Task<PosStorePrinter?> FindShareTwinAsync(PosStorePrinter local, string owner)
    {
        var candidates = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.StoreId == local.StoreId && !p.IsDeviceLocal
                && (p.SharedFromPrinterId == local.Id || p.ConnectionType == local.ConnectionType))
            .ToListAsync();
        static int Rank(PosStorePrinter p) => (p.Deleted == null ? 0 : 2) + (p.IsActive ? 0 : 1);
        var linked = candidates
            .Where(p => p.SharedFromPrinterId == local.Id)
            .OrderBy(Rank)
            .ThenByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .FirstOrDefault();
        if (linked != null) return linked;
        // Dự phòng: bản chia sẻ đời trước (bật chip ở tab Máy in cloud) của CHÍNH thiết bị này, cùng cổng.
        // Không nhận máy cloud do quản trị tạo (không có chủ) hay bản «In hộ» của máy nội bộ khác — trước đây
        // giành luôn máy «Bếp» dùng chung: ghi đè vai trò, rồi «Thôi in hộ» tắt máy bếp của cả cửa hàng.
        return candidates
            .Where(p => p.SharedFromPrinterId == null
                && string.Equals((p.OwnerDeviceId ?? "").Trim(), owner, StringComparison.OrdinalIgnoreCase)
                && SamePhysicalPort(local, p))
            .OrderBy(Rank)
            .ThenByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .FirstOrDefault();
    }

    static string StripLocalName(string? name)
    {
        var n = (name ?? "").Trim();
        if (n.StartsWith("[Nội bộ]", StringComparison.OrdinalIgnoreCase))
            n = n["[Nội bộ]".Length..].Trim();
        return n.Length == 0 ? "Máy in" : n;
    }

    static void CopyPrintSettings(PosStorePrinter from, PosStorePrinter to)
    {
        to.ConnectionType = from.ConnectionType;
        to.PrinterBrand = from.PrinterBrand;
        to.PaperSize = from.PaperSize;
        to.TextMode = from.TextMode;
        to.BluetoothAddress = from.BluetoothAddress;
        to.BluetoothName = from.BluetoothName;
        to.LanHost = from.LanHost;
        to.LanPort = from.LanPort <= 0 ? 9100 : from.LanPort;
        to.UsbDeviceName = from.UsbDeviceName;
        to.FeedBeforeCut = from.FeedBeforeCut;
        to.PartialCut = from.PartialCut;
        to.CutPerItem = from.CutPerItem;
        to.OpenCashDrawer = from.OpenCashDrawer;
        to.OpenDrawerCashOnly = from.OpenDrawerCashOnly;
        to.BeepOnPrint = from.BeepOnPrint;
        to.CashDrawerPin = from.CashDrawerPin;
    }

    /// <summary>Chuyển gán món + nhóm hàng (lane bếp và/hoặc tem) từ máy <paramref name="fromId"/> sang <paramref name="toId"/>.</summary>
    async Task<int> MoveAssignmentsAsync(
        Guid storeId, Guid fromId, Guid toId, bool kitchen, bool label, DateTime now, string by)
    {
        if (fromId == toId) return 0;
        var n = 0;
        if (kitchen)
        {
            n += await db.PosProducts.IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.DefaultPrinterId == fromId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultPrinterId, toId)
                    .SetProperty(p => p.UpdatedAt, now)
                    .SetProperty(p => p.UpdatedBy, by));
            await db.PosProductCategories.IgnoreQueryFilters()
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.DefaultPrinterId == fromId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(c => c.DefaultPrinterId, toId)
                    .SetProperty(c => c.UpdatedAt, now)
                    .SetProperty(c => c.UpdatedBy, by));
        }
        if (label)
        {
            n += await db.PosProducts.IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.DefaultLabelPrinterId == fromId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultLabelPrinterId, toId)
                    .SetProperty(p => p.UpdatedAt, now)
                    .SetProperty(p => p.UpdatedBy, by));
            await db.PosProductCategories.IgnoreQueryFilters()
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.DefaultLabelPrinterId == fromId)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(c => c.DefaultLabelPrinterId, toId)
                    .SetProperty(c => c.UpdatedAt, now)
                    .SetProperty(c => c.UpdatedBy, by));
        }
        return n;
    }

    /// <summary>
    /// Món thiết bị gán riêng cho máy này (chỉ lưu trên máy): đưa lên gán cửa hàng để máy khác cũng in đúng máy.
    /// Chỉ nhận món CHƯA gán máy nào (hoặc đang gán bản nội bộ) — không giành món của máy bếp khác.
    /// </summary>
    async Task<int> AdoptDeviceProductsAsync(
        Guid storeId, List<Guid>? productIds, Guid localId, Guid cloudId, bool label, DateTime now, string by)
    {
        var ids = (productIds ?? []).Where(x => x != Guid.Empty).Distinct().Take(5000).ToList();
        if (ids.Count == 0) return 0;
        if (label)
        {
            return await db.PosProducts.IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId && p.Deleted == null && ids.Contains(p.Id)
                    && (p.DefaultLabelPrinterId == null || p.DefaultLabelPrinterId == localId))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.DefaultLabelPrinterId, cloudId)
                    .SetProperty(p => p.UpdatedAt, now)
                    .SetProperty(p => p.UpdatedBy, by));
        }
        return await db.PosProducts.IgnoreQueryFilters()
            .Where(p => p.StoreId == storeId && p.Deleted == null && ids.Contains(p.Id)
                && (p.DefaultPrinterId == null || p.DefaultPrinterId == localId))
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.DefaultPrinterId, cloudId)
                .SetProperty(p => p.UpdatedAt, now)
                .SetProperty(p => p.UpdatedBy, by));
    }

    async Task AddPrinterIdToDeviceAgentAsync(Guid storeId, string deviceId, Guid printerId)
    {
        var agent = await db.PosPrintAgents.AsTracking()
            .FirstOrDefaultAsync(a => a.StoreId == storeId && a.DeviceId.ToLower() == deviceId.ToLower() && a.Deleted == null);
        if (agent == null) return;
        var ids = ParsePrinterIdsJson(agent.AssignedPrinterIdsJson);
        if (!ids.Add(printerId)) return;
        agent.AssignedPrinterIdsJson = System.Text.Json.JsonSerializer.Serialize(ids);
        agent.UpdatedAt = DateTime.UtcNow;
        await db.SaveChangesAsync();
    }
}
