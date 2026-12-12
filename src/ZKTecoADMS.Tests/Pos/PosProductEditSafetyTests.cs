using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà luồng thêm / sửa hàng (11/12/2026): sửa một phần làm mất cấu hình, combo sửa không lưu, gắn lại nhóm topping /
/// thuộc tính lỗi 500, ImageUrl có «..» xóa được tệp ngoài thư mục ảnh.
/// </summary>
[Collection("pos-pg")]
public class PosProductEditSafetyTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static PosProductsController Products(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid store, ISet<string>? sentKeys = null)
    {
        var c = PosPgFixture.As(new PosProductsController(db, null!, null!, NullLogger<PosProductsController>.Instance), store);
        if (sentKeys != null) c.HttpContext.Items[CaptureJsonBodyKeysAttribute.ItemKey] = sentKeys;
        return c;
    }

    static async Task<PosProductsController.PosProductUpsertDto> CurrentAsync(ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid id) =>
        await PosProductUpsertMerge.FromEntityAsync(db, await db.PosProducts.SingleAsync(p => p.Id == id));

    [Fact]
    public async Task Sua_mot_phan_giu_nguyen_truong_khong_gui()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var pearl = await Fx.AddProductAsync(store, "Trân châu", PosProductType.Topping, 0, 0, 5000, p => p.IsTopping = true);
        var meat = await Fx.AddProductAsync(store, "Thịt heo cân", PosProductType.Goods, 10, 80000, 120000, p =>
        {
            p.VatRate = 10;
            p.AllowDecimalQty = true;
            p.ScalePlu = "123";
            p.WarrantyMonths = 12;
            p.AllowToppings = true;
            p.LoyaltyPercent = 5;
        });
        await using (var db = Fx.NewDb())
        {
            db.PosProductToppingOptions.Add(new PosProductToppingOption
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = meat.Id, ToppingProductId = pearl.Id, ExtraPrice = 5000, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        // Như hộp «Sửa biến thể / ĐVT» bản cũ: chỉ gửi ~20 trường, các trường khác mang giá trị mặc định của DTO.
        var keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
            { "name", "categoryId", "productType", "description", "costPrice", "basePrice", "onHandQty", "originalOnHandQty", "isDirectSale", "isFavorite" };
        await using (var db = Fx.NewDb())
        {
            var cur = await CurrentAsync(db, meat.Id);
            var partial = cur with
            {
                BasePrice = 125000,
                VatRate = 0, AllowDecimalQty = false, ScalePlu = null, WarrantyMonths = null, AllowToppings = false,
                Toppings = null, LoyaltyPercent = null, SaleQuickNotes = null,
            };
            var r = await Products(db, store, keys).UpdateProduct(meat.Id, partial);
            Assert.IsType<OkObjectResult>(r.Result);
        }
        await using (var db = Fx.NewDb())
        {
            var p = await db.PosProducts.SingleAsync(x => x.Id == meat.Id);
            Assert.Equal(125000m, p.BasePrice);   // trường gửi lên: đổi
            Assert.Equal(10m, p.VatRate);          // trường không gửi: giữ
            Assert.True(p.AllowDecimalQty);
            Assert.Equal("123", p.ScalePlu);
            Assert.Equal(12, p.WarrantyMonths);
            Assert.Equal(5m, p.LoyaltyPercent);
            Assert.True(p.AllowToppings);
            Assert.Equal(10m, p.OnHandQty);
            Assert.Equal(1, await db.PosProductToppingOptions.CountAsync(t => t.ProductId == meat.Id && t.Deleted == null));
        }

        // Không có danh sách trường (gọi trực tiếp / client gửi đủ) → như cũ: ghi theo DTO.
        await using (var db = Fx.NewDb())
        {
            var cur = await CurrentAsync(db, meat.Id);
            Assert.IsType<OkObjectResult>((await Products(db, store).UpdateProduct(meat.Id, cur with { VatRate = 8 })).Result);
        }
        await using (var db = Fx.NewDb())
            Assert.Equal(8m, (await db.PosProducts.SingleAsync(x => x.Id == meat.Id)).VatRate);
    }

    [Fact]
    public async Task Go_roi_gan_lai_nhom_topping_va_thuoc_tinh_khong_loi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tea = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 0, 0, 30000);
        var group = new PosToppingGroup { Id = Guid.NewGuid(), StoreId = store, Name = "Topping trà sữa", IsActive = true };
        await using (var db = Fx.NewDb())
        {
            db.PosToppingGroups.Add(group);
            await db.SaveChangesAsync();
        }

        async Task SaveAsync(List<Guid> groups, List<PosProductsController.PosProductAttributeInput> attrs)
        {
            await using var db = Fx.NewDb();
            var cur = await CurrentAsync(db, tea.Id);
            var r = await Products(db, store).UpdateProduct(tea.Id, cur with { AllowToppings = true, ToppingGroupIds = groups, Attributes = attrs });
            Assert.IsType<OkObjectResult>(r.Result);
        }

        await SaveAsync([group.Id], [new(null, "Vị", "Truyền thống")]);
        await SaveAsync([], []);
        // Trước đây: khóa duy nhất tính cả dòng đã gỡ → DbUpdateException (500).
        await SaveAsync([group.Id], [new(null, "Vị", "Matcha")]);

        await using (var db = Fx.NewDb())
        {
            var links = await db.PosProductToppingGroupLinks.IgnoreQueryFilters().Where(l => l.ProductId == tea.Id).ToListAsync();
            Assert.Single(links);
            Assert.Null(links[0].Deleted);
            var vals = await db.PosProductAttributeValues.IgnoreQueryFilters().Where(v => v.ProductId == tea.Id).ToListAsync();
            Assert.Single(vals);
            Assert.Null(vals[0].Deleted);
            Assert.Equal("Matcha", vals[0].Value);
        }
    }

    [Fact]
    public async Task Sua_thanh_phan_combo_duoc_luu()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Gà rán", PosProductType.Goods, 50, 0, 40000);
        var b = await Fx.AddProductAsync(store, "Pepsi", PosProductType.Goods, 50, 0, 15000);
        var combo = await Fx.AddProductAsync(store, "Combo gà", PosProductType.Combo, 0, 0, 50000);

        async Task ReplaceAsync(params (Guid Id, decimal Qty)[] lines)
        {
            await using var db = Fx.NewDb();
            await PosProductComboLinePersistHelper.ReplaceLinesAsync(db, store, combo.Id,
                lines.Select(l => (l.Id, l.Qty, true)).ToList(), "test@sbox.vn");
            await db.SaveChangesAsync();
        }

        await ReplaceAsync((a.Id, 1), (b.Id, 2));
        await ReplaceAsync((a.Id, 3));            // đổi SL + bỏ Pepsi
        await using (var db = Fx.NewDb())
        {
            var live = await db.PosProductComboLines.Where(l => l.ComboProductId == combo.Id && l.Deleted == null).ToListAsync();
            Assert.Equal(3m, Assert.Single(live).Qty);
        }
        await ReplaceAsync((a.Id, 3), (b.Id, 1)); // thêm lại Pepsi (dòng cũ đã xóa mềm)
        await using (var db = Fx.NewDb())
        {
            var live = await db.PosProductComboLines.Where(l => l.ComboProductId == combo.Id && l.Deleted == null).ToListAsync();
            Assert.Equal(2, live.Count);
            Assert.Equal(1m, live.Single(l => l.ComponentProductId == b.Id).Qty);
        }
    }

    [Fact]
    public async Task Duong_dan_anh_co_cham_cham_bi_bo_qua()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Bánh mì", PosProductType.Goods, 0, 0, 20000, x => x.ImageUrl = "stores/abc/uploads/pos-products/a.jpg");
        await using (var db = Fx.NewDb())
        {
            var cur = await CurrentAsync(db, p.Id);
            var r = await Products(db, store).UpdateProduct(p.Id, cur with { ImageUrl = "uploads/pos-products/../../appsettings.Production.json" });
            Assert.IsType<OkObjectResult>(r.Result);
        }
        await using (var db = Fx.NewDb())
            Assert.Equal("stores/abc/uploads/pos-products/a.jpg", (await db.PosProducts.SingleAsync(x => x.Id == p.Id)).ImageUrl);
    }
}

public class PosProductImagePathTests
{
    [Theory]
    [InlineData("uploads/pos-products/../../appsettings.json", false)]
    [InlineData("uploads/pos-products/%2e%2e/%2e%2e/appsettings.json", false)]
    [InlineData("uploads\\pos-products\\..\\x.jpg", false)]
    [InlineData("C:/Windows/win.ini", false)]
    [InlineData("stores/abc/uploads/pos-products/a.jpg", true)]
    [InlineData("catalog/pos-samples/coca.webp", true)]
    public void Duong_dan_anh_an_toan(string path, bool safe) =>
        Assert.Equal(safe, PosProductsController.NormalizeStoredImageUrl(path) != null);

    [Fact]
    public void Anh_nhap_tu_file_giu_link_ngoai_bo_duong_dan_xau()
    {
        Assert.Equal("https://cdn.example.com/a.jpg", PosProductsController.SanitizeImportedImageUrl("https://cdn.example.com/a.jpg"));
        Assert.Null(PosProductsController.SanitizeImportedImageUrl("../../appsettings.json"));
        Assert.Null(PosProductsController.SanitizeImportedImageUrl("  "));
    }

    [Fact]
    public async Task Xoa_tep_khong_ra_ngoai_wwwroot()
    {
        var root = Path.Combine(Path.GetTempPath(), "sbox_fs_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(Path.Combine(root, "wwwroot", "uploads"));
        var secret = Path.Combine(root, "appsettings.json");
        var img = Path.Combine(root, "wwwroot", "uploads", "a.jpg");
        await File.WriteAllTextAsync(secret, "{}");
        await File.WriteAllTextAsync(img, "x");
        try
        {
            var fs = new LocalFileStorageService(new Env(root), NullLogger<LocalFileStorageService>.Instance, new HttpContextAccessor());
            Assert.False(await fs.DeleteAsync("uploads/../../appsettings.json"));
            Assert.True(File.Exists(secret));
            Assert.True(await fs.DeleteAsync("/uploads/a.jpg"));
            Assert.False(File.Exists(img));
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }

    sealed class Env(string root) : IWebHostEnvironment
    {
        public string WebRootPath { get; set; } = Path.Combine(root, "wwwroot");
        public IFileProvider WebRootFileProvider { get; set; } = new NullFileProvider();
        public string ApplicationName { get; set; } = "test";
        public IFileProvider ContentRootFileProvider { get; set; } = new NullFileProvider();
        public string ContentRootPath { get; set; } = root;
        public string EnvironmentName { get; set; } = "Test";
    }
}
