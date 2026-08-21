using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace XepAnhA3.Windows;

internal sealed class LicenseManager
{
    private const string SupabaseUrl = "https://gmwlxmlvtkksnccesurw.supabase.co";
    private const string SupabaseAnonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imdtd2x4bWx2dGtrc25jY2VzdXJ3Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NjU4NDk0NzYsImV4cCI6MjA4MTQyNTQ3Nn0.z_imCQ27xDceAm_aHr3rmhF9-G1FCn751LpySVkTGDc";
    private const string ProductPrefix = "XAA3";
    private const string RevokedPrefix = "REVOKED::";
    private static readonly TimeSpan OfflineGrace = TimeSpan.FromHours(72);

    private static readonly Regex KeyPattern = new(
        @"^XAA3(?:-[A-HJ-NP-Z2-9]{4}){4}$",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);

    private static readonly HttpClient Http = new()
    {
        Timeout = TimeSpan.FromSeconds(15)
    };

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    private string? _activeKey;

    public LicenseManager()
    {
        DeviceId = LoadOrCreateDeviceId();
        DeviceName = Environment.MachineName;
        _activeKey = LoadStoredLicenseKey();
    }

    public string DeviceId { get; }
    public string DeviceName { get; }
    public bool HasStoredLicense => _activeKey is not null;
    public string? StoredLicenseKey => _activeKey;

    public async Task<LicenseSession> ActivateAsync(string rawKey, CancellationToken cancellationToken = default)
    {
        string key = NormalizeKey(rawKey);
        if (!KeyPattern.IsMatch(key))
        {
            throw new LicenseException("Key không đúng định dạng của Xếp ảnh A3.");
        }

        LicenseRecord license = await GetLicenseAsync(key, cancellationToken);
        ValidateLicense(license);

        List<ActivationRecord> activations = await GetActivationsAsync(license.Id, cancellationToken);
        EnsureDeviceWasNotRevoked(activations);

        ActivationRecord? current = activations.FirstOrDefault(item => item.MachineId == DeviceId);
        if (current is null)
        {
            int activeCount = activations.Count(item => !item.MachineId.StartsWith(RevokedPrefix, StringComparison.Ordinal));
            if (activeCount >= Math.Max(1, license.MaxMachines))
            {
                throw new LicenseException($"Key đã dùng đủ {license.MaxMachines} thiết bị. Hãy gỡ một thiết bị trong trang quản trị.");
            }

            await CreateActivationAsync(license.Id, cancellationToken);
        }
        else if (!string.Equals(current.MachineName, DeviceName, StringComparison.Ordinal))
        {
            await UpdateMachineNameBestEffortAsync(current.Id, cancellationToken);
        }

        _activeKey = key;
        SaveStoredLicenseKey(key);
        SaveValidatedLicense(key, license);
        return new LicenseSession(license, DeviceId, DeviceName, false);
    }

    public async Task<LicenseSession> VerifyCurrentSessionAsync(
        bool allowOfflineGrace = true,
        CancellationToken cancellationToken = default)
    {
        string key = _activeKey ?? throw new LicenseException("Phiên đăng nhập không còn hợp lệ.");
        try
        {
            LicenseRecord license = await GetLicenseAsync(key, cancellationToken);
            ValidateLicense(license);

            List<ActivationRecord> activations = await GetActivationsAsync(license.Id, cancellationToken);
            EnsureDeviceWasNotRevoked(activations);

            ActivationRecord? current = activations.FirstOrDefault(item => item.MachineId == DeviceId);
            if (current is null)
            {
                throw new LicenseException(
                    "Thiết bị này đã bị gỡ khỏi key. Vui lòng đăng nhập lại.",
                    invalidatesStoredLicense: true);
            }

            if (!string.Equals(current.MachineName, DeviceName, StringComparison.Ordinal))
            {
                await UpdateMachineNameBestEffortAsync(current.Id, cancellationToken);
            }

            SaveStoredLicenseKey(key);
            SaveValidatedLicense(key, license);
            return new LicenseSession(license, DeviceId, DeviceName, false);
        }
        catch (LicenseException error) when (error.IsNetworkError && allowOfflineGrace)
        {
            LicenseSession? cached = LoadCachedSession(key);
            if (cached is not null)
                return cached;
            throw;
        }
    }

    public void ClearSession()
    {
        _activeKey = null;
        try
        {
            File.Delete(GetStoredLicensePath());
            File.Delete(GetValidatedLicensePath());
        }
        catch
        {
            // Không để lỗi dọn cấu hình làm ứng dụng bị treo.
        }
    }

    private async Task<LicenseRecord> GetLicenseAsync(string key, CancellationToken cancellationToken)
    {
        string query = $"licenses?license_key=eq.{Uri.EscapeDataString(key)}&select=*";
        List<LicenseRecord> records = await SendAsync<List<LicenseRecord>>(HttpMethod.Get, query, null, cancellationToken);
        return records.FirstOrDefault() ?? throw new LicenseException(
            "Không tìm thấy key này trên hệ thống.",
            invalidatesStoredLicense: true);
    }

    private async Task<List<ActivationRecord>> GetActivationsAsync(Guid licenseId, CancellationToken cancellationToken)
    {
        string query = $"activations?license_id=eq.{licenseId:D}&select=*";
        return await SendAsync<List<ActivationRecord>>(HttpMethod.Get, query, null, cancellationToken);
    }

    private async Task CreateActivationAsync(Guid licenseId, CancellationToken cancellationToken)
    {
        var body = new
        {
            license_id = licenseId,
            machine_id = DeviceId,
            machine_name = DeviceName
        };

        try
        {
            await SendAsync<List<ActivationRecord>>(HttpMethod.Post, "activations", body, cancellationToken);
        }
        catch (LicenseException error) when (!error.IsNetworkError)
        {
            // Một lần bấm hoặc một phiên khác có thể vừa tạo cùng thiết bị.
            List<ActivationRecord> refreshed = await GetActivationsAsync(licenseId, cancellationToken);
            EnsureDeviceWasNotRevoked(refreshed);
            if (!refreshed.Any(item => item.MachineId == DeviceId))
            {
                throw;
            }
        }
    }

    private async Task UpdateMachineNameBestEffortAsync(Guid activationId, CancellationToken cancellationToken)
    {
        try
        {
            string query = $"activations?id=eq.{activationId:D}";
            await SendAsync<List<ActivationRecord>>(
                HttpMethod.Patch,
                query,
                new { machine_name = DeviceName },
                cancellationToken);
        }
        catch
        {
            // Tên máy chỉ là thông tin hiển thị, không làm gián đoạn giấy phép hợp lệ.
        }
    }

    private void EnsureDeviceWasNotRevoked(IEnumerable<ActivationRecord> activations)
    {
        string tombstone = RevokedPrefix + DeviceId;
        if (activations.Any(item => string.Equals(item.MachineId, tombstone, StringComparison.Ordinal)))
        {
            throw new LicenseException(
                "Thiết bị này đã bị gỡ khỏi key và không còn quyền sử dụng.",
                invalidatesStoredLicense: true);
        }
    }

    private static void ValidateLicense(LicenseRecord license)
    {
        if (!license.LicenseKey.StartsWith(ProductPrefix + "-", StringComparison.Ordinal))
        {
            throw new LicenseException(
                "Key này không thuộc phần mềm Xếp ảnh A3.",
                invalidatesStoredLicense: true);
        }

        if (!license.IsActive)
        {
            throw new LicenseException("Key đã bị khóa hoặc thu hồi.", invalidatesStoredLicense: true);
        }

        if (license.ExpiresAt is null)
        {
            throw new LicenseException(
                "Key chưa được thiết lập thời hạn hợp lệ.",
                invalidatesStoredLicense: true);
        }

        if (license.ExpiresAt.Value <= DateTimeOffset.UtcNow)
        {
            throw new LicenseException("Key đã hết hạn sử dụng.", invalidatesStoredLicense: true);
        }
    }

    private static string NormalizeKey(string value) =>
        Regex.Replace(value ?? string.Empty, @"\s+", string.Empty).ToUpperInvariant();

    private static string? LoadStoredLicenseKey()
    {
        try
        {
            string filePath = GetStoredLicensePath();
            if (File.Exists(filePath))
            {
                string key = NormalizeKey(File.ReadAllText(filePath));
                return KeyPattern.IsMatch(key) ? key : null;
            }

            string cachePath = GetValidatedLicensePath();
            if (!File.Exists(cachePath))
                return null;
            CachedLicense? cached = JsonSerializer.Deserialize<CachedLicense>(
                File.ReadAllText(cachePath),
                JsonOptions);
            string cachedKey = NormalizeKey(cached?.Key ?? string.Empty);
            return KeyPattern.IsMatch(cachedKey) ? cachedKey : null;
        }
        catch
        {
            return null;
        }
    }

    private static void SaveStoredLicenseKey(string key)
    {
        try
        {
            Directory.CreateDirectory(GetStorageDirectory());
            File.WriteAllText(GetStoredLicensePath(), NormalizeKey(key), Encoding.UTF8);
        }
        catch
        {
            // Không chặn key hợp lệ nếu Windows tạm thời không cho ghi cấu hình.
        }
    }

    private LicenseSession? LoadCachedSession(string key)
    {
        try
        {
            string path = GetValidatedLicensePath();
            if (!File.Exists(path))
                return null;

            CachedLicense? cached = JsonSerializer.Deserialize<CachedLicense>(
                File.ReadAllText(path),
                JsonOptions);
            if (cached is null ||
                !string.Equals(NormalizeKey(cached.Key), NormalizeKey(key), StringComparison.Ordinal) ||
                DateTimeOffset.UtcNow - cached.ValidatedAt > OfflineGrace)
            {
                return null;
            }

            ValidateLicense(cached.License);
            return new LicenseSession(cached.License, DeviceId, DeviceName, true);
        }
        catch
        {
            return null;
        }
    }

    private static void SaveValidatedLicense(string key, LicenseRecord license)
    {
        try
        {
            Directory.CreateDirectory(GetStorageDirectory());
            var cached = new CachedLicense
            {
                Key = NormalizeKey(key),
                License = license,
                ValidatedAt = DateTimeOffset.UtcNow
            };
            File.WriteAllText(
                GetValidatedLicensePath(),
                JsonSerializer.Serialize(cached, JsonOptions),
                Encoding.UTF8);
        }
        catch
        {
            // Cache ngoại tuyến không làm gián đoạn phiên trực tuyến hợp lệ.
        }
    }

    private static async Task<T> SendAsync<T>(
        HttpMethod method,
        string resource,
        object? body,
        CancellationToken cancellationToken)
    {
        using HttpRequestMessage request = new(method, $"{SupabaseUrl}/rest/v1/{resource}");
        request.Headers.TryAddWithoutValidation("apikey", SupabaseAnonKey);
        request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {SupabaseAnonKey}");
        request.Headers.TryAddWithoutValidation("Accept", "application/json");
        request.Headers.TryAddWithoutValidation("Prefer", "return=representation");

        if (body is not null)
        {
            string json = JsonSerializer.Serialize(body, JsonOptions);
            request.Content = new StringContent(json, Encoding.UTF8, "application/json");
        }

        HttpResponseMessage response;
        try
        {
            response = await Http.SendAsync(request, cancellationToken);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new LicenseException("Không thể kết nối máy chủ giấy phép. Vui lòng thử lại.", true);
        }
        catch (HttpRequestException)
        {
            throw new LicenseException("Không thể kết nối máy chủ giấy phép. Vui lòng kiểm tra Internet.", true);
        }

        using (response)
        {
            string content = await response.Content.ReadAsStringAsync(cancellationToken);
            if (!response.IsSuccessStatusCode)
            {
                bool isNetworkError = (int)response.StatusCode >= 500;
                string message = response.StatusCode switch
                {
                    HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden => "Máy chủ từ chối yêu cầu xác thực.",
                    HttpStatusCode.Conflict => "Thiết bị này đã được đăng ký.",
                    _ => "Không thể kiểm tra giấy phép trên máy chủ."
                };
                throw new LicenseException(message, isNetworkError);
            }

            if (string.IsNullOrWhiteSpace(content))
            {
                return Activator.CreateInstance<T>();
            }

            return JsonSerializer.Deserialize<T>(content, JsonOptions)
                   ?? throw new LicenseException("Dữ liệu giấy phép trả về không hợp lệ.");
        }
    }

    private static string LoadOrCreateDeviceId()
    {
        string directory = GetStorageDirectory();
        string filePath = Path.Combine(directory, "device-id.txt");

        try
        {
            if (File.Exists(filePath))
            {
                string saved = File.ReadAllText(filePath).Trim();
                if (saved.StartsWith(ProductPrefix + "-WIN-", StringComparison.Ordinal))
                {
                    return saved;
                }
            }

            Directory.CreateDirectory(directory);
            string created = $"{ProductPrefix}-WIN-{Guid.NewGuid():N}".ToUpperInvariant();
            File.WriteAllText(filePath, created, Encoding.UTF8);
            return created;
        }
        catch
        {
            string source = $"{Environment.MachineName}|{Environment.UserName}|{Environment.OSVersion}";
            string hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(source)));
            return $"{ProductPrefix}-WIN-{hash[..24]}";
        }
    }

    private static string GetStorageDirectory() => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "XepAnhA3");

    private static string GetStoredLicensePath() =>
        Path.Combine(GetStorageDirectory(), "license-key.txt");

    private static string GetValidatedLicensePath() =>
        Path.Combine(GetStorageDirectory(), "validated-license.json");

    private sealed class CachedLicense
    {
        public string Key { get; set; } = string.Empty;
        public LicenseRecord License { get; set; } = new();
        public DateTimeOffset ValidatedAt { get; set; }
    }
}

internal sealed record LicenseSession(
    LicenseRecord License,
    string DeviceId,
    string DeviceName,
    bool IsOfflineGrace = false);

internal sealed class LicenseException : Exception
{
    public LicenseException(
        string message,
        bool isNetworkError = false,
        bool invalidatesStoredLicense = false) : base(message)
    {
        IsNetworkError = isNetworkError;
        InvalidatesStoredLicense = invalidatesStoredLicense;
    }

    public bool IsNetworkError { get; }
    public bool InvalidatesStoredLicense { get; }
}

internal sealed class LicenseRecord
{
    [JsonPropertyName("id")]
    public Guid Id { get; set; }

    [JsonPropertyName("license_key")]
    public string LicenseKey { get; set; } = string.Empty;

    [JsonPropertyName("customer_name")]
    public string? CustomerName { get; set; }

    [JsonPropertyName("expires_at")]
    public DateTimeOffset? ExpiresAt { get; set; }

    [JsonPropertyName("max_machines")]
    public int MaxMachines { get; set; }

    [JsonPropertyName("is_active")]
    public bool IsActive { get; set; }
}

internal sealed class ActivationRecord
{
    [JsonPropertyName("id")]
    public Guid Id { get; set; }

    [JsonPropertyName("license_id")]
    public Guid LicenseId { get; set; }

    [JsonPropertyName("machine_id")]
    public string MachineId { get; set; } = string.Empty;

    [JsonPropertyName("machine_name")]
    public string? MachineName { get; set; }
}
