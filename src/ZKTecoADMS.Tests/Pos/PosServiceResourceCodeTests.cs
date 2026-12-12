using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Mã bàn chỉ cần không trùng giữa các bàn chưa xóa: xóa bàn (xóa mềm) rồi tạo lại cùng mã — kể cả «Tạo nhanh»
/// sinh lại mã cũ ở khu khác — phải được; trùng mã bàn đang dùng thì báo rõ, không lỗi 500.
/// </summary>
[Collection("pos-pg")]
public class PosServiceResourceCodeTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static PosSellIndustryController Floor(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosSellIndustryController(db, null!, null!, null!), store);

    async Task<(Guid Store, Guid AreaA, Guid AreaB)> ShopAsync()
    {
        var store = await Fx.NewStoreAsync();
        var a = Guid.NewGuid();
        var b = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosServiceAreas.AddRange(
            new PosServiceArea { Id = a, StoreId = store, Name = "Khu A" },
            new PosServiceArea { Id = b, StoreId = store, Name = "Khu B" });
        await db.SaveChangesAsync();
        return (store, a, b);
    }

    static PosSellIndustryController.ResourceSaveDto Dto(Guid area, string code) => new()
    {
        AreaId = area, Code = code, Name = "Bàn " + code, ResourceKind = "table", Capacity = 4, IsActive = true,
    };

    static string? Error(ActionResult<ZKTecoADMS.Application.Models.AppResponse<object>> r) =>
        r.Result is BadRequestObjectResult { Value: { } v }
            ? v.GetType().GetProperty("Message")?.GetValue(v) as string
            : null;

    [Fact]
    public async Task Xoa_ban_roi_tao_lai_cung_ma_o_khu_khac_duoc()
    {
        if (NoDb) return;
        var (store, areaA, areaB) = await ShopAsync();
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Floor(db, store).CreateResource(Dto(areaA, "KA01"))));

        await using (var db = Fx.NewDb())
            await db.PosServiceResources.Where(r => r.StoreId == store && r.Code == "KA01")
                .ExecuteUpdateAsync(s => s.SetProperty(r => r.Deleted, DateTime.UtcNow));

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Floor(db, store).CreateResource(Dto(areaB, "KA01"))));

        await using (var db = Fx.NewDb())
        {
            Assert.Equal(2, await db.PosServiceResources.IgnoreQueryFilters()
                .CountAsync(r => r.StoreId == store && r.Code == "KA01"));
            Assert.Equal(1, await db.PosServiceResources.CountAsync(
                r => r.StoreId == store && r.Code == "KA01" && r.Deleted == null));
        }
    }

    [Fact]
    public async Task Trung_ma_ban_dang_dung_bao_ro()
    {
        if (NoDb) return;
        var (store, areaA, areaB) = await ShopAsync();
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Floor(db, store).CreateResource(Dto(areaA, "B01"))));
        await using (var db = Fx.NewDb())
            Assert.Equal("Mã bàn/phòng đã tồn tại", Error(await Floor(db, store).CreateResource(Dto(areaB, "B01"))));
    }
}
