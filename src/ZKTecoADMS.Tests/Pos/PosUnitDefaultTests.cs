using System.Text.Json;
using System.Text.Json.Nodes;
using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Đơn vị của hàng mới khi không ai ghi đơn vị: quán ăn là «Phần», ngành khác «Cái». Hàng đã có giữ nguyên đơn vị khi nhập
/// Excel để trống ô «Đơn vị».
/// </summary>
[Collection("pos-pg")]
public class PosUnitDefaultTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Theory]
    [InlineData(PosSellProfile.Restaurant, PosProductType.Goods, "Phần")]
    [InlineData(PosSellProfile.Restaurant, PosProductType.Service, "Phần")]
    [InlineData(PosSellProfile.Restaurant, PosProductType.Combo, "Phần")]
    [InlineData(PosSellProfile.Restaurant, PosProductType.Topping, "Phần")]
    [InlineData(PosSellProfile.Restaurant, PosProductType.Material, "Cái")]
    [InlineData(PosSellProfile.Retail, PosProductType.Goods, "Cái")]
    [InlineData(PosSellProfile.Hotel, PosProductType.Goods, "Cái")]
    [InlineData(null, PosProductType.Goods, "Cái")]
    public void Theo_nganh_va_loai_hang(PosSellProfile? profile, PosProductType type, string unit) =>
        Assert.Equal(unit, PosUnitDefaults.For(profile, type));

    [Fact]
    public async Task Tao_mon_khong_ghi_don_vi()
    {
        if (NoDb) return;
        var fnb = await StoreAsync(PosSellProfile.Restaurant);
        var retail = await StoreAsync(PosSellProfile.Retail);

        Assert.Equal("Phần", await CreateAsync(fnb, "Cơm tấm", PosProductType.Goods, null));
        Assert.Equal("Phần", await CreateAsync(fnb, "Trân châu", PosProductType.Topping, "  "));
        Assert.Equal("Cái", await CreateAsync(fnb, "Đường", PosProductType.Material, null));
        Assert.Equal("Ly", await CreateAsync(fnb, "Cà phê", PosProductType.Goods, " Ly "));
        Assert.Equal("Cái", await CreateAsync(retail, "Áo thun", PosProductType.Goods, null));
        // Dịch vụ tính giờ trong quán ăn (bàn bi-a): số lượng là giờ, không được thành «Phần».
        Assert.Equal("Giờ", await CreateAsync(fnb, "Bi-a", PosProductType.Service, "Phần", PosServiceBillingMode.PerHour));
    }

    [Fact]
    public async Task Them_nhanh_khong_ghi_don_vi()
    {
        if (NoDb) return;
        var fnb = await StoreAsync(PosSellProfile.Restaurant);
        await using var db = Fx.NewDb();
        async Task<string> Quick(string name, string? unit) => Data(await Ctl(db, fnb).QuickCreate(
            new PosProductsController.ProductQuickCreateDto { Name = name, BasePrice = 25000, BaseUnitName = unit })).BaseUnitName;

        Assert.Equal("Phần", await Quick("Bún bò", null));
        Assert.Equal("Tô", await Quick("Phở", "Tô"));
    }

    [Fact]
    public async Task Nhap_Excel_o_don_vi_trong()
    {
        if (NoDb) return;
        var store = await StoreAsync(PosSellProfile.Restaurant);
        var coffee = await Fx.AddProductAsync(store, "Cà phê đen", PosProductType.Goods, 0, 0, 20000, p => p.BaseUnitName = "Ly");
        object?[] head = ["Mã hàng", "Mã vạch", "Tên hàng", "Loại hàng", "Giá bán", "ĐVT"];

        await ImportAsync(store, head,
            [coffee.ProductCode, null, "Cà phê đen", "Hàng hóa", 22000, null],
            [null, "8930000000017", "Cơm gà", "Hàng hóa", 45000, null],
            [null, null, "Đường cát", "Nguyên vật liệu", 0, null],
            [null, null, "Phở bò", "Hàng hóa", 50000, "Tô"]);

        await using var db = Fx.NewDb();
        var units = await db.PosProducts.Where(p => p.StoreId == store).ToDictionaryAsync(p => p.Name, p => p.BaseUnitName);
        Assert.Equal(("Ly", "Phần", "Cái", "Tô"), (units["Cà phê đen"], units["Cơm gà"], units["Đường cát"], units["Phở bò"]));
        Assert.Equal(22000, (await db.PosProducts.SingleAsync(p => p.Id == coffee.Id)).BasePrice);
        // Đơn vị cơ bản và mã vạch lưu kèm phải cùng chữ với hàng.
        var rice = await db.PosProducts.SingleAsync(p => p.StoreId == store && p.Name == "Cơm gà");
        Assert.Equal("Phần", (await db.PosProductUnits.SingleAsync(u => u.ProductId == rice.Id && u.IsBaseUnit)).UnitName);
        Assert.Equal("Phần", (await db.PosBarcodeCatalog.SingleAsync(x => x.StoreId == store && x.Barcode == "8930000000017")).UnitName);

        // Xoá hẳn cột rồi nhập lại theo tên: vẫn giữ.
        await ImportAsync(store, ["Tên hàng", "Giá bán", "ĐVT"], ["Phở bò", 55000, null]);
        await using var db2 = Fx.NewDb();
        Assert.Equal(("Tô", 55000m), await db2.PosProducts.Where(p => p.StoreId == store && p.Name == "Phở bò")
            .Select(p => new ValueTuple<string, decimal>(p.BaseUnitName, p.BasePrice)).SingleAsync());
    }

    [Theory]
    [InlineData(PosSellProfile.Restaurant, "goods", null, "Phần")]
    [InlineData(PosSellProfile.Restaurant, "service", null, "Phần")]
    [InlineData(PosSellProfile.Restaurant, "goods", "Ly", "Ly")]
    [InlineData(PosSellProfile.Retail, "goods", null, "Cái")]
    [InlineData(PosSellProfile.Salon, "service", null, "Lần")]
    public async Task Tro_ly_AI_de_xuat_mon_moi(PosSellProfile profile, string type, string? said, string unit)
    {
        await using var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);
        var store = Guid.NewGuid();
        db.PosStoreSellSettings.Add(new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, SellProfile = profile });
        await db.SaveChangesAsync();
        var user = Guid.NewGuid();
        var perm = new ModulePermissionDto { Module = "PosProducts", CanView = true, CanCreate = true };
        var ctx = new AiAssistantActions.Ctx(store, user, "Custom", new Dictionary<string, ModulePermissionDto> { [perm.Module] = perm },
            false, null, AiAssistantScope.Of(user, [(user, user)], selfOnly: false));
        var args = new Dictionary<string, object?> { ["name"] = "Món mới", ["price"] = 30000, ["type"] = type };
        if (said != null) args["unit"] = said;

        var proposed = new List<AiAssistantActions.Pending>();
        await new AiAssistantActions(db, new MemoryCache(new MemoryCacheOptions()), null!, NullLogger<AiAssistantActions>.Instance)
            .HandleAsync("propose_product", JsonSerializer.SerializeToElement(args), ctx, proposed, CancellationToken.None);

        var p = Assert.Single(proposed);
        Assert.Equal(unit, JsonNode.Parse(p.Body!)!["baseUnitName"]!.GetValue<string>());
        Assert.Contains(p.Lines, l => l.Label == "Đơn vị" && l.Value == unit);
    }

    // ── khung ──

    static PosProductsController Ctl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosProductsController(db, null!, null!, null!), store);

    async Task<Guid> StoreAsync(PosSellProfile profile)
    {
        var store = await Fx.NewStoreAsync();
        await using var db = Fx.NewDb();
        db.PosStoreSellSettings.Add(new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, SellProfile = profile });
        await db.SaveChangesAsync();
        return store;
    }

    async Task<string> CreateAsync(Guid store, string name, PosProductType type, string? unit,
        PosServiceBillingMode billing = PosServiceBillingMode.Flat)
    {
        await using var db = Fx.NewDb();
        var dto = JsonSerializer.Deserialize<PosProductsController.PosProductUpsertDto>(JsonSerializer.Serialize(new
        {
            name, productType = (int)type, basePrice = 10000, baseUnitName = unit, isDirectSale = true, serviceBillingMode = (int)billing,
        }), new JsonSerializerOptions(JsonSerializerDefaults.Web))!;
        return Data(await Ctl(db, store).CreateProduct(dto)).BaseUnitName;
    }

    async Task ImportAsync(Guid store, params object?[][] rows)
    {
        using var wb = new XLWorkbook();
        var ws = wb.AddWorksheet("Sheet1");
        for (var r = 0; r < rows.Length; r++)
            for (var c = 0; c < rows[r].Length; c++)
                if (rows[r][c] != null) ws.Cell(r + 1, c + 1).Value = XLCellValue.FromObject(rows[r][c]);
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        await using var db = Fx.NewDb();
        Data(await Ctl(db, store).ImportExcelFile(new FormFile(ms, 0, ms.Length, "file", "hang.xlsx"), null));
    }
}
