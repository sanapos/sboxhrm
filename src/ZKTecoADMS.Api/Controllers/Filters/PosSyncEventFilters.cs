using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.SignalR;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;

namespace ZKTecoADMS.Api.Controllers.Filters;

/// <summary>
/// Phát PosFloorChanged sau khi API ghi thành công (2xx) — các máy khác cập nhật ngay
/// thay vì chờ vòng hỏi định kỳ. [IdKind] cho biết route {id} là đơn / bàn / phiên.
/// </summary>
[AttributeUsage(AttributeTargets.Method)]
public sealed class NotifyPosFloorAttribute(string reason, string idKind = "none") : Attribute, IAsyncActionFilter
{
    public string Reason { get; } = reason;

    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        var executed = await next();
        if (executed.Exception != null && !executed.ExceptionHandled) return;
        if (!PosSyncEvents.IsSuccess(executed.Result)) return;
        var storeId = PosSyncEvents.StoreId(context.HttpContext);
        if (storeId == Guid.Empty) return;

        Guid? id = context.RouteData.Values.TryGetValue("id", out var raw) && Guid.TryParse($"{raw}", out var g)
            ? g : null;
        var hub = context.HttpContext.RequestServices.GetService<IHubContext<AttendanceHub>>();
        PosFloorRealtimeHelper.Notify(hub, storeId, Reason,
            orderId: idKind == "order" ? id : null,
            resourceId: idKind == "resource" ? id : null,
            sessionId: idKind == "session" ? id : null);
    }
}

/// <summary>
/// Hàng hóa / giá / tồn đổi (sửa món, nhập / xuất / kiểm kho, bảng giá, khuyến mãi, topping…)
/// → phát «catalogChanged»: máy bán đồng bộ phần thay đổi của danh mục ngay (không đợi 2 phút).
/// </summary>
public sealed class PosCatalogChangedFilter : IAsyncActionFilter
{
    static readonly string[] Prefixes =
    [
        "/api/pos/products",
        "/api/pos/catalog",
        "/api/pos/stock",
        "/api/pos/purchase/receipts",
        "/api/pos/purchase/returns",
        "/api/pos/price-lists",
        "/api/pos/promotions",
        "/api/pos/topping-groups",
        "/api/branch-ops",
        // Trước đây thiếu → nhập tồn đầu kỳ / kiểm kê seri xong máy khác vẫn bán theo tồn cũ tới vòng đồng bộ sau.
        "/api/pos/opening-stock",
        "/api/pos/serial-counts",
    ];

    /// <summary>Thao tác có đụng tồn trong nhóm route chủ yếu không đụng tồn (xuất kho theo báo giá, đổi máy bảo hành).</summary>
    static readonly (string Prefix, string Suffix)[] StockActions =
    [
        ("/api/pos/quotes/", "/stock-issue"),
        ("/api/pos/warranty/", "/replace"),
    ];

    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        var executed = await next();
        var method = context.HttpContext.Request.Method;
        if (method is not ("POST" or "PUT" or "PATCH" or "DELETE")) return;
        if (executed.Exception != null && !executed.ExceptionHandled) return;
        if (!PosSyncEvents.IsSuccess(executed.Result)) return;
        var path = context.HttpContext.Request.Path.Value ?? "";
        if (!Prefixes.Any(p => path.StartsWith(p, StringComparison.OrdinalIgnoreCase)) &&
            !StockActions.Any(a => path.StartsWith(a.Prefix, StringComparison.OrdinalIgnoreCase) &&
                                   path.TrimEnd('/').EndsWith(a.Suffix, StringComparison.OrdinalIgnoreCase)))
            return;
        var storeId = PosSyncEvents.StoreId(context.HttpContext);
        if (storeId == Guid.Empty) return;
        await TouchParentProductAsync(context, storeId);
        var hub = context.HttpContext.RequestServices.GetService<IHubContext<AttendanceHub>>();
        PosFloorRealtimeHelper.Notify(hub, storeId, "catalogChanged");
    }

    /// <summary>
    /// Sửa ĐVT / biến thể / thành phần combo / công thức (api/pos/products/{id}/…) không chạm UpdatedAt của món →
    /// máy bán đồng bộ phần thay đổi (lọc theo UpdatedAt) bỏ qua món này, bán giá ĐVT cũ tới lần tải toàn bộ (6 giờ).
    /// Combo có món này làm thành phần cũng đánh dấu: đổi định lượng / cách giữ tồn của món thì combo trừ kho khác đi.
    /// </summary>
    static async Task TouchParentProductAsync(ActionExecutingContext context, Guid storeId)
    {
        var values = context.RouteData.Values;
        var raw = values.TryGetValue("productId", out var a) ? a
            : values.TryGetValue("comboProductId", out var b) ? b
            : context.HttpContext.Request.Path.StartsWithSegments("/api/pos/products")
              && values.TryGetValue("id", out var c) ? c : null;
        if (raw == null || !Guid.TryParse(raw.ToString(), out var productId)) return;
        var db = context.HttpContext.RequestServices.GetService<ZKTecoDbContext>();
        if (db == null) return;
        try
        {
            DateTime? now = DateTime.UtcNow;
            var ids = await db.PosProductComboLines.AsNoTracking()
                .Where(x => x.ComponentProductId == productId && x.StoreId == storeId && x.Deleted == null)
                .Select(x => x.ComboProductId).ToListAsync();
            ids.Add(productId);
            await db.PosProducts
                .Where(p => ids.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.UpdatedAt, now));
        }
        catch (Exception)
        {
            // Không làm hỏng thao tác đã thành công chỉ vì bước đánh dấu đồng bộ.
        }
    }
}

static class PosSyncEvents
{
    public static bool IsSuccess(IActionResult? result) => result switch
    {
        ObjectResult o => (o.StatusCode ?? 200) is >= 200 and < 300,
        StatusCodeResult s => s.StatusCode is >= 200 and < 300,
        EmptyResult => true,
        null => false,
        _ => true,
    };

    public static Guid StoreId(HttpContext http) =>
        Guid.TryParse(http.User.FindFirst(ClaimTypeNames.StoreId)?.Value, out var g) ? g : Guid.Empty;
}
