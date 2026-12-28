// Bộ cài SBOX cho Windows — một tệp .exe, không cần quyền quản trị, không cần cài thêm gì
// (biên dịch bằng csc.exe có sẵn trong Windows → chỉ dùng cú pháp C# 5).
//   setup.exe            cửa sổ cài đặt
//   setup.exe /S         cài im lặng (mã thoát 0 = xong, 2 = app đang mở, 1 = lỗi)
//   setup.exe /D=<thư mục>   đổi nơi cài
// UNINSTALL: cùng tệp nguồn, không kèm dữ liệu → go-cai-dat.exe nằm cạnh app.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle(Info.Product)]
[assembly: AssemblyProduct(Info.Product)]
[assembly: AssemblyCompany("SBOX")]
[assembly: AssemblyVersion(Info.FileVersion)]
[assembly: AssemblyFileVersion(Info.FileVersion)]

sealed class AppRunningException : Exception
{
    public AppRunningException() : base(Info.Product + " đang mở. Hãy đóng app rồi bấm lại.") { }
}

static class Program
{
    const string Manifest = "danh-sach-tep.txt";
    const string UninstallExe = "go-cai-dat.exe";
    static readonly string RegKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\" + Info.Id;

    [STAThread]
    static int Main(string[] args)
    {
        var silent = args.Any(a => a.Equals("/S", StringComparison.OrdinalIgnoreCase));
        var dirArg = args.FirstOrDefault(a => a.StartsWith("/D=", StringComparison.OrdinalIgnoreCase));
        Application.EnableVisualStyles();
#if UNINSTALL
        var dir = dirArg != null ? dirArg.Substring(3) : AppDomain.CurrentDomain.BaseDirectory;
        // Chạy từ thư mục tạm thì mới xóa được chính tệp này trong thư mục cài.
        if (dirArg == null)
        {
            if (!silent && MessageBox.Show("Gỡ " + Info.Product + " khỏi máy?\n\nApp đang chạy sẽ được đóng. Dữ liệu bán hàng trên máy được giữ lại.",
                    Info.Product, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return 0;
            var tmp = Path.Combine(Path.GetTempPath(), "go-" + Info.Id + "-" + Guid.NewGuid().ToString("N") + ".exe");
            File.Copy(Application.ExecutablePath, tmp);
            Process.Start(new ProcessStartInfo(tmp, "\"/D=" + dir.TrimEnd('\\') + "\"" + (silent ? " /S" : ""))
                { UseShellExecute = false, WorkingDirectory = Path.GetTempPath() });
            return 0;
        }
        return Run(silent, delegate { Uninstall(dir, !silent); }, "Đã gỡ " + Info.Product + ".");
#else
        var dir = dirArg != null ? dirArg.Substring(3) : DefaultDir();
        if (silent) return Run(true, delegate { Install(dir, null); }, null);
        Application.Run(new SetupForm(dir));
        return SetupForm.ExitCode;
#endif
    }

    static int Run(bool silent, Action work, string done)
    {
        try
        {
            work();
            if (!silent) MessageBox.Show(done, Info.Product, MessageBoxButtons.OK, MessageBoxIcon.Information);
            return 0;
        }
        catch (Exception ex)
        {
            if (!silent) MessageBox.Show(ex.Message, Info.Product, MessageBoxButtons.OK, MessageBoxIcon.Error);
            else Console.Error.WriteLine(ex.Message);
            return ex is AppRunningException ? 2 : 1;
        }
    }

    /// Cài lần trước ở đâu thì cập nhật ngay chỗ đó.
    public static string DefaultDir()
    {
        using (var k = Registry.CurrentUser.OpenSubKey(RegKey))
        {
            var old = k == null ? null : k.GetValue("InstallLocation") as string;
            if (!string.IsNullOrEmpty(old) && File.Exists(Path.Combine(old, Info.Exe))) return old;
        }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", Info.Product);
    }

    static void ThrowIfRunning(string dir)
    {
        var exe = Path.Combine(dir, Info.Exe);
        if (!File.Exists(exe)) return;
        try { using (File.Open(exe, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { } }
        catch (IOException) { throw new AppRunningException(); }
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern uint RegisterWindowMessage(string name);
    [DllImport("user32.dll")]
    static extern bool PostMessage(IntPtr window, uint msg, IntPtr w, IntPtr l);

    /// App chạy ngầm dưới khay để nhận lệnh in: nhờ app tự thoát (báo máy chủ ngừng nhận lệnh, in nốt phiếu dở).
    public static void CloseApp(string dir)
    {
        var window = FindWindow("FLUTTER_RUNNER_WIN32_WINDOW", Info.Product);
        if (window == IntPtr.Zero) return;
        PostMessage(window, RegisterWindowMessage("SBOX_APP_QUIT_" + Path.GetFileNameWithoutExtension(Info.Exe)), IntPtr.Zero, IntPtr.Zero);
        for (var i = 0; i < 50; i++)
        {
            System.Threading.Thread.Sleep(200);
            try { ThrowIfRunning(dir); return; } catch (AppRunningException) { }
        }
    }

    static string[] ReadManifest(string dir)
    {
        var p = Path.Combine(dir, Manifest);
        return File.Exists(p) ? File.ReadAllLines(p) : new string[0];
    }

    /// Chỉ trả đường dẫn nằm trong thư mục cài.
    static string Inside(string dir, string rel)
    {
        var root = Path.GetFullPath(dir).TrimEnd('\\') + "\\";
        var full = Path.GetFullPath(Path.Combine(root, rel));
        if (!full.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new IOException("Đường dẫn lạ trong bộ cài: " + rel);
        return full;
    }

    /// Máy không chạy được app thì báo ngay lúc cài, thay vì cài xong mở lên không thấy gì.
    static void CheckWindows()
    {
        // Environment.OSVersion trả 6.2 trên cả Windows 8, 10, 11 (chương trình không khai báo tương thích) → đọc registry.
        object major = null;
        using (var hklm = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64))
        using (var k = hklm.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion"))
            if (k != null) major = k.GetValue("CurrentMajorVersionNumber");
        if (!Environment.Is64BitOperatingSystem || !(major is int) || (int)major < 10)
            throw new InvalidOperationException(Info.Product + " cần Windows 10 hoặc 11, bản 64-bit.");
        // Windows bản N / KN thiếu Media Foundation: app dùng để phát chuông, thiếu thì không mở được.
        var sys = Environment.GetFolderPath(Environment.Is64BitProcess ? Environment.SpecialFolder.System : Environment.SpecialFolder.Windows);
        if (!Environment.Is64BitProcess) sys = Path.Combine(sys, "Sysnative");
        foreach (var dll in new[] { "mfplat.dll", "mf.dll", "mfreadwrite.dll" })
            if (!File.Exists(Path.Combine(sys, dll)))
                throw new InvalidOperationException("Windows bản N thiếu «Media Feature Pack». Vào Cài đặt → Ứng dụng → Tính năng tùy chọn → Thêm tính năng → Media Feature Pack, khởi động lại máy rồi cài lại.");
    }

    public static void Install(string dir, Action<int> progress)
    {
        CheckWindows();
        ThrowIfRunning(dir);
        Directory.CreateDirectory(dir);
        var old = ReadManifest(dir);
        var files = new List<string>();
        long size = 0;
        using (var res = Assembly.GetExecutingAssembly().GetManifestResourceStream("payload.zip"))
        using (var zip = new ZipArchive(res, ZipArchiveMode.Read))
        {
            var entries = zip.Entries.Where(e => e.Name.Length > 0).ToList();
            for (var i = 0; i < entries.Count; i++)
            {
                var rel = entries[i].FullName.Replace('/', '\\');
                var target = Inside(dir, rel);
                Directory.CreateDirectory(Path.GetDirectoryName(target));
                entries[i].ExtractToFile(target, true);
                files.Add(rel);
                size += entries[i].Length;
                if (progress != null) progress((i + 1) * 100 / entries.Count);
            }
        }
        File.WriteAllLines(Path.Combine(dir, Manifest), files.ToArray());
        // Tệp của bản trước mà bản này không còn dùng.
        DeleteFiles(dir, old.Except(files, StringComparer.OrdinalIgnoreCase));

        var exe = Path.Combine(dir, Info.Exe);
        foreach (var link in Shortcuts()) CreateShortcut(link, exe, dir);
        using (var k = Registry.CurrentUser.CreateSubKey(RegKey))
        {
            k.SetValue("DisplayName", Info.Product);
            k.SetValue("DisplayVersion", Info.Version);
            k.SetValue("DisplayIcon", exe);
            k.SetValue("Publisher", "SBOX");
            k.SetValue("InstallLocation", dir);
            k.SetValue("UninstallString", "\"" + Path.Combine(dir, UninstallExe) + "\"");
            k.SetValue("QuietUninstallString", "\"" + Path.Combine(dir, UninstallExe) + "\" /S");
            k.SetValue("EstimatedSize", (int)(size / 1024), RegistryValueKind.DWord);
            k.SetValue("NoModify", 1, RegistryValueKind.DWord);
            k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
        }
    }

    static void Uninstall(string dir, bool closeApp)
    {
        // Chỉ xóa đúng các tệp bộ cài đã chép (danh sách), không xóa cả thư mục.
        var files = ReadManifest(dir);
        if (files.Length == 0) throw new IOException("Không thấy danh sách tệp đã cài trong " + dir);
        // Chờ go-cai-dat.exe bên trong thư mục cài thoát hẳn.
        System.Threading.Thread.Sleep(800);
        try { ThrowIfRunning(dir); }
        catch (AppRunningException)
        {
            if (!closeApp) throw;
            CloseApp(dir);
            ThrowIfRunning(dir);
        }
        DeleteFiles(dir, files.Concat(new[] { Manifest }));
        foreach (var link in Shortcuts()) if (File.Exists(link)) File.Delete(link);
        using (var run = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", true))
            if (run != null) run.DeleteValue(Info.Product, false);
        Registry.CurrentUser.DeleteSubKeyTree(RegKey, false);
        Registry.CurrentUser.DeleteSubKeyTree(@"Software\SBOX\" + Info.Product, false);
    }

    static void DeleteFiles(string dir, IEnumerable<string> rels)
    {
        var dirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var rel in rels.ToList())
        {
            var p = Inside(dir, rel);
            try { File.Delete(p); } catch (DirectoryNotFoundException) { }
            for (var d = Path.GetDirectoryName(p); d != null && d.Length >= dir.TrimEnd('\\').Length; d = Path.GetDirectoryName(d)) dirs.Add(d);
        }
        // Thư mục trống thì dọn, còn tệp khác thì để nguyên.
        foreach (var d in dirs.OrderByDescending(x => x.Length))
            if (Directory.Exists(d) && !Directory.EnumerateFileSystemEntries(d).Any()) Directory.Delete(d);
    }

    static string[] Shortcuts()
    {
        return new[]
        {
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), Info.Product + ".lnk"),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), Info.Product + ".lnk"),
        };
    }

    static void CreateShortcut(string path, string exe, string dir)
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        dynamic link = shell.CreateShortcut(path);
        link.TargetPath = exe;
        link.WorkingDirectory = dir;
        link.Description = Info.Product;
        link.Save();
    }
}

#if !UNINSTALL
sealed class SetupForm : Form
{
    public static int ExitCode = 1;
    readonly string _dir;
    readonly Label _status;
    readonly ProgressBar _bar;
    readonly Button _go;
    bool _done, _busy, _closeFirst;

    public SetupForm(string dir)
    {
        _dir = dir;
        Text = "Cài đặt " + Info.Product;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        Font = new Font("Segoe UI", 10f);
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Color.White;
        ClientSize = new Size(460, 210);
        Controls.Add(new Label { Text = Info.Product + " " + Info.Version, Font = new Font("Segoe UI Semibold", 15f), AutoSize = true, Location = new Point(24, 20) });
        _status = new Label { Text = "Cài vào: " + dir, AutoEllipsis = true, Location = new Point(26, 62), Size = new Size(410, 48) };
        _bar = new ProgressBar { Location = new Point(26, 114), Size = new Size(408, 14), Visible = false };
        _go = new Button { Text = "Cài đặt", Location = new Point(304, 154), Size = new Size(130, 36) };
        _go.Click += OnGo;
        Controls.Add(_status);
        Controls.Add(_bar);
        Controls.Add(_go);
        AcceptButton = _go;
        FormClosing += delegate(object s, FormClosingEventArgs e) { if (_busy) e.Cancel = true; };
    }

    async void OnGo(object sender, EventArgs e)
    {
        if (_done)
        {
            Process.Start(new ProcessStartInfo(Path.Combine(_dir, Info.Exe)) { WorkingDirectory = _dir });
            Close();
            return;
        }
        _busy = true;
        _go.Enabled = false;
        _bar.Visible = true;
        _status.Text = "Đang cài…";
        try
        {
            var progress = new Progress<int>(delegate(int v) { _bar.Value = v; });
            var close = _closeFirst;
            _closeFirst = false;
            await Task.Run(delegate { if (close) Program.CloseApp(_dir); Program.Install(_dir, ((IProgress<int>)progress).Report); });
            _done = true;
            ExitCode = 0;
            _status.Text = "Đã cài xong. Biểu tượng " + Info.Product + " có trên màn hình.";
            _go.Text = "Mở " + Info.Product;
        }
        catch (AppRunningException)
        {
            _closeFirst = true;
            _status.Text = Info.Product + " đang chạy (có thể nằm ở khay cạnh đồng hồ).";
            _go.Text = "Đóng và cài";
        }
        catch (Exception ex)
        {
            _status.Text = ex.Message;
            _go.Text = "Thử lại";
        }
        _busy = false;
        _go.Enabled = true;
    }
}
#endif
