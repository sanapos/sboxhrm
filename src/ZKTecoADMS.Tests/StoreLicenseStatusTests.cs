using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Tests;

public class StoreLicenseStatusTests
{
    /// <summary>Trang quản trị cũng hỏi trạng thái gói; tài khoản không thuộc cửa hàng nào thì trả rỗng, không ném lỗi 500.</summary>
    [Fact]
    public async Task Tai_khoan_khong_thuoc_cua_hang_thi_tra_rong()
    {
        var c = new StoreLicenseController(null!)
        {
            ControllerContext = new ControllerContext
            {
                HttpContext = new DefaultHttpContext
                {
                    User = new ClaimsPrincipal(new ClaimsIdentity([new Claim(ClaimTypes.NameIdentifier, Guid.NewGuid().ToString()),
                        new Claim(ClaimTypes.Role, "SuperAdmin")], "test")),
                },
            },
        };
        var ok = Assert.IsType<OkObjectResult>((await c.GetLicenseStatus(default)).Result);
        Assert.Null(Assert.IsType<AppResponse<object>>(ok.Value).Data);
    }
}
