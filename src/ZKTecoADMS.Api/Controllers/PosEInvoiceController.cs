using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services.EInvoice;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/einvoice")]
[Authorize]
public class PosEInvoiceController(
    ZKTecoDbContext db,
    PosEInvoiceService eInvoice,
    ILogger<PosEInvoiceController> logger) : AuthenticatedControllerBase
{
    public record EInvoiceSettingsDto(
        bool Enabled,
        string Provider,
        string ApiBaseUrl,
        string Username,
        bool HasPassword,
        string SupplierTaxCode,
        string TemplateCode,
        string InvoiceSeries,
        string InvoiceType,
        bool AskAtCheckout,
        bool DefaultIssueAtCheckout,
        string TaxMode,
        decimal DefaultTaxPercent,
        string AppId,
        string ServiceAccount,
        bool HasServicePassword,
        int SignType,
        string PortalUrl,
        bool PrintQrOnReceipt,
        decimal? SurchargeTaxPercent,
        decimal? DeliveryFeeTaxPercent);

    static EInvoiceSettingsDto ToDto(PosEInvoiceSetting s) => new(
        s.Enabled,
        s.Provider,
        s.ApiBaseUrl,
        s.Username,
        !string.IsNullOrEmpty(s.Password),
        s.SupplierTaxCode,
        s.TemplateCode,
        s.InvoiceSeries,
        s.InvoiceType,
        s.AskAtCheckout,
        s.DefaultIssueAtCheckout,
        s.TaxMode,
        s.DefaultTaxPercent,
        s.AppId,
        s.ServiceAccount,
        !string.IsNullOrEmpty(s.ServicePassword),
        s.SignType,
        s.PortalUrl,
        s.PrintQrOnReceipt,
        s.SurchargeTaxPercent,
        s.DeliveryFeeTaxPercent);

    static bool TryGetProp(JsonElement root, string name, out JsonElement p)
    {
        if (root.ValueKind != JsonValueKind.Object)
        {
            p = default;
            return false;
        }
        if (root.TryGetProperty(name, out p)) return true;
        foreach (var prop in root.EnumerateObject())
        {
            if (string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase))
            {
                p = prop.Value;
                return true;
            }
        }
        p = default;
        return false;
    }

    static string? JsonStr(JsonElement root, string name)
    {
        if (!TryGetProp(root, name, out var p)) return null;
        return p.ValueKind switch
        {
            JsonValueKind.String => p.GetString(),
            JsonValueKind.Number => p.ToString(),
            JsonValueKind.True => "true",
            JsonValueKind.False => "false",
            JsonValueKind.Null => null,
            _ => p.ToString(),
        };
    }

    static bool JsonBool(JsonElement root, string name, bool fallback = false)
    {
        if (!TryGetProp(root, name, out var p)) return fallback;
        return p.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            JsonValueKind.String => bool.TryParse(p.GetString(), out var b) && b,
            _ => fallback,
        };
    }

    static decimal JsonDec(JsonElement root, string name, decimal fallback = 0)
    {
        if (!TryGetProp(root, name, out var p)) return fallback;
        if (p.ValueKind == JsonValueKind.Number && p.TryGetDecimal(out var d)) return d;
        if (p.ValueKind == JsonValueKind.String &&
            decimal.TryParse(p.GetString(), System.Globalization.NumberStyles.Any,
                System.Globalization.CultureInfo.InvariantCulture, out var s))
            return s;
        return fallback;
    }

    static decimal? JsonDecOrNull(JsonElement root, string name)
    {
        if (!TryGetProp(root, name, out var p) || p.ValueKind == JsonValueKind.Null) return null;
        if (p.ValueKind == JsonValueKind.String && string.IsNullOrWhiteSpace(p.GetString())) return null;
        return JsonDec(root, name, decimal.MinValue) is var d && d != decimal.MinValue ? d : null;
    }

    async Task<string> ReadBodyRawAsync()
    {
        Request.EnableBuffering();
        if (Request.Body.CanSeek)
            Request.Body.Position = 0;
        using var reader = new StreamReader(Request.Body, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
        var raw = await reader.ReadToEndAsync();
        if (Request.Body.CanSeek)
            Request.Body.Position = 0;
        return raw ?? "";
    }

    [HttpGet("settings")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<EInvoiceSettingsDto>>> GetSettings()
    {
        var s = await eInvoice.GetOrCreateSettingsAsync(RequiredStoreId);
        return Ok(AppResponse<EInvoiceSettingsDto>.Success(ToDto(s)));
    }

    /// <summary>Lưu cấu hình HĐĐT. PUT + POST (một số client/proxy không gửi body đúng với PUT).</summary>
    [HttpPut("settings")]
    [HttpPost("settings")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<EInvoiceSettingsDto>>> SaveSettings()
    {
        var raw = await ReadBodyRawAsync();
        if (string.IsNullOrWhiteSpace(raw) || raw.Trim() is "{}" or "null")
        {
            logger.LogWarning("EInvoice save empty body store={StoreId} method={Method} len={Len}",
                RequiredStoreId, Request.Method, raw?.Length ?? 0);
            return BadRequest(AppResponse<EInvoiceSettingsDto>.Fail(
                "Body cấu hình HĐĐT trống — không lưu. Thử lại hoặc cập nhật app."));
        }

        JsonElement body;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            body = doc.RootElement.Clone();
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "EInvoice save invalid JSON store={StoreId}", RequiredStoreId);
            return BadRequest(AppResponse<EInvoiceSettingsDto>.Fail("JSON cấu hình HĐĐT không hợp lệ"));
        }

        // Khóa app không gửi (app cũ / màn chỉ sửa một phần) → giữ giá trị đang lưu. Trước đây thiếu khóa là
        // ghi đè mặc định: tắt HĐĐT, bật lại «hỏi khi thanh toán» / «in QR», xóa link tra cứu / AppId.
        var current = await eInvoice.GetOrCreateSettingsAsync(RequiredStoreId);
        string Str(string key, string stored) =>
            TryGetProp(body, key, out var p) && p.ValueKind != JsonValueKind.Null ? JsonStr(body, key) ?? "" : stored ?? "";
        var incoming = new PosEInvoiceSetting
        {
            Enabled = JsonBool(body, "enabled", current.Enabled),
            Provider = Str("provider", current.Provider),
            ApiBaseUrl = Str("apiBaseUrl", current.ApiBaseUrl),
            Username = Str("username", current.Username),
            SupplierTaxCode = Str("supplierTaxCode", current.SupplierTaxCode),
            TemplateCode = Str("templateCode", current.TemplateCode),
            InvoiceSeries = Str("invoiceSeries", current.InvoiceSeries),
            InvoiceType = Str("invoiceType", current.InvoiceType),
            AskAtCheckout = JsonBool(body, "askAtCheckout", current.AskAtCheckout),
            DefaultIssueAtCheckout = JsonBool(body, "defaultIssueAtCheckout", current.DefaultIssueAtCheckout),
            TaxMode = Str("taxMode", current.TaxMode),
            DefaultTaxPercent = JsonDec(body, "defaultTaxPercent", current.DefaultTaxPercent),
            AppId = Str("appId", current.AppId),
            ServiceAccount = Str("serviceAccount", current.ServiceAccount),
            SignType = (int)JsonDec(body, "signType", current.SignType),
            PortalUrl = Str("portalUrl", current.PortalUrl),
            PrintQrOnReceipt = JsonBool(body, "printQrOnReceipt", current.PrintQrOnReceipt),
            // null = theo thuế suất hàng hóa; thiếu khóa = giữ nguyên.
            SurchargeTaxPercent = TryGetProp(body, "surchargeTaxPercent", out _)
                ? JsonDecOrNull(body, "surchargeTaxPercent")
                : current.SurchargeTaxPercent,
            DeliveryFeeTaxPercent = TryGetProp(body, "deliveryFeeTaxPercent", out _)
                ? JsonDecOrNull(body, "deliveryFeeTaxPercent")
                : current.DeliveryFeeTaxPercent,
        };

        logger.LogInformation(
            "EInvoice save store={StoreId} provider={Provider} template={Template} series={Series} user={User} tax={Tax}",
            RequiredStoreId, incoming.Provider, incoming.TemplateCode, incoming.InvoiceSeries,
            incoming.Username, incoming.SupplierTaxCode);

        try
        {
            await eInvoice.SaveSettingsAsync(
                RequiredStoreId, incoming, JsonStr(body, "password"), JsonStr(body, "servicePassword"));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<EInvoiceSettingsDto>.Fail(ex.Message));
        }

        // Đọc lại không cache tracker — xác nhận đã ghi DB.
        var s = await db.PosEInvoiceSettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == RequiredStoreId && x.Deleted == null);
        if (s == null)
            return BadRequest(AppResponse<EInvoiceSettingsDto>.Fail("Không đọc lại được cấu hình sau khi lưu"));

        var sentTemplate = (incoming.TemplateCode ?? "").Trim();
        if (!string.IsNullOrWhiteSpace(sentTemplate) &&
            !string.Equals(s.TemplateCode, sentTemplate, StringComparison.Ordinal))
        {
            logger.LogError(
                "EInvoice save mismatch store={StoreId} sentTemplate={Sent} dbTemplate={Db}",
                RequiredStoreId, sentTemplate, s.TemplateCode);
            return BadRequest(AppResponse<EInvoiceSettingsDto>.Fail(
                $"Lưu HĐĐT không ghi được DB (gửi mẫu «{sentTemplate}», DB vẫn «{s.TemplateCode}»)."));
        }

        return Ok(AppResponse<EInvoiceSettingsDto>.Success(ToDto(s)));
    }

    [HttpPost("test")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> Test()
    {
        var (ok, message) = await eInvoice.TestConnectionAsync(RequiredStoreId);
        return ok
            ? Ok(AppResponse<object>.Success(new { message }))
            : BadRequest(AppResponse<object>.Fail(message));
    }

    public record IssueEInvoiceDto(
        string? Name,
        string? TaxCode,
        string? CompanyName,
        string? Address,
        string? Email,
        string? Phone);

    [HttpPost("issue/{orderId:guid}")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> Issue(
        Guid orderId, [FromBody] IssueEInvoiceDto? buyer = null)
    {
        var order = await FindCompletedOrderAsync(orderId);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        if (order.Status != PosSaleOrderStatus.Completed)
            return BadRequest(AppResponse<object>.Fail("Chỉ xuất HĐĐT cho đơn đã thanh toán"));
        if (await FullyReturnedAsync(order))
            return BadRequest(AppResponse<object>.Fail("Đơn đã trả hết hàng — không có hàng hóa để xuất HĐĐT"));

        EInvoiceBuyerInput? input = null;
        if (buyer != null &&
            (!string.IsNullOrWhiteSpace(buyer.Name) ||
             !string.IsNullOrWhiteSpace(buyer.TaxCode) ||
             !string.IsNullOrWhiteSpace(buyer.CompanyName)))
        {
            input = new EInvoiceBuyerInput(
                buyer.Name, buyer.TaxCode, buyer.CompanyName, buyer.Address, buyer.Email, buyer.Phone);
        }

        try
        {
            await eInvoice.IssueNowAsync(order, input ?? ToBuyer(buyer));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
        await db.Entry(order).ReloadAsync();
        return Ok(AppResponse<object>.Success(PosEInvoiceService.Snapshot(order)));
    }

    /// <summary>
    /// Đơn của cửa hàng VÀ thuộc chi nhánh người dùng được xem — người bị giới hạn chi nhánh không xuất / hủy /
    /// thay / gửi mail / xem HĐĐT của chi nhánh khác bằng id đơn (trước đây chỉ lọc theo cửa hàng).
    /// </summary>
    /// <summary>Mọi dòng đã trả hết (theo dòng đơn) — trước đây vẫn xuất HĐĐT với mọi món 0đ.</summary>
    async Task<bool> FullyReturnedAsync(PosSaleOrder order)
    {
        var sold = (order.Lines ?? []).Where(l => l.Deleted == null && l.Qty > 0).ToList();
        if (sold.Count == 0) return false;
        var returned = await db.PosSaleReturnLines.AsNoTracking()
            .Where(r => r.StoreId == order.StoreId && r.SaleOrderId == order.Id && r.Deleted == null && r.Qty > 0)
            .GroupBy(r => r.SaleOrderLineId)
            .Select(g => new { g.Key, Qty = g.Sum(x => x.Qty) })
            .ToDictionaryAsync(x => x.Key, x => x.Qty);
        return returned.Count > 0 && sold.All(l => returned.GetValueOrDefault(l.Id) >= l.Qty);
    }

    async Task<PosSaleOrder?> FindCompletedOrderAsync(Guid orderId)
    {
        var storeId = RequiredStoreId;
        // AsTracking: phát hành / hủy / thay ghi trạng thái, số HĐ, uuid vào đơn — DbContext mặc định NoTracking nên
        // trước đây mọi thay đổi bị bỏ âm thầm: đơn vẫn «Chưa xuất», bấm lại sinh uuid mới → hãng phát hành HĐ thứ hai.
        return await db.PosSaleOrders.AsTracking()
            .Include(o => o.Lines)
            .Where(o => o.Id == orderId && o.StoreId == storeId && o.Deleted == null)
            .ApplyBranchScope(HttpContext.BranchContext())
            .FirstOrDefaultAsync();
    }

    [HttpPost("draft/{orderId:guid}")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> SaveDraft(
        Guid orderId, [FromBody] IssueEInvoiceDto? buyer = null)
    {
        var order = await FindCompletedOrderAsync(orderId);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        if (order.Status != PosSaleOrderStatus.Completed)
            return BadRequest(AppResponse<object>.Fail("Chỉ xuất nháp HĐĐT cho đơn đã thanh toán"));
        try
        {
            await eInvoice.SaveDraftAsync(order, ToBuyer(buyer));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
        await db.Entry(order).ReloadAsync();
        return Ok(AppResponse<object>.Success(PosEInvoiceService.Snapshot(order)));
    }

    public record CancelEInvoiceDto(string? Reason, string? AgreementDesc);

    [HttpPost("cancel/{orderId:guid}")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> Cancel(
        Guid orderId, [FromBody] CancelEInvoiceDto? body = null)
    {
        var order = await FindCompletedOrderAsync(orderId);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        try
        {
            await eInvoice.CancelAsync(order, body?.Reason, body?.AgreementDesc);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
        await db.Entry(order).ReloadAsync();
        return Ok(AppResponse<object>.Success(PosEInvoiceService.Snapshot(order)));
    }

    public record ReplaceEInvoiceDto(
        string? Reason,
        string? Name,
        string? TaxCode,
        string? CompanyName,
        string? Address,
        string? Email,
        string? Phone);

    [HttpPost("replace/{orderId:guid}")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> Replace(
        Guid orderId, [FromBody] ReplaceEInvoiceDto? body = null)
    {
        var order = await FindCompletedOrderAsync(orderId);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        if (order.Status != PosSaleOrderStatus.Completed)
            return BadRequest(AppResponse<object>.Fail("Chỉ thay thế HĐĐT cho đơn đã thanh toán"));
        if (await FullyReturnedAsync(order))
            return BadRequest(AppResponse<object>.Fail("Đơn đã trả hết hàng — hủy HĐĐT thay vì thay thế"));
        EInvoiceBuyerInput? buyer = null;
        if (body != null &&
            (!string.IsNullOrWhiteSpace(body.Name) ||
             !string.IsNullOrWhiteSpace(body.TaxCode) ||
             !string.IsNullOrWhiteSpace(body.CompanyName)))
        {
            buyer = new EInvoiceBuyerInput(
                body.Name, body.TaxCode, body.CompanyName, body.Address, body.Email, body.Phone);
        }
        try
        {
            await eInvoice.ReplaceAsync(order, body?.Reason, buyer);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
        await db.Entry(order).ReloadAsync();
        return Ok(AppResponse<object>.Success(PosEInvoiceService.Snapshot(order)));
    }

    public record SendEInvoiceEmailDto(string? Email);

    [HttpPost("email/{orderId:guid}")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> SendEmail(
        Guid orderId, [FromBody] SendEInvoiceEmailDto? body = null)
    {
        var order = await FindCompletedOrderAsync(orderId);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        try
        {
            await eInvoice.SendEmailAsync(order, body?.Email);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
        await db.Entry(order).ReloadAsync();
        return Ok(AppResponse<object>.Success(PosEInvoiceService.Snapshot(order)));
    }

    [HttpPost("sync/{orderId:guid}")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> Sync(Guid orderId)
    {
        var order = await FindCompletedOrderAsync(orderId);
        if (order == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy đơn hàng"));
        try
        {
            await eInvoice.SyncAsync(order);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
        await db.Entry(order).ReloadAsync();
        return Ok(AppResponse<object>.Success(PosEInvoiceService.Snapshot(order)));
    }

    static EInvoiceBuyerInput? ToBuyer(IssueEInvoiceDto? buyer)
    {
        if (buyer == null) return null;
        if (string.IsNullOrWhiteSpace(buyer.Name) &&
            string.IsNullOrWhiteSpace(buyer.TaxCode) &&
            string.IsNullOrWhiteSpace(buyer.CompanyName) &&
            string.IsNullOrWhiteSpace(buyer.Email))
            return null;
        return new EInvoiceBuyerInput(
            buyer.Name, buyer.TaxCode, buyer.CompanyName, buyer.Address, buyer.Email, buyer.Phone);
    }

    [HttpGet("invoices")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> List(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? status = null,
        [FromQuery] string? q = null,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var (fromUtc, toUtc) = Range(from, to);
        var data = await eInvoice.ListAsync(RequiredStoreId, fromUtc, toUtc, status, q, page, pageSize,
            bctx: HttpContext.BranchContext());
        return Ok(AppResponse<object>.Success(data));
    }

    /// <summary>
    /// Khoảng ngày của báo cáo. Máy gửi giờ địa phương Việt Nam KHÔNG kèm múi giờ (vd 2026-10-01T00:00:00) →
    /// đổi sang UTC (trừ 7h). Trước đây coi như UTC → lệch 7 giờ: mất đơn 0h–7h ngày đầu, thừa đơn 0h–7h ngày sau cuối kỳ.
    /// Giá trị có hậu tố Z / offset giữ nguyên.
    /// </summary>
    internal static (DateTime From, DateTime To) Range(DateTime? from, DateTime? to)
    {
        static DateTime ToUtc(DateTime v) => v.Kind == DateTimeKind.Utc
            ? v
            : DateTime.SpecifyKind(v.AddHours(-7), DateTimeKind.Utc);
        var todayVn = DateTime.SpecifyKind(DateTime.UtcNow.AddHours(7).Date, DateTimeKind.Unspecified);
        var f = from.HasValue ? ToUtc(from.Value) : ToUtc(todayVn.AddDays(-29));
        var t = to.HasValue ? ToUtc(to.Value) : ToUtc(todayVn.AddDays(1));
        return (f, t);
    }

    /// <summary>Link trang quản lý / tra cứu của hãng + khả năng theo hãng.</summary>
    [HttpGet("portal")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Portal()
    {
        var s = await eInvoice.GetOrCreateSettingsAsync(RequiredStoreId);
        return Ok(AppResponse<object>.Success(eInvoice.PortalInfo(s)));
    }

    /// <summary>Xem lại hóa đơn: PDF (base64) / link / html từ hãng.</summary>
    [HttpGet("view/{orderId:guid}")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<EInvoiceView>>> View(Guid orderId)
    {
        var order = await FindCompletedOrderAsync(orderId);
        if (order == null)
            return NotFound(AppResponse<EInvoiceView>.Fail("Không tìm thấy đơn hàng"));
        try
        {
            return Ok(AppResponse<EInvoiceView>.Success(await eInvoice.GetViewAsync(order)));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<EInvoiceView>.Fail(ex.Message));
        }
    }

    /// <summary>Tải danh sách hóa đơn trực tiếp từ hãng + đối chiếu với đơn POS.</summary>
    [HttpGet("provider-invoices")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ProviderInvoices(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var (f, t) = Range(from, to);
        try
        {
            return Ok(AppResponse<object>.Success(
                await eInvoice.ProviderListAsync(RequiredStoreId, f, t, page, pageSize)));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
    }

    /// <summary>Đồng bộ hàng loạt trạng thái HĐ POS trong khoảng ngày.</summary>
    [HttpPost("sync-range")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<object>>> SyncRange(
        [FromQuery] DateTime? from = null, [FromQuery] DateTime? to = null)
    {
        var (f, t) = Range(from, to);
        try
        {
            return Ok(AppResponse<object>.Success(
                await eInvoice.SyncRangeAsync(RequiredStoreId, f, t, bctx: HttpContext.BranchContext())));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
    }

    /// <summary>Báo cáo HĐĐT theo ngày / theo hãng / tỷ lệ phủ doanh thu.</summary>
    [HttpGet("report")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Report(
        [FromQuery] DateTime? from = null, [FromQuery] DateTime? to = null)
    {
        var (f, t) = Range(from, to);
        return Ok(AppResponse<object>.Success(await eInvoice.ReportAsync(RequiredStoreId, f, t, bctx: HttpContext.BranchContext())));
    }

    [HttpGet("summary")]
    [RequireModulePermission("PosEInvoice", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Summary(
        [FromQuery] DateTime? from = null, [FromQuery] DateTime? to = null)
    {
        var (fromUtc, toUtc) = Range(from, to);
        var data = await eInvoice.SummaryAsync(RequiredStoreId, fromUtc, toUtc, bctx: HttpContext.BranchContext());
        return Ok(AppResponse<object>.Success(data));
    }
}
