using Xunit;
using ZKTecoADMS.Application.Services;

namespace ZKTecoADMS.Tests;

/// <summary>Mã cửa hàng: chuẩn hoá tên tiếng Việt, mã bị giữ, gợi ý mã còn trống.</summary>
public class StoreCodeRulesTests
{
    [Theory]
    [InlineData("Cà Phê Đất Việt", "caphedatviet")]
    [InlineData("  Shop-ABC 123 ", "shopabc123")]
    [InlineData("Nhà hàng Hương Quê Miền Tây Nam Bộ", "nhahanghuongquemient")]
    public void Chuan_hoa_ten(string input, string expected) =>
        Assert.Equal(expected, StoreCodeRules.Sanitize(input));

    [Fact]
    public void Ma_he_thong_va_qua_ngan_bi_chan()
    {
        Assert.NotNull(StoreCodeRules.FormatError("admin"));
        Assert.NotNull(StoreCodeRules.FormatError("a"));
        Assert.Null(StoreCodeRules.FormatError("sanapos"));
    }

    [Fact]
    public void Goi_y_bo_qua_ma_da_dung()
    {
        var taken = new HashSet<string> { "caphe", "caphe1", "cp1" };
        var s = StoreCodeRules.Suggest("caphe", "Cà phê", "Hà Nội", taken.Contains);
        Assert.Equal(3, s.Count);
        Assert.DoesNotContain(s, taken.Contains);
        Assert.All(s, c => Assert.Null(StoreCodeRules.FormatError(c)));
    }

    [Fact]
    public void Doi_ma_ghi_ma_cu_va_bo_ma_moi_khoi_danh_sach()
    {
        Assert.Equal("caphe", StoreCodeRules.WithPrevious(null, "CaPhe", "caphe2"));
        Assert.Equal("caphe,caphe2", StoreCodeRules.WithPrevious("caphe", "caphe2", "caphe3"));
        // Đổi lại về mã cũ: mã đó rời danh sách, mã vừa bỏ vào thay.
        Assert.Equal("caphe2", StoreCodeRules.WithPrevious("caphe", "caphe2", "caphe"));
        Assert.Null(StoreCodeRules.WithPrevious("", "", "caphe"));
        Assert.Equal(new[] { "a1", "b2" }, StoreCodeRules.ParsePrevious(" A1 ,b2,,a1"));
    }

    [Fact]
    public void Tra_ma_nhan_ca_ma_cu_khong_nhan_mot_phan()
    {
        var f = StoreCodeRules.UsesCode("caphe").Compile();
        var active = StoreCodeRules.UsesCode("caphe", activeOnly: true).Compile();
        Assert.True(f(new ZKTecoADMS.Domain.Entities.Store { Code = "CaPhe" }));
        Assert.True(f(new ZKTecoADMS.Domain.Entities.Store { Code = "moi", PreviousCodes = "abc,caphe" }));
        Assert.False(f(new ZKTecoADMS.Domain.Entities.Store { Code = "moi", PreviousCodes = "caphe2,xcaphe" }));
        Assert.False(f(new ZKTecoADMS.Domain.Entities.Store { Code = "moi" }));
        Assert.False(active(new ZKTecoADMS.Domain.Entities.Store { Code = "moi", PreviousCodes = "caphe", IsActive = false }));
    }
}
