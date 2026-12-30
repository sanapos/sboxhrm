using System.Data.Common;
using MediatR;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Commands.AdvanceRequests;
using ZKTecoADMS.Application.DTOs.AdvanceRequests;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Infrastructure.Interceptors;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Một phiếu ứng lương chỉ vào sổ quỹ một lần, và đã vào sổ thì phiếu ứng phải ghi «đã chi». Trước đây lần chi lưu ba, bốn
/// bước rời nhau: hỏng giữa chừng thì tiền đã ra quỹ mà phiếu ứng vẫn «chờ chi» nên lương không trừ, bấm lại lần nào cũng báo hỏng
/// và để thêm một dòng lịch sử chi trả.
/// </summary>
[Collection("pos-pg")]
public class AdvancePayoutOnceTests(PosPgFixture fx) : PosFlowTestBase(fx), IAsyncLifetime
{
    // ─── Dựng dữ liệu ────────────────────────────────────────────────

    const string RangBuoc = "UX_CashTransactions_HrmSource";

    /// <summary>
    /// «Mỗi chứng từ nhân sự chỉ một phiếu thu chi còn hiệu lực» nằm trong tệp cập nhật cấu trúc, không có trong model, nên
    /// CSDL của bài thử không có sẵn. Thiếu nó thì mã sai vẫn qua được bài thử mà hỏng trên máy chủ thật.
    /// </summary>
    public async Task InitializeAsync()
    {
        if (NoDb) return;
        _ = GhepTen.Value;
        await using var stream = typeof(ZKTecoDbContext).Assembly
            .GetManifestResourceStream("ZKTecoADMS.Infrastructure.SchemaPatches.EnsureCompleteSchema.sql")!;
        var tao = SqlScriptSplitter.Split(await new StreamReader(stream).ReadToEndAsync())
            .Single(x => x.Contains("CREATE UNIQUE INDEX") && x.Contains(RangBuoc));
        await using var db = Fx.NewDb();
        await db.Database.ExecuteSqlRawAsync(tao);
    }

    public async Task DisposeAsync()
    {
        if (NoDb) return;
        await using var db = Fx.NewDb();
        await db.Database.ExecuteSqlRawAsync($"DROP INDEX IF EXISTS \"{RangBuoc}\"");
    }

    /// <summary>Cách ghép tên nhân viên / người duyệt vào câu trả về, nạp như lúc máy chủ khởi động.</summary>
    static readonly Lazy<bool> GhepTen = new(() =>
    {
        Mapster.TypeAdapterConfig.GlobalSettings.Scan(typeof(PayAdvanceRequestCommand).Assembly);
        return true;
    });

    const decimal Xin = 3_000_000m, Duyet = 2_000_000m;

    sealed record Phieu(Guid Store, Guid Chu, Guid NhanVien, Guid Id);

    /// <summary>Những gì đang nằm trong sổ của cửa hàng (phiếu đã hủy / đã xóa không tính).</summary>
    sealed record So(int GiaoDich, int PhieuDaChi, int PhieuCho, decimal TienRa, bool DaChi);

    static readonly So ChuaChi = new(0, 0, 0, 0, false), ChiMotLan = new(1, 1, 0, Duyet, true);

    readonly ActivityAuditCollector _trail = new();

    /// <summary>DbContext với đúng các bộ chặn của máy chủ thật.</summary>
    ZKTecoDbContext Db(params IInterceptor[] extra) => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseNpgsql(Fx.ConnectionString!)
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .AddInterceptors([new AuditableEntityInterceptor(), new ActivityAuditInterceptor(_trail), new CashSourceInterceptor(),
            new BranchStockInterceptor(new BranchContext()), .. extra])
        .Options);

    /// <summary>
    /// Phiếu ứng 3 triệu, đã duyệt 2 triệu. <paramref name="phieuCho"/>: đã có phiếu chi chờ như khi duyệt trên app.
    /// <paramref name="tuDuyet"/>: chủ tự ứng cho mình rồi tự duyệt.
    /// </summary>
    async Task<Phieu> PhieuAsync(bool phieuCho, Guid? store = null, int capDuyet = 0,
        AdvanceRequestStatus tt = AdvanceRequestStatus.Approved, bool tuDuyet = false)
    {
        var s = store ?? await Fx.NewStoreAsync();
        await using var db = Db();
        var chu = await db.Users.Where(u => u.StoreId == s && u.LastName == "Admin").Select(u => u.Id).FirstAsync();
        var nv = Guid.NewGuid();
        var email = $"nv{nv:N}@sbox.vn";
        db.Users.Add(new ApplicationUser
        {
            Id = nv, StoreId = s, UserName = email, NormalizedUserName = email.ToUpperInvariant(), Email = email,
            NormalizedEmail = email.ToUpperInvariant(), SecurityStamp = Guid.NewGuid().ToString(), FirstName = "An", LastName = "Nguyễn",
        });
        await db.SaveChangesAsync();
        var emp = new Employee
        {
            Id = Guid.NewGuid(), StoreId = s, ApplicationUserId = nv, FirstName = "An", LastName = "Nguyễn", EmployeeCode = "NV" + nv.ToString("N")[..6],
            CompanyEmail = email, WorkStatus = EmployeeWorkStatus.Active, IsActive = true, ManagerId = chu,
        };
        db.Employees.Add(emp);
        await db.SaveChangesAsync();
        var duyet = tt == AdvanceRequestStatus.Approved;
        var adv = new AdvanceRequest
        {
            Id = Guid.NewGuid(), StoreId = s, EmployeeId = emp.Id, EmployeeUserId = nv, Amount = Xin, ApprovedAmount = duyet ? Duyet : null,
            Reason = "Đóng học phí", RequestDate = DateTime.UtcNow, Status = tt, ApprovedById = !duyet ? null : tuDuyet ? nv : chu,
            ApprovedDate = duyet ? DateTime.UtcNow : null, ForMonth = 12, ForYear = 2026, IsActive = true, TotalApprovalLevels = Math.Max(1, capDuyet),
        };
        db.AdvanceRequests.Add(adv);
        for (var i = 1; i <= capDuyet; i++)
            db.AdvanceApprovalRecords.Add(new AdvanceApprovalRecord
            {
                Id = Guid.NewGuid(), StoreId = s, AdvanceRequestId = adv.Id, StepOrder = i, StepName = "Cấp " + i,
                Status = duyet ? ApprovalStatus.Approved : ApprovalStatus.Pending, ActualUserId = duyet ? chu : null,
            });
        await db.SaveChangesAsync();
        if (phieuCho) Assert.NotNull(await PaymentFinanceHelper.CreateAdvancePendingOnApproveAsync(db, adv, s, chu));
        return new Phieu(s, chu, nv, adv.Id);
    }

    /// <summary>
    /// Thêm một phiếu y hệt phiếu đang có, như dữ liệu ghi trùng trước khi có ràng buộc: bản thứ hai không gắn nguồn, chỉ còn
    /// mã phiếu ứng trong ghi chú.
    /// </summary>
    async Task NhanDoiPhieuChiAsync(Phieu p)
    {
        await using var db = Fx.NewDb();
        var c = await db.CashTransactions.SingleAsync(x => x.StoreId == p.Store);
        c.Id = Guid.NewGuid();
        c.TransactionCode += "-B";
        (c.SourceType, c.SourceId) = (null, null);
        db.CashTransactions.Add(c);
        await db.SaveChangesAsync();
    }

    async Task<So> SoAsync(Phieu p)
    {
        await using var db = Fx.NewDb();
        var cash = (await db.CashTransactions.Where(c => c.StoreId == p.Store && c.IsActive && c.Status != CashTransactionStatus.Cancelled)
            .ToListAsync()).Where(c => (c.InternalNote ?? "").Contains(p.Id.ToString())).ToList();
        var paid = cash.Where(c => c.IsPaid && c.Status == CashTransactionStatus.Completed).ToList();
        return new So(
            await db.PaymentTransactions.CountAsync(t => t.AdvanceRequestId == p.Id && t.Status != "Cancelled"),
            paid.Count, cash.Count - paid.Count, paid.Sum(c => c.Amount),
            await db.AdvanceRequests.Where(a => a.Id == p.Id).Select(a => a.IsPaid).FirstOrDefaultAsync());
    }

    async Task<AdvanceRequest?> DocAsync(Phieu p)
    {
        await using var db = Fx.NewDb();
        return await db.AdvanceRequests.Include(a => a.ApprovalRecords).FirstOrDefaultAsync(a => a.Id == p.Id);
    }

    // ─── Chạy lệnh như máy chủ ───────────────────────────────────────

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    sealed class NoTargets : INotificationTargetResolver
    {
        public Task<IReadOnlyCollection<Guid>> ResolveManagersAsync(Guid? employeeApplicationUserId, Guid? storeId, int hierarchyLevels = 2,
            CancellationToken cancellationToken = default) => Task.FromResult<IReadOnlyCollection<Guid>>([]);
    }

    sealed class Notices(Func<Task>? onSend = null) : ISystemNotificationService
    {
        public List<string> Titles { get; } = [];
        async Task Add(string title)
        {
            Titles.Add(title);
            if (onSend != null) await onSend();
        }
        public Task SendToUserAsync(Guid userId, Notification notification) => Task.CompletedTask;
        public Task SendToUsersAsync(IEnumerable<Guid> userIds, Notification notification) => Task.CompletedTask;
        public Task SendToAllAsync(Notification notification) => Task.CompletedTask;
        public Task CreateAndSendAsync(Guid? targetUserId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null) => Add(title);
        public Task CreateAndSendToUsersAsync(IEnumerable<Guid> targetUserIds, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null, Guid? batchId = null) => Add(title);
        public Task CreateAndSendToStoreEmployeesAsync(Guid storeId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null) => Add(title);
    }

    static ServiceProvider Services(ZKTecoDbContext db, Notices notices)
    {
        var s = new ServiceCollection();
        s.AddLogging();
        s.AddSingleton(db);
        s.AddSingleton<DbContext>(db);
        s.AddSingleton<ITenantProvider>(new NoTenant());
        s.AddScoped(typeof(IRepository<>), typeof(EfRepository<>));
        s.AddSingleton<ISystemNotificationService>(notices);
        s.AddSingleton<INotificationTargetResolver>(new NoTargets());
        s.AddIdentityCore<ApplicationUser>().AddRoles<IdentityRole<Guid>>().AddEntityFrameworkStores<ZKTecoDbContext>();
        s.AddMediatR(c => c.RegisterServicesFromAssemblyContaining<PayAdvanceRequestCommand>());
        s.AddHttpContextAccessor();
        s.AddSingleton<IDataScopeService>(new DataScopeService(db));
        s.AddSingleton<ApprovalScopeGuard>();
        return s.BuildServiceProvider();
    }

    static async Task<T> Send<T>(ZKTecoDbContext db, IRequest<T> command, Notices? notices = null)
    {
        await using var sp = Services(db, notices ?? new Notices());
        return await sp.GetRequiredService<IMediator>().Send(command);
    }

    static PayAdvanceRequestCommand Chi(Phieu p, string method = "Cash") => new(p.Store, p.Id, p.Chu, method);

    async Task<AppResponse<AdvanceRequestDto>> ChiAsync(Phieu p, string method = "Cash", Notices? notices = null, params IInterceptor[] extra)
    {
        await using var db = Db(extra);
        return await Send(db, Chi(p, method), notices);
    }

    async Task<T> TrenApi<T>(Guid store, Func<AdvanceRequestsController, Task<T>> work, params IInterceptor[] extra)
    {
        await using var db = Db(extra);
        var notices = new Notices();
        await using var sp = Services(db, notices);
        var ctl = PosPgFixture.As(new AdvanceRequestsController(sp.GetRequiredService<IMediator>(), db, notices), store);
        ctl.HttpContext.RequestServices = sp;
        return await work(ctl);
    }

    // ─── Làm hỏng / làm chồng nhau đúng chỗ ──────────────────────────

    /// <summary>Lượt lưu thứ <paramref name="n"/> có ghi loại chứng từ này thì hỏng, các lượt sau chạy bình thường.</summary>
    sealed class HongMotLan(Type type, int n = 1) : SaveChangesInterceptor
    {
        int _i;
        public bool DaHong { get; private set; }

        public override ValueTask<InterceptionResult<int>> SavingChangesAsync(
            DbContextEventData eventData, InterceptionResult<int> result, CancellationToken cancellationToken = default)
        {
            var co = eventData.Context!.ChangeTracker.Entries()
                .Any(e => e.Entity.GetType() == type && e.State is EntityState.Added or EntityState.Modified or EntityState.Deleted);
            if (DaHong || !co || ++_i != n) return new(result);
            DaHong = true;
            throw new DbUpdateException("An error occurred while saving the entity changes.", new TimeoutException("Timeout during reading attempt"));
        }
    }

    /// <summary>Cắt thật kết nối CSDL ngay trước lượt lưu có loại chứng từ này (máy chủ dữ liệu khởi động lại, đứt mạng).</summary>
    sealed class CatKetNoi(string cs, Type type) : SaveChangesInterceptor
    {
        public bool DaCat { get; private set; }

        public override async ValueTask<InterceptionResult<int>> SavingChangesAsync(
            DbContextEventData eventData, InterceptionResult<int> result, CancellationToken cancellationToken = default)
        {
            if (!DaCat && eventData.Context!.ChangeTracker.Entries()
                    .Any(e => e.Entity.GetType() == type && e.State is EntityState.Added or EntityState.Modified))
            {
                DaCat = true;
                var cn = (NpgsqlConnection)eventData.Context.Database.GetDbConnection();
                await using var other = new NpgsqlConnection(cs);
                await other.OpenAsync(cancellationToken);
                await using var cmd = new NpgsqlCommand($"SELECT pg_terminate_backend({cn.ProcessID})", other);
                await cmd.ExecuteNonQueryAsync(cancellationToken);
            }
            return result;
        }
    }

    /// <summary>
    /// Giữ mỗi người ở ngay sau lúc đọc phiếu ứng tới khi cả hai cùng đọc xong — đúng cảnh hai người cùng bấm. Người kia
    /// đang phải chờ tới lượt (không đọc được) thì thôi giữ.
    /// </summary>
    sealed class CungDocXong : DbCommandInterceptor
    {
        readonly TaskCompletionSource _both = new(TaskCreationOptions.RunContinuationsAsynchronously);
        int _n;

        public override async ValueTask<DbDataReader> ReaderExecutedAsync(
            DbCommand command, CommandExecutedEventData eventData, DbDataReader result, CancellationToken cancellationToken = default)
        {
            if (!command.CommandText.Contains("FROM \"AdvanceRequests\"")) return result;
            if (Interlocked.Increment(ref _n) >= 2) _both.TrySetResult();
            await Task.WhenAny(_both.Task, Task.Delay(1200, cancellationToken));
            return result;
        }
    }

    /// <summary>Chạy <paramref name="action"/> một lần, ngay trước lệnh thêm dòng vào bảng này.</summary>
    sealed class TruocKhiThem(string table, Func<Task> action) : DbCommandInterceptor
    {
        int _fired;
        public bool Fired => _fired == 1;

        async Task Run(DbCommand command)
        {
            if (command.CommandText.Contains($"INSERT INTO \"{table}\"") && Interlocked.Exchange(ref _fired, 1) == 0) await action();
        }

        public override async ValueTask<InterceptionResult<DbDataReader>> ReaderExecutingAsync(
            DbCommand command, CommandEventData eventData, InterceptionResult<DbDataReader> result, CancellationToken cancellationToken = default)
        {
            await Run(command);
            return result;
        }

        public override async ValueTask<InterceptionResult<int>> NonQueryExecutingAsync(
            DbCommand command, CommandEventData eventData, InterceptionResult<int> result, CancellationToken cancellationToken = default)
        {
            await Run(command);
            return result;
        }
    }

    // ─── Chi tiền ────────────────────────────────────────────────────

    [Theory]
    [InlineData(typeof(PaymentTransaction), false)]
    [InlineData(typeof(TransactionCategory), false)]
    [InlineData(typeof(CashTransaction), false)]
    [InlineData(typeof(AdvanceRequest), false)]
    [InlineData(typeof(PaymentTransaction), true)]
    [InlineData(typeof(CashTransaction), true)]
    [InlineData(typeof(AdvanceRequest), true)]
    public async Task Hong_o_buoc_nao_cung_khong_vao_so_va_bam_lai_chi_vao_so_mot_lan(Type hongO, bool phieuCho)
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho);
        var dau = ChuaChi with { PhieuCho = phieuCho ? 1 : 0 };
        Assert.Equal(dau, await SoAsync(p));

        var hong = new HongMotLan(hongO);
        var tin = new Notices();
        var r = await ChiAsync(p, notices: tin, extra: hong);
        Assert.True(hong.DaHong);
        Assert.False(r.IsSuccess);
        Assert.Equal("Máy chủ chưa ghi được lần chi ứng lương này. Thử lại, sổ thu chi không bị ghi hai lần.", r.Message);
        Assert.Equal(dau, await SoAsync(p));
        Assert.Empty(tin.Titles);

        Assert.True((await ChiAsync(p, notices: tin)).IsSuccess);
        Assert.Equal(ChiMotLan, await SoAsync(p));
        Assert.Single(tin.Titles);

        // Bấm thêm lần nữa: vẫn báo thành công, sổ không đổi, nhân viên không nhận tin lần hai.
        Assert.True((await ChiAsync(p, notices: tin)).IsSuccess);
        Assert.Equal(ChiMotLan, await SoAsync(p));
        Assert.Single(tin.Titles);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Hai_nguoi_cung_bam_chi_thi_so_chi_co_mot_phieu(bool phieuCho)
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho);
        var hen = new CungDocXong();
        var tin = new[] { new Notices(), new Notices() };
        var r = await Task.WhenAll(ChiAsync(p, notices: tin[0], extra: hen), ChiAsync(p, notices: tin[1], extra: hen));

        Assert.All(r, x => Assert.True(x.IsSuccess, x.Message));
        Assert.Equal(ChiMotLan, await SoAsync(p));
        Assert.Single(tin.SelectMany(t => t.Titles));
    }

    [Fact]
    public async Task Dut_ket_noi_giua_chung_thi_khong_vao_so_va_chinh_ket_noi_do_van_chi_lai_duoc()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: false);
        var cat = new CatKetNoi(Fx.ConnectionString!, typeof(CashTransaction));
        await using var db = Db(cat);
        Assert.False((await Send(db, Chi(p))).IsSuccess);
        Assert.True(cat.DaCat);
        Assert.Equal(ChuaChi, await SoAsync(p));

        // Chi hàng loạt dùng chung một DbContext cho cả danh sách: lượt sau phải nối lại được và không kéo theo dòng dở.
        Assert.True((await Send(db, Chi(p))).IsSuccess);
        Assert.Equal(ChiMotLan, await SoAsync(p));
    }

    [Fact]
    public async Task Dut_ket_noi_giua_luc_hoan_duyet_thi_khong_doi_gi_ke_ca_lich_su_thao_tac()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: true, capDuyet: 2);
        // Phiếu ứng đã lưu xong bước đầu, đứt ở bước ghi các cấp duyệt.
        var cat = new CatKetNoi(Fx.ConnectionString!, typeof(AdvanceApprovalRecord));
        var daGhi = _trail.Changes.Count;
        await using var db = Db(cat);
        Assert.False((await Send(db, new UndoApproveAdvanceRequestCommand(p.Store, p.Id, p.Chu))).IsSuccess);
        Assert.True(cat.DaCat);
        Assert.Equal((AdvanceRequestStatus.Approved, Duyet), ((await DocAsync(p))!.Status, (await DocAsync(p))!.ApprovedAmount));
        Assert.Equal(daGhi, _trail.Changes.Count);

        Assert.True((await Send(db, new UndoApproveAdvanceRequestCommand(p.Store, p.Id, p.Chu))).IsSuccess);
        Assert.Equal(AdvanceRequestStatus.Pending, (await DocAsync(p))!.Status);
        Assert.True(_trail.Changes.Count > daGhi);
    }

    [Fact]
    public async Task Tai_khoan_nhan_vien_vua_doi_dung_luc_chi_thi_van_chi_duoc_ngay()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: false);
        // Nhân viên đăng nhập / đổi hồ sơ đúng lúc quản lý bấm chi. Trước đây lần chi ghi lại cả dòng tài khoản nhân viên nên
        // hỏng ở bước cuối, sau khi phiếu chi đã vào sổ.
        var doi = new TruocKhiThem("PaymentTransactions", async () =>
        {
            await using var other = Fx.NewDb();
            await other.Users.Where(u => u.Id == p.NhanVien).ExecuteUpdateAsync(s => s
                .SetProperty(u => u.ConcurrencyStamp, Guid.NewGuid().ToString()).SetProperty(u => u.FirstName, "Tên mới"));
        });
        var r = await ChiAsync(p, extra: doi);
        Assert.True(doi.Fired);
        Assert.True(r.IsSuccess, r.Message);
        Assert.Equal(ChiMotLan, await SoAsync(p));
        await using var check = Fx.NewDb();
        Assert.Equal("Tên mới", await check.Users.Where(u => u.Id == p.NhanVien).Select(u => u.FirstName).FirstAsync());
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Chu_tu_ung_tu_duyet_thi_van_chi_duoc(bool phieuCho)
    {
        if (NoDb) return;
        // Người xin và người duyệt là một tài khoản.
        var p = await PhieuAsync(phieuCho, tuDuyet: true);
        var r = await ChiAsync(p);
        Assert.True(r.IsSuccess, r.Message);
        Assert.Equal(ChiMotLan, await SoAsync(p));
        Assert.Equal(("Nguyễn An", "Nguyễn An"), (r.Data!.EmployeeName, r.Data.ApprovedByName));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Ly_do_ung_dai_van_co_phieu_chi_cho_va_chi_duoc(bool chiThangKhongQuaPhieuCho)
    {
        if (NoDb) return;
        // Lý do tới 1000 ký tự, hai cột nhận chép chỉ 500; biểu tượng cảm xúc nằm đúng chỗ cắt.
        var p = await PhieuAsync(phieuCho: false, tt: AdvanceRequestStatus.Pending);
        await using (var db = Db())
            await db.AdvanceRequests.Where(a => a.Id == p.Id).ExecuteUpdateAsync(s => s
                .SetProperty(a => a.Reason, new string('ố', 499) + string.Concat(Enumerable.Repeat("😀", 200))));
        await TrenApi(p.Store, x => x.ApproveAdvanceRequest(p.Id, new ApproveAdvanceRequestDto { IsApproved = true, ApprovedAmount = Duyet }));
        Assert.Equal(ChuaChi with { PhieuCho = 1 }, await SoAsync(p));

        if (chiThangKhongQuaPhieuCho)
            await using (var db = Db())
                await db.CashTransactions.Where(c => c.StoreId == p.Store).ExecuteDeleteAsync();
        var r = await ChiAsync(p);
        Assert.True(r.IsSuccess, r.Message);
        Assert.Equal(ChiMotLan, await SoAsync(p));
    }

    [Fact]
    public async Task Khoan_tru_luong_tu_quyet_toan_cong_tac_khong_sinh_phieu_chi()
    {
        if (NoDb) return;
        // Tạm ứng công tác thừa chuyển thành ứng lương: không có tiền ra quỹ nên không có phiếu chi.
        var p = await PhieuAsync(phieuCho: false);
        await using (var db = Db())
            await db.AdvanceRequests.Where(a => a.Id == p.Id).ExecuteUpdateAsync(s => s
                .SetProperty(a => a.IsPaid, true).SetProperty(a => a.PaymentMethod, "SalaryDebt").SetProperty(a => a.PaidDate, DateTime.UtcNow));
        var tin = new Notices();
        Assert.True((await ChiAsync(p, notices: tin)).IsSuccess);
        Assert.Equal(ChuaChi with { DaChi = true }, await SoAsync(p));
        Assert.Empty(tin.Titles);
    }

    /// <summary>Dở dang do bản máy chủ trước để lại: đã có giao dịch và / hoặc phiếu chi mà phiếu ứng vẫn «chờ chi».</summary>
    [Theory]
    [InlineData(1, false)]
    [InlineData(1, true)]
    [InlineData(0, true)]
    [InlineData(3, true)] // đã bấm ba lần, lần nào cũng báo hỏng
    public async Task Lan_truoc_ghi_do_dang_thi_bam_lai_ghi_not_chu_khong_them_phieu(int soGiaoDich, bool coPhieuDaChi)
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: coPhieuDaChi);
        var luc = new DateTime(2026, 12, 1, 3, 0, 0);
        await using (var db = Db())
        {
            for (var i = 0; i < soGiaoDich; i++)
                db.PaymentTransactions.Add(new PaymentTransaction
                {
                    Id = Guid.NewGuid(), EmployeeUserId = p.NhanVien, Type = "AdvancePayment", Amount = Duyet, Status = "Completed",
                    TransactionDate = luc, PaymentMethod = "Chuyển khoản", AdvanceRequestId = p.Id, CreatedAt = luc.AddMinutes(i),
                });
            await db.SaveChangesAsync();
            if (coPhieuDaChi)
                await db.CashTransactions.Where(c => c.StoreId == p.Store).ExecuteUpdateAsync(s => s
                    .SetProperty(c => c.IsPaid, true).SetProperty(c => c.Status, CashTransactionStatus.Completed)
                    .SetProperty(c => c.PaidDate, luc).SetProperty(c => c.PaymentMethod, PaymentMethodType.BankTransfer));
        }

        Assert.True((await ChiAsync(p, "Cash")).IsSuccess);
        Assert.Equal(ChiMotLan, await SoAsync(p));

        if (!coPhieuDaChi) return;
        // Tiền đã ra quỹ ngày 01/12 bằng chuyển khoản: giữ nguyên phiếu chi, phiếu ứng ghi theo đúng phiếu đó.
        await using var check = Fx.NewDb();
        var phieu = await check.CashTransactions.SingleAsync(c => c.StoreId == p.Store);
        Assert.Equal((luc, PaymentMethodType.BankTransfer), (phieu.PaidDate!.Value, phieu.PaymentMethod));
        var ung = await DocAsync(p);
        Assert.Equal((luc, "Chuyển khoản"), (ung!.PaidDate!.Value, ung.PaymentMethod));
    }

    [Fact]
    public async Task Phieu_da_chi_khac_so_vua_duyet_thi_bao_ro_va_khong_ghi_gi()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: true);
        await using (var db = Db())
            await db.CashTransactions.Where(c => c.StoreId == p.Store).ExecuteUpdateAsync(s => s
                .SetProperty(c => c.IsPaid, true).SetProperty(c => c.Status, CashTransactionStatus.Completed).SetProperty(c => c.Amount, 1_500_000m));

        var r = await ChiAsync(p);
        Assert.False(r.IsSuccess);
        Assert.Equal("Sổ thu chi đã ghi chi 1.500.000đ cho phiếu ứng này, khác số duyệt 2.000.000đ. "
            + "Xóa phiếu chi ghi sai ở màn Thu chi rồi thử lại.", VnMoneyText.Normalize(r.Message)); // VnMoneyErrorFilter đổi dấu phẩy
        Assert.Equal(new So(0, 1, 0, 1_500_000m, false), await SoAsync(p));
    }

    [Fact]
    public async Task Co_hai_phieu_cho_thi_chi_mot_phieu_va_huy_phieu_thua()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: true);
        await NhanDoiPhieuChiAsync(p);
        Assert.Equal(ChuaChi with { PhieuCho = 2 }, await SoAsync(p));

        Assert.True((await ChiAsync(p)).IsSuccess);
        // Phiếu chờ thừa mà để lại thì kế toán bấm «đã chi» lần nữa trên màn Thu chi.
        Assert.Equal(ChiMotLan, await SoAsync(p));
    }

    [Theory]
    [InlineData("xóa")]
    [InlineData("hủy")]
    [InlineData("hủy, còn cờ đã chi")] // phiếu hủy trên bản máy chủ đời trước
    public async Task Xoa_hoac_huy_phieu_chi_roi_chi_lai_thi_so_van_chi_co_mot_lan(string viec)
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: false);
        Assert.True((await ChiAsync(p, "Cash")).IsSuccess);
        await using (var db = Db())
        {
            // Như nút «Xóa» / «Hủy» ở màn Thu chi.
            var c = await db.CashTransactions.AsTracking().SingleAsync(x => x.StoreId == p.Store);
            if (viec == "xóa") (c.IsActive, c.Deleted) = (false, DateTime.UtcNow);
            else (c.Status, c.IsPaid) = (CashTransactionStatus.Cancelled, viec != "hủy");
            await CashSourceRevert.RevertPaidAsync(db, c, p.Store, deleting: viec == "xóa");
            await db.SaveChangesAsync();
        }
        Assert.Equal(new So(1, 0, 0, 0, false), await SoAsync(p));

        Assert.True((await ChiAsync(p, "BankTransfer")).IsSuccess);
        Assert.Equal(ChiMotLan, await SoAsync(p));
        await using var check = Fx.NewDb();
        Assert.Equal("Chuyển khoản", await check.PaymentTransactions.Where(t => t.AdvanceRequestId == p.Id).Select(t => t.PaymentMethod).SingleAsync());
    }

    [Fact]
    public async Task Chi_hang_loat_phieu_hong_khong_vao_so_theo_phieu_sau()
    {
        if (NoDb) return;
        var a = await PhieuAsync(phieuCho: false);
        var b = await PhieuAsync(phieuCho: false, a.Store);
        var c = await PhieuAsync(phieuCho: true, a.Store);
        var hong = new HongMotLan(typeof(CashTransaction));
        var r = Data(await TrenApi(a.Store, x => x.BulkPay(new BulkPayDto { Ids = [a.Id, b.Id, c.Id], PaymentMethod = "Cash" }), hong));

        Assert.Equal((2, 1), (r.Success, r.Failed));
        Assert.Equal(ChuaChi, await SoAsync(a));
        Assert.Equal(ChiMotLan, await SoAsync(b));
        Assert.Equal(ChiMotLan, await SoAsync(c));

        r = Data(await TrenApi(a.Store, x => x.BulkPay(new BulkPayDto { Ids = [a.Id, b.Id, c.Id], PaymentMethod = "Cash" })));
        Assert.Equal((3, 0), (r.Success, r.Failed));
        foreach (var x in new[] { a, b, c }) Assert.Equal(ChiMotLan, await SoAsync(x));
    }

    [Fact]
    public async Task Bao_nhan_vien_sau_khi_da_ghi_xong_va_bao_hong_khong_lam_mat_lan_chi()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: true);
        So? lucBao = null;
        var tin = new Notices(async () =>
        {
            lucBao = await SoAsync(p); // đọc bằng kết nối khác: chỉ thấy thứ đã ghi hẳn
            throw new InvalidOperationException("máy chủ báo tin hỏng");
        });
        Assert.True((await ChiAsync(p, notices: tin)).IsSuccess);
        Assert.Equal(ChiMotLan, lucBao);
        Assert.Equal(ChiMotLan, await SoAsync(p));
    }

    [Fact]
    public async Task Lan_chi_hong_khong_hien_trong_lich_su_thao_tac()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: false);
        _trail.Changes.Clear();
        Assert.False((await ChiAsync(p, extra: new HongMotLan(typeof(AdvanceRequest)))).IsSuccess);
        Assert.Empty(_trail.Changes);

        Assert.True((await ChiAsync(p)).IsSuccess);
        // Dòng đầu là tên việc trong lịch sử: phiếu chi, không phải danh mục «Ứng lương» tạo kèm ở lần chi đầu tiên.
        Assert.Equal((nameof(CashTransaction), "Create"), (_trail.Changes[0].Type, _trail.Changes[0].Op));
        Assert.Single(_trail.Changes, x => x.Type == nameof(CashTransaction));
        var ung = Assert.Single(_trail.Changes, x => x.Type == nameof(AdvanceRequest));
        Assert.Contains(ung.Fields, f => f is { Field: "IsPaid", Old: "Không", New: "Có" });
        // Chi tiền không phải là sửa hồ sơ nhân viên hay tài khoản.
        Assert.DoesNotContain(_trail.Changes, x => x.Type is nameof(Employee) or nameof(ApplicationUser));
    }

    // ─── Chi cùng lúc với hoàn duyệt / xóa, duyệt hai lần ────────────

    [Fact]
    public async Task Vua_chi_vua_hoan_duyet_thi_mot_viec_duoc_mot_viec_bi_tu_choi()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: true, capDuyet: 1);
        var hen = new CungDocXong();
        await using var db1 = Db(hen);
        await using var db2 = Db(hen);
        var chi = Send(db1, Chi(p));
        var hoan = Send(db2, new UndoApproveAdvanceRequestCommand(p.Store, p.Id, p.Chu));
        await Task.WhenAll(chi, hoan);

        Assert.True((await chi).IsSuccess ^ (await hoan).IsSuccess, $"chi: {(await chi).IsSuccess}, hoàn duyệt: {(await hoan).IsSuccess}");
        var ung = (await DocAsync(p))!;
        if ((await chi).IsSuccess)
        {
            Assert.Equal(ChiMotLan, await SoAsync(p));
            Assert.Equal(AdvanceRequestStatus.Approved, ung.Status);
        }
        else
        {
            Assert.Equal(ChuaChi with { PhieuCho = 1 }, await SoAsync(p));
            Assert.Equal(AdvanceRequestStatus.Pending, ung.Status);
        }
    }

    [Fact]
    public async Task Vua_chi_vua_xoa_thi_so_khong_con_phieu_chi_cua_phieu_ung_da_xoa()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: false);
        var hen = new CungDocXong();
        await using var db1 = Db(hen);
        await using var db2 = Db(hen);
        await Task.WhenAll(Send(db1, Chi(p)), Send(db2, new DeleteAdvanceRequestCommand(p.Store, p.Id)));

        var con = await DocAsync(p) != null;
        var so = await SoAsync(p);
        Assert.Equal(con ? (1, Duyet) : (0, 0m), (so.PhieuDaChi, so.TienRa));
    }

    [Fact]
    public async Task Xoa_phieu_ung_bi_ghi_hai_lan_thi_huy_ca_hai_phieu_chi()
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: false);
        Assert.True((await ChiAsync(p)).IsSuccess);
        await NhanDoiPhieuChiAsync(p);
        Assert.Equal(2, (await SoAsync(p)).PhieuDaChi);

        await using (var db = Db())
            Assert.True((await Send(db, new DeleteAdvanceRequestCommand(p.Store, p.Id))).IsSuccess);
        Assert.Null(await DocAsync(p));
        Assert.Equal(0m, (await SoAsync(p)).TienRa);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    public async Task Hai_nguoi_cung_duyet_thi_chi_co_mot_phieu_chi_cho(int capDuyet)
    {
        if (NoDb) return;
        var p = await PhieuAsync(phieuCho: false, capDuyet: capDuyet, tt: AdvanceRequestStatus.Pending);
        var hen = new CungDocXong();
        Task<AppResponse<AdvanceRequestDto>> Bam() => TrenApi(p.Store, async x =>
        {
            var r = await x.ApproveAdvanceRequest(p.Id, new ApproveAdvanceRequestDto { IsApproved = true, ApprovedAmount = Duyet });
            return (AppResponse<AdvanceRequestDto>)((Microsoft.AspNetCore.Mvc.OkObjectResult)r.Result!).Value!;
        }, hen);
        var kq = await Task.WhenAll(Bam(), Bam());

        Assert.Single(kq, x => x.IsSuccess);
        Assert.Equal(ChuaChi with { PhieuCho = 1 }, await SoAsync(p));
        Assert.True((await ChiAsync(p)).IsSuccess);
        Assert.Equal(ChiMotLan, await SoAsync(p));
    }

    // ─── Duyệt, từ chối, hoàn duyệt, hủy, xóa hỏng giữa chừng ────────

    [Theory]
    [InlineData("duyệt")]
    [InlineData("từ chối")]
    [InlineData("hoàn duyệt")]
    [InlineData("hủy")]
    [InlineData("xóa")]
    public async Task Hong_giua_chung_thi_phieu_ung_giu_nguyen_nhu_truoc_khi_bam(string viec)
    {
        if (NoDb) return;
        var daDuyet = viec is "hoàn duyệt" or "xóa";
        var p = await PhieuAsync(phieuCho: daDuyet, capDuyet: 2, tt: daDuyet ? AdvanceRequestStatus.Approved : AdvanceRequestStatus.Pending);
        var (hongO, buoc) = viec switch
        {
            "hoàn duyệt" or "hủy" => (typeof(AdvanceApprovalRecord), 2), // phiếu ghi trước, các cấp duyệt ghi sau
            _ => (typeof(AdvanceRequest), 1),                            // các cấp duyệt / phiếu chi ghi trước, phiếu ghi sau
        };
        async Task<string> Tt()
        {
            var a = await DocAsync(p);
            var s = await SoAsync(p);
            return a == null ? "không còn" : $"{a.Status}/{a.ApprovedAmount}/{a.ApprovedById}/{a.CurrentApprovalStep} "
                + string.Join(",", a.ApprovalRecords.OrderBy(r => r.StepOrder).Select(r => $"{r.Status}:{r.ActualUserId}")) + $" {s}";
        }
        async Task<bool> Bam(params IInterceptor[] extra)
        {
            await using var db = Db(extra);
            return viec switch
            {
                "duyệt" => (await Send(db, new ApproveAdvanceRequestCommand(p.Store, p.Id, p.Chu, true, null, Duyet))).IsSuccess,
                "từ chối" => (await Send(db, new ApproveAdvanceRequestCommand(p.Store, p.Id, p.Chu, false, "Hết quỹ"))).IsSuccess,
                "hoàn duyệt" => (await Send(db, new UndoApproveAdvanceRequestCommand(p.Store, p.Id, p.Chu))).IsSuccess,
                "hủy" => (await Send(db, new CancelAdvanceRequestCommand(p.Store, p.Id, p.Chu, true))).IsSuccess,
                _ => (await Send(db, new DeleteAdvanceRequestCommand(p.Store, p.Id))).IsSuccess,
            };
        }

        var truoc = await Tt();
        var daGhi = _trail.Changes.Count;
        Assert.True(daGhi > 0);
        var hong = new HongMotLan(hongO, buoc);
        Assert.False(await Bam(hong));
        Assert.True(hong.DaHong);
        Assert.Equal(truoc, await Tt());
        Assert.Equal(daGhi, _trail.Changes.Count); // lịch sử không có việc vừa hoàn tác, việc ghi xong từ trước còn nguyên

        Assert.True(await Bam());
        var sau = await DocAsync(p);
        switch (viec)
        {
            case "duyệt":
                Assert.Equal((AdvanceRequestStatus.Pending, 1), (sau!.Status, sau.CurrentApprovalStep)); // còn cấp 2
                Assert.Equal([ApprovalStatus.Approved, ApprovalStatus.Pending], sau.ApprovalRecords.OrderBy(r => r.StepOrder).Select(r => r.Status));
                break;
            case "từ chối":
                Assert.Equal((AdvanceRequestStatus.Rejected, "Hết quỹ"), (sau!.Status, sau.RejectionReason));
                Assert.Equal([ApprovalStatus.Rejected, ApprovalStatus.Cancelled], sau.ApprovalRecords.OrderBy(r => r.StepOrder).Select(r => r.Status));
                break;
            case "hoàn duyệt":
                Assert.Equal((AdvanceRequestStatus.Pending, null, null), (sau!.Status, sau.ApprovedById, sau.ApprovedAmount));
                Assert.All(sau.ApprovalRecords, r => Assert.Equal((ApprovalStatus.Pending, null), (r.Status, r.ActualUserId)));
                break;
            case "hủy":
                Assert.Equal(AdvanceRequestStatus.Cancelled, sau!.Status);
                Assert.All(sau.ApprovalRecords, r => Assert.Equal(ApprovalStatus.Cancelled, r.Status));
                break;
            default:
                Assert.Null(sau);
                Assert.Equal(ChuaChi, await SoAsync(p));
                break;
        }
    }
}
