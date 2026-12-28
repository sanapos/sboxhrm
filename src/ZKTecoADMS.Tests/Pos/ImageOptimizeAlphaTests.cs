using SixLabors.ImageSharp;
using SixLabors.ImageSharp.PixelFormats;
using Xunit;
using ZKTecoADMS.Api.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Ảnh tách nền (PNG trong suốt) lưu thành JPEG phải có nền trắng, không lộ màu rác thành sọc.</summary>
public class ImageOptimizeAlphaTests
{
    [Theory]
    [InlineData(400)]
    [InlineData(1600)]
    public void Transparent_png_is_flattened_on_white(int size)
    {
        using var src = new Image<Rgba32>(size, size);
        for (var y = 0; y < size; y++)
            for (var x = 0; x < size; x++)
            {
                var inside = x > size * .4 && x < size * .6 && y > size * .4 && y < size * .6;
                src[x, y] = inside
                    ? new Rgba32(220, 20, 20, 255)
                    : new Rgba32((byte)(x * 37 + y * 91), (byte)(y * 53), (byte)(x * 71), 0);
            }
        using var ms = new MemoryStream();
        src.SaveAsPng(ms);

        var (stream, name, optimized) = ImageOptimizeHelper.Optimize(ms.ToArray(), "mon.png");
        Assert.True(optimized);
        Assert.EndsWith(".jpg", name);
        using var o = Image.Load<Rgba32>(stream);
        foreach (var (x, y) in new[] { (5, 5), (o.Width - 6, 5), (o.Width / 4, o.Height / 2), (5, o.Height - 6) })
        {
            var p = o[x, y];
            Assert.True(p.R > 235 && p.G > 235 && p.B > 235, $"({x},{y}) = {p}");
        }
        var mid = o[o.Width / 2, o.Height / 2];
        Assert.True(mid.R > 180 && mid.G < 70 && mid.B < 70, mid.ToString());
    }

    /// <summary>ImageSharp 3.1.12 có lỗ hổng ở phần đọc TIFF: tệp TIFF (kể cả đổi đuôi .jpg) không được giải mã.</summary>
    [Fact]
    public void Chi_doc_dinh_dang_dang_dung_khong_doc_tiff()
    {
        using var src = new Image<Rgba32>(64, 48, new Rgba32(200, 30, 30, 255));
        byte[] Save(Action<MemoryStream> write)
        {
            using var ms = new MemoryStream();
            write(ms);
            return ms.ToArray();
        }
        foreach (var bytes in new[]
                 {
                     Save(m => src.SaveAsJpeg(m)), Save(m => src.SaveAsPng(m)), Save(m => src.SaveAsWebp(m)),
                     Save(m => src.SaveAsGif(m)), Save(m => src.SaveAsBmp(m)),
                 })
        {
            using var read = Image.Load<Rgba32>(SafeImage.Options, bytes);
            Assert.Equal((64, 48), (read.Width, read.Height));
        }

        var tiff = Save(m => src.SaveAsTiff(m));
        Assert.Throws<UnknownImageFormatException>(() => Image.Load(SafeImage.Options, tiff));
        Assert.Throws<UnknownImageFormatException>(() => Image.Identify(SafeImage.Options, tiff));
        var (stream, _, optimized) = ImageOptimizeHelper.Optimize(tiff, "anh.jpg");
        Assert.False(optimized);
        Assert.Equal(tiff, stream.ToArray());
    }
}
