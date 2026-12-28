using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Abstractions;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Routing;
using Microsoft.Extensions.DependencyInjection;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Interceptors;
using Xunit;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Hàng chờ ghi sổ theo cửa hàng: nhiều máy bấm cùng lúc chạy lần lượt, không máy nào bị treo.</summary>
public class StoreWriteQueueTests
{
    [Fact]
    public async Task Cung_cua_hang_chi_mot_thao_tac_moi_luc()
    {
        var store = Guid.NewGuid();
        int running = 0, max = 0, done = 0;
        await Task.WhenAll(Enumerable.Range(0, 12).Select(_ => Task.Run(async () =>
        {
            using var lease = await StoreWriteQueue.EnterAsync(store);
            Assert.True(lease.Held);
            var now = Interlocked.Increment(ref running);
            max = Math.Max(max, now);
            await Task.Delay(5);
            Interlocked.Decrement(ref running);
            Interlocked.Increment(ref done);
        })));
        Assert.Equal(1, max);
        Assert.Equal(12, done);
    }

    [Fact]
    public async Task Cua_hang_khac_khong_phai_cho()
    {
        using var a = await StoreWriteQueue.EnterAsync(Guid.NewGuid());
        using var b = await Task.Run(() => StoreWriteQueue.EnterAsync(Guid.NewGuid(), TimeSpan.FromMilliseconds(50)));
        Assert.True(a.Held);
        Assert.True(b.Held);
    }

    [Fact]
    public async Task Goi_long_trong_cung_thao_tac_khong_tu_khoa_va_khong_nha_thay()
    {
        var store = Guid.NewGuid();
        using var outer = await StoreWriteQueue.EnterAsync(store);
        async Task Inner()
        {
            using var nested = await StoreWriteQueue.EnterAsync(store).WaitAsync(TimeSpan.FromSeconds(2));
            Assert.False(nested.Held);
        }
        await Inner();
        Assert.True(outer.Held);
    }

    [Fact]
    public async Task Nha_som_thi_may_sau_vao_ngay_va_nha_hai_lan_khong_hong()
    {
        var store = Guid.NewGuid();
        using var first = await StoreWriteQueue.EnterAsync(store);
        StoreWriteQueue.ReleaseCurrent();
        StoreWriteQueue.ReleaseCurrent();
        Assert.False(first.Held);
        first.Dispose();
        var next = await OutsideAsync(store, 500);
        Assert.True(next.Held);
        // Nhả thừa không được mở thêm chỗ: người thứ ba vẫn phải chờ.
        var third = await OutsideAsync(store, 60);
        Assert.False(third.Held);
        next.Dispose();
    }

    [Fact]
    public async Task Thao_tac_truoc_treo_thi_may_sau_van_chay_sau_han_cho()
    {
        var store = Guid.NewGuid();
        var stuck = await OutsideAsync(store, 500);
        var late = await OutsideAsync(store, 80);
        Assert.False(late.Held);
        late.Dispose(); // chạy không giữ hàng → nhả không làm gì
        Assert.False((await OutsideAsync(store, 60)).Held);
        stuck.Dispose();
        Assert.True((await OutsideAsync(store, 500)).Held);
    }

    [Fact]
    public async Task Loi_giua_chung_van_nha_hang()
    {
        var store = Guid.NewGuid();
        await Assert.ThrowsAsync<InvalidOperationException>(() => Task.Run(async () =>
        {
            using var lease = await StoreWriteQueue.EnterAsync(store);
            throw new InvalidOperationException("hết tồn");
        }));
        Assert.True((await OutsideAsync(store, 500)).Held);
    }

    record Save(bool Complete);
    record NoFlag(string Name);

    [Fact]
    public void Chi_luu_don_tam_moi_dung_han_cho_ngan()
    {
        Assert.True(StoreWriteQueueAttribute.IsDraftSave([Guid.NewGuid(), new Save(false)]));
        Assert.False(StoreWriteQueueAttribute.IsDraftSave([Guid.NewGuid(), new Save(true)]));
        Assert.False(StoreWriteQueueAttribute.IsDraftSave([Guid.NewGuid(), new NoFlag("x"), null]));
    }

    /// <summary>Vào hàng từ một yêu cầu khác (không thừa hưởng chỗ đang giữ của test).</summary>
    static Task<StoreWriteQueue.Lease> OutsideAsync(Guid store, int waitMs)
    {
        using (ExecutionContext.SuppressFlow())
            return Task.Run(() => StoreWriteQueue.EnterAsync(store, TimeSpan.FromMilliseconds(waitMs)));
    }
}

/// <summary>Thẻ kho ghi cùng lần lưu: đọc từ trên xuống thì tồn cuối dòng trước + thay đổi = tồn cuối dòng sau.</summary>
public class PosStockLedgerSequenceTests
{
    static readonly Guid P = Guid.NewGuid();

    static PosStockTransaction Tx(decimal change, decimal after, string no = "HD1",
        PosStockTransactionType type = PosStockTransactionType.Sale, Guid? variant = null) => new()
    {
        Id = Guid.NewGuid(), ProductId = P, VariantId = variant, QtyChange = change, QtyAfter = after,
        ReferenceNo = no, TransactionType = type,
    };

    static void Continuous(decimal opening, List<PosStockTransaction> rows)
    {
        var bal = opening;
        foreach (var r in rows)
        {
            bal += r.QtyChange;
            Assert.Equal(bal, r.QtyAfter);
        }
    }

    [Fact]
    public void Ban_nhieu_lo_ton_cuoi_giam_dan()
    {
        // Tồn 7, bán 4 lấy 2 + 1 + 1 ở ba lô: trước đây cả ba dòng ghi 3.
        var rows = PosStockLedgerSequence.Arrange([Tx(-2, 3), Tx(-1, 3), Tx(-1, 3)]);
        Assert.Equal([5m, 4m, 3m], rows.Select(r => r.QtyAfter));
        Continuous(7, rows);
    }

    [Fact]
    public void Hai_dong_ban_rieng_cung_hang_giu_nguyen()
    {
        var rows = PosStockLedgerSequence.Arrange([Tx(-1, 6), Tx(-2, 4)]);
        Assert.Equal([6m, 4m], rows.Select(r => r.QtyAfter));
    }

    [Fact]
    public void Dong_thuong_roi_dong_nhieu_lo()
    {
        var rows = PosStockLedgerSequence.Arrange([Tx(-1, 6), Tx(-1, 4), Tx(-1, 4), Tx(-3, 1), Tx(0.5m, 1.5m, "TH1", PosStockTransactionType.Return)]);
        Assert.Equal([6m, 5m, 4m, 1m, 1.5m], rows.Select(r => r.QtyAfter));
        Continuous(7, rows);
    }

    [Fact]
    public void Doi_gia_von_ghi_truoc_duoc_xep_ngay_sau_dong_xuat()
    {
        var cost = Tx(0, 5, "CP1", PosStockTransactionType.Adjust);
        var rows = PosStockLedgerSequence.Arrange([cost, Tx(-3, 7, "PN1", PosStockTransactionType.StockOut), Tx(-2, 5, "PN1", PosStockTransactionType.StockOut)]);
        Assert.Same(cost, rows[2]);
        Continuous(10, rows);
    }

    [Fact]
    public void Doi_gia_von_rieng_khong_co_dong_xuat_giu_nguyen()
    {
        var rows = PosStockLedgerSequence.Arrange([Tx(0, 5, "CP1", PosStockTransactionType.Adjust)]);
        Assert.Equal(5m, Assert.Single(rows).QtyAfter);
    }

    [Fact]
    public void Bien_the_khac_nhau_khong_gop()
    {
        var rows = PosStockLedgerSequence.Arrange([Tx(-1, 3, variant: Guid.NewGuid()), Tx(-2, 3, variant: Guid.NewGuid())]);
        Assert.Equal([3m, 3m], rows.Select(r => r.QtyAfter));
    }
}

/// <summary>Mất mạng lúc chờ trả lời rồi bấm lưu lại: phiếu nhập / phiếu chi không được ghi lần hai.</summary>
public class StoreWriteReplayTests
{
    private readonly Guid _store = Guid.NewGuid();
    private int _runs;

    private async Task<IActionResult?> Send(string? requestId, Func<Task<IActionResult>> action, string path = "/api/pos/purchase/receipts")
    {
        var http = new DefaultHttpContext
        {
            User = new ClaimsPrincipal(new ClaimsIdentity([new Claim(ClaimTypeNames.StoreId, _store.ToString())], "test")),
            RequestServices = new ServiceCollection().AddLogging().BuildServiceProvider(),
        };
        http.Request.Path = path;
        if (requestId != null) http.Request.Headers[StoreWriteReplay.HeaderName] = requestId;
        var ac = new ActionContext(http, new RouteData(), new ActionDescriptor());
        // Id của ActionDescriptor sinh ngẫu nhiên: cùng thao tác thì dùng chung một mô tả.
        ac.ActionDescriptor = Shared;
        var ctx = new ActionExecutingContext(ac, [], new Dictionary<string, object?>(), new object());
        IActionResult? result = null;
        await new StoreWriteQueueAttribute().OnActionExecutionAsync(ctx, async () =>
        {
            Interlocked.Increment(ref _runs);
            var done = new ActionExecutedContext(ac, [], new object());
            try { done.Result = result = await action(); }
            catch (Exception ex) { done.Exception = ex; }
            return done;
        });
        return ctx.Result ?? result;
    }

    private static readonly ActionDescriptor Shared = new();
    private static IActionResult Ok(string no) => new OkObjectResult(AppResponse<object>.Success(no));

    [Fact]
    public async Task Gui_lai_cung_ma_nhan_ket_qua_cu_khong_ghi_lan_hai()
    {
        var first = await Send("aaaaaaaa01", () => Task.FromResult(Ok("PN1")));
        var again = await Send("aaaaaaaa01", () => Task.FromResult(Ok("PN2")));
        Assert.Equal(1, _runs);
        Assert.Same(first, again);
    }

    [Fact]
    public async Task Gui_lai_khi_lan_dau_con_dang_chay_thi_cho_va_nhan_dung_ket_qua_do()
    {
        var gate = new TaskCompletionSource();
        var first = Send("aaaaaaaa02", async () => { StoreWriteQueue.ReleaseCurrent(); await gate.Task; return Ok("PN1"); });
        var again = Send("aaaaaaaa02", () => Task.FromResult(Ok("PN2")));
        await Task.Delay(50);
        Assert.False(again.IsCompleted);
        gate.SetResult();
        Assert.Same(await first, await again);
        Assert.Equal(1, _runs);
    }

    [Fact]
    public async Task Lan_dau_bao_loi_hoac_van_thi_lan_sau_chay_that()
    {
        await Send("aaaaaaaa03", () => Task.FromResult<IActionResult>(new OkObjectResult(AppResponse<object>.Fail("thiếu tồn"))));
        await Send("aaaaaaaa03", () => Task.FromResult<IActionResult>(new BadRequestObjectResult(AppResponse<object>.Fail("sai"))));
        await Send("aaaaaaaa03", () => throw new InvalidOperationException());
        await Send("aaaaaaaa03", () => Task.FromResult(Ok("PN1")));
        Assert.Equal(4, _runs);
    }

    [Fact]
    public async Task Khac_ma_khac_duong_dan_hoac_app_cu_khong_gui_ma_thi_chay_binh_thuong()
    {
        await Send("aaaaaaaa04", () => Task.FromResult(Ok("1")));
        await Send("aaaaaaaa05", () => Task.FromResult(Ok("2")));
        await Send("aaaaaaaa04", () => Task.FromResult(Ok("3")), "/api/pos/purchase/returns");
        await Send(null, () => Task.FromResult(Ok("4")));
        await Send(null, () => Task.FromResult(Ok("5")));
        Assert.Equal(5, _runs);
    }
}
