using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Ghi chú đơn trên tem dán ly: chỉ phần quán / khách gõ. Các ca này trùng với bài thử
/// «Ghi chú đơn trên tem» của hai app — đổi một bên phải đổi cả hai.
/// </summary>
public class PosOrderNoteTextTests
{
    [Theory]
    [InlineData(null, "")]
    [InlineData("  ", "")]
    [InlineData("Ít ngọt cả đơn", "Ít ngọt cả đơn")]
    [InlineData("Giao tầng 5\n gọi trước", "Giao tầng 5 gọi trước")]
    [InlineData("QR online — quán gọi lại xác nhận.", "")]
    [InlineData("QR online — quán gọi lại xác nhận. Không hành · GPS 10.77123,106.70123", "Không hành")]
    [InlineData("QR online — quán gọi lại xác nhận. GPS 10,77123,106,70", "")]
    [InlineData("[ĐẶT NGOÀI GIỜ — xử lý khi mở cửa 07:00] QR online — quán gọi lại xác nhận. Nhiều đá", "Nhiều đá")]
    [InlineData("Cọc đã thu: 200.000đ", "")]
    [InlineData("Sinh nhật bé An · Cọc đã thu: 200.000đ", "Sinh nhật bé An")]
    [InlineData("Tách từ HD000123", "")]
    [InlineData("Máy khác gọi thêm lúc mất mạng — tách từ HD000123, chưa thu", "")]
    [InlineData("Ít đá | Bán offline — cần xem lại: giá đổi; hết hàng", "Ít đá")]
    [InlineData("Bán offline — cần xem lại: giá đổi", "")]
    public void Label_keeps_only_what_people_typed(string? note, string expected) =>
        Assert.Equal(expected, PosOrderNoteText.ForLabel(note));

    /// <summary>Phiếu bếp máy chủ tự gửi (đơn online, đơn trả chuyển khoản) mang ghi chú đơn như phiếu thu ngân gửi.</summary>
    [Fact]
    public void Kitchen_slip_from_the_server_carries_the_order_note()
    {
        Assert.Null(PosOrderNoteText.SlipInfo("QR online — quán gọi lại xác nhận."));
        Assert.Null(PosOrderNoteText.SlipInfo(null));
        Assert.Equal("{\"orderNote\":\"It cay\"}", System.Text.Json.JsonSerializer.Serialize(
            PosOrderNoteText.SlipInfo("QR online — quán gọi lại xác nhận. It cay · GPS 10.77123,106.70123")));
    }

    [Fact]
    public void Dish_note_comes_first_and_repeated_text_prints_once()
    {
        Assert.Null(PosOrderNoteText.LabelNote(" ", null));
        Assert.Equal("Ít đá", PosOrderNoteText.LabelNote("Ít đá", ""));
        Assert.Equal("Mang đi", PosOrderNoteText.LabelNote(null, "Mang đi"));
        Assert.Equal("Ít đá · Mang đi", PosOrderNoteText.LabelNote("Ít đá", "Mang đi"));
        Assert.Equal("Ít đá, mang đi", PosOrderNoteText.LabelNote("Ít đá, mang đi", "Mang đi"));
    }
}
