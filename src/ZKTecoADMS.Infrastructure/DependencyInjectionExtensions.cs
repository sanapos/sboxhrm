using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.Tokens;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure.Interceptors;
using ZKTecoADMS.Infrastructure.Services.Auth;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Application.Settings;
using System.Text;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure.Repositories;
using Microsoft.AspNetCore.Authorization;
using ZKTecoADMS.Core.Services;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Core.Services.DeviceOperations;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services.DeviceOperations;

namespace ZKTecoADMS.Infrastructure;

public static class DependencyInjectionExtensions
{
    /// <summary>Kết quả kiểm tra phiên giữ tạm 20 giây (xem OnTokenValidated).</summary>
    private sealed record AuthCheck(bool Active, DateTime? StoreSessionsRevokedAt, string? SecurityStamp);

    public static IServiceCollection AddInfrastructure(this IServiceCollection services, IConfiguration configuration)
    {
        var connectionString = configuration.GetConnectionString("DefaultConnection");
        // Append connection pool sizing if not already configured
        if (!string.IsNullOrEmpty(connectionString) && !connectionString.Contains("Maximum Pool Size", StringComparison.OrdinalIgnoreCase))
        {
            connectionString += "Maximum Pool Size=1000;Minimum Pool Size=50;Connection Idle Lifetime=600;Connection Pruning Interval=10;";
        }
        var jwtSettings = configuration.GetSection("JwtSettings").Get<JwtSettings>();
        ArgumentNullException.ThrowIfNull(jwtSettings, "JwtSettings was missed !");

        services.AddScoped<ZKTecoDbInitializer>();

        // Redis distributed cache for cross-instance data sharing
        var redisConnectionString = configuration.GetConnectionString("Redis") ?? "localhost:6379";
        services.AddStackExchangeRedisCache(options =>
        {
            options.Configuration = redisConnectionString;
            options.InstanceName = "ZKTeco_";
        });

        // Add services to the container.
        services.AddScoped<AuditableEntityInterceptor>();
        services.AddScoped<ActivityAuditCollector>();
        services.AddScoped<ActivityAuditInterceptor>();
        services.AddScoped<ZKTecoADMS.Application.Interfaces.IBranchContext, ZKTecoADMS.Application.Interfaces.BranchContext>();
        services.AddScoped<BranchStockInterceptor>();
        services.AddSingleton<CashSourceInterceptor>();
        services.AddDbContext<ZKTecoDbContext>((sp, options) =>
        {
            var auditableInterceptor = sp.GetRequiredService<AuditableEntityInterceptor>();
            
            options.UseNpgsql(connectionString, builder =>
                {
                    builder.MigrationsAssembly(typeof(ZKTecoDbContext).Assembly.GetName().Name);
                    builder.UseQuerySplittingBehavior(QuerySplittingBehavior.SplitQuery);
                    builder.MaxBatchSize(100);
                    builder.CommandTimeout(120);
                })
                .AddInterceptors(auditableInterceptor, sp.GetRequiredService<ActivityAuditInterceptor>(),
                    // Phiếu thu / chi: gắn nguồn + chi nhánh chứng từ gốc trước khi gán chi nhánh mặc định.
                    sp.GetRequiredService<CashSourceInterceptor>(),
                    sp.GetRequiredService<BranchStockInterceptor>())
                .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking);
        });
        services.AddScoped<DbContext>(sp => sp.GetRequiredService<ZKTecoDbContext>());
        services.AddAppIdentity();
        services.AddJwtConfiguration(jwtSettings);
        services.AddApplicationServices();
        services.AddCorsPolicy(jwtSettings);

        return services;
    }

    private static IServiceCollection AddJwtConfiguration(this IServiceCollection services, JwtSettings jwtSettings)
    {
        // Khoá ký phải đặt qua biến môi trường (JwtSettings__AccessTokenSecret / RefreshTokenSecret),
        // không lấy từ appsettings trong git. Thiếu / quá ngắn → dừng khởi động thay vì chạy với khoá đoán được.
        foreach (var (name, secret) in new[] { ("AccessTokenSecret", jwtSettings.AccessTokenSecret), ("RefreshTokenSecret", jwtSettings.RefreshTokenSecret) })
            if (string.IsNullOrWhiteSpace(secret) || Encoding.UTF8.GetByteCount(secret) < 32)
                throw new InvalidOperationException($"JwtSettings:{name} chưa đặt hoặc ngắn hơn 32 byte — đặt qua biến môi trường JwtSettings__{name}.");

        services.AddAuthentication(options =>
                {
                    options.DefaultAuthenticateScheme = JwtBearerDefaults.AuthenticationScheme;
                    options.DefaultChallengeScheme = JwtBearerDefaults.AuthenticationScheme;
                    options.DefaultScheme = JwtBearerDefaults.AuthenticationScheme;
                    options.DefaultForbidScheme = JwtBearerDefaults.AuthenticationScheme;
                })
                .AddJwtBearer(options =>
                {
                    options.UseSecurityTokenValidators = true;
                    options.TokenValidationParameters = new TokenValidationParameters
                    {
                        ValidateIssuerSigningKey = true,
                        ValidateIssuer = true,
                        ValidateAudience = true,
                        ValidateLifetime = true,
                        IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(jwtSettings.AccessTokenSecret)),
                        ValidIssuer = jwtSettings.Issuer,
                        ValidAudience = jwtSettings.Audience,
                        ClockSkew = TimeSpan.Zero,
                        RoleClaimType = ClaimTypes.Role
                    };

                    // SignalR sends JWT via query string "access_token" for WebSocket connections
                    options.Events = new JwtBearerEvents
                    {
                        OnMessageReceived = context =>
                        {
                            var accessToken = context.Request.Query["access_token"];
                            var path = context.HttpContext.Request.Path;
                            if (!string.IsNullOrEmpty(accessToken) && path.StartsWithSegments("/hubs"))
                            {
                                context.Token = accessToken;
                            }
                            return Task.CompletedTask;
                        },
                        OnTokenValidated = async context =>
                        {
                            var userId = context.Principal?.FindFirstValue(ClaimTypes.NameIdentifier);
                            if (string.IsNullOrEmpty(userId))
                            {
                                context.Fail("Invalid token principal.");
                                return;
                            }

                            // Hai truy vấn dưới đây từng chạy cho MỌI request có token (tài khoản còn hoạt động? cửa
                            // hàng có thu hồi phiên?). Giữ kết quả 20 giây theo tài khoản: máy bán gọi vài request mỗi
                            // giây chỉ còn tốn 2 truy vấn mỗi 20 giây. Đánh đổi: khóa tài khoản / thu hồi phiên có
                            // hiệu lực sau tối đa 20 giây thay vì ngay lập tức.
                            var cache = context.HttpContext.RequestServices.GetService<IMemoryCache>();
                            var cacheKey = "auth-check:" + userId; // = AuthSessionCache.Key — xóa khi đổi vai trò / mật khẩu / khóa
                            AuthCheck? check = null;
                            if (cache != null && cache.TryGetValue(cacheKey, out AuthCheck? cached)) check = cached;
                            if (check == null)
                            {
                                var userManager = context.HttpContext.RequestServices
                                    .GetRequiredService<UserManager<ApplicationUser>>();
                                var user = await userManager.FindByIdAsync(userId);
                                DateTime? storeRevokedAt = null;
                                if (user is { IsActive: true, StoreId: Guid userStoreId })
                                {
                                    var db = context.HttpContext.RequestServices
                                        .GetRequiredService<ZKTecoDbContext>();
                                    storeRevokedAt = await db.Stores.AsNoTracking()
                                        .Where(s => s.Id == userStoreId)
                                        .Select(s => s.SessionsRevokedAt)
                                        .FirstOrDefaultAsync();
                                }
                                check = new AuthCheck(user is { IsActive: true }, storeRevokedAt, user?.SecurityStamp);
                                cache?.Set(cacheKey, check, new MemoryCacheEntryOptions
                                {
                                    AbsoluteExpirationRelativeToNow = TimeSpan.FromSeconds(20),
                                    Size = 1,
                                });
                            }

                            if (!check.Active)
                            {
                                context.Fail("Tài khoản đã bị vô hiệu hóa.");
                                return;
                            }

                            // Đổi vai trò / đặt lại mật khẩu đổi SecurityStamp → mã truy cập cũ (còn vai trò cũ, sống
                            // tới 60 phút) bị từ chối; app làm mới mã (nếu phiên chưa bị thu hồi) để nhận vai trò mới.
                            if (!Services.Auth.AuthSessionCache.StampMatches(
                                    context.Principal?.FindFirstValue(Services.Auth.AuthSessionCache.SecurityStampClaim),
                                    check.SecurityStamp))
                            {
                                context.Fail("Phiên đăng nhập đã hết hiệu lực do tài khoản vừa thay đổi. Vui lòng đăng nhập lại.");
                                return;
                            }

                            var revokedAt = check.StoreSessionsRevokedAt;
                            if (revokedAt == null) return;

                            var iatRaw = context.Principal?.FindFirst(JwtRegisteredClaimNames.Iat)?.Value;
                            long? issuedUnix = long.TryParse(iatRaw, out var unix) ? unix : null;
                            var revokedUnix = new DateTimeOffset(
                                DateTime.SpecifyKind(revokedAt.Value, DateTimeKind.Utc)).ToUnixTimeSeconds();
                            if (issuedUnix == null || issuedUnix < revokedUnix)
                                context.Fail("Phiên đăng nhập đã được thu hồi. Vui lòng đăng nhập lại.");
                        },
                        OnAuthenticationFailed = context =>
                        {
                            var path = context.HttpContext.Request.Path;
                            if (path.StartsWithSegments("/hubs"))
                            {
                                var logger = context.HttpContext.RequestServices
                                    .GetRequiredService<ILoggerFactory>()
                                    .CreateLogger("SignalR.Auth");
                                logger.LogWarning("📡 SignalR auth failed for {Path}: {Error}", 
                                    path, context.Exception?.Message);
                            }
                            return Task.CompletedTask;
                        }
                    };
                });

        services.AddAuthorization(options =>
        {
            options.AddPolicy(PolicyNames.AdminOnly,
                    policy => policy.RequireRole(nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.SuperAdmin), nameof(Roles.Agent)));

            options.AddPolicy(PolicyNames.AtLeastAdmin,
                    policy => policy.RequireRole(nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.SuperAdmin), nameof(Roles.Agent)));

            options.AddPolicy(PolicyNames.AtLeastManager,
                    policy => policy.RequireRole(nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.Manager), nameof(Roles.SuperAdmin), nameof(Roles.Agent), nameof(Roles.DepartmentHead)));
            
            options.AddPolicy(PolicyNames.ManagerOrAccountant,
                    policy => policy.RequireRole(nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.Manager), nameof(Roles.SuperAdmin), nameof(Roles.Agent), nameof(Roles.DepartmentHead), nameof(Roles.Accountant)));

            options.AddPolicy(PolicyNames.AtLeastEmployee,
                policy => policy.RequireRole(
                    nameof(Roles.Admin),
                    nameof(Roles.Director),
                    nameof(Roles.Manager),
                    nameof(Roles.Employee),
                    nameof(Roles.Cashier),
                    nameof(Roles.Waiter),
                    nameof(Roles.Kitchen),
                    nameof(Roles.User),
                    nameof(Roles.SuperAdmin),
                    nameof(Roles.Agent),
                    nameof(Roles.DepartmentHead),
                    nameof(Roles.Accountant)));

            options.AddPolicy(PolicyNames.HourlyEmployeeOnly,
                policy => policy.RequireAssertion(context =>
                {
                    var employmentTypeClaim = context.User.FindFirst(c => c.Type == "employeeType");
                    return employmentTypeClaim != null && employmentTypeClaim.Value == EmploymentType.Hourly.ToString();
                }).RequireRole(nameof(Roles.Employee)));
        });

        services.AddAuthorizationBuilder()
                .SetDefaultPolicy(new AuthorizationPolicyBuilder()
                .RequireAuthenticatedUser()
                .AddAuthenticationSchemes(JwtBearerDefaults.AuthenticationScheme)
                .Build());

        return services;
    }

    private static IServiceCollection AddAppIdentity(this IServiceCollection services)
    {
        services.AddIdentity<ApplicationUser, IdentityRole<Guid>>(options =>
                {
                    // Configuration for authentication fields
                    options.SignIn.RequireConfirmedEmail = true;
                    options.Password.RequireDigit = false;
                    options.Password.RequiredLength = 6;
                    options.Password.RequireNonAlphanumeric = false;
                    options.Password.RequireUppercase = false;
                    options.Password.RequireLowercase = false;
                    // Account lockout configuration
                    options.Lockout.MaxFailedAccessAttempts = 5;
                    options.Lockout.DefaultLockoutTimeSpan = TimeSpan.FromMinutes(15);
                    options.Lockout.AllowedForNewUsers = true;
                })
                .AddEntityFrameworkStores<ZKTecoDbContext>()
                .AddErrorDescriber<VietnameseIdentityErrorDescriber>()
                .AddDefaultTokenProviders()
                .AddRoles<IdentityRole<Guid>>()
                .AddSignInManager<SignInManager<ApplicationUser>>()
                .AddUserManager<UserManager<ApplicationUser>>()
                .AddEntityFrameworkStores<ZKTecoDbContext>()
                .AddTokenProvider<DataProtectorTokenProvider<ApplicationUser>>("Default");

        // Tên đăng nhập duy nhất theo từng cửa hàng — thay bộ kiểm tra mặc định (duy nhất toàn hệ thống).
        services.RemoveAll<IUserValidator<ApplicationUser>>();
        services.AddScoped<IUserValidator<ApplicationUser>, StoreScopedUserValidator>();

        return services;
    }

    private static IServiceCollection AddApplicationServices(this IServiceCollection services)
    {
        // services.AddScoped<IZKTecoDbContext>(provider => provider.GetRequiredService<ZKTecoDbContext>());
        services.AddScoped<IAuthenticateService, AuthenticateService>();
        services.AddScoped<ITokenGeneratorService, TokenGeneratorService>();
        services.AddScoped<IAccessTokenService, AccessTokenService>();
        services.AddScoped<IRefreshTokenService, RefreshTokenService>();
        services.AddScoped<IRefreshTokenValidatorService, RefreshTokenService>();

        services.AddScoped<IDeviceService, DeviceService>();
        services.AddScoped<IStoreLicenseLimitService, StoreLicenseLimitService>();
        services.AddScoped<IPayslipPaymentService, PayslipPaymentService>();
        services.AddScoped<IStoreAgentLinkService, StoreAgentLinkService>();
        services.AddScoped<IDeviceUserService, DeviceUserService>();
        services.AddScoped<IAttendanceService, AttendanceService>();
        services.AddScoped<IAttendanceDeletePreparer, AttendanceDeletePreparer>();
        services.AddScoped<IEmployeeDeleteGuard, EmployeeDeleteGuard>();
        services.AddScoped<IDeviceCmdService, DeviceCmdService>();
        services.AddScoped<IDeviceCapabilityService, DeviceCapabilityService>();
        services.AddScoped<IDeviceUserOperationService, EmployeeOperationService>();
        services.AddScoped<IAttendanceOperationService, AttendanceOperationService>();
        services.AddScoped<IShiftService, ShiftService>();
        services.AddScoped<RequestModuleScope>();
        services.AddScoped<IDataScopeService, DataScopeService>();
        services.AddScoped<IModulePermissionService, ModulePermissionService>();
        services.AddScoped<IMealRecordService, MealRecordService>();
        services.AddScoped<IGymCheckInService, ZKTecoADMS.Infrastructure.Services.GymCheckInService>();
        
        // Repository registration
        services.AddScoped(typeof(IRepositoryPagedQuery<>), typeof(PagedQueryRepository<>));
        services.AddScoped(typeof(IRepository<>), typeof(EfRepository<>));
        services.AddScoped(typeof(Repository<>), typeof(EfRepository<>));
        
        // Salary profile repositories
        services.AddScoped<IEmployeeSalaryProfileRepository, EmployeeSalaryProfileRepository>();
        services.AddScoped<IPayslipRepository, PayslipRepository>();

        // File Storage
        services.AddScoped<LocalFileStorageService>();
        services.AddScoped<FileStorageResolver>();
        services.AddScoped<IFileStorageService>(sp => sp.GetRequiredService<FileStorageResolver>());
        services.AddHttpContextAccessor();

        // Multi-tenant provider — resolves StoreId from JWT on each request
        services.AddScoped<ITenantProvider, TenantProvider>();

        // OCR Service
        services.AddScoped<CccdOcrService>();

        // Google Sheets Integration
        services.AddSingleton<IGoogleSheetService, GoogleSheetService>();
        services.AddScoped<IKpiGoogleSheetService, KpiGoogleSheetService>();
        
        // Email Service
        services.AddScoped<IEmailService, EmailService>();
        services.AddSingleton<IPasswordOtpStore, PasswordOtpStore>();

        // Notification target resolver
        services.AddScoped<ZKTecoADMS.Application.Interfaces.INotificationTargetResolver,
            ZKTecoADMS.Application.Services.NotificationTargetResolver>();
        
        return services;
    }

    private static IServiceCollection AddCorsPolicy(this IServiceCollection services, JwtSettings jwtSettings)
    {
        services.AddCors(options =>
        {
            options.AddPolicy("corsPolicy", builder =>
            {
                // Allow any origin for development (Flutter web uses dynamic ports)
                builder.SetIsOriginAllowed(_ => true)
                       .AllowAnyMethod()
                       .AllowAnyHeader()
                       .AllowCredentials();
            });
        });

        return services;
    }
}
