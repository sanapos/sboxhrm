using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services.Push;

namespace ZKTecoADMS.Tests.Notifications;

/// <summary>Một máy cài nhiều app SBOX: mỗi thông báo chỉ tới một app hợp loại; token app cũ gửi như trước.</summary>
public class PushAppRoutingTests
{
    sealed record Tok(string Token, string? Key, string? App);

    static List<string> Pick(PushAudience audience, bool bossAllowed, params Tok[] tokens) =>
        PushAppRouting.SelectPerDevice(tokens, t => t.Key, t => t.App, audience, bossAllowed)
            .Select(t => t.Token).ToList();

    [Theory]
    // Đơn bán, nhập hàng, tồn thấp, cảnh báo chủ, duyệt từ xa → quản lý.
    [InlineData("Info", "pos", "PosSaleOrder", PushAudience.Manager)]
    [InlineData("Warning", "pos", "PosCashierShift", PushAudience.Manager)]
    [InlineData("ApprovalRequired", "pos", "PosRemoteApproval", PushAudience.Manager)]
    [InlineData("Info", "system", null, PushAudience.Manager)]
    // Đơn nghỉ chờ duyệt (gửi người duyệt) là việc quản lý dù thuộc nhóm nghỉ phép.
    [InlineData("ApprovalRequired", "leave", "Leave", PushAudience.Manager)]
    // Việc của chính nhân viên.
    [InlineData("Success", "leave", "Leave", PushAudience.Staff)]
    [InlineData("Info", "payroll", "Payslip", PushAudience.Staff)]
    [InlineData("Info", "shift", "WorkSchedule", PushAudience.Staff)]
    [InlineData("Info", "task", "WorkTask", PushAudience.Staff)]
    // Vận hành bán hàng tại quán.
    [InlineData("Success", "pos", "PosKitchenReady", PushAudience.Ops)]
    [InlineData("Info", "pos", "PosQrTableOrder", PushAudience.Ops)]
    [InlineData("Info", "pos", "PosTableCall", PushAudience.Ops)]
    [InlineData("Info", "pos", "PosPaymentRequest", PushAudience.Ops)]
    public void Classify_by_notification_kind(string type, string? category, string? entity, PushAudience expected) =>
        Assert.Equal(expected, PushAppRouting.Classify(type, category, entity));

    [Fact]
    public void Classify_reads_fcm_data_and_legacy_remote_approval_push()
    {
        Assert.Equal(PushAudience.Manager, PushAppRouting.Classify(
            new Dictionary<string, string> { ["type"] = "pos_remote_approval", ["id"] = "x" }));
        Assert.Equal(PushAudience.Ops, PushAppRouting.Classify(new Dictionary<string, string>
        {
            ["notificationType"] = "Success", ["categoryCode"] = "pos", ["relatedEntityType"] = "PosKitchenReady",
        }));
        Assert.Equal(PushAudience.Staff, PushAppRouting.Classify(null, androidTag: "attendance"));
    }

    [Fact]
    public void Manager_notification_goes_to_boss_only_on_shared_device()
    {
        var picked = Pick(PushAudience.Manager, bossAllowed: true,
            new Tok("t-pos", "dev-1", "pos"), new Tok("t-boss", "dev-1", "boss"), new Tok("t-staff", "dev-1", "staff"));
        Assert.Equal(["t-boss"], picked);
    }

    [Fact]
    public void Staff_notification_prefers_staff_then_hrm()
    {
        Assert.Equal(["t-staff"], Pick(PushAudience.Staff, true,
            new Tok("t-boss", "dev-1", "boss"), new Tok("t-staff", "dev-1", "staff"), new Tok("t-hrm", "dev-1", "hrm")));
        Assert.Equal(["t-hrm"], Pick(PushAudience.Staff, true,
            new Tok("t-boss", "dev-1", "boss"), new Tok("t-hrm", "dev-1", "hrm"), new Tok("t-pos", "dev-1", "pos")));
    }

    [Fact]
    public void Ops_notification_prefers_pos_then_staff()
    {
        Assert.Equal(["t-pos"], Pick(PushAudience.Ops, true,
            new Tok("t-boss", "dev-1", "boss"), new Tok("t-staff", "dev-1", "staff"), new Tok("t-pos", "dev-1", "POS")));
        Assert.Equal(["t-staff"], Pick(PushAudience.Ops, true,
            new Tok("t-boss", "dev-1", "boss"), new Tok("t-staff", "dev-1", "staff")));
        // KDS / BOSS ngoài thứ tự vận hành nhưng vẫn hơn không nhận.
        Assert.Equal(["t-boss"], Pick(PushAudience.Ops, true,
            new Tok("t-boss", "dev-1", "boss"), new Tok("t-kds", "dev-1", "kds")));
    }

    [Fact]
    public void Non_boss_role_does_not_get_push_in_blocked_boss_app()
    {
        // Thu ngân lỡ đăng nhập BOSS (bị chặn ngay sau đăng nhập) → thông báo quản lý về POS.
        Assert.Equal(["t-pos"], Pick(PushAudience.Manager, bossAllowed: false,
            new Tok("t-boss", "dev-1", "boss"), new Tok("t-pos", "dev-1", "pos")));
        // Máy chỉ có BOSS: vẫn gửi như trước.
        Assert.Equal(["t-boss"], Pick(PushAudience.Manager, bossAllowed: false, new Tok("t-boss", "dev-1", "boss")));
    }

    [Fact]
    public void Legacy_tokens_and_other_devices_are_kept()
    {
        var picked = Pick(PushAudience.Manager, true,
            new Tok("t-old-app", "dev-1", null),       // app bản cũ (chưa gửi app) → như trước
            new Tok("t-no-key", null, "pos"),           // không có khóa máy → như trước
            new Tok("t-pos", "dev-1", "pos"),
            new Tok("t-boss", "dev-1", "boss"),
            new Tok("t-phone2", "dev-2", "pos"),        // máy khác của cùng người
            new Tok("t-weird", "dev-3", "unknown-app")); // app lạ → coi như bản cũ
        Assert.Equal(["t-old-app", "t-no-key", "t-boss", "t-phone2", "t-weird"], picked);
    }

    [Theory]
    [InlineData(" Boss ", "boss")]
    [InlineData("hrm", "hrm")]
    [InlineData("", null)]
    [InlineData("web", null)]
    public void Normalize_app(string? raw, string? expected) => Assert.Equal(expected, PushAppRouting.NormalizeApp(raw));

    // ---- Đăng ký token: nhiều app trên một máy dùng chung khóa máy ----

    static ServiceProvider Provider()
    {
        var services = new ServiceCollection();
        var name = Guid.NewGuid().ToString();
        services.AddDbContext<ZKTecoDbContext>(o => o
            .UseInMemoryDatabase(name)
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        return services.BuildServiceProvider();
    }

    static async Task<T> Scoped<T>(ServiceProvider sp, Func<ZKTecoDbContext, Task<T>> f)
    {
        using var scope = sp.CreateScope();
        return await f(scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>());
    }

    [Fact]
    public async Task Registering_second_app_on_same_device_keeps_first_app_token()
    {
        using var sp = Provider();
        var owner = Guid.NewGuid();
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, owner, "tok-pos", "android", null, null, "dev-1", "pos"));
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, owner, "tok-boss", "android", null, null, "dev-1", "boss"));

        var rows = await Scoped(sp, db => db.UserDeviceTokens.OrderBy(t => t.Token).ToListAsync());
        Assert.Equal(["tok-boss", "tok-pos"], rows.Select(r => r.Token));
        Assert.Equal(["boss", "pos"], rows.Select(r => r.App));
    }

    [Fact]
    public async Task Reinstall_of_same_app_replaces_its_old_token_only()
    {
        using var sp = Provider();
        var owner = Guid.NewGuid();
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, owner, "tok-pos-1", "android", null, null, "dev-1", "pos"));
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, owner, "tok-staff", "android", null, null, "dev-1", "staff"));
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, owner, "tok-pos-2", "android", null, null, "dev-1", "pos"));

        var rows = await Scoped(sp, db => db.UserDeviceTokens.OrderBy(t => t.Token).ToListAsync());
        Assert.Equal(["tok-pos-2", "tok-staff"], rows.Select(r => r.Token));
    }

    [Fact]
    public async Task Old_app_without_app_field_behaves_as_before()
    {
        using var sp = Provider();
        var a = Guid.NewGuid();
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, a, "tok-1", "android", null, null, "dev-1"));
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, a, "tok-2", "android", null, null, "dev-1"));

        var row = await Scoped(sp, db => db.UserDeviceTokens.SingleAsync());
        Assert.Equal("tok-2", row.Token);
        Assert.Null(row.App);
    }

    [Fact]
    public async Task Release_in_one_app_keeps_other_apps_on_same_device()
    {
        using var sp = Provider();
        var a = Guid.NewGuid();
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, a, "tok-pos", "android", null, null, "dev-1", "pos"));
        await Scoped(sp, db => DeviceTokenRegistry.RegisterAsync(db, a, "tok-boss", "android", null, null, "dev-1", "boss"));

        var released = await Scoped(sp, db => DeviceTokenRegistry.ReleaseAsync(db, "tok-pos-new", "dev-1", "pos"));

        Assert.Equal(1, released);
        var row = await Scoped(sp, db => db.UserDeviceTokens.SingleAsync());
        Assert.Equal("tok-boss", row.Token);
    }
}
