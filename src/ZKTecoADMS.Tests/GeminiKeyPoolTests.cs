using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests;

public class GeminiKeyPoolTests
{
    const string A = "AIzaAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA1";
    const string B = "AIzaBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB2";
    const string C = "AIzaCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC3";

    [Fact]
    public void Parses_one_key_per_line_comma_or_semicolon_and_drops_duplicates()
    {
        Assert.Equal([A, B, C], GeminiKeyPool.Parse($" {A}\r\n{B}, {C};{A}\n\nshort"));
    }

    [Fact]
    public void Merge_appends_replaces_removes_and_ignores_masked_input()
    {
        var existing = GeminiKeyPool.Join([A, B]);
        // Thêm vào danh sách.
        Assert.Equal(GeminiKeyPool.Join([A, B, C]), GeminiKeyPool.Merge(existing, C, append: true, null));
        // Thay toàn bộ.
        Assert.Equal(C, GeminiKeyPool.Merge(existing, C, append: false, null));
        // Xóa theo mặt nạ hiển thị.
        Assert.Equal(B, GeminiKeyPool.Merge(existing, null, append: true, [GeminiKeyPool.Mask(A)]));
        // Mặt nạ gửi lại / không đổi → null (giữ nguyên, không ghi đè khóa thật bằng dấu *).
        Assert.Null(GeminiKeyPool.Merge(existing, GeminiKeyPool.Mask(A), append: false, null));
        Assert.Null(GeminiKeyPool.Merge(existing, "", append: false, null));
    }

    [Fact]
    public void Exhausted_keys_are_tried_last()
    {
        var keys = new[] { "AIzaKEY1xxxxxxxxxxxxxxxxxxxxxxxxxxxx" + Guid.NewGuid().ToString("N")[..4],
                           "AIzaKEY2xxxxxxxxxxxxxxxxxxxxxxxxxxxx" + Guid.NewGuid().ToString("N")[..4],
                           "AIzaKEY3xxxxxxxxxxxxxxxxxxxxxxxxxxxx" + Guid.NewGuid().ToString("N")[..4] };
        GeminiKeyPool.MarkExhausted(keys[0], TimeSpan.FromMinutes(5));
        Assert.Equal([1, 2, 0], GeminiKeyPool.OrderForUse(keys));
        Assert.True(GeminiKeyPool.IsCoolingDown(keys[0]));
        Assert.False(GeminiKeyPool.IsCoolingDown(keys[1]));
    }
    [Fact]
    public void Het_luot_mot_model_khong_lam_nghi_khoa_cho_model_khac()
    {
        var a = "AIzaKEYAxxxxxxxxxxxxxxxxxxxxxxxxxxxx" + Guid.NewGuid().ToString("N")[..4];
        var b = "AIzaKEYBxxxxxxxxxxxxxxxxxxxxxxxxxxxx" + Guid.NewGuid().ToString("N")[..4];
        // Khóa A hết lượt giọng đọc (TTS) → lời gọi TTS thử khóa B trước, chat vẫn dùng khóa A.
        GeminiKeyPool.MarkExhausted(a + "#gemini-tts", TimeSpan.FromMinutes(5));
        Assert.Equal([1, 0], GeminiKeyPool.OrderForUse([a + "#gemini-tts", b + "#gemini-tts"]));
        Assert.Equal([0, 1], GeminiKeyPool.OrderForUse([a, b]));
    }

    [Fact]
    public void Het_luot_ban_manh_thi_khoa_van_dung_ban_nhe()
    {
        string K(string n) => $"AIza{n}xxxxxxxxxxxxxxxxxxxxxxxxxxxx" + Guid.NewGuid().ToString("N")[..6];
        string a = K("P1"), b = K("P2");
        // Tên model riêng của bài kiểm: «quá tải» dùng chung cả tiến trình, không ảnh hưởng bài khác.
        string pro = "pro-" + Guid.NewGuid().ToString("N"), lite = "lite-" + Guid.NewGuid().ToString("N");
        (string Key, IReadOnlyList<string> Models)[] chain = [(a, [pro, lite]), (b, [pro, lite])];
        Assert.Equal([(0, pro), (1, pro), (0, lite), (1, lite)], GeminiKeyPool.Plan(chain));

        // Khóa A hết 20 lượt Flash trong ngày: sang Flash của khóa B, sau đó vẫn còn Flash-Lite của khóa A.
        GeminiKeyPool.MarkModelExhausted(a, pro, TimeSpan.FromMinutes(15));
        Assert.Equal([(1, pro), (0, lite), (1, lite)], GeminiKeyPool.Plan(chain));
        Assert.False(GeminiKeyPool.IsCoolingDown(a));

        // Khóa B sai: bỏ hẳn khóa B, không bỏ bản nhẹ của khóa A.
        GeminiKeyPool.MarkExhausted(b, TimeSpan.FromHours(6));
        Assert.Equal([(0, lite)], GeminiKeyPool.Plan(chain));

        // Mọi cách đều nghỉ → thử một cách mở lại sớm nhất, không gọi lần lượt tất cả.
        GeminiKeyPool.MarkModelExhausted(a, lite, TimeSpan.FromSeconds(20));
        Assert.Equal([(0, lite)], GeminiKeyPool.Plan(chain));
        Assert.Empty(GeminiKeyPool.Plan([]));
    }

    [Fact]
    public void Google_treo_lien_tiep_thi_tranh_model_dai_dan_tra_loi_duoc_thi_ve_muc_dau()
    {
        var m = "model-treo-" + Guid.NewGuid().ToString("N")[..6];
        var t = DateTime.UtcNow;
        Assert.Equal(90, GeminiKeyPool.MarkModelStalled(m, t).TotalSeconds, 1);
        Assert.True(GeminiKeyPool.IsModelOverloaded(m));
        // Nhiều lời gọi cùng lúc cùng báo treo: không cộng dồn.
        Assert.Equal(80, GeminiKeyPool.MarkModelStalled(m, t.AddSeconds(10)).TotalSeconds, 1);
        // Hỏi lại sau vài phút vẫn treo: 3 phút, 6 phút, rồi tối đa 10 phút.
        t = t.AddMinutes(3);
        Assert.Equal(180, GeminiKeyPool.MarkModelStalled(m, t).TotalSeconds, 1);
        t = t.AddMinutes(4);
        Assert.Equal(360, GeminiKeyPool.MarkModelStalled(m, t).TotalSeconds, 1);
        t = t.AddMinutes(7);
        Assert.Equal(600, GeminiKeyPool.MarkModelStalled(m, t).TotalSeconds, 1);
        t = t.AddMinutes(11);
        Assert.Equal(600, GeminiKeyPool.MarkModelStalled(m, t).TotalSeconds, 1);
        // Lâu không treo, hoặc trả lời được một lần → tính lại từ đầu.
        t = t.AddMinutes(45);
        Assert.Equal(90, GeminiKeyPool.MarkModelStalled(m, t).TotalSeconds, 1);
        t = t.AddMinutes(2);
        Assert.Equal(180, GeminiKeyPool.MarkModelStalled(m, t).TotalSeconds, 1);
        GeminiKeyPool.MarkModelOk(m);
        Assert.Equal(90, GeminiKeyPool.MarkModelStalled(m, t.AddMinutes(4)).TotalSeconds, 1);
    }

    [Fact]
    public void Trang_thai_khoa_noi_ro_dang_dung_ban_nhe()
    {
        var k = "AIzaSTATUSxxxxxxxxxxxxxxxxxxxxxxxx" + Guid.NewGuid().ToString("N")[..6];
        System.Text.Json.JsonElement S() => System.Text.Json.JsonSerializer.SerializeToElement(GeminiKeyPool.Status([k]))[0];
        Assert.False(S().GetProperty("limited").GetBoolean());
        GeminiKeyPool.MarkModelExhausted(k, GeminiModels.Flash, TimeSpan.FromMinutes(15));
        Assert.True(S().GetProperty("limited").GetBoolean());
        Assert.Equal(System.Text.Json.JsonValueKind.Null, S().GetProperty("coolingUntil").ValueKind);
        GeminiKeyPool.MarkModelExhausted(k, GeminiModels.FlashLite, TimeSpan.FromMinutes(1));
        Assert.False(S().GetProperty("limited").GetBoolean());
        Assert.NotEqual(System.Text.Json.JsonValueKind.Null, S().GetProperty("coolingUntil").ValueKind);
    }

    [Fact]
    public void Gioi_han_theo_phut_chi_nghi_dung_khoang_google_goi_y()
    {
        // Gói miễn phí: 429 kèm RetryInfo vài chục giây — trước đây nghỉ 15 phút nên mọi khóa nhanh chóng «nghỉ», trợ lý báo bận.
        const string perMinute = """
            {"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[
              {"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerMinutePerProjectPerModel-FreeTier"}]},
              {"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"17s"}]}}
            """;
        var ex = GeminiAiService.ApiError(System.Net.HttpStatusCode.TooManyRequests, perMinute);
        Assert.True(ex.IsQuotaError);
        Assert.False(ex.DailyQuota);
        Assert.Equal(TimeSpan.FromSeconds(17), ex.RetryAfter);
        Assert.Equal(TimeSpan.FromSeconds(17), TenantScopedGeminiAiService.QuotaCooldown(ex));

        var daily = GeminiAiService.ApiError(System.Net.HttpStatusCode.TooManyRequests,
            perMinute.Replace("PerMinute", "PerDay"));
        Assert.True(daily.DailyQuota);
        Assert.Equal(TimeSpan.FromMinutes(15), TenantScopedGeminiAiService.QuotaCooldown(daily));
        Assert.Equal(TimeSpan.FromMinutes(1),
            TenantScopedGeminiAiService.QuotaCooldown(new AiApiException(GeminiAiService.QuotaMessage, 429)));
    }

    [Fact]
    public void Loi_tam_cua_google_chuyen_khoa_khong_phat()
    {
        Assert.True(TenantScopedGeminiAiService.IsTransient(new AiApiException("x", 503)));
        Assert.True(TenantScopedGeminiAiService.IsTransient(new AiApiException("x", 500)));
        Assert.True(TenantScopedGeminiAiService.IsTransient(new HttpRequestException("reset")));
        Assert.True(TenantScopedGeminiAiService.IsTransient(new IOException("stream cut")));
        Assert.True(TenantScopedGeminiAiService.IsTransient(new TaskCanceledException("t", new TimeoutException())));
        Assert.False(TenantScopedGeminiAiService.IsTransient(new TaskCanceledException()));
        Assert.False(TenantScopedGeminiAiService.IsTransient(new AiApiException("x", 400)));
    }

    static async Task<string> Sau(int ms, string kq, Exception? loi = null)
    {
        await Task.Delay(ms);
        return loi == null ? kq : throw loi;
    }

    [Fact]
    public async Task Model_chinh_treo_thi_lay_ket_qua_model_du_phong()
    {
        var after = TimeSpan.FromMilliseconds(100);
        Task<(string, int)> Chay(TimeSpan cho, params Func<Task<string>>[] goi) => TenantScopedGeminiAiService.FirstOfAsync(goi, cho, after);
        var quaTai = new AiApiException("quá tải", 503);
        // Trả lời kịp: không gọi dự phòng.
        var goiDuPhong = 0;
        Assert.Equal(("chính", 0), await Chay(TimeSpan.FromSeconds(5), () => Sau(5, "chính"), () => { goiDuPhong++; return Sau(5, "phụ"); }));
        Assert.Equal(0, goiDuPhong);
        // Ảnh hóa đơn GTGT làm model chính treo quá 150 giây — trước đây chờ hết giờ rồi báo lỗi.
        Assert.Equal(("phụ", 1), await Chay(after, () => Sau(30_000, "chính"), () => Sau(5, "phụ")));
        // 27/12/2026: bản mạnh treo, đúng lượt gọi bản nhẹ thay thế cũng treo → câu hỏi mất 46 giây. Gọi thêm lượt thứ ba.
        Assert.Equal(("khóa khác", 2), await Chay(after, () => Sau(30_000, "chính"), () => Sau(30_000, "phụ"), () => Sau(5, "khóa khác")));
        // Dự phòng lỗi thì vẫn chờ model chính; hỏng hết thì báo lỗi của lời gọi đầu.
        Assert.Equal(("chính", 0), await Chay(after, () => Sau(600, "chính"), () => Sau(5, "", quaTai)));
        var loi = await Assert.ThrowsAsync<AiApiException>(() => Chay(after, () => Sau(400, "", new AiApiException("hết lượt", 429)), () => Sau(5, "", quaTai)));
        Assert.Equal(429, loi.StatusCode);
        // Lời gọi đầu lỗi ngay: báo liền để đổi khóa, không chờ tới giờ gọi dự phòng.
        goiDuPhong = 0;
        await Assert.ThrowsAsync<AiApiException>(() => Chay(TimeSpan.FromSeconds(30), () => Sau(5, "", quaTai), () => { goiDuPhong++; return Sau(5, "phụ"); }));
        Assert.Equal(0, goiDuPhong);
    }

    [Fact]
    public void Chon_luot_du_phong_cho_cau_hoi_va_cho_doc_anh()
    {
        List<(int Key, string Model)> buoc = [(0, "manh"), (1, "manh"), (0, "nhe"), (1, "nhe")];
        List<(int, string)> Chon(int n, bool cungModel, params (int, string)[] nghi) =>
            TenantScopedGeminiAiService.SparesFor(buoc, n, (k, m) => nghi.Contains((k, m)), cungModel);
        // Đọc ảnh: chỉ đổi model, không gọi lặp.
        Assert.Equal([(0, "nhe")], Chon(0, false));
        Assert.Empty(Chon(2, false));
        // Câu hỏi: bản nhẹ cùng khóa, rồi bản nhẹ khóa khác.
        Assert.Equal([(0, "nhe"), (1, "nhe")], Chon(0, true));
        // Đang chạy bản nhẹ (bản mạnh nghỉ): khóa khác, rồi gọi lại chính khóa này.
        Assert.Equal([(1, "nhe"), (0, "nhe")], Chon(2, true, (0, "manh"), (1, "manh")));
        // Khóa kia hết lượt: chỉ còn gọi lại chính mình.
        Assert.Equal([(0, "nhe")], Chon(2, true, (0, "manh"), (1, "manh"), (1, "nhe")));
    }

    [Fact]
    public void Model_qua_tai_xep_cuoi()
    {
        var a = "model-a-" + Guid.NewGuid().ToString("N")[..6];
        var b = "model-b-" + Guid.NewGuid().ToString("N")[..6];
        Assert.Equal([a, b], GeminiKeyPool.OrderModels([a, b, a]));
        // Thử trên C20 03/11/2026: Google trả 503 «high demand» sau ~25s mỗi lần, thử lần lượt khóa × model → proxy 504.
        GeminiKeyPool.MarkModelOverloaded(a, TimeSpan.FromMinutes(1));
        Assert.True(GeminiKeyPool.IsModelOverloaded(a));
        Assert.Equal([b, a], GeminiKeyPool.OrderModels([a, b]));
    }

    [Fact]
    public void Bao_loi_lenh_lap_phieu_khong_khuyen_xem_bao_cao()
    {
        var quota = new AiApiException(GeminiAiService.QuotaMessage, 429);
        var action = ZKTecoADMS.Api.Controllers.AiAssistantController.AiFailureReply(quota, action: true);
        Assert.Contains("Chưa lập / sửa gì cả", action);
        Assert.DoesNotContain("Báo cáo", action);
        Assert.Contains("Báo cáo", ZKTecoADMS.Api.Controllers.AiAssistantController.AiFailureReply(new IOException(), action: false));
    }
}
