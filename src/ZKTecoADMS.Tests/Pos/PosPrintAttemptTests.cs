using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// C9: giới hạn số lần nhận lệnh (MAX_ATTEMPTS) không được hủy lệnh đang in thật;
/// lần nhận trả về hàng chờ khi chưa in (Agent tắt) không bị tính.
/// </summary>
[Collection("pos-pg")]
public class PosPrintAttemptTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    PosPrintDispatchService Svc(ZKTecoDbContext db) =>
        new(db, new PosPrintDispatchTests.NullHub(), NullLogger<PosPrintDispatchService>.Instance);

    record Setup(Guid Store, Guid Printer, Guid Agent);

    async Task<Setup> SeedAsync()
    {
        var store = await fx.NewStoreAsync();
        var printer = Guid.NewGuid();
        var agent = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.PosStorePrinters.Add(new PosStorePrinter
        {
            Id = printer, StoreId = store, Name = "Bếp", ConnectionType = PosPrinterConnectionType.Lan,
            LanHost = "192.168.1.60", IsActive = true,
        });
        db.PosPrintAgents.Add(new PosPrintAgent
        {
            Id = agent, StoreId = store, DeviceId = "dev-att", AssignedPrinterIdsJson = $"[\"{printer}\"]",
            IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
        });
        await db.SaveChangesAsync();
        return new Setup(store, printer, agent);
    }

    async Task<Guid> QueueAsync(Setup s, int attempts)
    {
        var id = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.PosPrintJobs.Add(new PosPrintJob
        {
            Id = id, StoreId = s.Store, PrinterId = s.Printer, DocumentType = PosPrintDocumentType.SaleInvoice,
            PayloadFormat = PosPrintPayloadFormat.EscPosBase64, Payload = "AAAA" + id.ToString("N"),
            Copies = 1, Status = PosPrintJobStatus.Queued, ExpiresAt = DateTime.UtcNow.AddHours(1),
            CreatedAt = DateTime.UtcNow, AttemptCount = attempts, IsActive = true,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<PosPrintJob> JobAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.PosPrintJobs.AsNoTracking().FirstAsync(j => j.Id == id);
    }

    [Fact]
    public async Task FifthClaim_Printing_NotCancelledBySweep_AndCompleteAccepted()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var job = await QueueAsync(s, attempts: 4);
        await using (var db = fx.NewDb())
        {
            var claimed = await Svc(db).ClaimNextJobAsync(s.Store, s.Agent);
            Assert.Equal(job, claimed?.Id);
            Assert.NotNull(await Svc(db).MarkPrintingAsync(job, s.Agent));
        }
        Assert.Equal(5, (await JobAsync(job)).AttemptCount);

        // ClaimNext vừa chạy lượt dọn (giới hạn 15 giây) — bỏ giới hạn để lượt dọn chạy thật.
        PosPrintDispatchService.ResetReclaimThrottle(s.Store);
        await using (var db = fx.NewDb())
            await Svc(db).SweepStuckJobsAsync(s.Store);
        Assert.Equal(PosPrintJobStatus.Printing, (await JobAsync(job)).Status);

        await using (var db = fx.NewDb())
            Assert.NotNull(await Svc(db).CompleteJobAsync(job, s.Agent));
        Assert.Equal(PosPrintJobStatus.Completed, (await JobAsync(job)).Status);
    }

    [Fact]
    public async Task QueuedOverAttempts_NotClaimed_CancelledAsNotPrinted()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        // Lượt dọn chạy trước khi có lệnh → claim bên dưới không dọn (giới hạn 15 giây), đi tới bộ chặn lượt.
        await using (var db = fx.NewDb())
            await Svc(db).SweepStuckJobsAsync(s.Store);
        var job = await QueueAsync(s, attempts: 5);
        await using (var db = fx.NewDb())
            Assert.Null(await Svc(db).ClaimNextJobAsync(s.Store, s.Agent));
        Assert.Equal(PosPrintJobStatus.Queued, (await JobAsync(job)).Status);

        PosPrintDispatchService.ResetReclaimThrottle(s.Store);
        await using (var db = fx.NewDb())
            await Svc(db).SweepStuckJobsAsync(s.Store);
        var j = await JobAsync(job);
        Assert.Equal(PosPrintJobStatus.Cancelled, j.Status);
        Assert.Equal("MAX_ATTEMPTS", j.ErrorCode);
    }

    [Fact]
    public async Task AgentOffline_ReturnsClaimedJob_WithoutCountingAttempt()
    {
        if (NoDb) return;
        var s = await SeedAsync();
        var job = await QueueAsync(s, attempts: 0);
        await using (var db = fx.NewDb())
            Assert.Equal(job, (await Svc(db).ClaimNextJobAsync(s.Store, s.Agent))?.Id);
        Assert.Equal(1, (await JobAsync(job)).AttemptCount);

        await using (var db = fx.NewDb())
            await Svc(db).MarkAgentOfflineAsync(s.Store, "dev-att");
        var j = await JobAsync(job);
        Assert.Equal(PosPrintJobStatus.Queued, j.Status);
        Assert.Equal("AGENT_OFFLINE", j.ErrorCode);
        Assert.Equal(0, j.AttemptCount);
    }
}
