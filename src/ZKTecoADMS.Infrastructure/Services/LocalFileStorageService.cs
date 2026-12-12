using Microsoft.AspNetCore.Hosting;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Interfaces;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Local file storage service that saves files to wwwroot/uploads
/// </summary>
public class LocalFileStorageService : IFileStorageService
{
    private readonly IWebHostEnvironment _environment;
    private readonly ILogger<LocalFileStorageService> _logger;
    private readonly string _baseUrl;

    public LocalFileStorageService(
        IWebHostEnvironment environment,
        ILogger<LocalFileStorageService> logger,
        Microsoft.AspNetCore.Http.IHttpContextAccessor httpContextAccessor)
    {
        _environment = environment;
        _logger = logger;
        
        var request = httpContextAccessor.HttpContext?.Request;
        if (request != null)
        {
            // Respect reverse proxy headers so HTTPS URLs aren't downgraded to HTTP.
            var forwardedProto = request.Headers["X-Forwarded-Proto"].FirstOrDefault();
            var scheme = !string.IsNullOrWhiteSpace(forwardedProto) ? forwardedProto : request.Scheme;
            var forwardedHost = request.Headers["X-Forwarded-Host"].FirstOrDefault();
            var host = !string.IsNullOrWhiteSpace(forwardedHost) ? forwardedHost : request.Host.ToString();
            _baseUrl = $"{scheme}://{host}";
        }
        else
        {
            _baseUrl = "http://localhost:7070";
        }
    }

    public async Task<string> UploadAsync(Stream fileStream, string fileName, string folder = "uploads")
    {
        try
        {
            // Create uploads directory if not exists
            var uploadsPath = Path.Combine(_environment.ContentRootPath, "wwwroot", folder);
            if (!Directory.Exists(uploadsPath))
            {
                Directory.CreateDirectory(uploadsPath);
            }

            // Generate unique filename
            var extension = Path.GetExtension(fileName);
            var uniqueFileName = $"{Guid.NewGuid()}{extension}";
            var filePath = Path.Combine(uploadsPath, uniqueFileName);

            // Save file
            using (var fileStreamOutput = new FileStream(filePath, FileMode.Create))
            {
                await fileStream.CopyToAsync(fileStreamOutput);
            }

            // Return relative path
            var relativePath = $"/{folder}/{uniqueFileName}";
            _logger.LogInformation("File uploaded successfully: {FilePath}", relativePath);
            
            return relativePath;
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to upload file: {FileName}", fileName);
            throw;
        }
    }

    public async Task<bool> DeleteAsync(string filePath)
    {
        try
        {
            if (string.IsNullOrEmpty(filePath))
                return false;

            // Remove leading slash
            var relativePath = filePath.TrimStart('/');
            var root = Path.GetFullPath(Path.Combine(_environment.ContentRootPath, "wwwroot"));
            var fullPath = Path.GetFullPath(Path.Combine(root, relativePath));
            // Không cho «../» thoát khỏi wwwroot (từng xóa được appsettings qua ImageUrl hàng hóa).
            if (!fullPath.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            {
                _logger.LogWarning("Refused to delete file outside wwwroot: {FilePath}", filePath);
                return false;
            }

            if (File.Exists(fullPath))
            {
                File.Delete(fullPath);
                _logger.LogInformation("File deleted: {FilePath}", filePath);
                return true;
            }

            return false;
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to delete file: {FilePath}", filePath);
            return false;
        }
    }

    public string GetFileUrl(string filePath)
    {
        if (string.IsNullOrEmpty(filePath))
            return string.Empty;

        return $"{_baseUrl}{filePath}";
    }
}
