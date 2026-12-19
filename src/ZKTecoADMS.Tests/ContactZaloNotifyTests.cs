using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Bí mật dùng chung lưu mã hóa (khóa Claude, token Zalo), Super Admin chọn model Claude, và thông báo «khách cần tư vấn»
/// gửi Zalo Bot cá nhân của chủ hệ thống khi khách gửi form (app / trang SEO), kể cả khi Zalo lỗi.
/// </summary>
public class ContactZaloNotifyTests
{
    static readonly IConfiguration Config = new ConfigurationBuilder()
        .AddInMemoryCollection(new Dictionary<string, string?> { ["JwtSettings:AccessTokenSecret"] = "test-secret-123" })
        .Build();

    static ZKTecoDbContext Db() => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseInMemoryDatabase(Guid.NewGuid().ToString())
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .Options);

    sealed class FakeZalo : IZaloBotClient
    {
        public readonly List<(string Token, string ChatId, string Text)> Sent = [];
        public ZaloBotResult SendResult = new(true, null, null, null);
        public bool Throw;
        public ZaloBotResult Updates = new(true, null, null,
            JsonDocument.Parse("""{"event_name":"message.text.received","message":{"from":{"id":"u1","display_name":"Chủ SBOX"},"chat":{"id":"c-123","chat_type":"PRIVATE"},"text":"hi"}}""").RootElement);

        public Task<ZaloBotResult> GetMeAsync(string token, CancellationToken ct = default) =>
            Task.FromResult(token == "good-token"
                ? new ZaloBotResult(true, null, null, JsonDocument.Parse("""{"id":"b1","account_name":"SBOX Báo khách"}""").RootElement)
                : new ZaloBotResult(false, 401, "Unauthorized", null));

        public Task<ZaloBotResult> SetWebhookAsync(string token, string url, string secret, CancellationToken ct = default) =>
            Task.FromResult(new ZaloBotResult(true, null, null, null));

        public Task<ZaloBotResult> SendMessageAsync(string token, string chatId, string text, CancellationToken ct = default)
        {
            if (Throw) throw new HttpRequestException("mất mạng");
            Sent.Add((token, chatId, text));
            return Task.FromResult(SendResult);
        }

        public Task<ZaloBotResult> GetUpdatesAsync(string token, int timeoutSeconds, CancellationToken ct = default) =>
            Task.FromResult(Updates);
    }

    static ContactZaloNotifier Notifier(ZKTecoDbContext db, FakeZalo zalo) =>
        new(db, zalo, Config, NullLogger<ContactZaloNotifier>.Instance);

    static JsonElement Json(ActionResult<AppResponse<object>> r)
    {
        var obj = Assert.IsAssignableFrom<ObjectResult>(r.Result);
        return JsonSerializer.SerializeToElement(obj.Value);
    }

    // ── PlatformSecrets ────────────────────────────────────────────────

    [Fact]
    public void Secrets_round_trip_and_never_store_plain_text()
    {
        var enc = PlatformSecrets.Protect("sk-ant-abc123", Config, PlatformSecrets.PurposeClaude);
        Assert.StartsWith(PlatformSecrets.Prefix, enc);
        Assert.DoesNotContain("abc123", enc);
        Assert.Equal("sk-ant-abc123", PlatformSecrets.Unprotect(enc, Config, PlatformSecrets.PurposeClaude));
        // Mục đích khác / bí mật máy chủ khác → không giải được
        Assert.Null(PlatformSecrets.Unprotect(enc, Config, PlatformSecrets.PurposeContactZalo));
        var other = new ConfigurationBuilder().AddInMemoryCollection(
            new Dictionary<string, string?> { ["JwtSettings:AccessTokenSecret"] = "khac" }).Build();
        Assert.Null(PlatformSecrets.Unprotect(enc, other, PlatformSecrets.PurposeClaude));
        // Giá trị cũ chưa mã hóa đọc nguyên văn
        Assert.Equal("sk-ant-old", PlatformSecrets.Unprotect("sk-ant-old", Config, PlatformSecrets.PurposeClaude));
        Assert.Null(PlatformSecrets.Unprotect(PlatformSecrets.Prefix + "@@@", Config, PlatformSecrets.PurposeClaude));
    }

    [Theory]
    [InlineData("gemini_api_key", true)]
    [InlineData("claude_api_key", true)]
    [InlineData("contact_zalo_token", true)]
    [InlineData("tingee_secret_key", true)]
    [InlineData("smtp_password", true)]
    [InlineData("gemini_max_tokens", false)]
    [InlineData("landing_hero_title", false)]
    [InlineData("contact_zalo_chat_id", false)]
    public void Secret_setting_keys_are_detected(string key, bool secret) =>
        Assert.Equal(secret, SecretSettingKeys.IsSecret(key));

    [Fact]
    public void Settings_list_masks_secrets_and_ignores_mask_echo()
    {
        var dto = new ZKTecoADMS.Application.DTOs.SystemAdmin.AppSettingsDto(
            Guid.NewGuid(), "gemini_api_key", "AIzaSyREALKEY123456", null, "AI", "text", 0, false, null);
        var masked = SecretSettingKeys.MaskDto(dto);
        Assert.DoesNotContain("REALKEY", masked.Value);
        Assert.EndsWith("3456", masked.Value);
        Assert.True(SecretSettingKeys.IsMaskEcho("gemini_api_key", masked.Value));
        Assert.False(SecretSettingKeys.IsMaskEcho("gemini_api_key", "AIzaNEW"));
        Assert.False(SecretSettingKeys.IsMaskEcho("landing_hero_title", SecretSettingKeys.MaskPrefix));
        var enc = SecretSettingKeys.MaskDto(dto with { Key = "claude_api_key", Value = PlatformSecrets.Protect("sk-ant-x", Config, PlatformSecrets.PurposeClaude) });
        Assert.StartsWith(SecretSettingKeys.MaskPrefix, enc.Value);
        Assert.Equal("Tiêu đề", SecretSettingKeys.MaskDto(dto with { Key = "landing_hero_title", Value = "Tiêu đề" }).Value);
    }

    // ── Claude: khóa + model trong Super Admin ─────────────────────────

    [Theory]
    [InlineData("claude-opus-5-5", "claude-opus-5-5")]
    [InlineData("claude-sonnet-5-5", "claude-sonnet-5-5")]
    [InlineData("CLAUDE-HAIKU-5-5", "claude-haiku-5-5")]
    [InlineData("claude-fable-5-2", "claude-fable-5-2")]
    [InlineData("claude-3-opus", "claude-opus-5-5")]
    [InlineData(null, "claude-opus-5-5")]
    public void Claude_model_is_limited_to_supported_list(string? input, string expected) =>
        Assert.Equal(expected, ClaudeConfigLoader.NormalizeModel(input));

    [Fact]
    public async Task Claude_key_is_saved_encrypted_and_returned_masked()
    {
        var db = Db();
        var ctl = new SystemAiClaudeController(db, Config, NullLogger<SystemAiClaudeController>.Instance)
        {
            ControllerContext = new ControllerContext { HttpContext = new DefaultHttpContext() },
        };

        var bad = await ctl.Save(new SystemAiClaudeController.SaveDto("AIza-gemini", null, null, null, true), default);
        Assert.IsType<BadRequestObjectResult>(bad.Result);

        var saved = Json(await ctl.Save(new SystemAiClaudeController.SaveDto(
            "sk-ant-api03-SECRETVALUE-1234", null, "claude-fable-5-2", "high", true), default));
        var data = saved.GetProperty("Data");
        Assert.Equal("claude-fable-5-2", data.GetProperty("model").GetString());
        Assert.True(data.GetProperty("enabled").GetBoolean());
        Assert.DoesNotContain("SECRETVALUE", saved.GetRawText());
        Assert.Contains("claude-fable-5-2", data.GetProperty("models").EnumerateArray().Select(m => m.GetString()));

        var row = await db.AppSettings.SingleAsync(s => s.Key == ClaudeConfigLoader.KeyApiKey);
        Assert.StartsWith(PlatformSecrets.Prefix, row.Value);
        Assert.DoesNotContain("SECRETVALUE", row.Value);

        var cfg = await ClaudeConfigLoader.LoadPlatformAsync(db, Config);
        Assert.NotNull(cfg);
        Assert.Equal("sk-ant-api03-SECRETVALUE-1234", cfg!.ApiKey);
        Assert.Equal("claude-fable-5-2", cfg.Model);
        Assert.Equal("high", cfg.Effort);
        Assert.True(cfg.Usable);

        // Để trống khóa = giữ khóa cũ, chỉ đổi model
        await ctl.Save(new SystemAiClaudeController.SaveDto(null, null, "claude-haiku-5-5", null, null), default);
        cfg = await ClaudeConfigLoader.LoadPlatformAsync(db, Config);
        Assert.Equal("sk-ant-api03-SECRETVALUE-1234", cfg!.ApiKey);
        Assert.Equal("claude-haiku-5-5", cfg.Model);

        // Xóa khóa → tắt
        await ctl.Save(new SystemAiClaudeController.SaveDto(null, true, null, null, null), default);
        cfg = await ClaudeConfigLoader.LoadPlatformAsync(db, Config);
        Assert.False(cfg!.IsConfigured);
        Assert.False(cfg.Usable);
    }

    // ── Tin Zalo ───────────────────────────────────────────────────────

    [Fact]
    public void Message_lists_contact_details_in_vietnam_time()
    {
        var text = ContactZaloNotifier.BuildMessage(new ConsultationRequest
        {
            Name = "Nguyễn An", Phone = "0905 123 456", Company = "Cafe An", Province = "Đà Nẵng",
            InterestedPlan = "POS Cơ bản", Notes = "Gọi sau 5h chiều", Source = "SeoPos",
            CreatedAt = new DateTime(2026, 12, 19, 3, 5, 0, DateTimeKind.Utc),
        }, "sboxpos.com");
        foreach (var part in new[] { "Nguyễn An", "0905 123 456", "Cafe An", "Đà Nẵng", "POS Cơ bản", "Gọi sau 5h chiều",
                     "Trang sboxpos.com", "(sboxpos.com)", "10:05 19/12/2026" })
            Assert.Contains(part, text);
        Assert.True(text.Length <= ZaloBotClient.MaxTextLength);

        var longNote = ContactZaloNotifier.BuildMessage(new ConsultationRequest { Name = "A", Phone = "1", Notes = new string('x', 5000) });
        Assert.True(longNote.Length <= ZaloBotClient.MaxTextLength);
    }

    [Fact]
    public void Chat_ids_are_read_from_single_or_array_updates()
    {
        var one = ContactZaloNotifier.ParseChats(new FakeZalo().Updates.Result);
        var c = Assert.Single(one);
        Assert.Equal("c-123", c.ChatId);
        Assert.Equal("Chủ SBOX", c.Name);

        var many = ContactZaloNotifier.ParseChats(JsonDocument.Parse(
            """[{"message":{"chat":{"id":"a"},"text":"1"}},{"message":{"chat":{"id":"a"}}},{"message":{"chat":{"id":42}}},{"x":1}]""").RootElement);
        Assert.Equal(["a", "42"], many.Select(x => x.ChatId));
        Assert.Empty(ContactZaloNotifier.ParseChats(null));
    }

    [Fact]
    public async Task Notify_sends_only_when_enabled_with_token_and_chat()
    {
        var db = Db();
        var zalo = new FakeZalo();
        var n = Notifier(db, zalo);
        var lead = new ConsultationRequest { Name = "Lan", Phone = "0900000000", Source = "LandingPage" };

        Assert.Null(await n.NotifyAsync(lead, "sboxpos.com"));
        await n.SaveAsync(true, "tok-1", null, null, "sa", default);
        Assert.Null(await n.NotifyAsync(lead, "sboxpos.com")); // thiếu chat id
        await n.SaveAsync(null, null, "c-9", null, "sa", default);
        var ok = await n.NotifyAsync(lead, "sboxpos.com");
        Assert.True(ok!.Ok);
        var sent = Assert.Single(zalo.Sent);
        Assert.Equal(("tok-1", "c-9"), (sent.Token, sent.ChatId));
        Assert.Contains("Lan", sent.Text);

        // Token lưu mã hóa
        var row = await db.AppSettings.SingleAsync(s => s.Key == ContactZaloNotifier.KeyToken);
        Assert.StartsWith(PlatformSecrets.Prefix, row.Value);

        // Tắt → không gửi
        await n.SaveAsync(false, null, null, null, "sa", default);
        Assert.Null(await n.NotifyAsync(lead, null));
        Assert.Single(zalo.Sent);
    }

    [Fact]
    public async Task Notify_never_throws_when_zalo_fails()
    {
        var db = Db();
        var zalo = new FakeZalo { Throw = true };
        var n = Notifier(db, zalo);
        await n.SaveAsync(true, "tok", "c1", null, null, default);
        var res = await n.NotifyAsync(new ConsultationRequest { Name = "A", Phone = "0900000000" }, null);
        Assert.False(res!.Ok);

        zalo.Throw = false;
        zalo.SendResult = new ZaloBotResult(false, 401, "Unauthorized", null);
        Assert.False((await n.NotifyAsync(new ConsultationRequest { Name = "A", Phone = "0900000000" }, null))!.Ok);
    }

    [Fact]
    public async Task Public_form_saves_lead_and_pings_zalo()
    {
        var db = Db();
        var zalo = new FakeZalo();
        var n = Notifier(db, zalo);
        await n.SaveAsync(true, "tok", "c1", null, null, default);
        var http = new DefaultHttpContext();
        http.Request.Host = new HostString("sboxpos.com");
        var ctl = new PublicConsultationsController(db, NullLogger<PublicConsultationsController>.Instance, n)
        {
            ControllerContext = new ControllerContext { HttpContext = http },
        };

        var res = await ctl.Create(new PublicConsultationsController.CreateConsultationRequestDto(
            "Trần Bình", "0912 345 678", "Shop Bình", "Huế", "SBOX POS", "Cần máy in", null));
        Assert.IsType<OkObjectResult>(res.Result);
        Assert.Single(db.ConsultationRequests);
        var sent = Assert.Single(zalo.Sent);
        Assert.Contains("Trần Bình", sent.Text);
        Assert.Contains("0912 345 678", sent.Text);
        Assert.Contains("sboxpos.com", sent.Text);

        // Gửi lại trong 10 phút → 409, không nhắn lại
        var dup = await ctl.Create(new PublicConsultationsController.CreateConsultationRequestDto(
            "Trần Bình", "0912345678", null, null, null, null, null));
        Assert.IsType<ConflictObjectResult>(dup.Result);
        Assert.Single(zalo.Sent);

        // Zalo lỗi vẫn lưu liên hệ, khách vẫn nhận «thành công»
        zalo.Throw = true;
        var ok2 = await ctl.Create(new PublicConsultationsController.CreateConsultationRequestDto(
            "Lê Chi", "0987654321", null, null, null, null, null));
        Assert.IsType<OkObjectResult>(ok2.Result);
        Assert.Equal(2, await db.ConsultationRequests.CountAsync());
    }

    [Fact]
    public async Task Seo_lead_form_pings_zalo_once_per_new_lead()
    {
        var db = Db();
        var zalo = new FakeZalo();
        var n = Notifier(db, zalo);
        await n.SaveAsync(true, "tok", "c1", null, null, default);
        var services = new ServiceCollection().AddSingleton(n).BuildServiceProvider();
        var http = new DefaultHttpContext { RequestServices = services };
        http.Request.Host = new HostString("sboxpos.com");
        var ctl = new PublicSeoController(db) { ControllerContext = new ControllerContext { HttpContext = http } };

        var dto = new PublicSeoController.LeadDto("Phạm Dũng", "0905 111 222", "Quán Dũng", null, "POS Pro", null);
        Assert.IsType<OkObjectResult>(await ctl.Lead(dto));
        Assert.IsType<OkObjectResult>(await ctl.Lead(dto)); // trùng trong 10 phút: không ghi, không nhắn
        var sent = Assert.Single(zalo.Sent);
        Assert.Contains("Phạm Dũng", sent.Text);
        Assert.Contains("Trang sboxpos.com", sent.Text);
    }

    // ── Super Admin: token bot + chat id ───────────────────────────────

    [Fact]
    public async Task Admin_saves_token_after_getMe_detects_chat_and_sends_test()
    {
        var db = Db();
        var zalo = new FakeZalo();
        var http = new DefaultHttpContext();
        http.Request.Host = new HostString("sboxpos.com");
        var ctl = new SystemContactNotifyController(Notifier(db, zalo), zalo)
        {
            ControllerContext = new ControllerContext { HttpContext = http },
        };

        Assert.IsType<BadRequestObjectResult>((await ctl.Test(default)).Result);
        Assert.IsType<BadRequestObjectResult>((await ctl.Save(new("bad-token", null, null, true), default)).Result);

        var saved = Json(await ctl.Save(new("good-token", null, null, true), default));
        var d = saved.GetProperty("Data");
        Assert.True(d.GetProperty("hasToken").GetBoolean());
        Assert.False(d.GetProperty("ready").GetBoolean()); // chưa có chat id
        Assert.Equal("SBOX Báo khách", d.GetProperty("botName").GetString());
        Assert.DoesNotContain("good-token", saved.GetRawText());

        var detected = Json(await ctl.DetectChat(default));
        Assert.Equal("c-123", detected.GetProperty("Data").GetProperty("chats")[0].GetProperty("ChatId").GetString());

        var ready = Json(await ctl.Save(new(null, null, "c-123", null), default)).GetProperty("Data");
        Assert.True(ready.GetProperty("ready").GetBoolean());
        Assert.Equal("c-123", ready.GetProperty("chatId").GetString());

        var test = Json(await ctl.Test(default));
        Assert.True(test.GetProperty("IsSuccess").GetBoolean());
        var sent = Assert.Single(zalo.Sent);
        Assert.Equal(("good-token", "c-123"), (sent.Token, sent.ChatId));
        Assert.Contains("tin mẫu", sent.Text);

        // Xóa token → tắt, không gửi được nữa
        var removed = Json(await ctl.Save(new(null, true, null, null), default)).GetProperty("Data");
        Assert.False(removed.GetProperty("hasToken").GetBoolean());
        Assert.False(removed.GetProperty("enabled").GetBoolean());
    }

    [Fact]
    public async Task Detect_chat_explains_when_no_message_yet()
    {
        var db = Db();
        var zalo = new FakeZalo { Updates = new ZaloBotResult(false, 408, "timeout", null) };
        var n = Notifier(db, zalo);
        await n.SaveAsync(true, "tok", null, null, null, default);
        var ctl = new SystemContactNotifyController(n, zalo) { ControllerContext = new ControllerContext { HttpContext = new DefaultHttpContext() } };
        var r = Json(await ctl.DetectChat(default));
        Assert.False(r.GetProperty("IsSuccess").GetBoolean());
        Assert.Contains("nhắn bot", r.GetProperty("Message").GetString());
    }
}
