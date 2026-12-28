using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Tick thêm vai trò «Báo bếp» cho máy in nội bộ phải lưu được, kể cả khi chỉ mục duy nhất của
/// PosPrinterDocumentRoutes còn bị DÒNG VAI TRÒ CHẾT của máy in đã bỏ giữ chỗ (chỉ mục tính cả
/// dòng xóa mềm; CSDL chưa chạy scripts/add_pos_print_multi_route.sql thì chỉ mục còn là
/// (StoreId, DocumentType) — giữ chỗ cho cả cửa hàng).
/// Trước đây API trả 409 «Vai trò máy in đang được lưu từ máy khác» mãi không lưu được
/// (gặp thật trên cửa hàng demopos, máy V2s, 24/11/2026).
/// </summary>
[Collection("pos-pg")]
public class PosPrinterRoleConflictTests(PosPgFixture fx) : IAsyncLifetime
{
    bool NoDb => fx.ConnectionString == null;

    public Task InitializeAsync() => Task.CompletedTask;

    /// <summary>Trả lại chỉ mục đang dùng thật — để nguyên chỉ mục đời cũ thì các bài thử máy in chạy sau hỏng lây.</summary>
    public async Task DisposeAsync()
    {
        if (NoDb) return;
        await using var c = new NpgsqlConnection(fx.ConnectionString!);
        await c.OpenAsync();
        await using var cmd = new NpgsqlCommand(
            """
            ALTER TABLE "PosPrinterDocumentRoutes" DROP CONSTRAINT IF EXISTS "PosPrinterDocumentRoutes_StoreId_DocumentType_key";
            DROP INDEX IF EXISTS "IX_PosPrinterDocumentRoutes_StoreId_DocumentType";
            CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosPrinterDocumentRoutes_StoreId_DocumentType_PrinterId"
                ON "PosPrinterDocumentRoutes" ("StoreId", "DocumentType", "PrinterId");
            """, c);
        await cmd.ExecuteNonQueryAsync();
    }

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

    static Guid IdOf(ActionResult<AppResponse<object>> res)
    {
        var ok = Assert.IsType<OkObjectResult>(res.Result);
        var body = Assert.IsType<AppResponse<object>>(ok.Value);
        return Assert.IsType<PosPrintersController.PrinterDto>(body.Data).Id;
    }

    static PosPrintersController Ctrl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(
            new PosPrintersController(
                db,
                new PosPrintDispatchService(db, new NullHub(), NullLogger<PosPrintDispatchService>.Instance),
                NullLogger<PosPrintersController>.Instance),
            store);

    static PosPrintersController.DeviceLocalPrinterUpsertDto Dto(
        Guid? id, string device, params string[] roles) =>
        new(
            Id: id,
            OwnerDeviceId: device,
            Name: "Máy in Sunmi (máy này)",
            ConnectionType: PosPrinterConnectionType.Sunmi,
            PrinterBrand: "sunmi",
            PaperSize: "K58",
            TextMode: null,
            BluetoothAddress: null,
            BluetoothName: null,
            LanHost: null,
            LanPort: 9100,
            UsbDeviceName: null,
            FeedBeforeCut: 5,
            PartialCut: true,
            OpenCashDrawer: false,
            OpenDrawerCashOnly: true,
            BeepOnPrint: false,
            IsActive: true,
            DocumentTypes: [.. roles],
            CutPerItem: false);

    /// <summary>
    /// Bài thử khác chạy trước để lại cửa hàng có hai máy cùng một vai trò (hợp lệ với chỉ mục mới) nên không dựng được chỉ mục
    /// đời cũ — bỏ bớt dòng trùng. Các bài cùng nhóm pos-pg chạy lần lượt, mỗi bài một cửa hàng riêng.
    /// </summary>
    const string DropDuplicateRoutes = """
        DELETE FROM "PosPrinterDocumentRoutes" a USING "PosPrinterDocumentRoutes" b
         WHERE a."StoreId" = b."StoreId" AND a."DocumentType" = b."DocumentType" AND a."Id" > b."Id";
        """;

    /// <summary>Đổi về chỉ mục duy nhất đời cũ (StoreId, DocumentType) — một loại chứng từ một máy.</summary>
    async Task UseLegacyIndexAsync()
    {
        await using var c = new NpgsqlConnection(fx.ConnectionString!);
        await c.OpenAsync();
        await using var cmd = new NpgsqlCommand(DropDuplicateRoutes +
            """
            DROP INDEX IF EXISTS "IX_PosPrinterDocumentRoutes_StoreId_DocumentType_PrinterId";
            CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosPrinterDocumentRoutes_StoreId_DocumentType"
                ON "PosPrinterDocumentRoutes" ("StoreId", "DocumentType");
            """, c);
        await cmd.ExecuteNonQueryAsync();
    }

    /// <summary>
    /// Dựng lại đúng constraint đời cũ của sboxpos.com (tên nguyên văn trong lỗi 23505 ngày
    /// 24/11/2026) — máy chủ chưa chạy scripts/add_pos_print_multi_route.sql.
    /// </summary>
    async Task UseLegacyConstraintAsync()
    {
        await using var c = new NpgsqlConnection(fx.ConnectionString!);
        await c.OpenAsync();
        await using var cmd = new NpgsqlCommand(DropDuplicateRoutes +
            """
            DROP INDEX IF EXISTS "IX_PosPrinterDocumentRoutes_StoreId_DocumentType_PrinterId";
            ALTER TABLE "PosPrinterDocumentRoutes"
                ADD CONSTRAINT "PosPrinterDocumentRoutes_StoreId_DocumentType"
                UNIQUE ("StoreId", "DocumentType");
            ALTER TABLE "PosPrinterDocumentRoutes"
                RENAME CONSTRAINT "PosPrinterDocumentRoutes_StoreId_DocumentType"
                TO "PosPrinterDocumentRoutes_StoreId_DocumentType_key";
            """, c);
        await cmd.ExecuteNonQueryAsync();
    }

    /// <summary>Máy in cũ đã bỏ, vai trò Báo bếp của nó còn lại dưới dạng xóa mềm.</summary>
    async Task<Guid> SeedDeadKitchenRouteAsync(Guid store)
    {
        var old = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.PosStorePrinters.Add(new PosStorePrinter
        {
            Id = old,
            StoreId = store,
            Name = "Bếp LAN cũ",
            ConnectionType = PosPrinterConnectionType.Lan,
            LanHost = "192.168.1.230",
            LanPort = 9100,
            PaperSize = "K80",
            IsActive = false,
            Deleted = DateTime.UtcNow.AddDays(-3),
            CreatedAt = DateTime.UtcNow.AddDays(-30),
        });
        db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
        {
            Id = Guid.NewGuid(),
            StoreId = store,
            PrinterId = old,
            DocumentType = PosPrintDocumentType.KitchenSlip,
            DefaultCopies = 1,
            IsActive = false,
            Deleted = DateTime.UtcNow.AddDays(-3),
            CreatedAt = DateTime.UtcNow.AddDays(-30),
        });
        await db.SaveChangesAsync();
        return old;
    }

    [Fact]
    public async Task Vai_tro_bao_bep_luu_duoc_du_dong_chet_giu_cho()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await UseLegacyIndexAsync();
        await SeedDeadKitchenRouteAsync(store);

        Guid printerId;
        await using (var db = fx.NewDb())
            printerId = IdOf(await Ctrl(db, store).UpsertDeviceLocal(Dto(null, "dev-v2s", "SaleInvoice")));

        // Máy in trong nhận thêm Báo bếp / Hủy bếp — dòng chết của máy cũ phải được dọn.
        await using (var db = fx.NewDb())
        {
            var res = await Ctrl(db, store).UpsertDeviceLocal(
                Dto(printerId, "dev-v2s", "SaleInvoice", "KitchenSlip", "KitchenVoid"));
            Assert.IsType<OkObjectResult>(res.Result);
        }

        await using (var db = fx.NewDb())
        {
            var live = await db.PosPrinterDocumentRoutes.IgnoreQueryFilters()
                .Where(r => r.StoreId == store && r.Deleted == null && r.IsActive)
                .ToListAsync();
            Assert.Contains(live, r =>
                r.PrinterId == printerId && r.DocumentType == PosPrintDocumentType.KitchenSlip);
            Assert.Contains(live, r =>
                r.PrinterId == printerId && r.DocumentType == PosPrintDocumentType.SaleInvoice);

            // Dòng chết chặn chỗ đã bị dọn hẳn (không còn bản ghi nào của máy in cũ).
            var dead = await db.PosPrinterDocumentRoutes.IgnoreQueryFilters()
                .Where(r => r.StoreId == store && r.PrinterId != printerId)
                .ToListAsync();
            Assert.Empty(dead);
        }
    }

    [Fact]
    public async Task Vai_tro_dang_dung_cua_may_khac_thi_khong_dung_vao()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await UseLegacyIndexAsync();

        // Máy in bếp ĐANG DÙNG của cửa hàng giữ vai Báo bếp.
        var kitchen = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = kitchen,
                StoreId = store,
                Name = "Bếp LAN",
                ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "192.168.1.231",
                LanPort = 9100,
                PaperSize = "K80",
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(),
                StoreId = store,
                PrinterId = kitchen,
                DocumentType = PosPrintDocumentType.KitchenSlip,
                DefaultCopies = 1,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
            await db.SaveChangesAsync();
        }

        Guid printerId;
        await using (var db = fx.NewDb())
            printerId = IdOf(await Ctrl(db, store).UpsertDeviceLocal(Dto(null, "dev-v2s", "SaleInvoice")));

        await using (var db = fx.NewDb())
        {
            var res = await Ctrl(db, store).UpsertDeviceLocal(
                Dto(printerId, "dev-v2s", "SaleInvoice", "KitchenSlip"));
            Assert.IsType<ConflictObjectResult>(res.Result);
        }

        // Máy bếp thật vẫn giữ nguyên vai trò.
        await using (var db2 = fx.NewDb())
        {
            var row = await db2.PosPrinterDocumentRoutes.IgnoreQueryFilters()
                .SingleAsync(r => r.StoreId == store
                                  && r.DocumentType == PosPrintDocumentType.KitchenSlip);
            Assert.Equal(kitchen, row.PrinterId);
            Assert.True(row.IsActive);
        }
    }

    /// <summary>
    /// Máy chủ còn constraint đời cũ (một chứng từ một máy in) → báo đúng việc phải làm,
    /// không phải «thử lại» (bấm Lưu lại bao nhiêu lần cũng 409).
    /// </summary>
    [Fact]
    public async Task Thieu_buoc_nang_cap_may_chu_thi_bao_ro_chu_khong_bao_thu_lai()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await UseLegacyConstraintAsync();

        // Máy in bếp đang dùng giữ vai Báo bếp — dòng sống, không phải dòng chết.
        var kitchen = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = kitchen,
                StoreId = store,
                Name = "Bếp LAN",
                ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "192.168.1.231",
                LanPort = 9100,
                PaperSize = "K80",
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(),
                StoreId = store,
                PrinterId = kitchen,
                DocumentType = PosPrintDocumentType.KitchenSlip,
                DefaultCopies = 1,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
            await db.SaveChangesAsync();
        }

        Guid printerId;
        await using (var db = fx.NewDb())
            printerId = IdOf(await Ctrl(db, store).UpsertDeviceLocal(Dto(null, "dev-v2s", "SaleInvoice")));

        await using (var db = fx.NewDb())
        {
            var res = await Ctrl(db, store).UpsertDeviceLocal(
                Dto(printerId, "dev-v2s", "SaleInvoice", "KitchenSlip"));
            var conflict = Assert.IsType<ConflictObjectResult>(res.Result);
            var body = Assert.IsType<AppResponse<object>>(conflict.Value);
            Assert.Contains("add_pos_print_multi_route", body.Message);
            Assert.DoesNotContain("thử lại", body.Message);
        }
    }
}
