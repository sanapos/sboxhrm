using System.Security.Claims;
using System.Text.Encodings.Web;
using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Nhóm báo cáo B — rủi ro / mạng / chi nhánh / BOSS: tồn chi nhánh cùng định nghĩa báo cáo Tồn kho, khung số liệu mạng
/// gửi lại ghi đè thật (DbContext NoTracking), báo cáo rủi ro lọc chi nhánh, BOSS bấm cột giờ không mất đơn ngày đông.
/// Chạy InMemory (như BranchReportTests) với NoTracking như production.
/// </summary>
public class PosRepB_RiskNetworkBranchTests
{
    static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    readonly Guid _store = Guid.NewGuid(), _hq = Guid.NewGuid(), _a = Guid.NewGuid();
    readonly BranchContext _branchCtx;
    readonly ServiceProvider _sp;
    readonly ZKTecoDbContext _db;

    public PosRepB_RiskNetworkBranchTests()
    {
        _branchCtx = new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = _hq, CurrentBranchId = _hq };
        var services = new ServiceCollection();
        var dbName = Guid.NewGuid().ToString();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(dbName)
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        services.AddSingleton<IBranchContext>(_branchCtx);
        _sp = services.BuildServiceProvider();
        _db = _sp.CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();
    }

    ControllerContext Http() => new()
    {
        HttpContext = new DefaultHttpContext
        {
            RequestServices = _sp,
            User = new ClaimsPrincipal(new ClaimsIdentity([
                new Claim("id", Guid.NewGuid().ToString()),
                new Claim(ClaimTypes.Role, "Admin"),
                new Claim(ClaimTypeNames.StoreId, _store.ToString()),
            ], "test")),
        },
    };

    static JsonElement Root(object? value) =>
        JsonDocument.Parse(JsonSerializer.Serialize(value, Json)).RootElement;

    PosProduct P(string code, PosProductType type, decimal onHand, decimal cost, bool active = true) => new()
    {
        Id = Guid.NewGuid(), StoreId = _store, ProductCode = code, Name = code, ProductType = type,
        OnHandQty = onHand, CostPrice = cost, IsActive = active,
    };

    [Fact]
    public async Task Gia_tri_ton_chi_nhanh_gom_NVL_va_gia_von_bien_the_nhu_bao_cao_ton_kho()
    {
        _db.Branches.AddRange(
            new Branch { Id = _hq, StoreId = _store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
            new Branch { Id = _a, StoreId = _store, Code = "A", Name = "Chi nhánh A", IsActive = true });
        var goods = P("G", PosProductType.Goods, 5, 10);              // 50
        var material = P("M", PosProductType.Material, 100, 2);       // 200 — trước đây bị bỏ (chỉ «Hàng hóa»)
        var service = P("S", PosProductType.Service, 9, 1000);        // dịch vụ: không có tồn
        var inactive = P("X", PosProductType.Goods, 7, 1000, active: false); // ngừng kinh doanh: như báo cáo Tồn kho
        var colored = P("V", PosProductType.Goods, 3, 0);             // giá vốn theo từng biến thể: 1×30 + 2×50
        _db.PosProducts.AddRange(goods, material, service, inactive, colored);
        _db.PosProductVariants.AddRange(
            new PosProductVariant
            {
                Id = Guid.NewGuid(), StoreId = _store, ProductId = colored.Id, Name = "Đỏ", SkuCode = "V-D",
                AttributeJson = "{\"Màu\":\"Đỏ\"}", OnHandQty = 1, CostPrice = 30, IsActive = true,
            },
            new PosProductVariant
            {
                Id = Guid.NewGuid(), StoreId = _store, ProductId = colored.Id, Name = "Xanh", SkuCode = "V-X",
                AttributeJson = "{\"Màu\":\"Xanh\"}", OnHandQty = 2, CostPrice = 50, IsActive = true,
            });
        await _db.SaveChangesAsync();

        var ctl = new BranchOperationsController(_db, _branchCtx) { ControllerContext = Http() };
        var res = await ctl.Compare(new DateTime(2026, 10, 1), new DateTime(2026, 10, 1));
        var root = Root(Assert.IsType<OkObjectResult>(res.Result).Value);
        Assert.True(root.GetProperty("isSuccess").GetBoolean(), root.ToString());
        var rows = root.GetProperty("data").GetProperty("branches").EnumerateArray()
            .ToDictionary(r => r.GetProperty("code").GetString()!);
        Assert.Equal(380m, rows["HQ"].GetProperty("stockValue").GetDecimal());
        Assert.Equal(0m, rows["A"].GetProperty("stockValue").GetDecimal());

        // Danh sách «Giá trị tồn kho» của chi nhánh cộng lại đúng số trên ô.
        var drill = Root(Assert.IsType<OkObjectResult>((await ctl.DrillStock(_hq)).Result).Value);
        Assert.Equal(380m, drill.GetProperty("data").GetProperty("total").GetDecimal());
        Assert.Equal(3, drill.GetProperty("data").GetProperty("count").GetInt32());
    }

    [Fact]
    public async Task Khung_so_lieu_mang_gui_lai_ghi_de_that()
    {
        var ctl = new PosNetworkController(_db, NullLogger<PosNetworkController>.Instance) { ControllerContext = Http() };
        var bucket = DateTime.UtcNow.AddMinutes(-20);
        PosNetworkController.SamplesDto Dto(int errors) => new()
        {
            DeviceId = "may-1", DeviceName = "Quầy",
            Samples = [new PosNetworkController.SampleDto { BucketStart = bucket, ApiCalls = 50, ApiErrors = errors, PingSent = 10 }],
        };
        Assert.IsType<OkObjectResult>((await ctl.PostSamples(Dto(1), default)).Result);
        _db.ChangeTracker.Clear();
        // Máy gửi lại cùng khung (bù số liệu sau khi mất mạng) — phải ghi đè, không nhân đôi.
        Assert.IsType<OkObjectResult>((await ctl.PostSamples(Dto(7), default)).Result);
        _db.ChangeTracker.Clear();

        var rows = await _db.PosNetworkSamples.AsNoTracking().Where(x => x.StoreId == _store).ToListAsync();
        Assert.Single(rows);
        Assert.Equal(7, rows[0].ApiErrors);
    }

    [Fact]
    public async Task Bao_cao_rui_ro_chi_lay_chi_nhanh_dang_xem()
    {
        var at = DateTime.UtcNow.AddHours(-1);
        PosSaleOrder O(Guid? branch, string no) => new()
        {
            Id = Guid.NewGuid(), StoreId = _store, BranchId = branch, OrderNo = no, IsActive = true,
            Status = PosSaleOrderStatus.Completed, SaleDate = at, CreatedAt = at,
            // Giảm tay 100k / 300k tiền hàng → dấu hiệu «Giảm giá tay lớn».
            SubTotal = 300_000, Discount = 100_000, Total = 200_000, PaymentMethod = "Chuyển khoản",
        };
        _db.PosSaleOrders.AddRange(O(_hq, "HD-HQ"), O(_a, "HD-A"), O(null, "HD-CU"));
        await _db.SaveChangesAsync();

        _branchCtx.FilterBranchId = _a;
        var ctl = new PosRiskController(_db) { ControllerContext = Http() };
        var res = await ctl.Get(null, null, default);
        var root = Root(Assert.IsType<OkObjectResult>(res.Result).Value);
        var data = root.GetProperty("data");
        var orderNos = data.GetProperty("orders").EnumerateArray().Select(o => o.GetProperty("orderNo").GetString()).ToList();
        Assert.Equal(new[] { "HD-A" }, orderNos);
        Assert.Equal(1, data.GetProperty("summary").GetProperty("ordersChecked").GetInt32());

        // Trụ sở: gồm cả đơn chưa gắn chi nhánh (dữ liệu cũ).
        _branchCtx.FilterBranchId = _hq;
        var hqRoot = Root(Assert.IsType<OkObjectResult>((await ctl.Get(null, null, default)).Result).Value);
        var hqNos = hqRoot.GetProperty("data").GetProperty("orders").EnumerateArray()
            .Select(o => o.GetProperty("orderNo").GetString()).OrderBy(x => x).ToList();
        Assert.Equal(new[] { "HD-CU", "HD-HQ" }, hqNos);
    }

    [Fact]
    public async Task Boss_bam_cot_gio_ngay_dong_khong_mat_don()
    {
        // Ngày kinh doanh hôm nay (giờ cắt 0h): 2.100 đơn lúc 23h VN (mới nhất) + 2 đơn lúc 0h VN (cũ nhất).
        // Trước đây lấy 2.000 đơn mới nhất rồi mới lọc giờ → cột 0h ra 0 đơn.
        var bizToday = VnTimeHelper.ResolveBusinessDate(VnTimeHelper.NowVn(), 0);
        var dayStartUtc = DateTime.SpecifyKind(bizToday.AddHours(-7), DateTimeKind.Utc);
        PosSaleOrder O(DateTime saleUtc, decimal total) => new()
        {
            Id = Guid.NewGuid(), StoreId = _store, OrderNo = Guid.NewGuid().ToString("N")[..8], IsActive = true,
            Status = PosSaleOrderStatus.Completed, SaleDate = saleUtc, CreatedAt = saleUtc, Total = total, PaidAmount = total,
        };
        _db.PosSaleOrders.AddRange(Enumerable.Range(0, 2100).Select(i => O(dayStartUtc.AddHours(23).AddSeconds(i), 10_000)));
        _db.PosSaleOrders.AddRange(O(dayStartUtc.AddMinutes(5), 70_000), O(dayStartUtc.AddMinutes(50), 30_000));
        await _db.SaveChangesAsync();
        _branchCtx.StoreUsesBranches = false;

        var ctl = new PosReportsController(_db, null!) { ControllerContext = Http() };
        var early = Root(Assert.IsType<OkObjectResult>((await ctl.GetBossOrders(0, null, default)).Result).Value)
            .GetProperty("data");
        Assert.Equal(2, early.GetProperty("count").GetInt32());
        Assert.Equal(100_000m, early.GetProperty("total").GetDecimal());

        // Cột đông: số đơn / tổng tiền của MỌI đơn trong giờ (khớp cột biểu đồ), danh sách tối đa 300.
        var late = Root(Assert.IsType<OkObjectResult>((await ctl.GetBossOrders(23, null, default)).Result).Value)
            .GetProperty("data");
        Assert.Equal(2100, late.GetProperty("count").GetInt32());
        Assert.Equal(21_000_000m, late.GetProperty("total").GetDecimal());
        Assert.Equal(300, late.GetProperty("items").GetArrayLength());
        Assert.True(late.GetProperty("truncated").GetBoolean());
    }
}
