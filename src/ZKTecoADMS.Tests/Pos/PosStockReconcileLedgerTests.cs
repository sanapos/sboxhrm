using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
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
/// Thẻ kho theo chi nhánh (lọc, phạm vi người dùng, tồn chạy chi nhánh) và đối soát kho mở rộng:
/// thẻ kho ↔ tồn, hàng cha ↔ biến thể, tồn chi nhánh (trùng / âm / hàng cha ≠ biến thể), lô theo biến thể;
/// «Chốt chênh lệch thẻ kho» không đổi tồn, «Tính lại tồn hàng cha».
/// </summary>
[Collection("pos-pg")]
public class PosStockReconcileLedgerTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed record Shop(Guid Store, Guid Hq, Guid B);

    static readonly JsonSerializerOptions Web = new(JsonSerializerDefaults.Web);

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

    static BranchContext Admin(Shop s, Guid? current = null) => new()
    {
        StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = current ?? s.Hq,
    };

    /// <summary>DbContext có BranchStockInterceptor như production (Fx.NewDb không có).</summary>
    ZKTecoDbContext DbWithInterceptor(IBranchContext ctx) => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseNpgsql(Fx.ConnectionString!)
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .AddInterceptors(new BranchStockInterceptor(ctx))
        .Options);

    static T WithBranch<T>(T controller, Guid store, IBranchContext ctx) where T : ControllerBase
    {
        PosPgFixture.As(controller, store);
        var services = new ServiceCollection();
        services.AddSingleton(ctx);
        controller.ControllerContext.HttpContext.RequestServices = services.BuildServiceProvider();
        return controller;
    }

    async Task TxAsync(Guid store, Guid productId, Guid? variantId, Guid? branchId, decimal qty, decimal after, int minutesAgo,
        PosStockTransactionType? type = null)
    {
        await using var db = Fx.NewDb();
        db.PosStockTransactions.Add(new PosStockTransaction
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = productId, VariantId = variantId, BranchId = branchId,
            TransactionType = type ?? (qty >= 0 ? PosStockTransactionType.StockIn : PosStockTransactionType.StockOut),
            QtyChange = qty, QtyAfter = after, ReferenceNo = "T" + minutesAgo, IsActive = true,
            CreatedAt = DateTime.UtcNow.AddMinutes(-minutesAgo),
        });
        await db.SaveChangesAsync();
    }

    async Task BranchRowAsync(Guid store, Guid branch, Guid productId, Guid? variantId, decimal qty)
    {
        await using var db = Fx.NewDb();
        db.PosBranchStocks.Add(new PosBranchStock
        {
            Id = Guid.NewGuid(), StoreId = store, BranchId = branch, ProductId = productId, VariantId = variantId, Qty = qty,
        });
        await db.SaveChangesAsync();
    }

    async Task<Guid> VariantAsync(Guid store, Guid productId, string name, decimal onHand)
    {
        var v = new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = productId, SkuCode = "V" + Guid.NewGuid().ToString("N")[..7],
            Name = name, AttributeJson = $"{{\"Size\":\"{name}\"}}", OnHandQty = onHand, IsActive = true,
        };
        await using var db = Fx.NewDb();
        db.PosProductVariants.Add(v);
        await db.SaveChangesAsync();
        return v.Id;
    }

    async Task<JsonElement?> LedgerAsync(Shop s, IBranchContext ctx, Guid productId, string? branchId)
    {
        await using var db = Fx.NewDb();
        var c = WithBranch(new PosStockController(db), s.Store, ctx);
        var r = await c.GetTransactions(productId, null, null, null, 1, 50, branchId);
        if (r.Result is ObjectResult { StatusCode: 403 }) return null;
        return JsonSerializer.SerializeToElement(Data(r), Web);
    }

    async Task<JsonElement> ReportAsync(ZKTecoDbContext db, Shop s)
    {
        var c = WithBranch(new PosStockReconcileController(db), s.Store, Admin(s));
        return JsonSerializer.SerializeToElement(Data(await c.Report()), Web);
    }

    async Task<JsonElement> ReportAsync(Shop s)
    {
        await using var db = Fx.NewDb();
        return await ReportAsync(db, s);
    }

    static List<JsonElement> ItemsOf(JsonElement report, string kind, Guid productId) =>
        report.GetProperty("items").EnumerateArray()
            .Where(i => i.GetProperty("kind").GetString() == kind && i.GetProperty("productId").GetGuid() == productId)
            .ToList();

    async Task<decimal> LedgerSumAsync(Guid store, Guid productId, Guid? variantId = null, bool byVariant = false)
    {
        await using var db = Fx.NewDb();
        var q = db.PosStockTransactions.Where(t => t.StoreId == store && t.ProductId == productId && t.Deleted == null && t.IsActive);
        if (byVariant) q = q.Where(t => t.VariantId == variantId);
        return await q.SumAsync(t => t.QtyChange);
    }

    async Task<decimal> BranchQtyAsync(Shop s, Guid branch, Guid productId, Guid? variantId = null)
    {
        await using var db = Fx.NewDb();
        var d = await BranchStockService.GetBranchQtyAsync(db, s.Store, branch, s.Hq, [productId]);
        return d.GetValueOrDefault((productId, variantId));
    }

    [Fact]
    public async Task The_kho_loc_chi_nhanh_theo_pham_vi_va_ton_chay_chi_nhanh()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Nước suối", PosProductType.Goods, 10, 3000, 5000);
        await TxAsync(s.Store, p.Id, null, null, 6, 6, 30);   // dữ liệu trước khi có chi nhánh = trụ sở
        await TxAsync(s.Store, p.Id, null, s.B, 4, 10, 10);
        await BranchRowAsync(s.Store, s.B, p.Id, null, 4);

        // Chi nhánh B: chỉ dòng của B, cột tồn là tồn chi nhánh (4), không phải tồn toàn cửa hàng (10).
        var b = (await LedgerAsync(s, Admin(s), p.Id, s.B.ToString()))!.Value;
        var bItem = Assert.Single(b.GetProperty("items").EnumerateArray());
        Assert.Equal("branch", b.GetProperty("qtyAfterScope").GetString());
        Assert.Equal(4m, bItem.GetProperty("branchQtyAfter").GetDecimal());
        Assert.Equal(10m, bItem.GetProperty("qtyAfter").GetDecimal());
        Assert.Equal("Chi nhánh B", bItem.GetProperty("branchName").GetString());

        // Trụ sở: dòng chưa gắn chi nhánh tính là trụ sở; tồn trụ sở = 10 − 4.
        var hq = (await LedgerAsync(s, Admin(s), p.Id, s.Hq.ToString()))!.Value;
        var hqItem = Assert.Single(hq.GetProperty("items").EnumerateArray());
        Assert.Equal(6m, hqItem.GetProperty("branchQtyAfter").GetDecimal());
        Assert.Equal(s.Hq, hqItem.GetProperty("branchId").GetGuid());

        // Tất cả chi nhánh: đủ 2 dòng, tồn là tồn toàn cửa hàng.
        var all = (await LedgerAsync(s, Admin(s), p.Id, "all"))!.Value;
        Assert.Equal(2, all.GetProperty("items").GetArrayLength());
        Assert.Equal("store", all.GetProperty("qtyAfterScope").GetString());

        // Người chỉ được xem chi nhánh B: mặc định chỉ thấy B, xin trụ sở bị chặn, "all" vẫn chỉ B.
        var restricted = new BranchContext
        {
            StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = s.B, AllowedBranchIds = [s.B],
        };
        var mine = (await LedgerAsync(s, restricted, p.Id, null))!.Value;
        Assert.Equal(s.B, Assert.Single(mine.GetProperty("items").EnumerateArray()).GetProperty("branchId").GetGuid());
        Assert.Null(await LedgerAsync(s, restricted, p.Id, s.Hq.ToString()));
        var mineAll = (await LedgerAsync(s, restricted, p.Id, "all"))!.Value;
        Assert.Equal(1, mineAll.GetProperty("items").GetArrayLength());

        // Thẻ kho chi nhánh không khớp tồn chi nhánh (dữ liệu cũ) → không đoán tồn chạy, ghi rõ là tồn toàn cửa hàng.
        await using (var db = Fx.NewDb())
            await db.PosBranchStocks.Where(x => x.StoreId == s.Store && x.BranchId == s.B)
                .ExecuteUpdateAsync(x => x.SetProperty(r => r.Qty, 5m));
        var off = (await LedgerAsync(s, Admin(s), p.Id, s.B.ToString()))!.Value;
        Assert.Equal("store", off.GetProperty("qtyAfterScope").GetString());
        Assert.True(off.GetProperty("branchBalanceUnavailable").GetBoolean());
        Assert.Equal(JsonValueKind.Null, off.GetProperty("items")[0].GetProperty("branchQtyAfter").ValueKind);
    }

    [Fact]
    public async Task Doi_soat_phat_hien_the_kho_hang_cha_chi_nhanh_va_lo_bien_the()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        // Thẻ kho cộng dồn 7 nhưng tồn 10.
        var a = await Fx.AddProductAsync(s.Store, "Bánh", PosProductType.Goods, 10, 1000, 2000);
        await TxAsync(s.Store, a.Id, null, null, 7, 7, 20);

        // Hàng cha 9 nhưng biến thể 4 + 3 = 7; biến thể M không có dòng thẻ kho nào.
        var v = await Fx.AddProductAsync(s.Store, "Áo", PosProductType.Goods, 9, 50000, 90000);
        var size = await VariantAsync(s.Store, v.Id, "S", 4);
        var sizeM = await VariantAsync(s.Store, v.Id, "M", 3);
        await TxAsync(s.Store, v.Id, size, null, 4, 4, 20);
        // Chi nhánh B: dòng cấp hàng 5 ≠ S 2 + M 5; M ở B (5) vượt tồn biến thể (3) → trụ sở M âm.
        await BranchRowAsync(s.Store, s.B, v.Id, null, 5);
        await BranchRowAsync(s.Store, s.B, v.Id, size, 2);
        await BranchRowAsync(s.Store, s.B, v.Id, sizeM, 5);

        // Tồn âm ở chi nhánh B.
        var c = await Fx.AddProductAsync(s.Store, "Kẹo", PosProductType.Goods, 0, 1000, 2000);
        await BranchRowAsync(s.Store, s.B, c.Id, null, -2);

        // Hàng theo dõi HSD có biến thể: biến thể X tồn 5, lô chỉ 3.
        var l = await Fx.AddProductAsync(s.Store, "Sữa", PosProductType.Goods, 5, 1000, 2000, p => p.TrackExpiry = true);
        var x = await VariantAsync(s.Store, l.Id, "Hộp", 5);
        await using (var db = Fx.NewDb())
        {
            db.PosStockLots.Add(new PosStockLot
            {
                Id = Guid.NewGuid(), StoreId = s.Store, ProductId = l.Id, VariantId = x, QtyOnHand = 3,
                Status = PosStockLotStatus.Active, IsActive = true, ExpiryDate = DateTime.UtcNow.AddDays(30),
            });
            await db.SaveChangesAsync();
        }

        // Hàng đang chuyển: thẻ kho có dòng «Chuyển kho đi» (−2) nhưng tồn tổng không đổi → không phải chênh lệch.
        var moving = await Fx.AddProductAsync(s.Store, "Nước ngọt", PosProductType.Goods, 5, 1000, 2000);
        await TxAsync(s.Store, moving.Id, null, null, 5, 5, 30);
        await TxAsync(s.Store, moving.Id, null, s.Hq, -2, 5, 5, PosStockTransactionType.TransferOut);

        var r = await ReportAsync(s);
        Assert.Empty(ItemsOf(r, "ledger", moving.Id));
        var ledgerA = Assert.Single(ItemsOf(r, "ledger", a.Id));
        Assert.Equal(3m, ledgerA.GetProperty("diff").GetDecimal());
        var lv = Assert.Single(ItemsOf(r, "ledgervariant", v.Id));
        Assert.Equal(sizeM, lv.GetProperty("variantId").GetGuid());
        Assert.Equal(3m, lv.GetProperty("diff").GetDecimal());
        var vs = Assert.Single(ItemsOf(r, "variantsum", v.Id));
        Assert.Equal(2m, vs.GetProperty("diff").GetDecimal());
        var bv = Assert.Single(ItemsOf(r, "branchvariant", v.Id));
        Assert.Equal(s.B, bv.GetProperty("branchId").GetGuid());
        Assert.Equal(-2m, bv.GetProperty("diff").GetDecimal());
        var negHq = Assert.Single(ItemsOf(r, "branchneg", v.Id));
        Assert.Equal(s.Hq, negHq.GetProperty("branchId").GetGuid());
        Assert.Equal(sizeM, negHq.GetProperty("variantId").GetGuid());
        var negB = Assert.Single(ItemsOf(r, "branchneg", c.Id));
        Assert.Equal(-2m, negB.GetProperty("onHand").GetDecimal());
        var lots = ItemsOf(r, "lotvariant", l.Id);
        Assert.Contains(lots, i => i.GetProperty("branchId").ValueKind == JsonValueKind.Null && i.GetProperty("diff").GetDecimal() == 2m);
        Assert.Contains(lots, i => i.GetProperty("branchId").ValueKind != JsonValueKind.Null
                                   && i.GetProperty("branchId").GetGuid() == s.Hq && i.GetProperty("diff").GetDecimal() == 2m);
        Assert.True(r.GetProperty("counts").GetProperty("ledger").GetInt32() >= 1);

        // Xem từng trang một nhóm.
        await using (var db = Fx.NewDb())
        {
            var ctl = WithBranch(new PosStockReconcileController(db), s.Store, Admin(s));
            var page = JsonSerializer.SerializeToElement(Data(await ctl.Items("variantsum", 1, 10)), Web);
            Assert.Equal(1, page.GetProperty("total").GetInt32());
        }
    }

    [Fact]
    public async Task Doi_soat_bao_dong_ton_trung_o_chi_nhanh()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Nước", PosProductType.Goods, 10, 1000, 2000);
        // Chỉ mục duy nhất chặn dòng trùng — bỏ tạm trong transaction (DDL PostgreSQL rollback được) để dựng dữ liệu cũ.
        await using var db = Fx.NewDb();
        await using var tx = await db.Database.BeginTransactionAsync();
        await db.Database.ExecuteSqlRawAsync("DROP INDEX IF EXISTS \"UX_PosBranchStocks_Product\"");
        db.PosBranchStocks.AddRange(
            new PosBranchStock { Id = Guid.NewGuid(), StoreId = s.Store, BranchId = s.B, ProductId = p.Id, Qty = 1 },
            new PosBranchStock { Id = Guid.NewGuid(), StoreId = s.Store, BranchId = s.B, ProductId = p.Id, Qty = 2 });
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();
        var r = await ReportAsync(db, s);
        var dup = Assert.Single(ItemsOf(r, "branchdup", p.Id));
        Assert.Equal(3m, dup.GetProperty("onHand").GetDecimal());
        Assert.Equal(2m, dup.GetProperty("compared").GetDecimal());
        await tx.RollbackAsync();
    }

    [Fact]
    public async Task Chot_chenh_lech_the_kho_khop_ton_ma_khong_doi_ton_va_ton_chi_nhanh()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var a = await Fx.AddProductAsync(s.Store, "Bánh", PosProductType.Goods, 10, 1000, 2000);
        await TxAsync(s.Store, a.Id, null, null, 5, 5, 30);
        await TxAsync(s.Store, a.Id, null, s.B, 2, 7, 20);
        await BranchRowAsync(s.Store, s.B, a.Id, null, 2);

        var v = await Fx.AddProductAsync(s.Store, "Áo", PosProductType.Goods, 4, 50000, 90000);
        var size = await VariantAsync(s.Store, v.Id, "S", 4);
        await TxAsync(s.Store, v.Id, size, null, 1, 1, 20);

        // Người bấm đang thao tác ở chi nhánh B — dòng chốt vẫn không được cộng vào tồn B.
        var ctx = Admin(s, current: s.B);
        await using (var db = DbWithInterceptor(ctx))
        {
            var c = WithBranch(new PosStockReconcileController(db), s.Store, ctx);
            var res = JsonSerializer.SerializeToElement(
                Data(await c.FixLedger(new PosStockReconcileController.FixRequest([a.Id, v.Id]))), Web);
            Assert.Equal(2, res.GetProperty("fixedProducts").GetInt32());
            Assert.Equal(2, res.GetProperty("insertedRows").GetInt32());
        }

        Assert.Equal(10m, await OnHandAsync(a.Id));
        Assert.Equal(4m, await OnHandAsync(v.Id));
        Assert.Equal(10m, await LedgerSumAsync(s.Store, a.Id));
        Assert.Equal(4m, await LedgerSumAsync(s.Store, v.Id));
        Assert.Equal(4m, await LedgerSumAsync(s.Store, v.Id, size, byVariant: true));
        Assert.Equal(2m, await BranchQtyAsync(s, s.B, a.Id));
        Assert.Equal(8m, await BranchQtyAsync(s, s.Hq, a.Id));
        Assert.Equal(0m, await BranchQtyAsync(s, s.B, v.Id, size));
        await using (var db = Fx.NewDb())
        {
            Assert.Equal(4m, (await db.PosProductVariants.FirstAsync(x => x.Id == size)).OnHandQty);
            var fixes = await db.PosStockTransactions
                .Where(t => t.StoreId == s.Store && t.ReferenceNo!.StartsWith(PosStockReconcileController.LedgerFixPrefix))
                .ToListAsync();
            Assert.Equal(2, fixes.Count);
            Assert.All(fixes, f =>
            {
                Assert.Equal(s.Hq, f.BranchId);
                Assert.Equal(0m, f.UnitCost);
                Assert.Equal(0m, f.LineAmount);
                Assert.Equal(PosStockTransactionType.Adjust, f.TransactionType);
                Assert.Null(f.StockCountId);
            });
            Assert.Equal(3m, fixes.Single(f => f.ProductId == a.Id).QtyChange);
            Assert.Equal(3m, fixes.Single(f => f.VariantId == size).QtyChange);
        }

        var r = await ReportAsync(s);
        Assert.Empty(ItemsOf(r, "ledger", a.Id));
        Assert.Empty(ItemsOf(r, "ledger", v.Id));
        Assert.Empty(ItemsOf(r, "ledgervariant", v.Id));
        // Thẻ kho chi nhánh trụ sở giờ khớp → xem trụ sở có tồn chạy chi nhánh.
        var hq = (await LedgerAsync(s, Admin(s), a.Id, s.Hq.ToString()))!.Value;
        Assert.Equal("branch", hq.GetProperty("qtyAfterScope").GetString());
        Assert.Equal(8m, hq.GetProperty("items")[0].GetProperty("branchQtyAfter").GetDecimal());
    }

    [Fact]
    public async Task Tinh_lai_ton_hang_cha_theo_bien_the()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var v = await Fx.AddProductAsync(s.Store, "Áo", PosProductType.Goods, 9, 50000, 90000);
        var size = await VariantAsync(s.Store, v.Id, "S", 4);
        var sizeM = await VariantAsync(s.Store, v.Id, "M", 3);
        await TxAsync(s.Store, v.Id, size, null, 4, 4, 20);
        await TxAsync(s.Store, v.Id, sizeM, null, 3, 3, 10);
        await BranchRowAsync(s.Store, s.B, v.Id, null, 1);
        await BranchRowAsync(s.Store, s.B, v.Id, size, 1);

        var ctx = Admin(s, current: s.B);
        await using (var db = DbWithInterceptor(ctx))
        {
            var c = WithBranch(new PosStockReconcileController(db), s.Store, ctx);
            var res = JsonSerializer.SerializeToElement(
                Data(await c.FixVariantParent(new PosStockReconcileController.FixRequest([v.Id]))), Web);
            Assert.Equal(1, res.GetProperty("fixedCount").GetInt32());
        }

        Assert.Equal(7m, await OnHandAsync(v.Id));
        Assert.Equal(7m, await LedgerSumAsync(s.Store, v.Id));
        Assert.Equal(1m, await BranchQtyAsync(s, s.B, v.Id));
        Assert.Equal(1m, await BranchQtyAsync(s, s.B, v.Id, size));
        await using (var db = Fx.NewDb())
        {
            var note = await db.PosStockTransactions.SingleAsync(t =>
                t.StoreId == s.Store && t.ReferenceNo!.StartsWith(PosStockReconcileController.LedgerFixPrefix));
            Assert.Equal(0m, note.QtyChange);
            Assert.Equal(7m, note.QtyAfter);
            Assert.Contains("9 → 7", note.Note);
        }
        var r = await ReportAsync(s);
        Assert.Empty(ItemsOf(r, "variantsum", v.Id));
        Assert.Empty(ItemsOf(r, "ledger", v.Id));
    }
}
