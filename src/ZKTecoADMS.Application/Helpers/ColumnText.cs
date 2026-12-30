namespace ZKTecoADMS.Application.Helpers;

public static class ColumnText
{
    /// <summary>
    /// Cắt chữ người dùng nhập cho vừa cột CSDL. Không cắt đôi một biểu tượng cảm xúc: nửa ký tự cũng làm hỏng lệnh ghi như chữ quá dài.
    /// </summary>
    public static string Fit(string text, int max) =>
        text.Length <= max ? text : text[..(char.IsHighSurrogate(text[max - 1]) ? max - 1 : max)];
}
