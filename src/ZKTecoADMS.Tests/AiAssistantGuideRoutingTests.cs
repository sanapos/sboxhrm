using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Câu hỏi «làm sao / cài ở đâu» thật của khách (bộ hỏi thử 11/12/2026). Bot trả lời thẳng (không qua AI) chỉ khi chắc
/// đúng bài; hai chủ đề sát điểm, hay bài viết kiến thức lấn hướng dẫn trong app → để AI đọc cả khối hướng dẫn rồi chọn.
/// Trước đây «máy chấm công báo offline» ra bài bán hàng offline, «lương part time theo giờ» ra bài xếp ca xoay.
/// </summary>
public class AiAssistantGuideRoutingTests
{
    static string Top(string q) => AiAssistantHelpCorpus.SearchScored(q, 4) is { Count: > 0 } h ? $"{h[0].Chunk.Mode}/{h[0].Chunk.StepId}" : "";

    [Theory]
    [InlineData("nhân viên part time tính lương theo giờ thì cài ở đâu", "basic/salary")]
    [InlineData("cài lương theo ca cho nhân viên", "basic/salary")]
    [InlineData("tết dương lịch nghỉ 1 ngày có lương thì khai báo ở đâu", "advanced/holidays")]
    [InlineData("khách chuyển khoản thì làm sao biết tiền đã vào", "pos/pos_bank_account")]
    [InlineData("món hết nguyên liệu thì báo hết món kiểu gì", "sbox/pos_daily_sold_out")]
    [InlineData("hóa đơn đã thanh toán rồi muốn hủy được không", "pos/pos_after_sale")]
    [InlineData("nhân viên quên chấm công ra về thì xử lý sao", "basic/attendance_correction")]
    [InlineData("cuối ngày kết ca thu ngân làm sao", "pos/pos_eod")]
    [InlineData("kết nối máy chấm công zkteco với phần mềm", "basic/device_connect")]
    public void Tra_loi_thang_dung_bai(string q, string step)
    {
        Assert.Equal(step, Top(q));
        if (q.Contains("kết nối máy chấm công")) return; // sát bài ADMS → để AI, chỉ cần đứng đầu
        Assert.True(AiAssistantHelpCorpus.SureAnswerScore(q) >= AiAssistantHelpCorpus.ConfidentScore, q);
    }

    [Theory]
    // Hai chủ đề bằng điểm: máy chấm công mất kết nối ↔ bán hàng offline.
    [InlineData("máy chấm công báo offline mất kết nối phải làm gì")]
    // Bài chọn mua máy in đứng trên hướng dẫn kết nối máy in trong app.
    [InlineData("làm sao in hóa đơn ra máy in bluetooth")]
    // Nói rõ «vào phần mềm»: bài thao tác trên máy chấm công không trả thẳng được.
    [InlineData("làm sao để thêm máy chấm công vân tay mới vào phần mềm")]
    [InlineData("làm sao đăng ký vân tay cho nhân viên")]
    public void Khong_chac_bai_thi_de_AI(string q)
    {
        Assert.Equal(0, AiAssistantHelpCorpus.SureAnswerScore(q));
        // Cửa hàng chưa có AI vẫn được trả bài gần nhất.
        Assert.True(AiAssistantHelpCorpus.DirectAnswerScore(q) > 0, q);
    }

    [Fact]
    public void Hoi_duoc_khong_la_cau_hoi_khong_phai_lenh()
    {
        const string q = "hóa đơn đã thanh toán rồi muốn hủy được không";
        Assert.True(AiAssistantIntent.IsGuideQuestion(q, AiAssistantHelpCorpus.SureAnswerScore(q)));
    }

    [Fact]
    public void Noi_ro_trong_phan_mem_thi_huong_dan_app_len_dau()
    {
        var hits = AiAssistantHelpCorpus.Search("làm sao để thêm máy chấm công vân tay mới vào phần mềm");
        Assert.Contains(hits, h => h.StepId == "device_connect");
    }

    [Fact]
    public void Hoi_huy_duoc_khong_tra_bai_sau_ban_khong_phai_dong_bao_loi()
    {
        const string q = "hóa đơn đã thanh toán rồi muốn hủy được không";
        var r = AiAssistantRuleBot.Build(q, "", AiAssistantHelpCorpus.GuideAnswerHits(q), [], [], includeFallback: false, guideQuestion: true);
        Assert.StartsWith("Sau bán", r.Reply);
    }

    [Theory]
    [InlineData("làm sao để thêm máy chấm công vân tay mới vào phần mềm")]
    [InlineData("nhân viên quên chấm công ra về thì xử lý sao")]
    [InlineData("khách trả lại 1 món trong hóa đơn hôm qua thì làm thế nào")]
    [InlineData("máy chấm công báo offline mất kết nối phải làm gì")]
    public void Hoi_cach_lam_khong_mo_cong_cu_lap_phieu(string q) => Assert.True(AiAssistantIntent.IsHowToAsk(q), q);

    [Theory]
    [InlineData("Thêm nhân viên Lan vào phòng bếp")]
    [InlineData("Duyệt hết đơn nghỉ phép")]
    [InlineData("tạo khuyến mãi mua 2 tặng 1")]
    public void Lenh_van_la_lenh(string q) => Assert.False(AiAssistantIntent.IsHowToAsk(q), q);

    [Fact]
    public void Hoi_ai_la_hoi_nguoi_khac() =>
        Assert.True(AiAssistantIntent.MentionsOthers("phép năm tính thế nào, ai còn nhiều phép nhất"));

    [Fact]
    public void Co_AI_thi_bot_khong_dan_bai_khop_tu_khoa_cho_cau_lam_sao()
    {
        const string q = "làm sao in hóa đơn ra máy in bluetooth";
        var hits = AiAssistantHelpCorpus.Search(q);
        Assert.False(AiAssistantRuleBot.Build(q, "", hits, [], [], includeFallback: false, helpDump: false).Matched);
        // Chưa có AI: vẫn trả hướng dẫn như cũ.
        Assert.True(AiAssistantRuleBot.Build(q, "", hits, [], [], includeFallback: false).Matched);
    }

    [Fact]
    public void Huong_dan_che_do_khoa_mon_noi_ro_khong_tu_khoa_khi_het_NVL()
    {
        var c = Assert.Single(AiAssistantHelpCorpus.Search("báo hết món"), x => x.StepId == "pos_daily_sold_out");
        Assert.Contains(c.Bullets, b => b.Contains("KHÔNG tự khóa món"));
    }
}
