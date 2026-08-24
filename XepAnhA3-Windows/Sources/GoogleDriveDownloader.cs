using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace XepAnhA3.Windows;

internal sealed record GoogleDriveDownloadProgress(int Percent, string Message);
internal sealed record GoogleDriveTarget(string Id, bool IsFolder);
internal sealed record GoogleDriveFile(string Id, string? Name, string? MimeType, long? Size);

internal static class GoogleDriveDownloader
{
    private const long MaximumBytes = 2L * 1024 * 1024 * 1024;
    private const int MaximumConcurrentDownloads = 8;
    private const int MaximumDownloadAttempts = 3;
    private static readonly HttpClient Client = CreateClient();

    public static async Task<string[]> DownloadAllAsync(
        string input,
        IProgress<GoogleDriveDownloadProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        GoogleDriveTarget target = ParseTarget(input);
        progress?.Report(new(
            0,
            target.IsFolder
                ? "Đang đọc danh sách ảnh trong thư mục Google Drive…"
                : "Đang kết nối Google Drive…"));

        GoogleDriveFile[] files = await ResolveFilesAsync(target, cancellationToken);
        if (files.Length == 0)
        {
            throw new InvalidOperationException(
                "Thư mục Google Drive không có tệp ảnh TIFF, PNG, JPG, BMP, GIF hoặc HEIC được hỗ trợ.");
        }
        if (files.Any(file => file.Size > MaximumBytes))
            throw new InvalidOperationException("Một tệp Google Drive vượt quá giới hạn tải 2 GB của phần mềm.");

        bool useKnownSizes = files.All(file => file.Size > 0);
        double[] weights = files.Select(file => useKnownSizes ? file.Size!.Value : 1d).ToArray();
        double totalWeight = weights.Sum();
        double[] fractions = new double[files.Length];
        string[] downloadedPaths = new string[files.Length];
        var progressLock = new object();
        using var gate = new SemaphoreSlim(MaximumConcurrentDownloads, MaximumConcurrentDownloads);

        void ReportFileProgress(int index, GoogleDriveDownloadProgress value)
        {
            lock (progressLock)
            {
                fractions[index] = Math.Max(fractions[index], Math.Clamp(value.Percent / 100d, 0, 1));
                double weightedProgress = weights
                    .Select((weight, itemIndex) => weight * fractions[itemIndex])
                    .Sum();
                double rawPercent = totalWeight > 0 ? weightedProgress / totalWeight * 100 : 0;
                int visiblePercent = rawPercent > 0 ? Math.Max(1, (int)Math.Ceiling(rawPercent)) : 0;
                int finished = fractions.Count(fraction => fraction >= 1);
                string displayName = files[index].Name ?? $"Ảnh {index + 1}";
                string detail = value.Message
                    .Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
                    .LastOrDefault() ?? string.Empty;
                progress?.Report(new(
                    Math.Clamp(visiblePercent, 0, 99),
                    $"Đang tải song song • {finished}/{files.Length} ảnh xong" +
                    (detail.Length > 0 ? $"\r\n{displayName}: {detail}" : string.Empty)));
            }
        }

        Task[] tasks = files.Select(async (file, index) =>
        {
            string? cachedPath = TryGetCachedPath(file);
            if (cachedPath is not null)
            {
                downloadedPaths[index] = cachedPath;
                ReportFileProgress(index, new(100, "Đã có trong bộ nhớ đệm"));
                return;
            }

            await gate.WaitAsync(cancellationToken);
            try
            {
                var fileProgress = new CallbackProgress<GoogleDriveDownloadProgress>(
                    value => ReportFileProgress(index, value));
                downloadedPaths[index] = await DownloadFileAsync(file, fileProgress, cancellationToken);
            }
            finally
            {
                gate.Release();
            }
        }).ToArray();

        await Task.WhenAll(tasks);
        progress?.Report(new(100, $"Đã sẵn sàng {downloadedPaths.Length} ảnh từ Google Drive"));
        return downloadedPaths;
    }

    public static async Task<string> DownloadAsync(
        string input,
        IProgress<GoogleDriveDownloadProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        string[] paths = await DownloadAllAsync(input, progress, cancellationToken);
        return paths[0];
    }

    internal static GoogleDriveTarget ParseTarget(string input)
    {
        string value = input.Trim();
        if (IsValidId(value))
            return new(value, false);
        if (!Uri.TryCreate(value, UriKind.Absolute, out Uri? uri) ||
            (uri.Host.Equals("drive.google.com", StringComparison.OrdinalIgnoreCase) == false &&
             uri.Host.Equals("drive.usercontent.google.com", StringComparison.OrdinalIgnoreCase) == false))
        {
            throw new ArgumentException(
                "Link Google Drive không hợp lệ. Hãy dán link chia sẻ của một tệp ảnh hoặc một thư mục ảnh.");
        }

        string[] parts = uri.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
        int folderMarker = Array.FindIndex(parts, part => part.Equals("folders", StringComparison.OrdinalIgnoreCase));
        if (folderMarker >= 0 && folderMarker + 1 < parts.Length && IsValidId(parts[folderMarker + 1]))
            return new(parts[folderMarker + 1], true);

        int fileMarker = Array.FindIndex(parts, part => part.Equals("d", StringComparison.OrdinalIgnoreCase));
        if (fileMarker >= 0 && fileMarker + 1 < parts.Length && IsValidId(parts[fileMarker + 1]))
            return new(parts[fileMarker + 1], false);

        string? queryId = ParseQuery(uri.Query)
            .FirstOrDefault(pair => pair.Key.Equals("id", StringComparison.OrdinalIgnoreCase))
            .Value;
        if (queryId is not null && IsValidId(queryId))
            return new(queryId, false);

        throw new ArgumentException(
            "Link Google Drive không hợp lệ. Hãy dán link chia sẻ của một tệp ảnh hoặc một thư mục ảnh.");
    }

    internal static string ParseFileId(string input)
    {
        GoogleDriveTarget target = ParseTarget(input);
        if (target.IsFolder)
            throw new ArgumentException("Link này là link thư mục Google Drive, không phải link tệp.");
        return target.Id;
    }

    internal static async Task<GoogleDriveFile[]> ResolveFilesAsync(
        string input,
        CancellationToken cancellationToken = default) =>
        await ResolveFilesAsync(ParseTarget(input), cancellationToken);

    private static async Task<GoogleDriveFile[]> ResolveFilesAsync(
        GoogleDriveTarget target,
        CancellationToken cancellationToken)
    {
        if (!target.IsFolder)
            return [new(target.Id, null, null, null)];

        string folderUrl = $"https://drive.google.com/drive/folders/{Uri.EscapeDataString(target.Id)}";
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromMinutes(1));
        using HttpResponseMessage response = await Client.GetAsync(folderUrl, timeout.Token);
        if (!response.IsSuccessStatusCode)
        {
            throw new InvalidOperationException(
                "Không thể đọc thư mục Google Drive. Hãy bật quyền “Bất kỳ ai có đường liên kết” cho thư mục.");
        }
        string html = await response.Content.ReadAsStringAsync(timeout.Token);
        GoogleDriveFile[] files = ParsePublicFolderHtml(html);
        if (files.Length == 0)
        {
            throw new InvalidOperationException(
                "Thư mục Google Drive không có tệp ảnh TIFF, PNG, JPG, BMP, GIF hoặc HEIC được hỗ trợ.");
        }
        return files;
    }

    internal static GoogleDriveFile[] ParsePublicFolderHtml(string html)
    {
        const string marker = "window['_DRIVE_ivd'] = '";
        int start = html.IndexOf(marker, StringComparison.Ordinal);
        if (start < 0)
        {
            throw new InvalidOperationException(
                "Không thể đọc thư mục Google Drive. Hãy bật quyền “Bất kỳ ai có đường liên kết” cho thư mục.");
        }
        start += marker.Length;
        int end = html.IndexOf('\'', start);
        if (end < 0)
            throw new InvalidOperationException("Google Drive trả về danh sách thư mục không hợp lệ.");

        string json = DecodeJavaScriptString(html[start..end]);
        try
        {
            using JsonDocument document = JsonDocument.Parse(json);
            JsonElement root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Array || root.GetArrayLength() == 0 ||
                root[0].ValueKind != JsonValueKind.Array)
            {
                throw new JsonException();
            }

            var files = new List<GoogleDriveFile>();
            foreach (JsonElement entry in root[0].EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.Array || entry.GetArrayLength() <= 13)
                    continue;
                string? id = GetString(entry[0]);
                string? name = GetString(entry[2]);
                string? mimeType = GetString(entry[3]);
                if (id is null || name is null || mimeType is null || !IsSupported(name, mimeType))
                    continue;

                JsonElement sizeElement = entry[13];
                long? size = sizeElement.ValueKind switch
                {
                    JsonValueKind.Number when sizeElement.TryGetInt64(out long number) => number,
                    JsonValueKind.String when long.TryParse(sizeElement.GetString(), out long number) => number,
                    _ => null
                };
                files.Add(new(id, name, mimeType, size));
            }
            return [.. files.OrderBy(file => file.Name ?? file.Id, StringComparer.OrdinalIgnoreCase)];
        }
        catch (JsonException)
        {
            throw new InvalidOperationException(
                "Không thể đọc danh sách ảnh trong thư mục Google Drive. Hãy kiểm tra lại quyền chia sẻ.");
        }
    }

    private static async Task<string> DownloadFileAsync(
        GoogleDriveFile file,
        IProgress<GoogleDriveDownloadProgress>? progress,
        CancellationToken cancellationToken)
    {
        Exception? lastError = null;
        for (int attempt = 1; attempt <= MaximumDownloadAttempts; attempt++)
        {
            try
            {
                return await DownloadFileOnceAsync(file, progress, cancellationToken);
            }
            catch (Exception exception) when (
                attempt < MaximumDownloadAttempts &&
                IsTransient(exception, cancellationToken))
            {
                lastError = exception;
                progress?.Report(new(
                    1,
                    $"Mạng gián đoạn, đang thử lại {attempt + 1}/{MaximumDownloadAttempts}…"));
                int delayMilliseconds = attempt * 400 + Random.Shared.Next(100, 301);
                await Task.Delay(delayMilliseconds, cancellationToken);
            }
        }

        throw lastError ?? new InvalidOperationException("Google Drive không trả về tệp ảnh hợp lệ.");
    }

    private static async Task<string> DownloadFileOnceAsync(
        GoogleDriveFile file,
        IProgress<GoogleDriveDownloadProgress>? progress,
        CancellationToken cancellationToken)
    {
        string requestUrl =
            $"https://drive.usercontent.google.com/download?id={Uri.EscapeDataString(file.Id)}&export=download&confirm=t";
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromHours(1));
        using HttpResponseMessage response = await Client.GetAsync(
            requestUrl,
            HttpCompletionOption.ResponseHeadersRead,
            timeout.Token);

        if (response.StatusCode is HttpStatusCode.RequestTimeout or HttpStatusCode.TooManyRequests ||
            (int)response.StatusCode >= 500)
        {
            throw new GoogleDriveTemporaryDownloadException();
        }
        if (response.StatusCode is HttpStatusCode.Forbidden or HttpStatusCode.NotFound ||
            !response.IsSuccessStatusCode)
        {
            throw new InvalidOperationException(
                "Không thể tải tệp. Hãy bật quyền “Bất kỳ ai có đường liên kết” và cho phép người xem tải xuống.");
        }

        string mediaType = response.Content.Headers.ContentType?.MediaType?.ToLowerInvariant() ?? string.Empty;
        if (mediaType is "text/html" or "text/plain")
        {
            throw new InvalidOperationException(
                "Google Drive không trả về tệp ảnh. Hãy kiểm tra lại link và quyền chia sẻ.");
        }

        long? contentLength = response.Content.Headers.ContentLength;
        if (contentLength > MaximumBytes)
            throw new InvalidOperationException("Một tệp Google Drive vượt quá giới hạn tải 2 GB của phần mềm.");

        string filename = GetSafeFilename(response.Content.Headers, file.Id, mediaType, file.Name);
        string destinationDirectory = GetCacheDirectory(file.Id);
        Directory.CreateDirectory(destinationDirectory);
        string destinationPath = Path.Combine(destinationDirectory, filename);
        string partialPath = Path.Combine(destinationDirectory, $".{filename}.{Guid.NewGuid():N}.part");

        try
        {
            await using Stream source = await response.Content.ReadAsStreamAsync(timeout.Token);
            await using var destination = new FileStream(
                partialPath,
                FileMode.CreateNew,
                FileAccess.Write,
                FileShare.None,
                bufferSize: 1024 * 1024,
                useAsync: true);
            var buffer = new byte[1024 * 1024];
            long totalBytes = 0;
            while (true)
            {
                int read = await source.ReadAsync(buffer, timeout.Token);
                if (read == 0)
                    break;
                totalBytes += read;
                if (totalBytes > MaximumBytes)
                    throw new InvalidOperationException("Một tệp Google Drive vượt quá giới hạn tải 2 GB của phần mềm.");
                await destination.WriteAsync(buffer.AsMemory(0, read), timeout.Token);

                int percent = contentLength > 0
                    ? Math.Clamp((int)(totalBytes * 100 / contentLength.Value), 1, 99)
                    : Math.Clamp((int)(totalBytes / (2 * 1024 * 1024)) + 1, 1, 90);
                progress?.Report(new(percent, $"{totalBytes / 1048576d:0.0} MB"));
            }
            await destination.FlushAsync(timeout.Token);
            if (totalBytes <= 0 ||
                (file.Size > 0 && totalBytes != file.Size.Value) ||
                (file.Size.GetValueOrDefault() <= 0 && contentLength > 0 && totalBytes != contentLength.Value))
            {
                throw new GoogleDriveTemporaryDownloadException(
                    "Google Drive trả về tệp chưa đủ dữ liệu. Hãy thử tải lại.");
            }
            destination.Close();
            File.Move(partialPath, destinationPath, overwrite: true);
            progress?.Report(new(100, $"Đã tải {filename}"));
            return destinationPath;
        }
        catch
        {
            if (File.Exists(partialPath))
                File.Delete(partialPath);
            throw;
        }
    }

    private static bool IsTransient(Exception exception, CancellationToken cancellationToken)
    {
        if (cancellationToken.IsCancellationRequested)
            return false;
        if (exception is GoogleDriveTemporaryDownloadException or IOException)
            return true;
        if (exception is TaskCanceledException)
            return true;
        if (exception is not HttpRequestException requestException)
            return false;
        return requestException.StatusCode is null or HttpStatusCode.RequestTimeout or HttpStatusCode.TooManyRequests ||
               (int?)requestException.StatusCode >= 500;
    }

    private static bool IsValidId(string value) =>
        value.Length >= 10 && value.All(character =>
            char.IsLetterOrDigit(character) || character is '_' or '-');

    private static IEnumerable<KeyValuePair<string, string>> ParseQuery(string query)
    {
        foreach (string item in query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            string[] pair = item.Split('=', 2);
            yield return new(
                Uri.UnescapeDataString(pair[0].Replace('+', ' ')),
                pair.Length > 1 ? Uri.UnescapeDataString(pair[1].Replace('+', ' ')) : string.Empty);
        }
    }

    private static string? GetString(JsonElement element) =>
        element.ValueKind == JsonValueKind.String ? element.GetString() : null;

    private static string? TryGetCachedPath(GoogleDriveFile file)
    {
        string[] directories =
        [
            GetCacheDirectory(file.Id),
            Path.Combine(Path.GetTempPath(), "XepAnhA3-GoogleDrive", file.Id)
        ];
        foreach (string directory in directories)
        {
            if (!Directory.Exists(directory))
                continue;

            string? candidate;
            if (!string.IsNullOrWhiteSpace(file.Name))
            {
                candidate = Path.Combine(
                    directory,
                    SanitizeFilename(file.Name, file.Id, file.MimeType ?? string.Empty));
            }
            else
            {
                candidate = Directory.EnumerateFiles(directory)
                    .FirstOrDefault(path => !Path.GetFileName(path).StartsWith('.'));
            }
            if (candidate is null || !File.Exists(candidate))
                continue;

            var info = new FileInfo(candidate);
            if (info.Length <= 0 || (file.Size > 0 && info.Length != file.Size.Value))
                continue;
            return candidate;
        }
        return null;
    }

    private static string GetCacheDirectory(string fileId)
    {
        string root = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (string.IsNullOrWhiteSpace(root))
            root = Path.GetTempPath();
        return Path.Combine(root, "XepAnhA3", "GoogleDriveCache", fileId);
    }

    private static bool IsSupported(string name, string mimeType)
    {
        string[] supportedMimes =
        [
            "image/tiff", "image/png", "image/jpeg", "image/bmp", "image/gif", "image/heic", "image/heif"
        ];
        if (supportedMimes.Contains(mimeType, StringComparer.OrdinalIgnoreCase))
            return true;
        string[] supportedExtensions = [".tif", ".tiff", ".png", ".jpg", ".jpeg", ".bmp", ".gif", ".heic", ".heif"];
        return supportedExtensions.Contains(Path.GetExtension(name), StringComparer.OrdinalIgnoreCase);
    }

    private static string DecodeJavaScriptString(string encoded)
    {
        var decoded = new StringBuilder(encoded.Length);
        for (int index = 0; index < encoded.Length; index++)
        {
            if (encoded[index] != '\\' || index + 1 >= encoded.Length)
            {
                decoded.Append(encoded[index]);
                continue;
            }
            char escape = encoded[index + 1];
            int digits = escape == 'x' ? 2 : escape == 'u' ? 4 : 0;
            if (digits > 0 && index + 2 + digits <= encoded.Length &&
                int.TryParse(
                    encoded.AsSpan(index + 2, digits),
                    System.Globalization.NumberStyles.HexNumber,
                    null,
                    out int value))
            {
                decoded.Append(char.ConvertFromUtf32(value));
                index += 1 + digits;
            }
            else if (escape == '=')
            {
                decoded.Append('=');
                index++;
            }
            else
            {
                decoded.Append('\\').Append(escape);
                index++;
            }
        }
        return decoded.ToString();
    }

    private static string GetSafeFilename(
        HttpContentHeaders headers,
        string fileId,
        string mediaType,
        string? preferredName)
    {
        string? rawName = preferredName;
        if (string.IsNullOrWhiteSpace(rawName))
            rawName = headers.ContentDisposition?.FileNameStar ?? headers.ContentDisposition?.FileName;
        return SanitizeFilename(rawName, fileId, mediaType);
    }

    private static string SanitizeFilename(string? rawName, string fileId, string mediaType)
    {
        if (!string.IsNullOrWhiteSpace(rawName))
        {
            rawName = Uri.UnescapeDataString(rawName.Trim('"'));
            rawName = Path.GetFileName(rawName);
        }
        foreach (char invalid in Path.GetInvalidFileNameChars())
            rawName = rawName?.Replace(invalid, '_');
        if (!string.IsNullOrWhiteSpace(rawName) &&
            !rawName.Equals("download", StringComparison.OrdinalIgnoreCase))
        {
            return rawName;
        }

        string extension = mediaType switch
        {
            "image/tiff" => ".tif",
            "image/png" => ".png",
            "image/jpeg" => ".jpg",
            "image/bmp" => ".bmp",
            "image/gif" => ".gif",
            "image/heic" or "image/heif" => ".heic",
            _ => ".img"
        };
        return $"GoogleDrive-{fileId}{extension}";
    }

    private static HttpClient CreateClient()
    {
        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = true,
            AutomaticDecompression = DecompressionMethods.All,
            ConnectTimeout = TimeSpan.FromSeconds(20),
            MaxConnectionsPerServer = MaximumConcurrentDownloads,
            PooledConnectionIdleTimeout = TimeSpan.FromMinutes(2),
            PooledConnectionLifetime = TimeSpan.FromMinutes(15)
        };
        var client = new HttpClient(handler)
        {
            Timeout = Timeout.InfiniteTimeSpan,
            DefaultRequestVersion = HttpVersion.Version20,
            DefaultVersionPolicy = HttpVersionPolicy.RequestVersionOrLower
        };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("XepAnhA3/1.7.1");
        return client;
    }

    private sealed class GoogleDriveTemporaryDownloadException : IOException
    {
        public GoogleDriveTemporaryDownloadException(
            string message = "Google Drive tạm thời bận hoặc kết nối bị gián đoạn. Hãy thử lại sau ít phút.")
            : base(message)
        {
        }
    }

    private sealed class CallbackProgress<T>(Action<T> callback) : IProgress<T>
    {
        public void Report(T value) => callback(value);
    }
}
