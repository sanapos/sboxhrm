using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/products")]
[Authorize]
[MaskCostData]
public partial class PosProductsController(
    ZKTecoDbContext dbContext,
    IFileStorageService fileStorageService,
    IWebHostEnvironment webHostEnvironment,
    ILogger<PosProductsController> logger) : AuthenticatedControllerBase
{
    public record PosProductDto(
        Guid Id,
        string ProductCode,
        string? Barcode,
        string Name,
        Guid? CategoryId,
        string? CategoryName,
        string? CategoryPath,
        Guid? BrandId,
        string? BrandName,
        Guid? StorageLocationId,
        string? StorageLocationName,
        Guid? SupplierId,
        string? SupplierName,
        string ProductType,
        string? Description,
        string? ImageUrl,
        decimal CostPrice,
        decimal BasePrice,
        decimal VatRate,
        bool VatExempt,
        decimal OnHandQty,
        decimal ReservedQty,
        decimal MinStockQty,
        decimal MaxStockQty,
        decimal? Weight,
        string WeightUnit,
        string BaseUnitName,
        bool IsDirectSale,
        bool IsFavorite,
        bool IsActive,
        int VariantCount,
        decimal? AvgDailySales,
        DateTime? EstimatedStockoutDate,
        List<PosProductUnitDto>? Units,
        List<PosProductAttributeDto>? Attributes,
        List<string>? SaleQuickNotes,
        DateTime CreatedAt,
        DateTime? UpdatedAt,
        Guid? DefaultPrinterId = null,
        string? DefaultPrinterName = null,
        int? WarrantyMonths = null,
        bool RequiresSerial = false,
        bool TrackExpiry = false,
        int ExpiryWarningDays = 30,
        string ServiceBillingMode = "Flat",
        int? MinBillMinutes = null,
        int? BillRoundMinutes = null,
        int? GraceMinutes = null,
        int? RoundAfterMinutes = null,
        int? DefaultDurationMinutes = null,
        int SessionPackCount = 0,
        decimal OpeningFee = 0,
        int? OpeningMinutes = null,
        int SessionPackValidDays = 0,
        bool IsTopping = false,
        bool AllowToppings = false,
        bool AutoOpenToppingPopup = true,
        bool AllowDecimalQty = false,
        bool AllowAreaQty = false,
        List<PosProductToppingOptionDto>? ToppingOptions = null,
        List<Guid>? ToppingGroupIds = null,
        List<PosProductToppingGroupDto>? ToppingGroups = null,
        decimal? SellableQty = null,
        List<PosProductComboLineDto>? ComboLines = null,
        List<PosProductComboLineDto>? RecipeLines = null,
        bool ShowComboComponentsOnSell = false,
        decimal? LengthCm = null,
        decimal? WidthCm = null,
        decimal? HeightCm = null,
        bool IsDailySoldOut = false,
        string CommissionMode = "None",
        decimal CommissionPercent = 0,
        decimal CommissionFixed = 0,
        bool ComboTrackStock = false,
        bool AllowAreaLength = true,
        bool AllowAreaWidth = true,
        bool AllowAreaHeight = true,
        int TimePackageMinutes = 0,
        Guid? OvertimeProductId = null,
        int TimeAlertBeforeMinutes = 5,
        bool CommissionPerSession = false,
        decimal SellerCommissionPercent = 0,
        bool IsMadeToOrder = false,
        bool PriceByArea = false,
        decimal? MinPricePerSet = null,
        string? ScalePlu = null,
        int? PackShelfLifeDays = null,
        decimal? LoyaltyPercent = null,
        string? AreaQuickSizes = null,
        string? GymAccessHours = null,
        string? TimeSurchargesJson = null,
        // Thứ tự «Sắp xếp menu»: món trong nhóm + nhóm (null = chưa gán nhóm). Chỉ danh sách
        // GET /api/pos/products điền, để app tự xếp «Theo thực đơn» khi lọc trên máy.
        int SortOrder = 0,
        int? CategorySortOrder = null,
        // Topping: bật = quản lý tồn (phụ kiện bán kèm); tắt = bán không trừ tồn chính topping.
        bool ToppingTrackStock = true);

    public record PosProductComboLineDto(
        Guid Id,
        Guid ComponentProductId,
        string ComponentProductCode,
        string ComponentProductName,
        decimal Qty,
        decimal ComponentOnHandQty,
        decimal ComponentBasePrice,
        string ComponentUnitName,
        string? ComponentProductType = null,
        string CommissionMode = "None",
        decimal CommissionPercent = 0,
        decimal CommissionFixed = 0,
        bool TrackStock = true,
        Guid? VariantId = null,
        Guid? UnitId = null);

    public record PosProductToppingGroupDto(
        Guid Id,
        string Name,
        int SortOrder,
        List<PosProductToppingOptionDto> Items);

    public record PosProductToppingOptionDto(
        Guid Id,
        Guid ToppingProductId,
        string ToppingName,
        decimal ExtraPrice,
        int SortOrder);

    public record PosProductToppingInput(
        Guid ToppingProductId,
        decimal? ExtraPrice = null,
        int SortOrder = 0);

    public record PosProductUnitDto(
        Guid Id, string UnitName, decimal ConversionRate,
        decimal BasePrice, bool IsDirectSale, bool IsBaseUnit, string? Barcode = null);

    public record PosProductAttributeDto(Guid AttributeId, string AttributeName, string Value);

    public record PosProductUpsertDto(
        string? ProductCode,
        string? Barcode,
        string Name,
        Guid? CategoryId,
        Guid? BrandId,
        Guid? StorageLocationId,
        Guid? SupplierId,
        PosProductType ProductType,
        string? Description,
        string? ImageBase64,
        string? ImageUrl,
        decimal CostPrice,
        decimal BasePrice,
        decimal VatRate,
        bool VatExempt,
        decimal OnHandQty,
        decimal ReservedQty,
        decimal MinStockQty,
        decimal MaxStockQty,
        decimal? Weight,
        string? WeightUnit,
        string? BaseUnitName,
        bool IsDirectSale,
        bool IsFavorite,
        List<string>? SaleQuickNotes,
        List<PosProductAttributeInput>? Attributes,
        Guid? DefaultPrinterId = null,
        int? WarrantyMonths = null,
        bool RequiresSerial = false,
        bool TrackExpiry = false,
        int ExpiryWarningDays = 30,
        PosServiceBillingMode ServiceBillingMode = PosServiceBillingMode.Flat,
        int? MinBillMinutes = null,
        int? BillRoundMinutes = null,
        int? GraceMinutes = null,
        int? RoundAfterMinutes = null,
        int? DefaultDurationMinutes = null,
        int SessionPackCount = 0,
        decimal OpeningFee = 0,
        int? OpeningMinutes = null,
        int SessionPackValidDays = 0,
        bool IsTopping = false,
        bool AllowToppings = false,
        bool AutoOpenToppingPopup = true,
        bool AllowDecimalQty = false,
        bool AllowAreaQty = false,
        List<PosProductToppingInput>? Toppings = null,
        List<Guid>? ToppingGroupIds = null,
        bool ShowComboComponentsOnSell = false,
        decimal? LengthCm = null,
        decimal? WidthCm = null,
        decimal? HeightCm = null,
        PosCommissionMode CommissionMode = PosCommissionMode.None,
        decimal CommissionPercent = 0,
        decimal CommissionFixed = 0,
        bool ComboTrackStock = false,
        bool AllowAreaLength = true,
        bool AllowAreaWidth = true,
        bool AllowAreaHeight = true,
        int TimePackageMinutes = 0,
        Guid? OvertimeProductId = null,
        int TimeAlertBeforeMinutes = 5,
        bool CommissionPerSession = false,
        decimal SellerCommissionPercent = 0,
        bool IsMadeToOrder = false,
        bool PriceByArea = false,
        decimal? MinPricePerSet = null,
        string? ScalePlu = null,
        int? PackShelfLifeDays = null,
        // Tồn lúc mở form sửa — chỉ ghi tồn khi người dùng thực sự đổi ô tồn kho
        // (tránh ghi đè số tồn cũ lên lượt bán xảy ra trong lúc đang sửa hàng).
        decimal? OriginalOnHandQty = null,
        decimal? LoyaltyPercent = null,
        string? AreaQuickSizes = null,
        string? GymAccessHours = null,
        string? TimeSurchargesJson = null,
        // Client có ô «Máy in bếp» gửi true kèm DefaultPrinterId. Không gửi (bản app cũ, sửa nhanh giá/tồn…)
        // → giữ máy in đang gán; trước mỗi lần Lưu form là món bị gỡ khỏi máy in bếp.
        bool DefaultPrinterSet = false,
        // Topping: «Quản lý tồn kho». Bản app cũ không gửi → null = giữ giá trị đang lưu (tạo mới: bật).
        bool? ToppingTrackStock = null);

    public record PosProductAttributeInput(Guid? AttributeId, string? AttributeName, string Value);

    public record PosProductListSummary(decimal TotalOnHandQty, int TotalCount);

    [HttpGet]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetProducts(
        [FromQuery] string? search,
        [FromQuery] Guid? categoryId,
        [FromQuery] Guid? brandId,
        [FromQuery] Guid? storageLocationId,
        [FromQuery] Guid? supplierId,
        [FromQuery] PosProductType? productType,
        [FromQuery] bool? isDirectSale,
        [FromQuery] PosStockFilter stockFilter = PosStockFilter.All,
        [FromQuery] PosStockoutFilter stockoutFilter = PosStockoutFilter.All,
        [FromQuery] PosProductSortBy sortBy = PosProductSortBy.CreatedAt,
        [FromQuery] bool sortDesc = true,
        [FromQuery] bool includeInactive = false,
        [FromQuery] bool categoryIncludeChildren = true,
        [FromQuery] DateTime? createdFrom = null,
        [FromQuery] DateTime? createdTo = null,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        // «soldOutToday»: báo hết trong ngày kinh doanh hiện tại; «stopped»: ngừng bán (IsActive=false, cần includeInactive).
        [FromQuery] string? sellState = null)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);
        var listBizDate = await ResolveStoreBusinessDateAsync(storeId);

        var query = dbContext.PosProducts
            .AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null);

        if (!includeInactive)
            query = query.Where(p => p.IsActive);
        switch (sellState?.Trim().ToLowerInvariant())
        {
            case "soldouttoday":
            {
                var bizDay = listBizDate.Date;
                var nextDay = bizDay.AddDays(1);
                query = query.Where(p => p.DailySoldOutOn >= bizDay && p.DailySoldOutOn < nextDay);
                break;
            }
            case "stopped":
                query = query.Where(p => !p.IsActive);
                break;
        }

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            query = query.Where(p =>
                VnSearch.Has(p.Name, s) ||
                VnSearch.Has(p.ProductCode, s) ||
                (p.Barcode != null && VnSearch.Has(p.Barcode, s)));
        }

        if (categoryId.HasValue)
        {
            if (categoryIncludeChildren)
            {
                var catIds = await GetCategoryDescendantIdsAsync(storeId, categoryId.Value);
                query = query.Where(p => p.CategoryId != null && catIds.Contains(p.CategoryId.Value));
            }
            else
            {
                query = query.Where(p => p.CategoryId == categoryId);
            }
        }
        if (brandId.HasValue)
            query = query.Where(p => p.BrandId == brandId);
        if (storageLocationId.HasValue)
            query = query.Where(p => p.StorageLocationId == storageLocationId);
        if (supplierId.HasValue)
            query = query.Where(p => p.SupplierId == supplierId);
        if (productType.HasValue)
            query = query.Where(p => p.ProductType == productType);
        if (isDirectSale.HasValue)
            query = query.Where(p => p.IsDirectSale == isDirectSale);

        if (createdFrom.HasValue)
            query = query.Where(p => p.CreatedAt >= createdFrom.Value);
        if (createdTo.HasValue)
        {
            var end = createdTo.Value.Date.AddDays(1);
            query = query.Where(p => p.CreatedAt < end);
        }

        query = stockFilter switch
        {
            PosStockFilter.BelowMin => query.Where(p =>
                (p.ProductType == PosProductType.Goods ||
                 p.ProductType == PosProductType.Material ||
                 p.ProductType == PosProductType.Topping) &&
                p.MinStockQty > 0 && p.OnHandQty > 0 && p.OnHandQty <= p.MinStockQty),
            PosStockFilter.OutOfStock => query.Where(p =>
                (p.ProductType == PosProductType.Goods ||
                 p.ProductType == PosProductType.Material ||
                 p.ProductType == PosProductType.Topping) && p.OnHandQty <= 0),
            PosStockFilter.AboveMax => query.Where(p =>
                (p.ProductType == PosProductType.Goods ||
                 p.ProductType == PosProductType.Material ||
                 p.ProductType == PosProductType.Topping) &&
                p.MaxStockQty > 0 && p.OnHandQty > p.MaxStockQty),
            _ => query,
        };

        var total = await query.CountAsync();
        var totalOnHand = total == 0 ? 0m : await query.SumAsync(p => p.OnHandQty);

        IOrderedQueryable<PosProduct> ordered = sortBy switch
        {
            PosProductSortBy.Code => sortDesc
                ? query.OrderByDescending(p => p.ProductCode)
                : query.OrderBy(p => p.ProductCode),
            PosProductSortBy.Price => sortDesc
                ? query.OrderByDescending(p => p.BasePrice)
                : query.OrderBy(p => p.BasePrice),
            PosProductSortBy.Stock => sortDesc
                ? query.OrderByDescending(p => p.OnHandQty)
                : query.OrderBy(p => p.OnHandQty),
            PosProductSortBy.Name => sortDesc
                ? query.OrderByDescending(p => p.Name)
                : query.OrderBy(p => p.Name),
            // Thứ tự «Sắp xếp menu» của màn bán hàng — không có chiều ngược.
            PosProductSortBy.Menu => query.OrderByMenu(),
            _ => sortDesc
                ? query.OrderByDescending(p => p.CreatedAt)
                : query.OrderBy(p => p.CreatedAt),
        };

        var rows = await ordered
            .ThenByDescending(p => p.IsFavorite)
            .ThenBy(p => p.Name)
            // Khóa cuối để phân trang ổn định (trùng tên / trùng thứ tự không lặp, không sót dòng).
            .ThenBy(p => p.Id)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(p => new
            {
                p.Id,
                p.ProductCode,
                p.Barcode,
                p.Name,
                p.CategoryId,
                CategoryName = p.Category != null ? p.Category.Name : null,
                // App tự xếp lại «Theo thực đơn» khi lọc trên máy (không gọi lại server).
                CategorySortOrder = p.Category != null ? (int?)p.Category.SortOrder : null,
                p.SortOrder,
                p.BrandId,
                BrandName = p.Brand != null ? p.Brand.Name : null,
                p.StorageLocationId,
                StorageLocationName = p.StorageLocation != null ? p.StorageLocation.Name : null,
                p.SupplierId,
                SupplierName = p.Supplier != null ? p.Supplier.Name : null,
                p.ProductType,
                p.Description,
                p.ImageUrl,
                p.CostPrice,
                p.BasePrice,
                p.VatRate,
                p.VatExempt,
                p.OnHandQty,
                p.ReservedQty,
                p.MinStockQty,
                p.MaxStockQty,
                p.Weight,
                p.WeightUnit,
                p.LengthCm,
                p.WidthCm,
                p.HeightCm,
                p.BaseUnitName,
                p.IsDirectSale,
                p.IsFavorite,
                p.IsActive,
                p.SaleQuickNotesJson,
                p.IsTopping,
                p.AllowToppings,
                p.AutoOpenToppingPopup,
                p.ShowComboComponentsOnSell,
                p.ComboTrackStock,
                p.ToppingTrackStock,
                p.AllowDecimalQty,
                // Danh sách hàng cần biết hàng seri để không mời bật «Bán số lẻ» (máy chủ sẽ từ chối).
                p.RequiresSerial,
                p.AllowAreaQty,
                p.AllowAreaLength,
                p.AllowAreaWidth,
                p.AllowAreaHeight,
                p.AreaQuickSizes,
                p.GymAccessHours,
                p.TimeSurchargesJson,
                p.ServiceBillingMode,
                p.MinBillMinutes,
                p.BillRoundMinutes,
                p.GraceMinutes,
                p.RoundAfterMinutes,
                p.DefaultDurationMinutes,
                p.SessionPackCount,
                p.OpeningFee,
                p.OpeningMinutes,
                p.SessionPackValidDays,
                p.TimePackageMinutes,
                p.OvertimeProductId,
                p.TimeAlertBeforeMinutes,
                p.CommissionPerSession,
                p.SellerCommissionPercent,
                p.IsMadeToOrder,
                p.PriceByArea,
                p.MinPricePerSet,
                p.ScalePlu,
                p.PackShelfLifeDays,
                p.LoyaltyPercent,
                p.CreatedAt,
                p.UpdatedAt,
                p.DailySoldOutOn,
            })
            .ToListAsync();

        var ids = rows.Select(r => r.Id).ToList();
        var variantCounts = new Dictionary<Guid, int>();
        var metrics = new Dictionary<Guid, (decimal AvgDaily, DateTime? Stockout)>();
        var comboSellable = new Dictionary<Guid, decimal>();
        if (ids.Count > 0)
        {
            variantCounts = await dbContext.PosProductVariants
                .AsNoTracking()
                .Where(v => ids.Contains(v.ProductId) && v.Deleted == null && v.IsActive)
                .GroupBy(v => v.ProductId)
                .Select(g => new { ProductId = g.Key, VariantCount = g.Count() })
                .ToDictionaryAsync(x => x.ProductId, x => x.VariantCount);

            if (stockoutFilter != PosStockoutFilter.All)
                metrics = await GetStockoutMetricsBatchAsync(storeId, ids);

            var comboIds = rows
                .Where(r => r.ProductType == PosProductType.Combo)
                .Select(r => r.Id)
                .ToList();
            comboSellable = await ComputeComboSellableAsync(storeId, comboIds);
        }

        var items = rows.Select(r =>
        {
            metrics.TryGetValue(r.Id, out var m);
            var avg = m.AvgDaily;
            var stockout = ComputeStockoutDate(r.OnHandQty, avg);
            variantCounts.TryGetValue(r.Id, out var variantCount);
            return new PosProductDto(
                r.Id, r.ProductCode, r.Barcode, r.Name,
                r.CategoryId, r.CategoryName, r.CategoryName,
                r.BrandId, r.BrandName,
                r.StorageLocationId, r.StorageLocationName,
                r.SupplierId, r.SupplierName,
                r.ProductType.ToString(), r.Description, r.ImageUrl,
                r.CostPrice, r.BasePrice, r.VatRate, r.VatExempt, r.OnHandQty, r.ReservedQty,
                r.MinStockQty, r.MaxStockQty, r.Weight, r.WeightUnit, r.BaseUnitName,
                r.IsDirectSale, r.IsFavorite, r.IsActive, variantCount,
                avg > 0 ? avg : null, stockout,
                null, null,
                PosSaleQuickNotesHelper.Parse(r.SaleQuickNotesJson),
                r.CreatedAt, r.UpdatedAt,
                ServiceBillingMode: r.ServiceBillingMode.ToString(),
                MinBillMinutes: r.MinBillMinutes,
                BillRoundMinutes: r.BillRoundMinutes,
                GraceMinutes: r.GraceMinutes,
                RoundAfterMinutes: r.RoundAfterMinutes,
                DefaultDurationMinutes: r.DefaultDurationMinutes,
                SessionPackCount: r.SessionPackCount,
                OpeningFee: r.OpeningFee,
                OpeningMinutes: r.OpeningMinutes,
                SessionPackValidDays: r.SessionPackValidDays,
                IsTopping: r.IsTopping,
                AllowToppings: r.AllowToppings,
                AutoOpenToppingPopup: r.AutoOpenToppingPopup,
                AllowDecimalQty: r.AllowDecimalQty,
                RequiresSerial: r.RequiresSerial,
                AllowAreaQty: r.AllowAreaQty,
                AllowAreaLength: r.AllowAreaLength,
                AllowAreaWidth: r.AllowAreaWidth,
                AllowAreaHeight: r.AllowAreaHeight,
                SellableQty: r.ProductType == PosProductType.Combo
                    ? comboSellable.GetValueOrDefault(r.Id)
                    : null,
                ShowComboComponentsOnSell: r.ShowComboComponentsOnSell,
                ComboTrackStock: r.ComboTrackStock,
                LengthCm: r.LengthCm,
                WidthCm: r.WidthCm,
                HeightCm: r.HeightCm,
                IsDailySoldOut: PosDailySoldOutHelper.IsLockedToday(r.DailySoldOutOn, listBizDate),
                TimePackageMinutes: r.TimePackageMinutes,
                OvertimeProductId: r.OvertimeProductId,
                TimeAlertBeforeMinutes: r.TimeAlertBeforeMinutes,
                CommissionPerSession: r.CommissionPerSession,
                SellerCommissionPercent: r.SellerCommissionPercent,
                IsMadeToOrder: r.IsMadeToOrder,
                PriceByArea: r.PriceByArea,
                MinPricePerSet: r.MinPricePerSet,
                ScalePlu: r.ScalePlu,
                PackShelfLifeDays: r.PackShelfLifeDays,
                LoyaltyPercent: r.LoyaltyPercent,
                AreaQuickSizes: r.AreaQuickSizes,
                GymAccessHours: r.GymAccessHours,
                TimeSurchargesJson: r.TimeSurchargesJson,
                SortOrder: r.SortOrder,
                CategorySortOrder: r.CategorySortOrder,
                ToppingTrackStock: r.ToppingTrackStock);
        }).ToList();

        if (stockoutFilter != PosStockoutFilter.All)
        {
            var maxDays = stockoutFilter == PosStockoutFilter.Within7Days ? 7 : 30;
            var cutoff = DateTime.UtcNow.AddDays(maxDays);
            items = items.Where(i =>
                i.EstimatedStockoutDate.HasValue && i.EstimatedStockoutDate.Value <= cutoff).ToList();
            total = items.Count;
        }

        return Ok(AppResponse<object>.Success(new
        {
            total,
            page,
            pageSize,
            summary = new PosProductListSummary(totalOnHand, total),
            items,
        }));
    }

    [HttpGet("by-barcode/{code}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PosProductDto>>> GetByBarcode(string code)
    {
        var storeId = RequiredStoreId;
        if (string.IsNullOrWhiteSpace(code))
            return BadRequest(AppResponse<PosProductDto>.Fail("Mã vạch không hợp lệ"));

        var trimmed = code.Trim();
        var gtin = PosGtin.Variants(trimmed);
        var product = await dbContext.PosProducts.AsNoTracking()
            .FirstOrDefaultAsync(p => p.StoreId == storeId && p.Deleted == null && p.IsActive &&
                ((p.Barcode != null && gtin.Contains(p.Barcode.ToLower())) || p.ProductCode == trimmed));
        // Mã vạch đơn vị (thùng / lốc) → hàng hóa của đơn vị đó.
        if (product == null)
        {
            var unitProductId = await dbContext.PosProductUnits.AsNoTracking()
                .Where(u => u.StoreId == storeId && u.Deleted == null && u.Barcode != null && gtin.Contains(u.Barcode.ToLower()))
                .Select(u => (Guid?)u.ProductId)
                .FirstOrDefaultAsync();
            if (unitProductId != null)
                product = await dbContext.PosProducts.AsNoTracking()
                    .FirstOrDefaultAsync(p => p.Id == unitProductId && p.Deleted == null && p.IsActive);
        }
        if (product == null)
            return NotFound(AppResponse<PosProductDto>.Fail("Không tìm thấy hàng theo mã vạch"));

        var dto = await MapProductAsync(product.Id, storeId);
        return Ok(AppResponse<PosProductDto>.Success(dto!));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PosProductDto>>> GetProduct(Guid id)
    {
        var storeId = RequiredStoreId;
        var dto = await MapProductAsync(id, storeId);
        // Hàng đã xóa nhưng món còn trên phòng / bàn chưa thanh toán (dữ liệu trước khi chặn xóa, 11/12/2026): app bản
        // cũ không dựng được món → giỏ thiếu món, không bỏ được, không thanh toán được. Trả hàng dạng «ngừng bán» để
        // máy bán hiện lại món — thu ngân bỏ món hoặc thu tiền. Món mới của hàng này vẫn bị chặn khi lưu đơn.
        if (dto == null && await dbContext.PosSaleOrderLines.AsNoTracking().IgnoreQueryFilters()
                .AnyAsync(l => l.StoreId == storeId && l.ProductId == id && l.Deleted == null
                    && l.SaleOrder!.Deleted == null && l.SaleOrder.Status == PosSaleOrderStatus.Draft))
        {
            dto = await MapProductAsync(id, storeId, includeDeleted: true);
            if (dto != null) dto = dto with { IsActive = false };
        }
        if (dto == null)
            return NotFound(AppResponse<PosProductDto>.Fail("Không tìm thấy hàng hóa"));
        return Ok(AppResponse<PosProductDto>.Success(dto));
    }

    /// <summary>Phục vụ ảnh sản phẩm POS (auth + store scope). Không khóa PosProducts —
    /// thu ngân chỉ có PosSell vẫn cần xem ảnh trên màn bán.</summary>
    [HttpGet("{id:guid}/image")]
    [ResponseCache(NoStore = true, Location = ResponseCacheLocation.None)]
    public async Task<IActionResult> GetProductImage(Guid id)
    {
        var storeId = RequiredStoreId;
        var imageUrl = await dbContext.PosProducts
            .AsNoTracking()
            .Where(p => p.Id == id && p.StoreId == storeId && p.Deleted == null)
            .Select(p => p.ImageUrl)
            .FirstOrDefaultAsync();
        if (string.IsNullOrWhiteSpace(imageUrl))
            return NotFound();

        var fullPath = ResolveProductImagePath(imageUrl);
        if (fullPath == null || !await IsServableProductImageAsync(storeId, fullPath))
            return NotFound();

        var ext = Path.GetExtension(fullPath).ToLowerInvariant();
        var contentType = ext switch
        {
            ".jpg" or ".jpeg" or ".jfif" => "image/jpeg",
            ".png" => "image/png",
            ".webp" => "image/webp",
            ".gif" => "image/gif",
            _ => "image/jpeg",
        };
        return PhysicalFile(fullPath, contentType, enableRangeProcessing: true);
    }

    /// <summary>Upload ảnh sản phẩm (multipart) và gắn vào ImageUrl.</summary>
    [HttpPost("{id:guid}/image")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    [RequestSizeLimit(10_000_000)]
    [Consumes("multipart/form-data")]
    public async Task<ActionResult<AppResponse<object>>> UploadProductImage(
        Guid id, [FromForm] IFormFile? file)
    {
        if (file == null || file.Length == 0)
            return BadRequest(AppResponse<object>.Fail("Chưa chọn ảnh"));

        var storeId = RequiredStoreId;
        var previousUrl = await dbContext.PosProducts
            .AsNoTracking()
            .Where(p => p.Id == id && p.StoreId == storeId && p.Deleted == null)
            .Select(p => p.ImageUrl)
            .FirstOrDefaultAsync();
        if (previousUrl == null && !await dbContext.PosProducts
                .AsNoTracking()
                .AnyAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null))
            return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa"));

        var ext = ResolveImageExtension(file);
        if (ext == null)
            return BadRequest(AppResponse<object>.Fail("Chỉ hỗ trợ ảnh JPG, PNG, WEBP, GIF"));

        try
        {
            var folder = await GetStoreFolderAsync("uploads/pos-products");
            await using var raw = file.OpenReadStream();
            var (optimized, uploadName, _) = await ImageOptimizeHelper.OptimizeAsync(
                raw,
                string.IsNullOrWhiteSpace(Path.GetExtension(file.FileName))
                    ? $"product{ext}"
                    : file.FileName,
                ImageOptimizeHelper.ProductMaxEdge,
                ImageOptimizeHelper.ProductJpegQuality,
                keepFittingJpeg: true);
            await using (optimized)
            {
                var path = await fileStorageService.UploadAsync(optimized, uploadName, folder);
                var imagePath = path.TrimStart('/');
                var updatedBy = CurrentUserEmail ?? "API";
                var now = DateTime.UtcNow;

                // ExecuteUpdate tránh lỗi change-tracker không persist ImageUrl.
                var rows = await dbContext.PosProducts
                    .Where(p => p.Id == id && p.StoreId == storeId && p.Deleted == null)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(p => p.ImageUrl, imagePath)
                        .SetProperty(p => p.UpdatedAt, now)
                        .SetProperty(p => p.UpdatedBy, updatedBy));

                if (rows == 0)
                {
                    logger.LogWarning(
                        "POS product image DB update returned 0 rows for {ProductId}", id);
                    return NotFound(AppResponse<object>.Fail("Không cập nhật được ảnh sản phẩm"));
                }

                logger.LogInformation(
                    "POS product image saved (optimized): {ProductId} -> {ImageUrl} ({Bytes} bytes)",
                    id, imagePath, optimized.Length);

                // Xóa ảnh cũ CHỈ khi: nằm trong thư mục ảnh hàng của chính cửa hàng, không có «..», và không hàng
                // nào khác còn dùng (hàng sao chép dùng chung tệp ảnh với hàng gốc).
                var oldPath = string.IsNullOrWhiteSpace(previousUrl) ? null : NormalizeStoredImageUrl(previousUrl);
                if (oldPath != null
                    && !string.Equals(oldPath, imagePath, StringComparison.OrdinalIgnoreCase)
                    && oldPath.StartsWith(folder.TrimStart('/').TrimEnd('/') + "/", StringComparison.OrdinalIgnoreCase)
                    && !await dbContext.PosProducts.IgnoreQueryFilters().AnyAsync(p =>
                        p.Id != id && p.ImageUrl != null && (p.ImageUrl == previousUrl || p.ImageUrl == oldPath)))
                {
                    try { await fileStorageService.DeleteAsync(oldPath); }
                    catch (Exception delEx)
                    {
                        logger.LogWarning(delEx, "Could not delete previous product image {Path}", previousUrl);
                    }
                }

                return Ok(AppResponse<object>.Success(new { imageUrl = imagePath }));
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Failed to upload POS product image for {ProductId}", id);
            return StatusCode(500, AppResponse<object>.Fail("Không thể lưu ảnh sản phẩm"));
        }
    }

    private static string? ResolveImageExtension(IFormFile file)
    {
        var ext = Path.GetExtension(file.FileName).ToLowerInvariant();
        if (string.IsNullOrEmpty(ext) && !string.IsNullOrWhiteSpace(file.ContentType))
        {
            ext = file.ContentType.ToLowerInvariant() switch
            {
                "image/jpeg" or "image/jpg" => ".jpg",
                "image/png" => ".png",
                "image/webp" => ".webp",
                "image/gif" => ".gif",
                _ => ""
            };
        }

        return ext switch
        {
            ".jpg" or ".jpeg" or ".jfif" or ".png" or ".webp" or ".gif" => ext,
            _ => null
        };
    }

    [HttpPost]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    [RequestSizeLimit(10_000_000)]
    public async Task<ActionResult<AppResponse<PosProductDto>>> CreateProduct([FromBody] PosProductUpsertDto dto)
    {
        var storeId = RequiredStoreId;
        var name = dto.Name?.Trim() ?? "";
        if (string.IsNullOrEmpty(name))
            return BadRequest(AppResponse<PosProductDto>.Fail("Tên hàng không được để trống"));

        var validation = await ValidateRefsAsync(storeId, dto);
        if (validation != null) return validation;
        var pluConflict = await ScalePluConflictAsync(storeId, dto.ScalePlu, null);
        if (pluConflict != null) return BadRequest(AppResponse<PosProductDto>.Fail(pluConflict));

        var code = dto.ProductCode?.Trim();
        if (string.IsNullOrEmpty(code))
            code = await GenerateProductCodeAsync(storeId, dto.ProductType);
        // Unique index includes soft-deleted rows — block reuse of deleted codes too.
        else if (await dbContext.PosProducts.IgnoreQueryFilters().AnyAsync(p =>
                     p.StoreId == storeId && p.ProductCode == code))
            return BadRequest(AppResponse<PosProductDto>.Fail("Mã hàng đã tồn tại"));

        var entity = new PosProduct
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ProductCode = code,
            Barcode = string.IsNullOrWhiteSpace(dto.Barcode) ? null : dto.Barcode.Trim(),
            Name = name,
            CategoryId = dto.CategoryId,
            BrandId = dto.BrandId,
            StorageLocationId = dto.StorageLocationId,
            SupplierId = dto.SupplierId,
            ProductType = dto.ProductType,
            Description = dto.Description?.Trim(),
            CostPrice = dto.CostPrice,
            BasePrice = dto.BasePrice,
            VatRate = dto.VatExempt ? 0 : Math.Max(0, dto.VatRate),
            VatExempt = dto.VatExempt,
            OnHandQty = dto.OnHandQty,
            ReservedQty = 0, // giữ chỗ do server quản lý
            MinStockQty = dto.MinStockQty,
            MaxStockQty = dto.MaxStockQty,
            Weight = dto.Weight,
            WeightUnit = string.IsNullOrWhiteSpace(dto.WeightUnit) ? "g" : dto.WeightUnit.Trim(),
            LengthCm = dto.LengthCm is > 0 ? dto.LengthCm : null,
            WidthCm = dto.WidthCm is > 0 ? dto.WidthCm : null,
            HeightCm = dto.HeightCm is > 0 ? dto.HeightCm : null,
            BaseUnitName = string.IsNullOrWhiteSpace(dto.BaseUnitName) ? "Cái" : dto.BaseUnitName.Trim(),
            IsDirectSale = dto.IsDirectSale,
            IsFavorite = dto.IsFavorite,
            SortOrder = await NextProductSortOrderAsync(storeId, dto.CategoryId),
            SaleQuickNotesJson = PosSaleQuickNotesHelper.Serialize(dto.SaleQuickNotes),
            DefaultPrinterId = await ResolvePrinterIdAsync(storeId, dto.DefaultPrinterId),
            WarrantyMonths = dto.WarrantyMonths > 0 ? dto.WarrantyMonths : null,
            RequiresSerial = false,
            AllowDecimalQty = false,
            AllowAreaQty = false,
            TrackExpiry = dto.TrackExpiry,
            ExpiryWarningDays = dto.ExpiryWarningDays > 0 ? dto.ExpiryWarningDays : 30,
            ServiceBillingMode = dto.ProductType == PosProductType.Service
                ? dto.ServiceBillingMode
                : PosServiceBillingMode.Flat,
            MinBillMinutes = dto.MinBillMinutes,
            BillRoundMinutes = dto.BillRoundMinutes,
            GraceMinutes = dto.GraceMinutes,
            RoundAfterMinutes = dto.RoundAfterMinutes,
            DefaultDurationMinutes = dto.DefaultDurationMinutes,
            SessionPackCount = Math.Max(0, dto.SessionPackCount),
            OpeningFee = Math.Max(0, dto.OpeningFee),
            OpeningMinutes = dto.OpeningMinutes,
            TimeSurchargesJson = PosServiceBillingMath.NormalizeTimeSurcharges(dto.TimeSurchargesJson),
            SessionPackValidDays = Math.Max(0, dto.SessionPackValidDays),
            TimePackageMinutes = Math.Clamp(dto.TimePackageMinutes, 0, 7 * 24 * 60),
            OvertimeProductId = dto.OvertimeProductId,
            TimeAlertBeforeMinutes = Math.Clamp(dto.TimeAlertBeforeMinutes, 0, 120),
            CommissionPerSession = dto.CommissionPerSession,
            SellerCommissionPercent = Math.Clamp(dto.SellerCommissionPercent, 0, 100),
            IsTopping = dto.IsTopping,
            AllowToppings = dto.AllowToppings && !dto.IsTopping,
            AutoOpenToppingPopup = dto.AutoOpenToppingPopup,
            ShowComboComponentsOnSell = dto.ProductType == PosProductType.Combo && dto.ShowComboComponentsOnSell,
            ComboTrackStock = dto.ProductType == PosProductType.Combo && dto.ComboTrackStock,
            // Cờ chỉ có nghĩa với Topping; loại khác luôn bật để đổi loại sau này không «mất» quản lý tồn.
            ToppingTrackStock = dto.ProductType != PosProductType.Topping
                || (dto.ToppingTrackStock ?? await DefaultToppingTrackStockAsync(storeId)),
            CommissionMode = dto.CommissionMode,
            CommissionPercent = Math.Max(0, dto.CommissionPercent),
            CommissionFixed = Math.Max(0, dto.CommissionFixed),
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };

        ApplyQtyMode(entity, dto);
        entity.ImageUrl = await ResolveImageUrlAsync(storeId, dto);

        NormalizeByProductType(entity);

        dbContext.PosProducts.Add(entity);
        // Tồn đầu kỳ vào thẻ kho (mã TDK, giá trị theo giá vốn) — không có thì thẻ kho cộng dồn lệch với tồn hiện tại.
        PosStockRecording.RecordOpening(
            dbContext, storeId, entity.Id, null, entity.OnHandQty, entity.CostPrice, CurrentUserEmail);
        await dbContext.SaveChangesAsync();

        await EnsureBaseUnitAsync(entity);
        await SyncAttributesAsync(storeId, entity.Id, dto.Attributes);
        await SyncToppingsAsync(storeId, entity.Id, dto.AllowToppings && !dto.IsTopping, dto.Toppings);
        await SyncToppingGroupsAsync(storeId, entity.Id, dto.ToppingGroupIds);
        var result = await MapProductAsync(entity.Id, storeId);
        return Ok(AppResponse<PosProductDto>.Success(result!));
    }

    [HttpPut("{id:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    [RequestSizeLimit(10_000_000)]
    [CaptureJsonBodyKeys]
    public async Task<ActionResult<AppResponse<PosProductDto>>> UpdateProduct(
        Guid id, [FromBody] PosProductUpsertDto dto)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosProducts
            .AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<PosProductDto>.Fail("Không tìm thấy hàng hóa"));

        // Chỉ đổi trường client gửi; trường thiếu giữ giá trị đang lưu (xem PosProductUpsertMerge).
        if (HttpContext?.Items[CaptureJsonBodyKeysAttribute.ItemKey] is ISet<string> sentKeys)
            dto = PosProductUpsertMerge.Merge(dto, await PosProductUpsertMerge.FromEntityAsync(dbContext, entity), sentKeys);

        var name = dto.Name?.Trim() ?? "";
        if (string.IsNullOrEmpty(name))
            return BadRequest(AppResponse<PosProductDto>.Fail("Tên hàng không được để trống"));

        var validation = await ValidateRefsAsync(storeId, dto);
        if (validation != null) return validation;
        var pluConflict = await ScalePluConflictAsync(storeId, dto.ScalePlu, id);
        if (pluConflict != null) return BadRequest(AppResponse<PosProductDto>.Fail(pluConflict));

        if (!string.IsNullOrWhiteSpace(dto.ProductCode))
        {
            var code = dto.ProductCode.Trim();
            if (code != entity.ProductCode &&
                await dbContext.PosProducts.IgnoreQueryFilters().AnyAsync(p =>
                    p.StoreId == storeId && p.ProductCode == code && p.Id != id))
                return BadRequest(AppResponse<PosProductDto>.Fail("Mã hàng đã tồn tại"));
            entity.ProductCode = code;
        }

        entity.Barcode = string.IsNullOrWhiteSpace(dto.Barcode) ? null : dto.Barcode.Trim();
        entity.Name = name;
        entity.CategoryId = dto.CategoryId;
        entity.BrandId = dto.BrandId;
        entity.StorageLocationId = dto.StorageLocationId;
        entity.SupplierId = dto.SupplierId;
        if (entity.ProductType != dto.ProductType
            && await TypeChangeBlockReasonAsync(storeId, id, entity.Name, dto.ProductType) is { } typeErr)
            return BadRequest(AppResponse<PosProductDto>.Fail(typeErr));
        entity.ProductType = dto.ProductType;
        entity.Description = dto.Description?.Trim();
        var oldCost = entity.CostPrice;
        // Không có quyền xem giá vốn → form không có giá vốn thật, giữ nguyên giá vốn cũ.
        if (await CanViewCostAsync()) entity.CostPrice = dto.CostPrice;
        var oldBillingMode = entity.ServiceBillingMode;
        var oldBlockMinutes = entity.BillRoundMinutes;
        entity.BasePrice = dto.BasePrice;
        entity.VatRate = dto.VatExempt ? 0 : Math.Max(0, dto.VatRate);
        entity.VatExempt = dto.VatExempt;

        var hasVariants = await dbContext.PosProductVariants.AnyAsync(v =>
            v.ProductId == id && v.StoreId == storeId && v.Deleted == null && v.IsActive);
        var usesSharedBase = !hasVariants ||
            await PosVariantStockHelper.UsesSharedBaseStockAsync(dbContext, id);

        var oldOnHand = entity.OnHandQty;
        // Ô tồn không đổi so với lúc mở form → giữ tồn hiện tại trên server
        // (bán / nhập / kiểm kê trong lúc sửa hàng không bị ghi đè).
        var stockUntouched = dto.OriginalOnHandQty.HasValue &&
                             Math.Abs(dto.OnHandQty - dto.OriginalOnHandQty.Value) < 0.0001m;
        if (usesSharedBase && !stockUntouched)
        {
            if (entity.OnHandQty != dto.OnHandQty)
            {
                entity.OnHandQty = dto.OnHandQty;
                PosStockRecording.RecordAdjustIfChanged(
                    dbContext, storeId, entity.Id, null, oldOnHand, dto.OnHandQty, CurrentUserEmail);
            }
        }

        if (oldCost != entity.CostPrice)
        {
            PosStockRecording.RecordCostChangeIfChanged(
                dbContext, storeId, entity.Id, null, entity.OnHandQty,
                oldCost, entity.CostPrice, CurrentUserEmail);
        }

        // ReservedQty do server quản lý (giữ chỗ bàn/đơn nháp) — không nhận từ form.
        entity.MinStockQty = dto.MinStockQty;
        entity.MaxStockQty = dto.MaxStockQty;
        entity.Weight = dto.Weight;
        entity.WeightUnit = string.IsNullOrWhiteSpace(dto.WeightUnit) ? "g" : dto.WeightUnit.Trim();
        entity.LengthCm = dto.LengthCm is > 0 ? dto.LengthCm : null;
        entity.WidthCm = dto.WidthCm is > 0 ? dto.WidthCm : null;
        entity.HeightCm = dto.HeightCm is > 0 ? dto.HeightCm : null;
        // Giữ ĐVT hiện có nếu client không gửi — tránh partial PUT về «Cái».
        if (!string.IsNullOrWhiteSpace(dto.BaseUnitName))
            entity.BaseUnitName = dto.BaseUnitName.Trim();
        entity.IsDirectSale = dto.IsDirectSale;
        entity.IsFavorite = dto.IsFavorite;
        entity.SaleQuickNotesJson = PosSaleQuickNotesHelper.Serialize(dto.SaleQuickNotes);
        if (dto.DefaultPrinterSet)
            entity.DefaultPrinterId = await ResolvePrinterIdAsync(storeId, dto.DefaultPrinterId);
        entity.WarrantyMonths = dto.WarrantyMonths > 0 ? dto.WarrantyMonths : null;
        ApplyQtyMode(entity, dto);
        entity.TrackExpiry = dto.TrackExpiry;
        entity.ExpiryWarningDays = dto.ExpiryWarningDays > 0 ? dto.ExpiryWarningDays : 30;
        entity.ServiceBillingMode = dto.ProductType == PosProductType.Service
            ? dto.ServiceBillingMode
            : PosServiceBillingMode.Flat;
        entity.MinBillMinutes = dto.MinBillMinutes;
        entity.BillRoundMinutes = dto.BillRoundMinutes;
        entity.GraceMinutes = dto.GraceMinutes;
        entity.RoundAfterMinutes = dto.RoundAfterMinutes;
        entity.DefaultDurationMinutes = dto.DefaultDurationMinutes;
        entity.SessionPackCount = Math.Max(0, dto.SessionPackCount);
        entity.OpeningFee = Math.Max(0, dto.OpeningFee);
        entity.OpeningMinutes = dto.OpeningMinutes;
        entity.TimeSurchargesJson = PosServiceBillingMath.NormalizeTimeSurcharges(dto.TimeSurchargesJson);
        entity.SessionPackValidDays = Math.Max(0, dto.SessionPackValidDays);
        entity.TimePackageMinutes = Math.Clamp(dto.TimePackageMinutes, 0, 7 * 24 * 60);
        entity.OvertimeProductId = dto.OvertimeProductId == entity.Id ? null : dto.OvertimeProductId;
        entity.TimeAlertBeforeMinutes = Math.Clamp(dto.TimeAlertBeforeMinutes, 0, 120);
        entity.CommissionPerSession = dto.CommissionPerSession;
        entity.SellerCommissionPercent = Math.Clamp(dto.SellerCommissionPercent, 0, 100);
        entity.IsTopping = dto.IsTopping;
        entity.AllowToppings = dto.AllowToppings && !dto.IsTopping;
        entity.AutoOpenToppingPopup = dto.AutoOpenToppingPopup;
        entity.ShowComboComponentsOnSell =
            dto.ProductType == PosProductType.Combo && dto.ShowComboComponentsOnSell;
        entity.ComboTrackStock = dto.ProductType == PosProductType.Combo && dto.ComboTrackStock;
        if (dto.ToppingTrackStock.HasValue) entity.ToppingTrackStock = dto.ToppingTrackStock.Value;
        entity.CommissionMode = dto.CommissionMode;
        entity.CommissionPercent = Math.Max(0, dto.CommissionPercent);
        entity.CommissionFixed = Math.Max(0, dto.CommissionFixed);
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;

        var qtyBeforeNormalize = entity.OnHandQty;
        NormalizeByProductType(entity);
        // Đổi sang dịch vụ / combo không theo dõi tồn → tồn về 0: ghi thẻ kho xuất hết (tách theo chi nhánh, cả biến thể).
        await PosStockRecording.RecordStopTrackingAsync(
            dbContext, storeId, entity, qtyBeforeNormalize, CurrentUserEmail);

        if (!string.IsNullOrWhiteSpace(dto.ImageUrl))
            entity.ImageUrl = NormalizeStoredImageUrl(dto.ImageUrl) ?? entity.ImageUrl;
        else if (!string.IsNullOrWhiteSpace(dto.ImageBase64))
            entity.ImageUrl = await TrySaveImageAsync(storeId, dto.ImageBase64);

        await dbContext.SaveChangesAsync();
        // Đổi sang không tính giờ → bỏ «SP tính giờ mặc định» trỏ tới hàng này.
        await PosDefaultHourlyProductCleanup.ClearIfInvalidAsync(dbContext, storeId, entity.Id);
        await RepriceOpenTimedLinesAsync(storeId, entity, oldBillingMode, oldBlockMinutes);
        await SyncBaseUnitAsync(entity);
        await SyncAttributesAsync(storeId, entity.Id, dto.Attributes);
        await SyncToppingsAsync(storeId, entity.Id, entity.AllowToppings, dto.Toppings);
        await SyncToppingGroupsAsync(storeId, entity.Id, dto.ToppingGroupIds);

        var result = await MapProductAsync(entity.Id, storeId);
        return Ok(AppResponse<PosProductDto>.Success(result!));
    }

    [HttpDelete("{id:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<object>>> DeleteProduct(Guid id)
    {
        var storeId = RequiredStoreId;
        // Hàng còn nằm trên đơn chưa thanh toán (phòng / bàn đang mở, đơn tạm) → không cho xóa. Trước đây xóa được:
        // dòng đơn trỏ tới hàng đã xóa → máy bán không dựng được món (giỏ trống «Thiếu món trên giỏ»), lưu / thanh toán
        // báo «Hàng hóa không hợp lệ» và tiền món đó mắc kẹt trên phòng (karaoke, 11/12/2026).
        var inUse = await PosOpenOrderUsage.BlockMessageAsync(dbContext, storeId,
            o => o.Lines.Any(l => l.Deleted == null && l.ProductId == id),
            "Hàng", "hoặc chọn «Ngừng kinh doanh» để ẩn khỏi màn bán");
        if (inUse != null) return Conflict(AppResponse<object>.Fail(inUse));

        var now = DateTime.UtcNow;
        var affected = await dbContext.PosProducts
            .Where(p => p.Id == id && p.StoreId == storeId && p.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.IsActive, false)
                .SetProperty(p => p.Deleted, now)
                .SetProperty(p => p.DeletedBy, CurrentUserEmail)
                .SetProperty(p => p.UpdatedAt, now));

        if (affected == 0)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa hoặc đã bị xóa"));
        await PosDefaultHourlyProductCleanup.ClearIfInvalidAsync(dbContext, storeId, id);
        // Xóa thẳng DB → ghi bù Lịch sử thao tác (trước đây xóa hàng hóa không để lại dấu vết).
        var deletedProduct = await dbContext.PosProducts.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.Id == id).Select(p => new { p.Name, Code = p.ProductCode }).FirstOrDefaultAsync();
        ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Deleted(HttpContext, "PosProduct", id,
            deletedProduct == null ? null : $"{deletedProduct.Name}{(string.IsNullOrWhiteSpace(deletedProduct.Code) ? "" : $" ({deletedProduct.Code})")}");

        await dbContext.PosProductUnits
            .Where(u => u.ProductId == id && u.StoreId == storeId && u.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(u => u.IsActive, false)
                .SetProperty(u => u.Deleted, now)
                .SetProperty(u => u.DeletedBy, CurrentUserEmail)
                .SetProperty(u => u.UpdatedAt, now));

        await dbContext.PosProductVariants
            .Where(v => v.ProductId == id && v.StoreId == storeId && v.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(v => v.IsActive, false)
                .SetProperty(v => v.Deleted, now)
                .SetProperty(v => v.DeletedBy, CurrentUserEmail)
                .SetProperty(v => v.UpdatedAt, now));

        return Ok(AppResponse<object>.Success(new { Id = id }));
    }

    [HttpPost("{id:guid}/copy")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<PosProductDto>>> CopyProduct(Guid id)
    {
        var storeId = RequiredStoreId;
        var source = await dbContext.PosProducts
            .AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (source == null)
            return NotFound(AppResponse<PosProductDto>.Fail("Không tìm thấy hàng hóa"));

        var copy = new PosProduct
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ProductCode = await GenerateProductCodeAsync(storeId, source.ProductType),
            Barcode = null,
            Name = source.Name + " (bản sao)",
            CategoryId = source.CategoryId,
            BrandId = source.BrandId,
            StorageLocationId = source.StorageLocationId,
            ProductType = source.ProductType,
            Description = source.Description,
            ImageUrl = source.ImageUrl,
            CostPrice = source.CostPrice,
            BasePrice = source.BasePrice,
            VatRate = source.VatRate,
            VatExempt = source.VatExempt,
            OnHandQty = 0,
            ReservedQty = 0,
            MinStockQty = source.MinStockQty,
            MaxStockQty = source.MaxStockQty,
            Weight = source.Weight,
            WeightUnit = source.WeightUnit,
            LengthCm = source.LengthCm,
            WidthCm = source.WidthCm,
            HeightCm = source.HeightCm,
            BaseUnitName = source.BaseUnitName,
            IsDirectSale = source.IsDirectSale,
            IsFavorite = false,
            SortOrder = await NextProductSortOrderAsync(storeId, source.CategoryId),
            SaleQuickNotesJson = source.SaleQuickNotesJson,
            WarrantyMonths = source.WarrantyMonths,
            RequiresSerial = source.RequiresSerial,
            AllowDecimalQty = source.AllowDecimalQty,
            AllowAreaQty = source.AllowAreaQty,
            AllowAreaLength = source.AllowAreaLength,
            AllowAreaWidth = source.AllowAreaWidth,
            AllowAreaHeight = source.AllowAreaHeight,
            AreaQuickSizes = source.AreaQuickSizes,
            GymAccessHours = source.GymAccessHours,
            TrackExpiry = source.TrackExpiry,
            ExpiryWarningDays = source.ExpiryWarningDays,
            IsTopping = source.IsTopping,
            AllowToppings = source.AllowToppings,
            AutoOpenToppingPopup = source.AutoOpenToppingPopup,
            ShowComboComponentsOnSell = source.ShowComboComponentsOnSell,
            ComboTrackStock = source.ComboTrackStock,
            ToppingTrackStock = source.ToppingTrackStock,
            IsMadeToOrder = source.IsMadeToOrder,
            PriceByArea = source.PriceByArea,
            MinPricePerSet = source.MinPricePerSet,
            PackShelfLifeDays = source.PackShelfLifeDays,
            LoyaltyPercent = source.LoyaltyPercent,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };
        dbContext.PosProducts.Add(copy);
        await dbContext.SaveChangesAsync();
        await EnsureBaseUnitAsync(copy);

        if (source.ProductType == Domain.Enums.PosProductType.Combo)
        {
            var sourceLines = await dbContext.PosProductComboLines.AsNoTracking()
                .Where(x => x.ComboProductId == id && x.StoreId == storeId && x.Deleted == null)
                .ToListAsync();
            foreach (var line in sourceLines)
            {
                dbContext.PosProductComboLines.Add(new PosProductComboLine
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ComboProductId = copy.Id,
                    ComponentProductId = line.ComponentProductId,
                    Qty = line.Qty,
                    TrackStock = line.TrackStock,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                });
            }
            await dbContext.SaveChangesAsync();
        }

        var result = await MapProductAsync(copy.Id, storeId);
        return Ok(AppResponse<PosProductDto>.Success(result!));
    }

    public class ProductSortItemDto
    {
        public Guid Id { get; set; }
        public int SortOrder { get; set; }
    }

    public class ProductSortBatchDto
    {
        public List<ProductSortItemDto> Items { get; set; } = [];
    }

    /// <summary>Sắp xếp thứ tự sản phẩm trên menu bán.</summary>
    /// <summary>
    /// Đổi cách tính tiền giờ (giá / block ↔ giá / giờ, đổi độ dài block) khi đang có phòng hát / bàn bi-a mở:
    /// dòng tiền giờ đang chạy còn giữ đơn giá cũ (5.000đ / block) nhưng bị nhân theo cách mới (× số giờ) →
    /// phòng 78 giờ tụt từ 4,6 triệu còn 418 nghìn. Cập nhật đơn giá + ĐVT các dòng đang chạy theo giá mới.
    /// </summary>
    async Task RepriceOpenTimedLinesAsync(
        Guid storeId, PosProduct entity, PosServiceBillingMode oldMode, int? oldBlockMinutes)
    {
        var mode = entity.ServiceBillingMode;
        if (!PosServiceBillingMath.IsTimed(mode)) return;
        var unitChanged = mode != oldMode
            || (mode == PosServiceBillingMode.PerBlock && (entity.BillRoundMinutes ?? 5) != (oldBlockMinutes ?? 5));
        if (!unitChanged) return;
        var unitName = PosServiceBillingMath.TimedUnitName(mode, entity.BaseUnitName);
        var openOrderIds = dbContext.PosSaleOrders
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft)
            .Select(o => o.Id);
        await dbContext.PosSaleOrderLines
            .Where(l => l.StoreId == storeId && l.ProductId == entity.Id && l.Deleted == null
                && l.ServiceEndedAt == null && openOrderIds.Contains(l.SaleOrderId))
            .ExecuteUpdateAsync(u => u
                .SetProperty(l => l.UnitPrice, entity.BasePrice)
                .SetProperty(l => l.UnitName, unitName)
                .SetProperty(l => l.UnitId, (Guid?)null));
    }

    [HttpPut("sort")]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "PosProducts", "PosSell")]
    public async Task<ActionResult<AppResponse<object>>> SortProducts([FromBody] ProductSortBatchDto? dto)
    {
        // Thứ tự menu dùng chung cả cửa hàng: chỉ quản lý / người sửa được hàng hóa (trước đây phục vụ có quyền
        // Sửa «Bán hàng» cũng đảo được menu của mọi máy).
        if (!IsManager && !await HasModuleActionAsync("PosProducts", ModulePermissionAction.Edit))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<object>.Fail("Chỉ quản lý hoặc người được sửa hàng hóa mới sắp xếp được menu"));
        var storeId = RequiredStoreId;
        if (dto?.Items == null || dto.Items.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Không có thứ tự"));

        var saved = 0;
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        foreach (var item in dto.Items)
        {
            if (item.Id == Guid.Empty) continue;
            saved += await dbContext.PosProducts
                .Where(p => p.Id == item.Id && p.StoreId == storeId && p.Deleted == null)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.SortOrder, item.SortOrder)
                    .SetProperty(p => p.UpdatedAt, now)
                    .SetProperty(p => p.UpdatedBy, by));
        }

        if (saved == 0)
            return BadRequest(AppResponse<object>.Fail("Không khớp sản phẩm nào"));
        return Ok(AppResponse<object>.Success(new { saved }));
    }

    [HttpPost("{id:guid}/favorite")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> ToggleFavorite(Guid id, [FromQuery] bool value)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosProducts.AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa"));
        entity.IsFavorite = value;
        entity.UpdatedAt = DateTime.UtcNow;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { entity.Id, entity.IsFavorite }));
    }

    public sealed class SetAllowDecimalQtyBody
    {
        public bool Allow { get; set; }
    }

    /// <summary>Bật/tắt bán số lẻ (1,5 · 1,45) mà không gửi full PUT.</summary>
    [HttpPost("{id:guid}/allow-decimal")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SetAllowDecimalQty(
        Guid id, [FromBody] SetAllowDecimalQtyBody? body)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosProducts.AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa"));
        var allow = body?.Allow == true;
        if (allow && PosQtyRules.DecimalBlockedReason(entity) is { } blocked)
            return BadRequest(AppResponse<object>.Fail(blocked));
        entity.AllowDecimalQty = allow;
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { entity.Id, entity.AllowDecimalQty }));
    }

    /// <param name="includeDeleted">Gồm hàng đã xóa (chỉ dùng cho món còn trên đơn chưa thanh toán — xem GetProduct).</param>
    private async Task<PosProductDto?> MapProductAsync(Guid id, Guid storeId, bool includeDeleted = false)
    {
        var q = dbContext.PosProducts.AsNoTracking();
        if (includeDeleted) q = q.IgnoreQueryFilters();
        var p = await q
            .Include(x => x.Category)
            .Include(x => x.Brand)
            .Include(x => x.StorageLocation)
            .Include(x => x.Supplier)
            .Include(x => x.DefaultPrinter)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && (includeDeleted || x.Deleted == null));
        if (p == null) return null;

        var units = await dbContext.PosProductUnits
            .AsNoTracking()
            .Where(u => u.ProductId == id && u.Deleted == null)
            .OrderByDescending(u => u.IsBaseUnit)
            .ThenBy(u => u.ConversionRate)
            .Select(u => new PosProductUnitDto(u.Id, u.UnitName, u.ConversionRate, u.BasePrice, u.IsDirectSale, u.IsBaseUnit, u.Barcode))
            .ToListAsync();

        var attrs = await dbContext.PosProductAttributeValues
            .AsNoTracking()
            .Include(v => v.Attribute)
            .Where(v => v.ProductId == id && v.Deleted == null)
            .Select(v => new PosProductAttributeDto(v.AttributeId, v.Attribute!.Name, v.Value))
            .ToListAsync();

        var variantCount = await dbContext.PosProductVariants
            .AsNoTracking()
            .CountAsync(v => v.ProductId == id && v.Deleted == null && v.IsActive);

        var metrics = await GetStockoutMetricsBatchAsync(storeId, [id]);
        metrics.TryGetValue(id, out var m);
        var avg = m.AvgDaily;
        var stockout = ComputeStockoutDate(p.OnHandQty, avg);

        string? categoryPath = p.Category?.Name;
        if (p.Category?.ParentId != null)
        {
            var parent = await dbContext.PosProductCategories.AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == p.Category.ParentId);
            if (parent != null)
                categoryPath = $"{parent.Name} → {p.Category.Name}";
        }

        var toppingOpts = await dbContext.PosProductToppingOptions
            .AsNoTracking()
            .Include(t => t.ToppingProduct)
            .Where(t => t.ProductId == id && t.StoreId == storeId && t.Deleted == null && t.IsActive)
            .OrderBy(t => t.SortOrder)
            .Select(t => new PosProductToppingOptionDto(
                t.Id,
                t.ToppingProductId,
                t.ToppingProduct != null ? t.ToppingProduct.Name : "",
                t.ExtraPrice ?? (t.ToppingProduct != null ? t.ToppingProduct.BasePrice : 0),
                t.SortOrder))
            .ToListAsync();

        var (groupIdsMap, groupsMap) = await LoadToppingGroupsForProductsAsync(storeId, [id]);
        groupIdsMap.TryGetValue(id, out var groupIds);
        groupsMap.TryGetValue(id, out var toppingGroups);

        List<PosProductComboLineDto>? comboLines = null;
        List<PosProductComboLineDto>? recipeLines = null;
        decimal? sellableQty = null;
        if (p.ProductType == PosProductType.Combo)
        {
            comboLines = await dbContext.PosProductComboLines.AsNoTracking()
                .Include(x => x.ComponentProduct)
                .Where(x => x.ComboProductId == id && x.StoreId == storeId && x.Deleted == null)
                .OrderBy(x => x.CreatedAt)
                .Select(x => new PosProductComboLineDto(
                    x.Id,
                    x.ComponentProductId,
                    x.ComponentProduct != null ? x.ComponentProduct.ProductCode : "",
                    x.ComponentProduct != null ? x.ComponentProduct.Name : "",
                    x.Qty,
                    x.ComponentProduct != null ? x.ComponentProduct.OnHandQty : 0m,
                    x.ComponentProduct != null ? x.ComponentProduct.BasePrice : 0m,
                    x.ComponentProduct != null ? x.ComponentProduct.BaseUnitName : "",
                    x.ComponentProduct != null ? x.ComponentProduct.ProductType.ToString() : null,
                    x.ComponentProduct != null ? x.ComponentProduct.CommissionMode.ToString() : "None",
                    x.ComponentProduct != null ? x.ComponentProduct.CommissionPercent : 0,
                    x.ComponentProduct != null ? x.ComponentProduct.CommissionFixed : 0,
                    x.ComponentProduct != null
                    && (x.ComponentProduct.ProductType == PosProductType.Goods
                        || x.ComponentProduct.ProductType == PosProductType.Material
                        || (x.ComponentProduct.ProductType == PosProductType.Topping && x.ComponentProduct.ToppingTrackStock)),
                    null,
                    null))
                .ToListAsync();
            sellableQty = (await ComputeComboSellableAsync(storeId, [p.Id])).GetValueOrDefault(p.Id);
        }
        else
        {
            recipeLines = await dbContext.PosProductRecipeLines.AsNoTracking()
                .Include(x => x.ComponentProduct)
                .Where(x => x.ParentProductId == id && x.StoreId == storeId && x.Deleted == null)
                .OrderBy(x => x.CreatedAt)
                .Select(x => new PosProductComboLineDto(
                    x.Id,
                    x.ComponentProductId,
                    x.ComponentProduct != null ? x.ComponentProduct.ProductCode : "",
                    x.ComponentProduct != null ? x.ComponentProduct.Name : "",
                    x.Qty,
                    x.ComponentProduct != null ? x.ComponentProduct.OnHandQty : 0m,
                    x.ComponentProduct != null ? x.ComponentProduct.BasePrice : 0m,
                    x.ComponentProduct != null ? x.ComponentProduct.BaseUnitName : "",
                    x.ComponentProduct != null ? x.ComponentProduct.ProductType.ToString() : null,
                    "None",
                    0,
                    0,
                    true,
                    x.VariantId,
                    x.UnitId))
                .ToListAsync();
            // Bán được bao nhiêu món: theo định lượng «mọi size» (size khai riêng có thể khác).
            var baseRecipe = recipeLines.Where(cl => cl.VariantId == null && cl.UnitId == null).ToList();
            if (baseRecipe.Count > 0)
            {
                sellableQty = baseRecipe.Min(cl =>
                    PosQtyRules.CanMake(cl.ComponentOnHandQty, cl.Qty, PosQtyRules.AllowsDecimal(p)));
            }
        }

        return new PosProductDto(
            p.Id, p.ProductCode, p.Barcode, p.Name,
            p.CategoryId, p.Category?.Name, categoryPath,
            p.BrandId, p.Brand?.Name,
            p.StorageLocationId, p.StorageLocation?.Name,
            p.SupplierId, p.Supplier?.Name,
            p.ProductType.ToString(), p.Description, p.ImageUrl,
            p.CostPrice, p.BasePrice, p.VatRate, p.VatExempt, p.OnHandQty, p.ReservedQty,
            p.MinStockQty, p.MaxStockQty, p.Weight, p.WeightUnit, p.BaseUnitName,
            p.IsDirectSale, p.IsFavorite, p.IsActive, variantCount,
            avg > 0 ? avg : null, stockout,
            units, attrs,
            PosSaleQuickNotesHelper.Parse(p.SaleQuickNotesJson),
            p.CreatedAt, p.UpdatedAt,
            p.DefaultPrinterId, p.DefaultPrinter?.Name,
            p.WarrantyMonths, p.RequiresSerial, p.TrackExpiry, p.ExpiryWarningDays,
            p.ServiceBillingMode.ToString(), p.MinBillMinutes, p.BillRoundMinutes,
            p.GraceMinutes, p.RoundAfterMinutes,
            p.DefaultDurationMinutes, p.SessionPackCount,
            p.OpeningFee, p.OpeningMinutes, p.SessionPackValidDays,
            p.IsTopping, p.AllowToppings, p.AutoOpenToppingPopup,
            p.AllowDecimalQty, p.AllowAreaQty, toppingOpts,
            groupIds, toppingGroups,
            SellableQty: sellableQty,
            ComboLines: comboLines,
            RecipeLines: recipeLines,
            ShowComboComponentsOnSell: p.ShowComboComponentsOnSell,
            LengthCm: p.LengthCm,
            WidthCm: p.WidthCm,
            HeightCm: p.HeightCm,
            TimePackageMinutes: p.TimePackageMinutes,
            OvertimeProductId: p.OvertimeProductId,
            TimeAlertBeforeMinutes: p.TimeAlertBeforeMinutes,
            CommissionPerSession: p.CommissionPerSession,
            SellerCommissionPercent: p.SellerCommissionPercent,
            IsDailySoldOut: PosDailySoldOutHelper.IsLockedToday(
                p.DailySoldOutOn, await ResolveStoreBusinessDateAsync(storeId)),
            CommissionMode: p.CommissionMode.ToString(),
            CommissionPercent: p.CommissionPercent,
            CommissionFixed: p.CommissionFixed,
            ComboTrackStock: p.ComboTrackStock,
            AllowAreaLength: p.AllowAreaLength,
            AllowAreaWidth: p.AllowAreaWidth,
            AllowAreaHeight: p.AllowAreaHeight,
            IsMadeToOrder: p.IsMadeToOrder,
            PriceByArea: p.PriceByArea,
            MinPricePerSet: p.MinPricePerSet,
            ScalePlu: p.ScalePlu,
            PackShelfLifeDays: p.PackShelfLifeDays,
            LoyaltyPercent: p.LoyaltyPercent,
            AreaQuickSizes: p.AreaQuickSizes,
            GymAccessHours: p.GymAccessHours,
            TimeSurchargesJson: p.TimeSurchargesJson,
            ToppingTrackStock: p.ToppingTrackStock);
    }

    /// <summary>
    /// Mặc định «Quản lý tồn kho» khi tạo topping chưa nói rõ: quán ăn / đồ uống (FnB) tự làm trân châu, thạch…
    /// nên tắt; ngành khác (topping = phụ kiện bán kèm) bật.
    /// </summary>
    internal async Task<bool> DefaultToppingTrackStockAsync(Guid storeId)
    {
        var profile = await dbContext.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => (PosSellProfile?)s.SellProfile)
            .FirstOrDefaultAsync();
        return profile != PosSellProfile.Restaurant;
    }

    private async Task<DateTime> ResolveStoreBusinessDateAsync(Guid storeId)
    {
        var hour = await dbContext.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => (int?)s.ReportDayStartHour)
            .FirstOrDefaultAsync() ?? 0;
        return PosDailySoldOutHelper.BusinessDate(hour);
    }

    private async Task<(
        Dictionary<Guid, List<Guid>> groupIdsByProduct,
        Dictionary<Guid, List<PosProductToppingGroupDto>> groupsByProduct)>
        LoadToppingGroupsForProductsAsync(Guid storeId, IEnumerable<Guid> productIds)
    {
        var ids = productIds.Distinct().ToList();
        var emptyIds = new Dictionary<Guid, List<Guid>>();
        var emptyGroups = new Dictionary<Guid, List<PosProductToppingGroupDto>>();
        if (ids.Count == 0) return (emptyIds, emptyGroups);

        var links = await dbContext.PosProductToppingGroupLinks.AsNoTracking()
            .Where(l => ids.Contains(l.ProductId) && l.StoreId == storeId &&
                        l.Deleted == null && l.IsActive)
            .OrderBy(l => l.SortOrder)
            .ToListAsync();
        if (links.Count == 0) return (emptyIds, emptyGroups);

        var groupIds = links.Select(l => l.GroupId).Distinct().ToList();
        var groups = await dbContext.PosToppingGroups.AsNoTracking()
            .Where(g => groupIds.Contains(g.Id) && g.StoreId == storeId &&
                        g.Deleted == null && g.IsActive)
            .ToDictionaryAsync(g => g.Id);
        var items = await dbContext.PosToppingGroupItems.AsNoTracking()
            .Include(i => i.ToppingProduct)
            .Where(i => groupIds.Contains(i.GroupId) && i.StoreId == storeId &&
                        i.Deleted == null && i.IsActive)
            .OrderBy(i => i.SortOrder)
            .ToListAsync();
        var itemsByGroup = items.GroupBy(i => i.GroupId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var groupIdsByProduct = links
            .GroupBy(l => l.ProductId)
            .ToDictionary(g => g.Key, g => g.Select(x => x.GroupId).Distinct().ToList());

        var groupsByProduct = new Dictionary<Guid, List<PosProductToppingGroupDto>>();
        foreach (var g in links.GroupBy(l => l.ProductId))
        {
            var list = new List<PosProductToppingGroupDto>();
            foreach (var link in g)
            {
                if (!groups.TryGetValue(link.GroupId, out var grp)) continue;
                itemsByGroup.TryGetValue(grp.Id, out var gItems);
                gItems ??= [];
                list.Add(new PosProductToppingGroupDto(
                    grp.Id,
                    grp.Name,
                    grp.SortOrder,
                    gItems.Select(i => new PosProductToppingOptionDto(
                        i.Id,
                        i.ToppingProductId,
                        i.ToppingProduct?.Name ?? "",
                        i.ExtraPrice ?? i.ToppingProduct?.BasePrice ?? 0,
                        i.SortOrder)).ToList()));
            }
            groupsByProduct[g.Key] = list;
        }
        return (groupIdsByProduct, groupsByProduct);
    }

    private async Task SyncToppingGroupsAsync(
        Guid storeId, Guid productId, List<Guid>? groupIds)
    {
        // Gồm cả liên kết đã gỡ: khóa duy nhất (Store, Product, Group) tính cả dòng xóa mềm → gắn lại nhóm đã gỡ
        // phải dựng lại dòng cũ, thêm dòng mới là lỗi 500 (thông tin món đã lưu trước đó → lưu dở dang).
        var all = await dbContext.PosProductToppingGroupLinks.AsTracking().IgnoreQueryFilters()
            .Where(l => l.ProductId == productId && l.StoreId == storeId)
            .ToListAsync();
        var existing = all.Where(l => l.Deleted == null).ToList();
        if (groupIds == null || groupIds.Count == 0)
        {
            foreach (var e in existing)
            {
                e.Deleted = DateTime.UtcNow;
                e.DeletedBy = CurrentUserEmail;
                e.IsActive = false;
            }
            if (existing.Count > 0) await dbContext.SaveChangesAsync();
            return;
        }

        var want = groupIds.Distinct().ToList();
        var valid = await dbContext.PosToppingGroups.AsNoTracking()
            .Where(g => want.Contains(g.Id) && g.StoreId == storeId && g.Deleted == null)
            .Select(g => g.Id)
            .ToListAsync();
        var validSet = valid.ToHashSet();
        var keep = new HashSet<Guid>();
        var sort = 0;
        foreach (var gid in want)
        {
            if (!validSet.Contains(gid)) continue;
            keep.Add(gid);
            var row = all.FirstOrDefault(e => e.GroupId == gid);
            if (row == null)
            {
                dbContext.PosProductToppingGroupLinks.Add(new PosProductToppingGroupLink
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = productId,
                    GroupId = gid,
                    SortOrder = sort,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                });
            }
            else
            {
                row.SortOrder = sort;
                row.IsActive = true;
                row.Deleted = null;
                row.DeletedBy = null;
                row.UpdatedAt = DateTime.UtcNow;
                row.UpdatedBy = CurrentUserEmail;
            }
            sort++;
        }
        foreach (var e in existing.Where(e => !keep.Contains(e.GroupId)))
        {
            e.Deleted = DateTime.UtcNow;
            e.DeletedBy = CurrentUserEmail;
            e.IsActive = false;
        }
        await dbContext.SaveChangesAsync();
    }

    private async Task SyncToppingsAsync(
        Guid storeId, Guid productId, bool allowToppings, List<PosProductToppingInput>? toppings)
    {
        var existing = await dbContext.PosProductToppingOptions.AsTracking()
            .Where(t => t.ProductId == productId && t.StoreId == storeId && t.Deleted == null)
            .ToListAsync();
        if (!allowToppings || toppings == null || toppings.Count == 0)
        {
            foreach (var e in existing)
            {
                e.Deleted = DateTime.UtcNow;
                e.DeletedBy = CurrentUserEmail;
                e.IsActive = false;
            }
            if (existing.Count > 0) await dbContext.SaveChangesAsync();
            return;
        }

        var wantIds = toppings.Select(t => t.ToppingProductId).Distinct().ToList();
        var validToppingIds = await dbContext.PosProducts.AsNoTracking()
            .Where(p => wantIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .Select(p => p.Id)
            .ToListAsync();
        var validSet = validToppingIds.ToHashSet();

        var now = DateTime.UtcNow;
        var keep = new HashSet<Guid>();
        var sort = 0;
        foreach (var input in toppings)
        {
            if (!validSet.Contains(input.ToppingProductId)) continue;
            if (input.ToppingProductId == productId) continue;
            keep.Add(input.ToppingProductId);
            var row = existing.FirstOrDefault(e => e.ToppingProductId == input.ToppingProductId);
            if (row == null)
            {
                dbContext.PosProductToppingOptions.Add(new PosProductToppingOption
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = productId,
                    ToppingProductId = input.ToppingProductId,
                    ExtraPrice = input.ExtraPrice,
                    SortOrder = input.SortOrder != 0 ? input.SortOrder : sort,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = CurrentUserEmail,
                });
            }
            else
            {
                row.ExtraPrice = input.ExtraPrice;
                row.SortOrder = input.SortOrder != 0 ? input.SortOrder : sort;
                row.IsActive = true;
                row.UpdatedAt = now;
                row.UpdatedBy = CurrentUserEmail;
            }
            sort++;
        }

        foreach (var e in existing.Where(e => !keep.Contains(e.ToppingProductId)))
        {
            e.Deleted = now;
            e.DeletedBy = CurrentUserEmail;
            e.IsActive = false;
        }

        await dbContext.SaveChangesAsync();
    }

    private async Task<Guid?> ResolvePrinterIdAsync(Guid storeId, Guid? printerId)
    {
        if (!printerId.HasValue) return null;
        var ok = await dbContext.PosStorePrinters.AnyAsync(p =>
            p.Id == printerId && p.StoreId == storeId && p.Deleted == null && p.IsActive);
        return ok ? printerId : null;
    }

    private async Task<Dictionary<Guid, decimal>> ComputeComboSellableAsync(
        Guid storeId, IReadOnlyList<Guid> comboIds)
    {
        var map = comboIds.Distinct().ToDictionary(id => id, _ => 0m);
        if (map.Count == 0) return map;
        var comboOnHands = await dbContext.PosProducts.AsNoTracking()
            .Where(p => comboIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .Select(p => new { p.Id, p.OnHandQty, p.ComboTrackStock, Frac = p.AllowDecimalQty || p.AllowAreaQty })
            .ToDictionaryAsync(p => p.Id, p => new { p.OnHandQty, p.ComboTrackStock, p.Frac });
        var lines = await dbContext.PosProductComboLines.AsNoTracking()
            .Where(x => comboIds.Contains(x.ComboProductId) &&
                        x.StoreId == storeId && x.Deleted == null)
            .Select(x => new
            {
                x.ComboProductId,
                x.Qty,
                OnHand = x.ComponentProduct != null ? x.ComponentProduct.OnHandQty : 0m,
                Tracks = x.ComponentProduct != null
                    && (x.ComponentProduct.ProductType == PosProductType.Goods
                        || x.ComponentProduct.ProductType == PosProductType.Material
                        || (x.ComponentProduct.ProductType == PosProductType.Topping && x.ComponentProduct.ToppingTrackStock))
                    // Thành phần có định lượng trừ NVL, không trừ tồn riêng (khớp lúc bán).
                    && !dbContext.PosProductRecipeLines.Any(r => r.ParentProductId == x.ComponentProductId
                        && r.Deleted == null && r.VariantId == null && r.UnitId == null),
            })
            .ToListAsync();
        foreach (var g in lines.GroupBy(x => x.ComboProductId))
        {
            var frac = comboOnHands.GetValueOrDefault(g.Key)?.Frac == true;
            decimal? min = null;
            foreach (var cl in g)
            {
                if (!cl.Tracks) continue;
                if (cl.Qty <= 0)
                {
                    min = 0;
                    break;
                }
                var can = PosQtyRules.CanMake(cl.OnHand, cl.Qty, frac);
                if (min == null || can < min) min = can;
            }
            var fromComponents = min ?? 999999999m;
            var combo = comboOnHands.GetValueOrDefault(g.Key);
            map[g.Key] = PosProductTypeRules.ComboSellableQty(
                fromComponents, combo?.OnHandQty ?? 0, combo?.ComboTrackStock == true);
        }
        return map;
    }

    /// <summary>«0,2; 0.4 ;0,6» → «0.2;0.4;0.6» — số dương, không trùng, tối đa 12 giá trị.</summary>
    internal static string? NormalizeAreaQuickSizes(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var values = new List<decimal>();
        foreach (var part in raw.Split(new[] { ';', ' ', '|', '\n' }, StringSplitOptions.RemoveEmptyEntries))
        {
            var t = part.Trim().Replace(',', '.');
            if (!decimal.TryParse(t, System.Globalization.NumberStyles.Number,
                    System.Globalization.CultureInfo.InvariantCulture, out var v) || v <= 0 || v > 100000)
                continue;
            v = Math.Round(v, 4);
            if (!values.Contains(v)) values.Add(v);
            if (values.Count >= 12) break;
        }
        if (values.Count == 0) return null;
        return string.Join(";", values.Select(v => v.ToString("0.####", System.Globalization.CultureInfo.InvariantCulture)));
    }

    private static void ApplyQtyMode(PosProduct entity, PosProductUpsertDto dto)
    {
        var length = dto.AllowAreaLength;
        var width = dto.AllowAreaWidth;
        var height = dto.AllowAreaHeight;
        var count = (length ? 1 : 0) + (width ? 1 : 0) + (height ? 1 : 0);
        var on = dto.AllowAreaQty && !dto.RequiresSerial;
        if (on && count < 2)
        {
            length = true;
            width = true;
            height = true;
        }
        // Gửi cả seri lẫn số lẻ: seri thắng (trước đây cả hai bị tắt, mất luôn seri).
        entity.RequiresSerial = dto.RequiresSerial;
        entity.AllowDecimalQty = (dto.AllowDecimalQty || on) && !entity.RequiresSerial;
        entity.AllowAreaQty = on;
        entity.AllowAreaLength = length;
        entity.AllowAreaWidth = width;
        entity.AllowAreaHeight = height;
        entity.AreaQuickSizes = NormalizeAreaQuickSizes(dto.AreaQuickSizes);
        // Khung giờ tập chỉ có nghĩa với gói buổi / thẻ tập; sai định dạng → bỏ (form đã kiểm tra).
        try
        {
            entity.GymAccessHours = dto.SessionPackCount > 0 ? GymVisitRules.NormalizeAccessHours(dto.GymAccessHours) : null;
        }
        catch (FormatException)
        {
            entity.GymAccessHours = null;
        }

        // Hàng gia công: chỉ hàng hóa / nguyên vật liệu; giá m² cần bật gia công.
        entity.IsMadeToOrder = dto.IsMadeToOrder &&
            dto.ProductType is PosProductType.Goods or PosProductType.Material;
        entity.PriceByArea = entity.IsMadeToOrder && dto.PriceByArea;
        entity.MinPricePerSet = entity.PriceByArea && dto.MinPricePerSet is > 0 ? dto.MinPricePerSet : null;

        entity.ScalePlu = NormalizePlu(dto.ScalePlu);
        entity.PackShelfLifeDays = dto.PackShelfLifeDays is > 0 and <= 3650 ? dto.PackShelfLifeDays : null;
        entity.LoyaltyPercent = dto.LoyaltyPercent is > 0 and <= 100 ? Math.Round(dto.LoyaltyPercent.Value, 2) : null;
    }

    /// <summary>PLU chỉ gồm số, bỏ số 0 đầu ("00123" → "123"); rỗng / không hợp lệ → null.</summary>
    internal static string? NormalizePlu(string? plu)
    {
        var s = (plu ?? "").Trim();
        if (s.Length == 0 || s.Length > 6 || !s.All(char.IsAsciiDigit)) return null;
        s = s.TrimStart('0');
        return s.Length == 0 ? null : s;
    }

    /// <summary>
    /// PLU đang dùng cho hàng khác (chưa xóa) trong cửa hàng → thông báo lỗi; trống / hợp lệ → null.
    /// Trước đây không kiểm tra → hai hàng cùng PLU, quét tem cân ra hàng bất kỳ.
    /// </summary>
    private async Task<string?> ScalePluConflictAsync(Guid storeId, string? plu, Guid? excludeId)
    {
        var key = NormalizePlu(plu);
        if (key == null) return null;
        var other = await dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.ScalePlu == key
                        && (excludeId == null || p.Id != excludeId))
            .Select(p => new { p.ProductCode, p.Name })
            .FirstOrDefaultAsync();
        return other == null
            ? null
            : $"Mã PLU {key} đang dùng cho «{other.Name}» ({other.ProductCode}). Chọn PLU khác hoặc để trống để hệ thống tự gán.";
    }

    /// <summary>Gán PLU tem cân cho hàng chưa có (số nhỏ nhất chưa dùng trong cửa hàng). Trả PLU hiện có nếu đã gán.</summary>
    [HttpPost("{id:guid}/scale-plu")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> AssignScalePlu(Guid id)
    {
        var storeId = RequiredStoreId;
        var relational = dbContext.Database.IsRelational();
        await using var tx = relational ? await dbContext.Database.BeginTransactionAsync() : null;
        if (relational)
        {
            // Hai quầy cùng gán một lúc trước đây có thể ra cùng số PLU → khóa theo cửa hàng.
            await dbContext.Database.ExecuteSqlRawAsync(
                "SELECT pg_advisory_xact_lock(hashtext({0}))", ["scale-plu:" + storeId]);
        }
        var p = await dbContext.PosProducts.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (p == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa"));
        if (string.IsNullOrEmpty(p.ScalePlu))
        {
            // Gồm cả hàng đã xóa: tem cũ của hàng đã xóa còn dán ngoài quầy không được quét ra hàng mới.
            var used = (await dbContext.PosProducts.AsNoTracking().IgnoreQueryFilters()
                    .Where(x => x.StoreId == storeId && x.ScalePlu != null)
                    .Select(x => x.ScalePlu!)
                    .ToListAsync())
                .Select(s => int.TryParse(s, out var n) ? n : 0)
                .ToHashSet();
            var next = 1;
            while (used.Contains(next)) next++;
            p.ScalePlu = next.ToString();
            p.UpdatedAt = DateTime.UtcNow;
            p.UpdatedBy = CurrentUserEmail;
            await dbContext.SaveChangesAsync();
        }
        if (tx != null) await tx.CommitAsync();
        return Ok(AppResponse<object>.Success(new { scalePlu = p.ScalePlu }));
    }

    /// <summary>
    /// Đổi loại hàng làm hỏng dữ liệu đang dùng nó: thành combo khi đang là thành phần combo khác (combo lồng combo →
    /// bán combo cha bỏ qua phần này), NVL trong định lượng đổi sang loại không làm NVL được (mọi món dùng nó không bán
    /// được nữa), hàng có biến thể (size / màu) đổi sang loại không có biến thể (màn bán đòi chọn loại mà combo / NVL
    /// không chọn được). null = đổi được.
    /// </summary>
    internal async Task<string?> TypeChangeBlockReasonAsync(Guid storeId, Guid productId, string name, PosProductType to)
    {
        var toName = PosProductTypeRules.DisplayName(to).ToLowerInvariant();
        if (to == PosProductType.Combo)
        {
            var inCombo = await dbContext.PosProductComboLines.AsNoTracking()
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.ComponentProductId == productId
                            && c.ComboProduct != null && c.ComboProduct.Deleted == null)
                .Select(c => c.ComboProduct!.Name).FirstOrDefaultAsync();
            if (inCombo != null)
                return $"«{name}» đang là thành phần của combo «{inCombo}» — combo không chứa combo khác. Bỏ khỏi combo trước khi đổi loại.";
        }
        if (!PosProductTypeRules.IsRecipeComponent(to))
        {
            var inRecipe = await dbContext.PosProductRecipeLines.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.Deleted == null && r.ComponentProductId == productId
                            && r.ParentProduct != null && r.ParentProduct.Deleted == null)
                .Select(r => r.ParentProduct!.Name).FirstOrDefaultAsync();
            if (inRecipe != null)
                return $"«{name}» đang là nguyên liệu trong định lượng của «{inRecipe}» — {toName} không làm nguyên liệu được. Bỏ khỏi định lượng trước khi đổi loại.";
        }
        if (!PosProductTypeRules.CanHaveVariants(to))
        {
            var attrs = await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => v.ProductId == productId && v.StoreId == storeId && v.Deleted == null && v.IsActive)
                .Select(v => v.AttributeJson).ToListAsync();
            if (attrs.Any(a => !PosVariantStockHelper.IsUnitOnlyVariant(a)))
                return $"«{name}» đang có biến thể (size, màu…) — {toName} không có biến thể. Xóa biến thể trước khi đổi loại.";
        }
        return null;
    }

    internal static void NormalizeByProductType(PosProduct entity)
    {
        if (entity.ProductType == PosProductType.Service)
        {
            entity.OnHandQty = 0;
            entity.ReservedQty = 0;
            entity.MinStockQty = 0;
            entity.MaxStockQty = 0;
            entity.WarrantyMonths = null;
            entity.RequiresSerial = false;
            // Dịch vụ bán theo kg / giờ / m (giặt sấy 2,5 kg, massage 1,5 giờ…) được bật «Bán số lẻ».
            // Trước đây luôn ép tắt nên màn bán dịch vụ không nhập được 0,5. Dịch vụ tính giờ (SL do đồng hồ tính)
            // và gói buổi / thẻ tập (cấp buổi nguyên) không dùng cờ này.
            entity.AllowAreaQty = false;
            entity.TrackExpiry = false;
            entity.ShowComboComponentsOnSell = false;
            entity.IsTopping = false;
            // Giữ ServiceBillingMode / phút / SessionPackCount từ DTO
            if (PosServiceBillingMath.IsTimed(entity.ServiceBillingMode))
            {
                // Dịch vụ tính giờ: ĐVT theo cách tính (giờ / phút / block) — trước để «Cái» nên bán hiện «3 cái».
                entity.BaseUnitName = PosServiceBillingMath.TimedUnitName(entity.ServiceBillingMode, entity.BaseUnitName);
            }
            else
            {
                entity.TimeSurchargesJson = null;
            }
        }
        else if (entity.ProductType == PosProductType.Combo)
        {
            entity.MinStockQty = 0;
            entity.MaxStockQty = 0;
            entity.WarrantyMonths = null;
            entity.RequiresSerial = false;
            // Combo được bán số lẻ (nửa set lẩu…); thành phần seri / gói buổi chặn lúc bán.
            entity.AllowAreaQty = false;
            entity.TrackExpiry = false;
            entity.ServiceBillingMode = PosServiceBillingMode.Flat;
            entity.TimeSurchargesJson = null;
            entity.MinBillMinutes = null;
            entity.BillRoundMinutes = null;
            entity.GraceMinutes = null;
            entity.RoundAfterMinutes = null;
            entity.DefaultDurationMinutes = null;
            // Gói buổi / thẻ tập chỉ thuộc DỊCH VỤ (combo cấp buổi qua thành phần dịch vụ). Trước đây giữ số buổi
            // nhưng xóa hạn dùng → «Gói 10 buổi / 90 ngày» đổi loại vẫn cấp 10 buổi, KHÔNG hạn.
            entity.SessionPackCount = 0;
            entity.OpeningFee = 0;
            entity.OpeningMinutes = null;
            entity.SessionPackValidDays = 0;
            entity.IsTopping = false;
            if (!entity.ComboTrackStock)
            {
                entity.OnHandQty = 0;
                entity.ReservedQty = 0;
            }
            // ShowComboComponentsOnSell / ComboTrackStock giữ từ DTO.
        }
        else
        {
            entity.ShowComboComponentsOnSell = false;
            entity.ServiceBillingMode = PosServiceBillingMode.Flat;
            entity.TimeSurchargesJson = null;
            entity.MinBillMinutes = null;
            entity.BillRoundMinutes = null;
            entity.GraceMinutes = null;
            entity.RoundAfterMinutes = null;
            entity.OpeningFee = 0;
            entity.OpeningMinutes = null;
            entity.SessionPackValidDays = 0;
            entity.DefaultDurationMinutes = null;
            entity.SessionPackCount = 0; // gói buổi chỉ thuộc dịch vụ (xem nhánh Combo)

            if (entity.ProductType is PosProductType.Material or PosProductType.Topping)
            {
                // NVL / topping không bán lẻ trên màn bán: seri, bảo hành, bán theo m², hàng gia công, mã cân là
                // thuộc tính của hàng bán ra — đổi từ hàng hóa sang còn giữ thì form NVL ẩn mục đó mà cờ vẫn khóa
                // «Bán số lẻ» và đòi nhập seri lúc nhập kho. HSD giữ nguyên (sữa, bột có hạn dùng).
                entity.RequiresSerial = false;
                entity.WarrantyMonths = null;
                entity.AllowAreaQty = false;
                entity.IsMadeToOrder = false;
                entity.PriceByArea = false;
                entity.ScalePlu = null;
            }
            if (entity.ProductType == PosProductType.Material)
            {
                entity.IsDirectSale = false;
                entity.IsTopping = false;
                entity.AllowToppings = false;
            }
            else if (entity.ProductType == PosProductType.Topping)
            {
                entity.IsTopping = true;
                entity.IsDirectSale = false;
                entity.AllowToppings = false;
            }
            else
            {
                entity.IsTopping = false;
            }
        }

        if (!PosQtyRules.CanUseDecimal(entity))
            entity.AllowDecimalQty = false;
    }

    private async Task<List<Guid>> GetCategoryDescendantIdsAsync(Guid storeId, Guid categoryId)
    {
        var all = await dbContext.PosProductCategories
            .AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .Select(x => new { x.Id, x.ParentId })
            .ToListAsync();

        var result = new HashSet<Guid> { categoryId };
        var queue = new Queue<Guid>();
        queue.Enqueue(categoryId);
        while (queue.Count > 0)
        {
            var current = queue.Dequeue();
            foreach (var child in all.Where(x => x.ParentId == current))
            {
                if (result.Add(child.Id))
                    queue.Enqueue(child.Id);
            }
        }

        return result.ToList();
    }

    private async Task<ActionResult<AppResponse<PosProductDto>>?> ValidateRefsAsync(
        Guid storeId, PosProductUpsertDto dto)
    {
        if (dto.CategoryId.HasValue && !await dbContext.PosProductCategories.AnyAsync(x =>
                x.Id == dto.CategoryId && x.StoreId == storeId && x.Deleted == null))
            return BadRequest(AppResponse<PosProductDto>.Fail("Nhóm hàng không hợp lệ"));

        if (dto.BrandId.HasValue && !await dbContext.PosProductBrands.AnyAsync(x =>
                x.Id == dto.BrandId && x.StoreId == storeId && x.Deleted == null))
            return BadRequest(AppResponse<PosProductDto>.Fail("Thương hiệu không hợp lệ"));

        if (dto.StorageLocationId.HasValue && !await dbContext.PosStorageLocations.AnyAsync(x =>
                x.Id == dto.StorageLocationId && x.StoreId == storeId && x.Deleted == null))
            return BadRequest(AppResponse<PosProductDto>.Fail("Vị trí kho không hợp lệ"));

        if (dto.SupplierId.HasValue && !await dbContext.PosSuppliers.AnyAsync(x =>
                x.Id == dto.SupplierId && x.StoreId == storeId && x.Deleted == null))
            return BadRequest(AppResponse<PosProductDto>.Fail("Nhà cung cấp không hợp lệ"));

        return null;
    }

    /// <summary>
    /// Mã tự tăng: HH / DV / CB / NVL / TP.
    /// </summary>
    private async Task<string> GenerateProductCodeAsync(Guid storeId, PosProductType productType)
    {
        var prefix = PosProductTypeRules.CodePrefix(productType);

        // Unique index StoreId+ProductCode includes soft-deleted rows — must IgnoreQueryFilters.
        var existing = await dbContext.PosProducts.AsNoTracking()
            .IgnoreQueryFilters()
            .Where(p => p.StoreId == storeId && p.ProductCode.StartsWith(prefix))
            .Select(p => p.ProductCode)
            .ToListAsync();

        var next = 1;
        foreach (var code in existing)
        {
            if (code.Length <= prefix.Length) continue;
            var tail = code[prefix.Length..];
            if (tail.Length == 0 || !tail.All(char.IsDigit)) continue;
            if (int.TryParse(tail, out var n) && n >= next)
                next = n + 1;
        }

        for (var attempt = 0; attempt < 20; attempt++)
        {
            var candidate = $"{prefix}{next + attempt:D5}";
            if (!existing.Contains(candidate, StringComparer.OrdinalIgnoreCase) &&
                !await dbContext.PosProducts.IgnoreQueryFilters().AnyAsync(p =>
                    p.StoreId == storeId && p.ProductCode == candidate))
                return candidate;
        }

        return $"{prefix}{DateTime.UtcNow:yyMMddHHmm}";
    }

    private async Task<string?> ResolveImageUrlAsync(Guid storeId, PosProductUpsertDto dto)
    {
        if (!string.IsNullOrWhiteSpace(dto.ImageBase64))
            return await TrySaveImageAsync(storeId, dto.ImageBase64);
        if (!string.IsNullOrWhiteSpace(dto.ImageUrl))
            return NormalizeStoredImageUrl(dto.ImageUrl);
        return null;
    }

    /// <summary>
    /// Đường dẫn ảnh lưu trong DB (tương đối wwwroot). null = không hợp lệ: có «..», «:» (ổ đĩa / scheme lạ),
    /// ký tự điều khiển — trước đây «uploads/pos-products/../../appsettings.json» lọt qua và bị xóa khi đổi ảnh.
    /// </summary>
    internal static string? NormalizeStoredImageUrl(string imageUrl)
    {
        var normalized = imageUrl.Trim().Replace('\\', '/');
        if (normalized.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || normalized.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                normalized = new Uri(normalized).AbsolutePath.TrimStart('/');
            }
            catch
            {
                normalized = normalized.TrimStart('/');
            }
        }
        else
        {
            normalized = normalized.TrimStart('/');
        }

        if (normalized.StartsWith("wwwroot/", StringComparison.OrdinalIgnoreCase))
            normalized = normalized["wwwroot/".Length..];

        return IsSafeRelativeImagePath(normalized) ? normalized : null;
    }

    /// <summary>Ảnh từ file nhập (Excel / catalog): giữ link http(s) ngoài; đường dẫn nội bộ phải an toàn.</summary>
    internal static string? SanitizeImportedImageUrl(string? url)
    {
        if (string.IsNullOrWhiteSpace(url)) return null;
        var u = url.Trim();
        if ((u.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || u.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            && Uri.TryCreate(u, UriKind.Absolute, out var abs) && !abs.AbsolutePath.Split('/').Contains(".."))
            return u;
        return NormalizeStoredImageUrl(u);
    }

    internal static bool IsSafeRelativeImagePath(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        var p = Uri.UnescapeDataString(path).Replace('\\', '/');
        if (p.StartsWith('/') || p.Contains(':') || p.Any(char.IsControl)) return false;
        return !p.Split('/').Any(seg => seg == ".." || seg == ".");
    }

    private async Task<string?> TrySaveImageAsync(Guid storeId, string? imageBase64)
    {
        if (string.IsNullOrWhiteSpace(imageBase64)) return null;
        try
        {
            var base64Data = imageBase64;
            if (base64Data.Contains(','))
                base64Data = base64Data[(base64Data.IndexOf(',') + 1)..];
            var bytes = Convert.FromBase64String(base64Data);
            var (optimized, fileName, _) = ImageOptimizeHelper.Optimize(
                bytes,
                $"pos_{DateTime.UtcNow:yyyyMMdd_HHmmss}_{Guid.NewGuid():N}.jpg",
                ImageOptimizeHelper.ProductMaxEdge,
                ImageOptimizeHelper.ProductJpegQuality,
                keepFittingJpeg: true);
            await using (optimized)
            {
                var folder = await GetStoreFolderAsync("uploads/pos-products");
                var path = await fileStorageService.UploadAsync(optimized, fileName, folder);
                // Lưu path tương đối (không gắn host) để tránh URL localhost/host cũ.
                return path.TrimStart('/');
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Failed to upload POS product image");
            return null;
        }
    }

    private async Task EnsureBaseUnitAsync(PosProduct product)
    {
        var exists = await dbContext.PosProductUnits.AnyAsync(u =>
            u.ProductId == product.Id && u.IsBaseUnit && u.Deleted == null);
        if (exists) return;
        dbContext.PosProductUnits.Add(new PosProductUnit
        {
            Id = Guid.NewGuid(),
            StoreId = product.StoreId,
            ProductId = product.Id,
            UnitName = product.BaseUnitName,
            ConversionRate = 1,
            BasePrice = product.BasePrice,
            IsDirectSale = product.IsDirectSale,
            IsBaseUnit = true,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        });
        await dbContext.SaveChangesAsync();
    }

    private async Task<int> NextProductSortOrderAsync(Guid storeId, Guid? categoryId)
    {
        var q = dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null);
        if (categoryId.HasValue)
            q = q.Where(p => p.CategoryId == categoryId);
        var max = await q.Select(p => (int?)p.SortOrder).MaxAsync();
        return (max ?? -1) + 1;
    }

    private async Task SyncBaseUnitAsync(PosProduct product)
    {
        var unit = await dbContext.PosProductUnits
            .AsTracking()
            .FirstOrDefaultAsync(u => u.ProductId == product.Id && u.IsBaseUnit && u.Deleted == null);
        if (unit == null)
        {
            await EnsureBaseUnitAsync(product);
            return;
        }
        unit.UnitName = product.BaseUnitName;
        unit.BasePrice = product.BasePrice;
        unit.IsDirectSale = product.IsDirectSale;
        unit.UpdatedAt = DateTime.UtcNow;
        await dbContext.SaveChangesAsync();
    }

    private async Task<string> GetStoreFolderAsync(string subfolder)
    {
        var storeId = RequiredStoreId;
        var storeCode = await dbContext.Stores
            .AsNoTracking()
            .Where(s => s.Id == storeId)
            .Select(s => s.Code)
            .FirstOrDefaultAsync();
        if (!string.IsNullOrEmpty(storeCode))
            return $"stores/{storeCode}/{subfolder}";
        return subfolder;
    }

    /// <summary>
    /// Catalog mẫu lưu ở catalog/pos-samples — kho/bán hàng không serve folder đó.
    /// Copy sang stores/{code}/uploads/pos-products khi thêm từ catalog.
    /// </summary>
    private async Task<string?> CopyCatalogImageToStoreAsync(Guid storeId, string? sourceImageUrl)
    {
        if (string.IsNullOrWhiteSpace(sourceImageUrl)) return null;
        var normalized = NormalizeStoredImageUrl(sourceImageUrl);
        if (string.IsNullOrWhiteSpace(normalized)) return null;

        var alreadyStoreProduct = normalized.Contains("uploads/pos-products", StringComparison.OrdinalIgnoreCase);
        if (alreadyStoreProduct)
            return normalized;

        var src = ResolveProductImagePath(normalized);
        if (src == null || !System.IO.File.Exists(src))
            return normalized;

        try
        {
            await using var fs = System.IO.File.OpenRead(src);
            var (optimized, uploadName, _) = await ImageOptimizeHelper.OptimizeAsync(
                fs,
                Path.GetFileName(src),
                ImageOptimizeHelper.ProductMaxEdge,
                ImageOptimizeHelper.ProductJpegQuality,
                keepFittingJpeg: true);
            await using (optimized)
            {
                var folder = await GetStoreFolderAsync("uploads/pos-products");
                var path = await fileStorageService.UploadAsync(optimized, uploadName, folder);
                return path.TrimStart('/');
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Copy catalog image to store failed: {Path}", normalized);
            return normalized;
        }
    }

    /// <summary>
    /// Ảnh phục vụ qua /image chỉ là tệp ảnh trong thư mục của chính cửa hàng, thư mục ảnh hàng hóa (công khai),
    /// thư mục cũ uploads/ hoặc catalog mẫu.
    /// Trước đây ImageUrl trỏ được tới mọi tệp trong wwwroot (kể cả ảnh / tệp cửa hàng khác).
    /// </summary>
    private async Task<bool> IsServableProductImageAsync(Guid storeId, string fullPath)
    {
        var ext = Path.GetExtension(fullPath).ToLowerInvariant();
        if (ext is not (".jpg" or ".jpeg" or ".jfif" or ".png" or ".webp" or ".gif")) return false;
        var wwwroot = Path.GetFullPath(Path.Combine(webHostEnvironment.ContentRootPath, "wwwroot"));
        var rel = Path.GetRelativePath(wwwroot, fullPath).Replace('\\', '/');
        if (rel.StartsWith("uploads/", StringComparison.OrdinalIgnoreCase)
            || rel.StartsWith("catalog/", StringComparison.OrdinalIgnoreCase))
            return true;
        if (!rel.StartsWith("stores/", StringComparison.OrdinalIgnoreCase)) return false;
        if (PosPublicFileUrl.IsProductImagePath(rel)) return true;
        var codes = await dbContext.Stores.AsNoTracking().Where(s => s.Id == storeId)
            .Select(s => new { s.Code, s.PreviousCodes }).FirstOrDefaultAsync();
        if (codes == null || string.IsNullOrEmpty(codes.Code)) return false;
        // Ảnh tải lên trước khi Super Admin đổi mã cửa hàng nằm ở stores/{mã cũ}/ — vẫn là ảnh của cửa hàng này.
        return new[] { codes.Code }.Concat(Application.Services.StoreCodeRules.ParsePrevious(codes.PreviousCodes))
            .Any(c => rel.StartsWith($"stores/{c}/", StringComparison.OrdinalIgnoreCase));
    }

    private string? ResolveProductImagePath(string? imageUrl)
    {
        if (string.IsNullOrWhiteSpace(imageUrl)) return null;

        var normalized = imageUrl.Trim().Replace('\\', '/');
        if (normalized.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || normalized.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                normalized = new Uri(normalized).AbsolutePath.TrimStart('/');
            }
            catch
            {
                return null;
            }
        }
        else
        {
            normalized = normalized.TrimStart('/');
        }

        if (normalized.StartsWith("wwwroot/", StringComparison.OrdinalIgnoreCase))
            normalized = normalized["wwwroot/".Length..];
        if (!IsSafeRelativeImagePath(normalized)) return null;

        var wwwroot = Path.GetFullPath(
            Path.Combine(webHostEnvironment.ContentRootPath, "wwwroot"));
        var candidates = new List<string> { normalized };

        if (normalized.StartsWith("stores/", StringComparison.OrdinalIgnoreCase)
            && normalized.Contains("uploads/pos-products", StringComparison.OrdinalIgnoreCase))
        {
            var parts = normalized.Split('/', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length >= 4)
                candidates.Add(string.Join('/', parts.Skip(1)));
        }
        else if (normalized.Contains("uploads/pos-products", StringComparison.OrdinalIgnoreCase)
                 && !normalized.StartsWith("stores/", StringComparison.OrdinalIgnoreCase))
        {
            candidates.Add($"stores/{normalized}");
        }

        foreach (var rel in candidates.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            var full = Path.GetFullPath(
                Path.Combine(wwwroot, rel.Replace('/', Path.DirectorySeparatorChar)));
            if (full.StartsWith(wwwroot, StringComparison.OrdinalIgnoreCase)
                && System.IO.File.Exists(full))
                return full;
        }

        return null;
    }
}
