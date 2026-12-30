using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>KDS — màn hình bếp: ticket theo bàn, trạng thái chế biến, bump.</summary>
[ApiController]
[Route("api/pos/kds")]
[Authorize]
public class PosKdsController(
    ZKTecoDbContext db,
    IHubContext<AttendanceHub> hub,
    ISystemNotificationService notifications) : AuthenticatedControllerBase
{
    /// <summary>Vé không thao tác quá số giờ này tự rời bảng bếp.</summary>
    public const int DefaultIdleHours = 60;

    /// <summary>Cho gọi lại vé đã ra món trong số giờ này.</summary>
    public const int RecallWindowHours = 6;

    public class PrepDto
    {
        public string? Status { get; set; }
        /// <summary>Số đã báo bếp màn bếp đang hiện cho món này (app cũ không gửi).</summary>
        public decimal? SeenSentQty { get; set; }
        /// <summary>Gọi lại món vừa bấm «Làm xong»: số phần đã xong trước lần bấm đó (app cũ không gửi).</summary>
        public decimal? KeepCookedQty { get; set; }
        /// <summary>Chỉ bấm xong phần đang làm, phần chờ mang ra của cùng món vẫn chờ.</summary>
        public bool CookOnly { get; set; }
    }

    public class PrepBatchDto
    {
        public List<Guid>? Ids { get; set; }
        public string? Status { get; set; }
        /// <summary>Số đã báo bếp màn bếp đang hiện, theo từng món (app cũ không gửi).</summary>
        public Dictionary<Guid, decimal>? SeenSentQty { get; set; }
        /// <summary>Gọi lại món vừa bấm «Làm xong»: số phần đã xong trước lần bấm đó, theo từng món.</summary>
        public Dictionary<Guid, decimal>? KeepCookedQty { get; set; }
        /// <summary>Các món chỉ bấm xong phần đang làm, phần chờ mang ra của cùng món vẫn chờ.</summary>
        public List<Guid>? CookOnly { get; set; }
    }

    public class BumpDto
    {
        public Dictionary<Guid, decimal>? SeenSentQty { get; set; }
    }

    public class AckVoidsDto
    {
        public List<Guid>? Ids { get; set; }
    }

    public class SoldOutDto
    {
        public bool SoldOut { get; set; } = true;
    }

    // ───────────────────────── Phạm vi chi nhánh ─────────────────────────
    // Màn bếp chỉ thấy / thao tác vé của chi nhánh đang chọn: ?branchId= (máy bếp cấu hình chi nhánh riêng) →
    // header X-Branch-Id (chi nhánh đang chọn của phiên) → chi nhánh tài khoản được phép (middleware đã kiểm quyền).
    // Đơn chưa gắn chi nhánh tính là của trụ sở. Cửa hàng chưa tạo chi nhánh / chủ xem «Tất cả» → như trước.

    IBranchContext? Branch => HttpContext?.BranchContext();

    /// <summary>Đang lọc theo chi nhánh (có chi nhánh lọc hoặc tài khoản bị giới hạn chi nhánh).</summary>
    bool BranchScoped => Branch is { StoreUsesBranches: true } b && (b.FilterBranchId != null || b.AllowedBranchIds != null);

    IQueryable<PosSaleOrder> ScopedOrders(Guid storeId) =>
        db.PosSaleOrders.AsNoTracking().Where(o => o.StoreId == storeId).ApplyBranchScope(Branch);

    /// <summary>Cùng quy tắc với <see cref="BranchScopeExtensions.ApplyBranchScope{T}"/> cho dữ liệu đã tải.</summary>
    internal static bool BranchInScope(IBranchContext? ctx, Guid? branchId)
    {
        if (ctx == null || !ctx.StoreUsesBranches) return true;
        var b = branchId ?? ctx.HeadquarterBranchId ?? Guid.Empty;
        if (ctx.FilterBranchId is Guid f) return b == f;
        if (ctx.AllowedBranchIds is { } allowed) return allowed.Contains(b);
        return true;
    }

    /// <summary>Lọc dòng món theo chi nhánh của đơn (chỉ thêm điều kiện khi đang lọc).</summary>
    IQueryable<PosSaleOrderLine> ScopeLines(IQueryable<PosSaleOrderLine> q, Guid storeId)
    {
        if (!BranchScoped) return q;
        // Không AsNoTracking trong truy vấn con: EF áp cho cả truy vấn → dòng món không được theo dõi, SaveChanges
        // không ghi gì.
        var orders = db.PosSaleOrders.Where(o => o.StoreId == storeId).ApplyBranchScope(Branch);
        return q.Where(l => orders.Any(o => o.Id == l.SaleOrderId));
    }

    [HttpGet("stations")]
    [RequireModulePermission("PosKds", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Stations()
    {
        var storeId = RequiredStoreId;
        var model = await LoadStationModelAsync(storeId);
        var printerIds = model.RoutePrinterIds;
        // Chỉ trạm có route bếp/tem — không fallback cả cửa hàng (hóa đơn, máy chưa chia sẻ Agent).
        var printers = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive
                && printerIds.Contains(p.Id))
            .OrderBy(p => p.SortOrder).ThenBy(p => p.Name)
            .Select(p => new { p.Id, p.Name, p.IsDeviceLocal, p.SortOrder, p.OwnerDeviceId })
            .ToListAsync();
        // Máy in nội bộ thuộc thiết bị nào (tên máy POS) — trước chip chỉ ghi «LAN 192.168.1.230», người dùng
        // không biết máy in đó nằm ở đâu (thường là máy in cài trên thiết bị khác / thiết bị cũ).
        var ownerIds = printers
            .Where(p => p.IsDeviceLocal && !string.IsNullOrWhiteSpace(p.OwnerDeviceId))
            .Select(p => p.OwnerDeviceId!)
            .Distinct()
            .ToList();
        var ownerNames = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (ownerIds.Count > 0)
        {
            var fromAgents = await db.PosPrintAgents.AsNoTracking()
                .Where(a => a.StoreId == storeId && ownerIds.Contains(a.DeviceId) && a.DeviceName != null)
                .Select(a => new { a.DeviceId, a.DeviceName })
                .ToListAsync();
            foreach (var a in fromAgents) ownerNames.TryAdd(a.DeviceId, a.DeviceName!);
            var missing = ownerIds.Where(id => !ownerNames.ContainsKey(id)).ToList();
            if (missing.Count > 0)
            {
                var fromSamples = await db.PosNetworkSamples.AsNoTracking()
                    .Where(s => s.StoreId == storeId && missing.Contains(s.DeviceId) && s.DeviceName != null)
                    .OrderByDescending(s => s.BucketStart)
                    .Select(s => new { s.DeviceId, s.DeviceName })
                    .Take(200)
                    .ToListAsync();
                foreach (var s in fromSamples) ownerNames.TryAdd(s.DeviceId, s.DeviceName!);
            }
        }
        string Place(bool isLocal, string? owner) =>
            !isLocal ? "dùng chung"
            : owner != null && ownerNames.TryGetValue(owner, out var n) ? n
            : "thiết bị khác";
        // Cloud + deviceLocal cùng tên (USB/WiFi) — 1 chip trạm bếp.
        var stations = printers
            .GroupBy(p => (p.Name ?? "").Trim(), StringComparer.OrdinalIgnoreCase)
            .Where(g => !string.IsNullOrWhiteSpace(g.Key))
            .Select(g =>
            {
                var primary = g.OrderBy(x => x.IsDeviceLocal).ThenBy(x => x.SortOrder).First();
                var ids = g.Select(x => x.Id).ToList();
                return new
                {
                    id = primary.Id,
                    name = primary.Name,
                    place = Place(primary.IsDeviceLocal, primary.OwnerDeviceId),
                    printerIds = ids,
                    // Món chưa gán máy in (hoặc gán máy không còn là trạm bếp) hiện ở trạm này — cùng máy nhận phiếu
                    // bếp của món chưa gán khi in.
                    takesUnassigned = model.DefaultPrinterId is Guid d
                        && (ids.Contains(d) || StationKey(g.Key) == model.DefaultNameKey),
                    // Máy in «nhận mọi món» (phiếu tổng) → trạm thấy toàn bộ món.
                    copyAll = model.CopyAllIds.Overlaps(ids),
                };
            })
            .OrderBy(s => s.name)
            .ToList();

        // Chi nhánh máy bếp chọn được (theo quyền của tài khoản) — app KDS cho chọn chi nhánh riêng cho máy.
        var ctx = Branch;
        var branches = new List<object>();
        if (ctx is { StoreUsesBranches: true })
        {
            var all = await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetStoreBranchesAsync(db, storeId);
            branches = all
                .Where(b => b.IsActive && (ctx.AllowedBranchIds == null || ctx.AllowedBranchIds.Contains(b.Id)))
                .Select(b => (object)new { id = b.Id, name = b.Name, isHeadquarter = b.IsHeadquarter })
                .ToList();
        }

        // Tài khoản bếp không xem được sơ đồ lẫn thiết lập ngành: gửi kèm để màn bếp gọi đúng «bàn», «phòng», «ghế».
        var sellProfile = await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => (PosSellProfile?)s.SellProfile)
            .FirstOrDefaultAsync();
        var places = (await db.PosServiceResources.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.Deleted == null)
                .OrderBy(r => r.SortOrder).ThenBy(r => r.Code)
                .Select(r => new { r.Name, AreaName = r.Area != null ? r.Area.Name : null, r.ResourceKind, r.BranchId })
                .ToListAsync())
            .Where(r => BranchInScope(ctx, r.BranchId))
            .Select(r => new { name = r.Name, areaName = r.AreaName, resourceKind = r.ResourceKind.ToString() })
            .ToList();
        return Ok(AppResponse<object>.Success(new
        {
            stations,
            sellProfile = sellProfile?.ToString(),
            places,
            usesBranches = ctx?.StoreUsesBranches == true,
            branches,
            currentBranchId = ctx?.FilterBranchId ?? ctx?.CurrentBranchId,
        }));
    }

    [HttpGet("tickets")]
    [RequireModulePermission("PosKds", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Tickets(
        [FromQuery] Guid? printerId = null,
        [FromQuery] bool includeDone = false,
        [FromQuery] int idleHours = DefaultIdleHours)
    {
        var storeId = RequiredStoreId;
        PosKdsActivity.MarkSeen(storeId);
        var since = DateTime.UtcNow.AddHours(-12);
        var scopedOrders = ScopedOrders(storeId);
        var rows = await (
            from line in db.PosSaleOrderLines.AsNoTracking()
            join order in scopedOrders on line.SaleOrderId equals order.Id
            join product in db.PosProducts.AsNoTracking() on line.ProductId equals product.Id
            join cat in db.PosProductCategories.AsNoTracking() on product.CategoryId equals cat.Id into cats
            from cat in cats.DefaultIfEmpty()
            where line.StoreId == storeId && line.Deleted == null && order.Deleted == null
                && line.KitchenSentQty > 0
                && (includeDone || line.KitchenSentQty > line.KitchenDoneQty)
                // Đơn đã thanh toán vẫn giữ món bếp chưa làm xong: quán thu tiền trước, làm sau thì món
                // từng biến mất khỏi bảng ngay lúc thu tiền mà bếp không hay biết. Chỉ đơn hủy mới rời bảng.
                && (order.Status == PosSaleOrderStatus.Draft
                    || (order.Status == PosSaleOrderStatus.Completed
                        && (line.KitchenSentAt ?? order.SaleDate ?? order.CreatedAt) >= since)
                    || (includeDone && (order.SaleDate ?? order.CreatedAt) >= since))
            select new
            {
                line.Id,
                line.SaleOrderId,
                line.ProductId,
                line.ProductName,
                line.Qty,
                line.UnitName,
                line.LineNote,
                line.ToppingsJson,
                line.KitchenAddOnNote,
                line.KitchenSentQty,
                line.KitchenSentAt,
                line.KitchenDoneQty,
                line.KitchenCookedQty,
                line.KitchenPrepStatus,
                order.OrderNo,
                order.Status,
                order.SalesChannel,
                order.ServiceResourceId,
                order.ResourceSessionId,
                order.IsDelivery,
                order.CustomerName,
                OrderNote = order.Note,
                PrinterId = product.DefaultPrinterId ?? cat.DefaultPrinterId,
                Activity = line.UpdatedAt ?? line.KitchenSentAt ?? line.CreatedAt,
            }).ToListAsync();

        // Đơn quên thanh toán / bỏ dở: cả vé không ai thao tác (báo bếp, đổi trạng thái) quá idleHours
        // thì không hiện nữa — trước đây vé 19 ngày vẫn nằm trên bảng («470h32»), cảnh báo trễ vô nghĩa.
        if (!includeDone && idleHours > 0)
        {
            var idleCut = DateTime.UtcNow.AddHours(-Math.Clamp(idleHours, 1, 24 * 30));
            var activeOrders = rows.GroupBy(r => r.SaleOrderId)
                .Where(g => g.Max(r => r.Activity) >= idleCut)
                .Select(g => g.Key)
                .ToHashSet();
            rows = rows.Where(r => activeOrders.Contains(r.SaleOrderId)).ToList();
        }

        var station = await StationScopeAsync(storeId, printerId);
        if (station != null)
            rows = rows.Where(r => station.Matches(r.PrinterId)).ToList();

        var draftOrderIds = await scopedOrders
            .Where(o => o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft)
            .Select(o => o.Id)
            .ToListAsync();
        var draftSet = draftOrderIds.ToHashSet();
        var liveOrderIds = rows.Select(r => r.SaleOrderId).ToHashSet();

        var voidRaw = await db.PosKitchenVoidSlips.AsNoTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null
                && v.VoidedAt >= since && v.KdsAckedAt == null)
            .Select(v => new
            {
                v.Id,
                v.SaleOrderId,
                v.OrderNo,
                v.ServiceResourceId,
                v.ResourceName,
                v.ProductId,
                v.ProductName,
                v.Qty,
                v.UnitName,
                v.LineNote,
                v.Reason,
                v.VoidedAt,
            })
            .ToListAsync();

        var voidOrderIds = voidRaw.Where(v => v.SaleOrderId != null)
            .Select(v => v.SaleOrderId!.Value).Distinct().ToList();
        var voidOrders = voidOrderIds.Count == 0
            ? new Dictionary<Guid, (PosSaleOrderStatus Status, string? Channel, string? Customer, Guid? ResourceId, bool IsDelivery, Guid? SessionId, bool Removed)>()
            // Gồm cả đơn đã xóa mềm (bộ lọc mặc định ẩn) — giữ lọc cửa hàng + chi nhánh.
            : await db.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
                .Where(o => o.StoreId == storeId && voidOrderIds.Contains(o.Id))
                .ApplyBranchScope(Branch)
                .ToDictionaryAsync(o => o.Id, o => (
                    Status: o.Status,
                    Channel: o.SalesChannel,
                    Customer: o.CustomerName,
                    ResourceId: o.ServiceResourceId,
                    IsDelivery: o.IsDelivery,
                    SessionId: o.ResourceSessionId,
                    Removed: o.Deleted != null));
        // Phiếu hủy của đơn tạm vừa bị hủy / trả bàn (đơn đã xóa mềm): trước đây bị lọc vì đơn không còn là đơn tạm
        // → thẻ «Hủy» không bao giờ lên màn bếp; giờ vẫn hiện tới khi bếp xác nhận.
        // Đơn online / QR bị hủy (Status = Cancelled, chưa xóa) cũng vậy — món của đơn rời bảng, chỉ còn thẻ «Hủy».
        var removedOrderIds = voidOrders
            .Where(kv => kv.Value.Removed || kv.Value.Status == PosSaleOrderStatus.Cancelled)
            .Select(kv => kv.Key).ToHashSet();

        var voidProductIds = voidRaw.Where(v => v.ProductId != null)
            .Select(v => v.ProductId!.Value).Distinct().ToList();
        var voidPrinterByProduct = new Dictionary<Guid, Guid?>();
        if (voidProductIds.Count > 0)
        {
            var prodRows = await (
                from p in db.PosProducts.AsNoTracking()
                join cat in db.PosProductCategories.AsNoTracking() on p.CategoryId equals cat.Id into cats
                from cat in cats.DefaultIfEmpty()
                where voidProductIds.Contains(p.Id)
                select new { p.Id, PrinterId = p.DefaultPrinterId ?? cat.DefaultPrinterId }
            ).ToListAsync();
            foreach (var p in prodRows)
                voidPrinterByProduct[p.Id] = p.PrinterId;
        }

        var voidRows = voidRaw.Select(v =>
        {
            voidOrders.TryGetValue(v.SaleOrderId ?? Guid.Empty, out var ord);
            Guid? printerId = null;
            if (v.ProductId is Guid pid)
                voidPrinterByProduct.TryGetValue(pid, out printerId);
            return new
            {
                v.Id,
                v.SaleOrderId,
                v.OrderNo,
                v.ServiceResourceId,
                v.ResourceName,
                v.ProductId,
                v.ProductName,
                v.Qty,
                v.UnitName,
                v.LineNote,
                v.Reason,
                v.VoidedAt,
                OrderStatus = v.SaleOrderId == null ? (PosSaleOrderStatus?)null : ord.Status,
                SalesChannel = ord.Channel,
                CustomerName = ord.Customer,
                OrderResourceId = ord.ResourceId,
                OrderIsDelivery = ord.IsDelivery,
                OrderSessionId = ord.SessionId,
                PrinterId = printerId,
            };
        }).Where(v =>
            (v.SaleOrderId is Guid oid
                && (draftSet.Contains(oid) || liveOrderIds.Contains(oid) || removedOrderIds.Contains(oid)))
            || v.SaleOrderId == null).ToList();
        if (station != null)
            voidRows = voidRows.Where(v => station.Matches(v.PrinterId)).ToList();
        if (BranchScoped && voidRows.Any(v => v.SaleOrderId == null))
        {
            // Phiếu hủy không còn đơn: chi nhánh theo bàn của phiếu (không có bàn = trụ sở).
            var orphanResIds = voidRows.Where(v => v.SaleOrderId == null && v.ServiceResourceId != null)
                .Select(v => v.ServiceResourceId!.Value).Distinct().ToList();
            var resBranch = orphanResIds.Count == 0
                ? new Dictionary<Guid, Guid?>()
                : await db.PosServiceResources.AsNoTracking()
                    .Where(r => orphanResIds.Contains(r.Id))
                    .ToDictionaryAsync(r => r.Id, r => r.BranchId);
            var ctx = Branch;
            voidRows = voidRows.Where(v => v.SaleOrderId != null
                || BranchInScope(ctx, v.ServiceResourceId is Guid rid && resBranch.TryGetValue(rid, out var bid) ? bid : null))
                .ToList();
        }

        var resourceIds = rows.Where(r => r.ServiceResourceId != null)
            .Select(r => r.ServiceResourceId!.Value)
            .Concat(voidRows.Where(v => v.ServiceResourceId != null).Select(v => v.ServiceResourceId!.Value))
            .Concat(voidRows.Where(v => v.OrderResourceId != null).Select(v => v.OrderResourceId!.Value))
            .Distinct()
            .ToList();
        var resources = resourceIds.Count == 0
            ? new Dictionary<Guid, (string Name, string? Area)>()
            : await db.PosServiceResources.AsNoTracking()
                .Include(r => r.Area)
                .Where(r => resourceIds.Contains(r.Id))
                .ToDictionaryAsync(r => r.Id, r => (Name: r.Name, Area: r.Area != null ? r.Area.Name : (string?)null));

        // Combo: bếp phải thấy món bên trong — trước vé chỉ ghi tên combo, bếp không biết làm gì.
        var comboParts = await ComboPartsAsync(db, storeId,
            rows.Select(r => (Guid?)r.ProductId).Concat(voidRows.Select(v => v.ProductId)));

        var acc = new Dictionary<Guid, KdsTicketAcc>();
        foreach (var g in rows.GroupBy(r => r.SaleOrderId))
        {
            var first = g.First();
            string? tableName = null;
            string? areaName = null;
            if (first.ServiceResourceId is Guid rid && resources.TryGetValue(rid, out var res))
            {
                tableName = res.Name;
                areaName = res.Area;
            }
            var t = new KdsTicketAcc
            {
                OrderId = g.Key,
                OrderNo = first.OrderNo,
                TableName = tableName,
                AreaName = areaName,
                Channel = first.SalesChannel,
                CustomerName = first.CustomerName,
                OrderNote = PosOrderNoteText.ForLabel(first.OrderNote),
                ResourceId = first.ServiceResourceId,
                OrderType = PosKitchenKdsHelper.OrderType(first.IsDelivery, first.SalesChannel,
                    first.ServiceResourceId != null || first.ResourceSessionId != null),
            };
            foreach (var r in g)
            {
                void Add(string status, decimal qty, decimal sentQty, string? part = null) => t.Items.Add(new KdsItemAcc
                {
                    Id = r.Id,
                    Part = part,
                    ProductId = r.ProductId,
                    ProductName = r.ProductName,
                    Components = ComboComponents(comboParts, r.ProductId, qty),
                    Qty = qty,
                    SentQty = sentQty,
                    DoneQty = r.KitchenDoneQty,
                    UnitName = r.UnitName,
                    Note = PosKitchenContent.KdsNote(r.KitchenAddOnNote, KitchenNote(r.ToppingsJson, r.LineNote)),
                    Status = status,
                    SentAt = UtcIso(r.KitchenSentAt),
                    PrinterId = r.PrinterId,
                    SortAt = r.KitchenSentAt,
                });

                var cooked = PosKitchenKdsHelper.CookedQty(
                    r.KitchenPrepStatus, r.KitchenSentQty, r.KitchenDoneQty, r.KitchenCookedQty);
                var toCook = r.KitchenSentQty - cooked;
                var toServe = cooked - r.KitchenDoneQty;
                if (toCook > 0)
                    Add(PosKitchenKdsHelper.Normalize(r.KitchenPrepStatus) == PosKitchenKdsHelper.Cooking
                        ? PosKitchenKdsHelper.Cooking
                        : PosKitchenKdsHelper.Queued, toCook, r.KitchenSentQty);
                // Khách gọi thêm khi phần trước đã làm xong, chưa mang ra: một dòng món thành HAI món trên bảng — trạm bếp
                // thấy phần phải làm, màn Ra món thấy phần chờ mang ra. Phần chờ phải đứng SAU: app cũ gửi «số đã thấy»
                // của món cùng mã đứng cuối, nhờ vậy bấm «Đã mang ra» chỉ đóng đúng phần chờ.
                if (toServe > 0)
                    Add(PosKitchenKdsHelper.Ready, toServe, cooked, toCook > 0 ? PosKitchenKdsHelper.Ready : null);
                if (includeDone && toCook <= 0 && toServe <= 0)
                    Add(PosKitchenKdsHelper.Done, r.KitchenSentQty, r.KitchenSentQty);
            }
            acc[g.Key] = t;
        }

        foreach (var v in voidRows)
        {
            var key = v.SaleOrderId ?? v.Id;
            if (!acc.TryGetValue(key, out var t))
            {
                Guid? rid = v.ServiceResourceId ?? v.OrderResourceId;
                string? tableName = string.IsNullOrWhiteSpace(v.ResourceName) ? null : v.ResourceName.Trim();
                string? areaName = null;
                if (rid is Guid id && resources.TryGetValue(id, out var res))
                {
                    tableName ??= res.Name;
                    areaName = res.Area;
                }
                t = new KdsTicketAcc
                {
                    OrderId = key,
                    OrderNo = v.OrderNo,
                    TableName = tableName,
                    AreaName = areaName,
                    Channel = v.SalesChannel,
                    CustomerName = v.CustomerName,
                    ResourceId = rid,
                    OrderType = PosKitchenKdsHelper.OrderType(v.OrderIsDelivery, v.SalesChannel,
                        rid != null || v.OrderSessionId != null),
                };
                acc[key] = t;
            }
            var reason = (v.Reason ?? "").Trim();
            var lineNote = (v.LineNote ?? "").Trim();
            var noteParts = new List<string>();
            if (lineNote.Length > 0) noteParts.Add(lineNote);
            if (reason.Length > 0) noteParts.Add($"Lý do: {reason}");
            var note = noteParts.Count == 0 ? "Hủy" : string.Join(" — ", noteParts);
            t.Items.Add(new KdsItemAcc
            {
                Id = v.Id,
                ProductId = v.ProductId,
                ProductName = v.ProductName,
                Components = ComboComponents(comboParts, v.ProductId, v.Qty),
                Qty = v.Qty,
                SentQty = v.Qty,
                DoneQty = 0,
                UnitName = v.UnitName,
                Note = note,
                Status = PosKitchenKdsHelper.Voided,
                SentAt = UtcIso(v.VoidedAt),
                PrinterId = v.PrinterId,
                SortAt = v.VoidedAt,
            });
        }

        var tickets = new List<object>();
        foreach (var t in acc.Values
            .Where(x => x.Items.Count > 0)
            .OrderBy(x => x.Items.Min(i => i.SortAt ?? DateTime.MaxValue)))
        {
            var show = t.Items
                .OrderBy(i => i.Status == PosKitchenKdsHelper.Voided)
                .ThenBy(i => i.SortAt)
                .ThenBy(i => i.ProductName)
                .Select(i => new
                {
                    id = i.Id,
                    // «ready» = phần chờ mang ra của dòng món còn phần khác đang chờ bếp (cùng id với phần đó).
                    part = i.Part,
                    productId = i.ProductId,
                    productName = i.ProductName,
                    qty = i.Qty,
                    sentQty = i.SentQty,
                    doneQty = i.DoneQty,
                    unitName = i.UnitName,
                    note = i.Note,
                    components = i.Components,
                    status = i.Status,
                    sentAt = i.SentAt,
                    printerId = i.PrinterId,
                })
                .ToList();
            var openLive = t.Items.Count(i =>
                i.Status is not (PosKitchenKdsHelper.Done or PosKitchenKdsHelper.Voided));
            var allVoided = t.Items.All(i => i.Status == PosKitchenKdsHelper.Voided);
            var sentAt = show
                .Select(i => i.sentAt)
                .Where(s => !string.IsNullOrEmpty(s))
                .OrderBy(s => s)
                .FirstOrDefault() ?? UtcIso(DateTime.UtcNow);
            var ticketStatus = allVoided
                ? PosKitchenKdsHelper.Voided
                : PosKitchenKdsHelper.MergeStatus(show.Select(i => i.status), openLive > 0);
            tickets.Add(new
            {
                orderId = t.OrderId,
                orderNo = t.OrderNo,
                tableName = t.TableName,
                areaName = t.AreaName,
                channel = t.Channel,
                customerName = t.CustomerName,
                orderNote = string.IsNullOrEmpty(t.OrderNote) ? null : t.OrderNote,
                orderType = t.OrderType,
                resourceId = t.ResourceId,
                sentAt,
                status = ticketStatus,
                items = show,
            });
        }

        return Ok(AppResponse<object>.Success(new { tickets, at = UtcIso(DateTime.UtcNow) }));
    }

    sealed class KdsTicketAcc
    {
        public Guid OrderId { get; set; }
        public string? OrderNo { get; set; }
        public string? TableName { get; set; }
        public string? AreaName { get; set; }
        public string? Channel { get; set; }
        public string? CustomerName { get; set; }
        /// <summary>Ghi chú cả đơn, đã bỏ câu hệ thống tự ghi (như phiếu bếp in giấy và tem).</summary>
        public string? OrderNote { get; set; }
        public Guid? ResourceId { get; set; }
        public string OrderType { get; set; } = PosKitchenKdsHelper.Takeaway;
        public List<KdsItemAcc> Items { get; } = [];
    }

    /// <summary>Thành phần các combo trong [productIds] (sản phẩm không phải combo thì không có khóa).</summary>
    internal static async Task<Dictionary<Guid, List<(string Name, decimal Qty)>>> ComboPartsAsync(
        ZKTecoDbContext db, Guid storeId, IEnumerable<Guid?> productIds)
    {
        var ids = productIds.Where(x => x != null).Select(x => x!.Value).Distinct().ToList();
        if (ids.Count == 0) return [];
        var parts = await db.PosProductComboLines.AsNoTracking()
            .Where(c => ids.Contains(c.ComboProductId) && c.StoreId == storeId && c.Deleted == null
                && c.ComponentProduct != null && c.ComponentProduct.Deleted == null)
            .OrderBy(c => c.CreatedAt)
            .Select(c => new { c.ComboProductId, Name = c.ComponentProduct!.Name, c.Qty })
            .ToListAsync();
        return parts.GroupBy(c => c.ComboProductId)
            .ToDictionary(g => g.Key, g => g.Select(c => (c.Name, c.Qty)).ToList());
    }

    /// <summary>Món con của combo cho [comboQty] phần (SL món con × số combo đang làm) — null nếu không phải combo.</summary>
    internal static List<KdsComponent>? ComboComponents(
        Dictionary<Guid, List<(string Name, decimal Qty)>> parts, Guid? productId, decimal comboQty)
    {
        if (productId is not Guid id || !parts.TryGetValue(id, out var list) || list.Count == 0) return null;
        return list.Select(p => new KdsComponent(p.Name, p.Qty * comboQty)).ToList();
    }

    internal sealed record KdsComponent(string Name, decimal Qty);

    /// <summary>
    /// Ghi chú phiếu bếp in: món con combo «- 2 Cà phê» (giống app — «-» in được ở chế độ chữ máy nhiệt)
    /// rồi topping / ghi chú món.
    /// </summary>
    internal static string? KitchenNoteWithCombo(List<KdsComponent>? parts, string? note)
    {
        var lines = (parts ?? [])
            .Where(p => !string.IsNullOrWhiteSpace(p.Name))
            .Select(p => $"- {p.Qty.ToString("0.###", System.Globalization.CultureInfo.GetCultureInfo("vi-VN"))} {p.Name.Trim()}")
            .ToList();
        if (!string.IsNullOrWhiteSpace(note)) lines.Add(note.Trim());
        return lines.Count == 0 ? null : string.Join("\n", lines);
    }

    sealed class KdsItemAcc
    {
        public Guid Id { get; set; }
        public string? Part { get; set; }
        public Guid? ProductId { get; set; }
        public string ProductName { get; set; } = "";
        public List<KdsComponent>? Components { get; set; }
        public decimal Qty { get; set; }
        public decimal SentQty { get; set; }
        public decimal DoneQty { get; set; }
        public string? UnitName { get; set; }
        public string? Note { get; set; }
        public string Status { get; set; } = PosKitchenKdsHelper.Queued;
        public string? SentAt { get; set; }
        public Guid? PrinterId { get; set; }
        public DateTime? SortAt { get; set; }
    }

    [HttpPost("lines/prep-batch")]
    [RequireModulePermission("PosKds", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> PrepBatch([FromBody] PrepBatchDto? dto)
    {
        var storeId = RequiredStoreId;
        var status = PosKitchenKdsHelper.Normalize(dto?.Status);
        if (status is not (PosKitchenKdsHelper.Queued or PosKitchenKdsHelper.Cooking
            or PosKitchenKdsHelper.Ready or PosKitchenKdsHelper.Done))
            return BadRequest(AppResponse<object>.Fail("Trạng thái không hợp lệ"));
        var ids = (dto?.Ids ?? [])
            .Where(x => x != Guid.Empty)
            .Distinct()
            .Take(400)
            .ToList();
        if (ids.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chưa chọn món"));

        var lines = await ScopeLines(db.PosSaleOrderLines.AsTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null && ids.Contains(l.Id)), storeId)
            .ToListAsync();
        if (lines.Count == 0)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy món"));

        var cookedBefore = lines.ToDictionary(l => l.Id, PosKitchenKdsHelper.CookedQty);
        var now = DateTime.UtcNow;
        foreach (var line in lines)
        {
            if (line.KitchenSentQty <= 0) continue;
            PosKitchenKdsHelper.ApplyStatus(line, status,
                dto?.SeenSentQty != null && dto.SeenSentQty.TryGetValue(line.Id, out var seenQty) ? seenQty : null,
                dto?.KeepCookedQty != null && dto.KeepCookedQty.TryGetValue(line.Id, out var keepQty) ? keepQty : null,
                dto?.CookOnly?.Contains(line.Id) == true);
            PosKitchenKdsHelper.StampKitchenDone(line, now);
            line.UpdatedAt = now;
            line.UpdatedBy = CurrentUserEmail;
        }
        await db.SaveChangesAsync();
        PosFloorRealtimeHelper.Notify(hub, storeId, "kds");
        await NotifyCookedAsync(storeId, lines, cookedBefore);
        return Ok(AppResponse<object>.Success(new { updated = lines.Count, status }));
    }

    [HttpPost("lines/{id:guid}/prep")]
    [RequireModulePermission("PosKds", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> PrepLine(Guid id, [FromBody] PrepDto? dto)
    {
        var storeId = RequiredStoreId;
        var status = PosKitchenKdsHelper.Normalize(dto?.Status);
        if (status is not (PosKitchenKdsHelper.Queued or PosKitchenKdsHelper.Cooking
            or PosKitchenKdsHelper.Ready or PosKitchenKdsHelper.Done))
            return BadRequest(AppResponse<object>.Fail("Trạng thái không hợp lệ"));

        var line = await ScopeLines(db.PosSaleOrderLines.AsTracking()
            .Where(l => l.Id == id && l.StoreId == storeId && l.Deleted == null), storeId)
            .FirstOrDefaultAsync();
        if (line == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy món"));
        if (line.KitchenSentQty <= 0)
            return BadRequest(AppResponse<object>.Fail("Món chưa báo bếp"));

        var cookedBefore = new Dictionary<Guid, decimal> { [line.Id] = PosKitchenKdsHelper.CookedQty(line) };
        PosKitchenKdsHelper.ApplyStatus(line, status, dto?.SeenSentQty, dto?.KeepCookedQty, dto?.CookOnly == true);
        PosKitchenKdsHelper.StampKitchenDone(line, DateTime.UtcNow);
        line.UpdatedAt = DateTime.UtcNow;
        line.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        PosFloorRealtimeHelper.Notify(hub, storeId, "kds", orderId: line.SaleOrderId);
        await NotifyCookedAsync(storeId, [line], cookedBefore);
        return Ok(AppResponse<object>.Success(new
        {
            id = line.Id,
            status = line.KitchenPrepStatus,
            doneQty = line.KitchenDoneQty,
            sentQty = line.KitchenSentQty,
        }));
    }

    [HttpPost("tickets/{orderId:guid}/bump")]
    [RequireModulePermission("PosKds", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> Bump(Guid orderId, [FromBody] BumpDto? dto = null,
        [FromQuery] Guid? printerId = null)
    {
        var storeId = RequiredStoreId;
        var lines = await ScopeLines(db.PosSaleOrderLines.AsTracking()
            .Where(l => l.SaleOrderId == orderId && l.StoreId == storeId && l.Deleted == null
                && l.KitchenSentQty > l.KitchenDoneQty), storeId)
            .ToListAsync();
        // Bấm «Xong» ở một trạm chỉ đóng món trạm đó đang hiện. Màn bếp gửi danh sách món đang thấy (seenSentQty):
        // trước đây máy chủ đóng MỌI món chưa xong của đơn — món của trạm khác (bar, bếp lạnh) biến mất khi bếp
        // nóng bấm Xong. App cũ không gửi danh sách / trạm → đóng cả đơn như trước.
        if (dto?.SeenSentQty is { Count: > 0 } seen)
            lines = lines.Where(l => seen.ContainsKey(l.Id)).ToList();
        if (lines.Count > 0 && await StationScopeAsync(storeId, printerId) is { } station)
        {
            var printerOf = await LinePrinterIdsAsync(lines.Select(l => l.ProductId));
            lines = lines.Where(l => station.Matches(printerOf.GetValueOrDefault(l.ProductId))).ToList();
        }
        if (lines.Count == 0)
            return Ok(AppResponse<object>.Success(new { bumped = 0 }));
        var cookedBefore = lines.ToDictionary(l => l.Id, PosKitchenKdsHelper.CookedQty);
        var bumpAt = DateTime.UtcNow;
        foreach (var line in lines)
        {
            PosKitchenKdsHelper.Bump(line,
                dto?.SeenSentQty != null && dto.SeenSentQty.TryGetValue(line.Id, out var seenQty) ? seenQty : null);
            PosKitchenKdsHelper.StampKitchenDone(line, bumpAt);
            line.UpdatedAt = bumpAt;
            line.UpdatedBy = CurrentUserEmail;
        }
        await db.SaveChangesAsync();
        PosFloorRealtimeHelper.Notify(hub, storeId, "kds", orderId: orderId);
        await NotifyCookedAsync(storeId, lines, cookedBefore);
        return Ok(AppResponse<object>.Success(new { bumped = lines.Count }));
    }

    /// <summary>Máy in bếp của món (gán món, không có thì gán nhóm) — cùng cách màn bếp xếp món vào trạm.</summary>
    async Task<Dictionary<Guid, Guid?>> LinePrinterIdsAsync(IEnumerable<Guid> productIds)
    {
        var ids = productIds.Distinct().ToList();
        return await (
            from p in db.PosProducts.AsNoTracking()
            join cat in db.PosProductCategories.AsNoTracking() on p.CategoryId equals cat.Id into cats
            from cat in cats.DefaultIfEmpty()
            where ids.Contains(p.Id)
            select new { p.Id, PrinterId = p.DefaultPrinterId ?? cat.DefaultPrinterId }
        ).ToDictionaryAsync(x => x.Id, x => x.PrinterId);
    }

    /// <summary>
    /// Báo người gọi món (phục vụ) khi bếp làm xong — app nhân viên không phải mở màn bếp để canh. Chỉ báo số phần vừa
    /// xong; bếp đóng 2 phần đang thấy trong lúc khách gọi thêm 1 thì vẫn báo 2 phần đó.
    /// </summary>
    private Task NotifyCookedAsync(
        Guid storeId, IEnumerable<PosSaleOrderLine> lines, IReadOnlyDictionary<Guid, decimal> cookedBefore)
    {
        var rows = lines
            .Select(l => (l.SaleOrderId, l.ProductName,
                Qty: PosKitchenKdsHelper.NewlyCookedQty(l, cookedBefore.GetValueOrDefault(l.Id)), l.CreatedBy))
            .Where(r => r.Qty > 0)
            .ToList();
        return PosNotificationHelper.NotifyKitchenReadyAsync(
            notifications, db, storeId, rows, CurrentUserId);
    }

    /// <summary>
    /// Vé đã ra món trong [hours] giờ gần nhất (mới nhất trước) — ngăn «Đã xong» trên KDS. Mỗi vé kèm thời gian
    /// chế biến (gửi bếp → bếp làm xong); <c>stats</c> = tóm tắt hôm nay: số vé, trung bình phút, số vé trễ
    /// (chế biến ≥ [lateMinutes]).
    /// </summary>
    [HttpGet("recent-done")]
    [RequireModulePermission("PosKds", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> RecentDone(
        [FromQuery] Guid? printerId = null,
        [FromQuery] int hours = RecallWindowHours,
        [FromQuery] int take = 40,
        [FromQuery] int lateMinutes = 15)
    {
        var storeId = RequiredStoreId;
        var since = DateTime.UtcNow.AddHours(-Math.Clamp(hours, 1, 48));
        var scopedOrders = ScopedOrders(storeId);
        var rows = await (
            from line in db.PosSaleOrderLines.AsNoTracking()
            join order in scopedOrders on line.SaleOrderId equals order.Id
            join product in db.PosProducts.AsNoTracking() on line.ProductId equals product.Id
            join cat in db.PosProductCategories.AsNoTracking() on product.CategoryId equals cat.Id into cats
            from cat in cats.DefaultIfEmpty()
            where line.StoreId == storeId && line.Deleted == null && order.Deleted == null
                && line.KitchenSentQty > 0 && line.KitchenDoneQty > 0
                && (line.KitchenPrepStatus == PosKitchenKdsHelper.Done || line.KitchenDoneQty >= line.KitchenSentQty)
                && (line.KitchenDoneAt ?? line.UpdatedAt) != null && (line.KitchenDoneAt ?? line.UpdatedAt) >= since
            select new
            {
                line.SaleOrderId,
                line.ProductName,
                line.KitchenDoneQty,
                line.UnitName,
                DoneAt = (line.KitchenDoneAt ?? line.UpdatedAt)!.Value,
                line.KitchenDoneAt,
                line.KitchenSentAt,
                order.OrderNo,
                order.ServiceResourceId,
                order.ResourceSessionId,
                order.IsDelivery,
                order.SalesChannel,
                order.CustomerName,
                PrinterId = product.DefaultPrinterId ?? cat.DefaultPrinterId,
            }).ToListAsync();
        var station = await StationScopeAsync(storeId, printerId);
        if (station != null)
            rows = rows.Where(r => station.Matches(r.PrinterId)).ToList();

        var resourceIds = rows.Where(r => r.ServiceResourceId != null)
            .Select(r => r.ServiceResourceId!.Value).Distinct().ToList();
        var resources = resourceIds.Count == 0
            ? new Dictionary<Guid, (string Name, string? Area)>()
            : await db.PosServiceResources.AsNoTracking()
                .Include(r => r.Area)
                .Where(r => resourceIds.Contains(r.Id))
                .ToDictionaryAsync(r => r.Id, r => (Name: r.Name, Area: r.Area != null ? r.Area.Name : (string?)null));

        var orders = rows.GroupBy(r => r.SaleOrderId)
            .Select(g =>
            {
                var first = g.First();
                (string Name, string? Area) res = default;
                var hasRes = first.ServiceResourceId is Guid rid && resources.TryGetValue(rid, out res);
                var prep = g.Select(r => PrepSeconds(r.KitchenSentAt, r.KitchenDoneAt))
                    .Where(x => x != null).Select(x => x!.Value).DefaultIfEmpty(-1).Max();
                return new
                {
                    orderId = g.Key,
                    orderNo = first.OrderNo,
                    tableName = hasRes ? res.Name : null,
                    areaName = hasRes ? res.Area : null,
                    channel = first.SalesChannel,
                    customerName = first.CustomerName,
                    orderType = PosKitchenKdsHelper.OrderType(first.IsDelivery, first.SalesChannel,
                        first.ServiceResourceId != null || first.ResourceSessionId != null),
                    doneAt = UtcIso(g.Max(r => r.DoneAt)),
                    doneAtRaw = g.Max(r => r.DoneAt),
                    prepSeconds = prep >= 0 ? (int?)prep : null,
                    items = g.OrderBy(r => r.ProductName).Select(r => new
                    {
                        productName = r.ProductName,
                        qty = r.KitchenDoneQty,
                        unitName = r.UnitName,
                    }).ToList(),
                };
            })
            .OrderByDescending(o => o.doneAtRaw)
            .Take(Math.Clamp(take, 1, 100))
            .Select(o => new
            {
                o.orderId, o.orderNo, o.tableName, o.areaName, o.channel, o.customerName, o.orderType, o.doneAt,
                o.prepSeconds, o.items,
            })
            .ToList();

        var stats = await TodayPrepStatsAsync(storeId, scopedOrders, station, Math.Clamp(lateMinutes, 1, 120));
        return Ok(AppResponse<object>.Success(new { orders, hours = Math.Clamp(hours, 1, 48), stats }));
    }

    /// <summary>Giây chế biến (gửi bếp → bếp xong); null nếu thiếu mốc / mốc sai thứ tự.</summary>
    internal static int? PrepSeconds(DateTime? sentAt, DateTime? doneAt)
    {
        if (sentAt is not DateTime s || doneAt is not DateTime d || d < s) return null;
        return (int)Math.Round((d - s).TotalSeconds);
    }

    /// <summary>
    /// Thời gian chế biến hôm nay (ngày giờ Việt Nam): mỗi lượt gửi bếp của một đơn là một vé, thời gian vé = món
    /// làm lâu nhất. Chỉ tính món bếp bấm xong trên KDS (có mốc KitchenDoneAt).
    /// </summary>
    async Task<object> TodayPrepStatsAsync(
        Guid storeId, IQueryable<PosSaleOrder> scopedOrders, KdsStationScope? station, int lateMinutes)
    {
        var dayStart = VnTimeHelper.VnLocalToUtcWall(VnTimeHelper.NowVn().Date);
        var rows = await (
            from line in db.PosSaleOrderLines.AsNoTracking()
            join order in scopedOrders on line.SaleOrderId equals order.Id
            join product in db.PosProducts.AsNoTracking() on line.ProductId equals product.Id
            join cat in db.PosProductCategories.AsNoTracking() on product.CategoryId equals cat.Id into cats
            from cat in cats.DefaultIfEmpty()
            where line.StoreId == storeId && line.Deleted == null
                && line.KitchenDoneAt != null && line.KitchenDoneAt >= dayStart && line.KitchenSentAt != null
            select new
            {
                line.SaleOrderId,
                line.KitchenSentAt,
                line.KitchenDoneAt,
                PrinterId = product.DefaultPrinterId ?? cat.DefaultPrinterId,
            }).ToListAsync();
        if (station != null)
            rows = rows.Where(r => station.Matches(r.PrinterId)).ToList();
        var tickets = rows
            .GroupBy(r => (r.SaleOrderId, Round: r.KitchenSentAt!.Value.Ticks / TimeSpan.TicksPerMinute))
            .Select(g => g.Select(r => PrepSeconds(r.KitchenSentAt, r.KitchenDoneAt)).Where(x => x != null).Max())
            .Where(x => x != null)
            .Select(x => x!.Value)
            .ToList();
        var avg = tickets.Count == 0 ? 0 : tickets.Average() / 60.0;
        return new
        {
            tickets = tickets.Count,
            avgMinutes = Math.Round(avg, 1),
            lateTickets = tickets.Count(x => x >= lateMinutes * 60),
            lateMinutes,
        };
    }

    /// <summary>
    /// Bếp báo hết món trong ngày kinh doanh (như nút «Hết món hôm nay» ở màn bán) — qua ngày tự mở bán lại.
    /// Quyền bếp (KDS · Thêm), không cần quyền bán hàng / hàng hóa. Máy bán nhận «catalogChanged» tự khóa món.
    /// </summary>
    [HttpPost("products/{productId:guid}/daily-sold-out")]
    [RequireModulePermission("PosKds", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> DailySoldOut(Guid productId, [FromBody] SoldOutDto? dto)
    {
        var storeId = RequiredStoreId;
        var soldOut = dto?.SoldOut ?? true;
        var hour = await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => (int?)s.ReportDayStartHour)
            .FirstOrDefaultAsync() ?? 0;
        var bizDate = PosDailySoldOutHelper.BusinessDate(hour);
        var product = await db.PosProducts.AsTracking()
            .FirstOrDefaultAsync(p => p.Id == productId && p.StoreId == storeId && p.Deleted == null);
        if (product == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy món"));
        product.DailySoldOutOn = soldOut ? bizDate.Date : null;
        product.UpdatedAt = DateTime.UtcNow;
        product.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        PosFloorRealtimeHelper.Notify(hub, storeId, "catalogChanged");
        return Ok(AppResponse<object>.Success(new { productId, isDailySoldOut = soldOut }));
    }

    [HttpPost("tickets/{orderId:guid}/recall")]
    [RequireModulePermission("PosKds", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> Recall(Guid orderId)
    {
        var storeId = RequiredStoreId;
        var since = DateTime.UtcNow.AddHours(-RecallWindowHours);
        var lines = await ScopeLines(db.PosSaleOrderLines.AsTracking()
            .Where(l => l.SaleOrderId == orderId && l.StoreId == storeId && l.Deleted == null
                && l.KitchenSentQty > 0
                && (l.KitchenPrepStatus == PosKitchenKdsHelper.Done || l.KitchenDoneQty >= l.KitchenSentQty)
                && (l.UpdatedAt ?? l.KitchenSentAt ?? l.CreatedAt) >= since), storeId)
            .ToListAsync();
        if (lines.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Không có món để gọi lại"));
        foreach (var line in lines)
        {
            PosKitchenKdsHelper.Recall(line);
            line.UpdatedAt = DateTime.UtcNow;
            line.UpdatedBy = CurrentUserEmail;
        }
        await db.SaveChangesAsync();
        PosFloorRealtimeHelper.Notify(hub, storeId, "kds", orderId: orderId);
        return Ok(AppResponse<object>.Success(new { recalled = lines.Count }));
    }

    [HttpPost("voids/ack")]
    [RequireModulePermission("PosKds", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> AckVoids([FromBody] AckVoidsDto? dto)
    {
        var storeId = RequiredStoreId;
        var ids = (dto?.Ids ?? [])
            .Where(x => x != Guid.Empty)
            .Distinct()
            .Take(400)
            .ToList();
        if (ids.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chưa chọn phiếu hủy"));
        var n = await MarkVoidsAcked(storeId, ids: ids);
        await db.SaveChangesAsync();
        PosFloorRealtimeHelper.Notify(hub, storeId, "kds");
        return Ok(AppResponse<object>.Success(new { acked = n }));
    }

    async Task<int> MarkVoidsAcked(
        Guid storeId,
        List<Guid>? ids = null,
        Guid? saleOrderId = null)
    {
        var q = db.PosKitchenVoidSlips.AsTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null && v.KdsAckedAt == null);
        if (ids is { Count: > 0 })
            q = q.Where(v => ids.Contains(v.Id));
        else if (saleOrderId is Guid oid && oid != Guid.Empty)
            q = q.Where(v => v.SaleOrderId == oid || v.Id == oid);
        else
            return 0;
        var rows = await q.ToListAsync();
        if (BranchScoped && rows.Count > 0)
        {
            // Không xác nhận phiếu hủy của chi nhánh khác.
            var orderIds = rows.Where(v => v.SaleOrderId != null).Select(v => v.SaleOrderId!.Value).Distinct().ToList();
            // Gồm cả đơn đã xóa mềm (đơn tạm vừa hủy / trả bàn) — màn bếp vẫn hiện phiếu hủy của các đơn đó (xem tickets);
            // trước đây bộ lọc mặc định loại chúng → «Đồng ý» trả thành công nhưng không ghi gì, thẻ hiện lại.
            var inScope = (await db.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
                    .Where(o => o.StoreId == storeId && orderIds.Contains(o.Id))
                    .ApplyBranchScope(Branch)
                    .Select(o => o.Id).ToListAsync())
                .ToHashSet();
            var resIds = rows.Where(v => v.SaleOrderId == null && v.ServiceResourceId != null)
                .Select(v => v.ServiceResourceId!.Value).Distinct().ToList();
            var resBranch = resIds.Count == 0
                ? new Dictionary<Guid, Guid?>()
                : await db.PosServiceResources.AsNoTracking()
                    .Where(r => resIds.Contains(r.Id))
                    .ToDictionaryAsync(r => r.Id, r => r.BranchId);
            var ctx = Branch;
            rows = rows.Where(v => v.SaleOrderId is Guid oid
                    ? inScope.Contains(oid)
                    : BranchInScope(ctx, v.ServiceResourceId is Guid rid && resBranch.TryGetValue(rid, out var bid) ? bid : null))
                .ToList();
        }
        var now = DateTime.UtcNow;
        foreach (var v in rows)
        {
            v.KdsAckedAt = now;
            v.UpdatedAt = now;
            v.UpdatedBy = CurrentUserEmail;
        }
        return rows.Count;
    }

    static string StationKey(string? name) => (name ?? "").Trim().ToLowerInvariant();

    /// <summary>Máy in làm trạm bếp của cửa hàng.</summary>
    /// <param name="RoutePrinterIds">Máy có vai Phiếu bếp / Tem (trạm hiện trong danh sách chọn).</param>
    /// <param name="KnownIds">Mọi máy in (chưa xóa) cùng tên với một trạm — món gán máy ngoài danh sách này coi như
    /// chưa gán.</param>
    /// <param name="DefaultPrinterId">Máy nhận phiếu bếp của món chưa gán (quy tắc chung
    /// <see cref="PosKitchenDefaultPrinter"/>) — trạm của nó nhận món chưa gán.</param>
    sealed record StationModel(
        List<Guid> RoutePrinterIds,
        HashSet<Guid> KnownIds,
        Guid? DefaultPrinterId,
        string? DefaultNameKey,
        HashSet<Guid> CopyAllIds,
        List<(Guid Id, string? Name, bool Deleted)> Printers);

    async Task<StationModel> LoadStationModelAsync(Guid storeId)
    {
        var kitchenTypes = new[] { PosPrintDocumentType.KitchenSlip, PosPrintDocumentType.KitchenLabel };
        var routes = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null && kitchenTypes.Contains(r.DocumentType))
            .Select(r => new { r.PrinterId, r.DocumentType, r.CreatedAt, r.IsActive })
            .ToListAsync();
        var printers = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId)
            .Select(p => new
            {
                p.Id, p.Name, p.Deleted, p.IsActive, p.IsDefault, p.KitchenCopyAll, p.SortOrder,
                p.ConnectionType, p.IsDeviceLocal, p.HealthStatus,
            })
            .ToListAsync();
        var routeIds = routes.Select(r => r.PrinterId).Distinct().ToList();
        var live = printers.Where(p => p.Deleted == null && p.IsActive && routeIds.Contains(p.Id)).ToList();
        var stationNames = live.Select(p => StationKey(p.Name)).Where(k => k.Length > 0).ToHashSet();
        // Máy đã tắt («Tắt máy in cũ» chỉ IsActive=false, không gỡ gán món) coi như chưa gán — trừ khi cùng tên một
        // trạm còn chạy (hiện ở trạm đó). Trước đây máy tắt vẫn «đã biết» → món gán nó không vào trạm nào, biến khỏi
        // KDS; phiếu in thì đã rơi về máy bếp mặc định (EnqueueJobAsync).
        var known = printers
            .Where(p => p.Deleted == null
                && ((p.IsActive && routeIds.Contains(p.Id)) || stationNames.Contains(StationKey(p.Name))))
            .Select(p => p.Id)
            .ToHashSet();
        var slipAt = routes.Where(r => r.DocumentType == PosPrintDocumentType.KitchenSlip && r.IsActive)
            .GroupBy(r => r.PrinterId)
            .ToDictionary(g => g.Key, g => g.Min(r => r.CreatedAt));
        // Cùng quy tắc với máy nhận phiếu bếp món chưa gán khi in (PosKitchenDefaultPrinter), trừ bước né máy đang
        // lỗi — món không nhảy trạm theo tình trạng máy in.
        var def = PosKitchenDefaultPrinter.Order(live.Where(p => slipAt.ContainsKey(p.Id)),
                p => new PosKitchenDefaultPrinter.Candidate(p.Id, p.ConnectionType, p.IsDeviceLocal, p.IsDefault,
                    p.HealthStatus, slipAt[p.Id], p.SortOrder), considerHealth: false)
            .FirstOrDefault();
        var copyAll = printers.Where(p => p.Deleted == null && p.IsActive && p.KitchenCopyAll).Select(p => p.Id).ToHashSet();
        return new StationModel(
            routeIds, known, def?.Id, def == null ? null : StationKey(def.Name), copyAll,
            printers.Select(p => (p.Id, (string?)p.Name, p.Deleted != null)).ToList());
    }

    /// <summary>Món / phiếu hủy thuộc trạm đang xem.</summary>
    internal sealed record KdsStationScope(HashSet<Guid> Siblings, HashSet<Guid> Known, bool TakesUnassigned, bool CopyAll)
    {
        public bool Matches(Guid? printerId) =>
            CopyAll
            || (printerId is Guid p && Siblings.Contains(p))
            || (TakesUnassigned && (printerId is not Guid q || !Known.Contains(q)));
    }

    /// <summary>
    /// Trạm bếp = các máy in cùng tên với máy được chọn (máy in mỗi thiết bị có thể trùng tên). Trạm của máy nhận
    /// phiếu bếp món chưa gán cũng nhận món chưa gán máy in — trước đây món chưa gán không hiện ở trạm nào.
    /// Máy «nhận mọi món» (phiếu tổng) thấy mọi món. Null = không lọc trạm.
    /// </summary>
    async Task<KdsStationScope?> StationScopeAsync(Guid storeId, Guid? printerId)
    {
        if (printerId is not Guid pid || pid == Guid.Empty) return null;
        var m = await LoadStationModelAsync(storeId);
        var selected = m.Printers.FirstOrDefault(p => p.Id == pid);
        var key = StationKey(selected.Name);
        var siblings = selected.Id == Guid.Empty || key.Length == 0
            ? new HashSet<Guid> { pid }
            : m.Printers.Where(p => !p.Deleted && StationKey(p.Name) == key).Select(p => p.Id).ToHashSet();
        siblings.Add(pid);
        var takesUnassigned = m.DefaultPrinterId is Guid d
            && (siblings.Contains(d) || (key.Length > 0 && key == m.DefaultNameKey));
        return new KdsStationScope(siblings, m.KnownIds, takesUnassigned, m.CopyAllIds.Overlaps(siblings));
    }

    /// KitchenSentAt lưu UTC trên cột timestamp without time zone — trả ISO có Z để client không +7 giờ.
    static string? UtcIso(DateTime? value)
    {
        if (value == null) return null;
        var utc = DateTime.SpecifyKind(value.Value, DateTimeKind.Utc);
        return utc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'");
    }

    static string? KitchenNote(string? toppingsJson, string? lineNote) =>
        PosSaleStockHelper.FormatToppingKitchenNote(toppingsJson, lineNote);
}
