using System.Security.Claims;
using ZKTecoADMS.Application.CQRS;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Application.Commands.Auth.Logout;

/// <summary>Đăng xuất MÁY NÀY: thu hồi mã làm mới máy gửi lên (không đụng phiên các máy khác).</summary>
public record LogoutCommand(ClaimsPrincipal User, string? RefreshToken = null) : ICommand<AppResponse<bool>>;
