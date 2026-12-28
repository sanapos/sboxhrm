using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Abstractions;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Routing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Filters;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Kho đổi tồn của thành phần combo / nguyên liệu thì máy bán phải biết cả combo và món định lượng dùng nó. Trước đây máy bán
/// chỉ hỏi được món tự nó có UpdatedAt mới: nhập lại bia rồi mà combo có bia vẫn «Hết hàng» tới 6 giờ.
/// </summary>
[Collection("pos-pg")]
public class PosSellComponentStockTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    record Shop(Guid Store, Guid Beer, Guid Flour, Guid Cake, Guid Combo, Guid CakeCombo, Guid Other);

    /// <summary>Combo = 1 bia + 1 nước; Bánh = 100 bột; Combo bánh = 2 bánh + 50 bột rời + 1 nước. Mọi món đã đồng bộ từ lâu.</summary>
    async Task<Shop> ShopAsync(decimal beer, decimal flour)
    {
        var store = await Fx.NewStoreAsync();
        async Task<Guid> Add(string name, PosProductType type, decimal qty, bool direct = true) =>
            (await Fx.AddProductAsync(store, name, type, qty, 1000, 20000, p => { p.IsDirectSale = direct; p.ComboTrackStock = false; })).Id;
        var b = await Add("Bia", PosProductType.Goods, beer);
        var water = await Add("Nước", PosProductType.Goods, 900);
        var f = await Add("Bột", PosProductType.Material, flour, direct: false);
        var cake = await Add("Bánh", PosProductType.Goods, 0);
        var combo = await Add("Combo", PosProductType.Combo, 0);
        var cakeCombo = await Add("Combo bánh", PosProductType.Combo, 0);
        var other = await Add("Trà", PosProductType.Service, 0);
        await AddRecipeLineAsync(store, cake, f, 100);
        await AddComboLineAsync(store, combo, b, 1);
        await AddComboLineAsync(store, combo, water, 1);
        await AddComboLineAsync(store, cakeCombo, cake, 2);
        await AddComboLineAsync(store, cakeCombo, f, 50);
        await AddComboLineAsync(store, cakeCombo, water, 1);
        await AgeAsync(store);
        return new Shop(store, b, f, cake, combo, cakeCombo, other);
    }

    async Task AgeAsync(Guid store)
    {
        DateTime? old = DateTime.UtcNow.AddHours(-1);
        await using var db = Fx.NewDb();
        await db.PosProducts.Where(p => p.StoreId == store).ExecuteUpdateAsync(s => s.SetProperty(p => p.UpdatedAt, old));
    }

    /// <summary>Kho đổi tồn đúng một hàng (nhập / kiểm / bán đều ghi OnHandQty kèm UpdatedAt).</summary>
    async Task StockAsync(Guid product, decimal qty)
    {
        DateTime? now = DateTime.UtcNow;
        await using var db = Fx.NewDb();
        await db.PosProducts.Where(p => p.Id == product)
            .ExecuteUpdateAsync(s => s.SetProperty(p => p.OnHandQty, qty).SetProperty(p => p.UpdatedAt, now));
    }

    static JsonElement Json(object data) => JsonDocument.Parse(JsonSerializer.Serialize(data)).RootElement;

    static Dictionary<Guid, JsonElement> Items(JsonElement data) =>
        data.GetProperty("items").EnumerateArray().ToDictionary(x => x.GetProperty("Id").GetGuid());

    static decimal Sellable(JsonElement item) => item.GetProperty("SellableQty").GetDecimal();

    static DateTime Since => DateTime.UtcNow.AddMinutes(-1);

    [Fact]
    public async Task Nhap_lai_bia_thi_may_ban_nhan_ca_combo_co_bia()
    {
        if (NoDb) return;
        var s = await ShopAsync(beer: 0, flour: 1000);
        await StockAsync(s.Beer, 5);
        await using var db = Fx.NewDb();
        var items = Items(Json(Data(await Sales(db, s.Store).GetSellProducts(null, null, pageSize: 500, updatedSince: Since))));
        Assert.Equal(new[] { s.Beer, s.Combo }.Order(), items.Keys.Order());
        Assert.Equal(5, Sellable(items[s.Combo]));
    }

    [Fact]
    public async Task Nhap_lai_bot_thi_may_ban_nhan_ca_banh_va_combo_banh()
    {
        if (NoDb) return;
        var s = await ShopAsync(beer: 5, flour: 0);
        await StockAsync(s.Flour, 700);
        await using var db = Fx.NewDb();
        var items = Items(Json(Data(await Sales(db, s.Store).GetSellProducts(null, null, pageSize: 500, updatedSince: Since))));
        // Bột không bán trực tiếp nên không nằm trong danh sách; Trà và combo bia không liên quan.
        Assert.Equal(new[] { s.Cake, s.CakeCombo }.Order(), items.Keys.Order());
        Assert.Equal(7, Sellable(items[s.Cake]));
        // Một combo bánh cần 2 × 100 + 50 = 250 bột.
        Assert.Equal(2, Sellable(items[s.CakeCombo]));
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(249, 0)]
    [InlineData(500, 2)]
    public async Task Combo_co_mon_che_bien_tinh_theo_nguyen_lieu(int flour, int expected)
    {
        if (NoDb) return;
        var s = await ShopAsync(beer: 5, flour: flour);
        await using var db = Fx.NewDb();
        var items = Items(Json(Data(await Sales(db, s.Store).GetSellProducts(null, null, pageSize: 100))));
        Assert.Equal(expected, Sellable(items[s.CakeCombo]));
        Assert.Equal(5, Sellable(items[s.Combo]));
        // Trang hàng hóa báo cùng một số.
        var detail = Data(await PosPgFixture.As(new PosProductsController(db, null!, null!, null!), s.Store).GetProduct(s.CakeCombo));
        Assert.Equal(expected, detail.SellableQty);
        // Đúng bằng số thanh toán cho bán.
        if (expected == 0) return;
        Assert.NotNull(Error(await SellComboAsync(s, expected + 1)));
        Assert.Null(Error(await SellComboAsync(s, expected)));
    }

    async Task<ActionResult<AppResponse<PosSalesController.SaleOrderDto>>> SellComboAsync(Shop s, decimal qty)
    {
        await using var db = Fx.NewDb();
        return await Sales(db, s.Store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(s.CakeCombo, qty, null, 20000, null)], 0, qty * 20000, "Tiền mặt",
            null, null, null, Complete: true));
    }

    [Fact]
    public async Task Chuyen_kho_toi_chi_nhanh_thi_may_ban_o_do_nhan_ton_moi()
    {
        if (NoDb) return;
        var s = await ShopAsync(beer: 8, flour: 0);
        Guid hq = Guid.NewGuid(), b = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.Branches.AddRange(
                new Branch { Id = hq, StoreId = s.Store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
                new Branch { Id = b, StoreId = s.Store, Code = "B", Name = "Chi nhánh B", IsActive = true });
            var water = await db.PosProducts.Where(p => p.StoreId == s.Store && p.Name == "Nước").Select(p => p.Id).FirstAsync();
            db.PosBranchStocks.Add(new PosBranchStock { Id = Guid.NewGuid(), StoreId = s.Store, BranchId = b, ProductId = water, Qty = 100 });
            await db.SaveChangesAsync();
        }
        IBranchContext At(Guid branch) => new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = hq, CurrentBranchId = branch };
        async Task<Dictionary<Guid, JsonElement>> AskAsync(Guid branch)
        {
            await using var db = Fx.NewDb();
            var c = Sales(db, s.Store);
            c.HttpContext.RequestServices = new ServiceCollection().AddSingleton(At(branch)).BuildServiceProvider();
            return Items(Json(Data(await c.GetSellProducts(null, null, pageSize: 500, updatedSince: Since))));
        }
        async Task RunAsync(Func<BranchOperationsController, Task<ActionResult<AppResponse<object>>>> run)
        {
            await using var db = Fx.NewDb();
            var r = (AppResponse<object>)((OkObjectResult)(await run(PosPgFixture.As(new BranchOperationsController(db, At(hq)), s.Store))).Result!).Value!;
            Assert.True(r.IsSuccess, r.Message);
        }

        await RunAsync(c => c.CreateTransfer(new BranchOperationsController.CreateTransferRequest(hq, b, null,
            [new BranchOperationsController.TransferLineInput(s.Beer, null, 3)], true)));
        var sent = await AskAsync(hq);
        Assert.Equal(5, sent[s.Beer].GetProperty("OnHandQty").GetDecimal());
        Assert.Equal(5, Sellable(sent[s.Combo]));

        await AgeAsync(s.Store);
        await using (var db = Fx.NewDb())
        {
            var t = await db.PosStockTransfers.Where(x => x.StoreId == s.Store).Select(x => x.Id).SingleAsync();
            await RunAsync(c => c.ReceiveTransfer(t, new BranchOperationsController.ReceiveTransferRequest([])));
        }
        var got = await AskAsync(b);
        Assert.Equal(3, got[s.Beer].GetProperty("OnHandQty").GetDecimal());
        Assert.Equal(3, Sellable(got[s.Combo]));
    }

    [Fact]
    public async Task Sua_dinh_luong_cua_mon_thi_danh_dau_ca_combo_co_mon_do()
    {
        if (NoDb) return;
        var s = await ShopAsync(beer: 5, flour: 1000);
        await using var db = Fx.NewDb();
        var http = new DefaultHttpContext
        {
            RequestServices = new ServiceCollection().AddSingleton(db).BuildServiceProvider(),
            User = new ClaimsPrincipal(new ClaimsIdentity([new Claim(ClaimTypeNames.StoreId, s.Store.ToString())], "test")),
        };
        http.Request.Method = "PUT";
        http.Request.Path = $"/api/pos/products/{s.Cake}/recipe-lines";
        var ac = new ActionContext(http, new RouteData(new RouteValueDictionary { ["productId"] = s.Cake.ToString() }), new ActionDescriptor());
        await new PosCatalogChangedFilter().OnActionExecutionAsync(
            new ActionExecutingContext(ac, [], new Dictionary<string, object?>(), new object()),
            () => Task.FromResult(new ActionExecutedContext(ac, [], new object()) { Result = new OkResult() }));
        var items = Items(Json(Data(await Sales(db, s.Store).GetSellProducts(null, null, pageSize: 500, updatedSince: Since))));
        Assert.Equal(new[] { s.Cake, s.CakeCombo }.Order(), items.Keys.Order());
    }

    // <moi>
    [Fact]
    public async Task Ban_moi_chi_nhan_ton_thanh_phan_khong_tai_lai_ca_mon()
    {
        if (NoDb) return;
        var s = await ShopAsync(beer: 0, flour: 0);
        await StockAsync(s.Flour, 700);
        await StockAsync(s.Other, 0);
        await using var db = Fx.NewDb();
        var data = Json(Data(await Sales(db, s.Store).GetSellProducts(null, null, pageSize: 500, updatedSince: Since, componentStocks: true)));
        Assert.Equal([s.Other], Items(data).Keys);
        var stock = Assert.Single(data.GetProperty("componentStocks").EnumerateArray());
        Assert.Equal(s.Flour, stock.GetProperty("id").GetGuid());
        Assert.Equal(700, stock.GetProperty("qty").GetDecimal());

        // Combo có món chế biến gửi kèm nguyên liệu để máy bán tự tính; combo thường không cần.
        var all = Items(Json(Data(await Sales(db, s.Store).GetSellProducts(null, null, pageSize: 100))));
        Assert.Equal(JsonValueKind.Null, all[s.Combo].GetProperty("StockNeeds").ValueKind);
        var needs = all[s.CakeCombo].GetProperty("StockNeeds").EnumerateArray()
            .ToDictionary(x => x.GetProperty("ComponentProductName").GetString()!, x => x.GetProperty("Qty").GetDecimal());
        Assert.Equal(new Dictionary<string, decimal> { ["Bột"] = 250, ["Nước"] = 1 }, needs);
    }
    // </moi>
}
