using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace SboxPrintAgent;

/// <summary>
/// Cổng HTTP chỉ nghe 127.0.0.1 để POS trên trình duyệt CÙNG máy (Chrome, Edge, Cốc Cốc, Firefox…) gửi lệnh in
/// thẳng, không qua máy chủ. HTTP/1.1 tối giản trên TcpListener (không cần quyền admin / URL ACL như HttpListener).
/// <list type="bullet">
/// <item>Chỉ nhận trang SBOX (Origin trong danh sách) — trang web lạ bị 403 và không có CORS.</item>
/// <item>Mọi lệnh phải kèm khóa <c>X-Sbox-Key</c>; khóa chỉ máy chủ trả cho tài khoản cùng cửa hàng.</item>
/// <item>Trả lời preflight CORS + <c>Access-Control-Allow-Private-Network</c> (Chrome/Edge khi trang https gọi localhost).</item>
/// </list>
/// </summary>
public sealed class LocalBridgeServer : IDisposable
{
    /// <summary>Cổng thử lần lượt (bản HRM và bản POS chạy song song sẽ lấy 2 cổng khác nhau).</summary>
    public static readonly int[] CandidatePorts = [17370, 17371, 17372, 17373, 17374];
    const int MaxHeaderBytes = 16 * 1024;
    const int MaxBodyBytes = 25 * 1024 * 1024;

    static readonly HashSet<string> AllowedOrigins = new(StringComparer.OrdinalIgnoreCase)
    {
        "https://sboxpos.com", "https://www.sboxpos.com", "http://sboxpos.com", "http://www.sboxpos.com",
        "https://sboxhrm.com", "https://www.sboxhrm.com", "http://sboxhrm.com", "http://www.sboxhrm.com",
        "https://sbox.sana.vn", "http://sbox.sana.vn",
    };
    // Bản web chạy thử trên chính máy (flutter run / bản build phục vụ ở localhost).
    static readonly Regex LocalDevOrigin = new(@"^http://(localhost|127\.0\.0\.1)(:\d{1,5})?$", RegexOptions.IgnoreCase);

    public delegate Task<(int Status, object Body)> Handler(string method, string path, JsonElement? body, CancellationToken ct);

    readonly TcpListener _listener;
    readonly byte[] _key;
    readonly Handler _handler;
    readonly Action<string> _log;
    readonly CancellationTokenSource _cts = new();

    public int Port { get; }

    LocalBridgeServer(TcpListener listener, int port, string key, Handler handler, Action<string> log)
    {
        _listener = listener;
        Port = port;
        _key = Encoding.UTF8.GetBytes(key);
        _handler = handler;
        _log = log;
        _ = Task.Run(AcceptLoopAsync);
    }

    /// <summary>Mở cổng đầu tiên còn trống trong <see cref="CandidatePorts"/>; null nếu tất cả đã bị chiếm.</summary>
    public static LocalBridgeServer? TryStart(string key, Handler handler, Action<string> log)
    {
        foreach (var port in CandidatePorts)
        {
            var l = new TcpListener(IPAddress.Loopback, port);
            l.Server.ExclusiveAddressUse = true;
            try
            {
                l.Start(32);
                log($"In thẳng từ trình duyệt: đang nghe 127.0.0.1:{port}");
                return new LocalBridgeServer(l, port, key, handler, log);
            }
            catch (SocketException)
            {
                try { l.Stop(); } catch { /* ignore */ }
            }
        }
        log("In thẳng từ trình duyệt: không mở được cổng 17370–17374 (đang bị chiếm) — chỉ nhận lệnh qua máy chủ.");
        return null;
    }

    public static string NewKey() => Convert.ToHexString(RandomNumberGenerator.GetBytes(32)).ToLowerInvariant();

    async Task AcceptLoopAsync()
    {
        while (!_cts.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await _listener.AcceptTcpClientAsync(_cts.Token); }
            catch { break; }
            _ = Task.Run(() => HandleAsync(client));
        }
    }

    async Task HandleAsync(TcpClient client)
    {
        using var _ = client;
        client.NoDelay = true;
        using var stream = client.GetStream();
        // Đầu yêu cầu phải đến trong 10s; lệnh in có thể chạy tới 75s nên không đặt hạn cho cả phiên.
        using var readCts = CancellationTokenSource.CreateLinkedTokenSource(_cts.Token);
        readCts.CancelAfter(TimeSpan.FromSeconds(10));
        string? origin = null;
        try
        {
            var (method, path, headers, body) = await ReadRequestAsync(stream, readCts.Token);
            headers.TryGetValue("origin", out origin);

            if (origin != null && !IsAllowedOrigin(origin))
            {
                await WriteAsync(stream, 403, new { ok = false, error = "Trang này không được gửi lệnh in" }, null, false);
                return;
            }

            var pna = headers.TryGetValue("access-control-request-private-network", out var p) &&
                      p.Equals("true", StringComparison.OrdinalIgnoreCase);
            if (method == "OPTIONS")
            {
                await WriteAsync(stream, 204, null, origin, pna);
                return;
            }

            if (!headers.TryGetValue("x-sbox-key", out var key) ||
                !CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(key.Trim()), _key))
            {
                await WriteAsync(stream, 401, new { ok = false, error = "Sai khóa Agent" }, origin, pna);
                return;
            }

            JsonElement? json = null;
            if (body.Length > 0)
            {
                using var doc = JsonDocument.Parse(body);
                json = doc.RootElement.Clone();
            }
            var (status, result) = await _handler(method, path, json, _cts.Token);
            await WriteAsync(stream, status, result, origin, pna);
        }
        catch (JsonException)
        {
            await SafeWriteAsync(stream, 400, new { ok = false, error = "JSON không hợp lệ" }, origin);
        }
        catch (InvalidDataException ex)
        {
            await SafeWriteAsync(stream, 400, new { ok = false, error = ex.Message }, origin);
        }
        catch (Exception ex) when (ex is OperationCanceledException or IOException or SocketException)
        {
            // Trình duyệt đóng kết nối / quá hạn đọc — bỏ qua.
        }
        catch (Exception ex)
        {
            _log("In thẳng: " + ex.Message);
            await SafeWriteAsync(stream, 500, new { ok = false, error = ex.Message }, origin);
        }
    }

    static bool IsAllowedOrigin(string origin) =>
        AllowedOrigins.Contains(origin.TrimEnd('/')) || LocalDevOrigin.IsMatch(origin);

    static async Task<(string Method, string Path, Dictionary<string, string> Headers, byte[] Body)> ReadRequestAsync(
        Stream stream, CancellationToken ct)
    {
        var buf = new byte[8192];
        using var head = new MemoryStream();
        int headerEnd;
        while (true)
        {
            var n = await stream.ReadAsync(buf, ct);
            if (n == 0) throw new IOException("closed");
            head.Write(buf, 0, n);
            headerEnd = IndexOfHeaderEnd(head.GetBuffer(), (int)head.Length);
            if (headerEnd >= 0) break;
            if (head.Length > MaxHeaderBytes) throw new InvalidDataException("Đầu yêu cầu quá lớn");
        }

        var all = head.GetBuffer();
        var headerText = Encoding.ASCII.GetString(all, 0, headerEnd);
        var lines = headerText.Split("\r\n");
        var first = lines[0].Split(' ');
        if (first.Length < 2) throw new InvalidDataException("Yêu cầu không hợp lệ");
        var method = first[0].ToUpperInvariant();
        var path = first[1].Split('?')[0];
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var line in lines.Skip(1))
        {
            var i = line.IndexOf(':');
            if (i > 0) headers[line[..i].Trim().ToLowerInvariant()] = line[(i + 1)..].Trim();
        }

        // Phần thân đã lỡ đọc cùng đầu yêu cầu + phần còn lại trên socket.
        var leftover = new MemoryStream(all, headerEnd + 4, (int)head.Length - (headerEnd + 4), writable: false);
        var reader = new PrefixedReader(leftover, stream);

        byte[] body;
        if (headers.TryGetValue("transfer-encoding", out var te) && te.Contains("chunked", StringComparison.OrdinalIgnoreCase))
        {
            using var acc = new MemoryStream();
            while (true)
            {
                var sizeLine = (await reader.ReadLineAsync(ct)).Split(';')[0].Trim();
                if (!int.TryParse(sizeLine, System.Globalization.NumberStyles.HexNumber, null, out var size) || size < 0)
                    throw new InvalidDataException("Khúc dữ liệu sai");
                if (size == 0)
                {
                    while ((await reader.ReadLineAsync(ct)).Length > 0) { } // bỏ trailer
                    break;
                }
                if (acc.Length + size > MaxBodyBytes) throw new InvalidDataException("Nội dung in quá lớn");
                acc.Write(await reader.ReadExactlyAsync(size, ct));
                await reader.ReadLineAsync(ct); // CRLF sau khúc
            }
            body = acc.ToArray();
        }
        else
        {
            var len = 0;
            if (headers.TryGetValue("content-length", out var cl) && !int.TryParse(cl, out len))
                throw new InvalidDataException("Content-Length sai");
            if (len < 0 || len > MaxBodyBytes) throw new InvalidDataException("Nội dung in quá lớn");
            body = await reader.ReadExactlyAsync(len, ct);
        }
        return (method, path, headers, body);
    }

    /// <summary>Đọc lần lượt từ phần đã đệm rồi tới socket.</summary>
    sealed class PrefixedReader(Stream prefix, Stream rest)
    {
        async Task<int> ReadByteAsync(CancellationToken ct)
        {
            var one = new byte[1];
            if (await prefix.ReadAsync(one, ct) == 1) return one[0];
            return await rest.ReadAsync(one, ct) == 1 ? one[0] : -1;
        }

        public async Task<string> ReadLineAsync(CancellationToken ct)
        {
            var sb = new StringBuilder();
            while (true)
            {
                var b = await ReadByteAsync(ct);
                if (b < 0) throw new IOException("closed");
                if (b == '\n') break;
                if (b != '\r') sb.Append((char)b);
                if (sb.Length > 1024) throw new InvalidDataException("Dòng quá dài");
            }
            return sb.ToString();
        }

        public async Task<byte[]> ReadExactlyAsync(int count, CancellationToken ct)
        {
            var buf = new byte[count];
            var got = 0;
            while (got < count)
            {
                var n = await prefix.ReadAsync(buf.AsMemory(got, count - got), ct);
                if (n == 0) n = await rest.ReadAsync(buf.AsMemory(got, count - got), ct);
                if (n == 0) throw new IOException("closed");
                got += n;
            }
            return buf;
        }
    }

    static int IndexOfHeaderEnd(byte[] b, int length)
    {
        for (var i = 0; i + 3 < length; i++)
            if (b[i] == '\r' && b[i + 1] == '\n' && b[i + 2] == '\r' && b[i + 3] == '\n') return i;
        return -1;
    }

    static async Task SafeWriteAsync(Stream s, int status, object body, string? origin)
    {
        try { await WriteAsync(s, status, body, origin != null && IsAllowedOrigin(origin) ? origin : null, false); }
        catch { /* ignore */ }
    }

    static async Task WriteAsync(Stream s, int status, object? body, string? origin, bool privateNetwork)
    {
        var json = body == null ? Array.Empty<byte>() : JsonSerializer.SerializeToUtf8Bytes(body,
            new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase });
        var reason = status switch
        {
            200 => "OK", 204 => "No Content", 400 => "Bad Request", 401 => "Unauthorized",
            403 => "Forbidden", 404 => "Not Found", _ => "Error",
        };
        var sb = new StringBuilder();
        sb.Append($"HTTP/1.1 {status} {reason}\r\n");
        if (json.Length > 0) sb.Append("Content-Type: application/json; charset=utf-8\r\n");
        sb.Append($"Content-Length: {json.Length}\r\n");
        sb.Append("Connection: close\r\n");
        sb.Append("Cache-Control: no-store\r\n");
        if (origin != null)
        {
            sb.Append($"Access-Control-Allow-Origin: {origin}\r\n");
            sb.Append("Vary: Origin\r\n");
            sb.Append("Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n");
            sb.Append("Access-Control-Allow-Headers: Content-Type, X-Sbox-Key\r\n");
            sb.Append("Access-Control-Max-Age: 600\r\n");
            if (privateNetwork) sb.Append("Access-Control-Allow-Private-Network: true\r\n");
        }
        sb.Append("\r\n");
        var head = Encoding.ASCII.GetBytes(sb.ToString());
        await s.WriteAsync(head);
        if (json.Length > 0) await s.WriteAsync(json);
        await s.FlushAsync();
    }

    public void Dispose()
    {
        try { _cts.Cancel(); } catch { /* ignore */ }
        try { _listener.Stop(); } catch { /* ignore */ }
        // Không Dispose _cts: lệnh in đang chạy dở vẫn đọc Token tới khi xong.
    }
}
