using System.Reflection;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Infrastructure.Services.Push;

namespace ZKTecoADMS.Tests;

/// <summary>Lưu, báo trong app và đẩy lên điện thoại: đúng người, đúng cửa hàng, tôn trọng công tắc và gói dịch vụ.</summary>
public class NotificationDeliveryTests
{
    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    /// <summary>Ghi lại sự kiện nào phát tới nhóm nào.</summary>
    internal sealed class HubSpy : IHubContext<AttendanceHub>, IHubClients
    {
        public readonly List<(string Method, string To)> Sent = [];

        public IHubClients Clients => this;
        public IGroupManager Groups => null!;
        IClientProxy IHubClients<IClientProxy>.All => new Proxy(this, ["ALL"]);
        IClientProxy IHubClients<IClientProxy>.AllExcept(IReadOnlyList<string> excluded) => new Proxy(this, ["ALL"]);
        IClientProxy IHubClients<IClientProxy>.Client(string id) => new Proxy(this, [id]);
        IClientProxy IHubClients<IClientProxy>.Clients(IReadOnlyList<string> ids) => new Proxy(this, ids);
        IClientProxy IHubClients<IClientProxy>.Group(string name) => new Proxy(this, [name]);
        IClientProxy IHubClients<IClientProxy>.GroupExcept(string name, IReadOnlyList<string> excluded) => new Proxy(this, [name]);
        IClientProxy IHubClients<IClientProxy>.Groups(IReadOnlyList<string> names) => new Proxy(this, names);
        IClientProxy IHubClients<IClientProxy>.User(string id) => new Proxy(this, [id]);
        IClientProxy IHubClients<IClientProxy>.Users(IReadOnlyList<string> ids) => new Proxy(this, ids);

        public List<Guid> To(string method) => Sent.Where(s => s.Method == method).Select(s => Guid.Parse(s.To["user_".Length..])).ToList();

        sealed class Proxy(HubSpy hub, IEnumerable<string> to) : IClientProxy
        {
            public Task SendCoreAsync(string method, object?[] args, CancellationToken ct = default)
            {
                lock (hub.Sent) hub.Sent.AddRange(to.Select(t => (method, t)));
                return Task.CompletedTask;
            }
        }
    }

    internal sealed class PushSpy : IPushNotificationService
    {
        public readonly List<Guid> Users = [];
        public Task<int> PushToUserAsync(Guid userId, string title, string body, string? actionUrl = null,
            IDictionary<string, string>? data = null, string? androidTag = null, CancellationToken ct = default)
        {
            lock (Users) Users.Add(userId);
            return Task.FromResult(1);
        }
        public Task<int> PushToUsersAsync(IEnumerable<Guid> userIds, string title, string body, string? actionUrl = null,
            IDictionary<string, string>? data = null, string? androidTag = null, CancellationToken ct = default)
        {
            lock (Users) Users.AddRange(userIds);
            return Task.FromResult(1);
        }
        public Task ClearBadgeAsync(Guid userId, CancellationToken ct = default) => Task.CompletedTask;
        public Task SyncBadgeAsync(Guid userId, CancellationToken ct = default) => Task.CompletedTask;
    }

    readonly NotifyTestStore _s = new();
    readonly HubSpy _hub = new();
    readonly PushSpy _push = new();

    static EfRepository<T> Repo<T>(ZKTecoDbContext db) where T : Entity<Guid> =>
        new(db, NullLogger<EfRepository<T>>.Instance, new NoTenant());

    SystemNotificationService Service => new(_hub, NullLogger<SystemNotificationService>.Instance, Repo<Notification>(_s.Db), _s.Db, _push);

    static void Same(IEnumerable<Guid> expected, IEnumerable<Guid> actual) =>
        Assert.Equal(expected.OrderBy(x => x), actual.OrderBy(x => x));

    async Task<Dictionary<Guid, Notification>> RowsAsync()
    {
        _s.Db.ChangeTracker.Clear();
        return await _s.Db.Notifications.ToDictionaryAsync(n => n.TargetUserId!.Value);
    }

    async Task MuteAsync(Guid user, string code)
    {
        _s.Db.NotificationPreferences.Add(new NotificationPreference
        {
            Id = Guid.NewGuid(), UserId = user, CategoryCode = code, IsEnabled = false, StoreId = _s.Id,
        });
        await _s.Db.SaveChangesAsync();
    }

    [Fact]
    public async Task Nguoi_tat_van_co_ban_ghi_nhung_khong_bi_bao()
    {
        var on = _s.Account(Roles.Manager);
        var off = _s.Account(Roles.Manager);
        var locked = _s.Account(Roles.Manager, active: false);
        var elsewhere = _s.Account(Roles.Admin, store: Guid.NewGuid());
        await MuteAsync(off, NotificationCategoryCodes.PosSale);
        var order = Guid.NewGuid();

        await Service.CreateAndSendToBranchAsync(null, [on, off, locked, elsewhere, on, Guid.Empty], NotificationType.Info, "Đơn 1", "200.000đ",
            relatedUrl: "/pos", relatedEntityId: order, relatedEntityType: "PosSaleOrder",
            categoryCode: NotificationCategoryCodes.PosSale, storeId: _s.Id);

        var rows = await RowsAsync();
        Same([on, off, elsewhere], rows.Keys); // tài khoản khóa không nhận gì
        Assert.False(rows[on].IsRead);
        Assert.True(rows[off].IsRead); // xem lại được trong mục Thông báo, không cộng số chưa đọc
        Assert.Null(rows[off].ReadAt);
        Assert.All(rows.Values, r => Assert.Equal("pos", r.CategoryCode));
        // Chủ đang dùng cửa hàng khác: ghi tên cửa hàng, lưu vào chuông cửa hàng đang dùng, không gắn đơn không mở được.
        Assert.Equal("200.000đ · Cửa hàng mẫu", rows[elsewhere].Message);
        Assert.NotEqual(_s.Id, rows[elsewhere].StoreId);
        Assert.Null(rows[elsewhere].RelatedEntityId);
        Assert.Equal(order, rows[on].RelatedEntityId);
        Same([on, elsewhere], _hub.To("NewNotification"));
        Same([on, elsewhere], _push.Users);
    }

    [Fact]
    public async Task Dot_gui_cua_quan_ly_giu_chua_doc_de_biet_ai_chua_xem()
    {
        var off = _s.Account(Roles.Employee);
        await MuteAsync(off, "internal_comm");
        await Service.CreateAndSendToUsersAsync([off], NotificationType.Info, "Họp", "8 giờ", categoryCode: "internal_comm",
            storeId: _s.Id, batchId: Guid.NewGuid());
        Assert.False((await RowsAsync())[off].IsRead);
        Assert.Empty(_hub.Sent);
        Assert.Empty(_push.Users);
    }

    [Fact]
    public async Task Viec_chung_chi_toi_quan_ly_thay_duoc_chi_nhanh_do()
    {
        _s.GrantDefaults("Employee", "Department");
        var a = _s.Branch("A", headquarter: true);
        var b = _s.Branch("B");
        var owner = _s.Account(Roles.Admin);
        var managerA = _s.Person(Roles.Manager, a).User;
        var managerB = _s.Person(Roles.Manager, b).User;
        _s.Person(Roles.Employee, b);
        var newcomer = _s.Profile(user: null, branch: b);

        await Service.CreateAndSendAsync(null, NotificationType.Info, "Nhân viên mới", "An", relatedEntityId: newcomer,
            relatedEntityType: "Employee", categoryCode: "hr", storeId: _s.Id);
        Same([owner, managerB], _hub.To("NewNotification")); // trước đây phát ra mọi máy đang mở, kể cả cửa hàng khác
        _hub.Sent.Clear();
        await Service.CreateAndSendAsync(null, NotificationType.Info, "Phòng ban mới", "Kho", relatedEntityType: "Department",
            categoryCode: "hr", storeId: _s.Id, fromUserId: owner);
        Same([managerA, managerB], _hub.To("NewNotification"));
    }

    [Fact]
    public async Task Goi_khong_co_day_thi_chi_bao_trong_app()
    {
        var user = _s.Account(Roles.Manager);
        var store = await _s.Db.Stores.AsTracking().SingleAsync(x => x.Id == _s.Id);
        store.AllowFcm = false;
        await _s.Db.SaveChangesAsync();
        _s.Db.ChangeTracker.Clear();
        await Service.CreateAndSendAsync(user, NotificationType.Info, "Đơn nghỉ", "An", categoryCode: "leave", storeId: _s.Id);
        Assert.Equal([user], _hub.To("NewNotification"));
        Assert.Empty(_push.Users);
    }

    [Fact]
    public async Task Lo_cham_cong_nhieu_luot_bao_du_moi_nguoi_va_gop_cho_quan_ly()
    {
        _s.GrantDefaults("Attendance");
        var a = _s.Branch("A", headquarter: true);
        var b = _s.Branch("B");
        var managerA = _s.Person(Roles.Manager, a).User;
        var managerB = _s.Person(Roles.Manager, b).User;
        var device = new Device { Id = Guid.NewGuid(), StoreId = _s.Id, SerialNumber = "QA1", DeviceName = "Máy cổng", IsActive = true };
        _s.Db.Devices.Add(device);
        var staff = Enumerable.Range(1, 8).Select(i => _s.Person(Roles.Employee, b)).ToList();
        for (var i = 0; i < staff.Count; i++)
            _s.Db.DeviceUsers.Add(new DeviceUser { Id = Guid.NewGuid(), DeviceId = device.Id, Pin = $"{i + 1}", Name = $"P{i + 1}", EmployeeId = staff[i].Employee, IsActive = true });
        await _s.Db.SaveChangesAsync();
        _s.Db.ChangeTracker.Clear();
        var services = new ServiceCollection()
            .AddSingleton(_s.Db).AddSingleton<IPushNotificationService>(_push)
            .AddSingleton<IRepository<DeviceUser>>(Repo<DeviceUser>(_s.Db)).AddSingleton<IRepository<Notification>>(Repo<Notification>(_s.Db))
            .BuildServiceProvider();
        var service = new AttendanceNotificationService(_hub, NullLogger<AttendanceNotificationService>.Instance,
            services.GetRequiredService<IServiceScopeFactory>());

        var now = DateTime.UtcNow.AddHours(7);
        await service.NotifyNewAttendancesAsync(Enumerable.Range(1, 8).Select(i => new Attendance
        {
            Id = Guid.NewGuid(), DeviceId = device.Id, PIN = $"{i}", AttendanceTime = now.AddMinutes(-i),
        }), device);

        _s.Db.ChangeTracker.Clear();
        var rows = await _s.Db.Notifications.ToListAsync();
        Assert.All(staff, p => Assert.Single(rows, r => r.TargetUserId == p.User)); // trước đây người thứ 6 trở đi không ai được báo
        var mine = rows.Where(r => r.TargetUserId == managerB).OrderByDescending(r => r.Timestamp).ToList();
        Assert.Equal(AttendanceNotificationService.IndividualRows + 1, mine.Count);
        Assert.StartsWith("3 lượt chấm công khác", mine[^1].Message);
        Assert.DoesNotContain(rows, r => r.TargetUserId == managerA); // chi nhánh khác
        Assert.DoesNotContain(_hub.Sent, s => s.To == $"user_{managerA}");
    }

    public class Inbox : DispatchProxy
    {
        public readonly List<(Guid? Branch, List<Guid> To, NotificationType Type, string Title, string Message)> Sent = [];
        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            if (m?.Name == nameof(ISystemNotificationService.CreateAndSendToBranchAsync))
                Sent.Add(((Guid?)args![0], ((IEnumerable<Guid>)args[1]!).ToList(), (NotificationType)args[2]!, (string)args[3]!, (string)args[4]!));
            return Task.CompletedTask;
        }
    }

    static (ISystemNotificationService Service, Inbox Inbox) Fake()
    {
        var service = DispatchProxy.Create<ISystemNotificationService, Inbox>();
        return (service, (Inbox)(object)service);
    }

    [Fact]
    public async Task Phieu_thu_chi_chi_toi_chu_giam_doc_ke_toan_va_quan_ly_chi_nhanh()
    {
        _s.GrantDefaults("CashTransaction");
        _s.Grant("Cashier", "BankAccount", create: true); // thu ngân được ghi sổ quỹ vẫn không nhận từng phiếu
        var a = _s.Branch("A", headquarter: true);
        var b = _s.Branch("B");
        var owner = _s.Account(Roles.Admin, store: Guid.NewGuid());
        _s.OwnedBy(owner);
        var director = _s.Account(Roles.Director);
        var accountant = _s.Person(Roles.Accountant, a).User; // kế toán xem mọi chi nhánh
        _s.Person(Roles.Manager, a);
        var managerB = _s.Person(Roles.Manager, b).User;
        _s.Person(Roles.Cashier, b);
        _s.Person(Roles.DepartmentHead, b);
        var (service, inbox) = Fake();

        await CashTransactionNotificationHelper.NotifyOnCreatedAsync(_s.Db, service, new CashTransaction
        {
            Id = Guid.NewGuid(), StoreId = _s.Id, BranchId = b, Type = CashTransactionType.Expense, Amount = 250_000,
            Description = "Mua đá", TransactionCode = "PC1",
        }, creatorUserId: director, _s.Id);

        var sent = Assert.Single(inbox.Sent);
        Same([owner, accountant, managerB], sent.To);
        Assert.Equal("Phiếu chi 250.000đ", sent.Title);
        Assert.Equal("Mua đá · PC1 · B", sent.Message);
        Assert.Equal(b, sent.Branch);
    }

    // ── Hàng cần nhập thêm ──

    [Theory]
    [InlineData("Đường hết · Sữa tươi còn 3 (tối thiểu 10)", null, "Đường", true)]
    [InlineData("Đường hết · Sữa tươi còn 3 (tối thiểu 10)", null, "Sữa tươi", true)]
    [InlineData("Bia Tiger lon hết", null, "Bia", false)]           // trước đây coi như «Bia» đã được báo
    [InlineData("Bia Tiger lon hết", null, "Tiger lon", false)]
    [InlineData("3 món (1 đã hết): Đường hết · +2 món", null, "Đường", true)]
    [InlineData("Chi nhánh 2: Đường hết", "Chi nhánh 2", "Đường", true)]
    [InlineData("Chi nhánh 2: Đường hết", "Trụ sở", "Đường", false)] // kho khác
    [InlineData(null, null, "Đường", false)]
    public void Nhan_ra_mon_da_bao(string? message, string? label, string product, bool expected) =>
        Assert.Equal(expected, PosLowStock.Mentions(message, label, product));

    [Fact]
    public async Task Ton_thap_tinh_theo_kho_chi_nhanh()
    {
        _s.GrantDefaults("PosProducts");
        var hq = _s.Branch("Trụ sở", headquarter: true);
        var b = _s.Branch("Chi nhánh 2");
        var managerHq = _s.Person(Roles.Manager, hq).User;
        var managerB = _s.Person(Roles.Manager, b).User;
        PosProduct Product(string name, decimal total) => new()
        {
            Id = Guid.NewGuid(), StoreId = _s.Id, Name = name, ProductCode = name, ProductType = PosProductType.Goods, OnHandQty = total,
            MinStockQty = 5, IsActive = true,
        };
        var sugar = Product("Đường", 20); // tổng còn 20 nhưng chi nhánh 2 chỉ còn 2
        var milk = Product("Sữa", 100);
        _s.Db.PosProducts.AddRange(sugar, milk);
        _s.Db.PosBranchStocks.AddRange(
            new PosBranchStock { Id = Guid.NewGuid(), StoreId = _s.Id, BranchId = b, ProductId = sugar.Id, Qty = 2 },
            new PosBranchStock { Id = Guid.NewGuid(), StoreId = _s.Id, BranchId = b, ProductId = milk.Id, Qty = 50 });
        await _s.Db.SaveChangesAsync();
        _s.Db.ChangeTracker.Clear();
        var (service, inbox) = Fake();

        await PosStockAlertBackgroundService.NotifyStoreAsync(_s.Db, service, _s.Id, DateTime.UtcNow.Date, default);

        var sent = Assert.Single(inbox.Sent, x => x.Title == PosStockAlertBackgroundService.LowStockTitle);
        Assert.Equal([managerB], sent.To);
        Assert.DoesNotContain(managerHq, sent.To);
        Assert.Equal("Chi nhánh 2: 1 món: Đường còn 2 (tối thiểu 5)", sent.Message);
        Assert.Equal(NotificationType.Reminder, sent.Type); // không đổ chuông trong giờ yên lặng
    }
}
