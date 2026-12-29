using System.Text.RegularExpressions;
using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Từ 19/12/2026 giữ lâu một ô bàn lúc bán hàng chỉ mở bàn như chạm thường; menu thao tác bàn nằm ở nút «⋯» góc ô bàn
/// (pos_resource_floor_screen.dart, _showSellTileActions). Trợ lý còn dạy «chạm giữ bàn» thì khách làm theo chỉ vào bàn mà
/// không thấy menu.
/// </summary>
public class AiAssistantFloorMenuTests
{
    // «chạm giữ bàn», «nhấn giữ (hoặc «⋯») bàn trống», «bấm và giữ vào ô phòng»… Không tính «máy đang giữ bàn», «nhấn giữ món»
    // (màn bếp) và «chạm giữ tab hóa đơn»: các chỗ đó vẫn đúng.
    static readonly Regex HoldTable = new(
        @"(?:chạm|nhấn|bấm|ấn)\s+(?:và\s+)?giữ\s+(?:\([^)]*\)\s*)?(?:vào\s+|lên\s+)?(?:ô\s+)?(?:bàn|phòng|ghế)",
        RegexOptions.IgnoreCase);

    [Fact]
    public void Khong_bai_nao_day_cham_giu_ban_de_mo_menu() =>
        Assert.All(AiAssistantHelpCorpus.All, c => Assert.DoesNotMatch(HoldTable, AiAssistantHelpCorpus.FormatForPrompt([c])));

    [Theory]
    [InlineData("cách chuyển bàn cho khách", "pos_table_transfer_merge_split", "mở menu thao tác")]
    [InlineData("gộp hai bàn lại", "pos_table_transfer_merge_split", "«Gộp bàn vào đây»")]
    [InlineData("in tạm tính cho khách xem", "pos_provisional_bill", "«Huỷ tạm tính»")]
    [InlineData("nhập số khách cho bàn", "pos_guest_count", "«Số khách»")]
    [InlineData("khách bỏ về xóa bàn thế nào", "pos_clear_table", "«Trả về bàn trống»")]
    public void Thao_tac_ban_chi_dung_nut_o_goc_o_ban(string q, string stepId, string menuItem)
    {
        var top = AiAssistantHelpCorpus.Search(q, topK: 4)[0];
        Assert.Equal(stepId, top.StepId);
        Assert.Contains(top.Bullets, b => b.Contains("«⋯» ") && b.Contains(menuItem));
    }

    [Theory]
    [InlineData("giữ bàn không ra menu")]
    [InlineData("bấm vào bàn không ra menu")]
    [InlineData("chạm giữ bàn không thấy menu chuyển bàn")]
    public void Quen_cach_cu_duoc_chi_sang_nut_moi(string q)
    {
        var reply = AiAssistantRuleBot.AnswerWithoutAi(q, "", AiAssistantHelpCorpus.Search(q, topK: 4), [], [], vietnamese: true).Reply;
        Assert.StartsWith("Cách xử lý nhanh: Chạm hay giữ lâu vào ô bàn không ra menu", reply);
    }

    [Theory]
    // Lời mới có «nút ba chấm», «giữ ô bàn»: nhắc nhiều quá thì câu của nhân viên / câu đặt bàn bị kéo sang bài chuyển bàn.
    [InlineData("bấm nút ba chấm để đăng ký ca", "sys_schedule_approval")]
    [InlineData("nút ba chấm để xin nghỉ ở đâu", "employee_self_service")]
    [InlineData("giữ bàn cho khách", "pos_booking")]
    public void Khong_keo_nham_cau_cua_bai_khac(string q, string stepId) =>
        Assert.Equal(stepId, AiAssistantHelpCorpus.Search(q, topK: 4)[0].StepId);
}
