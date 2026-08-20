import Foundation

struct LicenseRecord: Codable {
    let id: String
    let licenseKey: String
    let customerName: String
    let expiresAt: String?
    let maxMachines: Int
    let isActive: Bool
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case licenseKey = "license_key"
        case customerName = "customer_name"
        case expiresAt = "expires_at"
        case maxMachines = "max_machines"
        case isActive = "is_active"
        case createdAt = "created_at"
    }
}

struct LicenseSession {
    let record: LicenseRecord
    let deviceID: String
    let deviceName: String
    let isOfflineGrace: Bool
}

enum LicenseError: LocalizedError {
    case missingKey
    case wrongProduct
    case notFound
    case revoked
    case missingExpiration
    case expired(Date)
    case deviceLimit(Int)
    case deviceRemoved
    case invalidResponse
    case server(String)
    case network

    var invalidatesStoredLicense: Bool {
        switch self {
        case .wrongProduct, .notFound, .revoked, .missingExpiration, .expired, .deviceRemoved:
            return true
        case .missingKey, .deviceLimit, .invalidResponse, .server, .network:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "Vui lòng nhập key Xếp ảnh A3."
        case .wrongProduct:
            return "Key này không thuộc Xếp ảnh A3. Key hợp lệ phải bắt đầu bằng XAA3-."
        case .notFound:
            return "Key không tồn tại trong hệ thống."
        case .revoked:
            return "Key đã bị thu hồi. Vui lòng liên hệ người quản trị."
        case .missingExpiration:
            return "Key chưa có thời hạn hợp lệ."
        case .expired(let date):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "vi_VN")
            formatter.dateFormat = "dd/MM/yyyy"
            return "Key đã hết hạn ngày \(formatter.string(from: date))."
        case .deviceLimit(let limit):
            return "Key đã được kích hoạt đủ \(limit) thiết bị. Hãy gỡ một thiết bị trong TH Manager rồi thử lại."
        case .deviceRemoved:
            return "Thiết bị này đã bị gỡ khỏi giấy phép. Người quản trị phải cho phép lại thiết bị trước khi đăng nhập."
        case .invalidResponse:
            return "Dữ liệu giấy phép trả về không đúng định dạng."
        case .server(let message):
            return message.isEmpty ? "Máy chủ giấy phép không phản hồi hợp lệ." : message
        case .network:
            return "Không thể kết nối máy chủ giấy phép. Vui lòng kiểm tra Internet."
        }
    }
}

final class LicenseManager {
    static let shared = LicenseManager()
    static let productPrefix = "XAA3"
    private static let revokedDevicePrefix = "REVOKED::"

    private struct ActivationRecord: Codable {
        let id: String
        let licenseID: String
        let machineID: String
        let machineName: String?

        enum CodingKeys: String, CodingKey {
            case id
            case licenseID = "license_id"
            case machineID = "machine_id"
            case machineName = "machine_name"
        }
    }

    private struct CachedLicense: Codable {
        let key: String
        let record: LicenseRecord
        let validatedAt: Date
    }

    private let deviceDefaultsKey = "vn.local.xepanha3.device-id"
    private let cacheDefaultsKey = "vn.local.xepanha3.validated-license"
    private let offlineGraceInterval: TimeInterval = 72 * 60 * 60
    private let baseURL = URL(string: "https://gmwlxmlvtkksnccesurw.supabase.co")!
    private let anonymousKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imdtd2x4bWx2dGtrc25jY2VzdXJ3Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NjU4NDk0NzYsImV4cCI6MjA4MTQyNTQ3Nn0.z_imCQ27xDceAm_aHr3rmhF9-G1FCn751LpySVkTGDc"

    private var activeLicenseKey: String?

    private init() {}

    var storedLicenseKey: String? {
        if let activeLicenseKey { return activeLicenseKey }
        guard let data = UserDefaults.standard.data(forKey: cacheDefaultsKey),
              let cached = try? JSONDecoder().decode(CachedLicense.self, from: data) else {
            return nil
        }
        let key = Self.normalizeKey(cached.key)
        guard Self.isProductKey(key) else { return nil }
        activeLicenseKey = key
        return key
    }

    var deviceID: String {
        if let identifier = UserDefaults.standard.string(forKey: deviceDefaultsKey),
           !identifier.isEmpty {
            return identifier
        }

        let identifier = "XAA3-MAC-\(UUID().uuidString.uppercased())"
        UserDefaults.standard.set(identifier, forKey: deviceDefaultsKey)
        return identifier
    }

    var deviceName: String {
        let rawName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let collapsed = rawName
            .components(separatedBy: .controlCharacters)
            .joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return String((collapsed.isEmpty ? "Máy Mac" : collapsed).prefix(100))
    }

    static func normalizeKey(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: " ", with: "")
    }

    static func isProductKey(_ key: String) -> Bool {
        let normalized = normalizeKey(key)
        let pattern = "^XAA3(?:-[A-HJ-NP-Z2-9]{4}){4}$"
        return normalized.range(of: pattern, options: .regularExpression) != nil
    }

    func verifyStoredLicense(allowOfflineGrace: Bool = true) async throws -> LicenseSession {
        guard let key = storedLicenseKey else { throw LicenseError.missingKey }
        do {
            return try await verifyCurrentSession(key: key)
        } catch LicenseError.network where allowOfflineGrace {
            if let cached = cachedSession(for: key) { return cached }
            throw LicenseError.network
        }
    }

    func activate(key rawKey: String) async throws -> LicenseSession {
        let key = Self.normalizeKey(rawKey)
        guard !key.isEmpty else { throw LicenseError.missingKey }
        guard Self.isProductKey(key) else { throw LicenseError.wrongProduct }

        let records: [LicenseRecord] = try await request(
            table: "licenses",
            queryItems: [
                URLQueryItem(name: "license_key", value: "eq.\(key)"),
                URLQueryItem(name: "select", value: "*")
            ]
        )
        guard let record = records.first else { throw LicenseError.notFound }
        try validate(record)

        let currentDeviceID = deviceID
        let currentDeviceName = deviceName
        var activations = try await fetchActivations(licenseID: record.id)
        let revokedMachineID = Self.revokedDevicePrefix + currentDeviceID
        if activations.contains(where: { $0.machineID == revokedMachineID }) {
            throw LicenseError.deviceRemoved
        }
        let activeActivations = activations.filter { !$0.machineID.hasPrefix(Self.revokedDevicePrefix) }
        var currentActivation = activeActivations.first(where: { $0.machineID == currentDeviceID })

        if currentActivation == nil {
            let limit = max(1, record.maxMachines)
            guard activeActivations.count < limit else { throw LicenseError.deviceLimit(limit) }
            do {
                let created: [ActivationRecord] = try await request(
                    table: "activations",
                    method: "POST",
                    body: [
                        "license_id": record.id,
                        "machine_id": currentDeviceID,
                        "machine_name": currentDeviceName
                    ],
                    preferRepresentation: true
                )
                currentActivation = created.first
            } catch let error as LicenseError {
                // Hai lần kích hoạt đồng thời có thể đụng ràng buộc duy nhất.
                // Đọc lại để chỉ chấp nhận khi chính thiết bị này đã được ghi nhận.
                activations = try await fetchActivations(licenseID: record.id)
                if activations.contains(where: { $0.machineID == revokedMachineID }) {
                    throw LicenseError.deviceRemoved
                }
                currentActivation = activations.first(where: { $0.machineID == currentDeviceID })
                if currentActivation == nil { throw error }
            }
        }

        if let activation = currentActivation, activation.machineName != currentDeviceName {
            do {
                let _: [ActivationRecord] = try await request(
                    table: "activations",
                    queryItems: [URLQueryItem(name: "id", value: "eq.\(activation.id)")],
                    method: "PATCH",
                    body: ["machine_name": currentDeviceName],
                    preferRepresentation: true
                )
            } catch {
                // Tên máy chỉ là thông tin hiển thị; không chặn key đã hợp lệ.
            }
        }

        activeLicenseKey = key
        storeValidatedLicense(key: key, record: record)
        return LicenseSession(record: record, deviceID: currentDeviceID, deviceName: currentDeviceName, isOfflineGrace: false)
    }

    private func verifyCurrentSession(key: String) async throws -> LicenseSession {
        let records: [LicenseRecord] = try await request(
            table: "licenses",
            queryItems: [
                URLQueryItem(name: "license_key", value: "eq.\(key)"),
                URLQueryItem(name: "select", value: "*")
            ]
        )
        guard let record = records.first else { throw LicenseError.notFound }
        try validate(record)

        let currentDeviceID = deviceID
        let activations = try await fetchActivations(licenseID: record.id)
        let revokedMachineID = Self.revokedDevicePrefix + currentDeviceID
        if activations.contains(where: { $0.machineID == revokedMachineID }) {
            throw LicenseError.deviceRemoved
        }
        guard activations.contains(where: { $0.machineID == currentDeviceID }) else {
            throw LicenseError.deviceRemoved
        }

        activeLicenseKey = key
        storeValidatedLicense(key: key, record: record)
        return LicenseSession(
            record: record,
            deviceID: currentDeviceID,
            deviceName: deviceName,
            isOfflineGrace: false
        )
    }

    func clearStoredLicense() {
        activeLicenseKey = nil
        UserDefaults.standard.removeObject(forKey: cacheDefaultsKey)
    }

    private func validate(_ record: LicenseRecord) throws {
        guard Self.isProductKey(record.licenseKey) else { throw LicenseError.wrongProduct }
        guard record.isActive else { throw LicenseError.revoked }
        guard let expirationText = record.expiresAt,
              let expiration = Self.parseISO8601(expirationText) else {
            throw LicenseError.missingExpiration
        }
        if expiration <= Date() { throw LicenseError.expired(expiration) }
    }

    private func cachedSession(for key: String) -> LicenseSession? {
        guard let data = UserDefaults.standard.data(forKey: cacheDefaultsKey),
              let cached = try? JSONDecoder().decode(CachedLicense.self, from: data),
              cached.key == Self.normalizeKey(key),
              Date().timeIntervalSince(cached.validatedAt) <= offlineGraceInterval,
              (try? validate(cached.record)) != nil else { return nil }
        return LicenseSession(
            record: cached.record,
            deviceID: deviceID,
            deviceName: deviceName,
            isOfflineGrace: true
        )
    }

    private func storeValidatedLicense(key: String, record: LicenseRecord) {
        let cache = CachedLicense(key: Self.normalizeKey(key), record: record, validatedAt: Date())
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: cacheDefaultsKey)
        }
    }

    private func fetchActivations(licenseID: String) async throws -> [ActivationRecord] {
        try await request(
            table: "activations",
            queryItems: [
                URLQueryItem(name: "license_id", value: "eq.\(licenseID)"),
                URLQueryItem(name: "select", value: "*")
            ]
        )
    }

    private func request<Response: Decodable>(
        table: String,
        queryItems: [URLQueryItem] = [],
        method: String = "GET",
        body: [String: Any]? = nil,
        preferRepresentation: Bool = false
    ) async throws -> Response {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("rest/v1/\(table)"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components?.url else { throw LicenseError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 18
        request.setValue(anonymousKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(anonymousKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if preferRepresentation { request.setValue("return=representation", forHTTPHeaderField: "Prefer") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw LicenseError.network
        }
        guard let http = response as? HTTPURLResponse else { throw LicenseError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode >= 500 { throw LicenseError.network }
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = payload?["message"] as? String
                ?? payload?["details"] as? String
                ?? "Yêu cầu giấy phép không thành công (\(http.statusCode))."
            throw LicenseError.server(message)
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw LicenseError.invalidResponse
        }
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }

}
