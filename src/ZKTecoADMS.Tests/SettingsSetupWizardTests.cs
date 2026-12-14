using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Trình «Bắt đầu bán hàng» + «Việc cần làm» phần bán hàng + mặc định theo ngành không ghi đè lựa chọn tay.
/// </summary>
public class SettingsSetupWizardTests
{
    // ── Việc cần làm ──────────────────────────────────────────────────────────

    [Fact]
    public void Pos_health_rules()
    {
        Assert.Equal("todo", SettingsHealthController.Products(0).Status);
        Assert.Equal("ok", SettingsHealthController.Products(3).Status);

        Assert.Null(SettingsHealthController.Floor(PosSellProfile.Retail, true, 0));      // bán lẻ không có sơ đồ
        Assert.Null(SettingsHealthController.Floor(PosSellProfile.Restaurant, false, 0)); // đã tắt bàn phục vụ
        Assert.Equal("todo", SettingsHealthController.Floor(PosSellProfile.Restaurant, true, 0)!.Status);
        Assert.Equal("Chưa có phòng", SettingsHealthController.Floor(PosSellProfile.RoomHourly, true, 0)!.Text);
        Assert.Equal("ok", SettingsHealthController.Floor(PosSellProfile.Salon, true, 4)!.Status);

        // Không bắt buộc → «tip» (không tính vào tiến độ).
        Assert.Equal("tip", SettingsHealthController.StaffAccounts(0).Status);
        Assert.Equal("ok", SettingsHealthController.StaffAccounts(2).Status);
        Assert.Equal("tip", SettingsHealthController.CashierShift(PosSellProfile.Restaurant, false)!.Status);
        Assert.Null(SettingsHealthController.CashierShift(PosSellProfile.Retail, false));
        Assert.Equal("ok", SettingsHealthController.CashierShift(PosSellProfile.Retail, true)!.Status);
    }

    [Theory]
    [InlineData(0, false, 0, 400, true)]   // chưa có món → luôn mở (kể cả cửa hàng cũ)
    [InlineData(5, false, 0, 1, false)]    // bán lẻ có hàng
    [InlineData(5, true, 0, 3, true)]      // quán mới chưa có bàn
    [InlineData(5, true, 0, 90, false)]    // quán cũ bán mang đi không bàn → không làm phiền
    [InlineData(5, true, 8, 1, false)]
    public void Needs_setup(int products, bool usesFloor, int resources, int ageDays, bool expected) =>
        Assert.Equal(expected, SettingsHealthController.NeedsSetup(products, usesFloor, resources, ageDays));

    static (ZKTecoDbContext db, IServiceProvider sp) NewDb()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        var sp = services.BuildServiceProvider();
        return (sp.CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>(), sp);
    }

    static SettingsHealthController Controller(ZKTecoDbContext db, IServiceProvider sp, Guid store) => new(db)
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                RequestServices = sp,
                User = new ClaimsPrincipal(new ClaimsIdentity([new Claim(ClaimTypeNames.StoreId, store.ToString())], "t")),
            },
        },
    };

    [Fact]
    public async Task Setup_endpoint_counts_sellable_items_tables_and_staff()
    {
        var (db, sp) = NewDb();
        var store = Guid.NewGuid();
        var other = Guid.NewGuid();
        db.Stores.Add(new Store { Id = store, Name = "Quán mới", Code = "quanmoi", CreatedAt = DateTime.UtcNow.AddDays(-2) });
        db.PosStoreSellSettings.Add(new PosStoreSellSettings
            { Id = Guid.NewGuid(), StoreId = store, SellProfile = PosSellProfile.Restaurant, EnableResources = true });
        void P(Guid s, PosProductType t, bool active = true, DateTime? deleted = null) => db.PosProducts.Add(new PosProduct
            { Id = Guid.NewGuid(), StoreId = s, Name = $"{t}", ProductType = t, IsActive = active, Deleted = deleted });
        P(store, PosProductType.Goods);
        P(store, PosProductType.Combo);
        P(store, PosProductType.Material);                       // nguyên liệu không tính
        P(store, PosProductType.Topping);                        // topping không tính
        P(store, PosProductType.Goods, deleted: DateTime.UtcNow); // đã xóa
        P(store, PosProductType.Goods, active: false);            // ngừng bán
        P(other, PosProductType.Goods);                           // cửa hàng khác
        void U(string role, bool active = true) => db.Users.Add(new ApplicationUser
        {
            Id = Guid.NewGuid(), UserName = Guid.NewGuid().ToString("N"), FirstName = role, LastName = "TK", Role = role, StoreId = store, IsActive = active,
        });
        U("Admin");
        U("Cashier");
        U("Waiter", active: false);
        U("Agent");
        await db.SaveChangesAsync();

        var ctl = Controller(db, sp, store);
        var ok = Assert.IsType<OkObjectResult>((await ctl.Setup()).Result);
        var st = ((AppResponse<SettingsHealthController.SetupStatus>)ok.Value!).Data!;
        Assert.Equal(2, st.Products);
        Assert.Equal(0, st.Resources);
        Assert.Equal(1, st.StaffAccounts);
        Assert.True(st.UsesFloor);
        Assert.Equal("Restaurant", st.SellProfile);
        Assert.True(st.NeedsSetup); // quán mới, F&B, chưa có bàn

        var health = Assert.IsType<OkObjectResult>((await ctl.Get()).Result);
        var items = ((AppResponse<List<SettingsHealthController.HealthItem>>)health.Value!).Data!.ToDictionary(i => i.Key);
        Assert.Equal("ok", items["products"].Status);
        Assert.Equal("todo", items["floor"].Status);
        Assert.Equal("ok", items["accounts"].Status);
        Assert.Equal("tip", items["cashierShift"].Status);
    }

    [Fact]
    public async Task Setup_endpoint_store_without_sell_settings_is_retail()
    {
        var (db, sp) = NewDb();
        var store = Guid.NewGuid();
        db.Stores.Add(new Store { Id = store, Name = "Cũ", Code = "cu", CreatedAt = DateTime.UtcNow.AddYears(-1) });
        await db.SaveChangesAsync();
        var ok = Assert.IsType<OkObjectResult>((await Controller(db, sp, store).Setup()).Result);
        var st = ((AppResponse<SettingsHealthController.SetupStatus>)ok.Value!).Data!;
        Assert.Equal("Retail", st.SellProfile);
        Assert.False(st.UsesFloor);
        Assert.True(st.NeedsSetup); // chưa có hàng
        Assert.True(st.StoreAgeDays >= 360);
    }

    // ── Mặc định theo ngành ───────────────────────────────────────────────────

    static PosStoreSellSettings Store(PosSellProfile p)
    {
        var s = PosSellProfileDefaults.Create(Guid.NewGuid(), "t", p);
        return s;
    }

    [Fact]
    public void Create_applies_all_defaults()
    {
        var s = Store(PosSellProfile.Restaurant);
        Assert.True(s.ShowFloorPlan);
        Assert.True(s.AllowProvisionalBill);
        Assert.True(s.EnableMultiDeviceDraftLock);
        Assert.True(s.PromptGuestCountOnOpen);
        var h = Store(PosSellProfile.Hotel);
        Assert.Equal(12, h.ReportDayStartHour);
    }

    [Fact]
    public void Switch_profile_untouched_options_follow_new_profile()
    {
        var s = Store(PosSellProfile.Restaurant);
        s.SellProfile = PosSellProfile.Gym;
        PosSellProfileDefaults.Apply(s, PosSellProfile.Restaurant, []);
        Assert.False(s.ShowFloorPlan);            // cấu trúc theo ngành mới
        Assert.True(s.EnableSessionPacks);
        Assert.False(s.AllowProvisionalBill);     // chưa chỉnh tay → theo gym
        Assert.False(s.EnableMultiDeviceDraftLock);
        Assert.False(s.PromptGuestCountOnOpen);
    }

    [Fact]
    public void Switch_profile_keeps_options_changed_by_hand()
    {
        // Cửa hàng cũ (chưa có danh sách): giá trị khác mặc định ngành cũ = đã tự chỉnh.
        var s = Store(PosSellProfile.Restaurant);
        s.AllowProvisionalBill = false;
        s.ReportDayStartHour = 5;
        s.SellProfile = PosSellProfile.Hotel;
        PosSellProfileDefaults.Apply(s, PosSellProfile.Restaurant, []);
        Assert.False(s.AllowProvisionalBill);     // giữ
        Assert.Equal(5, s.ReportDayStartHour);    // giữ (không đè 12 của khách sạn)
        Assert.True(s.RequireResourceOnSale);     // cấu trúc vẫn theo khách sạn

        // Có danh sách: tự chỉnh về đúng giá trị mặc định cũng được giữ.
        var t = Store(PosSellProfile.Restaurant);
        t.SellProfile = PosSellProfile.Gym;
        PosSellProfileDefaults.Apply(t, PosSellProfile.Restaurant, [PosSellProfileDefaults.KeyDraftLock]);
        Assert.True(t.EnableMultiDeviceDraftLock);
        Assert.False(t.AllowProvisionalBill);
    }

    [Fact]
    public void Salon_commission_only_when_not_turned_off_by_hand()
    {
        var s = Store(PosSellProfile.Retail);
        s.SellProfile = PosSellProfile.Salon;
        PosSellProfileDefaults.Apply(s, PosSellProfile.Retail, []);
        Assert.True(s.EnableStaffCommission);

        var t = Store(PosSellProfile.Retail);
        t.SellProfile = PosSellProfile.Salon;
        PosSellProfileDefaults.Apply(t, PosSellProfile.Retail, [PosSellProfileDefaults.KeyStaffCommission]);
        Assert.False(t.EnableStaffCommission);
    }

    [Fact]
    public void Manual_flags_json()
    {
        Assert.Empty(PosSellProfileDefaults.ReadManualFlags(null));
        Assert.Empty(PosSellProfileDefaults.ReadManualFlags("{bad"));
        var j = PosSellProfileDefaults.WithManualFlags("""{"sellTax":{"vatRate":8}}""", ["allowProvisionalBill"]);
        Assert.Contains("\"sellTax\"", j);
        Assert.Equal(["allowProvisionalBill"], PosSellProfileDefaults.ReadManualFlags(j));
        j = PosSellProfileDefaults.WithManualFlags(j, ["allowProvisionalBill", "reportDayStartHour"]);
        Assert.Equal(["allowProvisionalBill", "reportDayStartHour"], PosSellProfileDefaults.ReadManualFlags(j));
        Assert.Equal("{bad", PosSellProfileDefaults.WithManualFlags("{bad", ["x"])); // JSON hỏng: giữ nguyên
        Assert.Equal("""{"a":1}""", PosSellProfileDefaults.WithManualFlags("""{"a":1}""", []));

        // Máy gửi ExtraJson thiếu danh sách → giữ danh sách trên máy chủ, ExtraJson không bị coi là đổi.
        var kept = PosSellProfileDefaults.KeepManualFlags("""{"sellTax":{"vatRate":8}}""", j);
        Assert.Equal(["allowProvisionalBill", "reportDayStartHour"], PosSellProfileDefaults.ReadManualFlags(kept));
        Assert.Equal(j, PosSellProfileDefaults.KeepManualFlags(j, j));
        Assert.Empty(ZKTecoADMS.Api.Services.SellSettingsAccess.ChangedExtraKeys(j, kept));
    }

    [Fact]
    public void Changed_preference_keys()
    {
        var s = Store(PosSellProfile.Restaurant);
        var before = PosSellProfileDefaults.ReadPreferences(s);
        s.EnableMultiDeviceDraftLock = false;
        s.ReportDayStartHour = 4;
        s.EnableCashierShift = true; // không thuộc tùy chọn theo ngành
        Assert.Equal([PosSellProfileDefaults.KeyDraftLock, PosSellProfileDefaults.KeyReportDayStartHour],
            PosSellProfileDefaults.ChangedPreferenceKeys(before, s));
    }
}
