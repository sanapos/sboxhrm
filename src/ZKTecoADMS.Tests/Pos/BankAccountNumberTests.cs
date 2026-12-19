using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services.PaymentGateway;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Số tài khoản nhận tiền có CHỮ (tài khoản định danh / gắn loa, vd. thẻ QR Techcombank của hộ kinh doanh):
/// trước đây ô nhập chỉ nhận số nên không khai được. Máy chủ nhận chữ + số, viết hoa, bỏ dấu chấm / khoảng trắng.
/// </summary>
public class BankAccountNumberTests
{
    [Theory]
    [InlineData("ab12cd3400000567", "AB12CD3400000567")]
    [InlineData(" AB12 CD34.0000-0567 ", "AB12CD3400000567")]
    [InlineData("14.17.222222", "1417222222")]
    [InlineData("0123456789", "0123456789")]
    public void Normalize_accepts_letters_and_digits(string raw, string expected)
        => Assert.Equal(expected, BankAccountsController.NormalizeAccountNumber(raw));

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("12")]
    [InlineData("ABCDEFGHIJ0123456789")] // 20 ký tự — VietQR tối đa 19
    [InlineData("12345/678")]
    [InlineData("12345678Đ")]
    public void Normalize_rejects_invalid(string? raw)
        => Assert.Null(BankAccountsController.NormalizeAccountNumber(raw));

    [Fact]
    public void Static_vietqr_with_letter_account_roundtrips()
    {
        // Cấu trúc như thẻ QR tĩnh ngân hàng in sẵn (POI 11, QRIBFTTA, số tài khoản có chữ).
        var tpl = new MomoVietQr.Template("970407", "AB12CD3400000567", MomoVietQr.DefaultService);
        var staticQr = MomoVietQr.BuildDynamic(tpl, 0m, null);
        Assert.Contains("0116AB12CD3400000567", staticQr);
        var parsed = MomoVietQr.TryParseStatic(staticQr);
        Assert.NotNull(parsed);
        Assert.Equal("AB12CD3400000567", parsed!.AccountNumber);
        Assert.Contains("540545000", MomoVietQr.BuildDynamic(parsed, 45000m, "HD7"));
    }
}
