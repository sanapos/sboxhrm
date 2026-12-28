using System.Text.Json;
using System.Text.Json.Nodes;
using Anthropic.Models.Messages;
using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Claude chạy thay Gemini qua lớp chuyển đổi thân request (19/12/2026): trợ lý gọi công cụ, đọc ảnh menu, đọc hóa đơn
/// đều gửi thân kiểu Gemini. Không gọi mạng — chỉ kiểm phần đổi qua lại và SDK nhận đúng thân request.
/// </summary>
public class ClaudeGeminiBridgeTests
{
    static JsonNode AgentBody() => JsonSerializer.SerializeToNode(new
    {
        systemInstruction = new { parts = new[] { new { text = "Bạn là trợ lý SBOX." } } },
        contents = new object[]
        {
            new { role = "user", parts = new[] { new { text = "Doanh thu hôm nay?" } } },
            new { role = "model", parts = new object[] { new { functionCall = new { name = "run_report", args = new { report = "sales_today" } } } } },
            new { role = "user", parts = new object[] { new { functionResponse = new { name = "run_report", response = new { total = 1500000 } } } } },
        },
        tools = new[]
        {
            new
            {
                functionDeclarations = new[]
                {
                    new
                    {
                        name = "run_report",
                        description = "Chạy báo cáo",
                        parameters = new
                        {
                            type = "OBJECT",
                            properties = new { report = new { type = "STRING", nullable = true }, days = new { type = "INTEGER" } },
                            required = new[] { "report" },
                        },
                    },
                },
            },
        },
        generationConfig = new { temperature = 0.2, maxOutputTokens = 4096, thinkingConfig = new { thinkingBudget = 512 } },
    })!;

    [Fact]
    public void Than_kieu_Gemini_doi_sang_Claude_dung_vai_cong_cu_va_schema()
    {
        var body = ClaudeGeminiBridge.ToClaudeBody(AgentBody(), "claude-opus-5-5", "medium");

        Assert.Equal("Bạn là trợ lý SBOX.", body["system"]![0]!["text"]!.GetValue<string>());
        Assert.Null(body["temperature"]); // Opus 5.5 từ chối temperature
        Assert.Equal("medium", body["output_config"]!["effort"]!.GetValue<string>());
        Assert.True(body["max_tokens"]!.GetValue<int>() > 4096);

        var msgs = body["messages"]!.AsArray();
        Assert.Equal(["user", "assistant", "user"], msgs.Select(m => m!["role"]!.GetValue<string>()));
        var toolUse = msgs[1]!["content"]![0]!;
        Assert.Equal("tool_use", toolUse["type"]!.GetValue<string>());
        Assert.Equal("sales_today", toolUse["input"]!["report"]!.GetValue<string>());
        var result = msgs[2]!["content"]![0]!;
        Assert.Equal("tool_result", result["type"]!.GetValue<string>());
        Assert.Equal(toolUse["id"]!.GetValue<string>(), result["tool_use_id"]!.GetValue<string>());
        Assert.Contains("1500000", result["content"]!.GetValue<string>());

        var schema = body["tools"]![0]!["input_schema"]!;
        Assert.Equal("object", schema["type"]!.GetValue<string>());
        Assert.Equal("string", schema["properties"]!["report"]!["type"]!.GetValue<string>());
        Assert.Null(schema["properties"]!["report"]!["nullable"]);
        Assert.Equal("integer", schema["properties"]!["days"]!["type"]!.GetValue<string>());
    }

    [Fact]
    public void Luot_cua_Claude_giu_nguyen_khoi_suy_nghi_khi_gui_lai()
    {
        var claudeContent = JsonNode.Parse("""
            [{"type":"thinking","thinking":"","signature":"sig-123"},
             {"type":"text","text":"Để tôi xem báo cáo."},
             {"type":"tool_use","id":"toolu_abc","name":"run_report","input":{"report":"sales_today"}}]
            """)!.AsArray();
        var gemini = ClaudeGeminiBridge.ToGeminiContent(claudeContent);

        var parts = gemini["parts"]!.AsArray();
        Assert.Equal("Để tôi xem báo cáo.", parts[0]!["text"]!.GetValue<string>());
        Assert.Equal("run_report", parts[1]!["functionCall"]!["name"]!.GetValue<string>());

        // Agent thêm nguyên nội dung model rồi functionResponse — vòng sau phải gửi lại đúng khối thinking + id công cụ.
        var next = JsonSerializer.SerializeToNode(new
        {
            contents = new object[]
            {
                new { role = "user", parts = new[] { new { text = "Doanh thu hôm nay?" } } },
            },
        })!;
        next["contents"]!.AsArray().Add(gemini.DeepClone());
        next["contents"]!.AsArray().Add(JsonSerializer.SerializeToNode(new
        {
            role = "user",
            parts = new object[] { new { functionResponse = new { name = "run_report", response = new { total = 1 } } } },
        }));
        var body = ClaudeGeminiBridge.ToClaudeBody(next, "claude-opus-5-5", "medium");
        var assistant = body["messages"]![1]!["content"]!.AsArray();
        Assert.Equal("thinking", assistant[0]!["type"]!.GetValue<string>());
        Assert.Equal("sig-123", assistant[0]!["signature"]!.GetValue<string>());
        Assert.Equal("toolu_abc", body["messages"]![2]!["content"]![0]!["tool_use_id"]!.GetValue<string>());
    }

    [Fact]
    public void Anh_menu_va_PDF_thanh_khoi_anh_tai_lieu_am_thanh_thi_bao_khong_ho_tro()
    {
        var b64 = Convert.ToBase64String([1, 2, 3]);
        var body = ClaudeGeminiBridge.ToClaudeBody(JsonSerializer.SerializeToNode(new
        {
            contents = new object[]
            {
                new
                {
                    role = "user",
                    parts = new object[]
                    {
                        new { inlineData = new { mimeType = "image/jpeg", data = b64 } },
                        new { inlineData = new { mimeType = "application/pdf", data = b64 } },
                        new { text = "Đọc menu" },
                    },
                },
            },
            generationConfig = new { maxOutputTokens = 16384, responseMimeType = "application/json" },
        })!, "claude-opus-5-5", "medium");
        var content = body["messages"]![0]!["content"]!.AsArray();
        Assert.Equal(["image", "document", "text"], content.Select(c => c!["type"]!.GetValue<string>()));
        Assert.Contains("JSON", body["system"]!.GetValue<string>());

        Assert.Throws<ClaudeNotSupportedException>(() => ClaudeGeminiBridge.ToClaudeBody(JsonSerializer.SerializeToNode(new
        {
            contents = new[] { new { role = "user", parts = new object[] { new { inlineData = new { mimeType = "audio/ogg", data = b64 } } } } },
        })!, "claude-opus-5-5", "medium"));
    }

    [Fact]
    public void SDK_nhan_dung_than_request_da_doi()
    {
        var body = ClaudeGeminiBridge.ToClaudeBody(AgentBody(), "claude-opus-5-5", "medium");
        var raw = body.ToDictionary(kv => kv.Key, kv => JsonSerializer.SerializeToElement(kv.Value));
        var p = MessageCreateParams.FromRawUnchecked(
            new Dictionary<string, JsonElement>(), new Dictionary<string, JsonElement>(), raw);
        Assert.Equal(body["max_tokens"]!.GetValue<int>(), (int)p.MaxTokens);
        Assert.Equal(3, p.Messages.Count);
    }

    [Theory]
    [InlineData("```json\n{\"a\":1}\n```", "{\"a\":1}")]
    [InlineData("Đây là kết quả: {\"a\":[1]} xong", "{\"a\":[1]}")]
    [InlineData("[{\"x\":1}]", "[{\"x\":1}]")]
    public void Bo_rao_markdown_quanh_JSON(string input, string expected) =>
        Assert.Equal(expected, ClaudeGeminiBridge.StripJsonFence(input));

    [Fact]
    public void Model_va_muc_suy_nghi_la_thi_ve_mac_dinh()
    {
        Assert.Equal(ClaudeConfig.DefaultModel, ClaudeConfigLoader.NormalizeModel("gemini-flash-latest"));
        Assert.Equal("claude-sonnet-5-5", ClaudeConfigLoader.NormalizeModel(" claude-sonnet-5-5 "));
        Assert.Equal("medium", ClaudeConfigLoader.NormalizeEffort("xhigh-bad"));
        Assert.Equal("high", ClaudeConfigLoader.NormalizeEffort("HIGH"));
        Assert.Equal("claude-opus-5-6", ClaudeConfigLoader.NormalizeModel("claude-opus-5-6"));
    }

    /// <summary>
    /// Bộ nhớ đệm chỉ có tác dụng khi phần đầu giống hệt từng ký tự: khối ổn định đứng trước và mang mốc, phần đổi theo người hỏi đứng
    /// sau; hội thoại mang mốc ở khối cuối để vòng gọi công cụ kế tiếp dùng lại.
    /// </summary>
    [Fact]
    public void Moc_bo_nho_dem_o_khoi_he_thong_dau_va_khoi_cuoi_hoi_thoai()
    {
        var b = AgentBody();
        b["systemInstruction"]!["parts"]!.AsArray().Add(new JsonObject { ["text"] = "Bây giờ: 09:00" });
        var body = ClaudeGeminiBridge.ToClaudeBody(b, "claude-opus-5-5", "medium");
        var system = body["system"]!.AsArray();
        Assert.Equal("ephemeral", system[0]!["cache_control"]!["type"]!.GetValue<string>());
        Assert.Null(system[1]!["cache_control"]);
        var msgs = body["messages"]!.AsArray();
        Assert.Equal("ephemeral", msgs[^1]!["content"]!.AsArray()[^1]!["cache_control"]!["type"]!.GetValue<string>());
        Assert.Equal(2, body.ToJsonString().Split("cache_control").Length - 1); // Claude cho tối đa 4 mốc

        // Soạn bài, đọc ảnh: chỉ hỏi một lần, ghi đệm đắt hơn mà không ai đọc lại.
        var plain = ClaudeGeminiBridge.ToClaudeBody(JsonSerializer.SerializeToNode(new
        {
            systemInstruction = new { parts = new[] { new { text = "Soạn bài." } } },
            contents = new[] { new { role = "user", parts = new[] { new { text = "Viết đi" } } } },
        })!, "claude-opus-5-5", "medium");
        Assert.Equal("Soạn bài.", plain["system"]!.GetValue<string>());
        Assert.DoesNotContain("cache_control", plain.ToJsonString());
    }

    [Fact]
    public void Ket_qua_cong_cu_giu_chu_tieng_Viet_va_bao_ro_khi_loi()
    {
        var b = AgentBody();
        b["contents"]![2]!["parts"]![0]!["functionResponse"]!["response"] = new JsonObject { ["error"] = "Không có quyền xem báo cáo" };
        var r = ClaudeGeminiBridge.ToClaudeBody(b, "claude-opus-5-5", "medium")["messages"]![2]!["content"]![0]!;
        Assert.True(r["is_error"]!.GetValue<bool>());
        Assert.Contains("Không có quyền", r["content"]!.GetValue<string>()); // không viết thành \\u00f4… (tốn gấp mấy lần token)
        Assert.Null(ClaudeGeminiBridge.ToClaudeBody(AgentBody(), "claude-opus-5-5", "medium")["messages"]![2]!["content"]![0]!["is_error"]);
    }

    /// <summary>Claude hỏng ở vòng 2 → Gemini nhận tiếp phần đã làm: Google từ chối trường lạ và functionCall thiếu chữ ký.</summary>
    [Fact]
    public void Chuyen_giua_chung_sang_Gemini_bo_khoi_rieng_cua_Claude()
    {
        var turn = ClaudeGeminiBridge.ToGeminiContent(JsonNode.Parse("""
            [{"type":"thinking","thinking":"","signature":"s"},{"type":"tool_use","id":"toolu_1","name":"run_report","input":{"report":"x"}}]
            """)!.AsArray());
        var body = new JsonObject { ["contents"] = new JsonArray(turn) };
        var sent = JsonSerializer.Serialize(ClaudeGeminiBridge.ForGemini(body));
        Assert.DoesNotContain(ClaudeGeminiBridge.BlocksPart, sent);
        Assert.DoesNotContain("toolu_1", sent);
        Assert.Contains("thoughtSignature", sent);
        Assert.Contains("run_report", sent);
        var untouched = AgentBody();
        Assert.Same(untouched, ClaudeGeminiBridge.ForGemini(untouched)); // chưa qua Claude thì để nguyên
    }

    [Fact]
    public void Token_Claude_cong_du_phan_doc_tu_bo_nho_dem()
    {
        using var d = JsonDocument.Parse("""
            {"input_tokens":100,"cache_creation_input_tokens":500,"cache_read_input_tokens":4000,"output_tokens":90,"output_tokens_details":{"thinking_tokens":30}}
            """);
        var u = ClaudeAiService.UsageOf(d.RootElement, "claude-opus-5-5");
        Assert.Equal((4600, 60, 30, 4690, 4000), (u.PromptTokens, u.AnswerTokens, u.ThoughtTokens, u.TotalTokens, u.CachedTokens));
    }

    [Fact]
    public void Loi_tai_khoan_nghi_lau_loi_qua_tai_nghi_ngan_loi_cau_hoi_khong_nghi()
    {
        Assert.Equal(TimeSpan.FromMinutes(10), ClaudeBreaker.RestFor(new AiApiException("hết tiền", 402)));
        Assert.Equal(TimeSpan.FromMinutes(1), ClaudeBreaker.RestFor(new AiApiException("quá tải", 529)));
        Assert.Null(ClaudeBreaker.RestFor(new AiApiException("từ chối", 422)));
        Assert.Null(ClaudeBreaker.RestFor(new AiApiException("thân sai", 400)));
        var cfg = new ClaudeConfig { ApiKey = "sk-ant-test-" + Guid.NewGuid(), Enabled = true };
        Assert.False(ClaudeBreaker.Resting(cfg));
        ClaudeBreaker.Note(cfg, new AiApiException("khóa sai", 401));
        Assert.True(ClaudeBreaker.Resting(cfg));
        Assert.False(ClaudeBreaker.Resting(new ClaudeConfig { ApiKey = cfg.ApiKey + "x", Enabled = true })); // nhập khóa khác là thử ngay
    }
}
