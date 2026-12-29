using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Trang Phân quyền phải trả đủ quyền con (In tạm tính, Giảm giá khi bán, Hủy món đã gửi bếp…). Chúng không chọn được trong
/// gói dịch vụ nên từng bị lọc mất: app chính không hiện dòng nào, app Android 6 hiện bỏ tick và bấm Lưu là thu ngân mất quyền.
/// </summary>
[Collection("pos-pg")]
public class RoleMatrixSubModuleTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static readonly string[] SellSubs =
        ["PosSellPriceEdit", "PosSellDiscount", "PosSellCancelPaid", "PosSellVoidSent", "PosSellPrintBill"];

    static PermissionManagementController Matrix(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PermissionManagementController(db, NullLogger<PermissionManagementController>.Instance), store);

    async Task<Guid> StoreAsync(params string[] package)
    {
        var store = await Fx.NewStoreAsync();
        await using var db = Fx.NewDb();
        var pkg = new ServicePackage
        {
            Id = Guid.NewGuid(), Name = "Gói " + store.ToString("N")[..6], IsActive = true,
            AllowedModules = JsonSerializer.Serialize(package),
        };
        db.ServicePackages.Add(pkg);
        // Danh mục quyền trên máy chủ thật được tạo lúc khởi động; ở đây chỉ thêm dòng còn thiếu.
        var have = await db.Permissions.Select(p => p.Module).ToListAsync();
        foreach (var m in new[] { "PosSell", "PosProducts", "PosViewCost", "ActivityLog", "Attendance" }.Concat(SellSubs).Except(have))
            db.Permissions.Add(new Permission { Id = Guid.NewGuid(), Module = m, ModuleDisplayName = m, DisplayOrder = 900 });
        await db.SaveChangesAsync();
        await db.Stores.Where(s => s.Id == store).ExecuteUpdateAsync(s => s.SetProperty(x => x.ServicePackageId, pkg.Id));
        return store;
    }

    async Task<Dictionary<string, ModulePermissionDto>> CashierAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return Data(await Matrix(db, store).GetPermissionsByRole("Cashier")).Permissions.ToDictionary(p => p.Module);
    }

    static bool[] Ticks(ModulePermissionDto p) => [p.CanView, p.CanCreate, p.CanEdit, p.CanDelete, p.CanExport, p.CanApprove];

    [Fact]
    public async Task Sub_permissions_are_listed_with_their_parent()
    {
        if (NoDb) return;
        var store = await StoreAsync("PosSell", "PosProducts");
        var rows = await CashierAsync(store);
        Assert.All([.. SellSubs, "PosViewCost", "ActivityLog"], m => Assert.Contains(m, rows.Keys));
        Assert.True(rows["PosSellPrintBill"].CanApprove); // thu ngân mặc định được in tạm tính
        Assert.DoesNotContain("Attendance", rows.Keys);

        await using var db = Fx.NewDb();
        Assert.Contains("PosSellPrintBill", Data(await Matrix(db, store).GetAvailableModules()).Select(m => m.Module));
        Assert.All(Data(await Matrix(db, store).GetAllPermissions()), g => Assert.Contains(g.Permissions, p => p.Module == "PosSellPrintBill"));
        var mine = Data(await PosPgFixture.As(new SettingsController(null!, db), store).GetMyModules());
        Assert.All([.. SellSubs, "PosViewCost"], m => Assert.Contains(m, mine));
        Assert.Equal(mine.Count, mine.Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.Empty(PermissionPresetCatalog.WithSubModules([]));
    }

    [Fact]
    public async Task Sub_permissions_stay_hidden_without_the_parent()
    {
        if (NoDb) return;
        var store = await StoreAsync("Attendance", "Employee");
        var rows = await CashierAsync(store);
        Assert.All([.. SellSubs, "PosViewCost"], m => Assert.DoesNotContain(m, rows.Keys));
        await using var db = Fx.NewDb();
        Assert.DoesNotContain("PosSellPrintBill", Data(await PosPgFixture.As(new SettingsController(null!, db), store).GetMyModules()));
    }

    /// <summary>App nạp bảng quyền, chủ quán bỏ một tick rồi Lưu: máy chủ ghi đúng tick đó, mọi quyền khác giữ nguyên.</summary>
    [Fact]
    public async Task Turning_off_provisional_printing_changes_only_that_tick()
    {
        if (NoDb) return;
        var store = await StoreAsync("PosSell", "PosProducts");
        var before = await CashierAsync(store);
        async Task SaveAsync(bool canPrint)
        {
            var body = (await CashierAsync(store)).Values.Select(p => new ModulePermissionRequest
            {
                PermissionId = p.PermissionId, Module = p.Module, CanView = p.CanView, CanCreate = p.CanCreate, CanEdit = p.CanEdit,
                CanDelete = p.CanDelete, CanExport = p.CanExport, CanApprove = p.Module == "PosSellPrintBill" ? canPrint : p.CanApprove,
            }).ToList();
            await using var db = Fx.NewDb();
            Assert.Null(Error(await Matrix(db, store).UpdateRolePermissions("Cashier", body)));
        }

        await SaveAsync(false);
        var off = await CashierAsync(store);
        Assert.False(off["PosSellPrintBill"].CanApprove);
        Assert.All(before.Values.Where(p => p.Module != "PosSellPrintBill"), p => Assert.Equal(Ticks(p), Ticks(off[p.Module])));

        await SaveAsync(true);
        var on = await CashierAsync(store);
        Assert.All(before.Values, p => Assert.Equal(Ticks(p), Ticks(on[p.Module])));
    }
}
