using System.Globalization;
using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Filters;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// «Ai nhận thông báo gì»: chủ cửa hàng bật / tắt từng loại thông báo cho mọi nhân viên, một vai trò hoặc một nhân viên, ở mọi chi
/// nhánh hoặc riêng một chi nhánh. Chỉ chủ xem và sửa; tài khoản chủ không bị áp quy tắc.
/// </summary>
[ApiController]
[Route("api/notification-center/rules")]
[Authorize]
public sealed class NotificationRulesController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public sealed record BranchRow(Guid Id, string Name, bool IsHeadquarter);
    public sealed record RoleRow(string Key, string Name, int People);
    public sealed record PersonRow(Guid Id, string Name, string RoleKey, Guid? BranchId);
    public sealed record TopicRow(string Code, string Name, string? Description, int Order);
    public sealed record RulesDto(
        List<BranchRow> Branches, List<RoleRow> Roles, List<PersonRow> People, List<TopicRow> Topics,
        IReadOnlyList<NotificationRule> Rules);

    /// <param name="Role">Vai trò, chức danh riêng, hoặc «*» = mọi nhân viên. Bỏ trống khi có <paramref name="UserId"/>.</param>
    /// <param name="Values">Loại thông báo → bật / tắt mong muốn. Loại không gửi lên giữ nguyên.</param>
    public sealed record SaveRequest(Guid? BranchId, string? Role, Guid? UserId, Dictionary<string, bool>? Values);

    [HttpGet]
    public async Task<ActionResult<AppResponse<RulesDto>>> Get(CancellationToken ct) =>
        await DenyAsync(ct) ?? Ok(AppResponse<RulesDto>.Success(await BuildAsync(ct)));

    /// <summary>
    /// Đặt cho một đối tượng. Chỉ lưu loại khác với mức chung hơn (vai trò, mọi nhân viên, mọi chi nhánh) — đổi mức chung sau này thì
    /// nơi không đặt riêng đổi theo.
    /// </summary>
    [HttpPut]
    public async Task<ActionResult<AppResponse<RulesDto>>> Save([FromBody] SaveRequest req, CancellationToken ct)
    {
        if (await DenyAsync(ct) is { } denied) return denied;
        var storeId = RequiredStoreId;
        var data = await BuildAsync(ct);
        if (req.BranchId is Guid branch && data.Branches.All(b => b.Id != branch)) return Bad("Không tìm thấy chi nhánh.");

        string? roleKey;
        if (req.UserId is Guid user)
        {
            if (data.People.FirstOrDefault(p => p.Id == user) is not { } person) return Bad("Không tìm thấy nhân viên, hoặc tài khoản này là chủ cửa hàng.");
            roleKey = person.RoleKey;
        }
        else
        {
            roleKey = req.Role == NotificationRuleSet.Everyone
                ? NotificationRuleSet.Everyone
                : data.Roles.FirstOrDefault(r => r.Key.Equals(req.Role?.Trim(), StringComparison.OrdinalIgnoreCase))?.Key;
            if (roleKey == null) return Bad("Không tìm thấy vai trò này trong cửa hàng.");
        }

        var set = new NotificationRuleSet(data.Rules);
        var own = data.Topics.Select(t => t.Code).ToDictionary(
            code => code,
            code => req.Values != null && req.Values.TryGetValue(code, out var wanted)
                ? wanted != set.Inherited(req.UserId, roleKey, req.BranchId, code) ? wanted : (bool?)null
                : set.Own(req.UserId, roleKey, req.BranchId, code));
        await NotificationRuleSettings.ReplaceAsync(db, storeId, req.BranchId, req.UserId == null ? roleKey : null, req.UserId,
            own.Where(v => v.Value != null).ToDictionary(v => v.Key, v => v.Value!.Value), CurrentUserEmail, ct);
        return Ok(AppResponse<RulesDto>.Success(await BuildAsync(ct)));
    }

    ActionResult Bad(string message) => BadRequest(AppResponse<RulesDto>.Fail(message));

    async Task<ActionResult?> DenyAsync(CancellationToken ct) =>
        await NotifyRecipients.IsOwnerAsync(db, RequiredStoreId, CurrentUserId, CurrentUserRole, ct)
            ? null
            : StatusCode(403, AppResponse<RulesDto>.Fail("Chỉ chủ cửa hàng đặt được ai nhận thông báo gì."));

    async Task<RulesDto> BuildAsync(CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var branches = (await BranchStockService.GetStoreBranchesAsync(db, storeId, ct)).Where(b => b.IsActive).ToList();
        var owner = await db.Stores.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.Id == storeId).Select(s => s.OwnerId).FirstOrDefaultAsync(ct);
        string[] owners = [nameof(Roles.Admin), nameof(Roles.SuperAdmin), nameof(Roles.Agent)];
        var users = await db.Users.AsNoTracking()
            .Where(u => u.StoreId == storeId && u.IsActive && u.Id != owner && !owners.Contains(u.Role!))
            .Select(u => new { u.Id, u.FirstName, u.LastName, u.UserName, u.Role, u.PermissionRole }).ToListAsync(ct);
        var ids = users.Select(u => u.Id).ToList();
        var staff = (await db.Employees.IgnoreQueryFilters().AsNoTracking()
                .Where(e => e.StoreId == storeId && e.Deleted == null && e.ApplicationUserId != null && ids.Contains(e.ApplicationUserId.Value))
                .Select(e => new { UserId = e.ApplicationUserId!.Value, e.FirstName, e.LastName, e.BranchId }).ToListAsync(ct))
            .GroupBy(e => e.UserId).ToDictionary(g => g.Key, g => g.First());

        var byName = StringComparer.Create(CultureInfo.GetCultureInfo("vi-VN"), ignoreCase: true);
        var people = users.Select(u =>
        {
            var e = staff.GetValueOrDefault(u.Id);
            var name = $"{e?.LastName} {e?.FirstName}".Trim();
            if (name.Length == 0) name = $"{u.LastName} {u.FirstName}".Trim();
            return new PersonRow(u.Id, name.Length > 0 ? name : u.UserName ?? "—",
                NotificationMutes.RoleKey(u.Role, u.PermissionRole) ?? nameof(Roles.User), e?.BranchId);
        }).OrderBy(p => p.Name, byName).ToList();

        var keys = people.Select(p => p.RoleKey).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var titles = (await db.RolePermissions.IgnoreQueryFilters().AsNoTracking()
                .Where(r => r.StoreId == storeId && keys.Contains(r.RoleName) && r.RoleDisplayName != "")
                .Select(r => new { r.RoleName, r.RoleDisplayName }).Distinct().ToListAsync(ct))
            .Where(r => !r.RoleDisplayName.Equals(r.RoleName, StringComparison.OrdinalIgnoreCase))
            .GroupBy(r => r.RoleName, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First().RoleDisplayName, StringComparer.OrdinalIgnoreCase);
        var roles = keys
            .Select(k => new RoleRow(k, titles.GetValueOrDefault(k) ?? ActivityLabels.Role(k) ?? k,
                people.Count(p => p.RoleKey.Equals(k, StringComparison.OrdinalIgnoreCase))))
            .OrderBy(r => StoreTitleHelper.IsSystemRole(r.Key) ? 0 : 1)
            .ThenByDescending(r => r.People).ThenBy(r => r.Name, byName).ToList();

        var topics = NotificationTopics.From(await db.NotificationCategories.AsNoTracking()
            .Where(c => c.StoreId == null || c.StoreId == storeId).ToListAsync(ct));
        return new RulesDto(
            branches.Count < 2 ? [] : branches.Select(b => new BranchRow(b.Id, b.Name, b.IsHeadquarter)).ToList(),
            roles, people, topics.Select(t => new TopicRow(t.Code, t.Name, t.Description, t.Order)).ToList(),
            (await NotificationRuleSettings.GetAsync(db, storeId, ct)).Rules);
    }
}
