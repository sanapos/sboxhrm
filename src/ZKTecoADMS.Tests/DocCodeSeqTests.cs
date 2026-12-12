using Xunit;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Tests;

/// <summary>Mã chứng từ kế tiếp = số lớn nhất đã cấp + 1 (không đếm số phiếu + 1).</summary>
public class DocCodeSeqTests
{
    [Theory]
    [InlineData("CQ-20261212-0003", "CQ-20261212-", 3)]
    [InlineData("PP-20261212-0012", "PP-20261212-", 12)]
    [InlineData("DM-0040", "DM-", 40)]
    [InlineData("KK-20261212-007", "KK-20261212-", 7)]
    [InlineData("CQ-20261211-0009", "CQ-20261212-", 0)] // ngày khác
    [InlineData("CQ-20261212-", "CQ-20261212-", 0)]     // không có số
    [InlineData("CQ-20261212-ABC", "CQ-20261212-", 0)]
    [InlineData("CQ-20261212-0004-b", "CQ-20261212-", 4)] // đuôi lạ sau số
    [InlineData(null, "CQ-", 0)]
    public void Seq_doc_so_sau_tien_to(string? code, string prefix, long expected) =>
        Assert.Equal(expected, DocCodeSeq.Seq(code, prefix));

    [Fact]
    public void Xoa_phieu_giua_ngay_van_cap_so_moi_khong_trung()
    {
        // Còn 0001, 0003 (0002 đã xóa khỏi danh sách): đếm + 1 ra 0003 trùng; lấy số lớn nhất + 1 ra 0004.
        var codes = new[] { "PP-20261212-0001", "PP-20261212-0003" };
        var next = DocCodeSeq.Max(codes, "PP-20261212-") + 1;
        Assert.Equal(4, next);
        Assert.NotEqual(codes.Length + 1, next);
    }

    [Fact]
    public void Danh_sach_rong_bat_dau_tu_1() =>
        Assert.Equal(1, DocCodeSeq.Max([], "DM-") + 1);
}
