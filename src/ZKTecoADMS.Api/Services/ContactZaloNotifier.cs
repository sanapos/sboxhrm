using System.Text;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>Cấu hình «Nhận thông báo liên hệ tư vấn qua Zalo» (AppSettings dùng chung, StoreId = null).</summary>
public sealed class ContactZaloSettings
{
    public bool Enabled { get; set; }
    /// <summary>Token bot đã giải mã (không bao giờ trả nguyên văn qua API).</summary>
    public string Token { get; set; } = "";
    public string ChatId { get; set; } = "";
    public string? BotName { get; set; }
    public bool HasToken => !string.IsNullOrWhiteSpace(Token);
    public bool Usable => Enabled && HasToken && !string.IsNullOrWhiteSpace(ChatId);
}

/// <summary>
/// Khách để lại liên hệ tư vấn (trang sboxpos.com / sboxhrm.com, form trong app, tải tài liệu) → nhắn Zalo Bot cá nhân
/// của chủ hệ thống. Bot tạo ở Zalo Bot Platform (bot.zapps.me); chat id lấy bằng cách nhắn bot một tin rồi bấm
/// «Lấy chat id» (getUpdates). Gửi lỗi không làm hỏng việc lưu liên hệ — chỉ ghi log.
/// </summary>
public sealed class ContactZaloNotifier(
    ZKTecoDbContext db,
    IZaloBotClient zalo,
    IConfiguration configuration,
    ILogger<ContactZaloNotifier> logger,
    ContactNotifyQueue? queue = null)
{
    public const string KeyEnabled = "contact_zalo_enabled";
    public const string KeyToken = "contact_zalo_token";
    public const string KeyChatId = "contact_zalo_chat_id";
    public const string KeyBotName = "contact_zalo_bot_name";
    public static readonly string[] Keys = [KeyEnabled, KeyToken, KeyChatId, KeyBotName];

    /// <summary>Thời gian chờ Zalo tối đa cho một lần gửi.</summary>
    public static readonly TimeSpan SendTimeout = TimeSpan.FromSeconds(10);

    public async Task<ContactZaloSettings> LoadAsync(CancellationToken ct = default)
    {
        var rows = await db.AppSettings.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.StoreId == null && s.Deleted == null && Keys.Contains(s.Key))
            .ToListAsync(ct);
        var map = rows.GroupBy(s => s.Key)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(s => s.LastModified ?? s.CreatedAt).First().Value);
        return new ContactZaloSettings
        {
            Enabled = bool.TryParse(map.GetValueOrDefault(KeyEnabled), out var e) && e,
            Token = PlatformSecrets.Unprotect(map.GetValueOrDefault(KeyToken), configuration, PlatformSecrets.PurposeContactZalo) ?? "",
            ChatId = (map.GetValueOrDefault(KeyChatId) ?? "").Trim(),
            BotName = string.IsNullOrWhiteSpace(map.GetValueOrDefault(KeyBotName)) ? null : map[KeyBotName],
        };
    }

    /// <summary>Ghi các giá trị khác null (token truyền vào là bản rõ — tự mã hóa; chuỗi rỗng = xóa).</summary>
    public async Task SaveAsync(bool? enabled, string? token, string? chatId, string? botName, string? by, CancellationToken ct = default)
    {
        var values = new Dictionary<string, string?>
        {
            [KeyEnabled] = enabled?.ToString().ToLowerInvariant(),
            [KeyToken] = token == null ? null : token.Length == 0 ? "" : PlatformSecrets.Protect(token, configuration, PlatformSecrets.PurposeContactZalo),
            [KeyChatId] = chatId?.Trim(),
            [KeyBotName] = botName,
        };
        var existing = await db.AppSettings.IgnoreQueryFilters().AsTracking()
            .Where(s => s.StoreId == null && s.Deleted == null && Keys.Contains(s.Key))
            .ToListAsync(ct);
        var now = DateTime.UtcNow;
        foreach (var (k, value) in values)
        {
            if (value == null) continue;
            var row = existing.Where(s => s.Key == k).OrderByDescending(s => s.LastModified ?? s.CreatedAt).FirstOrDefault();
            if (row != null)
            {
                row.Value = value;
                row.LastModified = now;
                row.LastModifiedBy = by;
                continue;
            }
            db.AppSettings.Add(new AppSettings
            {
                Id = Guid.NewGuid(),
                Key = k,
                Value = value,
                Description = "Thông báo liên hệ tư vấn qua Zalo",
                Group = "Contact",
                DataType = "text",
                IsPublic = false,
                IsActive = true,
                StoreId = null,
                CreatedAt = now,
                CreatedBy = by,
            });
        }
        await db.SaveChangesAsync(ct);
    }

    static readonly Dictionary<string, string> SourceLabels = new(StringComparer.OrdinalIgnoreCase)
    {
        ["LandingPage"] = "Form trong app / trang giới thiệu",
        ["SeoPos"] = "Trang sboxpos.com",
        ["SeoHrm"] = "Trang sboxhrm.com",
        ["TaiLieu"] = "Tải tài liệu",
    };

    /// <summary>Nội dung tin Zalo (văn bản thuần, ≤ 2000 ký tự). <paramref name="added"/>: phần khách vừa bổ sung cho liên hệ đã báo.</summary>
    public static string BuildMessage(ConsultationRequest r, string? siteHost = null, IReadOnlyList<string>? added = null)
    {
        var sb = new StringBuilder();
        if (added != null)
        {
            sb.AppendLine("➕ Khách vừa cho biết thêm");
            sb.AppendLine($"👤 {r.Name}");
            sb.AppendLine($"📞 {r.Phone}");
            if (!string.IsNullOrWhiteSpace(r.Company)) sb.AppendLine($"🏪 {r.Company}");
            foreach (var line in added) sb.AppendLine($"📝 {line}");
            sb.Append($"🕒 {DateTime.UtcNow.AddHours(7):HH:mm dd/MM/yyyy}");
            return ZaloBotText.Truncate(sb.ToString(), ZaloBotClient.MaxTextLength);
        }
        var vn = r.CreatedAt == default ? DateTime.UtcNow.AddHours(7) : r.CreatedAt.AddHours(7);
        sb.AppendLine(r.Source == "TaiLieu" ? "📄 Khách tải tài liệu, để lại số" : "🔔 Khách cần tư vấn SBOX");
        sb.AppendLine($"👤 {r.Name}");
        sb.AppendLine($"📞 {r.Phone}");
        // Chạm là mở khung chat với khách (khách dùng Zalo bằng chính số này).
        if (LeadContact.Phone(r.Phone) is { } p && p[0] == '0') sb.AppendLine($"💬 https://zalo.me/{p}");
        if (!string.IsNullOrWhiteSpace(r.Company)) sb.AppendLine($"🏪 {r.Company}");
        if (!string.IsNullOrWhiteSpace(r.Province)) sb.AppendLine($"📍 {r.Province}");
        if (!string.IsNullOrWhiteSpace(r.InterestedPlan)) sb.AppendLine($"📦 Quan tâm: {r.InterestedPlan}");
        foreach (var line in (r.Notes ?? "").Split(NoteSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            // «Tải tài liệu: X» trùng với «Quan tâm: X» ngay phía trên.
            if (r.InterestedPlan is { Length: > 0 } plan && line.EndsWith(": " + plan, StringComparison.Ordinal)) continue;
            sb.AppendLine($"📝 {line}");
        }
        var source = SourceLabels.GetValueOrDefault(r.Source ?? "") ?? r.Source;
        sb.AppendLine($"🌐 Nguồn: {source}{(string.IsNullOrWhiteSpace(siteHost) ? "" : $" ({siteHost})")}");
        sb.Append($"🕒 {vn:HH:mm dd/MM/yyyy}");
        return ZaloBotText.Truncate(sb.ToString(), ZaloBotClient.MaxTextLength);
    }

    /// <summary>Các ý trong Notes ghi liền nhau; tin Zalo tách mỗi ý một dòng.</summary>
    public const string NoteSeparator = " · ";

    /// <summary>Báo một liên hệ mới, gửi ngay. Không ném lỗi: trả kết quả gửi (null = chưa bật / chưa cấu hình).</summary>
    public Task<ZaloBotResult?> NotifyAsync(ConsultationRequest r, string? siteHost, CancellationToken ct = default) =>
        SendAsync(BuildMessage(r, siteHost), ct);

    /// <summary>Báo liên hệ từ form công khai: xếp hàng để khách không phải chờ Zalo (không có hàng đợi thì gửi ngay).</summary>
    public async Task PostAsync(ConsultationRequest r, string? siteHost, IReadOnlyList<string>? added = null, CancellationToken ct = default)
    {
        var text = BuildMessage(r, siteHost, added);
        if (queue != null) queue.Enqueue(text);
        else await SendAsync(text, ct);
    }

    public async Task<ZaloBotResult?> SendAsync(string text, CancellationToken ct = default)
    {
        try
        {
            var s = await LoadAsync(ct);
            if (!s.Usable) return null;
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(SendTimeout);
            var res = await zalo.SendMessageAsync(s.Token, s.ChatId, text, cts.Token);
            if (!res.Ok) logger.LogWarning("Báo liên hệ tư vấn qua Zalo lỗi: {Error}", res.Error);
            return res;
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !ct.IsCancellationRequested)
        {
            logger.LogWarning(ex, "Báo liên hệ tư vấn qua Zalo lỗi");
            return new ZaloBotResult(false, null, UserErrorText.For(ex, "Chưa gửi được tin. Thử lại sau ít phút."), null);
        }
    }

    public sealed record ChatCandidate(string ChatId, string? Name, string? Text);

    /// <summary>Các cuộc trò chuyện vừa nhắn bot (getUpdates trả một sự kiện hoặc mảng sự kiện).</summary>
    public static List<ChatCandidate> ParseChats(JsonElement? result)
    {
        var list = new List<ChatCandidate>();
        if (result is not { } r) return list;
        IEnumerable<JsonElement> events = r.ValueKind switch
        {
            JsonValueKind.Array => r.EnumerateArray(),
            JsonValueKind.Object => [r],
            _ => [],
        };
        foreach (var ev in events)
        {
            if (ev.ValueKind != JsonValueKind.Object) continue;
            var msg = ev.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.Object ? m : ev;
            if (!msg.TryGetProperty("chat", out var chat) || chat.ValueKind != JsonValueKind.Object) continue;
            var id = chat.TryGetProperty("id", out var idEl)
                ? idEl.ValueKind == JsonValueKind.String ? idEl.GetString() : idEl.ValueKind == JsonValueKind.Number ? idEl.GetRawText() : null
                : null;
            if (string.IsNullOrWhiteSpace(id) || list.Any(c => c.ChatId == id)) continue;
            string? name = null;
            if (msg.TryGetProperty("from", out var from) && from.ValueKind == JsonValueKind.Object
                && from.TryGetProperty("display_name", out var dn) && dn.ValueKind == JsonValueKind.String)
                name = dn.GetString();
            var text = msg.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString() : null;
            list.Add(new ChatCandidate(id!, name, text));
        }
        return list;
    }
}
