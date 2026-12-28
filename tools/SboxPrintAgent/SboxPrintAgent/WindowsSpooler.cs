using System.Drawing.Printing;
using System.Linq;
using System.Runtime.InteropServices;

namespace SboxPrintAgent;

/// <summary>In RAW ESC/POS qua driver Windows đã cài (USB / Share).</summary>
public static class WindowsSpooler
{
    public static List<string> ListInstalledPrinters()
    {
        var list = new List<string>();
        foreach (string name in PrinterSettings.InstalledPrinters)
        {
            if (!string.IsNullOrWhiteSpace(name))
                list.Add(name);
        }
        return list.OrderBy(x => x, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    /// <summary>Tên máy in Windows đang cài ứng với tên đã lưu (xem <see cref="SpoolRules.MatchName"/>).</summary>
    public static string ResolvePrinterName(string preferredName) =>
        SpoolRules.MatchName(preferredName ?? "", ListInstalledPrinters());

    /// <summary>
    /// Đoán khổ khi thêm máy in Windows: máy văn phòng (driver có khổ A4, tên không giống máy nhiệt/tem)
    /// → «A4» (chỉ nhận chứng từ khổ trang qua PDF); còn lại → «K80».
    /// </summary>
    public static string GuessPaperSize(string printerName)
    {
        var name = (printerName ?? "").Trim();
        if (System.Text.RegularExpressions.Regex.IsMatch(name,
                @"\bpos|receipt|thermal|\bbill|tm-|xp-|k58|k80|\b(57|58|72|80)\b|\brp\d|tsp|gp-|label|\btem\b|zebra|godex|\btsc|sunmi",
                System.Text.RegularExpressions.RegexOptions.IgnoreCase))
            return "K80";
        try
        {
            var ps = new PrinterSettings { PrinterName = ResolvePrinterName(name) };
            if (!ps.IsValid) return "K80";
            foreach (PaperSize p in ps.PaperSizes)
            {
                if (p.Kind == PaperKind.A4) return "A4";
            }
        }
        catch { /* driver lỗi → coi như máy nhiệt */ }
        return "K80";
    }

    public static bool IsPagePaper(string? paperSize) =>
        string.Equals(paperSize, "A4", StringComparison.OrdinalIgnoreCase) ||
        string.Equals(paperSize, "A5", StringComparison.OrdinalIgnoreCase);

    /// <summary>Máy in lỗi kéo dài quá mức này thì gỡ lệnh. Đủ cho máy vừa bật / cổng USB vừa thức.</summary>
    static readonly TimeSpan BlockedLimit = TimeSpan.FromSeconds(5);
    static readonly TimeSpan TotalLimit = TimeSpan.FromSeconds(25);

    /// <summary>
    /// Gửi byte thô và chờ lệnh rời hàng đợi. Lỗi thường = CHƯA ra giấy, lệnh đã gỡ khỏi Windows (được in lại);
    /// <see cref="MaybePrintedException"/> = có thể đã ra giấy. Có thể chặn ~27 giây — không gọi trên luồng giao diện.
    /// </summary>
    public static void SendRaw(string printerName, byte[] data, string? outputFile = null)
    {
        if (string.IsNullOrWhiteSpace(printerName))
            throw new InvalidOperationException("Chưa chọn máy in Windows.");
        if (data.Length == 0)
            throw new InvalidOperationException("Không có dữ liệu để in.");

        using var printer = OpenedPrinter.Open(printerName);
        printer.ThrowIfBlocked();

        // Driver kiểu mới (v4) từ chối «RAW» hoặc in ra rác; «XPS_PASS» cho byte đi thẳng.
        var di = new DOC_INFO_1
        {
            pDocName = "SBOX Print",
            pOutputFile = outputFile,
            pDataType = DriverVersion(printer.Handle) >= 4 ? "XPS_PASS" : "RAW",
        };
        var job = StartDocPrinter(printer.Handle, 1, di);
        if (job == 0) throw new InvalidOperationException("Không bắt đầu được lệnh in (StartDoc).");
        var written = 0;
        var ok = StartPagePrinter(printer.Handle);
        if (ok)
        {
            ok = WritePrinter(printer.Handle, data, data.Length, out written) && written == data.Length;
            EndPagePrinter(printer.Handle);
        }
        // Ghi dở: gỡ lệnh trước khi đóng, không để nửa phiếu nằm lại rồi in ra.
        if (!ok) SetJob(printer.Handle, job, 0, IntPtr.Zero, JobControlDelete);
        EndDocPrinter(printer.Handle);
        if (!ok)
        {
            const string msg = "Gửi dữ liệu tới máy in thất bại.";
            if (written > 0) throw new MaybePrintedException(msg);
            throw new InvalidOperationException(msg);
        }
        Follow(printer, job, BlockedLimit, TotalLimit, slowIsError: true);
    }

    /// <summary>Báo lỗi ngay khi máy in rút cáp / tạm dừng, thay vì để lệnh nằm chờ rồi in ra lúc không ai cần.</summary>
    public static void ThrowIfBlocked(string printerName)
    {
        using var printer = OpenedPrinter.Open(printerName);
        printer.ThrowIfBlocked();
    }

    /// <summary>Chờ chứng từ A4 vừa gửi qua driver. Máy laser khởi động lâu nên chỉ coi là lỗi khi Windows báo lỗi.</summary>
    public static void FollowDocument(string printerName, string docName)
    {
        using var printer = OpenedPrinter.Open(printerName);
        if (FindJob(printer.Handle, docName) is { } job)
            Follow(printer, job, TimeSpan.FromSeconds(15), TimeSpan.FromSeconds(40), slowIsError: false);
    }

    static void Follow(OpenedPrinter printer, int job, TimeSpan blockedLimit, TimeSpan totalLimit, bool slowIsError)
    {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        TimeSpan? blockedAt = null;
        var started = false;
        string? reason = null;
        while (true)
        {
            var status = JobStatus(printer.Handle, job);
            if (status is { } j)
            {
                if ((j & SpoolRules.JobPrinting) != 0) started = true;
                var (ps, attrs) = printer.State() ?? (0, 0);
                var now = SpoolRules.JobReason(j, ps, attrs);
                if (now == null) blockedAt = null;
                else
                {
                    reason = now;
                    blockedAt ??= clock.Elapsed;
                }
            }
            var blockedFor = blockedAt is { } b ? clock.Elapsed - b : TimeSpan.Zero;
            switch (SpoolRules.Next(status, blockedFor, clock.Elapsed, blockedLimit, totalLimit))
            {
                case SpoolRules.Step.Done:
                    return;
                case SpoolRules.Step.Deleted:
                    Fail("Lệnh in bị xóa khỏi hàng đợi Windows.", maybe: started);
                    return;
                case SpoolRules.Step.Cancel:
                    if (blockedAt == null && !slowIsError) return;
                    SetJob(printer.Handle, job, 0, IntPtr.Zero, JobControlDelete);
                    // Lệnh kẹt ở cổng có khi «đang xóa» mãi: chỉ coi là gỡ xong khi không còn thấy lệnh.
                    var removed = false;
                    for (var i = 0; i < 20 && !removed; i++)
                    {
                        removed = JobStatus(printer.Handle, job) == null;
                        if (!removed) Thread.Sleep(100);
                    }
                    Fail((reason ?? $"Máy in không in trong {totalLimit.TotalSeconds:0} giây") + ".",
                        maybe: !removed || started);
                    return;
                default:
                    Thread.Sleep(clock.ElapsedMilliseconds < 2000 ? 60 : 200);
                    break;
            }
        }

        static void Fail(string msg, bool maybe)
        {
            if (maybe) throw new MaybePrintedException(msg);
            throw new InvalidOperationException(msg);
        }
    }

    public static void SendTest(string printerName)
        => SendRaw(printerName, EscPosBuilder.TestSlip(printerName));

    sealed class OpenedPrinter : IDisposable
    {
        public IntPtr Handle { get; private init; }

        public static OpenedPrinter Open(string printerName)
        {
            var resolved = ResolvePrinterName(printerName);
            if (!OpenPrinter(resolved, out var handle, IntPtr.Zero))
                throw new InvalidOperationException(
                    $"Không mở được máy in «{printerName}»" +
                    (string.Equals(resolved, printerName.Trim(), StringComparison.OrdinalIgnoreCase)
                        ? ""
                        : $" (đã thử «{resolved}»)") +
                    ". Kiểm tra máy đã cài driver và đang sẵn sàng. " +
                    "Gán theo tên máy in Windows — không dùng tên cổng USB001/COM.");
            return new OpenedPrinter { Handle = handle };
        }

        /// <summary>null = Windows không cho đọc trạng thái (máy chia sẻ qua mạng).</summary>
        public (int Status, int Attributes)? State()
        {
            GetPrinter(Handle, 2, IntPtr.Zero, 0, out var size);
            if (size <= 0) return null;
            var buf = Marshal.AllocHGlobal(size);
            try
            {
                if (!GetPrinter(Handle, 2, buf, size, out _)) return null;
                // PRINTER_INFO_2: 13 con trỏ, rồi Attributes, Priority, DefaultPriority, StartTime, UntilTime, Status.
                var at = 13 * IntPtr.Size;
                return (Marshal.ReadInt32(buf, at + 20), Marshal.ReadInt32(buf, at));
            }
            finally { Marshal.FreeHGlobal(buf); }
        }

        public void ThrowIfBlocked()
        {
            if (State() is { } s && SpoolRules.Precheck(s.Status, s.Attributes) is { } reason)
                throw new InvalidOperationException(reason + ".");
        }

        public void Dispose() => ClosePrinter(Handle);
    }

    // JOB_INFO_1 (x64): JobId ở 0, pDocument ở 32, Status ở 56, cả cấu trúc 96 byte.
    const int JobInfoSize = 96, JobInfoDocument = 32, JobInfoStatus = 56;

    /// <summary>null = lệnh không còn trong hàng đợi.</summary>
    static int? JobStatus(IntPtr printer, int job)
    {
        GetJob(printer, job, 1, IntPtr.Zero, 0, out var size);
        if (size <= 0) return null;
        size += 512; // chuỗi trạng thái có thể dài ra giữa hai lần gọi
        var buf = Marshal.AllocHGlobal(size);
        try
        {
            return GetJob(printer, job, 1, buf, size, out _) ? Marshal.ReadInt32(buf, JobInfoStatus) : null;
        }
        finally { Marshal.FreeHGlobal(buf); }
    }

    static int? FindJob(IntPtr printer, string docName)
    {
        EnumJobs(printer, 0, 200, 1, IntPtr.Zero, 0, out var size, out _);
        if (size <= 0) return null;
        size += 4096;
        var buf = Marshal.AllocHGlobal(size);
        try
        {
            if (!EnumJobs(printer, 0, 200, 1, buf, size, out _, out var count)) return null;
            int? found = null;
            for (var i = 0; i < count; i++)
            {
                var p = buf + i * JobInfoSize;
                if (Marshal.PtrToStringUni(Marshal.ReadIntPtr(p, JobInfoDocument)) != docName) continue;
                var id = Marshal.ReadInt32(p);
                if (found == null || id > found) found = id;
            }
            return found;
        }
        finally { Marshal.FreeHGlobal(buf); }
    }

    /// <summary>3 = driver hãng kiểu cũ, 4 = driver kiểu mới của Windows 8+. Không đọc được → 3.</summary>
    static int DriverVersion(IntPtr printer)
    {
        GetPrinterDriver(printer, null, 2, IntPtr.Zero, 0, out var size);
        if (size <= 0) return 3;
        var buf = Marshal.AllocHGlobal(size);
        try
        {
            return GetPrinterDriver(printer, null, 2, buf, size, out _) ? Marshal.ReadInt32(buf) : 3;
        }
        finally { Marshal.FreeHGlobal(buf); }
    }

    const int JobControlDelete = 5;

    // Hàm Unicode (…W): bản ANSI làm hỏng tên máy in có dấu tiếng Việt.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    sealed class DOC_INFO_1
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string? pDocName;
        [MarshalAs(UnmanagedType.LPWStr)] public string? pOutputFile;
        [MarshalAs(UnmanagedType.LPWStr)] public string? pDataType;
    }

    [DllImport("winspool.drv", EntryPoint = "OpenPrinterW", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool OpenPrinter(string pPrinterName, out IntPtr phPrinter, IntPtr pDefault);

    [DllImport("winspool.drv", SetLastError = true)]
    static extern bool ClosePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", EntryPoint = "StartDocPrinterW", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern int StartDocPrinter(IntPtr hPrinter, int level, [In] DOC_INFO_1 di);

    [DllImport("winspool.drv", SetLastError = true)]
    static extern bool EndDocPrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", SetLastError = true)]
    static extern bool StartPagePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", SetLastError = true)]
    static extern bool EndPagePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", SetLastError = true)]
    static extern bool WritePrinter(IntPtr hPrinter, byte[] pBytes, int dwCount, out int dwWritten);

    [DllImport("winspool.drv", EntryPoint = "GetPrinterW", SetLastError = true)]
    static extern bool GetPrinter(IntPtr hPrinter, int level, IntPtr buf, int size, out int needed);

    [DllImport("winspool.drv", EntryPoint = "GetJobW", SetLastError = true)]
    static extern bool GetJob(IntPtr hPrinter, int jobId, int level, IntPtr buf, int size, out int needed);

    [DllImport("winspool.drv", EntryPoint = "SetJobW", SetLastError = true)]
    static extern bool SetJob(IntPtr hPrinter, int jobId, int level, IntPtr job, int command);

    [DllImport("winspool.drv", EntryPoint = "EnumJobsW", SetLastError = true)]
    static extern bool EnumJobs(IntPtr hPrinter, int first, int count, int level, IntPtr buf, int size,
        out int needed, out int returned);

    [DllImport("winspool.drv", EntryPoint = "GetPrinterDriverW", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool GetPrinterDriver(IntPtr hPrinter, string? env, int level, IntPtr buf, int size, out int needed);
}
