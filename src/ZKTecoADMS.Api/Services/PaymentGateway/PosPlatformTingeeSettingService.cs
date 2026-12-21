using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

public sealed record TingeeOpenApiAuth(string ClientId, string Secret, string BaseUrl);

public interface IPosPlatformTingeeSettingService
{
    Task<PlatformTingeeSettingDto> GetSettingsAsync(CancellationToken ct = default);
    Task<PlatformTingeeSettingDto> UpsertSettingsAsync(
        PlatformTingeeSettingUpsertRequest req, string? actor, CancellationToken ct = default);
    Task<string?> ResolveWebhookSecretAsync(CancellationToken ct = default);
    Task<TingeeOpenApiAuth> RequireOpenApiAuthAsync(CancellationToken ct = default);
    string ResolveApiBaseUrl(PlatformTingeeSettingDto? settings = null);
    /// <summary>Tài khoản SBOX nhận tiền mua gói lượt (null = SuperAdmin chưa cấu hình đủ).</summary>
    Task<(string BankCode, string AccountNumber, string? AccountName)?> GetCreditReceiveAccountAsync(CancellationToken ct = default);
}

public sealed record PlatformTingeeSettingUpsertRequest(
    bool? TingeeEnabled,
    string? TingeeClientId,
    string? TingeeSecretKey,
    string? TingeeWebhookSecret,
    string? ApiEnvironment,
    string? ApiBaseUrlOverride,
    string? DefaultVaAccountNumber,
    string? CreditBankCode = null,
    string? CreditAccountName = null);

public sealed class PosPlatformTingeeSettingService(
    ZKTecoDbContext db,
    IConfiguration configuration,
    Microsoft.AspNetCore.Http.IHttpContextAccessor http) : IPosPlatformTingeeSettingService
{
    static readonly Guid SingletonId = Guid.Parse("00000000-0000-0000-0000-000000000002");

    public async Task<PlatformTingeeSettingDto> GetSettingsAsync(CancellationToken ct = default)
    {
        var row = await GetOrCreateAsync(ct);
        return Map(row) with
        {
            CreditBankCode = await GetGlobalAsync(CreditBankKey, ct),
            CreditAccountName = await GetGlobalAsync(CreditNameKey, ct),
        };
    }

    public async Task<PlatformTingeeSettingDto> UpsertSettingsAsync(
        PlatformTingeeSettingUpsertRequest req, string? actor, CancellationToken ct = default)
    {
        var row = await GetOrCreateAsync(ct);
        if (req.TingeeEnabled.HasValue) row.TingeeEnabled = req.TingeeEnabled.Value;
        if (req.TingeeClientId != null) row.TingeeClientId = req.TingeeClientId.Trim();
        if (!string.IsNullOrWhiteSpace(req.TingeeSecretKey))
            row.TingeeSecretKey = req.TingeeSecretKey.Trim();
        if (!string.IsNullOrWhiteSpace(req.TingeeWebhookSecret))
            row.TingeeWebhookSecret = req.TingeeWebhookSecret.Trim();
        if (!string.IsNullOrWhiteSpace(req.ApiEnvironment))
            row.ApiEnvironment = req.ApiEnvironment.Trim();
        if (req.ApiBaseUrlOverride != null)
            row.ApiBaseUrlOverride = string.IsNullOrWhiteSpace(req.ApiBaseUrlOverride)
                ? null
                : req.ApiBaseUrlOverride.Trim();
        if (req.DefaultVaAccountNumber != null)
            row.DefaultVaAccountNumber = req.DefaultVaAccountNumber.Trim();
        if (req.CreditBankCode != null) await SetGlobalAsync(CreditBankKey, req.CreditBankCode.Trim(), actor, ct);
        if (req.CreditAccountName != null) await SetGlobalAsync(CreditNameKey, req.CreditAccountName.Trim(), actor, ct);
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = actor;
        await db.SaveChangesAsync(ct);
        return await GetSettingsAsync(ct);
    }

    const string CreditBankKey = "PlatformCredit.BankCode";
    const string CreditNameKey = "PlatformCredit.AccountName";

    async Task<string?> GetGlobalAsync(string key, CancellationToken ct) =>
        await db.AppSettings.AsNoTracking()
            .Where(x => x.Key == key && x.StoreId == null && x.Deleted == null)
            .Select(x => x.Value).FirstOrDefaultAsync(ct);

    async Task SetGlobalAsync(string key, string value, string? actor, CancellationToken ct)
    {
        var row = await db.AppSettings.AsTracking()
            .FirstOrDefaultAsync(x => x.Key == key && x.StoreId == null && x.Deleted == null, ct);
        if (row == null)
        {
            db.AppSettings.Add(new AppSettings
            {
                Id = Guid.NewGuid(),
                Key = key,
                Value = value,
                Group = "PlatformCredit",
                Description = "Tài khoản SBOX nhận tiền mua gói lượt thông báo",
                IsPublic = false,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = actor,
            });
            return;
        }
        row.Value = value;
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = actor;
    }

    public async Task<(string BankCode, string AccountNumber, string? AccountName)?> GetCreditReceiveAccountAsync(
        CancellationToken ct = default)
    {
        var va = await db.PosPlatformTingeeSettings.AsNoTracking()
            .Where(x => x.Id == SingletonId && x.Deleted == null)
            .Select(x => x.DefaultVaAccountNumber).FirstOrDefaultAsync(ct);
        var bank = await GetGlobalAsync(CreditBankKey, ct);
        if (string.IsNullOrWhiteSpace(va) || string.IsNullOrWhiteSpace(bank)) return null;
        var name = await GetGlobalAsync(CreditNameKey, ct);
        return (bank.Trim(), va.Trim(), string.IsNullOrWhiteSpace(name) ? null : name.Trim());
    }

    public async Task<string?> ResolveWebhookSecretAsync(CancellationToken ct = default)
    {
        var row = await db.PosPlatformTingeeSettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == SingletonId && x.Deleted == null, ct);
        if (row == null) return null;
        var secret = row.TingeeWebhookSecret ?? row.TingeeSecretKey;
        return string.IsNullOrWhiteSpace(secret) ? null : secret;
    }

    public async Task<TingeeOpenApiAuth> RequireOpenApiAuthAsync(CancellationToken ct = default)
    {
        var row = await GetOrCreateAsync(ct);
        var secret = (row.TingeeSecretKey ?? "").Trim();
        var clientId = (row.TingeeClientId ?? "").Trim();
        if (!row.TingeeEnabled)
            throw new InvalidOperationException("SuperAdmin chưa bật Tingee platform.");
        if (clientId.Length == 0 || secret.Length == 0)
            throw new InvalidOperationException("Thiếu Client ID / Secret Token Tingee master.");
        return new TingeeOpenApiAuth(clientId, secret, ResolveApiBaseUrl(Map(row)));
    }

    public string ResolveApiBaseUrl(PlatformTingeeSettingDto? settings = null)
    {
        if (!string.IsNullOrWhiteSpace(settings?.ApiBaseUrlOverride))
            return settings.ApiBaseUrlOverride!.TrimEnd('/');

        var env = (settings?.ApiEnvironment ?? "Production").Trim();
        if (env.Equals("UAT", StringComparison.OrdinalIgnoreCase)
            || env.Equals("Sandbox", StringComparison.OrdinalIgnoreCase))
        {
            return configuration["Tingee:UatApiBaseUrl"]?.TrimEnd('/')
                ?? "https://uat-open-api.tingee.vn/v1";
        }

        return configuration["Tingee:ProductionApiBaseUrl"]?.TrimEnd('/')
            ?? "https://open-api.tingee.vn/v1";
    }

    async Task<PosPlatformTingeeSetting> GetOrCreateAsync(CancellationToken ct)
    {
        var row = await db.PosPlatformTingeeSettings.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == SingletonId && x.Deleted == null, ct);
        if (row != null) return row;

        row = new PosPlatformTingeeSetting
        {
            Id = SingletonId,
            ApiEnvironment = "Production",
            IsActive = true,
            CreatedBy = "system",
        };
        db.PosPlatformTingeeSettings.Add(row);

        // Bootstrap từ credentials legacy per-store (migration mềm).
        var legacy = await db.PosPaymentGatewaySettings.AsNoTracking()
            .Where(x => x.TingeeEnabled && x.Deleted == null && x.TingeeClientId != null)
            .OrderByDescending(x => x.UpdatedAt ?? x.CreatedAt)
            .FirstOrDefaultAsync(ct);
        if (legacy != null)
        {
            row.TingeeEnabled = true;
            row.TingeeClientId = legacy.TingeeClientId;
            row.TingeeSecretKey = legacy.TingeeSecretKey;
            row.TingeeWebhookSecret = legacy.TingeeWebhookSecret ?? legacy.TingeeSecretKey;
            row.DefaultVaAccountNumber = legacy.TingeeVaAccountNumber;
        }

        await db.SaveChangesAsync(ct);
        return row;
    }

    // URL webhook hiện cho SuperAdmin dán vào cổng Tingee — của CHÍNH máy chủ này (trước đây luôn ghi sboxhrm.com,
    // kể cả khi xem trên sboxpos.com).
    PlatformTingeeSettingDto Map(PosPlatformTingeeSetting s) => new(
        s.TingeeEnabled,
        s.TingeeClientId,
        !string.IsNullOrWhiteSpace(s.TingeeSecretKey),
        !string.IsNullOrWhiteSpace(s.TingeeWebhookSecret),
        s.ApiEnvironment,
        s.ApiBaseUrlOverride,
        s.DefaultVaAccountNumber,
        TingeePublicUrl.WebhookUrl(configuration, http.HttpContext));
}
