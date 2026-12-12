using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Interceptors;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Thẻ kho giải thích được tồn (12/12/2026): mọi đường đổi tồn hàng / biến thể đều có dòng thẻ kho — nhập Excel có tồn đầu,
/// tạo / sửa / xóa / bật lại biến thể, đổi loại hàng sang không quản lý tồn, sửa tồn tay có giá vốn (vào KQKD).
/// Kiểm: Σ SL thẻ kho của hàng (bắt đầu từ hàng mới) = tồn hiện tại; có chi nhánh thì tồn chi nhánh đúng.
/// </summary>
[Collection("pos-pg")]
public class PosStockLedgerCoverageTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed record Shop(Guid Store, Guid Hq, Guid B);

    /// <summary>Chi nhánh đang thao tác cho interceptor tồn chi nhánh (như middleware đặt theo người dùng).</summary>
    readonly BranchContext _ctx = new();

    /// <summary>DbContext có interceptor tồn chi nhánh như bản chạy thật.</summary>
    ZKTecoDbContext Db() => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseNpgsql(Fx.ConnectionString!)
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .AddInterceptors(new BranchStockInterceptor(_ctx))
        .Options);

    async Task<Shop> ShopAsync()
    {
        var store = await Fx.NewStoreAsync();
        var hq = Guid.NewGuid();
        var b = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.Branches.AddRange(
            new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
            new Branch { Id = b, StoreId = store, Code = "B", Name = "Chi nhánh B", IsActive = true });
        await db.SaveChangesAsync();
        return new Shop(store, hq, b);
    }

    static PosProductsController Products(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosProductsController(db, null!, null!, NullLogger<PosProductsController>.Instance), store);

    static PosProductVariantsController Variants(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosProductVariantsController(db, NullLogger<PosProductVariantsController>.Instance), store);

    async Task<decimal> LedgerSumAsync(Guid productId, Guid? variantId = null, bool variantOnly = false)
    {
        await using var db = Fx.NewDb();
        var q = db.PosStockTransactions.Where(t => t.ProductId == productId && t.Deleted == null);
        if (variantOnly) q = q.Where(t => t.VariantId == variantId);
        return await q.SumAsync(t => t.QtyChange);
    }

    async Task<(decimal Product, Dictionary<Guid, decimal> Variants)> StockAsync(Guid productId)
    {
        await using var db = Fx.NewDb();
        var p = await db.PosProducts.IgnoreQueryFilters().SingleAsync(x => x.Id == productId);
        var vs = await db.PosProductVariants.IgnoreQueryFilters().Where(v => v.ProductId == productId)
            .ToDictionaryAsync(v => v.Id, v => v.OnHandQty);
        return (p.OnHandQty, vs);
    }

    async Task AssertLedgerExplainsStockAsync(Guid productId)
    {
        var (onHand, _) = await StockAsync(productId);
        Assert.Equal(onHand, await LedgerSumAsync(productId));
    }

    async Task<decimal> BranchQtyAsync(Shop s, Guid branch, Guid productId, Guid? variantId = null)
    {
        await using var db = Fx.NewDb();
        var d = await BranchStockService.GetBranchQtyAsync(db, s.Store, branch, s.Hq, [productId]);
        return d.GetValueOrDefault((productId, variantId));
    }

    /// <summary>Tạo hàng qua form (CreateProduct) — DTO dựng từ một hàng mẫu tồn 0 của cùng cửa hàng.</summary>
    async Task<Guid> CreateProductAsync(ZKTecoDbContext db, Guid store, string name, decimal onHand, decimal cost)
    {
        var template = await Fx.AddProductAsync(store, "Mẫu " + name, PosProductType.Goods, 0, 0, 0);
        var dto = await PosProductUpsertMerge.FromEntityAsync(db, await db.PosProducts.SingleAsync(p => p.Id == template.Id));
        dto = dto with { ProductCode = null, Name = name, OnHandQty = onHand, CostPrice = cost, BasePrice = cost * 2, OriginalOnHandQty = null };
        return Data(await Products(db, store).CreateProduct(dto)).Id;
    }

    async Task UpdateTypeAsync(ZKTecoDbContext db, Guid store, Guid productId, PosProductType type)
    {
        var cur = await PosProductUpsertMerge.FromEntityAsync(db, await db.PosProducts.SingleAsync(p => p.Id == productId));
        Data(await Products(db, store).UpdateProduct(productId, cur with { ProductType = type }));
    }

    static FormFile ToForm(XLWorkbook wb)
    {
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        return new FormFile(ms, 0, ms.Length, "file", "hang.xlsx");
    }

    static XLWorkbook GoodsSheet(params (string Code, string Name, decimal Cost, decimal Stock, string? Type)[] rows)
    {
        var wb = new XLWorkbook();
        var ws = wb.AddWorksheet("HangHoa");
        string[] header = ["Mã hàng", "Tên hàng", "Giá vốn", "Giá bán", "Tồn kho", "Loại hàng"];
        for (var c = 0; c < header.Length; c++) ws.Cell(1, c + 1).Value = header[c];
        var r = 2;
        foreach (var x in rows)
        {
            ws.Cell(r, 1).Value = x.Code;
            ws.Cell(r, 2).Value = x.Name;
            ws.Cell(r, 3).Value = x.Cost;
            ws.Cell(r, 4).Value = x.Cost * 2;
            ws.Cell(r, 5).Value = x.Stock;
            ws.Cell(r, 6).Value = x.Type ?? "Hàng hóa";
            r++;
        }
        return wb;
    }

    static void VariantSheet(XLWorkbook wb, params (string Code, string Name, string Sku, decimal Stock, string Active)[] rows)
    {
        var ws = wb.AddWorksheet("BienThe");
        string[] header = ["Mã hàng", "Tên biến thể", "SKU", "Giá vốn", "Giá bán", "Tồn kho", "Đang KD"];
        for (var c = 0; c < header.Length; c++) ws.Cell(1, c + 1).Value = header[c];
        var r = 2;
        foreach (var x in rows)
        {
            ws.Cell(r, 1).Value = x.Code;
            ws.Cell(r, 2).Value = x.Name;
            ws.Cell(r, 3).Value = x.Sku;
            ws.Cell(r, 4).Value = 20000;
            ws.Cell(r, 5).Value = 50000;
            ws.Cell(r, 6).Value = x.Stock;
            ws.Cell(r, 7).Value = x.Active;
            r++;
        }
    }

    async Task<Guid> ProductIdAsync(Guid store, string code)
    {
        await using var db = Fx.NewDb();
        return await db.PosProducts.Where(p => p.StoreId == store && p.ProductCode == code).Select(p => p.Id).SingleAsync();
    }

    // ───────────────────────── 1. Nhập Excel ─────────────────────────

    [Fact]
    public async Task Nhap_excel_hang_moi_co_ton_ghi_ton_dau_ky_va_cong_ton_chi_nhanh_mot_lan()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        _ctx.CurrentBranchId = s.B; // đang thao tác ở chi nhánh B → tồn đầu vào B

        await using (var db = Db())
        {
            using var wb = GoodsSheet(("NX1", "Nước suối", 5000, 12, null), ("NX2", "Khăn giấy", 3000, 0, null));
            Data(await Products(db, s.Store).ImportExcelFile(ToForm(wb), null));
        }

        var x1 = await ProductIdAsync(s.Store, "NX1");
        var x2 = await ProductIdAsync(s.Store, "NX2");
        await AssertLedgerExplainsStockAsync(x1);
        await AssertLedgerExplainsStockAsync(x2);
        await using (var db = Fx.NewDb())
        {
            var tx = await db.PosStockTransactions.SingleAsync(t => t.ProductId == x1);
            Assert.Equal(12m, tx.QtyChange);
            Assert.Equal(5000m, tx.UnitCost);
            Assert.Equal(60000m, tx.LineAmount);
            Assert.StartsWith("TDK", tx.ReferenceNo);
            Assert.Equal(s.B, tx.BranchId);
            Assert.False(await db.PosStockTransactions.AnyAsync(t => t.ProductId == x2));
        }
        Assert.Equal(12m, await BranchQtyAsync(s, s.B, x1));   // cộng đúng một lần
        Assert.Equal(0m, await BranchQtyAsync(s, s.Hq, x1));
    }

    [Fact]
    public async Task Nhap_excel_bien_the_co_ton_va_ngung_bat_lai_bien_the_khop_the_kho()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await using (var db = Fx.NewDb())
        {
            // Hàng mới tồn 5 + 2 biến thể màu giữ tồn riêng → tồn hàng = 3 + 4 (tồn 5 cũ được thay bằng tổng biến thể).
            using var wb = GoodsSheet(("AO1", "Áo thun", 20000, 5, null));
            VariantSheet(wb, ("AO1", "Đỏ", "AO1-DO", 3, "Có"), ("AO1", "Xanh", "AO1-XA", 4, "Có"));
            Data(await Products(db, store).ImportExcelFile(ToForm(wb), null));
        }
        var ao = await ProductIdAsync(store, "AO1");
        Assert.Equal(7m, (await StockAsync(ao)).Product);
        await AssertLedgerExplainsStockAsync(ao);

        // Ngừng «Xanh» bằng cột Đang KD → tồn hàng còn 3, thẻ kho có dòng «Ngừng biến thể».
        await using (var db = Fx.NewDb())
        {
            using var wb = new XLWorkbook();
            VariantSheet(wb, ("AO1", "Xanh", "AO1-XA", 4, "Không"));
            Data(await Products(db, store).ImportExcelFile(ToForm(wb), null));
        }
        Assert.Equal(3m, (await StockAsync(ao)).Product);
        await AssertLedgerExplainsStockAsync(ao);
        await using (var db = Fx.NewDb())
            Assert.True(await db.PosStockTransactions.AnyAsync(t => t.ProductId == ao && t.Note!.Contains("Ngừng biến thể")));

        // Bật lại → tồn hàng 7 như cũ.
        await using (var db = Fx.NewDb())
        {
            using var wb = new XLWorkbook();
            VariantSheet(wb, ("AO1", "Xanh", "AO1-XA", 4, "Có"));
            Data(await Products(db, store).ImportExcelFile(ToForm(wb), null));
        }
        Assert.Equal(7m, (await StockAsync(ao)).Product);
        await AssertLedgerExplainsStockAsync(ao);
    }

    [Fact]
    public async Task Nhap_excel_doi_loai_sang_dich_vu_xuat_het_ton_co_the_kho()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await using (var db = Fx.NewDb())
        {
            using var wb = GoodsSheet(("DV1", "Gội đầu", 10000, 4, null));
            Data(await Products(db, store).ImportExcelFile(ToForm(wb), null));
        }
        var id = await ProductIdAsync(store, "DV1");
        await AssertLedgerExplainsStockAsync(id);

        await using (var db = Fx.NewDb())
        {
            using var wb = GoodsSheet(("DV1", "Gội đầu", 10000, 4, "Dịch vụ"));
            Data(await Products(db, store).ImportExcelFile(ToForm(wb), null));
        }
        Assert.Equal(0m, (await StockAsync(id)).Product);
        await AssertLedgerExplainsStockAsync(id);
        await using (var db = Fx.NewDb())
            Assert.True(await db.PosStockTransactions.AnyAsync(t => t.ProductId == id && t.QtyChange == -4 &&
                                                                   t.Note!.Contains("Đổi loại hàng")));
    }

    // ───────────────────────── 2–3. Biến thể ─────────────────────────

    [Fact]
    public async Task Tao_sua_bien_the_co_ton_ghi_the_kho_va_chuyen_ton_hang_sang_bien_the()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid id;
        await using (var db = Fx.NewDb())
            id = await CreateProductAsync(db, store, "Quần jean", 5, 100000);
        await AssertLedgerExplainsStockAsync(id);

        Guid red;
        await using (var db = Fx.NewDb())
            red = Data(await Variants(db, store).Create(id, new PosProductVariantsController.VariantUpsertDto(
                null, null, "Size 30", "{\"Size\":\"30\"}", 100000, 250000, 3))).Id;
        Assert.Equal(3m, (await StockAsync(id)).Product);   // tồn hàng = tổng biến thể
        await AssertLedgerExplainsStockAsync(id);
        Assert.Equal(3m, await LedgerSumAsync(id, red, variantOnly: true));

        await using (var db = Fx.NewDb())
            Data(await Variants(db, store).Create(id, new PosProductVariantsController.VariantUpsertDto(
                null, null, "Size 31", "{\"Size\":\"31\"}", 100000, 250000, 2)));
        Assert.Equal(5m, (await StockAsync(id)).Product);
        await AssertLedgerExplainsStockAsync(id);

        // Sửa tồn biến thể trực tiếp 3 → 4.
        await using (var db = Fx.NewDb())
            Data(await Variants(db, store).Update(id, red, new PosProductVariantsController.VariantUpsertDto(
                null, null, "Size 30", "{\"Size\":\"30\"}", 100000, 250000, 4)));
        Assert.Equal(6m, (await StockAsync(id)).Product);
        await AssertLedgerExplainsStockAsync(id);
        Assert.Equal(4m, await LedgerSumAsync(id, red, variantOnly: true));
    }

    [Fact]
    public async Task Xoa_bien_the_ghi_the_kho_va_tru_ton_tung_chi_nhanh()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Áo khoác", PosProductType.Goods, 0, 80000, 200000);

        Guid sizeS, sizeM;
        _ctx.CurrentBranchId = s.B;
        await using (var db = Db())
            sizeS = Data(await Variants(db, s.Store).Create(p.Id, new PosProductVariantsController.VariantUpsertDto(
                null, null, "S", "{\"Size\":\"S\"}", 80000, 200000, 6))).Id;
        _ctx.CurrentBranchId = s.Hq;
        await using (var db = Db())
            sizeM = Data(await Variants(db, s.Store).Create(p.Id, new PosProductVariantsController.VariantUpsertDto(
                null, null, "M", "{\"Size\":\"M\"}", 80000, 200000, 4))).Id;
        await using (var db = Db())
            Data(await Variants(db, s.Store).QuickPatch(p.Id, sizeS,
                new PosProductVariantsController.VariantQuickPatchDto(null, 8, null)));   // +2 ở trụ sở

        Assert.Equal(12m, (await StockAsync(p.Id)).Product);
        Assert.Equal(6m, await BranchQtyAsync(s, s.B, p.Id));
        Assert.Equal(6m, await BranchQtyAsync(s, s.B, p.Id, sizeS));
        await AssertLedgerExplainsStockAsync(p.Id);

        // Xóa size S khi đang ở chi nhánh B: 6 ở B + 2 ở trụ sở rời kho — mỗi nơi trừ đúng phần của mình.
        _ctx.CurrentBranchId = s.B;
        await using (var db = Db())
            Data(await Variants(db, s.Store).Delete(p.Id, sizeS));

        var (onHand, vs) = await StockAsync(p.Id);
        Assert.Equal(4m, onHand);
        Assert.Equal(0m, vs[sizeS]);
        Assert.Equal(4m, vs[sizeM]);
        await AssertLedgerExplainsStockAsync(p.Id);
        Assert.Equal(0m, await LedgerSumAsync(p.Id, sizeS, variantOnly: true));
        Assert.Equal(0m, await BranchQtyAsync(s, s.B, p.Id));
        Assert.Equal(0m, await BranchQtyAsync(s, s.B, p.Id, sizeS));
        Assert.Equal(4m, await BranchQtyAsync(s, s.Hq, p.Id));
        await using (var db = Fx.NewDb())
        {
            var rows = await db.PosStockTransactions
                .Where(t => t.ProductId == p.Id && t.VariantId == sizeS && t.Note!.Contains("Xóa biến thể"))
                .ToListAsync();
            Assert.Equal(-6m, rows.Single(r => r.BranchId == s.B).QtyChange);
            Assert.Equal(-2m, rows.Single(r => r.BranchId == s.Hq).QtyChange);
            Assert.All(rows, r => Assert.Equal(80000m, r.UnitCost));
        }
    }

    [Fact]
    public async Task Dong_bo_bien_the_bo_roi_bat_lai_the_kho_khop_ton()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Giày", PosProductType.Goods, 0, 300000, 600000);

        static PosProductVariantsController.SyncVariantInput V(Guid? id, string size, decimal qty) =>
            new(id, null, null, size, $"{{\"Size\":\"{size}\"}}", 300000, 600000, qty);

        List<PosProductVariantsController.VariantDto> list;
        await using (var db = Fx.NewDb())
            list = Data(await Variants(db, store).Sync(p.Id, new([V(null, "39", 6), V(null, "40", 4)])));
        Assert.Equal(10m, (await StockAsync(p.Id)).Product);
        await AssertLedgerExplainsStockAsync(p.Id);
        await using (var db = Fx.NewDb())   // biến thể mới: tồn đầu kỳ (TDK), không phải điều chỉnh tay
            Assert.All(await db.PosStockTransactions.Where(t => t.ProductId == p.Id).ToListAsync(),
                t => Assert.StartsWith("TDK", t.ReferenceNo));

        var s39 = list.Single(v => v.Name == "39").Id;
        var s40 = list.Single(v => v.Name == "40").Id;
        await using (var db = Fx.NewDb())   // bỏ size 39
            Data(await Variants(db, store).Sync(p.Id, new([V(s40, "40", 4)])));
        Assert.Equal(4m, (await StockAsync(p.Id)).Product);
        await AssertLedgerExplainsStockAsync(p.Id);

        await using (var db = Fx.NewDb())   // thêm lại size 39 (cùng id) với tồn 5
            Data(await Variants(db, store).Sync(p.Id, new([V(s39, "39", 5), V(s40, "40", 4)])));
        Assert.Equal(9m, (await StockAsync(p.Id)).Product);
        await AssertLedgerExplainsStockAsync(p.Id);
        Assert.Equal(5m, await LedgerSumAsync(p.Id, s39, variantOnly: true));
    }

    // ───────────────────────── 4. Đổi loại hàng ─────────────────────────

    [Fact]
    public async Task Doi_loai_sang_dich_vu_xuat_het_ton_tach_theo_chi_nhanh()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        Guid id;
        _ctx.CurrentBranchId = s.B;
        await using (var db = Db())
            id = await CreateProductAsync(db, s.Store, "Dầu gội", 10, 40000);   // 10 ở B
        _ctx.CurrentBranchId = s.Hq;
        await using (var db = Db())
            Data(await Products(db, s.Store).QuickPatch(id, new PosProductsController.QuickPatchDto(null, 15, null))); // +5 trụ sở
        Assert.Equal(10m, await BranchQtyAsync(s, s.B, id));
        Assert.Equal(5m, await BranchQtyAsync(s, s.Hq, id));
        await AssertLedgerExplainsStockAsync(id);

        await using (var db = Db())
            await UpdateTypeAsync(db, s.Store, id, PosProductType.Service);

        Assert.Equal(0m, (await StockAsync(id)).Product);
        await AssertLedgerExplainsStockAsync(id);
        Assert.Equal(0m, await BranchQtyAsync(s, s.B, id));
        Assert.Equal(0m, await BranchQtyAsync(s, s.Hq, id));
        await using (var db = Fx.NewDb())
        {
            var rows = await db.PosStockTransactions
                .Where(t => t.ProductId == id && t.Note == "Đổi loại hàng — không quản lý tồn").ToListAsync();
            Assert.Equal(-10m, rows.Single(r => r.BranchId == s.B).QtyChange);
            Assert.Equal(-5m, rows.Single(r => r.BranchId == s.Hq).QtyChange);
        }
    }

    [Fact]
    public async Task Doi_loai_hang_co_bien_the_sang_dich_vu_bien_the_cung_ve_0()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Nail", PosProductType.Goods, 0, 10000, 50000);
        Guid v1;
        await using (var db = Fx.NewDb())
            v1 = Data(await Variants(db, store).Create(p.Id, new PosProductVariantsController.VariantUpsertDto(
                null, null, "Đỏ", "{\"Màu\":\"Đỏ\"}", 10000, 50000, 3))).Id;
        await using (var db = Fx.NewDb())
            Data(await Variants(db, store).Create(p.Id, new PosProductVariantsController.VariantUpsertDto(
                null, null, "Hồng", "{\"Màu\":\"Hồng\"}", 10000, 50000, 2)));
        Assert.Equal(5m, (await StockAsync(p.Id)).Product);

        await using (var db = Fx.NewDb())
            await UpdateTypeAsync(db, store, p.Id, PosProductType.Service);

        var (onHand, vs) = await StockAsync(p.Id);
        Assert.Equal(0m, onHand);
        Assert.All(vs.Values, q => Assert.Equal(0m, q));
        await AssertLedgerExplainsStockAsync(p.Id);
        Assert.Equal(0m, await LedgerSumAsync(p.Id, v1, variantOnly: true));
    }

    // ───────────────────────── 5. Sửa tồn tay có giá vốn ─────────────────────────

    [Fact]
    public async Task Sua_ton_tay_co_gia_von_va_vao_ket_qua_kinh_doanh_ton_dau_ky_thi_khong()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid id;
        await using (var db = Fx.NewDb())
            id = await CreateProductAsync(db, store, "Sữa hộp", 10, 3000);
        await using (var db = Fx.NewDb())
            Data(await Products(db, store).QuickPatch(id, new PosProductsController.QuickPatchDto(null, 7, null)));
        await AssertLedgerExplainsStockAsync(id);

        await using (var db = Fx.NewDb())
        {
            var adj = await db.PosStockTransactions.SingleAsync(t => t.ProductId == id && t.QtyChange == -3);
            Assert.StartsWith("DC", adj.ReferenceNo);
            Assert.Equal(3000m, adj.UnitCost);
            Assert.Equal(9000m, adj.LineAmount);   // |SL| × giá vốn như dòng kiểm kê
        }

        var (from, to) = (DateTime.UtcNow.AddHours(7).Date.AddDays(-1), DateTime.UtcNow.AddHours(7).Date.AddDays(1));
        await using (var db = Fx.NewDb())
        {
            var pnl = Data(await Reports(db, store).GetPnlSummary(from, to));
            decimal N(string name) => Convert.ToDecimal(pnl.GetType().GetProperty(name)!.GetValue(pnl));
            Assert.Equal(9000m, N("manualAdjustCost"));   // giảm 3 × 3.000 = chi phí; tồn đầu kỳ 10 không tính thừa
            Assert.Equal(0m, N("countLossCost"));
            Assert.Equal(-9000m, N("netProfit"));
        }
    }
}
