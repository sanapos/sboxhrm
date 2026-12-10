using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Seo;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>Hướng dẫn sử dụng trên web: /huong-dan + mỗi bước một trang (HelpCorpus/landing-guide.json + guide-web.json).</summary>
public class SeoGuideTests
{
    static PublicSeoController Ctl(string host)
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>().UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);
        var http = new DefaultHttpContext();
        http.Request.Host = new HostString(host);
        return new PublicSeoController(db) { ControllerContext = new ControllerContext { HttpContext = http } };
    }

    [Fact]
    public void Every_step_has_a_unique_slug_from_guide_web_json()
    {
        var g = SeoPages.Guide;
        Assert.True(g.Steps.Count >= 80);
        Assert.Equal(g.Steps.Count, g.Steps.Select(s => s.Slug).Distinct().Count());
        // Slug lấy từ guide-web.json (không phải dự phòng stepId) → link ngoài không đổi khi sửa tiêu đề.
        Assert.All(g.Steps, s => Assert.Matches("^[a-z0-9]+(-[a-z0-9]+)*$", s.Slug));
        Assert.Equal("them-nhan-vien", g.ByStepId("employees")!.Slug);
    }

    [Fact]
    public void Step_page_has_howto_images_and_canonical_on_its_own_domain()
    {
        var res = Assert.IsType<ContentResult>(Ctl("sboxpos.com").GuideStep("them-nhan-vien"));
        Assert.Equal(200, res.StatusCode);
        var html = res.Content!;
        Assert.Contains("<h1>Thêm nhân viên</h1>", html);
        Assert.Contains("\"@type\":\"HowTo\"", html);
        Assert.Contains("/images/guide/employees-1.webp", html);
        // Bài HRM: canonical về sboxhrm.com dù mở từ sboxpos.com.
        Assert.Contains("<link rel=\"canonical\" href=\"https://sboxhrm.com/huong-dan/them-nhan-vien\">", html);
    }

    [Fact]
    public void Step_id_redirects_to_slug_and_unknown_goes_to_index()
    {
        var r = Assert.IsType<RedirectResult>(Ctl("sboxhrm.com").GuideStep("pos_products"));
        Assert.Equal("/huong-dan/them-hang-hoa", r.Url);
        Assert.True(r.Permanent);
        var r2 = Assert.IsType<RedirectResult>(Ctl("sboxhrm.com").GuideStep("khong-co-bai-nay"));
        Assert.Equal("/huong-dan", r2.Url);
    }

    [Fact]
    public void Video_embed_and_videoobject_when_step_has_youtube()
    {
        var corpus = """{"areas":[{"id":"pos","title":"POS","groups":[{"id":"g","title":"Nhóm","subtitle":""}]}],"steps":[{"area":"pos","group":"g","stepId":"a_b","title":"Bài A","desc":"Mô tả","bullets":["Bước 1 — Làm X"],"tip":"","shots":[]}]}""";
        var web = """{"steps":{"a_b":{"slug":"bai-a","videos":[{"youtube":"abcDEF12345","title":"Video A","uploaded":"2026-11-18","seconds":95}]}}}""";
        var g = SeoPages.LoadGuide(corpus, web);
        var s = g.BySlug("bai-a")!;
        Assert.Equal(["Làm X"], s.Bullets);
        Assert.Single(s.Videos);
        Assert.Equal(95, s.Videos[0].Seconds);
    }

    [Fact]
    public void Index_lists_all_areas_and_sitemap_splits_by_domain()
    {
        var html = Assert.IsType<ContentResult>(Ctl("sboxpos.com").GuideIndex()).Content!;
        Assert.Contains("href=\"/huong-dan/them-hang-hoa\"", html);
        Assert.Contains("href=\"/huong-dan/them-nhan-vien\"", html);
        // Trang POS đứng trước HRM trên sboxpos.com.
        Assert.True(html.IndexOf("id=\"pos\"", StringComparison.Ordinal) < html.IndexOf("id=\"hrm\"", StringComparison.Ordinal));

        var hrm = SeoPages.Sitemap(SeoPages.Hrm, []);
        var pos = SeoPages.Sitemap(SeoPages.Pos, []);
        Assert.Contains("https://sboxhrm.com/huong-dan/them-nhan-vien", hrm);
        Assert.DoesNotContain("https://sboxhrm.com/huong-dan/them-hang-hoa", hrm);
        Assert.Contains("https://sboxpos.com/huong-dan/them-hang-hoa", pos);
        Assert.Contains("Allow: /huong-dan", SeoPages.Robots(SeoPages.Pos));
    }
}
