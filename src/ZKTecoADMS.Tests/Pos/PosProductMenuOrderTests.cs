using System.Text.Json;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// «Theo thực đơn» ngoài màn bán hàng: danh sách Hàng hóa (sortBy=Menu) và thực đơn QR
/// phải xếp NHÓM trước, món trong nhóm sau — giống PosSellMenuOrderTests.
/// </summary>
[Collection("pos-pg")]
public class PosProductMenuOrderTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Fact]
    public async Task Danh_sach_hang_hoa_theo_thuc_don_xep_nhom_roi_mon()
    {
        if (NoDb) return;
        var store = await SeedAsync();

        Assert.Equal(
            new[] { "Cơm gà", "Phở bò", "Cà phê", "Trà đá", "Khăn lạnh" },
            await ProductNamesAsync(store, PosProductSortBy.Menu, sortDesc: true, pageSize: 50));
    }

    [Fact]
    public async Task Theo_thuc_don_phan_trang_khong_lap_khong_sot()
    {
        if (NoDb) return;
        var store = await SeedAsync();

        var all = new List<string>();
        for (var page = 1; page <= 3; page++)
            all.AddRange(await ProductNamesAsync(store, PosProductSortBy.Menu, sortDesc: false, pageSize: 2, page: page));

        Assert.Equal(new[] { "Cơm gà", "Phở bò", "Cà phê", "Trà đá", "Khăn lạnh" }, all);
    }

    [Fact]
    public async Task Danh_sach_tra_ve_thu_tu_mon_va_thu_tu_nhom_cho_app()
    {
        if (NoDb) return;
        var store = await SeedAsync();

        var items = await ProductItemsAsync(store, PosProductSortBy.Menu, false, 50, 1);
        var traDa = items.Single(e => e.GetProperty("Name").GetString() == "Trà đá");
        Assert.Equal(1, traDa.GetProperty("SortOrder").GetInt32());
        Assert.Equal(1, traDa.GetProperty("CategorySortOrder").GetInt32());
        var khan = items.Single(e => e.GetProperty("Name").GetString() == "Khăn lạnh");
        Assert.Equal(JsonValueKind.Null, khan.GetProperty("CategorySortOrder").ValueKind);
    }

    [Fact]
    public async Task Catalog_thuc_don_QR_xep_nhom_roi_mon()
    {
        if (NoDb) return;
        var store = await SeedAsync();

        await using var db = Fx.NewDb();
        var catalog = await new PosQrMenuService(db).LoadCatalogProductsAsync(store);
        Assert.Equal(
            new[] { "Cơm gà", "Phở bò", "Cà phê", "Trà đá", "Khăn lạnh" },
            catalog.Select(p => p.Name).ToArray());
    }

    /// «Đồ uống» đứng SAU «Món chính» dù tên xếp trước → chắc chắn theo SortOrder của nhóm;
    /// món thêm theo thứ tự lộn để không trùng thứ tự tạo.
    async Task<Guid> SeedAsync()
    {
        var store = await Fx.NewStoreAsync();
        Guid drink, main;
        await using (var db = Fx.NewDb())
        {
            var c1 = new PosProductCategory { Id = Guid.NewGuid(), StoreId = store, Name = "Đồ uống", SortOrder = 1 };
            var c2 = new PosProductCategory { Id = Guid.NewGuid(), StoreId = store, Name = "Món chính", SortOrder = 0 };
            db.PosProductCategories.AddRange(c1, c2);
            await db.SaveChangesAsync();
            drink = c1.Id;
            main = c2.Id;
        }

        await AddAsync(store, "Trà đá", drink, 1);
        await AddAsync(store, "Khăn lạnh", null, 0); // chưa gán nhóm → xuống cuối
        await AddAsync(store, "Phở bò", main, 1);
        await AddAsync(store, "Cà phê", drink, 0);
        await AddAsync(store, "Cơm gà", main, 0);
        return store;
    }

    Task<PosProduct> AddAsync(Guid storeId, string name, Guid? categoryId, int sortOrder) =>
        Fx.AddProductAsync(storeId, name, PosProductType.Goods, 10, 0, 20000, p =>
        {
            p.CategoryId = categoryId;
            p.SortOrder = sortOrder;
            p.IsDirectSale = true;
        });

    async Task<List<string>> ProductNamesAsync(
        Guid storeId, PosProductSortBy sortBy, bool sortDesc, int pageSize, int page = 1) =>
        (await ProductItemsAsync(storeId, sortBy, sortDesc, pageSize, page))
            .Select(e => e.GetProperty("Name").GetString()!)
            .ToList();

    async Task<List<JsonElement>> ProductItemsAsync(
        Guid storeId, PosProductSortBy sortBy, bool sortDesc, int pageSize, int page)
    {
        await using var db = Fx.NewDb();
        var ctl = PosPgFixture.As(new PosProductsController(db, null!, null!, null!), storeId);
        var data = Data(await ctl.GetProducts(
            search: null, categoryId: null, brandId: null, storageLocationId: null,
            supplierId: null, productType: null, isDirectSale: null,
            sortBy: sortBy, sortDesc: sortDesc, page: page, pageSize: pageSize));
        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(data));
        return doc.RootElement.GetProperty("items").EnumerateArray()
            .Select(e => e.Clone())
            .ToList();
    }
}
