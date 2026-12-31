using System.Data;
using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Api.Services.Shipping;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// QR order tại bàn: khách (anonymous) gọi món; server ghi đơn bàn + (tuỳ setting) enqueue phiếu bếp Agent.
/// </summary>
[ApiController]
[Route("api/pos/qr-order")]
[Authorize]
public class PosQrTableOrderController(
    ZKTecoDbContext db,
    IPosPrintDispatchService dispatch,
    IHubContext<AttendanceHub> hub,
    IMemoryCache cache,
    IWebHostEnvironment env,
    IConfiguration config,
    ISystemNotificationService notificationService,
    PosShippingService shipping,
    PosQrMenuService qrMenu,
    IPosTingeePaidOrderService tingeePaid,
    ZKTecoADMS.Api.Services.EInvoice.PosEInvoiceAutoIssuer eInvoiceAuto) : AuthenticatedControllerBase
{
    public class QrOrderItemDto
    {
        public Guid ProductId { get; set; }
        public Guid? VariantId { get; set; }
        public Guid? UnitId { get; set; }
        public List<Guid>? ToppingIds { get; set; }
        public decimal Qty { get; set; }
        public string? Note { get; set; }
    }

    public class QrGuestLocationDto
    {
        public double? Lat { get; set; }
        public double? Lng { get; set; }
    }

    public class QrOrderSubmitDto : QrGuestLocationDto
    {
        public List<QrOrderItemDto>? Items { get; set; }
        public string? ClientRequestId { get; set; }
        /// <summary>Đặt online ngoài quán: tên / SĐT / địa chỉ — quán gọi lại.</summary>
        public string? GuestName { get; set; }
        public string? GuestPhone { get; set; }
        public string? GuestAddress { get; set; }
        public string? GuestProvince { get; set; }
        public string? GuestWard { get; set; }
        public string? GuestAddressDetail { get; set; }
        public string? GuestNote { get; set; }
    }

    [HttpGet("/o/{token}")]
    [AllowAnonymous]
    [Produces("text/html")]
    public IActionResult GuestPretty(string token) => GuestPage(token);

    [HttpGet("brand/default-logo")]
    [AllowAnonymous]
    public IActionResult DefaultBrandLogo()
    {
        var path = ResolveDefaultLogoPath();
        if (path == null) return NotFound();
        return PhysicalFile(path, "image/png");
    }

    [HttpGet("{token}/page")]
    [AllowAnonymous]
    [Produces("text/html")]
    public IActionResult GuestPage(string token)
    {
        if (string.IsNullOrWhiteSpace(token)) return NotFound("Thiếu mã bàn");
        var html = ReadGuestHtml();
        if (html == null)
            return NotFound("Thiếu trang gọi món");
        var api = PublicBase();
        var boot =
            $"<script>window.__SBOX_API__={System.Text.Json.JsonSerializer.Serialize(api)};"
            + $"window.__SBOX_TOKEN__={System.Text.Json.JsonSerializer.Serialize(token.Trim())};</script>";
        html = html.Contains("<!--SBOX_BOOT-->")
            ? html.Replace("<!--SBOX_BOOT-->", boot)
            : html.Replace("</head>", boot + "</head>");
        return Content(html, "text/html; charset=utf-8");
    }

    [HttpGet("{token}")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<object>>> GetMenu(string token, [FromQuery] bool pay = false)
    {
        var ctx = await ResolveAnyAsync(token);
        if (ctx.Error != null) return ctx.Error;
        var store = ctx.Ctx!.Store;
        var settings = ctx.Ctx.Settings;
        var menu = await BuildMenuAsync(store, ctx.Ctx.Resource, settings, ctx.Ctx.IsOnline, payOnly: pay);
        return Ok(AppResponse<object>.Success(menu));
    }

    [HttpPost("{token}/items")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<object>>> Submit(string token, [FromBody] QrOrderSubmitDto? dto)
    {
        var ctx = await ResolveAnyAsync(token);
        if (ctx.Error != null) return ctx.Error;
        var store = ctx.Ctx!.Store;
        var resource = ctx.Ctx.Resource;
        var settings = ctx.Ctx.Settings;
        var isOnline = ctx.Ctx.IsOnline;

        if (!isOnline)
        {
            var lockFail = await EnforceQrGuestAsync(store.Id, settings, dto?.Lat, dto?.Lng);
            if (lockFail != null) return lockFail;
            if (QrOrderLockHelper.Parse(settings.ExtraJson).RequireOpenSession)
            {
                var openSession = await db.PosResourceSessions.AsNoTracking()
                    .Where(s => s.ResourceId == resource!.Id && s.Deleted == null
                        && (s.Status == PosResourceSessionStatus.Open
                            || s.Status == PosResourceSessionStatus.Paused))
                    .OrderByDescending(s => s.StartedAt)
                    .FirstOrDefaultAsync();
                var opened = false;
                if (openSession?.SaleOrderId is Guid openOid)
                {
                    opened = await db.PosSaleOrders.AsNoTracking()
                        .AnyAsync(o => o.Id == openOid && o.Deleted == null
                            && o.Status == PosSaleOrderStatus.Draft);
                }
                if (!opened)
                    return BadRequest(AppResponse<object>.Fail(
                        "Thu ngân chưa mở bàn — không gọi món từ ngoài quán"));
            }
        }

        foreach (var x in dto?.Items ?? []) x.Qty = PosQtyRules.Clean(x.Qty);
        var rawItems = dto?.Items?
            .Where(x => x.ProductId != Guid.Empty && x.Qty > 0)
            .ToList() ?? [];
        if (rawItems.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chọn món để đặt hàng"));
        if (rawItems.Count > 20)
            return BadRequest(AppResponse<object>.Fail("Mỗi lần gửi tối đa 20 món"));

        // Giới hạn theo từng thiết bị (IP) + trần chung cho cả cửa hàng — một người spam không chặn được khách khác.
        if (!TryGuestRateLimit($"qr-ip:{ClientIp()}", 40, out var ipFail)) return ipFail!;
        if (!TryGuestRateLimit($"qr-tok:{token}", 120, out var tokFail)) return tokFail!;
        var rateKey = $"qr-rate:{token}:{ClientIp()}";
        var n = cache.GetOrCreate(rateKey, e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1);
            e.Size = 1;
            return 0;
        });
        if (n >= 8)
            return BadRequest(AppResponse<object>.Fail("Gửi quá nhanh — đợi một phút rồi thử lại"));
        cache.Set(rateKey, n + 1, new MemoryCacheEntryOptions
        {
            AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1),
            Size = 1,
        });

        var reqId = (dto?.ClientRequestId ?? "").Trim();
        // Cùng mã yêu cầu gửi hai lần gần như đồng thời (khách bấm đúp, trang tự gửi lại khi lần đầu chưa trả về):
        // mã chỉ được ghi nhớ ở cuối, nên cả hai lượt đều không thấy nhau → món nhân đôi + hai phiếu bếp, đơn online
        // thành hai đơn. Lượt sau chờ lượt trước xong rồi nhận lại đúng kết quả của nó.
        using var reqGate = reqId.Length is > 8 and < 80
            ? await QrRequestGate.EnterAsync($"{store.Id:N}:{reqId}")
            : null;
        if (reqId.Length is > 8 and < 80)
        {
            if (TryGetQrRequest(token, store.Id, reqId, out var cachedQr))
                return Ok(AppResponse<object>.Success(cachedQr!));
        }

        var storeId = store.Id;
        var useCustomMenu = PosQrMenuService.UseCustomMenu(settings.ExtraJson);
        var menuMap = await qrMenu.LoadMapAsync(storeId);
        // Cùng bảng giá với thu ngân: khi thu ngân mở đơn để tính tiền, bảng giá mặc định được áp lại —
        // nếu QR lấy giá khác thì khách đặt một giá, trả một giá.
        var (defaultPriceList, priceOverrides) = await PosPriceListResolver.LoadDefaultForTodayAsync(db, storeId);
        var productIds = rawItems.Select(i => i.ProductId).Distinct().ToList();
        var products = await db.PosProducts.AsNoTracking()
            .Include(x => x.Category)
            .Where(x => productIds.Contains(x.Id) && x.StoreId == storeId && x.Deleted == null
                && x.IsActive && x.IsDirectSale && !x.IsTopping)
            .ToListAsync();
        var byId = products.ToDictionary(x => x.Id);

        var variantIds = rawItems.Where(i => i.VariantId.HasValue && i.VariantId != Guid.Empty)
            .Select(i => i.VariantId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants.AsNoTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId
                    && v.Deleted == null && v.IsActive)
                .ToDictionaryAsync(v => v.Id);
        if (!settings.AllowNegativeStock)
            await LimitToBranchStockAsync(storeId, isOnline ? settings.OnlineBranchId : resource?.BranchId, products, variants.Values);
        var variantCountByProduct = await db.PosProductVariants.AsNoTracking()
            .Where(v => productIds.Contains(v.ProductId) && v.StoreId == storeId
                && v.Deleted == null && v.IsActive)
            .GroupBy(v => v.ProductId)
            .ToDictionaryAsync(g => g.Key, g => g.Count());

        var unitIds = rawItems.Where(i => i.UnitId.HasValue && i.UnitId != Guid.Empty)
            .Select(i => i.UnitId!.Value).Distinct().ToList();
        var allProductUnits = await db.PosProductUnits.AsNoTracking()
            .Where(u => productIds.Contains(u.ProductId) && u.StoreId == storeId
                && u.Deleted == null && u.IsDirectSale)
            .ToListAsync();
        var units = unitIds.Count == 0
            ? new Dictionary<Guid, PosProductUnit>()
            : allProductUnits.Where(u => unitIds.Contains(u.Id))
                .ToDictionary(u => u.Id);
        var unitsByProduct = allProductUnits.GroupBy(u => u.ProductId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var toppingCatalog = await LoadToppingCatalogAsync(storeId, productIds);

        var resolved = new List<ResolvedQrLine>();
        foreach (var item in rawItems)
        {
            if (!byId.TryGetValue(item.ProductId, out var p))
                return BadRequest(AppResponse<object>.Fail("Có món không bán được trên QR"));
            if (!PosQrMenuService.IsProductAllowed(p.Id, menuMap, useCustomMenu, isOnline))
                return BadRequest(AppResponse<object>.Fail($"{p.Name} không có trong menu QR/online"));
            menuMap.TryGetValue(p.Id, out var menuItem);
            if (p.RequiresSerial)
                return BadRequest(AppResponse<object>.Fail($"{p.Name} cần thu ngân nhập seri"));
            if (p.ProductType == PosProductType.Service && PosServiceBillingHelper.IsTimed(p.ServiceBillingMode))
                return BadRequest(AppResponse<object>.Fail($"{p.Name} là dịch vụ tính giờ — gọi thu ngân"));
            if (PosDailySoldOutHelper.IsLockedToday(
                    p.DailySoldOutOn, PosDailySoldOutHelper.BusinessDate(settings.ReportDayStartHour)))
                return BadRequest(AppResponse<object>.Fail($"{p.Name} đã hết / tạm khóa hôm nay"));

            PosProductVariant? variant = null;
            var hasVariants = variantCountByProduct.GetValueOrDefault(p.Id) > 0;
            if (hasVariants)
            {
                if (item.VariantId is not Guid vid || vid == Guid.Empty
                    || !variants.TryGetValue(vid, out variant) || variant.ProductId != p.Id)
                    return BadRequest(AppResponse<object>.Fail($"Chọn biến thể cho {p.Name}"));
            }
            else if (item.VariantId.HasValue && item.VariantId != Guid.Empty)
                return BadRequest(AppResponse<object>.Fail($"{p.Name} không có biến thể đó"));

            PosProductUnit? unit = null;
            var productUnits = unitsByProduct.GetValueOrDefault(p.Id) ?? [];
            var pickUnits = !hasVariants && productUnits.Count > 0
                ? (productUnits.Count > 1
                    ? productUnits
                    : productUnits.Where(u => !u.IsBaseUnit).ToList())
                : [];
            var hasUnits = pickUnits.Count > 0;
            if (hasUnits)
            {
                if (item.UnitId is not Guid uid || uid == Guid.Empty
                    || !units.TryGetValue(uid, out unit) || unit.ProductId != p.Id)
                    return BadRequest(AppResponse<object>.Fail($"Chọn size / đơn vị cho {p.Name}"));
            }
            else if (item.UnitId.HasValue && item.UnitId != Guid.Empty)
                return BadRequest(AppResponse<object>.Fail($"{p.Name} không có đơn vị đó"));

            var allowed = toppingCatalog.GetValueOrDefault(p.Id);
            var toppingIds = (item.ToppingIds ?? [])
                .Where(id => id != Guid.Empty)
                .Distinct()
                .Take(12)
                .ToList();
            if (toppingIds.Count > 0 && (allowed == null || allowed.Count == 0))
                return BadRequest(AppResponse<object>.Fail($"{p.Name} không chọn topping"));
            var toppings = new List<QrToppingPick>();
            foreach (var tid in toppingIds)
            {
                if (allowed == null || !allowed.TryGetValue(tid, out var t))
                    return BadRequest(AppResponse<object>.Fail($"Topping không hợp lệ cho {p.Name}"));
                toppings.Add(t);
            }

            var qty = Math.Min(20, item.Qty);
            // Khách QR / online gửi 1,5 cho món không bán số lẻ (hay 0,5 gói buổi) trước đây được nhận,
            // rồi thu ngân lưu đơn bị từ chối. Chặn ngay như máy bán.
            if (!(p.ProductType == PosProductType.Service && PosServiceBillingHelper.IsTimed(p.ServiceBillingMode)))
            {
                var qtyErr = PosQtyRules.ValidateLineQty(p, qty, "Gọi món");
                if (qtyErr != null) return BadRequest(AppResponse<object>.Fail(qtyErr));
            }
            var unitPrice = PosPriceListResolver.ResolvePrice(priceOverrides, p.Id, variant?.Id, unit?.Id,
                unitOnlyVariant: variant != null && PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                ?? (variant != null
                    ? PosQrMenuService.ResolveVariantPrice(p, variant, menuItem)
                    : unit != null
                        ? PosQrMenuService.ResolveUnitPrice(p, unit, menuItem)
                        : PosQrMenuService.ResolveProductPrice(p, menuItem));
            if (!settings.AllowNegativeStock && p.ProductType == PosProductType.Goods)
            {
                var avail = variant != null
                    ? QrVariantAvailQty(p, variant)
                    : unit != null
                        ? QrUnitAvailQty(p, unit)
                        : (p.OnHandQty - p.ReservedQty);
                if (avail < qty)
                    return BadRequest(AppResponse<object>.Fail($"{p.Name} tạm hết"));
            }

            var note = string.IsNullOrWhiteSpace(item.Note) ? null : item.Note.Trim();
            if (note is { Length: > 200 }) note = note[..200];
            var toppingsJson = CanonicalToppingsJson(toppings);
            var extra = toppings.Sum(t => t.Price);
            var lineName = variant != null
                ? $"{p.Name} — {variant.Name}"
                : unit != null
                    ? $"{p.Name} — {unit.UnitName}"
                    : p.Name;
            resolved.Add(new ResolvedQrLine(
                p, variant, unit, qty, note, toppingsJson, extra, unitPrice, lineName));
        }

        var items = resolved
            .GroupBy(x => (x.Product.Id, VariantId: x.Variant?.Id, UnitId: x.Unit?.Id, x.ToppingsJson, Note: x.Note ?? ""))
            .Select(g =>
            {
                var first = g.First();
                return first with { Qty = Math.Min(20, g.Sum(x => x.Qty)) };
            })
            .ToList();

        if (isOnline)
            return await SubmitOnlineAsync(store, settings, items, dto, token, reqId, defaultPriceList);

        var lockOpts = QrOrderLockHelper.Parse(settings.ExtraJson);
        // Xác nhận đơn (mặc định tắt): ghi món nhưng không tự in / đánh dấu bếp.
        var needsConfirm = lockOpts.RequireOrderConfirmation;
        var autoPrint = settings.EnableQrOrderAutoPrint && !needsConfirm;
        var added = new List<(PosSaleOrderLine Line, decimal Qty, PosProduct Product)>();
        PosSaleOrder? order = null;
        PosResourceSession? session = null;
        var saved = false;
        // Khách gửi món đúng lúc thu ngân mở bàn trống: chung khóa sơ đồ với thu ngân, nếu không bàn có hai phiên
        // (món khách gọi nằm ở phiên không ai thấy).
        await using (await PosFloorOpGuard.HoldStoreFloorAsync(db, storeId))
        for (var attempt = 0; attempt < 5 && !saved; attempt++)
        {
            if (attempt > 0)
                db.ChangeTracker.Clear();
            added.Clear();
            await using var tx = await db.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
            try
            {
                var now = DateTime.UtcNow;
                session = await db.PosResourceSessions.AsTracking()
                    .FirstOrDefaultAsync(s => s.ResourceId == resource!.Id && s.Deleted == null
                        && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused));
                if (session == null)
                {
                    // Bàn vừa chuyển / gộp sang bàn khác (≤ 6 giờ), bàn cũ còn trống: khách vẫn mở trang QR bàn cũ
                    // gọi thêm → món theo sang bàn mới. Trước đây mở lại bàn cũ, bếp làm món cho bàn trống.
                    var since = now.AddHours(-6);
                    var moved = await db.PosResourceSessions.AsTracking()
                        .Where(s => s.MovedFromResourceId == resource!.Id && s.MovedFromAt > since
                            && s.StoreId == storeId && s.Deleted == null
                            && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused)
                            && db.PosSaleOrders.Any(o => o.Id == s.SaleOrderId && o.Deleted == null
                                && o.Status == PosSaleOrderStatus.Draft))
                        .OrderByDescending(s => s.MovedFromAt)
                        .FirstOrDefaultAsync();
                    var movedTo = moved == null
                        ? null
                        : await db.PosServiceResources.AsNoTracking()
                            .Include(r => r.Area)
                            .FirstOrDefaultAsync(r => r.Id == moved.ResourceId && r.StoreId == storeId && r.Deleted == null);
                    if (moved != null && movedTo != null)
                    {
                        session = moved;
                        resource = movedTo;
                    }
                }
                order = null;
                if (session?.SaleOrderId is Guid oid)
                {
                    order = await db.PosSaleOrders.AsTracking().Include(o => o.Lines)
                        .FirstOrDefaultAsync(o => o.Id == oid && o.StoreId == storeId && o.Deleted == null);
                    if (order != null && order.Status != PosSaleOrderStatus.Draft)
                    {
                        if (QrOrderLockHelper.Parse(settings.ExtraJson).RequireOpenSession)
                            return BadRequest(AppResponse<object>.Fail(
                                "Thu ngân chưa mở bàn — không gọi món từ ngoài quán"));
                        session.Status = PosResourceSessionStatus.Closed;
                        session.EndedAt = now;
                        session.UpdatedAt = now;
                        session = null;
                        order = null;
                    }
                }
                // Tổng dòng trước khi khách thêm món: Total chỉ cộng phần chênh để giữ voucher / điểm / giảm giá thu ngân
                // đã áp (trước đây tính lại Total = Σ dòng − giảm giá → mất voucher, điểm).
                var linesBefore = order?.Lines.Where(l => l.Deleted == null).DistinctBy(l => l.Id).Sum(l => l.LineTotal) ?? 0m;

                if (session == null || order == null)
                {
                    if (QrOrderLockHelper.Parse(settings.ExtraJson).RequireOpenSession)
                        return BadRequest(AppResponse<object>.Fail(
                            "Thu ngân chưa mở bàn — không gọi món từ ngoài quán"));
                    var orderNo = await PosSaleStockHelper.NextOrderNoAsync(db, storeId, now);
                    order = new PosSaleOrder
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        OrderNo = orderNo,
                        Status = PosSaleOrderStatus.Draft,
                        PaymentMethod = "Tiền mặt",
                        BranchId = resource!.BranchId,
                        CustomerName = "QR tại bàn",
                        ServiceResourceId = null,
                        ServiceStartedAt = now,
                        SaleDate = now,
                        SalesChannel = "QR bàn",
                        PriceListId = defaultPriceList?.Id,
                        PriceListName = defaultPriceList?.Name,
                        IsActive = true,
                        CreatedBy = "QR khách",
                        CreatedAt = now,
                    };
                    db.PosSaleOrders.Add(order);
                    session = new PosResourceSession
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        ResourceId = resource!.Id,
                        SaleOrderId = order.Id,
                        StartedAt = now,
                        Status = PosResourceSessionStatus.Open,
                        GuestCount = 1,
                        IsActive = true,
                        CreatedBy = "QR khách",
                        CreatedAt = now,
                    };
                    db.PosResourceSessions.Add(session);
                }

                foreach (var item in items)
                {
                    var p = item.Product;
                    var existing = order.Lines.FirstOrDefault(l => l.Deleted == null
                        && l.ProductId == p.Id
                        && l.VariantId == item.Variant?.Id
                        && l.UnitId == item.Unit?.Id
                        && string.Equals(CanonicalToppingsJsonRaw(l.ToppingsJson) ?? "", item.ToppingsJson ?? "", StringComparison.Ordinal)
                        && string.Equals((l.LineNote ?? "").Trim(), item.Note ?? "", StringComparison.Ordinal)
                        // Chỉ gộp khi cùng giá máy chủ: thu ngân đã sửa giá / tặng dòng cũ (giá 0) thì món khách gọi thêm
                        // qua QR trước đây cũng ăn giá đó (gọi thêm 2 bia tính 0đ) — tách dòng mới theo giá đúng.
                        && l.UnitPrice == item.UnitPrice
                        // Dòng đang giảm theo % cũng vậy: gộp vào là món khách tự gọi thêm được giảm luôn.
                        && l.DiscountPercent == null
                        // Dòng đã báo bếp thì khách gọi thêm là lượt mới (phiên order mới) — không cộng dồn vào phiên cũ.
                        && l.KitchenSentQty <= 0);
                    if (existing != null)
                    {
                        existing.Qty += item.Qty;
                        existing.LineTotal = Math.Round(
                            (existing.UnitPrice + item.ToppingExtra) * existing.Qty - existing.DiscountAmount,
                            0, MidpointRounding.AwayFromZero);
                        existing.UpdatedAt = now;
                        existing.UpdatedBy = "QR khách";
                        added.Add((existing, item.Qty, p));
                        continue;
                    }
                    var line = new PosSaleOrderLine
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        SaleOrderId = order.Id,
                        ProductId = p.Id,
                        VariantId = item.Variant?.Id,
                        UnitId = item.Unit?.Id,
                        ProductName = item.LineName,
                        UnitName = item.Unit?.UnitName ?? p.BaseUnitName,
                        Qty = item.Qty,
                        UnitPrice = item.UnitPrice,
                        LineTotal = Math.Round((item.UnitPrice + item.ToppingExtra) * item.Qty, 0, MidpointRounding.AwayFromZero),
                        LineNote = item.Note,
                        ToppingsJson = item.ToppingsJson,
                        KitchenSentQty = 0,
                        IsActive = true,
                        CreatedBy = "QR khách",
                        CreatedAt = now,
                    };
                    // Add() đã tự gắn dòng vào order.Lines (EF fix-up) — thêm tay lần nữa làm danh sách có dòng 2 lần:
                    // tổng đơn nhân đôi (khách QR / Tingee bị đòi gấp đôi), tự hoàn tất trừ kho 2 lần.
                    db.PosSaleOrderLines.Add(line);
                    added.Add((line, item.Qty, p));
                }

                if (autoPrint)
                {
                    foreach (var row in added)
                    {
                        var sentBefore = row.Line.KitchenSentQty;
                        if (row.Line.Qty - sentBefore <= 0) continue;
                        row.Line.KitchenSentQty = row.Line.Qty;
                        row.Line.KitchenSentAt = now;
                        PosKitchenKdsHelper.OnSent(row.Line, sentBefore);
                    }
                    PosKitchenKdsHelper.StampRound(order.Lines, added.Select(a => a.Line));
                }

                // Giữ chỗ tồn cho món QR vừa thêm (cùng ReservedQty với draft thu ngân).
                if (added.Count > 0)
                {
                    var deltaInputs = added
                        .Select(a => (a.Product.Id, a.Qty, a.Line.VariantId, a.Line.UnitId, a.Line.ToppingsJson))
                        .ToList();
                    var reserveErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                        db, storeId, [], deltaInputs, settings.AllowNegativeStock);
                    if (reserveErr != null)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<object>.Fail(reserveErr));
                    }
                }

                await db.SaveChangesAsync();

                var subTotal = order.Lines.Where(l => l.Deleted == null).DistinctBy(l => l.Id).Sum(l => l.LineTotal);
                var delta = subTotal - linesBefore;
                order.SubTotal = Math.Max(0, order.SubTotal + delta);
                order.Total = linesBefore <= 0 && order.Total <= 0
                    ? Math.Max(0, subTotal - order.Discount)
                    : Math.Max(0, order.Total + delta);
                PosOrderDiscountHelper.Rescale(order, subTotal);
                // Phụ thu của cửa hàng tính trên cả món khách vừa gọi — trước đây chỉ có khi thu ngân nhập tay.
                PosOrderSurchargeHelper.Seed(order, settings.ExtraJson);
                PosOrderSurchargeHelper.Rescale(order);
                order.ResourceSessionId = session.Id;
                        order.ServiceResourceId = resource!.Id;
                order.LockVersion += 1;
                order.UpdatedAt = now;
                order.UpdatedBy = "QR khách";
                await db.SaveChangesAsync();
                await tx.CommitAsync();
                saved = true;
            }
            catch (Exception ex) when (attempt < 4 && IsQrConcurrencyFailure(ex))
            {
                await tx.RollbackAsync();
            }
            catch
            {
                await tx.RollbackAsync();
                throw;
            }
        }

        if (!saved || order == null || session == null)
            return Conflict(AppResponse<object>.Fail("Bàn đang được cập nhật — gửi lại món"));

        var printJobs = 0;
        if (autoPrint)
        {
            try
            {
                printJobs = await EnqueueKitchenAsync(storeId, resource!, order, added, DateTime.UtcNow);
            }
            catch
            {
                // Đơn vẫn ghi — phiếu có thể thiếu nếu chưa gán máy in bếp.
            }
        }

        var tableName = TableLabel(resource!);
        try
        {
            // Cùng số với QR trên trang khách (VAT, phụ thu, voucher, điểm, trừ cọc).
            var payAmt = (await PosDraftPayableHelper.ComputeAsync(db, storeId, order)).Due;
            if (payAmt > 0)
                await tingeePaid.UpsertWaitingIntentAsync(storeId, order, payAmt, tableName);
        }
        catch { /* QR vẫn dùng được — webhook khớp mã đơn */ }
        PosFloorRealtimeHelper.Notify(hub, storeId, "qrOrder",
            orderId: order.Id, resourceId: resource!.Id, sessionId: session.Id,
            tableName: tableName,
            message: needsConfirm ? "needsConfirm" : null,
            // Loa / màn bếp chi nhánh khác bỏ qua (trước đây mọi máy trong cửa hàng đều đọc «có khách đặt món»).
            branchId: resource!.BranchId ?? order.BranchId);

        var itemPreview = string.Join(", ",
            added.Take(3).Select(a => $"{a.Qty:0.###}×{a.Line.ProductName}"));
        await PosNotificationHelper.NotifyQrTableOrderAsync(
            notificationService,
            db,
            storeId,
            order.Id,
            order.OrderNo,
            tableName,
            itemPreview,
            needsConfirm,
            HttpContext.RequestAborted);

        var payload = new
        {
            ok = true,
            orderNo = order.OrderNo,
            addedLines = added.Count,
            printJobs,
            autoPrint,
            needsConfirm,
            message = needsConfirm
                ? "Đã gửi — chờ thu ngân xác nhận trước khi in bếp"
                : autoPrint
                    ? (printJobs > 0
                        ? "Đã đặt hàng"
                        : "Đã ghi món — chưa in được phiếu (kiểm tra máy in bếp / Agent)")
                    : "Đã ghi món — thu ngân sẽ in phiếu bếp",
        };
        if (reqId.Length is > 8 and < 80)
            await RememberQrRequestAsync(store.Id, token, reqId, payload, new MemoryCacheEntryOptions
            {
                AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(10),
                Size = 1,
            });
        return Ok(AppResponse<object>.Success(payload));
    }

    [HttpPost("{token}/call-payment")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<object>>> CallPayment(string token, [FromBody] QrGuestLocationDto? dto)
    {
        var ctx = await RequireDineInAsync(token);
        if (ctx.Error != null) return ctx.Error;
        var store = ctx.Ctx!.Store;
        var resource = ctx.Ctx.Resource!;
        var lockFail = await EnforceQrGuestAsync(store.Id, ctx.Ctx.Settings, dto?.Lat, dto?.Lng);
        if (lockFail != null) return lockFail;

        var rateKey = $"qr-pay:{token}:{ClientIp()}";
        var n = cache.GetOrCreate(rateKey, e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1);
            e.Size = 1;
            return 0;
        });
        if (n >= 4)
            return BadRequest(AppResponse<object>.Fail("Gọi thanh toán quá nhanh — đợi một phút rồi thử lại"));
        cache.Set(rateKey, n + 1, new MemoryCacheEntryOptions
        {
            AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1),
            Size = 1,
        });

        var tableName = TableLabel(resource);
        PosFloorRealtimeHelper.Notify(hub, store.Id, "qrCallPayment",
            resourceId: resource.Id, tableName: tableName, branchId: resource.BranchId);
        // Thông báo (dòng + đẩy) tới phục vụ khu bàn + thu ngân — máy tắt màn bán vẫn biết; cùng bàn 30 giây một lần.
        await PosNotificationHelper.NotifyTableCallAsync(notificationService, db, store.Id, resource.Id, tableName,
            payment: true);

        return Ok(AppResponse<object>.Success(new
        {
            ok = true,
            message = "Đã gọi thu ngân thanh toán",
        }));
    }

    [HttpPost("{token}/call-staff")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<object>>> CallStaff(string token, [FromBody] QrGuestLocationDto? dto)
    {
        var ctx = await RequireDineInAsync(token);
        if (ctx.Error != null) return ctx.Error;
        var store = ctx.Ctx!.Store;
        var resource = ctx.Ctx.Resource!;
        var lockFail = await EnforceQrGuestAsync(store.Id, ctx.Ctx.Settings, dto?.Lat, dto?.Lng);
        if (lockFail != null) return lockFail;

        if (!TryGuestRateLimit($"qr-staff:{token}:{ClientIp()}", 4, out var fail))
            return fail!;

        var tableName = TableLabel(resource);
        PosFloorRealtimeHelper.Notify(hub, store.Id, "qrCallStaff",
            resourceId: resource.Id, tableName: tableName, branchId: resource.BranchId);
        await PosNotificationHelper.NotifyTableCallAsync(notificationService, db, store.Id, resource.Id, tableName,
            payment: false);

        return Ok(AppResponse<object>.Success(new
        {
            ok = true,
            message = "Đã gọi phục vụ",
        }));
    }

    [HttpPost("{token}/confirm-qr-paid")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<object>>> ConfirmQrPaid(string token, [FromBody] QrGuestLocationDto? dto)
    {
        var ctx = await RequireDineInAsync(token);
        if (ctx.Error != null) return ctx.Error;
        var store = ctx.Ctx!.Store;
        var resource = ctx.Ctx.Resource!;
        var lockFail = await EnforceQrGuestAsync(store.Id, ctx.Ctx.Settings, dto?.Lat, dto?.Lng);
        if (lockFail != null) return lockFail;

        if (!TryGuestRateLimit($"qr-paid:{token}:{ClientIp()}", 3, out var fail))
            return fail!;

        var session = await db.PosResourceSessions.AsNoTracking()
            .Where(s => s.ResourceId == resource.Id && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused))
            .OrderByDescending(s => s.StartedAt)
            .FirstOrDefaultAsync();
        PosSaleOrder? order = null;
        if (session?.SaleOrderId is Guid oid)
        {
            order = await db.PosSaleOrders.AsNoTracking().Include(o => o.Lines)
                .FirstOrDefaultAsync(o => o.Id == oid && o.Deleted == null
                    && o.Status == PosSaleOrderStatus.Draft);
        }
        if (order == null || order.Total <= 0)
            return BadRequest(AppResponse<object>.Fail("Chưa có đơn để xác nhận thanh toán"));

        var tableName = TableLabel(resource);
        // Đúng số khách thấy trên hóa đơn (gồm thuế, phụ thu, trừ cọc). Trước đây báo tiền món → thu ngân dò sai số tiền.
        var due = (await PosDraftPayableHelper.ComputeAsync(db, store.Id, order)).Due;
        var msg = $"{tableName} xác nhận đã thanh toán QR {due:0}đ — kiểm tra giao dịch";
        PosFloorRealtimeHelper.Notify(hub, store.Id, "qrPaidConfirm",
            orderId: order.Id, resourceId: resource.Id, sessionId: session?.Id,
            tableName: tableName, message: msg, branchId: resource.BranchId ?? order.BranchId);

        return Ok(AppResponse<object>.Success(new
        {
            ok = true,
            orderNo = order.OrderNo,
            total = due,
            message = "Đã báo thu ngân kiểm tra giao dịch QR",
        }));
    }

    [HttpGet("{token}/pay/{orderId:guid}")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<object>>> GuestPayStatus(string token, Guid orderId)
    {
        var ctx = await ResolveAnyAsync(token);
        if (ctx.Error != null) return ctx.Error;
        var store = ctx.Ctx!.Store;
        var order = await db.PosSaleOrders.AsNoTracking()
            .FirstOrDefaultAsync(o => o.Id == orderId && o.StoreId == store.Id && o.Deleted == null);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn"));
        var online = PosOnlineOrderHelper.IsQrOnlineOrder(order);
        if (ctx.Ctx.IsOnline != online && !(ctx.Ctx.IsOnline && online))
        {
            if (!ctx.Ctx.IsOnline && ctx.Ctx.Resource != null
                && order.ServiceResourceId != ctx.Ctx.Resource.Id)
                return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn"));
            if (ctx.Ctx.IsOnline && !online)
                return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn"));
        }

        var paid = order.Status == PosSaleOrderStatus.Completed;
        var amount = order.PayableTotal > 0 ? order.PayableTotal : order.Total;
        if (paid && order.PaidAmount > 0) amount = order.PaidAmount;
        var table = ctx.Ctx.Resource != null ? TableLabel(ctx.Ctx.Resource) : "Online";
        if (online) table = "Online";
        // Quán đã hủy đơn → không đưa QR / không mở chờ chuyển khoản (khách chuyển nhầm tiền cho đơn hủy).
        var cancelled = order.Status == PosSaleOrderStatus.Cancelled
            || QrOnlineOrderStatuses.Normalize(order.DeliveryStatus) == QrOnlineOrderStatuses.Cancelled;
        if (cancelled)
        {
            return Ok(AppResponse<object>.Success(new
            {
                paid = false,
                cancelled = true,
                orderNo = order.OrderNo,
                orderId = order.Id,
                amount,
                status = order.Status.ToString(),
                deliveryStatus = QrOnlineOrderStatuses.Cancelled,
                payment = (object?)null,
            }));
        }
        if (!paid && amount > 0 && await tingeePaid.IsTingeeEnabledAsync(store.Id))
        {
            var tracked = await db.PosSaleOrders.AsTracking()
                .FirstOrDefaultAsync(o => o.Id == order.Id);
            if (tracked != null)
                await tingeePaid.UpsertWaitingIntentAsync(store.Id, tracked, amount, table);
        }
        var payment = await tingeePaid.BuildGuestPaymentAsync(
            store.Id, order, amount, table, paid);
        return Ok(AppResponse<object>.Success(new
        {
            paid,
            orderNo = order.OrderNo,
            orderId = order.Id,
            amount,
            status = order.Status.ToString(),
            deliveryStatus = QrOnlineOrderStatuses.Normalize(order.DeliveryStatus),
            payment,
        }));
    }

    public class QrMenuSaveDto
    {
        public bool UseCustomMenu { get; set; }
        public List<QrMenuSaveItemDto>? Items { get; set; }
    }

    public class QrMenuSaveItemDto
    {
        public Guid ProductId { get; set; }
        public decimal? QrPrice { get; set; }
        public bool ShowOnTable { get; set; } = true;
        public bool ShowOnOnline { get; set; } = true;
        public int SortOrder { get; set; }
    }

    [HttpGet("menu")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetMenuConfig(CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var settings = await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null, ct);
        var (useCustom, items, catalog) = await qrMenu.LoadAdminAsync(storeId, settings?.ExtraJson, ct);
        return Ok(AppResponse<object>.Success(new
        {
            useCustomMenu = useCustom,
            items,
            catalog,
        }));
    }

    [HttpPut("menu")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SaveMenuConfig(
        [FromBody] QrMenuSaveDto? dto, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var settings = await db.PosStoreSellSettings.AsTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null, ct);
        if (settings == null)
            return BadRequest(AppResponse<object>.Fail("Chưa có thiết lập bán hàng POS"));
        var rawItems = dto?.Items ?? [];
        if (dto?.UseCustomMenu == true && rawItems.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Thêm ít nhất một món vào menu QR/online"));
        var saveItems = rawItems
            .Where(x => x.ProductId != Guid.Empty)
            .Select((x, i) => new PosQrMenuSaveItem(
                x.ProductId,
                x.QrPrice,
                x.ShowOnTable,
                x.ShowOnOnline,
                x.SortOrder > 0 ? x.SortOrder : i + 1))
            .ToList();
        await qrMenu.SaveAsync(storeId, settings, dto?.UseCustomMenu == true, saveItems,
            CurrentUserEmail, ct);
        var (useCustom, items, catalog) = await qrMenu.LoadAdminAsync(storeId, settings.ExtraJson, ct);
        return Ok(AppResponse<object>.Success(new
        {
            useCustomMenu = useCustom,
            items,
            catalog,
        }));
    }

    [HttpGet("tables")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListTables()
    {
        var storeId = RequiredStoreId;
        var settings = await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);
        var enabled = settings?.EnableQrTableOrder == true;
        var autoPrint = settings?.EnableQrOrderAutoPrint != false;
        var lockOpt = QrOrderLockHelper.Parse(settings?.ExtraJson);
        var geoConfigured = await db.Geofences.AsNoTracking()
            .AnyAsync(g => g.StoreId == storeId && g.Deleted == null && g.IsActive);
        var resources = await db.PosServiceResources.AsTracking()
            .Include(r => r.Area)
            .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive)
            .OrderBy(r => r.Area!.SortOrder).ThenBy(r => r.SortOrder).ThenBy(r => r.Name)
            .ToListAsync();
        var changed = false;
        foreach (var r in resources)
        {
            if (!string.IsNullOrWhiteSpace(r.QrOrderToken)) continue;
            r.QrOrderToken = NewToken();
            changed = true;
        }
        if (changed) await db.SaveChangesAsync();

        var onlineToken = (lockOpt.OnlineToken ?? "").Trim();
        if (lockOpt.EnableOnline && onlineToken.Length < 8 && settings != null)
        {
            var tracked = await db.PosStoreSellSettings.AsTracking()
                .FirstOrDefaultAsync(s => s.Id == settings.Id);
            if (tracked != null)
            {
                onlineToken = NewToken();
                tracked.ExtraJson = QrOrderLockHelper.MergeOnline(tracked.ExtraJson, true, onlineToken);
                tracked.UpdatedAt = DateTime.UtcNow;
                await db.SaveChangesAsync();
            }
        }

        var urlBase = PublicBase();
        var store = await db.Stores.AsNoTracking()
            .FirstOrDefaultAsync(s => s.Id == storeId);
        var brand = QrOrderLockHelper.ParseBrand(settings?.ExtraJson);
        return Ok(AppResponse<object>.Success(new
        {
            enabled,
            autoPrintKitchen = autoPrint,
            requireOpenSession = lockOpt.RequireOpenSession,
            requireGeofence = lockOpt.RequireGeofence,
            requireOrderConfirmation = lockOpt.RequireOrderConfirmation,
            geoConfigured,
            publicBaseUrl = urlBase,
            storeName = store?.Name ?? "",
            storePhone = store?.Phone ?? "",
            storeAddress = store?.Address ?? "",
            storeProvince = store?.Province ?? "",
            logoUrl = PublicMediaUrl(urlBase, brand.LogoUrl),
            defaultLogoUrl = $"{urlBase.TrimEnd('/')}/api/pos/qr-order/brand/default-logo",
            banners = brand.Banners.Select(b => PublicMediaUrl(urlBase, b)).Where(x => x != null),
            enableOnline = lockOpt.EnableOnline,
            onlineToken = onlineToken,
            onlineUrl = string.IsNullOrWhiteSpace(onlineToken) ? null : QrUrl(urlBase, onlineToken),
            onlineAutoConfirm = lockOpt.OnlineAutoConfirm,
            onlineHoursEnabled = lockOpt.OnlineHoursEnabled,
            onlineOpenTime = lockOpt.OnlineOpenTime ?? "08:00",
            onlineCloseTime = lockOpt.OnlineCloseTime ?? "22:00",
            onlineAfterHoursMode = lockOpt.OnlineAfterHoursMode ?? "block",
            onlineSchedule = lockOpt.OnlineScheduleJson,
            onlineTodayText = QrOrderLockHelper.OnlineHours(lockOpt, DateTime.UtcNow).TodayText,
            onlineNextOpen = QrOrderLockHelper.OnlineHours(lockOpt, DateTime.UtcNow).NextOpen,
            onlineOpenNow = QrOrderLockHelper.OnlineHours(lockOpt, DateTime.UtcNow).OpenNow,
            onlineAutoPrintKitchen = lockOpt.OnlineAutoPrintKitchen,
            onlineAutoPay = lockOpt.OnlineAutoPay,
            onlineAutoPrintProvisional = lockOpt.OnlineAutoPrintProvisional,
            onlineAutoCreateShipment = lockOpt.OnlineAutoCreateShipment,
            onlineDefaultCarrierCode = lockOpt.OnlineDefaultCarrierCode ?? "",
            storeZalo = lockOpt.StoreZalo ?? store?.Phone ?? "",
            useCustomMenu = lockOpt.UseCustomMenu,
            onlineBranchId = settings?.OnlineBranchId,
            onlineMinOrder = settings?.OnlineMinOrder ?? 0,
            onlineShipFee = settings?.OnlineShipFee ?? 0,
            onlineFreeShipFrom = settings?.OnlineFreeShipFrom ?? 0,
            tables = resources.Select(r => new
            {
                branchId = r.BranchId,
                id = r.Id,
                name = r.Name,
                code = r.Code,
                areaName = r.Area?.Name,
                token = r.QrOrderToken,
                url = QrUrl(urlBase, r.QrOrderToken!),
            }),
        }));
    }

    [HttpPost("tables/{id:guid}/rotate-token")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> RotateToken(Guid id)
    {
        var storeId = RequiredStoreId;
        var r = await db.PosServiceResources.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (r == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy bàn"));
        r.QrOrderToken = NewToken();
        r.UpdatedAt = DateTime.UtcNow;
        r.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        var urlBase = PublicBase();
        return Ok(AppResponse<object>.Success(new
        {
            id = r.Id,
            token = r.QrOrderToken,
            url = QrUrl(urlBase, r.QrOrderToken!),
        }));
    }

    public class QrStoreContactDto
    {
        public string? Phone { get; set; }
        public string? Address { get; set; }
    }

    /// <summary>SĐT / địa chỉ hiện trên trang đặt hàng của khách (QR bàn / online) — chủ quán tự cập nhật.</summary>
    [HttpPut("store-contact")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SaveStoreContact([FromBody] QrStoreContactDto? dto)
    {
        var storeId = RequiredStoreId;
        var phone = (dto?.Phone ?? "").Trim();
        var address = (dto?.Address ?? "").Trim();
        if (phone.Length > 30) return BadRequest(AppResponse<object>.Fail("Số điện thoại quá dài"));
        if (address.Length > 300) return BadRequest(AppResponse<object>.Fail("Địa chỉ quá dài"));
        if (phone.Length > 0 && phone.Count(char.IsDigit) < 8)
            return BadRequest(AppResponse<object>.Fail("Số điện thoại không hợp lệ"));
        var store = await db.Stores.AsTracking().FirstOrDefaultAsync(x => x.Id == storeId);
        if (store == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy cửa hàng"));
        store.Phone = phone.Length > 0 ? phone : null;
        store.Address = address.Length > 0 ? address : null;
        await db.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { storePhone = store.Phone ?? "", storeAddress = store.Address ?? "" }));
    }

    [HttpPost("online")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SetOnline([FromBody] QrOnlineToggleDto? dto)
    {
        var storeId = RequiredStoreId;
        var s = await db.PosStoreSellSettings.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);
        if (s == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu thiết lập POS"));
        var enable = dto?.Enabled != false;
        var opt = QrOrderLockHelper.Parse(s.ExtraJson);
        var token = (opt.OnlineToken ?? "").Trim();
        if (enable && token.Length < 8)
            token = NewToken();
        if (dto?.Rotate == true)
            token = NewToken();
        s.ExtraJson = QrOrderLockHelper.MergeOnline(s.ExtraJson, enable, token);
        if (dto?.BranchId != null)
        {
            Guid? ob = dto.BranchId == Guid.Empty ? null : dto.BranchId;
            if (ob.HasValue &&
                !await db.Branches.AnyAsync(x => x.Id == ob && x.StoreId == storeId && x.Deleted == null))
                return BadRequest(AppResponse<object>.Fail("Chi nhánh không hợp lệ"));
            s.OnlineBranchId = ob;
        }
        if (dto?.MinOrder != null) s.OnlineMinOrder = Math.Max(0, dto.MinOrder.Value);
        if (dto?.ShipFee != null) s.OnlineShipFee = Math.Max(0, dto.ShipFee.Value);
        if (dto?.FreeShipFrom != null) s.OnlineFreeShipFrom = Math.Max(0, dto.FreeShipFrom.Value);
        s.UpdatedAt = DateTime.UtcNow;
        s.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        var urlBase = PublicBase();
        return Ok(AppResponse<object>.Success(new
        {
            onlineBranchId = s.OnlineBranchId,
            onlineMinOrder = s.OnlineMinOrder,
            onlineShipFee = s.OnlineShipFee,
            onlineFreeShipFrom = s.OnlineFreeShipFrom,
            enableOnline = enable,
            onlineToken = token,
            onlineUrl = enable && !string.IsNullOrWhiteSpace(token) ? QrUrl(urlBase, token) : null,
        }));
    }

    public class QrOnlineToggleDto
    {
        public bool? Enabled { get; set; }
        public bool? Rotate { get; set; }
        /// <summary>Chi nhánh nhận đơn online (Guid.Empty = trụ sở).</summary>
        public Guid? BranchId { get; set; }
        public decimal? MinOrder { get; set; }
        public decimal? ShipFee { get; set; }
        public decimal? FreeShipFrom { get; set; }
    }

    public class QrTableBranchDto
    {
        /// <summary>Bàn cần gán; trống = mọi bàn của cửa hàng.</summary>
        public List<Guid>? Ids { get; set; }
        /// <summary>Chi nhánh (Guid.Empty / null = trụ sở).</summary>
        public Guid? BranchId { get; set; }
    }

    /// <summary>Gán chi nhánh cho bàn / phòng: đơn QR của khách tại bàn sẽ ghi về chi nhánh này.</summary>
    [HttpPost("tables/branch")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SetTablesBranch([FromBody] QrTableBranchDto? dto)
    {
        var storeId = RequiredStoreId;
        Guid? branch = dto?.BranchId is { } b && b != Guid.Empty ? b : null;
        if (branch.HasValue &&
            !await db.Branches.AnyAsync(x => x.Id == branch && x.StoreId == storeId && x.Deleted == null))
            return BadRequest(AppResponse<object>.Fail("Chi nhánh không hợp lệ"));
        var q = db.PosServiceResources.AsTracking().Where(r => r.StoreId == storeId && r.Deleted == null);
        if (dto?.Ids is { Count: > 0 } ids) q = q.Where(r => ids.Contains(r.Id));
        var rows = await q.ToListAsync();
        foreach (var r in rows)
        {
            r.BranchId = branch;
            r.UpdatedAt = DateTime.UtcNow;
            r.UpdatedBy = CurrentUserEmail;
        }
        await db.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { updated = rows.Count }));
    }

    public class QrOnlineStatusDto
    {
        public string? Status { get; set; }
        /// <summary>Giao nội bộ thay vì tạo AWB hãng (khi chuyển shipping).</summary>
        public bool? InternalDelivery { get; set; }
    }

    public class QrOnlineCompleteDto
    {
        public string? PaymentMethod { get; set; }
        public decimal? PaidAmount { get; set; }
    }

    public class QrOnlineShipmentDto
    {
        public string? CarrierCode { get; set; }
        public int? WeightGrams { get; set; }
        public int? LengthCm { get; set; }
        public int? WidthCm { get; set; }
        public int? HeightCm { get; set; }
        public decimal? CodAmount { get; set; }
        public string? ServiceCode { get; set; }
        public string? Note { get; set; }
        public string? ShipFeePayer { get; set; }
        public decimal? FixedShipFee { get; set; }
    }

    public class QrOnlineLookupDto
    {
        public string? Phone { get; set; }
    }

    [HttpGet("online-orders")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListOnlineOrders(
        [FromQuery] string? status = null,
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? q = null,
        [FromQuery] Guid? productId = null)
    {
        var storeId = RequiredStoreId;
        var statusFilter = string.IsNullOrWhiteSpace(status)
            ? null
            : QrOnlineOrderStatuses.Normalize(status);
        var since = from ?? DateTime.UtcNow.AddDays(-45);
        var until = (to ?? DateTime.UtcNow).Date.AddDays(1).AddTicks(-1);
        if (until < since) until = since.AddDays(1);

        var query = db.PosSaleOrders.AsNoTracking()
            .Include(o => o.Lines)
            .Where(o => o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel
                && o.CreatedAt >= since && o.CreatedAt <= until);
        if (statusFilter == QrOnlineOrderStatuses.Pending)
        {
            query = query.Where(o => o.Status != PosSaleOrderStatus.Cancelled
                && (o.DeliveryStatus == null
                    || o.DeliveryStatus == ""
                    || o.DeliveryStatus == QrOnlineOrderStatuses.Pending));
        }
        else if (statusFilter != null)
        {
            query = query.Where(o => o.DeliveryStatus == statusFilter);
        }

        if (productId.HasValue && productId != Guid.Empty)
        {
            query = query.Where(o => o.Lines.Any(l => l.Deleted == null && l.ProductId == productId));
        }

        if (!string.IsNullOrWhiteSpace(q))
        {
            var s = q.Trim().ToLower();
            query = query.Where(o => o.OrderNo.ToLower().Contains(s)
                || (o.CustomerName ?? "").ToLower().Contains(s)
                || (o.DeliveryPhone ?? "").Contains(s)
                || (o.DeliveryAddress ?? "").ToLower().Contains(s)
                || o.Lines.Any(l => l.Deleted == null && l.ProductName.ToLower().Contains(s)));
        }

        var list = await query.OrderByDescending(o => o.CreatedAt).Take(200).ToListAsync();
        var productFilters = list
            .SelectMany(o => o.Lines.Where(l => l.Deleted == null))
            .GroupBy(l => l.ProductId)
            .Select(g =>
            {
                var raw = g.First().ProductName;
                var dash = raw.IndexOf(" — ", StringComparison.Ordinal);
                var name = dash > 0 ? raw[..dash].Trim() : raw.Trim();
                return new { id = g.Key, name };
            })
            .OrderBy(p => p.name)
            .ToList();

        return Ok(AppResponse<object>.Success(new
        {
            statuses = QrOnlineOrderStatuses.All.Select(c => new
            {
                code = c,
                label = QrOnlineOrderStatuses.Label(c),
            }),
            productFilters,
            from = since,
            to = until,
            orders = list.Select(o => MapOnlineOrder(o)),
        }));
    }

    /// <summary>Lý do không được đổi đơn online sang trạng thái này (thiếu quyền); null = được.</summary>
    async Task<string?> DenyOnlineStatusAsync(PosSaleOrder order, string next)
    {
        if (next == QrOnlineOrderStatuses.Delivered
            && !await HasModuleActionAsync("PosQrOrder", ModulePermissionAction.Approve))
            return "Tài khoản không có quyền hoàn tất đơn online (QR order · Duyệt) — «Giao thành công» sẽ ghi đã thu tiền.";
        if (next == QrOnlineOrderStatuses.Cancelled && order.Status == PosSaleOrderStatus.Completed
            && !await HasModuleActionAsync("PosSellCancelPaid", ModulePermissionAction.Approve))
            return "Tài khoản không có quyền «Hủy hóa đơn đã thu» — đơn online này đã thanh toán.";
        return null;
    }

    /// <summary>
    /// Chặn như «Hủy hóa đơn» tại quầy: khách đã trả nợ cho đơn qua «Thu nợ» (hủy chỉ trừ phần còn nợ, khoản đã thu không
    /// hoàn → lệch công nợ / quỹ) hoặc đã dùng gói buổi mua trong đơn. Trước đây hủy / xóa đơn online bỏ qua hai chặn này.
    /// </summary>
    async Task<string?> OnlineCancelBlockedAsync(Guid storeId, PosSaleOrder order)
    {
        if (await PosDebtPaymentAlloc.DebtPaymentNoOnOrderAsync(db, storeId, order) is { } payNo)
            return $"Khách đã trả nợ cho đơn này (phiếu thu {payNo}) — dùng «Trả hàng» toàn bộ đơn để hoàn tiền đúng sổ, không hủy đơn";
        var used = await PosSellIndustryController.UsedSessionPacksOnOrderAsync(db, storeId, order.Id);
        if (used.Count > 0)
            return "Khách đã dùng gói buổi mua trong đơn — không hủy được; điều chỉnh gói ở hồ sơ khách rồi lập phiếu chi trả khách";
        return null;
    }

    [HttpPost("online-orders/{id:guid}/status")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SetOnlineOrderStatus(
        Guid id, [FromBody] QrOnlineStatusDto? dto)
    {
        var storeId = RequiredStoreId;
        var next = QrOnlineOrderStatuses.Normalize(dto?.Status);
        if (!QrOnlineOrderStatuses.IsValid(next))
            return BadRequest(AppResponse<object>.Fail("Trạng thái không hợp lệ"));

        var order = await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn online"));

        var prev = QrOnlineOrderStatuses.Normalize(order.DeliveryStatus);
        if (prev == next)
            return Ok(AppResponse<object>.Success(MapOnlineOrder(order)));

        if (QrOnlineOrderStatuses.IsTerminal(prev) && next != prev)
            return BadRequest(AppResponse<object>.Fail(
                "Đơn đã kết thúc — không đổi trạng thái nữa"));

        // «Giao thành công» hoàn tất đơn + ghi đã thu tiền — cùng quyền với nút Hoàn tất (QR order · Duyệt);
        // hủy đơn đã thanh toán = hủy hóa đơn đã thu (hoàn kho, gỡ doanh thu). Trước đây chỉ cần QR order · Sửa.
        if (await DenyOnlineStatusAsync(order, next) is { } statusDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(statusDenied));

        var now = DateTime.UtcNow;
        Microsoft.EntityFrameworkCore.Storage.IDbContextTransaction? cancelTx = null;
        order.DeliveryStatus = next;
        order.UpdatedAt = now;
        order.UpdatedBy = CurrentUserEmail;

        if (next == QrOnlineOrderStatuses.Cancelled)
        {
            if (order.Status == PosSaleOrderStatus.Draft)
            {
                var prior = order.Lines.Where(l => l.Deleted == null)
                    .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                    .ToList();
                if (prior.Count > 0)
                {
                    var settings = await db.PosStoreSellSettings.AsNoTracking()
                        .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);
                    await PosSaleStockHelper.SyncDraftStockReservationAsync(
                        db, storeId, prior, [], settings?.AllowNegativeStock == true);
                }
                order.Status = PosSaleOrderStatus.Cancelled;
            }
            else if (order.Status == PosSaleOrderStatus.Completed)
            {
                // Đã thanh toán / trừ kho — hủy online phải hoàn kho + gỡ DT như Hủy hóa đơn.
                // Khách đã trả một phần: hoàn kho khi hủy chỉ trừ phần «Hủy đơn» → cộng kho lần hai phần đã trả.
                // Chặn như Hủy hóa đơn tại quầy.
                if (await PosSaleReturnLedger.CustomerReturnTx(db, storeId).AnyAsync(t => t.SaleOrderId == order.Id))
                    return BadRequest(AppResponse<object>.Fail("Đơn đã có trả hàng — không thể hủy"));
                if (await OnlineCancelBlockedAsync(storeId, order) is { } blocked)
                    return BadRequest(AppResponse<object>.Fail(blocked));
                // Giành trạng thái trong transaction: 2 yêu cầu hủy cùng lúc không hoàn kho / tiền hai lần.
                cancelTx = await db.Database.BeginTransactionAsync();
                // Khóa dòng đơn (trả hàng cũng khóa) rồi kiểm lại: phiếu trả commit sau lần kiểm ở trên vẫn bị chặn.
                await PosFloorOpGuard.LockOrderRowsAsync(db, [order.Id]);
                if (await PosSaleReturnLedger.CustomerReturnTx(db, storeId).AnyAsync(t => t.SaleOrderId == order.Id))
                {
                    await cancelTx.RollbackAsync();
                    return BadRequest(AppResponse<object>.Fail("Đơn đã có trả hàng — không thể hủy"));
                }
                if (!await PosSaleStockHelper.ClaimCancelAsync(db, storeId, order.Id, CurrentUserEmail))
                {
                    await cancelTx.RollbackAsync();
                    return BadRequest(AppResponse<object>.Fail("Đơn đã hủy"));
                }
                var stockFullyReversed =
                    await PosSaleStockHelper.IsSaleStockFullyReversedAsync(db, storeId, order);
                if (!stockFullyReversed)
                {
                    var reversed = await PosSaleStockHelper.ReverseSaleOrderAsync(
                        db, storeId, order, CurrentUserEmail);
                    if (!reversed)
                    {
                        stockFullyReversed =
                            await PosSaleStockHelper.IsSaleStockFullyReversedAsync(db, storeId, order);
                        if (!stockFullyReversed)
                            return BadRequest(AppResponse<object>.Fail(
                                "Không hoàn được kho khi hủy đơn đã thanh toán"));
                    }
                }

                await PosSaleStockHelper.ReverseCustomerOnSaleCancelAsync(db, storeId, order);
                await PosCustomerFinanceHelper.ReversePointsOnSaleCancelAsync(
                    db, storeId, order, CurrentUserEmail);
                if (order.VoucherId.HasValue)
                {
                    var vch = await db.PosVouchers.AsTracking()
                        .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId);
                    if (vch != null && vch.UsedCount > 0)
                    {
                        vch.UsedCount -= 1;
                        vch.UpdatedAt = now;
                    }
                }
                await PosFinanceSyncHelper.ReverseSaleOnCancelAsync(db, order, CurrentUserId);
                await PosSaleWarrantyHelper.VoidOrderAsync(db, storeId, order.Id, CurrentUserEmail);
                await PosSellIndustryController.RevokeSessionPacksOnSaleCancelAsync(db, storeId, order.Id, CurrentUserEmail);
                order.Status = PosSaleOrderStatus.Cancelled;
            }
            // Hủy đơn online / QR: trước đây không vào «Lịch sử hủy / trả».
            var cancelledLines = order.Lines.Where(l => l.Deleted == null).ToList();
            PosCancelAuditHelper.Add(db, new PosCancelReturnAudit
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ActionType = PosCancelAuditHelper.SaleCancel,
                DetailNote = $"Đơn online ({order.SalesChannel})",
                AfterProvisionalBill = order.Status == PosSaleOrderStatus.Cancelled && cancelTx != null,
                SaleOrderId = order.Id,
                OrderNo = order.OrderNo,
                ProductName = PosCancelAuditHelper.ProductSummary(cancelledLines.Select(l => l.ProductName).ToList()),
                Qty = cancelledLines.Sum(l => l.Qty),
                Amount = order.Total,
                OccurredAt = now,
                Actor = CurrentUserEmail,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = CurrentUserEmail,
            });
            // Món đã báo bếp mà bếp chưa làm xong → thẻ «Hủy» trên màn bếp. Trước đây KDS bỏ qua đơn đã hủy nên
            // món biến mất im lặng, bếp không biết món bị hủy hay đã ra (như hủy đơn tạm ở quầy).
            db.PosKitchenVoidSlips.AddRange(PosCancelAuditHelper.CancelledOrderKitchenVoids(storeId, order,
                cancelledLines, PosKitchenKdsHelper.OpenQty, null, "Hủy đơn online", CurrentUserEmail, null, now));
        }

        if (next == QrOnlineOrderStatuses.Delivered)
        {
            order.DeliveryDate ??= now;
            // Giao thành công mà đơn còn nháp (chưa bấm Thanh toán) → hoàn tất như COD: trừ kho, nhả giữ chỗ,
            // ghi doanh thu. Trước đây đơn treo nháp mãi: hàng đã giao nhưng không có doanh thu, kho bị giữ,
            // và không hủy được nữa vì «Giao thành công» là trạng thái cuối.
            // Giao nội bộ / khách tới lấy: quán đã cầm tiền → ghi thu. Có vận đơn hãng: tiền còn ở hãng, ghi lúc đối soát COD.
            if (order.Status == PosSaleOrderStatus.Draft)
            {
                var (done, doneErr) = await PosOnlineOrderHelper.TryCompleteAsCodAsync(
                    db, storeId, order, CurrentUserEmail,
                    collected: !PosOnlineOrderHelper.CodHeldByCarrier(order), HttpContext.RequestAborted);
                if (!done)
                    return BadRequest(AppResponse<object>.Fail(
                        $"Chưa hoàn tất được đơn: {doneErr ?? "lỗi không rõ"} — bấm «Thanh toán» để thu tiền trước"));
                eInvoiceAuto.Enqueue(storeId, order.Id);
            }
            else
            {
                await PosOnlineOrderHelper.CollectCodOnDeliveredAsync(
                    db, storeId, order, CurrentUserEmail, HttpContext.RequestAborted);
            }
        }

        var printJobs = 0;
        // Luồng mới: pending → preparing (= «Xác nhận đơn»). Giữ pending → confirmed (cũ).
        if (prev == QrOnlineOrderStatuses.Pending
            && (next == QrOnlineOrderStatuses.Confirmed || next == QrOnlineOrderStatuses.Preparing))
        {
            var settings = await db.PosStoreSellSettings.AsNoTracking()
                .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);
            var opt = QrOrderLockHelper.Parse(settings?.ExtraJson);
            if (opt.OnlineAutoPrintKitchen)
            {
                try
                {
                    printJobs = await TryEnqueueOnlineKitchenAsync(storeId, order.Id, DateTime.UtcNow);
                }
                catch
                {
                    // Đơn vẫn cập nhật — phiếu bếp có thể in lại thủ công.
                }
            }
            await ApplyOnlineConfirmSideEffectsAsync(
                storeId, order, opt, HttpContext.RequestAborted);
        }

        if (next == QrOnlineOrderStatuses.Shipping && prev != QrOnlineOrderStatuses.Shipping)
        {
            var settings = await db.PosStoreSellSettings.AsNoTracking()
                .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);
            var opt = QrOrderLockHelper.Parse(settings?.ExtraJson);
            var useInternal = dto?.InternalDelivery == true
                || PosOnlineOrderHelper.IsInternalCarrier(opt.OnlineDefaultCarrierCode);
            if (useInternal)
            {
                PosOnlineOrderHelper.MarkInternalDelivery(order, CurrentUserEmail);
            }
            else if (opt.OnlineAutoCreateShipment
                     && !string.IsNullOrWhiteSpace(opt.OnlineDefaultCarrierCode)
                     && string.IsNullOrWhiteSpace(order.DeliveryTrackingCode))
            {
                try
                {
                    var (ok, tracking, msg) = await PosOnlineOrderHelper.TryCreateShipmentAsync(
                        shipping, db, storeId, order, opt.OnlineDefaultCarrierCode!,
                        CurrentUserEmail, HttpContext.RequestAborted);
                    if (!ok && !string.IsNullOrWhiteSpace(msg))
                    { /* vận đơn thất bại — tạo lại thủ công */ }
                    else if (ok && !string.IsNullOrWhiteSpace(tracking))
                    { /* đã tạo vận đơn */ }
                }
                catch
                {
                    // Trạng thái vẫn cập nhật — tạo vận đơn lại thủ công.
                }
            }
        }

        await db.SaveChangesAsync();
        if (cancelTx != null)
        {
            await cancelTx.CommitAsync();
            await cancelTx.DisposeAsync();
        }
        if (next == QrOnlineOrderStatuses.Cancelled)
        {
            try
            {
                await TryEnqueueOnlineKitchenVoidAsync(storeId, order, DateTime.UtcNow);
            }
            catch
            {
                // Đơn đã hủy — phiếu hủy bếp lỗi thì quầy báo bếp bằng tay.
            }
        }
        PosFloorRealtimeHelper.Notify(hub, storeId, "qrOnlineStatus",
            orderId: order.Id, tableName: "Online",
            message: $"{order.OrderNo} · {QrOnlineOrderStatuses.Label(next)}");

        return Ok(AppResponse<object>.Success(MapOnlineOrder(order)));
    }

    public class QrOnlineKitchenDto
    {
        /// <summary>Món đã báo hết → in lại cả phiếu (bếp làm mất / máy kẹt giấy).</summary>
        public bool Reprint { get; set; }
    }

    /// <summary>In phiếu bếp tay cho đơn online (khi quán tắt «Tự in bếp khi xác nhận»).
    /// Món chưa báo → báo bếp; đã báo hết và <c>reprint</c> → in lại cả phiếu.</summary>
    [HttpPost("online-orders/{id:guid}/kitchen")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> PrintOnlineOrderKitchen(
        Guid id, [FromBody] QrOnlineKitchenDto? dto)
    {
        var storeId = RequiredStoreId;
        var order = await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn online"));
        if (order.Status == PosSaleOrderStatus.Cancelled
            || QrOnlineOrderStatuses.Normalize(order.DeliveryStatus) == QrOnlineOrderStatuses.Cancelled)
            return BadRequest(AppResponse<object>.Fail("Đơn đã hủy — không in bếp"));

        var now = DateTime.UtcNow;
        var jobs = await TryEnqueueOnlineKitchenAsync(storeId, order.Id, now);
        var reprinted = false;
        if (jobs == 0 && dto?.Reprint == true)
        {
            var lines = order.Lines.Where(l => l.Deleted == null).ToList();
            var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
            var products = await db.PosProducts.AsNoTracking()
                .Include(p => p.Category)
                .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ToDictionaryAsync(p => p.Id);
            var rows = lines.Where(l => products.ContainsKey(l.ProductId))
                .Select(l => (Line: l, Qty: l.Qty, Product: products[l.ProductId]))
                .ToList();
            if (rows.Count > 0)
            {
                var label = string.IsNullOrWhiteSpace(order.CustomerName)
                    ? "Đơn online"
                    : $"Online · {order.CustomerName}";
                jobs = await EnqueueKitchenSlipAsync(storeId, order, label, rows, now, "Đơn online (in lại)");
                reprinted = true;
            }
        }
        if (jobs == 0)
            return BadRequest(AppResponse<object>.Fail(
                "Món đã báo bếp hết — chọn «In lại» hoặc kiểm tra máy in bếp đã gán"));
        return Ok(AppResponse<object>.Success(new { jobs, reprinted }));
    }

    [HttpPost("online-orders/{id:guid}/complete")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> CompleteOnlineOrder(
        Guid id, [FromBody] QrOnlineCompleteDto? dto)
    {
        var storeId = RequiredStoreId;
        var order = await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn online"));

        // Số đã thu đi vào phiếu thu ngay lúc hoàn tất — trước đây ghi phiếu đủ tiền mặt rồi mới ghi đè PaidAmount /
        // phương thức trên đơn, sổ quỹ lệch với đơn. Không gửi số đã thu = COD chưa thu (đã giao nội bộ thì coi như đã thu).
        var (ok, err) = dto?.PaidAmount is > 0
            ? await PosOnlineOrderHelper.TryCompletePaidDraftAsync(
                db, storeId, order, CurrentUserEmail,
                string.IsNullOrWhiteSpace(dto.PaymentMethod) ? "Tiền mặt" : dto.PaymentMethod.Trim(),
                dto.PaidAmount.Value, closeTableSession: false, HttpContext.RequestAborted)
            : await PosOnlineOrderHelper.TryCompleteAsCodAsync(
                db, storeId, order, CurrentUserEmail,
                collected: QrOnlineOrderStatuses.Normalize(order.DeliveryStatus) == QrOnlineOrderStatuses.Delivered
                    && !PosOnlineOrderHelper.CodHeldByCarrier(order),
                HttpContext.RequestAborted);
        if (!ok)
            return BadRequest(AppResponse<object>.Fail(err ?? "Không hoàn thành được đơn"));
        eInvoiceAuto.Enqueue(storeId, order.Id);

        PosFloorRealtimeHelper.Notify(hub, storeId, "saleCompleted",
            orderId: order.Id, tableName: "Online", message: order.OrderNo);

        return Ok(AppResponse<object>.Success(MapOnlineOrder(order)));
    }

    [HttpPost("online-orders/{id:guid}/shipment")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> CreateOnlineShipment(
        Guid id, [FromBody] QrOnlineShipmentDto? dto)
    {
        var storeId = RequiredStoreId;
        var order = await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn online"));

        var code = (dto?.CarrierCode ?? "").Trim();
        if (code.Length == 0)
            return BadRequest(AppResponse<object>.Fail("Chọn đơn vị vận chuyển"));

        var (ok, tracking, msg) = await PosOnlineOrderHelper.TryCreateShipmentAsync(
            shipping, db, storeId, order, code, CurrentUserEmail, HttpContext.RequestAborted,
            weightGrams: dto?.WeightGrams,
            lengthCm: dto?.LengthCm,
            widthCm: dto?.WidthCm,
            heightCm: dto?.HeightCm,
            codAmount: dto?.CodAmount,
            serviceCode: dto?.ServiceCode,
            note: dto?.Note,
            shipFeePayer: dto?.ShipFeePayer,
            fixedShipFee: dto?.FixedShipFee);
        if (!ok)
            return BadRequest(AppResponse<object>.Fail(msg ?? "Không tạo được vận đơn"));

        await db.Entry(order).ReloadAsync();

        if (QrOnlineOrderStatuses.Normalize(order.DeliveryStatus) is var st
            && st != QrOnlineOrderStatuses.Shipping
            && st != QrOnlineOrderStatuses.Delivered
            && !QrOnlineOrderStatuses.IsTerminal(st))
        {
            order.DeliveryStatus = QrOnlineOrderStatuses.Shipping;
        }
        await db.SaveChangesAsync();

        PosFloorRealtimeHelper.Notify(hub, storeId, "qrOnlineStatus",
            orderId: order.Id, tableName: "Online",
            message: $"{order.OrderNo} · vận đơn {(tracking ?? code)}");

        return Ok(AppResponse<object>.Success(new
        {
            order = MapOnlineOrder(order),
            trackingCode = tracking,
            message = msg,
        }));
    }

    /// <summary>
    /// Xóa mềm đơn online đã hủy (không còn hiện danh sách). Chỉ khi DeliveryStatus/Status = cancelled.
    /// Nếu còn Status=Completed (bug cũ: hủy giao nhưng chưa hoàn kho) → hoàn kho/DT rồi mới xóa.
    /// </summary>
    [HttpDelete("online-orders/{id:guid}")]
    [RequireModulePermission("PosQrOrder", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> DeleteCancelledOnlineOrder(Guid id)
    {
        var storeId = RequiredStoreId;
        var order = await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == id && o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn online"));

        var delivery = QrOnlineOrderStatuses.Normalize(order.DeliveryStatus);
        var cancelled = order.Status == PosSaleOrderStatus.Cancelled
            || delivery == QrOnlineOrderStatuses.Cancelled;
        if (!cancelled)
            return BadRequest(AppResponse<object>.Fail(
                "Chỉ xóa được đơn online đã hủy"));

        var now = DateTime.UtcNow;

        // Hybrid: DeliveryStatus=cancelled nhưng Status vẫn Completed → hoàn kho/DT trước.
        if (order.Status == PosSaleOrderStatus.Completed)
        {
            // Đơn đã thu tiền: xóa = hủy + hoàn tiền → cần quyền «Hủy hóa đơn đã thu» như đổi trạng thái sang Hủy
            // (trước đây chỉ cần quyền sửa QR order).
            if (await DenyOnlineStatusAsync(order, QrOnlineOrderStatuses.Cancelled) is { } denied)
                return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(denied));
            if (await PosSaleReturnLedger.CustomerReturnTx(db, storeId).AnyAsync(t => t.SaleOrderId == order.Id))
                return BadRequest(AppResponse<object>.Fail("Đơn đã có trả hàng — không thể hủy / xóa"));
            if (await OnlineCancelBlockedAsync(storeId, order) is { } blocked)
                return BadRequest(AppResponse<object>.Fail(blocked));
            await using var cancelTx = await db.Database.BeginTransactionAsync();
            await PosFloorOpGuard.LockOrderRowsAsync(db, [order.Id]);
            if (await PosSaleReturnLedger.CustomerReturnTx(db, storeId).AnyAsync(t => t.SaleOrderId == order.Id))
            {
                await cancelTx.RollbackAsync();
                return BadRequest(AppResponse<object>.Fail("Đơn đã có trả hàng — không thể hủy / xóa"));
            }
            // Thu nợ cho đơn vừa ghi ở máy khác giữa lần kiểm trên và lúc khóa đơn.
            if (await OnlineCancelBlockedAsync(storeId, order) is { } blockedLocked)
            {
                await cancelTx.RollbackAsync();
                return BadRequest(AppResponse<object>.Fail(blockedLocked));
            }
            if (!await PosSaleStockHelper.ClaimCancelAsync(db, storeId, order.Id, CurrentUserEmail))
            {
                await cancelTx.RollbackAsync();
                return BadRequest(AppResponse<object>.Fail("Đơn đang được hủy / xóa ở nơi khác — tải lại danh sách"));
            }
            var stockFullyReversed =
                await PosSaleStockHelper.IsSaleStockFullyReversedAsync(db, storeId, order);
            if (!stockFullyReversed)
            {
                var reversed = await PosSaleStockHelper.ReverseSaleOrderAsync(
                    db, storeId, order, CurrentUserEmail);
                if (!reversed)
                {
                    stockFullyReversed =
                        await PosSaleStockHelper.IsSaleStockFullyReversedAsync(db, storeId, order);
                    if (!stockFullyReversed)
                        return BadRequest(AppResponse<object>.Fail(
                            "Không hoàn được kho — không xóa đơn đã thanh toán"));
                }
            }

            await PosSaleStockHelper.ReverseCustomerOnSaleCancelAsync(db, storeId, order);
            await PosCustomerFinanceHelper.ReversePointsOnSaleCancelAsync(
                db, storeId, order, CurrentUserEmail);
            if (order.VoucherId.HasValue)
            {
                var vch = await db.PosVouchers.AsTracking()
                    .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId);
                if (vch != null && vch.UsedCount > 0)
                {
                    vch.UsedCount -= 1;
                    vch.UpdatedAt = now;
                }
            }
            await PosFinanceSyncHelper.ReverseSaleOnCancelAsync(db, order, CurrentUserId);
            await PosSaleWarrantyHelper.VoidOrderAsync(db, storeId, order.Id, CurrentUserEmail);
            await PosSellIndustryController.RevokeSessionPacksOnSaleCancelAsync(db, storeId, order.Id, CurrentUserEmail);
            order.Status = PosSaleOrderStatus.Cancelled;
            order.DeliveryStatus = QrOnlineOrderStatuses.Cancelled;
            order.UpdatedAt = now;
            order.UpdatedBy = CurrentUserEmail;
            await db.SaveChangesAsync();
            await cancelTx.CommitAsync();
        }

        var deleted = await db.PosSaleOrders
            .Where(o => o.Id == id && o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(o => o.Deleted, now)
                .SetProperty(o => o.UpdatedAt, now)
                .SetProperty(o => o.UpdatedBy, CurrentUserEmail));

        if (deleted == 0)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hoặc đã xóa"));
        ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Deleted(HttpContext, "PosSaleOrder", id, order.OrderNo);

        PosFloorRealtimeHelper.Notify(hub, storeId, "qrOnlineDeleted",
            orderId: id, tableName: "Online", message: order.OrderNo);

        return Ok(AppResponse<object>.Success(new { deleted = true, orderNo = order.OrderNo }));
    }

    [HttpGet("vn-address/units")]
    [AllowAnonymous]
    public IActionResult VnAddressUnits()
    {
        var asm = typeof(PosQrTableOrderController).Assembly;
        using var stream = asm.GetManifestResourceStream("Sbox.VnAdminUnits.json");
        if (stream != null)
        {
            using var ms = new MemoryStream();
            stream.CopyTo(ms);
            var bytes = ms.ToArray();
            return File(bytes, "application/json; charset=utf-8");
        }
        var path = Path.Combine(env.WebRootPath, "data", "vn-admin-units.json");
        if (System.IO.File.Exists(path))
            return PhysicalFile(path, "application/json; charset=utf-8");
        return NotFound(AppResponse<object>.Fail("Thiếu dữ liệu địa chỉ"));
    }

    [HttpPost("{token}/my-orders")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<object>>> GuestMyOrders(
        string token, [FromBody] QrOnlineLookupDto? dto)
    {
        var ctx = await ResolveAnyAsync(token);
        if (ctx.Error != null) return ctx.Error;
        if (!ctx.Ctx!.IsOnline)
            return BadRequest(AppResponse<object>.Fail(
                "Chỉ tra cứu đơn trên link đặt hàng online"));

        var digits = new string((dto?.Phone ?? "").Where(char.IsDigit).ToArray());
        if (digits.Length is < 8 or > 15)
            return BadRequest(AppResponse<object>.Fail("Nhập số điện thoại đã đặt hàng"));

        var rateKey = $"qr-lookup:{token}:{digits}";
        var n = cache.GetOrCreate(rateKey, e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1);
            e.Size = 1;
            return 0;
        });
        if (n >= 12)
            return BadRequest(AppResponse<object>.Fail("Tra cứu quá nhanh — đợi một phút"));
        cache.Set(rateKey, n + 1, new MemoryCacheEntryOptions
        {
            AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1),
            Size = 1,
        });

        var storeId = ctx.Ctx.Store.Id;
        var since = DateTime.UtcNow.AddDays(-30);
        var orders = await db.PosSaleOrders.AsNoTracking()
            .Include(o => o.Lines)
            .Where(o => o.StoreId == storeId && o.Deleted == null
                && o.SalesChannel == QrOnlineOrderStatuses.Channel
                && o.CreatedAt >= since
                && o.DeliveryPhone == digits)
            .OrderByDescending(o => o.CreatedAt)
            .Take(20)
            .ToListAsync();

        var mapped = new List<object>();
        foreach (var o in orders)
        {
            object? pay = null;
            if (o.Status == PosSaleOrderStatus.Draft)
            {
                var amt = o.PayableTotal > 0 ? o.PayableTotal : o.Total;
                pay = await tingeePaid.BuildGuestPaymentAsync(storeId, o, amt, "Online", paid: false);
            }
            mapped.Add(MapOnlineOrder(o, pay));
        }

        return Ok(AppResponse<object>.Success(new
        {
            phone = digits,
            orders = mapped,
        }));
    }

    static object MapOnlineOrder(PosSaleOrder o, object? payment = null)
    {
        var status = QrOnlineOrderStatuses.Normalize(o.DeliveryStatus);
        if (o.Status == PosSaleOrderStatus.Cancelled)
            status = QrOnlineOrderStatuses.Cancelled;
        var lines = o.Lines.Where(l => l.Deleted == null).InEntryOrder()
            .Select(l => new
            {
                productId = l.ProductId,
                name = l.ProductName,
                qty = l.Qty,
                unitPrice = l.UnitPrice,
                lineTotal = l.LineTotal,
                note = l.LineNote,
            })
            .ToList();
        var isPaid = o.Status == PosSaleOrderStatus.Completed || o.PaidAmount > 0;
        return new
        {
            id = o.Id,
            orderNo = o.OrderNo,
            status,
            statusLabel = QrOnlineOrderStatuses.Label(status),
            customerName = o.CustomerName,
            phone = o.DeliveryPhone,
            address = o.DeliveryAddress,
            note = o.Note,
            subTotal = o.SubTotal,
            // Khách phải trả = hàng + phí ship (+ VAT / phụ thu). App dùng «total» để hiển thị và làm tiền thu hộ COD
            // — trước đây trả o.Total (chưa gồm phí ship) → shipper thu thiếu đúng phần phí ship.
            total = o.PayableTotal,
            deliveryFee = o.DeliveryFee,
            paidAmount = o.PaidAmount,
            isPaid,
            canPay = !isPaid && o.Status == PosSaleOrderStatus.Draft,
            canPrintProvisional = o.Status == PosSaleOrderStatus.Draft,
            createdAt = o.CreatedAt,
            updatedAt = o.UpdatedAt,
            saleStatus = o.Status.ToString(),
            trackingCode = o.DeliveryTrackingCode,
            deliveryPartner = o.DeliveryPartner,
            deliveryCarrierCode = o.DeliveryCarrierCode,
            payment,
            lines,
        };
    }

    async Task<string?> ApplyOnlineConfirmSideEffectsAsync(
        Guid storeId,
        PosSaleOrder order,
        QrOrderLockHelper.Options opt,
        CancellationToken ct)
    {
        string? msg = null;
        // Cửa hàng bật Tingee: khách trả bằng QR chuyển khoản trên trang đơn → đơn tự hoàn tất khi tiền về. Trước đây nút
        // «Xác nhận» của thu ngân vẫn tự hoàn tất COD (PaidAmount 0): trang khách báo «Đã thanh toán» khi chưa trả,
        // tiền chuyển khoản sau đó không có phiếu thu, lúc giao lại thu tiền mặt lần nữa. (Submit đã chặn y như vậy.)
        if (opt.OnlineAutoPay && order.Status == PosSaleOrderStatus.Draft
            && await tingeePaid.IsTingeeEnabledAsync(storeId, ct))
            return null;
        if (opt.OnlineAutoPay && order.Status == PosSaleOrderStatus.Draft)
        {
            // Mới xác nhận, chưa giao → chưa thu đồng nào.
            var (ok, err) = await PosOnlineOrderHelper.TryCompleteAsCodAsync(
                db, storeId, order, CurrentUserEmail, collected: false, ct);
            if (ok)
            {
                msg = "Đã tự hoàn thành đơn (COD)";
                eInvoiceAuto.Enqueue(storeId, order.Id);
            }
            else if (!string.IsNullOrWhiteSpace(err))
                msg = err;
        }
        return msg;
    }

    sealed class QrTableCtx(Store Store, PosStoreSellSettings Settings, PosServiceResource? Resource)
    {
        public Store Store { get; } = Store;
        public PosStoreSellSettings Settings { get; } = Settings;
        public PosServiceResource? Resource { get; } = Resource;
        public bool IsOnline => Resource == null;
    }

    sealed record QrToppingPick(Guid Id, string Name, decimal Price);

    sealed record ResolvedQrLine(
        PosProduct Product,
        PosProductVariant? Variant,
        PosProductUnit? Unit,
        decimal Qty,
        string? Note,
        string? ToppingsJson,
        decimal ToppingExtra,
        decimal UnitPrice,
        string LineName);

    async Task<ActionResult<AppResponse<object>>> SubmitOnlineAsync(
        Store store,
        PosStoreSellSettings settings,
        List<ResolvedQrLine> items,
        QrOrderSubmitDto? dto,
        string token,
        string reqId,
        PosPriceList? defaultPriceList)
    {
        var name = (dto?.GuestName ?? "").Trim();
        var phone = (dto?.GuestPhone ?? "").Trim();
        var province = (dto?.GuestProvince ?? "").Trim();
        var ward = (dto?.GuestWard ?? "").Trim();
        var detail = (dto?.GuestAddressDetail ?? "").Trim();
        var address = (dto?.GuestAddress ?? "").Trim();
        if (address.Length < 5)
        {
            address = string.Join(", ",
                new[] { detail, ward, province }.Where(x => x.Length > 0));
        }
        var extraNote = (dto?.GuestNote ?? "").Trim();
        if (name.Length is < 2 or > 80)
            return BadRequest(AppResponse<object>.Fail("Nhập họ tên người nhận (2–80 ký tự)"));
        var digits = new string(phone.Where(char.IsDigit).ToArray());
        if (digits.Length is < 8 or > 15)
            return BadRequest(AppResponse<object>.Fail("Nhập số điện thoại liên hệ"));
        if (province.Length < 2)
            return BadRequest(AppResponse<object>.Fail("Chọn tỉnh / thành phố"));
        if (ward.Length < 2)
            return BadRequest(AppResponse<object>.Fail("Chọn phường / xã"));
        if (detail.Length is < 3 or > 300)
            return BadRequest(AppResponse<object>.Fail("Nhập địa chỉ chi tiết (số nhà, ngõ, tên đường)"));
        if (address.Length is < 8 or > 400)
            address = string.Join(", ", new[] { detail, ward, province });
        if (dto?.Lat is double glat && dto.Lng is double glng
            && glat is >= -90 and <= 90 && glng is >= -180 and <= 180)
        {
            var geo = $"GPS {glat:F5},{glng:F5}";
            extraNote = string.IsNullOrWhiteSpace(extraNote) ? geo : $"{extraNote} · {geo}";
        }
        if (extraNote.Length > 200) extraNote = extraNote[..200];

        var storeId = store.Id;
        var goods = items.Sum(i => (i.UnitPrice + i.ToppingExtra) * i.Qty);
        if (settings.OnlineMinOrder > 0 && goods < settings.OnlineMinOrder)
            return BadRequest(AppResponse<object>.Fail(
                $"Đơn online tối thiểu {settings.OnlineMinOrder:#,0}đ (hiện {goods:#,0}đ)"));
        var shipFee = settings.OnlineShipFee > 0 &&
                      !(settings.OnlineFreeShipFrom > 0 && goods >= settings.OnlineFreeShipFrom)
            ? settings.OnlineShipFee : 0m;
        // Một số điện thoại không giữ quá 3 đơn đang chờ xác nhận — chặn spam khóa tồn.
        var sinceDay = DateTime.UtcNow.AddHours(-24);
        var waiting = await db.PosSaleOrders.AsNoTracking().CountAsync(o =>
            o.StoreId == storeId && o.SalesChannel == QrOnlineOrderStatuses.Channel
            && o.Status == PosSaleOrderStatus.Draft && o.DeliveryPhone == digits && o.CreatedAt > sinceDay
            && (o.DeliveryStatus == null || o.DeliveryStatus == "" || o.DeliveryStatus == QrOnlineOrderStatuses.Pending));
        if (waiting >= 3)
            return BadRequest(AppResponse<object>.Fail(
                "Số điện thoại này đang có 3 đơn chờ xác nhận — vui lòng đợi quán xử lý hoặc gọi trực tiếp"));
        var lockOpt = QrOrderLockHelper.Parse(settings.ExtraJson);
        // Giờ nhận đơn online: ngoài giờ → không cho đặt, hoặc nhận đơn đặt trước (không tự xác nhận / in bếp lúc quán đóng).
        var hours = QrOrderLockHelper.OnlineHours(lockOpt, DateTime.UtcNow);
        if (hours.AfterHours && !hours.AllowPreorder)
            return BadRequest(AppResponse<object>.Fail(
                hours.BlockText));
        var afterHours = hours.AfterHours;
        var autoConfirm = lockOpt.OnlineAutoConfirm && !afterHours;
        var autoPrintKitchen = lockOpt.OnlineAutoPrintKitchen && !afterHours;
        var added = new List<(PosSaleOrderLine Line, decimal Qty, PosProduct Product)>();
        PosSaleOrder? order = null;
        var saved = false;
        for (var attempt = 0; attempt < 5 && !saved; attempt++)
        {
            if (attempt > 0)
                db.ChangeTracker.Clear();
            added.Clear();
            await using var tx = await db.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
            try
            {
                var now = DateTime.UtcNow;
                var orderNo = await PosSaleStockHelper.NextOrderNoAsync(db, storeId, now);
                var note = afterHours
                    ? $"[ĐẶT NGOÀI GIỜ — xử lý khi mở cửa {hours.OpenAtText}] QR online — quán gọi lại xác nhận."
                    : "QR online — quán gọi lại xác nhận.";
                if (!string.IsNullOrWhiteSpace(extraNote))
                    note = $"{note} {extraNote}";
                order = new PosSaleOrder
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    OrderNo = orderNo,
                    Status = PosSaleOrderStatus.Draft,
                    PaymentMethod = "Liên hệ",
                    BranchId = settings.OnlineBranchId,
                    CustomerName = name,
                    DeliveryFee = shipFee,
                    // Khách đã xem tổng tiền lúc đặt → máy bán không tự cộng thêm phụ thu (thu ngân vẫn nhập tay được).
                    SurchargePercent = 0,
                    IsDelivery = true,
                    DeliveryAddress = address,
                    DeliveryProvince = province,
                    DeliveryWard = ward,
                    DeliveryPhone = digits,
                    DeliveryStatus = autoConfirm
                        ? QrOnlineOrderStatuses.Confirmed
                        : QrOnlineOrderStatuses.Pending,
                    Note = note,
                    SaleDate = now,
                    SalesChannel = "QR online",
                    PriceListId = defaultPriceList?.Id,
                    PriceListName = defaultPriceList?.Name,
                    IsActive = true,
                    CreatedBy = "QR online",
                    CreatedAt = now,
                };
                db.PosSaleOrders.Add(order);
                foreach (var item in items)
                {
                    var p = item.Product;
                    var line = new PosSaleOrderLine
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        SaleOrderId = order.Id,
                        ProductId = p.Id,
                        ProductName = item.LineName,
                        UnitName = item.Unit?.UnitName ?? p.BaseUnitName,
                        VariantId = item.Variant?.Id,
                        UnitId = item.Unit?.Id,
                        Qty = item.Qty,
                        UnitPrice = item.UnitPrice,
                        LineTotal = Math.Round((item.UnitPrice + item.ToppingExtra) * item.Qty, 0, MidpointRounding.AwayFromZero),
                        LineNote = item.Note,
                        ToppingsJson = item.ToppingsJson,
                        KitchenSentQty = 0,
                        IsActive = true,
                        CreatedBy = "QR online",
                        CreatedAt = now,
                    };
                    // Add() đã tự gắn dòng vào order.Lines (EF fix-up) — thêm tay lần nữa làm danh sách có dòng 2 lần:
                    // tổng đơn nhân đôi (khách QR / Tingee bị đòi gấp đôi), tự hoàn tất trừ kho 2 lần.
                    db.PosSaleOrderLines.Add(line);
                    added.Add((line, item.Qty, p));
                }

                if (added.Count > 0)
                {
                    var deltaInputs = added
                        .Select(a => (a.Product.Id, a.Qty, a.Line.VariantId, a.Line.UnitId, a.Line.ToppingsJson))
                        .ToList();
                    var reserveErr = await PosSaleStockHelper.SyncDraftStockReservationAsync(
                        db, storeId, [], deltaInputs, settings.AllowNegativeStock);
                    if (reserveErr != null)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<object>.Fail(reserveErr));
                    }
                }

                await db.SaveChangesAsync();
                var subTotal = order.Lines.Where(l => l.Deleted == null).DistinctBy(l => l.Id).Sum(l => l.LineTotal);
                order.SubTotal = subTotal;
                order.Total = Math.Max(0, subTotal - order.Discount);
                order.LockVersion = 1;
                order.UpdatedAt = now;
                order.UpdatedBy = "QR online";
                await db.SaveChangesAsync();
                await tx.CommitAsync();
                saved = true;
            }
            catch (Exception ex) when (attempt < 4 && IsQrConcurrencyFailure(ex))
            {
                await tx.RollbackAsync();
            }
            catch
            {
                await tx.RollbackAsync();
                throw;
            }
        }

        if (!saved || order == null)
            return Conflict(AppResponse<object>.Fail("Không tạo được đơn — gửi lại"));

        var printJobs = 0;
        // Đơn đặt trước ngoài giờ: chưa mời chuyển khoản (quán xác nhận khi mở cửa rồi mới thu).
        var tingeeOn = !afterHours && await tingeePaid.IsTingeeEnabledAsync(storeId);
        if (autoPrintKitchen && autoConfirm)
        {
            try
            {
                printJobs = await TryEnqueueOnlineKitchenAsync(storeId, order.Id, DateTime.UtcNow);
            }
            catch
            {
                // Đơn vẫn lưu — kiểm tra máy in / Agent.
            }
        }

        if (autoConfirm && !tingeeOn)
        {
            try
            {
                await ApplyOnlineConfirmSideEffectsAsync(
                    storeId, order, lockOpt, HttpContext.RequestAborted);
                await db.SaveChangesAsync();
            }
            catch
            {
                // Đơn vẫn lưu — thanh toán thủ công trên POS.
            }
        }

        PosFloorRealtimeHelper.Notify(hub, storeId, "qrOnlineOrder",
            orderId: order.Id, tableName: "Online",
            message: $"{name} · {digits}", branchId: order.BranchId);

        var orderTotal = added.Sum(x => x.Line.LineTotal);
        await PosNotificationHelper.NotifyQrOnlineOrderAsync(
            notificationService,
            db,
            storeId,
            order.Id,
            order.OrderNo,
            name,
            digits,
            orderTotal,
            HttpContext.RequestAborted);

        var finalStatus = QrOnlineOrderStatuses.Normalize(order.DeliveryStatus);
        var payAmt = order.PayableTotal > 0 ? order.PayableTotal : order.Total;
        object? payment = null;
        if (tingeeOn && payAmt > 0 && order.Status == PosSaleOrderStatus.Draft)
        {
            try
            {
                await tingeePaid.UpsertWaitingIntentAsync(storeId, order, payAmt, "Online");
                payment = await tingeePaid.BuildGuestPaymentAsync(
                    storeId, order, payAmt, "Online", paid: false);
            }
            catch { /* khách vẫn đặt được — thanh toán tại quầy */ }
        }
        var payload = new
        {
            ok = true,
            orderNo = order.OrderNo,
            addedLines = added.Count,
            printJobs,
            autoPrint = autoPrintKitchen && autoConfirm,
            needsConfirm = !autoConfirm && !tingeeOn,
            channel = "online",
            orderId = order.Id,
            onlineStatus = finalStatus,
            onlineStatusLabel = QrOnlineOrderStatuses.Label(finalStatus),
            payment,
            message = afterHours
                ? $"Đã nhận đơn đặt trước. Quán đang ngoài giờ — sẽ gọi xác nhận khi mở cửa lúc {hours.OpenAtText}."
                : tingeeOn
                ? "Đã gửi đơn. Quét QR để thanh toán — đơn tự xác nhận khi chuyển khoản xong."
                : autoConfirm
                ? (printJobs > 0
                    ? "Đã xác nhận đơn — phiếu bếp đã gửi in"
                    : autoPrintKitchen
                        ? "Đã xác nhận đơn — chưa in được phiếu bếp (kiểm tra máy in)"
                        : "Đã xác nhận đơn")
                : "Đã gửi đơn. Quán sẽ gọi lại để xác nhận.",
        };
        if (reqId.Length is > 8 and < 80)
            await RememberQrRequestAsync(store.Id, token, reqId, payload, new MemoryCacheEntryOptions
            {
                AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(10),
                Size = 1,
            });
        return Ok(AppResponse<object>.Success(payload));
    }

    async Task<(ActionResult<AppResponse<object>>? Error, QrTableCtx? Ctx)>
        RequireDineInAsync(string token)
    {
        var any = await ResolveAnyAsync(token);
        if (any.Error != null) return any;
        if (any.Ctx!.IsOnline)
            return (BadRequest(AppResponse<object>.Fail(
                "Đơn online — quán sẽ gọi lại, không dùng chức năng tại bàn")), null);
        return any;
    }

    async Task<(ActionResult<AppResponse<object>>? Error, QrTableCtx? Ctx)>
        ResolveAnyAsync(string token)
    {
        token = (token ?? "").Trim();
        if (token.Length is < 8 or > 32)
            return (NotFound(AppResponse<object>.Fail("Mã QR không hợp lệ")), null);

        var table = await ResolveTableAsync(token);
        if (table.Error == null && table.Ctx != null)
            return table;

        var hits = await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.Deleted == null && s.ExtraJson != null && s.ExtraJson.Contains(token))
            .ToListAsync();
        var pausedOnline = false;
        foreach (var s in hits)
        {
            var opt = QrOrderLockHelper.Parse(s.ExtraJson);
            if (!string.Equals((opt.OnlineToken ?? "").Trim(), token, StringComparison.Ordinal))
                continue;
            if (!opt.EnableOnline)
            {
                // Chủ quán tắt đặt online → link cũ báo rõ «tạm ngưng», không phải «không tìm thấy bàn».
                pausedOnline = true;
                continue;
            }
            var store = await db.Stores.AsNoTracking().FirstOrDefaultAsync(x => x.Id == s.StoreId);
            if (store == null) continue;
            return (null, new QrTableCtx(store, s, null));
        }

        if (pausedOnline)
            return (BadRequest(AppResponse<object>.Fail(
                "Quán đang tạm ngưng nhận đơn online — vui lòng quay lại sau hoặc gọi trực tiếp cho quán")), null);
        return table.Error != null
            ? table
            : (NotFound(AppResponse<object>.Fail("Không tìm thấy mã QR")), null);
    }

    async Task<(ActionResult<AppResponse<object>>? Error, QrTableCtx? Ctx)>
        ResolveTableAsync(string token)
    {
        token = (token ?? "").Trim();
        if (token.Length is < 8 or > 32)
            return (NotFound(AppResponse<object>.Fail("Mã QR không hợp lệ")), null);
        var resource = await db.PosServiceResources.AsNoTracking()
            .Include(r => r.Area)
            .FirstOrDefaultAsync(r => r.QrOrderToken == token && r.Deleted == null && r.IsActive);
        if (resource == null)
            return (NotFound(AppResponse<object>.Fail("Không tìm thấy bàn")), null);
        var settings = await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == resource.StoreId && s.Deleted == null);
        if (settings == null || !settings.EnableQrTableOrder || !settings.EnableResources)
            return (BadRequest(AppResponse<object>.Fail("Quán chưa bật gọi món QR tại bàn")), null);
        var store = await db.Stores.AsNoTracking().FirstOrDefaultAsync(s => s.Id == resource.StoreId);
        if (store == null)
            return (NotFound(AppResponse<object>.Fail("Không tìm thấy cửa hàng")), null);
        return (null, new QrTableCtx(store, settings, resource));
    }

    async Task<ActionResult<AppResponse<object>>?> EnforceQrGuestAsync(
        Guid storeId, PosStoreSellSettings settings, double? lat, double? lng)
    {
        var opt = QrOrderLockHelper.Parse(settings.ExtraJson);
        if (!opt.RequireGeofence) return null;
        var fences = await db.Geofences.AsNoTracking()
            .Where(g => g.StoreId == storeId && g.Deleted == null && g.IsActive)
            .Select(g => new { g.Latitude, g.Longitude, g.RadiusMeters })
            .ToListAsync();
        if (fences.Count == 0) return null;
        if (lat is not double la || lng is not double ln)
            return BadRequest(AppResponse<object>.Fail(
                "Bật vị trí trên điện thoại để gọi món trong quán"));
        var inside = QrOrderLockHelper.IsInsideAny(la, ln,
            fences.Select(f => (f.Latitude, f.Longitude, f.RadiusMeters)));
        if (!inside)
            return BadRequest(AppResponse<object>.Fail(
                "Bạn đang ngoài phạm vi quán — chỉ gọi món khi có mặt tại quán"));
        return null;
    }

    /// <param name="payOnly">Khách đang mở bảng thanh toán, trang hỏi lại mỗi 3 giây xem tiền về chưa: chỉ trả hóa đơn và
    /// trạng thái, bỏ thực đơn (trước đây mỗi lần hỏi đọc lại toàn bộ món, giá, topping — 20 bàn cùng chờ là 7 lượt/giây).</param>
    async Task<object> BuildMenuAsync(Store store, PosServiceResource? resource, PosStoreSellSettings settings, bool online = false, bool payOnly = false)
    {
        var useCustomMenu = PosQrMenuService.UseCustomMenu(settings.ExtraJson);
        var menuMap = payOnly ? new Dictionary<Guid, PosQrMenuItem>() : await qrMenu.LoadMapAsync(store.Id);
        var menuPriceOverrides = payOnly
            ? new Dictionary<string, decimal>()
            : (await PosPriceListResolver.LoadDefaultForTodayAsync(db, store.Id)).Overrides;

        var products = payOnly ? [] : await db.PosProducts.AsNoTracking()
            .Include(p => p.Category)
            .Where(p => p.StoreId == store.Id && p.Deleted == null && p.IsActive && p.IsDirectSale
                && !p.IsTopping
                && !p.RequiresSerial
                && !(p.ProductType == PosProductType.Service && p.ServiceBillingMode != PosServiceBillingMode.Flat))
            // Thứ tự giống màn bán hàng: SortOrder món đánh lại từ 0 ở từng nhóm, xếp suông
            // theo SortOrder thì món các nhóm xen nhau trên thực đơn của khách.
            .OrderByMenu().ThenBy(p => p.Name)
            .ToListAsync();

        products = PosQrMenuService.FilterProducts(products, menuMap, useCustomMenu, online);

        var productIds = products.Select(p => p.Id).ToList();
        var variants = productIds.Count == 0
            ? []
            : await db.PosProductVariants.AsNoTracking()
                .Where(v => productIds.Contains(v.ProductId) && v.StoreId == store.Id
                    && v.Deleted == null && v.IsActive)
                .OrderBy(v => v.Name)
                .ToListAsync();
        if (!settings.AllowNegativeStock)
            await LimitToBranchStockAsync(store.Id, online ? settings.OnlineBranchId : resource?.BranchId, products, variants);
        var variantsByProduct = variants.GroupBy(v => v.ProductId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var saleUnits = productIds.Count == 0
            ? []
            : await db.PosProductUnits.AsNoTracking()
                .Where(u => productIds.Contains(u.ProductId) && u.StoreId == store.Id
                    && u.Deleted == null && u.IsDirectSale)
                .OrderByDescending(u => u.IsBaseUnit)
                .ThenBy(u => u.ConversionRate)
                .ToListAsync();
        var unitsByProduct = saleUnits.GroupBy(u => u.ProductId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var toppingCatalog = await LoadToppingCatalogGroupedAsync(store.Id, productIds);

        var cats = products
            .Where(p => p.CategoryId != null)
            .GroupBy(p => p.CategoryId!.Value)
            // Tab nhóm theo thứ tự «Sắp xếp menu» (trước đây xếp theo tên nhóm).
            .OrderBy(g => g.First().Category?.SortOrder ?? int.MaxValue)
            .ThenBy(g => g.First().Category?.Name ?? "Khác")
            .Select(g => new { id = g.Key, name = g.First().Category?.Name ?? "Khác" })
            .ToList();

        Guid? orderId = null;
        object? bill = null;
        PosSaleOrder? openOrder = null;
        decimal billPayable = 0;
        if (!online && resource != null)
        {
            var session = await db.PosResourceSessions.AsNoTracking()
                .Where(s => s.ResourceId == resource.Id && s.Deleted == null
                    && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused))
                .OrderByDescending(s => s.StartedAt)
                .FirstOrDefaultAsync();
            if (session?.SaleOrderId is Guid oid)
            {
                orderId = oid;
                openOrder = await db.PosSaleOrders.AsNoTracking().Include(o => o.Lines)
                    .FirstOrDefaultAsync(o => o.Id == oid && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft);
                if (openOrder != null)
                {
                    var started = openOrder.ServiceStartedAt ?? openOrder.SaleDate ?? openOrder.CreatedAt;
                    var vn = VnTimeHelper.UtcToVn(started);
                    var vis = openOrder.Lines.Where(l => l.Deleted == null).InEntryOrder();
                    var lines = vis.Select(l =>
                    {
                        var qty = l.Qty;
                        var unit = qty > 0
                            ? Math.Round(l.LineTotal / qty, 0, MidpointRounding.AwayFromZero)
                            : l.UnitPrice;
                        return new
                        {
                            name = l.ProductName,
                            qty,
                            unitName = l.UnitName,
                            unitPrice = unit,
                            lineTotal = l.LineTotal,
                            note = KitchenNoteText(l.ToppingsJson, l.LineNote),
                        };
                    }).ToList();
                    var linesTotal = vis.Sum(l => l.LineTotal);
                    // Một hàm tính chung với lệnh chờ / lúc tiền về: trước đây bill khách = Σ dòng − giảm giá + VAT (bỏ phụ
                    // thu, voucher, điểm, cọc) và VAT theo thiết lập HĐĐT trong khi màn bán tính theo thiết lập thuế bán hàng.
                    var calc = await PosDraftPayableHelper.ComputeAsync(db, store.Id, openOrder);
                    var discount = Math.Max(0, linesTotal - Math.Max(0, openOrder.Total));
                    var vat = calc.Vat;
                    var payable = calc.Due;
                    var tax = QrOrderTaxHelper.Resolve(settings.ExtraJson, null);
                    billPayable = payable;
                    bill = new
                    {
                        title = "HÓA ĐƠN TẠM TÍNH",
                        unpaid = true,
                        storeName = store.Name,
                        storeAddress = store.Address,
                        storePhone = store.Phone,
                        tableName = resource.Name,
                        areaName = resource.Area?.Name,
                        orderNo = openOrder.OrderNo,
                        dateText = vn.ToString("dd/MM/yyyy"),
                        timeText = vn.ToString("HH:mm"),
                        guestCount = session.GuestCount,
                        lines,
                        subTotal = linesTotal,
                        discount,
                        vatAmount = vat,
                        vatRate = tax.VatRate,
                        taxMode = tax.Mode,
                        surcharge = Math.Max(0, openOrder.SurchargeAmount) + Math.Max(0, openOrder.DeliveryFee),
                        paidBefore = calc.AlreadyPaid,
                        total = payable,
                    };
                }
            }
        }

        var lockOpt = QrOrderLockHelper.Parse(settings.ExtraJson);
        var tableOpen = openOrder != null;
        var geoConfigured = !online && await db.Geofences.AsNoTracking()
            .AnyAsync(g => g.StoreId == store.Id && g.Deleted == null && g.IsActive);
        var canOrder = online || !lockOpt.RequireOpenSession || tableOpen;
        string? lockMessage = canOrder
            ? null
            : "Thu ngân chưa mở bàn — chưa gọi món được";
        var hours = online ? QrOrderLockHelper.OnlineHours(lockOpt, DateTime.UtcNow) : default;
        if (online && hours.AfterHours)
        {
            if (hours.AllowPreorder)
            {
                lockMessage = hours.PreorderText;
            }
            else
            {
                canOrder = false;
                lockMessage = hours.BlockText;
            }
        }
        var lockInfo = new
        {
            requireOpenSession = online ? false : lockOpt.RequireOpenSession,
            tableOpen,
            requireGeofence = online ? false : lockOpt.RequireGeofence,
            geoConfigured,
            canOrder,
            message = lockMessage,
            onlineHours = online && hours.Enabled
                ? new { today = hours.TodayText, nextOpen = hours.NextOpen, openNow = hours.OpenNow, preorder = hours.AllowPreorder }
                : null,
        };

        object? payment = null;
        var billPaid = false;
        if (!online && resource != null)
        {
            if (openOrder != null && billPayable > 0)
            {
                payment = await tingeePaid.BuildGuestPaymentAsync(
                    store.Id, openOrder, billPayable, TableLabel(resource), paid: false);
                if (await tingeePaid.IsTingeeEnabledAsync(store.Id))
                    await tingeePaid.UpsertWaitingIntentAsync(
                        store.Id, openOrder, billPayable, TableLabel(resource));
            }
            else if (openOrder == null)
            {
                var since = DateTime.UtcNow.AddMinutes(-20);
                var recent = await db.PosSaleOrders.AsNoTracking()
                    .Where(o => o.StoreId == store.Id && o.Deleted == null
                        && o.ServiceResourceId == resource.Id
                        && o.Status == PosSaleOrderStatus.Completed
                        && o.UpdatedAt >= since
                        && (o.PaymentMethod == "Tingee" || o.PaymentMethod == "MoMo"))
                    .OrderByDescending(o => o.UpdatedAt)
                    .FirstOrDefaultAsync();
                if (recent != null)
                {
                    billPaid = true;
                    payment = await tingeePaid.BuildGuestPaymentAsync(
                        store.Id, recent, recent.PaidAmount > 0 ? recent.PaidAmount : recent.PayableTotal,
                        TableLabel(resource), paid: true);
                }
            }
        }

        var brand = QrOrderLockHelper.ParseBrand(settings.ExtraJson);
        var qrOpt = QrOrderLockHelper.Parse(settings.ExtraJson);
        var urlBase = PublicBase();
        return new
        {
            channel = online ? "online" : "table",
            partial = payOnly,
            storeName = store.Name,
            storePhone = store.Phone,
            storeZalo = qrOpt.StoreZalo ?? store.Phone,
            storeAddress = store.Address,
            storeProvince = store.Province,
            logoUrl = PublicMediaUrl(urlBase, brand.LogoUrl),
            defaultLogoUrl = $"{urlBase.TrimEnd('/')}/api/pos/qr-order/brand/default-logo",
            banners = brand.Banners.Select(b => PublicMediaUrl(urlBase, b)).Where(x => x != null),
            tableName = online ? "Đặt online" : resource?.Name,
            areaName = online ? null : resource?.Area?.Name,
            tableCode = online ? null : resource?.Code,
            autoPrintKitchen = settings.EnableQrOrderAutoPrint,
            useCustomMenu,
            categories = cats,
            products = products.Select(p =>
            {
                menuMap.TryGetValue(p.Id, out var menuItem);
                var pVars = variantsByProduct.GetValueOrDefault(p.Id) ?? [];
                var pUnits = unitsByProduct.GetValueOrDefault(p.Id) ?? [];
                toppingCatalog.TryGetValue(p.Id, out var tops);
                var exposeUnits = pVars.Count == 0 && pUnits.Count > 0
                    ? (pUnits.Count > 1 ? pUnits : pUnits.Where(u => !u.IsBaseUnit).ToList())
                    : [];
                var soldOut = PosDailySoldOutHelper.IsLockedToday(
                        p.DailySoldOutOn, PosDailySoldOutHelper.BusinessDate(settings.ReportDayStartHour))
                    || (!settings.AllowNegativeStock
                    && p.ProductType == PosProductType.Goods
                    && pVars.Count == 0
                    && exposeUnits.Count == 0
                    && (p.OnHandQty - p.ReservedQty) <= 0);
                var storePrice = p.BasePrice;
                var displayPrice = PosPriceListResolver.ResolvePrice(menuPriceOverrides, p.Id, null, null)
                    ?? PosQrMenuService.ResolveProductPrice(p, menuItem);
                return new
                {
                    id = p.Id,
                    name = p.Name,
                    price = displayPrice,
                    storePrice,
                    customPrice = menuItem?.QrPrice,
                    imageUrl = PublicMediaUrl(urlBase, p.ImageUrl),
                    categoryId = p.CategoryId,
                    soldOut,
                    // Món bật «Bán số lẻ» (cá theo kg…): trang QR cho tăng/giảm 0,5.
                    allowDecimalQty = PosQtyRules.AllowsDecimal(p),
                    variants = pVars.Select(v => new
                    {
                        id = v.Id,
                        name = v.Name,
                        price = PosPriceListResolver.ResolvePrice(menuPriceOverrides, p.Id, v.Id, null,
                            unitOnlyVariant: PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
                            ?? PosQrMenuService.ResolveVariantPrice(p, v, menuItem),
                        // Chỉ hàng hóa có tồn mới «hết hàng» theo kho (dịch vụ / đồ pha chế không theo tồn) — khớp lúc gửi món.
                        soldOut = !settings.AllowNegativeStock
                            && p.ProductType == PosProductType.Goods
                            && QrVariantAvailQty(p, v) <= 0,
                    }),
                    units = exposeUnits.Select(u => new
                    {
                        id = u.Id,
                        name = u.UnitName,
                        price = PosPriceListResolver.ResolvePrice(menuPriceOverrides, p.Id, null, u.Id)
                            ?? PosQrMenuService.ResolveUnitPrice(p, u, menuItem),
                        soldOut = !settings.AllowNegativeStock
                            && p.ProductType == PosProductType.Goods
                            && QrUnitAvailQty(p, u) <= 0,
                    }),
                    toppings = (tops?.Direct ?? []).Select(t => new { id = t.Id, name = t.Name, price = t.Price }),
                    toppingGroups = (tops?.Groups ?? []).Select(g => new
                    {
                        name = g.Name,
                        items = g.Items.Select(t => new { id = t.Id, name = t.Name, price = t.Price }),
                    }),
                };
            }),
            bill,
            orderId,
            payment,
            paid = billPaid,
            orderLock = lockInfo,
        };
    }

    async Task<int> EnqueueKitchenAsync(
        Guid storeId,
        PosServiceResource resource,
        PosSaleOrder order,
        List<(PosSaleOrderLine Line, decimal Qty, PosProduct Product)> added,
        DateTime now)
        => await EnqueueKitchenSlipAsync(
            storeId, order, TableLabel(resource), added, now);

    async Task<int> TryEnqueueOnlineKitchenAsync(
        Guid storeId,
        Guid orderId,
        DateTime now)
    {
        var order = await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .FirstOrDefaultAsync(o => o.Id == orderId && o.StoreId == storeId && o.Deleted == null);
        if (order == null) return 0;
        var lines = order.Lines.Where(l => l.Deleted == null).ToList();
        if (lines.Count == 0) return 0;
        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts.AsNoTracking()
            .Include(p => p.Category)
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        var added = new List<(PosSaleOrderLine Line, decimal Qty, PosProduct Product)>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            var sentBefore = line.KitchenSentQty;
            var pending = line.Qty - sentBefore;
            if (pending <= 0) continue;
            line.KitchenSentQty = line.Qty;
            line.KitchenSentAt = now;
            PosKitchenKdsHelper.OnSent(line, sentBefore);
            added.Add((line, pending, p));
        }
        if (added.Count == 0) return 0;
        PosKitchenKdsHelper.StampRound(lines, added.Select(a => a.Line));
        await db.SaveChangesAsync();
        var label = string.IsNullOrWhiteSpace(order.CustomerName)
            ? "Đơn online"
            : $"Online · {order.CustomerName}";
        return await EnqueueKitchenSlipAsync(storeId, order, label, added, now, "Đơn online");
    }

    async Task<int> EnqueueKitchenSlipAsync(
        Guid storeId,
        PosSaleOrder order,
        string tableName,
        List<(PosSaleOrderLine Line, decimal Qty, PosProduct Product)> added,
        DateTime now,
        string senderName = "QR khách",
        bool isCancel = false)
    {
        // Máy theo chi nhánh của đơn — trước đây đơn QR chi nhánh B ra máy bếp chi nhánh A.
        var fallback = (isCancel
                ? (await dispatch.ResolvePrintersForBranchAsync(storeId, PosPrintDocumentType.KitchenVoid, order.BranchId)).FirstOrDefault()
                : null)
            ?? (await dispatch.ResolvePrintersForBranchAsync(storeId, PosPrintDocumentType.KitchenSlip, order.BranchId)).FirstOrDefault();
        var toBranch = await dispatch.BranchPrinterMapperAsync(storeId, order.BranchId);
        // Combo: in món con dưới tên combo («- 2 Cà phê») như phiếu bếp thu ngân gửi (FloorOps) và KDS —
        // trước đây phiếu QR / online chỉ có tên combo, bếp không biết làm món gì.
        var comboParts = await PosKdsController.ComboPartsAsync(db, storeId, added.Select(r => (Guid?)r.Line.ProductId));
        string? NoteOf((PosSaleOrderLine Line, decimal Qty, PosProduct Product) r) =>
            PosKdsController.KitchenNoteWithCombo(
                PosKdsController.ComboComponents(comboParts, r.Line.ProductId, r.Qty),
                KitchenNoteText(r.Line.ToppingsJson, r.Line.LineNote));
        var groups = new Dictionary<Guid, List<(Guid LineId, string Name, decimal Qty, string? Unit, string? Note)>>();
        foreach (var row in added)
        {
            var printerId = toBranch(row.Product.DefaultPrinterId ?? row.Product.Category?.DefaultPrinterId)
                ?? fallback?.Id;
            if (printerId == null) continue;
            if (!groups.TryGetValue(printerId.Value, out var list))
            {
                list = [];
                groups[printerId.Value] = list;
            }
            list.Add((row.Line.Id, row.Line.ProductName, row.Qty, row.Line.UnitName, NoteOf(row)));
        }
        if (groups.Count == 0 && fallback != null)
        {
            groups[fallback.Id] = added.Select(r =>
                (r.Line.Id, r.Line.ProductName, r.Qty, r.Line.UnitName, NoteOf(r))).ToList();
        }
        // Món đã đánh dấu «đã báo bếp» nhưng không thuộc phiếu nào (chưa gán máy in bếp) → trả lại, báo máy bán.
        var covered = groups.Values.SelectMany(g => g).Select(x => x.LineId).ToHashSet();
        var lineById = added.GroupBy(r => r.Line.Id).ToDictionary(g => g.Key, g => g.First().Line);
        var orphanRows = added.Where(r => !covered.Contains(r.Line.Id))
            .Select(r => KitchenLineRef.Of(r.Line, r.Qty)).ToList();
        if (!isCancel && orphanRows.Count > 0)
            await dispatch.RevertKitchenLinesAsync(storeId, order.Id, orphanRows, order.OrderNo);
        // Phiếu tổng: máy «nhận mọi món» nhận bản sao như phía app (trước đây phiếu máy chủ tự gửi bỏ sót).
        var copyOnly = PosPrintDispatchService.AddKitchenCopies(groups,
            groups.Values.SelectMany(g => g).GroupBy(x => x.LineId).Select(g => g.First()).ToList(),
            x => x.LineId, await dispatch.KitchenCopyAllPrinterIdsAsync(storeId, branchId: order.BranchId));

        var tbl = tableName.Trim();
        if (tbl.Length == 0) tbl = "QR";
        var jobs = 0;
        var stamp = now.ToString("HHmmss");
        foreach (var g in groups)
        {
            var payload = JsonSerializer.Serialize(new
            {
                tableName = tbl,
                isCancel,
                senderName,
                orderNo = order.OrderNo ?? "",
                sentAt = now.ToUniversalTime().ToString("o"),
                slipInfo = isCancel ? null : PosOrderNoteText.SlipInfo(order.Note),
                lines = g.Value.Select(l => new
                {
                    productName = l.Name,
                    qty = l.Qty,
                    unitName = l.Unit,
                    note = l.Note,
                }),
            });
            // Thêm mã ngẫu nhiên: 2 lần gọi món cùng bàn trong cùng giây không bị coi là trùng (mất phiếu).
            var refNo = $"{(isCancel ? "QRV" : "QR")}|{order.OrderNo}|{stamp}|{g.Key.ToString("N")[..6]}|{Guid.NewGuid().ToString("N")[..4]}";
            var lineRefs = g.Value.Where(l => !copyOnly.Contains((g.Key, l.LineId)))
                .Select(l => KitchenLineRef.Of(lineById[l.LineId], l.Qty)).ToList();
            try
            {
                await dispatch.EnqueueJobAsync(new EnqueuePrintJobRequest(
                    storeId,
                    isCancel ? PosPrintDocumentType.KitchenVoid : PosPrintDocumentType.KitchenSlip,
                    PosPrintPayloadFormat.KitchenSlipJson,
                    payload,
                    1,
                    refNo,
                    order.Id,
                    null,
                    senderName,
                    g.Key,
                    KitchenLinesJson: isCancel || lineRefs.Count == 0
                        ? null
                        : PosPrintDispatchService.SerializeKitchenLines(lineRefs),
                    BranchId: order.BranchId));
                jobs++;
            }
            catch (InvalidOperationException) when (!isCancel || lineRefs.Count == 0)
            {
                // Không tạo được lệnh (máy in đã xóa / chưa cấu hình) — trước đây nuốt lỗi, món vẫn «đã báo bếp».
                // Bản sao phiếu tổng lỗi thì bỏ qua, không trả món (phiếu chính có máy in riêng).
                if (!isCancel && lineRefs.Count > 0)
                    await dispatch.RevertKitchenLinesAsync(storeId, order.Id, lineRefs, refNo);
            }
        }
        if (!isCancel) jobs += await EnqueueCupLabelsAsync(storeId, order, tbl, added, now);
        return jobs;
    }

    /// <summary>Hủy đơn online đã báo bếp → phiếu HỦY ra đúng máy bếp đã in (bếp không làm món cho đơn đã hủy).</summary>
    async Task<int> TryEnqueueOnlineKitchenVoidAsync(Guid storeId, PosSaleOrder order, DateTime now)
    {
        var sent = order.Lines.Where(l => l.Deleted == null && l.KitchenSentQty > 0).ToList();
        if (sent.Count == 0) return 0;
        var productIds = sent.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts.AsNoTracking()
            .Include(p => p.Category)
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        var rows = sent
            .Where(l => products.ContainsKey(l.ProductId))
            .Select(l => (Line: l, Qty: l.KitchenSentQty, Product: products[l.ProductId]))
            .ToList();
        if (rows.Count == 0) return 0;
        var label = string.IsNullOrWhiteSpace(order.CustomerName)
            ? "Đơn online"
            : $"Online · {order.CustomerName}";
        return await EnqueueKitchenSlipAsync(storeId, order, label, rows, now, "Đơn online (hủy)", isCancel: true);
    }

    /// <summary>
    /// Tem dán ly cho đơn QR / online: cửa hàng chọn «Tự in khi báo bếp» (sell-settings extraJson cupLabel.mode =
    /// withKitchen) và có máy tem bếp → một lệnh in tem (Agent trên máy cắm máy tem vẽ tem theo mẫu Tem báo bếp).
    /// Trước đây đơn QR / online chỉ ra phiếu bếp, quầy phải tự bấm in tem từng ly.
    /// </summary>
    async Task<int> EnqueueCupLabelsAsync(
        Guid storeId,
        PosSaleOrder order,
        string tableName,
        List<(PosSaleOrderLine Line, decimal Qty, PosProduct Product)> added,
        DateTime now)
    {
        try
        {
            var extra = await db.PosStoreSellSettings.AsNoTracking()
                .Where(s => s.StoreId == storeId && s.Deleted == null)
                .Select(s => s.ExtraJson)
                .FirstOrDefaultAsync();
            if (!string.Equals(CupLabelMode(extra), "withKitchen", StringComparison.OrdinalIgnoreCase)) return 0;
            var printer = (await dispatch.ResolvePrintersForBranchAsync(storeId, PosPrintDocumentType.KitchenLabel, order.BranchId)).FirstOrDefault();
            if (printer == null) return 0;

            var tickets = new List<Dictionary<string, object?>>();
            foreach (var row in added)
            {
                var whole = row.Qty == Math.Floor(row.Qty);
                var copies = whole ? (int)Math.Clamp(row.Qty, 1, 50) : 1;
                var labelNote = PosOrderNoteText.LabelNote(row.Line.LineNote, order.Note);
                for (var i = 0; i < copies; i++)
                {
                    tickets.Add(new Dictionary<string, object?>
                    {
                        ["productName"] = row.Line.ProductName,
                        ["note"] = KitchenNoteText(row.Line.ToppingsJson, labelNote),
                        ["qtyLabel"] = whole ? null : row.Qty.ToString("0.###", System.Globalization.CultureInfo.GetCultureInfo("vi-VN")),
                        ["tableLabel"] = tableName,
                        ["orderNo"] = order.OrderNo,
                        ["unitLabel"] = row.Line.UnitName,
                        ["price"] = row.Line.UnitPrice > 0 ? row.Line.UnitPrice : null,
                        // Mẫu tem đặt topping / ghi chú ở hai ô riêng và có mã vạch sản phẩm.
                        // «note» (gộp) giữ cho Agent bản cũ.
                        ["toppings"] = KitchenNoteText(row.Line.ToppingsJson, null),
                        ["lineNote"] = labelNote,
                        ["barcode"] = string.IsNullOrWhiteSpace(row.Product.Barcode) ? null : row.Product.Barcode.Trim(),
                        ["productCode"] = string.IsNullOrWhiteSpace(row.Product.ProductCode) ? null : row.Product.ProductCode.Trim(),
                    });
                }
            }
            if (tickets.Count == 0) return 0;
            // Số thứ tự ly theo cả lần in (Ly k/N).
            for (var i = 0; i < tickets.Count; i++)
                tickets[i]["qtyLabel"] ??= $"{i + 1}/{tickets.Count}";

            var payload = JsonSerializer.Serialize(new { kind = "cupLabels", tickets });
            await dispatch.EnqueueJobAsync(new EnqueuePrintJobRequest(
                storeId,
                PosPrintDocumentType.KitchenLabel,
                PosPrintPayloadFormat.KitchenSlipJson,
                payload,
                1,
                $"CUP|{order.OrderNo}|{now:HHmmss}",
                order.Id,
                null,
                "Tem ly",
                printer.Id,
                BranchId: order.BranchId));
            return 1;
        }
        catch
        {
            return 0; // tem ly không chặn phiếu bếp
        }
    }

    /// <summary>Chế độ tem ly mặc định của cửa hàng (extraJson «cupLabel.mode»: off / manual / withKitchen / onCheckout).</summary>
    internal static string? CupLabelMode(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return null;
        try
        {
            using var doc = JsonDocument.Parse(extraJson);
            return doc.RootElement.TryGetProperty("cupLabel", out var c) && c.ValueKind == JsonValueKind.Object
                   && c.TryGetProperty("mode", out var m) && m.ValueKind == JsonValueKind.String
                ? m.GetString()
                : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    async Task<Dictionary<Guid, Dictionary<Guid, QrToppingPick>>> LoadToppingCatalogAsync(
        Guid storeId, List<Guid> productIds)
    {
        var grouped = await LoadToppingCatalogGroupedAsync(storeId, productIds);
        var map = new Dictionary<Guid, Dictionary<Guid, QrToppingPick>>();
        foreach (var (pid, bag) in grouped)
        {
            var byId = new Dictionary<Guid, QrToppingPick>();
            foreach (var t in bag.Direct) byId[t.Id] = t;
            foreach (var g in bag.Groups)
                foreach (var t in g.Items)
                    byId[t.Id] = t;
            map[pid] = byId;
        }
        return map;
    }

    sealed class ToppingBag
    {
        public List<QrToppingPick> Direct { get; init; } = [];
        public List<(string Name, List<QrToppingPick> Items)> Groups { get; init; } = [];
    }

    async Task<Dictionary<Guid, ToppingBag>> LoadToppingCatalogGroupedAsync(
        Guid storeId, List<Guid> productIds)
    {
        var result = new Dictionary<Guid, ToppingBag>();
        if (productIds.Count == 0) return result;

        var direct = await db.PosProductToppingOptions.AsNoTracking()
            .Include(t => t.ToppingProduct)
            .Where(t => productIds.Contains(t.ProductId) && t.StoreId == storeId
                && t.Deleted == null && t.IsActive)
            .OrderBy(t => t.SortOrder)
            .ToListAsync();
        var directByProduct = direct.GroupBy(t => t.ProductId)
            .ToDictionary(g => g.Key, g => g
                .Where(t => t.ToppingProduct != null && t.ToppingProduct.Deleted == null && t.ToppingProduct.IsActive)
                .Select(t => new QrToppingPick(
                    t.ToppingProductId,
                    t.ToppingProduct!.Name,
                    t.ExtraPrice ?? t.ToppingProduct.BasePrice))
                .ToList());

        var links = await db.PosProductToppingGroupLinks.AsNoTracking()
            .Where(l => productIds.Contains(l.ProductId) && l.StoreId == storeId
                && l.Deleted == null && l.IsActive)
            .OrderBy(l => l.SortOrder)
            .ToListAsync();
        var groupIds = links.Select(l => l.GroupId).Distinct().ToList();
        var groups = groupIds.Count == 0
            ? new Dictionary<Guid, PosToppingGroup>()
            : await db.PosToppingGroups.AsNoTracking()
                .Where(g => groupIds.Contains(g.Id) && g.StoreId == storeId
                    && g.Deleted == null && g.IsActive)
                .ToDictionaryAsync(g => g.Id);
        var groupItems = groupIds.Count == 0
            ? []
            : await db.PosToppingGroupItems.AsNoTracking()
                .Include(i => i.ToppingProduct)
                .Where(i => groupIds.Contains(i.GroupId) && i.StoreId == storeId
                    && i.Deleted == null && i.IsActive)
                .OrderBy(i => i.SortOrder)
                .ToListAsync();
        var itemsByGroup = groupItems.GroupBy(i => i.GroupId)
            .ToDictionary(g => g.Key, g => g
                .Where(i => i.ToppingProduct != null && i.ToppingProduct.Deleted == null && i.ToppingProduct.IsActive)
                .Select(i => new QrToppingPick(
                    i.ToppingProductId,
                    i.ToppingProduct!.Name,
                    i.ExtraPrice ?? i.ToppingProduct.BasePrice))
                .ToList());

        foreach (var pid in productIds)
        {
            var groupList = new List<(string Name, List<QrToppingPick> Items)>();
            foreach (var link in links.Where(l => l.ProductId == pid))
            {
                if (!groups.TryGetValue(link.GroupId, out var grp)) continue;
                if (!itemsByGroup.TryGetValue(grp.Id, out var gItems) || gItems.Count == 0)
                    continue;
                groupList.Add((grp.Name, gItems));
            }
            var bag = new ToppingBag
            {
                Direct = directByProduct.GetValueOrDefault(pid) ?? [],
                Groups = groupList,
            };
            if (bag.Direct.Count > 0 || bag.Groups.Count > 0)
                result[pid] = bag;
        }
        return result;
    }

    static string TableLabel(PosServiceResource resource) =>
        string.IsNullOrWhiteSpace(resource.Area?.Name)
            ? resource.Name
            : $"{resource.Area!.Name} · {resource.Name}";

    string ClientIp() => HttpContext.Connection.RemoteIpAddress?.ToString() ?? "?";

    /// <summary>
    /// Xếp hàng các lượt gửi cùng mã yêu cầu trong tiến trình API (mỗi lần một lượt). Chờ tối đa 30 giây; quá hạn
    /// thì cho chạy tiếp như trước đây chứ không chặn khách đặt món.
    /// </summary>
    sealed class QrRequestGate : IDisposable
    {
        sealed class Slot
        {
            public readonly SemaphoreSlim Sem = new(1, 1);
            public int Refs;
        }

        static readonly Dictionary<string, Slot> Slots = new();

        readonly string _key;
        readonly Slot _slot;
        readonly bool _entered;

        QrRequestGate(string key, Slot slot, bool entered)
        {
            _key = key;
            _slot = slot;
            _entered = entered;
        }

        public static async Task<QrRequestGate> EnterAsync(string key)
        {
            Slot slot;
            lock (Slots)
            {
                if (!Slots.TryGetValue(key, out slot!))
                    Slots[key] = slot = new Slot();
                slot.Refs++;
            }
            var entered = false;
            try { entered = await slot.Sem.WaitAsync(TimeSpan.FromSeconds(30)); }
            catch { /* không chặn đặt món */ }
            return new QrRequestGate(key, slot, entered);
        }

        public void Dispose()
        {
            if (_entered) _slot.Sem.Release();
            lock (Slots)
            {
                if (--_slot.Refs == 0) Slots.Remove(_key);
            }
        }
    }

    /// <summary>Mã yêu cầu đã xử lý: tìm bộ nhớ trước, rồi nhật ký trong CSDL (còn sau khi khởi động lại / nhiều máy chủ).</summary>
    bool TryGetQrRequest(string token, Guid storeId, string reqId, out object? result)
    {
        if (cache.TryGetValue($"qr-req:{token}:{reqId}", out object? cached) && cached != null)
        {
            result = cached;
            return true;
        }
        try
        {
            var json = db.PosQrRequestLogs.AsNoTracking()
                .Where(l => l.StoreId == storeId && l.RequestId == reqId && l.Deleted == null)
                .Select(l => l.ResultJson).FirstOrDefault();
            if (!string.IsNullOrWhiteSpace(json))
            {
                result = JsonSerializer.Deserialize<JsonElement>(json);
                return true;
            }
        }
        catch { /* không chặn đặt hàng nếu nhật ký lỗi */ }
        result = null;
        return false;
    }

    async Task RememberQrRequestAsync(Guid storeId, string token, string reqId, object payload, MemoryCacheEntryOptions opts)
    {
        cache.Set($"qr-req:{token}:{reqId}", payload, opts);
        try
        {
            db.PosQrRequestLogs.Add(new PosQrRequestLog
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                RequestId = reqId,
                Token = token.Length > 80 ? token[..80] : token,
                ResultJson = JsonSerializer.Serialize(payload),
                IsActive = true,
                CreatedBy = "QR",
            });
            await db.SaveChangesAsync();
        }
        catch
        {
            db.ChangeTracker.Clear(); // trùng mã yêu cầu (đua) hoặc lỗi ghi — bộ nhớ vẫn giữ kết quả
        }
    }

    bool TryGuestRateLimit(string key, int maxPerMinute, out ActionResult<AppResponse<object>>? fail)
    {
        var n = cache.GetOrCreate(key, e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1);
            e.Size = 1;
            return 0;
        });
        if (n >= maxPerMinute)
        {
            fail = BadRequest(AppResponse<object>.Fail("Thao tác quá nhanh — đợi một phút rồi thử lại"));
            return false;
        }
        cache.Set(key, n + 1, new MemoryCacheEntryOptions
        {
            AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1),
            Size = 1,
        });
        fail = null;
        return true;
    }

    static string QrAddInfo(string? table, string? orderNo)
    {
        var raw = $"{table} {orderNo}".Trim();
        var chars = raw.Where(c => char.IsLetterOrDigit(c) || c is ' ' or '-').ToArray();
        var s = new string(chars).Trim();
        if (s.Length > 25) s = s[..25];
        return string.IsNullOrWhiteSpace(s) ? "QR ORDER" : s;
    }

    static string? CanonicalToppingsJson(IReadOnlyList<QrToppingPick> toppings)
    {
        if (toppings.Count == 0) return null;
        return JsonSerializer.Serialize(
            toppings.OrderBy(t => t.Id).Select(t => new { id = t.Id, name = t.Name, price = t.Price }));
    }

    static string? CanonicalToppingsJsonRaw(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return json.Trim();
            var picks = new List<QrToppingPick>();
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                if (el.ValueKind != JsonValueKind.Object) continue;
                if (!el.TryGetProperty("id", out var idEl) && !el.TryGetProperty("Id", out idEl))
                    continue;
                var idStr = idEl.ValueKind == JsonValueKind.String ? idEl.GetString() : idEl.GetRawText();
                if (!Guid.TryParse(idStr?.Trim('"'), out var id)) continue;
                var name = "";
                if (el.TryGetProperty("name", out var nEl) || el.TryGetProperty("Name", out nEl))
                    name = nEl.GetString() ?? "";
                decimal price = 0;
                if (el.TryGetProperty("price", out var pEl) || el.TryGetProperty("Price", out pEl))
                    pEl.TryGetDecimal(out price);
                picks.Add(new QrToppingPick(id, name, price));
            }
            return CanonicalToppingsJson(picks);
        }
        catch
        {
            return json.Trim();
        }
    }

    static string? KitchenNoteText(string? toppingsJson, string? lineNote) =>
        PosSaleStockHelper.FormatToppingKitchenNote(toppingsJson, lineNote);

    static bool IsQrConcurrencyFailure(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is Npgsql.PostgresException { SqlState: "40001" or "40P01" or "23505" })
                return true;
            if (e.Message.Contains("IX_PosSaleOrders_StoreId_OrderNo", StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    string? ReadGuestHtml()
    {
        foreach (var path in new[]
        {
            Path.Combine(AppContext.BaseDirectory, "guest", "qr-order.html"),
            Path.Combine(env.ContentRootPath, "guest", "qr-order.html"),
            Path.Combine(env.WebRootPath ?? "wwwroot", "qr-order.html"),
            Path.Combine(env.ContentRootPath, "wwwroot", "qr-order.html"),
        })
        {
            if (System.IO.File.Exists(path))
                return System.IO.File.ReadAllText(path);
        }

        var asm = typeof(PosQrTableOrderController).Assembly;
        using var stream = asm.GetManifestResourceStream("Sbox.QrOrder.html");
        if (stream == null) return null;
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd();
    }

    string? ResolveDefaultLogoPath()
    {
        foreach (var path in new[]
        {
            Path.Combine(AppContext.BaseDirectory, "guest", "sbox-pos-logo.png"),
            Path.Combine(env.ContentRootPath, "guest", "sbox-pos-logo.png"),
            Path.Combine(env.WebRootPath ?? "wwwroot", "assets", "sbox-pos-logo.png"),
            Path.Combine(env.ContentRootPath, "wwwroot", "assets", "sbox-pos-logo.png"),
        })
        {
            if (System.IO.File.Exists(path))
                return path;
        }
        return null;
    }

    string PublicBase()
    {
        var cfg = (config["PublicWebBaseUrl"] ?? "").Trim().TrimEnd('/');
        if (!string.IsNullOrWhiteSpace(cfg)) return cfg;
        var proto = Request.Headers["X-Forwarded-Proto"].FirstOrDefault() ?? Request.Scheme;
        var host = Request.Headers["X-Forwarded-Host"].FirstOrDefault() ?? Request.Host.Value;
        return $"{proto}://{host}".TrimEnd('/');
    }

    string QrUrl(string publicBase, string token)
    {
        var root = string.IsNullOrWhiteSpace(publicBase) ? PublicBase() : publicBase.TrimEnd('/');
        return $"{root}/o/{token}";
    }

    string? PublicMediaUrl(string publicBase, string? path)
    {
        var p = (path ?? "").Trim();
        if (p.Length == 0) return null;
        if (p.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || p.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            if (p.Contains("/api/upload/serve", StringComparison.OrdinalIgnoreCase))
                return p.Replace("/api/upload/serve", "/api/upload/public-serve",
                    StringComparison.OrdinalIgnoreCase);
            return p;
        }
        p = p.TrimStart('/');
        var root = string.IsNullOrWhiteSpace(publicBase) ? PublicBase() : publicBase.TrimEnd('/');
        return $"{root}/api/upload/public-serve?path={Uri.EscapeDataString(p)}";
    }

    static decimal ResolveQrUnitPrice(PosProduct product, PosProductUnit unit)
    {
        var rate = unit.ConversionRate > 0 ? unit.ConversionRate : 1;
        var configured = unit.BasePrice;
        var basePrice = product.BasePrice;
        if (rate > 1 && basePrice > 0
            && (configured <= 0 || Math.Abs(configured - basePrice) < 0.01m))
            return Math.Round(basePrice * rate, 0, MidpointRounding.AwayFromZero);
        if (configured > 0) return configured;
        return Math.Round(basePrice * rate, 0, MidpointRounding.AwayFromZero);
    }

    /// <summary>
    /// Khách gọi món ở chi nhánh nào thì xét «hết hàng» theo kho chi nhánh đó. Trước đây lấy tổng cả cửa hàng: chi nhánh hết
    /// món vẫn cho đặt, tới lúc thu tiền mới bị chặn. Chỉ gọi với bản ghi đọc NoTracking (sửa trong bộ nhớ, không lưu).
    /// </summary>
    async Task LimitToBranchStockAsync(Guid storeId, Guid? branchId, IReadOnlyCollection<PosProduct> products,
        IEnumerable<PosProductVariant> variants)
    {
        if (products.Count == 0) return;
        var hq = BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId));
        if (hq == null) return;
        var qty = await BranchStockService.GetBranchQtyAsync(db, storeId, branchId ?? hq.Value, hq,
            products.Select(p => p.Id).ToList());
        foreach (var p in products)
            p.OnHandQty = Math.Min(p.OnHandQty, qty.GetValueOrDefault((p.Id, (Guid?)null)) + p.ReservedQty);
        foreach (var v in variants)
            v.OnHandQty = Math.Min(v.OnHandQty, qty.GetValueOrDefault((v.ProductId, (Guid?)v.Id)));
    }

    /// <summary>
    /// Tồn còn bán của biến thể: biến thể chỉ khác ĐVT (Thùng / Lốc) không giữ tồn riêng (luôn 0) — tồn nằm ở hàng,
    /// quy theo tỷ lệ của ĐVT. Trước đây QR báo «hết» mọi biến thể ĐVT dù kho còn hàng.
    /// </summary>
    static decimal QrVariantAvailQty(PosProduct product, PosProductVariant variant)
    {
        if (!PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson)) return variant.OnHandQty;
        var rate = PosVariantStockHelper.ParseConversionRate(variant.AttributeJson);
        if (rate <= 0) rate = 1;
        return Math.Floor((product.OnHandQty - product.ReservedQty) / rate * 1000m) / 1000m;
    }

    static decimal QrUnitAvailQty(PosProduct product, PosProductUnit unit)
    {
        var rate = unit.ConversionRate > 0 ? unit.ConversionRate : 1;
        return (product.OnHandQty - product.ReservedQty) / rate;
    }

    static string NewToken() => Guid.NewGuid().ToString("N")[..12];
}
