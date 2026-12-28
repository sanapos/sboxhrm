using ZKTecoADMS.Application.Exceptions;
using ZKTecoADMS.Domain.Exceptions;
using System.Net;
using Microsoft.AspNetCore.Diagnostics;

namespace ZKTecoADMS.Api.Middlewares;

public class GlobalExceptionMiddleware(ILogger<GlobalExceptionMiddleware> logger) : IExceptionHandler
{
    public async ValueTask<bool> TryHandleAsync(HttpContext context, Exception exception, CancellationToken cancellationToken)
    {
        logger.LogError(exception,
            "Unhandled exception at {Path}, Time: {Time}",
            context.Request.Path, DateTime.Now);

        // Chờ khóa quá lâu, chưa ghi gì: 503 chứ không 409 — app coi 503 là máy chủ bận tạm thời, tự gửi lại với cùng mã đơn;
        // còn 409 thì đơn bán lúc mất mạng (đã thu tiền) bị đánh dấu «lỗi» và nằm lại trên máy.
        if (IsLockTimeout(exception))
        {
            context.Response.StatusCode = StatusCodes.Status503ServiceUnavailable;
            await context.Response.WriteAsJsonAsync(new ProblemDetails
            {
                Title = "ServiceUnavailable",
                Detail = "Dữ liệu đang được thao tác khác giữ quá lâu. Vui lòng thử lại sau ít giây.",
                Status = StatusCodes.Status503ServiceUnavailable,
                Instance = context.Request.Path,
                Extensions = { ["traceId"] = context.TraceIdentifier }
            }, cancellationToken: cancellationToken);
            return true;
        }

        // Xung đột ghi đồng thời (tồn kho vừa bị giao dịch khác đổi) → 409, người dùng bấm lại.
        if (IsConcurrencyConflict(exception))
        {
            context.Response.StatusCode = (int)HttpStatusCode.Conflict;
            var conflict = new ProblemDetails
            {
                Title = "Conflict",
                Detail = "Tồn kho / dữ liệu vừa được thay đổi bởi giao dịch khác (bán hàng, nhập, xuất, kiểm kê). Vui lòng thao tác lại.",
                Status = (int)HttpStatusCode.Conflict,
                Instance = context.Request.Path,
            };
            conflict.Extensions.Add("traceId", context.TraceIdentifier);
            await context.Response.WriteAsJsonAsync(conflict, cancellationToken: cancellationToken);
            return true;
        }

        var details = exception switch
        {
            NotFoundException notFoundEx => new
            {
                IsSuccess = false,
                Errors = new[] { notFoundEx.Message },
                Data = (object?)null
            },
            UnauthorizedException unauthorizedEx => new
            {
                IsSuccess = false,
                Errors = new[] { unauthorizedEx.Message },
                Data = (object?)null
            },
            UnauthorizedAccessException => new
            {
                IsSuccess = false,
                Errors = new[] { "Unauthorized access" },
                Data = (object?)null
            },
            ForbiddenException forbiddenEx => new
            {
                IsSuccess = false,
                Errors = new[] { forbiddenEx.Message },
                Data = (object?)null
            },
            BadRequestException badRequestEx => new
            {
                IsSuccess = false,
                Errors = new[] { badRequestEx.Message },
                Data = (object?)null
            },
            ArgumentException argEx => new
            {
                IsSuccess = false,
                Errors = new[] { argEx.Message },
                Data = (object?)null
            },
            _ => new
            {
                IsSuccess = false,
                Errors = new[] { "Đã xảy ra lỗi hệ thống. Vui lòng thử lại sau." },
                Data = (object?)null
            }
        };

        // Bị chặn phạm vi chi nhánh / quyền ghi → trả 403 thật (trước đây luôn 500 dù nội dung báo đúng lý do).
        if (exception is ForbiddenException) context.Response.StatusCode = (int)HttpStatusCode.Forbidden;

        var statusCode = exception switch
        {
            NotFoundException => (int)HttpStatusCode.NotFound,
            UnauthorizedException => (int)HttpStatusCode.Unauthorized,
            BadRequestException => (int)HttpStatusCode.BadRequest,
            ForbiddenException => (int)HttpStatusCode.Forbidden,
            UnauthorizedAccessException => (int)HttpStatusCode.Unauthorized,
            ArgumentException => (int)HttpStatusCode.BadRequest,
            _ => (int)HttpStatusCode.InternalServerError
        };

        var problemDetails = new ProblemDetails
        {
            Title = statusCode == (int)HttpStatusCode.InternalServerError ? "InternalServerError" : exception.GetType().Name,
            Detail = string.Join(", ", details.Errors),
            Status = statusCode,
            Instance = context.Request.Path
        };
        problemDetails.Extensions.Add("traceId", context.TraceIdentifier);
        
        await context.Response.WriteAsJsonAsync(problemDetails, cancellationToken: cancellationToken);

        return true;
    }

    internal static bool IsConcurrencyConflict(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
        {
            if (e is Microsoft.EntityFrameworkCore.DbUpdateConcurrencyException) return true;
            if (e is Npgsql.PostgresException { SqlState: "40001" or "40P01" }) return true;
        }
        return false;
    }

    /// <summary>Chờ khóa quá lock_timeout của kết nối (55P03, xem DbConnectionDefaults): chưa ghi gì, bấm lại được.</summary>
    internal static bool IsLockTimeout(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
            if (e is Npgsql.PostgresException { SqlState: "55P03" }) return true;
        return false;
    }
} 