namespace SboxPrintAgent;

/// <summary>
/// Print Agent Windows — parity Flutter: heartbeat 12s (debounce 8s),
/// claim 3s, SignalR nudge, release khi không in được, timeout 75s, re-login 401.
/// </summary>
public sealed class AgentService : IAsyncDisposable
{
    public const string AppVersion = "win-1.4.7";

    readonly SboxApiClient _api;
    readonly AppSettings _settings;
    readonly Action<string> _log;
    readonly PrintHubClient _hub;
    readonly Dictionary<Guid, PrinterItem> _printers = new();
    readonly HashSet<Guid> _settled = new();
    /// <summary>Mốc lần gửi in (dispatchKey) của lần Agent đã xử lý xong từng lệnh.</summary>
    readonly Dictionary<Guid, string> _settledDispatch = new();
    /// <summary>Lệnh Agent đã báo lỗi khi CHƯA gửi được ra máy in — «In lại» phải in thật.</summary>
    readonly HashSet<Guid> _notPrinted = new();
    /// <summary>Lệnh đã ra giấy nhưng chưa báo được «in xong» — lưu đĩa, gửi lại ở nền.</summary>
    readonly PendingCompletes _pending;
    int _flushInFlight;
    /// <summary>Mốc lần gửi in mới nhất máy chủ đã giao cho từng lệnh — chặn «in xong» cũ chốt nhầm lần «In lại».</summary>
    readonly Dictionary<Guid, string> _latestDispatch = new();
    /// <summary>Số lần đã nhả lệnh vì lỗi mạng TRƯỚC khi in (chống quay vòng nhả ↔ nhận mãi).</summary>
    readonly Dictionary<Guid, int> _notPrintedReleases = new();
    const int MaxNotPrintedReleases = 2;
    readonly object _gate = new();

    CancellationTokenSource? _cts;
    Task? _claimLoop;
    Task? _heartbeatLoop;
    Guid _agentId;
    string _deviceId = "";
    List<Guid> _assigned = new();
    bool _claimInFlight;
    DateTime _lastRegisterUtc = DateTime.MinValue;
    DateTime _lastAuthRetryUtc = DateTime.MinValue;
    Func<CancellationToken, Task>? _relogin;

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
            _settled.Add(g);
            if (cut > 0 && cut + 1 < raw.Length) _settledDispatch[g] = raw[(cut + 1)..];
        }
    }

    /// <summary>Cho phép tự đăng nhập lại khi token hết hạn (401).</summary>
    public void SetReloginHandler(Func<CancellationToken, Task>? handler) => _relogin = handler;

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
        _assigned = assigned;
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
            _log("SignalR không kết nối (vẫn poll claim): " + SboxApiClient.FormatError(ex));
        }

        await RegisterAsync(refreshPrinters: true, force: true, token);
        _claimLoop = Task.Run(() => ClaimLoopAsync(token), token);
        _heartbeatLoop = Task.Run(() => HeartbeatLoopAsync(token), token);
        StateChanged?.Invoke();
        _log($"Agent online · {AppVersion} · device={_deviceId} · printers={_assigned.Count}");
        if (_pending.Count > 0)
            _log($"Còn {_pending.Count} phiếu đã in chưa báo «in xong» — đang gửi lại");
        KickPendingFlush();
    }

    public async Task StopAsync(bool markOffline = true)
    {
        var was = IsRunning;
        IsRunning = false;
        try { _cts?.Cancel(); } catch { /* ignore */ }

        if (_api.StoreId != null)
            await _hub.LeaveAsync(_api.StoreId.Value);
        await _hub.DisposeAsync();

        if (markOffline && was && !string.IsNullOrWhiteSpace(_deviceId))
            await _api.MarkOfflineAsync(_deviceId, CancellationToken.None);

        _cts = null;
        _claimLoop = null;
        _heartbeatLoop = null;
        _agentId = Guid.Empty;
        StateChanged?.Invoke();
        if (was) _log("Agent đã dừng");
    }

    async Task HeartbeatLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested && IsRunning)
        {
            try
            {
                await Task.Delay(TimeSpan.FromSeconds(12), ct);
                if (!IsRunning) break;
                await RegisterAsync(refreshPrinters: false, force: false, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { break; }
            catch (Exception ex)
            {
                _log("Heartbeat lỗi: " + SboxApiClient.FormatError(ex));
                await TryReloginIfNeededAsync(ex, ct);
            }
        }
    }

    async Task ClaimLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested && IsRunning)
        {
            try
            {
                // Gửi lại «in xong» chạy nền — không chặn nhận lệnh kế tiếp.
                KickPendingFlush();
                await TryClaimOnceAsync();
                await Task.Delay(3000, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { break; }
            catch (Exception ex)
            {
                _log("Claim loop: " + SboxApiClient.FormatError(ex));
                await TryReloginIfNeededAsync(ex, ct);
                await Task.Delay(3000, ct);
            }
        }
    }

    async Task RegisterAsync(bool refreshPrinters, bool force, CancellationToken ct)
    {
        if (!IsRunning || _api.StoreId == null) return;

        // Debounce giống Flutter — tránh spam register làm API/heartbeat loạn.
        var now = DateTime.UtcNow;
        if (!force && !refreshPrinters && (now - _lastRegisterUtc).TotalSeconds < 8)
            return;

        if (refreshPrinters || _printers.Count == 0)
        {
            try
            {
                var list = await _api.ListPrintersAsync(ct);
                SetPrinterCache(list);
                var alive = list.Select(p => p.Id).ToHashSet();
                _assigned = _assigned.Where(alive.Contains).ToList();
                _settings.AssignedPrinterIds = _assigned.Select(x => x.ToString()).ToList();
                _settings.Save();
            }
            catch (Exception ex)
            {
                _log("Refresh printers: " + SboxApiClient.FormatError(ex));
                await TryReloginIfNeededAsync(ex, ct);
                if (_assigned.Count == 0) return;
            }
        }

        if (_assigned.Count == 0)
        {
            _log("Không còn máy in được gán — dừng Agent.");
            _ = StopAsync(markOffline: true);
            return;
        }

        var (agentId, _) = await _api.RegisterAgentAsync(
            _deviceId,
            $"Win/{Environment.MachineName}",
            _api.DisplayName ?? "SboxPrintAgent-Win",
            _assigned,
            AppVersion,
            ct);

        _agentId = agentId;
        _settings.AgentId = agentId;
        _settings.Save();
        _lastRegisterUtc = DateTime.UtcNow;
        StateChanged?.Invoke();
    }

    DateTime _lastNudgeUtc = DateTime.MinValue;

    void OnPrintJobNew()
    {
        var now = DateTime.UtcNow;
        if ((now - _lastNudgeUtc).TotalMilliseconds < 800) return;
        _lastNudgeUtc = now;
        _ = TryClaimOnceAsync();
    }

    void OnHubReconnected()
    {
        _ = Task.Run(async () =>
        {
            try
            {
                if (!IsRunning) return;
                await RegisterAsync(refreshPrinters: false, force: true, CancellationToken.None);
                await TryClaimOnceAsync();
            }
            catch (Exception ex)
            {
                _log("Sau reconnect: " + SboxApiClient.FormatError(ex));
            }
        });
    }

    async Task TryClaimOnceAsync()
    {
        if (!IsRunning || _agentId == Guid.Empty) return;
        lock (_gate)
        {
            if (_claimInFlight) return;
            _claimInFlight = true;
        }
        try
        {
            // Chốt mã Agent lúc nhận lệnh: StartAsync/StopAsync (đổi máy in) đặt _agentId = rỗng giữa chừng
            // → «in xong» gửi mã rỗng bị 404 → lệnh đã in thành STUCK_PRINTING → in lại 2 phiếu.
            var agentId = _agentId;
            if (agentId == Guid.Empty) return;
            var job = await _api.ClaimAsync(agentId, CancellationToken.None);
            if (job == null) return;
            await ProcessJobAsync(job, agentId, CancellationToken.None);
        }
        catch (Exception ex)
        {
            _log("Claim: " + SboxApiClient.FormatError(ex));
            await TryReloginIfNeededAsync(ex, CancellationToken.None);
        }
        finally
        {
            lock (_gate) _claimInFlight = false;
        }
    }

    async Task TryReloginIfNeededAsync(Exception ex, CancellationToken ct)
    {
        var auth = ex is ApiException { IsAuth: true } ||
                   SboxApiClient.FormatError(ex).Contains("401", StringComparison.Ordinal) ||
                   SboxApiClient.FormatError(ex).Contains("Unauthorized", StringComparison.OrdinalIgnoreCase);
        if (!auth || _relogin == null || !IsRunning) return;

        var now = DateTime.UtcNow;
        if ((now - _lastAuthRetryUtc).TotalSeconds < 20) return;
        _lastAuthRetryUtc = now;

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
            }
        }
        catch (Exception relogEx)
        {
            _log("Re-login thất bại: " + SboxApiClient.FormatError(relogEx));
        }
    }

    async Task ProcessJobAsync(ClaimJob job, Guid agentId, CancellationToken ct)
    {
        // Parity Flutter 75s — tem/USB/LAN chậm không nên Fail sớm.
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(TimeSpan.FromSeconds(75));
        var progress = new JobProgress();
        try
        {
            await ProcessJobCoreAsync(job, agentId, progress, timeoutCts.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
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
                _log($"✗ Timeout 75s khi in job {Short(job.JobId)}");
                await FailSafe(job.JobId, agentId, "PRINT_TIMEOUT",
                    "In quá 75 giây (máy in/mạng không phản hồi).", CancellationToken.None, progress.DispatchKey);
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

    /// <summary>Giai đoạn xử lý một lệnh — quyết định lỗi/hết giờ có phải «có thể đã in» không.</summary>
    sealed class JobProgress
    {
        public string? DispatchKey;
        /// <summary>Đã bắt đầu đẩy byte ra máy in (từ đây lỗi có thể đã ra giấy).</summary>
        public volatile bool StartedSending;
        /// <summary>Đã gửi xong mọi bản ra máy in.</summary>
        public volatile bool Sent;
    }

    /// <summary>
    /// Lệnh đã xử lý quay lại do người dùng bấm «In lại» (không phải máy chủ giao lại lệnh kẹt):
    /// lần trước chưa ra giấy, hoặc mốc lần gửi in đã đổi.
    /// </summary>
    bool IsUserReprint(ClaimJob job) =>
        _notPrinted.Contains(job.JobId)
        || (!string.IsNullOrEmpty(job.DispatchKey)
            && _settledDispatch.TryGetValue(job.JobId, out var done)
            && done != job.DispatchKey);

    async Task ProcessJobCoreAsync(ClaimJob job, Guid agentId, JobProgress progress, CancellationToken ct)
    {
        // Giữ mốc lần gửi in: bản nạp lại payload (EnsurePayloadAsync) không có trường này.
        var dispatchKey = job.DispatchKey;
        progress.DispatchKey = dispatchKey;
        if (!string.IsNullOrEmpty(dispatchKey))
        {
            lock (_gate)
            {
                _latestDispatch[job.JobId] = dispatchKey;
                if (_latestDispatch.Count > 300)
                    foreach (var k in _latestDispatch.Keys.Where(k => k != job.JobId).Take(150).ToList())
                        _latestDispatch.Remove(k);
            }
            // Máy chủ giao lệnh với mốc gửi in KHÁC mục đang chờ báo «in xong» = người dùng «In lại».
            // Bỏ mục cũ bất kể _settled (bị cắt theo thứ tự tùy ý) — «in xong» cũ không được chốt lần in mới.
            var stale = _pending.Get(job.JobId);
            if (stale != null && !string.IsNullOrEmpty(stale.DispatchKey) && stale.DispatchKey != dispatchKey)
            {
                _pending.Remove(job.JobId);
                _log($"Bỏ báo «in xong» cũ job {Short(job.JobId)}: lệnh đã được «In lại»");
            }
        }
        if (_settled.Contains(job.JobId))
        {
            if (!IsUserReprint(job))
            {
                var err = await TryCompleteOnceAsync(job.JobId, agentId, CompleteAttemptTimeout);
                if (err == null || IsPermanentCompleteRejection(err))
                {
                    if (_pending.Remove(job.JobId))
                        _log(err == null
                            ? $"✓ Đã báo lại «in xong» job {Short(job.JobId)}"
                            : $"Bỏ báo «in xong» job {Short(job.JobId)}: máy chủ không nhận — {SboxApiClient.FormatError(err)}");
                }
                else
                {
                    // Lỗi tạm: đừng nuốt — lưu hàng chờ để nền gửi lại.
                    QueuePendingComplete(job.JobId, agentId, job.PrinterId, dispatchKey, SboxApiClient.FormatError(err));
                }
                return;
            }
            // «In lại» dùng lại đúng mã lệnh cũ. Trước đây Agent thấy mã đã xử lý nên chỉ báo «in xong»
            // mà không in — máy bếp hết giấy, thay giấy rồi bấm «In lại» vẫn không ra phiếu.
            _settled.Remove(job.JobId);
            _settledDispatch.Remove(job.JobId);
            _notPrinted.Remove(job.JobId);
            // Lần in trước chưa báo xong thì bỏ — đừng để «in xong» cũ đánh dấu lần in lại khi chưa ra giấy.
            _pending.Remove(job.JobId);
        }

        if (!_assigned.Contains(job.PrinterId))
        {
            // Nhả cho Agent khác (A6/Flutter) — đừng Fail cứng.
            await ReleaseSafe(job.JobId, agentId, "PRINTER_MISMATCH",
                "Agent Windows không phục vụ máy in này — nhả cho Agent khác", ct);
            return;
        }

        _log($"Nhận lệnh in {Short(job.JobId)} · {DocTypes.LabelOf(job.DocumentType)}");

        PrinterItem? printer;
        lock (_gate) _printers.TryGetValue(job.PrinterId, out printer);

        if (printer == null || !ConnLabel.CanPrintOnWindows(printer))
        {
            try
            {
                printer = await _api.GetPrinterAsync(job.PrinterId, ct);
                lock (_gate) _printers[printer.Id] = printer;
            }
            catch (Exception ex) { _log("GetPrinter: " + SboxApiClient.FormatError(ex)); }
        }

        if (printer == null || !ConnLabel.CanPrintOnWindows(printer))
        {
            await ReleaseSafe(job.JobId, agentId, "NOT_LOCAL_PORT",
                "Máy Windows này không kết nối được cổng in — nhả cho Agent khác", ct);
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
                    "SBOX " + DocTypes.LabelOf(job.DocumentType), ct: ct);
                progress.Sent = true;
                await ReportPrintedAsync(job, agentId, printer, dispatchKey);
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
            progress.StartedSending = true;
            for (var i = 0; i < copies; i++)
            {
                try { await SendToPrinterAsync(printer, bytes, ct); }
                catch (InvalidOperationException ex) when (i > 0 && ConnLabel.IsUsb(printer))
                {
                    // Các bản trước đã ra giấy: in lại cả lệnh là trùng phiếu.
                    throw new MaybePrintedException($"Đã in {i}/{copies} bản rồi dừng: {ex.Message}");
                }
                if (i + 1 < copies) await Task.Delay(200, ct);
            }

            progress.Sent = true;
            await ReportPrintedAsync(job, agentId, printer, dispatchKey);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested || progress.StartedSending)
        {
            // Hết 75 giây (hoặc hủy khi đang gửi ra máy in) → ProcessJobAsync phân theo giai đoạn.
            throw;
        }
        catch (Exception ex) when (progress.Sent)
        {
            // Phòng hờ: báo «in xong» tự bắt lỗi. Giấy đã ra → KHÔNG báo PRINT_FAILED (máy bán sẽ in lại).
            _log($"Đã in nhưng lỗi sau khi in: {SboxApiClient.FormatError(ex)} — sẽ báo «in xong» lại");
            QueuePendingComplete(job.JobId, agentId, job.PrinterId, dispatchKey, SboxApiClient.FormatError(ex));
        }
        catch (OperationCanceledException ex)
        {
            // HttpClient hết giờ khi gọi máy chủ TRƯỚC khi in (nạp payload, MarkPrinting…): chưa ra giấy →
            // nhả lệnh để được nhận lại, không báo «có thể đã in».
            _log($"Lỗi mạng trước khi in job {Short(job.JobId)}: {SboxApiClient.FormatError(ex)} — nhả lệnh");
            await ReleaseNotPrintedAsync(job.JobId, agentId, "API_TIMEOUT",
                "Agent hết giờ gọi máy chủ trước khi in — xếp lại hàng đợi", dispatchKey);
        }
        catch (MaybePrintedException ex)
        {
            _log($"✗ Lỗi khi đang in (có thể đã ra giấy): {ex.Message}");
            await _api.ReportHealthAsync(printer.Id, "Offline", ex.Message, CancellationToken.None);
            // PRINT_TIMEOUT: máy bán coi là «có thể đã in», không tự in lại ở máy khác.
            await FailSafe(job.JobId, agentId, "PRINT_TIMEOUT", ex.Message, CancellationToken.None, dispatchKey);
        }
        catch (Exception ex)
        {
            _log($"✗ Lỗi in: {SboxApiClient.FormatError(ex)}");
            await _api.ReportHealthAsync(printer.Id, "Offline", SboxApiClient.FormatError(ex), CancellationToken.None);
            await FailSafe(job.JobId, agentId, "PRINT_FAILED", SboxApiClient.FormatError(ex), CancellationToken.None,
                dispatchKey, printed: false);
        }
    }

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
            _log($"✓ Đã in xong → {printer.Name}");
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
            // chạy thì dừng lượt này, lượt sau (≤3 giây) thử tiếp.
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
                string? latest;
                lock (_gate) _latestDispatch.TryGetValue(jobId, out latest);
                if (!string.IsNullOrEmpty(e.DispatchKey) && !string.IsNullOrEmpty(latest) && latest != e.DispatchKey)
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
                lock (_gate) _claimInFlight = false;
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

    static async Task SendToPrinterAsync(PrinterItem printer, byte[] bytes, CancellationToken ct)
    {
        if (ConnLabel.IsUsb(printer))
        {
            await Task.Run(() => WindowsSpooler.SendRaw(printer.UsbDeviceName!, bytes), ct);
            return;
        }

        var host = printer.LanHost!;
        var port = printer.LanPort > 0 ? printer.LanPort : 9100;
        await LanScanner.SendRawAsync(host, port, bytes, ct);
    }

    /// <param name="printed">false = chắc chắn chưa gửi được ra máy in; mặc định coi như có thể đã in.</param>
    async Task FailSafe(Guid jobId, Guid agentId, string code, string msg, CancellationToken ct,
        string? dispatchKey = null, bool printed = true)
    {
        try { await _api.FailAsync(jobId, agentId, code, msg, ct); }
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
            await FailSafe(jobId, agentId, code, $"{msg} (đã thử {n} lần, CHƯA in)", CancellationToken.None,
                dispatchKey, printed: false);
            return;
        }
        await ReleaseSafe(jobId, agentId, code, msg, CancellationToken.None);
    }

    async Task ReleaseSafe(Guid jobId, Guid agentId, string code, string msg, CancellationToken ct)
    {
        try
        {
            await _api.ReleaseAsync(jobId, agentId, code, msg, ct);
            _log($"Nhả job {Short(jobId)} ({code})");
        }
        catch (Exception ex)
        {
            _log("Release lỗi → fail: " + SboxApiClient.FormatError(ex));
            await FailSafe(jobId, agentId, code, msg, ct, printed: false);
            return;
        }
        // Không MarkSettled — job có thể quay lại Agent này sau khi reclaim.
    }

    void MarkSettled(Guid jobId, string? dispatchKey = null, bool printed = true)
    {
        _settled.Add(jobId);
        if (printed) _notPrinted.Remove(jobId);
        else _notPrinted.Add(jobId);
        if (!string.IsNullOrEmpty(dispatchKey)) _settledDispatch[jobId] = dispatchKey;
        if (_settled.Count > 120)
        {
            foreach (var id in _settled.Take(_settled.Count - 80).ToList())
            {
                _settled.Remove(id);
                _settledDispatch.Remove(id);
                _notPrinted.Remove(id);
            }
        }
        // Lệnh chưa ra giấy không lưu xuống đĩa: mở lại Agent rồi «In lại» vẫn phải in thật.
        _settings.SettledJobIds = _settled
            .Where(x => !_notPrinted.Contains(x))
            .Select(x => _settledDispatch.TryGetValue(x, out var k) ? $"{x:D}|{k}" : x.ToString("D"))
            .Take(100).ToList();
        _settings.Save();
    }

    void OnForceStop(string deviceId)
    {
        if (!string.Equals(deviceId, _deviceId, StringComparison.OrdinalIgnoreCase)) return;
        _log("Agent bị tắt từ máy khác (forceStop)");
        _ = StopAsync(markOffline: false);
        _settings.AutoStartAgent = false;
        _settings.Save();
        ForceStoppedRemotely?.Invoke();
    }

    static string Short(Guid id) => id.ToString("N")[..8];

    public async ValueTask DisposeAsync() => await StopAsync(markOffline: true);
}
