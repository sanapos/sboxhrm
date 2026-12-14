using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Danh sách hóa đơn: thẻ tóm tắt (completedTotal) cộng số khách phải trả — hàng + VAT + phụ thu + phí giao —
/// khớp cột «Tổng» từng dòng trên app, không chỉ tiền hàng.
/// </summary>
[Collection("pos-pg")]
public class PosSalesListPayableTotalTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Fact]
    public async Task Tong_danh_sach_gom_VAT_phu_thu_phi_giao()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 100, 0, 80000);
        var dto = new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(p.Id, 1, null, 80000, null)], 0, 80000, "Tiền mặt", null, null, null,
            Payments: [new PosSalesController.SalePaymentInputDto(80000, "Tiền mặt")]);
        string orderNo;
        await using (var db = Fx.NewDb())
            orderNo = Data(await Sales(db, store).CreateSale(dto)).OrderNo;
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.StoreId == store && o.OrderNo == orderNo)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(o => o.VatAmount, 0m)
                    .SetProperty(o => o.SurchargeAmount, 8000m)
                    .SetProperty(o => o.DeliveryFee, 2000m));

        await using (var db2 = Fx.NewDb())
        {
            var data = Data(await Sales(db2, store).GetSales(null, "Completed", null, null, null, null, null, null, null, null,
                null, null, null, null, null, null, null));
            using var doc = JsonDocument.Parse(JsonSerializer.Serialize(data));
            var root = doc.RootElement;
            var el = root.TryGetProperty("completedTotal", out var a) ? a : root.GetProperty("CompletedTotal");
            Assert.Equal(90000m, el.GetDecimal());
            // Từng dòng phải có phụ thu / phí giao để app tính cột «Tổng» = số phải trả.
            var items = root.TryGetProperty("items", out var it) ? it : root.GetProperty("Items");
            var row = items[0];
            decimal Prop(string camel) => (row.TryGetProperty(camel, out var v) ? v
                : row.GetProperty(char.ToUpperInvariant(camel[0]) + camel[1..])).GetDecimal();
            Assert.Equal(8000m, Prop("surchargeAmount"));
            Assert.Equal(2000m, Prop("deliveryFee"));
        }
    }
}
