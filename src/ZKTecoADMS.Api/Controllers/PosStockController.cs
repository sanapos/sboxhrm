using Microsoft.AspNetCore.Authorization;

using Microsoft.AspNetCore.Mvc;

using Microsoft.EntityFrameworkCore;

using ZKTecoADMS.Api.Authorization;

using ZKTecoADMS.Api.Controllers.Base;

using ZKTecoADMS.Application.Constants;

using ZKTecoADMS.Application.Models;

using ZKTecoADMS.Domain.Entities;

using ZKTecoADMS.Domain.Enums;

using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;



namespace ZKTecoADMS.Api.Controllers;



[ApiController]

[Route("api/pos/stock")]
// Giá vốn / giá nhập chỉ cho người có quyền «Xem giá vốn» — thu ngân, phục vụ không thấy.
[MaskCostData("lineAmount")]

[Authorize]

public class PosStockController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase

{

    public record StockTransactionDto(

        Guid Id,

        Guid ProductId,

        Guid? VariantId,

        string? VariantName,

        string? UnitName,

        string ProductName,

        string ProductCode,

        string TransactionType,

        decimal QtyChange,

        decimal QtyAfter,

        string? ReferenceNo,

        string? Note,

        Guid? StockReceiptId,

        Guid? SaleOrderId,

        Guid? StockIssueId,

        Guid? StockCountId,

        Guid? PurchaseReturnId,

        decimal? UnitCost,

        decimal? LineAmount,

        string? PartnerName,

        DateTime CreatedAt,

        string? CreatedBy,

        // Chi nhánh của dòng + tồn chi nhánh sau dòng (chỉ có khi đang xem MỘT chi nhánh và thẻ kho chi nhánh đủ để
        // dựng tồn chạy; null → QtyAfter là tồn toàn cửa hàng).
        Guid? BranchId = null,

        string? BranchName = null,

        decimal? BranchQtyAfter = null);



    public record StockAdjustDto(

        decimal QtyChange,

        string? Note,

        PosStockTransactionType TransactionType,

        Guid? VariantId);



    [HttpGet]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetTransactions(
        [FromQuery] Guid? productId,
        [FromQuery] Guid? variantId,
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        // "all" = mọi chi nhánh được phép; mã chi nhánh = một chi nhánh; trống = chi nhánh đang xem của app.
        [FromQuery] string? branchId = null)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);

        var (scope, scopeError) = PosStockLedgerBranch.Resolve(HttpContext.BranchContext(), branchId);
        if (scope == null) return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(scopeError!));

        var baseQuery = PosStockLedgerBranch.Visible(dbContext.PosStockTransactions.AsNoTracking(), storeId);
        if (productId.HasValue)
            baseQuery = baseQuery.Where(t => t.ProductId == productId);
        if (variantId.HasValue)
            baseQuery = baseQuery.Where(t => t.VariantId == variantId);
        // Người bị giới hạn chi nhánh chỉ thấy dòng của chi nhánh được phép (dòng chưa gắn chi nhánh = trụ sở).
        baseQuery = PosStockLedgerBranch.Apply(baseQuery, scope);

        var query = baseQuery;
        if (from.HasValue)
            query = query.Where(t => t.CreatedAt >= from.Value.Date.AddHours(-7));
        if (to.HasValue)
            query = query.Where(t => t.CreatedAt < to.Value.Date.AddDays(1).AddHours(-7));

        var total = await query.CountAsync();
        var rows = await query
            .OrderByDescending(t => t.CreatedAt).ThenByDescending(t => t.Id)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(t => new
            {
                t.Id,
                t.ProductId,
                t.VariantId,
                t.BranchId,
                VariantName = t.Variant != null ? t.Variant.Name : null,
                VariantAttr = t.Variant != null ? t.Variant.AttributeJson : null,
                ProductName = t.Product != null ? t.Product.Name : "",
                ProductCode = t.Product != null ? t.Product.ProductCode : "",
                TransactionType = t.TransactionType.ToString(),
                t.QtyChange,
                t.QtyAfter,
                t.ReferenceNo,
                t.Note,
                t.StockReceiptId,
                t.SaleOrderId,
                t.StockIssueId,
                t.StockCountId,
                t.PurchaseReturnId,
                t.UnitCost,
                t.LineAmount,
                PartyName = t.StockReceipt != null && t.StockReceipt.Supplier != null
                    ? t.StockReceipt.Supplier.Name
                    : (t.SaleOrder != null ? t.SaleOrder.CustomerName : null),
                t.CreatedAt,
                t.CreatedBy,
            })
            .ToListAsync();

        // Tồn sau dòng khi xem MỘT chi nhánh: QtyAfter lưu là tồn toàn cửa hàng nên dựng tồn chạy của chi nhánh
        // (neo tồn chi nhánh hiện tại, trừ ngược) — chỉ khi thẻ kho chi nhánh đủ, nếu không màn hình ghi rõ «tồn toàn cửa hàng».
        Dictionary<Guid, decimal>? branchBalance = null;
        if (scope.UsesBranches && scope.Single is Guid single && rows.Count > 0)
            branchBalance = await PosStockLedgerBranch.RunningBalanceAsync(
                dbContext, storeId, single, scope.Hq, baseQuery,
                rows.Select(r => (r.Id, r.ProductId, r.VariantId, r.CreatedAt)).ToList());
        var branchNames = scope.UsesBranches
            ? (await BranchStockService.GetStoreBranchesAsync(dbContext, storeId)).ToDictionary(b => b.Id, b => b.Name)
            : [];

        var items = rows.Select(t => new StockTransactionDto(
            t.Id, t.ProductId, t.VariantId,
            t.VariantName,
            ParseUnitName(t.VariantAttr),
            t.ProductName,
            t.ProductCode,
            t.TransactionType,
            t.QtyChange, t.QtyAfter,
            t.ReferenceNo, t.Note,
            t.StockReceiptId, t.SaleOrderId, t.StockIssueId, t.StockCountId,
            t.PurchaseReturnId, t.UnitCost, t.LineAmount,
            t.PartyName,
            t.CreatedAt, t.CreatedBy,
            scope.UsesBranches ? t.BranchId ?? scope.Hq : null,
            scope.UsesBranches ? branchNames.GetValueOrDefault(t.BranchId ?? scope.Hq) : null,
            branchBalance != null && branchBalance.TryGetValue(t.Id, out var bq) ? bq : null)).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            total,
            page,
            pageSize,
            items,
            usesBranches = scope.UsesBranches,
            branchId = scope.Single,
            branchName = scope.Single is Guid sb ? branchNames.GetValueOrDefault(sb) : null,
            // "branch" = cột tồn là tồn chi nhánh (branchQtyAfter); "store" = QtyAfter là tồn toàn cửa hàng.
            qtyAfterScope = branchBalance != null ? "branch" : "store",
            // Đang xem một chi nhánh nhưng thẻ kho chi nhánh chưa đủ (dữ liệu cũ) → không dựng được tồn chi nhánh.
            branchBalanceUnavailable = scope.UsesBranches && scope.Single != null && rows.Count > 0 && branchBalance == null,
        }));
    }

    [HttpGet("export/excel")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportTransactionsExcel(
        [FromQuery] Guid? productId,
        [FromQuery] Guid? variantId,
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? branchId = null)
    {
        var storeId = RequiredStoreId;
        var (scope, scopeError) = PosStockLedgerBranch.Resolve(HttpContext.BranchContext(), branchId);
        if (scope == null) return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(scopeError!));
        var baseQuery = PosStockLedgerBranch.Visible(dbContext.PosStockTransactions.AsNoTracking(), storeId);
        if (productId.HasValue) baseQuery = baseQuery.Where(t => t.ProductId == productId);
        if (variantId.HasValue) baseQuery = baseQuery.Where(t => t.VariantId == variantId);
        baseQuery = PosStockLedgerBranch.Apply(baseQuery, scope);
        var query = baseQuery;
        if (from.HasValue) query = query.Where(t => t.CreatedAt >= from.Value.Date.AddHours(-7));
        if (to.HasValue) query = query.Where(t => t.CreatedAt < to.Value.Date.AddDays(1).AddHours(-7));
        if (ExportLimit.TooMany(await query.CountAsync(), "dòng thẻ kho") is string tooMany)
            return BadRequest(AppResponse<object>.Fail(tooMany));
        // Đủ mọi dòng khớp bộ lọc (trước đây cắt ở 5.000 dòng mới nhất), chỉ đọc các cột có trong tệp.
        var rows = await query.OrderByDescending(t => t.CreatedAt).ThenByDescending(t => t.Id)
            .Select(t => new
            {
                t.Id, t.ProductId, t.VariantId, t.BranchId, t.ReferenceNo, t.CreatedAt, t.TransactionType, t.Note,
                t.QtyChange, t.QtyAfter, t.CreatedBy,
                Product = t.Product == null ? null : new { t.Product.ProductCode, t.Product.Name },
                Variant = t.Variant == null ? null : new { t.Variant.AttributeJson },
                StockReceipt = t.StockReceipt == null ? null
                    : new { Supplier = t.StockReceipt.Supplier == null ? null : new { t.StockReceipt.Supplier.Name } },
                SaleOrder = t.SaleOrder == null ? null : new { t.SaleOrder.CustomerName },
            })
            .ToListAsync();

        Dictionary<Guid, decimal>? branchBalance = null;
        if (scope.UsesBranches && scope.Single is Guid single && rows.Count > 0)
            branchBalance = await PosStockLedgerBranch.RunningBalanceAsync(
                dbContext, storeId, single, scope.Hq, baseQuery,
                rows.Select(r => (r.Id, r.ProductId, r.VariantId, r.CreatedAt)).ToList());
        var branchNames = scope.UsesBranches
            ? (await BranchStockService.GetStoreBranchesAsync(dbContext, storeId)).ToDictionary(b => b.Id, b => b.Name)
            : [];

        using var workbook = new ClosedXML.Excel.XLWorkbook();
        var ws = workbook.Worksheets.Add("The kho");
        // Tồn sau dòng: tồn chi nhánh khi dựng được, còn lại là tồn toàn cửa hàng (ghi rõ khi cửa hàng có chi nhánh).
        var qtyHeader = branchBalance != null ? "Tồn chi nhánh" : scope.UsesBranches ? "Tồn toàn cửa hàng" : "Tồn cuối";
        var headers = new List<string>
        {
            "STT", "Chứng từ", "Thời gian", "Loại GD", "Mã hàng", "Tên hàng",
            "ĐVT", "Số lượng", qtyHeader, "Đối tác", "Ghi chú", "Người tạo"
        };
        if (scope.UsesBranches) headers.Add("Chi nhánh");
        var metaLines = new List<string> { $"Tổng dòng: {rows.Count}" };
        if (scope.UsesBranches)
            metaLines.Add("Chi nhánh: " + (scope.Single is Guid sb ? branchNames.GetValueOrDefault(sb) ?? "—" : "Tất cả chi nhánh được xem"));
        var meta = ReportExcelMeta.FromUser(
            User, "THẺ KHO POS", null, null,
            metaLines.ToArray(), rows.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Count);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers.ToArray());
        var row = dataStartRow;
        var idx = 1;
        foreach (var t in rows)
        {
            ws.Cell(row, 1).Value = idx++;
            ws.Cell(row, 2).Value = t.ReferenceNo ?? "";
            ws.Cell(row, 3).Value = ZKTecoADMS.Application.Helpers.VnTimeHelper.UtcToVn(t.CreatedAt).ToString("dd/MM/yyyy HH:mm");
            ws.Cell(row, 4).Value = TxLabel(t.TransactionType, t.ReferenceNo, t.Note);
            ws.Cell(row, 5).Value = t.Product?.ProductCode ?? "";
            ws.Cell(row, 6).Value = t.Product?.Name ?? "";
            ws.Cell(row, 7).Value = ParseUnitName(t.Variant?.AttributeJson) ?? "";
            ws.Cell(row, 8).Value = t.QtyChange;
            ws.Cell(row, 9).Value = branchBalance != null && branchBalance.TryGetValue(t.Id, out var bq) ? bq : t.QtyAfter;
            ws.Cell(row, 10).Value = t.StockReceipt?.Supplier?.Name ?? t.SaleOrder?.CustomerName ?? "";
            ws.Cell(row, 11).Value = t.Note ?? "";
            ws.Cell(row, 12).Value = t.CreatedBy ?? "";
            if (scope.UsesBranches)
                ws.Cell(row, 13).Value = branchNames.GetValueOrDefault(t.BranchId ?? scope.Hq) ?? "";
            row++;
        }
        ReportExcelLayout.FinishSheet(ws, headerRow);
        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"TheKhoPOS_{DateTime.Now:yyyyMMdd_HHmm}.xlsx");
    }

    /// <summary>Nhãn loại GD theo mã chứng từ trước (tồn đầu kỳ TDK, chốt chênh lệch đối soát CL), rồi theo loại.</summary>
    private static string TxLabel(PosStockTransactionType type, string? referenceNo, string? note) =>
        referenceNo != null && referenceNo.StartsWith("TDK") ? "Tồn đầu kỳ"
        : referenceNo != null && referenceNo.StartsWith(PosStockReconcileController.LedgerFixPrefix) &&
          type == PosStockTransactionType.Adjust
            ? (note != null && note.StartsWith("Tính lại tồn hàng cha") ? "Tính lại tồn hàng cha" : "Chốt chênh lệch thẻ kho")
        : TxTypeLabel(type);

    private static string TxTypeLabel(PosStockTransactionType type) => type switch
    {
        PosStockTransactionType.StockIn => "Nhập kho",
        PosStockTransactionType.StockOut => "Xuất kho",
        PosStockTransactionType.Adjust => "Điều chỉnh tồn",
        PosStockTransactionType.Sale => "Bán hàng",
        PosStockTransactionType.Purchase => "Mua hàng",
        PosStockTransactionType.Return => "Trả hàng",
        PosStockTransactionType.TransferOut => "Chuyển kho đi",
        PosStockTransactionType.TransferIn => "Chuyển kho đến",
        _ => type.ToString()
    };



    [HttpPost("products/{productId:guid}/adjust")]
    [StoreWriteQueue]

    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockTransactionDto>>> AdjustStock(

        Guid productId, [FromBody] StockAdjustDto dto)

    {

        var storeId = RequiredStoreId;

        if (dto.QtyChange == 0)

            return BadRequest(AppResponse<StockTransactionDto>.Fail("Số lượng biến động phải khác 0"));



        var product = await dbContext.PosProducts

            .AsTracking()

            .FirstOrDefaultAsync(p => p.Id == productId && p.StoreId == storeId && p.Deleted == null);

        if (product == null)

            return NotFound(AppResponse<StockTransactionDto>.Fail("Không tìm thấy hàng hóa"));

        // Hàng theo dõi lô/HSD hoặc seri: chỉnh tay làm tồn lệch sổ lô / sổ seri → bắt dùng chứng từ.
        if (product.TrackExpiry)
            return BadRequest(AppResponse<StockTransactionDto>.Fail(
                $"«{product.Name}» theo dõi hạn dùng — chỉnh tồn bằng Nhập hàng / Kiểm kê / Xuất hủy để các lô khớp tồn"));
        if (product.RequiresSerial && await PosSerialRegistry.IsTrackedAsync(dbContext, storeId, product.Id))
            return BadRequest(AppResponse<StockTransactionDto>.Fail(
                $"«{product.Name}» quản lý theo seri — dùng Nhập hàng / Kiểm kho theo mã / Xuất hủy để sổ seri khớp tồn"));
        if (string.IsNullOrWhiteSpace(dto.Note))
            return BadRequest(AppResponse<StockTransactionDto>.Fail("Nhập lý do điều chỉnh tồn"));

        PosProductVariant? variant = null;
        if (dto.VariantId.HasValue)
        {
            variant = await dbContext.PosProductVariants
                .AsTracking()
                .FirstOrDefaultAsync(v => v.Id == dto.VariantId.Value &&
                    v.ProductId == productId && v.StoreId == storeId &&
                    v.Deleted == null && v.IsActive);
            if (variant == null)
                return NotFound(AppResponse<StockTransactionDto>.Fail("Không tìm thấy hàng cùng loại"));
        }

        // Cửa hàng có chi nhánh: xuất / giảm không vượt tồn của chi nhánh đang thao tác — trước đây bỏ qua kiểm khi chỉnh
        // theo biến thể (size / màu / Thùng) → chi nhánh hết hàng vẫn giảm được (tồn chi nhánh âm, hàng nơi khác «mất»).
        var bctx = HttpContext.BranchContext();
        if (bctx is { StoreUsesBranches: true } && dto.QtyChange < 0 &&
            (bctx.CurrentBranchId ?? bctx.HeadquarterBranchId) is Guid curBranch)
        {
            var bq = await BranchStockService.GetBranchQtyAsync(
                dbContext, storeId, curBranch, bctx.HeadquarterBranchId, [productId]);
            var have = bq.GetValueOrDefault((productId, (Guid?)null));
            var baseDelta = PosVariantStockHelper.StockDeltaInBase(variant, dto.QtyChange);
            if (have + baseDelta < 0)
                return BadRequest(AppResponse<StockTransactionDto>.Fail(
                    $"Chi nhánh đang chọn chỉ còn {have:0.##} — không thể giảm {Math.Abs(baseDelta):0.##}"));
            if (variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
            {
                var vHave = bq.GetValueOrDefault((productId, (Guid?)variant.Id));
                if (vHave + dto.QtyChange < 0)
                    return BadRequest(AppResponse<StockTransactionDto>.Fail(
                        $"Chi nhánh đang chọn chỉ còn {vHave:0.##} «{variant.Name}» — không thể giảm {Math.Abs(dto.QtyChange):0.##}"));
            }
        }



        decimal qtyAfter;

        decimal txQtyChange = dto.QtyChange;

        if (variant != null)

        {

            txQtyChange = PosVariantStockHelper.StockDeltaInBase(variant, dto.QtyChange);

            var newBase = product.OnHandQty + txQtyChange;

            if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))

            {

                if (newBase < 0)

                    return BadRequest(AppResponse<StockTransactionDto>.Fail("Tồn kho không đủ"));

                product.OnHandQty = newBase;

                product.UpdatedAt = DateTime.UtcNow;

                product.UpdatedBy = CurrentUserEmail;

                qtyAfter = newBase;

            }

            else

            {

                var newQty = variant.OnHandQty + dto.QtyChange;

                if (newQty < 0)

                    return BadRequest(AppResponse<StockTransactionDto>.Fail("Tồn kho không đủ"));

                variant.OnHandQty = newQty;

                variant.UpdatedAt = DateTime.UtcNow;

                variant.UpdatedBy = CurrentUserEmail;

                qtyAfter = newQty;

                await PosVariantStockHelper.SyncParentStockFromVariantsAsync(dbContext, product);

            }

        }

        else

        {

            var newQty = product.OnHandQty + dto.QtyChange;

            if (newQty < 0)

                return BadRequest(AppResponse<StockTransactionDto>.Fail("Tồn kho không đủ"));

            product.OnHandQty = newQty;

            product.UpdatedAt = DateTime.UtcNow;

            product.UpdatedBy = CurrentUserEmail;

            qtyAfter = newQty;

        }



        var adjustCost = variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson) && variant.CostPrice > 0
            ? variant.CostPrice
            : product.CostPrice;

        var tx = new PosStockTransaction

        {

            Id = Guid.NewGuid(),

            StoreId = storeId,

            ProductId = productId,

            VariantId = variant?.Id,

            // Luôn là «Điều chỉnh» — trước đây lấy loại do máy gửi: thiếu trường thì mặc định StockIn (0), gửi Sale /
            // Return thì thành dòng bán / trả hàng không gắn đơn → lệch báo cáo nhập-xuất, giá vốn, hao hụt.
            TransactionType = PosStockTransactionType.Adjust,

            QtyChange = txQtyChange,

            QtyAfter = qtyAfter,

            // Giá vốn lúc điều chỉnh (biến thể có giá riêng → giá biến thể; ĐVT quy đổi → giá hàng theo đơn vị cơ bản vì
            // QtyChange ghi theo đơn vị cơ bản) — cùng quy ước PosStockRecording.RecordAdjustIfChanged: dòng DC có giá vốn
            // vào hao hụt / điều chỉnh của báo cáo KQKD (giảm = chi phí, tăng = trừ lại).
            UnitCost = adjustCost,

            LineAmount = Math.Abs(txQtyChange) * adjustCost,

            ReferenceNo = PosStockDocumentNo.NewAdjust(),

            Note = dto.Note?.Trim(),

            IsActive = true,

            CreatedBy = CurrentUserEmail,

        };

        dbContext.PosStockTransactions.Add(tx);

        await dbContext.SaveChangesAsync();



        return Ok(AppResponse<StockTransactionDto>.Success(new StockTransactionDto(

            tx.Id, productId, variant?.Id, variant?.Name,

            ParseUnitName(variant?.AttributeJson),

            product.Name, product.ProductCode,

            tx.TransactionType.ToString(), tx.QtyChange, tx.QtyAfter,

            tx.ReferenceNo, tx.Note,

            tx.StockReceiptId, tx.SaleOrderId, tx.StockIssueId, tx.StockCountId,
            tx.PurchaseReturnId, tx.UnitCost, tx.LineAmount, null,

            tx.CreatedAt, tx.CreatedBy)));

    }



    public record StockReceiptLineInput(

        Guid ProductId,

        Guid? VariantId,

        decimal Qty,

        decimal? CostPrice);



    public record CreateStockReceiptDto(

        Guid? SupplierId,

        string? Note,

        List<StockReceiptLineInput> Lines);



    public record StockReceiptDto(

        Guid Id,

        string ReceiptNo,

        Guid? SupplierId,

        string? SupplierName,

        string? Note,

        decimal TotalQty,

        decimal TotalCost,

        DateTime CreatedAt,

        string? CreatedBy,

        List<StockReceiptLineDto> Lines);



    public record StockReceiptLineDto(

        Guid ProductId,

        Guid? VariantId,

        string ProductCode,

        string ProductName,

        decimal Qty,

        decimal CostPrice,

        decimal LineTotal);



    /// <summary>Chỉ bật lại khi cần chạy công cụ cũ (mặc định tắt).</summary>
    internal static bool AllowLegacyStockReceipt { get; set; }

    [HttpPost("receipts")]

    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]

    public async Task<ActionResult<AppResponse<StockReceiptDto>>> CreateStockReceipt(

        [FromBody] CreateStockReceiptDto dto)

    {

        // Luồng nhập cũ: ghi đè giá vốn bằng giá nhập cuối (không bình quân) và sai ĐVT quy đổi.
        // App đã dùng «Nhập hàng» (api/pos/purchase/receipts) — khóa để không làm sai giá vốn.
        if (!AllowLegacyStockReceipt)
            return StatusCode(StatusCodes.Status410Gone, AppResponse<StockReceiptDto>.Fail(
                "Chức năng nhập kho cũ đã ngừng — dùng «Nhập hàng» để giá vốn bình quân được tính đúng"));

        var storeId = RequiredStoreId;

        if (dto.Lines == null || dto.Lines.Count == 0)

            return BadRequest(AppResponse<StockReceiptDto>.Fail("Phiếu nhập trống"));



        var productIds = dto.Lines.Select(l => l.ProductId).Distinct().ToList();

        var products = await dbContext.PosProducts

            .AsTracking()

            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)

            .ToDictionaryAsync(p => p.Id);



        var variantIds = dto.Lines

            .Where(l => l.VariantId.HasValue)

            .Select(l => l.VariantId!.Value)

            .Distinct()

            .ToList();

        var variants = variantIds.Count == 0

            ? new Dictionary<Guid, PosProductVariant>()

            : await dbContext.PosProductVariants

                .AsTracking()

                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId &&

                            v.Deleted == null && v.IsActive)

                .ToDictionaryAsync(v => v.Id);



        foreach (var line in dto.Lines)

        {

            if (!products.ContainsKey(line.ProductId))

                return BadRequest(AppResponse<StockReceiptDto>.Fail("Hàng hóa không hợp lệ"));

            if (line.Qty <= 0)

                return BadRequest(AppResponse<StockReceiptDto>.Fail("Số lượng nhập phải > 0"));

            if (line.VariantId.HasValue)

            {

                if (!variants.TryGetValue(line.VariantId.Value, out var v) ||

                    v.ProductId != line.ProductId)

                    return BadRequest(AppResponse<StockReceiptDto>.Fail("Hàng cùng loại không hợp lệ"));

            }

        }



        if (dto.SupplierId.HasValue && !await dbContext.PosSuppliers.AnyAsync(s =>

                s.Id == dto.SupplierId && s.StoreId == storeId && s.Deleted == null))

            return BadRequest(AppResponse<StockReceiptDto>.Fail("Nhà cung cấp không hợp lệ"));



        var receiptNo = await GenerateReceiptNoAsync(storeId);

        var receipt = new PosStockReceipt

        {

            Id = Guid.NewGuid(),

            StoreId = storeId,

            ReceiptNo = receiptNo,

            SupplierId = dto.SupplierId,

            Note = dto.Note?.Trim(),

            IsActive = true,

            CreatedBy = CurrentUserEmail,

        };



        var receiptLines = new List<PosStockReceiptLine>();

        decimal totalQty = 0, totalCost = 0;

        var touchedProducts = new HashSet<Guid>();



        foreach (var line in dto.Lines)

        {

            var p = products[line.ProductId];

            PosProductVariant? variant = null;

            if (line.VariantId.HasValue)

                variants.TryGetValue(line.VariantId.Value, out variant);



            var cost = line.CostPrice ?? variant?.CostPrice ?? p.CostPrice;

            var lineTotal = cost * line.Qty;

            totalQty += line.Qty;

            totalCost += lineTotal;



            var displayCode = variant?.SkuCode ?? p.ProductCode;

            var displayName = variant?.Name ?? p.Name;



            receiptLines.Add(new PosStockReceiptLine

            {

                Id = Guid.NewGuid(),

                StoreId = storeId,

                ReceiptId = receipt.Id,

                ProductId = p.Id,

                VariantId = variant?.Id,

                ProductName = displayName,

                ProductCode = displayCode,

                Qty = line.Qty,

                CostPrice = cost,

                LineTotal = lineTotal,

                IsActive = true,

                CreatedBy = CurrentUserEmail,

            });



            decimal qtyAfter;

            decimal txQtyChange;

            if (variant != null)

            {

                txQtyChange = PosVariantStockHelper.StockDeltaInBase(variant, line.Qty);

                qtyAfter = PosVariantStockHelper.ApplyStockDelta(p, variant, line.Qty, add: true);

                if (line.CostPrice.HasValue)

                {

                    if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))

                        p.CostPrice = line.CostPrice.Value;

                    else

                        variant.CostPrice = line.CostPrice.Value;

                }

                variant.UpdatedAt = DateTime.UtcNow;

                variant.UpdatedBy = CurrentUserEmail;

                p.UpdatedAt = DateTime.UtcNow;

                p.UpdatedBy = CurrentUserEmail;

                touchedProducts.Add(p.Id);

            }

            else

            {

                p.OnHandQty += line.Qty;

                if (line.CostPrice.HasValue)

                    p.CostPrice = line.CostPrice.Value;

                p.UpdatedAt = DateTime.UtcNow;

                p.UpdatedBy = CurrentUserEmail;

                qtyAfter = p.OnHandQty;

                txQtyChange = line.Qty;

            }



            dbContext.PosStockTransactions.Add(new PosStockTransaction

            {

                Id = Guid.NewGuid(),

                StoreId = storeId,

                ProductId = p.Id,

                VariantId = variant?.Id,

                TransactionType = PosStockTransactionType.StockIn,

                QtyChange = txQtyChange,

                QtyAfter = qtyAfter,

                ReferenceNo = receiptNo,

                StockReceiptId = receipt.Id,

                Note = dto.Note?.Trim() ?? "Nhập kho",

                IsActive = true,

                CreatedBy = CurrentUserEmail,

            });

        }



        foreach (var pid in touchedProducts)

            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(dbContext, products[pid]);



        receipt.TotalQty = totalQty;

        receipt.TotalCost = totalCost;

        dbContext.PosStockReceipts.Add(receipt);

        dbContext.PosStockReceiptLines.AddRange(receiptLines);

        await dbContext.SaveChangesAsync();



        string? supplierName = null;

        if (receipt.SupplierId.HasValue)

        {

            supplierName = await dbContext.PosSuppliers.AsNoTracking()

                .Where(s => s.Id == receipt.SupplierId)

                .Select(s => s.Name)

                .FirstOrDefaultAsync();

        }



        return Ok(AppResponse<StockReceiptDto>.Success(new StockReceiptDto(

            receipt.Id, receipt.ReceiptNo, receipt.SupplierId, supplierName,

            receipt.Note, receipt.TotalQty, receipt.TotalCost,

            receipt.CreatedAt, receipt.CreatedBy,

            receiptLines.Select(l => new StockReceiptLineDto(

                l.ProductId, l.VariantId, l.ProductCode ?? "", l.ProductName,

                l.Qty, l.CostPrice, l.LineTotal)).ToList())));

    }



    public record StockReceiptSummaryDto(

        Guid Id,

        string ReceiptNo,

        Guid? SupplierId,

        string? SupplierName,

        string? Note,

        decimal TotalQty,

        decimal TotalCost,

        DateTime CreatedAt,

        string? CreatedBy);



    [HttpGet("receipts")]

    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]

    public async Task<ActionResult<AppResponse<object>>> ListStockReceipts(

        [FromQuery] string? search,

        [FromQuery] DateTime? from,

        [FromQuery] DateTime? to,

        [FromQuery] int page = 1,

        [FromQuery] int pageSize = 50)

    {

        var storeId = RequiredStoreId;

        page = Math.Max(page, 1);

        pageSize = Math.Clamp(pageSize, 1, 200);

        var query = dbContext.PosStockReceipts.AsNoTracking()

            .Include(r => r.Supplier)

            .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive)

            .ApplyBranchScope(HttpContext.BranchContext());

        if (!string.IsNullOrWhiteSpace(search))

        {

            var q = search.Trim().ToLower();

            query = query.Where(r => r.ReceiptNo.ToLower().Contains(q) ||

                                     (r.Note != null && r.Note.ToLower().Contains(q)));

        }

        if (from.HasValue)

            query = query.Where(r => r.CreatedAt >= from.Value.Date.AddHours(-7));

        if (to.HasValue)

            query = query.Where(r => r.CreatedAt < to.Value.Date.AddDays(1).AddHours(-7));

        var total = await query.CountAsync();

        var items = await query

            .OrderByDescending(r => r.CreatedAt)

            .Skip((page - 1) * pageSize)

            .Take(pageSize)

            .Select(r => new StockReceiptSummaryDto(

                r.Id, r.ReceiptNo, r.SupplierId, r.Supplier != null ? r.Supplier.Name : null,

                r.Note, r.TotalQty, r.TotalCost, r.CreatedAt, r.CreatedBy))

            .ToListAsync();

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, items }));

    }



    [HttpGet("receipts/{id:guid}")]

    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]

    public async Task<ActionResult<AppResponse<StockReceiptDto>>> GetStockReceipt(Guid id)

    {

        var storeId = RequiredStoreId;

        var receipt = await dbContext.PosStockReceipts.AsNoTracking()

            .Include(r => r.Lines)

            .Include(r => r.Supplier)

            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);

        if (receipt == null || PosBranchDocGuard.ReadDenied(HttpContext, receipt.BranchId))

            return NotFound(AppResponse<StockReceiptDto>.Fail("Không tìm thấy phiếu nhập"));



        return Ok(AppResponse<StockReceiptDto>.Success(new StockReceiptDto(

            receipt.Id, receipt.ReceiptNo, receipt.SupplierId, receipt.Supplier?.Name,

            receipt.Note, receipt.TotalQty, receipt.TotalCost,

            receipt.CreatedAt, receipt.CreatedBy,

            receipt.Lines.Select(l => new StockReceiptLineDto(

                l.ProductId, l.VariantId, l.ProductCode ?? "", l.ProductName,

                l.Qty, l.CostPrice, l.LineTotal)).ToList())));

    }



    private static string? ParseUnitName(string? attributeJson)

    {

        if (string.IsNullOrWhiteSpace(attributeJson)) return null;

        try

        {

            using var doc = System.Text.Json.JsonDocument.Parse(attributeJson);

            if (doc.RootElement.TryGetProperty("_unit", out var unit))

                return unit.GetString();

        }

        catch { /* ignore */ }

        return null;

    }



    private async Task<string> GenerateReceiptNoAsync(Guid storeId)

    {

        var prefix = "NK" + DateTime.UtcNow.ToString("yyMMdd");

        for (var i = 0; i < 10; i++)

        {

            var no = prefix + Random.Shared.Next(1000, 9999);

            if (!await dbContext.PosStockReceipts.AnyAsync(r => r.StoreId == storeId && r.ReceiptNo == no))

                return no;

        }

        return prefix + Guid.NewGuid().ToString("N")[..4].ToUpperInvariant();

    }

}


