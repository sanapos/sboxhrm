using System.Reflection;
using System.Text.Json;

namespace SboxPrintAgent;

/// <summary>
/// Print Agent Windows — cùng cách chạy với Agent Flutter (pos_print_agent_service.dart):
/// <list type="bullet">
/// <item>In song song theo máy in (tối đa <see cref="MaxWorkers"/>), máy đang bận gửi kèm <c>excludePrinterIds</c>
///   → máy in hỏng / chậm không chặn phiếu của máy khác.</item>
/// <item>Vừa nhận được lệnh → hỏi tiếp ngay (xả hàng đợi); hàng đợi trống → chờ PrintJobNew,
///   dự phòng 10s khi nối realtime / 3s khi mất, lỗi liên tiếp giãn tới 30s, lệch ngẫu nhiên 20%.</item>
/// <item>Heartbeat 12s kèm <c>onlinePrinterIds</c>; lỗi liên tiếp giãn tới 60s.</item>
/// <item>Chỉ in khi máy chủ xác nhận «đang in»; «in xong» không gửi được thì lưu đĩa gửi lại sau
///   (<see cref="PendingCompletes"/>), không bao giờ báo hỏng một phiếu đã ra giấy.</item>
/// <item>«In lại» nhận ra bằng mốc lần gửi in (dispatchKey): lần in cũ không được chốt nhầm lần in mới.</item>
/// </list>
/// </summary>
public sealed class AgentService : IAsyncDisposable
{
    /// <summary>Lấy từ &lt;Version&gt; trong csproj — trước đây ghi tay nên máy chủ thấy sai bản.</summary>
    public static readonly string AppVersion = "win-" + VersionLabel;

    public static string VersionLabel
    {
        get
        {
            var v = Assembly.GetExecutingAssembly().GetName().Version;
            return v == null ? "0.0.0" : $"{v.Major}.{v.Minor}.{v.Build}";
        }
    }

    /// <summary>Mã bản (1.6.0 → 160) — so với versionCode trong sbox-print-agent-release.json.</summary>
    public static int VersionCode
    {
        get
        {
            var v = Assembly.GetExecutingAssembly().GetName().Version;
            return v == null ? 0 : v.Major * 100 + v.Minor * 10 + Math.Min(v.Build, 9);
        }
    }

    const int MaxWorkers = 3;
    /// <summary>Hạn của một lệnh, ngang Agent Flutter — tem / USB / LAN chậm không nên báo hỏng sớm.</summary>
    static readonly TimeSpan JobTimeout = TimeSpan.FromSeconds(75);
    /// <summary>Chờ máy in đang in lệnh khác. Phải dưới 90 giây: quá mốc đó máy chủ thu hồi lệnh đã giao.</summary>
    static readonly TimeSpan PrinterWait = TimeSpan.FromSeconds(60);
    static readonly TimeSpan PrinterRefreshEvery = TimeSpan.FromMinutes(2);

    readonly SboxApiClient _api;
    readonly AppSettings _settings;
    readonly Action<string> _log;
    readonly PrintHubClient _hub;
    readonly Random _jitter = new();
    /// <summary>Khóa cho MỌI trạng thái bên dưới: nhiều lệnh in chạy cùng lúc.</summary>
    readonly object _gate = new();
    readonly Dictionary<Guid, PrinterItem> _printers = new();

    // —— Lệnh đã chốt (in xong / báo lỗi) ——
    readonly HashSet<Guid> _settled = new();
    /// <summary>Thứ tự chốt, cũ trước — bỏ bớt từ đầu.</summary>
    readonly List<Guid> _settledOrder = new();
    /// <summary>Mốc lần gửi in (dispatchKey) của lần Agent đã xử lý xong từng lệnh.</summary>
    readonly Dictionary<Guid, string> _settledDispatch = new();
    /// <summary>Lệnh Agent đã báo lỗi khi CHƯA gửi được ra máy in — «In lại» phải in thật.</summary>
    readonly HashSet<Guid> _notPrinted = new();
    /// <summary>Lệnh đã ra giấy nhưng chưa báo được «in xong» — lưu đĩa, gửi lại ở nền.</summary>
    readonly PendingCompletes _pending;
    int _flushInFlight;
    /// <summary>Mốc lần gửi in mới nhất máy chủ đã giao cho từng lệnh — chặn lần in cũ chốt nhầm lần «In lại».</summary>
    readonly Dictionary<Guid, string> _latestDispatch = new();
    /// <summary>Số lần đã nhả lệnh vì lỗi mạng TRƯỚC khi in (chống quay vòng nhả ↔ nhận mãi).</summary>
    readonly Dictionary<Guid, int> _notPrintedReleases = new();
    const int MaxNotPrintedReleases = 2;

    // —— In song song ——
    /// <summary>Mỗi máy in một khóa: lệnh từ máy chủ và lệnh in thẳng từ trình duyệt không chen nhau.</summary>
    readonly Dictionary<Guid, SemaphoreSlim> _printerLocks = new();
    /// <summary>Máy in → số lệnh đang giữ (lệnh máy chủ và lệnh in thẳng có thể chồng nhau).</summary>
    readonly Dictionary<Guid, int> _busyPrinters = new();
    /// <summary>«mã lệnh|mốc lần gửi in» đang in.</summary>
    readonly HashSet<string> _activeJobs = new(StringComparer.Ordinal);
    int _workers;
    /// <summary>Đang hỏi lệnh, hoặc đang gửi lại «in xong» cũ (hai việc không được chồng nhau).</summary>
    bool _claimInFlight;
    bool _claimRequested;
    int _claimFailStreak;
    int _registerFailStreak;
    int _nudgePending;
    LocalBridgeServer? _local;

    CancellationTokenSource? _cts;
    Task? _claimLoop;
    Task? _heartbeatLoop;
    Guid _agentId;
    string _deviceId = "";
    List<Guid> _assigned = new();
    DateTime _lastRegisterUtc = DateTime.MinValue;
    DateTime _lastPrinterRefreshUtc = DateTime.MinValue;
    DateTime _lastAuthRetryUtc = DateTime.MinValue;
    Func<CancellationToken, Task>? _relogin;
    Func<IReadOnlyCollection<Guid>?>? _onlineProvider;

    public bool IsRunning { get; private set; }
    public Guid AgentId => _agentId;
    public string DeviceId => _deviceId;
    public bool HubConnected => _hub.IsConnected;

    public event Action? StateChanged;
    public event Action? ForceStoppedRemotely;

    public AgentService(SboxApiClient api, AppSettings settings, Action<string> log)
    {
        _api = api;
        _settings = settings;
        _log = log;
        _pending = new PendingCompletes(log);
        _hub = new PrintHubClient(log);
        _hub.PrintJobNew += OnPrintJobNew;
        _hub.ForceStop += OnForceStop;
        _hub.Reconnected += OnHubReconnected;
        foreach (var raw in settings.SettledJobIds)
        {
            // «mã lệnh» hoặc «mã lệnh|mốc lần gửi in».
            var cut = raw.IndexOf('|');
            if (!Guid.TryParse(cut > 0 ? raw[..cut] : raw, out var g)) continue;
            if (_settled.Add(g)) _settledOrder.Add(g);
            if (cut > 0 && cut + 1 < raw.Length) _settledDispatch[g] = raw[(cut + 1)..];
        }
    }

    /// <summary>Cho phép tự đăng nhập lại khi token hết hạn (401).</summary>
    public void SetReloginHandler(Func<CancellationToken, Task>? handler) => _relogin = handler;

    /// <summary>
    /// Máy in tới được cổng in trên PC này (MainForm dò định kỳ). Trả null khi chưa dò xong —
    /// máy chủ khi đó giữ nguyên trạng thái máy in.
    /// </summary>
    public void SetOnlineProvider(Func<IReadOnlyCollection<Guid>?>? provider) => _onlineProvider = provider;

    /// <summary>Máy đang in — MainForm bỏ qua khi dò cổng 9100 để khỏi tranh kết nối với lệnh in.</summary>
    public bool IsPrinterBusy(Guid printerId)
    {
        lock (_gate) return _busyPrinters.ContainsKey(printerId);
    }

    public void SetPrinterCache(IEnumerable<PrinterItem> printers)
    {
        lock (_gate)
        {
            _printers.Clear();
            foreach (var p in printers) _printers[p.Id] = p;
        }
    }

    public async Task StartAsync(IEnumerable<Guid> assignedPrinterIds, CancellationToken ct = default)
    {
        if (_api.StoreId == null || string.IsNullOrWhiteSpace(_api.AccessToken))
            throw new InvalidOperationException("Chưa đăng nhập");

        var assigned = assignedPrinterIds.Distinct().ToList();
        if (assigned.Count == 0)
            throw new InvalidOperationException("Chọn ít nhất 1 máy in để Agent phục vụ");

        await StopAsync(markOffline: false);

        _deviceId = _settings.EnsureDeviceId();
        lock (_gate) _assigned = assigned;
        _settings.AssignedPrinterIds = assigned.Select(x => x.ToString()).ToList();
        _settings.AutoStartAgent = true;
        _settings.Save();

        IsRunning = true;
        _cts = new CancellationTokenSource();
        var token = _cts.Token;

        try
        {
            await _hub.ConnectAsync(_api.BaseUrl, _api.AccessToken!, _api.StoreId.Value, token);
        }
        catch (Exception ex)
        {
            _log("SignalR không kết nối (vẫn hỏi lệnh định kỳ): " + SboxApiClient.FormatError(ex));
        }

        // Cổng in thẳng cho trình duyệt cùng máy — mở trước lần đăng ký đầu để máy chủ biết cổng ngay.
        if (string.IsNullOrWhiteSpace(_settings.LocalKey))
        {
            _settings.LocalKey = LocalBridgeServer.NewKey();
            TrySaveSettings();
        }
        _local?.Dispose();
        _local = LocalBridgeServer.TryStart(_settings.LocalKey, HandleLocalAsync, _log);

        await RegisterAsync(refreshPrinters: true, force: true, token);
        _claimLoop = Task.Run(() => ClaimLoopAsync(token), token);
        _heartbeatLoop = Task.Run(() => HeartbeatLoopAsync(token), token);
        StateChanged?.Invoke();
        _log($"Agent online · {AppVersion} · device={_deviceId} · printers={assigned.Count}");
        if (_pending.Count > 0)
            _log($"Còn {_pending.Count} phiếu đã in chưa báo «in xong» — đang gửi lại");
        KickPendingFlush();
        ScheduleClaim();
    }

    public async Task StopAsync(bool markOffline = true)
    {
        var was = IsRunning;
        IsRunning = false;
        try { _cts?.Cancel(); } catch { /* ignore */ }
        _local?.Dispose();
        _local = null;

        if (_api.StoreId != null)
            await _hub.LeaveAsync(_api.StoreId.Value);
        await _hub.DisposeAsync();

        if (markOffline && was && !string.IsNullOrWhiteSpace(_deviceId))
            await _api.MarkOfflineAsync(_deviceId, CancellationToken.None);

        _cts = null;
        _claimLoop = null;
        _heartbeatLoop = null;
        lock (_gate)
        {
            _agentId = Guid.Empty;
            _claimRequested = false;
            _claimFailStreak = 0;
            _registerFailStreak = 0;
        }
        StateChanged?.Invoke();
        if (was) _log("Agent đã dừng");
    }

    // ───────────────────────── Nhịp ─────────────────────────

    async Task HeartbeatLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested && IsRunning)
        {
            try
            {
                // 12s khi ổn; lỗi liên tiếp → 24, 48, 60s (máy chủ sập không bị dồn).
                var streak = _registerFailStreak;
                var sec = streak > 0 ? Math.Min(60, 12 << Math.Min(streak, 3)) : 12;
                await Task.Delay(TimeSpan.FromSeconds(sec) + Jitter(sec * 1000 / 10), ct);
                if (!IsRunning) break;
                KickPendingFlush();
                var refresh = DateTime.UtcNow - _lastPrinterRefreshUtc > PrinterRefreshEvery;
                await RegisterAsync(refreshPrinters: refresh, force: false, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { break; }
            catch (Exception ex)
            {
                _log("Heartbeat lỗi: " + SboxApiClient.FormatError(ex));
                await TryReloginIfNeededAsync(ex, ct);
            }
        }
    }

    /// <summary>Hỏi lệnh dự phòng. Lệnh mới thường đến qua PrintJobNew (SignalR).</summary>
    async Task ClaimLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested && IsRunning)
        {
            try
            {
                await Task.Delay(ClaimPollEvery(), ct);
                // Gửi lại «in xong» chạy nền — không chặn nhận lệnh kế tiếp.
                KickPendingFlush();
                ScheduleClaim();
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { break; }
        }
    }

    /// <summary>Nối realtime → 10s; mất → 3s; lỗi liên tiếp → 6, 12, 24… tối đa 30s; + lệch tới 20%.</summary>
    TimeSpan ClaimPollEvery()
    {
        var streak = _claimFailStreak;
        var sec = streak > 0
            ? Math.Min(30, 3 << Math.Min(streak, 4))
            : (_hub.IsConnected ? 10 : 3);
        return TimeSpan.FromSeconds(sec) + Jitter(sec * 1000 / 5);
    }

    TimeSpan Jitter(int maxMs)
    {
        lock (_jitter) return TimeSpan.FromMilliseconds(_jitter.Next(Math.Max(1, maxMs)));
    }

    async Task RegisterAsync(bool refreshPrinters, bool force, CancellationToken ct)
    {
        if (!IsRunning || _api.StoreId == null) return;

        // Chống bão đăng ký (nối lại + heartbeat cùng lúc) — tối thiểu 8s giữa 2 lần.
        var now = DateTime.UtcNow;
        if (!force && !refreshPrinters && (now - _lastRegisterUtc).TotalSeconds < 8)
            return;

        int printerCount;
        lock (_gate) printerCount = _printers.Count;
        if (refreshPrinters || printerCount == 0)
        {
            try
            {
                var list = await _api.ListPrintersAsync(ct);
                _lastPrinterRefreshUtc = DateTime.UtcNow;
                SetPrinterCache(list);
                var alive = list.Select(p => p.Id).ToHashSet();
                List<Guid> before, kept;
                lock (_gate)
                {
                    before = _assigned;
                    kept = _assigned.Where(alive.Contains).ToList();
                    _assigned = kept;
                }
                if (kept.Count != before.Count)
                {
                    _settings.AssignedPrinterIds = kept.Select(x => x.ToString()).ToList();
                    TrySaveSettings();
                }
            }
            catch (Exception ex)
            {
                _log("Refresh printers: " + SboxApiClient.FormatError(ex));
                await TryReloginIfNeededAsync(ex, ct);
            }
        }

        List<Guid> assigned;
        lock (_gate) assigned = _assigned.ToList();
        if (assigned.Count == 0)
        {
            _log("Không còn máy in được gán — dừng Agent.");
            _ = StopAsync(markOffline: true);
            return;
        }

        IReadOnlyCollection<Guid>? online = null;
        try
        {
            var probed = _onlineProvider?.Invoke();
            if (probed != null) online = probed.Where(assigned.Contains).ToList();
        }
        catch { /* dò lỗi → coi như chưa biết */ }

        try
        {
            var (agentId, _) = await _api.RegisterAgentAsync(
                _deviceId,
                $"Win/{Environment.MachineName}",
                _api.DisplayName ?? "SboxPrintAgent-Win",
                assigned,
                AppVersion,
                online,
                ct,
                _local?.Port,
                _settings.LocalKey);
            _registerFailStreak = 0;
            bool first;
            lock (_gate)
            {
                if (!IsRunning) return;
                first = _agentId == Guid.Empty;
                _agentId = agentId;
            }
            if (_settings.AgentId != agentId)
            {
                _settings.AgentId = agentId;
                TrySaveSettings();
            }
            _lastRegisterUtc = DateTime.UtcNow;
            StateChanged?.Invoke();
            if (first) ScheduleClaim();
        }
        catch
        {
            _registerFailStreak++;
            throw;
        }
    }

    void OnPrintJobNew(Guid? printerId)
    {
        if (!IsRunning) return;
        if (printerId is Guid pid)
        {
            // Lệnh của máy in mà PC này không phục vụ → không hỏi máy chủ (mỗi lệnh in của cả
            // cửa hàng đều phát PrintJobNew tới mọi Agent).
            lock (_gate)
                if (!_assigned.Contains(pid)) return;
        }
        // Gom các PrintJobNew đến dồn (hóa đơn + 3 phiếu bếp) thành 1 lần hỏi; không bỏ lệnh nào
        // vì sau mỗi lệnh nhận được Agent đều hỏi tiếp.
        if (Interlocked.Exchange(ref _nudgePending, 1) == 1) return;
        _ = Task.Delay(150).ContinueWith(_ =>
        {
            Interlocked.Exchange(ref _nudgePending, 0);
            ScheduleClaim();
        }, TaskScheduler.Default);
    }

    void OnHubReconnected()
    {
        _ = Task.Run(async () =>
        {
            try
            {
                if (!IsRunning) return;
                // Máy chủ vừa khởi động lại (deploy): mọi Agent nối lại cùng lúc → lệch 0–4s.
                await Task.Delay(Jitter(4000));
                await RegisterAsync(refreshPrinters: false, force: true, CancellationToken.None);
                ScheduleClaim();
            }
            catch (Exception ex)
            {
                _log("Sau reconnect: " + SboxApiClient.FormatError(ex));
            }
        });
    }

    // ───────────────────────── Nhận lệnh ─────────────────────────

    void ScheduleClaim()
    {
        if (!IsRunning) return;
        _ = Task.Run(TryClaimAsync);
    }

    async Task TryClaimAsync()
    {
        List<Guid> busy;
        Guid agentId;
        lock (_gate)
        {
            if (!IsRunning || _agentId == Guid.Empty) return;
            if (_claimInFlight || _workers >= MaxWorkers)
            {
                // Đang hỏi dở / đủ việc → nhớ lại, hỏi tiếp khi rảnh.
                _claimRequested = true;
                return;
            }
            _claimRequested = false;
            _claimInFlight = true;
            // Chốt mã Agent lúc nhận lệnh: StartAsync/StopAsync (đổi máy in) đặt _agentId = rỗng giữa chừng
            // → «in xong» gửi mã rỗng bị 404 → lệnh đã in thành STUCK_PRINTING → in lại 2 phiếu.
            agentId = _agentId;
            busy = _busyPrinters.Keys.ToList();
        }

        var gotJob = false;
        var workerStarted = false;
        try
        {
            ClaimJob? job;
            try
            {
                job = await _api.ClaimAsync(agentId, busy, CancellationToken.None);
                _claimFailStreak = 0;
            }
            catch (Exception ex)
            {
                _claimFailStreak++;
                _log("Hỏi lệnh: " + SboxApiClient.FormatError(ex));
                await TryReloginIfNeededAsync(ex, CancellationToken.None);
                return;
            }
            if (job == null) return;
            gotJob = true;

            // Ghi mốc lần gửi in NGAY khi nhận và trong lúc còn giữ cờ: từ đây lần in cũ của cùng lệnh
            // (đang in dở ở máy khác, đang chờ báo «in xong») không được báo thay cho lần này nữa.
            NoteDispatch(job);

            bool settled, reprint, active, assigned;
            lock (_gate)
            {
                active = _activeJobs.Contains(ActiveKey(job));
                settled = _settled.Contains(job.JobId);
                reprint = settled && IsUserReprint(job);
                if (reprint)
                {
                    // «In lại» dùng lại đúng mã lệnh cũ. Trước đây Agent thấy mã đã xử lý nên chỉ báo «in xong»
                    // mà không in — máy bếp hết giấy, thay giấy rồi bấm «In lại» vẫn không ra phiếu.
                    ForgetSettledLocked(job.JobId);
                }
                assigned = _assigned.Contains(job.PrinterId);
            }
            // Máy chủ giao lại đúng lần gửi in đang chạy ở đây → lệnh đang chạy sẽ tự báo kết quả.
            if (active) return;
            if (settled && !reprint)
            {
                await ReportAlreadyPrintedAsync(job, agentId);
                return;
            }
            // Lần in trước chưa báo xong thì bỏ — đừng để «in xong» cũ đánh dấu lần in lại khi chưa ra giấy.
            if (reprint) _pending.Remove(job.JobId);

            if (!assigned)
            {
                // Nhả cho Agent khác (A6/Flutter) — đừng Fail cứng.
                await ReleaseSafe(job.JobId, agentId, "PRINTER_MISMATCH",
                    "Agent Windows không phục vụ máy in này — nhả cho Agent khác", job.DispatchKey);
                return;
            }

            var printer = await ResolvePrinterAsync(job.PrinterId);
            if (printer == null)
            {
                await ReleaseSafe(job.JobId, agentId, "NOT_LOCAL_PORT",
                    "Máy Windows này không kết nối được cổng in — nhả cho Agent khác", job.DispatchKey);
                return;
            }

            lock (_gate)
            {
                _activeJobs.Add(ActiveKey(job));
                EnterBusyLocked(job.PrinterId);
                _workers++;
                _claimInFlight = false;
                workerStarted = true;
            }
            _ = Task.Run(() => RunWorkerAsync(job, printer, agentId));
            // Còn chỗ → hỏi tiếp ngay lệnh của máy in khác trong lúc máy này đang in.
            ScheduleClaim();
        }
        catch (Exception ex)
        {
            _log("Hỏi lệnh: " + SboxApiClient.FormatError(ex));
        }
        finally
        {
            bool again;
            lock (_gate)
            {
                if (!workerStarted) _claimInFlight = false;
                again = !workerStarted && (gotJob || _claimRequested);
            }
            // Vừa có lệnh (kể cả lệnh phải nhả) → có thể còn lệnh khác: hỏi tiếp ngay.
            // Hàng đợi trống / lỗi mạng → chờ PrintJobNew hoặc nhịp dự phòng.
            if (again) ScheduleClaim();
        }
    }

    static string ActiveKey(ClaimJob job) => $"{job.JobId:N}|{job.DispatchKey}";

    void NoteDispatch(ClaimJob job)
    {
        var dispatchKey = job.DispatchKey;
        if (string.IsNullOrEmpty(dispatchKey)) return;
        lock (_gate)
        {
            _latestDispatch[job.JobId] = dispatchKey;
            if (_latestDispatch.Count > 300)
                foreach (var k in _latestDispatch.Keys.Where(k => k != job.JobId).Take(150).ToList())
                    _latestDispatch.Remove(k);
        }
        // Máy chủ giao lệnh với mốc gửi in KHÁC mục đang chờ báo «in xong» = người dùng «In lại».
        // Bỏ mục cũ dù lệnh còn trong _settled hay không — «in xong» cũ không được chốt lần in mới.
        var stale = _pending.Get(job.JobId);
        if (stale != null && !string.IsNullOrEmpty(stale.DispatchKey) && stale.DispatchKey != dispatchKey)
        {
            _pending.Remove(job.JobId);
            _log($"Bỏ báo «in xong» cũ job {Short(job.JobId)}: lệnh đã được «In lại»");
        }
    }

    /// <summary>
    /// Lệnh đã được giao lại với mốc gửi in mới («In lại» / «Chuyển máy») trong lúc lần này còn chạy:
    /// kết quả của lần này không còn nghĩa với máy chủ — báo lên là chốt nhầm lần in mới.
    /// </summary>
    bool Superseded(Guid jobId, string? dispatchKey)
    {
        if (string.IsNullOrEmpty(dispatchKey)) return false;
        lock (_gate) return _latestDispatch.TryGetValue(jobId, out var latest) && latest != dispatchKey;
    }

    /// <summary>
    /// Lệnh đã xử lý quay lại do người dùng bấm «In lại» (không phải máy chủ giao lại lệnh kẹt):
    /// lần trước chưa ra giấy, hoặc mốc lần gửi in đã đổi. Gọi khi đang giữ _gate.
    /// </summary>
    bool IsUserReprint(ClaimJob job) =>
        _notPrinted.Contains(job.JobId)
        || (!string.IsNullOrEmpty(job.DispatchKey)
            && _settledDispatch.TryGetValue(job.JobId, out var done)
            && done != job.DispatchKey);

    /// <summary>Đã in rồi mà máy chủ vẫn giao lại → chỉ báo «in xong», không in chồng.</summary>
    async Task ReportAlreadyPrintedAsync(ClaimJob job, Guid agentId)
    {
        var err = await TryCompleteOnceAsync(job.JobId, agentId, CompleteAttemptTimeout);
        if (err == null || IsPermanentCompleteRejection(err))
        {
            if (_pending.Remove(job.JobId))
                _log(err == null
                    ? $"✓ Đã báo lại «in xong» job {Short(job.JobId)}"
                    : $"Bỏ báo «in xong» job {Short(job.JobId)}: máy chủ không nhận — {SboxApiClient.FormatError(err)}");
            return;
        }
        // Lỗi tạm: đừng nuốt — lưu hàng chờ để nền gửi lại.
        QueuePendingComplete(job.JobId, agentId, job.PrinterId, job.DispatchKey, SboxApiClient.FormatError(err));
    }

    async Task<PrinterItem?> ResolvePrinterAsync(Guid printerId)
    {
        PrinterItem? printer;
        lock (_gate) _printers.TryGetValue(printerId, out printer);
        if (printer != null && ConnLabel.CanPrintOnWindows(printer)) return printer;
        try
        {
            printer = await _api.GetPrinterAsync(printerId, CancellationToken.None);
            lock (_gate) _printers[printer.Id] = printer;
        }
        catch (Exception ex) { _log("GetPrinter: " + SboxApiClient.FormatError(ex)); }
        return printer != null && ConnLabel.CanPrintOnWindows(printer) ? printer : null;
    }

    // ───────────────────────── In ─────────────────────────

    /// <summary>Giai đoạn xử lý một lệnh — quyết định lỗi/hết giờ có phải «có thể đã in» không.</summary>
    sealed class JobProgress
    {
        public string? DispatchKey;
        /// <summary>Đã bắt đầu đẩy byte ra máy in (từ đây lỗi có thể đã ra giấy).</summary>
        public volatile bool StartedSending;
        /// <summary>Đã gửi xong mọi bản ra máy in.</summary>
        public volatile bool Sent;
    }

    async Task RunWorkerAsync(ClaimJob job, PrinterItem printer, Guid agentId)
    {
        try
        {
            _log($"Nhận lệnh in {Short(job.JobId)} · {DocTypes.LabelOf(job.DocumentType)} → {printer.Name}");
            await ProcessJobAsync(job, printer, agentId);
        }
        catch (Exception ex)
        {
            _log($"Lệnh in {Short(job.JobId)}: {SboxApiClient.FormatError(ex)}");
        }
        finally
        {
            lock (_gate)
            {
                _activeJobs.Remove(ActiveKey(job));
                LeaveBusyLocked(job.PrinterId);
                _workers--;
            }
            ScheduleClaim();
        }
    }

    async Task ProcessJobAsync(ClaimJob job, PrinterItem printer, Guid agentId)
    {
        using var timeoutCts = new CancellationTokenSource(JobTimeout);
        var progress = new JobProgress { DispatchKey = job.DispatchKey };
        try
        {
            await ProcessJobCoreAsync(job, printer, agentId, progress, timeoutCts.Token);
        }
        catch (OperationCanceledException)
        {
            // OCE ở đây có thể là hết 75 giây của lệnh HOẶC HttpClient hết giờ (30 giây) khi gọi máy chủ.
            // Trước đây mọi OCE đều thành PRINT_TIMEOUT + «có thể đã in» → MarkPrinting hết giờ cũng bị coi là
            // đã in, lệnh chưa ra giấy biến mất. Phân theo giai đoạn: chỉ «có thể đã in» khi đã đẩy byte ra máy in.
            if (progress.Sent)
            {
                // Phòng hờ (báo «in xong» tự bắt lỗi): giấy đã ra — xếp hàng báo lại, KHÔNG báo lỗi.
                QueuePendingComplete(job.JobId, agentId, job.PrinterId, progress.DispatchKey, "OCE sau khi in");
            }
            else if (progress.StartedSending)
            {
                _log($"✗ Quá {JobTimeout.TotalSeconds:0} giây khi in job {Short(job.JobId)} → {printer.Name}");
                await FailSafe(job.JobId, agentId, "PRINT_TIMEOUT",
                    $"In quá {JobTimeout.TotalSeconds:0} giây (máy in/mạng không phản hồi).", progress.DispatchKey);
            }
            else
            {
                // Chưa gửi gì ra máy in (hết giờ khi gọi máy chủ) → nhả lệnh để được nhận lại, không báo «đã in».
                _log($"Hết giờ gọi máy chủ trước khi in job {Short(job.JobId)} — nhả lệnh để nhận lại");
                await ReleaseNotPrintedAsync(job.JobId, agentId, "API_TIMEOUT",
                    "Agent hết giờ gọi máy chủ trước khi in — xếp lại hàng đợi", progress.DispatchKey);
            }
        }
    }

    async Task ProcessJobCoreAsync(ClaimJob job, PrinterItem printer, Guid agentId, JobProgress progress,
        CancellationToken ct)
    {
        // Giữ mốc lần gửi in: bản nạp lại payload (EnsurePayloadAsync) không có trường này.
        var dispatchKey = job.DispatchKey;

        // Trình duyệt cùng máy đang in thẳng ra đúng máy in này → chờ tới lượt, chưa báo «đang in».
        var printerLock = PrinterLock(printer.Id);
        if (!await printerLock.WaitAsync(PrinterWait, ct))
        {
            await ReleaseNotPrintedAsync(job.JobId, agentId, "PRINTER_BUSY",
                "Máy in đang in lệnh khác quá lâu — xếp lại hàng đợi", dispatchKey);
            return;
        }
        try
        {
            job = await EnsurePayloadAsync(job, ct);

            // Chỉ in khi máy chủ xác nhận «đang in». Không xác nhận được mà vẫn in thì máy chủ còn coi lệnh là
            // «chưa in» → giao Agent khác hoặc báo «chưa in» → ra hai phiếu. Thử lại một lần rồi nhả lệnh.
            var marked = false;
            for (var attempt = 0; attempt < 2 && !marked; attempt++)
            {
                try
                {
                    if (attempt > 0) await Task.Delay(600, ct);
                    await _api.MarkPrintingAsync(job.JobId, agentId, ct);
                    marked = true;
                }
                // Chỉ hết 75 giây của lệnh mới dừng hẳn; HttpClient hết giờ (OCE khác) là lỗi mạng → thử lại / nhả.
                catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                catch (Exception ex) { _log("MarkPrinting: " + SboxApiClient.FormatError(ex)); }
            }
            if (!marked)
            {
                // Token riêng: MarkPrinting hết giờ 2 lần (~60 giây) thì mốc 75 giây gần cạn, nhả sẽ hỏng
                // → lệnh kẹt «Printing» rồi máy chủ hủy STUCK_PRINTING dù chưa in.
                await ReleaseNotPrintedAsync(job.JobId, agentId, "MARK_PRINTING_FAILED",
                    "Agent không xác nhận được bắt đầu in — xếp lại hàng đợi", dispatchKey);
                return;
            }

            await PrintToPaperAsync(job, printer, progress, ct);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested || progress.StartedSending)
        {
            // Hết 75 giây (hoặc hủy khi đang gửi ra máy in) → ProcessJobAsync phân theo giai đoạn.
            throw;
        }
        catch (OperationCanceledException ex)
        {
            // HttpClient hết giờ khi gọi máy chủ TRƯỚC khi in (nạp payload, MarkPrinting…): chưa ra giấy →
            // nhả lệnh để được nhận lại, không báo «có thể đã in».
            _log($"Lỗi mạng trước khi in job {Short(job.JobId)}: {SboxApiClient.FormatError(ex)} — nhả lệnh");
            await ReleaseNotPrintedAsync(job.JobId, agentId, "API_TIMEOUT",
                "Agent hết giờ gọi máy chủ trước khi in — xếp lại hàng đợi", dispatchKey);
            return;
        }
        catch (MaybePrintedException ex)
        {
            _log($"✗ Lỗi khi đang in (có thể đã ra giấy) → {printer.Name}: {ex.Message}");
            await _api.ReportHealthAsync(printer.Id, "Offline", ex.Message, CancellationToken.None);
            // PRINT_TIMEOUT: máy bán coi là «có thể đã in», không tự in lại ở máy khác.
            await FailSafe(job.JobId, agentId, "PRINT_TIMEOUT", ex.Message, dispatchKey);
            return;
        }
        catch (Exception ex)
        {
            _log($"✗ Lỗi in → {printer.Name}: {SboxApiClient.FormatError(ex)}");
            await _api.ReportHealthAsync(printer.Id, "Offline", SboxApiClient.FormatError(ex), CancellationToken.None);
            await FailSafe(job.JobId, agentId, "PRINT_FAILED", SboxApiClient.FormatError(ex), dispatchKey, printed: false);
            return;
        }
        finally { printerLock.Release(); }

        try
        {
            await ReportPrintedAsync(job, agentId, printer, dispatchKey);
        }
        catch (Exception ex)
        {
            // Phòng hờ: báo «in xong» tự bắt lỗi. Giấy đã ra → KHÔNG báo PRINT_FAILED (máy bán sẽ in lại).
            _log($"Đã in nhưng lỗi sau khi in: {SboxApiClient.FormatError(ex)} — sẽ báo «in xong» lại");
            QueuePendingComplete(job.JobId, agentId, job.PrinterId, dispatchKey, SboxApiClient.FormatError(ex));
        }
    }

    SemaphoreSlim PrinterLock(Guid printerId)
    {
        lock (_gate)
        {
            if (!_printerLocks.TryGetValue(printerId, out var l))
                _printerLocks[printerId] = l = new SemaphoreSlim(1, 1);
            return l;
        }
    }

    void EnterBusyLocked(Guid printerId) =>
        _busyPrinters[printerId] = _busyPrinters.GetValueOrDefault(printerId) + 1;

    void LeaveBusyLocked(Guid printerId)
    {
        if (_busyPrinters.GetValueOrDefault(printerId) is var n && n <= 1) _busyPrinters.Remove(printerId);
        else _busyPrinters[printerId] = n - 1;
    }

    /// <summary>
    /// Đưa một lệnh ra giấy (bên gọi đang giữ khóa máy in). Lỗi thường = CHƯA ra giấy;
    /// <see cref="MaybePrintedException"/> hoặc bị hủy khi <c>StartedSending</c> = có thể đã ra giấy.
    /// </summary>
    async Task PrintToPaperAsync(ClaimJob job, PrinterItem printer, JobProgress progress, CancellationToken ct)
    {
        if (string.Equals(job.PayloadFormat, "PdfBase64", StringComparison.OrdinalIgnoreCase))
        {
            // Chứng từ A4/A5: in qua driver Windows (máy in văn phòng), không gửi RAW.
            if (!ConnLabel.IsUsb(printer))
                throw new InvalidOperationException(
                    "Chứng từ A4/A5 cần máy in đã cài trên Windows — máy in mạng hãy cài driver rồi chọn máy in Windows.");
            var pdf = Convert.FromBase64String((job.Payload ?? "").Trim());
            _log($"In PDF {pdf.Length / 1024} KB → {printer.Name} ({printer.UsbDeviceName})");
            progress.StartedSending = true;
            await PdfPagePrinter.PrintAsync(
                printer.UsbDeviceName!, pdf, job.Copies,
                "SBOX " + DocTypes.LabelOf(job.DocumentType), ct: ct).WaitAsync(ct);
            progress.Sent = true;
            return;
        }

        if (WindowsSpooler.IsPagePaper(printer.PaperSize))
            throw new InvalidOperationException(
                $"Máy in {printer.PaperSize} «{printer.Name}» chỉ in chứng từ khổ trang — phiếu nhiệt hãy gán cho máy in nhiệt.");

        var bytes = EscPosBuilder.BuildFromJob(job, printer);
        if (bytes.Length == 0)
            throw new InvalidOperationException("Payload in rỗng / không đọc được");

        var label = LanPrinterSender.IsLabelLanguage(bytes);
        if (!label && IsTsplLabelPrinter(printer))
            throw new InvalidOperationException(
                $"Máy tem «{printer.Name}» dùng ngôn ngữ TSPL nhưng nhận phiếu thường — gán máy in tem cho đúng loại tem.");

        _log($"Gửi {bytes.Length} byte → {printer.Name} ({(ConnLabel.IsUsb(printer) ? printer.UsbDeviceName : printer.LanHost + ":" + printer.LanPort)})");

        // Lệnh tem đã ghi sẵn số bản (PRINT n) — gửi lại theo Copies là ra gấp đôi, gấp ba.
        var copies = label ? 1 : Math.Clamp(job.Copies, 1, 10);
        progress.StartedSending = true;
        for (var i = 0; i < copies; i++)
        {
            try { await SendToPrinterAsync(printer, bytes, ct); }
            catch (Exception ex) when (i > 0 && ex is not OperationCanceledException and not MaybePrintedException)
            {
                // Các bản trước đã ra giấy: in lại cả lệnh là trùng phiếu.
                throw new MaybePrintedException($"Đã in {i}/{copies} bản rồi dừng: {ex.Message}");
            }
            if (i + 1 < copies) await Task.Delay(200, ct);
        }
        progress.Sent = true;
    }

    /// <summary>Máy in tem khai ngôn ngữ TSPL (mặc định của máy tem) — cùng quy tắc với app bán hàng.</summary>
    static bool IsTsplLabelPrinter(PrinterItem p) =>
        string.Equals(p.PrinterBrand, "label", StringComparison.OrdinalIgnoreCase)
        && (string.IsNullOrWhiteSpace(p.TextMode) || p.TextMode.Contains("tspl", StringComparison.OrdinalIgnoreCase));

    static async Task SendToPrinterAsync(PrinterItem printer, byte[] bytes, CancellationToken ct)
    {
        if (ConnLabel.IsUsb(printer))
        {
            // SendRaw tự gỡ lệnh kẹt trong ~27 giây. WaitAsync chỉ để driver treo hẳn cũng không giữ mãi lệnh in.
            await Task.Run(() => WindowsSpooler.SendRaw(printer.UsbDeviceName!, bytes), ct).WaitAsync(ct);
            return;
        }

        var host = printer.LanHost!;
        var port = printer.LanPort > 0 ? printer.LanPort : 9100;
        await LanPrinterSender.SendAsync(host, port, bytes, ct);
    }

    async Task<ClaimJob> EnsurePayloadAsync(ClaimJob job, CancellationToken ct)
    {
        var payload = job.Payload ?? "";
        if (payload.Trim().Length >= 32) return job;
        try
        {
            var full = await _api.GetJobAsync(job.JobId, ct);
            if (full != null && !string.IsNullOrWhiteSpace(full.Payload) && full.Payload.Trim().Length > payload.Trim().Length)
            {
                _log($"Nạp lại payload job {Short(job.JobId)} ({full.Payload!.Length} ký tự)");
                return full;
            }
        }
        catch (Exception ex)
        {
            _log("Refill payload: " + SboxApiClient.FormatError(ex));
        }
        return job;
    }

    // ───────────────────────── In thẳng từ trình duyệt cùng máy ─────────────────────────

    async Task<(int Status, object Body)> HandleLocalAsync(
        string method, string path, JsonElement? body, CancellationToken ct)
    {
        if (method == "GET" && path == "/v1/status")
        {
            List<Guid> served;
            lock (_gate)
                served = _assigned.Where(id => _printers.TryGetValue(id, out var p) && CanPrintLocal(p)).ToList();
            return (200, new
            {
                ok = true,
                app = "sbox-print-agent",
                version = AppVersion,
                running = IsRunning,
                deviceId = _deviceId,
                agentId = _agentId,
                storeId = _api.StoreId,
                printerIds = served,
            });
        }
        if (method == "POST" && path == "/v1/print" && body is { } b)
            return (200, await PrintLocalAsync(b));
        return (404, new { ok = false, error = "Không có lệnh này" });
    }

    /// <summary>Máy in đã tắt trên SBOX: để máy chủ đổi sang máy mặc định, không in thẳng.</summary>
    static bool CanPrintLocal(PrinterItem p) => p.IsActive && ConnLabel.CanPrintOnWindows(p);

    /// <summary>
    /// In một lệnh trình duyệt gửi thẳng. <c>printed=false</c> + <c>fallback=true</c> khi chắc chắn chưa ra giấy
    /// (trình duyệt chuyển sang gửi qua máy chủ, không sợ in đôi); <c>printed=null</c> khi có thể đã ra giấy.
    /// </summary>
    async Task<object> PrintLocalAsync(JsonElement b)
    {
        string? Str(string name) => b.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String
            ? v.GetString() : null;
        static object NotPrinted(string error, bool fallback = true) =>
            new { ok = false, printed = (bool?)false, fallback, error };
        static object MaybePrinted(string error) =>
            new
            {
                ok = false, printed = (bool?)null, fallback = false,
                error = error.TrimEnd('.', ' ') + " — CÓ THỂ ĐÃ IN, kiểm tra giấy trước khi in lại",
            };

        if (!IsRunning) return NotPrinted("Agent chưa bật nhận lệnh in");
        if (!Guid.TryParse(Str("printerId"), out var printerId)) return NotPrinted("Thiếu printerId", fallback: false);
        bool assigned;
        lock (_gate) assigned = _assigned.Contains(printerId);
        if (!assigned) return NotPrinted("Agent máy này không phục vụ máy in đó");

        var printer = await ResolvePrinterAsync(printerId);
        if (printer == null || !CanPrintLocal(printer)) return NotPrinted("Máy này không kết nối được cổng in");

        var copies = b.TryGetProperty("copies", out var c) && c.ValueKind == JsonValueKind.Number && c.TryGetInt32(out var n) ? n : 1;
        var job = new ClaimJob(
            Guid.NewGuid(), printerId,
            Str("documentType") ?? "SaleInvoice",
            Str("payloadFormat") ?? "EscPosBase64",
            Str("payload"),
            Math.Clamp(copies, 1, 10),
            Str("referenceNo"));
        if (string.IsNullOrWhiteSpace(job.Payload)) return NotPrinted("Payload in rỗng", fallback: false);

        // Không theo ct (cổng in thẳng đóng khi đổi danh sách máy in): phiếu đang in phải ra trọn và trả lời được.
        using var timeout = new CancellationTokenSource(JobTimeout);
        lock (_gate) EnterBusyLocked(printerId);
        var progress = new JobProgress();
        var printerLock = PrinterLock(printerId);
        var held = false;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            await printerLock.WaitAsync(timeout.Token);
            held = true;
            _log($"In thẳng từ trình duyệt · {DocTypes.LabelOf(job.DocumentType)} → {printer.Name}");
            await PrintToPaperAsync(job, printer, progress, timeout.Token);
            _log($"✓ In thẳng xong → {printer.Name} ({sw.ElapsedMilliseconds} ms)");
            return new { ok = true, printed = (bool?)true, agentId = _agentId, printerName = printer.Name };
        }
        catch (OperationCanceledException)
        {
            _log($"✗ In thẳng quá {JobTimeout.TotalSeconds:0}s → {printer.Name}");
            return progress.StartedSending
                ? MaybePrinted($"Quá {JobTimeout.TotalSeconds:0} giây chưa in xong")
                : NotPrinted("Máy in đang bận in lệnh khác");
        }
        catch (MaybePrintedException ex)
        {
            _log($"✗ In thẳng lỗi khi đang in (có thể đã ra giấy) → {printer.Name}: {ex.Message}");
            _ = _api.ReportHealthAsync(printer.Id, "Offline", ex.Message, CancellationToken.None);
            return MaybePrinted(ex.Message);
        }
        catch (Exception ex)
        {
            var msg = SboxApiClient.FormatError(ex);
            _log($"✗ In thẳng lỗi → {printer.Name}: {msg}");
            _ = _api.ReportHealthAsync(printer.Id, "Offline", msg, CancellationToken.None);
            // Chưa ra giấy → trình duyệt gửi qua máy chủ (Agent khác / máy khác).
            return NotPrinted(msg);
        }
        finally
        {
            if (held) printerLock.Release();
            lock (_gate) LeaveBusyLocked(printerId);
            // Lệnh máy chủ của máy in này bị bỏ qua trong lúc in thẳng → hỏi lại ngay.
            ScheduleClaim();
        }
    }

    // ───────────────────────── Báo máy chủ ─────────────────────────

    /// <summary>Mỗi lần gọi «in xong» tối đa ngần này — không để HttpClient 30 giây giữ lệnh kế tiếp.</summary>
    static readonly TimeSpan CompleteAttemptTimeout = TimeSpan.FromSeconds(10);

    /// <summary>Lần gửi lại «in xong» ở nền: ngắn hơn để ít giữ vòng nhận lệnh.</summary>
    static readonly TimeSpan FlushAttemptTimeout = TimeSpan.FromSeconds(6);

    /// <summary>Thông báo máy chủ khi lệnh ở trạng thái không nhận «in xong» (PosPrintJobsController.Complete).</summary>
    const string CompleteRejectedMessage = "Không hoàn thành job";

    /// <summary>
    /// Máy chủ từ chối hẳn «in xong» (gửi lại vô ích): CHỈ khi 404 kèm thông báo «Không hoàn thành job» — lệnh đã
    /// ở trạng thái cuối khác (người dùng hủy / «In lại» / lỗi khác). 404 «Không tìm thấy print agent», 403, 5xx,
    /// lỗi mạng… đều coi là tạm (lưu hàng chờ, hết hạn 24 giờ). Lệnh đã Completed thì máy chủ trả 200 (idempotent).
    /// </summary>
    static bool IsPermanentCompleteRejection(Exception ex) =>
        ex is ApiException { StatusCode: 404, ServerMessage: string msg }
        && msg.Normalize(System.Text.NormalizationForm.FormC)
            .Contains(CompleteRejectedMessage.Normalize(System.Text.NormalizationForm.FormC),
                StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Gọi «in xong» một lần với giới hạn thời gian riêng (không dùng mốc 75 giây của lệnh).
    /// Trả null nếu thành công; ngược lại trả lỗi.
    /// </summary>
    async Task<Exception?> TryCompleteOnceAsync(Guid jobId, Guid agentId, TimeSpan timeout)
    {
        using var cts = new CancellationTokenSource(timeout);
        try
        {
            await _api.CompleteAsync(jobId, agentId, cts.Token);
            return null;
        }
        catch (Exception ex)
        {
            return ex;
        }
    }

    /// <summary>
    /// Giấy ĐÃ ra: báo «in xong», thử lại vài lần có lùi; vẫn lỗi thì lưu hàng chờ bền và gửi lại ở nền.
    /// Không bao giờ ném lỗi và không bao giờ báo Fail thay cho «in xong» — báo lỗi làm máy bán in lại (2 phiếu).
    /// </summary>
    async Task ReportPrintedAsync(ClaimJob job, Guid agentId, PrinterItem printer, string? dispatchKey)
    {
        if (Superseded(job.JobId, dispatchKey))
        {
            _log($"Đã in → {printer.Name}, nhưng lệnh {Short(job.JobId)} vừa được «In lại» — không báo thay lần in mới");
            return;
        }
        // Ghi nhận đã in TRƯỚC khi gọi mạng: nếu máy chủ giao lại lệnh này thì chỉ báo xong, không in lần 2.
        MarkSettled(job.JobId, dispatchKey);
        lock (_gate) _notPrintedReleases.Remove(job.JobId);

        // Thử ngay 3 lần (lùi 0,8 s → 2 s) nhưng không quá ~15 giây tổng: mạng mất thì để hàng chờ nền lo,
        // lệnh in kế tiếp không bị giữ lâu.
        Exception? last = null;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        for (var attempt = 0; attempt < 3; attempt++)
        {
            if (attempt > 0)
            {
                if (sw.Elapsed > TimeSpan.FromSeconds(15)) break;
                await Task.Delay(TimeSpan.FromMilliseconds(400 * attempt * attempt + 400));
                if (Superseded(job.JobId, dispatchKey)) return;
            }
            last = await TryCompleteOnceAsync(job.JobId, agentId, CompleteAttemptTimeout);
            if (last == null) break;
            _log($"Complete lần {attempt + 1} lỗi: {SboxApiClient.FormatError(last)}");
            if (IsPermanentCompleteRejection(last)) break;
        }

        if (last == null)
        {
            _pending.Remove(job.JobId);
            await _api.ReportHealthAsync(printer.Id, "Online", null, CancellationToken.None);
            _log($"✓ Đã in xong {Short(job.JobId)} → {printer.Name}");
            return;
        }

        if (IsPermanentCompleteRejection(last))
        {
            // Lệnh đã ở trạng thái cuối khác trên máy chủ (người dùng hủy / In lại…). Giấy vẫn đã ra; không báo lỗi.
            _log($"Đã in → {printer.Name}, máy chủ không nhận «in xong» (lệnh đã đổi trạng thái): " +
                 SboxApiClient.FormatError(last));
            return;
        }

        _log($"Đã in → {printer.Name} nhưng chưa báo được «in xong» — lưu hàng chờ, sẽ gửi lại");
        QueuePendingComplete(job.JobId, agentId, job.PrinterId, dispatchKey, SboxApiClient.FormatError(last));
        _ = TryReloginIfNeededAsync(last, CancellationToken.None);
    }

    void QueuePendingComplete(Guid jobId, Guid agentId, Guid printerId, string? dispatchKey, string error)
    {
        if (Superseded(jobId, dispatchKey)) return;
        MarkSettled(jobId, dispatchKey);
        var now = DateTime.UtcNow;
        _pending.Add(new PendingCompletes.Entry
        {
            JobId = jobId,
            AgentId = agentId,
            StoreId = _api.StoreId,
            PrinterId = printerId,
            DispatchKey = dispatchKey,
            PrintedUtc = now,
            NextTryUtc = now + TimeSpan.FromSeconds(10),
            LastError = error.Length > 300 ? error[..300] : error,
        });
    }

    /// <summary>Gửi lại hàng chờ «in xong» ở nền (mỗi lúc chỉ một lượt chạy).</summary>
    void KickPendingFlush()
    {
        if (!IsRunning || _pending.Count == 0 || !_pending.AnyDue(DateTime.UtcNow)) return;
        if (Interlocked.CompareExchange(ref _flushInFlight, 1, 0) != 0) return;
        _ = Task.Run(async () =>
        {
            try { await FlushPendingCompletesAsync(); }
            catch (Exception ex) { _log("Gửi lại «in xong»: " + SboxApiClient.FormatError(ex)); }
            finally { Interlocked.Exchange(ref _flushInFlight, 0); }
        });
    }

    async Task FlushPendingCompletesAsync()
    {
        var now = DateTime.UtcNow;
        foreach (var e in _pending.PruneExpired(now))
            _log($"Bỏ báo «in xong» job {Short(e.JobId)}: quá {PendingCompletes.MaxAge.TotalHours:0} giờ chưa gửi được");

        foreach (var snapshot in _pending.Due(now))
        {
            if (!IsRunning) return;
            // Đăng nhập cửa hàng khác: để nguyên, chờ đăng nhập lại đúng cửa hàng (hết hạn thì tự bỏ).
            if (snapshot.StoreId != null && _api.StoreId != null && snapshot.StoreId != _api.StoreId) continue;

            // Dùng chung cờ với vòng nhận lệnh: không gửi «in xong» cũ trong lúc máy chủ đang giao lại đúng lệnh
            // đó («In lại» đã Claimed cho Agent này → máy chủ nhận «in xong» cũ, lần in lại mất). Vòng nhận đang
            // chạy thì dừng lượt này, lượt sau thử tiếp.
            lock (_gate)
            {
                if (_claimInFlight) return;
                _claimInFlight = true;
            }
            Exception? err;
            Guid jobId;
            try
            {
                // Kiểm lại sau khi giữ cờ: mục còn không, mốc gửi in có còn là mốc mới nhất Agent biết không.
                var e = _pending.Get(snapshot.JobId);
                if (e == null) continue;
                jobId = e.JobId;
                if (Superseded(jobId, e.DispatchKey))
                {
                    _pending.Remove(jobId);
                    _log($"Bỏ báo «in xong» cũ job {Short(jobId)}: lệnh đã được «In lại»");
                    continue;
                }
                var agentId = e.AgentId != Guid.Empty ? e.AgentId : _agentId;
                if (agentId == Guid.Empty) continue;
                err = await TryCompleteOnceAsync(jobId, agentId, FlushAttemptTimeout);
            }
            finally
            {
                bool again;
                lock (_gate)
                {
                    _claimInFlight = false;
                    again = _claimRequested;
                }
                // Có lệnh mới tới trong lúc giữ cờ → nhận ngay, không chờ nhịp dự phòng.
                if (again) ScheduleClaim();
            }

            if (err == null)
            {
                _pending.Remove(jobId);
                _log($"✓ Đã báo lại «in xong» job {Short(jobId)}");
                continue;
            }
            if (IsPermanentCompleteRejection(err))
            {
                // Lệnh đã ở trạng thái cuối khác — gửi lại mãi vô ích.
                _pending.Remove(jobId);
                _log($"Bỏ báo «in xong» job {Short(jobId)}: máy chủ không nhận — {SboxApiClient.FormatError(err)}");
                continue;
            }
            _pending.Reschedule(jobId, DateTime.UtcNow, SboxApiClient.FormatError(err));
            await TryReloginIfNeededAsync(err, CancellationToken.None);
            // Máy chủ có trả lời (vd 404 Agent, 403) thì mục sau vẫn có thể được — đi tiếp.
            // Lỗi mạng / hết giờ thì mục sau cũng lỗi — dừng lượt này, chờ lượt sau.
            if (err is ApiException { StatusCode: not null }) continue;
            return;
        }
    }

    /// <param name="printed">false = chắc chắn chưa gửi được ra máy in; mặc định coi như có thể đã in.</param>
    async Task FailSafe(Guid jobId, Guid agentId, string code, string msg, string? dispatchKey = null, bool printed = true)
    {
        if (Superseded(jobId, dispatchKey)) return;
        try { await _api.FailAsync(jobId, agentId, code, msg, CancellationToken.None); }
        catch { /* ignore */ }
        MarkSettled(jobId, dispatchKey, printed);
    }

    /// <summary>
    /// Nhả lệnh CHƯA in vì lỗi mạng / máy chủ trước khi in. Máy chủ hoàn AttemptCount khi nhả nên lệnh có thể quay
    /// vòng nhả ↔ nhận mãi tới khi bị hủy STALE_QUEUED (5 phút, thông báo sai). Quá <see cref="MaxNotPrintedReleases"/>
    /// lần thì báo lỗi rõ «chưa in» để thu ngân thấy và in lại.
    /// </summary>
    async Task ReleaseNotPrintedAsync(Guid jobId, Guid agentId, string code, string msg, string? dispatchKey)
    {
        int n;
        lock (_gate)
        {
            _notPrintedReleases.TryGetValue(jobId, out n);
            n++;
            if (n > MaxNotPrintedReleases) _notPrintedReleases.Remove(jobId);
            else
            {
                _notPrintedReleases[jobId] = n;
                if (_notPrintedReleases.Count > 200)
                    foreach (var k in _notPrintedReleases.Keys.Where(k => k != jobId).Take(100).ToList())
                        _notPrintedReleases.Remove(k);
            }
        }
        if (n > MaxNotPrintedReleases)
        {
            _log($"✗ Job {Short(jobId)}: lỗi mạng trước khi in {n} lần — báo lỗi (chưa in)");
            await FailSafe(jobId, agentId, code, $"{msg} (đã thử {n} lần, CHƯA in)", dispatchKey, printed: false);
            return;
        }
        await ReleaseSafe(jobId, agentId, code, msg, dispatchKey);
    }

    async Task ReleaseSafe(Guid jobId, Guid agentId, string code, string msg, string? dispatchKey)
    {
        if (Superseded(jobId, dispatchKey)) return;
        try
        {
            await _api.ReleaseAsync(jobId, agentId, code, msg, CancellationToken.None);
            _log($"Nhả job {Short(jobId)} ({code})");
        }
        catch (Exception ex)
        {
            _log("Release lỗi → fail: " + SboxApiClient.FormatError(ex));
            await FailSafe(jobId, agentId, code, msg, dispatchKey, printed: false);
        }
        // Không MarkSettled — job có thể quay lại Agent này sau khi reclaim.
    }

    /// <summary>Bỏ dấu «đã chốt» của một lệnh. Gọi khi đang giữ _gate.</summary>
    void ForgetSettledLocked(Guid jobId)
    {
        _settled.Remove(jobId);
        _settledOrder.Remove(jobId);
        _settledDispatch.Remove(jobId);
        _notPrinted.Remove(jobId);
    }

    void MarkSettled(Guid jobId, string? dispatchKey = null, bool printed = true)
    {
        lock (_gate)
        {
            _settled.Add(jobId);
            _settledOrder.Remove(jobId);
            _settledOrder.Add(jobId);
            if (printed) _notPrinted.Remove(jobId);
            else _notPrinted.Add(jobId);
            if (!string.IsNullOrEmpty(dispatchKey)) _settledDispatch[jobId] = dispatchKey;
            while (_settledOrder.Count > 120) ForgetSettledLocked(_settledOrder[0]);
            // Lệnh chưa ra giấy không lưu xuống đĩa: mở lại Agent rồi «In lại» vẫn phải in thật.
            _settings.SettledJobIds = _settledOrder
                .Where(x => !_notPrinted.Contains(x))
                .TakeLast(100)
                .Select(x => _settledDispatch.TryGetValue(x, out var k) ? $"{x:D}|{k}" : x.ToString("D"))
                .ToList();
        }
        TrySaveSettings();
    }

    void TrySaveSettings()
    {
        try { _settings.Save(); }
        catch (Exception ex) { _log("Lưu cấu hình: " + ex.Message); }
    }

    async Task TryReloginIfNeededAsync(Exception ex, CancellationToken ct)
    {
        var auth = ex is ApiException { IsAuth: true } ||
                   SboxApiClient.FormatError(ex).Contains("401", StringComparison.Ordinal) ||
                   SboxApiClient.FormatError(ex).Contains("Unauthorized", StringComparison.OrdinalIgnoreCase);
        if (!auth || _relogin == null || !IsRunning) return;

        lock (_gate)
        {
            var now = DateTime.UtcNow;
            if ((now - _lastAuthRetryUtc).TotalSeconds < 20) return;
            _lastAuthRetryUtc = now;
        }

        try
        {
            _log("Token hết hạn / 401 — đang đăng nhập lại…");
            await _relogin(ct);
            if (_api.StoreId != null && !string.IsNullOrWhiteSpace(_api.AccessToken))
            {
                try
                {
                    await _hub.ConnectAsync(_api.BaseUrl, _api.AccessToken!, _api.StoreId.Value, ct);
                }
                catch (Exception hubEx)
                {
                    _log("SignalR sau re-login: " + SboxApiClient.FormatError(hubEx));
                }
                await RegisterAsync(refreshPrinters: true, force: true, ct);
                _log("Đã đăng nhập lại và đăng ký Agent.");
                ScheduleClaim();
            }
        }
        catch (Exception relogEx)
        {
            _log("Re-login thất bại: " + SboxApiClient.FormatError(relogEx));
        }
    }

    void OnForceStop(string deviceId)
    {
        if (!string.Equals(deviceId, _deviceId, StringComparison.OrdinalIgnoreCase)) return;
        _log("Agent bị tắt từ máy khác (forceStop)");
        _ = StopAsync(markOffline: false);
        _settings.AutoStartAgent = false;
        TrySaveSettings();
        ForceStoppedRemotely?.Invoke();
    }

    static string Short(Guid id) => id.ToString("N")[..8];

    public async ValueTask DisposeAsync() => await StopAsync(markOffline: true);
}
