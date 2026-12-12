using Xunit;
using ZKTecoADMS.Api.Services.Shipping;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Báo cáo vận chuyển: các nhóm trạng thái (đã giao / đang xử lý / hoàn / hủy) cộng lại đúng số vận đơn.</summary>
public class PosRepBShippingSummaryTests
{
    static ShippingReportRow Row(string? status, int failCount = 0) => new(
        Guid.NewGuid(), "HD" + Guid.NewGuid().ToString("N")[..5], "Khách", null, ShippingCarrierCodes.Ghn,
        "GHN", "TRK", null, status, ShipmentStatus.Label(status), 30000m, 25000m, ShippingFeePayer.Shop, 0m,
        DateTime.UtcNow.AddDays(-2), DateTime.UtcNow, null, failCount, null, null, null, null, null, null);

    [Fact]
    public void Nhom_trang_thai_cong_lai_bang_so_van_don()
    {
        var rows = new List<ShippingReportRow>
        {
            Row(ShipmentStatus.Delivered),
            Row(ShipmentStatus.Delivered, failCount: 1), // giao lại thành công sau 1 lần thất bại
            Row(ShipmentStatus.DeliveryFailed, failCount: 2),
            Row(ShipmentStatus.Issue),                    // sự cố: trước đây không thuộc nhóm nào
            Row(""),                                      // mã rỗng (đơn cũ): trước đây cũng rơi mất
            Row(ShipmentStatus.InTransit),
            Row(ShipmentStatus.Returning),
            Row(ShipmentStatus.Returned),
            Row(ShipmentStatus.Cancelled),
        };
        var s = PosShippingService.Summarize("all", "Tất cả", rows);
        Assert.Equal(9, s.Shipments);
        Assert.Equal(2, s.Delivered);
        Assert.Equal(4, s.InProgress); // giao thất bại + sự cố + mã rỗng + đang vận chuyển
        Assert.Equal(s.Shipments, s.Delivered + s.InProgress + s.Returning + s.Returned + s.Cancelled);
        Assert.Equal(2, s.FailedOrders);
        Assert.Equal(3, s.FailedAttempts);
    }
}

/// <summary>Báo cáo đặt chỗ: lịch đã xóa mềm không đếm, không cộng cọc.</summary>
[Collection("pos-pg")]
public class PosRepBReservationReportTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Fact]
    public async Task Bao_cao_dat_cho_bo_lich_da_dat_da_xoa()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var vnToday = DateTime.UtcNow.AddHours(7).Date;
        var arrival = DateTime.SpecifyKind(vnToday.AddHours(12 - 7), DateTimeKind.Utc); // 12:00 VN hôm nay
        await using (var db = Fx.NewDb())
        {
            var area = new PosServiceArea { Id = Guid.NewGuid(), StoreId = store, Name = "T1", IsActive = true };
            var res = new PosServiceResource { Id = Guid.NewGuid(), StoreId = store, AreaId = area.Id, Code = "B1", Name = "Bàn 1", IsActive = true };
            db.PosServiceAreas.Add(area);
            db.PosServiceResources.Add(res);
            PosResourceReservation R(string name, PosResourceReservationStatus st, decimal deposit,
                PosReservationDepositStatus ds, DateTime? deleted) => new()
            {
                Id = Guid.NewGuid(), StoreId = store, ResourceId = res.Id, CustomerName = name, GuestCount = 2,
                ReservedAt = arrival.AddHours(-3), ReservedUntil = arrival, Status = st, IsActive = true,
                DepositPaid = deposit, DepositStatus = ds, Deleted = deleted,
            };
            db.PosResourceReservations.AddRange(
                R("Còn hiệu lực", PosResourceReservationStatus.Booked, 100000m, PosReservationDepositStatus.Held, null),
                R("Đã xóa", PosResourceReservationStatus.Booked, 200000m, PosReservationDepositStatus.Held, DateTime.UtcNow),
                R("Đã nhận bàn (ẩn)", PosResourceReservationStatus.Seated, 50000m, PosReservationDepositStatus.Applied, DateTime.UtcNow));
            await db.SaveChangesAsync();
        }

        await using var db2 = Fx.NewDb();
        var day = DateTime.SpecifyKind(vnToday, DateTimeKind.Unspecified);
        var data = Data(await Reports(db2, store).GetReservationsSummary(day, day, dayStartHour: 0));
        object? P(string n) => data.GetType().GetProperty(n)!.GetValue(data);
        // Lịch đã xóa mềm bị bộ lọc chung của DbContext loại (production cũng vậy) — không đếm, không cộng cọc.
        Assert.Equal(1, (int)P("bookedCount")!);
        Assert.Equal(0, (int)P("seatedCount")!);
        Assert.Equal(100000m, (decimal)P("depositHeld")!);
        Assert.Equal(0m, (decimal)P("depositApplied")!);
        var items = ((System.Collections.IEnumerable)P("items")!).Cast<object>().ToList();
        Assert.Single(items);
    }
}
