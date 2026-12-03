using System.Text.Json;
using Xunit;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Thứ tự thực đơn trên màn bán hàng: NHÓM trước, món trong nhóm sau.
/// SortOrder của món đánh lại từ 0 ở TỪNG nhóm (NextProductSortOrderAsync), nên nếu
/// xếp theo SortOrder suông thì xem «Tất cả» sẽ xen món của các nhóm vào nhau.
/// </summary>
[Collection("pos-pg")]
public class PosSellMenuOrderTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Fact]
    public async Task Xem_tat_ca_xep_theo_nhom_roi_den_mon_trong_nhom()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();

        // «Đồ uống» đứng SAU «Món chính» dù tên xếp trước → chắc chắn theo SortOrder của nhóm.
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

        await AddAsync(store, "Cà phê", drink, 0);
        await AddAsync(store, "Trà đá", drink, 1);
        await AddAsync(store, "Cơm gà", main, 0);
        await AddAsync(store, "Phở bò", main, 1);
        await AddAsync(store, "Khăn lạnh", null, 0); // chưa gán nhóm → xuống cuối

        Assert.Equal(
            new[] { "Cơm gà", "Phở bò", "Cà phê", "Trà đá", "Khăn lạnh" },
            await SellMenuNamesAsync(store, null));
    }

    [Fact]
    public async Task Loc_mot_nhom_van_xep_theo_so_thu_tu_mon()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid cat;
        await using (var db = Fx.NewDb())
        {
            var c = new PosProductCategory { Id = Guid.NewGuid(), StoreId = store, Name = "Đồ uống", SortOrder = 0 };
            db.PosProductCategories.Add(c);
            await db.SaveChangesAsync();
            cat = c.Id;
        }

        await AddAsync(store, "Sinh tố", cat, 2);
        await AddAsync(store, "Cà phê", cat, 0);
        await AddAsync(store, "Trà đá", cat, 1);

        Assert.Equal(
            new[] { "Cà phê", "Trà đá", "Sinh tố" },
            await SellMenuNamesAsync(store, cat));
    }

    [Fact]
    public async Task Nhom_chua_sap_xep_thi_gom_theo_ten_nhom_chu_khong_xen_vao_nhau()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        // Cửa hàng chưa dùng «Sắp xếp menu»: mọi nhóm SortOrder = 0.
        Guid a, b;
        await using (var db = Fx.NewDb())
        {
            var c1 = new PosProductCategory { Id = Guid.NewGuid(), StoreId = store, Name = "Bia", SortOrder = 0 };
            var c2 = new PosProductCategory { Id = Guid.NewGuid(), StoreId = store, Name = "Ăn sáng", SortOrder = 0 };
            db.PosProductCategories.AddRange(c1, c2);
            await db.SaveChangesAsync();
            a = c1.Id;
            b = c2.Id;
        }

        await AddAsync(store, "Tiger", a, 0);
        await AddAsync(store, "Heineken", a, 1);
        await AddAsync(store, "Bánh mì", b, 0);
        await AddAsync(store, "Xôi gà", b, 1);

        // «Ăn sáng» trước «Bia» (cùng SortOrder → theo tên nhóm), món giữ nguyên trong nhóm.
        Assert.Equal(
            new[] { "Bánh mì", "Xôi gà", "Tiger", "Heineken" },
            await SellMenuNamesAsync(store, null));
    }

    Task<PosProduct> AddAsync(Guid storeId, string name, Guid? categoryId, int sortOrder) =>
        Fx.AddProductAsync(storeId, name, PosProductType.Goods, 10, 0, 20000, p =>
        {
            p.CategoryId = categoryId;
            p.SortOrder = sortOrder;
            p.IsDirectSale = true;
        });

    async Task<List<string>> SellMenuNamesAsync(Guid storeId, Guid? categoryId)
    {
        await using var db = Fx.NewDb();
        var data = Data(await Sales(db, storeId).GetSellProducts(null, categoryId));
        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(data));
        return doc.RootElement.GetProperty("items").EnumerateArray()
            .Select(e => e.GetProperty("Name").GetString()!)
            .ToList();
    }
}
