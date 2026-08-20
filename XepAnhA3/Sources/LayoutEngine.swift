import Cocoa

enum LayoutEngine {
    /// Honor the clearance entered by the user. A single output pixel remains
    /// when zero is entered so two cut contours can never share a pixel.
    private static func effectiveGapPixels(spec: PageSpec) -> Int {
        max(1, spec.gapPixels)
    }

    private struct PlacementOption {
        let piece: Piece
        let profile: ShapeProfile
        let rotation: Rotation
        let x: Int
        let y: Int
        let resultingRight: Int
        let resultingBottom: Int
    }

    private struct CompactRowKey: Hashable {
        let leftID: UUID
        let rightID: UUID
        let leftRotation: Rotation
        let rightRotation: Rotation
    }

    private struct CompactRow {
        let placements: [PlacementOption]
        let width: Int
        let height: Int
        // Topmost and bottommost foreground pixel in every row-group column.
        // This lets a second row slide upward into the real curved outline.
        let columns: [PixelSpan?]
        // Area of white space beyond the requested clearance along the seam
        // between the left and right pieces.
        let seamWaste: Int64
    }

    private struct WorkingPage {
        var placements: [Placement] = []
        // The rightmost occupied/excluded pixel for every page row. The full
        // rectangular crop is normally reserved. A source containing exactly
        // two complementary pieces may instead reserve only its real contour,
        // allowing transparent/white crop areas to nest without ink overlap.
        var exclusionRight: [Int?]
        let reserveFullRectangle: Bool
        var usedRight: Int = 0
        var usedBottom: Int = 0
        var packedInkArea: Int = 0
        var compactWaste: Int64 = .max

        init(pageHeight: Int, reserveFullRectangle: Bool = true) {
            exclusionRight = [Int?](repeating: nil, count: pageHeight)
            self.reserveFullRectangle = reserveFullRectangle
        }

        mutating func add(_ option: PlacementOption, spec: PageSpec) {
            placements.append(Placement(
                piece: option.piece,
                x: option.x,
                y: option.y,
                width: option.profile.width,
                height: option.profile.height,
                rotation: option.rotation
            ))
            usedRight = max(usedRight, option.x + option.profile.width)
            usedBottom = max(usedBottom, option.y + option.profile.height)
            packedInkArea += option.profile.inkArea

            // Never let two production contours share a pixel; otherwise use
            // the clearance entered by the user exactly.
            let gap = LayoutEngine.effectiveGapPixels(spec: spec)
            if reserveFullRectangle {
                let startY = max(0, option.y - gap)
                let endY = min(spec.pixelHeight - 1, option.y + option.profile.height - 1 + gap)
                let right = option.x + option.profile.width - 1 + gap
                if startY <= endY {
                    for row in startY...endY {
                        exclusionRight[row] = max(exclusionRight[row] ?? Int.min, right)
                    }
                }
            } else {
                for (localY, span) in option.profile.rows.enumerated() {
                    guard let span else { continue }
                    let pageY = option.y + localY
                    let startY = max(0, pageY - gap)
                    let endY = min(spec.pixelHeight - 1, pageY + gap)
                    let right = option.x + span.max + gap
                    if startY <= endY {
                        for row in startY...endY {
                            exclusionRight[row] = max(exclusionRight[row] ?? Int.min, right)
                        }
                    }
                }
            }
        }
    }

    static func arrange(pieces: [Piece], spec: PageSpec) throws -> [LayoutPage] {
        guard !pieces.isEmpty else { return [] }
        let rotations = allowedRotations(spec: spec)
        let innerWidth = spec.pixelWidth - spec.marginPixels * 2
        let innerHeight = spec.pixelHeight - spec.marginPixels * 2

        for piece in pieces {
            let fits = preservingOrientationRotations(for: piece, from: rotations).contains { rotation in
                let profile = piece.layoutProfile(rotation: rotation, outputDPI: spec.dpi)
                return profile.width <= innerWidth && profile.height <= innerHeight
            }
            guard fits else {
                throw AppError.objectTooLarge(piece.name, piece.widthMM, piece.heightMM, spec.paperName)
            }
        }

        // Each imported source is an independent production set. Never fill a
        // page with pieces from another file, even when that would save space.
        // Preserve import order so the page sequence remains predictable.
        var sourceGroups: [[Piece]] = []
        var sourceIndexes: [URL: Int] = [:]
        for piece in pieces {
            let source = piece.sourceURL.standardizedFileURL.resolvingSymlinksInPath()
            if let index = sourceIndexes[source] {
                sourceGroups[index].append(piece)
            } else {
                sourceIndexes[source] = sourceGroups.count
                sourceGroups.append([piece])
            }
        }

        var result: [LayoutPage] = []

        for group in sourceGroups {
            var remaining = group
            let allowContourNesting = group.count == 2 || group.count == 4
            while !remaining.isEmpty {
                let page = bestSinglePage(
                    from: remaining,
                    spec: spec,
                    rotations: rotations,
                    allowContourNesting: allowContourNesting
                )
                guard !page.placements.isEmpty else {
                    let piece = remaining[0]
                    throw AppError.objectTooLarge(piece.name, piece.widthMM, piece.heightMM, spec.paperName)
                }
                // Packing starts at the top-left corner so candidates can be compared
                // consistently. Once the page is complete, move the whole packed
                // group to the center of the printable area. This preserves every
                // relative position, rotation and gap while balancing the whitespace
                // around the finished layout.
                result.append(centeredPage(from: page, spec: spec))
                let packedIDs = Set(page.placements.map { $0.piece.id })
                remaining.removeAll { packedIDs.contains($0.id) }
            }
        }

        return result
    }

    private static func centeredPage(from page: WorkingPage, spec: PageSpec) -> LayoutPage {
        guard let minX = page.placements.map(\.x).min(),
              let minY = page.placements.map(\.y).min(),
              let maxX = page.placements.map({ $0.x + $0.width }).max(),
              let maxY = page.placements.map({ $0.y + $0.height }).max() else {
            return LayoutPage(placements: [])
        }

        let contentWidth = maxX - minX
        let contentHeight = maxY - minY
        let printableWidth = spec.pixelWidth - spec.marginPixels * 2
        let printableHeight = spec.pixelHeight - spec.marginPixels * 2
        let centeredMinX = spec.marginPixels + (printableWidth - contentWidth) / 2
        let centeredMinY = spec.marginPixels + (printableHeight - contentHeight) / 2
        let offsetX = centeredMinX - minX
        let offsetY = centeredMinY - minY

        return LayoutPage(placements: page.placements.map { placement in
            Placement(
                piece: placement.piece,
                x: placement.x + offsetX,
                y: placement.y + offsetY,
                width: placement.width,
                height: placement.height,
                rotation: placement.rotation
            )
        })
    }

    private static func bestSinglePage(
        from pieces: [Piece],
        spec: PageSpec,
        rotations: [Rotation],
        allowContourNesting: Bool
    ) -> WorkingPage {
        let ordered = pieces.sorted {
            let left = $0.layoutProfile(rotation: .degrees0, outputDPI: spec.dpi)
            let right = $1.layoutProfile(rotation: .degrees0, outputDPI: spec.dpi)
            return left.inkArea > right.inkArea
        }

        var best: WorkingPage?
        // Trying several possible first pieces and all orientation-preserving
        // turns avoids a poor top-left seed forcing an unnecessary second page.
        for seed in ordered.prefix(min(8, ordered.count)) {
            for rotation in preservingOrientationRotations(for: seed, from: rotations) {
                let profile = seed.layoutProfile(rotation: rotation, outputDPI: spec.dpi)
                guard fitsPage(profile, spec: spec) else { continue }

                var working = WorkingPage(
                    pageHeight: spec.pixelHeight,
                    reserveFullRectangle: !allowContourNesting
                )
                working.add(PlacementOption(
                    piece: seed,
                    profile: profile,
                    rotation: rotation,
                    x: spec.marginPixels,
                    y: spec.marginPixels,
                    resultingRight: spec.marginPixels + profile.width,
                    resultingBottom: spec.marginPixels + profile.height
                ), spec: spec)

                for piece in ordered where piece.id != seed.id {
                    if let option = bestPlacement(for: piece, on: working, spec: spec, rotations: rotations) {
                        working.add(option, spec: spec)
                    }
                }

                if isBetter(working, than: best, spec: spec) {
                    best = working
                }
            }
        }

        // Also try a clean 2-column × 2-row subset whenever at least four
        // objects remain. The contour packer is intentionally greedy; without
        // this candidate it can make a locally good rotation and need an extra
        // page even though four upright pieces fit together.
        if allowContourNesting,
           pieces.count == 4,
           let compactGrid = bestCompactTwoByTwoPage(from: pieces, spec: spec, rotations: rotations) {
            // Keep the clear 2×2 reading order requested for a four-piece
            // source, but use its real contours to pull the two rows inward.
            best = compactGrid
        } else if let grid = bestTwoByTwoPage(from: pieces, spec: spec, rotations: rotations),
                  isBetter(grid, than: best, spec: spec) {
            best = grid
        }

        return best ?? WorkingPage(
            pageHeight: spec.pixelHeight,
            reserveFullRectangle: !allowContourNesting
        )
    }

    private static func bestCompactTwoByTwoPage(
        from pieces: [Piece],
        spec: PageSpec,
        rotations: [Rotation]
    ) -> WorkingPage? {
        guard pieces.count == 4 else { return nil }
        let printableWidth = spec.pixelWidth - spec.marginPixels * 2
        let printableHeight = spec.pixelHeight - spec.marginPixels * 2
        let gap = effectiveGapPixels(spec: spec)
        var best: WorkingPage?
        var rowCache: [CompactRowKey: [CompactRow]] = [:]

        func compactRows(
            left: Piece,
            leftRotation: Rotation,
            right: Piece,
            rightRotation: Rotation
        ) -> [CompactRow] {
            let key = CompactRowKey(
                leftID: left.id,
                rightID: right.id,
                leftRotation: leftRotation,
                rightRotation: rightRotation
            )
            if let cached = rowCache[key] { return cached }

            let leftItem = PlacementOption(
                piece: left,
                profile: left.layoutProfile(rotation: leftRotation, outputDPI: spec.dpi),
                rotation: leftRotation,
                x: 0,
                y: 0,
                resultingRight: 0,
                resultingBottom: 0
            )
            let rightItem = PlacementOption(
                piece: right,
                profile: right.layoutProfile(rotation: rightRotation, outputDPI: spec.dpi),
                rotation: rightRotation,
                x: 0,
                y: 0,
                resultingRight: 0,
                resultingBottom: 0
            )
            let heightDifference = leftItem.profile.height - rightItem.profile.height
            let offsets = Array(Set([0, heightDifference / 2, heightDifference])).sorted()
            let rows = offsets.map {
                compactRow(left: leftItem, right: rightItem, rightYOffset: $0, gap: gap)
            }
            rowCache[key] = rows
            return rows
        }

        for first in 0..<4 {
            for second in 0..<4 where second != first {
                for third in 0..<4 where third != first && third != second {
                    let fourth = (0..<4).first {
                        $0 != first && $0 != second && $0 != third
                    }!
                    let orderedPieces = [pieces[first], pieces[second], pieces[third], pieces[fourth]]

                    let rotation0 = preservingOrientationRotations(for: orderedPieces[0], from: rotations)
                    let rotation1 = preservingOrientationRotations(for: orderedPieces[1], from: rotations)
                    let rotation2 = preservingOrientationRotations(for: orderedPieces[2], from: rotations)
                    let rotation3 = preservingOrientationRotations(for: orderedPieces[3], from: rotations)

                    for firstRotation in rotation0 {
                        for secondRotation in rotation1 {
                            let topRows = compactRows(
                                left: orderedPieces[0],
                                leftRotation: firstRotation,
                                right: orderedPieces[1],
                                rightRotation: secondRotation
                            )
                            for thirdRotation in rotation2 {
                                for fourthRotation in rotation3 {
                                    let bottomRows = compactRows(
                                        left: orderedPieces[2],
                                        leftRotation: thirdRotation,
                                        right: orderedPieces[3],
                                        rightRotation: fourthRotation
                                    )
                                    for topRow in topRows where topRow.width <= printableWidth {
                                        for bottomRow in bottomRows where bottomRow.width <= printableWidth {
                                            let centeredX = (topRow.width - bottomRow.width) / 2
                                            let rightAlignedX = topRow.width - bottomRow.width
                                            let oneMillimetre = max(1, Int((spec.dpi / 25.4).rounded()))
                                            let staggerMM = [-12, -8, -6, -4, -2, 0, 2, 4, 6, 8, 12]
                                            var candidateX = [0, rightAlignedX, centeredX]
                                            candidateX.append(contentsOf: staggerMM.map {
                                                centeredX + $0 * oneMillimetre
                                            })
                                            let xValues = Array(Set(candidateX)).sorted()

                                            for bottomX in xValues {
                                                guard let page = compactPage(
                                                    top: topRow,
                                                    bottom: bottomRow,
                                                    bottomX: bottomX,
                                                    printableWidth: printableWidth,
                                                    printableHeight: printableHeight,
                                                    spec: spec,
                                                    gap: gap
                                                ) else { continue }
                                                if isBetterCompactGrid(page, than: best, spec: spec) { best = page }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return best
    }

    /// Places two crop rectangles in the same visual row, but derives their
    /// separation from foreground spans. Curved/tapered panels can therefore
    /// overlap each other's transparent crop area exactly as in a manual nest.
    private static func compactRow(
        left: PlacementOption,
        right: PlacementOption,
        rightYOffset: Int,
        gap: Int
    ) -> CompactRow {
        let leftY = max(0, -rightYOffset)
        let rightY = max(0, rightYOffset)
        var rightX = 0

        for (leftLocalY, leftSpan) in left.profile.rows.enumerated() {
            guard let leftSpan else { continue }
            let pageY = leftY + leftLocalY
            let minRightY = max(0, pageY - gap - rightY)
            let maxRightY = min(right.profile.height - 1, pageY + gap - rightY)
            guard minRightY <= maxRightY else { continue }
            for rightLocalY in minRightY...maxRightY {
                guard let rightSpan = right.profile.rows[rightLocalY] else { continue }
                rightX = max(rightX, leftSpan.max + gap + 1 - rightSpan.min)
            }
        }

        let positionedLeft = PlacementOption(
            piece: left.piece,
            profile: left.profile,
            rotation: left.rotation,
            x: 0,
            y: leftY,
            resultingRight: left.profile.width,
            resultingBottom: leftY + left.profile.height
        )
        let positionedRight = PlacementOption(
            piece: right.piece,
            profile: right.profile,
            rotation: right.rotation,
            x: rightX,
            y: rightY,
            resultingRight: rightX + right.profile.width,
            resultingBottom: rightY + right.profile.height
        )
        let width = max(positionedLeft.resultingRight, positionedRight.resultingRight)
        let height = max(positionedLeft.resultingBottom, positionedRight.resultingBottom)
        var columns = [PixelSpan?](repeating: nil, count: width)
        var seamWaste: Int64 = 0

        for pageY in 0..<height {
            let leftLocalY = pageY - leftY
            let rightLocalY = pageY - rightY
            guard leftLocalY >= 0, leftLocalY < left.profile.height,
                  rightLocalY >= 0, rightLocalY < right.profile.height,
                  let leftSpan = left.profile.rows[leftLocalY],
                  let rightSpan = right.profile.rows[rightLocalY] else { continue }
            let whiteGap = rightX + rightSpan.min - leftSpan.max - 1
            seamWaste += Int64(max(0, whiteGap - gap))
        }

        for item in [positionedLeft, positionedRight] {
            for (localX, span) in item.profile.columns.enumerated() {
                guard let span else { continue }
                let x = item.x + localX
                let shifted = PixelSpan(min: item.y + span.min, max: item.y + span.max)
                if let existing = columns[x] {
                    columns[x] = PixelSpan(
                        min: min(existing.min, shifted.min),
                        max: max(existing.max, shifted.max)
                    )
                } else {
                    columns[x] = shifted
                }
            }
        }

        return CompactRow(
            placements: [positionedLeft, positionedRight],
            width: width,
            height: height,
            columns: columns,
            seamWaste: seamWaste
        )
    }

    private static func compactPage(
        top: CompactRow,
        bottom: CompactRow,
        bottomX: Int,
        printableWidth: Int,
        printableHeight: Int,
        spec: PageSpec,
        gap: Int
    ) -> WorkingPage? {
        let bottomY = requiredBottomYOffset(
            topColumns: top.columns,
            bottomColumns: bottom.columns,
            bottomX: bottomX,
            gap: gap
        )

        let minX = min(0, bottomX)
        let maxX = max(top.width, bottomX + bottom.width)
        let width = maxX - minX
        let height = max(top.height, bottomY + bottom.height)
        guard width <= printableWidth, height <= printableHeight else { return nil }

        let normalizeX = -minX + spec.marginPixels
        let normalizeY = spec.marginPixels
        let topItems = top.placements.map { item in
            PlacementOption(
                piece: item.piece,
                profile: item.profile,
                rotation: item.rotation,
                x: item.x + normalizeX,
                y: item.y + normalizeY,
                resultingRight: item.x + normalizeX + item.profile.width,
                resultingBottom: item.y + normalizeY + item.profile.height
            )
        }
        let bottomItems = bottom.placements.map { item in
            PlacementOption(
                piece: item.piece,
                profile: item.profile,
                rotation: item.rotation,
                x: item.x + bottomX + normalizeX,
                y: item.y + bottomY + normalizeY,
                resultingRight: item.x + bottomX + normalizeX + item.profile.width,
                resultingBottom: item.y + bottomY + normalizeY + item.profile.height
            )
        }
        let items = topItems + bottomItems

        var page = WorkingPage(pageHeight: spec.pixelHeight, reserveFullRectangle: false)
        for item in items { page.add(item, spec: spec) }
        page.compactWaste = top.seamWaste + bottom.seamWaste + verticalSeamWaste(
            topColumns: top.columns,
            bottomColumns: bottom.columns,
            bottomX: bottomX,
            bottomY: bottomY,
            gap: gap
        )
        return page
    }

    private static func verticalSeamWaste(
        topColumns: [PixelSpan?],
        bottomColumns: [PixelSpan?],
        bottomX: Int,
        bottomY: Int,
        gap: Int
    ) -> Int64 {
        var waste: Int64 = 0
        for (topX, topSpan) in topColumns.enumerated() {
            guard let topSpan else { continue }
            let bottomLocalX = topX - bottomX
            guard bottomLocalX >= 0, bottomLocalX < bottomColumns.count,
                  let bottomSpan = bottomColumns[bottomLocalX] else { continue }
            let whiteGap = bottomY + bottomSpan.min - topSpan.max - 1
            waste += Int64(max(0, whiteGap - gap))
        }
        return waste
    }

    /// Finds the smallest safe vertical offset in linear time. The deque keeps
    /// the topmost bottom-row pixel across the horizontal clearance window, so
    /// increasing DPI does not multiply the work by the gap in pixels.
    private static func requiredBottomYOffset(
        topColumns: [PixelSpan?],
        bottomColumns: [PixelSpan?],
        bottomX: Int,
        gap: Int
    ) -> Int {
        guard !bottomColumns.isEmpty else { return 0 }
        var deque = [Int](repeating: 0, count: bottomColumns.count)
        var head = 0
        var tail = 0
        var nextToAdd = 0
        var requiredY = 0

        for (topX, topSpan) in topColumns.enumerated() {
            let windowRight = min(bottomColumns.count - 1, topX + gap - bottomX)
            while nextToAdd <= windowRight {
                if let value = bottomColumns[nextToAdd]?.min {
                    while head < tail,
                          let lastValue = bottomColumns[deque[tail - 1]]?.min,
                          lastValue >= value {
                        tail -= 1
                    }
                    deque[tail] = nextToAdd
                    tail += 1
                }
                nextToAdd += 1
            }

            let windowLeft = max(0, topX - gap - bottomX)
            while head < tail && deque[head] < windowLeft { head += 1 }
            guard let topSpan, head < tail,
                  let bottomMinY = bottomColumns[deque[head]]?.min else { continue }
            requiredY = max(requiredY, topSpan.max + gap + 1 - bottomMinY)
        }
        return requiredY
    }

    private static func containsContourCollision(
        _ items: [PlacementOption],
        gap: Int
    ) -> Bool {
        for leftIndex in items.indices {
            for rightIndex in items.indices where rightIndex > leftIndex {
                if contoursOverlap(items[leftIndex], items[rightIndex], gap: gap) { return true }
            }
        }
        return false
    }

    private static func contoursOverlap(
        _ left: PlacementOption,
        _ right: PlacementOption,
        gap: Int
    ) -> Bool {
        for (leftLocalY, leftSpan) in left.profile.rows.enumerated() {
            guard let leftSpan else { continue }
            let pageY = left.y + leftLocalY
            let minRightY = max(0, pageY - gap - right.y)
            let maxRightY = min(right.profile.height - 1, pageY + gap - right.y)
            guard minRightY <= maxRightY else { continue }

            let leftMin = left.x + leftSpan.min
            let leftMax = left.x + leftSpan.max
            for rightLocalY in minRightY...maxRightY {
                guard let rightSpan = right.profile.rows[rightLocalY] else { continue }
                let rightMin = right.x + rightSpan.min
                let rightMax = right.x + rightSpan.max
                if leftMax + gap >= rightMin && rightMax + gap >= leftMin { return true }
            }
        }
        return false
    }

    private static func bestTwoByTwoPage(
        from pieces: [Piece],
        spec: PageSpec,
        rotations: [Rotation]
    ) -> WorkingPage? {
        let groupedBySource = Dictionary(grouping: pieces) {
            $0.sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        }
        var best: WorkingPage?

        for sourcePieces in groupedBySource.values where sourcePieces.count >= 4 {
            let allItems = sourcePieces.compactMap { piece -> PlacementOption? in
                let candidates = preservingOrientationRotations(for: piece, from: rotations).map { rotation in
                    (rotation, piece.layoutProfile(rotation: rotation, outputDPI: spec.dpi))
                }
                let upright = candidates.filter { $0.1.height >= $0.1.width }
                let preferred = (upright.isEmpty ? candidates : upright).min {
                    $0.0.rawValue < $1.0.rawValue
                }
                guard let (rotation, profile) = preferred else { return nil }
                return PlacementOption(
                    piece: piece,
                    profile: profile,
                    rotation: rotation,
                    x: 0,
                    y: 0,
                    resultingRight: 0,
                    resultingBottom: 0
                )
            }
            guard allItems.count >= 4 else { continue }

            for firstItem in 0..<(allItems.count - 3) {
                for secondItem in (firstItem + 1)..<(allItems.count - 2) {
                    for thirdItem in (secondItem + 1)..<(allItems.count - 1) {
                        for fourthItem in (thirdItem + 1)..<allItems.count {
                            let items = [
                                allItems[firstItem],
                                allItems[secondItem],
                                allItems[thirdItem],
                                allItems[fourthItem]
                            ]

                            for first in 0..<4 {
                                for second in 0..<4 where second != first {
                                    for third in 0..<4 where third != first && third != second {
                                        let fourth = (0..<4).first {
                                            $0 != first && $0 != second && $0 != third
                                        }!
                                        let order = [items[first], items[second], items[third], items[fourth]]
                                        let layoutGap = effectiveGapPixels(spec: spec)
                                        let row1Width = order[0].profile.width + layoutGap + order[1].profile.width
                                        let row2Width = order[2].profile.width + layoutGap + order[3].profile.width
                                        let row1Height = max(order[0].profile.height, order[1].profile.height)
                                        let row2Height = max(order[2].profile.height, order[3].profile.height)
                                        let totalHeight = row1Height + layoutGap + row2Height
                                        let printableWidth = spec.pixelWidth - spec.marginPixels * 2
                                        let printableHeight = spec.pixelHeight - spec.marginPixels * 2

                                        guard row1Width <= printableWidth,
                                              row2Width <= printableWidth,
                                              totalHeight <= printableHeight else { continue }

                                        var page = WorkingPage(pageHeight: spec.pixelHeight)
                                        addGridRow(
                                            Array(order[0...1]),
                                            rowWidth: row1Width,
                                            rowHeight: row1Height,
                                            y: spec.marginPixels,
                                            to: &page,
                                            spec: spec
                                        )
                                        addGridRow(
                                            Array(order[2...3]),
                                            rowWidth: row2Width,
                                            rowHeight: row2Height,
                                            y: spec.marginPixels + row1Height + layoutGap,
                                            to: &page,
                                            spec: spec
                                        )

                                        if isBetter(page, than: best, spec: spec) {
                                            best = page
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return best
    }

    private static func addGridRow(
        _ items: [PlacementOption],
        rowWidth: Int,
        rowHeight: Int,
        y: Int,
        to page: inout WorkingPage,
        spec: PageSpec
    ) {
        let printableWidth = spec.pixelWidth - spec.marginPixels * 2
        let layoutGap = effectiveGapPixels(spec: spec)
        var x = spec.marginPixels + (printableWidth - rowWidth) / 2

        for item in items {
            let itemY = y + (rowHeight - item.profile.height) / 2
            page.add(PlacementOption(
                piece: item.piece,
                profile: item.profile,
                rotation: item.rotation,
                x: x,
                y: itemY,
                resultingRight: x + item.profile.width,
                resultingBottom: itemY + item.profile.height
            ), spec: spec)
            x += item.profile.width + layoutGap
        }
    }

    private static func bestPlacement(
        for piece: Piece,
        on page: WorkingPage,
        spec: PageSpec,
        rotations: [Rotation]
    ) -> PlacementOption? {
        var best: PlacementOption?
        let minY = spec.marginPixels
        let rightLimit = spec.pixelWidth - spec.marginPixels
        let bottomLimit = spec.pixelHeight - spec.marginPixels
        // Search at roughly 1/150 inch increments even for very high-DPI files.
        let step = max(1, Int((spec.dpi / 150).rounded(.down)))

        for rotation in preservingOrientationRotations(for: piece, from: rotations) {
            let profile = piece.layoutProfile(rotation: rotation, outputDPI: spec.dpi)
            guard fitsPage(profile, spec: spec) else { continue }
            let maxY = bottomLimit - profile.height
            guard maxY >= minY else { continue }

            var yValues = Array(stride(from: minY, through: maxY, by: step))
            if yValues.last != maxY { yValues.append(maxY) }

            for y in yValues {
                var x = spec.marginPixels
                if page.reserveFullRectangle {
                    for localY in 0..<profile.height {
                        guard let occupiedRight = page.exclusionRight[y + localY] else { continue }
                        x = max(x, occupiedRight + 1)
                        if x + profile.width > rightLimit { break }
                    }
                } else {
                    for (localY, span) in profile.rows.enumerated() {
                        guard let span,
                              let occupiedRight = page.exclusionRight[y + localY] else { continue }
                        x = max(x, occupiedRight - span.min + 1)
                        if x + profile.width > rightLimit { break }
                    }
                }
                guard x + profile.width <= rightLimit else { continue }

                let option = PlacementOption(
                    piece: piece,
                    profile: profile,
                    rotation: rotation,
                    x: x,
                    y: y,
                    resultingRight: max(page.usedRight, x + profile.width),
                    resultingBottom: max(page.usedBottom, y + profile.height)
                )

                if best == nil ||
                    option.resultingBottom < best!.resultingBottom ||
                    (option.resultingBottom == best!.resultingBottom && option.resultingRight < best!.resultingRight) {
                    best = option
                }
            }
        }
        return best
    }

    private static func isBetter(_ candidate: WorkingPage, than current: WorkingPage?, spec: PageSpec) -> Bool {
        guard let current else { return true }
        if candidate.placements.count != current.placements.count {
            return candidate.placements.count > current.placements.count
        }
        if candidate.packedInkArea != current.packedInkArea {
            return candidate.packedInkArea > current.packedInkArea
        }
        if candidate.usedBottom != current.usedBottom {
            return candidate.usedBottom < current.usedBottom
        }
        return candidate.usedRight < current.usedRight
    }

    private static func isBetterCompactGrid(
        _ candidate: WorkingPage,
        than current: WorkingPage?,
        spec: PageSpec
    ) -> Bool {
        guard let current else { return true }
        if candidate.placements.count != current.placements.count {
            return candidate.placements.count > current.placements.count
        }

        // Every compact-grid candidate contains the same four physical pieces.
        // Raster rounding can change a rotated profile's sampled ink area by a
        // handful of pixels, so using it here can incorrectly beat a much
        // tighter arrangement. Most of the score comes from whitespace along
        // the four inner seams; a smaller outer footprint is retained as a
        // light penalty so pieces cannot spread sideways just to improve one
        // seam locally.
        let candidateBounds = placementBounds(candidate)
        let currentBounds = placementBounds(current)
        let printableWidth = spec.pixelWidth - spec.marginPixels * 2
        let printableHeight = spec.pixelHeight - spec.marginPixels * 2
        let candidateEdgeSlack = min(
            printableWidth - candidateBounds.width,
            printableHeight - candidateBounds.height
        )
        let currentEdgeSlack = min(
            printableWidth - currentBounds.width,
            printableHeight - currentBounds.height
        )
        let edgeRewardWeight = Int64(max(1, min(printableWidth, printableHeight) / 3))
        let candidateScore = candidate.compactWaste +
            Int64(candidateBounds.width) * Int64(candidateBounds.height) / 8 -
            Int64(candidateEdgeSlack) * edgeRewardWeight
        let currentScore = current.compactWaste +
            Int64(currentBounds.width) * Int64(currentBounds.height) / 8 -
            Int64(currentEdgeSlack) * edgeRewardWeight
        if candidateScore != currentScore {
            return candidateScore < currentScore
        }
        if candidateEdgeSlack != currentEdgeSlack {
            return candidateEdgeSlack > currentEdgeSlack
        }
        if candidateBounds.width != currentBounds.width {
            return candidateBounds.width < currentBounds.width
        }
        if candidateBounds.height != currentBounds.height {
            return candidateBounds.height < currentBounds.height
        }
        if candidate.usedBottom != current.usedBottom {
            return candidate.usedBottom < current.usedBottom
        }
        return candidate.usedRight < current.usedRight
    }

    private static func placementBounds(_ page: WorkingPage) -> (width: Int, height: Int) {
        guard let minX = page.placements.map(\.x).min(),
              let minY = page.placements.map(\.y).min(),
              let maxX = page.placements.map({ $0.x + $0.width }).max(),
              let maxY = page.placements.map({ $0.y + $0.height }).max() else {
            return (0, 0)
        }
        return (maxX - minX, maxY - minY)
    }

    private static func fitsPage(_ profile: ShapeProfile, spec: PageSpec) -> Bool {
        profile.width <= spec.pixelWidth - spec.marginPixels * 2 &&
            profile.height <= spec.pixelHeight - spec.marginPixels * 2
    }

    private static func allowedRotations(spec: PageSpec) -> [Rotation] {
        spec.allowRotation ? Rotation.allCases : [.degrees0]
    }

    private static func preservingOrientationRotations(
        for piece: Piece,
        from rotations: [Rotation]
    ) -> [Rotation] {
        // A tall source piece must stay tall and a wide source piece must stay
        // wide. A 180° turn is still allowed; square pieces may use every turn.
        // This keeps matching garment panels visually consistent on every page.
        guard piece.pixelWidth != piece.pixelHeight else { return rotations }
        let preserved = rotations.filter { rotation in
            rotation == .degrees0 || rotation == .degrees180
        }
        return preserved.isEmpty ? [.degrees0] : preserved
    }

}
