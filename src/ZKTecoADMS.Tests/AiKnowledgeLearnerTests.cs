using System.Text.Json;
using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Tests;

/// <summary>Bài tự học đổi chỉ mục tìm kiếm dùng chung — chạy riêng, không song song với test trợ lý khác.</summary>
[CollectionDefinition(nameof(AiLearnedCorpusCollection), DisableParallelization = true)]
public class AiLearnedCorpusCollection;

/// <summary>Trợ lý tự học (19/12/2026): câu hỏi chưa trả lời được → AI soạn bài → Super Admin duyệt → nạp vào kho.</summary>
[Collection(nameof(AiLearnedCorpusCollection))]
public class AiKnowledgeLearnerTests
{
    [Fact]
    public void Cau_hoi_trung_nhau_khac_dau_va_dau_cau_gop_mot_khoa()
    {
        Assert.Equal(AiKnowledgeLearner.NormalizeKey("Làm sao để  in tem trà sữa?"),
            AiKnowledgeLearner.NormalizeKey("lam sao de in tem tra sua"));
    }

    [Fact]
    public void Doc_bai_AI_soan_bo_bai_thieu_buoc_va_giu_cau_khong_tra_loi_duoc()
    {
        const string json = """
            ```json
            {"articles":[
              {"questions":["in tem trà sữa thế nào"],"title":"In tem ly","summary":"In tem dán ly.","bullets":["Vào «Máy in»","Chọn mẫu tem"],
               "tip":"","keywords":"In Tem Ly","action_tags":["nav_pos_printers","nav_khong_co"],"source_steps":["sbox/pos_cup_label_templates"]},
              {"questions":["x"],"title":"Bài rỗng","bullets":[]}
            ],
             "unanswerable":[{"question":"kết nối máy bay","reason":"Chức năng chưa có"}]}
            ```
            """;
        var (articles, unanswerable) = AiKnowledgeLearner.ParseDraft(json);
        var a = Assert.Single(articles);
        Assert.Equal("In tem ly", a.Title);
        Assert.Equal("in tem ly", a.Keywords);
        Assert.Equal(2, a.Bullets.Count);
        Assert.Equal("kết nối máy bay", Assert.Single(unanswerable).Question);

        Assert.Empty(AiKnowledgeLearner.ParseDraft("không phải json").Articles);
    }

    [Fact]
    public void Bai_da_duyet_nap_vao_kho_va_tim_ra_ngay_nut_mo_man_sai_bi_bo()
    {
        var article = new AiLearnedArticle
        {
            StepId = "learn_test_zorblax",
            Title = "Đặt lịch tưới cây zorblax",
            Summary = "Hướng dẫn thử cho chức năng zorblax.",
            BulletsJson = JsonSerializer.Serialize(new[] { "Vào «Cài đặt» › «Zorblax»", "Bấm «Lưu»" }),
            Keywords = "zorblax quabble frimp hẹn giờ",
            ActionTagsJson = JsonSerializer.Serialize(new[] { "nav_pos_printers", "nav_khong_ton_tai" }),
            Status = "approved",
        };
        try
        {
            Assert.Empty(AiAssistantHelpCorpus.Search("zorblax quabble frimp"));
            AiAssistantHelpCorpus.SetLearned([AiKnowledgeLearner.ToChunk(article)]);

            var hit = AiAssistantHelpCorpus.Search("zorblax quabble frimp")[0];
            Assert.Equal("learn_test_zorblax", hit.StepId);
            Assert.Equal(["nav_pos_printers"], hit.ActionTags);
            Assert.False(AiAssistantHelpCorpus.HasAppGuide(hit));

            // Bài tự học trùng mã bài viết tay bị bỏ — bài viết tay luôn thắng.
            AiAssistantHelpCorpus.SetLearned([AiKnowledgeLearner.ToChunk(new AiLearnedArticle
            {
                StepId = "pos_order_purge", Title = "Bài đè", BulletsJson = "[\"x\"]", Keywords = "zorblax",
            })]);
            Assert.Empty(AiAssistantHelpCorpus.Learned);
        }
        finally
        {
            AiAssistantHelpCorpus.SetLearned([]);
        }
        Assert.Empty(AiAssistantHelpCorpus.Search("zorblax quabble frimp"));
    }

    [Fact]
    public void Cau_hoi_co_bai_chac_khong_ghi_cau_lac_de_thi_ghi()
    {
        Assert.False(AiKnowledgeLearner.Assess("cách xóa đơn hàng đã thanh toán").Weak);
        var (weak, source, _, _) = AiKnowledgeLearner.Assess("zorblax quabble frimp");
        Assert.True(weak);
        Assert.Equal("none", source);
    }

    [Fact]
    public void Loi_nhac_soan_bai_co_cau_hoi_tai_lieu_va_danh_sach_menu()
    {
        var prompt = AiKnowledgeLearner.BuildDraftPrompt(["cách in tem dán ly trà sữa"]);
        Assert.Contains("cách in tem dán ly trà sữa", prompt);
        Assert.Contains("=== TÀI LIỆU", prompt);
        Assert.Contains("=== DANH SÁCH MENU", prompt);
        Assert.Contains("nav_pos_printers", prompt);
    }
}
