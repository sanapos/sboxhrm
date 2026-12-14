namespace ZKTecoADMS.Application.DTOs.Auth;

public record LoginRequest(
    string StoreCode,
    string UserName,
    string Password,
    string? ClientPlatform = null,
    string? DeviceKey = null,
    string? DeviceName = null,
    // Khóa máy cũ của các app SBOX khác trên cùng máy — máy chủ gộp về khóa chung (một máy = một suất thiết bị).
    List<string>? AliasKeys = null);

