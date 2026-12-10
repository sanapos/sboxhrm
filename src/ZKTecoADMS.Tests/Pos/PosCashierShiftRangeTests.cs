using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Danh sách ca cho «Tổng kết cuối ngày»: ca giao với kỳ (kể cả ca mở từ hôm trước còn chạy) phải được tính.
/// Trước đây chỉ lấy ca MỞ trong kỳ → ca mở 09/11 chưa đóng hiện «Ca thu ngân trong kỳ (0)» ngày 10/12.
/// </summary>
public class PosCashierShiftRangeTests
{
    static readonly DateTime From = new(2026, 12, 9, 17, 0, 0, DateTimeKind.Utc);  // 00:00 10/12 giờ VN
    static readonly DateTime To = new(2026, 12, 10, 17, 0, 0, DateTimeKind.Utc);

    static PosCashierShift Shift(string note, DateTime opened, DateTime? closed) => new()
    {
        Id = Guid.NewGuid(),
        StoreId = Guid.NewGuid(),
        OpenedAt = opened,
        ClosedAt = closed,
        Status = closed == null ? "Open" : "Closed",
        Note = note,
    };

    static List<string> Pick(params PosCashierShift[] shifts) =>
        PosCashierShiftsController.OverlappingRange(shifts.AsQueryable(), From, To)
            .Select(s => s.Note!)
            .ToList();

    [Fact]
    public void Ca_mo_tu_thang_truoc_chua_dong_van_tinh_trong_ky()
    {
        var picked = Pick(Shift("dang-mo-tu-09-11", From.AddDays(-31), null));
        Assert.Equal(["dang-mo-tu-09-11"], picked);
    }

    [Fact]
    public void Ca_mo_hom_truoc_dong_trong_ky_van_tinh()
    {
        var picked = Pick(Shift("qua-dem", From.AddHours(-3), From.AddHours(2)));
        Assert.Equal(["qua-dem"], picked);
    }

    [Fact]
    public void Ca_mo_trong_ky_van_tinh_nhu_cu()
    {
        var picked = Pick(Shift("trong-ky", From.AddHours(8), From.AddHours(12)));
        Assert.Equal(["trong-ky"], picked);
    }

    [Fact]
    public void Ca_da_dong_truoc_ky_hoac_mo_sau_ky_khong_tinh()
    {
        var picked = Pick(
            Shift("dong-hom-qua", From.AddHours(-10), From.AddHours(-1)),
            Shift("mo-ngay-mai", To.AddHours(1), null));
        Assert.Empty(picked);
    }
}
