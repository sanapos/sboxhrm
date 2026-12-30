using System.Net;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Seo;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>Khuôn bài viết mới (hình, hỏi đáp bấm mở, bài liên quan) và luồng để lại số → Zalo Bot.</summary>
public class SeoUpgradeTests
{
    static SeoArticle Post(string slug, string title, string category = "Tính lương", string? body = null, string type = "article") => new()
    {
        Id = Guid.NewGuid(), Site = "hrm", PageType = type, Slug = slug, Title = title, Category = category, Summary = "Tóm tắt " + title,
        ContentMarkdown = body ?? "Mở bài.\n\n## Mục một\n\nChữ một.\n\n## Mục hai\n\nChữ hai.\n\n## Mục ba\n\nChữ ba.",
        IsPublished = true, PublishedAt = new DateTime(2026, 10, 3, 0, 0, 0, DateTimeKind.Utc), CreatedAt = new DateTime(2026, 10, 3, 0, 0, 0, DateTimeKind.Utc),
    };

    const string WithFaq = "Mở bài.\n\n## Mục một\n\nChữ một.\n\n## Mục hai\n\nChữ hai.\n\n## Câu hỏi thường gặp\n\n### Hỏi một?\n\nĐáp một.\n\n### Hỏi hai?\n\nĐáp hai.\n\n[Dùng thử SBOX HRM miễn phí](/register) để tự chấm.";

    [Fact]
    public void Article_places_figure_ask_box_and_faq_without_losing_text()
    {
        var html = SeoPages.ArticlePage(SeoPages.Hrm, Post("bai-moi", "Bài chưa khai hình", body: WithFaq), []);
        int At(string x) { var i = html.IndexOf(x, StringComparison.Ordinal); Assert.True(i > 0, x); return i; }
        // Hình sau mục đầu, ô để lại số trước phần hỏi đáp, lời mời nằm ngoài câu trả lời cuối.
        Assert.True(At("Chữ một.") < At("<figure class=\"fig ") && At("<figure class=\"fig ") < At("id=\"muc-hai\""));
        Assert.True(At("Chữ hai.") < At("<div class=\"ask\"") && At("<div class=\"ask\"") < At("Hỏi một?</h3>"));
        Assert.Equal(2, Regex.Matches(html, "<details class=\"qa\"").Count);
        Assert.True(At("Đáp hai.</p></div></details>") < At("để tự chấm."));
        Assert.Single(Regex.Matches(html, "<h1[ >]"));
        Assert.Single(Regex.Matches(html, "</style>"));
        Assert.Single(Regex.Matches(html, "id=\"goi-lai\""));
        var ld = Regex.Match(html, "\"@type\":\"FAQPage\".*?</script>").Value;
        Assert.Contains("Đáp hai.", ld);
        Assert.DoesNotContain("tự chấm", ld);
    }

    static string? FindWeb()
    {
        for (var d = new DirectoryInfo(AppContext.BaseDirectory); d != null; d = d.Parent)
            if (Directory.Exists(Path.Combine(d.FullName, "flutter_client", "web", "trang-chu-hrm"))) return Path.Combine(d.FullName, "flutter_client", "web");
        return null;
    }

    /// <summary>Cụm liên hệ nhanh nằm ở ba nơi (hai trang chủ, khung bài viết): đủ bốn kênh và cùng một kiểu hiển thị.</summary>
    [Fact]
    public void Quick_contact_is_the_same_on_home_and_article_pages()
    {
        static string Nav(string html) => Assert.Single(Regex.Matches(html, "<nav class=\"lh\".*?</nav>", RegexOptions.Singleline)).Value;
        static string[] Links(string nav) => Regex.Matches(nav, "class=\"k [a-z]\"[^>]*? href=\"([^\"]+)\"").Select(m => WebUtility.HtmlDecode(m.Groups[1].Value)).ToArray();
        static string Rules(string css)
        {
            var i = css.IndexOf(".lh{", StringComparison.Ordinal);
            return css[i..(css.IndexOf("@media print{.lh{display:none}", i, StringComparison.Ordinal))].Replace("\r", "");
        }
        var web = FindWeb();
        foreach (var site in new[] { SeoPages.Hrm, SeoPages.Pos })
        {
            var html = SeoPages.ArticlePage(site, Post("bai-moi", "Bài mới"), []);
            var links = Links(Nav(html));
            Assert.Equal(["tel:+84973024042", "https://zalo.me/0973024042", $"sms:+84973024042?&body={Uri.EscapeDataString("Tôi cần tư vấn " + site.Brand)}",
                $"mailto:support@sboxhrm.com?subject={Uri.EscapeDataString("Tôi cần tư vấn " + site.Brand)}"], links);
            Assert.Contains("data-goi", Nav(html));
            if (web == null) continue;
            Assert.Equal(links, Links(Nav(File.ReadAllText(Path.Combine(web, $"home-{site.Code}.html")))));
            Assert.Equal(Rules(html), Rules(File.ReadAllText(Path.Combine(web, $"trang-chu-{site.Code}", "style.css"))));
        }
    }

    [Fact]
    public void Every_mapped_article_has_pictures_that_exist_and_a_real_guide_step()
    {
        var web = FindWeb();
        foreach (var site in new[] { "hrm", "pos" })
        {
            foreach (var slug in SeoMedia.MappedSlugs(site))
            {
                var pick = SeoMedia.For(site, slug, null);
                Assert.Equal("photo", pick.Hero.Kind);
                Assert.NotNull(pick.Figure);
                Assert.True(SeoPages.Guide.ByStepId(pick.StepId!) != null, $"{slug}: không có bước {pick.StepId}");
            }
            if (web == null) continue;
            foreach (var p in SeoMedia.Pictures(site))
                foreach (var src in new[] { p.Src, p.Clip }.OfType<string>())
                    Assert.True(File.Exists(Path.Combine(web, src.TrimStart('/'))), "Thiếu " + src);
        }
    }

    [Fact]
    public void Cards_on_one_page_do_not_repeat_a_picture()
    {
        var items = Enumerable.Range(0, 12).Select(i => ("bai-" + i, (string?)"Tính lương")).ToList();
        var covers = SeoMedia.Covers("hrm", items);
        Assert.Equal(12, covers.Select(x => x.Src).Distinct().Count());
        Assert.DoesNotContain(covers[0].Src, SeoMedia.Covers("hrm", items, covers[0].Src).Select(x => x.Src));
    }

    [Fact]
    public void Related_posts_follow_the_topic_and_leave_no_orphan()
    {
        var all = new List<SeoArticle>
        {
            Post("tang-ca", "Cách tính lương tăng ca"), Post("ngay-cong", "Cách tính lương theo ngày công"),
            Post("gps", "Chấm công GPS trên điện thoại", "Chấm công điện thoại"), Post("wifi", "Chấm công WiFi trên điện thoại", "Chấm công điện thoại"),
            Post("ho-so", "Hồ sơ nhân sự gồm những gì", "Quản lý nhân sự"), Post("phep", "Cách tính ngày phép năm", "Nghỉ phép"),
        };
        Assert.Equal("wifi", SeoPages.Related(all[2], all, 2)[0].Slug);
        Assert.Equal("ngay-cong", SeoPages.Related(all[0], all, 2)[0].Slug);
        var linked = all.SelectMany(a => SeoPages.Related(a, all, 2)).Select(x => x.Slug).ToHashSet();
        Assert.All(all, a => Assert.Contains(a.Slug, linked));
        Assert.All(all, a => Assert.DoesNotContain(a.Slug, SeoPages.Related(a, all, 2).Select(x => x.Slug)));
    }

    [Fact]
    public void Sitemap_home_date_is_the_last_real_change_and_lists_pictures()
    {
        var xml = SeoPages.Sitemap(SeoPages.Hrm, [Post("cach-tinh-luong-tang-ca", "Cách tính lương tăng ca")], []);
        Assert.Contains("<loc>https://sboxhrm.com/</loc><lastmod>2026-10-03", xml);
        Assert.Contains("<image:loc>https://sboxhrm.com/trang-chu-hrm/v/ha-phieu.webp</image:loc>", xml);
        System.Xml.Linq.XDocument.Parse(xml);
    }

    [Theory]
    [InlineData("0912 345 678", "0912345678")]
    [InlineData("+84 912.345.678", "0912345678")]
    [InlineData("84912345678", "0912345678")]
    [InlineData("+84 (0)912 345 678", "0912345678")]
    [InlineData("912345678", "0912345678")]
    [InlineData("0236 3888 999", "02363888999")]
    [InlineData("+1 415 555 0100", "+14155550100")]
    [InlineData("0123", null)]
    [InlineData("0000000000", null)]
    [InlineData("12345678901234", null)]
    [InlineData("khong co", null)]
    [InlineData(null, null)]
    public void Phone_numbers_are_normalized(string? raw, string? expected) => Assert.Equal(expected, LeadContact.Phone(raw));

    // ── Để lại số ──────────────────────────────────────────────────────

    sealed class FakeZalo : IZaloBotClient
    {
        public readonly List<string> Sent = [];
        static Task<ZaloBotResult> Ok => Task.FromResult(new ZaloBotResult(true, null, null, null));
        public Task<ZaloBotResult> GetMeAsync(string token, CancellationToken ct = default) => Ok;
        public Task<ZaloBotResult> SetWebhookAsync(string token, string url, string secret, CancellationToken ct = default) => Ok;
        public Task<ZaloBotResult> SendMessageAsync(string token, string chatId, string text, CancellationToken ct = default) { Sent.Add(text); return Ok; }
    }

    static async Task<(PublicSeoController Ctl, ZKTecoDbContext Db, FakeZalo Zalo, ContactNotifyQueue? Queue)> Setup(bool queued = false)
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>().UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking).Options);
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?> { ["JwtSettings:AccessTokenSecret"] = "test-secret-123" }).Build();
        var zalo = new FakeZalo();
        var queue = queued ? new ContactNotifyQueue() : null;
        var n = new ContactZaloNotifier(db, zalo, config, NullLogger<ContactZaloNotifier>.Instance, queue);
        await n.SaveAsync(true, "tok", "c1", null, null);
        db.ChangeTracker.Clear();
        var http = new DefaultHttpContext { RequestServices = new ServiceCollection().AddSingleton(n).BuildServiceProvider() };
        http.Request.Host = new HostString("sboxhrm.com");
        return (new PublicSeoController(db) { ControllerContext = new ControllerContext { HttpContext = http } }, db, zalo, queue);
    }

    static PublicSeoController.LeadDto Dto(string? name = null, string? need = null, string? place = "Ô giữa bài", string? page = "/bai-viet/cham-cong-gps") =>
        new(name, "0905 111 222", null, "Chấm công GPS", null, null, page, place, need, "google.com");

    [Fact]
    public async Task Phone_alone_is_enough_and_zalo_tells_where_it_came_from()
    {
        var (ctl, db, zalo, _) = await Setup();
        Assert.IsType<OkObjectResult>(await ctl.Lead(Dto()));
        var lead = await db.ConsultationRequests.SingleAsync();
        Assert.Equal((LeadContact.NoName, "0905111222", "SeoHrm"), (lead.Name, lead.NormalizedPhone, lead.Source));
        var text = Assert.Single(zalo.Sent);
        foreach (var part in new[] { "0905 111 222", "https://zalo.me/0905111222", "Chấm công GPS", "Bấm ở: Ô giữa bài", "Trang: https://sboxhrm.com/bai-viet/cham-cong-gps", "Đến từ: google.com" })
            Assert.Contains(part, text);
    }

    [Fact]
    public async Task Second_step_is_merged_into_the_same_contact_and_reported_once()
    {
        var (ctl, db, zalo, _) = await Setup();
        await ctl.Lead(Dto());
        await ctl.Lead(Dto(name: "Chị Lan", need: "Quy mô: 20 đến 100 người"));
        await ctl.Lead(Dto(name: "Chị Lan", need: "Quy mô: 20 đến 100 người"));
        await ctl.Lead(Dto(place: "Cuối bài viết")); // chỉ bấm chỗ khác: không có gì mới để báo
        var lead = await db.ConsultationRequests.SingleAsync();
        Assert.Equal("Chị Lan", lead.Name);
        Assert.Contains("Quy mô: 20 đến 100 người", lead.Notes);
        Assert.Equal(2, zalo.Sent.Count);
        Assert.Contains("Chị Lan", zalo.Sent[1]);
        Assert.Contains("20 đến 100", zalo.Sent[1]);

        // Tải thêm file trong cùng buổi: cùng liên hệ, có báo.
        var ok = Assert.IsType<OkObjectResult>(await ctl.ResourceLead("mau-bang-luong-excel-2026", Dto()));
        Assert.Contains("/tai-lieu/tai/", System.Text.Json.JsonSerializer.Serialize(ok.Value));
        Assert.Equal(1, await db.ConsultationRequests.CountAsync());
        Assert.Equal(3, zalo.Sent.Count);
        Assert.Contains("Tải tài liệu", zalo.Sent[2]);

        var file = await Setup();
        await file.Ctl.ResourceLead("mau-bang-luong-excel-2026", Dto());
        Assert.Single(Regex.Matches(Assert.Single(file.Zalo.Sent), "Mẫu bảng lương Excel 2026"));
    }

    [Theory]
    [InlineData("//evil.example/x")]
    [InlineData("https://evil.example")]
    [InlineData("/bai-viet?x=<script>")]
    public async Task Forged_page_address_never_reaches_zalo(string page)
    {
        var (ctl, _, zalo, _) = await Setup();
        await ctl.Lead(Dto(page: page));
        Assert.DoesNotContain("evil", Assert.Single(zalo.Sent));
        Assert.DoesNotContain("<script>", zalo.Sent[0]);
    }

    [Fact]
    public async Task Notes_never_exceed_the_column_and_stay_on_their_own_line()
    {
        var (ctl, db, _, _) = await Setup();
        for (var i = 0; i < 6; i++)
            Assert.IsType<OkObjectResult>(await ctl.Lead(Dto() with { Notes = i + new string('x', 400) + " · giả\nmạo" }));
        var lead = await db.ConsultationRequests.SingleAsync();
        Assert.True(lead.Notes!.Length <= 1000);
        Assert.DoesNotContain('\n', lead.Notes);
    }

    [Fact]
    public async Task Customer_does_not_wait_for_zalo_when_the_queue_is_running()
    {
        var (ctl, _, zalo, queue) = await Setup(queued: true);
        Assert.IsType<OkObjectResult>(await ctl.Lead(Dto()));
        Assert.Empty(zalo.Sent);
        Assert.True(queue!.Reader.TryRead(out var job));
        Assert.Contains("0905 111 222", job!.Text);
    }

    [Fact]
    public void Failed_messages_are_retried_but_not_with_a_bad_token()
    {
        var down = new ZaloBotResult(false, null, "Không kết nối được Zalo", null);
        Assert.Equal(TimeSpan.FromSeconds(10), ContactNotifyBackgroundService.NextDelay(down, 0));
        Assert.Equal(TimeSpan.FromMinutes(30), ContactNotifyBackgroundService.NextDelay(down, 3));
        Assert.Null(ContactNotifyBackgroundService.NextDelay(down, 4));
        Assert.Null(ContactNotifyBackgroundService.NextDelay(new ZaloBotResult(false, 401, "Unauthorized", null), 0));
        Assert.Null(ContactNotifyBackgroundService.NextDelay(new ZaloBotResult(true, null, null, null), 0));
        Assert.Null(ContactNotifyBackgroundService.NextDelay(null, 0));
    }
}
