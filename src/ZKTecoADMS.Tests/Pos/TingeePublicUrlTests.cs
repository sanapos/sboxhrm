using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;
using Xunit;
using ZKTecoADMS.Api.Services.PaymentGateway;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Webhook Tingee phải trỏ về đúng máy chủ đang chạy: cửa hàng cấp Tingee trên sboxpos.com mà đăng ký webhook
/// sboxhrm.com (DB khác) thì tiền về không bao giờ chốt đơn.
/// </summary>
public class TingeePublicUrlTests
{
    static HttpContext Req(string host)
    {
        var ctx = new DefaultHttpContext();
        ctx.Request.Host = new HostString(host);
        return ctx;
    }

    static IConfiguration Cfg(params (string Key, string Value)[] kv) =>
        new ConfigurationBuilder()
            .AddInMemoryCollection(kv.ToDictionary(x => x.Key, x => (string?)x.Value))
            .Build();

    [Fact]
    public void Uses_request_host_on_sboxpos()
    {
        Assert.Equal("https://sboxpos.com/api/webhooks/payment/tingee",
            TingeePublicUrl.WebhookUrl(Cfg(), Req("sboxpos.com")));
        Assert.Equal("https://sboxhrm.com/api/webhooks/payment/tingee",
            TingeePublicUrl.WebhookUrl(Cfg(), Req("SBOXHRM.com")));
    }

    [Fact]
    public void Config_overrides_request_host()
    {
        var cfg = Cfg(("Tingee:PublicBaseUrl", "https://pay.example.vn/"));
        Assert.Equal("https://pay.example.vn/api/webhooks/payment/tingee",
            TingeePublicUrl.WebhookUrl(cfg, Req("sboxpos.com")));
    }

    [Theory]
    [InlineData("localhost")]
    [InlineData("127.0.0.1")]
    [InlineData("zkteco_api")]
    [InlineData("103.133.225.67")]
    public void Internal_host_falls_back_to_public_web_base_then_default(string host)
    {
        Assert.Equal("https://sboxpos.com",
            TingeePublicUrl.BaseUrl(Cfg(("PublicWebBaseUrl", "https://sboxpos.com")), Req(host)));
        Assert.Equal("https://sboxhrm.com", TingeePublicUrl.BaseUrl(Cfg(), Req(host)));
        Assert.Equal("https://sboxhrm.com", TingeePublicUrl.BaseUrl(null, null));
    }
}
