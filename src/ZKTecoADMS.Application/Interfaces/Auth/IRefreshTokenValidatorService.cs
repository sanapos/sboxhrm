namespace ZKTecoADMS.Application.Interfaces.Auth;

public interface IRefreshTokenValidatorService
{
    bool Validate(string refreshToken);

    /// <summary>Người dùng ghi trong mã làm mới (claim sub); null = mã kiểu cũ (không sub) hoặc không đọc được.</summary>
    Guid? ReadSubject(string refreshToken) => null;
}