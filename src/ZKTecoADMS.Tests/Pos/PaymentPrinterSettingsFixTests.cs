using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Api.Services.EInvoice;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Api.Services.Shipping;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.DTOs.Transactions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Sửa lỗi thiết lập thanh toán / HĐĐT / vận chuyển / máy in (12/12/2026):
/// tài khoản nhận tiền, mã bí mật trong ExtraJson, đổi địa chỉ API lấy mật khẩu, máy in mất thiết lập khi lưu,
/// vai trò máy in của thiết bị khác, máy in tích hợp gộp giữa thiết bị, máy in đã xóa.
/// </summary>
[Collection("pos-pg")]
public class PaymentPrinterSettingsFixTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    // ── Hạ tầng giả ──────────────────────────────────────────────────────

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

    sealed class RecordingNotifications : ISystemNotificationService
    {
        public List<string> Messages { get; } = [];
        public Task SendToUserAsync(Guid userId, Notification notification) => Task.CompletedTask;
        public Task SendToUsersAsync(IEnumerable<Guid> userIds, Notification notification) => Task.CompletedTask;
        public Task SendToAllAsync(Notification notification) => Task.CompletedTask;
        public Task CreateAndSendAsync(Guid? targetUserId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null) => Task.CompletedTask;
        public Task CreateAndSendToUsersAsync(IEnumerable<Guid> targetUserIds, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null, Guid? storeId = null, Guid? batchId = null)
        {
            Messages.Add(message);
            return Task.CompletedTask;
        }
        public Task CreateAndSendToStoreEmployeesAsync(Guid storeId, NotificationType type, string title, string message, string? relatedUrl = null, Guid? relatedEntityId = null, string? relatedEntityType = null, Guid? fromUserId = null, string? categoryCode = null) => Task.CompletedTask;
    }

    static BankAccountsController Bank(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new BankAccountsController(db), store);

    static PosPrintersController Printers(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(
            new PosPrintersController(
                db,
                new PosPrintDispatchService(db, new NullHub(), NullLogger<PosPrintDispatchService>.Instance),
                NullLogger<PosPrintersController>.Instance),
            store);

    async Task<Guid> AdminUserAsync(Guid store)
    {
        await using var db = fx.NewDb();
        return await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
    }

    async Task<Guid> SeedBankAsync(Guid store, string number, bool isDefault = false)
    {
        var id = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.BankAccounts.Add(new BankAccount
        {
            Id = id, StoreId = store, AccountName = "CUA HANG", AccountNumber = number, BankCode = "970436",
            BankName = "Vietcombank", IsDefault = isDefault, IsActive = true,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<BankAccount> BankRowAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.BankAccounts.IgnoreQueryFilters().AsNoTracking().SingleAsync(x => x.Id == id);
    }

    async Task<bool> BankExistsAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.BankAccounts.IgnoreQueryFilters().AnyAsync(x => x.Id == id);
    }

    static string? MessageOf<T>(ActionResult<AppResponse<T>> res)
    {
        var ok = Assert.IsType<OkObjectResult>(res.Result);
        return Assert.IsType<AppResponse<T>>(ok.Value).Message;
    }

    // ── 1. Sổ quỹ không suy ra quyền sửa tài khoản nhận tiền ────────────

    [Fact]
    public void So_quy_chi_suy_quyen_xem_tai_khoan_ngan_hang()
    {
        var map = new Dictionary<string, ModulePermissionDto>
        {
            ["CashTransaction"] = new()
            {
                Module = "CashTransaction", CanView = true, CanCreate = true, CanEdit = true, CanDelete = true,
                CanExport = true,
            },
        };
        Assert.True(ModulePermissionImplicitGrants.TryGrant("BankAccount", ModulePermissionAction.View, map));
        Assert.True(ModulePermissionImplicitGrants.TryGrant("BankAccount", ModulePermissionAction.Export, map));
        Assert.False(ModulePermissionImplicitGrants.TryGrant("BankAccount", ModulePermissionAction.Create, map));
        Assert.False(ModulePermissionImplicitGrants.TryGrant("BankAccount", ModulePermissionAction.Edit, map));
        Assert.False(ModulePermissionImplicitGrants.TryGrant("BankAccount", ModulePermissionAction.Delete, map));
    }

    [Fact]
    public async Task Them_tai_khoan_bao_chu_cua_hang()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await using (var db = fx.NewDb())
        {
            var mail = $"o{Guid.NewGuid():N}@sbox.vn";
            db.Users.Add(new ApplicationUser
            {
                Id = Guid.NewGuid(), StoreId = store, UserName = mail, NormalizedUserName = mail.ToUpperInvariant(),
                Email = mail, NormalizedEmail = mail.ToUpperInvariant(), SecurityStamp = Guid.NewGuid().ToString(),
                FirstName = "Chu", LastName = "Cua hang", Role = nameof(Roles.Director), IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        var notes = new RecordingNotifications();
        await using (var db = fx.NewDb())
        {
            var res = await Bank(db, store).CreateBankAccount(new CreateBankAccountDto
            {
                AccountName = "CUA HANG", AccountNumber = "0011223344", BankCode = "970436", BankName = "Vietcombank",
                IsDefault = true,
            }, notes);
            Assert.IsType<OkObjectResult>(res.Result);
        }
        Assert.Single(notes.Messages);
        Assert.Contains("0011223344", notes.Messages[0]);
    }

    // ── 6. Xóa / ngừng dùng tài khoản ngân hàng ─────────────────────────

    [Fact]
    public async Task Xoa_tai_khoan_co_phieu_chuyen_quy_chi_ngung_dung()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var user = await AdminUserAsync(store);
        var acc = await SeedBankAsync(store, "1000000001");
        await using (var db = fx.NewDb())
        {
            db.FundTransfers.Add(new FundTransfer
            {
                Id = Guid.NewGuid(), StoreId = store, TransferCode = "CQ001", ToBankAccountId = acc, Amount = 100_000,
                Description = "Nộp tiền", CreatedByUserId = user, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = fx.NewDb())
        {
            var msg = MessageOf(await Bank(db, store).DeleteBankAccount(acc, new RecordingNotifications()));
            Assert.Contains("chỉ ngừng dùng", msg);
        }
        var row = await BankRowAsync(acc);
        Assert.False(row.IsActive);
    }

    [Fact]
    public async Task Xoa_tai_khoan_co_phieu_thu_chi_da_huy_va_xoa_mem_chi_ngung_dung()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var user = await AdminUserAsync(store);
        var acc = await SeedBankAsync(store, "1000000002");
        await using (var db = fx.NewDb())
        {
            var cat = new TransactionCategory
            {
                Id = Guid.NewGuid(), StoreId = store, Name = "Thu khác", Type = CashTransactionType.Income, IsActive = true,
            };
            db.TransactionCategories.Add(cat);
            db.CashTransactions.Add(new CashTransaction
            {
                Id = Guid.NewGuid(), StoreId = store, TransactionCode = "PT001", Type = CashTransactionType.Income,
                CategoryId = cat.Id, Amount = 50_000, Description = "Đã hủy", PaymentMethod = PaymentMethodType.BankTransfer,
                BankAccountId = acc, Status = CashTransactionStatus.Cancelled, CreatedByUserId = user,
                IsActive = false, Deleted = DateTime.UtcNow,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = fx.NewDb())
            await Bank(db, store).DeleteBankAccount(acc, new RecordingNotifications());

        Assert.True(await BankExistsAsync(acc));
        Assert.False((await BankRowAsync(acc)).IsActive);
    }

    [Fact]
    public async Task Ngung_dung_tai_khoan_mac_dinh_bo_mac_dinh_khong_tu_chon_va_bao_nguoi_dung()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var def = await SeedBankAsync(store, "2000000001", isDefault: true);
        var other = await SeedBankAsync(store, "2000000002");
        await using (var db = fx.NewDb())
        {
            db.PosPaymentGatewaySettings.Add(new PosPaymentGatewaySetting
            {
                Id = Guid.NewGuid(), StoreId = store, TingeeVaAccountNumber = "2000000001", IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = fx.NewDb())
        {
            var res = await Bank(db, store).UpdateBankAccount(def, new UpdateBankAccountDto
            {
                AccountName = "CUA HANG", IsDefault = true, IsActive = false,
            }, new RecordingNotifications());
            Assert.Contains("chưa có tài khoản nhận tiền mặc định", MessageOf(res));
        }

        var row = await BankRowAsync(def);
        Assert.False(row.IsActive);
        Assert.False(row.IsDefault);
        Assert.False((await BankRowAsync(other)).IsDefault); // không tự chọn tài khoản khác
        await using (var check = fx.NewDb())
            Assert.Equal("2000000001", (await check.PosPaymentGatewaySettings.SingleAsync(x => x.StoreId == store))
                .TingeeVaAccountNumber);

        // Tài khoản đã ngừng dùng không đặt làm mặc định được.
        await using (var db = fx.NewDb())
        {
            var res = await Bank(db, store).SetDefaultBankAccount(def, new RecordingNotifications());
            Assert.IsType<BadRequestObjectResult>(res.Result);
        }
    }

    [Fact]
    public async Task Xoa_tai_khoan_mac_dinh_chua_dung_xoa_han_va_bao_nguoi_dung()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var def = await SeedBankAsync(store, "3000000001", isDefault: true);
        await using (var db = fx.NewDb())
        {
            var msg = MessageOf(await Bank(db, store).DeleteBankAccount(def, new RecordingNotifications()));
            Assert.Contains("chưa có tài khoản nhận tiền mặc định", msg);
        }
        Assert.False(await BankExistsAsync(def));
    }

    // ── 4. Mã merchant / shop Tingee chỉ Super Admin ghi ────────────────

    [Fact]
    public void Nguoi_dung_cua_hang_khong_ghi_ma_merchant_tingee()
    {
        var req = new PaymentGatewaySettingUpsertRequest("Tingee", true, null, null, "TGE123VCB", "", "", null);
        var store = PaymentGatewaySettingsGuard.ForStoreUser(req, isSuperAdmin: false);
        Assert.Null(store.TingeeMerchantId);
        Assert.Null(store.TingeeShopId);
        Assert.Equal("TGE123VCB", store.TingeeVaAccountNumber);
        Assert.True(store.TingeeEnabled);

        var admin = PaymentGatewaySettingsGuard.ForStoreUser(req with { TingeeMerchantId = "M1" }, isSuperAdmin: true);
        Assert.Equal("M1", admin.TingeeMerchantId);
    }

    // ── 2 + 7. Vận chuyển: che mã bí mật, đổi địa chỉ phải nhập lại token ──

    static ShippingCarrierSettingUpsertRequest Ship(string code, string? token = null, string? baseUrl = null,
        string? extra = null) =>
        new(code, true, false, token, "shop-1", null, null, baseUrl, "Cửa hàng", "0900000000", "1 Lê Lợi",
            "Hà Nội", "Ba Đình", "Phúc Xá", null, null, null, extra);

    [Fact]
    public async Task Ma_bi_mat_trong_extra_json_bi_che_va_giu_khi_luu_lai()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        const string appSecret = "spx-app-secret-1234567890";
        await using (var db = fx.NewDb())
        {
            var svc = new PosShippingService(db, [], NullLogger<PosShippingService>.Instance);
            var dto = await svc.UpsertAsync(store,
                Ship(ShippingCarrierCodes.Spx, extra: $$"""{"appId":"1001","appSecret":"{{appSecret}}"}"""),
                "test@sbox.vn", default);
            Assert.DoesNotContain(appSecret, dto.ExtraJson ?? "");
            Assert.Contains(ShippingExtraJsonSecrets.Mask, dto.ExtraJson ?? "");
            Assert.True(dto.HasAppSecret);

            // App gửi lại đúng ExtraJson đã che (đổi appId) → mã bí mật giữ nguyên.
            var again = dto.ExtraJson!.Replace("\"1001\"", "\"1002\"");
            await svc.UpsertAsync(store, Ship(ShippingCarrierCodes.Spx, extra: again), "test@sbox.vn", default);
        }
        await using (var check = fx.NewDb())
        {
            var raw = (await check.PosShippingCarrierSettings.SingleAsync(x => x.StoreId == store)).ExtraJson!;
            using var doc = JsonDocument.Parse(raw);
            Assert.Equal(appSecret, doc.RootElement.GetProperty("appSecret").GetString());
            Assert.Equal("1002", doc.RootElement.GetProperty("appId").GetString());
        }
    }

    [Fact]
    public void Extra_json_che_moi_khoa_bi_mat_va_giu_khi_bo_khoa()
    {
        const string stored = """{"webhookSecret":"wh-secret-abcdefghijkl","appSecret":"s1","note":"x"}""";
        var masked = ShippingExtraJsonSecrets.MaskForResponse(stored)!;
        Assert.DoesNotContain("wh-secret", masked);
        Assert.DoesNotContain("\"s1\"", masked);
        Assert.Contains("\"note\":\"x\"", masked);

        // App bỏ hẳn khóa bí mật (ẩn khỏi ô nhập) → giữ mã đang lưu; gõ mã mới → thay.
        var merged = ShippingExtraJsonSecrets.MergeIncoming("""{"note":"y"}""", stored)!;
        using (var doc = JsonDocument.Parse(merged))
        {
            Assert.Equal("wh-secret-abcdefghijkl", doc.RootElement.GetProperty("webhookSecret").GetString());
            Assert.Equal("s1", doc.RootElement.GetProperty("appSecret").GetString());
            Assert.Equal("y", doc.RootElement.GetProperty("note").GetString());
        }
        var replaced = ShippingExtraJsonSecrets.MergeIncoming("""{"appSecret":"s2"}""", stored)!;
        using (var doc = JsonDocument.Parse(replaced))
            Assert.Equal("s2", doc.RootElement.GetProperty("appSecret").GetString());
    }

    [Fact]
    public async Task Doi_dia_chi_api_hang_van_chuyen_phai_nhap_lai_token()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await using (var db = fx.NewDb())
        {
            var svc = new PosShippingService(db, [], NullLogger<PosShippingService>.Instance);
            await svc.UpsertAsync(store, Ship(ShippingCarrierCodes.Ghn, token: "ghn-token-real"), "a", default);
        }

        await using (var db = fx.NewDb())
        {
            var svc = new PosShippingService(db, [], NullLogger<PosShippingService>.Instance);
            var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
                svc.UpsertAsync(store, Ship(ShippingCarrierCodes.Ghn, baseUrl: "https://attacker.example"), "a", default));
            Assert.Contains("nhập lại", ex.Message);
        }
        await using (var check = fx.NewDb())
        {
            var row = await check.PosShippingCarrierSettings.SingleAsync(x => x.StoreId == store);
            Assert.True(string.IsNullOrEmpty(row.ApiBaseUrl));
        }

        // Nhập token mới cùng địa chỉ mới thì lưu được.
        await using (var db = fx.NewDb())
        {
            var svc = new PosShippingService(db, [], NullLogger<PosShippingService>.Instance);
            await svc.UpsertAsync(store,
                Ship(ShippingCarrierCodes.Ghn, token: "ghn-token-new", baseUrl: "https://online-gateway.ghn.vn"),
                "a", default);
        }
    }

    // ── 7 + 15. HĐĐT: đổi nhà cung cấp / địa chỉ phải nhập lại mật khẩu; thiếu khóa giữ giá trị ──

    static PosEInvoiceService EInvoiceSvc(ZKTecoDbContext db)
    {
        var http = new NoHttp();
        var cache = new MemoryCache(new MemoryCacheOptions());
        return new PosEInvoiceService(
            db,
            new ViettelSInvoiceClient(http, cache, NullLogger<ViettelSInvoiceClient>.Instance),
            new EasyInvoiceClient(http, NullLogger<EasyInvoiceClient>.Instance),
            new MisaMeInvoiceClient(http, cache, NullLogger<MisaMeInvoiceClient>.Instance),
            new VnptInvoiceClient(http, NullLogger<VnptInvoiceClient>.Instance),
            NullLogger<PosEInvoiceService>.Instance);
    }

    sealed class NoHttp : HttpMessageHandler, IHttpClientFactory
    {
        public HttpClient CreateClient(string name) => new(this, disposeHandler: false);
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct) =>
            throw new InvalidOperationException("Không được gọi mạng trong test");
    }

    async Task SeedEInvoiceAsync(Guid store)
    {
        await using var db = fx.NewDb();
        db.PosEInvoiceSettings.Add(new PosEInvoiceSetting
        {
            Id = Guid.NewGuid(), StoreId = store, Enabled = true, Provider = "Viettel",
            ApiBaseUrl = "https://api-vinvoice.viettel.vn", Username = "0101234567", Password = "real-password",
            TemplateCode = "1/001", InvoiceSeries = "C26TAA", InvoiceType = "1", AskAtCheckout = false,
            DefaultIssueAtCheckout = true, TaxMode = "included", DefaultTaxPercent = 8, AppId = "app-1",
            PortalUrl = "https://tracuu.example.vn", PrintQrOnReceipt = false, IsActive = true,
        });
        await db.SaveChangesAsync();
    }

    [Fact]
    public async Task Doi_dia_chi_hddt_khong_nhap_lai_mat_khau_bi_tu_choi()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await SeedEInvoiceAsync(store);

        await using (var db = fx.NewDb())
        {
            var svc = EInvoiceSvc(db);
            var incoming = await svc.GetOrCreateSettingsAsync(store);
            incoming.ApiBaseUrl = "https://attacker.example";
            var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
                svc.SaveSettingsAsync(store, incoming, newPassword: null));
            Assert.Equal(PosEInvoiceService.EndpointNeedsPasswordMessage, ex.Message);
        }
        await using (var db = fx.NewDb())
        {
            var svc = EInvoiceSvc(db);
            var incoming = await svc.GetOrCreateSettingsAsync(store);
            incoming.Provider = "Misa";
            await Assert.ThrowsAsync<InvalidOperationException>(() =>
                svc.SaveSettingsAsync(store, incoming, newPassword: ""));
        }
        await using (var check = fx.NewDb())
        {
            var row = await check.PosEInvoiceSettings.SingleAsync(x => x.StoreId == store);
            Assert.Equal("Viettel", row.Provider);
            Assert.Equal("https://api-vinvoice.viettel.vn", row.ApiBaseUrl);
        }

        // Nhập mật khẩu mới thì đổi được.
        await using (var db = fx.NewDb())
        {
            var svc = EInvoiceSvc(db);
            var incoming = await svc.GetOrCreateSettingsAsync(store);
            incoming.ApiBaseUrl = "https://api-vinvoice2.viettel.vn";
            await svc.SaveSettingsAsync(store, incoming, newPassword: "new-password");
        }
    }

    [Fact]
    public async Task Luu_hddt_thieu_khoa_giu_gia_tri_dang_luu()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await SeedEInvoiceAsync(store);

        await using (var db = fx.NewDb())
        {
            var ctrl = PosPgFixture.As(
                new PosEInvoiceController(db, EInvoiceSvc(db), NullLogger<PosEInvoiceController>.Instance), store);
            ctrl.HttpContext.Request.Method = "PUT";
            ctrl.HttpContext.Request.ContentType = "application/json";
            ctrl.HttpContext.Request.Body = new MemoryStream(Encoding.UTF8.GetBytes("""{"invoiceSeries":"C26TBB"}"""));
            var res = await ctrl.SaveSettings();
            Assert.IsType<OkObjectResult>(res.Result);
        }

        await using (var check = fx.NewDb())
        {
            var row = await check.PosEInvoiceSettings.SingleAsync(x => x.StoreId == store);
            Assert.Equal("C26TBB", row.InvoiceSeries);
            Assert.True(row.Enabled);
            Assert.False(row.AskAtCheckout);
            Assert.True(row.DefaultIssueAtCheckout);
            Assert.False(row.PrintQrOnReceipt);
            Assert.Equal(8, row.DefaultTaxPercent);
            Assert.Equal("app-1", row.AppId);
            Assert.Equal("https://tracuu.example.vn", row.PortalUrl);
            Assert.Equal("real-password", row.Password);
        }
    }

    // ── 3. Lưu máy in không xóa thiết lập app không gửi ─────────────────

    static PosPrintersController.PrinterSaveDto Lan(string name, string host, bool? isDefault = null,
        int? sortOrder = null, bool? isActive = null) =>
        new(name, PosPrinterConnectionType.Lan, "xprinter", "K80", null, null, null, host, 9100, null, 4, true,
            null, null, null, isDefault, sortOrder, isActive, null);

    async Task<Guid> SeedLanPrinterAsync(Guid store, string name, string host, bool isDefault = false,
        bool kitchenCopyAll = false, int cashDrawerPin = 0, int sortOrder = 0, bool isActive = true,
        bool cutPerItem = false)
    {
        var id = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.PosStorePrinters.Add(new PosStorePrinter
        {
            Id = id, StoreId = store, Name = name, ConnectionType = PosPrinterConnectionType.Lan, LanHost = host,
            LanPort = 9100, PaperSize = "K80", IsDefault = isDefault, KitchenCopyAll = kitchenCopyAll,
            CashDrawerPin = cashDrawerPin, SortOrder = sortOrder, IsActive = isActive, CutPerItem = cutPerItem,
            OpenCashDrawer = true, BeepOnPrint = true, CreatedAt = DateTime.UtcNow,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<PosStorePrinter> PrinterRowAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking().SingleAsync(x => x.Id == id);
    }

    [Fact]
    public async Task Sua_may_in_thieu_truong_giu_gia_tri_dang_luu()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var id = await SeedLanPrinterAsync(store, "Bếp", "192.168.1.50", isDefault: true, kitchenCopyAll: true,
            cashDrawerPin: 1, sortOrder: 3, isActive: false, cutPerItem: true);

        await using (var db = fx.NewDb())
        {
            var res = await Printers(db, store).Update(id, Lan("Bếp 2", "192.168.1.50"));
            Assert.IsType<OkObjectResult>(res.Result);
        }

        var row = await PrinterRowAsync(id);
        Assert.Equal("Bếp 2", row.Name);
        Assert.True(row.IsDefault);
        Assert.True(row.KitchenCopyAll);
        Assert.Equal(1, row.CashDrawerPin);
        Assert.Equal(3, row.SortOrder);
        Assert.False(row.IsActive);
        Assert.True(row.CutPerItem);
        Assert.True(row.OpenCashDrawer);
        Assert.True(row.BeepOnPrint);
        await CleanRoutesAsync(store);
    }

    [Fact]
    public async Task Tao_may_in_trung_dia_chi_khong_doi_ten_khong_bo_mac_dinh()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var id = await SeedLanPrinterAsync(store, "Bếp", "192.168.1.60", isDefault: true, sortOrder: 2);

        await using (var db = fx.NewDb())
        {
            var res = await Printers(db, store).Create(Lan("Quầy bar", "192.168.1.60", isDefault: false, sortOrder: 0,
                isActive: true));
            var ok = Assert.IsType<OkObjectResult>(res.Result);
            Assert.Contains("giữ tên «Bếp»", Assert.IsType<AppResponse<object>>(ok.Value).Message);
        }

        var row = await PrinterRowAsync(id);
        Assert.Equal("Bếp", row.Name);
        Assert.True(row.IsDefault);
        Assert.Equal(2, row.SortOrder);
        await using (var check = fx.NewDb())
            Assert.Equal(1, await check.PosStorePrinters.CountAsync(p => p.StoreId == store));
        await CleanRoutesAsync(store);
    }

    // ── 8. Lưu vai trò chỉ đụng máy trong phạm vi ────────────────────────

    async Task AddRouteAsync(Guid store, Guid printer, PosPrintDocumentType type)
    {
        await using var db = fx.NewDb();
        db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
        {
            Id = Guid.NewGuid(), StoreId = store, PrinterId = printer, DocumentType = type, DefaultCopies = 1,
            IsActive = true, CreatedAt = DateTime.UtcNow,
        });
        await db.SaveChangesAsync();
    }

    async Task<List<(Guid PrinterId, PosPrintDocumentType Type)>> LiveRoutesAsync(Guid store)
    {
        await using var db = fx.NewDb();
        return (await db.PosPrinterDocumentRoutes.IgnoreQueryFilters().AsNoTracking()
                .Where(r => r.StoreId == store && r.Deleted == null && r.IsActive)
                .Select(r => new { r.PrinterId, r.DocumentType })
                .ToListAsync())
            .Select(r => (r.PrinterId, r.DocumentType)).ToList();
    }

    [Fact]
    public async Task Luu_vai_tro_khong_xoa_vai_tro_may_ngoai_pham_vi()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var cashier = await SeedLanPrinterAsync(store, "Quầy", "192.168.1.70", isDefault: true);
        var kitchen = await SeedLanPrinterAsync(store, "Bếp", "192.168.1.71");
        // Máy nội bộ của thiết bị khác đăng ký SAU khi màn vai trò tải.
        Guid other;
        await using (var db = fx.NewDb())
        {
            var res = await Printers(db, store).UpsertDeviceLocal(new PosPrintersController.DeviceLocalPrinterUpsertDto(
                null, "dev-other", "Máy in Sunmi (máy này)", PosPrinterConnectionType.Sunmi, "sunmi", "K58", null,
                null, null, null, 9100, null, 5, true, false, true, false, true, ["KitchenSlip"], false));
            var ok = Assert.IsType<OkObjectResult>(res.Result);
            other = Assert.IsType<PosPrintersController.PrinterDto>(Assert.IsType<AppResponse<object>>(ok.Value).Data).Id;
        }
        await AddRouteAsync(store, cashier, PosPrintDocumentType.SaleInvoice);
        await AddRouteAsync(store, kitchen, PosPrintDocumentType.KitchenSlip);

        // Màn chỉ biết Quầy + Bếp; bỏ tick Báo bếp của máy Bếp.
        await using (var db = fx.NewDb())
        {
            var res = await Printers(db, store).SaveRoutes(new PosPrintersController.RoutesBulkDto(
                [new("SaleInvoice", cashier, 1)], [cashier, kitchen]));
            Assert.IsType<OkObjectResult>(res.Result);
        }

        var live = await LiveRoutesAsync(store);
        Assert.Contains((cashier, PosPrintDocumentType.SaleInvoice), live);
        Assert.DoesNotContain((kitchen, PosPrintDocumentType.KitchenSlip), live); // bỏ tick vẫn gỡ
        Assert.Contains((other, PosPrintDocumentType.KitchenSlip), live);          // máy ngoài màn giữ nguyên

        // App cũ không gửi printerIds: vẫn không đụng máy nội bộ của thiết bị khác.
        await using (var db = fx.NewDb())
            await Printers(db, store).SaveRoutes(new PosPrintersController.RoutesBulkDto(
                [new("SaleInvoice", cashier, 1)]));
        Assert.Contains((other, PosPrintDocumentType.KitchenSlip), await LiveRoutesAsync(store));

        await CleanRoutesAsync(store);
    }

    /// <summary>
    /// CSDL test dùng chung — PosPrinterRoleConflictTests dựng lại chỉ mục duy nhất đời cũ (StoreId, DocumentType);
    /// hai máy cùng một vai trò trong một cửa hàng ở test này sẽ làm lệnh tạo chỉ mục đó lỗi → dọn sau mỗi test.
    /// </summary>
    async Task CleanRoutesAsync(Guid store)
    {
        await using var db = fx.NewDb();
        await db.PosPrinterDocumentRoutes.IgnoreQueryFilters().Where(r => r.StoreId == store).ExecuteDeleteAsync();
    }

    // ── 9 + 11. Máy in tích hợp theo thiết bị ───────────────────────────

    static PosPrintersController.PrinterSaveDto Sunmi(string device) =>
        new("Máy in Sunmi (máy này)", PosPrinterConnectionType.Sunmi, "sunmi", "K58", "utf8", null, null, null, 9100,
            null, 4, true, null, null, null, false, 0, true, null, OwnerDeviceId: device);

    [Fact]
    public async Task May_in_sunmi_hai_thiet_bi_khong_gop()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        await using (var db = fx.NewDb())
            Assert.IsType<OkObjectResult>((await Printers(db, store).Create(Sunmi("dev-a"))).Result);
        await using (var db = fx.NewDb())
            Assert.IsType<OkObjectResult>((await Printers(db, store).Create(Sunmi("dev-b"))).Result);
        // Cùng thiết bị → gộp.
        await using (var db = fx.NewDb())
            Assert.IsType<OkObjectResult>((await Printers(db, store).Create(Sunmi("dev-a"))).Result);

        List<string?> owners;
        await using (var check = fx.NewDb())
            owners = await check.PosStorePrinters
                .Where(p => p.StoreId == store && p.ConnectionType == PosPrinterConnectionType.Sunmi)
                .Select(p => p.OwnerDeviceId).ToListAsync();
        Assert.Equal(2, owners.Count);
        Assert.Contains("dev-a", owners);
        Assert.Contains("dev-b", owners);
        await CleanRoutesAsync(store);
    }

    [Fact]
    public async Task May_noi_bo_gui_id_cua_thiet_bi_khac_thi_tao_ban_moi()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        PosPrintersController.DeviceLocalPrinterUpsertDto Dto(Guid? id, string device) =>
            new(id, device, "Máy in Sunmi (máy này)", PosPrinterConnectionType.Sunmi, "sunmi", "K58", null, null,
                null, null, 9100, null, 5, true, false, true, false, true, ["SaleInvoice"], false);

        Guid a;
        await using (var db = fx.NewDb())
        {
            var ok = Assert.IsType<OkObjectResult>((await Printers(db, store).UpsertDeviceLocal(Dto(null, "dev-a"))).Result);
            a = Assert.IsType<PosPrintersController.PrinterDto>(Assert.IsType<AppResponse<object>>(ok.Value).Data).Id;
        }
        Guid b;
        await using (var db = fx.NewDb())
        {
            var ok = Assert.IsType<OkObjectResult>((await Printers(db, store).UpsertDeviceLocal(Dto(a, "dev-b"))).Result);
            b = Assert.IsType<PosPrintersController.PrinterDto>(Assert.IsType<AppResponse<object>>(ok.Value).Data).Id;
        }

        Assert.NotEqual(a, b);
        Assert.Equal("dev-a", (await PrinterRowAsync(a)).OwnerDeviceId);
        Assert.Equal("dev-b", (await PrinterRowAsync(b)).OwnerDeviceId);
        await CleanRoutesAsync(store);
    }

    // ── 10. Lệnh in tới máy đã xóa → máy mặc định ───────────────────────

    [Fact]
    public async Task Lenh_in_toi_may_da_xoa_chuyen_ve_may_mac_dinh()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var kitchen = await SeedLanPrinterAsync(store, "Bếp", "192.168.1.80", isDefault: true);
        await AddRouteAsync(store, kitchen, PosPrintDocumentType.KitchenSlip);
        var deleted = await SeedLanPrinterAsync(store, "Bếp cũ", "192.168.1.81");
        await using (var db = fx.NewDb())
            await db.PosStorePrinters.Where(p => p.Id == deleted)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.Deleted, DateTime.UtcNow));

        await using var db2 = fx.NewDb();
        var dispatch = new PosPrintDispatchService(db2, new NullHub(), NullLogger<PosPrintDispatchService>.Instance);
        var job = await dispatch.EnqueueJobAsync(new EnqueuePrintJobRequest(
            store, PosPrintDocumentType.KitchenSlip, PosPrintPayloadFormat.EscPosBase64, Convert.ToBase64String(Encoding.UTF8.GetBytes("BEP\nPho bo x1")), 1,
            "HD0001", null, null, "test", PrinterIdOverride: deleted));
        Assert.Equal(kitchen, job.PrinterId);
        await CleanRoutesAsync(store);
    }
}
