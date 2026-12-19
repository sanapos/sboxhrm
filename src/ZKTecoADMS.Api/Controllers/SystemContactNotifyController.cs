using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Super Admin: nhận thông báo «khách cần tư vấn» qua Zalo Bot cá nhân. Token chỉ trả dạng che, lưu mã hóa.
/// </summary>
[ApiController]
[Authorize(Roles = nameof(Roles.SuperAdmin))]
[Route("api/system-admin/contact-notify")]
public class SystemContactNotifyController(ContactZaloNotifier notifier, IZaloBotClient zalo) : AuthenticatedControllerBase
{
    public sealed record SaveDto(string? BotToken, bool? RemoveToken, string? ChatId, bool? Enabled);

    static string? Str(JsonElement o, string name) =>
        o.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(v.GetString()) ? v.GetString() : null;

    static string MaskToken(string token) =>
        token.Length <= 10 ? new string('•', token.Length) : token[..6] + "…" + token[^4..];

    async Task<object> ViewAsync(CancellationToken ct)
    {
        var s = await notifier.LoadAsync(ct);
        return new
        {
            enabled = s.Enabled,
            hasToken = s.HasToken,
            token = s.HasToken ? MaskToken(s.Token) : "",
            chatId = s.ChatId,
            botName = s.BotName,
            ready = s.Usable,
        };
    }

    [HttpGet]
    public async Task<ActionResult<AppResponse<object>>> Get(CancellationToken ct) =>
        Ok(AppResponse<object>.Success(await ViewAsync(ct)));

    /// <summary>BotToken để trống = giữ token cũ; token mới được kiểm bằng getMe trước khi lưu.</summary>
    [HttpPut]
    public async Task<ActionResult<AppResponse<object>>> Save([FromBody] SaveDto dto, CancellationToken ct)
    {
        var token = dto.BotToken?.Trim();
        string? botName = null;
        if (dto.RemoveToken == true)
        {
            token = "";
            botName = "";
        }
        else if (!string.IsNullOrEmpty(token))
        {
            if (token.Any(char.IsWhiteSpace) || token.Contains('/'))
                return BadRequest(AppResponse<object>.Fail("Token bot không hợp lệ."));
            var me = await zalo.GetMeAsync(token, ct);
            if (!me.Ok)
                return BadRequest(AppResponse<object>.Fail("Zalo không nhận token này: " + me.Error));
            botName = me.Result is { ValueKind: JsonValueKind.Object } r ? Str(r, "account_name") ?? Str(r, "display_name") ?? "" : "";
        }
        else token = null;

        var chatId = dto.ChatId?.Trim();
        if (chatId is { Length: > 100 }) return BadRequest(AppResponse<object>.Fail("Chat id quá dài."));
        await notifier.SaveAsync(dto.RemoveToken == true ? false : dto.Enabled, token, chatId, botName, CurrentUserEmail, ct);
        return Ok(AppResponse<object>.Success(await ViewAsync(ct)));
    }

    /// <summary>
    /// Tìm chat id: chủ hệ thống nhắn bot một tin bất kỳ trong Zalo rồi bấm nút này (getUpdates, chờ tối đa 8 giây).
    /// Bot đã đặt webhook thì getUpdates không chạy.
    /// </summary>
    [HttpPost("detect-chat")]
    public async Task<ActionResult<AppResponse<object>>> DetectChat(CancellationToken ct)
    {
        var s = await notifier.LoadAsync(ct);
        if (!s.HasToken) return BadRequest(AppResponse<object>.Fail("Chưa lưu token bot."));
        var res = await zalo.GetUpdatesAsync(s.Token, 8, ct);
        if (!res.Ok)
            return Ok(AppResponse<object>.Fail(res.ErrorCode == 408
                ? "Chưa thấy tin nào — mở Zalo, nhắn bot một tin rồi bấm lại."
                : "Không đọc được tin của bot: " + res.Error + " (bot đang đặt webhook thì không lấy được chat id theo cách này)."));
        var chats = ContactZaloNotifier.ParseChats(res.Result);
        if (chats.Count == 0)
            return Ok(AppResponse<object>.Fail("Chưa thấy tin nào — mở Zalo, nhắn bot một tin rồi bấm lại."));
        return Ok(AppResponse<object>.Success(new { chats }));
    }

    /// <summary>Gửi một tin mẫu tới chat id đã lưu (không cần bật).</summary>
    [HttpPost("test")]
    public async Task<ActionResult<AppResponse<object>>> Test(CancellationToken ct)
    {
        var s = await notifier.LoadAsync(ct);
        if (!s.HasToken) return BadRequest(AppResponse<object>.Fail("Chưa lưu token bot."));
        if (string.IsNullOrWhiteSpace(s.ChatId)) return BadRequest(AppResponse<object>.Fail("Chưa có chat id."));
        var sample = new ConsultationRequest
        {
            Name = "Khách thử (tin mẫu)",
            Phone = "0900 000 000",
            Company = "Quán cà phê mẫu",
            InterestedPlan = "SBOX POS",
            Notes = "Đây là tin thử từ Super Admin — liên hệ thật sẽ trông như thế này.",
            Source = "SeoPos",
            CreatedAt = DateTime.UtcNow,
        };
        var res = await zalo.SendMessageAsync(s.Token, s.ChatId, ContactZaloNotifier.BuildMessage(sample, Request.Host.Host), ct);
        return Ok(res.Ok
            ? AppResponse<object>.Success(new { ok = true })
            : AppResponse<object>.Fail("Zalo báo lỗi: " + res.Error));
    }
}
