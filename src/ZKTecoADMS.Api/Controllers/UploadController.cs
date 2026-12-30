using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Enums;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.AspNetCore.Hosting;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Controller for file uploads and OCR processing
/// </summary>
[ApiController]
[Route("api/[controller]")]
public class UploadController : AuthenticatedControllerBase
{
    private readonly IFileStorageService _fileStorageService;
    private readonly CccdOcrService _ocrService;
    private readonly ZKTecoDbContext _dbContext;
    private readonly IWebHostEnvironment _env;
    private readonly ILogger<UploadController> _logger;

    public UploadController(
        IFileStorageService fileStorageService,
        CccdOcrService ocrService,
        ZKTecoDbContext dbContext,
        IWebHostEnvironment env,
        ILogger<UploadController> logger)
    {
        _fileStorageService = fileStorageService;
        _ocrService = ocrService;
        _dbContext = dbContext;
        _env = env;
        _logger = logger;
    }

    /// <summary>
    /// Thư mục con do client gửi (?folder=): chỉ nhận các đoạn chữ/số/-/_ — trước đây «../../..» ghi tệp ra
    /// ngoài wwwroot hoặc sang thư mục cửa hàng khác (stores/{mã khác}/...).
    /// </summary>
    private static string SafeSubfolder(string? subfolder)
    {
        var parts = (subfolder ?? "").Split('/', '\\', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var safe = parts.Where(p => p.Length <= 64 && p.All(ch => char.IsAsciiLetterOrDigit(ch) || ch == '-' || ch == '_')).ToList();
        if (safe.Count == 0 || safe.Count != parts.Length || safe.Count > 4) return "uploads";
        return string.Join('/', safe);
    }

    /// <summary>
    /// Lấy folder prefix theo store: stores/{storeCode}/
    /// </summary>
    private async Task<string> GetStoreFolderAsync(string subfolder)
    {
        subfolder = SafeSubfolder(subfolder);
        var storeId = CurrentStoreId;
        if (storeId.HasValue)
        {
            var storeCode = await _dbContext.Stores
                .Where(s => s.Id == storeId.Value)
                .Select(s => s.Code)
                .FirstOrDefaultAsync();

            if (!string.IsNullOrEmpty(storeCode))
            {
                return $"stores/{storeCode}/{subfolder}";
            }
        }
        return subfolder;
    }

    // Allowed MIME types mapped to extensions
    private static readonly Dictionary<string, string[]> AllowedMimeTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        { "image/jpeg", new[] { ".jpg", ".jpeg", ".jfif" } },
        { "image/png", new[] { ".png" } },
        { "image/gif", new[] { ".gif" } },
        { "image/webp", new[] { ".webp" } },
        { "image/bmp", new[] { ".bmp" } },
        { "image/tiff", new[] { ".tiff", ".tif" } },
        { "image/heic", new[] { ".heic" } },
        { "image/heif", new[] { ".heif" } },
        { "image/svg+xml", new[] { ".svg" } },
        { "image/avif", new[] { ".avif" } },
        { "image/x-icon", new[] { ".ico" } },
        { "application/pdf", new[] { ".pdf" } },
        // Video — chỉ dùng cho màn hình phụ (customer-display).
        { "video/mp4", new[] { ".mp4" } },
        { "video/webm", new[] { ".webm" } },
        { "video/quicktime", new[] { ".mov" } },
    };

    private static readonly HashSet<string> CustomerDisplayVideoExts = new(StringComparer.OrdinalIgnoreCase)
    {
        ".mp4", ".webm", ".mov",
    };

    /// <summary>
    /// Validate file magic bytes match declared extension
    /// </summary>
    private static bool ValidateMagicBytes(Stream stream, string extension)
    {
        if (stream.Length < 4) return false;

        var header = new byte[12];
        var originalPosition = stream.Position;
        stream.Position = 0;
        var bytesRead = stream.Read(header, 0, header.Length);
        stream.Position = originalPosition;

        if (bytesRead < 4) return false;

        return extension.ToLowerInvariant() switch
        {
            ".jpg" or ".jpeg" or ".jfif" => header[0] == 0xFF && header[1] == 0xD8 && header[2] == 0xFF,
            ".png" => header[0] == 0x89 && header[1] == 0x50 && header[2] == 0x4E && header[3] == 0x47,
            ".gif" => header[0] == 0x47 && header[1] == 0x49 && header[2] == 0x46,
            ".bmp" => header[0] == 0x42 && header[1] == 0x4D,
            ".webp" => bytesRead >= 12 && header[0] == 0x52 && header[1] == 0x49 && header[2] == 0x46 && header[3] == 0x46
                        && header[8] == 0x57 && header[9] == 0x45 && header[10] == 0x42 && header[11] == 0x50,
            ".tiff" or ".tif" => (header[0] == 0x49 && header[1] == 0x49 && header[2] == 0x2A && header[3] == 0x00)
                                 || (header[0] == 0x4D && header[1] == 0x4D && header[2] == 0x00 && header[3] == 0x2A),
            ".pdf" => header[0] == 0x25 && header[1] == 0x50 && header[2] == 0x44 && header[3] == 0x46,
            ".ico" => header[0] == 0x00 && header[1] == 0x00 && header[2] == 0x01 && header[3] == 0x00,
            ".avif" => bytesRead >= 12 && header[4] == 0x66 && header[5] == 0x74 && header[6] == 0x79 && header[7] == 0x70,
            // SVG, HEIC, HEIF - skip magic bytes check (text-based or complex container)
            ".svg" or ".heic" or ".heif" => true,
            // MP4/MOV: ....ftyp ; WebM: EBML
            ".mp4" or ".mov" => bytesRead >= 8
                && header[4] == 0x66 && header[5] == 0x74 && header[6] == 0x79 && header[7] == 0x70,
            ".webm" => header[0] == 0x1A && header[1] == 0x45 && header[2] == 0xDF && header[3] == 0xA3,
            _ => false,
        };
    }

    /// <summary>
    /// Upload a single file (image, document, etc.)
    /// </summary>
    [HttpPost("file")]
    [RequestSizeLimit(10_000_000)] // 10MB limit
    public async Task<IActionResult> UploadFile(
        IFormFile file,
        [FromQuery] string? folder = "uploads")
    {
        // Video chỉ qua endpoint customer-display-media (giới hạn dung lượng lớn hơn).
        var ext = Path.GetExtension(file?.FileName ?? "").ToLowerInvariant();
        if (CustomerDisplayVideoExts.Contains(ext))
        {
            return BadRequest(new
            {
                isSuccess = false,
                message = "Upload video qua mục Màn hình phụ → Upload video (không dùng API ảnh chung)."
            });
        }

        return await UploadStoreFileAsync(file, folder ?? "uploads", allowVideo: false, maxBytes: 10_000_000);
    }

    /// <summary>
    /// Upload ảnh/video trình chiếu màn hình phụ (tối đa 50MB — khớp nginx).
    /// </summary>
    [HttpPost("customer-display-media")]
    [RequestSizeLimit(50_000_000)]
    [RequestFormLimits(MultipartBodyLengthLimit = 50_000_000)]
    public Task<IActionResult> UploadCustomerDisplayMedia(IFormFile file)
        => UploadStoreFileAsync(file, "customer-display", allowVideo: true, maxBytes: 50_000_000);

    private async Task<IActionResult> UploadStoreFileAsync(
        IFormFile? file,
        string folder,
        bool allowVideo,
        long maxBytes)
    {
        if (file == null || file.Length == 0)
        {
            return BadRequest(new { isSuccess = false, message = "No file provided" });
        }

        if (file.Length > maxBytes)
        {
            return BadRequest(new
            {
                isSuccess = false,
                message = $"File quá lớn (tối đa {maxBytes / (1024 * 1024)}MB)."
            });
        }

        // Validate file extension
        var allowedExtensions = AllowedMimeTypes.Values.SelectMany(e => e).ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (!allowVideo)
        {
            foreach (var v in CustomerDisplayVideoExts)
                allowedExtensions.Remove(v);
        }

        var extension = Path.GetExtension(file.FileName).ToLowerInvariant();
        if (!allowedExtensions.Contains(extension))
        {
            return BadRequest(new
            {
                isSuccess = false,
                message = allowVideo
                    ? $"Định dạng {extension} không hỗ trợ. Ảnh JPG/PNG/WEBP hoặc video MP4/WebM."
                    : $"Định dạng {extension} không được hỗ trợ. Vui lòng chọn ảnh JPG, PNG, GIF, WEBP, BMP, TIFF, HEIC, SVG hoặc AVIF."
            });
        }

        // Validate MIME type matches extension
        if (!string.IsNullOrEmpty(file.ContentType) && AllowedMimeTypes.TryGetValue(file.ContentType, out var mimeExts))
        {
            if (!mimeExts.Contains(extension, StringComparer.OrdinalIgnoreCase))
            {
                return BadRequest(new { isSuccess = false, message = "Content-Type không khớp với định dạng file." });
            }
        }

        try
        {
            var storeFolder = await GetStoreFolderAsync(folder ?? "uploads");
            using var stream = file.OpenReadStream();

            // Validate magic bytes
            if (!ValidateMagicBytes(stream, extension))
            {
                return BadRequest(new { isSuccess = false, message = "Nội dung file không khớp với định dạng khai báo." });
            }

            stream.Position = 0;

            Stream uploadStream = stream;
            var uploadFileName = file.FileName;
            MemoryStream? optimizedHolder = null;
            long reportedSize = file.Length;
            var reportedContentType = file.ContentType;

            if (!allowVideo && ImageOptimizeHelper.IsRasterImageExtension(extension))
            {
                var (optimized, optName, didOpt) = await ImageOptimizeHelper.OptimizeAsync(
                    stream,
                    file.FileName,
                    ImageOptimizeHelper.PhotoMaxEdge,
                    ImageOptimizeHelper.PhotoJpegQuality);
                optimizedHolder = optimized;
                uploadStream = optimized;
                if (didOpt)
                {
                    uploadFileName = optName;
                    reportedSize = optimized.Length;
                    reportedContentType = "image/jpeg";
                }
            }

            try
            {
                var filePath = await _fileStorageService.UploadAsync(
                    uploadStream, uploadFileName, storeFolder);
                var fileUrl = _fileStorageService.GetFileUrl(filePath);

                return Ok(new
                {
                    isSuccess = true,
                    data = new
                    {
                        filePath,
                        fileUrl,
                        fileName = uploadFileName,
                        fileSize = reportedSize,
                        contentType = reportedContentType
                    }
                });
            }
            finally
            {
                if (optimizedHolder != null)
                    await optimizedHolder.DisposeAsync();
            }
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to upload file: {FileName}", file.FileName);
            return StatusCode(500, new { isSuccess = false, message = "Failed to upload file" });
        }
    }

    /// <summary>
    /// Upload employee profile photo
    /// </summary>
    [HttpPost("employee-photo")]
    [RequestSizeLimit(5_000_000)] // 5MB limit
    public async Task<IActionResult> UploadEmployeePhoto(IFormFile file)
    {
        return await UploadFile(file, "employees/photos");
    }

    /// <summary>
    /// Upload employee CCCD front image
    /// </summary>
    [HttpPost("cccd-front")]
    [RequestSizeLimit(5_000_000)] // 5MB limit
    public async Task<IActionResult> UploadCccdFront(IFormFile file)
    {
        return await UploadFile(file, "employees/cccd/front");
    }

    /// <summary>
    /// Upload employee CCCD back image
    /// </summary>
    [HttpPost("cccd-back")]
    [RequestSizeLimit(5_000_000)] // 5MB limit
    public async Task<IActionResult> UploadCccdBack(IFormFile file)
    {
        return await UploadFile(file, "employees/cccd/back");
    }

    /// <summary>
    /// Parse CCCD OCR text extracted from client-side
    /// Use this with mobile OCR (Google ML Kit, etc.)
    /// </summary>
    [HttpPost("parse-cccd-text")]
    public IActionResult ParseCccdText([FromBody] ParseCccdTextRequest request)
    {
        if (string.IsNullOrWhiteSpace(request.OcrText))
        {
            return BadRequest(new { isSuccess = false, message = "OCR text is required" });
        }

        try
        {
            var result = _ocrService.ParseCccdText(request.OcrText);
            
            return Ok(new
            {
                isSuccess = result.IsSuccess,
                message = result.ErrorMessage,
                data = new
                {
                    idNumber = result.IdNumber,
                    fullName = result.FullName,
                    dateOfBirth = result.DateOfBirth,
                    gender = result.Gender,
                    nationality = result.Nationality,
                    placeOfOrigin = result.PlaceOfOrigin,
                    placeOfResidence = result.PlaceOfResidence,
                    issueDate = result.IssueDate,
                    expiryDate = result.ExpiryDate,
                    issuePlace = result.IssuePlace
                }
            });
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to parse CCCD text");
            return StatusCode(500, new { isSuccess = false, message = "Failed to parse CCCD" });
        }
    }

    /// <summary>
    /// Upload multiple files at once
    /// </summary>
    [HttpPost("files")]
    [RequestSizeLimit(50_000_000)] // 50MB total limit
    public async Task<IActionResult> UploadFiles(
        List<IFormFile> files,
        [FromQuery] string? folder = "uploads")
    {
        if (files == null || files.Count == 0)
        {
            return BadRequest(new { isSuccess = false, message = "No files provided" });
        }

        var results = new List<object>();
        var errors = new List<string>();

        var allowedExts = AllowedMimeTypes.Values.SelectMany(e => e).ToHashSet(StringComparer.OrdinalIgnoreCase);

        foreach (var file in files)
        {
            try
            {
                var ext = Path.GetExtension(file.FileName).ToLowerInvariant();
                if (!allowedExts.Contains(ext))
                {
                    errors.Add($"{file.FileName}: Định dạng {ext} không được hỗ trợ.");
                    continue;
                }

                var storeFolder = await GetStoreFolderAsync(folder ?? "uploads");
                using var stream = file.OpenReadStream();

                if (!ValidateMagicBytes(stream, ext))
                {
                    errors.Add($"{file.FileName}: Nội dung file không khớp với định dạng khai báo.");
                    continue;
                }

                stream.Position = 0;
                var filePath = await _fileStorageService.UploadAsync(stream, file.FileName, storeFolder);
                var fileUrl = _fileStorageService.GetFileUrl(filePath);

                results.Add(new
                {
                    filePath,
                    fileUrl,
                    fileName = file.FileName,
                    fileSize = file.Length
                });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Failed to upload file: {FileName}", file.FileName);
                errors.Add($"{file.FileName}: {UserErrorText.For(ex, "máy chủ chưa lưu được tệp này. Thử lại sau ít phút.")}");
            }
        }

        return Ok(new
        {
            isSuccess = errors.Count == 0,
            data = results,
            errors = errors.Count > 0 ? errors : null
        });
    }

    /// <summary>
    /// Phục vụ file wwwroot (stores/uploads) qua API — nginx production không expose /stores trực tiếp.
    /// </summary>
    [HttpGet("serve")]
    [Authorize]
    public async Task<IActionResult> ServeFile([FromQuery] string path)
    {
        // Tệp của cửa hàng khác (ảnh CCCD, hồ sơ NV, ảnh công việc...) → chặn; riêng ảnh hàng hóa vốn công khai thì cho đọc.
        var normalized = (path ?? "").Trim().Replace('\\', '/').TrimStart('/');
        if (!await CanReadAsync(normalized))
            return StatusCode(StatusCodes.Status403Forbidden,
                new { isSuccess = false, message = "File thuộc cửa hàng khác" });
        var result = ServeWwwrootFile(path, publicOnly: false);
        // Mỗi lần tải lên là một tên GUID mới → nội dung một đường dẫn không bao giờ đổi: máy người dùng giữ 30 ngày.
        // Luôn «private» (trước đây «public») và chỉ khi có tệp (trước đây lỗi 403 / 404 cũng bị giữ 1 giờ).
        if (result is PhysicalFileResult)
            Response.Headers.CacheControl = StoreFilePath.IsIdCard("/" + normalized)
                ? "private, max-age=3600"
                : "private, max-age=2592000, immutable";
        return result;
    }

    /// <summary>
    /// Link tạm (1 giờ, có chữ ký) để mở tệp ngoài app: trình duyệt và phần mềm đọc PDF không gửi kèm đăng nhập được.
    /// Nhận đường dẫn hoặc URL đầy đủ đang lưu trong dữ liệu.
    /// </summary>
    [HttpGet("link")]
    [Authorize]
    public async Task<IActionResult> OpenLink([FromQuery] string path, [FromServices] StoreFileSigner signer)
    {
        Response.Headers.CacheControl = "no-store";
        if (StoreFilePath.Relative(path) is not { } relative || !IsServedRoot(relative))
            return BadRequest(new { isSuccess = false, message = "Đường dẫn không hợp lệ" });
        if (!await CanReadAsync(relative))
            return StatusCode(StatusCodes.Status403Forbidden,
                new { isSuccess = false, message = "File thuộc cửa hàng khác" });
        return Ok(new { isSuccess = true, data = new { url = signer.Url(relative, StoreFileSigner.OpenLife) } });
    }

    /// <summary>Mở tệp bằng link tạm có chữ ký (không cần đăng nhập).</summary>
    [HttpGet("signed")]
    [AllowAnonymous]
    public IActionResult SignedFile([FromQuery] string? path, [FromQuery] long exp, [FromQuery] string? sig,
        [FromServices] StoreFileSigner signer)
    {
        if (!signer.Verify(path, exp, sig))
            return NotFound(new { isSuccess = false, message = "Link đã hết hạn, vui lòng mở lại từ phần mềm" });
        var result = ServeWwwrootFile(path, publicOnly: false);
        if (result is PhysicalFileResult) Response.Headers.CacheControl = "private, max-age=3600";
        return result;
    }

    /// <summary>Người đang đăng nhập được đọc tệp này: tệp công khai, hoặc tệp của cửa hàng mình.</summary>
    private async Task<bool> CanReadAsync(string normalized)
    {
        if (!StoreFilePath.IsPrivate(normalized) && !StoreFilePath.IsIdCard("/" + normalized)) return true;
        // Tệp cũ uploads/{thư mục}/… không ghi của cửa hàng nào: chỉ cần đăng nhập (tên tệp là GUID, không dò được).
        return StoreFilePath.StoreSegment(normalized) is not { } segment
               || await IsOwnStoreSegmentAsync(segment, allowSystemRoles: true);
    }

    private static bool IsServedRoot(string normalized) =>
        normalized.StartsWith("stores/", StringComparison.OrdinalIgnoreCase)
        || normalized.StartsWith("uploads/", StringComparison.OrdinalIgnoreCase)
        || normalized.StartsWith("catalog/", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Đường dẫn nằm trong stores/{mã cửa hàng của người gọi}/. SuperAdmin luôn được;
    /// Đại lý (quản lý nhiều cửa hàng) được đọc khi <paramref name="allowSystemRoles"/>.
    /// </summary>
    private async Task<bool> IsOwnStorePathAsync(string normalized, bool allowSystemRoles)
    {
        var role = CurrentUserRole;
        if (role.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase))
            return true;
        // stores/{mã}/… → mã cửa hàng trong đường dẫn.
        var rest = normalized.Length > 7 ? normalized[7..] : "";
        var slash = rest.IndexOf('/');
        var code = slash > 0 ? rest[..slash] : "";
        return await IsOwnStoreSegmentAsync(code, allowSystemRoles);
    }

    /// <summary>Mã / Id trong đường dẫn là của cửa hàng người gọi, kể cả mã cũ (tệp có trước khi đổi mã nằm ở thư mục mã cũ).</summary>
    private async Task<bool> IsOwnStoreSegmentAsync(string segment, bool allowSystemRoles)
    {
        var role = CurrentUserRole;
        if (role.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase))
            return true;
        if (string.IsNullOrEmpty(segment)) return false;
        if (allowSystemRoles && role.Equals(nameof(Roles.Agent), StringComparison.OrdinalIgnoreCase))
        {
            // Đại lý chỉ đọc tệp của cửa hàng mình phụ trách (trước đây đọc được ảnh CCCD của MỌI cửa hàng).
            var me = CurrentUserId;
            var stores = await _dbContext.Stores.AsNoTracking()
                .Where(s => s.AgentId != null && _dbContext.Agents.Any(a => a.Id == s.AgentId && a.UserId == me))
                .Select(s => new { s.Id, s.Code, s.PreviousCodes }).ToListAsync();
            return stores.Any(s => StoreFileOwner.Segments(s.Id, s.Code, s.PreviousCodes).Contains(segment));
        }
        // So theo «stores/{mã}/» của cửa hàng đang đăng nhập — trước đây so với «stores/{mã}/uploads» nên ảnh nhân
        // viên / CCCD lưu ở stores/{mã}/employees/… bị chính cửa hàng đó nhận 403.
        var storeId = CurrentStoreId;
        if (!storeId.HasValue) return false;
        return (await StoreFileOwner.SegmentsAsync(_dbContext, storeId.Value)).Contains(segment);
    }

    /// <summary>
    /// Media màn hình phụ (không login): chỉ customer-display + ảnh sản phẩm POS.
    /// </summary>
    [HttpGet("public-serve")]
    [AllowAnonymous]
    [ResponseCache(Duration = 3600)]
    public IActionResult PublicServeFile([FromQuery] string path)
        => ServeWwwrootFile(path, publicOnly: true);

    private IActionResult ServeWwwrootFile(string? path, bool publicOnly)
    {
        if (string.IsNullOrWhiteSpace(path))
            return BadRequest(new { isSuccess = false, message = "Thiếu đường dẫn file" });

        var normalized = path.Trim().Replace('\\', '/').TrimStart('/');
        if (normalized.Contains("..", StringComparison.Ordinal))
            return BadRequest(new { isSuccess = false, message = "Đường dẫn không hợp lệ" });

        if (!normalized.StartsWith("stores/", StringComparison.OrdinalIgnoreCase)
            && !normalized.StartsWith("uploads/", StringComparison.OrdinalIgnoreCase)
            && !normalized.StartsWith("catalog/", StringComparison.OrdinalIgnoreCase))
            return BadRequest(new { isSuccess = false, message = "Chỉ cho phép stores/, uploads/ hoặc catalog/" });

        if (publicOnly && !IsPublicDisplayPath(normalized))
            return Unauthorized(new { isSuccess = false, message = "File không thuộc media màn hình phụ" });

        var fullPath = Path.GetFullPath(
            Path.Combine(_env.ContentRootPath, "wwwroot", normalized.Replace('/', Path.DirectorySeparatorChar)));
        var wwwroot = Path.GetFullPath(Path.Combine(_env.ContentRootPath, "wwwroot"));
        if (!fullPath.StartsWith(wwwroot, StringComparison.OrdinalIgnoreCase))
            return BadRequest(new { isSuccess = false, message = "Đường dẫn không hợp lệ" });

        if (!System.IO.File.Exists(fullPath))
        {
            // Legacy POS uploads: stores/{code}/uploads/pos-products/... on disk at {code}/uploads/pos-products/...
            if (normalized.StartsWith("stores/", StringComparison.OrdinalIgnoreCase))
            {
                var parts = normalized.Split('/', StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length >= 4
                    && string.Equals(parts[2], "uploads", StringComparison.OrdinalIgnoreCase)
                    && string.Equals(parts[3], "pos-products", StringComparison.OrdinalIgnoreCase))
                {
                    var legacyRelative = string.Join('/',
                        parts.Skip(1)); // {code}/uploads/pos-products/file.jpg
                    var legacyFull = Path.GetFullPath(
                        Path.Combine(_env.ContentRootPath, "wwwroot",
                            legacyRelative.Replace('/', Path.DirectorySeparatorChar)));
                    if (legacyFull.StartsWith(wwwroot, StringComparison.OrdinalIgnoreCase)
                        && System.IO.File.Exists(legacyFull))
                        fullPath = legacyFull;
                }
            }
            else if (normalized.Contains("uploads/pos-products", StringComparison.OrdinalIgnoreCase))
            {
                var legacyFull = Path.GetFullPath(
                    Path.Combine(_env.ContentRootPath, "wwwroot",
                        normalized.Replace('/', Path.DirectorySeparatorChar)));
                if (legacyFull.StartsWith(wwwroot, StringComparison.OrdinalIgnoreCase)
                    && System.IO.File.Exists(legacyFull))
                    fullPath = legacyFull;
                else if (!normalized.StartsWith("stores/", StringComparison.OrdinalIgnoreCase))
                {
                    // {code}/uploads/pos-products/... without stores/ prefix
                    var withStores = Path.GetFullPath(
                        Path.Combine(_env.ContentRootPath, "wwwroot", "stores",
                            normalized.Replace('/', Path.DirectorySeparatorChar)));
                    if (withStores.StartsWith(wwwroot, StringComparison.OrdinalIgnoreCase)
                        && System.IO.File.Exists(withStores))
                        fullPath = withStores;
                }
            }
        }

        if (!System.IO.File.Exists(fullPath))
            return NotFound(new { isSuccess = false, message = "Không tìm thấy file" });

        var ext = Path.GetExtension(fullPath).ToLowerInvariant();
        var contentType = ext switch
        {
            ".jpg" or ".jpeg" or ".jfif" => "image/jpeg",
            ".png" => "image/png",
            ".webp" => "image/webp",
            ".gif" => "image/gif",
            ".bmp" => "image/bmp",
            ".mp4" => "video/mp4",
            ".webm" => "video/webm",
            ".mov" => "video/quicktime",
            ".pdf" => "application/pdf",
            _ => "application/octet-stream",
        };

        return PhysicalFile(fullPath, contentType, enableRangeProcessing: true);
    }

    private static bool IsPublicDisplayPath(string normalized)
    {
        var n = normalized.Replace('\\', '/').ToLowerInvariant();
        return n.Contains("/customer-display/", StringComparison.Ordinal)
               || n.StartsWith("uploads/customer-display/", StringComparison.Ordinal)
               || n.Contains("/qr-order/", StringComparison.Ordinal)
               || n.Contains("uploads/qr-order", StringComparison.Ordinal)
               || n.Contains("/pos-products/", StringComparison.Ordinal)
               || n.Contains("uploads/pos-products", StringComparison.Ordinal)
               || n.StartsWith("catalog/pos-samples", StringComparison.Ordinal);
    }

    /// <summary>
    /// Delete a file by path
    /// </summary>
    [HttpDelete("file")]
    public async Task<IActionResult> DeleteFile([FromQuery] string filePath)
    {
        if (string.IsNullOrWhiteSpace(filePath))
        {
            return BadRequest(new { isSuccess = false, message = "File path is required" });
        }
        // Chỉ quản lý: thư mục cửa hàng chứa CCCD, hợp đồng, ảnh bằng chứng chấm công của mọi nhân viên — trước đây
        // tài khoản nhân viên nào cũng xóa được (app không dùng API này).
        if (!IsManager)
            return StatusCode(StatusCodes.Status403Forbidden,
                new { isSuccess = false, message = "Chỉ quản lý được xóa file" });

        // Chỉ xóa file trong thư mục cửa hàng mình (stores/{mã}/...), không cho "../".
        var normalized = filePath.Trim().Replace('\\', '/').TrimStart('/');
        if (normalized.Contains("..", StringComparison.Ordinal)
            || !await IsOwnStorePathAsync(normalized, allowSystemRoles: false))
            return StatusCode(StatusCodes.Status403Forbidden,
                new { isSuccess = false, message = "Chỉ được xóa file của cửa hàng mình" });

        try
        {
            var success = await _fileStorageService.DeleteAsync(normalized);
            return Ok(new { isSuccess = success });
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to delete file: {FilePath}", filePath);
            return StatusCode(500, new { isSuccess = false, message = "Failed to delete file" });
        }
    }
}

public class ParseCccdTextRequest
{
    public string OcrText { get; set; } = string.Empty;
}
