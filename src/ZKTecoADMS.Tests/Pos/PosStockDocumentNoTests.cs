using Xunit;
using ZKTecoADMS.Api.Controllers;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Số chứng từ kho / phiếu trả (TH…) ghi ngày theo giờ Việt Nam như mã HĐ.</summary>
public class PosStockDocumentNoTests
{
    [Fact]
    public void Ngay_tren_ma_theo_gio_viet_nam()
    {
        // 14/12 18:30 UTC = 15/12 01:30 giờ VN → mã phải ghi 261215 (trước ghi 261214).
        Assert.Equal("261215", PosStockDocumentNo.DatePart(new DateTime(2026, 12, 14, 18, 30, 0, DateTimeKind.Utc)));
        // Kind Unspecified (mặt số UTC từ DB) cũng quy đổi như UTC.
        Assert.Equal("261215", PosStockDocumentNo.DatePart(new DateTime(2026, 12, 14, 17, 0, 0)));
        // Trước 17h UTC vẫn cùng ngày.
        Assert.Equal("261214", PosStockDocumentNo.DatePart(new DateTime(2026, 12, 14, 16, 59, 0, DateTimeKind.Utc)));
    }

    [Fact]
    public void Phieu_tra_hang_dung_ngay_hom_nay_gio_vn()
    {
        var no = PosStockDocumentNo.NewReturn();
        var vnToday = DateTime.UtcNow.AddHours(7).ToString("yyMMdd");
        Assert.StartsWith("TH", no);
        // Lượt chạy rơi đúng nửa đêm giờ VN thì ngày có thể vừa đổi — chấp nhận cả ngày trước đó.
        var vnYesterday = DateTime.UtcNow.AddHours(7).AddMinutes(-1).ToString("yyMMdd");
        Assert.True(no[2..8] == vnToday || no[2..8] == vnYesterday, no);
        Assert.Equal(12, no.Length);
    }
}
