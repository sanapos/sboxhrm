using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Thiết lập loa MoMo phải GHI xuống DB. DbContext production mặc định NoTracking: endpoint quên AsTracking
/// thì trả về giá trị đã sửa trong bộ nhớ nhưng không lưu gì — bật «Tự xác nhận» rồi tải QR lên thấy công tắc
/// tự tắt, mẫu QR mất khi tải lại trang. Mỗi lệnh gọi xóa ChangeTracker như một request mới.
/// </summary>
public class MomoConfigPersistTests
{
    readonly Guid _store = Guid.NewGuid();
    readonly ServiceProvider _sp;
    readonly ZKTecoDbContext _db;

    static readonly MomoVietQr.Template LoaTpl =
        new("971025", "PMC2535912800002348", MomoVietQr.DefaultService);

    public MomoConfigPersistTests()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        _sp = services.BuildServiceProvider();
        _db = _sp.CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();

        _db.PosPaymentGatewaySettings.Add(new PosPaymentGatewaySetting
        {
            Id = Guid.NewGuid(),
            StoreId = _store,
            TingeeEnabled = true,
            IsActive = true,
            ExtraJson = MomoSpeakerMapping.Serialize(null,
                [new MomoSpeakerMapping.SpeakerEntry("bxxfyZF7mLFB6Hda", null)]),
        });
        _db.SaveChanges();
        _db.ChangeTracker.Clear();
    }

    PosPaymentGatewayController Ctl()
    {
        _db.ChangeTracker.Clear(); // mỗi lần gọi = một request mới
        return new PosPaymentGatewayController(_db, null!, null!, null!, null!, null!)
        {
            ControllerContext = new ControllerContext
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
            },
        };
    }

    string? StoredJson()
    {
        _db.ChangeTracker.Clear();
        return _db.PosPaymentGatewaySettings.AsNoTracking().Single(x => x.StoreId == _store).ExtraJson;
    }

    static PosPaymentGatewayController.MomoConfigDto Data(
        ActionResult<AppResponse<PosPaymentGatewayController.MomoConfigDto>> res) =>
        Assert.IsType<AppResponse<PosPaymentGatewayController.MomoConfigDto>>(
            Assert.IsType<OkObjectResult>(res.Result).Value).Data!;

    [Fact]
    public async Task Enable_then_upload_qr_keeps_toggle_on_and_saves_both()
    {
        await Ctl().SetMomoConfig(new(true, null), default);
        Assert.True(MomoSpeakerMapping.IsAutoConfirmEnabled(StoredJson()));

        var staticQr = MomoVietQr.BuildDynamic(LoaTpl, 0m, null);
        var res = await Ctl().SetMomoConfig(new(null, staticQr), default);

        // Phản hồi sau khi lưu QR không được làm công tắc tắt.
        Assert.True(Data(res).AutoConfirm);
        Assert.Equal("971025", Data(res).VietQrBin);

        var json = StoredJson();
        Assert.True(MomoSpeakerMapping.IsAutoConfirmEnabled(json));
        Assert.Equal(LoaTpl.AccountNumber, MomoSpeakerMapping.GetVietQr(json)!.AccountNumber);
        Assert.True(MomoSpeakerMapping.HasMomoStoreId(json, "bxxfyZF7mLFB6Hda"));

        // Tải lại trang (GET) vẫn thấy đủ.
        var get = Data(await Ctl().GetMomoConfig(default));
        Assert.True(get.AutoConfirm);
        Assert.Equal(LoaTpl.AccountNumber, get.VietQrAccount);
    }

    [Fact]
    public async Task Save_speakers_persists_and_keeps_config()
    {
        await Ctl().SetMomoConfig(new(true, MomoVietQr.BuildDynamic(LoaTpl, 0m, null)), default);

        var branch = Guid.NewGuid();
        await Ctl().SetMomoSpeakers(
            [new PosPaymentGatewayController.MomoSpeakerDto("STORE_B", branch)], default);

        var json = StoredJson();
        Assert.Equal(branch, MomoSpeakerMapping.FindBranchId(json, "STORE_B"));
        Assert.False(MomoSpeakerMapping.HasMomoStoreId(json, "bxxfyZF7mLFB6Hda"));
        Assert.True(MomoSpeakerMapping.IsAutoConfirmEnabled(json));
        Assert.NotNull(MomoSpeakerMapping.GetVietQr(json));
    }

    [Fact]
    public async Task Store_without_gateway_row_can_save_momo()
    {
        // Cửa hàng chỉ dùng loa, chưa từng lưu Tingee — trước đây báo «Chưa bật thanh toán tự động».
        _db.PosPaymentGatewaySettings.RemoveRange(_db.PosPaymentGatewaySettings.AsTracking().ToList());
        _db.SaveChanges();

        var res = await Ctl().SetMomoConfig(new(true, MomoVietQr.BuildDynamic(LoaTpl, 0m, null)), default);
        Assert.True(Data(res).AutoConfirm);
        await Ctl().SetMomoSpeakers([new PosPaymentGatewayController.MomoSpeakerDto("SPK1", null)], default);

        var json = StoredJson();
        Assert.True(MomoSpeakerMapping.IsAutoConfirmEnabled(json));
        Assert.NotNull(MomoSpeakerMapping.GetVietQr(json));
        Assert.True(MomoSpeakerMapping.HasMomoStoreId(json, "SPK1"));
    }

    Guid SeedIntent(PosTransferPaymentIntentStatus status, string content)
    {
        var id = Guid.NewGuid();
        _db.PosTransferPaymentIntents.Add(new PosTransferPaymentIntent
        {
            Id = id,
            StoreId = _store,
            ExternalOrderId = "T1",
            AmountExpected = 50000m,
            Provider = PosPaymentNotifyProvider.Momo,
            Status = status,
            TransferContent = content,
            ExpiresAt = DateTime.UtcNow,
            IsActive = true,
        });
        _db.SaveChanges();
        _db.ChangeTracker.Clear();
        return id;
    }

    string? StoredContent(Guid id)
    {
        _db.ChangeTracker.Clear();
        return _db.PosTransferPaymentIntents.AsNoTracking().Single(x => x.Id == id).TransferContent;
    }

    [Fact]
    public async Task Review_marks_saves_and_unreview_restores()
    {
        var id = SeedIntent(PosTransferPaymentIntentStatus.Confirmed, "MoMo #AUTO_NONE");

        var res = await Ctl().ReviewIntent(id, new("Khách bàn 5, đã gắn đơn tay"), default);
        var dto = Assert.IsType<AppResponse<TransferPaymentIntentDto>>(
            Assert.IsType<OkObjectResult>(res.Result).Value).Data!;
        Assert.NotNull(dto.ReviewedAt);
        Assert.Equal("Khách bàn 5, đã gắn đơn tay", dto.ReviewNote);
        Assert.Equal("MoMo #AUTO_NONE", dto.TransferContent); // nội dung trả về đã bóc dấu

        // Lưu thật xuống DB (DbContext NoTracking).
        Assert.NotNull(TransferReview.Parse(StoredContent(id)));
        Assert.True(MomoAutoConfirm.HasFlag(StoredContent(id), MomoAutoConfirm.FlagNoMatch));

        await Ctl().UnreviewIntent(id, default);
        Assert.Equal("MoMo #AUTO_NONE", StoredContent(id));
    }

    [Fact]
    public async Task Review_waiting_intent_is_rejected()
    {
        var id = SeedIntent(PosTransferPaymentIntentStatus.Waiting, "");
        var res = await Ctl().ReviewIntent(id, new(null), default);
        Assert.IsType<BadRequestObjectResult>(res.Result);
    }

    static Guid AddBank(ZKTecoDbContext db, Guid store, bool active = true)
    {
        var id = Guid.NewGuid();
        db.BankAccounts.Add(new BankAccount
        {
            Id = id, StoreId = store, AccountName = "A", AccountNumber = id.ToString("N")[..10],
            BankCode = "970436", BankName = "VCB", IsActive = active,
        });
        db.SaveChanges();
        return id;
    }

    [Fact]
    public async Task Transfer_order_is_saved_cleaned_and_keeps_speaker_config()
    {
        var a = AddBank(_db, _store);
        var b = AddBank(_db, _store);
        var off = AddBank(_db, _store, active: false);
        var other = AddBank(_db, Guid.NewGuid());
        await Ctl().SetMomoConfig(new(true, MomoVietQr.BuildDynamic(LoaTpl, 0m, null)), default);

        // Khóa lạ, trùng, tài khoản ngừng dùng / của cửa hàng khác bị bỏ; chữ hoa quy về chữ thường.
        var res = await Ctl().SetTransferOrder(new(
            [b.ToString().ToUpperInvariant(), "MOMO_LOA", "la", null, other.ToString(), off.ToString(), a.ToString(), b.ToString()]),
            default, null!);
        Assert.IsType<OkObjectResult>(res.Result);

        var json = StoredJson();
        Assert.Equal([b.ToString(), "momo_loa", a.ToString()], TransferPriorityOrder.Read(json));
        Assert.True(MomoSpeakerMapping.IsAutoConfirmEnabled(json));
        Assert.True(MomoSpeakerMapping.HasMomoStoreId(json, "bxxfyZF7mLFB6Hda"));

        // Lưu loa sau đó không làm mất thứ tự.
        await Ctl().SetMomoSpeakers([new PosPaymentGatewayController.MomoSpeakerDto("STORE_B", null)], default);
        Assert.Equal(3, TransferPriorityOrder.Read(StoredJson()).Count);

        // Danh sách rỗng = bỏ sắp xếp; toàn khóa không hợp lệ thì báo lỗi, không xóa thứ tự đang có.
        Assert.IsType<BadRequestObjectResult>((await Ctl().SetTransferOrder(new([other.ToString()]), default, null!)).Result);
        Assert.Equal(3, TransferPriorityOrder.Read(StoredJson()).Count);
        await Ctl().SetTransferOrder(new([]), default, null!);
        Assert.Empty(TransferPriorityOrder.Read(StoredJson()));
    }

    [Fact]
    public async Task Speaker_code_used_by_another_store_is_rejected()
    {
        _db.PosPaymentGatewaySettings.Add(new PosPaymentGatewaySetting
        {
            Id = Guid.NewGuid(),
            StoreId = Guid.NewGuid(),
            IsActive = true,
            ExtraJson = MomoSpeakerMapping.Serialize(null,
                [new MomoSpeakerMapping.SpeakerEntry("TAKEN01", null)]),
        });
        _db.SaveChanges();

        var res = await Ctl().SetMomoSpeakers(
            [new PosPaymentGatewayController.MomoSpeakerDto("TAKEN01", null)], default);
        Assert.IsType<BadRequestObjectResult>(res.Result);
        Assert.False(MomoSpeakerMapping.HasMomoStoreId(StoredJson(), "TAKEN01"));
    }
}
