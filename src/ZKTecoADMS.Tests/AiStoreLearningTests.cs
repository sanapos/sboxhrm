using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Tests.Pos;
using static ZKTecoADMS.Api.Services.AiAssistantOrderReader;
using static ZKTecoADMS.Api.Services.AiStoreLearning;

namespace ZKTecoADMS.Tests;

/// <summary>Trợ lý học riêng từng cửa hàng: tên gọi riêng của món, điều cần nhớ, câu trả lời được chấm.</summary>
public class AiStoreLearningTests
{
    static readonly Guid TraSua = Guid.NewGuid(), CfSua = Guid.NewGuid(), CfDen = Guid.NewGuid();

    static Memory A(string phrase, string name, Guid id, int used = 0) => new(Guid.NewGuid(), Alias, phrase, KeyOf(phrase), name, id, used);
    static Memory F(string phrase, string meaning) => new(Guid.NewGuid(), Fact, phrase, KeyOf(phrase), meaning, null, 0);

    [Theory]
    [InlineData("ts tc", "Trà sữa trân châu", true)]
    [InlineData("nâu đá", "Cà phê sữa đá", true)]
    [InlineData("tra sua", "Trà sữa trân châu", false)] // một phần tên thật — tìm theo tên đã ra
    [InlineData("cà phê", "Trà sữa trân châu", false)] // khớp món KHÁC — lần sau phải hỏi lại, không tự gắn
    [InlineData("12", "Trà sữa trân châu", false)]
    [InlineData("x", "Trà sữa trân châu", false)]
    [InlineData("", "Trà sữa trân châu", false)]
    public void Chi_nho_ten_goi_that_su_rieng(string phrase, string product, bool learn) =>
        Assert.Equal(learn, WorthLearning(phrase, product, ["Cà phê đen", "Cà phê sữa đá", "Bánh flan"]));

    [Theory]
    [InlineData("mật khẩu wifi là 12345678", true)]
    [InlineData("Lương của Lan là 9 triệu", true)]
    [InlineData("sk-ant-api03-abc", true)]
    [InlineData("Khách sỉ mua từ 10 ly giảm 10%", false)]
    [InlineData("Ngày trả lương là mùng 5", false)]
    [InlineData("Gọi «sếp» là chủ quán", false)]
    public void Khong_ghi_nho_dieu_nhay_cam(string text, bool blocked) => Assert.Equal(blocked, Sensitive(text));

    [Fact]
    public void Day_them_thi_cau_tra_loi_dang_luu_tam_het_hieu_luc()
    {
        using var cache = new Microsoft.Extensions.Caching.Memory.MemoryCache(new Microsoft.Extensions.Caching.Memory.MemoryCacheOptions { SizeLimit = 1000 });
        Guid a = Guid.NewGuid(), b = Guid.NewGuid();
        var truoc = AiStoreLearning.Stamp(cache, a);
        Assert.Equal(truoc, AiStoreLearning.Stamp(cache, a));
        AiStoreLearning.Forget(cache, a);
        var sau = AiStoreLearning.Stamp(cache, a);
        Assert.NotEqual(truoc, sau);
        // Cửa hàng khác không bị ảnh hưởng; sửa hồ sơ cửa hàng cũng đổi dấu.
        Assert.Equal("0", AiStoreLearning.Stamp(cache, b));
        AiStoreLearning.NewAnswers(cache, a);
        Assert.NotEqual(sau, AiStoreLearning.Stamp(cache, a));
    }

    [Fact]
    public void Ten_goi_rieng_khop_nguyen_tu()
    {
        Memory[] m = [A("ts", "Trà sữa", TraSua), A("nâu", "Cà phê sữa", CfSua)];
        Assert.Equal([TraSua], ProductsCalled(m, "2 TS size L"));
        Assert.Empty(ProductsCalled(m, "its"));
        Assert.Equal(CfSua, ProductExactly(m, "Nâu"));
        Assert.Null(ProductExactly(m, "nâu đá")); // đọc đơn từ ảnh: không trùng hẳn thì không chọn hộ
    }

    [Fact]
    public void Loi_dan_dua_dieu_lien_quan_len_truoc_va_nhac_so_lieu_lay_tu_bao_cao()
    {
        var many = Enumerable.Range(0, 80).Select(i => A($"mon{i}", $"Món {i}", Guid.NewGuid(), 80 - i)).ToList();
        many.Add(A("ts", "Trà sữa trân châu", TraSua));
        many.Add(F("Khách sỉ", "Giảm 10% từ 10 ly"));
        var text = PromptBlock(new Knowledge(many,
            [new("doanh thu tuần này bao nhiêu", "doanh thu tuan nay bao nhieu", false, ["pos_overview"]), new("ai đi trễ hôm nay", "k", true, ["hr_late"])]),
            "bán 2 ts, doanh thu tuần này bao nhiêu");
        Assert.Contains("«ts» = Trà sữa trân châu", text); // ít dùng nhưng đúng câu đang hỏi
        Assert.DoesNotContain("«mon79»", text);
        Assert.Contains("Khách sỉ: Giảm 10%", text);
        Assert.Contains("chấm SAI", text);
        Assert.Contains("pos_overview", text);
        Assert.DoesNotContain("đi trễ", text); // câu đã chấm không giống thì không nhắc
        Assert.Contains("PHẢI lấy từ báo cáo", text);
        Assert.Equal("", PromptBlock(Knowledge.Empty, "x"));
    }

    [Fact]
    public void Doc_don_tin_ten_cua_hang_da_day_hon_AI_doan()
    {
        ProductRow[] catalog = [new(CfSua, "CF01", "Cà phê sữa", null, "Ly", 25000), new(CfDen, "CF02", "Cà phê đen", null, "Ly", 20000)];
        var item = new RawItem("nâu x2", "Cà phê đen", null, 2, null, null, 1);
        Assert.Equal("nâu", SourceName(item));
        Assert.Equal(CfDen, MatchProduct(item with { Name = "nâu" }, catalog, 400).Product!.Id); // chưa dạy: theo AI
        Assert.Equal(CfSua, MatchProduct(item with { Name = "nâu" }, catalog, 400, [A("nâu", "Cà phê sữa", CfSua)]).Product!.Id);
        // Món đã xóa khỏi danh mục thì tên gọi cũ không được dùng.
        Assert.Equal(CfDen, MatchProduct(item with { Name = "nâu" }, catalog, 400, [A("nâu", "Đã xóa", Guid.NewGuid())]).Product!.Id);
    }
}

/// <summary>Phần ghi xuống CSDL (ON CONFLICT, duyệt, chấm) — cần PostgreSQL.</summary>
[Collection("pos-pg")]
public class AiStoreLearningPgTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed class Perms(bool canEdit) : Application.Interfaces.IModulePermissionService
    {
        public Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(Guid userId, string role, Guid? storeId, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyDictionary<string, ModulePermissionDto>>(new Dictionary<string, ModulePermissionDto> { ["AIGemini"] = new() { CanView = true, CanEdit = canEdit } });
        public Task<bool> HasPermissionAsync(Guid userId, string role, Guid? storeId, string module, Application.Constants.ModulePermissionAction action, CancellationToken cancellationToken = default) =>
            Task.FromResult(canEdit);
    }

    /// <summary>CSDL thử dựng từ model, chưa có chỉ mục duy nhất — chạy đúng bản vá sẽ chạy trên máy chủ thật (chạy lại nhiều lần vẫn được).</summary>
    async Task<Infrastructure.ZKTecoDbContext> DbAsync()
    {
        var db = Fx.NewDb();
        foreach (var name in new[] { "AiKnowledgeLearning", "AiStoreLearning", "AiUsageCachedTokens" })
        {
            await using var stream = typeof(Infrastructure.ZKTecoDbContext).Assembly.GetManifestResourceStream($"ZKTecoADMS.Infrastructure.SchemaPatches.{name}.sql")!;
            using var reader = new StreamReader(stream);
            await db.Database.ExecuteSqlRawAsync((await reader.ReadToEndAsync()).Replace("{", "{{").Replace("}", "}}"));
        }
        return db;
    }

    static MemoryCache Cache() => new(new MemoryCacheOptions { SizeLimit = 1000 });

    AiAssistantLearningController Ctl(IMemoryCache cache, Guid store, bool canEdit = true) =>
        PosPgFixture.As(new AiAssistantLearningController(Fx.NewDb(), new Perms(canEdit), cache, NullLogger<AiAssistantLearningController>.Instance), store, canEdit ? "Admin" : "Employee");

    [Fact]
    public async Task Tu_hoc_cong_dan_so_lan_va_khong_de_len_ten_nguoi_da_day()
    {
        if (NoDb) return;
        var (store, user, a, b) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        await using var db = await DbAsync();
        using var cache = Cache();
        Task Go(string p, Guid id, string n) => LearnAsync(db, cache, store, user, [new(p, id, n)], NullLogger.Instance, default);
        async Task<AiStoreMemory> Row(string key) => await db.AiStoreMemories.IgnoreQueryFilters().SingleAsync(m => m.StoreId == store && m.Key == key);

        await Go("Nâu đá", a, "Cà phê sữa");
        await Go("nau da", a, "Cà phê sữa");
        Assert.Equal((2, a, "confirmed"), ((await Row("nau da")).UseCount, (await Row("nau da")).TargetId!.Value, (await Row("nau da")).Source));
        await Go("nâu đá", b, "Bạc xỉu"); // quán đổi cách gọi → theo lần xác nhận mới nhất
        Assert.Equal((1, b, "Bạc xỉu"), ((await Row("nau da")).UseCount, (await Row("nau da")).TargetId!.Value, (await Row("nau da")).Meaning));

        await db.AiStoreMemories.IgnoreQueryFilters().Where(m => m.StoreId == store).ExecuteUpdateAsync(s => s.SetProperty(m => m.Source, "manual"));
        await Go("nâu đá", a, "Cà phê sữa");
        Assert.Equal(b, (await Row("nau da")).TargetId); // người có quyền đã nhập tay thì tự học không sửa

        var k = await LoadAsync(db, cache, store, default);
        Assert.Equal("Bạc xỉu", Assert.Single(k.Memories).Meaning);
    }

    [Fact]
    public async Task Gop_y_cua_nhan_vien_cho_duyet_cua_quan_ly_dung_ngay()
    {
        if (NoDb) return;
        var store = Guid.NewGuid();
        await using var db = await DbAsync();
        using var cache = Cache();
        var ask = Guid.NewGuid();
        var dto = new AiAssistantLearningController.FeedbackDto { AnswerId = ask, Rating = "down", Question = "Mấy giờ đóng cửa?", Answer = "22h", Correction = "Đóng cửa 23h" };
        await Ctl(cache, store, canEdit: false).Feedback(dto, default);
        var m = await db.AiStoreMemories.IgnoreQueryFilters().SingleAsync(x => x.StoreId == store);
        Assert.Equal(("pending", "feedback"), (m.Status, m.Source));
        Assert.Empty((await LoadAsync(db, cache, store, default)).Memories); // chưa duyệt thì chưa dùng

        await Ctl(cache, store).Approve(m.Id, default);
        Assert.Equal("Đóng cửa 23h", Assert.Single((await LoadAsync(db, cache, store, default)).Memories).Meaning);

        // Nhân viên khác góp ý lại cùng câu không đè được điều đang dùng.
        dto.AnswerId = Guid.NewGuid(); dto.Correction = "Đóng cửa 20h";
        await Ctl(cache, store, canEdit: false).Feedback(dto, default);
        Assert.Equal("Đóng cửa 23h", (await db.AiStoreMemories.IgnoreQueryFilters().SingleAsync(x => x.StoreId == store)).Meaning);
        Assert.Equal(2, await db.AiAnswerFeedbacks.IgnoreQueryFilters().CountAsync(f => f.StoreId == store));
    }

    [Fact]
    public async Task Cham_lai_cung_cau_ghi_de_va_khong_co_quyen_thi_khong_sua_duoc()
    {
        if (NoDb) return;
        var (store, other) = (Guid.NewGuid(), Guid.NewGuid());
        await using var db = await DbAsync();
        using var cache = Cache();
        var admin = Ctl(cache, store);
        var dto = new AiAssistantLearningController.FeedbackDto { AnswerId = Guid.NewGuid(), Rating = "down", Question = "Doanh thu hôm nay?", Answer = "0đ" };
        Assert.Equal(200, Code(await admin.Feedback(dto, default)));
        dto.Rating = "up";
        // Cùng người chấm lại (cùng tài khoản) → một dòng.
        Assert.Equal(200, Code(await admin.Feedback(dto, default)));
        Assert.Equal(1, (await db.AiAnswerFeedbacks.IgnoreQueryFilters().SingleAsync(f => f.StoreId == store)).Rating);
        Assert.Equal(404, Code(await Ctl(cache, other).Feedback(dto, default))); // cửa hàng khác không đụng được

        var noRight = Ctl(cache, store, canEdit: false);
        Assert.Equal(403, Code(await noRight.Add(new() { Phrase = "ts", Meaning = "trà sữa" }, default)));
        Assert.Equal(400, Code(await admin.Add(new() { Phrase = "wifi", Meaning = "mật khẩu là 123" }, default)));
        Assert.Equal(200, Code(await admin.Add(new() { Phrase = "Khách sỉ", Meaning = "Giảm 10%" }, default)));
        Assert.Equal(200, Code(await admin.Add(new() { Phrase = "khach si", Meaning = "Giảm 15%" }, default)));
        Assert.Equal("Giảm 15%", (await db.AiStoreMemories.IgnoreQueryFilters().SingleAsync(x => x.StoreId == store)).Meaning);
    }

    [Fact]
    public async Task Tu_soan_bai_nhap_moi_ngay_mot_lan_va_tat_duoc()
    {
        if (NoDb) return;
        await using var db = await DbAsync();
        await AiKnowledgeLearner.NoteThumbsDownAsync(db, Guid.NewGuid(), "Làm sao xuất hóa đơn cho khách lẻ zyx?", NullLogger.Instance, default);
        Assert.Equal("thumbs_down", (await db.AiKnowledgeGaps.IgnoreQueryFilters().SingleAsync()).Source);
        var ai = new CountingAi();
        var day = new DateOnly(2026, 12, 26);
        Task<AiKnowledgeLearner.DraftResult?> Run(DateOnly d) => AiKnowledgeLearner.AutoDraftAsync(db, () => ai, d, NullLogger.Instance, default);
        Assert.NotNull(await Run(day));
        Assert.Null(await Run(day)); // cùng ngày: không gọi nữa dù câu vẫn chưa có bài
        Assert.Equal(1, ai.Calls);
        await AiKnowledgeLearner.SetAutoDraftAsync(db, false, "x", default);
        Assert.Null(await Run(day.AddDays(1)));
        await AiKnowledgeLearner.SetAutoDraftAsync(db, true, "x", default);
        Assert.NotNull(await Run(day.AddDays(1)));
        Assert.Equal(2, ai.Calls);
    }

    static int? Code(Microsoft.AspNetCore.Mvc.IActionResult r) => (r as Microsoft.AspNetCore.Mvc.ObjectResult)?.StatusCode;

    sealed class CountingAi : IGeminiAiService
    {
        public int Calls;
        public bool IsConfigured => true;
        public bool IsEnabled => true;
        public Task<string> GenerateJsonAsync(string s, string u, IReadOnlyList<AiFilePart>? f = null, int m = 16384, CancellationToken c = default)
        {
            Calls++;
            return Task.FromResult("{\"articles\":[],\"unanswerable\":[]}");
        }
        public void UpdateConfig(string? apiKey, string? model = null, int? maxTokens = null, double? temperature = null, bool? enabled = null) => throw new NotSupportedException();
        public GeminiConfig GetCurrentConfig() => throw new NotSupportedException();
        public Task<JsonElement> GenerateContentRawAsync(object requestBody, CancellationToken cancellationToken = default, string? model = null) => throw new NotSupportedException();
        public Task<string> GeneratePlainTextAsync(string systemPrompt, string userPrompt, int maxTokens = 1024) => throw new NotSupportedException();
        public Task<string> GenerateAssistantChatAsync(string systemPrompt, IReadOnlyList<(string Role, string Content)> messages, int maxTokens = 2048, CancellationToken cancellationToken = default) => throw new NotSupportedException();
        public Task<AiGeneratedContent> GenerateCommunicationContentAsync(string prompt, string typeLabel, string tone, string? context, int maxLength) => throw new NotSupportedException();
        public IAsyncEnumerable<string> StreamGenerateCommunicationContentAsync(string prompt, string typeLabel, string tone, string? context, int maxLength, CancellationToken cancellationToken = default) => throw new NotSupportedException();
    }
}
