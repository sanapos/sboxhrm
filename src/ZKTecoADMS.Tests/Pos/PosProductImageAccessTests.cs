using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// 23/12/2026: thực đơn trống ảnh vì ảnh món nằm trong thư mục mã cửa hàng khác (nhập Excel) → serve trả 403.
/// </summary>
[Collection("pos-pg")]
public class PosProductImageAccessTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Theory]
    [InlineData("stores/khac/uploads/pos-products/a.jpg", true)]
    [InlineData("/stores/khac/uploads/pos-products/a.PNG", true)]
    [InlineData("stores/khac/employees/a.jpg", false)]
    [InlineData("stores/khac/uploads/cccd/a.jpg", false)]
    [InlineData("stores/khac/employees/uploads/pos-products/a.jpg", false)]
    [InlineData("stores/khac/uploads/pos-products/../../employees/a.jpg", false)]
    [InlineData("stores/khac/uploads/pos-products/..\\..\\employees\\a.jpg", false)]
    [InlineData("stores/../uploads/pos-products/a.jpg", false)]
    [InlineData("stores/khac/uploads/pos-products/a.xlsx", false)]
    [InlineData("", false)]
    [InlineData(null, false)]
    public void Chi_nhan_dung_tep_anh_hang_hoa(string? path, bool expected) =>
        Assert.Equal(expected, PosPublicFileUrl.IsProductImagePath(path));

    [Fact]
    public async Task Doc_duoc_anh_mon_o_thu_muc_cua_hang_khac_nhung_khong_doc_duoc_ho_so()
    {
        if (NoDb) return;
        var root = Path.Combine(Path.GetTempPath(), "sbox-img-" + Guid.NewGuid().ToString("N"));
        const string img = "stores/khac/uploads/pos-products/a.jpg", secret = "stores/khac/employees/cccd.jpg";
        try
        {
            foreach (var f in new[] { img, secret })
            {
                var full = Path.Combine(root, "wwwroot", f);
                Directory.CreateDirectory(Path.GetDirectoryName(full)!);
                await File.WriteAllBytesAsync(full, new byte[] { 0xFF, 0xD8, 0xFF, 0xD9 });
            }
            var store = await Fx.NewStoreAsync();
            var ok = await Fx.AddProductAsync(store, "Combo roll 1", PosProductType.Goods, 0, 0, 189000, p => p.ImageUrl = img);
            var bad = await Fx.AddProductAsync(store, "Trỏ sai", PosProductType.Goods, 0, 0, 1000, p => p.ImageUrl = secret);

            await using var db = Fx.NewDb();
            var up = PosPgFixture.As(new UploadController(null!, null!, db, new Env(root), NullLogger<UploadController>.Instance), store);
            Assert.IsType<PhysicalFileResult>(await up.ServeFile(img));
            Assert.Equal(403, Assert.IsType<ObjectResult>(await up.ServeFile(secret)).StatusCode);

            var products = PosPgFixture.As(new PosProductsController(db, null!, new Env(root), NullLogger<PosProductsController>.Instance), store);
            Assert.IsType<PhysicalFileResult>(await products.GetProductImage(ok.Id));
            Assert.IsType<NotFoundResult>(await products.GetProductImage(bad.Id));

            // Xóa vẫn chỉ trong thư mục cửa hàng mình.
            Assert.Equal(403, Assert.IsType<ObjectResult>(await up.DeleteFile(img)).StatusCode);
            Assert.True(File.Exists(Path.Combine(root, "wwwroot", img)));
        }
        finally
        {
            if (Directory.Exists(root)) Directory.Delete(root, true);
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
