using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Application.Commands.IClock.CDataPost.Strategy;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Core.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services.DeviceOperations;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Máy mặt ánh sáng thường (SenseFace 2A…) bị báo «không hỗ trợ đăng ký khuôn mặt từ xa» vì cờ khuôn mặt
/// chỉ bật theo tên Platform (ZAM / NF24 / OCM). Nay đọc thêm cờ máy tự báo trong options / INFO.
/// </summary>
public class VisibleFaceCapabilityTests
{
    // 2A giả định báo Platform KHÔNG thuộc nhóm ZAM (đời phần cứng khác), cờ mặt giống 2A thật (FaceVersion=40, VisilightFun=1).
    const string Face2aOtherPlatform =
        "~DeviceName=SenseFace 2A,MAC=00:17:61:11:71:d0,TransactionCount=4,UserCount=2,FingerFunOn=1,FPVersion=10," +
        "FPCount=1,FaceFunOn=1,FaceVersion=40,~MaxFaceCount=1500,FaceCount=1,IPAddress=192.168.1.15," +
        "~Platform=ZMM220_TFT,~OEMVendor=ZKTECO CO.,FWVersion=ZMM220-NF28VB-Ver2.0.1,PushVersion=Ver 3.1.2S-20250616,VisilightFun=1";

    static Dictionary<string, string> Opt(params (string K, string V)[] kv)
    {
        var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (k, v) in kv) d[k] = v;
        return d;
    }

    [Fact]
    public void Visible_light_face_flags_are_recognised()
    {
        Assert.True(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("VisilightFun", "1"))));
        Assert.True(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("~BioPhotoFun", "1"))));
        Assert.True(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("MultiBioDataSupport", "0:1:0:0:0:0:0:0:0:1"))));
        Assert.True(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("MultiBioPhotoSupport", "0:0:0:0:0:0:0:0:0:1:0"))));
        Assert.True(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("FaceFunOn", "1"), ("FaceVersion", "40"))));

        // Mặt hồng ngoại đời cũ (FaceVersion=7) không nhận ENROLL_BIO TYPE=9 → không bật.
        Assert.False(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("FaceFunOn", "1"), ("FaceVersion", "7"))));
        // Máy chỉ vân tay (LX35)
        Assert.False(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("FingerFunOn", "1"), ("FPVersion", "13"))));
        Assert.False(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("MultiBioDataSupport", "0:1:1:0:0:0:0:0:0:0"))));
        Assert.False(AdmsEngineProfiles.ReportsVisibleLightFace(Opt(("VisilightFun", "0"), ("FaceFunOn", "0"))));
    }

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    sealed record Rig(ZKTecoDbContext Db, DeviceCapabilityService Svc, IServiceProvider Sp, Device Device);

    static async Task<Rig> NewRigAsync(DeviceInfo? info = null, string serial = "CQZ7224560123")
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);
        var device = new Device { Id = Guid.NewGuid(), SerialNumber = serial, DeviceName = "2A", StoreId = Guid.NewGuid() };
        db.Add(device);
        if (info != null)
        {
            info.Id = Guid.NewGuid();
            info.DeviceId = device.Id;
            db.Add(info);
        }
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();

        var tenant = new NoTenant();
        var devices = new EfRepository<Device>(db, NullLogger<EfRepository<Device>>.Instance, tenant);
        var infos = new EfRepository<DeviceInfo>(db, NullLogger<EfRepository<DeviceInfo>>.Instance, tenant);
        var svc = new DeviceCapabilityService(devices, infos, NullLogger<DeviceCapabilityService>.Instance);
        var sp = new ServiceCollection()
            .AddSingleton<IRepository<DeviceInfo>>(infos)
            .AddSingleton<IDeviceCapabilityService>(svc)
            .AddSingleton(typeof(ILogger<>), typeof(NullLogger<>))
            .BuildServiceProvider();
        return new Rig(db, svc, sp, device);
    }

    [Fact]
    public async Task Face_device_with_unlisted_platform_gets_remote_face_enroll()
    {
        // Trạng thái lúc người dùng báo lỗi: máy vừa thêm, chưa có Platform → nhóm Default, cờ mặt «chưa biết».
        var rig = await NewRigAsync();
        var before = await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id);
        Assert.Equal(AdmsEngineProfiles.Default, before.EngineProfile);
        Assert.False(before.AllowEnrollFaceUi);      // app hiện «Máy này không hỗ trợ đăng ký khuôn mặt từ xa»
        Assert.True(before.AllowEnrollFingerprintUi); // vân tay vẫn được — đúng triệu chứng

        await new PostOptionsStrategy(rig.Sp).ProcessDataAsync(rig.Device, Face2aOtherPlatform);

        var after = await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id);
        Assert.NotEqual(AdmsEngineProfiles.AndroidVisibleLight, after.EngineProfile); // tên Platform không lọt danh sách cũ
        Assert.True(after.SupportsFaceUpdate);
        Assert.True(after.AllowEnrollFaceUi);
        var (cmd, warn) = await rig.Svc.ResolveCommandAsync(rig.Device.Id, DeviceCommandTypes.EnrollFace, pin: "123");
        Assert.Null(warn);
        Assert.Equal("ENROLL_BIO TYPE=9\tPIN=123\tCardNo=\tRETRY=3\tOVERWRITE=1", cmd);
    }

    [Fact]
    public async Task Info_reply_from_face_device_turns_face_on()
    {
        var rig = await NewRigAsync(new DeviceInfo { FirmwareVersion = "PUSH v2.4.1" });
        var info = "INFO\n" + Face2aOtherPlatform.Replace(",", "\n");
        await new PostOptionsStrategy(rig.Sp).ProcessDataAsync(
            rig.Device, ZKTecoADMS.Application.Commands.IClock.DeviceCmdCommand.Strategies.GetDeviceInfoStrategy.InfoBody(info));
        Assert.True((await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id)).AllowEnrollFaceUi);
    }

    [Fact]
    public async Task Fingerprint_only_device_still_has_no_face_button()
    {
        var rig = await NewRigAsync();
        await new PostOptionsStrategy(rig.Sp).ProcessDataAsync(rig.Device,
            "~DeviceName=MB20,FingerFunOn=1,FPVersion=10,FaceFunOn=0,~Platform=ZMM100_TFT,FWVersion=Ver 8.0.4.3");
        var cap = await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id);
        Assert.False(cap.AllowEnrollFaceUi);
        Assert.True(cap.AllowEnrollFingerprintUi);
    }

    [Fact]
    public async Task Face_enroll_rejection_learns_face_only_not_fingerprint()
    {
        var rig = await NewRigAsync(new DeviceInfo
        {
            Platform = "ZMM220_TFT", FirmwareVersion = "ZMM220-NF28VB-Ver2.0.1", EngineProfile = AdmsEngineProfiles.Linux,
            SupportsFaceUpdate = true,
        });

        await rig.Svc.LearnFromCommandResultAsync(rig.Device.Id, DeviceCommandTypes.EnrollFace, -1002, "ENROLL_BIO");
        var cap = await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id);
        Assert.False(cap.SupportsFaceUpdate);
        Assert.False(cap.AllowEnrollFaceUi);
        // Trước đây ENROLL_BIO bị từ chối làm khóa luôn nút vân tay.
        Assert.Null(cap.SupportsEnrollFingerprint);
        Assert.True(cap.AllowEnrollFingerprintUi);

        // Options gửi lại sau đó không mở lại cờ đã học từ lệnh thật.
        await new PostOptionsStrategy(rig.Sp).ProcessDataAsync(rig.Device, Face2aOtherPlatform);
        Assert.False((await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id)).AllowEnrollFaceUi);

        // ENROLL_BIO được máy nhận → học là hỗ trợ.
        await rig.Svc.LearnFromCommandResultAsync(rig.Device.Id, DeviceCommandTypes.EnrollFace, 0, "ENROLL_BIO");
        Assert.True((await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id)).AllowEnrollFaceUi);
    }

    // SN OEM 131* (2A thật trong repo: 1313254901006) + Platform không có ZAM từng bị đoán PullDeny → tắt vân tay từ xa.
    const string Oem131 = "1313254901777";

    [Fact]
    public void Known_face_device_with_oem_serial_is_not_pull_deny()
    {
        var info = new DeviceInfo { Platform = "ZMM220_TFT", FirmwareVersion = "ZMM220-NF28VB-Ver2.0.1" };
        Assert.Equal(AdmsEngineProfiles.PullDeny, AdmsEngineProfiles.ResolveProfileFor(info, Oem131));
        info.SupportsFaceUpdate = true;
        Assert.Equal(AdmsEngineProfiles.AndroidVisibleLight, AdmsEngineProfiles.ResolveProfileFor(info, Oem131));
        // Máy OEM vân tay thật (không mặt) giữ nguyên PullDeny; SN khác không bị ảnh hưởng.
        info.SupportsFaceUpdate = false;
        Assert.Equal(AdmsEngineProfiles.PullDeny, AdmsEngineProfiles.ResolveProfileFor(info, Oem131));
        info.SupportsFaceUpdate = true;
        Assert.Equal(AdmsEngineProfiles.Linux, AdmsEngineProfiles.ResolveProfileFor(info, "CQZ7224560123"));
    }

    [Fact]
    public async Task New_face_device_with_oem_serial_goes_straight_to_visible_light()
    {
        var rig = await NewRigAsync(serial: Oem131);
        await new PostOptionsStrategy(rig.Sp).ProcessDataAsync(rig.Device, Face2aOtherPlatform);
        var cap = await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id);
        Assert.Equal(AdmsEngineProfiles.AndroidVisibleLight, cap.EngineProfile);
        Assert.True(cap.AllowEnrollFaceUi);
        Assert.True(cap.AllowEnrollFingerprintUi);
        Assert.False(cap.PreferStampSync);

        // Bắt tay lại (pushver đổi) không kéo về PullDeny.
        await rig.Svc.ApplyIdentityFromOptionsAsync(rig.Device.Id, null, null, "3.1.3", null, null);
        Assert.Equal(AdmsEngineProfiles.AndroidVisibleLight, (await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id)).EngineProfile);
    }

    [Fact]
    public async Task Face_device_stuck_in_pull_deny_is_corrected_and_fingerprint_reopens()
    {
        // Máy đã lỡ bị xếp PullDeny trước bản sửa: seed tắt vân tay / cửa, bật PreferStampSync.
        var rig = await NewRigAsync(new DeviceInfo
        {
            Platform = "ZMM220_TFT", FirmwareVersion = "ZMM220-NF28VB-Ver2.0.1", EngineProfile = AdmsEngineProfiles.PullDeny,
            SupportsUserQuery = false, SupportsEnrollFingerprint = false, SupportsDoorControl = false, PreferStampSync = true,
        }, Oem131);

        // Người dùng bấm «Lấy thông tin» → INFO trả cờ mặt.
        await new PostOptionsStrategy(rig.Sp).ProcessDataAsync(rig.Device, Face2aOtherPlatform);

        var cap = await rig.Svc.GetCapabilityDtoAsync(rig.Device.Id);
        Assert.Equal(AdmsEngineProfiles.AndroidVisibleLight, cap.EngineProfile);
        Assert.True(cap.AllowEnrollFaceUi);
        Assert.Null(cap.SupportsEnrollFingerprint); // seed PullDeny được dọn → máy tự dò
        Assert.True(cap.AllowEnrollFingerprintUi);
        Assert.True(cap.AllowDoorControlUi);
        Assert.False(cap.PreferStampSync);
        Assert.False(cap.SupportsUserQuery); // có thể là -1002 thật → giữ, 7 ngày sau tự thử lại
    }

    [Fact]
    public async Task Claiming_a_device_queues_info_so_identity_is_known()
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);
        var device = new Device { Id = Guid.NewGuid(), SerialNumber = "1313254901888", DeviceName = "2A", IsClaimed = false };
        var storeId = Guid.NewGuid();
        db.AddRange(device, new Store { Id = storeId, Name = "S", Code = "s", MaxDevices = 1 });
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();
        var svc = new DeviceService(
            new EfRepository<Device>(db, NullLogger<EfRepository<Device>>.Instance, new NoTenant()),
            NullLogger<DeviceService>.Instance, db);

        var result = await svc.ClaimDeviceAsync(Guid.NewGuid(), device.SerialNumber, "Máy cổng", storeId: storeId);

        Assert.True(result.IsSuccess);
        var cmd = Assert.Single(await db.DeviceCommands.AsNoTracking().ToListAsync());
        Assert.Equal("INFO", cmd.Command);
        Assert.Equal(DeviceCommandTypes.GetDeviceInfo, cmd.CommandType);
        Assert.Equal(device.Id, cmd.DeviceId);
        Assert.Equal(storeId, (await db.Devices.AsNoTracking().SingleAsync()).StoreId);
    }
}
