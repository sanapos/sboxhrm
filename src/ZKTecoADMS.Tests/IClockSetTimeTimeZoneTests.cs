using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Queries.IClock.GetRequest;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using static ZKTecoADMS.Tests.IClockGetRequestLoadTests;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Máy chấm công tự chỉnh đồng hồ theo header Date + TimeZone nhận lúc bắt tay. Đổi múi (Việt Nam → Pháp)
/// mà chỉ gửi SET OPTION DateTime thì máy kéo giờ về múi cũ sau vài giây (11/12/2026, máy MCC2A).
/// Nên lần hỏi đầu tiên khi có lệnh đặt giờ phải trả cấu hình có TimeZone mới, lần sau mới gửi lệnh.
/// </summary>
public class IClockSetTimeTimeZoneTests
{
    static GetRequestHandler Build(Device device, List<DeviceCommand> pending, List<string> sentStatus)
    {
        var (deviceSvc, deviceStub) = Stub<IDeviceService>.Make();
        deviceStub.Handle = (m, _) => m.Name == nameof(IDeviceService.GetDeviceBySerialNumberAsync)
            ? Task.FromResult<Device?>(device)
            : throw new InvalidOperationException("Không mong gọi " + m.Name);

        var (cmdSvc, cmdStub) = Stub<IDeviceCmdService>.Make();
        cmdStub.Handle = (m, args) =>
        {
            switch (m.Name)
            {
                case nameof(IDeviceCmdService.GetPendingCommandsAsync):
                    return Task.FromResult<IEnumerable<DeviceCommand>>(pending);
                case nameof(IDeviceCmdService.GetCreatedCommandsAsync):
                    return Task.FromResult<IEnumerable<DeviceCommand>>(
                        pending.Where(c => c.Status == CommandStatus.Created).ToList());
                case nameof(IDeviceCmdService.UpdateCommandStatusAsync):
                    sentStatus.Add(args![1]!.ToString()!);
                    foreach (var c in pending.Where(c => c.Id == (Guid)args[0]!)) c.Status = CommandStatus.Sent;
                    return Task.FromResult(true);
                default:
                    throw new InvalidOperationException("Không mong gọi " + m.Name);
            }
        };

        var (attRepo, attStub) = Stub<IRepository<Attendance>>.Make();
        attStub.Handle = (m, _) => m.Name == nameof(IRepository<Attendance>.GetLastOrDefaultAsync)
            ? Task.FromResult<Attendance?>(null)
            : throw new InvalidOperationException("Không mong gọi " + m.Name);
        var (infoRepo, infoStub) = Stub<IRepository<DeviceInfo>>.Make();
        infoStub.Handle = (m, _) => m.ReturnType == typeof(Task<DeviceInfo?>)
            ? Task.FromResult<DeviceInfo?>(null)
            : throw new InvalidOperationException("Không mong gọi " + m.Name);

        return new GetRequestHandler(deviceSvc, cmdSvc, attRepo, infoRepo, NullLogger<GetRequestHandler>.Instance);
    }

    [Fact]
    public async Task Doi_sang_gio_Phap_thi_gui_TimeZone_moi_truoc_roi_moi_dat_gio()
    {
        var device = new Device { Id = Guid.NewGuid(), SerialNumber = "SN-TZ-FR", StoreId = Guid.NewGuid(), TimeZoneMinutes = 60 };
        var cmd = new DeviceCommand
        {
            Id = Guid.NewGuid(), CommandId = 777_000_001, Status = CommandStatus.Created,
            CommandType = DeviceCommandTypes.SetDeviceTime, CreatedAt = DateTime.UtcNow,
            Command = ClockCommandBuilder.BuildSetTimeCommand(60),
        };
        var sent = new List<string>();
        var handler = Build(device, [cmd], sent);

        var first = await handler.Handle(new GetRequestQuery("SN-TZ-FR", ""), CancellationToken.None);
        Assert.StartsWith("GET OPTION FROM: SN-TZ-FR", first);
        Assert.Contains("TimeZone=1\r\n", first);
        Assert.Empty(sent); // lệnh đặt giờ chưa gửi, còn chờ lần hỏi sau

        var second = await handler.Handle(new GetRequestQuery("SN-TZ-FR", ""), CancellationToken.None);
        Assert.Contains($"C:{cmd.CommandId}:SET OPTION DateTime=", second);
        Assert.Single(sent);
    }

    [Fact]
    public async Task May_mac_dinh_Viet_Nam_van_nhan_TimeZone_7()
    {
        var device = new Device { Id = Guid.NewGuid(), SerialNumber = "SN-TZ-VN", StoreId = Guid.NewGuid() };
        var cmd = new DeviceCommand
        {
            Id = Guid.NewGuid(), CommandId = 777_000_002, Status = CommandStatus.Created,
            CommandType = DeviceCommandTypes.SetDeviceTime, CreatedAt = DateTime.UtcNow,
            Command = ClockCommandBuilder.BuildSetTimeCommand(null),
        };
        var handler = Build(device, [cmd], []);

        var first = await handler.Handle(new GetRequestQuery("SN-TZ-VN", ""), CancellationToken.None);
        Assert.Contains("TimeZone=7\r\n", first);
    }
}
