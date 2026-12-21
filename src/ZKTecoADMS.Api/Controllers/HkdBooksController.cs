using System.Globalization;
using ClosedXML.Excel;
using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Hkd;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Sổ sách kế toán hộ kinh doanh (TT 152/2025/TT-BTC) —
/// Phase 1: S1a/S2a/S2e · Phase 2: S2b/S2c/S2d (nhóm 3).
/// </summary>
[ApiController]
[Route("api/hkd")]
[Authorize]
public partial class HkdBooksController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    private static readonly string[] HkdSettingKeys =
    [
        "hkd_tax_group",
        "hkd_tax_code",
        "hkd_business_name",
        "hkd_industry",
        "hkd_vat_percent",
        "hkd_pit_percent",
    ];

    [HttpGet("settings")]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.View)]
    public async Task<IActionResult> GetSettings()
    {
        var storeId = CurrentStoreId;
        if (!storeId.HasValue)
            return Ok(AppResponse<object>.Success(DefaultSettings()));

        var settings = await dbContext.AppSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId.Value && HkdSettingKeys.Contains(s.Key))
            .ToListAsync();
        var map = settings
            .Where(s => s.Value != null)
            .ToDictionary(s => s.Key, s => s.Value!);
        return Ok(AppResponse<object>.Success(MapSettings(map)));
    }

    [HttpPut("settings")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.Edit)]
    public async Task<IActionResult> UpdateSettings([FromBody] UpdateHkdSettingsRequest request)
    {
        var storeId = CurrentStoreId;
        if (!storeId.HasValue)
            return BadRequest(AppResponse<object>.Fail("Yêu cầu đăng nhập theo cửa hàng"));

        var group = Math.Clamp(request.TaxGroup ?? 2, 1, 3);
        await UpsertAsync(storeId.Value, "hkd_tax_group", group.ToString(), "Nhóm thuế HKD (1/2/3)");
        await UpsertAsync(storeId.Value, "hkd_tax_code",
            (request.TaxCode ?? "").Trim(), "Mã số thuế hộ kinh doanh");
        await UpsertAsync(storeId.Value, "hkd_business_name",
            (request.BusinessName ?? "").Trim(), "Tên hộ kinh doanh");
        await UpsertAsync(storeId.Value, "hkd_industry",
            (request.Industry ?? "").Trim(), "Ngành nghề kinh doanh");
        await UpsertAsync(storeId.Value, "hkd_vat_percent",
            (request.VatPercent ?? 0).ToString(CultureInfo.InvariantCulture),
            "Tỷ lệ % thuế GTGT trên doanh thu (nhóm 2/3)");
        await UpsertAsync(storeId.Value, "hkd_pit_percent",
            (request.PitPercent ?? 0).ToString(CultureInfo.InvariantCulture),
            "Tỷ lệ % thuế TNCN (nhóm 2: trên DT; nhóm 3: trên thu nhập)");

        await dbContext.SaveChangesAsync();
        return await GetSettings();
    }

    /// <summary>Xem sổ trên màn hình (JSON) — không cần tải Excel.</summary>
    [HttpGet("preview")]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.View)]
    public Task<IActionResult> PreviewBookAlias(
        [FromQuery] string book = "S2a",
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? basis = null)
        => PreviewBook(book, from, to, basis);

    [HttpGet("books/preview")]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.View)]
    public async Task<IActionResult> PreviewBook(
        [FromQuery] string book = "S2a",
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? basis = null)
    {
        var storeId = RequiredStoreId;
        var byInvoice = IsInvoiceBasis(basis);
        var (fromDt, toDt, periodLabel) = ResolvePeriod(from, to, byInvoice);
        var profile = await LoadProfileAsync(storeId);
        var bookCode = NormalizePreviewBook(book);

        HkdBookPreviewDto dto = bookCode switch
        {
            "S2c" => await PreviewS2cAsync(storeId, fromDt, toDt, profile, periodLabel, byInvoice),
            "S2d" => await PreviewS2dAsync(storeId, fromDt, toDt, profile, periodLabel),
            "S2e" => await PreviewS2eAsync(storeId, fromDt, toDt, profile, periodLabel),
            _ => await PreviewRevenueAsync(storeId, bookCode, fromDt, toDt, profile, periodLabel, byInvoice),
        };
        return Ok(AppResponse<HkdBookPreviewDto>.Success(dto));
    }

    /// <summary>Xuất sổ doanh thu S1a-HKD hoặc S2a-HKD từ đơn bán POS hoàn thành.</summary>
    [HttpGet("books/revenue/export/excel")]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportRevenueBook(
        [FromQuery] string book = "S1a",
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? basis = null)
    {
        var storeId = RequiredStoreId;
        var bookCode = NormalizeRevenueBook(book);
        var byInvoice = IsInvoiceBasis(basis);
        var (fromDt, toDt, periodLabel) = ResolvePeriod(from, to, byInvoice);
        var profile = await LoadProfileAsync(storeId);

        var orders = await LoadCompletedOrdersAsync(storeId, fromDt, toDt, byInvoice);

        using var workbook = new XLWorkbook();
        switch (bookCode)
        {
            case "S2a":
                WriteS2a(workbook, orders, profile, periodLabel);
                break;
            case "S2b":
                WriteS2b(workbook, orders, profile, periodLabel);
                break;
            default:
                WriteS1a(workbook, orders, profile, periodLabel);
                break;
        }

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        var fileName = $"SoDoanhThu_{bookCode}-HKD_{fromDt:yyyyMMdd}_{toDt.AddDays(-1):yyyyMMdd}.xlsx";
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            fileName);
    }

    /// <summary>Xuất sổ chi tiết doanh thu, chi phí S2c-HKD (nhóm 3 — TNCN trên thu nhập).</summary>
    [HttpGet("books/income-expense/export/excel")]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportIncomeExpenseBook(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? basis = null)
    {
        var storeId = RequiredStoreId;
        var byInvoice = IsInvoiceBasis(basis);
        var (fromDt, toDt, periodLabel) = ResolvePeriod(from, to, byInvoice);
        var profile = await LoadProfileAsync(storeId);

        var orders = await LoadCompletedOrdersAsync(storeId, fromDt, toDt, byInvoice);

        var expenses = await CashInPeriod(dbContext.CashTransactions.AsNoTracking(), fromDt, toDt)
            .Include(t => t.Category)
            .Where(t => t.StoreId == storeId
                        && t.Deleted == null
                        && t.Status == CashTransactionStatus.Completed
                        && t.Type == CashTransactionType.Expense
                        && !NonCostCashCategories.Contains(t.Category.Name)
)
            .OrderBy(t => t.TransactionDate)
            .ThenBy(t => t.TransactionCode)
            .ToListAsync();

        var receipts = await dbContext.PosStockReceipts.AsNoTracking()
            .Include(r => r.Supplier)
            .Where(r => r.StoreId == storeId
                        && r.Deleted == null
                        && r.Status == PosPurchaseReceiptStatus.Completed
                        && ((r.ImportDate ?? r.CreatedAt) >= fromDt)
                        && ((r.ImportDate ?? r.CreatedAt) < toDt))
            .OrderBy(r => r.ImportDate ?? r.CreatedAt)
            .ToListAsync();
        var purchaseReturns = await PurchaseReturnsQuery(storeId, fromDt, toDt)
            .Include(r => r.Supplier)
            .OrderBy(r => r.ReturnDate ?? r.CreatedAt)
            .ToListAsync();

        using var workbook = new XLWorkbook();
        WriteS2c(workbook, orders, expenses, receipts, purchaseReturns, profile, periodLabel);

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        var fileName = $"SoDoanhThuChiPhi_S2c-HKD_{fromDt:yyyyMMdd}_{toDt.AddDays(-1):yyyyMMdd}.xlsx";
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            fileName);
    }

    /// <summary>Xuất sổ chi tiết hàng hóa S2d-HKD từ thẻ kho.</summary>
    [HttpGet("books/inventory/export/excel")]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportInventoryBook(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null)
    {
        var storeId = RequiredStoreId;
        var (fromDt, toDt, periodLabel) = ResolvePeriod(from, to);
        var profile = await LoadProfileAsync(storeId);

        var products = await dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId
                        && p.Deleted == null
                        && p.IsActive
                        && p.ProductType != PosProductType.Service)
            .Select(p => new
            {
                p.Id,
                p.ProductCode,
                p.Name,
                p.BaseUnitName,
                p.CostPrice,
                p.OnHandQty,
            })
            .ToListAsync();

        var productIds = products.Select(p => p.Id).ToList();

        var openingRows = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId
                        && productIds.Contains(t.ProductId)
                        && t.Deleted == null
                        && t.CreatedAt < fromDt)
            .GroupBy(t => t.ProductId)
            .Select(g => new
            {
                ProductId = g.Key,
                Qty = g.Sum(x => x.QtyChange),
                CostedValue = g.Sum(x => x.UnitCost != null ? x.QtyChange * x.UnitCost.Value : 0),
                UncostedQty = g.Sum(x => x.UnitCost == null ? x.QtyChange : 0),
            })
            .ToListAsync();
        var openingByProduct = openingRows.ToDictionary(x => x.ProductId, x => x.Qty);
        var currentCostById = products.ToDictionary(p => p.Id, p => p.CostPrice);
        var openingCostByProduct = openingRows.ToDictionary(x => x.ProductId,
            x => OpeningUnitCost(x.Qty, x.CostedValue, x.UncostedQty, currentCostById.GetValueOrDefault(x.ProductId)));

        var periodTxs = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId
                        && productIds.Contains(t.ProductId)
                        && t.Deleted == null
                        && t.CreatedAt >= fromDt
                        && t.CreatedAt < toDt)
            .OrderBy(t => t.ProductId)
            .ThenBy(t => t.CreatedAt)
            .ToListAsync();

        var productMap = products.ToDictionary(p => p.Id);
        using var workbook = new XLWorkbook();
        WriteS2d(
            workbook,
            productMap.ToDictionary(
                kv => kv.Key,
                kv => new S2dProduct(
                    kv.Value.ProductCode,
                    kv.Value.Name,
                    string.IsNullOrWhiteSpace(kv.Value.BaseUnitName) ? "Cái" : kv.Value.BaseUnitName,
                    openingCostByProduct.TryGetValue(kv.Value.Id, out var oc) ? oc : kv.Value.CostPrice,
                    openingByProduct.GetValueOrDefault(kv.Value.Id))),
            periodTxs,
            profile,
            periodLabel);

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        var fileName = $"SoChiTietHangHoa_S2d-HKD_{fromDt:yyyyMMdd}_{toDt.AddDays(-1):yyyyMMdd}.xlsx";
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            fileName);
    }

    /// <summary>Xuất sổ chi tiết tiền S2e-HKD từ sổ thu chi.</summary>
    [HttpGet("books/cash/export/excel")]
    [RequireModulePermission("HkdBooks", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportCashBook(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null)
    {
        var storeId = RequiredStoreId;
        var (fromDt, toDt, periodLabel) = ResolvePeriod(from, to);
        var profile = await LoadProfileAsync(storeId);

        var txs = await CashInPeriod(dbContext.CashTransactions.AsNoTracking(), fromDt, toDt)
            .Where(t => t.StoreId == storeId
                        && t.Deleted == null
                        && t.Status == CashTransactionStatus.Completed
)
            .OrderBy(t => t.TransactionDate)
            .ThenBy(t => t.TransactionCode)
            .ToListAsync();

        using var workbook = new XLWorkbook();
        WriteS2e(workbook, txs, profile, periodLabel);

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        var fileName = $"SoChiTietTien_S2e-HKD_{fromDt:yyyyMMdd}_{toDt.AddDays(-1):yyyyMMdd}.xlsx";
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            fileName);
    }

    private void WriteS1a(
        XLWorkbook workbook,
        List<PosSaleOrder> orders,
        HkdProfile profile,
        string periodLabel)
    {
        var ws = workbook.Worksheets.Add("S1a-HKD");
        var headers = new[] { "STT", "Ngày tháng (A)", "Diễn giải (B)", "Số tiền (1)" };
        var total = orders.Sum(o => o.Total);
        var meta = ReportExcelMeta.FromUser(
            User,
            "SỔ DOANH THU BÁN HÀNG HÓA, DỊCH VỤ — Mẫu số S1a-HKD",
            periodLabel,
            BuildFilterLabel(profile, "Nhóm 1 — không chịu GTGT/TNCN"),
            new[]
            {
                $"MST: {NullDash(profile.TaxCode)}  |  Hộ KD: {NullDash(profile.BusinessName)}",
                $"Ngành nghề: {NullDash(profile.Industry)}",
                $"Tổng doanh thu kỳ: {total:N0} đ  |  Số chứng từ: {orders.Count}",
                "Căn cứ: Thông tư 152/2025/TT-BTC — sổ theo dõi doanh thu (đối chiếu CQT).",
            },
            orders.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

        var row = dataStartRow;
        var idx = 1;
        foreach (var o in orders)
        {
            ws.Cell(row, 1).Value = idx++;
            ws.Cell(row, 2).Value = VnDay(o.SaleDate ?? o.CreatedAt);
            ws.Cell(row, 3).Value = BuildRevenueDescription(o, profile.Industry);
            ws.Cell(row, 4).Value = o.Total;
            ws.Cell(row, 4).Style.NumberFormat.Format = "#,##0";
            row++;
        }

        ws.Cell(row, 3).Value = "Cộng";
        ws.Cell(row, 3).Style.Font.Bold = true;
        ws.Cell(row, 4).Value = total;
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 4).Style.NumberFormat.Format = "#,##0";
        ReportExcelLayout.FinishSheet(ws, headerRow, autoFilter: false); // sổ theo mẫu: số dư đầu / cuối kỳ không được sắp lẫn
    }

    private void WriteS2a(
        XLWorkbook workbook,
        List<PosSaleOrder> orders,
        HkdProfile profile,
        string periodLabel)
    {
        var ws = workbook.Worksheets.Add("S2a-HKD");
        var headers = new[]
        {
            "STT",
            "Số hiệu CT (A)",
            "Ngày CT (B)",
            "Diễn giải (C)",
            "Doanh thu (1)",
            "Thuế GTGT ước tính",
            "Thuế TNCN ước tính",
        };
        var total = orders.Sum(o => o.Total);
        var vatEst = RoundMoney(total * (decimal)(profile.VatPercent / 100.0));
        var pitEst = RoundMoney(total * (decimal)(profile.PitPercent / 100.0));
        var meta = ReportExcelMeta.FromUser(
            User,
            "SỔ DOANH THU BÁN HÀNG HÓA, DỊCH VỤ — Mẫu số S2a-HKD",
            periodLabel,
            BuildFilterLabel(profile, "Nhóm 2 — GTGT + TNCN theo % doanh thu"),
            new[]
            {
                $"MST: {NullDash(profile.TaxCode)}  |  Hộ KD: {NullDash(profile.BusinessName)}",
                $"Ngành nghề: {NullDash(profile.Industry)}  |  GTGT {profile.VatPercent}%  |  TNCN {profile.PitPercent}%",
                $"Tổng DT: {total:N0}  |  GTGT ước tính: {vatEst:N0}  |  TNCN ước tính: {pitEst:N0}",
                "Cột thuế ước tính theo tỷ lệ cấu hình cửa hàng — đối chiếu thông báo CQT khi nộp.",
            },
            orders.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

        var row = dataStartRow;
        var idx = 1;
        foreach (var o in orders)
        {
            var lineVat = RoundMoney(o.Total * (decimal)(profile.VatPercent / 100.0));
            var linePit = RoundMoney(o.Total * (decimal)(profile.PitPercent / 100.0));
            ws.Cell(row, 1).Value = idx++;
            ws.Cell(row, 2).Value = o.OrderNo;
            ws.Cell(row, 3).Value = VnDay(o.SaleDate ?? o.CreatedAt);
            ws.Cell(row, 4).Value = BuildRevenueDescription(o, profile.Industry);
            ws.Cell(row, 5).Value = o.Total;
            ws.Cell(row, 5).Style.NumberFormat.Format = "#,##0";
            ws.Cell(row, 6).Value = lineVat;
            ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
            ws.Cell(row, 7).Value = linePit;
            ws.Cell(row, 7).Style.NumberFormat.Format = "#,##0";
            row++;
        }

        ws.Cell(row, 4).Value = "Cộng";
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 5).Value = total;
        ws.Cell(row, 5).Style.Font.Bold = true;
        ws.Cell(row, 5).Style.NumberFormat.Format = "#,##0";
        ws.Cell(row, 6).Value = vatEst;
        ws.Cell(row, 6).Style.Font.Bold = true;
        ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
        ws.Cell(row, 7).Value = pitEst;
        ws.Cell(row, 7).Style.Font.Bold = true;
        ws.Cell(row, 7).Style.NumberFormat.Format = "#,##0";
        ReportExcelLayout.FinishSheet(ws, headerRow, autoFilter: false); // sổ theo mẫu: số dư đầu / cuối kỳ không được sắp lẫn
    }

    private void WriteS2b(
        XLWorkbook workbook,
        List<PosSaleOrder> orders,
        HkdProfile profile,
        string periodLabel)
    {
        var ws = workbook.Worksheets.Add("S2b-HKD");
        var headers = new[]
        {
            "STT",
            "Số hiệu CT (A)",
            "Ngày CT (B)",
            "Diễn giải (C)",
            "Doanh thu (1)",
            "Thuế GTGT ước tính",
        };
        var total = orders.Sum(o => o.Total);
        var vatEst = RoundMoney(total * (decimal)(profile.VatPercent / 100.0));
        var meta = ReportExcelMeta.FromUser(
            User,
            "SỔ DOANH THU BÁN HÀNG HÓA, DỊCH VỤ — Mẫu số S2b-HKD",
            periodLabel,
            BuildFilterLabel(profile, "Nhóm 3 — GTGT % doanh thu; TNCN theo thu nhập (xem S2c)"),
            new[]
            {
                $"MST: {NullDash(profile.TaxCode)}  |  Hộ KD: {NullDash(profile.BusinessName)}",
                $"Ngành nghề: {NullDash(profile.Industry)}  |  GTGT {profile.VatPercent}% trên doanh thu",
                $"Tổng DT: {total:N0}  |  GTGT ước tính phải nộp: {vatEst:N0}",
                "Ghi theo nhóm ngành có cùng tỷ lệ % GTGT. Dòng cuối: tổng thuế GTGT kỳ.",
            },
            orders.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

        var row = dataStartRow;
        var idx = 1;
        foreach (var o in orders)
        {
            var lineVat = RoundMoney(o.Total * (decimal)(profile.VatPercent / 100.0));
            ws.Cell(row, 1).Value = idx++;
            ws.Cell(row, 2).Value = o.OrderNo;
            ws.Cell(row, 3).Value = VnDay(o.SaleDate ?? o.CreatedAt);
            ws.Cell(row, 4).Value = BuildRevenueDescription(o, profile.Industry);
            ws.Cell(row, 5).Value = o.Total;
            ws.Cell(row, 5).Style.NumberFormat.Format = "#,##0";
            ws.Cell(row, 6).Value = lineVat;
            ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
            row++;
        }

        ws.Cell(row, 4).Value = "Cộng doanh thu / thuế GTGT phải nộp";
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 5).Value = total;
        ws.Cell(row, 5).Style.Font.Bold = true;
        ws.Cell(row, 5).Style.NumberFormat.Format = "#,##0";
        ws.Cell(row, 6).Value = vatEst;
        ws.Cell(row, 6).Style.Font.Bold = true;
        ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
        ReportExcelLayout.FinishSheet(ws, headerRow, autoFilter: false); // sổ theo mẫu: số dư đầu / cuối kỳ không được sắp lẫn
    }

    /// <summary>
    /// Phiếu trả hàng NCC hoàn tất trong kỳ — giảm chi phí nhập hàng. Trước đây S2c chỉ cộng phiếu nhập: nhập 100tr,
    /// trả 20tr vẫn ghi chi phí 100tr, thu nhập tính thuế thấp đi 20tr.
    /// </summary>
    private IQueryable<PosPurchaseReturn> PurchaseReturnsQuery(Guid storeId, DateTime fromDt, DateTime toDt) =>
        dbContext.PosPurchaseReturns.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null
                        && r.Status == PosPurchaseReturnStatus.Completed
                        && (r.ReturnDate ?? r.CreatedAt) >= fromDt
                        && (r.ReturnDate ?? r.CreatedAt) < toDt);

    private static decimal PurchaseReturnValue(PosPurchaseReturn r) => r.TotalAmount + r.TotalVat - r.DiscountAmount;

    private void WriteS2c(
        XLWorkbook workbook,
        List<PosSaleOrder> orders,
        List<CashTransaction> expenses,
        List<PosStockReceipt> receipts,
        List<PosPurchaseReturn> purchaseReturns,
        HkdProfile profile,
        string periodLabel)
    {
        var ws = workbook.Worksheets.Add("S2c-HKD");
        var headers = new[]
        {
            "STT",
            "Số hiệu CT (A)",
            "Ngày CT (B)",
            "Diễn giải (C)",
            "Loại",
            "Số tiền (1)",
        };

        var revenueTotal = orders.Sum(o => o.Total);
        var cashCost = expenses.Sum(t => t.Amount);
        var purchaseCost = receipts.Sum(r => r.TotalCost + r.TotalVat - r.DiscountAmount)
                           - purchaseReturns.Sum(PurchaseReturnValue);
        var costTotal = cashCost + purchaseCost;
        var taxableIncome = revenueTotal - costTotal;
        var pitEst = RoundMoney(Math.Max(0, taxableIncome) * (decimal)(profile.PitPercent / 100.0));

        var meta = ReportExcelMeta.FromUser(
            User,
            "SỔ CHI TIẾT DOANH THU, CHI PHÍ — Mẫu số S2c-HKD",
            periodLabel,
            BuildFilterLabel(profile, "Nhóm 3 — căn cứ TNCN = doanh thu − chi phí hợp lý"),
            new[]
            {
                $"MST: {NullDash(profile.TaxCode)}  |  Hộ KD: {NullDash(profile.BusinessName)}",
                $"1. Tổng doanh thu: {revenueTotal:N0}  |  2. Tổng chi phí hợp lý: {costTotal:N0}",
                $"Thu nhập tính thuế: {taxableIncome:N0}  |  TNCN ước tính ({profile.PitPercent}%): {pitEst:N0}",
                "Doanh thu đã trừ hàng bán bị trả lại. Chi phí = phiếu nhập hàng − phiếu trả hàng NCC + phiếu chi hoàn tất (không gồm chi nhập hàng, trả hàng khách, hoàn cọc — tránh tính trùng). Hộ tự loại trừ khoản không hợp lý khi kê khai.",
            },
            orders.Count + expenses.Count + receipts.Count + purchaseReturns.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

        var rows = new List<(DateTime Date, string Code, string Desc, string Kind, decimal Amount)>();
        foreach (var o in orders)
        {
            rows.Add((
                VnTimeHelper.UtcToVn(o.SaleDate ?? o.CreatedAt),
                o.OrderNo,
                BuildRevenueDescription(o, profile.Industry),
                "Doanh thu",
                o.Total));
        }
        foreach (var t in expenses)
        {
            var cat = t.Category?.Name;
            var desc = string.IsNullOrWhiteSpace(cat)
                ? t.Description
                : $"{cat} — {t.Description}";
            if (!string.IsNullOrWhiteSpace(t.ContactName))
                desc = $"{desc} — {t.ContactName}";
            rows.Add((t.TransactionDate, t.TransactionCode, desc, "Chi phí (thu chi)", t.Amount));
        }
        foreach (var r in receipts)
        {
            var when = VnTimeHelper.UtcToVn(r.ImportDate ?? r.CreatedAt);
            var supplier = r.Supplier?.Name;
            var desc = string.IsNullOrWhiteSpace(supplier)
                ? "Nhập hàng / mua hàng"
                : $"Nhập hàng — {supplier}";
            if (!string.IsNullOrWhiteSpace(r.Note))
                desc = $"{desc} — {r.Note}";
            var amount = r.TotalCost + r.TotalVat - r.DiscountAmount;
            rows.Add((when, r.ReceiptNo, desc, "Chi phí (nhập hàng)", amount));
        }
        foreach (var r in purchaseReturns)
        {
            var supplier = r.Supplier?.Name;
            rows.Add((VnTimeHelper.UtcToVn(r.ReturnDate ?? r.CreatedAt), r.ReturnNo,
                string.IsNullOrWhiteSpace(supplier) ? "Trả hàng nhà cung cấp" : $"Trả hàng — {supplier}",
                "Giảm chi phí (trả hàng NCC)", -PurchaseReturnValue(r)));
        }

        rows = rows.OrderBy(x => x.Date).ThenBy(x => x.Code).ToList();

        var row = dataStartRow;
        var idx = 1;
        foreach (var item in rows)
        {
            ws.Cell(row, 1).Value = idx++;
            ws.Cell(row, 2).Value = item.Code;
            ws.Cell(row, 3).Value = item.Date.ToString("dd/MM/yyyy");
            ws.Cell(row, 4).Value = item.Desc;
            ws.Cell(row, 5).Value = item.Kind;
            ws.Cell(row, 6).Value = item.Amount;
            ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
            row++;
        }

        row++;
        ws.Cell(row, 4).Value = "1. Cộng doanh thu";
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 6).Value = revenueTotal;
        ws.Cell(row, 6).Style.Font.Bold = true;
        ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
        row++;
        ws.Cell(row, 4).Value = "2. Cộng chi phí hợp lý";
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 6).Value = costTotal;
        ws.Cell(row, 6).Style.Font.Bold = true;
        ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
        row++;
        ws.Cell(row, 4).Value = "Thu nhập tính thuế (1 − 2)";
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 6).Value = taxableIncome;
        ws.Cell(row, 6).Style.Font.Bold = true;
        ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
        row++;
        ws.Cell(row, 4).Value = $"TNCN ước tính ({profile.PitPercent}%)";
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 6).Value = pitEst;
        ws.Cell(row, 6).Style.Font.Bold = true;
        ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
        ReportExcelLayout.FinishSheet(ws, headerRow, autoFilter: false); // sổ theo mẫu: số dư đầu / cuối kỳ không được sắp lẫn
    }

    /// <summary>
    /// Giá trị tiền của thẻ kho dùng cho S2d. Thẻ kho «Trả hàng» của khách ghi LineAmount = TIỀN HOÀN (dòng đầu) / 0
    /// (các lô sau) chứ không phải giá trị hàng nhập lại — trước đây S2d lấy số đó làm «GT nhập» (hàng 10k vốn bán 30k
    /// trả lại thành nhập 30k; dòng lô thứ hai nhập 0đ; dịch vụ SL 0 cộng tiền hoàn vào GT tồn) → giờ bỏ qua, tính SL × giá vốn.
    /// </summary>
    private static decimal? S2dLineAmount(PosStockTransaction t) =>
        t.TransactionType == PosStockTransactionType.Return ? null : t.LineAmount;

    private void WriteS2d(
        XLWorkbook workbook,
        Dictionary<Guid, S2dProduct> products,
        List<PosStockTransaction> txs,
        HkdProfile profile,
        string periodLabel)
    {
        var ws = workbook.Worksheets.Add("S2d-HKD");
        var headers = new[]
        {
            "STT",
            "Số hiệu CT (A)",
            "Ngày CT (B)",
            "Diễn giải (C)",
            "ĐVT (D)",
            "Đơn giá (1)",
            "SL nhập (2)",
            "GT nhập (3)",
            "SL xuất (4)",
            "GT xuất (5)",
            "SL tồn (6)",
            "GT tồn (7)",
            "Mã SP",
            "Tên hàng",
        };

        var movedIds = txs.Select(t => t.ProductId).ToHashSet();
        var relevant = products
            .Where(p => movedIds.Contains(p.Key) || p.Value.OpeningQty != 0)
            .OrderBy(p => p.Value.Code)
            .ToList();

        var meta = ReportExcelMeta.FromUser(
            User,
            "SỔ CHI TIẾT VẬT LIỆU, DỤNG CỤ, SẢN PHẨM, HÀNG HÓA — Mẫu số S2d-HKD",
            periodLabel,
            BuildFilterLabel(profile, "Nhập — xuất — tồn theo thẻ kho POS"),
            new[]
            {
                $"MST: {NullDash(profile.TaxCode)}  |  Hộ KD: {NullDash(profile.BusinessName)}",
                $"Số SKU có phát sinh / tồn đầu kỳ: {relevant.Count}  |  Số dòng biến động kỳ: {txs.Count}",
                "Tồn đầu = tổng QtyChange trước kỳ. Đơn giá ưu tiên UnitCost chứng từ; thiếu thì giá vốn SP.",
                "Mỗi mặt hàng có dòng tồn đầu, các nghiệp vụ trong kỳ, rồi tồn cuối.",
            },
            txs.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

        var txsByProduct = txs.GroupBy(t => t.ProductId).ToDictionary(g => g.Key, g => g.ToList());
        var row = dataStartRow;
        var idx = 1;

        foreach (var (productId, product) in relevant)
        {
            var unitCost = product.CostPrice;
            var balQty = product.OpeningQty;
            var balVal = RoundMoney(balQty * unitCost);

            ws.Cell(row, 1).Value = idx++;
            ws.Cell(row, 2).Value = "";
            ws.Cell(row, 3).Value = "";
            ws.Cell(row, 4).Value = "Tồn đầu kỳ";
            ws.Cell(row, 5).Value = product.Unit;
            ws.Cell(row, 6).Value = unitCost;
            ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
            ws.Cell(row, 11).Value = balQty;
            ws.Cell(row, 11).Style.NumberFormat.Format = "#,##0.###";
            ws.Cell(row, 12).Value = balVal;
            ws.Cell(row, 12).Style.NumberFormat.Format = "#,##0";
            ws.Cell(row, 13).Value = product.Code;
            ws.Cell(row, 14).Value = product.Name;
            row++;

            if (txsByProduct.TryGetValue(productId, out var list))
            {
                foreach (var t in list)
                {
                    var qty = t.QtyChange;
                    var amount = S2dLineAmount(t);
                    var price = t.UnitCost
                        ?? (amount.HasValue && qty != 0
                            ? Math.Abs(amount.Value / qty)
                            : unitCost);
                    var absQty = Math.Abs(qty);
                    var lineVal = amount.HasValue
                        ? Math.Abs(amount.Value)
                        : RoundMoney(absQty * price);

                    balQty += qty;
                    if (qty > 0)
                        balVal += lineVal;
                    else if (qty < 0)
                        balVal -= lineVal;
                    else if (amount.HasValue)
                        balVal += amount.Value;

                    var avgCost = balQty != 0 ? RoundMoney(balVal / balQty) : price;

                    ws.Cell(row, 1).Value = idx++;
                    ws.Cell(row, 2).Value = t.ReferenceNo ?? StockTxnLabel(t.TransactionType);
                    ws.Cell(row, 3).Value = VnDay(t.CreatedAt);
                    ws.Cell(row, 4).Value = BuildStockDescription(t);
                    ws.Cell(row, 5).Value = product.Unit;
                    ws.Cell(row, 6).Value = price;
                    ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
                    if (qty > 0)
                    {
                        ws.Cell(row, 7).Value = absQty;
                        ws.Cell(row, 7).Style.NumberFormat.Format = "#,##0.###";
                        ws.Cell(row, 8).Value = lineVal;
                        ws.Cell(row, 8).Style.NumberFormat.Format = "#,##0";
                    }
                    else if (qty < 0)
                    {
                        ws.Cell(row, 9).Value = absQty;
                        ws.Cell(row, 9).Style.NumberFormat.Format = "#,##0.###";
                        ws.Cell(row, 10).Value = lineVal;
                        ws.Cell(row, 10).Style.NumberFormat.Format = "#,##0";
                    }
                    ws.Cell(row, 11).Value = balQty;
                    ws.Cell(row, 11).Style.NumberFormat.Format = "#,##0.###";
                    ws.Cell(row, 12).Value = RoundMoney(balVal);
                    ws.Cell(row, 12).Style.NumberFormat.Format = "#,##0";
                    ws.Cell(row, 13).Value = product.Code;
                    ws.Cell(row, 14).Value = product.Name;
                    _ = avgCost;
                    row++;
                }
            }

            ws.Cell(row, 4).Value = "Tồn cuối kỳ";
            ws.Cell(row, 4).Style.Font.Bold = true;
            ws.Cell(row, 5).Value = product.Unit;
            ws.Cell(row, 11).Value = balQty;
            ws.Cell(row, 11).Style.Font.Bold = true;
            ws.Cell(row, 11).Style.NumberFormat.Format = "#,##0.###";
            ws.Cell(row, 12).Value = RoundMoney(balVal);
            ws.Cell(row, 12).Style.Font.Bold = true;
            ws.Cell(row, 12).Style.NumberFormat.Format = "#,##0";
            ws.Cell(row, 13).Value = product.Code;
            ws.Cell(row, 14).Value = product.Name;
            row += 2;
        }

        ReportExcelLayout.FinishSheet(ws, headerRow, autoFilter: false); // sổ theo mẫu: số dư đầu / cuối kỳ không được sắp lẫn
    }

    private static string BuildStockDescription(PosStockTransaction t)
    {
        var label = StockTxnLabel(t.TransactionType);
        if (!string.IsNullOrWhiteSpace(t.Note))
            return $"{label} — {t.Note.Trim()}";
        if (!string.IsNullOrWhiteSpace(t.ReferenceNo))
            return $"{label} — {t.ReferenceNo.Trim()}";
        return label;
    }

    private static string StockTxnLabel(PosStockTransactionType type) => type switch
    {
        PosStockTransactionType.StockIn => "Nhập kho",
        PosStockTransactionType.StockOut => "Xuất kho",
        PosStockTransactionType.Adjust => "Điều chỉnh",
        PosStockTransactionType.Sale => "Bán hàng",
        PosStockTransactionType.Purchase => "Mua hàng",
        PosStockTransactionType.Return => "Khách trả",
        PosStockTransactionType.PurchaseReturn => "Trả NCC",
        _ => type.ToString(),
    };

    private void WriteS2e(
        XLWorkbook workbook,
        List<CashTransaction> txs,
        HkdProfile profile,
        string periodLabel)
    {
        var ws = workbook.Worksheets.Add("S2e-HKD");
        var headers = new[]
        {
            "STT",
            "Số hiệu CT (A)",
            "Ngày CT (B)",
            "Diễn giải (C)",
            "Thu (1)",
            "Chi (2)",
            "Hình thức",
        };
        var totalIn = txs.Where(t => t.Type == CashTransactionType.Income).Sum(t => t.Amount);
        var totalOut = txs.Where(t => t.Type == CashTransactionType.Expense).Sum(t => t.Amount);
        var meta = ReportExcelMeta.FromUser(
            User,
            "SỔ CHI TIẾT TIỀN — Mẫu số S2e-HKD",
            periodLabel,
            BuildFilterLabel(profile, "Theo dõi thu/chi tiền mặt & chuyển khoản"),
            new[]
            {
                $"MST: {NullDash(profile.TaxCode)}  |  Hộ KD: {NullDash(profile.BusinessName)}",
                $"Tổng thu: {totalIn:N0}  |  Tổng chi: {totalOut:N0}  |  Chênh lệch: {(totalIn - totalOut):N0}",
                "Căn cứ: Thông tư 152/2025/TT-BTC — có thể mở sổ riêng theo loại tiền (TM / ngân hàng).",
            },
            txs.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

        var row = dataStartRow;
        var idx = 1;
        foreach (var t in txs)
        {
            var isIn = t.Type == CashTransactionType.Income;
            ws.Cell(row, 1).Value = idx++;
            ws.Cell(row, 2).Value = t.TransactionCode;
            ws.Cell(row, 3).Value = t.TransactionDate.ToString("dd/MM/yyyy");
            ws.Cell(row, 4).Value = CashDescription(t.Description, t.ContactName);
            if (isIn)
            {
                ws.Cell(row, 5).Value = t.Amount;
                ws.Cell(row, 5).Style.NumberFormat.Format = "#,##0";
            }
            else
            {
                ws.Cell(row, 6).Value = t.Amount;
                ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
            }
            ws.Cell(row, 7).Value = PaymentMethodLabel(t.PaymentMethod);
            row++;
        }

        ws.Cell(row, 4).Value = "Cộng";
        ws.Cell(row, 4).Style.Font.Bold = true;
        ws.Cell(row, 5).Value = totalIn;
        ws.Cell(row, 5).Style.Font.Bold = true;
        ws.Cell(row, 5).Style.NumberFormat.Format = "#,##0";
        ws.Cell(row, 6).Value = totalOut;
        ws.Cell(row, 6).Style.Font.Bold = true;
        ws.Cell(row, 6).Style.NumberFormat.Format = "#,##0";
        ReportExcelLayout.FinishSheet(ws, headerRow, autoFilter: false); // sổ theo mẫu: số dư đầu / cuối kỳ không được sắp lẫn
    }

    private const int PreviewRowLimit = 800;

    private async Task<HkdBookPreviewDto> PreviewRevenueAsync(
        Guid storeId, string bookCode, DateTime fromDt, DateTime toDt,
        HkdProfile profile, string periodLabel, bool byInvoice)
    {
        var all = await LoadCompletedOrdersAsync(storeId, fromDt, toDt, byInvoice);
        var count = all.Count;
        var total = all.Sum(o => o.Total);
        var vatEst = RoundMoney(total * (decimal)(profile.VatPercent / 100.0));
        var pitEst = RoundMoney(total * (decimal)(profile.PitPercent / 100.0));
        var truncated = count > PreviewRowLimit;
        var slice = all
            .Take(PreviewRowLimit)
            .Select(o => new
            {
                o.OrderNo,
                SaleAt = o.SaleDate ?? o.CreatedAt,
                o.Total,
                Desc = BuildRevenueDescription(o, profile.Industry),
            })
            .ToList();

        var dto = BasePreview(bookCode, profile, periodLabel);
        dto.RowCount = count;
        dto.Truncated = truncated;
        if (truncated)
            dto.Note = $"Đang xem {PreviewRowLimit:N0} dòng đầu / {count:N0}. Xuất Excel để xem đủ.";

        if (bookCode == "S2b")
        {
            dto.Title = "SỔ DOANH THU BÁN HÀNG HÓA, DỊCH VỤ — Mẫu số S2b-HKD";
            dto.Summary =
            [
                new("Tổng doanh thu", total),
                new("GTGT ước tính", vatEst),
                new("Số chứng từ", count),
            ];
            dto.Columns =
            [
                new("stt", "STT"),
                new("code", "Số hiệu CT"),
                new("date", "Ngày CT"),
                new("description", "Diễn giải"),
                new("amount", "Doanh thu", Money: true),
                new("vat", "Thuế GTGT ước tính", Money: true),
            ];
            var idx = 1;
            foreach (var o in slice)
            {
                dto.Rows.Add(new Dictionary<string, object?>
                {
                    ["stt"] = idx++,
                    ["code"] = o.OrderNo,
                    ["date"] = VnDay(o.SaleAt),
                    ["description"] = o.Desc,
                    ["amount"] = o.Total,
                    ["vat"] = RoundMoney(o.Total * (decimal)(profile.VatPercent / 100.0)),
                });
            }
            return dto;
        }

        if (bookCode == "S2a")
        {
            dto.Title = "SỔ DOANH THU BÁN HÀNG HÓA, DỊCH VỤ — Mẫu số S2a-HKD";
            dto.Summary =
            [
                new("Tổng doanh thu", total),
                new("GTGT ước tính", vatEst),
                new("TNCN ước tính", pitEst),
                new("Số chứng từ", count),
            ];
            dto.Columns =
            [
                new("stt", "STT"),
                new("code", "Số hiệu CT"),
                new("date", "Ngày CT"),
                new("description", "Diễn giải"),
                new("amount", "Doanh thu", Money: true),
                new("vat", "Thuế GTGT ước tính", Money: true),
                new("pit", "Thuế TNCN ước tính", Money: true),
            ];
            var idx = 1;
            foreach (var o in slice)
            {
                dto.Rows.Add(new Dictionary<string, object?>
                {
                    ["stt"] = idx++,
                    ["code"] = o.OrderNo,
                    ["date"] = VnDay(o.SaleAt),
                    ["description"] = o.Desc,
                    ["amount"] = o.Total,
                    ["vat"] = RoundMoney(o.Total * (decimal)(profile.VatPercent / 100.0)),
                    ["pit"] = RoundMoney(o.Total * (decimal)(profile.PitPercent / 100.0)),
                });
            }
            return dto;
        }

        dto.Title = "SỔ DOANH THU BÁN HÀNG HÓA, DỊCH VỤ — Mẫu số S1a-HKD";
        dto.Summary =
        [
            new("Tổng doanh thu", total),
            new("Số chứng từ", count),
        ];
        dto.Columns =
        [
            new("stt", "STT"),
            new("date", "Ngày tháng"),
            new("description", "Diễn giải"),
            new("amount", "Số tiền", Money: true),
        ];
        var i = 1;
        foreach (var o in slice)
        {
            dto.Rows.Add(new Dictionary<string, object?>
            {
                ["stt"] = i++,
                ["date"] = VnDay(o.SaleAt),
                ["description"] = o.Desc,
                ["amount"] = o.Total,
            });
        }
        return dto;
    }

    private async Task<HkdBookPreviewDto> PreviewS2cAsync(
        Guid storeId, DateTime fromDt, DateTime toDt,
        HkdProfile profile, string periodLabel, bool byInvoice)
    {
        var allOrders = await LoadCompletedOrdersAsync(storeId, fromDt, toDt, byInvoice);
        var expenseQuery = CashInPeriod(dbContext.CashTransactions.AsNoTracking(), fromDt, toDt)
            .Where(t => t.StoreId == storeId
                        && t.Deleted == null
                        && t.Status == CashTransactionStatus.Completed
                        && t.Type == CashTransactionType.Expense
                        && !NonCostCashCategories.Contains(t.Category.Name)
);
        var receiptQuery = dbContext.PosStockReceipts.AsNoTracking()
            .Where(r => r.StoreId == storeId
                        && r.Deleted == null
                        && r.Status == PosPurchaseReceiptStatus.Completed
                        && ((r.ImportDate ?? r.CreatedAt) >= fromDt)
                        && ((r.ImportDate ?? r.CreatedAt) < toDt));

        var returnQuery = PurchaseReturnsQuery(storeId, fromDt, toDt);
        var orderCount = allOrders.Count;
        var expenseCount = await expenseQuery.CountAsync();
        var receiptCount = await receiptQuery.CountAsync();
        var returnCount = await returnQuery.CountAsync();
        var rowCount = orderCount + expenseCount + receiptCount + returnCount;
        var revenueTotal = allOrders.Sum(o => o.Total);
        var cashCost = expenseCount == 0 ? 0 : await expenseQuery.SumAsync(t => (decimal?)t.Amount) ?? 0;
        var purchaseCost = receiptCount == 0
            ? 0
            : await receiptQuery.SumAsync(r => (decimal?)(r.TotalCost + r.TotalVat - r.DiscountAmount)) ?? 0;
        if (returnCount > 0)
            purchaseCost -= await returnQuery.SumAsync(r => (decimal?)(r.TotalAmount + r.TotalVat - r.DiscountAmount)) ?? 0;
        var costTotal = cashCost + purchaseCost;
        var taxableIncome = revenueTotal - costTotal;
        var pitEst = RoundMoney(Math.Max(0, taxableIncome) * (decimal)(profile.PitPercent / 100.0));

        var orderSlice = allOrders
            .Take(PreviewRowLimit)
            .Select(o => new
            {
                o.OrderNo,
                SaleAt = o.SaleDate ?? o.CreatedAt,
                o.Total,
                Desc = BuildRevenueDescription(o, profile.Industry),
            })
            .ToList();
        var expenseSlice = await expenseQuery
            .OrderBy(t => t.TransactionDate)
            .ThenBy(t => t.TransactionCode)
            .Take(PreviewRowLimit)
            .Select(t => new
            {
                t.TransactionDate,
                t.CreatedAt,
                t.SourceType,
                t.TransactionCode,
                t.Description,
                t.ContactName,
                CategoryName = t.Category != null ? t.Category.Name : null,
                t.Amount,
            })
            .ToListAsync();
        var receiptSlice = await receiptQuery
            .OrderBy(r => r.ImportDate ?? r.CreatedAt)
            .Take(PreviewRowLimit)
            .Select(r => new
            {
                When = r.ImportDate ?? r.CreatedAt,
                r.ReceiptNo,
                SupplierName = r.Supplier != null ? r.Supplier.Name : null,
                r.Note,
                Amount = r.TotalCost + r.TotalVat - r.DiscountAmount,
            })
            .ToListAsync();

        var rows = new List<(DateTime Date, string Code, string Desc, string Kind, decimal Amount)>();
        foreach (var o in orderSlice)
        {
            rows.Add((
                VnTimeHelper.UtcToVn(o.SaleAt),
                o.OrderNo,
                o.Desc,
                o.Total < 0 ? "Giảm doanh thu (trả hàng)" : "Doanh thu",
                o.Total));
        }
        foreach (var t in expenseSlice)
        {
            var cat = t.CategoryName;
            var desc = string.IsNullOrWhiteSpace(cat)
                ? t.Description
                : $"{cat} — {t.Description}";
            if (!string.IsNullOrWhiteSpace(t.ContactName))
                desc = $"{desc} — {t.ContactName}";
            rows.Add((t.TransactionDate, t.TransactionCode, desc, "Chi phí (thu chi)", t.Amount));
        }
        foreach (var r in receiptSlice)
        {
            var desc = string.IsNullOrWhiteSpace(r.SupplierName)
                ? "Nhập hàng / mua hàng"
                : $"Nhập hàng — {r.SupplierName}";
            if (!string.IsNullOrWhiteSpace(r.Note))
                desc = $"{desc} — {r.Note}";
            rows.Add((VnTimeHelper.UtcToVn(r.When), r.ReceiptNo, desc, "Chi phí (nhập hàng)", r.Amount));
        }
        rows = rows.OrderBy(x => x.Date).ThenBy(x => x.Code).Take(PreviewRowLimit).ToList();
        var truncated = rowCount > rows.Count;

        var dto = BasePreview("S2c", profile, periodLabel);
        dto.Title = "SỔ CHI TIẾT DOANH THU, CHI PHÍ — Mẫu số S2c-HKD";
        dto.Summary =
        [
            new("Tổng doanh thu", revenueTotal),
            new("Tổng chi phí hợp lý", costTotal),
            new("Thu nhập tính thuế", taxableIncome),
            new($"TNCN ước tính ({profile.PitPercent}%)", pitEst),
        ];
        dto.Columns =
        [
            new("stt", "STT"),
            new("code", "Số hiệu CT"),
            new("date", "Ngày CT"),
            new("description", "Diễn giải"),
            new("kind", "Loại"),
            new("amount", "Số tiền", Money: true),
        ];
        dto.RowCount = rowCount;
        dto.Truncated = truncated;
        if (truncated)
            dto.Note = $"Đang xem {rows.Count:N0} dòng đầu / {rowCount:N0}. Xuất Excel để xem đủ.";
        var idx = 1;
        foreach (var item in rows)
        {
            dto.Rows.Add(new Dictionary<string, object?>
            {
                ["stt"] = idx++,
                ["code"] = item.Code,
                ["date"] = item.Date.ToString("dd/MM/yyyy"),
                ["description"] = item.Desc,
                ["kind"] = item.Kind,
                ["amount"] = item.Amount,
            });
        }
        return dto;
    }

    private async Task<HkdBookPreviewDto> PreviewS2dAsync(
        Guid storeId, DateTime fromDt, DateTime toDt,
        HkdProfile profile, string periodLabel)
    {
        var productsQuery = dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId
                        && p.Deleted == null
                        && p.IsActive
                        && p.ProductType != PosProductType.Service);
        var openingRows = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId
                        && t.Deleted == null
                        && t.CreatedAt < fromDt)
            .GroupBy(t => t.ProductId)
            .Select(g => new
            {
                ProductId = g.Key,
                Qty = g.Sum(x => x.QtyChange),
                CostedValue = g.Sum(x => x.UnitCost != null ? x.QtyChange * x.UnitCost.Value : 0),
                UncostedQty = g.Sum(x => x.UnitCost == null ? x.QtyChange : 0),
            })
            .Where(x => x.Qty != 0)
            .ToListAsync();
        var periodProductIds = await dbContext.PosStockTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId
                        && t.Deleted == null
                        && t.CreatedAt >= fromDt
                        && t.CreatedAt < toDt)
            .Select(t => t.ProductId)
            .Distinct()
            .ToListAsync();
        var relevantIds = openingRows.Select(x => x.ProductId).Concat(periodProductIds).Distinct().ToList();
        var products = await productsQuery
            .Where(p => relevantIds.Contains(p.Id))
            .Select(p => new
            {
                p.Id,
                p.ProductCode,
                p.Name,
                p.BaseUnitName,
                p.CostPrice,
            })
            .OrderBy(p => p.ProductCode)
            .ToListAsync();
        var truncatedSkus = products.Count > 60;
        if (truncatedSkus)
            products = products.Take(60).ToList();
        var productIds = products.Select(p => p.Id).ToList();
        var openingByProduct = openingRows
            .Where(x => productIds.Contains(x.ProductId))
            .ToDictionary(x => x.ProductId, x => x.Qty);
        var openingRowById = openingRows.ToDictionary(x => x.ProductId);
        var periodTxs = productIds.Count == 0
            ? []
            : await dbContext.PosStockTransactions.AsNoTracking()
                .Where(t => t.StoreId == storeId
                            && productIds.Contains(t.ProductId)
                            && t.Deleted == null
                            && t.CreatedAt >= fromDt
                            && t.CreatedAt < toDt)
                .OrderBy(t => t.ProductId)
                .ThenBy(t => t.CreatedAt)
                .ToListAsync();

        var productMap = products.ToDictionary(
            p => p.Id,
            p => new S2dProduct(
                p.ProductCode,
                p.Name,
                string.IsNullOrWhiteSpace(p.BaseUnitName) ? "Cái" : p.BaseUnitName,
                openingRowById.TryGetValue(p.Id, out var orow)
                    ? OpeningUnitCost(orow.Qty, orow.CostedValue, orow.UncostedQty, p.CostPrice)
                    : p.CostPrice,
                openingByProduct.GetValueOrDefault(p.Id)));
        var relevant = productMap.OrderBy(p => p.Value.Code).ToList();
        var txsByProduct = periodTxs.GroupBy(t => t.ProductId).ToDictionary(g => g.Key, g => g.ToList());

        var dto = BasePreview("S2d", profile, periodLabel);
        dto.Title = "SỔ CHI TIẾT VẬT LIỆU, DỤNG CỤ, SẢN PHẨM, HÀNG HÓA — Mẫu số S2d-HKD";
        dto.Summary =
        [
            new("Số SKU có phát sinh / tồn đầu", relevantIds.Count),
            new("Số dòng biến động kỳ", periodTxs.Count),
        ];
        dto.Columns =
        [
            new("stt", "STT"),
            new("sku", "Mã SP"),
            new("productName", "Tên hàng"),
            new("code", "Số hiệu CT"),
            new("date", "Ngày CT"),
            new("description", "Diễn giải"),
            new("unit", "ĐVT"),
            new("price", "Đơn giá", Money: true),
            new("qtyIn", "SL nhập", Qty: true),
            new("valIn", "GT nhập", Money: true),
            new("qtyOut", "SL xuất", Qty: true),
            new("valOut", "GT xuất", Money: true),
            new("qtyBal", "SL tồn", Qty: true),
            new("valBal", "GT tồn", Money: true),
        ];

        var idx = 1;
        foreach (var (productId, product) in relevant)
        {
            if (dto.Rows.Count >= PreviewRowLimit)
            {
                dto.Truncated = true;
                break;
            }
            var unitCost = product.CostPrice;
            var balQty = product.OpeningQty;
            var balVal = RoundMoney(balQty * unitCost);
            dto.Rows.Add(new Dictionary<string, object?>
            {
                ["stt"] = idx++,
                ["sku"] = product.Code,
                ["productName"] = product.Name,
                ["code"] = "",
                ["date"] = "",
                ["description"] = "Tồn đầu kỳ",
                ["unit"] = product.Unit,
                ["price"] = unitCost,
                ["qtyBal"] = balQty,
                ["valBal"] = balVal,
            });

            if (txsByProduct.TryGetValue(productId, out var list))
            {
                foreach (var t in list)
                {
                    if (dto.Rows.Count >= PreviewRowLimit)
                    {
                        dto.Truncated = true;
                        break;
                    }
                    var qty = t.QtyChange;
                    var amount = S2dLineAmount(t);
                    var price = t.UnitCost
                        ?? (amount.HasValue && qty != 0
                            ? Math.Abs(amount.Value / qty)
                            : unitCost);
                    var absQty = Math.Abs(qty);
                    var lineVal = amount.HasValue
                        ? Math.Abs(amount.Value)
                        : RoundMoney(absQty * price);
                    balQty += qty;
                    if (qty > 0)
                        balVal += lineVal;
                    else if (qty < 0)
                        balVal -= lineVal;
                    else if (amount.HasValue)
                        balVal += amount.Value;

                    var row = new Dictionary<string, object?>
                    {
                        ["stt"] = idx++,
                        ["sku"] = product.Code,
                        ["productName"] = product.Name,
                        ["code"] = t.ReferenceNo ?? StockTxnLabel(t.TransactionType),
                        ["date"] = VnDay(t.CreatedAt),
                        ["description"] = BuildStockDescription(t),
                        ["unit"] = product.Unit,
                        ["price"] = price,
                        ["qtyBal"] = balQty,
                        ["valBal"] = RoundMoney(balVal),
                    };
                    if (qty > 0)
                    {
                        row["qtyIn"] = absQty;
                        row["valIn"] = lineVal;
                    }
                    else if (qty < 0)
                    {
                        row["qtyOut"] = absQty;
                        row["valOut"] = lineVal;
                    }
                    dto.Rows.Add(row);
                }
            }

            if (dto.Rows.Count >= PreviewRowLimit)
            {
                dto.Truncated = true;
                break;
            }
            dto.Rows.Add(new Dictionary<string, object?>
            {
                ["stt"] = idx++,
                ["sku"] = product.Code,
                ["productName"] = product.Name,
                ["description"] = "Tồn cuối kỳ",
                ["unit"] = product.Unit,
                ["qtyBal"] = balQty,
                ["valBal"] = RoundMoney(balVal),
            });
        }

        dto.RowCount = dto.Rows.Count;
        if (truncatedSkus) dto.Truncated = true;
        if (dto.Truncated)
            dto.Note = truncatedSkus
                ? $"Đang xem {products.Count:N0} SKU đầu / {relevantIds.Count:N0}. Xuất Excel để xem đủ thẻ kho."
                : $"Đang xem {PreviewRowLimit:N0} dòng đầu. Xuất Excel để xem đủ thẻ kho.";
        return dto;
    }

    private async Task<HkdBookPreviewDto> PreviewS2eAsync(
        Guid storeId, DateTime fromDt, DateTime toDt,
        HkdProfile profile, string periodLabel)
    {
        var query = CashInPeriod(dbContext.CashTransactions.AsNoTracking(), fromDt, toDt)
            .Where(t => t.StoreId == storeId
                        && t.Deleted == null
                        && t.Status == CashTransactionStatus.Completed
);
        var count = await query.CountAsync();
        var totalIn = count == 0
            ? 0
            : await query.Where(t => t.Type == CashTransactionType.Income).SumAsync(t => (decimal?)t.Amount) ?? 0;
        var totalOut = count == 0
            ? 0
            : await query.Where(t => t.Type == CashTransactionType.Expense).SumAsync(t => (decimal?)t.Amount) ?? 0;
        var truncated = count > PreviewRowLimit;
        var slice = await query
            .OrderBy(t => t.TransactionDate)
            .ThenBy(t => t.TransactionCode)
            .Take(PreviewRowLimit)
            .Select(t => new
            {
                t.TransactionCode,
                t.TransactionDate,
                t.CreatedAt,
                t.SourceType,
                t.ContactName,
                t.Description,
                t.Type,
                t.Amount,
                t.PaymentMethod,
            })
            .ToListAsync();

        var dto = BasePreview("S2e", profile, periodLabel);
        dto.Title = "SỔ CHI TIẾT TIỀN — Mẫu số S2e-HKD";
        dto.Summary =
        [
            new("Tổng thu", totalIn),
            new("Tổng chi", totalOut),
            new("Chênh lệch", totalIn - totalOut),
            new("Số chứng từ", count),
        ];
        dto.Columns =
        [
            new("stt", "STT"),
            new("code", "Số hiệu CT"),
            new("date", "Ngày CT"),
            new("description", "Diễn giải"),
            new("income", "Thu", Money: true),
            new("expense", "Chi", Money: true),
            new("method", "Hình thức"),
        ];
        dto.RowCount = count;
        dto.Truncated = truncated;
        if (truncated)
            dto.Note = $"Đang xem {PreviewRowLimit:N0} dòng đầu / {count:N0}. Xuất Excel để xem đủ.";
        var idx = 1;
        foreach (var t in slice)
        {
            var isIn = t.Type == CashTransactionType.Income;
            dto.Rows.Add(new Dictionary<string, object?>
            {
                ["stt"] = idx++,
                ["code"] = t.TransactionCode,
                ["date"] = t.TransactionDate.ToString("dd/MM/yyyy"),
                ["description"] = CashDescription(t.Description, t.ContactName),
                ["income"] = isIn ? t.Amount : null,
                ["expense"] = isIn ? null : t.Amount,
                ["method"] = PaymentMethodLabel(t.PaymentMethod),
            });
        }
        return dto;
    }

    private static HkdBookPreviewDto BasePreview(string book, HkdProfile profile, string periodLabel) => new()
    {
        Book = book,
        PeriodLabel = periodLabel,
        TaxGroup = profile.TaxGroup,
        TaxCode = profile.TaxCode,
        BusinessName = profile.BusinessName,
        Industry = profile.Industry,
        VatPercent = profile.VatPercent,
        PitPercent = profile.PitPercent,
    };

    /// <summary>
    /// Phiếu chi hệ thống không phải chi phí hợp lý của hộ: nhập hàng (đã tính qua phiếu nhập),
    /// trả hàng khách (ghi giảm doanh thu), hoàn cọc đặt chỗ (trả lại tiền giữ hộ).
    /// </summary>
    /// <summary>Phiếu thu là doanh thu nhưng không có đơn bán (sổ thuế HKD cộng vào doanh thu).</summary>
    private static readonly string[] HkdNonOrderRevenueCategories =
        ["Thu tiền hợp đồng", "Phí sửa chữa bảo hành", ZKTecoADMS.Api.Controllers.Reports.PosPnlExtras.ForfeitedDepositCategory];

    private static readonly string[] NonCostCashCategories = ["Nhập hàng", "Trả hàng khách", "Hoàn cọc đặt chỗ", "Hoàn tiền hủy đơn", "Hủy thu nợ khách"];
    private const string CustomerRefundCategory = "Trả hàng khách";

    /// <summary>
    /// Sổ theo chứng từ: đơn bán hoàn thành trong kỳ ghi đủ tiền khách trả lúc bán — tiền hàng (cộng lại phần đã
    /// trả sau đó) + VAT + phụ thu + phí giao hàng; mỗi phiếu trả trong kỳ thành một dòng âm «Hàng bán bị trả lại»
    /// theo ngày trả. Trước đây chỉ lấy Total (tiền hàng) → sót VAT / phụ thu / phí giao hàng khách đã trả.
    /// <paramref name="byInvoice"/>: chỉ đơn đã xuất hóa đơn điện tử (Issued), ghi theo ngày lập hóa đơn,
    /// số chứng từ = ký hiệu + số hóa đơn; hàng trả lại phải lập hóa đơn điều chỉnh nên không ghi dòng âm ở đây.
    /// </summary>
    private async Task<List<PosSaleOrder>> LoadCompletedOrdersAsync(
        Guid storeId, DateTime fromDt, DateTime toDt, bool byInvoice = false)
    {
        // Đơn đã trả hết rồi «Xóa khỏi danh sách» (chỉ đánh dấu xóa, dòng trả hàng vẫn còn) vẫn phải ghi dòng bán —
        // nếu không sổ chỉ còn dòng âm «Hàng bán bị trả lại», doanh thu / thuế ước tính ra âm.
        // Bộ lọc toàn cục ẩn bản ghi xóa mềm → bỏ bộ lọc, giữ điều kiện cửa hàng tường minh.
        var q = dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
            .Where(o => o.StoreId == storeId && o.IsActive
                        && o.Status == PosSaleOrderStatus.Completed
                        && (o.Deleted == null
                            || (!byInvoice && dbContext.PosSaleReturnLines.Any(r =>
                                r.SaleOrderId == o.Id && r.StoreId == storeId && r.Deleted == null && !r.IsVoided))));
        q = byInvoice
            ? q.Where(o => o.EInvoiceStatus == IssuedInvoiceStatus
                           && (o.EInvoiceIssuedAt ?? o.SaleDate ?? o.CreatedAt) >= fromDt
                           && (o.EInvoiceIssuedAt ?? o.SaleDate ?? o.CreatedAt) < toDt)
            : q.Where(o => (o.SaleDate ?? o.CreatedAt) >= fromDt && (o.SaleDate ?? o.CreatedAt) < toDt);
        var orders = await q
            .Select(o => new PosSaleOrder
            {
                Id = o.Id,
                OrderNo = byInvoice && o.EInvoiceNo != null && o.EInvoiceNo != ""
                    ? (o.EInvoiceSeries ?? "") + o.EInvoiceNo
                    : o.OrderNo,
                SaleDate = byInvoice ? (o.EInvoiceIssuedAt ?? o.SaleDate ?? o.CreatedAt) : o.SaleDate,
                CreatedAt = o.CreatedAt,
                Total = o.Total
                        + (o.VatAmount > 0 ? o.VatAmount : 0)
                        + (o.SurchargeAmount > 0 ? o.SurchargeAmount : 0)
                        + (o.DeliveryFee > 0 ? o.DeliveryFee : 0),
                CustomerName = byInvoice
                    ? (o.EInvoiceBuyerCompanyName ?? o.EInvoiceBuyerName ?? o.CustomerName)
                    : o.CustomerName,
                PaymentMethod = o.PaymentMethod,
                Note = byInvoice ? "Đơn " + o.OrderNo : null,
                Status = o.Status,
            })
            .ToListAsync();
        var orderIdList = orders.Select(o => o.Id).ToList();
        var returned = await PosSaleReturnLedger.ReturnedByOrderAsync(dbContext, storeId, orderIdList);
        // Trả hàng làm giảm cả VatAmount của đơn → cộng lại VAT đã hoàn để dòng bán ghi đúng số khách trả lúc bán
        // (đơn 1.000.000 + VAT 80.000 trả hết: trước đây dòng bán chỉ còn 1.000.000).
        var vatRefundByOrder = orderIdList.Count == 0
            ? new Dictionary<Guid, decimal>()
            : await dbContext.PosSaleReturnLines.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.Deleted == null && !r.IsVoided && orderIdList.Contains(r.SaleOrderId))
                .GroupBy(r => r.SaleOrderId)
                .Select(g => new { g.Key, Vat = g.Sum(x => x.VatRefund) })
                .ToDictionaryAsync(x => x.Key, x => x.Vat);
        foreach (var o in orders)
        {
            var vatBack = vatRefundByOrder.GetValueOrDefault(o.Id);
            if (returned.TryGetValue(o.Id, out var r) && r.Refund > 0)
                o.Total = Math.Round(o.Total + r.Refund + vatBack, 2);
        }
        if (byInvoice)
            return orders.OrderBy(o => o.SaleDate ?? o.CreatedAt).ToList();

        var slips = await PosSaleReturnLedger.RefundSlipsByReturnDateAsync(dbContext, storeId, fromDt, toDt);
        if (slips.Count > 0)
        {
            var ids = slips.Select(x => x.OrderId).Distinct().ToList();
            // VAT hoàn theo từng phiếu trả — dòng âm ghi đủ số tiền hoàn cho khách.
            var slipVat = await dbContext.PosSaleReturnLines.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.Deleted == null && !r.IsVoided && ids.Contains(r.SaleOrderId))
                .GroupBy(r => new { r.SaleOrderId, r.ReturnNo })
                .Select(g => new { g.Key.SaleOrderId, g.Key.ReturnNo, Vat = g.Sum(x => x.VatRefund) })
                .ToDictionaryAsync(x => (x.SaleOrderId, x.ReturnNo), x => x.Vat);
            // Đơn gốc có thể đã bị xóa mềm (trả hết rồi xóa) — vẫn lấy tên khách / số HĐ.
            var src = await dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
                .Where(o => o.StoreId == storeId && ids.Contains(o.Id))
                .Select(o => new { o.Id, o.OrderNo, o.CustomerName, o.PaymentMethod })
                .ToDictionaryAsync(o => o.Id);
            foreach (var slip in slips.Where(x => x.Refund > 0))
            {
                var o = src.GetValueOrDefault(slip.OrderId);
                orders.Add(new PosSaleOrder
                {
                    OrderNo = slip.ReturnNo,
                    SaleDate = slip.ReturnedAt,
                    CreatedAt = slip.ReturnedAt,
                    Total = -Math.Round(slip.Refund + slipVat.GetValueOrDefault((slip.OrderId, slip.ReturnNo)), 2),
                    CustomerName = o?.CustomerName,
                    PaymentMethod = o?.PaymentMethod ?? "",
                    Note = o == null ? null : $"HĐ {o.OrderNo}",
                    Status = PosSaleOrderStatus.Completed,
                });
            }
        }
        // Doanh thu không qua đơn bán: tiền hợp đồng (báo giá thương mại không tạo đơn), phí sửa chữa bảo hành, cọc khách
        // bỏ. Trước đây sổ / tổng quan thuế chỉ lấy đơn bán: đơn 800 triệu + hợp đồng 400 triệu → báo nhóm 1, «chưa phải
        // nộp thuế» trong khi doanh thu thật 1,2 tỷ. Ghi theo ngày phiếu thu (giờ VN), phiếu đã hủy không tính.
        var otherRevenue = await dbContext.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.Type == CashTransactionType.Income
                        && c.Category != null && HkdNonOrderRevenueCategories.Contains(c.Category.Name)
                        && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7))
            .Select(c => new { c.TransactionCode, c.TransactionDate, c.Amount, c.ContactName, c.PaymentMethod, c.Description, Cat = c.Category!.Name })
            .ToListAsync();
        foreach (var c in otherRevenue)
        {
            var atUtc = c.TransactionDate.AddHours(-7);
            orders.Add(new PosSaleOrder
            {
                OrderNo = c.TransactionCode,
                SaleDate = atUtc,
                CreatedAt = atUtc,
                Total = c.Amount,
                CustomerName = c.ContactName,
                PaymentMethod = c.PaymentMethod == PaymentMethodType.Cash ? "Tiền mặt" : "Chuyển khoản",
                Note = string.IsNullOrWhiteSpace(c.Description) ? c.Cat : c.Description,
                Status = PosSaleOrderStatus.Completed,
            });
        }
        return orders.OrderBy(o => o.SaleDate ?? o.CreatedAt).ToList();
    }

    private const string IssuedInvoiceStatus = "Issued";

    /// <summary>basis=invoice (hoặc «einvoice», «hd», «vat»): chỉ doanh thu đã xuất hóa đơn điện tử.</summary>
    private static bool IsInvoiceBasis(string? basis) =>
        basis?.Trim().ToLowerInvariant() is "invoice" or "einvoice" or "hd" or "vat";

    private static string NormalizePreviewBook(string? book)
    {
        var b = (book ?? "S2a").Trim().ToUpperInvariant().Replace("-HKD", "");
        return b switch
        {
            "S1A" or "S1" => "S1a",
            "S2A" or "S2" => "S2a",
            "S2B" => "S2b",
            "S2C" => "S2c",
            "S2D" => "S2d",
            "S2E" => "S2e",
            _ => "S2a",
        };
    }

    private async Task<HkdProfile> LoadProfileAsync(Guid storeId)
    {
        var settings = await dbContext.AppSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && HkdSettingKeys.Contains(s.Key))
            .ToListAsync();
        var map = settings
            .Where(s => s.Value != null)
            .ToDictionary(s => s.Key, s => s.Value!);
        return new HkdProfile
        {
            TaxGroup = ParseInt(map, "hkd_tax_group", 2),
            TaxCode = map.GetValueOrDefault("hkd_tax_code") ?? "",
            BusinessName = map.GetValueOrDefault("hkd_business_name") ?? "",
            Industry = map.GetValueOrDefault("hkd_industry") ?? "",
            VatPercent = ParseDouble(map, "hkd_vat_percent", 0),
            PitPercent = ParseDouble(map, "hkd_pit_percent", 0),
        };
    }

    private async Task UpsertAsync(Guid storeId, string key, string value, string description)
    {
        var setting = await dbContext.AppSettings.AsTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Key == key);
        if (setting == null)
        {
            dbContext.AppSettings.Add(new AppSettings
            {
                Id = Guid.NewGuid(),
                Key = key,
                Value = value,
                Description = description,
                Group = "Hkd",
                DataType = "string",
                StoreId = storeId,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = CurrentUserId.ToString(),
            });
        }
        else
        {
            setting.Value = value;
            setting.Description = description;
            setting.Group = "Hkd";
            setting.LastModified = DateTime.UtcNow;
            setting.LastModifiedBy = CurrentUserId.ToString();
        }
    }

    /// <summary>
    /// Ngày ghi sổ = ngày lịch VN. Giờ bán / thu chi / nhập hàng lưu UTC — in thẳng .ToString() khiến đơn
    /// 00:00–06:59 sáng ghi sang ngày hôm trước (đơn sáng mùng 1 rơi về cuối tháng trước trên sổ thuế).
    /// </summary>
    /// <summary>
    /// TransactionDate giờ luôn là giờ VN local → lọc theo ngày lịch VN trực tiếp.
    /// </summary>
    private static IQueryable<CashTransaction> CashInPeriod(IQueryable<CashTransaction> q, DateTime fromUtc, DateTime toUtc) =>
        q.Where(t => t.TransactionDate >= fromUtc.AddHours(7) && t.TransactionDate < toUtc.AddHours(7));

    private static string VnDay(DateTime utc) =>
        VnTimeHelper.UtcToVn(utc).ToString("dd/MM/yyyy");

    private static (DateTime fromDt, DateTime toDt, string periodLabel) ResolvePeriod(
        DateTime? from, DateTime? to, bool byInvoice = false)
    {
        // Sổ HKD: ngày lịch VN → cửa sổ UTC+7 (không qua đêm; giờ cắt = 0).
        var vnNow = VnTimeHelper.NowVn().Date;
        var monthStart = new DateTime(vnNow.Year, vnNow.Month, 1);
        var (fromUtc, toUtc, fromVn, toVnEx) =
            ZKTecoADMS.Api.Controllers.Reports.ReportHelpers.PosBusinessRange(
                from ?? monthStart, to ?? vnNow, dayStartHour: 0);
        var label = $"{fromVn:dd/MM/yyyy} - {toVnEx.AddDays(-1):dd/MM/yyyy} (UTC+7)"
            + (byInvoice ? " · theo hóa đơn điện tử đã xuất" : "");
        return (fromUtc, toUtc, label);
    }

    private static string NormalizeRevenueBook(string? book)
    {
        var b = (book ?? "S1a").Trim().ToUpperInvariant().Replace("-HKD", "");
        return b switch
        {
            "S2A" or "S2" => "S2a",
            "S2B" => "S2b",
            _ => "S1a",
        };
    }

    private static string BuildRevenueDescription(PosSaleOrder o, string industry) =>
        o.Total < 0
            ? "Hàng bán bị trả lại" + (string.IsNullOrWhiteSpace(o.Note) ? "" : " — " + o.Note!.Trim())
            : BuildRevenueDescription(o.CustomerName, o.PaymentMethod, industry);

    /// <summary>Tên khách mặc định của đơn không chọn khách.</summary>
    private const string WalkInCustomer = "Bán cho người tiêu dùng";

    /// <summary>
    /// Diễn giải sổ doanh thu: «Bán hàng cho người tiêu dùng — Tiền mặt» / «Bán hàng — Khách A — Chuyển khoản».
    /// Trước đây «Bán hàng — Bán cho người tiêu dùng — Cash»: lặp chữ «Bán» và để mã thanh toán tiếng Anh.
    /// </summary>
    private static string BuildRevenueDescription(
        string? customerName, string? paymentMethod, string industry)
    {
        var name = customerName?.Trim() ?? "";
        var walkIn = name.Length == 0 || name.Equals(WalkInCustomer, StringComparison.OrdinalIgnoreCase);
        var parts = new List<string> { walkIn && name.Length > 0 ? "Bán hàng cho người tiêu dùng" : "Bán hàng" };
        if (!string.IsNullOrWhiteSpace(industry))
            parts.Add(industry.Trim());
        if (!walkIn)
            parts.Add(name);
        var pay = PosFinanceSyncHelper.PaymentMethodVi(paymentMethod);
        if (pay.Length > 0)
            parts.Add(pay);
        return string.Join(" — ", parts);
    }

    /// <summary>
    /// Diễn giải sổ tiền (S2e): phiếu thu bán hàng đã ghi «— tên khách» trong mô tả → không nối thêm lần nữa
    /// (trước đây «… — Bán cho người tiêu dùng — Bán cho người tiêu dùng»); «(Cash)» cũ → «(Tiền mặt)».
    /// </summary>
    private static string CashDescription(string? description, string? contactName)
    {
        var desc = (description ?? "").Trim();
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"\(([A-Za-z]+(?:\s*\+\s*[A-Za-z]+)*)\)",
            m => $"({PosFinanceSyncHelper.PaymentMethodVi(m.Groups[1].Value)})");
        var contact = contactName?.Trim();
        if (string.IsNullOrEmpty(contact) || desc.Contains(contact, StringComparison.OrdinalIgnoreCase))
            return desc;
        return desc.Length == 0 ? contact : $"{desc} — {contact}";
    }

    private static string BuildFilterLabel(HkdProfile profile, string note) =>
        $"Nhóm {profile.TaxGroup}  |  {note}";

    private static string PaymentMethodLabel(PaymentMethodType m) => m switch
    {
        PaymentMethodType.Cash => "Tiền mặt",
        PaymentMethodType.BankTransfer => "Chuyển khoản",
        PaymentMethodType.VietQR => "VietQR",
        PaymentMethodType.Card => "Thẻ",
        _ => m.ToString(),
    };

    private static object DefaultSettings() => new
    {
        taxGroup = 2,
        taxCode = "",
        businessName = "",
        industry = "",
        vatPercent = 0.0,
        pitPercent = 0.0,
        recommendedBooks = RecommendedBooks(2),
    };

    private static object MapSettings(Dictionary<string, string> map)
    {
        var group = ParseInt(map, "hkd_tax_group", 2);
        return new
        {
            taxGroup = group,
            taxCode = map.GetValueOrDefault("hkd_tax_code") ?? "",
            businessName = map.GetValueOrDefault("hkd_business_name") ?? "",
            industry = map.GetValueOrDefault("hkd_industry") ?? "",
            vatPercent = ParseDouble(map, "hkd_vat_percent", 0),
            pitPercent = ParseDouble(map, "hkd_pit_percent", 0),
            recommendedBooks = RecommendedBooks(group),
        };
    }

    private static string[] RecommendedBooks(int group) => group switch
    {
        1 => ["S1a-HKD"],
        3 => ["S2b-HKD", "S2c-HKD", "S2d-HKD", "S2e-HKD"],
        _ => ["S2a-HKD", "S2e-HKD"],
    };

    private static string NullDash(string? v) =>
        string.IsNullOrWhiteSpace(v) ? "—" : v.Trim();

    private static decimal RoundMoney(decimal v) =>
        Math.Round(v, 0, MidpointRounding.AwayFromZero);

    private static double ParseDouble(IReadOnlyDictionary<string, string> map, string key, double fallback) =>
        map.TryGetValue(key, out var v) &&
        double.TryParse(v, NumberStyles.Any, CultureInfo.InvariantCulture, out var d)
            ? d
            : fallback;

    private static int ParseInt(IReadOnlyDictionary<string, string> map, string key, int fallback) =>
        map.TryGetValue(key, out var v) && int.TryParse(v, out var i) ? i : fallback;

    private sealed class HkdProfile
    {
        public int TaxGroup { get; init; }
        public string TaxCode { get; init; } = "";
        public string BusinessName { get; init; } = "";
        public string Industry { get; init; } = "";
        public double VatPercent { get; init; }
        public double PitPercent { get; init; }
    }

    /// <summary>
    /// Đơn giá tồn đầu kỳ S2d = giá trị tồn theo thẻ kho (Σ SL × đơn giá từng lần nhập/xuất) ÷ SL — trước đây lấy giá vốn
    /// HIỆN TẠI nên xuất sổ kỳ cũ sau khi giá nhập đổi ra số dư đầu kỳ khác số dư cuối kỳ trước. Dòng thẻ kho cũ không
    /// có đơn giá → tính theo giá vốn hiện tại; giá trị âm / SL ≤ 0 → giữ giá vốn hiện tại.
    /// </summary>
    private static decimal OpeningUnitCost(decimal qty, decimal costedValue, decimal uncostedQty, decimal currentCost)
    {
        if (qty <= 0) return currentCost;
        var value = costedValue + uncostedQty * currentCost;
        if (value <= 0) return currentCost;
        return Math.Round(value / qty, 2);
    }

    private sealed record S2dProduct(
        string Code,
        string Name,
        string Unit,
        decimal CostPrice,
        decimal OpeningQty);

    public class UpdateHkdSettingsRequest
    {
        public int? TaxGroup { get; set; }
        public string? TaxCode { get; set; }
        public string? BusinessName { get; set; }
        public string? Industry { get; set; }
        public double? VatPercent { get; set; }
        public double? PitPercent { get; set; }
    }
}
