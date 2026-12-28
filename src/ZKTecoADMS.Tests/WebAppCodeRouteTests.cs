using System.Text.RegularExpressions;
using Xunit;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Mã ứng dụng web nằm ở thư mục riêng của từng bản. Nginx ngoài cùng của hai máy chủ có luật riêng cho một số đường dẫn
/// (/v/… là link ngắn của mã QR, do API trả lời); thư mục mã trùng luật đó thì mở app ra trang trắng mà gọi thẳng vào
/// container vẫn thấy tốt.
/// </summary>
public class WebAppCodeRouteTests
{
    static readonly string Root = FindRoot();

    static string FindRoot()
    {
        // Bài thử có thể chạy từ thư mục dựng nằm ngoài kho mã → lấy theo đường dẫn tệp nguồn lúc biên dịch.
        static string Here([System.Runtime.CompilerServices.CallerFilePath] string p = "") => p;
        return Path.GetFullPath(Path.Combine(Path.GetDirectoryName(Here())!, "..", ".."));
    }

    static string Read(string rel) => File.ReadAllText(Path.Combine(Root, rel));

    static string CodeDir() =>
        Regex.Match(Read("scripts/patch-flutter-web-build.ps1"), @"\$codeDir = ""([^""]+)""").Groups[1].Value;

    [Theory]
    [InlineData("scripts/nginx-sboxpos.com.conf")]
    [InlineData("scripts/nginx-sboxhrm.com.conf")]
    public void App_code_is_served_by_the_web_container_not_by_a_special_route(string conf)
    {
        var url = $"/{CodeDir()}/1798445687/main.dart.js";
        var rules = Regex.Matches(Read(conf), @"location\s+(=|\^~|~\*|~)?\s*(\S+)\s*\{").Select(m => (Kind: m.Groups[1].Value, Path: m.Groups[2].Value));
        var hit = rules.Where(r => r.Path != "/" && r.Kind switch
        {
            "=" => url == r.Path,
            "~" => Regex.IsMatch(url, r.Path),
            "~*" => Regex.IsMatch(url, r.Path, RegexOptions.IgnoreCase),
            _ => url.StartsWith(r.Path, StringComparison.Ordinal),
        }).Select(r => r.Path);
        Assert.Empty(hit);
    }

    [Fact]
    public void Build_deploy_and_container_agree_on_the_app_code_folder()
    {
        var dir = CodeDir();
        Assert.NotEmpty(dir);
        Assert.Contains($"location ~ ^/{dir}/ {{", Read("flutter_client/nginx.conf"));
        Assert.Contains($"\nCODE={dir}\n", Read("scripts/_deploy_flutter_web_only.sh").Replace("\r\n", "\n"));
    }
}
