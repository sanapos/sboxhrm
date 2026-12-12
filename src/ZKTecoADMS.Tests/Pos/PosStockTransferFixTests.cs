using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Chuyển kho (12/12/2026): chuyển theo biến thể, nhận / hủy cùng lúc chỉ một bên thắng, gửi đồng thời không vượt tồn,
/// nhận thiếu ghi hao hụt, tích seri khi nhận, cộng tồn chi nhánh song song không mất lượt.
/// </summary>
[Collection("pos-pg")]
public class PosStockTransferFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed record Shop(Guid Store, Guid Hq, Guid B);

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

    static BranchOperationsController Ops(ZKTecoDbContext db, Shop s) =>
        PosPgFixture.As(new BranchOperationsController(db, new BranchContext
        {
            StoreUsesBranches = true,
            HeadquarterBranchId = s.Hq,
            CurrentBranchId = s.Hq,
        }), s.Store);

    static BranchOperationsController.TransferLineInput L(Guid productId, Guid? variantId, decimal qty) =>
        new(productId, variantId, qty);

    static BranchOperationsController.ReceiveLineInput R(
        Guid lineId, decimal? qty, string? action = null, List<string>? serials = null) => new(lineId, qty, action, serials);

    static AppResponse<object> Resp(ActionResult<AppResponse<object>> r) =>
        (AppResponse<object>)((OkObjectResult)r.Result!).Value!;

    async Task<AppResponse<object>> CreateAsync(Shop s, Guid from, Guid to, bool sendNow,
        params BranchOperationsController.TransferLineInput[] lines)
    {
        await using var db = Fx.NewDb();
        return Resp(await Ops(db, s).CreateTransfer(new BranchOperationsController.CreateTransferRequest(
            from, to, null, [.. lines], sendNow)));
    }

    async Task<AppResponse<object>> ReceiveAsync(Shop s, Guid id, params BranchOperationsController.ReceiveLineInput[] lines)
    {
        await using var db = Fx.NewDb();
        return Resp(await Ops(db, s).ReceiveTransfer(id, new BranchOperationsController.ReceiveTransferRequest([.. lines])));
    }

    async Task<AppResponse<object>> CancelAsync(Shop s, Guid id)
    {
        await using var db = Fx.NewDb();
        return Resp(await Ops(db, s).CancelTransfer(id));
    }

    async Task<PosStockTransfer> LastTransferAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.PosStockTransfers.Include(t => t.Lines)
            .Where(t => t.StoreId == store).OrderByDescending(t => t.CreatedAt).ThenByDescending(t => t.TransferNo)
            .FirstAsync();
    }

    async Task<decimal> QtyAsync(Shop s, Guid branch, Guid productId, Guid? variantId = null)
    {
        await using var db = Fx.NewDb();
        var d = await BranchStockService.GetBranchQtyAsync(db, s.Store, branch, s.Hq, [productId]);
        return d.GetValueOrDefault((productId, variantId));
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

    [Fact]
    public async Task Chuyen_theo_bien_the_doi_ton_bien_the_va_ban_duoc_o_kho_den()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Áo thun", PosProductType.Goods, 10, 50000, 90000);
        var size = await VariantAsync(s.Store, p.Id, "S", 6);
        var sizeM = await VariantAsync(s.Store, p.Id, "M", 4);

        // Hàng nhiều biến thể mà không chọn biến thể → từ chối.
        var noVariant = await CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 2));
        Assert.False(noVariant.IsSuccess);
        Assert.Contains("biến thể", noVariant.Message);

        // Vượt tồn biến thể (S chỉ còn 6) dù tổng mặt hàng còn 10 → từ chối.
        var over = await CreateAsync(s, s.Hq, s.B, true, L(p.Id, size, 7));
        Assert.False(over.IsSuccess);

        var ok = await CreateAsync(s, s.Hq, s.B, true, L(p.Id, size, 3));
        Assert.True(ok.IsSuccess, ok.Message);
        var t = await LastTransferAsync(s.Store);
        Assert.Equal(size, Assert.Single(t.Lines).VariantId);

        // Đang chuyển: trụ sở đã trừ, chi nhánh đến chưa có.
        Assert.Equal(3m, await QtyAsync(s, s.Hq, p.Id, size));
        Assert.Equal(7m, await QtyAsync(s, s.Hq, p.Id));
        Assert.Equal(0m, await QtyAsync(s, s.B, p.Id, size));

        var recv = await ReceiveAsync(s, t.Id);
        Assert.True(recv.IsSuccess, recv.Message);

        Assert.Equal(3m, await QtyAsync(s, s.B, p.Id, size));
        Assert.Equal(3m, await QtyAsync(s, s.B, p.Id));
        Assert.Equal(0m, await QtyAsync(s, s.B, p.Id, sizeM));
        Assert.Equal(3m, await QtyAsync(s, s.Hq, p.Id, size));
        Assert.Equal(4m, await QtyAsync(s, s.Hq, p.Id, sizeM));
        Assert.Equal(7m, await QtyAsync(s, s.Hq, p.Id));
        // Chuyển kho không đổi tổng tồn cửa hàng.
        Assert.Equal(10m, await OnHandAsync(p.Id));
    }

    [Fact]
    public async Task Nhan_va_huy_cung_luc_chi_mot_ben_thanh_cong()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Nước suối", PosProductType.Goods, 20, 3000, 5000);
        for (var round = 0; round < 3; round++)
        {
            var c = await CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 4));
            Assert.True(c.IsSuccess, c.Message);
            var t = await LastTransferAsync(s.Store);

            var results = await Task.WhenAll(ReceiveAsync(s, t.Id), CancelAsync(s, t.Id));
            Assert.Single(results, r => r.IsSuccess);

            // Bên thua làm lại vẫn bị từ chối.
            Assert.False((await ReceiveAsync(s, t.Id)).IsSuccess);
            Assert.False((await CancelAsync(s, t.Id)).IsSuccess);
        }
        var final = await LastTransferAsync(s.Store);
        Assert.NotEqual(PosStockTransferStatus.Sent, final.Status);

        // Không phiếu nào vừa nhận vừa hoàn → tổng các kho = tồn cửa hàng.
        await using var db = Fx.NewDb();
        var received = await db.PosStockTransfers.Where(x => x.StoreId == s.Store && x.Status == PosStockTransferStatus.Received)
            .CountAsync();
        Assert.Equal(received * 4m, await QtyAsync(s, s.B, p.Id));
        Assert.Equal(20m - received * 4m, await QtyAsync(s, s.Hq, p.Id));
        Assert.Equal(20m, await OnHandAsync(p.Id));
    }

    [Fact]
    public async Task Nhan_sau_khi_huy_bi_tu_choi_va_nguoc_lai()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Bút bi", PosProductType.Goods, 10, 2000, 4000);

        Assert.True((await CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 5))).IsSuccess);
        var t1 = await LastTransferAsync(s.Store);
        Assert.True((await CancelAsync(s, t1.Id)).IsSuccess);
        Assert.False((await ReceiveAsync(s, t1.Id)).IsSuccess);
        Assert.Equal(0m, await QtyAsync(s, s.B, p.Id));
        Assert.Equal(10m, await QtyAsync(s, s.Hq, p.Id));

        Assert.True((await CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 5))).IsSuccess);
        var t2 = await LastTransferAsync(s.Store);
        Assert.True((await ReceiveAsync(s, t2.Id)).IsSuccess);
        Assert.False((await CancelAsync(s, t2.Id)).IsSuccess);
        Assert.Equal(5m, await QtyAsync(s, s.B, p.Id));
        Assert.Equal(5m, await QtyAsync(s, s.Hq, p.Id));
    }

    [Fact]
    public async Task Gui_dong_thoi_khong_vuot_ton_kho_di()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Sữa hộp", PosProductType.Goods, 10, 8000, 12000);

        // 5 máy cùng gửi 3 từ trụ sở (tồn 10) → chỉ 3 phiếu qua.
        var results = await Task.WhenAll(Enumerable.Range(0, 5)
            .Select(_ => Task.Run(() => CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 3)))));
        Assert.Equal(3, results.Count(r => r.IsSuccess));
        Assert.Equal(1m, await QtyAsync(s, s.Hq, p.Id));

        // Gửi phiếu nháp đồng thời từ chi nhánh B (sau khi nhận đủ).
        await using (var db = Fx.NewDb())
        {
            var ids = await db.PosStockTransfers.Where(t => t.StoreId == s.Store && t.Status == PosStockTransferStatus.Sent)
                .Select(t => t.Id).ToListAsync();
            foreach (var id in ids) Assert.True((await ReceiveAsync(s, id)).IsSuccess);
        }
        Assert.Equal(9m, await QtyAsync(s, s.B, p.Id));
        var drafts = new List<Guid>();
        for (var i = 0; i < 4; i++)
        {
            Assert.True((await CreateAsync(s, s.B, s.Hq, false, L(p.Id, null, 4))).IsSuccess);
            drafts.Add((await LastTransferAsync(s.Store)).Id);
        }
        var sends = await Task.WhenAll(drafts.Select(id => Task.Run(async () =>
        {
            await using var db = Fx.NewDb();
            return Resp(await Ops(db, s).SendTransfer(id));
        })));
        Assert.Equal(2, sends.Count(r => r.IsSuccess));
        Assert.Equal(1m, await QtyAsync(s, s.B, p.Id));

        // Cùng một phiếu gửi hai lần cùng lúc → chỉ trừ một lần.
        Assert.True((await CreateAsync(s, s.Hq, s.B, false, L(p.Id, null, 1))).IsSuccess);
        var one = (await LastTransferAsync(s.Store)).Id;
        var twice = await Task.WhenAll(Enumerable.Range(0, 2).Select(_ => Task.Run(async () =>
        {
            await using var db = Fx.NewDb();
            return Resp(await Ops(db, s).SendTransfer(one));
        })));
        Assert.Single(twice, r => r.IsSuccess);
        Assert.Equal(0m, await QtyAsync(s, s.Hq, p.Id));
        Assert.Equal(10m, await OnHandAsync(p.Id));
    }

    [Fact]
    public async Task Nhan_thieu_ghi_hao_hut_giam_ton_va_khop_cac_kho()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Ly thủy tinh", PosProductType.Goods, 10, 15000, 30000);

        Assert.True((await CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 5))).IsSuccess);
        var t = await LastTransferAsync(s.Store);
        var line = Assert.Single(t.Lines);

        // Nhận nhiều hơn số gửi → từ chối; dòng trùng → từ chối.
        Assert.False((await ReceiveAsync(s, t.Id, R(line.Id, 6m))).IsSuccess);
        Assert.False((await ReceiveAsync(s, t.Id, R(line.Id, 3m), R(line.Id, 3m))).IsSuccess);

        var r = await ReceiveAsync(s, t.Id, R(line.Id, 3m, "writeoff"));
        Assert.True(r.IsSuccess, r.Message);

        Assert.Equal(8m, await OnHandAsync(p.Id));
        Assert.Equal(3m, await QtyAsync(s, s.B, p.Id));
        Assert.Equal(5m, await QtyAsync(s, s.Hq, p.Id));
        Assert.Equal(await OnHandAsync(p.Id), await QtyAsync(s, s.B, p.Id) + await QtyAsync(s, s.Hq, p.Id));

        await using var db = Fx.NewDb();
        var saved = await db.PosStockTransferLines.FirstAsync(l => l.Id == line.Id);
        Assert.Equal(3m, saved.ReceivedQty);
        Assert.Equal(2m, saved.WrittenOffQty);
        // Thẻ kho của phiếu cộng lại đúng phần mất.
        var ledger = await db.PosStockTransactions
            .Where(x => x.StoreId == s.Store && x.ProductId == p.Id && x.ReferenceNo == t.TransferNo).ToListAsync();
        Assert.Equal(-2m, ledger.Sum(x => x.QtyChange));
        Assert.Contains(ledger, x => x.TransactionType == PosStockTransactionType.StockOut && x.QtyChange == -2m);
        Assert.Equal(3m, ledger.Where(x => x.BranchId == s.B).Sum(x => x.QtyChange));

        // Nhận thiếu chọn «trả về kho đi»: tổng không đổi.
        Assert.True((await CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 4))).IsSuccess);
        var t2 = await LastTransferAsync(s.Store);
        Assert.True((await ReceiveAsync(s, t2.Id, R(t2.Lines.Single().Id, 1m, "return"))).IsSuccess);
        Assert.Equal(8m, await OnHandAsync(p.Id));
        Assert.Equal(4m, await QtyAsync(s, s.B, p.Id));
        Assert.Equal(4m, await QtyAsync(s, s.Hq, p.Id));
    }

    [Fact]
    public async Task Nhan_hang_seri_theo_seri_da_tich()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Điện thoại", PosProductType.Goods, 3, 3_000_000, 4_000_000,
            x => x.RequiresSerial = true);
        await using (var db = Fx.NewDb())
        {
            var i = 0;
            foreach (var sn in new[] { "SN-A", "SN-B", "SN-C" })
                db.PosProductSerials.Add(new PosProductSerial
                {
                    Id = Guid.NewGuid(), StoreId = s.Store, ProductId = p.Id, SerialNumber = sn,
                    Status = PosSerialStatus.InStock, BranchId = s.Hq, ReceivedDate = DateTime.UtcNow.AddMinutes(i++),
                });
            await db.SaveChangesAsync();
        }

        Assert.True((await CreateAsync(s, s.Hq, s.B, true, L(p.Id, null, 3))).IsSuccess);
        var t = await LastTransferAsync(s.Store);
        var line = t.Lines.Single();

        // Nhận thiếu hàng có seri mà không tích seri → từ chối; seri lạ → từ chối.
        Assert.False((await ReceiveAsync(s, t.Id, R(line.Id, 2m))).IsSuccess);
        Assert.False((await ReceiveAsync(s, t.Id, R(line.Id, null, null, ["SN-A", "SN-X"]))).IsSuccess);

        var r = await ReceiveAsync(s, t.Id, R(line.Id, null, "return", ["SN-A", "SN-C"]));
        Assert.True(r.IsSuccess, r.Message);

        await using var check = Fx.NewDb();
        var rows = await check.PosProductSerials.Where(x => x.ProductId == p.Id).ToDictionaryAsync(x => x.SerialNumber);
        Assert.Equal(s.B, rows["SN-A"].BranchId);
        Assert.Equal(s.B, rows["SN-C"].BranchId);
        Assert.Equal(s.Hq, rows["SN-B"].BranchId);
        Assert.All(rows.Values, x => Assert.Null(x.TransferId));
        Assert.All(rows.Values, x => Assert.Equal(PosSerialStatus.InStock, x.Status));
        Assert.Equal(2m, await QtyAsync(s, s.B, p.Id));
        Assert.Equal(1m, await QtyAsync(s, s.Hq, p.Id));
    }

    [Fact]
    public async Task Cong_ton_chi_nhanh_song_song_khong_mat_luot()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Kẹo", PosProductType.Goods, 0, 1000, 2000);
        var v = await VariantAsync(s.Store, p.Id, "Dâu", 0);

        await Task.WhenAll(Enumerable.Range(0, 20).Select(i => Task.Run(async () =>
        {
            await using var db = Fx.NewDb();
            await using var tx = await db.Database.BeginTransactionAsync();
            await BranchStockService.AddAsync(db, s.Store, s.B, p.Id, null, 1);
            await BranchStockService.AddAsync(db, s.Store, s.B, p.Id, v, i % 2 == 0 ? 2 : -1);
            await tx.CommitAsync();
        })));

        await using var check = Fx.NewDb();
        var rows = await check.PosBranchStocks.Where(x => x.StoreId == s.Store && x.BranchId == s.B).ToListAsync();
        Assert.Equal(20m, Assert.Single(rows, x => x.VariantId == null).Qty);
        Assert.Equal(10m * 2 - 10m, Assert.Single(rows, x => x.VariantId == v).Qty);

        // Transaction rollback → không cộng.
        await using (var db = Fx.NewDb())
        {
            await using var tx = await db.Database.BeginTransactionAsync();
            await BranchStockService.AddAsync(db, s.Store, s.B, p.Id, null, 100);
            await tx.RollbackAsync();
        }
        Assert.Equal(20m, await QtyAsync(s, s.B, p.Id));
    }
}
