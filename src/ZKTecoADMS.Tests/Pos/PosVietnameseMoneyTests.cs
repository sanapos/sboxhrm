using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests.Pos;

public class PosVietnameseMoneyTests
{
    [Theory]
    [InlineData(0, "Không đồng")]
    [InlineData(5, "Năm đồng")]
    [InlineData(500, "Năm trăm đồng")]
    [InlineData(5000, "Năm nghìn đồng")]
    [InlineData(10000, "Mười nghìn đồng")]
    [InlineData(15000, "Mười lăm nghìn đồng")]
    [InlineData(21000, "Hai mươi mốt nghìn đồng")]
    [InlineData(25000, "Hai mươi lăm nghìn đồng")]
    [InlineData(105000, "Một trăm lẻ năm nghìn đồng")]
    [InlineData(1915000, "Một triệu chín trăm mười lăm nghìn đồng")]
    [InlineData(9000000, "Chín triệu đồng")]
    [InlineData(1005000, "Một triệu không trăm lẻ năm nghìn đồng")]
    [InlineData(1015000, "Một triệu không trăm mười lăm nghìn đồng")]
    [InlineData(1000005, "Một triệu không trăm lẻ năm đồng")]
    [InlineData(1000500, "Một triệu năm trăm đồng")]
    [InlineData(2050000, "Hai triệu không trăm năm mươi nghìn đồng")]
    [InlineData(1000000000, "Một tỷ đồng")]
    [InlineData(1002003004, "Một tỷ không trăm lẻ hai triệu không trăm lẻ ba nghìn không trăm lẻ bốn đồng")]
    [InlineData(1500000000000, "Một nghìn năm trăm tỷ đồng")]
    public void InWords_doc_dung(long amount, string expected) =>
        Assert.Equal(expected, PosVietnameseMoney.InWords(amount));
}
