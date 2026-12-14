using System.Security.Cryptography;
using System.Text;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Ghép máy bếp (SBOX KDS) bằng mã số / QR: quản lý tạo mã (10 phút, dùng một lần) gắn tài khoản vai Bếp, chi nhánh,
/// trạm; máy bếp gửi mã lên <c>POST api/auth/pair</c> nhận token của tài khoản bếp (cùng luồng tạo token như đăng
/// nhập, vẫn qua kiểm suất thiết bị truy cập). Không cần mật khẩu chủ trên máy bếp.
/// </summary>
public sealed class PosDevicePairingService(
    ZKTecoDbContext db,
    IAuthenticateService authenticate,
    IStoreLicenseLimitService license,
    IMemoryCache cache,
    UserManager<ApplicationUser>? userManager = null)
{
    public static readonly TimeSpan Lifetime = TimeSpan.FromMinutes(10);

    /// <summary>Sai quá số lần này trong 1 phút (theo IP) thì chặn.</summary>
    public const int MaxFailuresPerMinute = 5;

    public const string KitchenRole = "kitchen";

    public sealed record CreateRequest(
        Guid? KitchenUserId,
        bool CreateKitchenAccount,
        string? AccountName,
        Guid? BranchId,
        Guid? StationPrinterId);

    public sealed record CreateResult(
        Guid Id,
        string Code,
        string Token,
        DateTime ExpiresAt,
        int ExpiresInSeconds,
        Guid KitchenUserId,
        string KitchenUserName,
        string KitchenDisplayName,
        bool AccountCreated,
        Guid? BranchId,
        string? BranchName,
        Guid? StationPrinterId,
        string? StationName);

    public sealed record PairRequest(
        string? Code,
        string? Token,
        string? DeviceKey,
        string? DeviceName,
        string? ClientPlatform,
        List<string>? AliasKeys);

    public sealed record PairResult(
        string AccessToken,
        string RefreshToken,
        string StoreCode,
        string? StoreName,
        Guid? BranchId,
        Guid? StationPrinterId,
        string KitchenUserName,
        string KitchenDisplayName);

    // ── Mã ────────────────────────────────────────────────────────────────

    public static string HashToken(string token) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(token.Trim()))).ToLowerInvariant();

    static string NewCode() => RandomNumberGenerator.GetInt32(0, 100_000_000).ToString("D8");

    static string NewToken()
    {
        Span<byte> b = stackalloc byte[24];
        RandomNumberGenerator.Fill(b);
        return Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    }

    /// <summary>Đọc nội dung người dùng nhập / quét: mã 8 số, mã có dấu cách / gạch, hoặc «sboxpair:&lt;máy chủ&gt;|&lt;token&gt;».</summary>
    public static (string? Code, string? Token) ParseInput(string? code, string? token)
    {
        var t = (token ?? "").Trim();
        var c = (code ?? "").Trim();
        if (t.Length == 0 && c.StartsWith("sboxpair:", StringComparison.OrdinalIgnoreCase)) t = c;
        if (t.StartsWith("sboxpair:", StringComparison.OrdinalIgnoreCase))
        {
            var bar = t.LastIndexOf('|');
            t = bar >= 0 ? t[(bar + 1)..].Trim() : t["sboxpair:".Length..].Trim();
            c = "";
        }
        var digits = new string(c.Where(char.IsDigit).ToArray());
        return (digits.Length > 0 ? digits : null, t.Length > 0 ? t : null);
    }

    // ── Tạo mã (quản lý) ───────────────────────────────────────────────────

    /// <summary>Tài khoản vai Bếp của cửa hàng (đang hoạt động) để chọn khi tạo mã.</summary>
    public async Task<List<object>> KitchenAccountsAsync(Guid storeId, CancellationToken ct) =>
        (await db.Users.AsNoTracking().IgnoreQueryFilters()
            .Where(u => u.StoreId == storeId && u.IsActive && u.Role == nameof(Roles.Kitchen))
            .OrderBy(u => u.FirstName)
            .Select(u => new { u.Id, u.UserName, u.FirstName, u.LastName })
            .ToListAsync(ct))
        .Select(u => (object)new
        {
            id = u.Id,
            userName = u.UserName,
            displayName = DisplayName(u.LastName, u.FirstName, u.UserName),
        })
        .ToList();

    static string DisplayName(string? last, string? first, string? userName)
    {
        var full = $"{last} {first}".Trim();
        return full.Length > 0 ? full : userName ?? "";
    }

    public async Task<(CreateResult? Result, string? Error)> CreateAsync(
        Guid storeId, Guid actorUserId, string actorRole, bool actorIsOwner, CreateRequest req, CancellationToken ct)
    {
        string? branchName = null;
        if (req.BranchId is Guid bid)
        {
            branchName = await db.Branches.AsNoTracking().IgnoreQueryFilters()
                .Where(b => b.Id == bid && b.StoreId == storeId && b.Deleted == null)
                .Select(b => b.Name)
                .FirstOrDefaultAsync(ct);
            if (branchName == null) return (null, "Chi nhánh không thuộc cửa hàng.");
        }

        string? stationName = null;
        if (req.StationPrinterId is Guid pid)
        {
            stationName = await db.PosStorePrinters.AsNoTracking().IgnoreQueryFilters()
                .Where(p => p.Id == pid && p.StoreId == storeId && p.Deleted == null)
                .Select(p => p.Name)
                .FirstOrDefaultAsync(ct);
            if (stationName == null) return (null, "Trạm bếp (máy in) không thuộc cửa hàng.");
        }

        ApplicationUser? kitchen;
        var created = false;
        if (req.CreateKitchenAccount)
        {
            var deny = AccountRolePolicy.CanAssign(actorRole, actorIsOwner, nameof(Roles.Kitchen));
            if (deny != null) return (null, deny);
            if (userManager == null) return (null, "Không tạo được tài khoản bếp.");
            var limit = await license.CanAddUserAsync(storeId, ct);
            if (!limit.Ok) return (null, limit.Error);

            var label = (req.AccountName ?? "").Trim();
            if (label.Length == 0)
                label = "Bếp – " + (stationName ?? branchName ?? "máy bếp");
            if (label.Length > 100) label = label[..100];
            kitchen = new ApplicationUser
            {
                UserName = "bep-" + Convert.ToHexString(RandomNumberGenerator.GetBytes(4)).ToLowerInvariant(),
                FirstName = label,
                LastName = "",
                StoreId = storeId,
                ManagerId = actorUserId,
                Role = nameof(Roles.Kitchen),
                IsActive = true,
                EmailConfirmed = true,
                PhoneNumberConfirmed = true,
                CreatedAt = DateTime.UtcNow,
            };
            // Mật khẩu ngẫu nhiên không hiện ra: máy bếp đăng nhập bằng mã ghép; cần mật khẩu thì quản lý đặt lại.
            var password = Convert.ToBase64String(RandomNumberGenerator.GetBytes(18));
            var res = await userManager.CreateAsync(kitchen, password);
            if (!res.Succeeded) return (null, string.Join(" ", res.Errors.Select(e => e.Description)));
            var roleRes = await userManager.AddToRoleAsync(kitchen, nameof(Roles.Kitchen));
            if (!roleRes.Succeeded)
            {
                await userManager.DeleteAsync(kitchen);
                return (null, string.Join(" ", roleRes.Errors.Select(e => e.Description)));
            }
            created = true;
        }
        else
        {
            if (req.KitchenUserId is not Guid kid) return (null, "Chọn tài khoản bếp hoặc tạo nhanh tài khoản bếp.");
            kitchen = await db.Users.AsNoTracking().IgnoreQueryFilters()
                .FirstOrDefaultAsync(u => u.Id == kid && u.StoreId == storeId, ct);
            if (kitchen == null) return (null, "Không tìm thấy tài khoản bếp.");
            if (!kitchen.IsActive) return (null, "Tài khoản bếp đang bị khóa.");
            if (!string.Equals(kitchen.Role, nameof(Roles.Kitchen), StringComparison.OrdinalIgnoreCase))
                return (null, "Chỉ ghép máy bằng tài khoản vai «Bếp / Bar».");
        }

        var now = DateTime.UtcNow;
        // Mã số dùng chung mọi cửa hàng (máy bếp chỉ nhập mã) → không trùng mã còn hiệu lực.
        string code = NewCode();
        for (var i = 0; i < 8; i++)
        {
            var c = code;
            var taken = await db.PosDevicePairings.AsNoTracking().IgnoreQueryFilters()
                .AnyAsync(p => p.Code == c && p.UsedAt == null && p.ExpiresAt > now, ct);
            if (!taken) break;
            code = NewCode();
        }
        var token = NewToken();
        var row = new PosDevicePairing
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            BranchId = req.BranchId,
            Code = code,
            TokenHash = HashToken(token),
            Role = KitchenRole,
            StationPrinterId = req.StationPrinterId,
            KitchenUserId = kitchen.Id,
            ExpiresAt = now + Lifetime,
            CreatedByUserId = actorUserId,
            CreatedAt = now,
            CreatedBy = actorUserId.ToString(),
        };
        db.PosDevicePairings.Add(row);
        await db.SaveChangesAsync(ct);

        return (new CreateResult(row.Id, code, token, row.ExpiresAt, (int)Lifetime.TotalSeconds, kitchen.Id,
            kitchen.UserName ?? "", DisplayName(kitchen.LastName, kitchen.FirstName, kitchen.UserName), created,
            row.BranchId, branchName, row.StationPrinterId, stationName), null);
    }

    /// <summary>Hủy mã chưa dùng (quản lý đóng hộp QR).</summary>
    public async Task<bool> CancelAsync(Guid storeId, Guid id, CancellationToken ct)
    {
        var row = await db.PosDevicePairings.AsTracking().IgnoreQueryFilters()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.UsedAt == null, ct);
        if (row == null) return false;
        row.ExpiresAt = DateTime.UtcNow;
        row.UpdatedAt = DateTime.UtcNow;
        await db.SaveChangesAsync(ct);
        return true;
    }

    // ── Ghép (máy bếp, ẩn danh) ─────────────────────────────────────────────

    static string FailKey(string ip) => "pair-fail:" + ip;

    bool TooManyFailures(string ip) =>
        cache.TryGetValue(FailKey(ip), out FailCounter? f) && f != null && f.Count >= MaxFailuresPerMinute;

    sealed class FailCounter
    {
        public int Count;
    }

    void RecordFailure(string ip)
    {
        var key = FailKey(ip);
        if (!cache.TryGetValue(key, out FailCounter? f) || f == null)
        {
            f = new FailCounter();
            // Cửa sổ cố định 1 phút kể từ lần sai đầu tiên. MemoryCache có SizeLimit → phải đặt Size.
            cache.Set(key, f, new MemoryCacheEntryOptions
            {
                AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1),
                Size = 1,
            });
        }
        Interlocked.Increment(ref f.Count);
    }

    /// <summary>
    /// Đổi mã lấy token tài khoản bếp. <paramref name="ip"/> dùng đếm số lần sai (5 lần / phút thì chặn).
    /// Trả <c>Status</c>: 200 ok, 400 mã sai / hết hạn / đã dùng / vượt suất thiết bị, 429 sai quá nhiều.
    /// </summary>
    public async Task<(PairResult? Result, string? Error, int Status)> PairAsync(PairRequest req, string ip, CancellationToken ct)
    {
        if (TooManyFailures(ip))
            return (null, "Nhập sai mã quá nhiều lần. Vui lòng đợi 1 phút rồi thử lại.", StatusCodes.Status429TooManyRequests);

        var (code, token) = ParseInput(req.Code, req.Token);
        PosDevicePairing? row = null;
        if (token != null)
        {
            var hash = HashToken(token);
            row = await db.PosDevicePairings.AsNoTracking().IgnoreQueryFilters()
                .FirstOrDefaultAsync(p => p.TokenHash == hash, ct);
        }
        else if (code is { Length: 8 })
        {
            // Cùng mã có thể từng dùng ở lần trước (đã hết hạn) → lấy mã mới nhất.
            row = await db.PosDevicePairings.AsNoTracking().IgnoreQueryFilters()
                .Where(p => p.Code == code)
                .OrderByDescending(p => p.CreatedAt)
                .FirstOrDefaultAsync(ct);
        }

        if (row == null)
        {
            RecordFailure(ip);
            return (null, "Mã ghép không đúng.", StatusCodes.Status400BadRequest);
        }
        if (row.UsedAt != null)
        {
            RecordFailure(ip);
            return (null, "Mã ghép đã được dùng. Tạo mã mới trên máy quản lý.", StatusCodes.Status400BadRequest);
        }
        var now = DateTime.UtcNow;
        if (row.ExpiresAt <= now)
        {
            RecordFailure(ip);
            return (null, "Mã ghép đã hết hạn. Tạo mã mới trên máy quản lý.", StatusCodes.Status400BadRequest);
        }

        var store = await db.Stores.AsNoTracking().FirstOrDefaultAsync(s => s.Id == row.StoreId, ct);
        if (store == null || !store.IsActive || StoreLicenseHelper.IsExpired(store))
            return (null, StoreLicenseHelper.ExpiredMessage, StatusCodes.Status400BadRequest);
        if (store.IsLocked)
            return (null, StoreLicenseHelper.LockedMessage(store.LockReason), StatusCodes.Status400BadRequest);

        var user = await db.Users.IgnoreQueryFilters()
            .Include(u => u.Employee)
            .Include(u => u.Manager)
            .Include(u => u.Store)
            .FirstOrDefaultAsync(u => u.Id == row.KitchenUserId && u.StoreId == row.StoreId, ct);
        if (user == null || !user.IsActive)
            return (null, "Tài khoản bếp không còn hoạt động. Tạo mã mới trên máy quản lý.", StatusCodes.Status400BadRequest);
        if (!string.Equals(user.Role, nameof(Roles.Kitchen), StringComparison.OrdinalIgnoreCase))
            return (null, "Tài khoản của mã ghép không còn là vai «Bếp / Bar».", StatusCodes.Status400BadRequest);

        var deviceKey = (req.DeviceKey ?? "").Trim();
        if (deviceKey.Length > 80) deviceKey = deviceKey[..80];
        var deviceName = string.IsNullOrWhiteSpace(req.DeviceName) ? "SBOX KDS" : req.DeviceName.Trim();
        if (deviceName.Length > 200) deviceName = deviceName[..200];

        // Giữ mã (một lần) trước khi kiểm suất: hai máy cùng gửi một mã chỉ một máy được.
        var claimed = await db.PosDevicePairings.IgnoreQueryFilters()
            .Where(p => p.Id == row.Id && p.UsedAt == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.UsedAt, now)
                .SetProperty(p => p.UsedDeviceKey, deviceKey.Length == 0 ? null : deviceKey)
                .SetProperty(p => p.UsedDeviceName, deviceName), ct);
        if (claimed == 0)
            return (null, "Mã ghép đã được dùng. Tạo mã mới trên máy quản lý.", StatusCodes.Status400BadRequest);

        var access = await license.EnsureAccessAllowedAsync(
            row.StoreId, user.Id, string.IsNullOrWhiteSpace(req.ClientPlatform) ? "pos" : req.ClientPlatform,
            deviceKey, deviceName, req.AliasKeys, ct);
        if (!access.Ok)
        {
            // Trả mã lại: quản lý gỡ thiết bị cũ rồi máy bếp thử lại ngay, không phải tạo mã mới.
            await db.PosDevicePairings.IgnoreQueryFilters()
                .Where(p => p.Id == row.Id)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.UsedAt, (DateTime?)null)
                    .SetProperty(p => p.UsedDeviceKey, (string?)null)
                    .SetProperty(p => p.UsedDeviceName, (string?)null), ct);
            return (null, access.Error ?? "Không được phép đăng nhập từ thiết bị này.", StatusCodes.Status400BadRequest);
        }

        var auth = await authenticate.Authenticate(user, ct);
        if (!auth.IsSuccess || auth.Data == null)
            return (null, string.IsNullOrEmpty(auth.Message) ? "Không tạo được phiên đăng nhập." : auth.Message,
                StatusCodes.Status400BadRequest);

        return (new PairResult(auth.Data.AccessToken, auth.Data.RefreshToken, store.Code, store.Name,
            row.BranchId, row.StationPrinterId, user.UserName ?? "",
            DisplayName(user.LastName, user.FirstName, user.UserName)), null, StatusCodes.Status200OK);
    }
}
