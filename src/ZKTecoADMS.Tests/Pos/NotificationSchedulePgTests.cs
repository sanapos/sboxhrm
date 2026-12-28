using System.Reflection;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Gửi hẹn giờ khi máy chủ khởi động lại giữa chừng; gỡ mã đẩy của tài khoản; đơn đã xử lý thì gỡ tin «Cần duyệt»
/// (ExecuteUpdate / ExecuteDelete cần PostgreSQL).
/// </summary>
[Collection("pos-pg")]
public class NotificationSchedulePgTests(PosPgFixture fx)
{
    public class Capture : DispatchProxy
    {
        public readonly List<(List<Guid> To, Guid? Batch)> Sent = [];
        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            if (m?.Name == nameof(ISystemNotificationService.CreateAndSendToUsersAsync))
                Sent.Add((((IEnumerable<Guid>)args![0]!).ToList(), (Guid?)args[10]));
            return Task.CompletedTask;
        }
    }

    async Task<Guid> StaffAsync(ZKTecoDbContext db, Guid store, string code)
    {
        var id = Guid.NewGuid();
        var email = $"n{id:N}@sbox.vn";
        db.Users.Add(new ApplicationUser
        {
            Id = id, StoreId = store, UserName = email, NormalizedUserName = email.ToUpperInvariant(), Email = email,
            NormalizedEmail = email.ToUpperInvariant(), SecurityStamp = "x", FirstName = code, LastName = "NV", IsActive = true,
        });
        db.Employees.Add(new Employee { Id = Guid.NewGuid(), StoreId = store, EmployeeCode = code, FirstName = code, LastName = "NV", ApplicationUserId = id, ManagerId = id, CompanyEmail = email });
        await db.SaveChangesAsync();
        return id;
    }

    [Fact]
    public async Task Dot_gui_bi_ngat_giua_chung_thi_gui_tiep_nguoi_con_thieu()
    {
        if (fx.ConnectionString == null) return;
        var store = await fx.NewStoreAsync();
        await using var db = fx.NewDb();
        var done = await StaffAsync(db, store, "A1");
        var missing = await StaffAsync(db, store, "A2");
        var payload = JsonSerializer.Serialize(new NotificationCenterController.SendRequest(
            "Họp", "8 giờ", "internal_comm", 0, "users", null, [done, missing], null));
        var batch = Guid.NewGuid();
        StoreScheduledNotification Row(Guid? batchId) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, CreatedByUserId = done, SendAt = DateTime.UtcNow.AddHours(-1), PayloadJson = payload,
            Status = StoreNotificationBroadcast.Sending, BatchId = batchId,
        };
        var resumed = Row(batch);
        var unknown = Row(null);   // bản ghi trước bản này: không biết đã gửi tới đâu
        var running = Row(Guid.NewGuid());
        db.StoreScheduledNotifications.AddRange(resumed, unknown, running);
        db.Notifications.Add(new Notification
        {
            Id = Guid.NewGuid(), TargetUserId = done, StoreId = store, BatchId = batch, Title = "Họp", Message = "8 giờ", Timestamp = DateTime.UtcNow,
        });
        await db.SaveChangesAsync();
        Guid[] stuck = [resumed.Id, unknown.Id];
        var old = DateTime.UtcNow.AddMinutes(-20);
        await db.StoreScheduledNotifications.Where(x => stuck.Contains(x.Id)).ExecuteUpdateAsync(s => s.SetProperty(x => x.UpdatedAt, old));
        await db.StoreScheduledNotifications.Where(x => x.Id == running.Id)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.UpdatedAt, DateTime.UtcNow.AddMinutes(-2)));

        var service = DispatchProxy.Create<ISystemNotificationService, Capture>();
        var sp = new ServiceCollection().AddScoped(_ => fx.NewDb()).AddSingleton(service).BuildServiceProvider();
        await StoreNotificationBroadcast.RunScheduledAsync(sp, NullLogger.Instance, default);

        var mine = ((Capture)(object)service).Sent.Where(x => x.To.Contains(missing) || x.To.Contains(done)).ToList();
        var sent = Assert.Single(mine);
        Assert.Equal([missing], sent.To); // người đã nhận không nhận lại
        Assert.Equal(batch, sent.Batch);
        var after = await db.StoreScheduledNotifications.AsNoTracking().Where(x => x.StoreId == store).ToDictionaryAsync(x => x.Id);
        Assert.Equal(StoreNotificationBroadcast.Sent, after[resumed.Id].Status);
        Assert.Equal(batch, after[resumed.Id].BatchId);
        Assert.Null(after[resumed.Id].Error);
        Assert.Equal(StoreNotificationBroadcast.Failed, after[unknown.Id].Status);
        Assert.StartsWith("Máy chủ dừng giữa lúc gửi", after[unknown.Id].Error);
        Assert.Equal(StoreNotificationBroadcast.Sending, after[running.Id].Status); // đang gửi thật thì không đụng
    }

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    [Fact]
    public async Task Don_da_co_nguoi_xu_ly_thi_tin_can_duyet_cua_nguoi_khac_thanh_da_doc()
    {
        if (fx.ConnectionString == null) return;
        var store = await fx.NewStoreAsync();
        await using var db = fx.NewDb();
        var asker = await StaffAsync(db, store, "C0");
        var boss1 = await StaffAsync(db, store, "C1");
        var boss2 = await StaffAsync(db, store, "C2");
        var boss3 = await StaffAsync(db, store, "C3");
        var hub = new NotificationDeliveryTests.HubSpy();
        var service = new SystemNotificationService(hub, NullLogger<SystemNotificationService>.Instance,
            new EfRepository<Notification>(db, NullLogger<EfRepository<Notification>>.Instance, new NoTenant()), db, new NotificationDeliveryTests.PushSpy());
        Task Send(NotificationType type, Guid entity, Guid[] to, string kind = "Leave") => service.CreateAndSendToUsersAsync(
            to, type, "Đơn nghỉ phép", "Nghỉ 28/12", relatedEntityId: entity, relatedEntityType: kind, categoryCode: "approval", storeId: store);
        async Task Waiting(Guid entity, params Guid[] expected) => Assert.Equal(expected.Order(), (await db.Notifications.AsNoTracking()
            .Where(n => n.RelatedEntityId == entity && n.Type == NotificationType.ApprovalRequired && !n.IsRead)
            .Select(n => n.TargetUserId!.Value).ToListAsync()).Order());
        Task Age(Guid entity) => db.Notifications.Where(n => n.RelatedEntityId == entity)
            .ExecuteUpdateAsync(s => s.SetProperty(n => n.Timestamp, DateTime.UtcNow.AddMinutes(-5)));

        // Một người duyệt xong: cả ba không còn tin chờ của đơn đó; đơn khác giữ nguyên.
        var (leave, another, trip) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        await Send(NotificationType.ApprovalRequired, leave, [boss1, boss2]);
        await Send(NotificationType.ApprovalRequired, leave, [boss3]); // nơi gửi lần lượt từng người duyệt
        await Send(NotificationType.ApprovalRequired, another, [boss1]);
        await Send(NotificationType.Info, leave, [asker]); // «đã gửi, chờ duyệt» cho người xin
        await Waiting(leave, boss1, boss2, boss3);
        await Send(NotificationType.Success, leave, [asker]);
        await Waiting(leave);
        await Waiting(another, boss1);
        Assert.Equal(new[] { boss1, boss2, boss3 }.Order(), hub.To("NotificationRead").Order()); // chuông của họ giảm ngay
        Assert.NotNull((await db.Notifications.AsNoTracking().FirstAsync(n => n.RelatedEntityId == leave && n.TargetUserId == boss2)).ReadAt);

        // Sang bước 2: tin của bước 1 thành đã đọc, người duyệt bước 2 còn tin mới.
        var steps = Guid.NewGuid();
        await Send(NotificationType.ApprovalRequired, steps, [boss1, boss2]);
        await Age(steps);
        await Send(NotificationType.ApprovalRequired, steps, [boss3]);
        await Waiting(steps, boss3);

        // Đơn bị sửa / hủy: chỉ tin cũ của người vừa được báo.
        var edited = Guid.NewGuid();
        await Send(NotificationType.ApprovalRequired, edited, [boss1, boss2]);
        await Age(edited);
        await Send(NotificationType.Info, edited, [boss1]);
        await Waiting(edited, boss2);

        // Một đợt công tác có nhiều phiếu chờ cùng lúc: duyệt phiếu này không gỡ tin của phiếu kia.
        await Send(NotificationType.ApprovalRequired, trip, [boss1], "BusinessTripCase");
        await Send(NotificationType.Success, trip, [asker], "BusinessTripCase");
        await Waiting(trip, boss1);
    }

    [Fact]
    public async Task Go_ma_day_chi_cua_tai_khoan_do()
    {
        if (fx.ConnectionString == null) return;
        var store = await fx.NewStoreAsync();
        await using var db = fx.NewDb();
        var gone = await StaffAsync(db, store, "B1");
        var stays = await StaffAsync(db, store, "B2");
        string T(string x) => $"{x}-{store:N}";
        await DeviceTokenRegistry.RegisterAsync(fx.NewDb(), gone, T("t1"), "android", null, null, T("d1"));
        await DeviceTokenRegistry.RegisterAsync(fx.NewDb(), gone, T("t2"), "ios", null, null, T("d2"));
        await DeviceTokenRegistry.RegisterAsync(fx.NewDb(), stays, T("t3"), "ios", null, null, T("d3"));

        Assert.Equal(2, await DeviceTokenRegistry.RemoveUserAsync(db, gone));

        Guid[] both = [gone, stays];
        Assert.Equal([stays], await db.UserDeviceTokens.Where(t => both.Contains(t.UserId)).Select(t => t.UserId).ToListAsync());
    }
}
