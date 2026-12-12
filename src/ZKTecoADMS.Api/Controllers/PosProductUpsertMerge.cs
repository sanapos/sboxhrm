using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Ghi lại tên các trường JSON client thực sự gửi (cấp gốc) vào HttpContext.Items — để PUT hàng hóa chỉ đổi
/// trường được gửi, trường thiếu giữ giá trị đang lưu.
/// </summary>
[AttributeUsage(AttributeTargets.Method)]
public sealed class CaptureJsonBodyKeysAttribute : Attribute, IAsyncResourceFilter
{
    public const string ItemKey = "sbox.json-body-keys";

    public async Task OnResourceExecutionAsync(ResourceExecutingContext context, ResourceExecutionDelegate next)
    {
        var req = context.HttpContext.Request;
        if (req.ContentType?.Contains("json", StringComparison.OrdinalIgnoreCase) == true)
        {
            req.EnableBuffering();
            try
            {
                using var doc = await JsonDocument.ParseAsync(req.Body, cancellationToken: context.HttpContext.RequestAborted);
                if (doc.RootElement.ValueKind == JsonValueKind.Object)
                {
                    var keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    foreach (var p in doc.RootElement.EnumerateObject()) keys.Add(p.Name);
                    context.HttpContext.Items[ItemKey] = keys;
                }
            }
            catch (JsonException)
            {
                // Thân lỗi → để model binding báo lỗi như cũ.
            }
            finally
            {
                req.Body.Position = 0;
            }
        }
        await next();
    }
}

/// <summary>
/// PUT /api/pos/products/{id} trước đây ghi đè TOÀN BỘ hàng: client chỉ gửi một phần (hộp «Sửa biến thể / ĐVT»
/// gửi ~20 trường và productType=0 cứng, form chưa tải xong…) → VAT về 0, mất topping, mất PLU cân, mất bán số lẻ,
/// dịch vụ thành hàng hóa. Nay trường không có trong JSON lấy giá trị đang lưu.
/// </summary>
internal static class PosProductUpsertMerge
{
    static readonly JsonSerializerOptions Opts = new(JsonSerializerDefaults.Web)
    {
        Converters = { new JsonStringEnumConverter() },
    };

    public static PosProductsController.PosProductUpsertDto Merge(
        PosProductsController.PosProductUpsertDto sent,
        PosProductsController.PosProductUpsertDto current,
        ISet<string> sentKeys)
    {
        var a = JsonSerializer.SerializeToNode(sent, Opts)!.AsObject();
        var b = JsonSerializer.SerializeToNode(current, Opts)!.AsObject();
        foreach (var (k, v) in b.ToList())
            if (!sentKeys.Contains(k)) a[k] = v?.DeepClone();
        return a.Deserialize<PosProductsController.PosProductUpsertDto>(Opts)!;
    }

    /// <summary>Trạng thái đang lưu của hàng, dạng DTO sửa hàng (ảnh / thuộc tính = null: không đổi).</summary>
    public static async Task<PosProductsController.PosProductUpsertDto> FromEntityAsync(
        ZKTecoDbContext db, PosProduct e)
    {
        var toppings = await db.PosProductToppingOptions.AsNoTracking()
            .Where(t => t.ProductId == e.Id && t.StoreId == e.StoreId && t.Deleted == null)
            .OrderBy(t => t.SortOrder)
            .Select(t => new PosProductsController.PosProductToppingInput(t.ToppingProductId, t.ExtraPrice, t.SortOrder))
            .ToListAsync();
        var groups = await db.PosProductToppingGroupLinks.AsNoTracking()
            .Where(l => l.ProductId == e.Id && l.StoreId == e.StoreId && l.Deleted == null)
            .OrderBy(l => l.SortOrder)
            .Select(l => l.GroupId)
            .ToListAsync();

        return new PosProductsController.PosProductUpsertDto(
            ProductCode: e.ProductCode,
            Barcode: e.Barcode,
            Name: e.Name,
            CategoryId: e.CategoryId,
            BrandId: e.BrandId,
            StorageLocationId: e.StorageLocationId,
            SupplierId: e.SupplierId,
            ProductType: e.ProductType,
            Description: e.Description,
            ImageBase64: null,
            ImageUrl: null,
            CostPrice: e.CostPrice,
            BasePrice: e.BasePrice,
            VatRate: e.VatRate,
            VatExempt: e.VatExempt,
            OnHandQty: e.OnHandQty,
            ReservedQty: e.ReservedQty,
            MinStockQty: e.MinStockQty,
            MaxStockQty: e.MaxStockQty,
            Weight: e.Weight,
            WeightUnit: e.WeightUnit,
            BaseUnitName: e.BaseUnitName,
            IsDirectSale: e.IsDirectSale,
            IsFavorite: e.IsFavorite,
            SaleQuickNotes: PosSaleQuickNotesHelper.Parse(e.SaleQuickNotesJson),
            Attributes: null,
            DefaultPrinterId: e.DefaultPrinterId,
            WarrantyMonths: e.WarrantyMonths,
            RequiresSerial: e.RequiresSerial,
            TrackExpiry: e.TrackExpiry,
            ExpiryWarningDays: e.ExpiryWarningDays,
            ServiceBillingMode: e.ServiceBillingMode,
            MinBillMinutes: e.MinBillMinutes,
            BillRoundMinutes: e.BillRoundMinutes,
            GraceMinutes: e.GraceMinutes,
            RoundAfterMinutes: e.RoundAfterMinutes,
            DefaultDurationMinutes: e.DefaultDurationMinutes,
            SessionPackCount: e.SessionPackCount,
            OpeningFee: e.OpeningFee,
            OpeningMinutes: e.OpeningMinutes,
            SessionPackValidDays: e.SessionPackValidDays,
            IsTopping: e.IsTopping,
            AllowToppings: e.AllowToppings,
            AutoOpenToppingPopup: e.AutoOpenToppingPopup,
            AllowDecimalQty: e.AllowDecimalQty,
            AllowAreaQty: e.AllowAreaQty,
            Toppings: toppings,
            ToppingGroupIds: groups,
            ShowComboComponentsOnSell: e.ShowComboComponentsOnSell,
            LengthCm: e.LengthCm,
            WidthCm: e.WidthCm,
            HeightCm: e.HeightCm,
            CommissionMode: e.CommissionMode,
            CommissionPercent: e.CommissionPercent,
            CommissionFixed: e.CommissionFixed,
            ComboTrackStock: e.ComboTrackStock,
            AllowAreaLength: e.AllowAreaLength,
            AllowAreaWidth: e.AllowAreaWidth,
            AllowAreaHeight: e.AllowAreaHeight,
            TimePackageMinutes: e.TimePackageMinutes,
            OvertimeProductId: e.OvertimeProductId,
            TimeAlertBeforeMinutes: e.TimeAlertBeforeMinutes,
            CommissionPerSession: e.CommissionPerSession,
            SellerCommissionPercent: e.SellerCommissionPercent,
            IsMadeToOrder: e.IsMadeToOrder,
            PriceByArea: e.PriceByArea,
            MinPricePerSet: e.MinPricePerSet,
            ScalePlu: e.ScalePlu,
            PackShelfLifeDays: e.PackShelfLifeDays,
            OriginalOnHandQty: e.OnHandQty,
            LoyaltyPercent: e.LoyaltyPercent,
            AreaQuickSizes: e.AreaQuickSizes,
            GymAccessHours: e.GymAccessHours,
            TimeSurchargesJson: e.TimeSurchargesJson,
            DefaultPrinterSet: false);
    }
}
