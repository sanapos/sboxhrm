using System.Text.Json;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Gemini AI scoped per HTTP request — config loaded from AppSettings for current store.
/// </summary>
public sealed class TenantScopedGeminiAiService : IGeminiAiService
{
    private readonly GeminiAiService _inner;
    private readonly ZKTecoDbContext _db;
    private readonly ITenantProvider _tenant;
    private readonly IHttpContextAccessor _http;
    private readonly ILogger<GeminiAiService> _logger;
    private readonly IGeminiUsageRecorder? _usage;
    private bool _initialized;
    /// <summary>Khóa + cấu hình theo thứ ưu tiên: khóa của cửa hàng rồi khóa dùng chung (Super Admin).</summary>
    private readonly List<(string Key, GeminiConfig Config)> _chain = [];
    private bool _manualOverride;
    /// <summary>Claude dùng chung (Super Admin bật) — gọi trước, lỗi thì quay về Gemini.</summary>
    private ClaudeAiService? _claude;
    private bool _claudeDown;
    private bool? _sharedAllowed;
    private readonly IConfiguration _configuration;

    public TenantScopedGeminiAiService(
        IConfiguration configuration,
        ILogger<GeminiAiService> logger,
        ZKTecoDbContext db,
        ITenantProvider tenant,
        IHttpContextAccessor http,
        IGeminiUsageRecorder? usage = null)
    {
        _inner = new GeminiAiService(configuration, logger);
        _configuration = configuration;
        _db = db;
        _tenant = tenant;
        _http = http;
        _logger = logger;
        _usage = usage;
    }

    private void EnsureInitialized()
    {
        if (_initialized) return;
        _initialized = true;
        // Khóa riêng của cửa hàng trước. Khóa AI chung của SBOX chỉ khi gói có «Dùng AI chung SBOX»
        // (Super Admin / đại lý không thuộc cửa hàng luôn dùng khóa chung).
        var storeId = CurrentStoreId();
        var store = storeId is Guid sid
            ? GeminiStoreConfigLoader.LoadFromDbAsync(_db, sid).GetAwaiter().GetResult()
            : null;
        var platform = GeminiStoreConfigLoader.LoadPlatformAsync(_db).GetAwaiter().GetResult();
        if (storeId is Guid s2 && platform != null && !_alwaysShared && !SharedAllowed(s2))
        {
            platform = null;
            SharedBlocked = true;
        }
        foreach (var cfg in new[] { store, platform })
        {
            if (cfg == null || !cfg.Enabled) continue;
            foreach (var k in cfg.ApiKeys.Count > 0 ? cfg.ApiKeys : [cfg.ApiKey])
                if (!string.IsNullOrWhiteSpace(k) && !_chain.Any(c => c.Key == k))
                    _chain.Add((k, cfg));
        }
        var first = _chain.Count > 0 ? _chain[GeminiKeyPool.OrderForUse(_chain.Select(c => c.Key).ToList())[0]] : default;
        if (first.Config != null)
            UseKey(first);
        else if ((store ?? platform) is GeminiConfig off)
            GeminiStoreConfigLoader.Apply(_inner, off); // đang tắt — giữ cấu hình để báo "đang tắt"

        // Claude chung chỉ thay cho khóa AI chung: cửa hàng có khóa Gemini riêng đang bật thì vẫn dùng khóa của mình.
        _claude = null;
        var claude = ClaudeConfigLoader.LoadPlatformAsync(_db, _configuration).GetAwaiter().GetResult();
        var ownKey = store is { Enabled: true, IsConfigured: true };
        if (claude is { Usable: true } && !ownKey && (storeId is not Guid s3 || _alwaysShared || SharedAllowed(s3)))
        {
            _claude = new ClaudeAiService(claude, _logger, _chain.Count > 0 ? ClaudeAiService.LimitWithSpare : ClaudeAiService.LimitAlone);
            // Claude vừa lỗi ở câu trước mà có Gemini đỡ → cả yêu cầu này đi thẳng Gemini. Chốt một lần cho cả yêu cầu: đổi qua lại
            // giữa các vòng gọi công cụ làm mất phần suy nghĩ của vòng trước.
            _claudeDown = _chain.Count > 0 && ClaudeBreaker.Resting(claude);
            SharedBlocked = false;
            if (_usage is { } recorder)
            {
                var mask = GeminiKeyPool.Mask(claude.ApiKey);
                var feature = FeatureName;
                _claude.UsageRecorded = u => recorder.Record(storeId, feature, mask, true, u);
            }
        }
    }

    /// <summary>Lời gọi này đang chạy bằng Claude (khóa chung của SBOX).</summary>
    public bool UsingClaude
    {
        get { EnsureInitialized(); return _claude != null && !_claudeDown; }
    }

    /// <summary>Model riêng của Gemini (giọng nói, chuyển văn bản thành tiếng) — Claude không làm thay được.</summary>
    private static bool GeminiOnlyModel(string? model) =>
        model != null && (model.Contains("tts", StringComparison.OrdinalIgnoreCase)
                          || model.Contains("audio", StringComparison.OrdinalIgnoreCase)
                          || model.Contains("live", StringComparison.OrdinalIgnoreCase));

    private bool TryClaude(string? model = null)
    {
        EnsureInitialized();
        return _claude != null && !_claudeDown && !_manualOverride && !GeminiOnlyModel(model);
    }

    /// <summary>Claude lỗi: không đọc được loại tệp → chỉ lời gọi này sang Gemini; lỗi khác → cả request sang Gemini.</summary>
    private bool ClaudeFailed(Exception ex)
    {
        if (ex is ClaudeNotSupportedException) return _chain.Count > 0;
        ClaudeBreaker.Note(_claude!.Config, ex);
        // Không có Gemini đỡ thì không đánh dấu hỏng: lần thử lại của trợ lý phải gọi lại Claude, không phải báo «chưa có khóa Gemini».
        if (_chain.Count == 0) return false;
        _claudeDown = true;
        _logger.LogWarning(ex, "Claude lỗi — chuyển sang Gemini");
        return true;
    }

    private async Task<T> ClaudeFirstAsync<T>(Func<ClaudeAiService, Task<T>> claude, Func<Task<T>> gemini, string? model = null)
    {
        if (TryClaude(model))
        {
            try
            {
                return await claude(_claude!);
            }
            catch (Exception ex) when (ex is not OperationCanceledException and not AiOutputTruncatedException && ClaudeFailed(ex))
            {
            }
        }
        return await gemini();
    }

    private async Task<T> GeminiFirstAsync<T>(Func<ClaudeAiService, Task<T>> claude, Func<Task<T>> gemini)
    {
        EnsureInitialized();
        if (_chain.Count == 0)
            return await ClaudeFirstAsync(claude, gemini);
        try
        {
            return await gemini();
        }
        catch (Exception ex) when (ex is not OperationCanceledException and not AiOutputTruncatedException && TryClaude())
        {
            _logger.LogWarning(ex, "Gemini lỗi — đọc tệp bằng Claude");
            return await claude(_claude!);
        }
    }

    /// <summary>
    /// Cửa hàng của người gọi. ITenantProvider có thể được tạo trong lúc xác thực JWT (OnTokenValidated dùng DbContext)
    /// khi request chưa có User → StoreId null; đọc thẳng claim để khóa AI riêng của cửa hàng vẫn được dùng.
    /// </summary>
    private Guid? CurrentStoreId()
    {
        if (_tenant.StoreId is Guid sid) return sid;
        var user = _http.HttpContext?.User;
        if (user?.Identity?.IsAuthenticated != true) return null;
        return Guid.TryParse(user.FindFirst(Application.Constants.ClaimTypeNames.StoreId)?.Value, out var id) ? id : null;
    }

    /// <summary>Gói (hoặc chức năng cấp riêng) của cửa hàng cho dùng khóa AI chung của SBOX.</summary>
    private bool SharedAllowed(Guid storeId) =>
        _sharedAllowed ??= Infrastructure.Helpers.StorePackageHelper.ResolveAllowedModulesAsync(_db, storeId).GetAwaiter().GetResult()
            .Contains(Application.Authorization.FeatureModuleCatalog.SharedAiModule, StringComparer.OrdinalIgnoreCase);

    private bool _alwaysShared;

    /// <summary>
    /// Tính năng mọi cửa hàng được dùng khóa AI chung (mẫu hợp đồng / báo giá, AI thêm menu) — vẫn ưu tiên khóa riêng.
    /// </summary>
    public void AllowSharedKeyForThisFeature()
    {
        if (_alwaysShared) return;
        _alwaysShared = true;
        if (!_initialized) return;
        _initialized = false;
        _chain.Clear();
        SharedBlocked = false;
    }

    /// <summary>Có khóa AI chung nhưng gói của cửa hàng không cho dùng.</summary>
    public bool SharedBlocked { get; private set; }

    /// <summary>Cửa hàng đang chạy bằng khóa AI chung (không có khóa riêng dùng được).</summary>
    public bool UsingSharedKey
    {
        get
        {
            EnsureInitialized();
            if (_claude != null && !_claudeDown) return true;
            var current = _inner.GetCurrentConfig().ApiKey;
            return !string.IsNullOrEmpty(current) && _chain.Any(c => c.Key == current && c.Config.IsPlatform);
        }
    }

    /// <summary>Câu báo khi chưa gọi được AI (chưa có khóa riêng và gói không cho dùng khóa chung, hoặc chưa cấu hình).</summary>
    public static string NotReadyMessage(IGeminiAiService service) =>
        service is TenantScopedGeminiAiService { SharedBlocked: true } t && !t.IsConfigured
            ? NoOwnKeyMessage
            : "AI chưa được bật hoặc chưa có khóa (Gemini / Claude).";

    /// <summary>Lý do không gọi được AI — hiện cho người dùng.</summary>
    public const string NoOwnKeyMessage =
        "Cửa hàng chưa có khóa AI riêng. Vào Thiết lập SBOX › Trợ lý AI để nhập khóa Gemini của cửa hàng, "
        + "hoặc liên hệ SBOX nâng cấp gói có «Dùng AI chung SBOX».";

    private void UseKey((string Key, GeminiConfig Config) entry, string? model = null)
    {
        _inner.UpdateConfig(entry.Key, model ?? entry.Config.Model, entry.Config.MaxOutputTokens,
            entry.Config.Temperature, entry.Config.Enabled);
        if (_usage is not { } recorder) return;
        // Chốt cửa hàng / khóa / tính năng ngay lúc chọn khóa — lúc Google trả lời thì lớp trong không biết gì về chúng.
        var storeId = CurrentStoreId();
        var mask = GeminiKeyPool.Mask(entry.Key);
        var shared = entry.Config.IsPlatform;
        var feature = FeatureName;
        _inner.UsageRecorded = usage => recorder.Record(storeId, feature, mask, shared, usage);
    }

    /// <summary>
    /// Tên tính năng ghi vào nhật ký token: đường dẫn API đang gọi (ví dụ «/api/ai/assistant/chat»).
    /// Lời gọi chạy nền (bản tin sáng) không có request nên dùng <see cref="BackgroundFeature"/>.
    /// </summary>
    private string FeatureName =>
        _http.HttpContext?.Request.Path.Value is { Length: > 0 } path ? path : BackgroundFeature;

    /// <summary>Tên tính năng cho lời gọi chạy nền — nơi tạo dịch vụ đặt lại cho đúng.</summary>
    public string BackgroundFeature { get; set; } = "(chạy nền)";

    /// <summary>
    /// Model dự phòng khi Google báo model đã chọn không còn cho khóa này (404 — tài khoản mới không
    /// được dùng model cũ) hoặc đang quá tải (503). Thử trên cùng khóa trước khi chuyển khóa.
    /// </summary>
    internal static readonly string[] FallbackModels = [GeminiModels.Flash, GeminiModels.FlashLite];

    internal static bool IsModelUnavailable(AiApiException ex) => ex.StatusCode is 404 or 503;

    /// <summary>Mọi model dùng được đều đang quá tải — gọi lại ngay cũng chỉ chờ thêm 20–25s rồi lỗi.</summary>
    public static bool AllModelsOverloaded() => FallbackModels.All(GeminiKeyPool.IsModelOverloaded);

    /// <summary>
    /// Kết quả đọc bằng bản «lite» trong khi cửa hàng chọn bản mạnh hơn (đang quá tải / treo): bản lite từng đọc lệch một dòng giá
    /// trên bảng giá chụp nghiêng, nên nơi đọc ảnh phải nhắc người dùng dò lại.
    /// </summary>
    public bool UsedWeakerModel { get; private set; }

    static bool IsWeaker(string used, string? wanted) =>
        used.Contains("lite", StringComparison.OrdinalIgnoreCase)
        && !(wanted ?? "").Contains("lite", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Gọi model; đang trong <see cref="GeminiAiService.UseHedge"/> và quá giờ thì gọi thêm lần lượt <paramref name="spares"/>, lấy kết quả
    /// tới trước. Có hôm Google treo cả bản mạnh lẫn đúng lượt gọi bản nhẹ thay thế (lượt khác cùng lúc vẫn 3–5 giây) nên cần hơn một lượt.
    /// </summary>
    private async Task<(T Result, string Model)> CallMaybeHedgedAsync<T>(
        (string Key, GeminiConfig Config) entry, Func<Task<T>> call, string model, IReadOnlyList<(int Key, string Model)> spares)
    {
        if (GeminiAiService.HedgeAfter is not TimeSpan after || spares.Count == 0) return (await call(), model);
        var (result, by) = await FirstOfAsync(
            [call, .. spares.Select((s, n) => (Func<Task<T>>)(() =>
            {
                _logger.LogWarning("Gemini: model {Model} chưa trả lời sau {Seconds}s — gọi thêm {Next} (khóa #{Index})",
                    n == 0 ? model : spares[n - 1].Model, n == 0 ? after.TotalSeconds : HedgeGap(after).TotalSeconds, s.Model, s.Key + 1);
                // Lần đọc kế tiếp trong lúc này đi thẳng model dự phòng, khỏi chờ lại từ đầu.
                if (n == 0 && s.Model != model) GeminiKeyPool.MarkModelStalled(model);
                UseKey(_chain[s.Key], s.Model);
                return call();
            }))], after, HedgeGap(after));
        return (result, by == 0 ? model : spares[by - 1].Model);
    }

    /// <summary>Từ lượt dự phòng thứ hai: đã chờ một lần rồi nên không chờ lâu như lần đầu.</summary>
    internal static TimeSpan HedgeGap(TimeSpan after) => TimeSpan.FromSeconds(Math.Max(8, after.TotalSeconds * 0.6));

    /// <summary>
    /// Các lượt dự phòng cho bước [n], tối đa 2: model khác trên cùng khóa; rồi (nếu được phép) cùng model đó bằng khóa khác, hết khóa thì
    /// gọi lại chính khóa này.
    /// </summary>
    internal static List<(int Key, string Model)> SparesFor(
        IReadOnlyList<(int Key, string Model)> steps, int n, Func<int, string, bool> blocked, bool sameModel)
    {
        var (key, model) = steps[n];
        var spares = steps.Skip(n + 1).Where(s => s.Key == key && !blocked(s.Key, s.Model)).Take(1).ToList();
        if (!sameModel) return spares;
        var last = spares.Count > 0 ? spares[0].Model : model;
        spares.AddRange(steps.Where(s => s.Key != key && s.Model == last && !blocked(s.Key, s.Model)));
        if (spares.Count < 2) spares.Add((key, last));
        return spares.Take(2).ToList();
    }

    /// <summary>
    /// Chạy lời gọi đầu; quá <paramref name="after"/> chưa xong thì chạy thêm lời gọi kế (các lần sau cách nhau <paramref name="gap"/>), lấy kết
    /// quả tới trước. Bên nào lỗi thì chờ các bên còn đang chạy; lời gọi đầu lỗi trước khi gọi thêm thì báo lỗi ngay cho nơi gọi đổi khóa.
    /// </summary>
    internal static async Task<(T Result, int By)> FirstOfAsync<T>(IReadOnlyList<Func<Task<T>>> calls, TimeSpan after, TimeSpan gap)
    {
        var all = new List<Task<T>> { calls[0]() };
        var running = new List<Task<T>>(all);
        while (true)
        {
            using var cancelTimer = new CancellationTokenSource();
            var timer = all.Count < calls.Count ? Task.Delay(all.Count == 1 ? after : gap, cancelTimer.Token) : null;
            var done = await Task.WhenAny(timer == null ? running : running.Cast<Task>().Append(timer));
            cancelTimer.Cancel();
            if (done == timer)
            {
                var next = calls[all.Count]();
                all.Add(next);
                running.Add(next);
                continue;
            }
            var first = (Task<T>)done;
            running.Remove(first);
            if (first.IsCompletedSuccessfully)
            {
                // Người về sau: bỏ kết quả, nhưng phải đọc lỗi (không thành lỗi không ai nhận) và đóng luồng đang mở.
                foreach (var other in running)
                    _ = other.ContinueWith(t => Drop(t), CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
                return (first.Result, all.IndexOf(first));
            }
            if (running.Count > 0 && first.Exception?.InnerException is AiApiException or HttpRequestException) continue;
            foreach (var other in running)
                _ = other.ContinueWith(t => Drop(t), CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
            // Hỏng hết: báo lỗi của lời gọi đầu (nơi gọi đang xét khóa + model đó).
            return (await (all[0].IsFaulted ? all[0] : first), 0);
        }
    }

    static void Drop<T>(Task<T> t)
    {
        if (t.Exception != null || t.IsCanceled) return;
        if (t.Result is ValueTuple<IAsyncEnumerator<JsonElement>, bool> s) _ = s.Item1.DisposeAsync().AsTask();
    }

    /// <summary>
    /// Khóa hết lượt nghỉ bao lâu. Gói miễn phí hay vướng giới hạn theo PHÚT (Google gợi ý chờ vài chục giây) — trước đây
    /// cho nghỉ 15 phút nên vài câu hỏi liên tiếp là mọi khóa đều «nghỉ» và trợ lý báo bận. Hết lượt trong ngày vẫn 15 phút.
    /// </summary>
    internal static TimeSpan QuotaCooldown(AiApiException ex)
    {
        if (ex.DailyQuota) return TimeSpan.FromMinutes(15);
        var d = ex.RetryAfter ?? TimeSpan.FromMinutes(1);
        return d < TimeSpan.FromSeconds(5) ? TimeSpan.FromSeconds(5) : d > TimeSpan.FromMinutes(15) ? TimeSpan.FromMinutes(15) : d;
    }

    /// <summary>Máy chủ Google lỗi tạm / mạng chập chờn / quá thời gian chờ — thử khóa (tài khoản) kế tiếp, không phạt khóa.</summary>
    internal static bool IsTransient(Exception ex) => ex switch
    {
        AiApiException a => a.StatusCode is 500 or 502 or 503 or 504,
        HttpRequestException or IOException => true,
        TaskCanceledException { InnerException: TimeoutException } => true,
        _ => false,
    };

    /// <summary>Mọi khóa chỉ vướng giới hạn theo phút và sắp mở lại trong khoảng này → chờ rồi gọi lại thay vì báo bận.</summary>
    internal static readonly TimeSpan MaxQuotaWait = TimeSpan.FromSeconds(20);

    /// <summary>
    /// 503 về ngay trong vài giây là quá tải thoáng qua (khác 503 sau 20–25 giây chờ): chỉ tránh model đó ít giây, và nếu không còn cách
    /// nào khác thì nghỉ <see cref="BlipWait"/> rồi gọi lại đúng model đó một lần.
    /// </summary>
    internal static readonly TimeSpan BlipLimit = TimeSpan.FromSeconds(6), BlipWindow = TimeSpan.FromSeconds(20), BlipWait = TimeSpan.FromSeconds(3);

    /// <summary>
    /// Gọi AI lần lượt theo <see cref="GeminiKeyPool.Plan"/> (model ưu tiên trên mọi khóa, rồi model dự phòng): hết lượt thì nghỉ đúng
    /// cặp khóa + model theo <see cref="QuotaCooldown"/>, khóa sai / hết hạn nghỉ 6 giờ, model quá tải bỏ qua ở mọi khóa, lỗi tạm của
    /// Google / mạng chuyển khóa không phạt. Lỗi khác (nội dung, yêu cầu sai) trả ngay.
    /// [fixedModel]: lời gọi chỉ định model (giọng đọc…) — không đổi model.
    /// </summary>
    private async Task<T> WithFailoverAsync<T>(Func<Task<T>> call, string? fixedModel = null)
    {
        EnsureInitialized();
        if (!_manualOverride && _chain.Count == 0 && SharedBlocked)
            throw new InvalidOperationException(NoOwnKeyMessage);
        if (_manualOverride || _chain.Count == 0)
            return await call();
        var chain = _chain.Select(c => (c.Key, Models: ModelsOf(c.Config, fixedModel))).ToList();

        Exception? last = null;
        // Lượt 2 chỉ chạy khi không cách nào được mà có một cách sắp mở lại (xem MaxQuotaWait, BlipWait).
        (TimeSpan Wait, int Key, string Model)? again = null;
        void Again(TimeSpan wait, int key, string model)
        {
            if (again is not { } cur || wait < cur.Wait) again = (wait, key, model);
        }
        for (var pass = 0; pass < 2; pass++)
        {
            if (pass == 1)
            {
                if (again is not { } a || a.Wait > MaxQuotaWait) break;
                _logger.LogInformation("Gemini: chưa khóa nào trả lời được — chờ {Seconds}s rồi gọi lại {Model}", a.Wait.TotalSeconds, a.Model);
                await Task.Delay(a.Wait);
            }
            var steps = pass == 0 ? GeminiKeyPool.Plan(chain) : [(again!.Value.Key, again.Value.Model)];
            var skip = new HashSet<int>(); // khóa sai / đường truyền lỗi: không thử model khác trên khóa đó ở lượt này
            for (var n = 0; n < steps.Count; n++)
            {
                var (i, model) = steps[n];
                var entry = _chain[i];
                // Bước trước vừa cho biết model này quá tải → bỏ qua ở các khóa còn lại, khỏi chờ thêm 20–25s mỗi khóa.
                if (skip.Contains(i) || (n > 0 && GeminiKeyPool.BlockedUntil(entry.Key, model) != null)) continue;
                var clock = System.Diagnostics.Stopwatch.StartNew();
                try
                {
                    UseKey(entry, model);
                    var spares = SparesFor(steps, n, (k, m) => GeminiKeyPool.BlockedUntil(_chain[k].Key, m) != null,
                        GeminiAiService.HedgeSameModel && fixedModel == null);
                    var (result, by) = await CallMaybeHedgedAsync(entry, call, model, spares);
                    GeminiKeyPool.MarkModelOk(by);
                    if (IsWeaker(by, entry.Config.Model)) UsedWeakerModel = true;
                    if (last != null)
                        _logger.LogInformation("Gemini key {Mask}: đã chạy bằng {Model}", GeminiKeyPool.Mask(entry.Key), by);
                    return result;
                }
                catch (Exception ex) when (ex is AiApiException { IsQuotaError: true } or AiApiException { IsAuthError: true }
                                           || ex is AiApiException m && IsModelUnavailable(m) || IsTransient(ex))
                {
                    var api = ex as AiApiException;
                    string reason;
                    if (api?.IsAuthError == true)
                    {
                        GeminiKeyPool.MarkExhausted(entry.Key, TimeSpan.FromHours(6));
                        skip.Add(i);
                        reason = "không hợp lệ";
                    }
                    else if (api?.IsQuotaError == true)
                    {
                        var cool = QuotaCooldown(api);
                        GeminiKeyPool.MarkModelExhausted(entry.Key, model, cool);
                        if (!api.DailyQuota) Again(cool, i, model);
                        reason = api.DailyQuota ? "hết lượt ngày" : $"giới hạn theo phút ({cool.TotalSeconds:0}s)";
                    }
                    else if (api?.StatusCode == 503)
                    {
                        var blip = clock.Elapsed < BlipLimit;
                        if (blip)
                        {
                            GeminiKeyPool.MarkModelOverloaded(model, BlipWindow);
                            Again(BlipWait, i, model);
                        }
                        else GeminiKeyPool.MarkModelStalled(model);
                        reason = "model quá tải";
                    }
                    else if (api?.StatusCode == 404)
                    {
                        GeminiKeyPool.MarkModelExhausted(entry.Key, model, TimeSpan.FromHours(1));
                        reason = "khóa không dùng được model này";
                    }
                    else
                    {
                        skip.Add(i);
                        reason = $"lỗi tạm ({api?.StatusCode.ToString() ?? ex.GetType().Name})";
                    }
                    _logger.LogWarning("Gemini key #{Index} ({Mask}) model {Model}: {Reason} — thử cách kế tiếp",
                        i + 1, GeminiKeyPool.Mask(entry.Key), model, reason);
                    last = ex;
                }
            }
        }
        System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(last!).Throw();
        throw last!;
    }

    static IReadOnlyList<string> ModelsOf(GeminiConfig config, string? fixedModel) =>
        fixedModel != null ? [fixedModel]
        : string.IsNullOrWhiteSpace(config.Model) ? FallbackModels
        : new[] { config.Model }.Concat(FallbackModels).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

    public bool IsConfigured
    {
        get { EnsureInitialized(); return _claude != null || _inner.IsConfigured; }
    }

    public bool IsEnabled
    {
        get { EnsureInitialized(); return _claude != null || _inner.IsEnabled; }
    }

    public void UpdateConfig(
        string? apiKey,
        string? model = null,
        int? maxTokens = null,
        double? temperature = null,
        bool? enabled = null)
    {
        EnsureInitialized();
        // Gọi cấu hình tay (vd. nút «Kiểm tra») → chỉ dùng đúng cấu hình đó, không chuyển khóa.
        if (!string.IsNullOrWhiteSpace(apiKey)) _manualOverride = true;
        _inner.UpdateConfig(apiKey, model, maxTokens, temperature, enabled);
    }

    public GeminiConfig GetCurrentConfig()
    {
        EnsureInitialized();
        return _inner.GetCurrentConfig();
    }

    public Task<AiGeneratedContent> GenerateCommunicationContentAsync(
        string prompt,
        string typeLabel,
        string tone,
        string? context,
        int maxLength)
    {
        return ClaudeFirstAsync(c => c.GenerateCommunicationContentAsync(prompt, typeLabel, tone, context, maxLength),
            () => WithFailoverAsync(() => _inner.GenerateCommunicationContentAsync(prompt, typeLabel, tone, context, maxLength)));
    }

    public IAsyncEnumerable<string> StreamGenerateCommunicationContentAsync(
        string prompt,
        string typeLabel,
        string tone,
        string? context,
        int maxLength,
        CancellationToken cancellationToken = default)
    {
        EnsureInitialized();
        if (TryClaude())
            return _claude!.StreamGenerateCommunicationContentAsync(prompt, typeLabel, tone, context, maxLength, cancellationToken);
        return _inner.StreamGenerateCommunicationContentAsync(
            prompt, typeLabel, tone, context, maxLength, cancellationToken);
    }

    public Task<string> GeneratePlainTextAsync(
        string systemPrompt,
        string userPrompt,
        int maxTokens = 1024)
    {
        return ClaudeFirstAsync(c => c.GeneratePlainTextAsync(systemPrompt, userPrompt, maxTokens),
            () => WithFailoverAsync(() => _inner.GeneratePlainTextAsync(systemPrompt, userPrompt, maxTokens)));
    }

    public Task<string> GenerateJsonAsync(
        string systemPrompt,
        string userPrompt,
        IReadOnlyList<AiFilePart>? files = null,
        int maxTokens = 16384,
        CancellationToken cancellationToken = default)
    {
        // Đọc ảnh / tệp (quét menu, hóa đơn, mẫu Word): kết quả JSON dài, Gemini Flash nhanh hơn nhiều và đang chạy tốt —
        // Claude gọi không stream bị nginx cắt ở 60 giây, menu dài sẽ chờ hết giờ rồi mới quay về. Có Gemini thì Gemini
        // trước, Claude dự phòng khi Gemini lỗi / hết lượt; không có khóa Gemini thì dùng Claude.
        if (files is { Count: > 0 })
            return GeminiFirstAsync(c => c.GenerateJsonAsync(systemPrompt, userPrompt, files, maxTokens, cancellationToken),
                () => WithFailoverAsync(() => _inner.GenerateJsonAsync(systemPrompt, userPrompt, files, maxTokens, cancellationToken)));
        return ClaudeFirstAsync(c => c.GenerateJsonAsync(systemPrompt, userPrompt, files, maxTokens, cancellationToken),
            () => WithFailoverAsync(() => _inner.GenerateJsonAsync(systemPrompt, userPrompt, files, maxTokens, cancellationToken)));
    }

    public Task<string> GenerateAssistantChatAsync(
        string systemPrompt,
        IReadOnlyList<(string Role, string Content)> messages,
        int maxTokens = 2048,
        CancellationToken cancellationToken = default)
    {
        return ClaudeFirstAsync(c => c.GenerateAssistantChatAsync(systemPrompt, messages, maxTokens, cancellationToken),
            () => WithFailoverAsync(() => _inner.GenerateAssistantChatAsync(systemPrompt, messages, maxTokens, cancellationToken)));
    }

    public Task<System.Text.Json.JsonElement> GenerateContentRawAsync(object requestBody, CancellationToken cancellationToken = default, string? model = null)
    {
        // Model chỉ định (TTS, Flash Lite dự phòng): hạn mức Google tính riêng từng model → hết lượt chỉ cho nghỉ khóa với model đó.
        return ClaudeFirstAsync(c => c.GenerateContentRawAsync(requestBody, cancellationToken, model),
            () =>
            {
                var body = ClaudeGeminiBridge.ForGemini(requestBody);
                return WithFailoverAsync(() => _inner.GenerateContentRawAsync(body, cancellationToken, model), model);
            }, model);
    }

    /// <summary>
    /// Stream theo khóa của cửa hàng: mở luồng + lấy đoạn đầu trong vòng chuyển khóa (hết lượt / sai khóa → khóa kế tiếp);
    /// đã có dữ liệu thì đọc tiếp trên khóa đó (lỗi giữa chừng ném cho nơi gọi).
    /// </summary>
    public async IAsyncEnumerable<System.Text.Json.JsonElement> StreamGenerateContentRawAsync(object requestBody,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken cancellationToken = default, string? model = null)
    {
        // Claude: lỗi trước khi có chữ nào thì sang Gemini ngay; đang trả lời mà đứt thì ném cho nơi gọi (trợ lý xóa chữ tạm rồi gọi
        // lại — lần đó đã đánh dấu Claude hỏng nên đi Gemini).
        if (TryClaude(model))
        {
            await using var ce = _claude!.StreamGenerateContentRawAsync(requestBody, cancellationToken, model).GetAsyncEnumerator(cancellationToken);
            var started = false;
            while (true)
            {
                bool more;
                try
                {
                    more = await ce.MoveNextAsync();
                }
                catch (Exception ex) when (ex is not OperationCanceledException and not AiOutputTruncatedException && ClaudeFailed(ex) && !started)
                {
                    break;
                }
                if (!more) yield break;
                started = true;
                yield return ce.Current;
            }
        }
        var geminiBody = ClaudeGeminiBridge.ForGemini(requestBody);
        var (e, has) = await WithFailoverAsync(async () =>
        {
            var en = _inner.StreamGenerateContentRawAsync(geminiBody, cancellationToken, model).GetAsyncEnumerator(cancellationToken);
            try
            {
                return (en, await en.MoveNextAsync());
            }
            catch
            {
                await en.DisposeAsync();
                throw;
            }
        }, model);
        try
        {
            if (!has) yield break;
            yield return e.Current;
            while (await e.MoveNextAsync()) yield return e.Current;
        }
        finally
        {
            await e.DisposeAsync();
        }
    }
}

public static class GeminiSharedKeyExtensions
{
    /// <summary>Cho tính năng này dùng khóa AI chung dù gói không có «Dùng AI chung SBOX» (vẫn ưu tiên khóa riêng).</summary>
    public static IGeminiAiService AllowSharedKey(this IGeminiAiService service)
    {
        (service as TenantScopedGeminiAiService)?.AllowSharedKeyForThisFeature();
        return service;
    }
}
