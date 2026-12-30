using System.Reflection;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using Xunit;
using ZKTecoADMS.Application.Commands.Allowances;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Tests;

/// <summary>
/// App hiện đúng câu máy chủ trả về. Khối <c>catch (Exception ex)</c> đưa thẳng <c>ex.Message</c> ra thì người dùng đọc
/// «An error occurred while saving the entity changes. See the inner exception for details.». Quét mã nguồn máy chủ để giữ:
/// người dùng nhận câu tiếng Việt qua <see cref="UserErrorText"/>, lỗi thật nằm ở nhật ký.
/// </summary>
public class CatchAllMessageTests
{
    static readonly string[] Projects = ["ZKTecoADMS.Api", "ZKTecoADMS.Application", "ZKTecoADMS.Domain", "ZKTecoADMS.Infrastructure"];

    /// <summary>
    /// Chỗ được đụng tới biến lỗi ngoài nhật ký và <see cref="UserErrorText"/>: (tệp, đoạn mã trên dòng đó, lý do).
    /// Thêm dòng mới thì lý do phải nói được vì sao chữ của lỗi gốc không tới màn hình.
    /// </summary>
    static readonly (string File, string Code, string Why)[] Allowed =
    [
        ("ZKTecoADMS.Application/Helpers/UserErrorText.cs", "ex.Message", "chính là chỗ lọc câu nào được giữ"),
        ("ZKTecoADMS.Api/Controllers/AiAssistantController.cs", "AiFailureReply(ex, true)", "chọn câu viết sẵn theo loại lỗi"),
        ("ZKTecoADMS.Api/Controllers/AiAssistantController.cs", "AiFailureReply(gemEx, withActions)", "chọn câu viết sẵn theo loại lỗi"),
        ("ZKTecoADMS.Api/Controllers/KpiController.cs", "SheetNotShared(ex)", "chỉ hỏi đúng / sai"),
        ("ZKTecoADMS.Api/Controllers/PosSalesController.Draft.cs", "IsStockRowConcurrencyOnly(ex)", "chỉ hỏi đúng / sai"),
        ("ZKTecoADMS.Api/Services/TenantScopedGeminiAiService.cs", "var api = ex as AiApiException;", "phân loại để đổi khóa / model"),
        ("ZKTecoADMS.Api/Services/TenantScopedGeminiAiService.cs", "ex.GetType().Name", "lý do đổi khóa, chỉ ghi nhật ký"),
        ("ZKTecoADMS.Api/Services/TenantScopedGeminiAiService.cs", "last = ex;", "ném lại cho lớp gọi sau khi thử hết khóa"),
        ("ZKTecoADMS.Api/Services/PosAiInvoiceService.cs", "return new(null, null, ex);", "chuyển lỗi cho PartErrorText của cùng tệp"),
        ("ZKTecoADMS.Api/Services/PosAiMenuService.cs", "return new([], 0, null, ex);", "chuyển lỗi cho PartErrorText của cùng tệp"),
        ("ZKTecoADMS.Api/Services/FaceAntiSpoofService.cs", "_lastInitError = ex.ToString();", "giữ trong bộ nhớ, không API nào trả ra"),
        ("ZKTecoADMS.Api/Services/FaceDetectorService.cs", "_lastInitError = ex.ToString();", "giữ trong bộ nhớ, không API nào trả ra"),
        ("ZKTecoADMS.Api/Services/OnnxFaceEmbeddingService.cs", "_lastInitError = ex.ToString();", "giữ trong bộ nhớ, không API nào trả ra"),
        ("ZKTecoADMS.Api/DependencyInjectionExtensions.cs", "ex.GetType().Name", "dòng in lúc khởi động máy chủ, chưa có nhật ký"),
        ("ZKTecoADMS.Application/Behaviours/LogRedactor.cs", "ex.GetType().Name", "chuỗi này chỉ đi vào nhật ký"),
        ("ZKTecoADMS.Infrastructure/Services/AnnouncementService.cs", "d.ErrorMessage = ex.Message", "cột tra lỗi gửi của AnnouncementDelivery, không API nào trả ra"),
        ("ZKTecoADMS.Infrastructure/Services/Channels/ChannelProviders.cs", "new ChannelSendResult(false, ex.Message)", "vào cột tra lỗi gửi của AnnouncementDelivery, không API nào trả ra"),
    ];

    static readonly Lazy<(List<Finding> Findings, int Blocks)> Source = new(ScanSource);

    static string SourceDir()
    {
        // Bài thử có thể chạy từ thư mục dựng nằm ngoài kho mã → lấy theo đường dẫn tệp nguồn lúc biên dịch.
        static string Here([System.Runtime.CompilerServices.CallerFilePath] string p = "") => p;
        return Path.GetFullPath(Path.Combine(Path.GetDirectoryName(Here())!, ".."));
    }

    static (List<Finding>, int) ScanSource()
    {
        var root = SourceDir();
        var findings = new List<Finding>();
        var blocks = 0;
        foreach (var path in Projects.SelectMany(p => Directory.EnumerateFiles(Path.Combine(root, p), "*.cs", SearchOption.AllDirectories)))
        {
            var file = Path.GetRelativePath(root, path).Replace('\\', '/');
            if (file.Contains("/obj/") || file.Contains("/bin/")) continue;
            blocks += CatchAllScanner.Scan(file, File.ReadAllText(path), findings);
        }
        return (findings, blocks);
    }

    static bool IsAllowed(Finding f) => Allowed.Any(a => a.File == f.File && f.Text.Contains(a.Code, StringComparison.Ordinal));

    [Fact]
    public void Khoi_bat_loi_chung_khong_dua_chu_cua_loi_goc_ra_ngoai()
    {
        // Quét nhầm thư mục thì danh sách lỗi cũng rỗng.
        Assert.InRange(Source.Value.Blocks, 500, int.MaxValue);
        var leaks = Source.Value.Findings.Where(f => !IsAllowed(f)).Select(f => $"{f.File}:{f.Line}  {f.Why}  →  {f.Text}").ToList();
        Assert.True(leaks.Count == 0,
            "Dùng UserErrorText.For(ex, \"câu nói việc chưa làm được và làm gì tiếp\") và ghi lỗi thật bằng logger.LogError(ex, …):\n"
            + string.Join("\n", leaks));
    }

    [Fact]
    public void Ngoai_le_khong_con_dung_thi_phai_bo()
    {
        var unused = Allowed.Where(a => !Source.Value.Findings.Any(f => f.File == a.File && f.Text.Contains(a.Code, StringComparison.Ordinal)));
        Assert.Empty(unused);
        Assert.All(Allowed, a => Assert.NotEmpty(a.Why));
    }

    [Theory]
    [InlineData("""return Fail(ex.Message);""")]
    [InlineData("""return Fail(ex.InnerException?.Message ?? ex.Message);""")]
    [InlineData("""return Fail($"Lỗi: {ex.Message}");""")]
    [InlineData("""return Fail($"{(ok ? "a" : $"b {ex.Message:x}")}");""")]
    [InlineData("""return Fail(@$"C:\{ex.Message}");""")]
    [InlineData("return Fail($$\"\"\"{ {{ex.Message}} }\"\"\");")]
    [InlineData("""logger.LogError(ex, "x"); var text = ex.ToString(); return Fail(text);""")]
    [InlineData("""logger.LogError(ex, "x"); return Fail(Describe(ex));""")]
    [InlineData("""return Fail(ex is AiApiException api ? api.Message : "Máy chủ bận");""")]
    [InlineData("""throw new InvalidOperationException(ex.Message, ex);""")]
    [InlineData("""return Fail(UserErrorText.For(ex, "Máy chủ chưa lưu được. Thử lại sau ít phút."));""")] // không ghi nhật ký
    [InlineData("""logger.LogError(ex, "x"); return Fail(UserErrorText.For(ex, "Save failed, please retry"));""")]
    [InlineData("""logger.LogError(ex, "x"); return Fail(UserErrorText.For(ex, "Lỗi máy chủ (Internal Server Error)"));""")]
    [InlineData("""logger.LogError(ex, "x"); return Fail(UserErrorText.For(ex, text));""")]
    public void May_quet_bat_duoc(string block)
    {
        Assert.NotEmpty(FindingsOf($"catch (Exception ex) {{ {block} }}"));
        Assert.NotEmpty(FindingsOf($"catch (System.Exception ex) when (ex is A {{ Quota: true }} or B)\n{{\n    {block}\n}}"));
    }

    [Theory]
    [InlineData("""_logger.LogError(ex, "x {Id}", id); return Fail(UserErrorText.For(ex, "Máy chủ chưa lưu được. Thử lại sau ít phút."));""")]
    [InlineData("""logger?.LogWarning(ex, "x: {Text}", Short(ex.Message)); errors.Add($"Hàng {i}: {UserErrorText.For(ex, "chưa lưu được dòng này")}");""")]
    [InlineData("""logger.LogError(ex, "x"); return Fail("ex.Message"); // ex.Message""")]
    [InlineData(""""logger.LogError(ex, "x"); /* ex.Message */ return Fail(@"ex ""ex.Message""" + '"' + "{ex.Message}");"""")]
    [InlineData("""logger.LogError(ex, "x"); return ex is TimeoutException or TaskCanceledException ? Fail("Máy chủ bận") : Fail("Chưa lưu được");""")]
    [InlineData("""logger.LogError(ex, "x"); throw new InvalidOperationException("Chưa lưu được", ex);""")]
    [InlineData("""logger.LogError(ex, "x"); throw;""")]
    public void May_quet_khong_bat_nham(string block) => Assert.Empty(FindingsOf($"catch (Exception ex) {{ {block} }}"));

    [Fact]
    public void May_quet_bo_qua_loi_co_kieu_rieng_nhung_xet_ham_doi_loi_thanh_chu()
    {
        Assert.Empty(FindingsOf("catch (InvalidOperationException ex) { return Fail(ex.Message); }"));
        Assert.NotEmpty(FindingsOf("static string TextOf(Exception ex) => ex switch { TimeoutException => \"Máy chủ bận\", _ => ex.Message };"));
        Assert.NotEmpty(FindingsOf("static string? TextOf(int i, Exception ex)\n{\n    return ex.InnerException.Message;\n}"));
        Assert.Empty(FindingsOf("static string TextOf(Exception ex) => IsBusy(ex) ? \"Máy chủ bận\" : \"Chưa lưu được\";"));
        Assert.Empty(FindingsOf("static bool IsBusy(Exception ex) => ex.Message.Contains(\"busy\");"));
    }

    static List<Finding> FindingsOf(string code)
    {
        var list = new List<Finding>();
        CatchAllScanner.Scan("x.cs", code, list);
        return list;
    }

    // ─── UserErrorText ───

    const string Fallback = "Máy chủ chưa lưu được. Thử lại sau ít phút.";

    static Exception Thrown(Action act) => Record.Exception(act) ?? throw new InvalidOperationException("không ném lỗi");

    [Fact]
    public void Cau_tieng_Viet_do_SBOX_nem_thi_giu_nguyen()
    {
        const string own = "Chi nhánh này không đủ tồn «Cà phê sữa»";
        Assert.Equal(own, UserErrorText.For(Thrown(() => throw new InvalidOperationException(own)), Fallback));
        // Thư viện bọc lại (EF, Task…) vẫn tìm ra câu bên trong.
        Assert.Equal(own, UserErrorText.For(
            Thrown(() => Task.Run(() => throw new InvalidOperationException(own)).Wait()), Fallback));
    }

    [Fact]
    public void Loi_cua_thu_vien_va_cau_tieng_Anh_thi_doi_thanh_cau_da_viet()
    {
        // .NET chép tên món tiếng Việt vào câu tiếng Anh: có dấu nhưng không phải câu của SBOX.
        var missing = Thrown(() => _ = new Dictionary<string, int>()["Cà phê sữa"]);
        Assert.Contains("Cà phê sữa", missing.Message);
        Assert.Equal(Fallback, UserErrorText.For(missing, Fallback));
        Assert.Equal(Fallback, UserErrorText.For(Thrown(() => _ = Array.Empty<int>().First()), Fallback));
        Assert.Equal(Fallback, UserErrorText.For(Thrown(() => throw new InvalidOperationException("Store not found")), Fallback));
        Assert.Equal(Fallback, UserErrorText.For(
            Thrown(() => throw new DbUpdateException("An error occurred while saving the entity changes.", missing)), Fallback));
    }

    [Fact]
    public void Cau_cua_hang_hoa_don_dien_tu_thi_giu_ca_khi_la_ma_loi()
    {
        var reply = Thrown(() => throw new InvalidOperationException("ERR:20 pattern not found"));
        Assert.Equal("ERR:20 pattern not found", UserErrorText.WithPartnerReply(reply, Fallback));
        Assert.Equal(Fallback, UserErrorText.For(reply, Fallback));
        Assert.Equal(Fallback, UserErrorText.WithPartnerReply(Thrown(() => throw new HttpRequestException("Connection refused")), Fallback));
        Assert.Equal(Fallback, UserErrorText.WithPartnerReply(Thrown(() => _ = Array.Empty<int>().First()), Fallback));
    }

    // ─── Một lượt gọi thật: cơ sở dữ liệu hỏng giữa chừng ───

    public class BrokenDatabase : DispatchProxy
    {
        protected override object? Invoke(MethodInfo? m, object?[]? args) => throw new DbUpdateException(
            "An error occurred while saving the entity changes. See the inner exception for details.");
    }

    sealed class LogOf<T> : ILogger<T>
    {
        public readonly List<Exception?> Errors = [];
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel level, EventId id, TState state, Exception? ex, Func<TState, Exception?, string> text) => Errors.Add(ex);
    }

    [Fact]
    public async Task Co_so_du_lieu_hong_thi_nguoi_dung_doc_cau_tieng_Viet_con_loi_that_vao_nhat_ky()
    {
        var log = new LogOf<CreateAllowanceHandler>();
        var handler = new CreateAllowanceHandler(
            DispatchProxy.Create<IRepository<Allowance>, BrokenDatabase>(), null!, null!, log);

        var result = await handler.Handle(new CreateAllowanceCommand(
            Guid.NewGuid(), "Xăng xe", null, null, AllowanceType.Fixed, 500_000, "VND", false, false, null, null, null, null), default);

        Assert.False(result.IsSuccess);
        Assert.Equal("Máy chủ chưa lưu được phụ cấp. Thử lại sau ít phút.", result.Message);
        Assert.IsType<DbUpdateException>(Assert.Single(log.Errors));
    }
}
