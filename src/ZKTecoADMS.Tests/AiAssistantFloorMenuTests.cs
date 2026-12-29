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
    [InlineData("nhận bàn khách đặt", "pos_booking")]
    public void Khong_keo_nham_cau_cua_bai_khac(string q, string stepId) =>
        Assert.Equal(stepId, AiAssistantHelpCorpus.Search(q, topK: 4)[0].StepId);

    // Nút «Lấy quyền» đã bỏ, còn «Nhận bàn» chỉ có khi nhận khách đặt trước. Máy đang giữ thoát ra thì máy khác chạm lại vào ô
    // bàn là sửa được.
    [Theory]
    [InlineData("bàn đang mở trên máy khác")]
    [InlineData("lấy quyền sửa bàn ở đâu")]
    [InlineData("hai máy cùng sửa một bàn")]
    public void May_khac_dang_giu_ban_thi_cham_lai_vao_ban(string q)
    {
        var top = AiAssistantHelpCorpus.Search(q, topK: 4)[0];
        Assert.Equal("pos_draft_lock", top.StepId);
        Assert.Contains(top.Bullets, b => b.Contains("«Thoát bàn»") && b.Contains("chạm lại vào bàn trên sơ đồ"));
        Assert.DoesNotContain(top.Bullets, b => b.Contains("«Nhận bàn»") || b.Contains("«Lấy quyền»"));
    }

    // Karaoke, khách sạn ghi «Chuyển phòng», salon ghi «Chuyển ghế» trên menu «⋯». Trước đây bài chỉ có chữ «bàn» nên «chuyển
    // phòng cho khách» trả bài màn hình phụ, «chuyển phòng khách sạn» trả bài giới thiệu ngành (không có chỗ bấm).
    [Theory]
    [InlineData("cách chuyển phòng cho khách", "«Chuyển phòng»")]
    [InlineData("chuyển phòng cho khách", "«Chuyển phòng»")]
    [InlineData("chuyển phòng khách sạn", "«Chuyển phòng»")]
    [InlineData("khách muốn đổi phòng karaoke", "«Chuyển phòng»")]
    [InlineData("nút chuyển ghế ở đâu", "«Chuyển ghế»")]
    [InlineData("cách đổi ghế cho khách ở salon", "«Chuyển ghế»")]
    [InlineData("gộp hai phòng karaoke", "«Gộp phòng vào đây»")]
    [InlineData("tách ghế", "«Tách ghế»")]
    public void Phong_va_ghe_duoc_chi_dung_ten_nut(string q, string button)
    {
        var top = AiAssistantHelpCorpus.Search(q, topK: 4)[0];
        Assert.Equal("pos_table_transfer_merge_split", top.StepId);
        Assert.Contains(top.Bullets, b => b.Contains(button));
    }

    [Theory]
    [InlineData("trả về phòng trống", "«Trả về phòng trống»")]
    [InlineData("trả ghế về trống", "«Trả về ghế trống»")]
    public void Tra_phong_ghe_ve_trong(string q, string button)
    {
        var top = AiAssistantHelpCorpus.Search(q, topK: 4)[0];
        Assert.Equal("pos_clear_table", top.StepId);
        Assert.Contains(top.Bullets, b => b.Contains(button));
    }

    // «Phòng» còn là phòng ban, phòng để đặt / nhận / trả: từ khóa «chuyển phòng», «gộp phòng» không được kéo các câu đó đi.
    [Theory]
    [InlineData("chuyển nhân viên sang phòng khác", "hr_career_history")]
    [InlineData("chuyển phòng cho nhân viên", "hr_career_history")]
    [InlineData("gộp phòng ban", "org_structure")]
    [InlineData("tách phòng ban", "org_structure")]
    [InlineData("đặt phòng khách sạn", "pos_booking")]
    [InlineData("nhận phòng khách sạn", "ind_hotel")]
    [InlineData("trả phòng khách sạn", "ind_hotel")]
    [InlineData("giá phòng karaoke", "ind_room_hourly")]
    [InlineData("thêm ghế salon", "ind_salon")]
    public void Cau_khac_ve_phong_ghe_van_dung_bai(string q, string stepId) =>
        Assert.Equal(stepId, AiAssistantHelpCorpus.Search(q, topK: 4)[0].StepId);
}
