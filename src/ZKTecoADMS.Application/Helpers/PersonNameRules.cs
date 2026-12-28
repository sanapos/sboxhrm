namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Tách họ tên một ô «Nguyễn Văn An» thành họ + đệm / tên. Tài khoản hiển thị «LastName FirstName», nên FirstName là
/// chữ cuối. Tách ngược (chữ đầu làm FirstName) thì tên hiện ra «Văn An Nguyễn», và lưu lại lần nữa là đảo tiếp.
/// </summary>
public static class PersonNameRules
{
    public static (string LastName, string FirstName) Split(string? fullName)
    {
        var words = (fullName ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        return words.Length == 0 ? ("", "") : (string.Join(' ', words[..^1]), words[^1]);
    }
}
