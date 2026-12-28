using System.Reflection;
using Microsoft.AspNetCore.Hosting;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Middlewares;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Application.DTOs.Tasks;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Infrastructure.Services.Auth;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà API 26/12/2026, đợt 1: nhiều máy ghi cùng lúc (mã khách / NCC / báo giá, trả lương, lượt thông báo), rớt mạng lúc
/// làm mới phiên, «báo thành công mà không lưu», ảnh CCCD công khai, lệch 7 giờ.
/// </summary>
[Collection("pos-pg")]
public class ConcurrentWriteFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static readonly ISystemNotificationService Noop =
        DispatchProxy.Create<ISystemNotificationService, MobileDeviceHubTests.NoopProxy>();

    sealed class Env : IWebHostEnvironment
    {
        public string WebRootPath { get; set; } = AppContext.BaseDirectory;
        public IFileProvider WebRootFileProvider { get; set; } = new NullFileProvider();
        public string ApplicationName { get; set; } = "test";
        public IFileProvider ContentRootFileProvider { get; set; } = new NullFileProvider();
        public string ContentRootPath { get; set; } = AppContext.BaseDirectory;
        public string EnvironmentName { get; set; } = "Test";
    }

    /// <summary>Chạy n việc thật sự cùng lúc, mỗi việc một kết nối CSDL (như n máy).</summary>
    async Task<T[]> TogetherAsync<T>(int n, Func<ZKTecoDbContext, int, Task<T>> work)
    {
        var go = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var tasks = Enumerable.Range(0, n).Select(i => Task.Run(async () =>
        {
            await using var db = Fx.NewDb();
            await db.Database.OpenConnectionAsync();
            await go.Task;
            return await work(db, i);
        })).ToArray();
        await Task.Delay(300);
        go.SetResult();
        return await Task.WhenAll(tasks);
    }

    // ─── Mã trùng ───

    [Fact]
    public async Task Nhieu_may_tao_khach_cung_luc_deu_duoc_va_ma_khong_trung()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var codes = await TogetherAsync(8, async (db, i) => Data(await PosPgFixture.As(new PosCustomersController(db), store)
            .Create(new($"Khách {i}", $"09000000{i:00}", null, null, null, null, null, null, null, null, null, null, null))).CustomerCode);
        Assert.Equal(8, codes.Distinct().Count());
    }

    [Fact]
    public async Task Hai_may_tao_khach_cung_so_dien_thoai_thi_chi_mot_may_duoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var errors = await TogetherAsync(4, async (db, i) => Error(await PosPgFixture.As(new PosCustomersController(db), store)
            .Create(new($"Khách {i}", "0911222333", null, null, null, null, null, null, null, null, null, null, null))));
        Assert.Equal(1, errors.Count(e => e == null));
    }

    [Fact]
    public async Task Nhieu_may_tao_nha_cung_cap_cung_luc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var codes = await TogetherAsync(8, async (db, i) => Data(await PosPgFixture.As(new PosPurchaseSuppliersController(db), store)
            .Create(new($"NCC {i}", null, null, null, null, null, null, null, null, null, null))).SupplierCode);
        Assert.Equal(8, codes.Distinct().Count());
    }

    [Fact]
    public async Task Nhieu_may_tao_bao_gia_cung_luc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var nos = await TogetherAsync(6, async (db, i) => Data(await PosPgFixture.As(new PosQuotesController(db, new Env()), store)
            .Create(new(null, $"Anh {i}", "0900000000", null, null, null, null, null, null,
                [new PosQuotesController.QuoteLineInput(null, null, "Tủ bếp", "md", 2, 5_000_000)]))).QuoteNo);
        Assert.Equal(6, nos.Distinct().Count());
    }

    // ─── Làm mới phiên ───

    sealed class Tokens : IAccessTokenService, IRefreshTokenService
    {
        int _n;
        public Task<string> GetTokenAsync(ApplicationUser user) => Task.FromResult("tk" + Interlocked.Increment(ref _n));
        public Task<string> GetImpersonationTokenAsync(ApplicationUser user, Guid impersonatorId) => throw new NotSupportedException();
    }

    [Fact]
    public async Task Rot_mang_luc_lam_moi_phien_van_dung_tiep_duoc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tokens = new Tokens();
        ApplicationUser user;
        await using (var db = Fx.NewDb()) user = await db.Users.FirstAsync(u => u.StoreId == store);

        async Task<string?> Refresh(string? sent)
        {
            await using var db = Fx.NewDb();
            var r = await new AuthenticateService(tokens, tokens, db).Authenticate(user, default, sent);
            return r.IsSuccess ? r.Data!.RefreshToken : null;
        }

        var t0 = await Refresh(null);
        var t1 = await Refresh(t0);
        Assert.NotEqual(t0, t1);
        // App không nhận được t1 (rớt mạng) → gửi lại t0: nhận đúng t1, không bị đăng xuất.
        Assert.Equal(t1, await Refresh(t0));
        var t2 = await Refresh(t1);
        Assert.NotEqual(t1, t2);
        // Mã cũ hai đời thì hết hiệu lực.
        Assert.Null(await Refresh(t0));

        // Hai tab cùng làm mới một lúc → cùng nhận một mã, không tab nào bị văng.
        var both = await TogetherAsync(5, async (db, _) =>
            (await new AuthenticateService(tokens, tokens, db).Authenticate(user, default, t2)).Data?.RefreshToken);
        Assert.Single(both.Distinct());
        Assert.NotNull(both[0]);
        await using var check = Fx.NewDb();
        Assert.Equal(1, await check.UserRefreshTokens.CountAsync(t => t.ApplicationUserId == user.Id));

        // Phiên bị thu hồi thì mã nào cũng không dùng được.
        await check.UserRefreshTokens.Where(t => t.ApplicationUserId == user.Id).ExecuteDeleteAsync();
        Assert.Null(await Refresh(both[0]));
        Assert.Null(await Refresh(t2));
    }

    // ─── Lượt thông báo chuyển khoản ───

    [Fact]
    public async Task Nhieu_khoan_tien_ve_va_mua_luot_cung_luc_khong_mat_luot()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await using (var db = Fx.NewDb())
            await new PosNotificationCreditService(db).GrantAsync(store, 5, PosNotificationCreditLedgerSource.Purchase, null, null, "t");

        var ok = await TogetherAsync(10, async (db, i) =>
        {
            var svc = new PosNotificationCreditService(db);
            if (i % 2 == 0)
            {
                await svc.GrantAsync(store, 3, PosNotificationCreditLedgerSource.Purchase, null, null, "t");
                return true;
            }
            return (await svc.TryConsumeOneAsync(store, PosPaymentNotifyProvider.Tingee, "TX" + i, null, null)).ok;
        });
        Assert.All(ok, Assert.True);

        await using var check = Fx.NewDb();
        var credit = await check.PosStoreNotificationCredits.SingleAsync(x => x.StoreId == store);
        Assert.Equal(5 + 15 - 5, credit.RemainingCount);
        Assert.Equal(5, credit.TotalConsumed);
        Assert.Equal(credit.RemainingCount,
            await check.PosNotificationCreditLedgers.Where(x => x.StoreId == store).SumAsync(x => x.Delta));
    }

    [Fact]
    public async Task Hai_cua_hang_cung_mua_khi_kho_chi_du_mot_goi()
    {
        if (NoDb) return;
        var stores = new[] { await Fx.NewStoreAsync(), await Fx.NewStoreAsync() };
        int before;
        await using (var db = Fx.NewDb())
        {
            var svc = new PosPlatformNotificationCreditService(db, new PosNotificationCreditService(db));
            await svc.TopUpAsync(100, 200, null, "t");
            before = (await svc.GetBalanceAsync()).RemainingCount;
        }
        var ok = await TogetherAsync(2, async (db, i) =>
            (await new PosPlatformNotificationCreditService(db, new PosNotificationCreditService(db))
                .TryAllocateToStoreAsync(stores[i], before, PosNotificationCreditLedgerSource.Purchase, null, null, "t")).ok);
        Assert.Equal(1, ok.Count(x => x));
        await using var check = Fx.NewDb();
        Assert.Equal(before, await check.PosStoreNotificationCredits.Where(x => stores.Contains(x.StoreId)).SumAsync(x => x.RemainingCount));
        var pool = await check.PosPlatformNotificationCredits.SingleAsync();
        Assert.Equal(0, pool.RemainingCount);
    }

    // ─── Trả lương ───

    [Fact]
    public async Task Hai_nguoi_cung_bam_tra_luong_thi_chi_mot_phieu_chi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid slip, user;
        await using (var db = Fx.NewDb())
        {
            user = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
            var emp = new Employee { Id = Guid.NewGuid(), StoreId = store, ManagerId = user, EmployeeCode = "NV" + store.ToString("N")[..6], LastName = "Lê", FirstName = "An" };
            var benefit = new Benefit { Id = Guid.NewGuid(), StoreId = store, Name = "Lương tháng", RateType = SalaryRateType.Monthly, Rate = 10_000_000, Currency = "VND", IsActive = true };
            var p = new Payslip
            {
                Id = Guid.NewGuid(), StoreId = store, EmployeeId = emp.Id, EmployeeUserId = user, SalaryProfileId = benefit.Id,
                Year = 2026, Month = 11, PeriodStart = new(2026, 11, 1), PeriodEnd = new(2026, 11, 30),
                NetSalary = 10_000_000, GrossSalary = 10_000_000, Status = PayslipStatus.Approved, Currency = "VND",
            };
            db.AddRange(emp, benefit, p);
            await db.SaveChangesAsync();
            slip = p.Id;
        }

        var errors = await TogetherAsync(4, (db, _) => PayslipPayments.PayAsync(db, Noop, store, user,
            new PayslipPayRequest(slip, 10_000_000, 0, null, null, null)));

        Assert.Equal(1, errors.Count(e => e == null));
        Assert.All(errors.Where(e => e != null), e => Assert.Contains("đã trả đủ", e));
        await using var check = Fx.NewDb();
        var paid = await check.CashTransactions.Where(c => c.StoreId == store && c.SourceId == slip && c.IsPaid).ToListAsync();
        Assert.Equal(10_000_000, Assert.Single(paid).Amount);
        Assert.Equal(PayslipStatus.Paid, (await check.Payslips.FirstAsync(p => p.Id == slip)).Status);
    }

    // ─── Báo thành công mà không lưu ───

    [Fact]
    public async Task Da_xem_thong_bao_duoc_luu_va_chi_dem_mot_lan()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var id = Guid.NewGuid();
        Guid user;
        await using (var db = Fx.NewDb())
        {
            user = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
            db.SystemAnnouncements.Add(new SystemAnnouncement { Id = id, Title = "Bảo trì", Content = "x" });
            db.AnnouncementDeliveries.Add(new AnnouncementDelivery { Id = Guid.NewGuid(), AnnouncementId = id, UserId = user, StoreId = store });
            await db.SaveChangesAsync();
        }
        await TogetherAsync(3, async (db, _) =>
        {
            var svc = new AnnouncementService(db, null!, null!, [], NullLogger<AnnouncementService>.Instance);
            await svc.MarkSeenAsync(id, user);
            await svc.MarkClickedAsync(id, user);
            await svc.MarkAckedAsync(id, user);
            return true;
        });
        await using var check = Fx.NewDb();
        var d = await check.AnnouncementDeliveries.FirstAsync(x => x.AnnouncementId == id);
        Assert.NotNull(d.SeenAt);
        Assert.NotNull(d.ClickedAt);
        Assert.NotNull(d.AckedAt);
        var a = await check.SystemAnnouncements.FirstAsync(x => x.Id == id);
        Assert.Equal((1, 1, 1), (a.SeenCount, a.ClickedCount, a.AckedCount));
    }

    // ─── Ảnh CCCD ───

    [Theory]
    [InlineData("/stores/abc/employees/cccd/f.jpg", true)]
    [InlineData("/stores/abc/Employees/CCCD/f.jpg", true)]
    [InlineData("/stores//abc//employees//cccd//f.jpg", true)]
    [InlineData("/stores/abc/employees/x/../cccd/f.jpg", true)]
    [InlineData("/stores/abc/employees\\cccd\\f.jpg", true)]
    [InlineData("/stores/abc/employees/avatar.jpg", true)] // ảnh nhân viên: từ đợt 3 cũng phải đăng nhập
    [InlineData("/stores/abc/uploads/pos-products/cccd.jpg", false)]
    [InlineData("/api/upload/serve", false)]
    [InlineData(null, false)]
    public void Anh_cccd_khong_phat_qua_duong_tinh(string? path, bool hidden) =>
        Assert.Equal(hidden, PrivateStaticFilesMiddleware.IsPrivate(path));

    // ─── Lệch 7 giờ ───

    [Fact]
    public void Viec_qua_han_tinh_theo_gio_viet_nam()
    {
        Assert.Equal(DateTimeKind.Unspecified, VnTimeHelper.NowVnWall().Kind);
        // Hạn lưu giờ VN: quá hạn 1 giờ phải báo ngay (trước đây máy chủ UTC báo trễ 7 giờ).
        Assert.True(new WorkTaskDto { DueDate = VnTimeHelper.NowVnWall().AddHours(-1), Status = WorkTaskStatus.InProgress }.IsOverdue);
        Assert.False(new WorkTaskDto { DueDate = VnTimeHelper.NowVnWall().AddHours(1), Status = WorkTaskStatus.InProgress }.IsOverdue);
    }

    [Fact]
    public async Task Loc_ngay_phieu_nhap_theo_ngay_viet_nam()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await using (var db = Fx.NewDb())
        {
            // 01:30 ngày 11/1 giờ VN = 18:30 ngày 10/1 UTC.
            db.PosStockReceipts.Add(new PosStockReceipt
            {
                Id = Guid.NewGuid(), StoreId = store, ReceiptNo = "PN1", Status = PosPurchaseReceiptStatus.Completed,
                ImportDate = new DateTime(2026, 1, 10, 18, 30, 0, DateTimeKind.Utc), IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        async Task<int> CountAsync(int day)
        {
            await using var db = Fx.NewDb();
            var d = new DateTime(2026, 1, day);
            var r = await PosPgFixture.As(new PosPurchaseReceiptsController(db, null!), store).List(
                null, null, null, null, null, null, null, d, d, null);
            var json = System.Text.Json.JsonSerializer.SerializeToElement(((Microsoft.AspNetCore.Mvc.ObjectResult)r.Result!).Value,
                new System.Text.Json.JsonSerializerOptions(System.Text.Json.JsonSerializerDefaults.Web));
            return json.GetProperty("data").GetProperty("total").GetInt32();
        }
        Assert.Equal(1, await CountAsync(11));
        Assert.Equal(0, await CountAsync(10));
    }

    [Fact]
    public async Task Mieng_va_gio_cong_viec_cong_7_gio_mot_lan_va_chi_dong_dang_luu_utc()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var asm = typeof(ZKTecoDbContext).Assembly;
        await using var stream = asm.GetManifestResourceStream(
            asm.GetManifestResourceNames().Single(n => n.EndsWith("WorkTaskTimesVnLocal.sql")))!;
        var sql = await new StreamReader(stream).ReadToEndAsync();
        var utc = new DateTime(2026, 12, 1, 2, 0, 0); // 09:00 giờ VN
        Guid user, old = Guid.NewGuid(), vn = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            user = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
            db.WorkTasks.AddRange(
                new WorkTask { Id = old, StoreId = store, TaskCode = "A", Title = "Lưu UTC", AssignedById = user, CompletedDate = utc.AddMinutes(1), ActualStartDate = utc },
                new WorkTask { Id = vn, StoreId = store, TaskCode = "B", Title = "Đã giờ VN", AssignedById = user, CompletedDate = utc.AddHours(7) });
            await db.SaveChangesAsync();
            db.TaskHistories.AddRange(
                new TaskHistory { Id = Guid.NewGuid(), TaskId = old, UserId = user, ChangeType = "StatusChanged", CreatedAt = utc },
                new TaskHistory { Id = Guid.NewGuid(), TaskId = vn, UserId = user, ChangeType = "StatusChanged", CreatedAt = utc });
            db.TaskTimeLogs.AddRange(
                new TaskTimeLog { Id = Guid.NewGuid(), TaskId = old, StoreId = store, UserId = user, StartAt = utc, EndAt = utc.AddHours(3), CreatedAt = utc },
                new TaskTimeLog { Id = Guid.NewGuid(), TaskId = vn, StoreId = store, UserId = user, StartAt = utc.AddHours(7), CreatedAt = utc });
            await db.SaveChangesAsync();
            await db.Database.ExecuteSqlRawAsync(sql);
            await db.Database.ExecuteSqlRawAsync(sql); // khởi động lại máy chủ: không cộng lần nữa
        }
        await using var check = Fx.NewDb();
        var t = await check.WorkTasks.FirstAsync(x => x.Id == old);
        Assert.Equal((utc.AddHours(7), utc.AddHours(7).AddMinutes(1)), (t.ActualStartDate, t.CompletedDate));
        Assert.Equal(utc.AddHours(7), (await check.WorkTasks.FirstAsync(x => x.Id == vn)).CompletedDate);
        var logs = await check.TaskTimeLogs.Where(l => l.StoreId == store).ToListAsync();
        Assert.All(logs, l => Assert.Equal(utc.AddHours(7), l.StartAt));
        Assert.Equal(utc.AddHours(10), logs.Single(l => l.TaskId == old).EndAt);
    }
}
