using Xunit;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Cột PaymentMethod của đơn bán chỉ 50 ký tự. Màn bán ghi «&lt;tên ngân hàng đầy đủ&gt; &lt;số TK&gt;» → quá 50 → lưu đơn
/// lỗi 22001, thu ngân bấm thanh toán QR thấy «lỗi hệ thống» (sboxpos.com 22/12/2026).
/// </summary>
public class PosPaymentMethodLabelFitTests
{
    [Theory]
    [InlineData(null, "Tiền mặt")]
    [InlineData("  ", "Tiền mặt")]
    [InlineData("Tiền mặt", "Tiền mặt")]
    [InlineData("Vietcombank 0123456789", "Vietcombank 0123456789")]
    [InlineData("Tiền mặt + MB 0123456789", "Tiền mặt + MB 0123456789")]
    public void Short_labels_unchanged(string? raw, string expected) =>
        Assert.Equal(expected, PosFinanceSyncHelper.FitPaymentMethodLabel(raw));

    [Fact]
    public void Full_bank_name_keeps_account_number_and_stays_bank_transfer()
    {
        const string raw = "Ngân hàng TMCP Ngoại thương Việt Nam (Vietcombank) 1234567890123";
        var fit = PosFinanceSyncHelper.FitPaymentMethodLabel(raw);
        Assert.True(fit.Length <= PosFinanceSyncHelper.PaymentMethodMaxLength, fit);
        Assert.EndsWith(" 1234567890123", fit);
        Assert.StartsWith("Ngân hàng TMCP", fit);
        Assert.Equal(PaymentMethodType.BankTransfer, PosFinanceSyncHelper.ParsePaymentMethod(fit));
    }

    [Fact]
    public void Split_payment_keeps_every_part_and_cash()
    {
        const string raw = "Tiền mặt + Ngân hàng TMCP Đầu tư và Phát triển Việt Nam 8888888888 + Tingee";
        var fit = PosFinanceSyncHelper.FitPaymentMethodLabel(raw);
        Assert.True(fit.Length <= PosFinanceSyncHelper.PaymentMethodMaxLength, fit);
        var parts = fit.Split(" + ");
        Assert.Equal(3, parts.Length);
        Assert.Equal("Tiền mặt", parts[0]);
        Assert.Equal("Tingee", parts[2]);
        Assert.Contains("8888888888", parts[1]);
    }

    [Fact]
    public void Long_label_without_number_is_cut_with_ellipsis()
    {
        var raw = new string('x', 80);
        var fit = PosFinanceSyncHelper.FitPaymentMethodLabel(raw);
        Assert.Equal(PosFinanceSyncHelper.PaymentMethodMaxLength, fit.Length);
        Assert.EndsWith("…", fit);
    }

    [Fact]
    public void Many_long_parts_never_exceed_column()
    {
        var raw = string.Join(" + ", Enumerable.Range(0, 7).Select(i => $"Ngân hàng thương mại cổ phần số {i} 99999999{i}"));
        var fit = PosFinanceSyncHelper.FitPaymentMethodLabel(raw);
        Assert.True(fit.Length <= PosFinanceSyncHelper.PaymentMethodMaxLength, fit);
    }

    [Fact]
    public void Fallback_is_used_for_tingee()
    {
        Assert.Equal("Tingee", PosFinanceSyncHelper.FitPaymentMethodLabel("", "Tingee"));
    }
}
