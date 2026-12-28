using System.Data.Common;
using System.Net;
using System.Text.Json;
using ClosedXML.Excel;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Middlewares;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.DTOs.Communications;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Rà API 26/12/2026, đợt 3 — báo quản lý khi chấm công nạp cả công ty, việc định kỳ trễ / mất / trùng mã, tệp Excel cắt im
/// lặng ở 5.000 dòng, trang web lạ gọi được API, ảnh riêng tư mở được không cần đăng nhập.
/// </summary>
[Collection("pos-pg")]
public class ScaleSecurityFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    async Task<Guid> UserAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    Employee Emp(Guid store, Guid user, int i, Action<Employee>? set = null)
    {
        var e = new Employee
        {
            Id = Guid.NewGuid(), StoreId = store, ManagerId = user, EmployeeCode = $"{store.ToString("N")[..5]}{i:0000}",
            LastName = "Lê Thị", FirstName = $"Số {i}", CompanyEmail = $"nv{i}@{store:N}.vn",
        };
        set?.Invoke(e);
        return e;
    }

    // ─── Báo quản lý khi chấm công ───

    /// <summary>Đếm số dòng thực sự đọc từ CSDL.</summary>
    sealed class RowCounter : DbCommandInterceptor
    {
        public int Rows;
        public override InterceptionResult DataReaderDisposing(DbCommand command, DataReaderDisposingEventData e, InterceptionResult result)
        {
            Interlocked.Add(ref Rows, e.ReadCount);
            return result;
        }
    }

    [Fact]
    public async Task Bao_quan_ly_dung_nguoi_ma_chi_doc_vai_dong_du_cong_ty_1200_nguoi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserAsync(store);
        ApplicationUser Account(string name) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, UserName = name, NormalizedUserName = name.ToUpperInvariant(), Email = $"{name}@x.vn",
            NormalizedEmail = $"{name}@X.VN".ToUpperInvariant(), SecurityStamp = "x", FirstName = "Q", LastName = "L", IsActive = true,
        };
        var tag = store.ToString("N")[..8];
        var accounts = Enumerable.Range(0, 6).Select(i => Account($"{tag}ql{i}")).ToList();
        // Chuỗi quản lý trực tiếp 4 cấp (chỉ báo 3 cấp), trưởng phòng con + phòng cha; sếp 2 chưa gắn tài khoản, mã NV = tên đăng nhập.
        var boss4 = Emp(store, user, 9004, e => e.ApplicationUserId = accounts[4].Id);
        var boss3 = Emp(store, user, 9003, e => { e.ApplicationUserId = accounts[3].Id; e.DirectManagerEmployeeId = boss4.Id; });
        var boss2 = Emp(store, user, 9002, e => { e.EmployeeCode = accounts[2].UserName!; e.DirectManagerEmployeeId = boss3.Id; });
        var boss1 = Emp(store, user, 9001, e => { e.ApplicationUserId = accounts[1].Id; e.DirectManagerEmployeeId = boss2.Id; });
        var headParent = Emp(store, user, 9010, e => e.ApplicationUserId = accounts[5].Id);
        var parent = new Department { Id = Guid.NewGuid(), StoreId = store, Code = "KHOI", Name = "Khối", ManagerId = headParent.Id };
        var child = new Department { Id = Guid.NewGuid(), StoreId = store, Code = "PHONG", Name = "Phòng", ParentDepartmentId = parent.Id };
        var staff = Emp(store, user, 1, e => { e.DirectManagerEmployeeId = boss1.Id; e.DepartmentId = child.Id; });
        var alone = Emp(store, user, 2);
        await using (var db = Fx.NewDb())
        {
            db.AddRange(accounts);
            db.AddRange(boss4, boss3, boss2, boss1, headParent);
            await db.SaveChangesAsync();
            db.AddRange(parent, child);
            await db.SaveChangesAsync();
            db.AddRange(staff, alone);
            db.AddRange(Enumerable.Range(100, 1200).Select(i => Emp(store, user, i)));
            await db.SaveChangesAsync();
        }

        var counter = new RowCounter();
        await using var read = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseNpgsql(Fx.ConnectionString!).UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking).AddInterceptors(counter).Options);
        var map = await AttendanceNotifyTargets.ManagersAsync(read, store, [staff.Id, alone.Id], NullLogger.Instance);

        Assert.Equal(new[] { accounts[1].Id, accounts[2].Id, accounts[3].Id, accounts[5].Id }.Order(), map[staff.Id].Order());
        Assert.Empty(map[alone.Id]);
        Assert.InRange(counter.Rows, 1, 40); // trước đây đọc cả 1.200 hồ sơ mỗi lượt chấm

        // Tài khoản vừa tự gắn: lưu đúng một cột, không gắn cho hồ sơ thứ hai.
        await using var check = Fx.NewDb();
        Assert.Equal(accounts[2].Id, (await check.Employees.FirstAsync(e => e.Id == boss2.Id)).ApplicationUserId);
    }

    [Fact]
    public async Task Chuoi_quan_ly_vong_tron_khong_lap_vo_han()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserAsync(store);
        var a = Emp(store, user, 1);
        var b = Emp(store, user, 2);
        await using (var db = Fx.NewDb())
        {
            db.AddRange(a, b);
            await db.SaveChangesAsync();
            await db.Employees.Where(e => e.Id == a.Id).ExecuteUpdateAsync(s => s.SetProperty(e => e.DirectManagerEmployeeId, b.Id));
            await db.Employees.Where(e => e.Id == b.Id).ExecuteUpdateAsync(s => s.SetProperty(e => e.DirectManagerEmployeeId, a.Id)
                .SetProperty(e => e.ApplicationUserId, user));
        }
        await using var read = Fx.NewDb();
        var map = await AttendanceNotifyTargets.ManagersAsync(read, store, [a.Id], NullLogger.Instance);
        Assert.Equal([user], map[a.Id]);
    }

    // ─── Mã công việc và việc định kỳ ───

    TaskTemplate Template(Guid store, Guid? emp, DateTime runAt, string name = "Mở ca") => new()
    {
        Id = Guid.NewGuid(), StoreId = store, Name = name, Title = name, RecurrenceType = TaskRecurrenceType.Daily, RecurrenceTime = "08:00",
        NextRunAt = runAt, DueAfterHours = 2, IsActive = true, DefaultAssigneeIds = emp == null ? null : JsonSerializer.Serialize(new[] { emp }),
    };

    [Fact]
    public async Task Nhieu_nguoi_tao_viec_cung_luc_khong_trung_ma_khong_loi()
    {
        if (NoDb) return;
        var stores = new List<(Guid Store, Guid User, Guid Emp)>();
        for (var i = 0; i < 4; i++)
        {
            var s = await Fx.NewStoreAsync();
            var u = await UserAsync(s);
            var e = Emp(s, u, 1);
            await using var db = Fx.NewDb();
            db.Add(e);
            await db.SaveChangesAsync();
            stores.Add((s, u, e.Id));
        }
        var runAt = VnTimeHelper.NowVnWall().Date.AddHours(8);
        // 24 lượt tạo cùng lúc ở 4 cửa hàng — mã là duy nhất toàn hệ thống.
        var made = await Task.WhenAll(Enumerable.Range(0, 24).Select(async i =>
        {
            var (store, user, emp) = stores[i % 4];
            var tpl = Template(store, emp, runAt, $"Việc {i}");
            await using var db = Fx.NewDb();
            db.Add(tpl);
            await db.SaveChangesAsync();
            db.ChangeTracker.Clear();
            var t = await db.TaskTemplates.AsTracking().FirstAsync(x => x.Id == tpl.Id);
            return await TaskRecurrenceRunner.CreateTasksFromTemplateAsync(db, t, runAt, user, null);
        }));
        Assert.All(made, n => Assert.Equal(1, n));
        await using var read = Fx.NewDb();
        var ids = stores.Select(s => s.Store).ToList();
        var codes = await read.WorkTasks.Where(t => ids.Contains(t.StoreId)).Select(t => t.TaskCode).ToListAsync();
        Assert.Equal(24, codes.Count);
        Assert.Equal(24, codes.Distinct().Count());
        Assert.All(codes, c => Assert.Matches(@"^TASK-\d{8}-\d{4,}$", c));
    }

    [Fact]
    public async Task Ma_viec_qua_9999_van_tang_tiep()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserAsync(store);
        await using var db = Fx.NewDb();
        await using var tx = await db.Database.BeginTransactionAsync(); // hủy sau test: không đẩy số của test khác lên
        var prefix = $"TASK-{VnTimeHelper.NowVnWall():yyyyMMdd}-";
        db.AddRange(new[] { "99998", "99999", "100000" }.Select(n => new WorkTask
        {
            Id = Guid.NewGuid(), StoreId = store, TaskCode = prefix + n, Title = n, AssignedById = user, IsActive = true,
        }));
        await db.SaveChangesAsync();
        Assert.Equal([prefix + "100001", prefix + "100002"], await TaskWorkflowHelper.NextTaskCodesAsync(db, 2));
    }

    [Fact]
    public async Task Hon_50_mau_den_han_cung_gio_chay_het_trong_mot_luot_khong_tao_doi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserAsync(store);
        var emp = Emp(store, user, 1);
        var now = new DateTime(2032, 5, 4, 8, 1, 0);
        var templates = Enumerable.Range(0, 120).Select(i => Template(store, emp.Id, now.AddMinutes(-1), $"Mẫu {i}")).ToList();
        var later = Template(store, emp.Id, now.AddHours(1), "Chưa tới giờ");
        var missed = Template(store, emp.Id, now.AddHours(-13), "Lỡ quá 12 giờ");
        await using (var db = Fx.NewDb())
        {
            db.Add(emp);
            db.AddRange(templates);
            db.AddRange(later, missed);
            await db.SaveChangesAsync();
        }

        async Task<int> Round(DateTime at)
        {
            await using var db = Fx.NewDb();
            var due = (await TaskRecurrenceBackgroundService.DueTemplatesAsync(db, at, default)).Where(d => d.StoreId == store).ToList();
            var n = 0;
            foreach (var (id, _) in due) n += await TaskRecurrenceBackgroundService.RunTemplateAsync(db, null, id, at, NullLogger.Instance, default);
            return n;
        }
        Assert.Equal(120, await Round(now)); // trước đây mỗi 5 phút chỉ 50 mẫu của toàn hệ thống
        Assert.Equal(0, await Round(now.AddMinutes(5)));

        await using var read = Fx.NewDb();
        Assert.Equal(120, await read.WorkTasks.CountAsync(t => t.StoreId == store));
        Assert.Equal(now.Date.AddDays(1).AddHours(8), (await read.TaskTemplates.FirstAsync(t => t.Id == templates[0].Id)).NextRunAt);
        Assert.False(await read.WorkTasks.AnyAsync(t => t.TemplateId == missed.Id));
        Assert.True((await read.TaskTemplates.FirstAsync(t => t.Id == missed.Id)).NextRunAt > now);
    }

    /// <summary>Lỗi lần lưu có việc mới (mất kết nối giữa chừng).</summary>
    sealed class FailTaskSave : SaveChangesInterceptor
    {
        public bool On = true;
        public override ValueTask<InterceptionResult<int>> SavingChangesAsync(DbContextEventData e, InterceptionResult<int> r, CancellationToken ct = default) =>
            On && e.Context!.ChangeTracker.Entries<WorkTask>().Any(x => x.State == EntityState.Added)
                ? throw new InvalidOperationException("mất kết nối")
                : ValueTask.FromResult(r);
    }

    [Fact]
    public async Task Tao_viec_dinh_ky_loi_thi_luot_sau_lam_lai_khong_mat_viec_ca_ngay()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var user = await UserAsync(store);
        var emp = Emp(store, user, 1);
        var now = new DateTime(2032, 6, 4, 8, 1, 0);
        var tpl = Template(store, emp.Id, now.AddMinutes(-1));
        await using (var seed = Fx.NewDb())
        {
            seed.AddRange(emp, tpl);
            await seed.SaveChangesAsync();
        }
        var fail = new FailTaskSave();
        await using var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseNpgsql(Fx.ConnectionString!).UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking).AddInterceptors(fail).Options);
        Assert.Equal(0, await TaskRecurrenceBackgroundService.RunTemplateAsync(db, null, tpl.Id, now, NullLogger.Instance, default));
        await using (var read = Fx.NewDb())
            Assert.Equal(tpl.NextRunAt, (await read.TaskTemplates.FirstAsync(t => t.Id == tpl.Id)).NextRunAt);
        fail.On = false;
        Assert.Equal(1, await TaskRecurrenceBackgroundService.RunTemplateAsync(db, null, tpl.Id, now.AddMinutes(5), NullLogger.Instance, default));
        Assert.Equal(0, await TaskRecurrenceBackgroundService.RunTemplateAsync(db, null, tpl.Id, now.AddMinutes(10), NullLogger.Instance, default));
    }

    // ─── Tệp Excel ───

    static List<string> Column(FileContentResult file, int column, string header)
    {
        using var wb = new XLWorkbook(new MemoryStream(file.FileContents));
        var ws = wb.Worksheets.First();
        var start = ws.Column(column).CellsUsed().First(c => c.GetString() == header).Address.RowNumber;
        return ws.Column(column).CellsUsed().Where(c => c.Address.RowNumber > start).Select(c => c.GetString()).ToList();
    }

    [Fact]
    public async Task Xuat_don_hang_du_6500_don_khong_cat_o_5000()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var at = new DateTime(2026, 3, 1, 3, 0, 0, DateTimeKind.Utc);
        await using (var db = Fx.NewDb())
        {
            db.AddRange(Enumerable.Range(1, 6500).Select(i => new PosSaleOrder
            {
                Id = Guid.NewGuid(), StoreId = store, OrderNo = $"DH{i:00000}", SaleDate = at.AddMinutes(i / 10), SubTotal = 1000, Total = 1000,
                PaidAmount = 1000, IsActive = true,
            }));
            await db.SaveChangesAsync();
        }
        await using var read = Fx.NewDb();
        var file = Assert.IsType<FileContentResult>(await Sales(read, store).ExportExcel(null, null, null, null, null, null));
        var codes = Column(file, 1, "Mã đơn").Where(c => c.StartsWith("DH")).ToList();
        Assert.Equal(6500, codes.Count);
        Assert.Equal(6500, codes.Distinct().Count());
        Assert.StartsWith("DH0650", codes[0]);
    }

    [Fact]
    public async Task Xuat_the_kho_du_6500_dong()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, 6500, 1000, 5000);
        await using (var db = Fx.NewDb())
        {
            db.AddRange(Enumerable.Range(1, 6500).Select(i => new PosStockTransaction
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = p.Id, TransactionType = PosStockTransactionType.StockIn, QtyChange = 1, QtyAfter = i,
                IsActive = true, ReferenceNo = $"PN{i:00000}", CreatedAt = new DateTime(2026, 3, 1, 3, 0, 0, DateTimeKind.Utc).AddMinutes(i / 10),
            }));
            await db.SaveChangesAsync();
        }
        await using var read = Fx.NewDb();
        var file = Assert.IsType<FileContentResult>(await PosPgFixture.As(new PosStockController(read), store)
            .ExportTransactionsExcel(p.Id, null, null, null));
        var refs = Column(file, 2, "Chứng từ").Where(c => c.StartsWith("PN")).ToList();
        Assert.Equal(6500, refs.Distinct().Count());
        Assert.Equal(6500, refs.Count);
    }

    [Fact]
    public void Qua_100_nghin_dong_thi_bao_chia_nho_chu_khong_cat()
    {
        Assert.Null(ExportLimit.TooMany(100_000, "đơn hàng"));
        Assert.Equal("Có 100.001 đơn hàng, mỗi tệp chứa tối đa 100.000 dòng. Hãy chọn khoảng ngày ngắn hơn rồi xuất lại.",
            ExportLimit.TooMany(100_001, "đơn hàng"));
    }

    [Fact]
    public async Task Nhap_kiem_kho_7000_dong_du_het_qua_muc_thi_tu_choi()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var products = Enumerable.Range(1, 7000).Select(i => new PosProduct
        {
            Id = Guid.NewGuid(), StoreId = store, ProductCode = $"KK{i:00000}", Name = $"Hàng {i}", ProductType = PosProductType.Goods, OnHandQty = 5, IsActive = true,
        }).ToList();
        await using (var db = Fx.NewDb())
        {
            db.AddRange(products);
            await db.SaveChangesAsync();
        }
        await using var ctx = Fx.NewDb();
        var ctl = PosPgFixture.As(new PosStockCountsController(ctx), store);
        var count = Data(await ctl.CreateCount(new PosStockCountsController.CreateStockCountDto("KK", null)));
        PosStockCountsController.ImportCountLineInput Line(Guid id) => new(id, null, null, null, 3);

        var watch = System.Diagnostics.Stopwatch.StartNew();
        var r = Data(await ctl.ImportLines(count.Id, new PosStockCountsController.ImportCountLinesDto("set", products.Select(p => Line(p.Id)).ToList())));
        Assert.Empty(r.Errors);
        Assert.Equal(7000, r.Created);
        Assert.InRange(watch.Elapsed.TotalSeconds, 0, 40);
        await using var read = Fx.NewDb();
        Assert.Equal(7000, await read.PosStockCountLines.CountAsync(l => l.CountId == count.Id && l.CountedQty == 3));

        var tooMany = Error(await ctl.ImportLines(count.Id, new PosStockCountsController.ImportCountLinesDto("set", Enumerable.Range(0, 20_001).Select(_ => Line(products[0].Id)).ToList())));
        Assert.Contains("chia thành nhiều tệp", tooMany);
        var scan = Error(await ctl.ScanCodes(count.Id, new PosStockCountsController.ScanCountCodesDto(Enumerable.Repeat("KK00001", 5001).ToList(), "V2s")));
        Assert.Contains("tối đa 5.000", scan);
    }

    // ─── Trang web được gọi API ───

    [Theory]
    [InlineData("https://sboxhrm.com", false, true)]
    [InlineData("https://www.sboxpos.com", false, true)]
    [InlineData("https://sbox.sana.vn", false, true)]
    [InlineData("https://may-chu-khach.vn", false, true)]            // khai trong cấu hình
    [InlineData("https://trang-la.vn", false, false)]
    [InlineData("https://sboxpos.com.trang-la.vn", false, false)]
    [InlineData("https://trang-la-sboxpos.com", false, false)]
    [InlineData("https://sboxpos.com:8443", false, false)]
    [InlineData("http://localhost:7079", false, false)]
    [InlineData("http://localhost:7079", true, true)]
    [InlineData("http://192.168.1.20:7079", true, true)]
    [InlineData("http://192.168.1.20.trang-la.vn", true, false)]
    [InlineData("https://trang-la.vn", true, false)]
    [InlineData("null", true, false)]
    [InlineData("file://", true, false)]
    [InlineData("", true, false)]
    [InlineData(null, true, false)]
    public void Chi_trang_cua_sbox_duoc_goi_api(string? origin, bool development, bool allowed) =>
        Assert.Equal(allowed, CorsOrigins.IsAllowed(origin, ["https://may-chu-khach.vn/"], development));

    // ─── Tệp riêng tư ───

    [Theory]
    [InlineData("/stores/abc/employees/photos/a.jpg", true)]
    [InlineData("/stores/abc/uploads/face-registrations/a.jpg", true)]
    [InlineData("/stores/abc/uploads/mobile-site-photos/a.jpg", true)]
    [InlineData("/stores/abc/uploads/communications/a.jpg", true)]
    [InlineData("/stores/abc/tax/dependents/a.pdf", true)]
    [InlineData("/stores/abc/a.jpg", true)]
    [InlineData("/STORES/abc/Employees/photos/a.jpg", true)]
    [InlineData("/stores//abc/./employees/photos/a.jpg", true)]
    [InlineData("/stores/abc/uploads/pos-products/../hr-finance/a.jpg", true)]
    [InlineData("/stores/abc/uploads/hr-finance/pos-products/a.jpg", true)]
    [InlineData("/uploads/tasks/00000000000000000000000000000001/202611/a.jpg", true)]
    [InlineData("/uploads/a.jpg", true)]
    [InlineData("/abc/uploads/feedback/a.jpg", true)]
    [InlineData("/stores/abc/uploads/pos-products/a.jpg", false)]
    [InlineData("/stores/abc/customer-display/a.mp4", false)]
    [InlineData("/stores/abc/uploads/qr-order/a.png", false)]
    [InlineData("/uploads/customer-display/a.png", false)]
    [InlineData("/abc/uploads/pos-products/a.jpg", false)]
    [InlineData("/catalog/pos-samples/a.jpg", false)]
    [InlineData("/assets/logo.png", false)]
    [InlineData("/main.dart.js", false)]
    [InlineData("/api/upload/serve", false)]
    [InlineData("/api/uploads/x", false)]
    [InlineData("/", false)]
    [InlineData(null, false)]
    public void Thu_muc_nao_khach_xem_duoc(string? path, bool hidden) => Assert.Equal(hidden, PrivateStaticFilesMiddleware.IsPrivate(path));

    [Theory]
    [InlineData("https://sboxhrm.com/stores/abc/uploads/hr-finance/a.pdf", "stores/abc/uploads/hr-finance/a.pdf")]
    [InlineData("/stores/abc/a.jpg", "stores/abc/a.jpg")]
    [InlineData("wwwroot/uploads/a.jpg", "uploads/a.jpg")]
    [InlineData("/api/upload/serve?path=stores%2Fabc%2Fa.jpg", "stores/abc/a.jpg")]
    [InlineData("https://sboxpos.com/api/upload/signed?path=stores%2Fabc%2Fa.jpg&exp=1&sig=2", "stores/abc/a.jpg")]
    [InlineData("/stores/abc/../khac/a.jpg", null)]
    [InlineData("/stores/abc/%2e%2e/khac/a.jpg", null)]
    [InlineData("", null)]
    public void Doi_link_da_luu_ve_duong_dan(string url, string? expected) => Assert.Equal(expected, StoreFilePath.Relative(url));

    sealed class Clock : TimeProvider
    {
        DateTimeOffset _now = DateTimeOffset.UtcNow;
        public void Advance(TimeSpan by) => _now += by;
        public override DateTimeOffset GetUtcNow() => _now;
    }

    static IConfiguration Config(params (string Key, string Value)[] extra) => new ConfigurationBuilder().AddInMemoryCollection(
        extra.Append(("JwtSettings:AccessTokenSecret", "khoa-thu-nghiem-du-dai-32-ky-tu-tro-len"))
            .Select(x => new KeyValuePair<string, string?>(x.Item1, x.Item2))).Build();

    async Task<string> CodeAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        return (await db.Stores.FirstAsync(s => s.Id == store)).Code;
    }

    /// <summary>Chạy qua đúng chuỗi middleware của máy chủ; true = tới được phần phát tệp tĩnh.</summary>
    async Task<Func<string, string, Guid?, Task<bool>>> StaticPipelineAsync(RecentStoreIps ips, bool allowOldApps)
    {
        var sp = new ServiceCollection()
            .AddSingleton(Config((PrivateStaticFilesMiddleware.AllowOldAppsKey, allowOldApps ? "true" : "false")))
            .AddMemoryCache(o => o.SizeLimit = 100).AddSingleton(ips).AddScoped(_ => Fx.NewDb()).BuildServiceProvider();
        var reached = false;
        var app = new ApplicationBuilder(sp);
        app.UsePrivateStaticFiles();
        app.UseRecentStoreIps();
        app.Run(_ => { reached = true; return Task.CompletedTask; });
        var run = app.Build();
        await Task.CompletedTask;
        return async (path, ip, loginStore) =>
        {
            using var scope = sp.CreateScope();
            var ctx = loginStore is Guid s
                ? PosPgFixture.As(new PosStockController(null!), s).HttpContext
                : new DefaultHttpContext();
            ctx.RequestServices = scope.ServiceProvider;
            ctx.Request.Path = path;
            ctx.Connection.RemoteIpAddress = IPAddress.Parse(ip);
            reached = false;
            await run(ctx);
            Assert.Equal(reached ? 200 : 404, ctx.Response.StatusCode);
            return reached;
        };
    }

    [Fact]
    public async Task Duong_tinh_chan_nguoi_ngoai_app_cu_chi_xem_duoc_tep_cua_hang_vua_dang_nhap()
    {
        if (NoDb) return;
        var (mine, other) = (await Fx.NewStoreAsync(), await Fx.NewStoreAsync());
        var (code, codeOther) = (await CodeAsync(mine), await CodeAsync(other));
        await using (var db = Fx.NewDb())
            await db.Stores.Where(s => s.Id == mine).ExecuteUpdateAsync(s => s.SetProperty(x => x.PreviousCodes, "macu" + code));
        var clock = new Clock();
        var get = await StaticPipelineAsync(new RecentStoreIps(clock), allowOldApps: true);
        var photo = $"/stores/{code}/employees/photos/a.jpg";

        Assert.False(await get(photo, "1.2.3.4", null));                                // người lạ có link
        Assert.True(await get($"/stores/{code}/uploads/pos-products/a.jpg", "1.2.3.4", null)); // ảnh hàng hóa vẫn công khai
        Assert.True(await get("/api/pos/x", "1.2.3.4", mine));                          // app cũ gọi API (đã đăng nhập)
        Assert.True(await get(photo, "1.2.3.4", null));
        Assert.True(await get($"/stores/macu{code}/employees/photos/a.jpg", "1.2.3.4", null)); // tệp trước khi đổi mã
        Assert.False(await get($"/stores/{codeOther}/employees/photos/a.jpg", "1.2.3.4", null)); // cửa hàng khác
        Assert.False(await get($"/stores/{code}/employees/cccd/front/a.jpg", "1.2.3.4", null)); // giấy tờ: không bao giờ
        Assert.False(await get(photo, "1.2.3.5", null));                                // máy khác
        clock.Advance(TimeSpan.FromHours(3));
        Assert.False(await get(photo, "1.2.3.4", null));                                // đã lâu không dùng

        var strict = await StaticPipelineAsync(new RecentStoreIps(clock), allowOldApps: false);
        Assert.True(await strict("/api/pos/x", "1.2.3.4", mine));
        Assert.False(await strict(photo, "1.2.3.4", null));
    }

    [Fact]
    public void Dia_chi_mang_ipv6_doi_duoi_van_nhan_ra_cung_mang()
    {
        var ips = new RecentStoreIps();
        var store = Guid.NewGuid();
        ips.Touch(IPAddress.Parse("2402:800:61c7:1::abcd"), store);
        Assert.Equal([store], ips.StoresOf(IPAddress.Parse("2402:800:61c7:1:9999::1")));
        Assert.Empty(ips.StoresOf(IPAddress.Parse("2402:800:61c7:2::abcd")));
        ips.Touch(IPAddress.Parse("::ffff:14.160.0.1"), store);
        Assert.Equal([store], ips.StoresOf(IPAddress.Parse("14.160.0.1")));
        foreach (var proxy in new[] { "127.0.0.1", "10.0.0.1", "172.18.0.1", "192.168.1.5", "::1", "fd00::1" }) // chung cho mọi khách
        {
            ips.Touch(IPAddress.Parse(proxy), store);
            Assert.Empty(ips.StoresOf(IPAddress.Parse(proxy)));
        }
    }

    sealed class Env(string root) : IWebHostEnvironment
    {
        public string WebRootPath { get; set; } = Path.Combine(root, "wwwroot");
        public IFileProvider WebRootFileProvider { get; set; } = new NullFileProvider();
        public string ApplicationName { get; set; } = "test";
        public IFileProvider ContentRootFileProvider { get; set; } = new NullFileProvider();
        public string ContentRootPath { get; set; } = root;
        public string EnvironmentName { get; set; } = "Test";
    }

    [Fact]
    public async Task Xem_tep_qua_dang_nhap_va_link_tam_dung_cua_hang()
    {
        if (NoDb) return;
        var (mine, other) = (await Fx.NewStoreAsync(), await Fx.NewStoreAsync());
        var (code, codeOther) = (await CodeAsync(mine), await CodeAsync(other));
        await using (var db = Fx.NewDb())
            await db.Stores.Where(s => s.Id == mine).ExecuteUpdateAsync(s => s.SetProperty(x => x.PreviousCodes, "macu" + code));
        var root = Path.Combine(Path.GetTempPath(), "sbox-priv-" + Guid.NewGuid().ToString("N"));
        string pdf = $"stores/{code}/uploads/hr-finance/a.pdf", old = $"stores/macu{code}/employees/photos/a.jpg",
            task = $"uploads/tasks/{mine:N}/202611/a.jpg", foreign = $"stores/{codeOther}/uploads/hr-finance/a.pdf",
            foreignTask = $"uploads/tasks/{other:N}/202611/a.jpg";
        try
        {
            foreach (var f in new[] { pdf, old, task, foreign, foreignTask })
            {
                var full = Path.Combine(root, "wwwroot", f);
                Directory.CreateDirectory(Path.GetDirectoryName(full)!);
                await File.WriteAllBytesAsync(full, [1, 2, 3]);
            }
            await using var db = Fx.NewDb();
            var signer = new StoreFileSigner(Config());
            UploadController Ctl(string role = "Admin") =>
                PosPgFixture.As(new UploadController(null!, null!, db, new Env(root), NullLogger<UploadController>.Instance), mine, role);

            foreach (var path in new[] { pdf, old, task })
            {
                var c = Ctl("Employee");
                Assert.IsType<PhysicalFileResult>(await c.ServeFile(path));
                Assert.StartsWith("private", c.Response.Headers.CacheControl.ToString());
            }
            foreach (var path in new[] { foreign, foreignTask }) // trước đây ảnh công việc cửa hàng khác ai đăng nhập cũng xem được
            {
                var c = Ctl();
                Assert.Equal(403, Assert.IsType<ObjectResult>(await c.ServeFile(path)).StatusCode);
                Assert.Equal("", c.Response.Headers.CacheControl.ToString()); // lỗi không bị trình duyệt giữ lại
                Assert.Equal(403, Assert.IsType<ObjectResult>(await Ctl().OpenLink("https://sboxhrm.com/" + path, signer)).StatusCode);
            }
            Assert.IsType<BadRequestObjectResult>(await Ctl().OpenLink("appsettings.json", signer));
            Assert.IsType<BadRequestObjectResult>(await Ctl().OpenLink("/stores/../appsettings.json", signer));

            var link = JsonSerializer.SerializeToElement(Assert.IsType<OkObjectResult>(await Ctl().OpenLink("https://sboxhrm.com/" + pdf, signer)).Value)
                .GetProperty("data").GetProperty("url").GetString()!;
            var q = Microsoft.AspNetCore.WebUtilities.QueryHelpers.ParseQuery(link[link.IndexOf('?')..]);
            var (p, exp, sig) = (q["path"].ToString(), long.Parse(q["exp"]!), q["sig"].ToString());
            Assert.Equal(pdf, p);
            Assert.Equal("application/pdf", Assert.IsType<PhysicalFileResult>(Ctl().SignedFile(p, exp, sig, signer)).ContentType);
            Assert.IsType<NotFoundObjectResult>(Ctl().SignedFile(foreign, exp, sig, signer));     // đổi tệp
            Assert.IsType<NotFoundObjectResult>(Ctl().SignedFile(p, exp + 86400, sig, signer));   // kéo dài hạn
            Assert.IsType<NotFoundObjectResult>(Ctl().SignedFile(p, exp, "", signer));
            Assert.False(signer.Verify(p, DateTimeOffset.UtcNow.AddMinutes(-1).ToUnixTimeSeconds(), sig));
            Assert.False(new StoreFileSigner(new ConfigurationBuilder().AddInMemoryCollection(
                [new("JwtSettings:AccessTokenSecret", "khoa-khac")]).Build()).Verify(p, exp, sig));
        }
        finally
        {
            if (Directory.Exists(root)) Directory.Delete(root, true);
        }
    }

    [Fact]
    public async Task Bai_chia_se_cong_khai_van_thay_anh_nhung_khong_muon_de_mo_tep_cua_hang_khac()
    {
        if (NoDb) return;
        var (mine, other) = (await Fx.NewStoreAsync(), await Fx.NewStoreAsync());
        var (code, codeOther) = (await CodeAsync(mine), await CodeAsync(other));
        var token = Guid.NewGuid().ToString("N");
        string own = $"/stores/{code}/uploads/communications/a.jpg", foreign = $"/stores/{codeOther}/uploads/communications/b.jpg",
            card = $"/stores/{code}/employees/cccd/front/c.jpg";
        await using (var db = Fx.NewDb())
        {
            db.Add(new InternalCommunication
            {
                Id = Guid.NewGuid(), StoreId = mine, Title = "Tin", Status = CommunicationStatus.Published, IsPublicShareEnabled = true, PublicShareToken = token,
                AuthorId = await UserAsync(mine), ThumbnailUrl = "https://sboxhrm.com" + own, AttachedImages = JsonSerializer.Serialize(new[] { own, foreign, card, "https://ngoai.vn/x.jpg" }),
                Content = $"<p>a</p><img alt=\"x\" src=\"{own}\"><img src='{foreign}'>",
            });
            await db.SaveChangesAsync();
        }
        await using var read = Fx.NewDb();
        var ctl = new CommunicationPublicController(read, new StoreFileSigner(Config()), NullLogger<CommunicationPublicController>.Instance)
        {
            ControllerContext = new ControllerContext { HttpContext = new DefaultHttpContext() },
        };
        var dto = ((AppResponse<PublicCommunicationViewDto>)Assert.IsType<OkObjectResult>(await ctl.GetByShareToken(token, countView: false)).Value!).Data!;
        Assert.StartsWith("/api/upload/signed?path=", dto.ThumbnailUrl);
        Assert.StartsWith("/api/upload/signed?path=", dto.AttachedImages[0]);
        Assert.Equal([foreign, card, "https://ngoai.vn/x.jpg"], dto.AttachedImages.Skip(1));
        Assert.Contains("<img alt=\"x\" src=\"/api/upload/signed?path=", dto.Content);
        Assert.Contains("&amp;sig=", dto.Content);
        Assert.Contains($"<img src='{foreign}'>", dto.Content);
    }

    [Fact]
    public void Phieu_hoan_thanh_nhan_ra_anh_du_khac_ten_mien_hoac_link_drive_da_doi_chu_ky()
    {
        var server = new TaskAttachment { Id = Guid.NewGuid(), FilePath = "/uploads/tasks/x/202611/A.jpg", StorageKind = "server" };
        Assert.Equal(TaskMediaService.MatchKey(server), TaskMediaService.MatchKey("https://sboxpos.com/uploads/tasks/x/202611/A.jpg"));
        var drive = new TaskAttachment { Id = Guid.NewGuid(), FilePath = "gdrive://abc", StorageKind = "gdrive" };
        Assert.Equal(TaskMediaService.MatchKey(drive), TaskMediaService.MatchKey($"/api/tasks/media/{drive.Id}/content?exp=1&sig=cu"));
    }
}
