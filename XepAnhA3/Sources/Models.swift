import Cocoa

enum Rotation: Int, CaseIterable, Hashable {
    case degrees0 = 0
    case degrees90 = 90
    case degrees180 = 180
    case degrees270 = 270
}

struct PixelSpan {
    let min: Int
    let max: Int
}

struct ShapeProfile {
    let width: Int
    let height: Int
    let rows: [PixelSpan?]
    let columns: [PixelSpan?]
    let inkArea: Int

    init(width: Int, height: Int, rows: [PixelSpan?]) {
        self.width = width
        self.height = height
        self.rows = rows
        self.columns = ShapeProfile.columnEnvelopes(width: width, rows: rows)
        self.inkArea = rows.reduce(0) { total, span in
            total + (span.map { $0.max - $0.min + 1 } ?? 0)
        }
    }

    /// Derives column envelopes from the exact row spans used by collision
    /// checks. A disjoint-set "next unset" scan fills every column only twice,
    /// so this remains linear even for high-DPI production profiles.
    private static func columnEnvelopes(width: Int, rows: [PixelSpan?]) -> [PixelSpan?] {
        guard width > 0 else { return [] }

        func nextUnset(_ start: Int, parents: inout [Int]) -> Int {
            var index = start
            while parents[index] != index { index = parents[index] }
            let root = index
            index = start
            while parents[index] != index {
                let next = parents[index]
                parents[index] = root
                index = next
            }
            return root
        }

        var minimumY = [Int](repeating: -1, count: width)
        var maximumY = [Int](repeating: -1, count: width)
        var parents = Array(0...width)
        for (y, span) in rows.enumerated() {
            guard let span else { continue }
            var x = nextUnset(max(0, span.min), parents: &parents)
            let lastX = min(width - 1, span.max)
            while x <= lastX {
                minimumY[x] = y
                parents[x] = nextUnset(x + 1, parents: &parents)
                x = parents[x]
            }
        }

        parents = Array(0...width)
        for y in rows.indices.reversed() {
            guard let span = rows[y] else { continue }
            var x = nextUnset(max(0, span.min), parents: &parents)
            let lastX = min(width - 1, span.max)
            while x <= lastX {
                maximumY[x] = y
                parents[x] = nextUnset(x + 1, parents: &parents)
                x = parents[x]
            }
        }

        return (0..<width).map { x in
            guard minimumY[x] >= 0, maximumY[x] >= 0 else { return nil }
            return PixelSpan(min: minimumY[x], max: maximumY[x])
        }
    }

    func scaled(toWidth newWidth: Int, height newHeight: Int) -> ShapeProfile {
        guard newWidth != width || newHeight != height else { return self }
        let safeWidth = max(1, newWidth)
        let safeHeight = max(1, newHeight)
        let scaleX = CGFloat(safeWidth) / CGFloat(width)
        let scaleY = CGFloat(safeHeight) / CGFloat(height)
        var scaledRows = [PixelSpan?](repeating: nil, count: safeHeight)

        for y in 0..<safeHeight {
            let sourceY = min(height - 1, Int(CGFloat(y) / scaleY))
            guard let sourceSpan = rows[sourceY] else { continue }
            let minX = max(0, Int(floor(CGFloat(sourceSpan.min) * scaleX)))
            let maxX = min(safeWidth - 1, Int(ceil(CGFloat(sourceSpan.max + 1) * scaleX)) - 1)
            scaledRows[y] = PixelSpan(min: minX, max: max(minX, maxX))
        }
        return ShapeProfile(width: safeWidth, height: safeHeight, rows: scaledRows)
    }
}

final class Piece {
    private struct LayoutProfileKey: Hashable {
        let rotation: Rotation
        let width: Int
        let height: Int
    }

    let id = UUID()
    let name: String
    let sourceURL: URL
    let image: CGImage
    let dpiX: CGFloat
    let dpiY: CGFloat

    private let baseRows: [PixelSpan?]
    private let baseColumns: [PixelSpan?]
    private let baseShapeMask: [UInt8]
    private let cacheLock = NSLock()
    private var sourceProfileCache: [Rotation: ShapeProfile] = [:]
    private var layoutProfileCache: [LayoutProfileKey: ShapeProfile] = [:]
    private var imageCache: [Rotation: CGImage] = [:]
    private var maskCache: [Rotation: CGImage] = [:]
    private var transparentImageCache: [Rotation: CGImage] = [:]
    private var previewImageCache: [Rotation: CGImage] = [:]

    init(
        name: String,
        sourceURL: URL,
        image: CGImage,
        dpiX: CGFloat,
        dpiY: CGFloat,
        shapeRows: [PixelSpan?],
        shapeColumns: [PixelSpan?],
        shapeMask: [UInt8]
    ) {
        self.name = name
        self.sourceURL = sourceURL
        self.image = image
        self.dpiX = dpiX
        self.dpiY = dpiY
        let baseProfile = ShapeProfile(width: image.width, height: image.height, rows: shapeRows)
        self.baseRows = shapeRows
        self.baseColumns = baseProfile.columns
        self.baseShapeMask = shapeMask
        self.imageCache[.degrees0] = image
        self.sourceProfileCache[.degrees0] = baseProfile
    }

    var pixelWidth: Int { image.width }
    var pixelHeight: Int { image.height }

    var widthMM: CGFloat { CGFloat(pixelWidth) / dpiX * 25.4 }
    var heightMM: CGFloat { CGFloat(pixelHeight) / dpiY * 25.4 }

    func sourceProfile(rotation: Rotation) -> ShapeProfile {
        cacheLock.lock()
        let cached = sourceProfileCache[rotation]
        cacheLock.unlock()
        if let cached { return cached }

        let profile: ShapeProfile
        switch rotation {
        case .degrees0:
            profile = ShapeProfile(
                width: pixelWidth,
                height: pixelHeight,
                rows: baseRows
            )
        case .degrees90:
            let rows = baseColumns.map { span -> PixelSpan? in
                guard let span else { return nil }
                return PixelSpan(min: pixelHeight - 1 - span.max, max: pixelHeight - 1 - span.min)
            }
            profile = ShapeProfile(
                width: pixelHeight,
                height: pixelWidth,
                rows: rows
            )
        case .degrees180:
            let rows = baseRows.reversed().map { span -> PixelSpan? in
                guard let span else { return nil }
                return PixelSpan(min: pixelWidth - 1 - span.max, max: pixelWidth - 1 - span.min)
            }
            profile = ShapeProfile(
                width: pixelWidth,
                height: pixelHeight,
                rows: rows
            )
        case .degrees270:
            let rows = baseColumns.reversed().map { span -> PixelSpan? in
                guard let span else { return nil }
                return PixelSpan(min: span.min, max: span.max)
            }
            profile = ShapeProfile(
                width: pixelHeight,
                height: pixelWidth,
                rows: rows
            )
        }

        cacheLock.lock()
        sourceProfileCache[rotation] = profile
        cacheLock.unlock()
        return profile
    }

    func layoutProfile(rotation: Rotation, outputDPI: CGFloat) -> ShapeProfile {
        let targetWidth: Int
        let targetHeight: Int

        switch rotation {
        case .degrees0, .degrees180:
            targetWidth = Int((CGFloat(pixelWidth) / dpiX * outputDPI).rounded())
            targetHeight = Int((CGFloat(pixelHeight) / dpiY * outputDPI).rounded())
        case .degrees90, .degrees270:
            targetWidth = Int((CGFloat(pixelHeight) / dpiY * outputDPI).rounded())
            targetHeight = Int((CGFloat(pixelWidth) / dpiX * outputDPI).rounded())
        }

        let safeWidth = max(1, targetWidth)
        let safeHeight = max(1, targetHeight)
        let key = LayoutProfileKey(rotation: rotation, width: safeWidth, height: safeHeight)
        cacheLock.lock()
        let cached = layoutProfileCache[key]
        cacheLock.unlock()
        if let cached { return cached }

        let profile = sourceProfile(rotation: rotation).scaled(toWidth: safeWidth, height: safeHeight)
        cacheLock.lock()
        // A user can type many temporary DPI values. Keep only a small rolling
        // set of profiles per piece so live previewing cannot grow memory forever.
        if layoutProfileCache.count >= 12 {
            layoutProfileCache.removeAll(keepingCapacity: true)
        }
        layoutProfileCache[key] = profile
        cacheLock.unlock()
        return profile
    }

    func containsForeground(
        layoutX: Int,
        layoutY: Int,
        rotation: Rotation,
        outputDPI: CGFloat
    ) -> Bool {
        let layout = layoutProfile(rotation: rotation, outputDPI: outputDPI)
        guard layoutX >= 0, layoutX < layout.width,
              layoutY >= 0, layoutY < layout.height else { return false }

        let source = sourceProfile(rotation: rotation)
        let rotatedX = min(source.width - 1, layoutX * source.width / layout.width)
        let rotatedY = min(source.height - 1, layoutY * source.height / layout.height)
        let basePoint: (x: Int, y: Int)

        switch rotation {
        case .degrees0:
            basePoint = (rotatedX, rotatedY)
        case .degrees90:
            basePoint = (rotatedY, pixelHeight - 1 - rotatedX)
        case .degrees180:
            basePoint = (pixelWidth - 1 - rotatedX, pixelHeight - 1 - rotatedY)
        case .degrees270:
            basePoint = (pixelWidth - 1 - rotatedY, rotatedX)
        }

        guard basePoint.x >= 0, basePoint.x < pixelWidth,
              basePoint.y >= 0, basePoint.y < pixelHeight else { return false }
        return baseShapeMask[basePoint.y * pixelWidth + basePoint.x] != 0
    }

    func image(rotation: Rotation) -> CGImage {
        cacheLock.lock()
        let cached = imageCache[rotation]
        cacheLock.unlock()
        if let cached { return cached }
        let width = rotation == .degrees90 || rotation == .degrees270 ? image.height : image.width
        let height = rotation == .degrees90 || rotation == .degrees270 ? image.width : image.height

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: image.bitmapInfo.rawValue
        ) ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        switch rotation {
        case .degrees0:
            break
        case .degrees90:
            context.translateBy(x: CGFloat(width), y: 0)
            context.rotate(by: .pi / 2)
        case .degrees180:
            context.translateBy(x: CGFloat(width), y: CGFloat(height))
            context.rotate(by: .pi)
        case .degrees270:
            context.translateBy(x: 0, y: CGFloat(height))
            context.rotate(by: -.pi / 2)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let result = context.makeImage() ?? image
        cacheLock.lock()
        imageCache[rotation] = result
        cacheLock.unlock()
        return result
    }

    func mask(rotation: Rotation) -> CGImage {
        cacheLock.lock()
        let cached = maskCache[rotation]
        cacheLock.unlock()
        if let cached { return cached }
        let profile = sourceProfile(rotation: rotation)
        // Quartz image masks use 0 for visible and 255 for clipped-out pixels.
        var bytes = [UInt8](repeating: UInt8.max, count: profile.width * profile.height)

        for y in 0..<pixelHeight {
            for x in 0..<pixelWidth where baseShapeMask[y * pixelWidth + x] != 0 {
                let target: (x: Int, y: Int)
                switch rotation {
                case .degrees0:
                    target = (x, y)
                case .degrees90:
                    target = (pixelHeight - 1 - y, x)
                case .degrees180:
                    target = (pixelWidth - 1 - x, pixelHeight - 1 - y)
                case .degrees270:
                    target = (y, pixelWidth - 1 - x)
                }
                // The detected mask uses a top-left origin, while a Quartz mask
                // supplied to CGContext.clip uses bottom-up bitmap rows.
                let bitmapY = profile.height - 1 - target.y
                bytes[bitmapY * profile.width + target.x] = 0
            }
        }

        let data = Data(bytes) as CFData
        let provider = CGDataProvider(data: data)!
        let mask = CGImage(
            maskWidth: profile.width,
            height: profile.height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: profile.width,
            provider: provider,
            decode: nil,
            shouldInterpolate: false
        )!
        cacheLock.lock()
        maskCache[rotation] = mask
        cacheLock.unlock()
        return mask
    }

    func transparentImage(rotation: Rotation) -> CGImage {
        cacheLock.lock()
        let cached = transparentImageCache[rotation]
        cacheLock.unlock()
        if let cached { return cached }

        let baseTransparent: CGImage
        cacheLock.lock()
        let cachedBase = transparentImageCache[.degrees0]
        cacheLock.unlock()
        if let cachedBase {
            baseTransparent = cachedBase
        } else {
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard let baseContext = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return image }
            baseContext.clip(to: rect, mask: mask(rotation: .degrees0))
            baseContext.draw(image, in: rect)
            baseTransparent = baseContext.makeImage() ?? image
            cacheLock.lock()
            transparentImageCache[.degrees0] = baseTransparent
            cacheLock.unlock()
        }

        guard rotation != .degrees0 else { return baseTransparent }
        let width = rotation == .degrees90 || rotation == .degrees270 ? baseTransparent.height : baseTransparent.width
        let height = rotation == .degrees90 || rotation == .degrees270 ? baseTransparent.width : baseTransparent.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return baseTransparent }

        switch rotation {
        case .degrees0:
            break
        case .degrees90:
            context.translateBy(x: CGFloat(width), y: 0)
            context.rotate(by: .pi / 2)
        case .degrees180:
            context.translateBy(x: CGFloat(width), y: CGFloat(height))
            context.rotate(by: .pi)
        case .degrees270:
            context.translateBy(x: 0, y: CGFloat(height))
            context.rotate(by: -.pi / 2)
        }
        context.draw(baseTransparent, in: CGRect(x: 0, y: 0, width: baseTransparent.width, height: baseTransparent.height))
        let result = context.makeImage() ?? baseTransparent
        cacheLock.lock()
        transparentImageCache[rotation] = result
        cacheLock.unlock()
        return result
    }

    /// A screen-sized transparent image avoids building and rotating the full
    /// production bitmap every time a placement first appears in the preview.
    /// Full-resolution data is still used unchanged by PDF/TIFF export.
    func previewImage(rotation: Rotation) -> CGImage {
        cacheLock.lock()
        let cached = previewImageCache[rotation]
        cacheLock.unlock()
        if let cached { return cached }

        let basePreview: CGImage
        cacheLock.lock()
        let cachedBase = previewImageCache[.degrees0]
        cacheLock.unlock()
        if let cachedBase {
            basePreview = cachedBase
        } else {
            let maximumDimension = 1_200
            let scale = min(1, CGFloat(maximumDimension) / CGFloat(max(pixelWidth, pixelHeight)))
            let width = max(1, Int((CGFloat(pixelWidth) * scale).rounded()))
            let height = max(1, Int((CGFloat(pixelHeight) * scale).rounded()))
            var maskBytes = [UInt8](repeating: UInt8.max, count: width * height)

            for targetY in 0..<height {
                let sourceY = min(pixelHeight - 1, Int(CGFloat(targetY) / scale))
                let sourceRow = sourceY * pixelWidth
                let bitmapRow = (height - 1 - targetY) * width
                for targetX in 0..<width {
                    let sourceX = min(pixelWidth - 1, Int(CGFloat(targetX) / scale))
                    if baseShapeMask[sourceRow + sourceX] != 0 {
                        maskBytes[bitmapRow + targetX] = 0
                    }
                }
            }

            let provider = CGDataProvider(data: Data(maskBytes) as CFData)!
            let previewMask = CGImage(
                maskWidth: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: width,
                provider: provider,
                decode: nil,
                shouldInterpolate: false
            )!
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return image }
            context.interpolationQuality = .high
            context.clip(to: rect, mask: previewMask)
            context.draw(image, in: rect)
            basePreview = context.makeImage() ?? image
            cacheLock.lock()
            previewImageCache[.degrees0] = basePreview
            cacheLock.unlock()
        }

        guard rotation != .degrees0 else { return basePreview }
        let width = rotation == .degrees90 || rotation == .degrees270 ? basePreview.height : basePreview.width
        let height = rotation == .degrees90 || rotation == .degrees270 ? basePreview.width : basePreview.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return basePreview }

        switch rotation {
        case .degrees0:
            break
        case .degrees90:
            context.translateBy(x: CGFloat(width), y: 0)
            context.rotate(by: .pi / 2)
        case .degrees180:
            context.translateBy(x: CGFloat(width), y: CGFloat(height))
            context.rotate(by: .pi)
        case .degrees270:
            context.translateBy(x: 0, y: CGFloat(height))
            context.rotate(by: -.pi / 2)
        }
        context.interpolationQuality = .high
        context.draw(basePreview, in: CGRect(x: 0, y: 0, width: basePreview.width, height: basePreview.height))
        let result = context.makeImage() ?? basePreview
        cacheLock.lock()
        previewImageCache[rotation] = result
        cacheLock.unlock()
        return result
    }
}

enum PaperSize: String, CaseIterable {
    case a3 = "A3"
    case a4 = "A4"

    var portraitWidthMM: CGFloat {
        switch self {
        case .a3: return 297
        case .a4: return 210
        }
    }

    var portraitHeightMM: CGFloat {
        switch self {
        case .a3: return 420
        case .a4: return 297
        }
    }
}

struct PageSpec: Equatable {
    var paperSize: PaperSize = .a3
    var landscape: Bool
    var dpi: CGFloat
    var marginMM: CGFloat
    var gapMM: CGFloat
    var allowRotation: Bool

    var paperName: String { paperSize.rawValue }
    var widthMM: CGFloat { landscape ? paperSize.portraitHeightMM : paperSize.portraitWidthMM }
    var heightMM: CGFloat { landscape ? paperSize.portraitWidthMM : paperSize.portraitHeightMM }
    var pixelWidth: Int { Int((widthMM / 25.4 * dpi).rounded()) }
    var pixelHeight: Int { Int((heightMM / 25.4 * dpi).rounded()) }
    var marginPixels: Int { Int((marginMM / 25.4 * dpi).rounded()) }
    var gapPixels: Int { Int((gapMM / 25.4 * dpi).rounded()) }
}

struct Placement {
    let piece: Piece
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let rotation: Rotation
}

struct LayoutPage {
    var placements: [Placement]

    @discardableResult
    mutating func movePlacement(
        pieceID: UUID,
        toX requestedX: Int,
        y requestedY: Int,
        within spec: PageSpec
    ) -> Bool {
        guard let index = placements.firstIndex(where: { $0.piece.id == pieceID }) else {
            return false
        }

        let placement = placements[index]
        let minimumX = spec.marginPixels
        let minimumY = spec.marginPixels
        let maximumX = max(minimumX, spec.pixelWidth - spec.marginPixels - placement.width)
        let maximumY = max(minimumY, spec.pixelHeight - spec.marginPixels - placement.height)
        let x = min(maximumX, max(minimumX, requestedX))
        let y = min(maximumY, max(minimumY, requestedY))
        guard x != placement.x || y != placement.y else { return false }

        placements[index] = Placement(
            piece: placement.piece,
            x: x,
            y: y,
            width: placement.width,
            height: placement.height,
            rotation: placement.rotation
        )
        return true
    }
}

enum AppError: LocalizedError {
    case cannotOpenImage(String)
    case cannotReadPixels(String)
    case noObjectFound(String)
    case objectTooLarge(String, CGFloat, CGFloat, String)
    case cannotCreateOutput
    case cannotWriteOutput

    var errorDescription: String? {
        switch self {
        case .cannotOpenImage(let name):
            return "Không thể mở ảnh “\(name)”."
        case .cannotReadPixels(let name):
            return "Không thể đọc dữ liệu điểm ảnh của “\(name)”."
        case .noObjectFound(let name):
            return "Không tìm thấy vật thể trên nền của “\(name)”."
        case .objectTooLarge(let name, let width, let height, let paperName):
            return String(format: "Vật thể “%@” (%.1f × %.1f mm) lớn hơn vùng in %@. Ứng dụng không tự thu nhỏ.", name, width, height, paperName)
        case .cannotCreateOutput:
            return "Không thể tạo tệp đầu ra."
        case .cannotWriteOutput:
            return "Không thể ghi tệp đầu ra."
        }
    }
}
