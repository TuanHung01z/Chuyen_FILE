import Foundation

enum GoogleDriveDownloadError: LocalizedError {
    case invalidLink
    case folderUnavailable
    case folderEmpty
    case permissionDenied
    case invalidResponse
    case fileTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return "Link Google Drive không hợp lệ. Hãy dán link chia sẻ của một tệp ảnh hoặc một thư mục ảnh."
        case .folderUnavailable:
            return "Không thể đọc thư mục Google Drive. Hãy bật quyền “Bất kỳ ai có đường liên kết” cho thư mục."
        case .folderEmpty:
            return "Thư mục Google Drive không có tệp ảnh TIFF, PNG, JPG, BMP, GIF hoặc HEIC được hỗ trợ."
        case .permissionDenied:
            return "Không thể tải tệp. Hãy bật quyền “Bất kỳ ai có đường liên kết” và cho phép người xem tải xuống."
        case .invalidResponse:
            return "Google Drive không trả về tệp ảnh hợp lệ. Hãy kiểm tra lại link và quyền chia sẻ."
        case .fileTooLarge:
            return "Một tệp Google Drive vượt quá giới hạn tải 2 GB của phần mềm."
        }
    }
}

struct GoogleDriveDownloadProgress {
    let percent: Int
    let message: String
}

enum GoogleDriveTarget: Equatable {
    case file(id: String)
    case folder(id: String)
}

struct GoogleDriveFile: Equatable {
    let id: String
    let name: String?
    let mimeType: String?
    let size: Int64?
}

enum GoogleDriveLinkParser {
    static func target(from input: String) throws -> GoogleDriveTarget {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw GoogleDriveDownloadError.invalidLink }

        if isValidID(value) {
            return .file(id: value)
        }

        guard let components = URLComponents(string: value),
              let host = components.host?.lowercased() else {
            throw GoogleDriveDownloadError.invalidLink
        }
        let acceptedHosts = ["drive.google.com", "drive.usercontent.google.com"]
        guard acceptedHosts.contains(host) else {
            throw GoogleDriveDownloadError.invalidLink
        }

        let pathParts = components.path.split(separator: "/").map(String.init)
        if let folderMarker = pathParts.firstIndex(where: { $0.lowercased() == "folders" }),
           pathParts.indices.contains(folderMarker + 1),
           isValidID(pathParts[folderMarker + 1]) {
            return .folder(id: pathParts[folderMarker + 1])
        }
        if let fileMarker = pathParts.firstIndex(where: { $0.lowercased() == "d" }),
           pathParts.indices.contains(fileMarker + 1),
           isValidID(pathParts[fileMarker + 1]) {
            return .file(id: pathParts[fileMarker + 1])
        }
        if let queryID = components.queryItems?.first(where: { $0.name.lowercased() == "id" })?.value,
           isValidID(queryID) {
            return .file(id: queryID)
        }
        throw GoogleDriveDownloadError.invalidLink
    }

    static func fileID(from input: String) throws -> String {
        guard case let .file(id) = try target(from: input) else {
            throw GoogleDriveDownloadError.invalidLink
        }
        return id
    }

    private static func isValidID(_ value: String) -> Bool {
        guard value.count >= 10 else { return false }
        return value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-"
        }
    }
}

@MainActor
final class GoogleDriveDownloader {
    private static let maximumBytes: Int64 = 2 * 1_024 * 1_024 * 1_024
    private static let maximumConcurrentDownloads = 4

    func downloadAll(
        from input: String,
        progress: @escaping @MainActor (GoogleDriveDownloadProgress) -> Void
    ) async throws -> [URL] {
        let target = try GoogleDriveLinkParser.target(from: input)
        progress(.init(
            percent: 0,
            message: target.isFolder ? "Đang đọc danh sách ảnh trong thư mục Google Drive…" : "Đang kết nối Google Drive…"
        ))
        let files = try await resolveFiles(for: target)
        guard !files.isEmpty else { throw GoogleDriveDownloadError.folderEmpty }
        if files.contains(where: { ($0.size ?? 0) > Self.maximumBytes }) {
            throw GoogleDriveDownloadError.fileTooLarge
        }

        let tracker = GoogleDriveBatchProgress(files: files, progress: progress)
        var results = Array<URL?>(repeating: nil, count: files.count)
        let firstBatchCount = min(Self.maximumConcurrentDownloads, files.count)

        try await withThrowingTaskGroup(of: (Int, URL).self) { group in
            for index in 0..<firstBatchCount {
                group.addTask { @MainActor [self] in
                    try await downloadResult(at: index, files: files, tracker: tracker)
                }
            }

            var nextIndex = firstBatchCount
            while let (index, url) = try await group.next() {
                results[index] = url
                if nextIndex < files.count {
                    let scheduledIndex = nextIndex
                    nextIndex += 1
                    group.addTask { @MainActor [self] in
                        try await downloadResult(at: scheduledIndex, files: files, tracker: tracker)
                    }
                }
            }
        }

        let urls = try results.map { url -> URL in
            guard let url else { throw GoogleDriveDownloadError.invalidResponse }
            return url
        }
        tracker.complete()
        return urls
    }

    func download(
        from input: String,
        progress: @escaping @MainActor (GoogleDriveDownloadProgress) -> Void
    ) async throws -> URL {
        guard let first = try await downloadAll(from: input, progress: progress).first else {
            throw GoogleDriveDownloadError.invalidResponse
        }
        return first
    }

    func resolveFiles(from input: String) async throws -> [GoogleDriveFile] {
        try await resolveFiles(for: GoogleDriveLinkParser.target(from: input))
    }

    private func resolveFiles(for target: GoogleDriveTarget) async throws -> [GoogleDriveFile] {
        switch target {
        case let .file(id):
            return [GoogleDriveFile(id: id, name: nil, mimeType: nil, size: nil)]
        case let .folder(id):
            guard let url = URL(string: "https://drive.google.com/drive/folders/\(id)") else {
                throw GoogleDriveDownloadError.invalidLink
            }
            let request = URLRequest(url: url)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 60
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8) else {
                throw GoogleDriveDownloadError.folderUnavailable
            }
            let files = try Self.parsePublicFolderHTML(html)
            guard !files.isEmpty else { throw GoogleDriveDownloadError.folderEmpty }
            return files
        }
    }

    static func parsePublicFolderHTML(_ html: String) throws -> [GoogleDriveFile] {
        let marker = "window['_DRIVE_ivd'] = '"
        guard let markerRange = html.range(of: marker),
              let end = html[markerRange.upperBound...].firstIndex(of: "'") else {
            throw GoogleDriveDownloadError.folderUnavailable
        }
        let encoded = String(html[markerRange.upperBound..<end])
        let decoded = decodeJavaScriptString(encoded)
        guard let data = decoded.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let entries = root.first as? [Any] else {
            throw GoogleDriveDownloadError.folderUnavailable
        }

        var files: [GoogleDriveFile] = []
        for rawEntry in entries {
            guard let entry = rawEntry as? [Any], entry.count > 13,
                  let id = entry[0] as? String,
                  let name = entry[2] as? String,
                  let mimeType = entry[3] as? String,
                  isSupported(name: name, mimeType: mimeType) else { continue }
            let size: Int64?
            if let number = entry[13] as? NSNumber {
                size = number.int64Value
            } else if let value = entry[13] as? String {
                size = Int64(value)
            } else {
                size = nil
            }
            files.append(.init(id: id, name: name, mimeType: mimeType, size: size))
        }
        return files.sorted {
            ($0.name ?? $0.id).localizedStandardCompare($1.name ?? $1.id) == .orderedAscending
        }
    }

    private static func decodeJavaScriptString(_ encoded: String) -> String {
        var decoded = ""
        var index = encoded.startIndex
        while index < encoded.endIndex {
            guard encoded[index] == "\\" else {
                decoded.append(encoded[index])
                index = encoded.index(after: index)
                continue
            }
            let slash = index
            index = encoded.index(after: index)
            guard index < encoded.endIndex else {
                decoded.append("\\")
                break
            }
            let escape = encoded[index]
            if escape == "x" || escape == "u" {
                let digits = escape == "x" ? 2 : 4
                let hexStart = encoded.index(after: index)
                var hexEnd = hexStart
                var valid = true
                for _ in 0..<digits {
                    guard hexEnd < encoded.endIndex else { valid = false; break }
                    hexEnd = encoded.index(after: hexEnd)
                }
                if valid,
                   let value = UInt32(encoded[hexStart..<hexEnd], radix: 16),
                   let scalar = UnicodeScalar(value) {
                    decoded.append(String(scalar))
                    index = hexEnd
                    continue
                }
            } else if escape == "=" {
                decoded.append("=")
                index = encoded.index(after: index)
                continue
            }
            decoded.append(contentsOf: encoded[slash...index])
            index = encoded.index(after: index)
        }
        return decoded
    }

    private static func isSupported(name: String, mimeType: String) -> Bool {
        let supportedMIMEs = [
            "image/tiff", "image/png", "image/jpeg", "image/bmp", "image/gif", "image/heic", "image/heif"
        ]
        if supportedMIMEs.contains(mimeType.lowercased()) { return true }
        let supportedExtensions = ["tif", "tiff", "png", "jpg", "jpeg", "bmp", "gif", "heic", "heif"]
        return supportedExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private func download(
        file: GoogleDriveFile,
        progress: @escaping @MainActor (GoogleDriveDownloadProgress) -> Void
    ) async throws -> URL {
        var components = URLComponents(string: "https://drive.usercontent.google.com/download")!
        components.queryItems = [
            URLQueryItem(name: "id", value: file.id),
            URLQueryItem(name: "export", value: "download"),
            URLQueryItem(name: "confirm", value: "t")
        ]
        guard let downloadURL = components.url else {
            throw GoogleDriveDownloadError.invalidLink
        }

        return try await withCheckedThrowingContinuation { continuation in
            let delegate = GoogleDriveDownloadDelegate(
                fileID: file.id,
                preferredFilename: file.name,
                maximumBytes: Self.maximumBytes,
                progress: progress,
                continuation: continuation
            )
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 60 * 60
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            delegate.session = session
            session.downloadTask(with: downloadURL).resume()
        }
    }

    private func downloadResult(
        at index: Int,
        files: [GoogleDriveFile],
        tracker: GoogleDriveBatchProgress
    ) async throws -> (Int, URL) {
        let file = files[index]
        if let cached = Self.cachedURL(for: file) {
            tracker.update(index: index, value: .init(percent: 100, message: "Đã có trong bộ nhớ đệm"))
            return (index, cached)
        }
        let url = try await download(file: file) { value in
            tracker.update(index: index, value: value)
        }
        return (index, url)
    }

    private static func cachedURL(for file: GoogleDriveFile) -> URL? {
        let manager = FileManager.default
        let directories = [
            GoogleDriveCache.directory(for: file.id),
            manager.temporaryDirectory
                .appendingPathComponent("XepAnhA3-GoogleDrive", isDirectory: true)
                .appendingPathComponent(file.id, isDirectory: true)
        ]
        for directory in directories {
            let candidate: URL?
            if let name = file.name {
                candidate = directory.appendingPathComponent(
                    GoogleDriveCache.sanitizedFilename(name, fileID: file.id, mimeType: file.mimeType)
                )
            } else {
                candidate = try? manager.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ).first
            }
            guard let candidate,
                  manager.fileExists(atPath: candidate.path),
                  let attributes = try? manager.attributesOfItem(atPath: candidate.path),
                  let actualSize = attributes[.size] as? NSNumber,
                  actualSize.int64Value > 0 else { continue }
            if let expectedSize = file.size, expectedSize > 0, actualSize.int64Value != expectedSize {
                continue
            }
            return candidate
        }
        return nil
    }
}

@MainActor
private final class GoogleDriveBatchProgress {
    private let files: [GoogleDriveFile]
    private let weights: [Double]
    private let totalWeight: Double
    private let progress: @MainActor (GoogleDriveDownloadProgress) -> Void
    private var fractions: [Double]
    private var isCompleted = false

    init(
        files: [GoogleDriveFile],
        progress: @escaping @MainActor (GoogleDriveDownloadProgress) -> Void
    ) {
        self.files = files
        let useKnownSizes = files.allSatisfy { ($0.size ?? 0) > 0 }
        self.weights = files.map { useKnownSizes ? Double($0.size ?? 1) : 1 }
        self.totalWeight = self.weights.reduce(0, +)
        self.progress = progress
        self.fractions = Array(repeating: 0, count: files.count)
    }

    func update(index: Int, value: GoogleDriveDownloadProgress) {
        guard !isCompleted else { return }
        fractions[index] = max(fractions[index], min(1, Double(value.percent) / 100))
        let weightedProgress = zip(weights, fractions).reduce(0) { partial, pair in
            partial + pair.0 * pair.1
        }
        let rawPercent = totalWeight > 0 ? weightedProgress / totalWeight * 100 : 0
        let visiblePercent = rawPercent > 0 ? max(1, Int(rawPercent.rounded(.up))) : 0
        let finished = fractions.filter { $0 >= 1 }.count
        let displayName = files[index].name ?? "Ảnh \(index + 1)"
        let detail = value.message.split(separator: "\n", omittingEmptySubsequences: true).last.map(String.init)
        let suffix = detail.map { "\n\(displayName): \($0)" } ?? ""
        progress(.init(
            percent: min(99, visiblePercent),
            message: "Đang tải song song • \(finished)/\(files.count) ảnh xong\(suffix)"
        ))
    }

    func complete() {
        isCompleted = true
        progress(.init(percent: 100, message: "Đã sẵn sàng \(files.count) ảnh từ Google Drive"))
    }
}

private enum GoogleDriveCache {
    static func directory(for fileID: String) -> URL {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root
            .appendingPathComponent("XepAnhA3-GoogleDrive", isDirectory: true)
            .appendingPathComponent(fileID, isDirectory: true)
    }

    static func sanitizedFilename(_ rawName: String, fileID: String, mimeType: String?) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:\0")
        let cleaned = rawName
            .components(separatedBy: forbidden)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty, cleaned.lowercased() != "download" {
            return cleaned
        }
        let fileExtension: String
        switch mimeType?.lowercased() {
        case "image/tiff": fileExtension = "tif"
        case "image/png": fileExtension = "png"
        case "image/jpeg": fileExtension = "jpg"
        case "image/bmp": fileExtension = "bmp"
        case "image/gif": fileExtension = "gif"
        case "image/heic", "image/heif": fileExtension = "heic"
        default: fileExtension = "img"
        }
        return "GoogleDrive-\(fileID).\(fileExtension)"
    }
}

private extension GoogleDriveTarget {
    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}

private final class GoogleDriveDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let fileID: String
    private let preferredFilename: String?
    private let maximumBytes: Int64
    private let progress: @MainActor (GoogleDriveDownloadProgress) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var downloadedURL: URL?
    private var downloadError: Error?
    var session: URLSession?

    init(
        fileID: String,
        preferredFilename: String?,
        maximumBytes: Int64,
        progress: @escaping @MainActor (GoogleDriveDownloadProgress) -> Void,
        continuation: CheckedContinuation<URL, Error>
    ) {
        self.fileID = fileID
        self.preferredFilename = preferredFilename
        self.maximumBytes = maximumBytes
        self.progress = progress
        self.continuation = continuation
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maximumBytes {
            downloadError = GoogleDriveDownloadError.fileTooLarge
            downloadTask.cancel()
            return
        }
        let percent: Int
        if totalBytesExpectedToWrite > 0 {
            percent = min(99, max(1, Int(totalBytesWritten * 100 / totalBytesExpectedToWrite)))
        } else {
            percent = min(90, max(1, Int(totalBytesWritten / (2 * 1_024 * 1_024)) + 1))
        }
        let downloadedMB = Double(totalBytesWritten) / 1_048_576
        Task { @MainActor [progress] in
            progress(.init(percent: percent, message: String(format: "%.1f MB", downloadedMB)))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  (200...299).contains(response.statusCode) else {
                throw GoogleDriveDownloadError.permissionDenied
            }
            if response.expectedContentLength > maximumBytes {
                throw GoogleDriveDownloadError.fileTooLarge
            }
            let mimeType = response.mimeType?.lowercased() ?? ""
            if mimeType.contains("text/html") || mimeType.contains("text/plain") {
                throw GoogleDriveDownloadError.permissionDenied
            }

            let destination = try makeDestinationURL(response: response)
            let manager = FileManager.default
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if manager.fileExists(atPath: destination.path) {
                try manager.removeItem(at: destination)
            }
            try manager.copyItem(at: location, to: destination)
            downloadedURL = destination
        } catch {
            downloadError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer {
            continuation = nil
            self.session?.finishTasksAndInvalidate()
            self.session = nil
        }
        guard let continuation else { return }
        if let downloadError {
            continuation.resume(throwing: downloadError)
        } else if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                continuation.resume(throwing: GoogleDriveDownloadError.fileTooLarge)
            } else {
                continuation.resume(throwing: error)
            }
        } else if let downloadedURL {
            continuation.resume(returning: downloadedURL)
        } else {
            continuation.resume(throwing: GoogleDriveDownloadError.invalidResponse)
        }
    }

    private func makeDestinationURL(response: HTTPURLResponse) throws -> URL {
        let rawName = preferredFilename ?? response.suggestedFilename?.removingPercentEncoding ?? ""
        let safeName = GoogleDriveCache.sanitizedFilename(rawName, fileID: fileID, mimeType: response.mimeType)
        return GoogleDriveCache.directory(for: fileID)
            .appendingPathComponent(safeName, isDirectory: false)
    }
}
