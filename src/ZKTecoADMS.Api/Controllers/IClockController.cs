using System.Text;
using ZKTecoADMS.Application.Commands.IClock.CDataPost;
using ZKTecoADMS.Application.Commands.IClock.DeviceCmdCommand;
using ZKTecoADMS.Application.Queries.IClock.CDataGet;
using ZKTecoADMS.Application.Queries.IClock.GetBioPhoto;
using ZKTecoADMS.Application.Queries.IClock.GetRequest;
using Microsoft.AspNetCore.RateLimiting;

namespace ZKTecoADMS.API.Controllers;

[ApiController]
[Route("iclock")]
[EnableRateLimiting("device")]
public class ClockController(
    ILogger<ClockController> logger,
    IMediator bus)
    : ControllerBase
{
    /// <summary>
    /// Device registration and heartbeat endpoint
    /// Called by device: GET /iclock/cdata?SN=XXX&options=all&pushver=2.2.2&language=69
    /// </summary>
    [HttpGet("cdata")]
    public async Task<IActionResult> CData([FromQuery] string SN, [FromQuery] string? options, 
        [FromQuery] string? pushver, [FromQuery] string? language, [FromQuery] string? type)
    {
        var clientIp = HttpContext.Connection.RemoteIpAddress?.ToString();
        logger.LogWarning("[ICLOCK IN] GET /iclock/cdata SN={SN} IP={IP} options={Options} type={Type}", SN, clientIp, options, type);
        
        var query = new CDataGetQuery(SN, options, pushver, language, type);
        var response = await bus.Send(query);
        
        logger.LogWarning("[ICLOCK OUT] SN={SN} Response length={Length}", SN, response?.Length ?? 0);
        return Content(response, "text/plain");
    }

    /// <summary>
    /// VL device downloads JPEG after DATA UPDATE BIOPHOTO Url=iclock/doc/biophoto/{id}.jpg
    /// </summary>
    [HttpGet("doc/biophoto/{id}")]
    public async Task<IActionResult> BioPhoto(string id)
    {
        var raw = id.EndsWith(".jpg", StringComparison.OrdinalIgnoreCase)
            ? id[..^4]
            : id;
        if (!Guid.TryParse(raw, out var guid))
            return NotFound();

        var jpeg = await bus.Send(new GetIClockBioPhotoQuery(guid));
        if (jpeg.Length == 0)
            return NotFound();

        return File(jpeg, "image/jpeg");
    }

    /// <summary>
    /// Receive attendance data from device
    /// POST /iclock/cdata?SN=XXX&table=ATTLOG&Stamp=9999
    /// Body: PIN\tDateTime\tVerifyType\tVerifyState\tWorkCode\n
    /// </summary>
    [HttpPost("cdata")]
    public async Task<IActionResult> PostCData([FromQuery] string SN, [FromQuery] string table, 
        [FromQuery] string? Stamp)
    {
        var clientIp = HttpContext.Connection.RemoteIpAddress?.ToString();
        logger.LogWarning("[ICLOCK IN] POST /iclock/cdata SN={SN} IP={IP} Table={Table} Stamp={Stamp}", SN, clientIp, table, Stamp);
        
        using var reader = new StreamReader(Request.Body, Encoding.UTF8);
        var body = await reader.ReadToEndAsync();
        
        logger.LogInformation("CDataPost receiving data from device {SerialNumber}, Table: {Table}, Stamp: {Stamp}", 
            SN, table, Stamp);

        var command = new CDataPostCommand(SN, table, Stamp, body);
        var response = await bus.Send(command);
        
        return Content(response, "text/plain");
    }

    /// <summary>
    /// Device queries for new data/commands
    /// GET /iclock/getrequest?SN=XXX
    /// </summary>
    [HttpGet("getrequest")]
    public async Task<IActionResult> GetRequest([FromQuery] string SN, [FromQuery] string? INFO)
    {
        var clientIp = HttpContext.Connection.RemoteIpAddress?.ToString();
        // Mỗi máy gọi 5 giây một lần: để mức Debug (trước là Warning → ~1 dòng / máy / 5 giây, đầy ổ đĩa log).
        logger.LogDebug("[ICLOCK IN] GET /iclock/getrequest SN={SN} IP={IP}", SN, clientIp);
        
        var command = new GetRequestQuery(SN, INFO);
        var response = await bus.Send(command);
        
        // Log lệnh gửi về cho máy
        if (!string.IsNullOrEmpty(response) && response != "OK")
        {
            logger.LogInformation("[MCC POLL] Sending command to device {SN}: {Response}", SN, response);
        }
        
        return Content(response, "text/plain");
    }

    /// <summary>
    /// SenseFace / ZAM SupportPing=1 heartbeat. Return OK only —
    /// door commands must go through getrequest (agap dialect); ping payloads are ignored.
    /// </summary>
    [HttpGet("ping")]
    public async Task<IActionResult> Ping([FromQuery] string SN)
    {
        var clientIp = HttpContext.Connection.RemoteIpAddress?.ToString();
        logger.LogInformation("[ICLOCK IN] GET /iclock/ping SN={SN} IP={IP}", SN, clientIp);
        // Touch presence via getrequest handler only when no Created cmds — always OK for ping.
        _ = SN;
        return Content("OK", "text/plain");
    }

    /// <summary>
    /// Device reports command execution result
    /// POST /iclock/devicecmd?SN=XXX&ID=123
    /// </summary>
    [HttpPost("devicecmd")]
    public async Task<IActionResult> DeviceCmd([FromQuery] string SN)
    {
        using var reader = new StreamReader(Request.Body, Encoding.UTF8);
        var body = await reader.ReadToEndAsync();
        
        logger.LogInformation("DeviceCmd receiving data from {SerialNumber}", SN);
        // Máy nhận nhiều lệnh một lần thì báo kết quả mỗi lệnh một dòng (ID=1&Return=0&CMD=..\nID=2&...). Trước đây cả
        // body bị tách theo '&' → chỉ lệnh đầu được ghi kết quả, các lệnh sau kẹt «Đã gửi» mãi.
        // Mỗi khối bắt đầu bằng dòng «ID=»; dòng phụ (INFO: ~DeviceName=…) đi theo khối của nó.
        var chunks = new List<string>();
        foreach (var raw in body.Split('\n'))
        {
            var line = raw.TrimEnd('\r');
            if (line.TrimStart().StartsWith("ID=", StringComparison.OrdinalIgnoreCase) || chunks.Count == 0)
                chunks.Add(line);
            else
                chunks[^1] += "\n" + line;
        }
        if (chunks.Count <= 1)
            return Content(await bus.Send(new DeviceCmdCommand(SN, body)), "text/plain");
        var response = "OK";
        foreach (var chunk in chunks.Where(c => !string.IsNullOrWhiteSpace(c)))
            response = await bus.Send(new DeviceCmdCommand(SN, chunk));
        return Content(response, "text/plain");
    }

}
