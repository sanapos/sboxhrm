using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Tests;

/// <summary>Quy tắc gói dịch vụ, khóa cửa hàng và chức danh riêng chốt 27/12/2026.</summary>
public class PackageAndTitleRulesTests
{
    static readonly DateTime Now = new(2026, 12, 27, 3, 0, 0, DateTimeKind.Utc);

    static Store St(DateTime? expiry = null, DateTime? trialStart = null, int trialDays = 0) =>
        new() { Id = Guid.NewGuid(), Name = "S", Code = "s", IsActive = true, ExpiryDate = expiry, TrialStartDate = trialStart, TrialDays = trialDays };

    static ZKTecoDbContext Db() => new(new DbContextOptionsBuilder<ZKTecoDbContext>().UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);

    // ─── Khóa / ngừng cửa hàng ───────────────────────────────────

    [Fact]
    public void Dai_ly_khong_mo_duoc_cua_hang_do_quan_tri_khoa()
    {
        var s = St();
        StoreLicenseHelper.Lock(s, "Nợ phí", StoreLicenseHelper.BySuperAdmin);
        Assert.False(StoreLicenseHelper.AgentCanUnlock(s));
        StoreLicenseHelper.Unlock(s);
        Assert.False(s.IsLocked);
        Assert.Null(s.LockedByRole);

        StoreLicenseHelper.Lock(s, null, StoreLicenseHelper.ByAgent);
        Assert.True(StoreLicenseHelper.AgentCanUnlock(s));

        // Khóa từ trước, không rõ ai khóa → chỉ quản trị mở.
        s.LockedByRole = null;
        Assert.False(StoreLicenseHelper.AgentCanUnlock(s));

        StoreLicenseHelper.SetActive(s, false, StoreLicenseHelper.BySuperAdmin);
        Assert.False(StoreLicenseHelper.AgentCanActivate(s));
        StoreLicenseHelper.SetActive(s, false, StoreLicenseHelper.ByAgent);
        Assert.True(StoreLicenseHelper.AgentCanActivate(s));
    }

    [Fact]
    public void Cong_ngay_ma_con_khoa_thi_phai_nhac()
    {
        var s = St();
        Assert.Null(StoreLicenseHelper.StillBlockedNote(s));
        s.IsLocked = true;
        Assert.Contains("vẫn đang bị khóa", StoreLicenseHelper.StillBlockedNote(s));
        s.IsLocked = false;
        s.IsActive = false;
        Assert.Contains("ngừng hoạt động", StoreLicenseHelper.StillBlockedNote(s));
    }

    // ─── Hạn dùng ────────────────────────────────────────────────

    [Fact]
    public void So_ngay_con_lai_dem_theo_ngay_lich()
    {
        Assert.Equal(0, StoreLicenseHelper.DaysLeft(St(Now.Date.AddHours(1)), Now));
        Assert.Equal(-1, StoreLicenseHelper.DaysLeft(St(Now.Date.AddDays(-1)), Now));
        Assert.Equal(7, StoreLicenseHelper.DaysLeft(St(Now.Date.AddDays(7)), Now));
        Assert.Null(StoreLicenseHelper.DaysLeft(St(), Now));
        Assert.True(StoreLicenseHelper.IsOnTrial(St(trialStart: Now, trialDays: 14)));
        // Đã mua gói (có hạn riêng) thì không còn là dùng thử.
        Assert.False(StoreLicenseHelper.IsOnTrial(St(Now.AddDays(300), Now.AddDays(-5), 14)));
    }

    [Fact]
    public void Doi_goi_khong_bao_gio_rut_ngan_han()
    {
        var con = St(Now.Date.AddDays(200));
        Assert.False(StoreLicenseHelper.ApplyPackageTerm(con, 30, extendTrial: true, Now));
        Assert.Equal(Now.Date.AddDays(200), con.ExpiryDate);

        var khongHan = St();
        Assert.False(StoreLicenseHelper.ApplyPackageTerm(khongHan, 30, true, Now));
        Assert.Null(khongHan.ExpiryDate);

        var het = St(Now.Date.AddDays(-3));
        Assert.True(StoreLicenseHelper.ApplyPackageTerm(het, 365, false, Now));
        Assert.Equal(Now.Date.AddDays(365), het.ExpiryDate);

        var hetGoiVinhVien = St(Now.Date.AddDays(-3), Now.AddDays(-20), 14);
        Assert.True(StoreLicenseHelper.ApplyPackageTerm(hetGoiVinhVien, 0, false, Now));
        Assert.False(StoreLicenseHelper.IsExpired(hetGoiVinhVien, Now));
        Assert.Null(StoreLicenseHelper.DaysLeft(hetGoiVinhVien, Now));

        var thu = St(trialStart: Now.Date.AddDays(-4), trialDays: 14);
        Assert.False(StoreLicenseHelper.ApplyPackageTerm(thu, 365, extendTrial: false, Now));
        Assert.True(StoreLicenseHelper.ApplyPackageTerm(thu, 365, extendTrial: true, Now));
        Assert.Equal(Now.Date.AddDays(365), thu.ExpiryDate);
    }

    [Fact]
    public void So_ngay_dung_thu_khi_dang_ky_theo_goi()
    {
        Assert.Equal(14, StoreLicenseHelper.RegistrationTrialDays(null));
        Assert.Equal(7, StoreLicenseHelper.RegistrationTrialDays(new ServicePackage { Name = "a", TrialDays = 7, DefaultDurationDays = 365 }));
        Assert.Equal(30, StoreLicenseHelper.RegistrationTrialDays(new ServicePackage { Name = "a", TrialDays = 0, DefaultDurationDays = 30 }));
        Assert.Equal(0, StoreLicenseHelper.RegistrationTrialDays(new ServicePackage { Name = "a", TrialDays = 0, DefaultDurationDays = 0 }));
    }

    // ─── Giới hạn ────────────────────────────────────────────────

    static Store InPackage(int users, int devices)
    {
        var p = new ServicePackage { Id = Guid.NewGuid(), Name = "Gói", MaxUsers = users, MaxDevices = devices };
        var s = St();
        s.ServicePackage = p;
        s.ServicePackageId = p.Id;
        return s;
    }

    [Fact]
    public void Dat_gioi_han_cho_cua_hang_co_goi_phai_co_tac_dung()
    {
        var s = InPackage(5, 2);
        StorePackageHelper.SetStoreLimits(s, 20, null);
        Assert.Equal(20, StorePackageHelper.ResolveLimits(s).MaxUsers);
        Assert.Equal(2, StorePackageHelper.ResolveLimits(s).MaxDevices);
        // Đặt lại đúng số của gói = bỏ giới hạn riêng → đổi gói sau này theo gói mới.
        StorePackageHelper.SetStoreLimits(s, 5, null);
        s.ServicePackage!.MaxUsers = 50;
        Assert.Equal(50, StorePackageHelper.ResolveLimits(s).MaxUsers);

        var khongGoi = St();
        StorePackageHelper.SetStoreLimits(khongGoi, 9, 0);
        Assert.Equal((9, 0), (khongGoi.MaxUsers, khongGoi.MaxDevices));
    }

    [Theory]
    [InlineData(10, 20, 20)] // khóa rộng hơn gói → theo khóa
    [InlineData(10, 3, 10)]  // khóa hẹp hơn → theo gói
    [InlineData(10, 0, 0)]   // khóa không giới hạn
    [InlineData(0, 5, 0)]    // gói không giới hạn → giữ không giới hạn
    public void Khoa_ban_quyen_chi_mo_rong_gioi_han(int package, int key, int expected)
    {
        var s = InPackage(package, 1);
        StorePackageHelper.ApplyKeyLimits(s, s.ServicePackage, key, 1, oldUsers: 0, oldDevices: 0);
        Assert.Equal(expected, StorePackageHelper.ResolveLimits(s).MaxUsers);
    }

    [Fact]
    public async Task May_ao_cua_cham_cong_dien_thoai_khong_chiem_suat()
    {
        await using var db = Db();
        var s = St();
        s.MaxDevices = 1;
        Device D(string serial) => new() { Id = Guid.NewGuid(), SerialNumber = serial, DeviceName = serial, StoreId = s.Id, IsActive = true, IsClaimed = true };
        db.AddRange(s, D("MOB-123"), D("MOBILE"));
        await db.SaveChangesAsync();
        var free = new Device { Id = Guid.NewGuid(), SerialNumber = "A1", DeviceName = "A1" };
        Assert.Equal(0, await db.Devices.CountedDevices(s.Id).CountAsync());
        Assert.Null(await StorePackageHelper.DenyTakeDeviceAsync(db, s.Id, free));

        var real = D("ZK1");
        db.Add(real);
        await db.SaveChangesAsync();
        Assert.NotNull(await StorePackageHelper.DenyTakeDeviceAsync(db, s.Id, free));
        Assert.Null(await StorePackageHelper.DenyTakeDeviceAsync(db, s.Id, real)); // máy đang chiếm suất không tính lại
    }

    // ─── Chức năng của gói ───────────────────────────────────────

    [Fact]
    public void Goi_ban_hang_van_tao_tai_khoan_va_phan_quyen_duoc()
    {
        string[] pos = ["PosSell"];
        Assert.True(StorePackageHelper.PackageIncludes(pos, "UserManagement"));
        Assert.True(StorePackageHelper.PackageIncludes(pos, "Role"));
        Assert.False(StorePackageHelper.PackageIncludes(pos, "Payroll"));
        Assert.False(StorePackageHelper.PackageIncludes([], "Role"));
    }

    static IEnumerable<string[]> Need(params IFilterMetadata[] attributes) =>
        PackageEndpointRule.RequiredModules(new Endpoint(null, new EndpointMetadataCollection(attributes.Cast<object>()), "x"));

    [Fact]
    public void Api_nhan_su_quen_khai_duong_dan_van_bi_chan_theo_goi()
    {
        string[] pos = ["PosSell", "PosProducts", "CashTransaction"], hrm = ["Leave", "Attendance"];
        var overtime = Need(new RequireModulePermissionAttribute("Overtime", ModulePermissionAction.Create));
        Assert.Equal("Overtime", PackageEndpointRule.Missing("/api/overtimes", false, overtime, pos));
        Assert.Equal("Overtime", PackageEndpointRule.Missing("/api/overtimes", true, overtime, pos));
        Assert.Equal("Overtime", PackageEndpointRule.Missing("/api/overtimes", false, overtime, hrm));
        Assert.Null(PackageEndpointRule.Missing("/api/overtimes", true, overtime, hrm)); // gói nhân sự: đọc chéo được
        Assert.Null(PackageEndpointRule.Missing("/api/overtimes", false, overtime, ["Overtime"]));

        // Một trong nhiều chức năng là đủ; phần dùng chung không chặn.
        var any = Need(new RequireAnyModulePermissionAttribute(ModulePermissionAction.Edit, "Overtime", "Leave"));
        Assert.Null(PackageEndpointRule.Missing("/api/x", false, any, hrm));
        Assert.NotNull(PackageEndpointRule.Missing("/api/x", false, any, pos));
        foreach (var shared in new[] { "PosSell", "UserManagement", "BankAccount", "NotificationSettings" })
            Assert.Null(PackageEndpointRule.Missing("/api/x", false, Need(new RequireModulePermissionAttribute(shared, ModulePermissionAction.Edit)), pos));
        Assert.Null(PackageEndpointRule.Missing("/api/x", false, PackageEndpointRule.RequiredModules(null), pos));
    }

    // ─── Thủ kho ─────────────────────────────────────────────────

    [Fact]
    public void Thu_kho_khong_tick_ban_hang_thi_khong_luu_duoc_don()
    {
        var perms = new Dictionary<string, ModulePermissionDto>
        {
            ["PosProducts"] = new() { Module = "PosProducts", CanView = true, CanCreate = true, CanEdit = true, CanDelete = true, CanExport = true },
        };
        bool Can(string module, ModulePermissionAction action) => ModulePermissionImplicitGrants.TryGrant(module, action, perms);
        Assert.True(Can("PosSell", ModulePermissionAction.View)); // chọn hàng vẫn đọc được danh mục
        Assert.False(Can("PosSell", ModulePermissionAction.Create));
        Assert.False(Can("PosSell", ModulePermissionAction.Edit));
        Assert.False(Can("PosSell", ModulePermissionAction.Delete));
        Assert.True(Can("PosPurchaseReceipts", ModulePermissionAction.Create)); // nghiệp vụ kho giữ nguyên

        // In tem qua hàng đợi máy in vẫn được với quyền hàng hóa.
        var print = typeof(PosPrintJobsController).GetMethods()
            .SelectMany(m => m.GetCustomAttributes(typeof(RequireAnyModulePermissionAttribute), true).Cast<RequireAnyModulePermissionAttribute>())
            .Select(a => (string[])a.Arguments![0]).ToList();
        Assert.Contains(print, m => m.Contains("PosProducts") && m.Contains("PosSell"));
    }

    // ─── Dữ liệu mẫu ─────────────────────────────────────────────

    [Fact]
    public void Hang_mau_toi_da_300_mon_va_du_moi_nhom()
    {
        var all = Enumerable.Range(0, 17_000).Select(i => (Id: i, Cat: i < 16_000 ? "Lớn" : "Nhóm " + i % 40)).ToList();
        var picked = PosSampleStoreSeeder.Pick(all, x => x.Cat);
        Assert.Equal(PosSampleStoreSeeder.MaxProducts, picked.Count);
        Assert.Equal(41, picked.Select(x => x.Cat).Distinct().Count());
        Assert.Equal(picked.OrderBy(x => x.Id), picked); // giữ thứ tự danh mục
        Assert.Equal(3, PosSampleStoreSeeder.Pick(all.Take(3).ToList(), x => x.Cat).Count);
    }

    // ─── Chức danh riêng ─────────────────────────────────────────

    [Fact]
    public async Task Chuc_danh_rieng_thay_bang_quyen_va_khong_xoa_duoc_khi_dang_dung()
    {
        await using var db = Db();
        var store = Guid.NewGuid();
        ApplicationUser U(string name, string role, string? title) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, UserName = name, Email = name + "@t.vn", FirstName = name, LastName = "", Role = role, PermissionRole = title,
        };
        var quy = U("Quy", "Employee", "ThuQuy");
        var cu = U("Cu", "Employee", "DaXoa"); // chức danh đã bị xóa → rơi về vai trò
        var ql = U("Ql", "Manager", "ThuQuy");
        var permission = new Permission { Id = Guid.NewGuid(), Module = "CashTransaction", ModuleDisplayName = "Thu chi" };
        db.AddRange(quy, cu, ql, permission, new RolePermission
        {
            Id = Guid.NewGuid(), StoreId = store, RoleName = "ThuQuy", RoleDisplayName = "Thủ quỹ", PermissionId = permission.Id, CanView = true, IsActive = true,
        });
        await db.SaveChangesAsync();

        Assert.Equal("ThuQuy", await StoreTitleHelper.PermissionRoleAsync(db, quy.Id, "Employee", store));
        Assert.Equal("Employee", await StoreTitleHelper.PermissionRoleAsync(db, cu.Id, "Employee", store));
        Assert.Equal("Admin", await StoreTitleHelper.PermissionRoleAsync(db, quy.Id, "Admin", store));
        Assert.Equal("Employee", await StoreTitleHelper.PermissionRoleAsync(db, quy.Id, "Employee", Guid.NewGuid()));

        Assert.Contains("2 tài khoản", await StoreTitleHelper.DenyDeleteAsync(db, store, "ThuQuy"));
        Assert.NotNull(await StoreTitleHelper.DenyDeleteAsync(db, store, "Cashier"));
        Assert.Null(await StoreTitleHelper.DenyDeleteAsync(db, store, "ChuaAiDung"));

        // Tự sửa chức danh của mình, hoặc sửa chức danh của người ngang cấp = tự nâng quyền.
        Assert.NotNull(await StoreTitleHelper.DenyEditAsync(db, store, ql.Id, "Manager", false, "ThuQuy"));
        Assert.NotNull(await StoreTitleHelper.DenyEditAsync(db, store, Guid.NewGuid(), "Manager", false, "ThuQuy"));
        Assert.Null(await StoreTitleHelper.DenyEditAsync(db, store, Guid.NewGuid(), "Director", false, "ThuQuy"));
        Assert.Null(await StoreTitleHelper.DenyEditAsync(db, store, quy.Id, "Employee", true, "ThuQuy"));

        // Chủ gán được mọi chức danh; vai trò hệ thống không lẫn vào danh sách.
        db.Add(new RolePermission { Id = Guid.NewGuid(), StoreId = store, RoleName = "Cashier", PermissionId = permission.Id, CanView = true, IsActive = true });
        await db.SaveChangesAsync();
        var titles = await RoleGrantGuard.AssignableTitlesAsync(db, null!, quy.Id, "Admin", true, store);
        Assert.Equal([("ThuQuy", "Thủ quỹ")], titles);
    }

    [Fact]
    public void Cap_quyen_kiem_theo_ma_quyen_khong_theo_ten_may_gui()
    {
        var luong = Guid.NewGuid();
        var g = Assert.Single(RoleGrantGuard.FromRequests(
            [new ModulePermissionRequest { PermissionId = luong, Module = "Home", CanView = true }],
            new Dictionary<Guid, string> { [luong] = "Payroll" }));
        Assert.Equal("Payroll", g.Module);
    }
}
