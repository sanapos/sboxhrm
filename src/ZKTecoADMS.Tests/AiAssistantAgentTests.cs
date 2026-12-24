using System.Text.Json.Nodes;
using Xunit;
using ZKTecoADMS.Api.Middlewares;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.DTOs.Permissions;

namespace ZKTecoADMS.Tests;

/// <summary>Trợ lý ảo phân tích: danh mục báo cáo, lọc quyền, thu gọn số liệu.</summary>
public class AiAssistantAgentTests
{
    static Dictionary<string, ModulePermissionDto> Perms(params string[] viewable) =>
        viewable.ToDictionary(m => m, m => new ModulePermissionDto { Module = m, CanView = true });

    [Fact]
    public void Bao_cao_POS_tro_dung_chuc_nang_goi_cua_API()
    {
        // Lọc theo gói ở trợ lý phải khớp chức năng middleware kiểm khi gọi API thật.
        foreach (var r in AiAssistantReportCatalog.All.Where(r => r.Line == "pos"))
        {
            var module = StorePackageModuleMiddleware.ResolveModule(r.Path);
            Assert.True(module != null && r.Modules.Contains(module), $"{r.Id}: {r.Path} → {module}");
        }
    }

    [Fact]
    public void Thu_ngan_khong_thay_bao_cao_loi_nhuan_va_luong()
    {
        var cashier = AiAssistantReportCatalog.Allowed(Perms("PosSell", "PosSalesReport", "PosReportEndOfDay"), false, null)
            .Select(r => r.Id).ToList();
        Assert.Contains("pos_overview", cashier);
        Assert.Contains("pos_staff_sales", cashier);
        Assert.DoesNotContain("pos_profit_products", cashier);
        Assert.DoesNotContain("hr_payroll", cashier);

        // Gói không có chức năng → không hiện dù vai trò toàn quyền.
        var owner = AiAssistantReportCatalog.Allowed(Perms(), true, ["PosSell", "PosSalesReport"]).Select(r => r.Id).ToList();
        Assert.Contains("pos_sales", owner);
        Assert.DoesNotContain("hr_attendance_monthly", owner);
    }

    [Fact]
    public void Tham_so_chung_doi_dung_ten_tham_so_API()
    {
        var late = AiAssistantReportCatalog.Find("hr_late_early")!;
        var q = AiAssistantReportCatalog.BuildQuery(late, new Dictionary<string, string>
        {
            ["from"] = "2026-10-01", ["to"] = "2026-10-05", ["limit"] = "5", ["report"] = "hr_late_early",
        });
        Assert.Equal("?startDate=2026-10-01&endDate=2026-10-05", q);

        var stock = AiAssistantReportCatalog.Find("pos_stock_products")!;
        Assert.Equal("?filter=BelowMin&pageSize=50",
            AiAssistantReportCatalog.BuildQuery(stock, new Dictionary<string, string> { ["mode"] = "BelowMin" }));
    }

    [Fact]
    public void Thu_gon_so_lieu_cat_mang_dai_va_bo_id()
    {
        var rows = new JsonArray();
        for (var i = 0; i < 300; i++)
            rows.Add(new JsonObject { ["productId"] = Guid.NewGuid().ToString(), ["name"] = $"Món {i}", ["revenue"] = i * 1000, ["note"] = null });
        var data = new JsonObject { ["totalRevenue"] = 123, ["items"] = rows };

        var c = AiAssistantAgent.Compact(data, maxChars: 3000)!;
        Assert.True(c.ToJsonString().Length <= 3000);
        Assert.Equal(123, (int)c["totalRevenue"]!);
        var items = c["items"]!.AsArray();
        Assert.Contains("còn", items[^1]!.ToString());
        Assert.Null(items[0]!["productId"]);
        Assert.Equal("Món 0", (string)items[0]!["name"]!);
    }

    [Theory]
    [InlineData("gemini-flash-latest", "gemini-flash-latest")]
    [InlineData("gemini-flash-lite-latest", "gemini-flash-lite-latest")]
    [InlineData("gemini-2.5-flash", "gemini-flash-latest")]
    [InlineData("gemini-pro-latest", "gemini-flash-latest")]
    [InlineData(null, "gemini-flash-latest")]
    public void Model_cu_tu_ve_Flash_moi_nhat(string? saved, string expected) =>
        Assert.Equal(expected, GeminiModels.Normalize(saved));

    [Fact]
    public void Doi_markdown_thanh_chu_thuong()
    {
        var md = "### 1. Tổng quan\n* **Doanh thu:** 7.043.408đ\n  - Tiền mặt\n---\n\n\n**Gợi ý**";
        Assert.Equal("1. Tổng quan\n• Doanh thu: 7.043.408đ\n  • Tiền mặt\n\nGợi ý",
            AiAssistantAgent.PlainText(md).Replace("\r", ""));
    }

    [Fact]
    public void Dien_giai_luong_can_quyen_bang_luong_va_khop_goi()
    {
        foreach (var id in new[] { "hr_salary_explain", "hr_salary_setup", "hr_salary_check" })
        {
            var r = AiAssistantReportCatalog.Find(id)!;
            Assert.True(r.Rich);
            // Gói không có chức năng «Payroll» thì middleware chặn API — trợ lý phải lọc cùng chức năng đó.
            Assert.Equal("Payroll", StorePackageModuleMiddleware.ResolveModule(r.Path));
            Assert.Contains("Payroll", r.Modules);
        }
        var cashier = AiAssistantReportCatalog.Allowed(Perms("PosSell", "PosSalesReport"), false, null).Select(r => r.Id).ToList();
        Assert.DoesNotContain("hr_salary_explain", cashier);
        Assert.DoesNotContain("hr_salary_setup", cashier);
        Assert.DoesNotContain("hr_salary_check", cashier);

        var explain = AiAssistantReportCatalog.Find("hr_salary_explain")!;
        Assert.Equal("?employee=L%C3%AA%20B%E1%BA%A3o%20Ng%E1%BB%8Dc&year=2026&month=10",
            AiAssistantReportCatalog.BuildQuery(explain, new Dictionary<string, string>
            {
                ["search"] = "Lê Bảo Ngọc", ["year"] = "2026", ["month"] = "10", ["report"] = "hr_salary_explain",
            }));
    }

    [Fact]
    public void Dien_giai_luong_giu_nguyen_cau_dai()
    {
        var note = new string('x', 400);
        var data = new JsonObject { ["steps"] = new JsonArray(new JsonObject { ["formula"] = note }) };
        Assert.EndsWith("…", (string)AiAssistantAgent.Compact(data)!["steps"]![0]!["formula"]!);
        Assert.Equal(note, (string)AiAssistantAgent.Compact(data, 20000, 700)!["steps"]![0]!["formula"]!);
    }

    [Theory]
    [InlineData("Lương tháng 10 của Lý Thanh Mai tính thế nào?", true)]
    [InlineData("Sao tháng này em bị trừ 300 nghìn?", true)]
    [InlineData("Hồ sơ lương Nhân viên VP áp cho những ai", true)]
    [InlineData("Doanh thu tháng này so với tháng trước thế nào?", true)]
    [InlineData("phân tích tình hình đi trễ của nhân viên", true)]
    [InlineData("Món nào bán chậm nhất tuần này", true)]
    [InlineData("Tôi còn bao nhiêu ngày phép", false)]
    [InlineData("hôm nay tôi chấm công chưa", false)]
    public void Nhan_dang_cau_hoi_phan_tich(string q, bool expected) =>
        Assert.Equal(expected, AiAssistantAgent.LooksAnalytical(q));
}
