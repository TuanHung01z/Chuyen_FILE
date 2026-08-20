import Cocoa
import ImageIO

struct ImageLoadProgress {
    let percent: Int
    let stage: String
}

enum ImageProcessor {
    private struct Component {
        var area: Int
        var minX: Int
        var minY: Int
        var maxX: Int
        var maxY: Int
        var seed: Int

        var rect: CGRect {
            CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
    }

    private struct DetectedObject {
        let rect: CGRect
        let seedX: Int
        let seedY: Int
    }

    static func loadPieces(
        from url: URL,
        splitObjects: Bool = true,
        progress: ((ImageLoadProgress) -> Void)? = nil
    ) throws -> [Piece] {
        var lastPercent = -1
        var lastStage = ""
        func report(_ percent: Int, _ stage: String) {
            let safePercent = min(100, max(0, percent))
            guard safePercent != lastPercent || stage != lastStage else { return }
            lastPercent = safePercent
            lastStage = stage
            progress?(ImageLoadProgress(percent: safePercent, stage: stage))
        }

        report(1, "Đang đọc dữ liệu ảnh…")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCache: true,
                kCGImageSourceShouldAllowFloat: true
              ] as CFDictionary) else {
            throw AppError.cannotOpenImage(url.lastPathComponent)
        }
        report(12, "Đã đọc ảnh • đang tìm vật thể…")

        let (dpiX, dpiY) = readDPI(source: source)
        let objects: [DetectedObject]
        let background: (Int, Int, Int)

        if splitObjects {
            let detected = try detectObjectRectangles(
                in: image,
                name: url.lastPathComponent,
                progress: { value in
                    report(12 + value * 38 / 100, "Đang nhận diện vật thể…")
                }
            )
            objects = detected.objects
            background = detected.background
        } else {
            objects = [DetectedObject(
                rect: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                seedX: 0,
                seedY: 0
            )]
            background = (255, 255, 255)
            report(50, "Đang chuẩn bị vật thể…")
        }

        let baseName = url.deletingPathExtension().lastPathComponent
        var pieces: [Piece] = []
        for (index, object) in objects.enumerated() {
            let pieceStart = 50 + index * 48 / max(1, objects.count)
            let pieceEnd = 50 + (index + 1) * 48 / max(1, objects.count)
            let pieceRange = max(1, pieceEnd - pieceStart)
            let pieceStage = "Đang tạo vật thể \(index + 1)/\(objects.count)…"
            report(pieceStart, pieceStage)
            let rect = object.rect
            // Detection uses a top-left origin, while CGImage cropping uses bottom-left.
            let cropRect = CGRect(
                x: rect.minX,
                y: CGFloat(image.height) - rect.maxY,
                width: rect.width,
                height: rect.height
            ).integral
            guard let cropped = image.cropping(to: cropRect) else { continue }
            let profiles = try shapeProfiles(
                in: cropped,
                background: background,
                fullRectangle: !splitObjects,
                targetSeed: splitObjects
                    ? (x: object.seedX - Int(rect.minX), y: object.seedY - Int(rect.minY))
                    : nil,
                name: url.lastPathComponent,
                progress: { value in
                    report(pieceStart + value * pieceRange / 100, pieceStage)
                }
            )
            // CGContext bitmap memory is bottom-up here, while the layout
            // engine and the preview use a top-left origin. Keep the raw mask
            // for Quartz clipping, but normalize the row/column profiles used
            // for collision detection. Without this conversion, a piece that
            // is wide at its bottom is treated as wide at its top after a 180°
            // arrangement, allowing the visible artwork to overlap.
            let layoutRows = Array(profiles.rows.reversed())
            let layoutColumns = profiles.columns.map { span -> PixelSpan? in
                guard let span else { return nil }
                return PixelSpan(
                    min: cropped.height - 1 - span.max,
                    max: cropped.height - 1 - span.min
                )
            }
            let suffix = objects.count > 1 ? " – vật thể \(index + 1)" : ""
            pieces.append(Piece(
                name: baseName + suffix,
                sourceURL: url,
                image: cropped,
                dpiX: dpiX,
                dpiY: dpiY,
                shapeRows: layoutRows,
                shapeColumns: layoutColumns,
                shapeMask: profiles.mask
            ))
            report(pieceEnd, pieceStage)
        }
        report(100, "Hoàn tất phân tích ảnh")
        return pieces
    }

    private static func readDPI(source: CGImageSource) -> (CGFloat, CGFloat) {
        guard let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (300, 300)
        }

        func number(_ value: Any?) -> CGFloat? {
            if let value = value as? NSNumber { return CGFloat(value.doubleValue) }
            if let value = value as? Double { return CGFloat(value) }
            return nil
        }

        var x = number(raw[kCGImagePropertyDPIWidth])
        var y = number(raw[kCGImagePropertyDPIHeight])

        if let tiff = raw[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            x = x ?? number(tiff[kCGImagePropertyTIFFXResolution])
            y = y ?? number(tiff[kCGImagePropertyTIFFYResolution])
        }

        let safeX = (x ?? 300) > 1 ? (x ?? 300) : 300
        let safeY = (y ?? safeX) > 1 ? (y ?? safeX) : safeX
        return (safeX, safeY)
    }

    private static func detectObjectRectangles(
        in image: CGImage,
        name: String,
        progress: ((Int) -> Void)? = nil
    ) throws -> (objects: [DetectedObject], background: (Int, Int, Int)) {
        var lastProgress = -1
        func report(_ value: Int) {
            let safeValue = min(100, max(0, value))
            guard safeValue > lastProgress else { return }
            lastProgress = safeValue
            progress?(safeValue)
        }

        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)

        report(1)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AppError.cannotReadPixels(name)
        }

        // Make row zero correspond to the top of the source image.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        report(8)

        let background = estimateBackground(pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow)
        var mask = [UInt8](repeating: 0, count: width * height)
        let tolerance = 16

        for y in 0..<height {
            report(8 + (y + 1) * 32 / max(1, height))
            let row = y * bytesPerRow
            let maskRow = y * width
            for x in 0..<width {
                let offset = row + x * 4
                let alpha = Int(pixels[offset + 3])
                if alpha < 8 { continue }
                let difference = max(
                    abs(Int(pixels[offset]) - background.0),
                    abs(Int(pixels[offset + 1]) - background.1),
                    abs(Int(pixels[offset + 2]) - background.2)
                )
                if difference > tolerance {
                    mask[maskRow + x] = 1
                }
            }
        }

        var components: [Component] = []
        var stack: [Int] = []
        stack.reserveCapacity(min(width * height, 1_000_000))

        for start in 0..<mask.count {
            if start & 0x3FFFF == 0 {
                report(40 + start * 45 / max(1, mask.count))
            }
            guard mask[start] == 1 else { continue }
            mask[start] = 2
            stack.append(start)
            var area = 0
            var minX = start % width
            var maxX = minX
            var minY = start / width
            var maxY = minY

            while let index = stack.popLast() {
                area += 1
                let x = index % width
                let y = index / width
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)

                if x > 0 {
                    let next = index - 1
                    if mask[next] == 1 { mask[next] = 2; stack.append(next) }
                }
                if x + 1 < width {
                    let next = index + 1
                    if mask[next] == 1 { mask[next] = 2; stack.append(next) }
                }
                if y > 0 {
                    let next = index - width
                    if mask[next] == 1 { mask[next] = 2; stack.append(next) }
                }
                if y + 1 < height {
                    let next = index + width
                    if mask[next] == 1 { mask[next] = 2; stack.append(next) }
                }
            }

            if area >= 32 {
                components.append(Component(
                    area: area,
                    minX: minX,
                    minY: minY,
                    maxX: maxX,
                    maxY: maxY,
                    seed: start
                ))
            }
        }
        report(90)

        guard let largestArea = components.map(\.area).max() else {
            throw AppError.noObjectFound(name)
        }

        let imageFloor = max(400, width * height / 2_000)
        let relativeFloor = max(400, largestArea / 350)
        let candidates = components.filter { $0.area >= max(imageFloor, relativeFloor) }
        // A logo or text component completely inside a garment panel is already
        // part of that panel's crop and must not be emitted as a duplicate object.
        let kept = candidates.filter { component in
            !candidates.contains { other in
                other.area > component.area && other.rect.contains(component.rect)
            }
        }

        guard !kept.isEmpty else {
            throw AppError.noObjectFound(name)
        }

        // Two pixels retain anti-aliased edges without materially changing size.
        let padding = 2
        let objects = kept.map { component -> DetectedObject in
            let minX = max(0, component.minX - padding)
            let minY = max(0, component.minY - padding)
            let maxX = min(width - 1, component.maxX + padding)
            let maxY = min(height - 1, component.maxY + padding)
            return DetectedObject(
                rect: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
                seedX: component.seed % width,
                seedY: component.seed / width
            )
        }

        let sorted = objects.sorted {
            if abs($0.rect.minY - $1.rect.minY) > 20 { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }
        report(100)
        return (sorted, background)
    }

    private static func shapeProfiles(
        in image: CGImage,
        background: (Int, Int, Int),
        fullRectangle: Bool,
        targetSeed: (x: Int, y: Int)?,
        name: String,
        progress: ((Int) -> Void)? = nil
    ) throws -> (rows: [PixelSpan?], columns: [PixelSpan?], mask: [UInt8]) {
        var lastProgress = -1
        func report(_ value: Int) {
            let safeValue = min(100, max(0, value))
            guard safeValue > lastProgress else { return }
            lastProgress = safeValue
            progress?(safeValue)
        }

        let width = image.width
        let height = image.height
        report(1)
        if fullRectangle {
            report(100)
            return (
                [PixelSpan?](repeating: PixelSpan(min: 0, max: width - 1), count: height),
                [PixelSpan?](repeating: PixelSpan(min: 0, max: height - 1), count: width),
                [UInt8](repeating: 1, count: width * height)
            )
        }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AppError.cannotReadPixels(name)
        }

        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        report(8)

        var foreground = [UInt8](repeating: 0, count: width * height)
        let tolerance = 8

        for y in 0..<height {
            report(8 + (y + 1) * 25 / max(1, height))
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                if pixels[offset + 3] < 8 { continue }
                let difference = max(
                    abs(Int(pixels[offset]) - background.0),
                    abs(Int(pixels[offset + 1]) - background.1),
                    abs(Int(pixels[offset + 2]) - background.2)
                )
                if difference > tolerance { foreground[y * width + x] = 1 }
            }
        }

        // Start from the exact connected component detected for this object.
        // Other objects may lie inside the same rectangular crop, but because
        // they are disconnected they are deliberately not added to targetMask.
        guard let targetSeed,
              targetSeed.x >= 0, targetSeed.x < width,
              targetSeed.y >= 0, targetSeed.y < height else {
            throw AppError.noObjectFound(name)
        }
        let seedIndex = targetSeed.y * width + targetSeed.x
        guard foreground[seedIndex] != 0 else {
            throw AppError.noObjectFound(name)
        }

        var targetMask = [UInt8](repeating: 0, count: width * height)
        var targetStack = [seedIndex]
        targetMask[seedIndex] = 1
        var targetCount = 0
        while let index = targetStack.popLast() {
            targetCount += 1
            if targetCount & 0x3FFFF == 0 {
                report(33 + targetCount * 22 / max(1, width * height))
            }
            let x = index % width
            let y = index / width

            func addTarget(_ next: Int) {
                if foreground[next] != 0 && targetMask[next] == 0 {
                    targetMask[next] = 1
                    targetStack.append(next)
                }
            }

            if x > 0 { addTarget(index - 1) }
            if x + 1 < width { addTarget(index + 1) }
            if y > 0 { addTarget(index - width) }
            if y + 1 < height { addTarget(index + width) }
        }
        report(55)

        // Flood the complement from the crop border. This preserves white
        // artwork/holes enclosed by the target while treating every unrelated
        // disconnected object as outside, so it cannot be duplicated in this piece.
        var outside = [UInt8](repeating: 0, count: width * height)
        var queue: [Int] = []
        queue.reserveCapacity(width * 2 + height * 2)

        func enqueue(_ index: Int) {
            if targetMask[index] == 0 && outside[index] == 0 {
                outside[index] = 1
                queue.append(index)
            }
        }

        for x in 0..<width {
            enqueue(x)
            enqueue((height - 1) * width + x)
        }
        for y in 0..<height {
            enqueue(y * width)
            enqueue(y * width + width - 1)
        }

        var cursor = 0
        while cursor < queue.count {
            let index = queue[cursor]
            cursor += 1
            let x = index % width
            let y = index / width
            if x > 0 { enqueue(index - 1) }
            if x + 1 < width { enqueue(index + 1) }
            if y > 0 { enqueue(index - width) }
            if y + 1 < height { enqueue(index + width) }
        }
        report(80)

        var shapeMask = [UInt8](repeating: 0, count: width * height)
        var rows = [PixelSpan?](repeating: nil, count: height)
        var columns = [PixelSpan?](repeating: nil, count: width)

        for y in 0..<height {
            report(80 + (y + 1) * 19 / max(1, height))
            for x in 0..<width where outside[y * width + x] == 0 {
                shapeMask[y * width + x] = 1
                if let span = rows[y] {
                    rows[y] = PixelSpan(min: min(span.min, x), max: max(span.max, x))
                } else {
                    rows[y] = PixelSpan(min: x, max: x)
                }
                if let span = columns[x] {
                    columns[x] = PixelSpan(min: min(span.min, y), max: max(span.max, y))
                } else {
                    columns[x] = PixelSpan(min: y, max: y)
                }
            }
        }

        guard rows.contains(where: { $0 != nil }) else {
            throw AppError.noObjectFound(name)
        }
        report(100)
        return (rows, columns, shapeMask)
    }

    private static func estimateBackground(
        pixels: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> (Int, Int, Int) {
        let sample = max(1, min(24, min(width, height) / 8))
        var red = 0
        var green = 0
        var blue = 0
        var count = 0

        let origins = [
            (0, 0),
            (max(0, width - sample), 0),
            (0, max(0, height - sample)),
            (max(0, width - sample), max(0, height - sample))
        ]

        for (originX, originY) in origins {
            for y in originY..<min(height, originY + sample) {
                for x in originX..<min(width, originX + sample) {
                    let offset = y * bytesPerRow + x * 4
                    red += Int(pixels[offset])
                    green += Int(pixels[offset + 1])
                    blue += Int(pixels[offset + 2])
                    count += 1
                }
            }
        }

        return (red / max(1, count), green / max(1, count), blue / max(1, count))
    }
}
