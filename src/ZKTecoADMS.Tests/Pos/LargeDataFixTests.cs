using System.Collections.Concurrent;
using System.Reflection;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.API.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.WorkSchedules;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà API 26/12/2026, đợt 2 — lỗi chỉ lộ khi dữ liệu nhiều: chia trang lặp / mất dòng, nhập chấm công cắt ở 5.000 dòng,
/// nhắc việc ngừng khi quá 500 việc, nhật ký không ai dọn, một cửa hàng gửi Zalo hàng loạt chặn cửa hàng khác.
/// </summary>
[Collection("pos-pg")]
public class LargeDataFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed class Tenant(Guid store) : ITenantProvider
    {
        public Guid? StoreId => store;
        public bool IsSuperAccess => false;
    }

    static EfRepository<T> Repo<T>(ZKTecoDbContext db, Guid store) where T : Entity<Guid> =>
        new(db, NullLogger<EfRepository<T>>.Instance, new Tenant(store));

    async Task<Guid> UserAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    async Task<List<Employee>> EmployeesAsync(Guid store, int n)
    {
        var user = await UserAsync(store);
        var list = Enumerable.Range(1, n).Select(i => new Employee
        {
            Id = Guid.NewGuid(), StoreId = store, ManagerId = user, EmployeeCode = $"{store.ToString("N")[..5]}{i:0000}",
            LastName = "Lê Thị", FirstName = $"Số {i}", CompanyEmail = $"nv{i}@{store:N}.vn",
        }).ToList();
        await using var db = Fx.NewDb();
        db.AddRange(list);
        await db.SaveChangesAsync();
        return list;
    }

    // ─── Lịch làm việc ───

    [Fact]
    public async Task Lich_lam_nhieu_nguoi_cung_ngay_chia_trang_khong_lap_khong_mat_dong()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var emps = await EmployeesAsync(store, 400);
        var days = Enumerable.Range(1, 6).Select(d => new DateTime(2026, 11, d)).ToList();
        await using (var db = Fx.NewDb())
        {
            db.AddRange(from e in emps from d in days
                        select new WorkSchedule { Id = Guid.NewGuid(), StoreId = store, EmployeeUserId = e.Id, Date = d, IsDayOff = d.Day == 1 });
            await db.SaveChangesAsync();
        }

        await using var read = Fx.NewDb();
        var handler = new GetWorkSchedulesHandler(Repo<WorkSchedule>(read, store), Repo<Employee>(read, store), NullLogger<GetWorkSchedulesHandler>.Instance);
        var seen = new List<Guid>();
        for (var page = 1; page <= 3; page++)
        {
            var res = await handler.Handle(new GetWorkSchedulesQuery(store, page, 1000, FromDate: days[0], ToDate: days[^1]), default);
            Assert.True(res.IsSuccess, res.Message);
            seen.AddRange(res.Data!.Items.Select(i => i.Id));
        }
        Assert.Equal(2400, seen.Count);
        Assert.Equal(2400, seen.Distinct().Count());
    }

    // ─── Nhập chấm công từ Excel ───

    static AttendancesController Attendances(ZKTecoDbContext db, Guid store) => PosPgFixture.As(new AttendancesController(
        null!, db, Repo<Attendance>(db, store), Repo<Employee>(db, store), Repo<DeviceUser>(db, store), Repo<Device>(db, store),
        null!, null!, NullLogger<AttendancesController>.Instance), store);

    async Task<Guid> DeviceAsync(Guid store)
    {
        var d = new Device { Id = Guid.NewGuid(), StoreId = store, SerialNumber = "T" + store.ToString("N")[..12], DeviceName = "Máy cửa", ManagerId = await UserAsync(store), IsActive = true };
        await using var db = Fx.NewDb();
        db.Add(d);
        await db.SaveChangesAsync();
        return d.Id;
    }

    async Task<(int Imported, int Failed, int Skipped, List<string> Errors)> ImportAsync(Guid store, IEnumerable<ImportAttendanceRecord> records)
    {
        await using var db = Fx.NewDb();
        var data = Data(await Attendances(db, store).ImportAttendances(new() { Records = records.ToList() }));
        var j = JsonSerializer.SerializeToElement(data);
        return (j.GetProperty("imported").GetInt32(), j.GetProperty("failed").GetInt32(), j.GetProperty("skipped").GetInt32(),
            j.GetProperty("errors").EnumerateArray().Select(e => e.GetString()!).ToList());
    }

    [Fact]
    public async Task Nhap_cham_cong_12000_dong_du_het_dung_vao_ra_nhap_lai_khong_trung()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var emps = await EmployeesAsync(store, 50);
        await DeviceAsync(store);
        int[] hours = [8, 12, 13, 17];
        var records = (from e in emps from d in Enumerable.Range(0, 60) from h in hours
                       select new ImportAttendanceRecord { EmployeeCode = e.EmployeeCode, PunchTime = new DateTime(2026, 9, 1).AddDays(d).AddHours(h) })
            .Reverse().ToList(); // tệp xếp ngược giờ: vào / ra vẫn phải theo thứ tự trong ngày
        Assert.Equal(12000, records.Count);

        var first = await ImportAsync(store, records);
        Assert.Equal((12000, 0, 0), (first.Imported, first.Failed, first.Skipped));

        await using var db = Fx.NewDb();
        var saved = await db.AttendanceLogs.Where(a => a.Device.StoreId == store)
            .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState }).ToListAsync();
        Assert.Equal(12000, saved.Count);
        Assert.All(saved, a => Assert.Equal(
            a.AttendanceTime.Hour is 8 or 13 ? AttendanceStates.CheckIn : AttendanceStates.CheckOut, a.AttendanceState));
        Assert.Equal(50, await db.DeviceUsers.CountAsync(u => u.Device.StoreId == store && u.EmployeeId != null));

        var again = await ImportAsync(store, records);
        Assert.Equal((0, 0, 12000), (again.Imported, again.Failed, again.Skipped));
    }

    [Fact]
    public async Task Nhap_cham_cong_bao_dung_dong_loi_va_noi_tiep_luot_da_co()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var emps = await EmployeesAsync(store, 2);
        var device = await DeviceAsync(store);
        var day = new DateTime(2026, 10, 5);
        // Trên máy đã có sẵn người dùng cùng mã (chưa gắn nhân viên) và đã chấm lúc 7:30.
        await using (var db = Fx.NewDb())
        {
            var u = new DeviceUser { Id = Guid.NewGuid(), DeviceId = device, Pin = emps[0].EmployeeCode!, Name = "", IsActive = true };
            db.Add(u);
            db.Add(new Attendance { Id = Guid.NewGuid(), DeviceId = device, EmployeeId = u.Id, PIN = u.Pin, AttendanceTime = day.AddHours(7.5), AttendanceState = AttendanceStates.CheckIn });
            await db.SaveChangesAsync();
        }

        var res = await ImportAsync(store,
        [
            new() { EmployeeCode = emps[0].EmployeeCode, PunchTime = day.AddHours(11) },
            new() { EmployeeCode = "khong-co", PunchTime = day.AddHours(11) },
            new() { EmployeeCode = " ", PunchTime = day.AddHours(11) },
            new() { EmployeeCode = emps[0].EmployeeCode, PunchTime = day.AddHours(11) },   // lặp trong tệp
            new() { EmployeeCode = emps[0].EmployeeCode, PunchTime = day.AddHours(7.5) },  // đã có trên máy
            new() { EmployeeCode = emps[1].EmployeeCode!.ToLower(), PunchTime = DateTime.SpecifyKind(day.AddHours(1), DateTimeKind.Utc) },
        ]);
        Assert.Equal((2, 2, 2), (res.Imported, res.Failed, res.Skipped));
        Assert.Equal(["Hàng 2 (khong-co): không tìm thấy nhân viên", "Hàng 3: thiếu Mã NV"], res.Errors);

        await using var read = Fx.NewDb();
        var rows = await read.AttendanceLogs.Where(a => a.DeviceId == device).OrderBy(a => a.AttendanceTime).ToListAsync();
        Assert.Equal(3, rows.Count);
        Assert.Equal(AttendanceStates.CheckOut, rows.Single(r => r.AttendanceTime == day.AddHours(11)).AttendanceState);
        Assert.Equal(AttendanceStates.CheckIn, rows.Single(r => r.AttendanceTime == day.AddHours(8)).AttendanceState); // 01:00 UTC = 08:00 VN
        Assert.Equal(emps[0].Id, (await read.DeviceUsers.SingleAsync(u => u.DeviceId == device && u.Pin == emps[0].EmployeeCode)).EmployeeId);
    }

    [Fact]
    public async Task Nhap_cham_cong_qua_muc_thi_tu_choi_ca_tep()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var emp = (await EmployeesAsync(store, 1))[0];
        await DeviceAsync(store);
        var many = Enumerable.Range(0, AttendancesController.MaxImportRecords + 1)
            .Select(i => new ImportAttendanceRecord { EmployeeCode = emp.EmployeeCode, PunchTime = new DateTime(2026, 1, 1).AddMinutes(i) }).ToList();
        await using var db = Fx.NewDb();
        var ok = Assert.IsType<OkObjectResult>((await Attendances(db, store).ImportAttendances(new() { Records = many })).Result);
        var body = Assert.IsType<AppResponse<object>>(ok.Value);
        Assert.False(body.IsSuccess);
        Assert.Contains("tối đa 50000", body.Message);
        Assert.False(await db.AttendanceLogs.AnyAsync(a => a.Device.StoreId == store));
    }

    // ─── Nhắc việc ───

    public class RecordingProxy : DispatchProxy
    {
        public readonly ConcurrentBag<(Guid User, string Title, Guid? Entity)> Calls = [];
        public bool Throw;

        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            if (m!.Name == nameof(ISystemNotificationService.CreateAndSendAsync))
            {
                if (Throw) throw new InvalidOperationException("mất kênh thông báo");
                var names = m.GetParameters().Select(p => p.Name).ToList();
                Calls.Add(((Guid)args![0]!, (string)args[2]!, (Guid?)args[names.IndexOf("relatedEntityId")]));
            }
            return Task.CompletedTask;
        }
    }

    static (ISystemNotificationService Service, RecordingProxy Log) Recorder()
    {
        var s = DispatchProxy.Create<ISystemNotificationService, RecordingProxy>();
        return (s, (RecordingProxy)(object)s);
    }

    [Fact]
    public async Task Da_nhac_700_viec_van_nhac_tiep_viec_moi_va_moi_viec_chi_mot_lan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserAsync(store);
        var emp = (await EmployeesAsync(store, 1))[0];
        var now = new DateTime(2031, 3, 10, 9, 0, 0); // ngày riêng để không dính việc của test khác
        WorkTask Task_(string code, DateTime due, int? sla = null) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, TaskCode = code, Title = code, AssignedById = user, AssigneeId = emp.Id,
            DueDate = due, SlaReminderHours = sla, IsActive = true,
        };
        var old = Enumerable.Range(1, 700).Select(i => Task_($"cu-{i}", now.AddHours(-30).AddMinutes(i))).ToList();
        var late = Task_("moi-qua-han", now.AddMinutes(-5));
        var soon = Task_("sap-den-han", now.AddHours(20));
        var early = Task_("chua-toi-gio-nhac", now.AddHours(20), sla: 4);
        await using (var db = Fx.NewDb())
        {
            db.AddRange(old);
            db.AddRange(late, soon, early);
            db.AddRange(old.Select(t => new TaskHistory { Id = Guid.NewGuid(), TaskId = t.Id, UserId = user, ChangeType = "OverdueAlerted" }));
            await db.SaveChangesAsync();
        }

        async Task<List<string>> Run(DateTime at, bool fail = false)
        {
            var (svc, log) = Recorder();
            log.Throw = fail;
            await using var db = Fx.NewDb();
            await TaskRecurrenceBackgroundService.SendRemindersAsync(db, svc, at, NullLogger.Instance, default);
            return log.Calls.Select(c => c.Title).Order(StringComparer.Ordinal).ToList();
        }

        // Nhân viên chưa có tài khoản app → việc quá hạn báo người giao, việc sắp hạn chỉ ghi dấu.
        Assert.Equal(["Việc giao quá hạn: moi-qua-han"], await Run(now));
        Assert.Empty(await Run(now.AddMinutes(5)));
        await using (var db = Fx.NewDb())
        {
            Assert.True(await db.TaskHistories.AnyAsync(h => h.TaskId == soon.Id && h.ChangeType == "SlaReminded"));
            Assert.False(await db.TaskHistories.AnyAsync(h => h.TaskId == early.Id));
        }

        // Kênh thông báo hỏng đúng lúc: đã ghi dấu nên không gửi dồn lại mỗi 5 phút.
        Assert.Empty(await Run(now.AddHours(21), fail: true));
        Assert.Empty(await Run(now.AddHours(21).AddMinutes(5)));
    }

    // ─── Dọn nhật ký ───

    [Fact]
    public async Task Don_nhat_ky_chi_xoa_dong_ky_thuat_da_qua_han()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserAsync(store);
        var device = await DeviceAsync(store);
        var now = DateTime.UtcNow;
        var keep = new List<Guid>();
        var drop = new List<Guid>();
        Guid Id(bool kept) { var g = Guid.NewGuid(); (kept ? keep : drop).Add(g); return g; }
        DateTime Ago(int days) => now.AddDays(-days);

        DeviceCommand Cmd(bool kept, CommandStatus s, int days) => new() { Id = Id(kept), DeviceId = device, Command = "DATA", Status = s, CreatedAt = Ago(days) };
        var expired = new SystemAnnouncement { Id = Guid.NewGuid(), Title = "Cũ", Content = "x", Status = AnnouncementStatus.Sent, ExpiresAt = Ago(100), RecipientCount = 9, SeenCount = 7, CreatedAt = Ago(300) };
        var live = new SystemAnnouncement { Id = Guid.NewGuid(), Title = "Còn hiện", Content = "x", Status = AnnouncementStatus.Sent, CreatedAt = Ago(300) };
        AnnouncementDelivery Dlv(bool kept, SystemAnnouncement a, NotificationChannel ch, int days, DateTime? dismissed = null) =>
            new() { Id = Id(kept), AnnouncementId = a.Id, UserId = user, StoreId = store, Channel = ch, CreatedAt = Ago(days), DismissedAt = dismissed };
        AiActionLog Act(bool kept, string status, int days) => new() { Id = Id(kept), StoreId = store, UserId = user, Kind = "k", Title = "t", PendingJson = "{}", Status = status, CreatedAt = Ago(days) };
        PosPaymentWebhookEvent Hook(bool kept, bool valid, string type, int days) => new() { Id = Id(kept), StoreId = store, SignatureValid = valid, EventType = type, ReceivedAt = Ago(days), CreatedAt = Ago(days) };

        await using (var db = Fx.NewDb())
        {
            db.AddRange(expired, live);
            db.AddRange(
                Cmd(false, CommandStatus.Success, 91), Cmd(false, CommandStatus.Failed, 200),
                Cmd(true, CommandStatus.Success, 80), Cmd(true, CommandStatus.Created, 400), Cmd(true, CommandStatus.Sent, 400));
            db.AddRange(
                Dlv(false, expired, NotificationChannel.InApp, 200), Dlv(true, expired, NotificationChannel.Banner, 100),
                Dlv(true, live, NotificationChannel.Banner, 300), Dlv(false, live, NotificationChannel.InApp, 300, Ago(290)));
            db.AddRange(
                new GeminiUsageLog { Id = Id(false), StoreId = store, Feature = "f", Model = "m", CreatedAt = Ago(401) },
                new GeminiUsageLog { Id = Id(true), StoreId = store, Feature = "f", Model = "m", CreatedAt = Ago(380) });
            db.AddRange(Act(false, "proposed", 91), Act(false, "discarded", 91), Act(true, "done", 91), Act(true, "proposed", 10), Act(false, "done", 366));
            db.AddRange(
                new AiMorningBriefLog { Id = Id(false), StoreId = store, BriefDate = Ago(181).Date, CreatedAt = Ago(181), Text = "x" },
                new AiMorningBriefLog { Id = Id(true), StoreId = store, BriefDate = Ago(60).Date, CreatedAt = Ago(60), Text = "x" });
            db.AddRange(
                Hook(false, false, "payment_success", 181), Hook(false, false, "payment_invalid", 181), Hook(true, false, "payment_invalid", 100),
                Hook(true, true, "payment_success", 2000), Hook(true, false, "debit_ignored", 2000));
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
        {
            var svc = new TechnicalLogCleanupBackgroundService(null!, NullLogger<TechnicalLogCleanupBackgroundService>.Instance);
            var removed = await svc.RunOnceAsync(db, now, default);
            Assert.Equal(6, removed.Count); // bảng nào lỗi thì không có tên ở đây
        }

        await using var read = Fx.NewDb();
        var left = new List<Guid>();
        left.AddRange(await read.DeviceCommands.IgnoreQueryFilters().Select(x => x.Id).ToListAsync());
        left.AddRange(await read.AnnouncementDeliveries.IgnoreQueryFilters().Select(x => x.Id).ToListAsync());
        left.AddRange(await read.GeminiUsageLogs.IgnoreQueryFilters().Select(x => x.Id).ToListAsync());
        left.AddRange(await read.AiActionLogs.IgnoreQueryFilters().Select(x => x.Id).ToListAsync());
        left.AddRange(await read.AiMorningBriefLogs.IgnoreQueryFilters().Select(x => x.Id).ToListAsync());
        left.AddRange(await read.PosPaymentWebhookEvents.IgnoreQueryFilters().Select(x => x.Id).ToListAsync());
        Assert.Empty(drop.Intersect(left));
        Assert.Equal(keep.Count, keep.Intersect(left).Count());
    }

    // ─── Gửi Zalo ───

    sealed class GatedZalo(Guid slowStore, Func<string, Guid> storeOf) : IZaloBotClient
    {
        public readonly TaskCompletionSource Gate = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public readonly ConcurrentQueue<string> Sent = new();

        public Task<ZaloBotResult> GetMeAsync(string token, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<ZaloBotResult> SetWebhookAsync(string token, string url, string secret, CancellationToken ct = default) => throw new NotSupportedException();

        public async Task<ZaloBotResult> SendMessageAsync(string token, string chatId, string text, CancellationToken ct = default)
        {
            if (storeOf(chatId) == slowStore) await Gate.Task.WaitAsync(ct);
            Sent.Enqueue(chatId);
            return new ZaloBotResult(true, null, null, null);
        }
    }

    [Fact]
    public async Task Mot_cua_hang_gui_zalo_hang_loat_khong_chan_cua_hang_khac()
    {
        if (NoDb) return;
        var secrets = new ZaloBotSecrets(new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?> { ["JwtSettings:AccessTokenSecret"] = "test-secret-123" }).Build());
        var bulk = await Fx.NewStoreAsync();
        var others = new List<Guid>();
        for (var i = 0; i < 12; i++) others.Add(await Fx.NewStoreAsync()); // nhiều hơn số cửa hàng gửi cùng lúc
        await using (var db = Fx.NewDb())
        {
            foreach (var s in others.Append(bulk))
                db.Add(new ZaloBotSetting { Id = Guid.NewGuid(), StoreId = s, Enabled = true, BotTokenEnc = secrets.Protect("good"), WebhookSecret = "s" });
            var due = DateTime.UtcNow.AddMinutes(-30);
            db.AddRange(Enumerable.Range(0, 100).Select(i => new ZaloBotMessage { Id = Guid.NewGuid(), StoreId = bulk, ChatId = $"{bulk:N}|{i}", Text = "x", NextAttemptAt = due }));
            db.AddRange(others.Select(s => new ZaloBotMessage { Id = Guid.NewGuid(), StoreId = s, ChatId = $"{s:N}|0", Text = "x", NextAttemptAt = due.AddMinutes(20) }));
            await db.SaveChangesAsync();
        }

        var client = new GatedZalo(bulk, chat => Guid.ParseExact(chat.Split('|')[0], "N"));
        var sc = new ServiceCollection();
        sc.AddLogging();
        sc.AddScoped(_ => Fx.NewDb());
        sc.AddSingleton<IZaloBotClient>(client);
        sc.AddSingleton(secrets);
        sc.AddScoped<ZaloBotService>();
        await using var sp = sc.BuildServiceProvider();
        var svc = new ZaloBotSendBackgroundService(sp, NullLogger<ZaloBotSendBackgroundService>.Instance);

        async Task Until(Func<bool> ok)
        {
            for (var i = 0; i < 200 && !ok(); i++) await Task.Delay(50);
            Assert.True(ok());
        }

        // Bot của cửa hàng gửi hàng loạt đang treo: 12 cửa hàng kia vẫn gửi xong.
        await svc.DispatchAsync(default).WaitAsync(TimeSpan.FromSeconds(20));
        await Until(() => client.Sent.Count == 12);
        await svc.DispatchAsync(default).WaitAsync(TimeSpan.FromSeconds(20)); // không mở lượt thứ hai cho cửa hàng đang treo

        client.Gate.SetResult();
        await Until(() => client.Sent.Count >= 112);
        await Task.Delay(300);
        Assert.Equal(112, client.Sent.Count);
        Assert.Equal(112, client.Sent.Distinct().Count()); // mỗi tin đúng một lần
        await using var read = Fx.NewDb();
        Assert.Equal(100, await read.ZaloBotMessages.IgnoreQueryFilters().CountAsync(m => m.StoreId == bulk && m.Status == ZaloBotService.Sent));
    }
}
