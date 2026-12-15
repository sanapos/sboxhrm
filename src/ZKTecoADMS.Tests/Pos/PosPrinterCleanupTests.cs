using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// «Dọn máy không còn trên Agent» không xóa máy LAN dùng chung mà máy POS in thẳng (qua máy nội bộ cùng IP:cổng) —
/// máy đó không cần Agent nên không bao giờ có trong chip Agent.
/// </summary>
[Collection("pos-pg")]
public class PosPrinterCleanupTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    static PosPrintersController Ctrl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPrintersController(db,
            new PosPrintDispatchService(db, new PosPrintDispatchTests.NullHub(), NullLogger<PosPrintDispatchService>.Instance),
            NullLogger<PosPrintersController>.Instance), store);

    [Fact]
    public async Task Cleanup_keeps_web_lan_printer_used_directly_by_pos_and_removes_real_orphan()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        Guid agentPrinter = Guid.NewGuid(), webLan = Guid.NewGuid(), localTwin = Guid.NewGuid(), orphan = Guid.NewGuid();
        var old = DateTime.UtcNow.AddHours(-2);
        await using (var db = fx.NewDb())
        {
            PosStorePrinter Lan(Guid id, string name, string host, bool local = false) => new()
            {
                Id = id, StoreId = store, Name = name, ConnectionType = PosPrinterConnectionType.Lan, LanHost = host,
                LanPort = 9100, IsActive = true, RequiresAgent = !local, IsDeviceLocal = local,
                OwnerDeviceId = local ? "pos-1" : null, CreatedAt = old,
            };
            db.PosStorePrinters.AddRange(
                Lan(agentPrinter, "Bếp Agent", "10.2.0.1"),
                Lan(webLan, "Bếp LAN web", "10.2.0.9"),
                Lan(localTwin, "Bếp LAN web", "10.2.0.9", local: true),
                Lan(orphan, "Máy cũ", "10.2.0.7"));
            db.PosPrintAgents.Add(new PosPrintAgent
            {
                Id = Guid.NewGuid(), StoreId = store, DeviceId = "agent-1", AssignedPrinterIdsJson = $"[\"{agentPrinter}\"]",
                IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var soup = await fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 10, 0, 100000, p => p.DefaultPrinterId = webLan);

        await using (var db = fx.NewDb())
            await Ctrl(db, store).CleanupAgentOrphanPrinters();

        await using (var db = fx.NewDb())
        {
            var alive = await db.PosStorePrinters.AsNoTracking()
                .Where(p => p.StoreId == store).Select(p => p.Id).ToListAsync();
            Assert.Contains(webLan, alive);
            Assert.Contains(agentPrinter, alive);
            Assert.DoesNotContain(orphan, alive);
            Assert.Equal(webLan, (await db.PosProducts.AsNoTracking().FirstAsync(p => p.Id == soup.Id)).DefaultPrinterId);
        }
    }
}
