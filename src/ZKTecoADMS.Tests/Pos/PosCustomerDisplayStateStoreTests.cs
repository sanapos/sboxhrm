using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Link màn khách theo máy + quyền giữ link chung (mã ngẫu nhiên mỗi test — kho là static).</summary>
public class PosCustomerDisplayStateStoreTests
{
    static string NewCode() => "T" + Guid.NewGuid().ToString("N")[..7].ToUpperInvariant();

    [Fact]
    public async Task Moi_may_co_link_rieng_khong_lan_don()
    {
        var store = Guid.NewGuid();
        var code = NewCode();
        await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "AAAA1", "{\"a\":1}", false, null);
        await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "BBBB2", "{\"b\":2}", false, null);

        Assert.Equal("{\"a\":1}", PosCustomerDisplayStateStore.GetByViewerCode($"{code}-AAAA1"));
        Assert.Equal("{\"b\":2}", PosCustomerDisplayStateStore.GetByViewerCode($"{code}-BBBB2"));
    }

    [Fact]
    public async Task Link_chung_thuoc_may_day_dau_tien()
    {
        var store = Guid.NewGuid();
        var code = NewCode();
        var a = await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "AAAA1", "{\"a\":1}", false, null);
        var b = await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "BBBB2", "{\"b\":2}", false, null);

        Assert.True(a!.Value.SharedOwned);
        Assert.False(b!.Value.SharedOwned);
        // Quầy B đẩy không đè link chung đang hiện đơn quầy A.
        Assert.Equal("{\"a\":1}", PosCustomerDisplayStateStore.GetByViewerCode(code));

        var a2 = await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "AAAA1", "{\"a\":3}", false, null);
        Assert.True(a2!.Value.SharedOwned);
        Assert.Equal("{\"a\":3}", PosCustomerDisplayStateStore.GetByViewerCode(code));
    }

    [Fact]
    public async Task May_giu_im_lang_qua_lau_thi_may_khac_gianh()
    {
        var store = Guid.NewGuid();
        var code = NewCode();
        await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "AAAA1", "{\"a\":1}", false, null);
        PosCustomerDisplayStateStore.AgeSharedOwnerForTests(code, TimeSpan.FromMinutes(4));

        var b = await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "BBBB2", "{\"b\":2}", false, null);
        Assert.True(b!.Value.SharedOwned);
        Assert.Equal("{\"b\":2}", PosCustomerDisplayStateStore.GetByViewerCode(code));
    }

    [Fact]
    public async Task Ep_gianh_link_chung()
    {
        var store = Guid.NewGuid();
        var code = NewCode();
        await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "AAAA1", "{\"a\":1}", false, null);
        var b = await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "BBBB2", "{\"b\":2}", true, null);
        Assert.True(b!.Value.SharedOwned);

        var a = await PosCustomerDisplayStateStore.PublishFromDeviceAsync(store, code, "AAAA1", "{\"a\":3}", false, null);
        Assert.False(a!.Value.SharedOwned);
        Assert.Equal("{\"b\":2}", PosCustomerDisplayStateStore.GetByViewerCode(code));
    }

    [Fact]
    public async Task Cua_hang_khac_khong_ghi_de_ma_cua_minh()
    {
        var code = NewCode();
        var mine = Guid.NewGuid();
        await PosCustomerDisplayStateStore.PublishFromDeviceAsync(mine, code, "AAAA1", "{\"a\":1}", false, null);

        var other = await PosCustomerDisplayStateStore.PublishFromDeviceAsync(
            Guid.NewGuid(), code, "AAAA1", "{\"x\":1}", true, null);
        Assert.Null(other);
        Assert.Equal("{\"a\":1}", PosCustomerDisplayStateStore.GetByViewerCode($"{code}-AAAA1"));
    }

    [Theory]
    [InlineData("AB")]
    [InlineData("ABC-1")]
    [InlineData("ABCDEFGHIJKLM")]
    [InlineData("")]
    public async Task Ma_may_sai_bi_tu_choi(string device)
    {
        Assert.False(PosCustomerDisplayStateStore.IsValidDeviceCode(device));
        Assert.Null(await PosCustomerDisplayStateStore.PublishFromDeviceAsync(
            Guid.NewGuid(), NewCode(), device, "{}", false, null));
    }

    [Fact]
    public async Task Doc_kem_luc_cap_nhat()
    {
        var code = NewCode();
        var before = DateTime.UtcNow.AddSeconds(-1);
        await PosCustomerDisplayStateStore.PublishFromDeviceAsync(Guid.NewGuid(), code, "AAAA1", "{\"a\":1}", false, null);
        var snap = await PosCustomerDisplayStateStore.GetSnapshotAsync($"{code}-AAAA1", null);
        Assert.NotNull(snap);
        Assert.True(snap!.UpdatedUtc >= before);
        Assert.Null(await PosCustomerDisplayStateStore.GetSnapshotAsync(NewCode(), null));
    }
}
