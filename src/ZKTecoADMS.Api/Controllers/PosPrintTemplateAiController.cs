using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Trình soạn mẫu in: gõ yêu cầu → AI sửa mẫu V2 → app xem trước, áp dụng (hoàn tác được) rồi mới lưu.</summary>
[ApiController]
[Authorize]
[Route("api/pos/print-templates/ai-edit")]
public class PosPrintTemplateAiController(
    PosPrintTemplateAiService ai,
    IMemoryCache cache,
    ILogger<PosPrintTemplateAiController> logger) : AuthenticatedControllerBase
{
    /// <summary>Lượt AI sửa mẫu / cửa hàng / giờ — mẫu in dùng được khóa AI chung của SBOX, không giới hạn thì một
    /// tài khoản gọi lặp làm tốn khóa chung.</summary>
    const int MaxEditsPerStorePerHour = 40;

    [HttpPost]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Edit)]
    public async Task<IActionResult> Edit(
        [FromBody] PrintTemplateAiEditRequest req, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(req.Instruction))
            return BadRequest(AppResponse<PrintTemplateAiEditResult>.Fail("Nhập yêu cầu sửa mẫu."));
        if (req.Instruction.Length > PosPrintTemplateAiService.MaxInstructionLength)
            return BadRequest(AppResponse<PrintTemplateAiEditResult>.Fail("Yêu cầu quá dài — viết ngắn gọn hơn."));
        if (req.Template.ValueKind != JsonValueKind.Object)
            return BadRequest(AppResponse<PrintTemplateAiEditResult>.Fail("Thiếu mẫu in."));
        if (req.Template.GetRawText().Length > PosPrintTemplateAiService.MaxTemplateChars)
            return BadRequest(AppResponse<PrintTemplateAiEditResult>.Fail("Mẫu quá lớn để AI sửa."));
        var storeId = RequiredStoreId;
        var rateKey = $"pt-ai-edit:{storeId}:{DateTime.UtcNow:yyyyMMddHH}";
        var used = cache.Get<int>(rateKey);
        if (used >= MaxEditsPerStorePerHour)
            return Ok(AppResponse<PrintTemplateAiEditResult>.Fail("Đã dùng hết lượt AI sửa mẫu trong giờ này — thử lại sau."));
        cache.Set(rateKey, used + 1, new MemoryCacheEntryOptions
        {
            AbsoluteExpirationRelativeToNow = TimeSpan.FromHours(1.1),
            Size = 1,
        });

        // AI sửa mẫu lớn có thể quá 60 giây → nginx trả 504 HTML. Giữ kết nối + cắt ở 85 giây (app chờ 90 giây).
        return KeepAliveJsonResult.For(EditCoreAsync);

        async Task<ActionResult<AppResponse<PrintTemplateAiEditResult>>> EditCoreAsync()
        {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(85));
        try
        {
            return Ok(AppResponse<PrintTemplateAiEditResult>.Success(await ai.EditAsync(req, cts.Token)));
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return Ok(AppResponse<PrintTemplateAiEditResult>.Fail("AI phản hồi quá lâu — thử yêu cầu ngắn hơn."));
        }
        catch (HttpRequestException)
        {
            return Ok(AppResponse<PrintTemplateAiEditResult>.Fail("Không kết nối được dịch vụ AI — thử lại sau."));
        }
        catch (AiApiException ex)
        {
            logger.LogWarning("AI print template edit failed ({Status}): {Message}", ex.StatusCode, ex.Message);
            return Ok(AppResponse<PrintTemplateAiEditResult>.Fail(ex.Message));
        }
        catch (Exception ex) when (ex is InvalidOperationException or JsonException)
        {
            logger.LogWarning(ex, "AI print template edit failed");
            return Ok(AppResponse<PrintTemplateAiEditResult>.Fail(UserErrorText.For(ex, "AI trả kết quả lỗi — thử lại.")));
        }
        }
    }
}
