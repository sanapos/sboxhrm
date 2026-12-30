namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Câu báo lỗi trả về app từ khối <c>catch (Exception ex)</c>. App hiện đúng câu máy chủ trả về, nên không được đưa thẳng
/// <c>ex.Message</c> ra: người dùng từng đọc «An error occurred while saving the entity changes. See the inner exception for details.».
/// Lỗi thật ghi vào nhật ký máy chủ (<c>logger.LogError(ex, …)</c>), người dùng đọc câu nói việc chưa làm được và làm gì tiếp.
/// Bài thử <c>CatchAllMessageTests</c> quét mã nguồn để giữ quy tắc này.
/// </summary>
public static class UserErrorText
{
    const string Vietnamese =
        "àáảãạăằắẳẵặâầấẩẫậđèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵ";

    /// <summary>
    /// Câu do mã của SBOX tự ném cho người dùng («Nhân viên đã được xếp ca trong ngày này…», «Chi nhánh này không đủ tồn…»)
    /// thì giữ nguyên; lỗi của thư viện, cơ sở dữ liệu, mạng thì trả <paramref name="fallback"/>.
    /// </summary>
    public static string For(Exception ex, string fallback)
    {
        for (Exception? e = ex; e != null; e = e.InnerException)
            if (ThrownBySbox(e) && IsVietnamese(e.Message)) return e.Message;
        return fallback;
    }

    /// <summary>
    /// Như <see cref="For"/>, nhưng giữ cả câu của hãng hóa đơn điện tử mà mã của SBOX bọc vào
    /// <see cref="InvalidOperationException"/>, dù câu đó là mã lỗi hay tiếng Anh: kế toán phải đọc đúng câu đó cho hãng nghe.
    /// </summary>
    public static string WithPartnerReply(Exception ex, string fallback) =>
        ex is InvalidOperationException && ThrownBySbox(ex) && !string.IsNullOrWhiteSpace(ex.Message)
            ? ex.Message
            : For(ex, fallback);

    /// <summary>
    /// Ném từ mã của SBOX, không phải từ .NET / EF / Npgsql. Chỉ nhìn dấu tiếng Việt thì chưa đủ: câu tiếng Anh của .NET
    /// có thể chép lại dữ liệu tiếng Việt («The given key 'Cà phê' was not present in the dictionary.»).
    /// </summary>
    static bool ThrownBySbox(Exception ex) =>
        ex.Source?.StartsWith("ZKTecoADMS.", StringComparison.Ordinal) == true;

    static bool IsVietnamese(string? text) =>
        text != null && text.Any(c => Vietnamese.Contains(char.ToLowerInvariant(c)));
}
