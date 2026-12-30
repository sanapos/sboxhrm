using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services.Shipping;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/shipping")]
[Authorize]
public class PosShippingController(
    PosShippingService shipping,
    IModulePermissionService permissionService,
    ZKTecoDbContext db,
    ILogger<PosShippingController> logger) : AuthenticatedControllerBase
{
    bool TryGetStoreId(out Guid storeId)
    {
        storeId = Guid.Empty;
        if (CurrentStoreId is { } sid && sid != Guid.Empty)
        {
            storeId = sid;
            return true;
        }
        return false;
    }

    const string OrderNotFound = "Không tìm thấy đơn hàng";

    /// <summary>
    /// Đơn thuộc cửa hàng VÀ chi nhánh người dùng được xem — người bị giới hạn chi nhánh không tạo / hủy / in
    /// vận đơn của chi nhánh khác bằng cách gửi thẳng id đơn (trước đây chỉ lọc theo cửa hàng).
    /// </summary>
    async Task<bool> OrdersInScopeAsync(Guid storeId, IReadOnlyCollection<Guid> orderIds, CancellationToken ct)
    {
        if (orderIds.Count == 0) return true;
        var ids = orderIds.Distinct().ToList();
        var found = await db.PosSaleOrders.AsNoTracking()
            .Where(o => ids.Contains(o.Id) && o.StoreId == storeId && o.Deleted == null)
            .ApplyBranchScope(HttpContext.BranchContext())
            .CountAsync(ct);
        return found == ids.Count;
    }

    Task<bool> OrderInScopeAsync(Guid storeId, Guid orderId, CancellationToken ct) =>
        OrdersInScopeAsync(storeId, [orderId], ct);

    [HttpGet("carriers")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public ActionResult<AppResponse<object>> ListCarriers()
    {
        var items = ShippingCarrierCodes.All.Select(c => new
        {
            code = c,
            name = ShippingCarrierCodes.DisplayName(c),
        });
        return Ok(AppResponse<object>.Success(items));
    }

    /// <summary>Danh sách hãng đã bật — dùng dropdown bán hàng / tạo vận đơn.</summary>
    [HttpGet("enabled")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListEnabled(CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var list = await shipping.ListSettingsAsync(storeId, ct);
        var items = list.Where(x => x.Enabled).Select(x => new
        {
            code = x.CarrierCode,
            name = x.DisplayName,
        });
        return Ok(AppResponse<object>.Success(items));
    }

    [HttpGet("settings")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ShippingCarrierSettingDto>>>> GetSettings(
        CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<ShippingCarrierSettingDto>>.Fail("Thiếu cửa hàng"));
        var list = await shipping.ListSettingsAsync(storeId, ct);
        // Mã bí mật webhook chỉ cho người sửa được cấu hình (thu ngân chỉ cần xem hãng đang bật).
        if (!await CanEditShippingSettingsAsync(ct))
            return Ok(AppResponse<List<ShippingCarrierSettingDto>>.Success(
                list.Select(x => x with { WebhookSecret = null, WebhookUrl = null }).ToList()));
        // Link webhook đầy đủ (kèm mã bí mật) — chủ shop dán vào trang quản lý của hãng.
        var baseUrl = $"{Request.Scheme}://{Request.Host}/api/webhooks/shipping";
        list = list.Select(x => string.IsNullOrWhiteSpace(x.WebhookSecret)
            ? x
            : x with
            {
                WebhookUrl = x.CarrierCode == ShippingCarrierCodes.ViettelPost
                    ? $"{baseUrl}/viettelpost"
                    : $"{baseUrl}/{x.CarrierCode.ToLowerInvariant()}?hash={x.WebhookSecret}",
            }).ToList();
        return Ok(AppResponse<List<ShippingCarrierSettingDto>>.Success(list));
    }

    async Task<bool> CanEditShippingSettingsAsync(CancellationToken ct)
    {
        if (IsAdmin) return true;
        if (await permissionService.HasPermissionAsync(
                CurrentUserId, CurrentUserRole, CurrentStoreId,
                "PosShipping", ModulePermissionAction.Edit, ct))
            return true;
        // Không cho «Sửa bán hàng» (thu ngân) đổi token hãng vận chuyển.
        return await permissionService.HasPermissionAsync(
            CurrentUserId, CurrentUserRole, CurrentStoreId,
            "SettingsHub", ModulePermissionAction.Edit, ct);
    }

    [HttpPut("settings")]
    public async Task<ActionResult<AppResponse<ShippingCarrierSettingDto>>> UpsertSettings(
        [FromBody] ShippingCarrierSettingUpsertRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingCarrierSettingDto>.Fail("Thiếu cửa hàng"));
        if (!await CanEditShippingSettingsAsync(ct))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<ShippingCarrierSettingDto>.Fail(
                    "Tài khoản không có quyền sửa cấu hình vận chuyển (cần Sửa Đơn vị giao hàng / POS / thiết lập)."));
        try
        {
            var dto = await shipping.UpsertAsync(storeId, req, CurrentUserEmail, ct);
            return Ok(AppResponse<ShippingCarrierSettingDto>.Success(dto));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Save shipping settings failed for store {StoreId}", storeId);
            return BadRequest(AppResponse<ShippingCarrierSettingDto>.Fail(UserErrorText.For(ex, "Máy chủ chưa lưu được thiết lập giao hàng. Thử lại sau ít phút.")));
        }
    }

    [HttpPost("quote")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ShippingQuoteResult>>> Quote(
        [FromBody] ShippingQuoteRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingQuoteResult>.Fail("Thiếu cửa hàng"));
        var result = await shipping.QuoteAsync(storeId, req, ct);
        return Ok(AppResponse<ShippingQuoteResult>.Success(result));
    }

    /// <summary>So sánh cước tất cả hãng đã bật + ước tính kiện từ sản phẩm.</summary>
    [HttpPost("compare")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ShippingCompareResult>>> Compare(
        [FromBody] ShippingCompareRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingCompareResult>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, req.OrderId, ct))
            return NotFound(AppResponse<ShippingCompareResult>.Fail(OrderNotFound));
        try
        {
            var result = await shipping.CompareForOrderAsync(storeId, req, ct);
            return Ok(AppResponse<ShippingCompareResult>.Success(result));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Compare shipping quotes failed for store {StoreId}", storeId);
            return BadRequest(AppResponse<ShippingCompareResult>.Fail(UserErrorText.For(ex, "Máy chủ chưa so được cước các hãng. Thử lại sau ít phút.")));
        }
    }

    [HttpGet("orders/{orderId:guid}/package")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ShippingPackageEstimate>>> EstimatePackage(
        Guid orderId,
        [FromQuery] int? weightGrams = null,
        [FromQuery] int? lengthCm = null,
        [FromQuery] int? widthCm = null,
        [FromQuery] int? heightCm = null,
        CancellationToken ct = default)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingPackageEstimate>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, orderId, ct))
            return NotFound(AppResponse<ShippingPackageEstimate>.Fail(OrderNotFound));
        var result = await shipping.EstimatePackageForOrderAsync(
            storeId, orderId, weightGrams, lengthCm, widthCm, heightCm, ct);
        return Ok(AppResponse<ShippingPackageEstimate>.Success(result));
    }

    [HttpPost("shipments")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<ShippingCreateResult>>> CreateShipment(
        [FromBody] ShippingCreateRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingCreateResult>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, req.OrderId, ct))
            return NotFound(AppResponse<ShippingCreateResult>.Fail(OrderNotFound));
        var result = await shipping.CreateForOrderAsync(storeId, req, CurrentUserEmail, ct);
        return Ok(AppResponse<ShippingCreateResult>.Success(result));
    }

    [HttpGet("viettelpost/addresses")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListViettelPostAddresses(
        [FromQuery] string level = "province",
        [FromQuery] int? parentId = null,
        CancellationToken ct = default)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var items = await shipping.ListViettelPostAddressesAsync(storeId, level, parentId, ct);
        return Ok(AppResponse<object>.Success(items));
    }

    [HttpGet("shipments/{orderId:guid}/label")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ShippingLabelResult>>> GetShipmentLabel(
        Guid orderId, [FromQuery] string? size, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingLabelResult>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, orderId, ct))
            return NotFound(AppResponse<ShippingLabelResult>.Fail(OrderNotFound));
        var result = await shipping.GetShipmentLabelAsync(storeId, orderId, ct, size);
        // Link nội bộ (nhãn GHTK) → tuyệt đối để máy bán mở trực tiếp.
        if (result.LabelUrl != null && result.LabelUrl.StartsWith('/'))
            result = result with { LabelUrl = $"{Request.Scheme}://{Request.Host}{result.LabelUrl}" };
        return Ok(AppResponse<ShippingLabelResult>.Success(result));
    }

    [HttpPost("shipments/{orderId:guid}/cancel")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ShippingCancelResult>>> CancelShipment(
        Guid orderId, [FromBody] CancelShipmentRequest? req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingCancelResult>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, orderId, ct))
            return NotFound(AppResponse<ShippingCancelResult>.Fail(OrderNotFound));
        var result = await shipping.CancelShipmentAsync(
            storeId, orderId, req?.Note, CurrentUserEmail, ct);
        return Ok(AppResponse<ShippingCancelResult>.Success(result));
    }

    /// <summary>Shop xác nhận đã nhận lại hàng hoàn → nhập kho lại, hủy đơn bán.</summary>
    [HttpPost("shipments/{orderId:guid}/confirm-return")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> ConfirmReturn(
        Guid orderId, [FromBody] ConfirmReturnRequest? req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, orderId, ct))
            return NotFound(AppResponse<object>.Fail(OrderNotFound));
        var (ok, msg) = await shipping.ConfirmReturnReceivedAsync(storeId, orderId, req?.Note, CurrentUserEmail, ct, req?.ReturnFee);
        return ok ? Ok(AppResponse<object>.Success(new { message = msg })) : BadRequest(AppResponse<object>.Fail(msg));
    }

    /// <summary>Đánh dấu hãng đã chuyển tiền COD (đối soát) cho các đơn.</summary>
    [HttpPost("cod-settle")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SettleCod(
        [FromBody] CodSettleRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (!await OrdersInScopeAsync(storeId, req.OrderIds ?? [], ct))
            return NotFound(AppResponse<object>.Fail("Có đơn không thuộc chi nhánh được xem — tải lại danh sách."));
        var (n, errors) = await shipping.SettleCodAsync(storeId, req.OrderIds ?? [], req.Settled, CurrentUserId, CurrentUserEmail, ct);
        if (n == 0 && errors.Count > 0)
            return BadRequest(AppResponse<object>.Fail(string.Join("; ", errors.Take(3))));
        return Ok(AppResponse<object>.Success(new { updated = n, errors }));
    }

    /// <summary>Hành trình vận đơn (nhật ký trạng thái) của một đơn.</summary>
    [HttpGet("shipments/{orderId:guid}/events")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ShipmentEvents(Guid orderId, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, orderId, ct))
            return NotFound(AppResponse<object>.Fail(OrderNotFound));
        var items = await shipping.ListEventsAsync(storeId, orderId, ct);
        return Ok(AppResponse<object>.Success(items));
    }

    /// <summary>PDF nhãn GHTK qua link có chữ ký (máy bán mở bằng trình duyệt, không cần đăng nhập).</summary>
    [HttpGet("label-file/{orderId:guid}")]
    [AllowAnonymous]
    public async Task<IActionResult> LabelFile(Guid orderId, [FromQuery] long exp, [FromQuery] string? sig,
        CancellationToken ct)
    {
        var (pdf, err) = await shipping.DownloadSignedLabelAsync(orderId, exp, sig, ct);
        if (pdf == null) return BadRequest(err ?? "Không tải được nhãn");
        return File(pdf, "application/pdf", $"nhan-van-don-{orderId:N}.pdf");
    }

    /// <summary>Báo cáo vận chuyển: theo hãng, giao thất bại, hoàn hàng, hủy vận đơn, COD, lãi/lỗ ship.</summary>
    [HttpGet("report")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ShippingReport>>> Report(
        [FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] string? carrier, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingReport>.Fail("Thiếu cửa hàng"));
        var report = await shipping.BuildReportAsync(storeId, from, to, carrier, ct, HttpContext.BranchContext());
        return Ok(AppResponse<ShippingReport>.Success(report));
    }

    [HttpGet("report/excel")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.Export)]
    public async Task<IActionResult> ReportExcel(
        [FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] string? carrier, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var r = await shipping.BuildReportAsync(storeId, from, to, carrier, ct, HttpContext.BranchContext());
        using var wb = new ClosedXML.Excel.XLWorkbook();

        // Kỳ + hãng đang lọc ghi vào đầu file (trước đây file không ghi kỳ / bộ lọc — mở ra không biết số của kỳ nào).
        var period = $"{r.FromUtc.AddHours(7):dd/MM/yyyy} - {r.ToUtc.AddHours(7).AddDays(-1):dd/MM/yyyy} (theo ngày tạo vận đơn)";
        var carrierLabel = string.IsNullOrWhiteSpace(carrier)
            ? null
            : $"Hãng: {ShippingCarrierCodes.DisplayName(ShippingCarrierCodes.Normalize(carrier))}";
        static ClosedXML.Excel.XLCellValue V(object? v) => ClosedXML.Excel.XLCellValue.FromObject(v);

        var sum = wb.AddWorksheet("Theo hang");
        string[] sh =
        [
            "Hãng", "Vận đơn", "Đã giao", "Đang xử lý", "Đơn giao thất bại", "Lượt thất bại", "Đang hoàn",
            "Đã hoàn", "Đã hủy", "Tỉ lệ thành công (%)", "TG giao TB (giờ)", "Phí thu khách",
            "Cước shop chịu", "Lãi/lỗ ship", "COD đã giao", "COD chưa đối soát",
        ];
        var sumMeta = ReportExcelMeta.FromUser(User, "BÁO CÁO VẬN CHUYỂN", period, carrierLabel,
            r.Truncated ? new[] { "Kỳ có hơn 5.000 vận đơn — chỉ tính 5.000 vận đơn mới nhất, hãy thu hẹp khoảng ngày." } : null,
            r.ByCarrier.Count);
        var (sumHeader, sumStart) = ReportExcelLayout.ApplyMeta(sum, sumMeta, sh.Length);
        ReportExcelLayout.ApplyHeaderRow(sum, sumHeader, sh);
        var row = sumStart;
        foreach (var c in r.ByCarrier.Append(r.Total))
        {
            object?[] v =
            [
                c.CarrierName, c.Shipments, c.Delivered, c.InProgress, c.FailedOrders, c.FailedAttempts,
                c.Returning, c.Returned, c.Cancelled, c.SuccessRate, c.AvgDeliveryHours, c.FeeCharged,
                c.CarrierCost, c.ShipProfit, c.CodDelivered, c.CodPending,
            ];
            for (var i = 0; i < v.Length; i++) sum.Cell(row, i + 1).Value = V(v[i]);
            row++;
        }
        sum.Row(row - 1).Style.Font.Bold = true;
        ReportExcelLayout.FinishSheet(sum, sumHeader);

        void Detail(string title, IReadOnlyList<ShippingReportRow> items)
        {
            var ws = wb.AddWorksheet(title);
            string[] h =
            [
                "Số HĐ", "Khách", "SĐT", "Hãng", "Mã vận đơn", "Gói", "Trạng thái", "Tạo vận đơn (UTC+7)",
                "Cập nhật", "Đã giao lúc", "Lần thất bại", "Lý do", "Hoàn về lúc", "Shop nhận hoàn",
                "Hủy lúc", "Phí thu khách", "Cước hãng", "Cước hoàn", "Người trả cước", "COD", "Đối soát COD",
            ];
            for (var i = 0; i < h.Length; i++) ws.Cell(1, i + 1).Value = h[i];
            var rr = 2;
            static object? L(DateTime? d) => d?.AddHours(7);
            foreach (var x in items)
            {
                object?[] v =
                [
                    x.OrderNo, x.CustomerName, x.Phone, x.CarrierName, x.TrackingCode, x.ServiceName, x.StatusLabel,
                    L(x.ShippedAt), L(x.StatusAt), L(x.DeliveredAt), x.FailCount, x.Reason, L(x.ReturnedAt),
                    L(x.ReturnReceivedAt), L(x.CancelledAt), x.DeliveryFee, x.CarrierFee, x.ReturnFee, x.FeePayer, x.CodAmount,
                    x.CodSettledAt == null ? "Chưa" : "Đã đối soát",
                ];
                for (var i = 0; i < v.Length; i++)
                {
                    var cell = ws.Cell(rr, i + 1);
                    cell.Value = V(v[i]);
                    // Ngày giờ hiện đúng dạng VN (không để Excel hiện số sê-ri).
                    if (v[i] is DateTime) cell.Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                }
                rr++;
            }
            if (items.Count > 0)
            {
                // Dòng tổng cho các cột tiền (như màn hình tính tổng khi bấm chip).
                ws.Cell(rr, 1).Value = "TỔNG CỘNG";
                ws.Cell(rr, 16).Value = items.Sum(x => x.DeliveryFee);
                ws.Cell(rr, 17).Value = items.Sum(x => x.CarrierFee ?? 0);
                ws.Cell(rr, 18).Value = items.Sum(x => x.ReturnFee ?? 0);
                ws.Cell(rr, 20).Value = items.Sum(x => x.CodAmount);
                ws.Row(rr).Style.Font.Bold = true;
            }
            ws.SheetView.FreezeRows(1);
            ReportExcelLayout.FinishSheet(ws, 1);
        }

        Detail("Giao that bai", r.Failed);
        Detail("Hoan hang", r.Returns);
        Detail("Huy van don", r.Cancelled);
        Detail("Doi soat COD", r.Cod);
        Detail("Van don treo", r.Stale);
        Detail("Chua tao van don", r.Unshipped);
        Detail("Tat ca van don", r.All);

        using var stream = new MemoryStream();
        wb.SaveAs(stream);
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"POS_VanChuyen_{DateTime.Now:yyyyMMdd}.xlsx");
    }

    [HttpPost("shipments/{orderId:guid}/sync-tracking")]
    [RequireModulePermission("PosShipping", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ShippingTrackingResult>>> SyncTracking(
        Guid orderId, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<ShippingTrackingResult>.Fail("Thiếu cửa hàng"));
        if (!await OrderInScopeAsync(storeId, orderId, ct))
            return NotFound(AppResponse<ShippingTrackingResult>.Fail(OrderNotFound));
        var result = await shipping.SyncTrackingAsync(storeId, orderId, CurrentUserEmail, ct);
        return Ok(AppResponse<ShippingTrackingResult>.Success(result));
    }
}

public record CancelShipmentRequest(string? Note);

public record ConfirmReturnRequest(string? Note, decimal? ReturnFee = null);

public record CodSettleRequest(List<Guid> OrderIds, bool Settled = true);
