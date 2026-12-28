using SixLabors.ImageSharp;
using SixLabors.ImageSharp.Formats;
using SixLabors.ImageSharp.Formats.Bmp;
using SixLabors.ImageSharp.Formats.Gif;
using SixLabors.ImageSharp.Formats.Jpeg;
using SixLabors.ImageSharp.Formats.Png;
using SixLabors.ImageSharp.Formats.Webp;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cách đọc ảnh do người dùng gửi lên: chỉ các định dạng SBOX dùng.
/// <para>ImageSharp 3.1.12 có lỗ hổng ở phần đọc TIFF (GHSA-v76p, wmxv, j3p4, jjfr, j9gm — một tệp nhỏ làm sập hoặc treo máy
/// chủ) và đọc hồ sơ màu ICC (GHSA-gwg2 — mã của ta không đọc hồ sơ màu). Bản vá 3.2.x đòi khóa giấy phép mới biên dịch được bản
/// Release, nên bỏ hẳn TIFF: mọi chỗ mở ảnh phải truyền <see cref="Options"/>, không gọi Image.Load(bytes) trần.</para>
/// </summary>
internal static class SafeImage
{
    public static readonly DecoderOptions Options = new()
    {
        Configuration = new Configuration(
            new JpegConfigurationModule(), new PngConfigurationModule(), new WebpConfigurationModule(),
            new GifConfigurationModule(), new BmpConfigurationModule()),
    };
}
