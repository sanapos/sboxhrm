using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Câu hỏi không trúng bài hướng dẫn nào: tìm kiếm trả rỗng, không ném lỗi (trước 19/12/2026 PreferSection đọc ranked[0]
/// trên danh sách rỗng → ArgumentOutOfRangeException, trợ lý trả lỗi 500).
/// </summary>
public class AiAssistantNoHitSearchTests
{
    [Theory]
    [InlineData("zorblax quabble frimp")]
    [InlineData("qwxz")]
    public void Cau_khong_trung_bai_nao_tra_rong_khong_loi(string query)
    {
        Assert.Empty(AiAssistantHelpCorpus.SearchScored(query));
        Assert.Empty(AiAssistantHelpCorpus.Search(query));
        Assert.Equal(0, AiAssistantHelpCorpus.DirectAnswerScore(query));
    }
}
