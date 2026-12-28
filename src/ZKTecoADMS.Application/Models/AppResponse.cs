namespace ZKTecoADMS.Application.Models;


public class AppResponse<T>
{
    public bool IsSuccess { get; set; }

    public List<string> Errors { get; set; } = [];

    public string Message => Errors.Any() ? string.Join("; ", Errors) : string.Empty;

    public T? Data { get; set; }

    /// <summary>Thành công nhưng có phần bị bỏ qua (vd xếp ca hàng loạt) — client hiện cho người dùng biết.</summary>
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    public List<string>? Warnings { get; set; }

    public static AppResponse<T> Create(bool isSuccess, T? data = default, List<string> errors = null)
    {
        return new AppResponse<T>
        {
            IsSuccess = isSuccess,
            Data = data,
            Errors = errors ?? []
        };
    }

    public static AppResponse<T> Success(T? data = default)
    {
        return new AppResponse<T>
        {
            IsSuccess = true,
            Data = data
        };
    }

    public static AppResponse<T> Fail(string errorMsg)
    {
        return new AppResponse<T>
        {
            IsSuccess = false,
            Errors = new List<string> { errorMsg },
        };
    }

    public static AppResponse<T> Error(string errorMsg)
    {
        return new AppResponse<T>
        {
            IsSuccess = false,
            Errors = new List<string> { errorMsg },
        };
    }

    public static AppResponse<T> Error(IEnumerable<string> errorMsgs)
    {
        return new AppResponse<T>
        {
            IsSuccess = false,
            Errors = errorMsgs.ToList(),
        };
    }   
}