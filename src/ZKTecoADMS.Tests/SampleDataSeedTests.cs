using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Identity.EntityFrameworkCore;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Tests.Pos;

namespace ZKTecoADMS.Tests;

/// <summary>Cài dữ liệu mẫu nhân sự sau khi đăng ký: dùng lại ca và ngày lễ mặc định, không tạo trùng.</summary>
[Collection("pos-pg")]
public class SampleDataSeedTests(PosPgFixture fx)
{
    static readonly TimeSpan H8 = new(8, 0, 0), H17 = new(17, 0, 0);

    static SampleDataController Controller(ZKTecoDbContext db, Guid store) => PosPgFixture.As(new SampleDataController(db,
        new UserManager<ApplicationUser>(
            new UserStore<ApplicationUser, IdentityRole<Guid>, ZKTecoDbContext, Guid>(db), null!,
            new PasswordHasher<ApplicationUser>(), [], [], new UpperInvariantLookupNormalizer(), new IdentityErrorDescriber(),
            null!, NullLogger<UserManager<ApplicationUser>>.Instance),
        NullLogger<SampleDataController>.Instance), store);

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    static EfRepository<T> Repo<T>(ZKTecoDbContext db) where T : Entity<Guid> =>
        new(db, NullLogger<EfRepository<T>>.Instance, new NoTenant());

    static void AssertOk<T>(ActionResult<T> r)
    {
        var o = Assert.IsType<OkObjectResult>(r.Result);
        Assert.NotNull(o.Value);
    }

    async Task<(Guid Store, string Code)> NewStoreAsync(bool withDefaults)
    {
        var id = await fx.NewStoreAsync();
        await using var db = fx.NewDb();
        await db.Users.Where(u => u.StoreId == id).ExecuteUpdateAsync(s => s.SetProperty(u => u.Role, "Admin"));
        foreach (var role in new[] { "Manager", "Employee" })
            if (!await db.Roles.AnyAsync(r => r.Name == role))
                db.Roles.Add(new IdentityRole<Guid> { Id = Guid.NewGuid(), Name = role, NormalizedName = role.ToUpperInvariant() });
        await db.SaveChangesAsync();
        if (withDefaults)
        {
            var owner = await db.Users.Where(u => u.StoreId == id).Select(u => u.Id).SingleAsync();
            // Như RegisterCommandHandler khi tạo cửa hàng.
            await StoreDefaultSetupSeeder.SeedSettingsIfEmptyAsync(id, owner,
                Repo<ShiftTemplate>(db), Repo<Holiday>(db), Repo<PenaltySetting>(db),
                Repo<Allowance>(db));
        }
        return (id, await db.Stores.Where(s => s.Id == id).Select(s => s.Code).SingleAsync());
    }

    [Fact]
    public async Task Cua_hang_da_co_ca_mac_dinh_thi_dung_lai_khong_tao_ca_trung_ten()
    {
        if (fx.ConnectionString == null) return;
        var (store, code) = await NewStoreAsync(withDefaults: true);
        await using (var db = fx.NewDb()) AssertOk(await Controller(db, store).SeedSampleData(code, CancellationToken.None));

        await using var q = fx.NewDb();
        var shifts = await q.ShiftTemplates.IgnoreQueryFilters().Where(s => s.StoreId == store).ToListAsync();
        Assert.Equal(["Ca chiều", "Ca hành chính", "Ca sáng", "Ca đêm"], shifts.Select(s => s.Name).Order(StringComparer.Ordinal));
        // Lịch và giờ chấm mẫu 08:00–17:00 nằm ở «Ca hành chính», không ở «Ca sáng» 06:00–14:00.
        var office = shifts.Single(s => s.Name == "Ca hành chính");
        var schedules = await q.WorkSchedules.IgnoreQueryFilters().Where(s => s.StoreId == store).ToListAsync();
        Assert.NotEmpty(schedules);
        Assert.All(schedules, s => Assert.Equal((office.Id, H8, H17), (s.ShiftId, s.StartTime, s.EndTime)));

        var holidays = await q.Holidays.IgnoreQueryFilters().Where(h => h.StoreId == store).ToListAsync();
        Assert.Equal(VietnamHolidays.GetDefaultHolidays(DateTime.UtcNow.Year).Count, holidays.Count);
        Assert.Equal(holidays.Count, holidays.Select(h => h.Date).Distinct().Count());

        // Xóa dữ liệu mẫu: ca và ngày lễ mặc định của cửa hàng còn nguyên.
        await using (var db = fx.NewDb()) AssertOk(await Controller(db, store).DeleteSampleData(code, CancellationToken.None));
        Assert.Equal(4, await q.ShiftTemplates.IgnoreQueryFilters().CountAsync(s => s.StoreId == store));
        Assert.Equal(holidays.Count, await q.Holidays.IgnoreQueryFilters().CountAsync(h => h.StoreId == store));
        Assert.False(await q.WorkSchedules.IgnoreQueryFilters().AnyAsync(s => s.StoreId == store));
    }

    [Fact]
    public async Task Cua_hang_chua_co_ca_thi_tao_du_ca_va_ngay_le()
    {
        if (fx.ConnectionString == null) return;
        var (store, code) = await NewStoreAsync(withDefaults: false);
        await using (var db = fx.NewDb()) AssertOk(await Controller(db, store).SeedSampleData(code, CancellationToken.None));

        await using var q = fx.NewDb();
        var shifts = await q.ShiftTemplates.IgnoreQueryFilters().Where(s => s.StoreId == store).ToListAsync();
        Assert.Equal(["Ca chiều", "Ca sáng", "Ca đêm"], shifts.Select(s => s.Name).Order(StringComparer.Ordinal));
        Assert.Equal((H8, H17), shifts.Where(s => s.Name == "Ca sáng").Select(s => (s.StartTime, s.EndTime)).Single());
        // Giỗ Tổ theo âm lịch của đúng năm, không ghi cứng 18/4.
        var expected = VietnamHolidays.GetDefaultHolidays(DateTime.UtcNow.Year).Select(h => h.Date).Order();
        Assert.Equal(expected, (await q.Holidays.IgnoreQueryFilters().Where(h => h.StoreId == store).ToListAsync()).Select(h => h.Date).Order());
    }

    [Theory]
    [InlineData("Ca sáng", 8, 17, "Ca hành chính")] // cùng giờ thắng cùng tên
    [InlineData("ca chiều ", 13, 21, "Ca chiều")]   // không cùng giờ → cùng tên
    [InlineData("Ca gãy", 9, 12, null)]
    public void Chon_ca_da_co(string name, int from, int to, string? expected)
    {
        static ShiftTemplate S(string n, int a, int b) => new() { Name = n, StartTime = TimeSpan.FromHours(a), EndTime = TimeSpan.FromHours(b) };
        var have = new[] { S("Ca sáng", 6, 14), S("Ca hành chính", 8, 17), S("Ca chiều", 14, 22) };
        Assert.Equal(expected, SampleDataController.SameShift(have, S(name, from, to))?.Name);
    }
}
