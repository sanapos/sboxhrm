using System.Text.RegularExpressions;
using ZKTecoADMS.Application.CQRS;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Interfaces;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using ZKTecoADMS.Application.Settings;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Commands.Auth.Register;

public class RegisterCommandHandler(
    UserManager<ApplicationUser> userManager,
    IRepository<Store> storeRepository,
    IRepository<Department> departmentRepository,
    IRepository<Branch> branchRepository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    IRepository<Holiday> holidayRepository,
    IRepository<PenaltySetting> penaltySettingRepository,
    IRepository<Allowance> allowanceRepository,
    IRepository<Permission> permissionRepository,
    IRepository<RolePermission> rolePermissionRepository,
    IRepository<Agent> agentRepository,
    IRepository<ServicePackage> servicePackageRepository,
    IRepository<PosStoreSellSettings> sellSettingsRepository,
    IOptions<EmailSettings> emailSettings,
    IStoreAgentLinkService storeAgentLinkService,
    DbContext dbContext,
    IServiceScopeFactory scopeFactory,
    ILogger<RegisterCommandHandler> logger) : ICommandHandler<RegisterCommand, AppResponse<string>>
{
    public async Task<AppResponse<string>> Handle(RegisterCommand command, CancellationToken cancellationToken)
    {
        var request = command.RegisterRequest;
        var normalizedPhone = NormalizePhone(request.PhoneNumber);
        if (normalizedPhone.Length < 9)
        {
            return AppResponse<string>.Error("Số điện thoại không hợp lệ.");
        }

        // Any thay FindByEmailAsync: dữ liệu cũ có 2 tài khoản cùng email thì FindByEmailAsync ném lỗi (500).
        if (await Commands.Accounts.AccountContactGuard.EmailTakenAsync(userManager, request.Email, ct: cancellationToken))
        {
            return AppResponse<string>.Error("Email này đã được sử dụng.");
        }

        var userChoseCode = !string.IsNullOrWhiteSpace(request.StoreCode);
        var storeCode = StoreCodeRules.Sanitize(userChoseCode ? request.StoreCode : request.StoreName);

        var formatError = StoreCodeRules.FormatError(storeCode);
        if (formatError != null && (userChoseCode || storeCode.Length < StoreCodeRules.MinLength))
        {
            return AppResponse<string>.Error($"Mã doanh nghiệp không hợp lệ: {formatError}");
        }

        // Mã cũ của cửa hàng khác (đã đổi mã) cũng coi là đã dùng — vẫn đăng nhập được và giữ thư mục tệp cũ.
        async Task<bool> TakenAsync(string c) => await storeRepository.ExistsAsync(
            StoreCodeRules.UsesCode(c.ToLower()), cancellationToken);

        if (formatError != null || await TakenAsync(storeCode))
        {
            if (userChoseCode)
            {
                return AppResponse<string>.Error(
                    $"Mã cửa hàng '{storeCode}' đã tồn tại. Vui lòng chọn mã khác.");
            }
            // Mã tự sinh từ tên bị trùng / bị giữ → tự chọn mã còn trống thay vì báo lỗi
            var taken = (await storeRepository.GetAllAsync(
                    s => s.Code.ToLower().StartsWith(storeCode.Length > 3 ? storeCode.Substring(0, 3) : storeCode),
                    cancellationToken: cancellationToken))
                .Select(s => s.Code.ToLower()).ToHashSet();
            foreach (var prev in await storeRepository.GetAllAsync(x => x.PreviousCodes != null, cancellationToken: cancellationToken))
                taken.UnionWith(StoreCodeRules.ParsePrevious(prev.PreviousCodes));
            var alt = StoreCodeRules.Suggest(storeCode, request.StoreName, request.Province, c => taken.Contains(c), 1)
                .FirstOrDefault();
            if (alt == null)
                return AppResponse<string>.Error("Không tạo được mã doanh nghiệp tự động. Vui lòng tự nhập mã.");
            storeCode = alt;
        }

        var phoneConflict = await FindPhoneConflictMessageAsync(normalizedPhone, cancellationToken);
        if (phoneConflict != null)
        {
            return AppResponse<string>.Error(phoneConflict);
        }

        Guid? agentId = null;
        var rawAgentCode = FirstNonEmpty(
            request.AgentCode,
            request.Agent,
            request.Ref);
        if (!string.IsNullOrWhiteSpace(rawAgentCode))
        {
            var code = rawAgentCode.Trim().ToUpper();
            var agent = await agentRepository.GetSingleAsync(
                a => a.Code.ToUpper() == code && a.IsActive,
                cancellationToken: cancellationToken);
            if (agent == null)
            {
                return AppResponse<string>.Error(
                    $"Mã đại lý '{rawAgentCode}' không tồn tại hoặc đã ngừng hoạt động.");
            }

            agentId = agent.Id;
            var linkedStores = await storeRepository.CountAsync(
                s => s.AgentId == agent.Id,
                cancellationToken: cancellationToken);
            if (agent.MaxStores > 0 && linkedStores >= agent.MaxStores)
            {
                return AppResponse<string>.Error(
                    $"Đại lý '{agent.Code}' đã đạt giới hạn {agent.MaxStores} cửa hàng. Vui lòng liên hệ đại lý hoặc quản trị.");
            }
        }

        ServicePackage? selectedPackage = null;
        if (request.ServicePackageId.HasValue)
        {
            selectedPackage = await servicePackageRepository.GetSingleAsync(
                p => p.Id == request.ServicePackageId.Value && p.IsActive && p.IsPublic,
                cancellationToken: cancellationToken);
            if (selectedPackage == null)
            {
                return AppResponse<string>.Error(
                    "Gói dịch vụ được chọn không tồn tại, đã ngừng, hoặc không mở đăng ký công khai.");
            }
        }

        var userId = Guid.NewGuid();
        var storeId = Guid.NewGuid();
        var email = request.Email.Trim();
        var storeName = request.StoreName.Trim();
        // Lưu SĐT Việt Nam ở một dạng (0xxxxxxxxx) — đăng nhập bằng SĐT so được dù người dùng gõ +84 / 84 / 0.
        var phone = PhoneNumberRules.ToStorageForm(request.PhoneNumber);

        // Bao cả cửa hàng, dữ liệu mẫu và tài khoản chủ trong một transaction (UserManager dùng chung DbContext của
        // request): lỗi giữa chừng thì không để lại cửa hàng / tài khoản mồ côi («Email đã được sử dụng» lần sau).
        // Provider không hỗ trợ transaction (InMemory trong test) → dọn bằng tay.
        var tx = dbContext.Database.IsRelational()
            ? await dbContext.Database.BeginTransactionAsync(cancellationToken)
            : null;
        var started = false;

        try
        {
            var store = new Store
            {
                Id = storeId,
                Name = storeName,
                Code = storeCode,
                Province = request.Province.Trim(),
                Phone = phone,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
                OwnerId = null,
                AgentId = agentId,
                ServicePackageId = selectedPackage?.Id,
                TrialDays = StoreLicenseHelper.RegistrationTrialDays(selectedPackage),
                MaxUsers = selectedPackage?.MaxUsers ?? 10,
                MaxDevices = selectedPackage?.MaxDevices ?? 2,
                MaxAccessDevices = selectedPackage?.MaxAccessDevices ?? 0,
                AllowWeb = selectedPackage?.AllowWeb ?? true,
                AllowMobile = selectedPackage?.AllowMobile ?? true,
                MaxBranches = selectedPackage?.MaxBranches ?? 0,
                AllowFcm = selectedPackage?.AllowFcm ?? true,
                AllowedFcmCategories = selectedPackage?.AllowedFcmCategories ?? "[]",
                TrialStartDate = DateTime.UtcNow
            };
            started = true;
            await storeRepository.AddAsync(store, cancellationToken);

            if (agentId.HasValue)
            {
                var (linked, linkError) = await storeAgentLinkService.LinkStoreToAgentAsync(
                    storeId,
                    agentId.Value,
                    "register",
                    cancellationToken);
                if (!linked)
                {
                    await RollbackFailedRegistrationAsync(tx, storeId, userId);
                    return AppResponse<string>.Error(
                        linkError ?? "Không thể gán cửa hàng cho đại lý. Vui lòng thử lại.");
                }
            }

            await RunOptionalStepAsync(tx, "seed default departments", storeId, () =>
                StoreDefaultSetupSeeder.SeedDepartmentsIfEmptyAsync(
                    departmentRepository, storeId, "Register", cancellationToken), cancellationToken);

            await RunOptionalStepAsync(tx, "seed default branch", storeId, () =>
                StoreDefaultSetupSeeder.SeedDefaultBranchIfEmptyAsync(
                    branchRepository,
                    storeId,
                    request.StoreName,
                    city: request.Province,
                    phone: phone,
                    createdBy: "Register",
                    cancellationToken: cancellationToken), cancellationToken);

            await RunOptionalStepAsync(tx, "seed POS sell profile", storeId, async () =>
            {
                var profile = PosSellProfile.Retail;
                if (!string.IsNullOrWhiteSpace(request.SellProfile) &&
                    !PosSellProfileDefaults.TryParse(request.SellProfile, out profile))
                {
                    profile = PosSellProfile.Retail;
                }

                var existingSell = await sellSettingsRepository.GetSingleAsync(
                    s => s.StoreId == storeId,
                    cancellationToken: cancellationToken);
                if (existingSell == null)
                {
                    await sellSettingsRepository.AddAsync(
                        PosSellProfileDefaults.Create(storeId, "Register", profile),
                        cancellationToken);
                }
            }, cancellationToken);

            var user = new ApplicationUser
            {
                Id = userId,
                UserName = email,
                Email = email,
                PhoneNumber = phone,
                FirstName = storeName,
                LastName = "Owner",
                EmailConfirmed = true,
                PhoneNumberConfirmed = true,
                CreatedAt = DateTime.UtcNow,
                StoreId = storeId,
                Role = nameof(Roles.Admin)
            };
            UserPasswordVisibility.RememberPassword(user, request.Password);

            var result = await userManager.CreateAsync(user, request.Password);
            if (!result.Succeeded)
            {
                await RollbackFailedRegistrationAsync(tx, storeId, userId);
                return AppResponse<string>.Error(
                    result.Errors.Select(TranslateIdentityError));
            }

            var roleResult = await userManager.AddToRoleAsync(user, nameof(Roles.Admin));
            if (!roleResult.Succeeded)
            {
                await RollbackFailedRegistrationAsync(tx, storeId, userId);
                return AppResponse<string>.Error(
                    roleResult.Errors.Select(TranslateIdentityError));
            }

            store.OwnerId = userId;
            await storeRepository.UpdateAsync(store, cancellationToken);

            await RunOptionalStepAsync(tx, "seed default settings", storeId, () =>
                StoreDefaultSetupSeeder.SeedSettingsIfEmptyAsync(
                    storeId,
                    userId,
                    shiftTemplateRepository,
                    holidayRepository,
                    penaltySettingRepository,
                    allowanceRepository,
                    "Register",
                    cancellationToken), cancellationToken);

            // Quyền mẫu theo gói đã chọn khi đăng ký (HRM / POS / HRM + POS).
            await RunOptionalStepAsync(tx, "seed default role permissions", storeId, () =>
                StoreDefaultSetupSeeder.SeedRolePermissionsIfEmptyAsync(
                    permissionRepository,
                    rolePermissionRepository,
                    storeId,
                    cancellationToken,
                    selectedPackage?.AllowedModules is { Length: > 0 } json
                        ? System.Text.Json.JsonSerializer.Deserialize<List<string>>(json)
                        : null), cancellationToken);

            if (tx != null)
            {
                await tx.CommitAsync(cancellationToken);
            }
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Registration failed for store code {StoreCode}", storeCode);
            if (started)
            {
                await RollbackFailedRegistrationAsync(tx, storeId, userId);
            }

            return AppResponse<string>.Error(
                "Không thể hoàn tất đăng ký. Vui lòng thử lại sau hoặc liên hệ hỗ trợ.");
        }
        finally
        {
            if (tx != null) await tx.DisposeAsync();
        }

        // Email chào mừng + báo SuperAdmin chạy nền: SMTP chậm / treo không làm app (chờ ~10 giây) báo lỗi trong khi
        // cửa hàng đã tạo xong.
        QueueWelcomeFollowUps(email, storeName, storeCode, storeId);

        return AppResponse<string>.Success(
            $"Đăng ký cửa hàng thành công! Mã cửa hàng của bạn là: {storeCode}. Hãy ghi nhớ mã này để đăng nhập.");
    }

    /// <summary>
    /// Bước phụ (dữ liệu mẫu): lỗi chỉ ghi log, đăng ký vẫn tiếp tục. Trong transaction dùng savepoint — lệnh lỗi trên
    /// PostgreSQL làm hỏng cả transaction nếu không quay về savepoint. Bỏ các thay đổi đang chờ của bước lỗi khỏi
    /// ChangeTracker để SaveChanges sau không ghi lại chúng.
    /// </summary>
    private async Task RunOptionalStepAsync(
        IDbContextTransaction? tx,
        string step,
        Guid storeId,
        Func<Task> work,
        CancellationToken cancellationToken)
    {
        const string savepoint = "register_optional_step";
        if (tx != null) await tx.CreateSavepointAsync(savepoint, cancellationToken);
        try
        {
            await work();
            if (tx != null) await tx.ReleaseSavepointAsync(savepoint, cancellationToken);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogWarning(ex, "Could not {Step} for store {StoreId}", step, storeId);
            if (tx != null) await tx.RollbackToSavepointAsync(savepoint, CancellationToken.None);
            foreach (var entry in dbContext.ChangeTracker.Entries()
                         .Where(e => e.State is EntityState.Added or EntityState.Modified or EntityState.Deleted)
                         .ToList())
            {
                entry.State = EntityState.Detached;
            }
        }
    }

    private void QueueWelcomeFollowUps(string email, string storeName, string storeCode, Guid storeId)
    {
        var loginUrl = emailSettings.Value.ResetPasswordBaseUrl ?? "http://localhost:8080";
        _ = Task.Run(async () =>
        {
            // Scope riêng: DbContext / dịch vụ của request đã bị hủy khi request trả về.
            await using var scope = scopeFactory.CreateAsyncScope();
            var services = scope.ServiceProvider;

            try
            {
                var emailService = services.GetRequiredService<IEmailService>();
                var sent = await emailService.SendWelcomeEmailAsync(email, storeName, storeCode, loginUrl);
                if (sent)
                    logger.LogInformation("Welcome email sent to {Email} for store {StoreCode}", email, storeCode);
                else
                    logger.LogWarning("Welcome email to {Email} was not sent (store {StoreCode})", email, storeCode);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Failed to send welcome email to {Email}, but registration succeeded", email);
            }

            try
            {
                var users = services.GetRequiredService<UserManager<ApplicationUser>>();
                var superAdminIds = (await users.GetUsersInRoleAsync(nameof(Roles.SuperAdmin)))
                    .Select(u => u.Id).ToList();
                if (superAdminIds.Count > 0)
                {
                    await services.GetRequiredService<ISystemNotificationService>().CreateAndSendToUsersAsync(
                        targetUserIds: superAdminIds,
                        type: NotificationType.Info,
                        title: "Cửa hàng mới đăng ký",
                        // «Cửa hàng mới đăng ký» / «SBOX Cafe · Mã ABC123 · chu@x.com»
                        message: $"{storeName} · Mã {storeCode} · {email}",
                        relatedUrl: "/admin/stores",
                        relatedEntityId: storeId,
                        relatedEntityType: "Store",
                        categoryCode: "store");
                }
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Failed to notify SuperAdmins about new store registration {StoreCode}", storeCode);
            }
        });
    }

    /// <summary>
    /// Kiểm trùng SĐT toàn hệ thống. Lọc thô trong CSDL theo 2 số cuối (SĐT lưu có thể kèm dấu cách / chấm nên không
    /// so khớp chính xác được) rồi so dạng chuẩn trong bộ nhớ — không nạp toàn bộ SĐT về như trước.
    /// </summary>
    private async Task<string?> FindPhoneConflictMessageAsync(
        string normalizedPhone,
        CancellationToken cancellationToken)
    {
        var tail = normalizedPhone[^2..];
        var userPhones = await userManager.Users
            .Where(u => u.PhoneNumber != null && u.PhoneNumber.Trim().EndsWith(tail))
            .Select(u => u.PhoneNumber!)
            .ToListAsync(cancellationToken);
        if (userPhones.Any(p => NormalizePhone(p) == normalizedPhone))
        {
            return "Số điện thoại này đã được sử dụng.";
        }

        var storePhones = await storeRepository.GetAllAsync(
            s => s.Phone != null && s.Phone.Trim().EndsWith(tail),
            cancellationToken: cancellationToken);
        if (storePhones.Any(s => NormalizePhone(s.Phone!) == normalizedPhone))
        {
            return "Số điện thoại này đã được sử dụng cho cửa hàng khác.";
        }

        return null;
    }

    /// <summary>
    /// Hủy đăng ký dở dang. Có transaction → rollback là đủ. Không có (hoặc rollback lỗi) → xóa tay mọi thứ đã tạo:
    /// dữ liệu mẫu, cửa hàng, tài khoản chủ. Dùng CancellationToken.None — request có thể đã bị hủy.
    /// </summary>
    private async Task RollbackFailedRegistrationAsync(IDbContextTransaction? tx, Guid storeId, Guid userId)
    {
        var none = CancellationToken.None;
        if (tx != null)
        {
            try
            {
                await tx.RollbackAsync(none);
                dbContext.ChangeTracker.Clear();
                logger.LogWarning("Rolled back incomplete registration for store {StoreId}", storeId);
                return;
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "Transaction rollback failed for registration of store {StoreId}", storeId);
            }
        }

        // Các bản ghi đang theo dõi (Added lỗi / thực thể cửa hàng) sẽ xung đột với bản nạp lại để xóa.
        dbContext.ChangeTracker.Clear();

        async Task TryAsync(string what, Func<Task> work)
        {
            try { await work(); }
            catch (Exception ex)
            {
                logger.LogError(ex, "Failed to remove {What} of incomplete registration for store {StoreId}", what, storeId);
            }
        }

        // Dữ liệu mẫu trước (ca làm việc trỏ ManagerId về tài khoản chủ), rồi cửa hàng (OwnerId → tài khoản, Restrict),
        // cuối cùng tài khoản chủ (AspNetUserRoles xóa theo cascade).
        await TryAsync("shift templates", () => shiftTemplateRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("holidays", () => holidayRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("penalty settings", () => penaltySettingRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("allowances", () => allowanceRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("role permissions", () => rolePermissionRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("sell settings", () => sellSettingsRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("branches", () => branchRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("departments", () => departmentRepository.DeleteAsync(x => x.StoreId == storeId, none));
        await TryAsync("store", () => storeRepository.DeleteAsync(x => x.Id == storeId, none));
        await TryAsync("owner account", async () =>
        {
            var user = await userManager.FindByIdAsync(userId.ToString());
            if (user != null)
            {
                var deleted = await userManager.DeleteAsync(user);
                if (!deleted.Succeeded)
                    logger.LogError("Could not delete owner account {UserId}: {Errors}", userId,
                        string.Join("; ", deleted.Errors.Select(e => e.Description)));
            }
        });
        logger.LogWarning("Removed incomplete registration for store {StoreId}", storeId);
    }

    private static string? FirstNonEmpty(params string?[] values)
    {
        foreach (var value in values)
        {
            if (!string.IsNullOrWhiteSpace(value))
            {
                return value.Trim();
            }
        }

        return null;
    }

    private static string NormalizePhone(string? phone) => PhoneNumberRules.Normalize(phone);

    private static string TranslateIdentityError(IdentityError error)
    {
        return error.Code switch
        {
            "DuplicateUserName" or "DuplicateEmail" => "Email này đã được sử dụng.",
            "DuplicatePhoneNumber" => "Số điện thoại này đã được sử dụng.",
            "PasswordTooShort" => "Mật khẩu phải có ít nhất 6 ký tự.",
            "PasswordRequiresNonAlphanumeric" => "Mật khẩu cần có ký tự đặc biệt.",
            "PasswordRequiresDigit" => "Mật khẩu cần có ít nhất một chữ số.",
            "PasswordRequiresUpper" => "Mật khẩu cần có chữ hoa.",
            "PasswordRequiresLower" => "Mật khẩu cần có chữ thường.",
            _ => string.IsNullOrWhiteSpace(error.Description)
                ? "Không thể tạo tài khoản."
                : error.Description
        };
    }

    private static string GenerateStoreCode(string storeName) => SanitizeStoreCode(storeName);

    private static string SanitizeStoreCode(string input)
    {
        var code = input.ToLowerInvariant();
        code = RemoveVietnameseAccents(code);
        code = Regex.Replace(code, @"[^a-z0-9]", "");
        if (code.Length > 20) code = code[..20];
        return code;
    }

    private static string RemoveVietnameseAccents(string text)
    {
        string[] vietnameseChars =
        [
            "aàảãáạăằẳẵắặâầẩẫấậ",
            "dđ",
            "eèẻẽéẹêềểễếệ",
            "iìỉĩíị",
            "oòỏõóọôồổỗốộơờởỡớợ",
            "uùủũúụưừửữứự",
            "yỳỷỹýỵ"
        ];

        foreach (var chars in vietnameseChars)
        {
            for (var i = 1; i < chars.Length; i++)
            {
                text = text.Replace(chars[i], chars[0]);
            }
        }

        return text;
    }
}
