using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// KDS trên PostgreSQL: lọc chi nhánh (bếp chi nhánh A không thấy / không đụng vé chi nhánh B), mốc «bếp xong» +
/// thời gian chế biến, và phiếu bếp in lỗi không kéo món khỏi màn bếp khi quán đang dùng KDS.
/// </summary>
[Collection("pos-pg")]
public class PosKdsBranchTests(PosPgFixture fx)
{
    static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    bool NoDb => fx.ConnectionString == null;

    static readonly Guid BranchA = Guid.NewGuid();
    static readonly Guid BranchB = Guid.NewGuid();

    /// <summary>Ngữ cảnh chi nhánh như middleware điền: trụ sở = A.</summary>
    static BranchContext Ctx(Guid? filter = null, IReadOnlyCollection<Guid>? allowed = null) => new()
    {
        StoreUsesBranches = true,
        HeadquarterBranchId = BranchA,
        CurrentBranchId = filter ?? BranchA,
        FilterBranchId = filter,
        AllowedBranchIds = allowed,
    };

    static PosKdsController Ctl(ZKTecoDbContext db, Guid store, IBranchContext? ctx)
    {
        var services = new ServiceCollection();
        if (ctx != null) services.AddSingleton(ctx);
        return new PosKdsController(db, null!, null!)
        {
            ControllerContext = new ControllerContext
            {
                HttpContext = new DefaultHttpContext
                {
                    RequestServices = services.BuildServiceProvider(),
                    User = new ClaimsPrincipal(new ClaimsIdentity([
                        new Claim("id", Guid.NewGuid().ToString()),
                        new Claim(ClaimTypes.Role, "Admin"),
                        new Claim(ClaimTypes.Email, "bep@test"),
                        new Claim(ClaimTypeNames.StoreId, store.ToString()),
                    ], "test")),
                },
            },
        };
    }

    static JsonElement Data(object? result)
    {
        var obj = result is ObjectResult o ? o.Value : result;
        return JsonDocument.Parse(JsonSerializer.Serialize(obj, Json)).RootElement.GetProperty("data");
    }

    record Seed(Guid Store, Guid Product, Dictionary<string, (Guid Order, Guid Line)> Tickets);

    /// <summary>Ba đơn nháp có món đã báo bếp: chi nhánh A, chi nhánh B, chưa gắn chi nhánh (= trụ sở A).</summary>
    async Task<Seed> SeedAsync()
    {
        var store = await fx.NewStoreAsync();
        var product = (await fx.AddProductAsync(store, "Phở bò", PosProductType.Goods, 100, 20000, 50000)).Id;
        var tickets = new Dictionary<string, (Guid, Guid)>();
        await using var db = fx.NewDb();
        foreach (var (no, branch) in new[] { ("A", (Guid?)BranchA), ("B", BranchB), ("HQ", null) })
        {
            var order = Guid.NewGuid();
            var line = Guid.NewGuid();
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = order, StoreId = store, BranchId = branch, OrderNo = "KDS" + no + order.ToString("N")[..4],
                Status = PosSaleOrderStatus.Draft, IsActive = true,
            });
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = line, StoreId = store, SaleOrderId = order, ProductId = product, ProductName = "Phở bò",
                Qty = 2, UnitPrice = 50000, LineTotal = 100000,
                KitchenSentQty = 2, KitchenSentAt = DateTime.UtcNow.AddMinutes(-12), KitchenPrepStatus = "queued",
            });
            tickets[no] = (order, line);
        }
        await db.SaveChangesAsync();
        return new Seed(store, product, tickets);
    }

    static List<Guid> OrderIds(JsonElement data) =>
        data.GetProperty("tickets").EnumerateArray().Select(t => t.GetProperty("orderId").GetGuid()).ToList();

    async Task<PosSaleOrderLine> LineAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.PosSaleOrderLines.AsNoTracking().FirstAsync(l => l.Id == id);
    }

    [Fact]
    public async Task Tickets_show_only_the_selected_branch()
    {
        if (NoDb) return;
        var s = await SeedAsync();

        await using var db = fx.NewDb();
        var onlyB = OrderIds(Data((await Ctl(db, s.Store, Ctx(filter: BranchB)).Tickets()).Result));
        Assert.Equal([s.Tickets["B"].Order], onlyB);

        // Đơn chưa gắn chi nhánh = trụ sở (A).
        var onlyA = OrderIds(Data((await Ctl(db, s.Store, Ctx(filter: BranchA)).Tickets()).Result));
        Assert.Equal(new[] { s.Tickets["A"].Order, s.Tickets["HQ"].Order }.OrderBy(x => x), onlyA.OrderBy(x => x));

        // Tài khoản bếp chỉ được chi nhánh B, không chọn chi nhánh → vẫn chỉ B.
        var restricted = OrderIds(Data((await Ctl(db, s.Store, Ctx(allowed: [BranchB])).Tickets()).Result));
        Assert.Equal([s.Tickets["B"].Order], restricted);

        // Chủ xem «Tất cả» / cửa hàng chưa dùng chi nhánh → như trước, thấy cả 3.
        Assert.Equal(3, OrderIds(Data((await Ctl(db, s.Store, Ctx()).Tickets()).Result)).Count);
        Assert.Equal(3, OrderIds(Data((await Ctl(db, s.Store, null).Tickets()).Result)).Count);
    }

    [Fact]
    public async Task Kitchen_of_branch_A_cannot_touch_tickets_of_branch_B()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var (orderB, lineB) = s.Tickets["B"];
        var (_, lineA) = s.Tickets["A"];

        await using (var db = fx.NewDb())
            Assert.IsType<NotFoundObjectResult>((await Ctl(db, s.Store, Ctx(filter: BranchA))
                .PrepLine(lineB, new PosKdsController.PrepDto { Status = "done" })).Result);
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store, Ctx(filter: BranchA)).Bump(orderB);
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store, Ctx(filter: BranchA)).PrepBatch(new PosKdsController.PrepBatchDto
            {
                Ids = [lineA, lineB], Status = "cooking",
            });

        var b = await LineAsync(lineB);
        Assert.Equal(0m, b.KitchenDoneQty);
        Assert.Equal("queued", b.KitchenPrepStatus);
        Assert.Equal("cooking", (await LineAsync(lineA)).KitchenPrepStatus);
    }

    [Fact]
    public async Task Done_on_kds_stamps_kitchen_done_time_and_history_reports_prep_time()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var (orderA, lineA) = s.Tickets["A"];

        await using (var db = fx.NewDb())
            Assert.IsType<OkObjectResult>((await Ctl(db, s.Store, Ctx(filter: BranchA))
                .PrepLine(lineA, new PosKdsController.PrepDto { Status = "ready" })).Result);
        var ready = await LineAsync(lineA);
        Assert.NotNull(ready.KitchenDoneAt);

        // Bước Ra món → Đã mang ra: giữ mốc lúc bếp làm xong.
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store, Ctx(filter: BranchA)).PrepLine(lineA, new PosKdsController.PrepDto { Status = "done" });
        var done = await LineAsync(lineA);
        Assert.Equal(ready.KitchenDoneAt, done.KitchenDoneAt);

        await using (var db = fx.NewDb())
        {
            var data = Data((await Ctl(db, s.Store, Ctx(filter: BranchA)).RecentDone(lateMinutes: 10)).Result);
            var order = data.GetProperty("orders").EnumerateArray().Single();
            Assert.Equal(orderA, order.GetProperty("orderId").GetGuid());
            Assert.InRange(order.GetProperty("prepSeconds").GetInt32(), 11 * 60, 13 * 60);
            var stats = data.GetProperty("stats");
            Assert.Equal(1, stats.GetProperty("tickets").GetInt32());
            Assert.Equal(1, stats.GetProperty("lateTickets").GetInt32());
        }
        // Chi nhánh B không thấy lịch sử của A.
        await using (var db = fx.NewDb())
        {
            var dataB = Data((await Ctl(db, s.Store, Ctx(filter: BranchB)).RecentDone()).Result);
            Assert.Empty(dataB.GetProperty("orders").EnumerateArray());
            Assert.Equal(0, dataB.GetProperty("stats").GetProperty("tickets").GetInt32());
        }

        // Gọi lại vé: xóa mốc xong.
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store, Ctx(filter: BranchA)).Recall(orderA);
        Assert.Null((await LineAsync(lineA)).KitchenDoneAt);
    }

    // ───────────── Phiếu bếp in lỗi khi quán dùng KDS ─────────────

    sealed class NullHub : IHubContext<AttendanceHub>
    {
        public IHubClients Clients { get; } = new NullClients();
        public IGroupManager Groups { get; } = new NullGroups();
    }

    sealed class NullClients : IHubClients
    {
        static readonly IClientProxy P = new NullProxy();
        public IClientProxy All => P;
        public IClientProxy AllExcept(IReadOnlyList<string> excludedConnectionIds) => P;
        public IClientProxy Client(string connectionId) => P;
        public IClientProxy Clients(IReadOnlyList<string> connectionIds) => P;
        public IClientProxy Group(string groupName) => P;
        public IClientProxy GroupExcept(string groupName, IReadOnlyList<string> excludedConnectionIds) => P;
        public IClientProxy Groups(IReadOnlyList<string> groupNames) => P;
        public IClientProxy User(string userId) => P;
        public IClientProxy Users(IReadOnlyList<string> userIds) => P;
    }

    sealed class NullProxy : IClientProxy
    {
        public Task SendCoreAsync(string method, object?[] args, CancellationToken ct = default) => Task.CompletedTask;
    }

    sealed class NullGroups : IGroupManager
    {
        public Task AddToGroupAsync(string connectionId, string groupName, CancellationToken ct = default) => Task.CompletedTask;
        public Task RemoveFromGroupAsync(string connectionId, string groupName, CancellationToken ct = default) => Task.CompletedTask;
    }

    static PosPrintDispatchService Svc(ZKTecoDbContext db) =>
        new(db, new NullHub(), NullLogger<PosPrintDispatchService>.Instance);

    [Fact]
    public async Task Unprinted_kitchen_ticket_stays_on_kds_while_a_kitchen_screen_is_open()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var (orderA, lineA) = s.Tickets["A"];

        // Màn bếp vừa tải vé.
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store, null).Tickets();
        await using (var db = fx.NewDb())
            await Svc(db).RevertKitchenLinesAsync(s.Store, orderA, [new KitchenLineRef(lineA, 2)], "QR|x");

        Assert.Equal(2m, (await LineAsync(lineA)).KitchenSentQty);
        PosKdsActivity.Forget(s.Store);
    }

    [Fact]
    public async Task Unprinted_kitchen_ticket_stays_when_kitchen_finished_dishes_recently_even_after_restart()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var (_, lineA) = s.Tickets["A"];
        var (orderB, lineB) = s.Tickets["B"];
        await using (var db = fx.NewDb())
            await Ctl(db, s.Store, null).PrepLine(lineA, new PosKdsController.PrepDto { Status = "done" });
        PosKdsActivity.Forget(s.Store); // như máy chủ vừa khởi động lại: chỉ còn dấu vết trong CSDL

        await using (var db = fx.NewDb())
            await Svc(db).RevertKitchenLinesAsync(s.Store, orderB, [new KitchenLineRef(lineB, 2)], "QR|y");

        Assert.Equal(2m, (await LineAsync(lineB)).KitchenSentQty);
    }

    [Fact]
    public async Task Failed_kitchen_job_on_kds_store_keeps_items_and_does_not_mark_job_reverted()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var (orderA, lineA) = s.Tickets["A"];
        var printer = Guid.NewGuid();
        var agent = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = printer, StoreId = s.Store, Name = "Bếp", ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "192.168.1.60", IsActive = true,
            });
            db.PosPrintAgents.Add(new PosPrintAgent
            {
                Id = agent, StoreId = s.Store, DeviceId = "dev-kds", AssignedPrinterIdsJson = $"[\"{printer}\"]",
                IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        Guid job;
        await using (var db = fx.NewDb())
            job = (await Svc(db).EnqueueJobAsync(new EnqueuePrintJobRequest(
                s.Store, PosPrintDocumentType.KitchenSlip, PosPrintPayloadFormat.KitchenSlipJson,
                "{\"lines\":[]}", 1, "QR|" + Guid.NewGuid().ToString("N")[..8], orderA, null, "QR khách", printer,
                KitchenLinesJson: PosPrintDispatchService.SerializeKitchenLines([new KitchenLineRef(lineA, 2)])))).Id;
        PosKdsActivity.MarkSeen(s.Store);
        await using (var db = fx.NewDb())
        {
            await Svc(db).ClaimNextJobAsync(s.Store, agent);
            await Svc(db).FailJobAsync(job, agent, "AGENT_ERROR", "Hết giấy");
        }
        PosKdsActivity.Forget(s.Store);

        Assert.Equal(2m, (await LineAsync(lineA)).KitchenSentQty);
        await using (var db = fx.NewDb())
            Assert.False((await db.PosPrintJobs.AsNoTracking().FirstAsync(j => j.Id == job)).KitchenLinesReverted);
    }

    [Fact]
    public async Task Store_without_kds_activity_still_returns_unprinted_items()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var (orderA, lineA) = s.Tickets["A"];
        await using (var db = fx.NewDb())
            await Svc(db).RevertKitchenLinesAsync(s.Store, orderA, [new KitchenLineRef(lineA, 2)], "QR|z");
        Assert.Equal(0m, (await LineAsync(lineA)).KitchenSentQty);
    }
    [Fact]
    public async Task Ack_void_of_cancelled_draft_is_saved_when_kitchen_filters_by_branch()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var slips = new Dictionary<string, Guid>();
        await using (var db = fx.NewDb())
        {
            // Đơn tạm đã hủy / trả bàn (xóa mềm): màn bếp vẫn hiện phiếu hủy để bếp «Đồng ý».
            foreach (var (no, branch) in new[] { ("A", BranchA), ("B", BranchB) })
            {
                var order = Guid.NewGuid();
                db.PosSaleOrders.Add(new PosSaleOrder
                {
                    Id = order, StoreId = store, BranchId = branch, OrderNo = "VOID" + no + order.ToString("N")[..4],
                    Status = PosSaleOrderStatus.Draft, IsActive = true, Deleted = DateTime.UtcNow,
                });
                var slip = Guid.NewGuid();
                db.PosKitchenVoidSlips.Add(new PosKitchenVoidSlip
                {
                    Id = slip, StoreId = store, SaleOrderId = order, ProductName = "Nem rán", Qty = 1,
                    Reason = "Khách yêu cầu", VoidedAt = DateTime.UtcNow.AddMinutes(-2),
                });
                slips[no] = slip;
            }
            await db.SaveChangesAsync();
        }

        await using (var db = fx.NewDb())
        {
            var res = await Ctl(db, store, Ctx(filter: BranchA)).AckVoids(new PosKdsController.AckVoidsDto
            {
                Ids = [slips["A"], slips["B"]],
            });
            Assert.Equal(1, Data(res.Result).GetProperty("acked").GetInt32());
        }

        await using var check = fx.NewDb();
        var acked = await check.PosKitchenVoidSlips.AsNoTracking().IgnoreQueryFilters()
            .Where(v => v.StoreId == store).ToDictionaryAsync(v => v.Id, v => v.KdsAckedAt);
        Assert.NotNull(acked[slips["A"]]);
        Assert.Null(acked[slips["B"]]); // bếp chi nhánh A không xác nhận phiếu của chi nhánh B
    }

    [Fact]
    public async Task Stations_tell_the_kitchen_what_each_place_is()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await using var db = fx.NewDb();

        // Cửa hàng chưa chọn ngành: để app gọi như quán ăn.
        var bare = Data((await Ctl(db, store, null).Stations()).Result);
        Assert.Equal(JsonValueKind.Null, bare.GetProperty("sellProfile").ValueKind);
        Assert.Equal(0, bare.GetProperty("places").GetArrayLength());

        var area = Guid.NewGuid();
        db.PosStoreSellSettings.Add(new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, SellProfile = PosSellProfile.RoomHourly });
        db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1" });
        foreach (var (name, kind, branch, deleted) in new[]
        {
            ("P.101", PosResourceKind.Room, (Guid?)null, false),
            ("Bida 2", PosResourceKind.Table, BranchA, false),
            ("P.201", PosResourceKind.Room, BranchB, false),
            ("P.102", PosResourceKind.Room, BranchA, true),
        })
            db.PosServiceResources.Add(new PosServiceResource
            {
                Id = Guid.NewGuid(), StoreId = store, AreaId = area, BranchId = branch, Code = name, Name = name,
                ResourceKind = kind, Deleted = deleted ? DateTime.UtcNow : null,
            });
        await db.SaveChangesAsync();

        async Task<List<string>> PlacesAsync(IBranchContext? ctx)
        {
            var data = Data((await Ctl(db, store, ctx).Stations()).Result);
            Assert.Equal("RoomHourly", data.GetProperty("sellProfile").GetString());
            return data.GetProperty("places").EnumerateArray()
                .Select(p => $"{p.GetProperty("areaName")} · {p.GetProperty("name")} = {p.GetProperty("resourceKind")}")
                .OrderBy(x => x, StringComparer.Ordinal).ToList();
        }

        // Ô chưa gắn chi nhánh = trụ sở (A); ô đã xóa không gửi.
        Assert.Equal(["Tầng 1 · Bida 2 = Table", "Tầng 1 · P.101 = Room"], await PlacesAsync(Ctx(filter: BranchA)));
        Assert.Equal(["Tầng 1 · P.201 = Room"], await PlacesAsync(Ctx(allowed: [BranchB])));
        Assert.Equal(3, (await PlacesAsync(null)).Count);
    }
}
