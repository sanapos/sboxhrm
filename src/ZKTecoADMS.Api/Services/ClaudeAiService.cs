using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Anthropic;
using Anthropic.Exceptions;
using Anthropic.Helpers;
using Anthropic.Models.Messages;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cấu hình Claude (Anthropic) dùng chung toàn hệ thống — AppSettings StoreId = null, Super Admin nhập ở
/// Quản trị hệ thống › AI. Bật «Dùng Claude» thì mọi tính năng AI đang chạy bằng khóa chung (trợ lý, đọc ảnh menu,
/// đọc hóa đơn, soạn mẫu in…) chuyển sang Claude; Claude lỗi thì tự quay về Gemini. Cửa hàng tự nhập khóa Gemini
/// riêng vẫn dùng khóa của mình.
/// </summary>
public sealed class ClaudeConfig
{
    public const string DefaultModel = "claude-opus-5-5";

    public string ApiKey { get; set; } = "";
    public string Model { get; set; } = DefaultModel;
    /// <summary>low | medium | high — độ kỹ khi suy nghĩ (chat nhanh: medium).</summary>
    public string Effort { get; set; } = "medium";
    public bool Enabled { get; set; }
    public bool IsConfigured => !string.IsNullOrWhiteSpace(ApiKey);
    public bool Usable => Enabled && IsConfigured;
}

public static class ClaudeConfigLoader
{
    public const string KeyApiKey = "claude_api_key";
    public const string KeyModel = "claude_model";
    public const string KeyEffort = "claude_effort";
    public const string KeyEnabled = "claude_enabled";
    public static readonly string[] Keys = [KeyApiKey, KeyModel, KeyEffort, KeyEnabled];
    public static readonly string[] Efforts = ["low", "medium", "high"];

    /// <summary>
    /// Model cho Super Admin chọn. Opus 5.5 vẫn là mặc định (đổi model là việc của Super Admin); 5.6 là bản mới cùng giá,
    /// Fable 5.2 mạnh nhất và giá cao nhất.
    /// </summary>
    public static readonly string[] Models =
        ["claude-opus-5-6", "claude-opus-5-5", "claude-sonnet-5-6", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"];

    /// <param name="config">Cấu hình máy chủ để giải mã khóa (khóa lưu dạng mã hóa <see cref="PlatformSecrets"/>).</param>
    public static async Task<ClaudeConfig?> LoadPlatformAsync(ZKTecoDbContext db, IConfiguration? config, CancellationToken ct = default)
    {
        List<Domain.Entities.AppSettings> rows;
        try
        {
            rows = await db.AppSettings.IgnoreQueryFilters().AsNoTracking()
                .Where(s => s.StoreId == null && s.Deleted == null && Keys.Contains(s.Key))
                .ToListAsync(ct);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            return null;
        }
        if (rows.Count == 0) return null;
        var map = rows.GroupBy(s => s.Key)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(s => s.LastModified ?? s.CreatedAt).First().Value);
        return new ClaudeConfig
        {
            ApiKey = (PlatformSecrets.Unprotect(map.GetValueOrDefault(KeyApiKey), config, PlatformSecrets.PurposeClaude) ?? "").Trim(),
            Model = NormalizeModel(map.GetValueOrDefault(KeyModel)),
            Effort = NormalizeEffort(map.GetValueOrDefault(KeyEffort)),
            Enabled = bool.TryParse(map.GetValueOrDefault(KeyEnabled), out var e) && e,
        };
    }

    /// <summary>Model ngoài danh sách (gõ tay, model cũ đã ngừng) → Opus 5.5.</summary>
    public static string NormalizeModel(string? model) =>
        Models.FirstOrDefault(m => string.Equals(m, model?.Trim(), StringComparison.OrdinalIgnoreCase)) ?? ClaudeConfig.DefaultModel;

    public static string NormalizeEffort(string? effort) =>
        Efforts.Contains(effort?.Trim().ToLowerInvariant()) ? effort!.Trim().ToLowerInvariant() : "medium";
}

/// <summary>Yêu cầu Claude không làm được (âm thanh, chuyển giọng nói) — nơi gọi chuyển sang Gemini.</summary>
public sealed class ClaudeNotSupportedException(string message) : Exception(message);

/// <summary>
/// Đổi thân request kiểu Gemini (systemInstruction / contents / tools.functionDeclarations / inlineData) sang
/// Messages API của Claude và đổi kết quả về dạng <c>candidates[0].content</c> của Gemini, để trợ lý, đọc ảnh menu,
/// đọc hóa đơn… chạy được bằng Claude mà không phải viết lại từng tính năng.
/// Lượt của Claude được giữ nguyên trong part <c>claude_blocks</c> (suy nghĩ + tool_use kèm id) và gửi lại y hệt ở
/// vòng sau — Claude cần thấy lại đúng khối suy nghĩ của nó khi đang gọi công cụ.
/// </summary>
public static class ClaudeGeminiBridge
{
    public const string BlocksPart = "claude_blocks";
    /// <summary>Giữ nguyên chữ tiếng Việt: mỗi ký tự có dấu viết thành \u1EXX tốn gấp mấy lần token.</summary>
    static readonly JsonSerializerOptions CompactJson = new() { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
    const int MinMaxTokens = 4096;
    const int MaxMaxTokens = 20000;

    public static JsonObject ToClaudeBody(JsonNode geminiBody, string model, string effort, bool jsonOnly = false)
    {
        var body = new JsonObject { ["model"] = model };

        var system = new List<string>();
        if (geminiBody["systemInstruction"]?["parts"] is JsonArray sysParts)
            foreach (var p in sysParts)
                if (p?["text"]?.GetValue<string>()?.Trim() is { Length: > 0 } t) system.Add(t);
        var gen = geminiBody["generationConfig"];
        if (jsonOnly || gen?["responseMimeType"]?.GetValue<string>() == "application/json")
        {
            const string onlyJson = "ĐỊNH DẠNG: chỉ trả về MỘT đối tượng JSON hợp lệ, không markdown, không ``` , không lời dẫn trước / sau.";
            if (system.Count == 0) system.Add(onlyJson);
            else system[^1] += "\n\n" + onlyJson;
        }

        var requested = gen?["maxOutputTokens"] is JsonValue mv && mv.TryGetValue<int>(out var mt) ? mt : 2048;
        // Phần suy nghĩ tính chung vào max_tokens → chừa thêm chỗ để câu trả lời không bị cắt.
        body["max_tokens"] = Math.Clamp(requested + 4000, MinMaxTokens, MaxMaxTokens);
        body["output_config"] = new JsonObject { ["effort"] = effort };

        body["messages"] = ToMessages(geminiBody["contents"] as JsonArray);

        var tools = new JsonArray();
        if (geminiBody["tools"] is JsonArray ts)
            foreach (var t in ts)
                if (t?["functionDeclarations"] is JsonArray decls)
                    foreach (var d in decls)
                    {
                        if (d?["name"]?.GetValue<string>() is not { Length: > 0 } name) continue;
                        var schema = d["parameters"] is JsonObject ps ? ConvertSchema(ps) : new JsonObject();
                        schema["type"] = "object";
                        schema["properties"] ??= new JsonObject();
                        var tool = new JsonObject { ["name"] = name, ["input_schema"] = schema };
                        if (d["description"]?.GetValue<string>() is { Length: > 0 } desc) tool["description"] = desc;
                        tools.Add(tool);
                    }
        if (tools.Count > 0) body["tools"] = tools;

        // Bộ nhớ đệm: Claude tính tiền phần đầu lặp lại chỉ bằng một phần nhỏ, miễn là phần đó giống hệt từng ký tự. Thứ tự là
        // công cụ → system → hội thoại, nên đặt mốc ở (1) khối system ổn định đầu tiên: dùng lại giữa các câu hỏi / người hỏi,
        // (2) khối cuối cùng của hội thoại: vòng gọi công cụ kế tiếp chỉ trả tiền phần mới. Chỉ một khối và không có công cụ
        // (soạn bài, đọc một ảnh) thì không đặt — ghi đệm đắt hơn 25% mà không ai đọc lại.
        if (system.Count == 1 && tools.Count == 0) body["system"] = system[0];
        else if (system.Count > 0)
        {
            var blocks = new JsonArray();
            foreach (var t in system) blocks.Add(new JsonObject { ["type"] = "text", ["text"] = t });
            blocks[0]!["cache_control"] = CacheMark();
            body["system"] = blocks;
        }
        if (tools.Count > 0 && body["messages"] is JsonArray { Count: > 0 } ms && ms[^1]?["content"] is JsonArray { Count: > 0 } last
            && last[^1] is JsonObject lastBlock && lastBlock["type"]?.GetValue<string>() is "text" or "tool_result" or "image" or "document")
            lastBlock["cache_control"] = CacheMark();
        return body;
    }

    static JsonObject CacheMark() => new() { ["type"] = "ephemeral" };

    /// <summary>
    /// Thân request đã chạy một phần bằng Claude → gửi được cho Gemini (Claude hỏng giữa lúc đang gọi công cụ): bỏ part
    /// <c>claude_blocks</c> (Google báo 400 «Unknown name»), bỏ id lời gọi của Claude, và gắn chữ ký suy nghĩ thay thế mà Google quy
    /// định cho lịch sử chuyển từ model khác (Gemini 3 từ chối functionCall thiếu chữ ký).
    /// </summary>
    public static object ForGemini(object requestBody)
    {
        if ((requestBody as JsonNode ?? JsonSerializer.SerializeToNode(requestBody)) is not JsonObject body
            || body["contents"] is not JsonArray contents) return requestBody;
        var touched = false;
        foreach (var parts in contents.OfType<JsonObject>().Select(c => c["parts"]).OfType<JsonArray>())
        {
            var mine = parts.OfType<JsonObject>().Where(p => p.ContainsKey(BlocksPart)).ToList();
            if (mine.Count == 0) continue;
            touched = true;
            foreach (var p in mine) parts.Remove(p);
            foreach (var p in parts.OfType<JsonObject>().Where(p => p["functionCall"] is JsonObject))
            {
                ((JsonObject)p["functionCall"]!).Remove("id");
                p["thoughtSignature"] = "skip_thought_signature_validator";
            }
            if (parts.Count == 0) parts.Add(new JsonObject { ["text"] = "(đang tra cứu)" });
        }
        return touched ? body : requestBody;
    }

    static JsonArray ToMessages(JsonArray? contents)
    {
        var messages = new JsonArray();
        var pendingIds = new Queue<(string Name, string Id)>();
        var seq = 0;
        foreach (var c in contents ?? [])
        {
            if (c is not JsonObject co) continue;
            var assistant = co["role"]?.GetValue<string>() == "model";
            var blocks = new JsonArray();
            var parts = co["parts"] as JsonArray ?? [];
            var raw = parts.OfType<JsonObject>().FirstOrDefault(p => p[BlocksPart] is JsonArray);
            if (assistant && raw != null)
            {
                pendingIds.Clear();
                foreach (var b in (JsonArray)raw[BlocksPart]!)
                {
                    if (b == null) continue;
                    blocks.Add(b.DeepClone());
                    if (b["type"]?.GetValue<string>() == "tool_use")
                        pendingIds.Enqueue((b["name"]?.GetValue<string>() ?? "", b["id"]?.GetValue<string>() ?? ""));
                }
            }
            else
            {
                if (assistant) pendingIds.Clear();
                foreach (var p in parts.OfType<JsonObject>())
                {
                    if (p["thought"] is JsonValue tv && tv.TryGetValue<bool>(out var th) && th) continue;
                    if (p["functionCall"] is JsonObject fc && assistant)
                    {
                        var name = fc["name"]?.GetValue<string>() ?? "";
                        var id = fc["id"]?.GetValue<string>() is { Length: > 0 } fid ? fid : $"toolu_sbox_{++seq}";
                        pendingIds.Enqueue((name, id));
                        blocks.Add(new JsonObject
                        {
                            ["type"] = "tool_use", ["id"] = id, ["name"] = name,
                            ["input"] = fc["args"] is JsonObject args ? args.DeepClone() : new JsonObject(),
                        });
                        continue;
                    }
                    if (p["functionResponse"] is JsonObject fr && !assistant)
                    {
                        var name = fr["name"]?.GetValue<string>() ?? "";
                        var id = pendingIds.Count > 0 ? pendingIds.Dequeue().Id : $"toolu_sbox_{++seq}";
                        var block = new JsonObject
                        {
                            ["type"] = "tool_result", ["tool_use_id"] = id,
                            ["content"] = (fr["response"] ?? new JsonObject()).ToJsonString(CompactJson),
                        };
                        // Báo rõ công cụ lỗi để Claude sửa tham số / nói lại với người dùng, không coi câu lỗi là số liệu.
                        if (fr["response"] is JsonObject ro && ro["error"] != null) block["is_error"] = true;
                        blocks.Add(block);
                        continue;
                    }
                    if (p["inlineData"] is JsonObject inline)
                    {
                        if (InlineBlock(inline) is { } ib) blocks.Add(ib);
                        continue;
                    }
                    if (p["text"]?.GetValue<string>() is { Length: > 0 } text && text.Trim().Length > 0)
                        blocks.Add(new JsonObject { ["type"] = "text", ["text"] = text });
                }
            }
            if (blocks.Count == 0) continue;
            var role = assistant ? "assistant" : "user";
            // Hai lượt liền nhau cùng vai: gộp (Claude cũng tự gộp, gộp sẵn cho chắc thứ tự tool_result đứng đầu).
            if (messages.Count > 0 && messages[^1]!["role"]!.GetValue<string>() == role)
            {
                var prev = (JsonArray)messages[^1]!["content"]!;
                foreach (var b in blocks.ToList())
                {
                    blocks.Remove(b);
                    prev.Add(b);
                }
                continue;
            }
            messages.Add(new JsonObject { ["role"] = role, ["content"] = blocks });
        }
        // Claude bắt đầu bằng lượt người dùng.
        if (messages.Count == 0 || messages[0]!["role"]!.GetValue<string>() != "user")
            messages.Insert(0, new JsonObject
            {
                ["role"] = "user",
                ["content"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = "(tiếp tục)" }),
            });
        return messages;
    }

    static JsonObject? InlineBlock(JsonObject inline)
    {
        var mime = (inline["mimeType"]?.GetValue<string>() ?? "").ToLowerInvariant();
        var data = inline["data"]?.GetValue<string>() ?? "";
        if (data.Length == 0) return null;
        if (mime.StartsWith("audio/") || mime.StartsWith("video/"))
            throw new ClaudeNotSupportedException("Claude không đọc được âm thanh / video.");
        if (mime is "image/jpeg" or "image/png" or "image/gif" or "image/webp")
            return new JsonObject
            {
                ["type"] = "image",
                ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = mime, ["data"] = data },
            };
        if (mime == "application/pdf")
            return new JsonObject
            {
                ["type"] = "document",
                ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = "application/pdf", ["data"] = data },
            };
        if (mime.StartsWith("text/") || mime is "application/json" or "text/csv")
        {
            string text;
            try { text = Encoding.UTF8.GetString(Convert.FromBase64String(data)); }
            catch (FormatException) { return null; }
            return new JsonObject { ["type"] = "text", ["text"] = text };
        }
        if (mime.StartsWith("image/"))
            throw new ClaudeNotSupportedException($"Claude không đọc được ảnh dạng {mime}.");
        throw new ClaudeNotSupportedException($"Claude không đọc được tệp {mime}.");
    }

    /// <summary>Schema kiểu Gemini (OBJECT / STRING…, nullable) → JSON Schema chữ thường.</summary>
    public static JsonObject ConvertSchema(JsonObject schema)
    {
        var o = new JsonObject();
        foreach (var (k, v) in schema)
        {
            if (k == "nullable" || v == null) continue;
            if (k == "type" && v is JsonValue tv && tv.TryGetValue<string>(out var ts))
            {
                o["type"] = ts.ToLowerInvariant();
                continue;
            }
            if (k == "properties" && v is JsonObject props)
            {
                var np = new JsonObject();
                foreach (var (pk, pv) in props)
                    np[pk] = pv is JsonObject pvo ? ConvertSchema(pvo) : pv?.DeepClone();
                o["properties"] = np;
                continue;
            }
            if (k == "items" && v is JsonObject items)
            {
                o["items"] = ConvertSchema(items);
                continue;
            }
            o[k] = v.DeepClone();
        }
        return o;
    }

    /// <summary>Nội dung trả về của Claude → <c>{ role: "model", parts: [...] }</c> như Gemini.</summary>
    public static JsonObject ToGeminiContent(JsonArray claudeContent)
    {
        var parts = new JsonArray();
        var text = new StringBuilder();
        foreach (var b in claudeContent)
            if (b?["type"]?.GetValue<string>() == "text")
                text.Append(b["text"]?.GetValue<string>() ?? "");
        if (text.Length > 0) parts.Add(new JsonObject { ["text"] = text.ToString() });
        foreach (var b in claudeContent)
            if (b?["type"]?.GetValue<string>() == "tool_use")
                parts.Add(new JsonObject
                {
                    ["functionCall"] = new JsonObject
                    {
                        ["name"] = b["name"]?.GetValue<string>() ?? "",
                        ["args"] = b["input"]?.DeepClone() ?? new JsonObject(),
                        ["id"] = b["id"]?.GetValue<string>() ?? "",
                    },
                });
        parts.Add(new JsonObject { [BlocksPart] = claudeContent.DeepClone() });
        return new JsonObject { ["role"] = "model", ["parts"] = parts };
    }

    /// <summary>Bỏ ``` json … ``` và chữ thừa quanh đối tượng JSON.</summary>
    public static string StripJsonFence(string text)
    {
        var t = text.Trim();
        if (t.StartsWith("```"))
        {
            var nl = t.IndexOf('\n');
            t = nl > 0 ? t[(nl + 1)..] : t.TrimStart('`');
            if (t.EndsWith("```")) t = t[..^3];
            t = t.Trim();
        }
        var open = t.IndexOfAny(['{', '[']);
        if (open > 0) t = t[open..];
        var close = Math.Max(t.LastIndexOf('}'), t.LastIndexOf(']'));
        if (close >= 0 && close < t.Length - 1) t = t[..(close + 1)];
        return t;
    }
}

/// <summary>
/// Claude vừa lỗi thì cho nghỉ một lúc: có Gemini đỡ thì câu sau đi thẳng Gemini, khỏi bắt từng người chờ lại lỗi cũ (khóa hết tiền,
/// Claude quá tải). Theo từng khóa + model — đổi cấu hình là thử lại ngay.
/// </summary>
public static class ClaudeBreaker
{
    static readonly ConcurrentDictionary<string, DateTime> Until = new();

    static string Key(ClaudeConfig c) => c.Model + "#" + c.ApiKey;

    /// <summary>Nghỉ bao lâu theo lỗi; null = lỗi của riêng câu này (nội dung, tệp), câu sau vẫn gọi Claude.</summary>
    public static TimeSpan? RestFor(Exception ex) => ex switch
    {
        // Khóa sai / bị thu hồi / hết tiền / không có quyền dùng model: chờ người sửa cấu hình.
        AiApiException { StatusCode: 401 or 402 or 403 or 404 } => TimeSpan.FromMinutes(10),
        AiApiException { StatusCode: 429 } a => a.RetryAfter is { } r && r > TimeSpan.Zero && r < TimeSpan.FromMinutes(10) ? r : TimeSpan.FromMinutes(1),
        AiApiException { StatusCode: 500 or 502 or 503 or 504 or 529 } => TimeSpan.FromMinutes(1),
        _ => null,
    };

    public static void Note(ClaudeConfig c, Exception ex)
    {
        if (RestFor(ex) is { } rest) Until[Key(c)] = DateTime.UtcNow + rest;
    }

    public static bool Resting(ClaudeConfig c) => Until.TryGetValue(Key(c), out var t) && t > DateTime.UtcNow;

    public static void Clear() => Until.Clear();
}

/// <summary>Gọi Claude qua SDK chính thức của Anthropic, cùng giao diện với Gemini.</summary>
/// <param name="limit">
/// Hạn chờ một câu trả lời trọn vẹn (không stream), tính cả lần SDK tự gọi lại. nginx cắt /api/ ở 60 giây nên có Gemini đỡ thì phải
/// bỏ Claude sớm hơn nhiều để Gemini còn kịp trả lời.
/// </param>
public sealed class ClaudeAiService(ClaudeConfig config, ILogger logger, TimeSpan? limit = null) : IGeminiAiService
{
    /// <summary>Hạn chờ khi còn Gemini đỡ phía sau / khi chỉ có Claude.</summary>
    public static readonly TimeSpan LimitWithSpare = TimeSpan.FromSeconds(30), LimitAlone = TimeSpan.FromSeconds(55);

    /// <summary>Đang stream mà im quá khoảng này là đứt (Claude vẫn gửi nhịp giữ kết nối cả lúc đang suy nghĩ).</summary>
    static readonly TimeSpan StreamIdle = TimeSpan.FromSeconds(25);

    /// <summary>
    /// Mỗi khóa một client dùng chung: client giữ sẵn kết nối tới Claude. Trước đây mỗi yêu cầu tạo client mới nên câu nào cũng phải
    /// bắt tay TLS lại từ đầu và cổng mạng cũ nằm chờ đóng.
    /// </summary>
    static readonly ConcurrentDictionary<string, AnthropicClient> Clients = new();

    readonly AnthropicClient _client = Clients.GetOrAdd(config.ApiKey, k => new AnthropicClient
    {
        ApiKey = k, MaxRetries = 1, Timeout = LimitAlone, StreamIdleTimeout = StreamIdle,
    });

    readonly TimeSpan _limit = limit ?? LimitAlone;

    /// <summary>Báo số token sau mỗi câu trả lời — lớp bọc theo cửa hàng gắn vào để ghi nhật ký (như Gemini).</summary>
    public Action<GeminiUsage>? UsageRecorded { get; set; }

    public ClaudeConfig Config => config;
    public bool IsConfigured => config.IsConfigured;
    public bool IsEnabled => config.Enabled;
    public void UpdateConfig(string? apiKey, string? model = null, int? maxTokens = null, double? temperature = null, bool? enabled = null) { }
    public GeminiConfig GetCurrentConfig() => new() { ApiKey = config.ApiKey, ApiKeys = [config.ApiKey], Model = config.Model, IsPlatform = true, Enabled = config.Enabled };

    public async Task<JsonElement> GenerateContentRawAsync(object requestBody, CancellationToken cancellationToken = default, string? model = null)
    {
        var node = requestBody as JsonNode ?? JsonSerializer.SerializeToNode(requestBody)
            ?? throw new ArgumentException("Thân request trống");
        var content = await CallAsync(ClaudeGeminiBridge.ToClaudeBody(node, config.Model, config.Effort), cancellationToken);
        using var doc = JsonDocument.Parse(ClaudeGeminiBridge.ToGeminiContent(content).ToJsonString());
        return doc.RootElement.Clone();
    }

    async Task<JsonArray> CallAsync(JsonObject body, CancellationToken ct)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(_limit);
        Message message;
        try
        {
            message = await _client.Messages.Create(Params(body), deadline.Token);
        }
        catch (Exception ex) when (Translate(ex, ct) is { } known)
        {
            throw known;
        }
        NoteUsage(message);
        return Finish(message);
    }

    /// <summary>
    /// Trả dần: từng đoạn chữ thành <c>{ parts: [{ text }] }</c>, cuối cùng là các lời gọi công cụ kèm nguyên khối nội dung của
    /// Claude (khối suy nghĩ phải gửi lại đúng như đã nhận ở vòng sau). SDK tự ghép lại câu trả lời đầy đủ.
    /// </summary>
    public async IAsyncEnumerable<JsonElement> StreamGenerateContentRawAsync(object requestBody,
        [EnumeratorCancellation] CancellationToken cancellationToken = default, string? model = null)
    {
        var node = requestBody as JsonNode ?? JsonSerializer.SerializeToNode(requestBody)
            ?? throw new ArgumentException("Thân request trống");
        var parameters = Params(ClaudeGeminiBridge.ToClaudeBody(node, config.Model, config.Effort));
        var whole = new MessageContentAggregator();
        // Claude chưa gửi gì trong hạn chờ thì bỏ để còn kịp gọi Gemini; đã bắt đầu trả lời thì chỉ canh quãng im (StreamIdle).
        using var opening = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        opening.CancelAfter(_limit);
        await using var events = _client.Messages.CreateStreaming(parameters, opening.Token).CollectAsync(whole)
            .GetAsyncEnumerator(opening.Token);
        while (true)
        {
            string? piece = null;
            try
            {
                if (!await events.MoveNextAsync()) break;
                opening.CancelAfter(Timeout.InfiniteTimeSpan);
                if (events.Current.TryPickContentBlockDelta(out var delta) && delta.Delta.TryPickText(out var text)) piece = text.Text;
            }
            catch (Exception ex) when (Translate(ex, cancellationToken) is { } known)
            {
                throw known;
            }
            if (!string.IsNullOrEmpty(piece)) yield return Element(new JsonObject { ["parts"] = new JsonArray(new JsonObject { ["text"] = piece }) });
        }
        Message message;
        try
        {
            message = whole.Message();
        }
        catch (Exception ex) when (ex is AnthropicException or InvalidOperationException)
        {
            // Luồng đóng trước khi Claude báo xong — chữ đã nhận chưa phải câu trả lời trọn vẹn.
            logger.LogWarning(ex, "Claude stream ended before the message was complete");
            throw new AiApiException("Claude trả lời dở dang. Thử lại sau ít phút.", 502);
        }
        NoteUsage(message);
        var parts = ClaudeGeminiBridge.ToGeminiContent(Finish(message))["parts"]!.AsArray();
        // Chữ đã gửi dần ở trên; phần còn lại là lời gọi công cụ + khối gốc.
        foreach (var p in parts.Where(p => p?["text"] != null).ToList()) parts.Remove(p);
        yield return Element(new JsonObject { ["role"] = "model", ["parts"] = parts.DeepClone() });
    }

    static JsonElement Element(JsonNode node) => JsonSerializer.SerializeToElement(node);

    static MessageCreateParams Params(JsonObject body)
    {
        var raw = new Dictionary<string, JsonElement>();
        foreach (var (k, v) in body)
            raw[k] = JsonSerializer.SerializeToElement(v);
        return MessageCreateParams.FromRawUnchecked(
            new Dictionary<string, JsonElement>(), new Dictionary<string, JsonElement>(), raw);
    }

    /// <summary>Lỗi của SDK / mạng / hết giờ → lỗi AI thường để lớp trên biết nên đổi sang Gemini và cho Claude nghỉ bao lâu.</summary>
    AiApiException? Translate(Exception ex, CancellationToken ct)
    {
        switch (ex)
        {
            case OperationCanceledException or TimeoutException when !ct.IsCancellationRequested:
                return new AiApiException($"Claude trả lời quá lâu (quá {_limit.TotalSeconds:0} giây).", 504);
            case AnthropicRateLimitException:
                return new AiApiException("Claude đang giới hạn lượt gọi: " + ex.Message, 429);
            case AnthropicApiException api:
                logger.LogWarning(ex, "Claude API error");
                // «credit balance is too low» trả 400 nhưng là chuyện của tài khoản, không phải của câu hỏi.
                var status = (int)api.StatusCode;
                if (status == 400 && ex.Message.Contains("credit balance", StringComparison.OrdinalIgnoreCase)) status = 402;
                return new AiApiException("Claude báo lỗi: " + ex.Message, status);
            case AnthropicException or HttpRequestException or IOException:
                logger.LogWarning(ex, "Claude connection error");
                return new AiApiException("Không nối được tới Claude: " + ex.Message, 502);
            default:
                return null;
        }
    }

    /// <summary>
    /// Chỉ nhận câu trả lời Claude báo là đã xong. Bị cắt giữa lúc gọi công cụ thì tham số có thể thiếu → coi là lỗi, KHÔNG chạy công cụ.
    /// </summary>
    static JsonArray Finish(Message message)
    {
        var stop = message.RawData.TryGetValue("stop_reason", out var sr) && sr.ValueKind == JsonValueKind.String ? sr.GetString() : null;
        var content = message.RawData.TryGetValue("content", out var ce)
            ? JsonNode.Parse(ce.GetRawText()) as JsonArray ?? []
            : [];
        switch (stop)
        {
            case "end_turn" or "tool_use" or "stop_sequence":
                return content;
            case "refusal":
                throw new AiApiException("Claude từ chối yêu cầu này.", 422);
            case "max_tokens" when !content.Any(b => b?["type"]?.GetValue<string>() == "tool_use"):
                var partial = string.Concat(content.Where(b => b?["type"]?.GetValue<string>() == "text").Select(b => b!["text"]!.GetValue<string>()));
                throw new AiOutputTruncatedException("Câu trả lời của Claude bị cắt do quá dài.", partial);
            default:
                throw new AiApiException($"Claude dừng giữa chừng ({stop ?? "không rõ lý do"}).", 422);
        }
    }

    /// <summary>Token của lời gọi: Claude tách phần đọc từ bộ nhớ đệm / phần ghi đệm ra khỏi input_tokens nên phải cộng lại.</summary>
    void NoteUsage(Message message)
    {
        if (UsageRecorded is not { } record) return;
        try
        {
            if (!message.RawData.TryGetValue("usage", out var u) || u.ValueKind != JsonValueKind.Object) return;
            record(UsageOf(u, message.RawData.TryGetValue("model", out var m) && m.ValueKind == JsonValueKind.String ? m.GetString()! : config.Model));
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Không ghi được token Claude");
        }
    }

    internal static GeminiUsage UsageOf(JsonElement usage, string model)
    {
        static int I(JsonElement o, string k) =>
            o.ValueKind == JsonValueKind.Object && o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out var i) ? i : 0;
        var cached = I(usage, "cache_read_input_tokens");
        var prompt = I(usage, "input_tokens") + I(usage, "cache_creation_input_tokens") + cached;
        var output = I(usage, "output_tokens");
        var thought = usage.TryGetProperty("output_tokens_details", out var d) ? Math.Min(output, I(d, "thinking_tokens")) : 0;
        return new GeminiUsage(model, prompt, output - thought, thought, prompt + output, cached);
    }

    static string TextOf(JsonElement geminiContent) =>
        geminiContent.TryGetProperty("parts", out var ps) && ps.ValueKind == JsonValueKind.Array
            ? string.Concat(ps.EnumerateArray().Where(p => p.TryGetProperty("text", out _)).Select(p => p.GetProperty("text").GetString()))
            : "";

    static object Body(string system, IEnumerable<object> contents, int maxTokens, bool json = false) => new Dictionary<string, object>
    {
        ["systemInstruction"] = new { parts = new[] { new { text = system } } },
        ["contents"] = contents.ToArray(),
        ["generationConfig"] = json
            ? new Dictionary<string, object> { ["maxOutputTokens"] = maxTokens, ["responseMimeType"] = "application/json" }
            : new Dictionary<string, object> { ["maxOutputTokens"] = maxTokens },
    };

    public async Task<string> GeneratePlainTextAsync(string systemPrompt, string userPrompt, int maxTokens = 1024) =>
        TextOf(await GenerateContentRawAsync(
            Body(systemPrompt, [new { role = "user", parts = new[] { new { text = userPrompt } } }], maxTokens))).Trim();

    public async Task<string> GenerateAssistantChatAsync(string systemPrompt, IReadOnlyList<(string Role, string Content)> messages,
        int maxTokens = 2048, CancellationToken cancellationToken = default) =>
        TextOf(await GenerateContentRawAsync(Body(systemPrompt,
            messages.Where(m => !string.IsNullOrWhiteSpace(m.Content))
                .Select(m => (object)new { role = m.Role == "assistant" ? "model" : "user", parts = new[] { new { text = m.Content } } }),
            maxTokens), cancellationToken)).Trim();

    public async Task<string> GenerateJsonAsync(string systemPrompt, string userPrompt, IReadOnlyList<AiFilePart>? files = null,
        int maxTokens = 16384, CancellationToken cancellationToken = default)
    {
        var parts = new List<object>();
        foreach (var f in files ?? [])
            parts.Add(new { inlineData = new { mimeType = f.MimeType, data = Convert.ToBase64String(f.Data) } });
        parts.Add(new { text = userPrompt });
        var content = await GenerateContentRawAsync(
            Body(systemPrompt, [new { role = "user", parts }], maxTokens, json: true), cancellationToken);
        return ClaudeGeminiBridge.StripJsonFence(TextOf(content));
    }

    public async Task<AiGeneratedContent> GenerateCommunicationContentAsync(string prompt, string typeLabel, string tone, string? context, int maxLength)
    {
        var system = $"""
            Bạn là chuyên gia truyền thông nội bộ doanh nghiệp Việt Nam. Viết một bài {typeLabel} bằng tiếng Việt, giọng văn {tone}.
            Nội dung HTML có cấu trúc (<h2>, <h3>, <p>, <ul>, <li>, <strong>), tối đa khoảng {maxLength} ký tự,
            kết thúc bằng lời chào trân trọng từ Ban Truyền thông.
            {(context != null ? "BỐI CẢNH THÊM: " + context : "")}
            Trả về JSON: {"{"}"title": "...", "content": "<h2>...</h2>...", "summary": "1-2 câu", "tags": ["..."]{"}"}
            """;
        var json = await GenerateJsonAsync(system, "Viết bài về: " + prompt, null, 8192);
        try
        {
            using var doc = JsonDocument.Parse(json);
            var r = doc.RootElement;
            string S(string k) => r.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
            return new AiGeneratedContent
            {
                Title = S("title"), Content = S("content"), Summary = S("summary"),
                Tags = r.TryGetProperty("tags", out var tg) && tg.ValueKind == JsonValueKind.Array
                    ? tg.EnumerateArray().Select(x => x.GetString() ?? "").Where(x => x.Length > 0).ToList() : [],
            };
        }
        catch (JsonException)
        {
            return new AiGeneratedContent { Title = prompt, Content = json };
        }
    }

    public async IAsyncEnumerable<string> StreamGenerateCommunicationContentAsync(string prompt, string typeLabel, string tone,
        string? context, int maxLength, [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        // Cùng lời dặn với bản Gemini (văn bản thuần) — trả cả bài một lần.
        yield return await GeneratePlainTextAsync(
            GeminiAiService.BuildSystemPrompt(typeLabel, tone, context, maxLength), "Viết bài về: " + prompt, 8192);
    }
}
