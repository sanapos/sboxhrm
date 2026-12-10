using Xunit;
using ZKTecoADMS.Api.Services.PaymentGateway;

namespace ZKTecoADMS.Tests;

/// <summary>Dấu «Đã xử lý» nhúng cuối TransferContent: không làm mất cờ #AUTO_*, ghi chú chứa «|», vừa 500 ký tự.</summary>
public class TransferReviewTests
{
    static readonly DateTime At = new(2026, 12, 10, 8, 30, 0, DateTimeKind.Utc);

    [Fact]
    public void Apply_parse_strip_round_trip_keeps_auto_flag()
    {
        var c = TransferReview.Apply("MoMo T1 #AUTO_NONE", At, "ql@shop.vn", "Khách bàn 3 | trả trước");
        var info = TransferReview.Parse(c);
        Assert.NotNull(info);
        Assert.Equal(At, info!.At);
        Assert.Equal("ql@shop.vn", info.By);
        Assert.Equal("Khách bàn 3 | trả trước", info.Note);
        Assert.Equal("MoMo T1 #AUTO_NONE", TransferReview.Strip(c));
        Assert.True(MomoAutoConfirm.HasFlag(c, MomoAutoConfirm.FlagNoMatch));
    }

    [Fact]
    public void Reapply_replaces_previous_review()
    {
        var c = TransferReview.Apply("X", At, "a", "lần 1");
        c = TransferReview.Apply(c, At.AddMinutes(5), "b", "lần 2");
        Assert.Equal("b", TransferReview.Parse(c)!.By);
        Assert.Equal("lần 2", TransferReview.Parse(c)!.Note);
        Assert.Equal("X", TransferReview.Strip(c));
    }

    [Fact]
    public void Long_note_is_cut_to_column_size_without_touching_content()
    {
        var content = new string('a', 400) + " #AUTO_DUP";
        var c = TransferReview.Apply(content, At, "x@y.z", new string('n', 300));
        Assert.True(c.Length <= TransferReview.MaxContentLength);
        Assert.Equal(content, TransferReview.Strip(c));
        Assert.NotNull(TransferReview.Parse(c));
    }

    [Fact]
    public void No_review_parses_null_and_strip_is_identity()
    {
        Assert.Null(TransferReview.Parse("MoMo #AUTO_OK"));
        Assert.Equal("MoMo #AUTO_OK", TransferReview.Strip("MoMo #AUTO_OK"));
        Assert.Null(TransferReview.Parse(null));
    }

    [Fact]
    public void Remark_auto_flag_keeps_review_last()
    {
        var c = TransferReview.Apply("ND #AUTO_NONE", At, "a", "ghi chú");
        var re = MomoAutoConfirm.Mark(c, MomoAutoConfirm.MatchKind.Single);
        Assert.Equal("ghi chú", TransferReview.Parse(re)!.Note);
        Assert.True(MomoAutoConfirm.HasFlag(re, MomoAutoConfirm.FlagSoftMatched));
        Assert.False(MomoAutoConfirm.HasFlag(re, MomoAutoConfirm.FlagNoMatch));
    }
}
