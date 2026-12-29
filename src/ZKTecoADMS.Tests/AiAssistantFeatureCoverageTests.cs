using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Rà chức năng app ↔ kiến thức «cách làm» của trợ lý (11/12/2026): mỗi chức năng có thật trong flutter_pos / flutter_client
/// phải tìm ra đúng bài bằng câu hỏi tự nhiên. Trước đây «Chế độ khóa món» không có bài nào nên AI bịa ra cách «tự khóa món khi
/// hết nguyên liệu»; «kết nối Tingee» ra bài hóa đơn điện tử; «thêm logo vào hóa đơn» ra bài tách bàn.
/// Bài mới ở AiAssistantHelpCorpus.Features.cs.
/// </summary>
public class AiAssistantFeatureCoverageTests
{
    static readonly string[] FeatureIds =
    [
        "pos_momo_speaker", "pos_store_info", "pos_loyalty_settings", "pos_cancel_control", "pos_provisional_bill", "pos_customer_debt_limit",
        "pos_hold_bill_tabs", "pos_send_to_cashier", "pos_backdate_sale", "pos_open_drawer", "pos_print_queue", "pos_quick_sell_notes",
        "pos_customer_purchase_history", "pos_cart_tools", "pos_guest_count", "pos_clear_table", "pos_draft_lock", "pos_shortcuts_fullscreen",
        "pos_transfer_confirm", "pos_sell_settings_overview", "pos_overnight_business_day", "pos_surcharge_delivery_fee", "pos_floor_plan_setup",
        "pos_bida_light", "pos_report_directory", "pos_hkd_tax_books", "sys_settings_hub_tips", "sys_ai_settings", "sys_data_scope",
        "hr_staffing_quota", "hr_career_history", "hr_documents", "hr_payroll_payment", "hr_finance_settings", "sys_personal_settings",
        "sys_downloaded_files", "sys_not_supported",
        // Đợt 2 (19/12/2026): chức năng mới trên nhánh chính
        "pos_setup_wizard", "pos_kds_pairing", "sys_excel_column_picker", "pos_order_purge", "pos_decimal_qty", "pos_cup_label_templates",
        "pos_shared_local_printer", "pos_owner_alerts_remote_approval", "sys_boss_quick_manage", "hr_payslip_confirm_complaint", "pos_my_commission",
        "pos_customer_display_links",
    ];

    static string Top(string q) => AiAssistantHelpCorpus.SearchScored(q, 4) is { Count: > 0 } h ? $"{h[0].Chunk.Mode}/{h[0].Chunk.StepId}" : "";

    [Theory]
    // Bài mới
    // Đợt 2 (19/12/2026)
    [InlineData("bắt đầu bán hàng lần đầu cần làm gì", "sbox/pos_setup_wizard")]
    [InlineData("thiết lập nhanh cửa hàng mới", "sbox/pos_setup_wizard")]
    [InlineData("ghép máy kds", "sbox/pos_kds_pairing")]
    [InlineData("một máy cài nhiều app có tính thêm suất không", "sbox/pos_kds_pairing")]
    [InlineData("sắp xếp cột file excel", "sbox/sys_excel_column_picker")]
    [InlineData("chọn cột khi xuất excel", "sbox/sys_excel_column_picker")]
    [InlineData("xóa hẳn đơn hàng", "sbox/pos_order_purge")]
    [InlineData("bán số lẻ 0.5 kg", "sbox/pos_decimal_qty")]
    [InlineData("in tem trà sữa", "sbox/pos_cup_label_templates")]
    [InlineData("khổ tem 50x30", "sbox/pos_cup_label_templates")]
    [InlineData("in hộ máy khác", "sbox/pos_shared_local_printer")]
    [InlineData("điện thoại order in ra máy in quầy", "sbox/pos_shared_local_printer")]
    [InlineData("mở màn hình khách trên tivi", "sbox/pos_customer_display_links")]
    [InlineData("báo cho chủ khi nhân viên hủy đơn", "sbox/pos_owner_alerts_remote_approval")]
    [InlineData("duyệt đơn từ xa trên điện thoại", "sbox/pos_owner_alerts_remote_approval")]
    [InlineData("đổi giá nhanh trên app boss", "sbox/sys_boss_quick_manage")]
    [InlineData("nhân viên khiếu nại lương sai", "sbox/hr_payslip_confirm_complaint")]
    [InlineData("nhân viên phản hồi phiếu lương", "sbox/hr_payslip_confirm_complaint")]
    [InlineData("nhân viên xem hoa hồng của mình", "sbox/pos_my_commission")]
    [InlineData("bấm phím nào để thanh toán", "sbox/pos_shortcuts_fullscreen")]
    [InlineData("phím f2 làm gì", "sbox/pos_shortcuts_fullscreen")]
    [InlineData("xem ca nào thiếu người", "sbox/hr_staffing_quota")]
    [InlineData("gửi tin nhắn zalo oa cho khách", "sbox/sys_not_supported")]
    [InlineData("thêm 10 bàn cho quán", "sbox/pos_floor_plan_setup")]
    [InlineData("loa momo báo tiền có tự xác nhận đơn không", "sbox/pos_momo_speaker")]
    [InlineData("kết nối loa momo với phần mềm", "sbox/pos_momo_speaker")]
    [InlineData("cài tích điểm 10 nghìn được 1 điểm", "sbox/pos_loyalty_settings")]
    [InlineData("tạo hạng thành viên vàng bạc cho khách", "sbox/pos_loyalty_settings")]
    [InlineData("nhân viên hủy món sau khi in bill thì làm sao kiểm soát", "sbox/pos_cancel_control")]
    [InlineData("xem ai đã hủy món hôm nay", "sbox/pos_cancel_control")]
    [InlineData("in tạm tính cho khách xem", "sbox/pos_provisional_bill")]
    [InlineData("giới hạn khách chỉ được nợ 2 triệu", "sbox/pos_customer_debt_limit")]
    [InlineData("thêm logo vào hóa đơn", "sbox/pos_store_info")]
    [InlineData("đổi địa chỉ cửa hàng in trên hóa đơn", "sbox/pos_store_info")]
    // Bài có sẵn, thêm từ khóa
    [InlineData("kết nối tingee", "pos/pos_bank_account")]
    [InlineData("gộp hai bàn lại", "sbox/pos_table_transfer_merge_split")]
    [InlineData("khách muốn chia đôi tiền", "sbox/pos_table_transfer_merge_split")]
    [InlineData("thêm topping trà sữa", "pos/pos_toppings")]
    [InlineData("in mã qr cho bàn", "pos/pos_qr_order")]
    // Màn bán hàng
    [InlineData("làm sao lưu tạm đơn để bán cho khách khác", "sbox/pos_hold_bill_tabs")]
    [InlineData("treo đơn hàng", "sbox/pos_hold_bill_tabs")]
    [InlineData("đặt tên cho hóa đơn", "sbox/pos_hold_bill_tabs")]
    [InlineData("nhân viên phục vụ không thấy nút thanh toán", "sbox/pos_send_to_cashier")]
    [InlineData("nhập đơn hôm qua quên bán", "sbox/pos_backdate_sale")]
    [InlineData("mở két tiền", "sbox/pos_open_drawer")] // «két» bị đổi thành «tiền mặt» trước khi tìm
    [InlineData("in lại phiếu bếp bị lỗi", "sbox/pos_print_queue")]
    [InlineData("máy in bếp hỏng chuyển phiếu sang máy khác", "sbox/pos_print_queue")]
    [InlineData("lưu giỏ hàng hay bán để thêm nhanh", "sbox/pos_quick_sell_notes")]
    [InlineData("xem khách này lần trước mua gì", "sbox/pos_customer_purchase_history")]
    [InlineData("gộp 2 dòng cùng món", "sbox/pos_cart_tools")]
    [InlineData("đổi thứ tự món trên màn bán hàng", "sbox/pos_cart_tools")]
    [InlineData("nhập số khách cho bàn", "sbox/pos_guest_count")]
    [InlineData("khách bỏ về xóa bàn thế nào", "sbox/pos_clear_table")]
    [InlineData("báo bàn đang mở trên máy khác", "sbox/pos_draft_lock")]
    [InlineData("phím tắt trên máy pos", "sbox/pos_shortcuts_fullscreen")]
    [InlineData("xem đơn chờ xác nhận chuyển khoản", "sbox/pos_transfer_confirm")]
    [InlineData("giảm giá cả hóa đơn 10%", "pos/pos_sale_pay")]
    [InlineData("khách trả một phần tiền mặt một phần chuyển khoản", "pos/pos_sale_pay")]
    [InlineData("tắt in hóa đơn", "pos/pos_sale_pay")]
    [InlineData("tạo đơn giống đơn cũ", "pos/pos_after_sale")]
    [InlineData("quét mã vạch bằng camera điện thoại", "pos/pos_sales")]
    // Thiết lập bán hàng
    [InlineData("bán nhanh và bán thường khác nhau thế nào", "sbox/pos_sell_settings_overview")]
    [InlineData("quán bán qua 12 giờ đêm thì báo cáo tính ngày nào", "sbox/pos_overnight_business_day")]
    [InlineData("thêm phụ thu phí dịch vụ 5%", "sbox/pos_surcharge_delivery_fee")]
    [InlineData("cài phí ship mặc định", "sbox/pos_surcharge_delivery_fee")]
    [InlineData("tắt bắt buộc chọn bàn khi bán ở đâu", "sbox/pos_sell_settings_overview")]
    [InlineData("thiết lập bán hàng nằm ở đâu", "sbox/pos_sell_settings_overview")]
    [InlineData("đổi mức phụ thu ở chỗ nào", "sbox/pos_surcharge_delivery_fee")]
    [InlineData("chỗ thiết lập mã cửa hàng momo ở đâu", "sbox/pos_momo_speaker")]
    [InlineData("chỗ thiết lập loa momo ở đâu tôi không thấy", "sbox/pos_momo_speaker")]
    [InlineData("chỉnh thuế vat khi bán hàng", "sbox/pos_sell_vat")]
    [InlineData("sắp xếp lại vị trí bàn", "sbox/pos_floor_plan_setup")]
    [InlineData("tạo khu vực và bàn", "sbox/pos_floor_plan_setup")]
    [InlineData("mở bàn bi-a tự bật đèn", "sbox/pos_bida_light")]
    [InlineData("hạng thành viên khách vip", "sbox/pos_loyalty_settings")]
    [InlineData("sửa thông tin cửa hàng trên hóa đơn", "sbox/pos_store_info")]
    // Báo cáo
    [InlineData("xem lãi lỗ tháng này", "sbox/pos_report_directory")]
    [InlineData("báo cáo hàng tồn lâu không bán được", "sbox/pos_report_directory")]
    [InlineData("sổ sách thuế hộ kinh doanh", "sbox/pos_hkd_tax_books")]
    // Quản lý / nhân sự
    [InlineData("tìm thiết lập vat ở đâu", "sbox/sys_settings_hub_tips")]
    [InlineData("không biết vào đâu để thiết lập", "sbox/sys_settings_hub_tips")]
    [InlineData("không thấy mục thiết lập", "sbox/sys_settings_hub_tips")]
    [InlineData("đổi giờ kết thúc ngày làm việc", "sbox/sys_system_params")]
    [InlineData("số cấp duyệt sửa công", "sbox/sys_system_params")]
    [InlineData("bật bản tin sáng gửi doanh thu", "sbox/sys_ai_settings")]
    [InlineData("nhập khóa gemini cho trợ lý", "sbox/sys_ai_settings")]
    [InlineData("cho quản lý chỉ xem chi nhánh của mình", "sbox/sys_data_scope")]
    [InlineData("cảnh báo ca thiếu người", "sbox/hr_staffing_quota")]
    [InlineData("ghi quyết định thăng chức cho nhân viên", "sbox/hr_career_history")]
    [InlineData("theo dõi hợp đồng lao động sắp hết hạn", "sbox/hr_documents")]
    [InlineData("xuất file chuyển lương lên internet banking", "sbox/hr_payroll_payment")]
    [InlineData("giới hạn ứng lương tối đa 50%", "sbox/hr_finance_settings")]
    [InlineData("bật đăng nhập bằng vân tay", "sbox/sys_personal_settings")]
    [InlineData("đổi sang giao diện tối", "sbox/sys_personal_settings")]
    [InlineData("xóa tài khoản của tôi", "sbox/sys_personal_settings")]
    [InlineData("file excel tải về nằm ở đâu", "sbox/sys_downloaded_files")]
    // Chức năng chưa có: trả lời «chưa có», không bịa chỗ bấm
    [InlineData("khách boa tiền tip", "sbox/sys_not_supported")]
    [InlineData("làm tròn tiền thanh toán", "sbox/sys_not_supported")]
    [InlineData("bật xác thực hai lớp", "sbox/sys_not_supported")]
    [InlineData("sao lưu dữ liệu", "sbox/sys_not_supported")]
    [InlineData("đổi màu giao diện", "sbox/sys_not_supported")]
    public void Cau_hoi_tu_nhien_ra_dung_bai(string q, string step) => Assert.Equal(step, Top(q));

    [Fact]
    public void Bai_moi_deu_la_bai_may_chu_co_noi_dung()
    {
        var added = AiAssistantHelpCorpus.All.Where(c => FeatureIds.Contains(c.StepId)).ToList();
        Assert.Equal(FeatureIds.Length, added.Count);
        Assert.All(added, c =>
        {
            Assert.Equal(AiAssistantHelpCorpus.ServerMode, c.Mode);
            Assert.True(c.Bullets.Length >= 3, c.StepId);
            Assert.False(AiAssistantHelpCorpus.HasAppGuide(c), c.StepId);
        });
    }

    [Fact]
    public void Tu_khoa_them_chi_gan_vao_bai_co_that_va_khong_mat_tu_khoa_cu()
    {
        var ids = AiAssistantHelpCorpus.All.Select(c => c.StepId).ToHashSet();
        Assert.Empty(AiAssistantHelpCorpus.FeatureOverlays.Keywords.Keys.Except(ids));
        var tingee = AiAssistantHelpCorpus.All.Single(c => c.StepId == "pos_bank_account");
        Assert.Contains("kết nối tingee", tingee.Keywords);
        Assert.Contains("vietqr", tingee.Keywords); // từ khóa của lớp Overlays vẫn còn
    }

    [Fact]
    public void Chuc_nang_chua_co_noi_ro_chua_co()
    {
        var c = AiAssistantHelpCorpus.All.Single(x => x.StepId == "sys_not_supported");
        Assert.Contains(c.Bullets, b => b.StartsWith("Tiền boa / tip: chưa có", StringComparison.Ordinal));
        Assert.Contains(c.Bullets, b => b.StartsWith("Xác thực hai lớp", StringComparison.Ordinal));
    }

    [Fact]
    public void Hang_thanh_vien_noi_ro_uu_dai_khong_tu_giam_gia()
    {
        var c = AiAssistantHelpCorpus.All.Single(x => x.StepId == "pos_loyalty_settings");
        Assert.Contains("không tự giảm giá", c.Tip);
    }

    [Fact]
    public void Phim_tat_noi_F9_thanh_toan_tren_web_khong_con_bao_chi_la_nhan()
    {
        var c = AiAssistantHelpCorpus.All.Single(x => x.StepId == "pos_shortcuts_fullscreen");
        var text = string.Join(" ", c.Bullets) + " " + c.Tip;
        Assert.Contains("F9", text);
        Assert.DoesNotContain("chỉ là nhãn", text);
    }
}
