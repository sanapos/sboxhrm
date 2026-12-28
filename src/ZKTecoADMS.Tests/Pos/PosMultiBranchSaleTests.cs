using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Interceptors;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Bán nhiều chi nhánh: đơn bàn ghi về chi nhánh của bàn, nên ca thu ngân / tồn kho phải kiểm ở chi nhánh đó — trước đây
/// kiểm ở chi nhánh máy đang chọn (chủ xem «Tất cả chi nhánh» = trụ sở).
/// </summary>
[Collection("pos-pg")]
public class PosMultiBranchSaleTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    record Shop(Guid Store, Guid Hq, Guid B, Guid TableB, Guid Product);

    /// <summary>Trụ sở còn <paramref name="hqQty"/>, chi nhánh B còn <paramref name="bQty"/>; một bàn gắn chi nhánh B.</summary>
    async Task<Shop> ShopAsync(decimal hqQty, decimal bQty, bool shift = false)
    {
        var store = await Fx.NewStoreAsync();
        Guid hq = Guid.NewGuid(), b = Guid.NewGuid(), area = Guid.NewGuid(), table = Guid.NewGuid();
        var product = (await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, hqQty + bQty, 3000, 10000)).Id;
        await using var db = Fx.NewDb();
        db.Branches.AddRange(
            new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
            new Branch { Id = b, StoreId = store, Code = "B", Name = "Chi nhánh B", IsActive = true });
        db.PosBranchStocks.Add(new PosBranchStock { Id = Guid.NewGuid(), StoreId = store, BranchId = b, ProductId = product, Qty = bQty });
        db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1", IsActive = true });
        db.PosServiceResources.Add(new PosServiceResource
        {
            Id = table, StoreId = store, AreaId = area, Code = "B1", Name = "Bàn B1", BranchId = b, IsActive = true,
        });
        db.PosStoreSellSettings.Add(new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, EnableCashierShift = shift, IsActive = true });
        await db.SaveChangesAsync();
        return new Shop(store, hq, b, table, product);
    }

    async Task<T> WithSales<T>(Shop s, Guid branch, Func<PosSalesController, Task<T>> run)
    {
        IBranchContext ctx = new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = branch };
        await using var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseNpgsql(Fx.ConnectionString!).UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
            .AddInterceptors(new BranchStockInterceptor(ctx)).Options);
        var c = Sales(db, s.Store);
        c.HttpContext.RequestServices = new ServiceCollection().AddSingleton(ctx).BuildServiceProvider();
        return await run(c);
    }

    PosSalesController.CreateSaleDto Dto(Shop s, decimal qty, bool complete, Guid? table) => new(
        [new PosSalesController.SaleLineDto(s.Product, qty, null, 10000, null)], 0, complete ? qty * 10000 : 0, "Tiền mặt",
        null, null, null, Complete: complete, ServiceResourceId: table);

    async Task OpenShiftAsync(Shop s, Guid branch)
    {
        await using var db = Fx.NewDb();
        var user = await db.Users.Where(u => u.StoreId == s.Store).Select(u => u.Id).FirstAsync();
        db.PosCashierShifts.Add(new PosCashierShift
        {
            Id = Guid.NewGuid(), StoreId = s.Store, BranchId = branch, OpenedAt = DateTime.UtcNow, OpenedByUserId = user,
            Status = "Open", IsActive = true,
        });
        await db.SaveChangesAsync();
    }

    async Task<decimal> BranchQtyAsync(Shop s)
    {
        await using var db = Fx.NewDb();
        return (await db.PosBranchStocks.FirstAsync(x => x.BranchId == s.B && x.ProductId == s.Product)).Qty;
    }

    [Fact]
    public async Task Thu_ban_chi_nhanh_B_tu_may_dang_o_tru_so_thi_kiem_ton_o_B()
    {
        if (NoDb) return;
        // Trụ sở hết hàng, B còn 5: bán được, trừ kho B.
        var s = await ShopAsync(hqQty: 0, bQty: 5);
        var sale = Data(await WithSales(s, s.Hq, c => c.CreateSale(Dto(s, 2, true, s.TableB))));
        Assert.Equal(s.B, (await OrderAsync(sale.Id)).BranchId);
        Assert.Equal(3, await BranchQtyAsync(s));

        // Trụ sở còn nhiều, B hết: phải chặn, không làm âm kho B.
        var s2 = await ShopAsync(hqQty: 50, bQty: 0);
        Assert.NotNull(Error(await WithSales(s2, s2.Hq, c => c.CreateSale(Dto(s2, 2, true, s2.TableB)))));
        Assert.Equal(0, await BranchQtyAsync(s2));
    }

    [Fact]
    public async Task Hoan_tat_don_tam_cua_B_tu_tru_so_kiem_ton_o_B()
    {
        if (NoDb) return;
        var s = await ShopAsync(hqQty: 50, bQty: 0);
        var draft = Data(await WithSales(s, s.B, c => c.CreateSale(Dto(s, 2, false, null))));
        Assert.Equal(s.B, (await OrderAsync(draft.Id)).BranchId);
        Assert.NotNull(Error(await WithSales(s, s.Hq, c => c.CompleteSale(draft.Id))));
        Assert.Equal(0, await BranchQtyAsync(s));
    }

    [Fact]
    public async Task Ca_mo_o_tru_so_khong_thu_duoc_ban_cua_chi_nhanh_B()
    {
        if (NoDb) return;
        var s = await ShopAsync(hqQty: 5, bQty: 5, shift: true);
        await OpenShiftAsync(s, s.Hq);
        Assert.Contains("chi nhánh khác", Error(await WithSales(s, s.Hq, c => c.CreateSale(Dto(s, 1, true, s.TableB)))));
        // Đơn của chính trụ sở vẫn thu bình thường.
        Data(await WithSales(s, s.Hq, c => c.CreateSale(Dto(s, 1, true, null))));
    }

    [Fact]
    public async Task Ca_mo_o_B_thu_duoc_ban_cua_B_du_may_dang_chon_tru_so()
    {
        if (NoDb) return;
        var s = await ShopAsync(hqQty: 5, bQty: 5, shift: true);
        await OpenShiftAsync(s, s.B);
        var sale = Data(await WithSales(s, s.Hq, c => c.CreateSale(Dto(s, 1, true, s.TableB))));
        await using var db = Fx.NewDb();
        Assert.All(await db.CashTransactions.Where(c => c.StoreId == s.Store).ToListAsync(), c => Assert.Equal(s.B, c.BranchId));
        Assert.Equal(s.B, (await OrderAsync(sale.Id)).BranchId);
    }

    [Theory]
    [InlineData(50, 0, true)]
    [InlineData(0, 5, false)]
    public async Task Khach_quet_QR_o_ban_chi_nhanh_B_thay_het_hang_theo_kho_B(decimal hqQty, decimal bQty, bool soldOut)
    {
        if (NoDb) return;
        var s = await ShopAsync(hqQty, bQty);
        var token = Guid.NewGuid().ToString("N")[..12];
        await using (var db = Fx.NewDb())
        {
            await db.PosServiceResources.Where(r => r.Id == s.TableB)
                .ExecuteUpdateAsync(x => x.SetProperty(r => r.QrOrderToken, token));
            await db.PosStoreSellSettings.Where(x => x.StoreId == s.Store)
                .ExecuteUpdateAsync(x => x.SetProperty(r => r.EnableQrTableOrder, true).SetProperty(r => r.EnableResources, true));
        }
        await using var qdb = Fx.NewDb();
        var config = new Microsoft.Extensions.Configuration.ConfigurationBuilder().Build();
        var qr = PosPgFixture.As(new PosQrTableOrderController(qdb, null!, null!,
            new Microsoft.Extensions.Caching.Memory.MemoryCache(new Microsoft.Extensions.Caching.Memory.MemoryCacheOptions()),
            null!, config, null!, null!, new ZKTecoADMS.Api.Services.PosQrMenuService(qdb), null!, null!), s.Store);
        var result = (Microsoft.AspNetCore.Mvc.ObjectResult)(await qr.GetMenu(token)).Result!;
        var json = System.Text.Json.JsonSerializer.SerializeToElement(result.Value,
            new System.Text.Json.JsonSerializerOptions { PropertyNamingPolicy = System.Text.Json.JsonNamingPolicy.CamelCase });
        var item = json.GetProperty("data").GetProperty("products").EnumerateArray().Single();
        Assert.Equal(soldOut, item.GetProperty("soldOut").GetBoolean());
        // Không được ghi ngược tồn chi nhánh vào tổng tồn của hàng.
        await using var check = Fx.NewDb();
        Assert.Equal(hqQty + bQty, (await check.PosProducts.FirstAsync(p => p.Id == s.Product)).OnHandQty);
    }

    [Theory]
    [InlineData("bill")]
    [InlineData("split")]
    [InlineData("transfer")]
    public async Task Tach_hay_chuyen_ban_giu_nguoi_ban_thue_va_lay_chi_nhanh_cua_ban(string op)
    {
        if (NoDb) return;
        var s = await ShopAsync(hqQty: 10, bQty: 10);
        Guid order = Guid.NewGuid(), session = Guid.NewGuid(), l1 = Guid.NewGuid(), l2 = Guid.NewGuid(), table2 = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosServiceResources.Add(new PosServiceResource
            {
                Id = table2, StoreId = s.Store, Code = "B2", Name = "Bàn trụ sở", BranchId = s.Hq, IsActive = true,
                AreaId = await db.PosServiceAreas.Where(a => a.StoreId == s.Store).Select(a => a.Id).FirstAsync(),
            });
            PosSaleOrderLine Line(Guid id) => new()
            {
                Id = id, StoreId = s.Store, ProductId = s.Product, ProductName = "Nước suối", Qty = 2, UnitPrice = 10000, LineTotal = 20000,
                StaffAssignmentsJson = "[{\"employeeId\":\"x\"}]",
                KitchenSentQty = 2, KitchenDoneQty = 2, KitchenPrepStatus = "done", KitchenDoneAt = DateTime.UtcNow.AddMinutes(-5),
            };
            db.PosResourceSessions.Add(new PosResourceSession
            {
                Id = session, StoreId = s.Store, ResourceId = s.TableB, StartedAt = DateTime.UtcNow, Status = PosResourceSessionStatus.Open, IsActive = true,
            });
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = order, StoreId = s.Store, BranchId = s.B, OrderNo = "HD" + order.ToString("N")[..8], Status = PosSaleOrderStatus.Draft,
                SubTotal = 40000, Total = 40000, ServiceResourceId = s.TableB, ResourceSessionId = session, LockVersion = 1, IsActive = true,
                SoldBy = "Lan", OrderVatExempt = true, OrderVatRate = 8, Lines = [Line(l1), Line(l2)],
            });
            await db.SaveChangesAsync();
            await db.PosResourceSessions.Where(x => x.Id == session).ExecuteUpdateAsync(x => x.SetProperty(r => r.SaleOrderId, order));
        }
        await using (var db = Fx.NewDb())
        {
            var floor = PosPgFixture.As(new PosSellIndustryController(db, null!, null!, null!), s.Store);
            var r = op == "transfer"
                ? await floor.TransferSession(session, new PosSellIndustryController.TransferSessionDto(table2, "may1"))
                : op == "bill" ? await floor.SplitBill(session, new PosSellIndustryController.SplitBillDto
                    { DeviceId = "may1", Items = [new PosSellIndustryController.SplitBillItemDto { LineId = l1, Qty = 1 }] })
                : await floor.SplitSession(session, new PosSellIndustryController.SplitSessionDto(table2, [l1], "may1"));
            Data(r);
        }
        await using var check = Fx.NewDb();
        var made = await check.PosSaleOrders.Include(o => o.Lines).SingleAsync(o => o.StoreId == s.Store && (op == "transfer") == (o.Id == order));
        Assert.Equal((op == "bill" ? s.B : s.Hq, "Lan", true, 8m), (made.BranchId, made.SoldBy, made.OrderVatExempt, made.OrderVatRate));
        Assert.All(made.Lines, l => Assert.NotNull(l.StaffAssignmentsJson));
        Assert.All(made.Lines, l => Assert.NotNull(l.KitchenDoneAt));
        // Máy vừa tách phải là máy giữ đơn mới: khóa thiếu mã máy thì cả máy tách cũng bị «Đang mở trên máy khác».
        if (op != "transfer") Assert.Equal("may1", made.LockedByDeviceId);
    }
}
