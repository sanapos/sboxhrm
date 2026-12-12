using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Nhập tồn đầu kỳ từ Excel: CỘNG số lượng vào tồn của chi nhánh (trụ sở nếu không chọn), thẻ kho «Tồn đầu kỳ» (TDK) theo
/// giá vốn, tạo lô khi hàng theo dõi hạn dùng / có số lô, tồn chi nhánh do interceptor cộng (không cộng hai lần). Giá vốn:
/// có cột «Giá vốn» thì bình quân gia quyền như nhập hàng; không có thì giữ giá vốn hiện tại.
/// <c>dryRun=true</c> chỉ kiểm tra, không ghi gì; chạy thật thì tất cả hoặc không gì (một transaction).
/// </summary>
[ApiController]
[Route("api/pos/opening-stock")]
[Authorize]
public class PosOpeningStockController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    const string LedgerNote = "Tồn đầu kỳ nhập từ Excel";

    public sealed record OpeningRowDto(
        int Row, string Code, bool Ok, string? Error, string? Warning, Guid? ProductId, string? ProductCode,
        string? ProductName, Guid? VariantId, string? VariantName, string UnitName, decimal ConversionRate, decimal Qty,
        decimal BaseQty, decimal? UnitCost, string? LotNo, string? MfgDate, string? ExpiryDate, bool TracksExpiry);

    public sealed record OpeningResultDto(
        bool DryRun, bool Applied, Guid? BranchId, string? BranchName, List<OpeningRowDto> Rows, int OkCount,
        int ErrorCount, decimal TotalQty, decimal TotalValue);

    /// <summary>File mẫu tồn đầu kỳ (Mã hàng, Biến thể, ĐVT, Số lượng, Giá vốn, Số lô, NSX, HSD).</summary>
    [HttpGet("template")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public IActionResult Template() =>
        File(PosDocLineExcel.BuildTemplate(PosDocLinePurpose.Opening), PosDocLineExcel.XlsxMime, "Mau_TonDauKy.xlsx");

    [HttpPost("import")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    [RequestSizeLimit(20_000_000)]
    public async Task<ActionResult<AppResponse<OpeningResultDto>>> Import(
        IFormFile? file, [FromQuery] Guid? branchId, [FromQuery] bool dryRun = true, [FromQuery] bool skipErrors = false)
    {
        var storeId = RequiredStoreId;
        var ct = HttpContext.RequestAborted;
        if (file == null || file.Length == 0) return BadRequest(AppResponse<OpeningResultDto>.Fail("Chưa chọn file"));

        // ── Chi nhánh nhận tồn ──
        var bctx = HttpContext.BranchContext();
        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId, ct);
        var hq = BranchStockService.ResolveHeadquarter(branches);
        Guid? target = null;
        string? branchName = null;
        if (hq != null)
        {
            target = branchId ?? hq;
            var b = branches.FirstOrDefault(x => x.Id == target);
            if (b == null) return BadRequest(AppResponse<OpeningResultDto>.Fail("Chi nhánh không hợp lệ"));
            if (bctx != null && !bctx.CanAccess(target))
                return StatusCode(403, AppResponse<OpeningResultDto>.Fail("Bạn không có quyền nhập kho ở chi nhánh này"));
            if (bctx is { RestrictWrites: true, UserId: Guid uid } &&
                !await BranchStockService.CanActOnBranchAsync(db, uid, storeId, target, BranchAction.Create, ct))
                return StatusCode(403, AppResponse<OpeningResultDto>.Fail(
                    "Tài khoản không có quyền Thêm chứng từ ở chi nhánh này (Phân quyền chi nhánh)."));
            branchName = b.Name;
        }

        // ── Đọc + đối chiếu ──
        var bytes = await PosDocLinesController.ReadAllAsync(file);
        var parsed = PosDocLineExcel.Parse(bytes, file.FileName, PosDocLinePurpose.Opening);
        if (parsed.FatalError != null) return BadRequest(AppResponse<OpeningResultDto>.Fail(parsed.FatalError));
        var canViewCost = await CanViewCostAsync();
        var resolved = await PosDocLineResolver.ResolveRowsAsync(
            db, storeId, PosDocLinePurpose.Opening, target, null, parsed.Lines, canViewCost: true, ct);

        var rows = new List<(OpeningRowDto Dto, PosDocLineResolver.Row? Src, decimal UnitCostBase)>();
        foreach (var e in parsed.Errors)
            rows.Add((new OpeningRowDto(e.Row, e.Code, false, e.Error, null, null, null, null, null, null, e.UnitName, 1,
                e.Qty, 0, null, e.LotNo, e.MfgDate, e.ExpiryDate, false), null, 0));
        foreach (var r in resolved)
        {
            var l = r.Line;
            string? err = l.Ok ? null : l.Error;
            if (err == null)
            {
                if (l.Qty <= 0) err = "Số lượng phải lớn hơn 0";
                else if (l.HasSerial) err = "Hàng quản lý seri / IMEI — nhập tồn qua phiếu nhập hàng để ghi từng seri";
                else if (l.TracksExpiry && l.ExpiryDate == null) err = "Hàng theo dõi hạn dùng — thiếu HSD";
            }
            // Giá vốn của dòng theo ĐVT đã khớp → quy về đơn vị cơ bản (biến thể size / màu: đơn vị của biến thể).
            var givenCost = l.Price is > 0 ? l.Price : null;
            var costPerBase = givenCost is decimal gc
                ? (r.UnitOnlyVariant || l.UnitId != null ? gc / l.ConversionRate : gc)
                : (l.CostPrice / (l.ConversionRate > 0 ? l.ConversionRate : 1));
            // Không có quyền xem giá vốn: vẫn nhập được số lượng, nhưng không đổi giá vốn bằng cột «Giá vốn».
            if (!canViewCost && givenCost != null)
            {
                var w = "Tài khoản không xem giá vốn — bỏ qua cột Giá vốn, giữ giá vốn hiện tại";
                l = l with { Warning = l.Warning == null ? w : $"{l.Warning}; {w}" };
                givenCost = null;
                costPerBase = l.CostPrice / (l.ConversionRate > 0 ? l.ConversionRate : 1);
            }
            var lineCost = givenCost ?? (canViewCost ? l.CostPrice : (decimal?)null);
            rows.Add((new OpeningRowDto(l.Row, l.Code, err == null, err, l.Warning, l.ProductId, l.ProductCode, l.ProductName,
                l.VariantId, l.VariantName, l.UnitName, l.ConversionRate, l.Qty, err == null ? r.BaseQty : 0,
                lineCost, l.LotNo, l.MfgDate, l.ExpiryDate, l.TracksExpiry), r, givenCost is null ? -1 : costPerBase));
        }
        rows = rows.OrderBy(x => x.Dto.Row).ToList();
        var okRows = rows.Where(x => x.Dto.Ok).ToList();
        var errorCount = rows.Count - okRows.Count;
        var totalQty = okRows.Sum(x => x.Dto.Qty);
        var totalValue = canViewCost ? okRows.Sum(x => x.Dto.Qty * (x.Dto.UnitCost ?? 0)) : 0;
        OpeningResultDto Result(bool applied) => new(dryRun, applied, target, branchName, rows.Select(x => x.Dto).ToList(),
            okRows.Count, errorCount, totalQty, totalValue);

        if (dryRun) return Ok(AppResponse<OpeningResultDto>.Success(Result(false)));
        if (okRows.Count == 0) return BadRequest(AppResponse<OpeningResultDto>.Fail("Không có dòng hợp lệ để nhập tồn"));
        if (errorCount > 0 && !skipErrors)
            return BadRequest(AppResponse<OpeningResultDto>.Fail(
                $"Còn {errorCount} dòng lỗi — sửa file hoặc chọn bỏ qua dòng lỗi rồi nhập lại"));

        // ── Ghi (một transaction) ──
        var productIds = okRows.Select(x => x.Dto.ProductId!.Value).Distinct().ToList();
        var variantIds = okRows.Where(x => x.Dto.VariantId != null && !x.Src!.UnitOnlyVariant)
            .Select(x => x.Dto.VariantId!.Value).Distinct().ToList();
        await using var tx = await db.Database.BeginTransactionAsync(ct);
        var products = await db.PosProducts.AsTracking()
            .Where(p => p.StoreId == storeId && productIds.Contains(p.Id) && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id, ct);
        var variants = variantIds.Count == 0 ? [] : await db.PosProductVariants.AsTracking()
            .Where(v => v.StoreId == storeId && variantIds.Contains(v.Id) && v.Deleted == null)
            .ToDictionaryAsync(v => v.Id, ct);
        var by = CurrentUserEmail;
        var touchedWithVariants = new HashSet<Guid>();

        foreach (var (dto, src, givenCostPerBase) in okRows)
        {
            if (!products.TryGetValue(dto.ProductId!.Value, out var p))
                return BadRequest(AppResponse<OpeningResultDto>.Fail($"Dòng {dto.Row}: hàng hóa vừa bị xóa"));
            Guid? ledgerVariant = null;
            decimal addQty, qtyAfter, unitCost;
            if (dto.VariantId is Guid vid && !src!.UnitOnlyVariant)
            {
                if (!variants.TryGetValue(vid, out var v))
                    return BadRequest(AppResponse<OpeningResultDto>.Fail($"Dòng {dto.Row}: biến thể vừa bị xóa"));
                addQty = dto.Qty;
                var oldCost = PosStockRecording.VariantCost(p, v);
                unitCost = givenCostPerBase >= 0 ? givenCostPerBase : oldCost;
                if (givenCostPerBase >= 0)
                {
                    var newCost = Math.Round(PosPurchaseStockHelper.WeightedAverageCost(v.OnHandQty, oldCost, addQty, unitCost), 4);
                    PosStockRecording.RecordCostChangeIfChanged(db, storeId, p.Id, v.Id, v.OnHandQty, oldCost, newCost, by);
                    v.CostPrice = newCost;
                }
                v.OnHandQty += addQty;
                v.UpdatedAt = DateTime.UtcNow;
                v.UpdatedBy = by;
                qtyAfter = v.OnHandQty;
                ledgerVariant = v.Id;
                touchedWithVariants.Add(p.Id);
            }
            else
            {
                // ĐVT cơ bản / ĐVT phụ / biến thể chỉ-ĐVT: tồn chung ở hàng theo đơn vị cơ bản.
                addQty = dto.BaseQty;
                var oldCost = p.CostPrice;
                unitCost = givenCostPerBase >= 0 ? givenCostPerBase : oldCost;
                if (givenCostPerBase >= 0)
                {
                    var newCost = Math.Round(PosPurchaseStockHelper.WeightedAverageCost(p.OnHandQty, oldCost, addQty, unitCost), 4);
                    PosStockRecording.RecordCostChangeIfChanged(db, storeId, p.Id, null, p.OnHandQty, oldCost, newCost, by);
                    p.CostPrice = newCost;
                }
                p.OnHandQty += addQty;
                qtyAfter = p.OnHandQty;
            }
            p.UpdatedAt = DateTime.UtcNow;
            p.UpdatedBy = by;

            var ledger = PosStockRecording.RecordOpening(db, storeId, p.Id, ledgerVariant, addQty, unitCost, by, LedgerNote, qtyAfter);
            if (ledger == null) continue;
            ledger.BranchId = target;

            if (p.TrackExpiry || dto.ExpiryDate != null || !string.IsNullOrWhiteSpace(dto.LotNo))
            {
                var lot = PosStockLotHelper.CreateLotFromCountAdjust(storeId, p.Id, ledgerVariant, addQty, unitCost, "", by, target);
                lot.LotNo = string.IsNullOrWhiteSpace(dto.LotNo) ? $"TDK-{DateTime.UtcNow.AddHours(7):yyMMdd}" : dto.LotNo.Trim();
                lot.ManufactureDate = ParseYmd(dto.MfgDate);
                lot.ExpiryDate = ParseYmd(dto.ExpiryDate);
                db.PosStockLots.Add(lot);
                ledger.LotId = lot.Id;
            }
        }
        foreach (var pid in touchedWithVariants)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);
        // Thẻ kho «Cập nhật giá vốn» cũng thuộc chi nhánh nhận tồn — để trống thì interceptor gán chi nhánh đang thao tác
        // và có thể lấy nhầm chi nhánh đó cho phần cộng tồn của hàng.
        foreach (var e in db.ChangeTracker.Entries<PosStockTransaction>())
            if (e.State == EntityState.Added && e.Entity.BranchId == null) e.Entity.BranchId = target;
        await db.SaveChangesAsync(ct);
        await tx.CommitAsync(ct);
        return Ok(AppResponse<OpeningResultDto>.Success(Result(true)));
    }

    static DateTime? ParseYmd(string? s) =>
        DateTime.TryParseExact(s, "yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture,
            System.Globalization.DateTimeStyles.None, out var d) ? d : null;
}
