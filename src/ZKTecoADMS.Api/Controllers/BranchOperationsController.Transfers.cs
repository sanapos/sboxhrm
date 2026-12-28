using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Chuyển kho giữa chi nhánh: nháp → gửi (trừ kho đi, hàng đang trên đường) → nhận (cộng kho đến; phần thiếu
/// trả về kho đi hoặc ghi hao hụt) / hủy (hàng đang chuyển trả về kho đi).
///  • Mỗi lần đổi trạng thái chạy trong transaction và «giành» phiếu bằng UPDATE có điều kiện trạng thái → hai máy
///    cùng bấm nhận / hủy / gửi chỉ một máy thắng (trước đây cả hai cùng chạy, tồn bị cộng hai lần).
///  • Gửi hàng tuần tự theo (cửa hàng, kho đi) bằng khóa advisory của PostgreSQL → hai phiếu gửi cùng lúc không
///    vượt tồn kho đi.
///  • Hàng có biến thể (size, màu…) chuyển theo từng biến thể; biến thể chỉ là ĐVT quy đổi / ĐVT phụ thì quy về
///    đơn vị cơ bản.
/// </summary>
public partial class BranchOperationsController
{
    // ═══════════════════════ Chuyển kho ═══════════════════════

    /// <param name="VariantId">Biến thể size / màu (bắt buộc với hàng có biến thể); biến thể chỉ-ĐVT được quy đổi.</param>
    /// <param name="UnitId">ĐVT phụ (PosProductUnit) — số lượng nhân hệ số quy đổi về đơn vị cơ bản.</param>
    public record TransferLineInput(
        Guid ProductId, Guid? VariantId, decimal Qty, List<string>? SerialNumbers = null, Guid? UnitId = null);

    public record CreateTransferRequest(Guid FromBranchId, Guid ToBranchId, string? Note, List<TransferLineInput> Lines, bool SendNow);

    /// <param name="ReceivedQty">Số thực nhận (bỏ trống = nhận đủ). Không được lớn hơn số gửi.</param>
    /// <param name="ShortfallAction">Phần thiếu: «return» (mặc định — trả về kho đi) hoặc «writeoff» (ghi hao hụt).</param>
    /// <param name="ReceivedSerials">Hàng có seri: các seri thực nhận (bắt buộc khi nhận thiếu).</param>
    public record ReceiveLineInput(
        Guid LineId, decimal? ReceivedQty, string? ShortfallAction = null, List<string>? ReceivedSerials = null);

    public record ReceiveTransferRequest(List<ReceiveLineInput>? Lines);

    private const string TransferProcessedElsewhere = "Phiếu đã được xử lý ở máy khác — tải lại để xem trạng thái mới";

    // ── Tồn kho đi cho màn tạo phiếu (theo đúng mặt hàng, kèm biến thể / ĐVT) ──

    public record TransferItemVariantDto(
        Guid Id, string Name, string? SkuCode, string? Barcode, decimal Qty, bool UnitOnly, decimal ConversionRate, string? UnitName);

    public record TransferItemUnitDto(Guid Id, string Name, decimal ConversionRate, string? Barcode);

    public record TransferItemDto(
        Guid ProductId, string ProductCode, string Name, string Unit, decimal Qty, bool RequiresSerial, bool AllowDecimalQty,
        bool HasVariants, List<TransferItemVariantDto> Variants, List<TransferItemUnitDto> Units,
        Guid? MatchedVariantId = null, Guid? MatchedUnitId = null);

    /// <summary>
    /// Tồn ở kho [branchId] của các mặt hàng cụ thể (productIds cách nhau dấu phẩy), kèm từng biến thể và ĐVT.
    /// Màn tạo phiếu dùng để kiểm «vượt tồn kho đi» đúng mặt hàng (trước đây tải 500 hàng đầu, hàng ngoài 500 bị coi
    /// là tồn 0).
    /// </summary>
    [HttpGet("stock/items")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TransferItemDto>>>> GetTransferItems(
        [FromQuery] Guid? branchId, [FromQuery] string? productIds)
    {
        var storeId = RequiredStoreId;
        var bId = branchId ?? branchCtx.CurrentBranchId ?? branchCtx.HeadquarterBranchId;
        if (bId == null || !branchCtx.CanAccess(bId))
            return Ok(AppResponse<List<TransferItemDto>>.Fail("Bạn không có quyền xem kho chi nhánh này"));
        var ids = (productIds ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(s => Guid.TryParse(s, out var g) ? g : Guid.Empty)
            .Where(g => g != Guid.Empty).Distinct().Take(500).ToList();
        if (ids.Count == 0) return Ok(AppResponse<List<TransferItemDto>>.Success([]));
        return Ok(AppResponse<List<TransferItemDto>>.Success(await BuildTransferItemsAsync(storeId, bId.Value, ids)));
    }

    /// <summary>
    /// Quét / gõ mã ở màn tạo phiếu: mã vạch / SKU biến thể → đúng biến thể; mã vạch ĐVT phụ → đúng ĐVT;
    /// mã hàng / mã vạch hàng → mặt hàng (có biến thể thì app hỏi chọn biến thể). Không thấy → data null.
    /// </summary>
    [HttpGet("stock/lookup")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<TransferItemDto?>>> LookupTransferItem(
        [FromQuery] Guid? branchId, [FromQuery] string? code)
    {
        var storeId = RequiredStoreId;
        var bId = branchId ?? branchCtx.CurrentBranchId ?? branchCtx.HeadquarterBranchId;
        if (bId == null || !branchCtx.CanAccess(bId))
            return Ok(AppResponse<TransferItemDto?>.Fail("Bạn không có quyền xem kho chi nhánh này"));
        var c = (code ?? "").Trim();
        if (c.Length == 0) return Ok(AppResponse<TransferItemDto?>.Success(null));
        var lc = c.ToLower();

        Guid? productId = null, variantId = null, unitId = null;
        var v = await db.PosProductVariants.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive &&
                        (x.Barcode == c || x.SkuCode.ToLower() == lc) &&
                        db.PosProducts.Any(p => p.Id == x.ProductId && p.Deleted == null && (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material || p.ProductType == PosProductType.Topping)))
            .Select(x => new { x.Id, x.ProductId }).FirstOrDefaultAsync();
        if (v != null) { productId = v.ProductId; variantId = v.Id; }
        if (productId == null)
        {
            var u = await db.PosProductUnits.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null && x.Barcode == c &&
                            db.PosProducts.Any(p => p.Id == x.ProductId && p.Deleted == null && (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material || p.ProductType == PosProductType.Topping)))
                .Select(x => new { x.Id, x.ProductId, x.IsBaseUnit }).FirstOrDefaultAsync();
            if (u != null) { productId = u.ProductId; unitId = u.IsBaseUnit ? null : u.Id; }
        }
        productId ??= await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material || p.ProductType == PosProductType.Topping) &&
                        (p.ProductCode.ToLower() == lc || p.Barcode == c))
            .Select(p => (Guid?)p.Id).FirstOrDefaultAsync();
        if (productId == null) return Ok(AppResponse<TransferItemDto?>.Success(null));

        var item = (await BuildTransferItemsAsync(storeId, bId.Value, [productId.Value])).FirstOrDefault();
        if (item == null) return Ok(AppResponse<TransferItemDto?>.Success(null));
        return Ok(AppResponse<TransferItemDto?>.Success(item with
        {
            MatchedVariantId = variantId,
            MatchedUnitId = unitId != null && item.Units.Any(x => x.Id == unitId) ? unitId : null,
        }));
    }

    private async Task<List<TransferItemDto>> BuildTransferItemsAsync(Guid storeId, Guid branchId, List<Guid> ids)
    {
        var products = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && ids.Contains(p.Id) && p.Deleted == null && (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material || p.ProductType == PosProductType.Topping))
            .Select(p => new { p.Id, p.ProductCode, p.Name, p.BaseUnitName, p.RequiresSerial, p.AllowDecimalQty, p.AllowAreaQty })
            .ToListAsync();
        var variants = await db.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && ids.Contains(v.ProductId) && v.Deleted == null && v.IsActive)
            .OrderBy(v => v.Name)
            .Select(v => new { v.Id, v.ProductId, v.Name, v.SkuCode, v.Barcode, v.AttributeJson })
            .ToListAsync();
        var units = await db.PosProductUnits.AsNoTracking()
            .Where(u => u.StoreId == storeId && ids.Contains(u.ProductId) && u.Deleted == null && !u.IsBaseUnit &&
                        u.ConversionRate > 0)
            .OrderBy(u => u.ConversionRate)
            .Select(u => new { u.Id, u.ProductId, u.UnitName, u.ConversionRate, u.Barcode })
            .ToListAsync();
        var qty = await BranchStockService.GetBranchQtyAsync(db, storeId, branchId, branchCtx.HeadquarterBranchId, ids);

        return products.Select(p =>
        {
            var baseQty = qty.GetValueOrDefault((p.Id, (Guid?)null));
            var vs = variants.Where(v => v.ProductId == p.Id).Select(v =>
            {
                var unitOnly = PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson);
                var rate = unitOnly ? PosVariantStockHelper.ParseConversionRate(v.AttributeJson) : 1;
                return new TransferItemVariantDto(
                    v.Id, v.Name, v.SkuCode, v.Barcode,
                    unitOnly ? PosVariantStockHelper.ToDisplayQty(baseQty, rate) : qty.GetValueOrDefault((p.Id, (Guid?)v.Id)),
                    unitOnly, rate, unitOnly ? PosVariantStockHelper.UnitNameOf(v.AttributeJson) ?? v.Name : null);
            }).ToList();
            return new TransferItemDto(
                p.Id, p.ProductCode, p.Name, p.BaseUnitName, baseQty, p.RequiresSerial, p.AllowDecimalQty || p.AllowAreaQty,
                vs.Any(v => !v.UnitOnly), vs,
                units.Where(u => u.ProductId == p.Id)
                    .Select(u => new TransferItemUnitDto(u.Id, u.UnitName, u.ConversionRate, u.Barcode)).ToList());
        }).ToList();
    }

    // ── Danh sách / chi tiết ──

    [HttpGet("transfers")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetTransfers([FromQuery] int? status, [FromQuery] Guid? branchId)
    {
        var storeId = RequiredStoreId;
        var q = db.PosStockTransfers.AsNoTracking().Include(t => t.Lines).Where(t => t.StoreId == storeId);
        if (status.HasValue) q = q.Where(t => (int)t.Status == status.Value);
        if (branchId.HasValue) q = q.Where(t => t.FromBranchId == branchId || t.ToBranchId == branchId);
        if (branchCtx.AllowedBranchIds is { } allowed)
        {
            var list = allowed.ToList();
            q = q.Where(t => list.Contains(t.FromBranchId) || list.Contains(t.ToBranchId));
        }
        var names = await BranchNamesAsync(storeId);
        var rows = await q.OrderByDescending(t => t.CreatedAt).Take(300).ToListAsync();
        return Ok(AppResponse<object>.Success(rows.Select(t => TransferDto(t, names)).ToList()));
    }

    [HttpGet("transfers/{id:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetTransfer(Guid id)
    {
        var storeId = RequiredStoreId;
        var t = await db.PosStockTransfers.AsNoTracking().Include(x => x.Lines)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (t == null || !(branchCtx.CanAccess(t.FromBranchId) || branchCtx.CanAccess(t.ToBranchId)))
            return Ok(AppResponse<object>.Fail("Không tìm thấy phiếu chuyển kho"));
        return Ok(AppResponse<object>.Success(TransferDto(t, await BranchNamesAsync(storeId))));
    }

    // ── Tạo / gửi / nhận / hủy ──

    [HttpPost("transfers")]
    [StoreWriteQueue]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> CreateTransfer([FromBody] CreateTransferRequest req)
    {
        var storeId = RequiredStoreId;
        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId);
        var from = branches.FirstOrDefault(b => b.Id == req.FromBranchId);
        var to = branches.FirstOrDefault(b => b.Id == req.ToBranchId);
        if (from == null || to == null)
            return Ok(AppResponse<object>.Fail("Chi nhánh không hợp lệ"));
        if (req.FromBranchId == req.ToBranchId)
            return Ok(AppResponse<object>.Fail("Kho đi và kho đến phải khác nhau"));
        if (!from.IsActive || !to.IsActive)
            return Ok(AppResponse<object>.Fail($"Chi nhánh «{(!from.IsActive ? from.Name : to.Name)}» đang tạm ngưng hoạt động — không chuyển kho được"));
        if (!branchCtx.CanAccess(req.FromBranchId))
            return Ok(AppResponse<object>.Fail("Bạn chỉ được chuyển hàng từ chi nhánh mình quản lý"));
        if (await BranchActionDeniedAsync(storeId, req.FromBranchId, BranchAction.Create) is { } denied)
            return Ok(AppResponse<object>.Fail(denied));
        var input = (req.Lines ?? []).Where(l => l.Qty > 0).ToList();
        if (input.Count == 0) return Ok(AppResponse<object>.Fail("Chưa có hàng cần chuyển"));

        var (lines, lineErr) = await BuildTransferLinesAsync(storeId, input);
        if (lineErr != null) return Ok(AppResponse<object>.Fail(lineErr));

        await using var tx = await db.Database.BeginTransactionAsync();
        var transfer = new PosStockTransfer
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            TransferNo = await NextTransferNoAsync(storeId),
            FromBranchId = req.FromBranchId,
            ToBranchId = req.ToBranchId,
            Note = req.Note?.Trim(),
            CreatedByName = CurrentUserEmail,
            CreatedAt = DateTime.UtcNow,
        };
        foreach (var l in lines!)
        {
            l.TransferId = transfer.Id;
            transfer.Lines.Add(l);
        }
        db.PosStockTransfers.Add(transfer);

        if (req.SendNow)
        {
            await LockBranchSendAsync(storeId, req.FromBranchId);
            var err = await SendInternalAsync(transfer);
            if (err != null)
            {
                await tx.RollbackAsync();
                return Ok(AppResponse<object>.Fail(err));
            }
        }
        await db.SaveChangesAsync();
        await tx.CommitAsync();
        return Ok(AppResponse<object>.Success(TransferDto(transfer, await BranchNamesAsync(storeId))));
    }

    [HttpPost("transfers/{id:guid}/send")]
    [StoreWriteQueue]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SendTransfer(Guid id)
    {
        var storeId = RequiredStoreId;
        var t = await db.PosStockTransfers.AsTracking().Include(x => x.Lines)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (t == null || !branchCtx.CanAccess(t.FromBranchId)) return Ok(AppResponse<object>.Fail("Không tìm thấy phiếu"));
        if (t.Status != PosStockTransferStatus.Draft) return Ok(AppResponse<object>.Fail("Phiếu đã được gửi hoặc đã hủy"));
        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId);
        var inactive = branches.FirstOrDefault(b => (b.Id == t.FromBranchId || b.Id == t.ToBranchId) && !b.IsActive);
        if (inactive != null)
            return Ok(AppResponse<object>.Fail($"Chi nhánh «{inactive.Name}» đang tạm ngưng hoạt động — không gửi hàng được"));
        if (await BranchActionDeniedAsync(storeId, t.FromBranchId, BranchAction.Edit) is { } denied)
            return Ok(AppResponse<object>.Fail(denied));

        await using var tx = await db.Database.BeginTransactionAsync();
        await LockBranchSendAsync(storeId, t.FromBranchId);
        // Giữ khóa dòng phiếu (trạng thái vẫn Nháp tới lúc lưu — để tồn trụ sở chưa tính phiếu này là «đang chuyển»);
        // máy thứ hai chờ rồi thấy phiếu đã «Đã gửi» → 0 dòng.
        if (!await ClaimTransferAsync(t.Id, storeId, PosStockTransferStatus.Draft, PosStockTransferStatus.Draft))
        {
            await tx.RollbackAsync();
            return Ok(AppResponse<object>.Fail(TransferProcessedElsewhere));
        }
        var err = await SendInternalAsync(t);
        if (err != null)
        {
            await tx.RollbackAsync();
            return Ok(AppResponse<object>.Fail(err));
        }
        await db.SaveChangesAsync();
        await tx.CommitAsync();
        return Ok(AppResponse<object>.Success(TransferDto(t, await BranchNamesAsync(storeId))));
    }

    [HttpPost("transfers/{id:guid}/receive")]
    [StoreWriteQueue]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> ReceiveTransfer(Guid id, [FromBody] ReceiveTransferRequest? req)
    {
        var storeId = RequiredStoreId;
        var t = await db.PosStockTransfers.AsTracking().Include(x => x.Lines)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (t == null || !branchCtx.CanAccess(t.ToBranchId)) return Ok(AppResponse<object>.Fail("Không tìm thấy phiếu"));
        if (t.Status != PosStockTransferStatus.Sent) return Ok(AppResponse<object>.Fail("Phiếu chưa gửi hoặc đã xử lý"));
        if (await BranchActionDeniedAsync(storeId, t.ToBranchId, BranchAction.Create) is { } denied &&
            await BranchActionDeniedAsync(storeId, t.ToBranchId, BranchAction.Edit) is not null)
            return Ok(AppResponse<object>.Fail(denied));

        var inputs = (req?.Lines ?? []).ToList();
        if (inputs.GroupBy(x => x.LineId).Any(g => g.Count() > 1))
            return Ok(AppResponse<object>.Fail("Một dòng hàng xuất hiện hai lần trong yêu cầu nhận — tải lại phiếu rồi nhận lại"));
        var lineIds = t.Lines.Select(l => l.Id).ToHashSet();
        if (inputs.Any(x => !lineIds.Contains(x.LineId)))
            return Ok(AppResponse<object>.Fail("Có dòng hàng không thuộc phiếu này — tải lại phiếu rồi nhận lại"));
        var byLine = inputs.ToDictionary(x => x.LineId);

        var productIds = t.Lines.Select(l => l.ProductId).Distinct().ToList();
        var decimalOk = await db.PosProducts.AsNoTracking().Where(p => productIds.Contains(p.Id))
            .Select(p => new { p.Id, Ok = (p.AllowDecimalQty || p.AllowAreaQty) && !p.RequiresSerial })
            .ToDictionaryAsync(p => p.Id, p => p.Ok);
        var realVariantProducts = await RealVariantProductIdsAsync(storeId, productIds);

        var serialPicks = new Dictionary<Guid, List<string>>();
        var plan = new List<(PosStockTransferLine Line, decimal Got, bool WriteOff)>();
        foreach (var line in t.Lines)
        {
            byLine.TryGetValue(line.Id, out var inp);
            var serials = PosSerialRegistry.Parse(line.SerialNumbersText);
            var got = inp?.ReceivedQty ?? line.Qty;
            if (serials.Count > 0 && inp?.ReceivedSerials != null)
            {
                var picked = inp.ReceivedSerials.Select(PosSerialRegistry.Normalize).Where(s => s.Length > 0).ToList();
                if (picked.Count != picked.Distinct().Count())
                    return Ok(AppResponse<object>.Fail($"Seri bị trùng ở dòng «{line.ProductName}»"));
                var unknown = picked.Except(serials).ToList();
                if (unknown.Count > 0)
                    return Ok(AppResponse<object>.Fail(
                        $"Seri {string.Join(", ", unknown)} không thuộc dòng «{line.ProductName}» của phiếu"));
                if (inp.ReceivedQty.HasValue && inp.ReceivedQty.Value != picked.Count)
                    return Ok(AppResponse<object>.Fail(
                        $"«{line.ProductName}»: đã tích {picked.Count} seri nhưng thực nhận ghi {inp.ReceivedQty.Value:0.##}"));
                got = picked.Count;
                serialPicks[line.Id] = picked;
            }
            if (got < 0)
                return Ok(AppResponse<object>.Fail($"«{line.ProductName}»: số thực nhận không được âm"));
            if (got > line.Qty)
                return Ok(AppResponse<object>.Fail(
                    $"«{line.ProductName}»: thực nhận {got:0.##} nhiều hơn số gửi {line.Qty:0.##}. " +
                    "Hàng dư nhập kho bằng phiếu nhập hoặc kiểm kho riêng."));
            if (got != Math.Floor(got) && !decimalOk.GetValueOrDefault(line.ProductId))
                return Ok(AppResponse<object>.Fail($"«{line.ProductName}»: số thực nhận phải là số nguyên"));
            if (serials.Count > 0 && got < serials.Count && !serialPicks.ContainsKey(line.Id))
                return Ok(AppResponse<object>.Fail(
                    $"«{line.ProductName}» nhận thiếu hàng có seri — tích chọn đúng các seri đã nhận"));
            var action = (inp?.ShortfallAction ?? "return").Trim().ToLowerInvariant();
            if (action is not ("return" or "writeoff"))
                return Ok(AppResponse<object>.Fail("Cách xử lý phần nhận thiếu không hợp lệ"));
            var writeOff = action == "writeoff" && got < line.Qty;
            if (writeOff && line.VariantId == null && realVariantProducts.Contains(line.ProductId))
                return Ok(AppResponse<object>.Fail(
                    $"«{line.ProductName}» (phiếu cũ chưa chọn biến thể) không ghi hao hụt được — chọn «Trả về kho đi»"));
            plan.Add((line, got, writeOff));
        }

        await using var tx = await db.Database.BeginTransactionAsync();
        if (!await ClaimTransferAsync(t.Id, storeId, PosStockTransferStatus.Sent, PosStockTransferStatus.Received))
        {
            await tx.RollbackAsync();
            return Ok(AppResponse<object>.Fail(TransferProcessedElsewhere));
        }

        var hq = branchCtx.HeadquarterBranchId;
        var txRows = new List<(PosStockTransferLine, Guid, decimal, string)>();
        var writeOffs = new List<(PosStockTransferLine Line, decimal Qty)>();
        foreach (var (line, got, writeOff) in plan)
        {
            line.ReceivedQty = got;
            var shortQty = line.Qty - got;
            line.WrittenOffQty = writeOff ? shortQty : null;
            await AdjustAsync(storeId, t.ToBranchId, hq, line.ProductId, line.VariantId, got);
            if (got > 0) txRows.Add((line, t.ToBranchId, got, "Chuyển kho đến — đã nhận"));
            if (shortQty <= 0) continue;
            if (writeOff)
            {
                // Hàng mất / hỏng trên đường: không về kho nào. Thẻ kho: «về kho đi» rồi xuất hao hụt ngay tại kho
                // đi → tồn chi nhánh khớp tổng thẻ kho, tổng cửa hàng giảm đúng phần mất.
                txRows.Add((line, t.FromBranchId, shortQty, "Chuyển kho nhận thiếu — hàng thất lạc, ghi hao hụt"));
                writeOffs.Add((line, shortQty));
            }
            else
            {
                // Kho đến nhận số thực nhận; phần thiếu trả lại kho đi.
                await AdjustAsync(storeId, t.FromBranchId, hq, line.ProductId, line.VariantId, shortQty);
                txRows.Add((line, t.FromBranchId, shortQty, "Chuyển kho nhận thiếu — hoàn về kho đi"));
            }
        }
        await PosSerialRegistry.ReceiveTransferAsync(db, storeId, t, serialPicks, CurrentUserEmail);
        await PosStockLotHelper.ReceiveTransferLotsAsync(db, t, CurrentUserEmail);
        await ApplyTransferWriteOffsAsync(t, writeOffs);
        await AddTransferTxAsync(t, txRows);
        await AddWriteOffTxAsync(t, writeOffs);
        t.Status = PosStockTransferStatus.Received;
        t.ReceivedAt = DateTime.UtcNow;
        t.ReceivedByName = CurrentUserEmail;
        await db.SaveChangesAsync();
        await tx.CommitAsync();
        return Ok(AppResponse<object>.Success(TransferDto(t, await BranchNamesAsync(storeId))));
    }

    [HttpPost("transfers/{id:guid}/cancel")]
    [StoreWriteQueue]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> CancelTransfer(Guid id)
    {
        var storeId = RequiredStoreId;
        var t = await db.PosStockTransfers.AsTracking().Include(x => x.Lines)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (t == null || !branchCtx.CanAccess(t.FromBranchId)) return Ok(AppResponse<object>.Fail("Không tìm thấy phiếu"));
        if (t.Status is PosStockTransferStatus.Received or PosStockTransferStatus.Cancelled)
            return Ok(AppResponse<object>.Fail("Phiếu đã nhận hoặc đã hủy"));
        if (await BranchActionDeniedAsync(storeId, t.FromBranchId, BranchAction.Delete) is { } denied)
            return Ok(AppResponse<object>.Fail(denied));

        var was = t.Status;
        await using var tx = await db.Database.BeginTransactionAsync();
        if (!await ClaimTransferAsync(t.Id, storeId, was, PosStockTransferStatus.Cancelled))
        {
            await tx.RollbackAsync();
            return Ok(AppResponse<object>.Fail(TransferProcessedElsewhere));
        }
        if (was == PosStockTransferStatus.Sent)
        {
            // Đang trên đường → hoàn lại kho đi.
            foreach (var line in t.Lines)
                await AdjustAsync(storeId, t.FromBranchId, branchCtx.HeadquarterBranchId, line.ProductId, line.VariantId, line.Qty);
            await PosSerialRegistry.CancelTransferAsync(db, storeId, t.Id);
            await PosStockLotHelper.CancelTransferLotsAsync(db, t, CurrentUserEmail);
            await AddTransferTxAsync(t, t.Lines.Select(l => (l, t.FromBranchId, l.Qty, "Hủy chuyển kho — hoàn về kho đi")));
        }
        t.Status = PosStockTransferStatus.Cancelled;
        await db.SaveChangesAsync();
        await tx.CommitAsync();
        return Ok(AppResponse<object>.Success(true));
    }

    // ── Nội bộ ──

    /// <summary>
    /// «Giành» phiếu: UPDATE … WHERE Id AND Status = expected trong transaction đang mở. Đúng 1 dòng → máy này xử lý;
    /// 0 dòng → máy khác vừa gửi / nhận / hủy. Dòng phiếu bị khóa tới khi commit nên máy thứ hai chờ rồi thấy trạng
    /// thái mới.
    /// </summary>
    private async Task<bool> ClaimTransferAsync(
        Guid id, Guid storeId, PosStockTransferStatus expected, PosStockTransferStatus next)
    {
        var n = await db.PosStockTransfers
            .Where(x => x.Id == id && x.StoreId == storeId && x.Status == expected)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Status, next));
        return n == 1;
    }

    /// <summary>
    /// Khóa advisory theo (cửa hàng, kho đi) tới hết transaction: các lần gửi hàng từ cùng một kho chạy lần lượt,
    /// lần sau đọc tồn đã trừ của lần trước → không vượt tồn kho đi.
    /// </summary>
    private async Task LockBranchSendAsync(Guid storeId, Guid fromBranchId)
    {
        if (!db.Database.IsNpgsql()) return;
        var a = $"sbox-transfer-send:{storeId:N}";
        var b = fromBranchId.ToString("N");
        await db.Database.ExecuteSqlInterpolatedAsync($"SELECT pg_advisory_xact_lock(hashtext({a}), hashtext({b}))");
    }

    /// <summary>Quyền Thêm / Sửa / Xóa theo «Phân quyền chi nhánh» (như chứng từ khác) — null = được phép.</summary>
    private async Task<string?> BranchActionDeniedAsync(Guid storeId, Guid branchId, BranchAction action)
    {
        if (!branchCtx.RestrictWrites || branchCtx.UserId is not Guid userId) return null;
        if (await BranchStockService.CanActOnBranchAsync(db, userId, storeId, branchId, action)) return null;
        return action switch
        {
            BranchAction.Create => "Tài khoản không có quyền Thêm chứng từ ở chi nhánh này (Phân quyền chi nhánh).",
            BranchAction.Edit => "Tài khoản không có quyền Sửa chứng từ ở chi nhánh này (Phân quyền chi nhánh).",
            _ => "Tài khoản không có quyền Xóa / hủy chứng từ ở chi nhánh này (Phân quyền chi nhánh).",
        };
    }

    /// <summary>Hàng có biến thể thật (size, màu… — không tính biến thể chỉ là ĐVT) đang dùng.</summary>
    private async Task<HashSet<Guid>> RealVariantProductIdsAsync(Guid storeId, IReadOnlyCollection<Guid> productIds)
    {
        var rows = await db.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && productIds.Contains(v.ProductId) && v.Deleted == null && v.IsActive)
            .Select(v => new { v.ProductId, v.AttributeJson })
            .ToListAsync();
        return rows.Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson)).Select(v => v.ProductId).ToHashSet();
    }

    /// <summary>
    /// Dựng dòng phiếu từ yêu cầu: hàng có biến thể thật phải chọn biến thể; biến thể chỉ-ĐVT và ĐVT phụ quy về
    /// đơn vị cơ bản (dòng lưu theo đơn vị cơ bản, không gắn biến thể).
    /// </summary>
    private async Task<(List<PosStockTransferLine>? Lines, string? Error)> BuildTransferLinesAsync(
        Guid storeId, List<TransferLineInput> input)
    {
        var productIds = input.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && productIds.Contains(p.Id) && p.Deleted == null)
            .Select(p => new
            {
                p.Id, p.Name, p.ProductCode, p.BaseUnitName, p.ProductType,
                p.AllowDecimalQty, p.AllowAreaQty, p.RequiresSerial, p.SessionPackCount,
            })
            .ToDictionaryAsync(p => p.Id);
        var variants = await db.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && productIds.Contains(v.ProductId) && v.Deleted == null)
            .Select(v => new { v.Id, v.Name, v.SkuCode, v.ProductId, v.AttributeJson, v.IsActive })
            .ToListAsync();
        var variantById = variants.ToDictionary(v => v.Id);
        var realVariantProducts = variants
            .Where(v => v.IsActive && !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .Select(v => v.ProductId).ToHashSet();
        var unitIds = input.Where(l => l.UnitId != null).Select(l => l.UnitId!.Value).Distinct().ToList();
        var units = await db.PosProductUnits.AsNoTracking()
            .Where(u => u.StoreId == storeId && unitIds.Contains(u.Id) && u.Deleted == null)
            .Select(u => new { u.Id, u.ProductId, u.UnitName, u.ConversionRate, u.IsBaseUnit })
            .ToDictionaryAsync(u => u.Id);

        var result = new List<PosStockTransferLine>();
        foreach (var l in input)
        {
            if (!products.TryGetValue(l.ProductId, out var p))
                return (null, "Có sản phẩm không tồn tại");
            // Hàng hóa / NVL / topping đều có tồn theo chi nhánh (bán ở chi nhánh kiểm tồn chi nhánh cả NVL) — trước đây
            // chỉ nhận hàng hóa nên chi nhánh không lấy được NVL về để pha chế.
            if (!PosProductTypeRules.TracksInventory(p.ProductType))
                return (null, $"«{p.Name}» không phải hàng hóa có tồn kho");

            var qty = l.Qty;
            Guid? variantId = null;
            var name = p.Name;
            var sku = p.ProductCode;
            var unitOnlyVariant = false;
            if (l.VariantId is Guid vid)
            {
                if (!variantById.TryGetValue(vid, out var v) || v.ProductId != l.ProductId)
                    return (null, "Biến thể không hợp lệ");
                if (PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
                {
                    // Biến thể chỉ là ĐVT (thùng, lốc…): tồn chung đơn vị cơ bản → chuyển theo đơn vị cơ bản.
                    unitOnlyVariant = true;
                    qty = PosVariantStockHelper.ToBaseQty(qty, PosVariantStockHelper.ParseConversionRate(v.AttributeJson));
                }
                else
                {
                    if (!v.IsActive) return (null, $"Biến thể «{v.Name}» của «{p.Name}» đang ngừng dùng");
                    variantId = vid;
                    name = $"{p.Name} - {v.Name}";
                    if (!string.IsNullOrWhiteSpace(v.SkuCode)) sku = v.SkuCode;
                }
            }
            else if (realVariantProducts.Contains(l.ProductId))
                return (null, $"«{p.Name}» có nhiều biến thể (size, màu…) — chọn biến thể cần chuyển cho từng dòng");

            if (l.UnitId is Guid uid)
            {
                if (!units.TryGetValue(uid, out var u) || u.ProductId != l.ProductId || u.ConversionRate <= 0)
                    return (null, $"Đơn vị tính của «{p.Name}» không hợp lệ");
                if (unitOnlyVariant)
                    return (null, $"«{p.Name}»: mỗi dòng chỉ chọn một đơn vị tính");
                if (!u.IsBaseUnit) qty *= u.ConversionRate;
            }
            qty = Math.Round(qty, 4);

            // Chuyển 2,5 kg chỉ khi hàng bật «Bán số lẻ» — như nhập / xuất / bán (kiểm theo đơn vị cơ bản đã quy đổi).
            var qtyErr = PosQtyRules.ValidateLineQty(new PosProduct
            {
                Name = p.Name, ProductType = p.ProductType, AllowDecimalQty = p.AllowDecimalQty,
                AllowAreaQty = p.AllowAreaQty, RequiresSerial = p.RequiresSerial, SessionPackCount = p.SessionPackCount,
            }, qty, "Chuyển kho");
            if (qtyErr != null) return (null, qtyErr);

            result.Add(new PosStockTransferLine
            {
                Id = Guid.NewGuid(),
                ProductId = l.ProductId,
                VariantId = variantId,
                ProductName = name,
                Sku = sku,
                Unit = p.BaseUnitName,
                Qty = qty,
                SerialNumbersText = l.SerialNumbers is { Count: > 0 } ? PosSerialRegistry.Join(l.SerialNumbers) : null,
            });
        }
        return (result, null);
    }

    /// <summary>
    /// Ghi thẻ kho cho chuyển kho (số + ở chi nhánh nào) để lịch sử tồn giải thích được vì sao tồn chi nhánh đổi.
    /// Tổng tồn cửa hàng không đổi nên các dòng này không sửa OnHandQty.
    /// </summary>
    private async Task AddTransferTxAsync(
        PosStockTransfer t, IEnumerable<(PosStockTransferLine Line, Guid BranchId, decimal Qty, string Note)> rows)
    {
        var list = rows.Where(r => r.Qty != 0).ToList();
        if (list.Count == 0) return;
        var ids = list.Select(r => r.Line.ProductId).Distinct().ToList();
        // Tổng tồn không đổi nhưng tồn từng chi nhánh đổi: đánh dấu để máy bán ở hai chi nhánh nhận tồn mới (máy bán chỉ
        // hỏi hàng có UpdatedAt mới — trước đây nhận hàng chuyển tới rồi màn bán vẫn «Hết hàng» tới 6 giờ).
        DateTime? now = DateTime.UtcNow;
        await db.PosProducts.Where(p => ids.Contains(p.Id) && p.StoreId == t.StoreId)
            .ExecuteUpdateAsync(s => s.SetProperty(p => p.UpdatedAt, now));
        var prods = await db.PosProducts.AsNoTracking().Where(p => ids.Contains(p.Id))
            .Select(p => new { p.Id, p.OnHandQty, p.CostPrice }).ToDictionaryAsync(p => p.Id);
        foreach (var (line, branchId, qty, note) in list)
        {
            if (!prods.TryGetValue(line.ProductId, out var p)) continue;
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = t.StoreId,
                BranchId = branchId,
                ProductId = line.ProductId,
                VariantId = line.VariantId,
                TransactionType = qty < 0 ? PosStockTransactionType.TransferOut : PosStockTransactionType.TransferIn,
                QtyChange = qty,
                QtyAfter = p.OnHandQty,
                UnitCost = p.CostPrice,
                LineAmount = Math.Abs(qty) * p.CostPrice,
                ReferenceNo = t.TransferNo,
                Note = $"{note} ({t.TransferNo})",
                IsActive = true,
                CreatedBy = CurrentUserEmail,
            });
        }
    }

    /// <summary>
    /// Ghi hao hụt phần nhận thiếu: trừ tồn cửa hàng (hàng + biến thể) bằng UPDATE cộng dồn — không qua entity nên
    /// interceptor không trừ thêm tồn chi nhánh nào (hàng đã rời kho đi lúc gửi, không về kho đến).
    /// </summary>
    private async Task ApplyTransferWriteOffsAsync(PosStockTransfer t, List<(PosStockTransferLine Line, decimal Qty)> writeOffs)
    {
        foreach (var (line, qty) in writeOffs)
        {
            await db.PosProducts.Where(p => p.Id == line.ProductId && p.StoreId == t.StoreId)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.OnHandQty, p => p.OnHandQty - qty));
            if (line.VariantId is Guid vid)
                await db.PosProductVariants.Where(v => v.Id == vid && v.ProductId == line.ProductId)
                    .ExecuteUpdateAsync(s => s.SetProperty(v => v.OnHandQty, v => v.OnHandQty - qty));
        }
    }

    /// <summary>Thẻ kho «Xuất kho — hao hụt chuyển kho» tại kho đi cho phần ghi hao hụt.</summary>
    private async Task AddWriteOffTxAsync(PosStockTransfer t, List<(PosStockTransferLine Line, decimal Qty)> writeOffs)
    {
        if (writeOffs.Count == 0) return;
        var ids = writeOffs.Select(w => w.Line.ProductId).Distinct().ToList();
        var prods = await db.PosProducts.AsNoTracking().Where(p => ids.Contains(p.Id))
            .Select(p => new { p.Id, p.OnHandQty, p.CostPrice }).ToDictionaryAsync(p => p.Id);
        var vids = writeOffs.Where(w => w.Line.VariantId != null).Select(w => w.Line.VariantId!.Value).Distinct().ToList();
        var vars = await db.PosProductVariants.AsNoTracking().Where(v => vids.Contains(v.Id))
            .Select(v => new { v.Id, v.OnHandQty, v.CostPrice }).ToDictionaryAsync(v => v.Id);
        foreach (var (line, qty) in writeOffs)
        {
            if (!prods.TryGetValue(line.ProductId, out var p)) continue;
            var v = line.VariantId is Guid vid ? vars.GetValueOrDefault(vid) : null;
            var cost = v is { CostPrice: > 0 } ? v.CostPrice : p.CostPrice;
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = t.StoreId,
                BranchId = t.FromBranchId,
                ProductId = line.ProductId,
                VariantId = line.VariantId,
                TransactionType = PosStockTransactionType.StockOut,
                QtyChange = -qty,
                QtyAfter = v?.OnHandQty ?? p.OnHandQty,
                UnitCost = cost,
                LineAmount = qty * cost,
                ReferenceNo = t.TransferNo,
                Note = $"Hao hụt chuyển kho — hàng mất / hỏng trên đường ({t.TransferNo})",
                IsActive = true,
                CreatedBy = CurrentUserEmail,
            });
        }
    }

    /// <summary>Trừ kho đi (kiểm đủ hàng) → trạng thái Đã gửi (hàng đang trên đường). Gọi trong transaction đã khóa kho đi.</summary>
    private async Task<string?> SendInternalAsync(PosStockTransfer t)
    {
        var hq = branchCtx.HeadquarterBranchId;
        var productIds = t.Lines.Select(l => l.ProductId).Distinct().ToList();
        // Phiếu nháp cũ (trước khi chọn được biến thể) có dòng hàng nhiều biến thể nhưng không ghi biến thể:
        // gửi thì chỉ tồn cấp hàng đổi, tồn biến thể / lô biến thể đứng yên → chặn.
        var realVariantProducts = await RealVariantProductIdsAsync(t.StoreId, productIds);
        var missing = t.Lines.FirstOrDefault(l => l.VariantId == null && realVariantProducts.Contains(l.ProductId));
        if (missing != null)
            return $"«{missing.ProductName}» có nhiều biến thể nhưng phiếu chưa chọn biến thể — hủy phiếu này và tạo lại, chọn biến thể cho từng dòng";

        // Đọc tồn SAU khi đã giữ khóa kho đi → thấy phần các phiếu gửi trước vừa trừ.
        var avail = await BranchStockService.GetBranchQtyAsync(db, t.StoreId, t.FromBranchId, hq, productIds);
        foreach (var g in t.Lines.GroupBy(l => (l.ProductId, l.VariantId)))
        {
            var need = g.Sum(x => x.Qty);
            var have = avail.GetValueOrDefault(g.Key);
            if (need > have)
                return $"«{g.First().ProductName}» chỉ còn {have:0.##} ở kho đi (cần {need:0.##})";
        }
        var serialErr = await PosSerialRegistry.SendTransferAsync(db, t.StoreId, t, hq);
        if (serialErr != null) return serialErr;
        try { await PosStockLotHelper.SendTransferLotsAsync(db, t, CurrentUserEmail); }
        catch (InvalidOperationException ex) { return ex.Message; }
        foreach (var line in t.Lines)
            await AdjustAsync(t.StoreId, t.FromBranchId, hq, line.ProductId, line.VariantId, -line.Qty);
        await AddTransferTxAsync(t, t.Lines.Select(l => (l, t.FromBranchId, -l.Qty, "Chuyển kho đi — hàng đang trên đường")));
        t.Status = PosStockTransferStatus.Sent;
        t.SentAt = DateTime.UtcNow;
        t.SentByName = CurrentUserEmail;
        return null;
    }

    /// <summary>
    /// Cộng/trừ tồn chi nhánh (trụ sở tính ngầm nên bỏ qua). Dòng biến thể chỉnh cả dòng biến thể lẫn dòng cấp
    /// sản phẩm (tồn sản phẩm quản lý biến thể = tổng các biến thể) — như bán hàng qua interceptor.
    /// Ghi atomic ngay (BranchStockService.AddAsync) — nơi gọi đang trong transaction.
    /// </summary>
    private async Task AdjustAsync(Guid storeId, Guid branchId, Guid? hq, Guid productId, Guid? variantId, decimal delta)
    {
        if (branchId == hq || delta == 0) return;
        await BranchStockService.AddAsync(db, storeId, branchId, productId, variantId, delta);
        if (variantId != null)
            await BranchStockService.AddAsync(db, storeId, branchId, productId, null, delta);
    }

    /// <summary>
    /// Số phiếu CKyyMMdd-NNN: lấy số lớn nhất trong ngày + 1 dưới khóa advisory theo cửa hàng (trước đây đếm số phiếu
    /// + 1 → hai phiếu cùng lúc trùng số, phiếu bị xóa làm trùng số cũ). Gọi trong transaction.
    /// </summary>
    private async Task<string> NextTransferNoAsync(Guid storeId)
    {
        if (db.Database.IsNpgsql())
        {
            var a = "sbox-transfer-no";
            var b = storeId.ToString("N");
            await db.Database.ExecuteSqlInterpolatedAsync($"SELECT pg_advisory_xact_lock(hashtext({a}), hashtext({b}))");
        }
        var prefix = $"CK{DateTime.UtcNow.AddHours(7):yyMMdd}";
        // Tính cả phiếu đã xóa — không cấp lại số của phiếu đã xóa (lịch sử đối soát có hai phiếu cùng số).
        var nos = await db.PosStockTransfers.IgnoreQueryFilters().AsNoTracking()
            .Where(t => t.StoreId == storeId && t.TransferNo.StartsWith(prefix))
            .Select(t => t.TransferNo)
            .ToListAsync();
        var max = 0;
        foreach (var no in nos)
        {
            var dash = no.LastIndexOf('-');
            if (dash > 0 && int.TryParse(no[(dash + 1)..], out var n) && n > max) max = n;
        }
        return $"{prefix}-{Math.Max(max, nos.Count) + 1:000}";
    }

    private async Task<Dictionary<Guid, string>> BranchNamesAsync(Guid storeId)
        => (await BranchStockService.GetStoreBranchesAsync(db, storeId)).ToDictionary(b => b.Id, b => b.Name);

    private static object TransferDto(PosStockTransfer t, Dictionary<Guid, string> names) => new
    {
        t.Id,
        t.TransferNo,
        t.FromBranchId,
        fromBranchName = names.GetValueOrDefault(t.FromBranchId, "—"),
        t.ToBranchId,
        toBranchName = names.GetValueOrDefault(t.ToBranchId, "—"),
        status = (int)t.Status,
        statusLabel = t.Status switch
        {
            PosStockTransferStatus.Draft => "Nháp",
            PosStockTransferStatus.Sent => "Đang chuyển",
            PosStockTransferStatus.Received => "Đã nhận",
            _ => "Đã hủy",
        },
        t.Note,
        t.CreatedByName,
        t.SentByName,
        t.ReceivedByName,
        t.CreatedAt,
        t.SentAt,
        t.ReceivedAt,
        totalQty = t.Lines.Sum(l => l.Qty),
        lines = t.Lines.OrderBy(l => l.ProductName).ThenBy(l => l.Id).Select(l => new
        {
            l.Id, l.ProductId, l.VariantId, l.ProductName, l.Sku, l.Unit, l.Qty, l.ReceivedQty, l.WrittenOffQty,
            serialNumbers = PosSerialRegistry.Parse(l.SerialNumbersText),
        }).ToList(),
    };
}
