using ClosedXML.Excel;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;
using static ZKTecoADMS.Api.Services.PosDocLineExcel;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Xuất Excel chứng từ kho (phiếu nhập, trả NCC, kiểm kho, xuất kho, chuyển kho): một phiếu (thông tin phiếu + bảng dòng
/// hàng cùng tên cột với file mẫu nhập → sửa rồi nhập lại được) hoặc danh sách theo khoảng ngày (mỗi dòng hàng một dòng,
/// lặp cột phiếu để lọc / pivot). Báo cáo xuất hủy / dùng nội bộ theo lý do / hàng / ngày (cùng giá trị báo cáo KQKD).
/// </summary>
[ApiController]
[Route("api/pos/inventory-docs")]
[Authorize]
public class PosInventoryDocExportController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public const string KindReceipt = "purchase-receipt";
    public const string KindReturn = "purchase-return";
    public const string KindCount = "stock-count";
    public const string KindIssue = "stock-issue";
    public const string KindTransfer = "transfer";
    const int MaxListRows = 50_000;

    public sealed record IssueReportRow(string Key, string Label, decimal Qty, decimal Value, int Count);
    public sealed record IssueReportDto(List<IssueReportRow> Rows, decimal TotalQty, decimal TotalValue, bool CostHidden);

    static string? NormKind(string? kind) => (kind ?? "").Trim().ToLowerInvariant() switch
    {
        "purchase-receipt" or "purchase-receipts" or "receipt" => KindReceipt,
        "purchase-return" or "purchase-returns" => KindReturn,
        "stock-count" or "stock-counts" or "count" => KindCount,
        "stock-issue" or "stock-issues" or "issue" => KindIssue,
        "transfer" or "transfers" or "stock-transfer" => KindTransfer,
        _ => null,
    };

    static string IssueModule(PosStockIssueKind k) => k switch
    {
        PosStockIssueKind.Damage => "PosDamageIssues",
        PosStockIssueKind.InternalUse => "PosInternalUseIssues",
        _ => "PosProducts",
    };

    static PosStockIssueKind? ParseIssueKind(string? s) => (s ?? "").Trim().ToLowerInvariant() switch
    {
        "damage" or "huy" or "xuathuy" => PosStockIssueKind.Damage,
        "internal-use" or "internaluse" or "noibo" => PosStockIssueKind.InternalUse,
        "generic" or "issues" => PosStockIssueKind.Generic,
        _ => null,
    };

    static string KindModule(string kind) => kind switch
    {
        KindReceipt => "PosPurchaseReceipts",
        KindReturn => "PosPurchaseReturns",
        KindCount => "PosStockCounts",
        _ => "PosProducts",
    };

    ActionResult Denied(string what) => StatusCode(403, AppResponse<object>.Fail($"Tài khoản không có quyền xem {what}"));

    Task<bool> CanAsync(string module) => HasModuleActionAsync(module, ModulePermissionAction.View, HttpContext.RequestAborted);

    /// <summary>Kiểm mù: chỉ chủ / quản lý có quyền Sửa phiếu kiểm mới thấy tồn sổ (như PosStockCountsController).</summary>
    async Task<bool> CanSeeBlindSystemAsync() =>
        IsAdmin || (IsManager && await HasModuleActionAsync("PosStockCounts", ModulePermissionAction.Edit));

    static DateTime Vn(DateTime utc) => utc.AddHours(7);

    // ═══════════════════════ Một phiếu ═══════════════════════

    [HttpGet("{kind}/{id:guid}/excel")]
    public async Task<IActionResult> ExportOne(string kind, Guid id)
    {
        var k = NormKind(kind);
        if (k == null) return BadRequest(AppResponse<object>.Fail("Loại chứng từ không hợp lệ"));
        var storeId = RequiredStoreId;
        var bctx = HttpContext.BranchContext();
        var branchNames = (await BranchStockService.GetStoreBranchesAsync(db, storeId)).ToDictionary(b => b.Id, b => b.Name);
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("Phieu");
        string fileNo;

        switch (k)
        {
            case KindReceipt:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu nhập hàng");
                var r = await db.PosStockReceipts.AsNoTracking().Include(x => x.Supplier)
                    .Include(x => x.Lines.Where(l => l.Deleted == null))
                    .ApplyBranchScope(bctx)
                    .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
                if (r == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu nhập"));
                fileNo = r.ReceiptNo;
                var hr = WriteInfo(ws, "PHIẾU NHẬP HÀNG",
                [
                    ("Số phiếu", r.ReceiptNo), ("Ngày nhập", Vn(r.ImportDate ?? r.CreatedAt)), ("Trạng thái", ReceiptStatus(r.Status)),
                    ("Nhà cung cấp", r.Supplier == null ? "" : $"{r.Supplier.Name} ({r.Supplier.SupplierCode})"),
                    ("Chi nhánh", BranchName(branchNames, r.BranchId)), ("Người lập", r.CreatedBy ?? ""),
                    ("Hóa đơn đầu vào", InvoiceLabel(r.InputInvoiceSerial, r.InputInvoiceNo, r.InputInvoiceDate)),
                    ("Tổng tiền hàng", r.TotalCost), ("Tiền VAT", r.TotalVat), ("Giảm giá phiếu", r.DiscountAmount),
                    ("Tổng cộng", r.GrandTotal), ("Đã trả", r.PaidAmount), ("Ghi chú", r.Note ?? ""),
                ]);
                var (h, rows) = await ReceiptRowsAsync([r], withDoc: false, branchNames);
                WriteTable(ws, hr, h, rows);
                break;
            }
            case KindReturn:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu trả hàng nhập");
                var r = await db.PosPurchaseReturns.AsNoTracking().Include(x => x.Supplier)
                    .Include(x => x.Lines.Where(l => l.Deleted == null))
                    .ApplyBranchScope(bctx)
                    .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
                if (r == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu trả hàng"));
                fileNo = r.ReturnNo;
                var hr = WriteInfo(ws, "PHIẾU TRẢ HÀNG NHẬP",
                [
                    ("Số phiếu", r.ReturnNo), ("Ngày trả", Vn(r.ReturnDate ?? r.CreatedAt)), ("Trạng thái", ReturnStatus(r.Status)),
                    ("Nhà cung cấp", r.Supplier == null ? "" : $"{r.Supplier.Name} ({r.Supplier.SupplierCode})"),
                    ("Chi nhánh", BranchName(branchNames, r.BranchId)), ("Người lập", r.CreatedBy ?? ""),
                    ("Tổng tiền hàng", r.TotalAmount), ("Tiền VAT", r.TotalVat), ("Giảm giá phiếu", r.DiscountAmount),
                    ("NCC cần trả", r.RefundDue), ("Đã nhận", r.RefundReceived), ("Ghi chú", r.Note ?? ""),
                ]);
                var (h, rows) = await ReturnRowsAsync([r], withDoc: false, branchNames);
                WriteTable(ws, hr, h, rows);
                break;
            }
            case KindCount:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu kiểm kho");
                var c = await db.PosStockCounts.AsNoTracking()
                    .Include(x => x.Lines.Where(l => l.Deleted == null))
                    .ApplyBranchScope(bctx)
                    .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
                if (c == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu kiểm kho"));
                fileNo = c.CountNo;
                var hideSystem = c.IsBlind && !await CanSeeBlindSystemAsync();
                var showCost = !hideSystem && await CanViewCostAsync();
                var counted = c.Lines.Where(l => l.CountedQty.HasValue).ToList();
                var info = new List<(string, object?)>
                {
                    ("Số phiếu", c.CountNo), ("Tên phiếu", c.Name), ("Ngày", Vn(c.CompletedAt ?? c.CreatedAt)),
                    ("Trạng thái", CountStatus(c.Status)), ("Chi nhánh", BranchName(branchNames, c.BranchId)),
                    ("Người lập", c.CreatedBy ?? ""), ("Kiểm mù", c.IsBlind ? "Có" : "Không"),
                    ("Tổng SL thực tế", counted.Sum(l => l.CountedQty!.Value)),
                };
                if (!hideSystem)
                {
                    info.Add(("Tổng lệch", counted.Sum(l => l.CountedQty!.Value - l.SystemQty)));
                    if (showCost) info.Add(("Tổng giá trị lệch", counted.Sum(l => (l.CountedQty!.Value - l.SystemQty) * l.CostPrice)));
                }
                info.Add(("Ghi chú", c.Note ?? ""));
                var hr = WriteInfo(ws, "PHIẾU KIỂM KHO", info);
                var (h, rows) = await CountRowsAsync([c], withDoc: false, branchNames, hideSystem, showCost);
                WriteTable(ws, hr, h, rows);
                break;
            }
            case KindIssue:
            {
                var s = await db.PosStockIssues.AsNoTracking()
                    .Include(x => x.Lines.Where(l => l.Deleted == null))
                    .ApplyBranchScope(bctx)
                    .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
                if (s == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu xuất kho"));
                if (!await CanAsync(IssueModule(s.Kind))) return Denied(IssueKindLabel(s.Kind).ToLowerInvariant());
                fileNo = s.IssueNo;
                var showCost = await CanViewCostAsync();
                var info = new List<(string, object?)>
                {
                    ("Số phiếu", s.IssueNo), ("Loại phiếu", IssueKindLabel(s.Kind)), ("Ngày xuất", Vn(s.IssuedAt ?? s.CreatedAt)),
                    ("Trạng thái", IssueStatus(s.Status)), ("Chi nhánh", BranchName(branchNames, s.BranchId)),
                    ("Người lập", s.CreatedBy ?? ""), ("Lý do", s.Reason ?? ""), ("Người nhận", s.RecipientName ?? ""),
                    ("Tổng số lượng", s.TotalQty),
                };
                if (showCost) info.Add(("Tổng giá trị", s.TotalValue));
                info.Add(("Ghi chú", s.Note ?? ""));
                var hr = WriteInfo(ws, IssueKindLabel(s.Kind).ToUpperInvariant(), info);
                var (h, rows) = await IssueRowsAsync([s], withDoc: false, branchNames, showCost);
                WriteTable(ws, hr, h, rows);
                break;
            }
            default:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu chuyển kho");
                var t = await db.PosStockTransfers.AsNoTracking().Include(x => x.Lines)
                    .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
                if (t == null || (bctx != null && !(bctx.CanAccess(t.FromBranchId) || bctx.CanAccess(t.ToBranchId))))
                    return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu chuyển kho"));
                fileNo = t.TransferNo;
                var hr = WriteInfo(ws, "PHIẾU CHUYỂN KHO",
                [
                    ("Số phiếu", t.TransferNo), ("Ngày tạo", Vn(t.CreatedAt)), ("Trạng thái", TransferStatus(t.Status)),
                    ("Kho đi", BranchName(branchNames, t.FromBranchId)), ("Kho đến", BranchName(branchNames, t.ToBranchId)),
                    ("Người lập", t.CreatedByName ?? ""), ("Ngày gửi", t.SentAt.HasValue ? Vn(t.SentAt.Value) : null),
                    ("Ngày nhận", t.ReceivedAt.HasValue ? Vn(t.ReceivedAt.Value) : null),
                    ("Tổng số lượng", t.Lines.Sum(l => l.Qty)), ("Ghi chú", t.Note ?? ""),
                ]);
                var (h, rows) = await TransferRowsAsync([t], withDoc: false, branchNames);
                WriteTable(ws, hr, h, rows);
                break;
            }
        }

        return File(Save(wb), XlsxMime, $"{FileTag(k)}_{SafeName(fileNo)}.xlsx");
    }

    // ═══════════════════════ Danh sách theo khoảng ngày ═══════════════════════

    [HttpGet("{kind}/excel")]
    public async Task<IActionResult> ExportList(
        string kind, [FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] string? status,
        [FromQuery] Guid? branchId, [FromQuery] string? issueKind, [FromQuery] Guid? supplierId)
    {
        var k = NormKind(kind);
        if (k == null) return BadRequest(AppResponse<object>.Fail("Loại chứng từ không hợp lệ"));
        if (from == null || to == null) return BadRequest(AppResponse<object>.Fail("Chọn khoảng ngày (từ ngày – đến ngày)"));
        if ((to.Value.Date - from.Value.Date).TotalDays > 1100)
            return BadRequest(AppResponse<object>.Fail("Khoảng ngày tối đa 3 năm"));
        var storeId = RequiredStoreId;
        var bctx = HttpContext.BranchContext();
        if (branchId.HasValue && bctx != null && !bctx.CanAccess(branchId))
            return StatusCode(403, AppResponse<object>.Fail("Bạn không có quyền xem chi nhánh này"));
        var range = VnTimeHelper.ResolvePosBusinessRange(from, to);
        var f = range.fromUtc;
        var t2 = range.toUtcExclusive;
        var hq = bctx?.HeadquarterBranchId ?? Guid.Empty;
        var branchNames = (await BranchStockService.GetStoreBranchesAsync(db, storeId)).ToDictionary(b => b.Id, b => b.Name);
        string[] headers;
        List<object?[]> rows;
        string title;

        switch (k)
        {
            case KindReceipt:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu nhập hàng");
                var q = db.PosStockReceipts.AsNoTracking().Include(x => x.Supplier)
                    .Where(x => x.StoreId == storeId && x.Deleted == null &&
                                (x.ImportDate ?? x.CreatedAt) >= f && (x.ImportDate ?? x.CreatedAt) < t2)
                    .ApplyBranchScope(bctx);
                if (branchId.HasValue) q = q.Where(x => (x.BranchId ?? hq) == branchId);
                if (supplierId.HasValue) q = q.Where(x => x.SupplierId == supplierId);
                if (ParseEnum<PosPurchaseReceiptStatus>(status) is { } st) q = q.Where(x => x.Status == st);
                var n = await db.PosStockReceiptLines.CountAsync(l => l.Deleted == null && q.Select(x => x.Id).Contains(l.ReceiptId));
                if (n > MaxListRows) return TooMany(n);
                var docs = await q.Include(x => x.Lines.Where(l => l.Deleted == null))
                    .OrderBy(x => x.ImportDate ?? x.CreatedAt).ThenBy(x => x.ReceiptNo).ToListAsync();
                (headers, rows) = await ReceiptRowsAsync(docs, withDoc: true, branchNames);
                title = "DANH SÁCH PHIẾU NHẬP HÀNG";
                break;
            }
            case KindReturn:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu trả hàng nhập");
                var q = db.PosPurchaseReturns.AsNoTracking().Include(x => x.Supplier)
                    .Where(x => x.StoreId == storeId && x.Deleted == null &&
                                (x.ReturnDate ?? x.CreatedAt) >= f && (x.ReturnDate ?? x.CreatedAt) < t2)
                    .ApplyBranchScope(bctx);
                if (branchId.HasValue) q = q.Where(x => (x.BranchId ?? hq) == branchId);
                if (supplierId.HasValue) q = q.Where(x => x.SupplierId == supplierId);
                if (ParseEnum<PosPurchaseReturnStatus>(status) is { } st) q = q.Where(x => x.Status == st);
                var n = await db.PosPurchaseReturnLines.CountAsync(l => l.Deleted == null && q.Select(x => x.Id).Contains(l.ReturnId));
                if (n > MaxListRows) return TooMany(n);
                var docs = await q.Include(x => x.Lines.Where(l => l.Deleted == null))
                    .OrderBy(x => x.ReturnDate ?? x.CreatedAt).ThenBy(x => x.ReturnNo).ToListAsync();
                (headers, rows) = await ReturnRowsAsync(docs, withDoc: true, branchNames);
                title = "DANH SÁCH PHIẾU TRẢ HÀNG NHẬP";
                break;
            }
            case KindCount:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu kiểm kho");
                var q = db.PosStockCounts.AsNoTracking()
                    .Where(x => x.StoreId == storeId && x.Deleted == null &&
                                (x.CompletedAt ?? x.CreatedAt) >= f && (x.CompletedAt ?? x.CreatedAt) < t2)
                    .ApplyBranchScope(bctx);
                if (branchId.HasValue) q = q.Where(x => (x.BranchId ?? hq) == branchId);
                if (ParseEnum<PosStockCountStatus>(status) is { } st) q = q.Where(x => x.Status == st);
                var n = await db.PosStockCountLines.CountAsync(l => l.Deleted == null && q.Select(x => x.Id).Contains(l.CountId));
                if (n > MaxListRows) return TooMany(n);
                var docs = await q.Include(x => x.Lines.Where(l => l.Deleted == null))
                    .OrderBy(x => x.CompletedAt ?? x.CreatedAt).ThenBy(x => x.CountNo).ToListAsync();
                // Có phiếu kiểm mù mà người xem không được thấy tồn sổ → bỏ cột tồn sổ / lệch cho cả file.
                var hideSystem = docs.Any(d => d.IsBlind) && !await CanSeeBlindSystemAsync();
                var showCost = !hideSystem && await CanViewCostAsync();
                (headers, rows) = await CountRowsAsync(docs, withDoc: true, branchNames, hideSystem, showCost);
                title = "DANH SÁCH PHIẾU KIỂM KHO";
                break;
            }
            case KindIssue:
            {
                var kinds = new List<PosStockIssueKind>();
                var wanted = ParseIssueKind(issueKind);
                foreach (var ik in new[] { PosStockIssueKind.Damage, PosStockIssueKind.InternalUse, PosStockIssueKind.Generic })
                    if ((wanted == null || wanted == ik) && await CanAsync(IssueModule(ik))) kinds.Add(ik);
                if (kinds.Count == 0) return Denied("phiếu xuất kho");
                var q = db.PosStockIssues.AsNoTracking()
                    .Where(x => x.StoreId == storeId && x.Deleted == null && kinds.Contains(x.Kind) &&
                                (x.IssuedAt ?? x.CreatedAt) >= f && (x.IssuedAt ?? x.CreatedAt) < t2)
                    .ApplyBranchScope(bctx);
                if (branchId.HasValue) q = q.Where(x => (x.BranchId ?? hq) == branchId);
                if (ParseEnum<PosStockIssueStatus>(status) is { } st) q = q.Where(x => x.Status == st);
                var n = await db.PosStockIssueLines.CountAsync(l => l.Deleted == null && q.Select(x => x.Id).Contains(l.IssueId));
                if (n > MaxListRows) return TooMany(n);
                var docs = await q.Include(x => x.Lines.Where(l => l.Deleted == null))
                    .OrderBy(x => x.IssuedAt ?? x.CreatedAt).ThenBy(x => x.IssueNo).ToListAsync();
                (headers, rows) = await IssueRowsAsync(docs, withDoc: true, branchNames, await CanViewCostAsync());
                title = wanted == null ? "DANH SÁCH PHIẾU XUẤT KHO" : $"DANH SÁCH {IssueKindLabel(wanted.Value).ToUpperInvariant()}";
                break;
            }
            default:
            {
                if (!await CanAsync(KindModule(k))) return Denied("phiếu chuyển kho");
                var q = db.PosStockTransfers.AsNoTracking()
                    .Where(x => x.StoreId == storeId && x.CreatedAt >= f && x.CreatedAt < t2);
                if (branchId.HasValue) q = q.Where(x => x.FromBranchId == branchId || x.ToBranchId == branchId);
                if (bctx?.AllowedBranchIds is { } allowed)
                {
                    var list = allowed.ToList();
                    q = q.Where(x => list.Contains(x.FromBranchId) || list.Contains(x.ToBranchId));
                }
                if (ParseEnum<PosStockTransferStatus>(status) is { } st) q = q.Where(x => x.Status == st);
                var n = await db.PosStockTransferLines.CountAsync(l => q.Select(x => x.Id).Contains(l.TransferId));
                if (n > MaxListRows) return TooMany(n);
                var docs = await q.Include(x => x.Lines).OrderBy(x => x.CreatedAt).ThenBy(x => x.TransferNo).ToListAsync();
                (headers, rows) = await TransferRowsAsync(docs, withDoc: true, branchNames);
                title = "DANH SÁCH PHIẾU CHUYỂN KHO";
                break;
            }
        }

        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("DanhSach");
        var info = new List<(string, object?)>
        {
            ("Từ ngày", from.Value.Date), ("Đến ngày", to.Value.Date), ("Số dòng", rows.Count),
        };
        if (branchId.HasValue) info.Add(("Chi nhánh", BranchName(branchNames, branchId)));
        var hr = WriteInfo(ws, title, info);
        WriteTable(ws, hr, headers, rows);
        return File(Save(wb), XlsxMime, $"DS_{FileTag(k)}_{from:yyyyMMdd}_{to:yyyyMMdd}.xlsx");
    }

    ActionResult TooMany(int n) => BadRequest(AppResponse<object>.Fail(
        $"Có {n:N0} dòng hàng — quá {MaxListRows:N0} dòng cho một file. Thu hẹp khoảng ngày hoặc lọc theo chi nhánh."));

    // ═══════════════════════ Báo cáo xuất hủy / dùng nội bộ ═══════════════════════

    /// <summary>
    /// Giá trị xuất hủy / dùng nội bộ trong kỳ theo lý do / hàng / ngày. Tính từ thẻ kho của phiếu xuất như báo cáo KQKD:
    /// SL = −Σ biến động, giá trị = −Σ biến động × giá vốn của dòng thẻ kho (hủy phiếu xuất tự trừ lại).
    /// </summary>
    [HttpGet("issue-report")]
    public async Task<ActionResult<AppResponse<IssueReportDto>>> IssueReport(
        [FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] Guid? branchId,
        [FromQuery] string? issueKind, [FromQuery] string? groupBy)
    {
        var (dto, err, code) = await BuildIssueReportAsync(from, to, branchId, issueKind, groupBy);
        if (err != null) return StatusCode(code, AppResponse<IssueReportDto>.Fail(err));
        return Ok(AppResponse<IssueReportDto>.Success(dto));
    }

    [HttpGet("issue-report/excel")]
    public async Task<IActionResult> IssueReportExcel(
        [FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] Guid? branchId,
        [FromQuery] string? issueKind, [FromQuery] string? groupBy)
    {
        var (dto, err, code) = await BuildIssueReportAsync(from, to, branchId, issueKind, groupBy);
        if (err != null) return StatusCode(code, AppResponse<object>.Fail(err));
        var g = NormGroup(groupBy);
        var kind = ParseIssueKind(issueKind);
        var kindLabel = kind is PosStockIssueKind.Damage ? "XUẤT HỦY" : kind is PosStockIssueKind.InternalUse ? "XUẤT DÙNG NỘI BỘ" : "XUẤT HỦY / DÙNG NỘI BỘ";
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("BaoCao");
        var storeId = RequiredStoreId;
        var info = new List<(string, object?)>
        {
            ("Từ ngày", (from ?? VnTimeHelper.NowVnWall().Date).Date), ("Đến ngày", (to ?? from ?? VnTimeHelper.NowVnWall().Date).Date),
            ("Nhóm theo", g switch { "product" => "Hàng hóa", "day" => "Ngày", _ => "Lý do" }),
            ("Tổng số lượng", dto!.TotalQty),
        };
        if (!dto.CostHidden) info.Add(("Tổng giá trị", dto.TotalValue));
        if (branchId.HasValue)
        {
            var names = (await BranchStockService.GetStoreBranchesAsync(db, storeId)).ToDictionary(b => b.Id, b => b.Name);
            info.Add(("Chi nhánh", BranchName(names, branchId)));
        }
        var hr = WriteInfo(ws, $"BÁO CÁO {kindLabel}", info);
        var first = g switch { "product" => "Hàng hóa", "day" => "Ngày", _ => "Lý do" };
        string[] headers = dto.CostHidden ? [first, "Số lượng", "Số phiếu"] : [first, "Số lượng", "Giá trị", "Số phiếu"];
        WriteTable(ws, hr, headers, dto.Rows.Select(r => dto.CostHidden
            ? new object?[] { r.Label, r.Qty, r.Count }
            : new object?[] { r.Label, r.Qty, r.Value, r.Count }));
        return File(Save(wb), XlsxMime, $"BaoCao_XuatHuy_{(from ?? VnTimeHelper.NowVnWall().Date):yyyyMMdd}_{(to ?? from ?? VnTimeHelper.NowVnWall().Date):yyyyMMdd}.xlsx");
    }

    static string NormGroup(string? g) => (g ?? "").Trim().ToLowerInvariant() switch
    {
        "product" or "hang" => "product",
        "day" or "date" or "ngay" => "day",
        _ => "reason",
    };

    async Task<(IssueReportDto? Dto, string? Error, int Code)> BuildIssueReportAsync(
        DateTime? from, DateTime? to, Guid? branchId, string? issueKind, string? groupBy)
    {
        var storeId = RequiredStoreId;
        if (from == null || to == null) return (null, "Chọn khoảng ngày (từ ngày – đến ngày)", 400);
        if ((to.Value.Date - from.Value.Date).TotalDays > 1100) return (null, "Khoảng ngày tối đa 3 năm", 400);
        var wanted = ParseIssueKind(issueKind);
        if (wanted == PosStockIssueKind.Generic) wanted = null;
        var kinds = new List<PosStockIssueKind>();
        foreach (var ik in new[] { PosStockIssueKind.Damage, PosStockIssueKind.InternalUse })
            if ((wanted == null || wanted == ik) && await CanAsync(IssueModule(ik))) kinds.Add(ik);
        if (kinds.Count == 0) return (null, "Tài khoản không có quyền xem phiếu xuất hủy / dùng nội bộ", 403);
        var bctx = HttpContext.BranchContext();
        if (branchId.HasValue && bctx != null && !bctx.CanAccess(branchId))
            return (null, "Bạn không có quyền xem chi nhánh này", 403);

        var range = VnTimeHelper.ResolvePosBusinessRange(from, to);
        var f = range.fromUtc;
        var t2 = range.toUtcExclusive;
        var hq = bctx?.HeadquarterBranchId ?? Guid.Empty;
        var q = db.PosStockTransactions.AsNoTracking()
            .ApplyBranchScope(bctx)
            .Where(t => t.StoreId == storeId && t.Deleted == null && t.IsActive && t.StockIssueId != null &&
                        kinds.Contains(t.StockIssue!.Kind) && t.CreatedAt >= f && t.CreatedAt < t2);
        if (branchId.HasValue) q = q.Where(t => (t.BranchId ?? hq) == branchId);

        var raw = await q.Select(t => new
            {
                t.StockIssueId, t.ProductId, t.CreatedAt,
                Reason = t.StockIssue!.Reason,
                ProductName = t.Product != null ? t.Product.Name : "",
                ProductCode = t.Product != null ? t.Product.ProductCode : "",
                Qty = -t.QtyChange,
                Value = -t.QtyChange * (t.UnitCost ?? 0),
            })
            .ToListAsync();
        var g = NormGroup(groupBy);
        var rows = g switch
        {
            "product" => raw.GroupBy(r => r.ProductId)
                .Select(x => new IssueReportRow(x.Key.ToString(), $"{x.First().ProductName} ({x.First().ProductCode})",
                    x.Sum(r => r.Qty), x.Sum(r => r.Value), x.Select(r => r.StockIssueId).Distinct().Count()))
                .OrderByDescending(r => r.Value).ThenByDescending(r => r.Qty).ToList(),
            "day" => raw.GroupBy(r => Vn(r.CreatedAt).Date)
                .OrderBy(x => x.Key)
                .Select(x => new IssueReportRow(x.Key.ToString("yyyy-MM-dd"), x.Key.ToString("dd/MM/yyyy"),
                    x.Sum(r => r.Qty), x.Sum(r => r.Value), x.Select(r => r.StockIssueId).Distinct().Count()))
                .ToList(),
            _ => raw.GroupBy(r => PosDocLineResolver.Fold(r.Reason))
                .Select(x =>
                {
                    // «Hỏng» và «hỏng » là một lý do: lấy cách viết hay gặp nhất, bằng nhau thì chữ hoa đầu — trước đây lấy dòng
                    // đầu tiên máy chủ trả về nên tên lý do đổi qua đổi lại giữa các lần xem.
                    var label = x.Select(r => r.Reason?.Trim()).Where(s => !string.IsNullOrEmpty(s)).GroupBy(s => s!)
                        .OrderByDescending(s => s.Count()).ThenByDescending(s => char.IsUpper(s.Key[0]))
                        .ThenBy(s => s.Key, StringComparer.Ordinal).FirstOrDefault()?.Key ?? "(Không ghi lý do)";
                    return new IssueReportRow(x.Key, label, x.Sum(r => r.Qty), x.Sum(r => r.Value),
                        x.Select(r => r.StockIssueId).Distinct().Count());
                })
                .OrderByDescending(r => r.Value).ThenByDescending(r => r.Qty).ToList(),
        };
        rows = rows.Where(r => r.Qty != 0 || r.Value != 0).ToList();
        var costHidden = !await CanViewCostAsync();
        if (costHidden) rows = rows.Select(r => r with { Value = 0 }).ToList();
        return (new IssueReportDto(rows, rows.Sum(r => r.Qty), rows.Sum(r => r.Value), costHidden), null, 200);
    }

    // ═══════════════════════ Dòng hàng theo loại phiếu ═══════════════════════

    sealed record Ident(string Code, string Name, string Variant, string BaseUnit);

    /// <summary>Mã / tên / biến thể để in: biến thể có SKU → SKU (nhập lại khớp thẳng biến thể); không thì mã hàng + tên biến thể.</summary>
    async Task<Func<Guid, Guid?, string?, string?, Ident>> IdentifierAsync(IEnumerable<Guid> productIds, IEnumerable<Guid?> variantIds)
    {
        var pids = productIds.Distinct().ToList();
        var vids = variantIds.Where(v => v.HasValue).Select(v => v!.Value).Distinct().ToList();
        var products = pids.Count == 0 ? [] : await db.PosProducts.AsNoTracking()
            .Where(p => pids.Contains(p.Id))
            .Select(p => new { p.Id, p.ProductCode, p.Name, p.BaseUnitName })
            .ToDictionaryAsync(p => p.Id);
        var variants = vids.Count == 0 ? [] : await db.PosProductVariants.AsNoTracking()
            .Where(v => vids.Contains(v.Id))
            .Select(v => new { v.Id, v.Name, v.SkuCode, v.AttributeJson })
            .ToDictionaryAsync(v => v.Id);
        return (pid, vid, storedCode, storedName) =>
        {
            products.TryGetValue(pid, out var p);
            var code = p?.ProductCode ?? storedCode ?? "";
            var variant = "";
            if (vid is Guid v && variants.TryGetValue(v, out var vi))
            {
                var unitOnly = PosVariantStockHelper.IsUnitOnlyVariant(vi.AttributeJson);
                if (!string.IsNullOrWhiteSpace(vi.SkuCode)) code = vi.SkuCode;
                // Biến thể chỉ là ĐVT (thùng / lốc): ĐVT nằm ở cột ĐVT, cột Biến thể để trống.
                if (!unitOnly) variant = vi.Name;
            }
            return new Ident(code, p?.Name ?? storedName ?? "", variant, p?.BaseUnitName ?? "");
        };
    }

    static object?[] Concat(object?[] a, object?[] b) => [.. a, .. b];

    async Task<(string[], List<object?[]>)> ReceiptRowsAsync(
        List<PosStockReceipt> docs, bool withDoc, Dictionary<Guid, string> branches)
    {
        var lines = docs.SelectMany(d => d.Lines.Select(l => (d, l))).ToList();
        var id = await IdentifierAsync(lines.Select(x => x.l.ProductId), lines.Select(x => x.l.VariantId));
        string[] docCols = ["Số phiếu", "Ngày nhập", "Trạng thái", "Nhà cung cấp", "Chi nhánh", "Hóa đơn đầu vào"];
        string[] lineCols = [ColCode, "Tên hàng", ColVariant, ColUnit, ColQty, ColPrice, ColDiscount, ColVat, ColLot, ColMfg,
            ColExpiry, ColSerial, ColNote, "Thành tiền"];
        var rows = lines.OrderBy(x => docs.IndexOf(x.d)).ThenBy(x => x.l.CreatedAt).Select(x =>
        {
            var (d, l) = x;
            var n = id(l.ProductId, l.VariantId, l.ProductCode, l.ProductName);
            object?[] line = [n.Code, n.Name, n.Variant, l.UnitName ?? n.BaseUnit, l.Qty, l.CostPrice, l.DiscountAmount,
                l.VatRate, l.LotNo ?? "", l.ManufactureDate, l.ExpiryDate,
                string.Join(", ", PosSerialRegistry.Parse(l.SerialNumbersText)), l.LineNote ?? "", l.LineTotal];
            return withDoc
                ? Concat([d.ReceiptNo, Vn(d.ImportDate ?? d.CreatedAt), ReceiptStatus(d.Status), d.Supplier?.Name ?? "",
                    BranchName(branches, d.BranchId), InvoiceLabel(d.InputInvoiceSerial, d.InputInvoiceNo, null)], line)
                : line;
        }).ToList();
        return (withDoc ? [.. docCols, .. lineCols] : lineCols, rows);
    }

    async Task<(string[], List<object?[]>)> ReturnRowsAsync(
        List<PosPurchaseReturn> docs, bool withDoc, Dictionary<Guid, string> branches)
    {
        var lines = docs.SelectMany(d => d.Lines.Select(l => (d, l))).ToList();
        var id = await IdentifierAsync(lines.Select(x => x.l.ProductId), lines.Select(x => x.l.VariantId));
        string[] docCols = ["Số phiếu", "Ngày trả", "Trạng thái", "Nhà cung cấp", "Chi nhánh"];
        string[] lineCols = [ColCode, "Tên hàng", ColVariant, ColUnit, ColQty, ColPrice, ColDiscount, ColVat, ColLot, ColMfg,
            ColExpiry, ColSerial, ColNote, "Thành tiền"];
        var rows = lines.OrderBy(x => docs.IndexOf(x.d)).ThenBy(x => x.l.CreatedAt).Select(x =>
        {
            var (d, l) = x;
            var n = id(l.ProductId, l.VariantId, l.ProductCode, l.ProductName);
            object?[] line = [n.Code, n.Name, n.Variant, l.UnitName ?? n.BaseUnit, l.Qty, l.CostPrice, l.DiscountAmount,
                l.VatRate, "", null, null, string.Join(", ", PosSerialRegistry.Parse(l.SerialNumbersText)),
                l.LineNote ?? "", l.LineTotal];
            return withDoc
                ? Concat([d.ReturnNo, Vn(d.ReturnDate ?? d.CreatedAt), ReturnStatus(d.Status), d.Supplier?.Name ?? "",
                    BranchName(branches, d.BranchId)], line)
                : line;
        }).ToList();
        return (withDoc ? [.. docCols, .. lineCols] : lineCols, rows);
    }

    async Task<(string[], List<object?[]>)> CountRowsAsync(
        List<PosStockCount> docs, bool withDoc, Dictionary<Guid, string> branches, bool hideSystem, bool showCost)
    {
        var lines = docs.SelectMany(d => d.Lines.Select(l => (d, l))).ToList();
        var id = await IdentifierAsync(lines.Select(x => x.l.ProductId), lines.Select(x => x.l.VariantId));
        string[] docCols = ["Số phiếu", "Ngày", "Trạng thái", "Chi nhánh"];
        var lineCols = new List<string> { ColCode, "Tên hàng", ColVariant, ColUnit, ColCountQty, ColNote };
        if (!hideSystem)
        {
            lineCols.AddRange(["Tồn sổ", "Thực tế", "Lệch"]);
            if (showCost) lineCols.Add("Giá trị lệch");
        }
        else lineCols.Add("Thực tế");
        var rows = lines.OrderBy(x => docs.IndexOf(x.d)).ThenBy(x => x.l.CreatedAt).Select(x =>
        {
            var (d, l) = x;
            var n = id(l.ProductId, l.VariantId, l.ProductCode, l.ProductName);
            var line = new List<object?> { n.Code, n.Name, n.Variant, l.UnitName ?? n.BaseUnit, l.CountedQty, "" };
            if (!hideSystem)
            {
                var diff = l.CountedQty.HasValue ? l.CountedQty.Value - l.SystemQty : (decimal?)null;
                line.AddRange([l.SystemQty, l.CountedQty, diff]);
                if (showCost) line.Add(diff.HasValue ? diff.Value * l.CostPrice : null);
            }
            else line.Add(l.CountedQty);
            object?[] arr = [.. line];
            return withDoc
                ? Concat([d.CountNo, Vn(d.CompletedAt ?? d.CreatedAt), CountStatus(d.Status), BranchName(branches, d.BranchId)], arr)
                : arr;
        }).ToList();
        return (withDoc ? [.. docCols, .. lineCols] : [.. lineCols], rows);
    }

    async Task<(string[], List<object?[]>)> IssueRowsAsync(
        List<PosStockIssue> docs, bool withDoc, Dictionary<Guid, string> branches, bool showCost)
    {
        var lines = docs.SelectMany(d => d.Lines.Select(l => (d, l))).ToList();
        var id = await IdentifierAsync(lines.Select(x => x.l.ProductId), lines.Select(x => x.l.VariantId));
        string[] docCols = ["Số phiếu", "Ngày xuất", "Loại phiếu", "Trạng thái", "Chi nhánh"];
        var lineCols = new List<string> { ColCode, "Tên hàng", ColVariant, ColUnit, ColQty, ColNote };
        if (showCost) lineCols.AddRange(["Giá vốn", "Giá trị"]);
        lineCols.Add("Lý do");
        var rows = lines.OrderBy(x => docs.IndexOf(x.d)).ThenBy(x => x.l.CreatedAt).Select(x =>
        {
            var (d, l) = x;
            var n = id(l.ProductId, l.VariantId, l.ProductCode, l.ProductName);
            var line = new List<object?> { n.Code, n.Name, n.Variant, l.UnitName ?? n.BaseUnit, l.Qty, l.LineNote ?? "" };
            if (showCost) line.AddRange([l.CostPrice, l.Qty * l.CostPrice]);
            line.Add(d.Reason ?? "");
            object?[] arr = [.. line];
            return withDoc
                ? Concat([d.IssueNo, Vn(d.IssuedAt ?? d.CreatedAt), IssueKindLabel(d.Kind), IssueStatus(d.Status),
                    BranchName(branches, d.BranchId)], arr)
                : arr;
        }).ToList();
        return (withDoc ? [.. docCols, .. lineCols] : [.. lineCols], rows);
    }

    async Task<(string[], List<object?[]>)> TransferRowsAsync(
        List<PosStockTransfer> docs, bool withDoc, Dictionary<Guid, string> branches)
    {
        var lines = docs.SelectMany(d => d.Lines.Select(l => (d, l))).ToList();
        var id = await IdentifierAsync(lines.Select(x => x.l.ProductId), lines.Select(x => x.l.VariantId));
        string[] docCols = ["Số phiếu", "Ngày tạo", "Trạng thái", "Kho đi", "Kho đến"];
        string[] lineCols = [ColCode, "Tên hàng", ColVariant, ColUnit, ColQty, "Đã nhận", "Hao hụt"];
        var rows = lines.OrderBy(x => docs.IndexOf(x.d)).ThenBy(x => x.l.ProductName).Select(x =>
        {
            var (d, l) = x;
            var n = id(l.ProductId, l.VariantId, l.Sku, l.ProductName);
            object?[] line = [n.Code, n.Name, n.Variant, l.Unit ?? n.BaseUnit, l.Qty, l.ReceivedQty, l.WrittenOffQty];
            return withDoc
                ? Concat([d.TransferNo, Vn(d.CreatedAt), TransferStatus(d.Status), BranchName(branches, d.FromBranchId),
                    BranchName(branches, d.ToBranchId)], line)
                : line;
        }).ToList();
        return (withDoc ? [.. docCols, .. lineCols] : lineCols, rows);
    }

    // ═══════════════════════ Nhãn ═══════════════════════

    static T? ParseEnum<T>(string? s) where T : struct, Enum =>
        string.IsNullOrWhiteSpace(s) ? null
        : Enum.TryParse<T>(s.Trim(), true, out var v) && Enum.IsDefined(v) ? v : null;

    static string BranchName(Dictionary<Guid, string> names, Guid? id) =>
        id is Guid g && names.TryGetValue(g, out var n) ? n : "";

    static string InvoiceLabel(string? serial, string? no, DateTime? date)
    {
        if (string.IsNullOrWhiteSpace(no)) return "";
        var s = string.IsNullOrWhiteSpace(serial) ? no.Trim() : $"{serial.Trim()} - {no.Trim()}";
        return date.HasValue ? $"{s} ngày {date:dd/MM/yyyy}" : s;
    }

    static string ReceiptStatus(PosPurchaseReceiptStatus s) => s switch
    {
        PosPurchaseReceiptStatus.Draft => "Phiếu tạm",
        PosPurchaseReceiptStatus.Completed => "Đã nhập hàng",
        _ => "Đã hủy",
    };

    static string ReturnStatus(PosPurchaseReturnStatus s) => s switch
    {
        PosPurchaseReturnStatus.Draft => "Phiếu tạm",
        PosPurchaseReturnStatus.Completed => "Đã trả hàng",
        _ => "Đã hủy",
    };

    static string CountStatus(PosStockCountStatus s) => s switch
    {
        PosStockCountStatus.InProgress => "Phiếu tạm",
        PosStockCountStatus.Completed => "Đã cân bằng kho",
        _ => "Đã hủy",
    };

    static string IssueStatus(PosStockIssueStatus s) => s switch
    {
        PosStockIssueStatus.Draft => "Phiếu tạm",
        PosStockIssueStatus.Completed => "Hoàn thành",
        _ => "Đã hủy",
    };

    static string TransferStatus(PosStockTransferStatus s) => s switch
    {
        PosStockTransferStatus.Draft => "Nháp",
        PosStockTransferStatus.Sent => "Đang chuyển",
        PosStockTransferStatus.Received => "Đã nhận",
        _ => "Đã hủy",
    };

    static string IssueKindLabel(PosStockIssueKind k) => k switch
    {
        PosStockIssueKind.Damage => "Phiếu xuất hủy",
        PosStockIssueKind.InternalUse => "Phiếu xuất dùng nội bộ",
        _ => "Phiếu xuất kho",
    };

    static string FileTag(string kind) => kind switch
    {
        KindReceipt => "PhieuNhap",
        KindReturn => "TraHangNhap",
        KindCount => "KiemKho",
        KindIssue => "XuatKho",
        _ => "ChuyenKho",
    };

    static string SafeName(string s) =>
        new(s.Select(ch => char.IsLetterOrDigit(ch) || ch is '-' or '_' ? ch : '_').ToArray());
}
