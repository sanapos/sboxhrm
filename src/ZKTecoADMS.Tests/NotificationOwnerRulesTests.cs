using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Notifications;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// «Ai nhận thông báo gì» do chủ đặt (mọi nhân viên, vai trò, từng người; mọi chi nhánh hoặc riêng một chi nhánh), công tắc cá nhân
/// tách nhóm «Bán hàng», cảnh báo cho chủ theo chi nhánh.
/// </summary>
public class NotificationOwnerRulesTests
{
    const string Sale = NotificationCategoryCodes.PosSale, Table = NotificationCategoryCodes.PosTable;

    readonly NotifyTestStore _s = new();
    readonly Guid _owner;

    public NotificationOwnerRulesTests()
    {
        _owner = _s.Account(Roles.Admin);
        _s.OwnedBy(_owner);
        var order = 0;
        foreach (var code in new[] { "attendance", "leave", "pos", "system" })
            _s.Db.NotificationCategories.Add(new NotificationCategory
            {
                Id = Guid.NewGuid(), Code = code, DisplayName = code, DisplayOrder = ++order, DefaultEnabled = true,
            });
        _s.Db.SaveChanges();
        _s.Db.ChangeTracker.Clear();
    }

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    T As<T>(T controller, Guid user, Roles role) where T : ControllerBase => _s.As(controller, user, role);

    static TData Data<TData>(ActionResult<AppResponse<TData>> result) =>
        Assert.IsType<AppResponse<TData>>(Assert.IsType<OkObjectResult>(result.Result).Value).Data!;

    static int? Status<TData>(ActionResult<AppResponse<TData>> result) => (result.Result as ObjectResult)?.StatusCode;

    // ── Thứ tự thắng ──

    [Fact]
    public void Cu_the_hon_thi_thang()
    {
        Guid person = Guid.NewGuid(), branch = Guid.NewGuid();
        // Từ thấp lên cao; mỗi bậc đặt ngược bậc trước.
        var levels = new NotificationRule[]
        {
            new(null, "*", null, "leave", false), new(branch, "*", null, "leave", true),
            new(null, "Manager", null, "leave", false), new(branch, "Manager", null, "leave", true),
            new(null, null, person, "leave", false), new(branch, null, person, "leave", true),
        };
        Assert.Null(NotificationRuleSet.Empty.For(person, "Manager", branch, "leave"));
        for (var i = 0; i < levels.Length; i++)
            Assert.Equal(levels[i].Enabled, new NotificationRuleSet(levels[..(i + 1)].Reverse().ToList()).For(person, "manager", branch, "LEAVE"));

        var all = new NotificationRuleSet(levels);
        Assert.False(all.For(person, "Manager", null, "leave"));            // việc không rõ chi nhánh: phần riêng chi nhánh không áp
        Assert.False(all.For(person, "Manager", Guid.NewGuid(), "leave"));  // chi nhánh khác
        Assert.False(all.For(null, "Cashier", null, "leave"));              // vai trò không đặt riêng → theo «mọi nhân viên»
        Assert.Null(all.For(person, "Manager", branch, "attendance"));
        Assert.True(all.Own(null, "Manager", branch, "leave"));
        Assert.False(all.Inherited(null, "Manager", branch, "leave"));      // bỏ đặt riêng thì theo vai trò ở mọi chi nhánh
        Assert.True(all.Inherited(null, "*", null, "leave"));
    }

    [Fact]
    public async Task Chu_tat_la_quyet_dinh_cuoi_va_khong_ap_cho_chu()
    {
        var hq = _s.Branch("Trụ sở", headquarter: true);
        var b = _s.Branch("Chi nhánh 2");
        var manager = _s.Person(Roles.Manager, b).User;
        var cashier = _s.Person(Roles.Cashier).User; // chưa gán chi nhánh = trụ sở
        var director = _s.Account(Roles.Director);
        Guid[] everyone = [_owner, manager, cashier, director];
        async Task Set(Guid? branch, string? role, Guid? user, params (string Code, bool On)[] values) =>
            await NotificationRuleSettings.ReplaceAsync(_s.Db, _s.Id, branch, role, user, values.ToDictionary(v => v.Code, v => v.On), "chu");
        async Task<Guid[]> Muted(string code, Guid? branch = null) =>
            everyone.Where((await NotificationMutes.MutedAsync(_s.Db, _s.Id, everyone, code, branch)).Contains).ToArray();

        // Người dùng tự bật cũng không thắng được chủ tắt.
        _s.Db.NotificationPreferences.Add(new NotificationPreference { Id = Guid.NewGuid(), UserId = manager, StoreId = _s.Id, CategoryCode = "leave", IsEnabled = true });
        await _s.Db.SaveChangesAsync();
        await Set(null, "*", null, ("leave", false));
        Assert.Equal([manager, cashier, director], await Muted("leave"));
        await Set(null, null, director, ("leave", true));
        Assert.Equal([manager, cashier], await Muted("leave"));

        // Tắt riêng một chi nhánh: theo chi nhánh của việc, không biết thì theo chi nhánh người nhận.
        await Set(b, "*", null, ("attendance", false));
        Assert.Equal([manager, cashier, director], await Muted("attendance", b));
        Assert.Empty(await Muted("attendance", hq));
        Assert.Equal([manager], await Muted("attendance"));

        Assert.Equal(["leave", "attendance"], (await NotificationMutes.OwnerOffAsync(_s.Db, _s.Id, manager, ["leave", "attendance", Sale])).OrderByDescending(x => x));
        Assert.Empty(await NotificationMutes.OwnerOffAsync(_s.Db, _s.Id, _owner, ["leave", "attendance"]));
        Assert.Empty(await NotificationMutes.MutedAsync(_s.Db, Guid.NewGuid(), [manager], "attendance")); // cửa hàng khác
    }

    [Fact]
    public async Task Cong_tac_ca_nhan_tach_nhom_ban_hang()
    {
        var one = _s.Account(Roles.Manager);
        var two = _s.Account(Roles.Manager);
        void Pref(Guid user, string code, bool on, Guid? store) =>
            _s.Db.NotificationPreferences.Add(new NotificationPreference { Id = Guid.NewGuid(), UserId = user, CategoryCode = code, IsEnabled = on, StoreId = store });
        Pref(one, "pos", false, _s.Id);  // app cũ tắt «Bán hàng»
        Pref(one, Table, true, _s.Id);   // app mới bật lại riêng «Đơn khách đặt»
        Pref(two, "leave", false, null); // dòng chung
        Pref(two, "leave", true, _s.Id); // dòng của cửa hàng thắng
        await _s.Db.SaveChangesAsync();

        Task<HashSet<Guid>> Muted(string code) => NotificationMutes.MutedAsync(_s.Db, _s.Id, [one, two], code);
        Assert.Equal([one], await Muted(Sale));
        Assert.Empty(await Muted(Table));
        Assert.Equal([one], await Muted("pos"));
        Assert.Empty(await Muted("leave"));
        Assert.Equal("pos", NotificationCategoryCodes.Normalize(Table)); // lưu và đẩy vẫn mã cũ để app cũ mở đúng màn
    }

    [Fact]
    public async Task Luu_quy_tac_chi_thay_dung_doi_tuong_va_doc_du_lieu_hong()
    {
        var person = Guid.NewGuid();
        await NotificationRuleSettings.ReplaceAsync(_s.Db, _s.Id, null, "Manager", null, new Dictionary<string, bool> { ["leave"] = false }, "chu");
        await NotificationRuleSettings.ReplaceAsync(_s.Db, _s.Id, null, null, person, new Dictionary<string, bool> { ["leave"] = true }, "chu");
        await NotificationRuleSettings.ReplaceAsync(_s.Db, _s.Id, null, "manager", null, new Dictionary<string, bool> { ["pos_sale"] = false }, "chu");
        NotificationRuleSettings.Forget(_s.Id); // đọc lại từ CSDL
        var rules = (await NotificationRuleSettings.GetAsync(_s.Db, _s.Id)).Rules;
        Assert.Equal([(person, null, "leave", true), (null, "manager", "pos_sale", false)],
            rules.Select(r => (r.UserId, r.Role, r.Category, r.Enabled)));
        Assert.Equal(1, await _s.Db.AppSettings.CountAsync(a => a.StoreId == _s.Id && a.Key == NotificationRuleSettings.Key));
        Assert.Empty(NotificationRuleSettings.Parse("{hỏng").Rules);
        Assert.Empty(NotificationRuleSettings.Parse(null).Rules);
    }

    // ── API của chủ ──

    [Fact]
    public async Task Chi_chu_xem_va_dat_duoc()
    {
        var director = _s.Account(Roles.Director);
        var api = As(new NotificationRulesController(_s.Db), director, Roles.Director);
        Assert.Equal(403, Status(await api.Get(default)));
        Assert.Equal(403, Status(await api.Save(new(null, "*", null, new() { ["leave"] = false }), default)));
        Assert.Empty((await NotificationRuleSettings.GetAsync(_s.Db, _s.Id)).Rules);
    }

    [Fact]
    public async Task Chi_luu_phan_khac_muc_chung()
    {
        var b = _s.Branch("Trụ sở", headquarter: true);
        _s.Branch("Chi nhánh 2");
        var manager = _s.Person(Roles.Manager, b).User;
        _s.Person(Roles.Cashier, b);
        var api = As(new NotificationRulesController(_s.Db), _owner, Roles.Admin);

        var start = Data(await api.Get(default));
        Assert.Equal(["Cashier", "Manager"], start.Roles.Select(r => r.Key).Order());
        Assert.DoesNotContain(start.People, p => p.Id == _owner);
        Assert.Equal(2, start.Branches.Count);
        Assert.DoesNotContain(start.Topics, t => t.Code == "pos");
        Assert.Equal(NotificationCategoryCodes.PosTopics.Order(), start.Topics.Select(t => t.Code).Where(c => c.StartsWith("pos")).Order());

        async Task<List<(Guid?, string?, Guid?, string, bool)>> Save(Guid? branch, string? role, Guid? user, params (string, bool)[] values) =>
            Data(await api.Save(new(branch, role, user, values.ToDictionary(v => v.Item1, v => v.Item2)), default)).Rules
                .Select(r => (r.BranchId, r.Role, r.UserId, r.Category, r.Enabled)).ToList();

        Assert.Empty(await Save(null, "Manager", null, ("leave", true)));             // bằng mặc định → không lưu
        Assert.Equal([(null, "*", null, "leave", false)], await Save(null, "*", null, ("leave", false)));
        Assert.Contains((null, "Manager", null, "leave", true), await Save(null, "Manager", null, ("leave", true)));
        Assert.DoesNotContain(await Save(null, null, manager, ("leave", true)), r => r.Item3 == manager); // bằng vai trò → không lưu
        Assert.Contains((b, null, manager, "leave", false), await Save(b, null, manager, ("leave", false)));
        // Loại không gửi lên giữ nguyên; gửi bằng mức chung thì bỏ đặt riêng.
        Assert.Contains((b, null, manager, "leave", false), await Save(b, null, manager, ("attendance", false)));
        Assert.DoesNotContain(await Save(b, null, manager, ("leave", true)), r => r.Item3 == manager && r.Item4 == "leave");

        Assert.IsType<BadRequestObjectResult>((await api.Save(new(null, "KhongCo", null, []), default)).Result);
        Assert.IsType<BadRequestObjectResult>((await api.Save(new(null, null, _owner, []), default)).Result);
        Assert.IsType<BadRequestObjectResult>((await api.Save(new(Guid.NewGuid(), "*", null, []), default)).Result);
    }

    // ── Thiết lập cá nhân ──

    NotificationPreferencesController Preferences(Guid user, Roles role) => As(new NotificationPreferencesController(
        new EfRepository<NotificationCategory>(_s.Db, NullLogger<EfRepository<NotificationCategory>>.Instance, new NoTenant()),
        new EfRepository<NotificationPreference>(_s.Db, NullLogger<EfRepository<NotificationPreference>>.Instance, new NoTenant()),
        _s.Db), user, role);

    static UpdateNotificationPreferencesRequest Put(params (string Code, bool On)[] items) => new()
    {
        Preferences = items.Select(i => new PreferenceItem { CategoryCode = i.Code, IsEnabled = i.On }).ToList(),
    };

    async Task<Dictionary<string, bool>> SplitAsync(Guid user) =>
        Data(await Preferences(user, Roles.Manager).GetPreferences(split: true)).ToDictionary(p => p.CategoryCode, p => p.IsEnabled);

    [Fact]
    public async Task App_cu_khong_lam_mat_lua_chon_rieng_cua_app_moi()
    {
        var user = _s.Account(Roles.Manager);
        await Preferences(user, Roles.Manager).UpdatePreferences(Put((Sale, false)), split: true);
        var split = await SplitAsync(user);
        Assert.False(split[Sale]);
        Assert.True(split[Table]);
        Assert.DoesNotContain("pos", split.Keys);

        // App cũ gửi lại mọi loại khi chỉ tắt «leave»: «pos» vẫn bật → không đụng 4 nhóm con.
        var old = Data(await Preferences(user, Roles.Manager).UpdatePreferences(Put(("attendance", true), ("leave", false), ("pos", true), ("system", true))));
        Assert.Equal(["attendance", "leave", "pos", "system"], old.Select(p => p.CategoryCode));
        Assert.True(old.Single(p => p.CategoryCode == "pos").IsEnabled);
        split = await SplitAsync(user);
        Assert.False(split["leave"]);
        Assert.False(split[Sale]);
        Assert.True(split[Table]);

        // App cũ tắt hẳn «Bán hàng» → cả 4 nhóm con tắt; bật lại → cả 4 bật.
        await Preferences(user, Roles.Manager).UpdatePreferences(Put(("pos", false)));
        Assert.All(NotificationCategoryCodes.PosTopics, t => Assert.False(SplitAsync(user).Result[t]));
        await Preferences(user, Roles.Manager).UpdatePreferences(Put(("pos", true)));
        Assert.All(NotificationCategoryCodes.PosTopics, t => Assert.True(SplitAsync(user).Result[t]));
    }

    [Fact]
    public async Task Loai_chu_da_tat_thi_bao_khoa()
    {
        var user = _s.Account(Roles.Manager);
        await NotificationRuleSettings.ReplaceAsync(_s.Db, _s.Id, null, "Manager", null,
            new Dictionary<string, bool> { ["leave"] = false, [Sale] = false }, "chu");
        var mine = Data(await Preferences(user, Roles.Manager).GetPreferences(split: true));
        Assert.Equal(["leave", Sale], mine.Where(p => p.LockedOff).Select(p => p.CategoryCode));
        Assert.True(mine.Single(p => p.CategoryCode == "leave").IsEnabled); // lựa chọn của người dùng vẫn giữ
        Assert.DoesNotContain(Data(await Preferences(_owner, Roles.Admin).GetPreferences(split: true)), p => p.LockedOff);
    }

    // ── Cảnh báo cho chủ ──

    public class Inbox : System.Reflection.DispatchProxy
    {
        public readonly List<(List<Guid> To, string Title, string Message)> Sent = [];
        protected override object? Invoke(System.Reflection.MethodInfo? m, object?[]? args)
        {
            if (m?.Name == nameof(ISystemNotificationService.CreateAndSendToUsersAsync))
                Sent.Add((((IEnumerable<Guid>)args![0]!).ToList(), (string)args[2]!, (string)args[3]!));
            return Task.CompletedTask;
        }
    }

    [Fact]
    public async Task Chi_chu_doi_duoc_canh_bao_va_chu_khac_duoc_bao_khi_tat()
    {
        var hq = _s.Branch("Trụ sở", headquarter: true);
        var b = _s.Branch("Chi nhánh 2");
        var director = _s.Account(Roles.Director);
        var manager = _s.Account(Roles.Manager);
        var notifier = System.Reflection.DispatchProxy.Create<ISystemNotificationService, Inbox>();
        var inbox = (Inbox)(object)notifier;
        PosOwnerAlertsController Api(Guid user, Roles role) => As(new PosOwnerAlertsController(_s.Db, notifier), user, role);

        Assert.Equal(403, Status(await Api(manager, Roles.Manager).Save(null, new PosOwnerAlertConfig { CancelPaid = false }, default)));
        Assert.Equal(403, Status(await Api(director, Roles.Director).Reset(b, default)));
        Assert.False(Data(await Api(manager, Roles.Manager).Get(null, default)).CanEdit);

        // Chi nhánh 2 đặt riêng: tắt báo hủy món, ngưỡng lệch ca 200.000đ.
        var view = Data(await Api(_owner, Roles.Admin).Save(b, new PosOwnerAlertConfig { KitchenVoid = false, ShiftDiffAmount = 200_000 }, default));
        Assert.True(view.CanEdit);
        Assert.False(view.Inherited);
        Assert.Equal([(hq, false), (b, true)], view.Branches.Select(x => (x.Id, x.Own)));
        var sent = Assert.Single(inbox.Sent);
        Assert.Equal([director], sent.To); // người vừa tắt không cần được báo
        Assert.Equal("Đã tắt cảnh báo cho chủ", sent.Title);
        Assert.StartsWith("Hủy món đã báo bếp · Chi nhánh 2", sent.Message);
        Assert.False((await PosOwnerAlertSettings.GetAsync(_s.Db, _s.Id, b)).KitchenVoid);
        Assert.True((await PosOwnerAlertSettings.GetAsync(_s.Db, _s.Id, hq)).KitchenVoid);
        Assert.True((await PosOwnerAlertSettings.GetAsync(_s.Db, _s.Id, branchId: null)).KitchenVoid);

        // App cũ lưu phần chung: phần riêng của chi nhánh giữ nguyên, và đọc phần chung như trước.
        await Api(_owner, Roles.Admin).Save(null, new PosOwnerAlertConfig { DiscountPercent = 10 }, default);
        PosOwnerAlertSettings.Forget(_s.Id);
        Assert.Equal(200_000, (await PosOwnerAlertSettings.GetAsync(_s.Db, _s.Id, b)).ShiftDiffAmount);
        Assert.Equal(30, (await PosOwnerAlertSettings.GetAsync(_s.Db, _s.Id, b)).DiscountPercent);
        var raw = await _s.Db.AppSettings.Where(a => a.StoreId == _s.Id && a.Key == PosOwnerAlertSettings.Key).Select(a => a.Value).SingleAsync();
        Assert.Equal(10, PosOwnerAlertSettings.Parse(raw).DiscountPercent);

        // Quản lý một chi nhánh: thấy mức đang áp dụng ở chi nhánh mình, không thấy tên chi nhánh khác.
        PosOwnerAlertsController Seen(Guid user, Roles role, params Guid[] allowed)
        {
            var api = Api(user, role);
            api.HttpContext.RequestServices = new ServiceCollection().AddSingleton<IBranchContext>(
                new BranchContext { StoreUsesBranches = true, AllowedBranchIds = allowed }).BuildServiceProvider();
            return api;
        }
        view = Data(await Seen(manager, Roles.Manager, b).Get(null, default));
        Assert.Equal(200_000, view.ShiftDiffAmount);
        Assert.Equal(b, view.BranchId);
        Assert.Empty(view.Branches);
        Assert.Equal(2, Data(await Seen(manager, Roles.Manager, hq, b).Get(null, default)).Branches.Count);
        Assert.Equal(2, Data(await Seen(_owner, Roles.Admin, b).Get(null, default)).Branches.Count); // chủ luôn thấy đủ để sửa

        view = Data(await Api(_owner, Roles.Admin).Reset(b, default));
        Assert.True(view.Inherited);
        Assert.Equal(10, view.DiscountPercent);
        Assert.Single(inbox.Sent); // bỏ đặt riêng thì các cảnh báo bật lại, không báo
        Assert.IsType<BadRequestObjectResult>((await Api(_owner, Roles.Admin).Save(Guid.NewGuid(), new PosOwnerAlertConfig(), default)).Result);
    }
}
