using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Tests;

public sealed class WindowsReleaseTests : IDisposable
{
    readonly string _root = Path.Combine(Path.GetTempPath(), "sbox-win-" + Guid.NewGuid().ToString("N"));
    string Downloads => Path.Combine(_root, "downloads");

    public WindowsReleaseTests() => Directory.CreateDirectory(Downloads);
    public void Dispose() => Directory.Delete(_root, true);

    AppReleaseController Controller()
    {
        var http = new DefaultHttpContext();
        http.Request.Host = new HostString("sboxpos.com");
        http.Request.Headers["X-Forwarded-Proto"] = "https";
        return new AppReleaseController(new Env { WebRootPath = _root }, NullLogger<AppReleaseController>.Instance)
        {
            ControllerContext = new ControllerContext { HttpContext = http },
        };
    }

    AppResponse<AppReleaseController.PrintAgentReleaseDto> Get(string app) =>
        (AppResponse<AppReleaseController.PrintAgentReleaseDto>)((OkObjectResult)Controller().GetWindowsRelease(app).Result!).Value!;

    [Fact]
    public void ChiBaoCoBanKhiCoCaTepCai()
    {
        File.WriteAllText(Path.Combine(Downloads, "sbox-windows-pos-release.json"),
            "\uFEFF{\"versionName\":\"1.0.731\",\"versionCode\":14731,\"releaseNotes\":\"Sửa in\"}");
        Assert.False(Get("pos").IsSuccess);
        Assert.IsType<NotFoundObjectResult>(Controller().DownloadWindowsSetup("pos"));

        File.WriteAllBytes(Path.Combine(Downloads, "sbox-windows-pos-setup.exe"), new byte[12]);
        var r = Get("POS");
        Assert.True(r.IsSuccess);
        Assert.Equal(14731, r.Data!.VersionCode);
        Assert.Equal("https://sboxpos.com/api/app/windows-setup?app=pos", r.Data.DownloadUrl);
        Assert.Equal(12, r.Data.FileBytes);
        Assert.IsType<PhysicalFileResult>(Controller().DownloadWindowsSetup("pos"));
        Assert.False(Get("sbox").IsSuccess);
    }

    [Theory]
    [InlineData("../../appsettings")]
    [InlineData("")]
    [InlineData("hrm")]
    public void TenLaBiTuChoi(string app)
    {
        Assert.False(Get(app).IsSuccess);
        Assert.IsType<NotFoundObjectResult>(Controller().DownloadWindowsSetup(app));
    }

    sealed class Env : IWebHostEnvironment
    {
        public string WebRootPath { get; set; } = "";
        public IFileProvider WebRootFileProvider { get; set; } = new NullFileProvider();
        public string ApplicationName { get; set; } = "";
        public IFileProvider ContentRootFileProvider { get; set; } = new NullFileProvider();
        public string ContentRootPath { get; set; } = "";
        public string EnvironmentName { get; set; } = "";
    }
}
