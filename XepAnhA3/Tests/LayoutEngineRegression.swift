import Cocoa

@main
enum LayoutEngineRegression {
    static func main() throws {
        paperSizesUseISOPhysicalDimensions()
        try a4LayoutKeepsPhysicalScaleAndPaginates()
        try exportedA4FilesHaveCorrectDimensions()
        try fourPieceGridBalancesWidePanels()
        try fourPieceGridNestsComplementaryContours()
        try fourPieceGridAvoidsCentralDiamond()
        try oneMillimetreGapIsHonored()
        previewUsesScreenSizedRaster()
        manualMoveStaysWithinPrintableArea()
        foregroundHitTestingFollowsRotation()
        print("LayoutEngine regression tests passed")
    }

    private static func paperSizesUseISOPhysicalDimensions() {
        let a3Portrait = PageSpec(
            paperSize: .a3,
            landscape: false,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 1,
            allowRotation: true
        )
        let a3Landscape = PageSpec(
            paperSize: .a3,
            landscape: true,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 1,
            allowRotation: true
        )
        let a4Portrait = PageSpec(
            paperSize: .a4,
            landscape: false,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 1,
            allowRotation: true
        )
        let a4Landscape = PageSpec(
            paperSize: .a4,
            landscape: true,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 1,
            allowRotation: true
        )

        precondition(a3Portrait.widthMM == 297 && a3Portrait.heightMM == 420)
        precondition(a3Landscape.widthMM == 420 && a3Landscape.heightMM == 297)
        precondition(a4Portrait.widthMM == 210 && a4Portrait.heightMM == 297)
        precondition(a4Landscape.widthMM == 297 && a4Landscape.heightMM == 210)
        precondition(a4Portrait.pixelWidth == 210 && a4Portrait.pixelHeight == 297)
    }

    private static func a4LayoutKeepsPhysicalScaleAndPaginates() throws {
        let source = URL(fileURLWithPath: "/tmp/a4-physical-scale.tif")
        let pieces = [
            makePiece(name: "a4-piece-1", widthMM: 120, heightMM: 200, source: source),
            makePiece(name: "a4-piece-2", widthMM: 120, heightMM: 200, source: source)
        ]
        let spec = PageSpec(
            paperSize: .a4,
            landscape: false,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 1,
            allowRotation: true
        )

        let pages = try LayoutEngine.arrange(pieces: pieces, spec: spec)
        precondition(pages.count == 2, "Two 120 × 200 mm pieces must use two A4 pages")
        for placement in pages.flatMap(\.placements) {
            precondition(placement.width == 120 && placement.height == 200)
        }
    }

    private static func exportedA4FilesHaveCorrectDimensions() throws {
        let spec = PageSpec(
            paperSize: .a4,
            landscape: false,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 1,
            allowRotation: true
        )
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xep-anh-a4-\(UUID().uuidString)")
        let pdfURL = baseURL.appendingPathExtension("pdf")
        let tiffURL = baseURL.appendingPathExtension("tif")
        defer {
            try? FileManager.default.removeItem(at: pdfURL)
            try? FileManager.default.removeItem(at: tiffURL)
        }

        let pages = [LayoutPage(placements: [])]
        try Exporter.writePDF(pages: pages, spec: spec, to: pdfURL)
        try Exporter.writeTIFF(pages: pages, spec: spec, to: tiffURL)

        guard let document = CGPDFDocument(pdfURL as CFURL),
              let page = document.page(at: 1) else {
            preconditionFailure("The A4 PDF must contain one page")
        }
        let mediaBox = page.getBoxRect(.mediaBox)
        let expectedWidth = spec.widthMM / 25.4 * 72
        let expectedHeight = spec.heightMM / 25.4 * 72
        precondition(abs(mediaBox.width - expectedWidth) < 0.01)
        precondition(abs(mediaBox.height - expectedHeight) < 0.01)

        guard let source = CGImageSourceCreateWithURL(tiffURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            preconditionFailure("The A4 TIFF must contain one page")
        }
        precondition(image.width == spec.pixelWidth && image.height == spec.pixelHeight)
    }

    private static func previewUsesScreenSizedRaster() {
        let piece = makePiece(
            name: "large-preview",
            widthMM: 2_000,
            heightMM: 1_000,
            source: URL(fileURLWithPath: "/tmp/large-preview.tif")
        )
        let upright = piece.previewImage(rotation: .degrees0)
        precondition(upright.width == 1_200 && upright.height == 600)

        let rotated = piece.previewImage(rotation: .degrees90)
        precondition(rotated.width == 600 && rotated.height == 1_200)
    }

    private static func manualMoveStaysWithinPrintableArea() {
        let piece = makePiece(
            name: "movable",
            widthMM: 40,
            heightMM: 50,
            source: URL(fileURLWithPath: "/tmp/movable.tif")
        )
        let spec = PageSpec(
            landscape: false,
            dpi: 25.4,
            marginMM: 10,
            gapMM: 3,
            allowRotation: true
        )
        var page = LayoutPage(placements: [Placement(
            piece: piece,
            x: 20,
            y: 20,
            width: 40,
            height: 50,
            rotation: .degrees0
        )])

        precondition(page.movePlacement(pieceID: piece.id, toX: -500, y: -500, within: spec))
        precondition(page.placements[0].x == 10 && page.placements[0].y == 10)
        precondition(page.movePlacement(pieceID: piece.id, toX: 5_000, y: 5_000, within: spec))
        precondition(page.placements[0].x == 247 && page.placements[0].y == 360)
    }

    private static func foregroundHitTestingFollowsRotation() {
        let width = 2
        let height = 3
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let piece = Piece(
            name: "hit-test",
            sourceURL: URL(fileURLWithPath: "/tmp/hit-test.tif"),
            image: context.makeImage()!,
            dpiX: 25.4,
            dpiY: 25.4,
            shapeRows: [PixelSpan(min: 0, max: 0), nil, nil],
            shapeColumns: [PixelSpan(min: 0, max: 0), nil],
            shapeMask: [1, 0, 0, 0, 0, 0]
        )

        precondition(piece.containsForeground(layoutX: 0, layoutY: 0, rotation: .degrees0, outputDPI: 25.4))
        precondition(piece.containsForeground(layoutX: 2, layoutY: 0, rotation: .degrees90, outputDPI: 25.4))
        precondition(piece.containsForeground(layoutX: 1, layoutY: 2, rotation: .degrees180, outputDPI: 25.4))
        precondition(piece.containsForeground(layoutX: 0, layoutY: 1, rotation: .degrees270, outputDPI: 25.4))
    }

    private static func fourPieceGridBalancesWidePanels() throws {
        let source = URL(fileURLWithPath: "/tmp/four-panels.tif")
        let pieces = [
            makePiece(name: "wide-1", widthMM: 146.0, heightMM: 194.7, source: source),
            makePiece(name: "narrow-1", widthMM: 131.9, heightMM: 206.8, source: source),
            makePiece(name: "narrow-2", widthMM: 131.9, heightMM: 206.8, source: source),
            makePiece(name: "wide-2", widthMM: 146.0, heightMM: 194.7, source: source)
        ]
        let spec = PageSpec(
            landscape: false,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 3,
            allowRotation: true
        )

        let pages = try LayoutEngine.arrange(pieces: pieces, spec: spec)
        precondition(pages.count == 1, "Four panels should fit on one A3 page")
        precondition(pages[0].placements.count == 4, "All four panels should be placed")

        let minX = pages[0].placements.map(\.x).min()!
        let maxX = pages[0].placements.map { $0.x + $0.width }.max()!
        let minimumEdgeClearance = min(minX, spec.pixelWidth - maxX)
        let threeMillimetres = Int((3.0 * spec.dpi / 25.4).rounded())
        precondition(
            minimumEdgeClearance >= threeMillimetres,
            "Wide panels must be split between rows so the layout keeps useful side clearance"
        )
    }

    private static func fourPieceGridNestsComplementaryContours() throws {
        let source = URL(fileURLWithPath: "/tmp/four-curved-panels.tif")
        let width = 140
        let height = 190
        let rightTaper = (0..<height).map { y -> PixelSpan? in
            let edge = width - 1 - y * 70 / (height - 1)
            return PixelSpan(min: 0, max: edge)
        }
        let leftTaper = (0..<height).map { y -> PixelSpan? in
            let edge = 70 - y * 70 / (height - 1)
            return PixelSpan(min: edge, max: width - 1)
        }
        // The source order deliberately puts two matching outer edges next to
        // each other. A rectangular 2x2 grid keeps them that way and wastes
        // about 70 mm per row; contour scoring must discover 1+3 and 2+4.
        let pieces = [
            makePiece(name: "left-1", rows: rightTaper, width: width, source: source),
            makePiece(name: "left-2", rows: rightTaper, width: width, source: source),
            makePiece(name: "right-1", rows: leftTaper, width: width, source: source),
            makePiece(name: "right-2", rows: leftTaper, width: width, source: source)
        ]
        let spec = PageSpec(
            landscape: false,
            dpi: 150,
            marginMM: 0,
            gapMM: 3,
            allowRotation: true
        )

        let pages = try LayoutEngine.arrange(pieces: pieces, spec: spec)
        precondition(pages.count == 1 && pages[0].placements.count == 4)
        let minX = pages[0].placements.map(\.x).min()!
        let maxX = pages[0].placements.map { $0.x + $0.width }.max()!
        let compactWidthLimit = Int((220.0 * spec.dpi / 25.4).rounded())
        let summary = pages[0].placements.map {
            "\($0.piece.name):x=\($0.x),y=\($0.y),r=\($0.rotation.rawValue)"
        }.joined(separator: "; ")
        precondition(
            maxX - minX <= compactWidthLimit,
            "Complementary curved edges should overlap transparent crop bounds: \(maxX - minX) > \(compactWidthLimit); \(summary)"
        )
        precondition(!hasContourCollision(pages[0], spec: spec))
    }

    private static func fourPieceGridAvoidsCentralDiamond() throws {
        let source = URL(fileURLWithPath: "/tmp/four-opposite-tapers.tif")
        let width = 140
        let height = 190
        let taperDown = (0..<height).map { y -> PixelSpan? in
            let inset = y * 55 / (height - 1)
            return PixelSpan(min: inset, max: width - 1 - inset)
        }
        let flareDown = (0..<height).map { y -> PixelSpan? in
            let inset = (height - 1 - y) * 55 / (height - 1)
            return PixelSpan(min: inset, max: width - 1 - inset)
        }
        // Deliberately use checkerboard source order. The compact layout must
        // put equal tapers in the same column; alternating them leaves a large
        // diamond-shaped hole between all four pieces.
        let pieces = [
            makePiece(name: "taper-1", rows: taperDown, width: width, source: source),
            makePiece(name: "flare-1", rows: flareDown, width: width, source: source),
            makePiece(name: "flare-2", rows: flareDown, width: width, source: source),
            makePiece(name: "taper-2", rows: taperDown, width: width, source: source)
        ]
        let spec = PageSpec(
            landscape: false,
            dpi: 150,
            marginMM: 0,
            gapMM: 3,
            allowRotation: false
        )

        let pages = try LayoutEngine.arrange(pieces: pieces, spec: spec)
        precondition(pages.count == 1 && pages[0].placements.count == 4)
        let orderedByY = pages[0].placements.sorted {
            if abs($0.y - $1.y) > 20 { return $0.y < $1.y }
            return $0.x < $1.x
        }
        let topRow = Array(orderedByY.prefix(2)).sorted { $0.x < $1.x }
        let bottomRow = Array(orderedByY.suffix(2)).sorted { $0.x < $1.x }
        let topLeftKind = topRow[0].piece.name.split(separator: "-")[0]
        let topRightKind = topRow[1].piece.name.split(separator: "-")[0]
        let bottomLeftKind = bottomRow[0].piece.name.split(separator: "-")[0]
        let bottomRightKind = bottomRow[1].piece.name.split(separator: "-")[0]
        precondition(topLeftKind == bottomLeftKind)
        precondition(topRightKind == bottomRightKind)
        precondition(topLeftKind != topRightKind)
        precondition(!hasContourCollision(pages[0], spec: spec))
    }

    private static func oneMillimetreGapIsHonored() throws {
        let source = URL(fileURLWithPath: "/tmp/one-millimetre-gap.tif")
        let pieces = [
            makePiece(name: "gap-left", widthMM: 80, heightMM: 100, source: source),
            makePiece(name: "gap-right", widthMM: 80, heightMM: 100, source: source)
        ]
        let spec = PageSpec(
            landscape: false,
            dpi: 25.4,
            marginMM: 0,
            gapMM: 1,
            allowRotation: false
        )
        let pages = try LayoutEngine.arrange(pieces: pieces, spec: spec)
        precondition(pages.count == 1 && pages[0].placements.count == 2)
        let row = pages[0].placements.sorted { $0.x < $1.x }
        let actualGap = row[1].x - (row[0].x + row[0].width)
        precondition(actualGap == 1, "The entered 1 mm gap must not be raised to 3 mm")
        precondition(!hasContourCollision(pages[0], spec: spec))
    }

    private static func hasContourCollision(_ page: LayoutPage, spec: PageSpec) -> Bool {
        let gap = max(1, spec.gapPixels)
        for leftIndex in page.placements.indices {
            for rightIndex in page.placements.indices where rightIndex > leftIndex {
                let left = page.placements[leftIndex]
                let right = page.placements[rightIndex]
                let leftProfile = left.piece.layoutProfile(rotation: left.rotation, outputDPI: spec.dpi)
                let rightProfile = right.piece.layoutProfile(rotation: right.rotation, outputDPI: spec.dpi)
                for (leftLocalY, leftSpan) in leftProfile.rows.enumerated() {
                    guard let leftSpan else { continue }
                    let pageY = left.y + leftLocalY
                    let minRightY = max(0, pageY - gap - right.y)
                    let maxRightY = min(rightProfile.height - 1, pageY + gap - right.y)
                    guard minRightY <= maxRightY else { continue }
                    for rightLocalY in minRightY...maxRightY {
                        guard let rightSpan = rightProfile.rows[rightLocalY] else { continue }
                        let leftMin = left.x + leftSpan.min
                        let leftMax = left.x + leftSpan.max
                        let rightMin = right.x + rightSpan.min
                        let rightMax = right.x + rightSpan.max
                        if leftMax + gap >= rightMin && rightMax + gap >= leftMin { return true }
                    }
                }
            }
        }
        return false
    }

    private static func makePiece(
        name: String,
        widthMM: CGFloat,
        heightMM: CGFloat,
        source: URL
    ) -> Piece {
        // One pixel per millimetre keeps this geometry regression fast while
        // preserving the exact physical proportions and layout decisions.
        let dpi: CGFloat = 25.4
        let width = Int((widthMM * dpi / 25.4).rounded())
        let height = Int((heightMM * dpi / 25.4).rounded())
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let image = context.makeImage()!
        let rows = [PixelSpan?](
            repeating: PixelSpan(min: 0, max: width - 1),
            count: height
        )
        let columns = [PixelSpan?](
            repeating: PixelSpan(min: 0, max: height - 1),
            count: width
        )

        return Piece(
            name: name,
            sourceURL: source,
            image: image,
            dpiX: dpi,
            dpiY: dpi,
            shapeRows: rows,
            shapeColumns: columns,
            shapeMask: [UInt8](repeating: 1, count: width * height)
        )
    }

    private static func makePiece(
        name: String,
        rows: [PixelSpan?],
        width: Int,
        source: URL
    ) -> Piece {
        let height = rows.count
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        var columns = [PixelSpan?](repeating: nil, count: width)
        var mask = [UInt8](repeating: 0, count: width * height)
        for (y, span) in rows.enumerated() {
            guard let span else { continue }
            for x in span.min...span.max {
                mask[y * width + x] = 1
                if let existing = columns[x] {
                    columns[x] = PixelSpan(min: existing.min, max: y)
                } else {
                    columns[x] = PixelSpan(min: y, max: y)
                }
            }
        }
        return Piece(
            name: name,
            sourceURL: source,
            image: context.makeImage()!,
            dpiX: 25.4,
            dpiY: 25.4,
            shapeRows: rows,
            shapeColumns: columns,
            shapeMask: mask
        )
    }
}
