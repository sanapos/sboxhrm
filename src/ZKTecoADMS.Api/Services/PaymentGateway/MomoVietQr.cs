using System.Globalization;
using System.Text;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Dựng / bóc mã VietQR EMVCo (NAPAS) cho loa MoMo. Thẻ QR của loa là VietQR tĩnh (POI=11):
/// tag 38 GUID A000000727, tag 00 = BIN ngân hàng, tag 01 = số tài khoản, dịch vụ QRIBFTTA.
/// Vì là VietQR nên sinh QR ĐỘNG được: thêm tag 54 (số tiền) + tag 62-08 (nội dung) rồi tính lại CRC.
///
/// LƯU Ý ĐỐI SOÁT: loa KHÔNG gửi lại nội dung/mã đơn trong payload (đã thử thật — chuyển qua QR động có
/// nội dung «DEMOPOS01» nhưng payload loa vẫn chỉ có money/tran_id/store_id). Nên QR động chỉ giúp khách
/// chuyển ĐÚNG số tiền; việc khớp đơn ở webhook vẫn chỉ dựa trên SỐ TIỀN (xem <see cref="MomoAutoConfirm"/>).
/// </summary>
public static class MomoVietQr
{
    public const string DefaultGuid = "A000000727";
    public const string DefaultService = "QRIBFTTA";

    /// <summary>Mẫu VietQR của loa đã bóc sẵn BIN + số tài khoản (+ dịch vụ) để sinh QR động.</summary>
    public sealed record Template(string BankBin, string AccountNumber, string Service)
    {
        public string Describe() => $"{BankBin}·{AccountNumber}";
    }

    private static string Field(string id, string value) =>
        $"{id}{value.Length.ToString("00", CultureInfo.InvariantCulture)}{value}";

    /// <summary>CRC-16/CCITT-FALSE (đa thức 0x1021, khởi tạo 0xFFFF) — trường 63 của VietQR.</summary>
    public static ushort Crc16(string data)
    {
        var crc = 0xFFFF;
        foreach (var ch in data)
        {
            crc ^= (ch & 0xFF) << 8;
            for (var i = 0; i < 8; i++)
                crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x1021) : (crc << 1);
            crc &= 0xFFFF;
        }
        return (ushort)crc;
    }

    /// <summary>
    /// Dựng chuỗi VietQR động cho một đơn. amount ≤ 0 → QR tĩnh (POI=11), không chèn số tiền.
    /// content (nội dung/mã đơn) chỉ để khách và ứng dụng ngân hàng thấy — loa KHÔNG gửi lại nó.
    /// </summary>
    public static string BuildDynamic(Template template, decimal amount, string? content)
    {
        var amt = amount > 0 ? (long)Math.Round(amount, MidpointRounding.AwayFromZero) : 0L;
        var note = AsciiNote(content ?? string.Empty);
        if (note.Length > 50) note = note[..50].Trim();

        var merchant = Field("00", template.BankBin) + Field("01", template.AccountNumber);
        var sb = new StringBuilder()
            .Append(Field("00", "01"))
            .Append(Field("01", amt > 0 ? "12" : "11"))
            .Append(Field("38",
                Field("00", DefaultGuid)
                + Field("01", merchant)
                + Field("02", string.IsNullOrWhiteSpace(template.Service) ? DefaultService : template.Service)))
            .Append(Field("53", "704"));
        if (amt > 0) sb.Append(Field("54", amt.ToString(CultureInfo.InvariantCulture)));
        sb.Append(Field("58", "VN"));
        if (note.Length > 0) sb.Append(Field("62", Field("08", note)));
        sb.Append("6304");
        var body = sb.ToString();
        return body + Crc16(body).ToString("X4", CultureInfo.InvariantCulture);
    }

    /// <summary>
    /// Bóc BIN + số tài khoản (+ dịch vụ) từ chuỗi VietQR tĩnh của loa (dán / quét ở màn Thiết lập).
    /// Trả null nếu không phải VietQR hợp lệ (sai GUID / thiếu tag 38 / CRC sai).
    /// </summary>
    public static Template? TryParseStatic(string? raw)
    {
        var s = (raw ?? string.Empty).Trim();
        if (s.Length < 12) return null;
        // Nếu có CRC cuối (tag 63) thì kiểm tra để chắc là VietQR, nhưng không bắt buộc (vài máy quét bỏ CRC).
        var crcAt = s.LastIndexOf("6304", StringComparison.Ordinal);
        if (crcAt >= 0 && crcAt == s.Length - 8)
        {
            var expect = Crc16(s[..(crcAt + 4)]);
            var got = s[(crcAt + 4)..];
            if (!string.Equals(got, expect.ToString("X4", CultureInfo.InvariantCulture),
                    StringComparison.OrdinalIgnoreCase))
                return null;
        }

        var top = ParseTlv(s);
        if (!top.TryGetValue("38", out var merchantInfo)) return null;

        var m = ParseTlv(merchantInfo);
        if (!m.TryGetValue("00", out var guid) ||
            !string.Equals(guid, DefaultGuid, StringComparison.OrdinalIgnoreCase))
            return null;
        if (!m.TryGetValue("01", out var acct)) return null;

        var inner = ParseTlv(acct);
        if (!inner.TryGetValue("00", out var bin) || !inner.TryGetValue("01", out var account))
            return null;
        if (bin.Length != 6 || !bin.All(char.IsDigit)) return null;
        if (account.Length == 0 || account.Length > 19 || !account.All(char.IsLetterOrDigit))
            return null;

        var service = m.TryGetValue("02", out var svc) && !string.IsNullOrWhiteSpace(svc)
            ? svc.Trim()
            : DefaultService;
        return new Template(bin, account, service);
    }

    /// <summary>Đọc EMV TLV một tầng: id(2) + len(2) + value(len). Dừng khi gặp dữ liệu hỏng.</summary>
    private static Dictionary<string, string> ParseTlv(string s)
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        var i = 0;
        while (i + 4 <= s.Length)
        {
            var id = s.Substring(i, 2);
            if (!int.TryParse(s.AsSpan(i + 2, 2), NumberStyles.Integer, CultureInfo.InvariantCulture, out var len)
                || len < 0 || i + 4 + len > s.Length)
                break;
            map[id] = s.Substring(i + 4, len);
            i += 4 + len;
        }
        return map;
    }

    private const string VnFrom =
        "àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ";
    private const string VnTo =
        "aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd";

    /// <summary>Nội dung CK chỉ nhận chữ không dấu / số / khoảng trắng (ứng dụng ngân hàng từ chối ký tự lạ).</summary>
    public static string AsciiNote(string raw)
    {
        var sb = new StringBuilder(raw.Length);
        foreach (var ch in raw)
        {
            var lower = char.ToLowerInvariant(ch);
            var idx = VnFrom.IndexOf(lower);
            var c = idx >= 0 ? VnTo[idx] : lower;
            var keep = (c is >= 'a' and <= 'z') || (c is >= '0' and <= '9') || c == ' ' ? c : ' ';
            sb.Append(char.IsUpper(ch) ? char.ToUpperInvariant(keep) : keep);
        }
        return string.Join(' ', sb.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries)).Trim();
    }
}
