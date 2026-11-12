using System.Reflection;

namespace SboxPrintAgent;

/// <summary>
/// Print Agent Windows — cùng cách chạy với Agent Flutter (pos_print_agent_service.dart):
/// <list type="bullet">
/// <item>In song song theo máy in (tối đa <see cref="MaxWorkers"/>), máy đang bận gửi kèm <c>excludePrinterIds</c>
///   → máy in hỏng / chậm không chặn phiếu của máy khác.</item>
/// <item>Vừa nhận được job → hỏi tiếp ngay (xả hàng đợi); hàng đợi trống → chờ PrintJobNew,
///   dự phòng 10s khi nối realtime / 3s khi mất, lỗi liên tiếp giãn tới 30s, lệch ngẫu nhiên 20%.</item>
/// <item>Heartbeat 12s kèm <c>onlinePrinterIds</c>; lỗi liên tiếp giãn tới 60s.</item>
/// <item>Chỉ in khi server xác nhận «đang in»; báo «in xong» thử 3 lần rồi cất lại gửi sau
///   (không bao giờ báo lỗi một phiếu đã in ra giấy).</item>
/// </list>
/// </summary>
public sealed class AgentService : IAsyncDisposable
{
    /// <summary>Lấy từ &lt;Version&gt; trong csproj — trước đây ghi tay nên server thấy sai bản.</summary>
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
    static readonly TimeSpan JobTimeout = TimeSpan.FromSeconds(75);
    static readonly TimeSpan PrinterRefreshEvery = TimeSpan.FromMinutes(2);
    static readonly TimeSpan PendingCompleteKeep = TimeSpan.FromMinutes(30);

    readonly SboxApiClient _api;
    readonly AppSettings _settings;
    readonly Action<string> _log;
    readonly PrintHubClient _hub;
    readonly Dictionary<Guid, PrinterItem> _printers = new();
    readonly object _gate = new();
    readonly Random _jitter = new();

    // —— Job đã chốt (in xong / báo lỗi) — giữ thứ tự để bỏ bớt cái cũ. ——
    readonly HashSet<Guid> _settled = new();
    readonly Queue<Guid> _settledOrder = new();
    // —— «In xong» chưa báo được lên server (mất mạng) → gửi lại mỗi nhịp heartbeat. ——
    readonly Dictionary<Guid, DateTime> _pendingCompletes = new();

    // —— Worker ——
    /// <summary>Mỗi máy in một khóa: lệnh từ máy chủ và lệnh in thẳng từ trình duyệt không chen nhau.</summary>
    readonly Dictionary<Guid, SemaphoreSlim> _printerLocks = new();
    LocalBridgeServer? _local;
    readonly HashSet<Guid> _busyPrinters = new();
    readonly HashSet<Guid> _activeJobs = new();
    int _workers;
    bool _claimInFlight;
    bool _claimRequested;
    int _claimFailStreak;
    int _registerFailStreak;
    int _nudgePending;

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
        _hub = new PrintHubClient(log);
        _hub.PrintJobNew += OnPrintJobNew;
        _hub.ForceStop += OnForceStop;
        _hub.Reconnected += OnHubReconnected;
        foreach (var id in settings.SettledJobIds)
            if (Guid.TryParse(id, out var g) && _settled.Add(g)) _settledOrder.Enqueue(g);
        foreach (var raw in settings.PendingCompletes)
        {
            var i = raw.IndexOf('|');
            if (i <= 0 || !Guid.TryParse(raw[..i], out var g) || !long.TryParse(raw[(i + 1)..], out var ms)) continue;
            _pendingCompletes[g] = DateTimeOffset.FromUnixTimeMilliseconds(ms).UtcDateTime;
        }
    }

    /// <summary>Cho phép tự đăng nhập lại khi token hết hạn (401).</summary>
    public void SetReloginHandler(Func<CancellationToken, Task>? handler) => _relogin = handler;

    /// <summary>
    /// Máy in tới được cổng in trên PC này (MainForm dò định kỳ). Trả null khi chưa dò xong —
    /// server khi đó giữ nguyên trạng thái máy in.
    /// </summary>
    public void SetOnlineProvider(Func<IReadOnlyCollection<Guid>?>? provider) => _onlineProvider = provider;

    /// <summary>Máy đang in — MainForm bỏ qua khi dò cổng 9100 để khỏi tranh kết nối với lệnh in.</summary>
    public bool IsPrinterBusy(Guid printerId)
    {
        lock (_gate) return _busyPrinters.Contains(printerId);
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

        await RegisterAsync(refreshPrinters: true, token);
        _claimLoop = Task.Run(() => ClaimLoopAsync(token), token);
        _heartbeatLoop = Task.Run(() => HeartbeatLoopAsync(token), token);
        StateChanged?.Invoke();
        _log($"Agent online · {AppVersion} · device={_deviceId} · printers={assigned.Count}");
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
        _agentId = Guid.Empty;
        lock (_gate)
        {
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
                // 12s khi ổn; heartbeat lỗi liên tiếp → 24, 48, 60s (máy chủ sập không bị dồn).
                var streak = _registerFailStreak;
                var sec = streak > 0 ? Math.Min(60, 12 << Math.Min(streak, 3)) : 12;
                await Task.Delay(TimeSpan.FromSeconds(sec) + Jitter(sec * 1000 / 10), ct);
                if (!IsRunning) break;
                await FlushPendingCompletesAsync(ct);
                var refresh = DateTime.UtcNow - _lastPrinterRefreshUtc > PrinterRefreshEvery;
                await RegisterAsync(refreshPrinters: refresh, ct);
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

    async Task RegisterAsync(bool refreshPrinters, CancellationToken ct)
    {
        if (!IsRunning || _api.StoreId == null) return;

        // Chống bão register (reconnect + heartbeat cùng lúc) — tối thiểu 8s giữa 2 lần.
        var now = DateTime.UtcNow;
        if (!refreshPrinters && (now - _lastRegisterUtc).TotalSeconds < 8)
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
                List<Guid> kept;
                lock (_gate)
                {
                    _assigned = _assigned.Where(alive.Contains).ToList();
                    kept = _assigned.ToList();
                }
                _settings.AssignedPrinterIds = kept.Select(x => x.ToString()).ToList();
                _settings.Save();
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
            var first = _agentId == Guid.Empty;
            _agentId = agentId;
            if (_settings.AgentId != agentId)
            {
                _settings.AgentId = agentId;
                _settings.Save();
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
            // Lệnh của máy in mà PC này không phục vụ → không hỏi server (mỗi lệnh in của cả
            // cửa hàng đều phát PrintJobNew tới mọi Agent).
            lock (_gate)
                if (!_assigned.Contains(pid)) return;
        }
        // Gom các PrintJobNew đến dồn (hóa đơn + 3 phiếu bếp) thành 1 lần hỏi; không bỏ lệnh nào
        // vì sau mỗi job có được Agent đều hỏi tiếp.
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
                _lastRegisterUtc = DateTime.MinValue;
                await RegisterAsync(refreshPrinters: false, CancellationToken.None);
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
        lock (_gate)
        {
            if (!IsRunning || _agentId == Guid.Empty) return;
            if (_claimInFlight || _workers >= MaxWorkers)
            {
                // Đang hỏi dở / đủ worker → nhớ lại, hỏi tiếp khi rảnh.
                _claimRequested = true;
                return;
            }
            _claimRequested = false;
            _claimInFlight = true;
            busy = _busyPrinters.ToList();
        }

        var agentId = _agentId;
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

            bool settled, active, assigned;
            lock (_gate)
            {
                settled = _settled.Contains(job.JobId);
                active = _activeJobs.Contains(job.JobId);
                assigned = _assigned.Contains(job.PrinterId);
            }

            if (settled)
            {
                // Đã in rồi mà server vẫn giao lại → báo xong để không in chồng.
                await ReportCompleteAsync(job.JobId, agentId);
                return;
            }
            if (active) return;

            if (!assigned)
            {
                // Nhả cho Agent khác (A6/Flutter) — đừng Fail cứng.
                await ReleaseSafe(job.JobId, agentId, "PRINTER_MISMATCH",
                    "Agent Windows không phục vụ máy in này — nhả cho Agent khác");
                return;
            }

            var printer = await ResolvePrinterAsync(job.PrinterId);
            if (printer == null)
            {
                await ReleaseSafe(job.JobId, agentId, "NOT_LOCAL_PORT",
                    "Máy Windows này không kết nối được cổng in — nhả cho Agent khác");
                return;
            }

            lock (_gate)
            {
                _activeJobs.Add(job.JobId);
                _busyPrinters.Add(job.PrinterId);
                _workers++;
                _claimInFlight = false;
                workerStarted = true;
            }
            _ = Task.Run(() => RunWorkerAsync(job, printer, agentId));
            // Còn chỗ → hỏi tiếp ngay job của máy in khác trong lúc máy này đang in.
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
            // Vừa có job (kể cả job phải nhả) → có thể còn job khác: hỏi tiếp ngay.
            // Hàng đợi trống / lỗi mạng → chờ PrintJobNew hoặc nhịp dự phòng.
            if (again) ScheduleClaim();
        }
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

    async Task RunWorkerAsync(ClaimJob job, PrinterItem printer, Guid agentId)
    {
        var printed = false;
        using var timeoutCts = new CancellationTokenSource(JobTimeout);
        var ct = timeoutCts.Token;
        try
        {
            _log($"Nhận lệnh in {Short(job.JobId)} · {DocTypes.LabelOf(job.DocumentType)} → {printer.Name}");
            job = await EnsurePayloadAsync(job, ct);

            // Chỉ in khi server xác nhận «đang in». Không xác nhận được mà vẫn in thì server còn
            // coi job là Claimed → có thể nhả cho Agent khác → in 2 phiếu.
            if (!await TryMarkPrintingAsync(job.JobId, agentId, ct))
            {
                _log($"Không xác nhận được bắt đầu in {Short(job.JobId)} — nhả lại, không in");
                lock (_gate) _activeJobs.Remove(job.JobId);
                await ReleaseSafe(job.JobId, agentId, "MARK_PRINTING_FAILED",
                    "Agent không xác nhận được bắt đầu in — xếp lại hàng đợi");
                return;
            }

            await PrintLockedAsync(job, printer, ct);
            printed = true;
            // Chốt trước khi báo server: nếu server giao lại job này thì không in chồng.
            MarkSettled(job.JobId);
            _log($"✓ Đã in xong {Short(job.JobId)} → {printer.Name}");
            await ReportCompleteAsync(job.JobId, agentId);
        }
        catch (OperationCanceledException) when (timeoutCts.IsCancellationRequested && !printed)
        {
            _log($"✗ Quá {JobTimeout.TotalSeconds:0}s khi in {Short(job.JobId)} → {printer.Name}");
            await FailTimedOutAsync(job.JobId, agentId);
        }
        catch (Exception ex) when (!printed)
        {
            var msg = SboxApiClient.FormatError(ex);
            _log($"✗ Lỗi in {Short(job.JobId)} → {printer.Name}: {msg}");
            await _api.ReportHealthAsync(printer.Id, "Offline", msg, CancellationToken.None);
            await FailSafe(job.JobId, agentId, "PRINT_FAILED", msg);
        }
        catch (Exception ex)
        {
            // Đã in ra giấy — chỉ lỗi phần báo cáo; tuyệt đối không báo hỏng (máy gửi sẽ in lại).
            _log($"Sau khi in {Short(job.JobId)}: {SboxApiClient.FormatError(ex)}");
        }
        finally
        {
            lock (_gate)
            {
                _activeJobs.Remove(job.JobId);
                _busyPrinters.Remove(job.PrinterId);
                _workers--;
            }
            ScheduleClaim();
        }
    }

    /// <summary>In có giữ khóa máy in (lệnh máy chủ và lệnh trình duyệt cùng máy in xếp hàng nhau).</summary>
    async Task PrintLockedAsync(ClaimJob job, PrinterItem printer, CancellationToken ct)
    {
        SemaphoreSlim gate;
        lock (_gate)
        {
            if (!_printerLocks.TryGetValue(printer.Id, out gate!))
                _printerLocks[printer.Id] = gate = new SemaphoreSlim(1, 1);
        }
        await gate.WaitAsync(ct);
        try { await PrintAsync(job, printer, ct); }
        finally { gate.Release(); }
    }

    // ───────────────────────── In thẳng từ trình duyệt cùng máy ─────────────────────────

    async Task<(int Status, object Body)> HandleLocalAsync(
        string method, string path, System.Text.Json.JsonElement? body, CancellationToken ct)
    {
        if (method == "GET" && path == "/v1/status")
        {
            List<Guid> served;
            lock (_gate)
                served = _assigned.Where(id => _printers.TryGetValue(id, out var p) && ConnLabel.CanPrintOnWindows(p)).ToList();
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
            return (200, await PrintLocalAsync(b, ct));
        return (404, new { ok = false, error = "Không có lệnh này" });
    }

    /// <summary>
    /// In một lệnh trình duyệt gửi thẳng. Trả <c>printed=false</c> + <c>fallback=true</c> khi chưa gửi byte nào
    /// ra máy in (trình duyệt chuyển sang gửi qua máy chủ, không sợ in đôi).
    /// </summary>
    async Task<object> PrintLocalAsync(System.Text.Json.JsonElement b, CancellationToken ct)
    {
        string? Str(string name) => b.TryGetProperty(name, out var v) && v.ValueKind == System.Text.Json.JsonValueKind.String
            ? v.GetString() : null;

        if (!IsRunning)
            return new { ok = false, printed = false, fallback = true, error = "Agent chưa bật nhận lệnh in" };
        if (!Guid.TryParse(Str("printerId"), out var printerId))
            return new { ok = false, printed = false, fallback = false, error = "Thiếu printerId" };
        bool assigned;
        lock (_gate) assigned = _assigned.Contains(printerId);
        if (!assigned)
            return new { ok = false, printed = false, fallback = true, error = "Agent máy này không phục vụ máy in đó" };

        var printer = await ResolvePrinterAsync(printerId);
        if (printer == null)
            return new { ok = false, printed = false, fallback = true, error = "Máy này không kết nối được cổng in" };

        var copies = b.TryGetProperty("copies", out var c) && c.TryGetInt32(out var n) ? n : 1;
        var job = new ClaimJob(
            Guid.NewGuid(), printerId,
            Str("documentType") ?? "SaleInvoice",
            Str("payloadFormat") ?? "EscPosBase64",
            Str("payload"),
            Math.Clamp(copies, 1, 10),
            Str("referenceNo"));
        if (string.IsNullOrWhiteSpace(job.Payload))
            return new { ok = false, printed = false, fallback = false, error = "Payload in rỗng" };

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(JobTimeout);
        lock (_gate) _busyPrinters.Add(printerId);
        var sw = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            _log($"In thẳng từ trình duyệt · {DocTypes.LabelOf(job.DocumentType)} → {printer.Name}");
            await PrintLockedAsync(job, printer, timeout.Token);
            _log($"✓ In thẳng xong → {printer.Name} ({sw.ElapsedMilliseconds} ms)");
            return new { ok = true, printed = true, agentId = _agentId, printerName = printer.Name };
        }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested)
        {
            _log($"✗ In thẳng quá {JobTimeout.TotalSeconds:0}s → {printer.Name}");
            return new
            {
                ok = false, printed = (bool?)null, fallback = false,
                error = $"Quá {JobTimeout.TotalSeconds:0} giây chưa in xong — CÓ THỂ ĐÃ IN, kiểm tra giấy trước khi in lại",
            };
        }
        catch (Exception ex)
        {
            var msg = SboxApiClient.FormatError(ex);
            _log($"✗ In thẳng lỗi → {printer.Name}: {msg}");
            _ = _api.ReportHealthAsync(printer.Id, "Offline", msg, CancellationToken.None);
            // Lỗi kết nối máy in: chưa ra giấy → trình duyệt có thể gửi qua máy chủ (Agent khác / máy khác).
            return new { ok = false, printed = false, fallback = true, error = msg };
        }
        finally
        {
            lock (_gate) _busyPrinters.Remove(printerId);
        }
    }

    async Task PrintAsync(ClaimJob job, PrinterItem printer, CancellationToken ct)
    {
        if (string.Equals(job.PayloadFormat, "PdfBase64", StringComparison.OrdinalIgnoreCase))
        {
            // Chứng từ A4/A5: in qua driver Windows (máy in văn phòng), không gửi RAW.
            if (!ConnLabel.IsUsb(printer))
                throw new InvalidOperationException(
                    "Chứng từ A4/A5 cần máy in đã cài trên Windows — máy in mạng hãy cài driver rồi chọn máy in Windows.");
            var pdf = Convert.FromBase64String((job.Payload ?? "").Trim());
            _log($"In PDF {pdf.Length / 1024} KB → {printer.Name} ({printer.UsbDeviceName})");
            await PdfPagePrinter.PrintAsync(
                printer.UsbDeviceName!, pdf, job.Copies,
                "SBOX " + DocTypes.LabelOf(job.DocumentType), ct: ct).WaitAsync(ct);
            return;
        }

        if (WindowsSpooler.IsPagePaper(printer.PaperSize))
            throw new InvalidOperationException(
                $"Máy in {printer.PaperSize} «{printer.Name}» chỉ in chứng từ khổ trang — phiếu nhiệt hãy gán cho máy in nhiệt.");

        var bytes = EscPosBuilder.BuildFromJob(job, printer);
        if (bytes.Length == 0)
            throw new InvalidOperationException("Payload in rỗng / không đọc được");

        _log($"Gửi {bytes.Length} byte → {printer.Name} ({(ConnLabel.IsUsb(printer) ? printer.UsbDeviceName : printer.LanHost + ":" + printer.LanPort)})");

        var copies = Math.Clamp(job.Copies, 1, 10);
        for (var i = 0; i < copies; i++)
        {
            await SendToPrinterAsync(printer, bytes, ct);
            if (i + 1 < copies) await Task.Delay(200, ct);
        }
    }

    async Task<bool> TryMarkPrintingAsync(Guid jobId, Guid agentId, CancellationToken ct)
    {
        for (var attempt = 0; attempt < 2; attempt++)
        {
            try
            {
                await _api.MarkPrintingAsync(jobId, agentId, ct);
                return true;
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex)
            {
                _log("Xác nhận đang in: " + SboxApiClient.FormatError(ex));
                if (ex is ApiException { StatusCode: 404 }) return false; // job đã bị hủy / giao máy khác
                if (attempt == 0) await Task.Delay(600, ct);
            }
        }
        return false;
    }

    /// <summary>Quá thời gian: nếu server đã chốt thì thôi; còn lại báo lỗi kèm «có thể đã in».</summary>
    async Task FailTimedOutAsync(Guid jobId, Guid agentId)
    {
        try
        {
            var st = await _api.GetJobStatusAsync(jobId, CancellationToken.None);
            if (st is "Completed" or "Failed" or "Cancelled" or null)
            {
                MarkSettled(jobId);
                return;
            }
        }
        catch { /* không hỏi được → vẫn báo lỗi */ }
        await FailSafe(jobId, agentId, "PRINT_TIMEOUT",
            $"Quá {JobTimeout.TotalSeconds:0} giây chưa in xong — CÓ THỂ ĐÃ IN, kiểm tra giấy trước khi in lại");
    }

    /// <summary>Báo «in xong»: thử 3 lần (0 / 1s / 3s). Không được → cất lại, gửi ở nhịp heartbeat.</summary>
    async Task ReportCompleteAsync(Guid jobId, Guid agentId)
    {
        foreach (var wait in new[] { 0, 1000, 3000 })
        {
            if (wait > 0) await Task.Delay(wait);
            try
            {
                var accepted = await _api.CompleteAsync(jobId, agentId, CancellationToken.None);
                if (!accepted) _log($"Server không nhận «in xong» cho {Short(jobId)} (đã hủy / in lại tay)");
                RemovePendingComplete(jobId);
                return;
            }
            catch (Exception ex)
            {
                _log($"Báo in xong {Short(jobId)}: {SboxApiClient.FormatError(ex)}");
                await TryReloginIfNeededAsync(ex, CancellationToken.None);
            }
        }
        lock (_gate) _pendingCompletes[jobId] = DateTime.UtcNow;
        PersistPendingCompletes();
        _log($"Chưa báo được «in xong» {Short(jobId)} — sẽ gửi lại khi có mạng");
    }

    async Task FlushPendingCompletesAsync(CancellationToken ct)
    {
        List<Guid> ids;
        lock (_gate)
        {
            var now = DateTime.UtcNow;
            foreach (var old in _pendingCompletes.Where(kv => now - kv.Value > PendingCompleteKeep).Select(kv => kv.Key).ToList())
                _pendingCompletes.Remove(old);
            ids = _pendingCompletes.Keys.ToList();
        }
        if (ids.Count == 0 || _agentId == Guid.Empty) return;
        foreach (var id in ids)
        {
            try
            {
                await _api.CompleteAsync(id, _agentId, ct);
                lock (_gate) _pendingCompletes.Remove(id);
                _log($"Đã gửi lại «in xong» {Short(id)}");
            }
            catch (OperationCanceledException) { throw; }
            catch { /* để nhịp sau */ }
        }
        PersistPendingCompletes();
    }

    void RemovePendingComplete(Guid jobId)
    {
        bool removed;
        lock (_gate) removed = _pendingCompletes.Remove(jobId);
        if (removed) PersistPendingCompletes();
    }

    void PersistPendingCompletes()
    {
        lock (_gate)
        {
            _settings.PendingCompletes = _pendingCompletes
                .Select(kv => $"{kv.Key:D}|{new DateTimeOffset(kv.Value, TimeSpan.Zero).ToUnixTimeMilliseconds()}")
                .ToList();
        }
        TrySaveSettings();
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
        catch (OperationCanceledException) { throw; }
        catch (Exception ex)
        {
            _log("Refill payload: " + SboxApiClient.FormatError(ex));
        }
        return job;
    }

    static async Task SendToPrinterAsync(PrinterItem printer, byte[] bytes, CancellationToken ct)
    {
        if (ConnLabel.IsUsb(printer))
        {
            // WritePrinter không hủy được giữa chừng — WaitAsync để hết giờ thì worker vẫn thoát.
            await Task.Run(() => WindowsSpooler.SendRaw(printer.UsbDeviceName!, bytes), ct).WaitAsync(ct);
            return;
        }

        var host = printer.LanHost!;
        var port = printer.LanPort > 0 ? printer.LanPort : 9100;
        await LanScanner.SendRawAsync(host, port, bytes, ct);
    }

    // ───────────────────────── Báo server ─────────────────────────

    async Task FailSafe(Guid jobId, Guid agentId, string code, string msg)
    {
        try { await _api.FailAsync(jobId, agentId, code, msg, CancellationToken.None); }
        catch { /* ignore */ }
        MarkSettled(jobId);
    }

    async Task ReleaseSafe(Guid jobId, Guid agentId, string code, string msg)
    {
        try
        {
            await _api.ReleaseAsync(jobId, agentId, code, msg, CancellationToken.None);
            _log($"Nhả job {Short(jobId)} ({code})");
        }
        catch (Exception ex)
        {
            _log("Release lỗi → fail: " + SboxApiClient.FormatError(ex));
            await FailSafe(jobId, agentId, code, msg);
        }
        // Không MarkSettled — job có thể quay lại Agent này sau khi reclaim.
    }

    void MarkSettled(Guid jobId)
    {
        lock (_gate)
        {
            _activeJobs.Remove(jobId);
            if (_settled.Add(jobId)) _settledOrder.Enqueue(jobId);
            while (_settledOrder.Count > 100)
                _settled.Remove(_settledOrder.Dequeue());
            _settings.SettledJobIds = _settledOrder.Select(x => x.ToString("D")).ToList();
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
                await RegisterAsync(refreshPrinters: true, ct);
                _log("Đã đăng nhập lại và đăng ký Agent.");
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
