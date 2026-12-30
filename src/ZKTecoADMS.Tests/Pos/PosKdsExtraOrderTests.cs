using System.Data.Common;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Khách gọi thêm đúng món mà phần trước bếp đã làm xong, đang chờ mang ra (bước «Ra món»). Trước đây dòng món giữ nguyên
/// «chờ mang ra»: trạm bếp không thấy phần gọi thêm, màn Ra món hiện đủ 2 phần, bấm «Đã mang ra» thì đóng luôn phần chưa
/// ai làm. Giờ hai phần tính riêng: phần gọi thêm vào hàng chờ của bếp, phần đã xong vẫn chờ mang ra.
/// </summary>
public class KdsExtraOrderTests
{
    const string Queued = PosKitchenKdsHelper.Queued;
    const string Cooking = PosKitchenKdsHelper.Cooking;
    const string Ready = PosKitchenKdsHelper.Ready;
    const string Done = PosKitchenKdsHelper.Done;

    static PosSaleOrderLine Line(decimal sent, decimal cooked = 0, decimal done = 0, string status = Queued) => new()
    {
        Id = Guid.NewGuid(), Qty = sent, KitchenSentQty = sent, KitchenCookedQty = cooked, KitchenDoneQty = done,
        KitchenPrepStatus = status,
    };

    static void SendMore(PosSaleOrderLine line, decimal more)
    {
        var before = line.KitchenSentQty;
        line.Qty += more;
        line.KitchenSentQty = line.Qty;
        PosKitchenKdsHelper.OnSent(line, before);
    }

    /// <summary>(còn phải làm, chờ mang ra, đã mang ra, trạng thái).</summary>
    static (decimal Cook, decimal Wait, decimal Out, string Status) Of(PosSaleOrderLine l) =>
        (PosKitchenKdsHelper.CookQty(l), PosKitchenKdsHelper.CookedQty(l) - l.KitchenDoneQty, l.KitchenDoneQty, l.KitchenPrepStatus);

    [Fact]
    public void Phan_goi_them_vao_hang_cho_cua_bep_phan_da_xong_van_cho_mang_ra()
    {
        var line = Line(1);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 1);
        Assert.Equal((0m, 1m, 0m, Ready), Of(line));

        SendMore(line, 1);
        Assert.Equal((1m, 1m, 0m, Queued), Of(line));

        // Người mang món bấm «Đã mang ra» phần đang thấy (1): phần gọi thêm vẫn nằm ở bếp.
        PosKitchenKdsHelper.ApplyStatus(line, Done, 1);
        Assert.Equal((1m, 0m, 1m, Queued), Of(line));

        // Bếp làm xong phần gọi thêm → báo phục vụ đúng 1 phần, chờ mang ra 1.
        var before = PosKitchenKdsHelper.CookedQty(line);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 2);
        Assert.Equal(1m, PosKitchenKdsHelper.NewlyCookedQty(line, before));
        Assert.Equal((0m, 1m, 1m, Ready), Of(line));
        PosKitchenKdsHelper.ApplyStatus(line, Done, 2);
        Assert.Equal((0m, 0m, 2m, Done), Of(line));
    }

    [Fact]
    public void Bep_lam_xong_phan_goi_them_truoc_khi_phan_dau_duoc_mang_ra()
    {
        var line = Line(1);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 1);
        SendMore(line, 1);
        var before = PosKitchenKdsHelper.CookedQty(line);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 2);
        Assert.Equal(1m, PosKitchenKdsHelper.NewlyCookedQty(line, before));
        Assert.Equal((0m, 2m, 0m, Ready), Of(line));

        // Màn Ra món chưa kịp tải lại (đang hiện 1 phần): chỉ đóng 1, phần kia vẫn chờ mang ra chứ không quay về bếp.
        PosKitchenKdsHelper.ApplyStatus(line, Done, 1);
        Assert.Equal((0m, 1m, 1m, Ready), Of(line));
    }

    [Fact]
    public void Mang_ra_phan_da_xong_khong_dung_vao_phan_bep_dang_lam()
    {
        var line = Line(2, cooked: 1);
        PosKitchenKdsHelper.ApplyStatus(line, Cooking);
        Assert.Equal((1m, 1m, 0m, Cooking), Of(line));
        PosKitchenKdsHelper.ApplyStatus(line, Done, 1);
        Assert.Equal((1m, 0m, 1m, Cooking), Of(line));
    }

    [Fact]
    public void Khach_goi_them_trong_luc_bep_bam_lam_xong_thi_chi_xong_phan_bep_da_thay()
    {
        var line = Line(3);
        var before = PosKitchenKdsHelper.CookedQty(line);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 2);
        Assert.Equal((1m, 2m, 0m, Queued), Of(line));
        Assert.Equal(2m, PosKitchenKdsHelper.NewlyCookedQty(line, before));
    }

    [Fact]
    public void Goi_lai_mon_bam_nham_chi_tra_ve_bep_phan_vua_bam()
    {
        var line = Line(2, cooked: 1);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 2);
        PosKitchenKdsHelper.ApplyStatus(line, Cooking, keepCookedQty: 1);
        Assert.Equal((1m, 1m, 0m, Cooking), Of(line));

        // Khách gọi thêm đúng lúc đó: phần vừa bấm nhầm + phần mới đều về bếp.
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 2);
        SendMore(line, 1);
        PosKitchenKdsHelper.ApplyStatus(line, Cooking, keepCookedQty: 1);
        Assert.Equal((2m, 1m, 0m, Cooking), Of(line));

        // Đã lỡ mang ra rồi mới gọi lại: vẫn trả đủ số phần vừa bấm về bếp.
        PosKitchenKdsHelper.ApplyStatus(line, Done, 3);
        PosKitchenKdsHelper.ApplyStatus(line, Cooking, keepCookedQty: 2);
        Assert.Equal((1m, 0m, 2m, Cooking), Of(line));

        // App cũ không gửi số giữ lại: làm lại mọi phần chưa mang ra, không mất phần nào.
        var old = Line(2, cooked: 1);
        PosKitchenKdsHelper.ApplyStatus(old, Ready, 2);
        PosKitchenKdsHelper.ApplyStatus(old, Cooking);
        Assert.Equal((2m, 0m, 0m, Cooking), Of(old));
    }

    [Fact]
    public void Tram_khong_dung_buoc_ra_mon_bam_xong_phan_dang_lam_thi_phan_cho_mang_ra_con_nguyen()
    {
        var line = Line(2, cooked: 1);
        PosKitchenKdsHelper.ApplyStatus(line, Done, 2, cookOnly: true);
        Assert.Equal((0m, 1m, 1m, Ready), Of(line));
        // Mất mạng gửi lại lần hai: không đóng thêm.
        PosKitchenKdsHelper.ApplyStatus(line, Done, 2, cookOnly: true);
        Assert.Equal((0m, 1m, 1m, Ready), Of(line));
        // Bấm xong cả vé: đóng hết.
        PosKitchenKdsHelper.ApplyStatus(line, Done, 2);
        Assert.Equal((0m, 0m, 2m, Done), Of(line));
    }

    [Fact]
    public void Bam_lam_xong_mon_da_mang_ra_thi_khong_mo_lai_ve()
    {
        // Trạm khác còn màn cũ bấm «Làm xong» món đã mang ra: trước đây vé hiện lại với số lượng 0,001.
        var line = Line(2, cooked: 2, done: 2, status: Done);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 2);
        Assert.Equal((0m, 0m, 2m, Done), Of(line));
    }

    [Fact]
    public void Dong_cu_chua_co_so_phan_da_lam_xong_van_tinh_dung()
    {
        // Món «Làm xong» từ trước khi nâng cấp: cột mới = 0.
        var line = Line(1, status: Ready);
        Assert.Equal(1m, PosKitchenKdsHelper.CookedQty(line));
        SendMore(line, 1);
        Assert.Equal((1m, 1m, 0m, Queued), Of(line));

        // Đã mang ra 2, khách gọi thêm 1.
        var served = Line(2, done: 2, status: Done);
        SendMore(served, 1);
        Assert.Equal((1m, 0m, 2m, Queued), Of(served));

        // Bản máy chủ cũ vừa gọi lại món (trạng thái về chờ, cột mới còn số cũ) → bếp vẫn phải thấy món.
        var recalled = Line(2, cooked: 2, status: Queued);
        Assert.Equal(2m, PosKitchenKdsHelper.CookQty(recalled));
    }

    [Fact]
    public void In_phieu_bep_hong_tra_mon_ve_chua_bao_thi_bot_phan_chua_lam()
    {
        var line = Line(2, cooked: 1);
        PosKitchenKdsHelper.TakeSent(line, 1);
        Assert.Equal((0m, 1m, 0m, Ready), Of(line));
        PosKitchenKdsHelper.TakeSent(line, 1);
        Assert.Equal((0m, 0m, 0m, PosKitchenKdsHelper.None), Of(line));
        Assert.Equal(0m, line.KitchenSentQty);
    }

    [Fact]
    public void Tach_bill_chia_dung_phan_dang_cho_mang_ra()
    {
        // SL 4: đã mang ra 1, chờ mang ra 1, bếp đang làm 2. Tách 2 sang bill khác.
        var from = Line(4, cooked: 2, done: 1, status: Cooking);
        var to = new PosSaleOrderLine { Id = Guid.NewGuid(), Qty = 2 };
        PosKitchenKdsHelper.MoveSent(from, to, 2);
        Assert.Equal((0m, 1m, 1m, Ready), Of(to));
        Assert.Equal((2m, 0m, 0m, Cooking), Of(from));
        Assert.Equal((2m, 2m), (to.KitchenSentQty, from.KitchenSentQty));
    }

    [Fact]
    public void Them_topping_vao_mon_dang_cho_mang_ra_thi_mon_quay_ve_bep()
    {
        var line = Line(1);
        PosKitchenKdsHelper.ApplyStatus(line, Ready, 1);
        PosKitchenKdsHelper.OnAddOn(line);
        Assert.Equal((1m, 0m, 0m, Queued), Of(line));

        // Đang làm 1, chờ mang ra 1, đã mang ra 1: phần chờ quay về bếp, phần đã ra thì thôi.
        var mixed = Line(3, cooked: 2, done: 1, status: Cooking);
        PosKitchenKdsHelper.OnAddOn(mixed);
        Assert.Equal((2m, 0m, 1m, Cooking), Of(mixed));
    }
}

/// <summary>Cùng tình huống, đi qua controller + PostgreSQL như máy thật.</summary>
[Collection("pos-pg")]
public class PosKdsExtraOrderTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Me = "dev-me";

    record Tbl(Guid Store, Guid Product, Guid Resource, Guid Session, Guid Order, Guid Line);

    static PosKdsController Kds(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosKdsController(db, null!, null!), store);

    /// <summary>Bàn có khách, 1 phần Lẩu đã báo bếp và bếp đã bấm «Làm xong» (chờ mang ra).</summary>
    async Task<Tbl> ReadyAsync()
    {
        var store = await Fx.NewStoreAsync();
        var product = (await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 100, 20000, 50000)).Id;
        Guid area = Guid.NewGuid(), table = Guid.NewGuid(), session = Guid.NewGuid(), order = Guid.NewGuid(), line = Guid.NewGuid();
        var now = DateTime.UtcNow;
        await using (var db = Fx.NewDb())
        {
            db.PosStoreSellSettings.Add(new PosStoreSellSettings
            {
                Id = Guid.NewGuid(), StoreId = store, IsActive = true, SellProfile = PosSellProfile.Restaurant,
            });
            db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1" });
            db.PosServiceResources.Add(new PosServiceResource
            {
                Id = table, StoreId = store, AreaId = area, Code = "B1", Name = "B1", IsActive = true,
            });
            db.PosResourceSessions.Add(new PosResourceSession
            {
                Id = session, StoreId = store, ResourceId = table, StartedAt = now.AddMinutes(-30),
                Status = PosResourceSessionStatus.Open, GuestCount = 2, IsActive = true,
            });
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = order, StoreId = store, OrderNo = "HD" + order.ToString("N")[..8], Status = PosSaleOrderStatus.Draft,
                SubTotal = 50000, Total = 50000, ServiceResourceId = table, ResourceSessionId = session,
                LockVersion = 1, IsActive = true,
                Lines = [new PosSaleOrderLine
                {
                    Id = line, StoreId = store, ProductId = product, ProductName = "Lẩu", Qty = 1,
                    UnitPrice = 50000, LineTotal = 50000, KitchenSentQty = 1, KitchenRound = 1,
                    KitchenSentAt = now.AddMinutes(-20), KitchenPrepStatus = "queued",
                }],
            });
            await db.SaveChangesAsync();
            await db.PosResourceSessions.Where(s => s.Id == session)
                .ExecuteUpdateAsync(x => x.SetProperty(s => s.SaleOrderId, order));
        }
        var t = new Tbl(store, product, table, session, order, line);
        await PrepAsync(t, "ready", 1);
        return t;
    }

    async Task PrepAsync(Tbl t, string status, decimal? seen, decimal? keep = null)
    {
        await using var db = Fx.NewDb();
        var r = await Kds(db, t.Store).PrepLine(t.Line, new PosKdsController.PrepDto
        {
            Status = status, SeenSentQty = seen, KeepCookedQty = keep,
        });
        Assert.IsType<OkObjectResult>(r.Result);
    }

    async Task<PosSaleOrderLine> LineAsync(Guid order, Guid product)
    {
        await using var db = Fx.NewDb();
        return await db.PosSaleOrderLines.SingleAsync(l => l.SaleOrderId == order && l.ProductId == product && l.Deleted == null);
    }

    async Task SaveCartAsync(Tbl t, decimal qty, decimal? kitchenSent = null, Guid? extraProduct = null)
    {
        await using var db = Fx.NewDb();
        List<PosSalesController.SaleLineDto> lines =
            [new PosSalesController.SaleLineDto(t.Product, qty, null, 50000, null, KitchenSentQty: kitchenSent)];
        if (extraProduct is Guid p) lines.Add(new PosSalesController.SaleLineDto(p, 1, null, 10000, null));
        Data(await Sales(db, t.Store).UpdateSale(t.Order, new PosSalesController.UpdateSaleDto(
            [.. lines], 0, 0, "Tiền mặt", null, null, null,
            ServiceResourceId: t.Resource, ResourceSessionId: t.Session, DeviceId: Me)));
    }

    async Task KitchenSendAsync(Tbl t)
    {
        await using var db = Fx.NewDb();
        var r = await PosPgFixture.As(new PosSellIndustryController(db, null!, null!, null!), t.Store).KitchenSend(t.Session,
            new PosSellIndustryController.KitchenSendDto(DeviceId: Me, RequestId: Guid.NewGuid().ToString("N")));
        Assert.IsType<OkObjectResult>(r.Result);
    }

    /// <summary>Món trên bảng bếp của đơn: (trạng thái, SL, số đã báo, phần).</summary>
    async Task<List<(string? Status, decimal Qty, decimal Sent, string? Part)>> BoardAsync(Guid store, Guid order)
    {
        await using var db = Fx.NewDb();
        var r = await Kds(db, store).Tickets();
        var data = JsonSerializer.SerializeToElement(((AppResponse<object>)((OkObjectResult)r.Result!).Value!).Data);
        return
        [
            .. data.GetProperty("tickets").EnumerateArray()
                .Where(x => x.GetProperty("orderId").GetGuid() == order)
                .SelectMany(x => x.GetProperty("items").EnumerateArray())
                .Select(i => (i.GetProperty("status").GetString(), i.GetProperty("qty").GetDecimal(),
                    i.GetProperty("sentQty").GetDecimal(), i.GetProperty("part").GetString())),
        ];
    }

    /// <summary>Phiếu bếp in giấy và tem có ghi chú đơn từ trước, màn bếp thì không: bếp không thấy «ít đá».</summary>
    [Theory]
    [InlineData("Ít đá 50%", "Ít đá 50%")]
    [InlineData("Ít đá · Cọc đã thu: 100.000 đ", "Ít đá")]
    [InlineData("Tách từ HD001", null)]
    [InlineData(null, null)]
    public async Task Man_bep_co_ghi_chu_don_va_bo_cau_he_thong_tu_ghi(string? note, string? shown)
    {
        var t = await ReadyAsync();
        await using var db = Fx.NewDb();
        await db.PosSaleOrders.Where(o => o.Id == t.Order).ExecuteUpdateAsync(x => x.SetProperty(o => o.Note, note));
        var r = await Kds(db, t.Store).Tickets();
        var data = JsonSerializer.SerializeToElement(((AppResponse<object>)((OkObjectResult)r.Result!).Value!).Data);
        var ticket = data.GetProperty("tickets").EnumerateArray().Single(x => x.GetProperty("orderId").GetGuid() == t.Order);
        Assert.Equal(shown, ticket.GetProperty("orderNote").GetString());
    }

    [Fact]
    public async Task Goi_them_mon_dang_cho_mang_ra_thi_bep_thay_phan_moi_va_mang_ra_khong_dong_phan_moi()
    {
        if (NoDb) return;
        var t = await ReadyAsync();
        Assert.Equal([("ready", 1m, 1m, null)], await BoardAsync(t.Store, t.Order));

        await SaveCartAsync(t, 2);
        await KitchenSendAsync(t);
        // Phần phải làm đứng trước, phần chờ mang ra đứng sau (app cũ lấy «số đã thấy» của món đứng sau).
        Assert.Equal([("queued", 1m, 2m, null), ("ready", 1m, 1m, "ready")], await BoardAsync(t.Store, t.Order));

        await PrepAsync(t, "done", 1);
        Assert.Equal([("queued", 1m, 2m, null)], await BoardAsync(t.Store, t.Order));

        await PrepAsync(t, "ready", 2);
        Assert.Equal([("ready", 1m, 2m, null)], await BoardAsync(t.Store, t.Order));
        await PrepAsync(t, "done", 2);
        Assert.Empty(await BoardAsync(t.Store, t.Order));
    }

    [Fact]
    public async Task May_ban_tu_in_phieu_bep_roi_luu_gio_thi_phan_goi_them_cung_len_man_bep()
    {
        if (NoDb) return;
        var t = await ReadyAsync();
        // Máy bán tự in phiếu bếp: giỏ lưu lên đã mang số «đã báo» = 2, không qua lệnh báo bếp của máy chủ.
        await SaveCartAsync(t, 2, kitchenSent: 2);
        Assert.Equal([("queued", 1m, 2m, null), ("ready", 1m, 1m, "ready")], await BoardAsync(t.Store, t.Order));
    }

    [Fact]
    public async Task Tu_luu_gio_khong_lam_mat_phan_dang_cho_mang_ra()
    {
        if (NoDb) return;
        var t = await ReadyAsync();
        await SaveCartAsync(t, 2);
        await KitchenSendAsync(t);
        await PrepAsync(t, "cooking", null);
        var com = (await Fx.AddProductAsync(t.Store, "Cơm", PosProductType.Goods, 100, 4000, 10000)).Id;

        await SaveCartAsync(t, 2, kitchenSent: 2, extraProduct: com);

        Assert.Equal([("cooking", 1m, 2m, null), ("ready", 1m, 1m, "ready")], await BoardAsync(t.Store, t.Order));
    }

    [Fact]
    public async Task Tu_luu_gio_giu_moc_bep_xong_mon_goi_them_thi_xoa_moc()
    {
        if (NoDb) return;
        var t = await ReadyAsync();
        var doneAt = (await LineAsync(t.Order, t.Product)).KitchenDoneAt;
        Assert.NotNull(doneAt);
        var com = (await Fx.AddProductAsync(t.Store, "Cơm", PosProductType.Goods, 100, 4000, 10000)).Id;

        // Chọn thêm món khác: món đã xong giữ mốc, không mất khỏi ngăn «Đã xong» / số liệu thời gian chế biến.
        await SaveCartAsync(t, 1, kitchenSent: 1, extraProduct: com);
        Assert.Equal(doneAt, (await LineAsync(t.Order, t.Product)).KitchenDoneAt);

        // Gọi thêm đúng món đó: bếp còn phần phải làm nên chưa có mốc xong.
        await SaveCartAsync(t, 2, kitchenSent: 2, extraProduct: com);
        Assert.Null((await LineAsync(t.Order, t.Product)).KitchenDoneAt);
    }

    [Fact]
    public async Task Goi_lai_qua_api_chi_tra_phan_vua_bam()
    {
        if (NoDb) return;
        var t = await ReadyAsync();
        await SaveCartAsync(t, 2);
        await KitchenSendAsync(t);
        await PrepAsync(t, "ready", 2);
        await PrepAsync(t, "cooking", null, keep: 1);
        Assert.Equal([("cooking", 1m, 2m, null), ("ready", 1m, 1m, "ready")], await BoardAsync(t.Store, t.Order));
    }

    [Fact]
    public async Task Bam_nhieu_mon_mot_luc_thi_tung_mon_theo_dung_phan_duoc_bam()
    {
        if (NoDb) return;
        var t = await ReadyAsync();
        var com = (await Fx.AddProductAsync(t.Store, "Cơm", PosProductType.Goods, 100, 4000, 10000)).Id;
        await SaveCartAsync(t, 2, extraProduct: com);
        await KitchenSendAsync(t);
        var comLine = (await LineAsync(t.Order, com)).Id;
        async Task BatchAsync(PosKdsController.PrepBatchDto dto)
        {
            dto.Ids = [t.Line, comLine];
            await using var db = Fx.NewDb();
            Assert.IsType<OkObjectResult>((await Kds(db, t.Store).PrepBatch(dto)).Result);
        }
        var seen = new Dictionary<Guid, decimal> { [t.Line] = 2, [comLine] = 1 };

        // Làm xong cả hai rồi gọi lại: Lẩu trả 1 phần vừa bấm (phần đầu vẫn chờ mang ra), Cơm trả hết.
        await BatchAsync(new() { Status = "ready", SeenSentQty = seen });
        await BatchAsync(new() { Status = "cooking", KeepCookedQty = new() { [t.Line] = 1, [comLine] = 0 } });
        Assert.Equal([("cooking", 1m, 1m, null), ("cooking", 1m, 2m, null), ("ready", 1m, 1m, "ready")],
            (await BoardAsync(t.Store, t.Order)).OrderBy(x => x.Status).ThenBy(x => x.Sent));

        // Trạm không dùng bước Ra món bấm xong hai phần đang làm: phần Lẩu làm trước vẫn chờ mang ra, Cơm đóng hẳn.
        await BatchAsync(new() { Status = "done", SeenSentQty = seen, CookOnly = [t.Line] });
        Assert.Equal([("ready", 1m, 2m, null)], await BoardAsync(t.Store, t.Order));
    }

    [Fact]
    public async Task Man_ban_hien_so_phan_da_xong_khi_khach_goi_them()
    {
        if (NoDb) return;
        var t = await ReadyAsync();
        await SaveCartAsync(t, 2);
        await KitchenSendAsync(t);
        await using var db = Fx.NewDb();
        var dto = Data(await Sales(db, t.Store).GetSale(t.Order));
        var line = Assert.Single(dto.Lines);
        // «Xong 1/2» — trước đây là «Xong» cho cả 2 phần.
        Assert.Equal((2m, 1m, "queued"), (line.KitchenSentQty, line.KitchenDoneQty, line.KitchenPrepStatus));
    }

    /// <summary>Chạy [act] một lần, ngay trước khi giao dịch đầu tiên bắt đầu (sau lúc controller đã nạp đơn).</summary>
    sealed class BeforeTransaction(Func<Task> act) : DbTransactionInterceptor
    {
        bool _ran;

        public override async ValueTask<InterceptionResult<DbTransaction>> TransactionStartingAsync(
            DbConnection connection, TransactionStartingEventData eventData, InterceptionResult<DbTransaction> result,
            CancellationToken cancellationToken = default)
        {
            if (_ran) return result;
            _ran = true;
            await act();
            return result;
        }
    }

    /// <summary>
    /// Đơn quầy (không bàn): báo bếp trước, bếp làm xong, rồi mới thu tiền. Dòng dựng lại lúc thu tiền phải giữ số phần
    /// bếp đã xong — kể cả khi bếp bấm đúng lúc thu ngân đang thu tiền.
    /// </summary>
    [Theory]
    [InlineData("done", false, false)]
    [InlineData("ready", true, false)]
    [InlineData("done", false, true)]
    public async Task Thu_tien_don_quay_khong_dua_mon_da_lam_xong_ve_lai_bep(string pressed, bool stillWaiting, bool whilePaying)
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var product = (await Fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 100, 4000, 10000)).Id;
        PosSalesController.SaleOrderDto draft;
        await using (var db = Fx.NewDb())
            draft = Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(product, 2, null, 10000, null, KitchenSentQty: 2)],
                0, 0, "Tiền mặt", null, null, null, Complete: false)));
        var t = new Tbl(store, product, Guid.Empty, Guid.Empty, draft.Id, draft.Lines.Single().Id);
        if (!whilePaying) await PrepAsync(t, pressed, 2);

        var options = new DbContextOptionsBuilder<ZKTecoDbContext>().UseNpgsql(Fx.ConnectionString!)
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking);
        if (whilePaying) options.AddInterceptors(new BeforeTransaction(() => PrepAsync(t, pressed, 2)));
        await using (var db = new ZKTecoDbContext(options.Options))
            Assert.Equal("Completed", Data(await Sales(db, store).UpdateSale(draft.Id, new PosSalesController.UpdateSaleDto(
                [new PosSalesController.SaleLineDto(product, 2, null, 10000, null, KitchenSentQty: 2)],
                0, 20000, "Tiền mặt", null, null, null, Complete: true))).Status);

        Assert.Equal(stillWaiting ? [("ready", 2m, 2m, null)] : [], await BoardAsync(store, draft.Id));
        Assert.NotNull((await LineAsync(draft.Id, product)).KitchenDoneAt);
    }
}
