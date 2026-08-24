import Cocoa
import UniformTypeIdentifiers

private final class LayoutPrintView: NSView {
    private let pages: [LayoutPage]
    private let spec: PageSpec
    private let pageSize: NSSize

    override var isFlipped: Bool { true }

    init(pages: [LayoutPage], spec: PageSpec) {
        self.pages = pages
        self.spec = spec
        self.pageSize = NSSize(
            width: spec.widthMM / 25.4 * 72,
            height: spec.heightMM / 25.4 * 72
        )
        super.init(frame: NSRect(
            x: 0,
            y: 0,
            width: pageSize.width,
            height: pageSize.height * CGFloat(pages.count)
        ))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: pages.count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(
            x: 0,
            y: CGFloat(max(0, page - 1)) * pageSize.height,
            width: pageSize.width,
            height: pageSize.height
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !pages.isEmpty, pageSize.height > 0 else { return }
        let firstPage = max(0, Int(floor(dirtyRect.minY / pageSize.height)))
        let lastPage = min(
            pages.count - 1,
            Int(floor(max(dirtyRect.minY, dirtyRect.maxY - 0.5) / pageSize.height))
        )
        guard firstPage <= lastPage else { return }

        for pageIndex in firstPage...lastPage {
            let pageOriginY = CGFloat(pageIndex) * pageSize.height
            let pageRect = NSRect(
                x: 0,
                y: pageOriginY,
                width: pageSize.width,
                height: pageSize.height
            )
            NSColor.white.setFill()
            pageRect.fill()

            for placement in pages[pageIndex].placements {
                let destination = NSRect(
                    x: CGFloat(placement.x) / spec.dpi * 72,
                    y: pageOriginY + CGFloat(placement.y) / spec.dpi * 72,
                    width: CGFloat(placement.width) / spec.dpi * 72,
                    height: CGFloat(placement.height) / spec.dpi * 72
                )
                let cgImage = placement.piece.transparentImage(rotation: placement.rotation)
                let image = NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: cgImage.width, height: cgImage.height)
                )
                image.draw(
                    in: destination,
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high]
                )
            }
        }
    }
}

final class PagePreviewView: NSView {
    var page: LayoutPage? {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var spec = PageSpec(landscape: false, dpi: 150, marginMM: 0, gapMM: 0, allowRotation: true) {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var selectedPieceID: UUID? { didSet { needsDisplay = true } }
    var allowsPlacementInteraction = true {
        didSet {
            if !allowsPlacementInteraction { draggedPieceID = nil }
            window?.invalidateCursorRects(for: self)
        }
    }
    var onFilesDropped: (([URL]) -> Void)?
    var onPieceSelected: ((UUID?) -> Void)?
    var onPageChanged: ((LayoutPage) -> Void)?

    private var draggedPieceID: UUID?
    private var dragOffset = NSPoint.zero
    private var loadingProgress: Int?
    private var loadingMessage = ""

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.92, alpha: 1).cgColor
        toolTip = "Nhấp vào một vật thể rồi kéo để thay đổi vị trí trên trang."
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func showLoadingProgress(_ percent: Int, message: String) {
        loadingProgress = min(100, max(0, percent))
        loadingMessage = message
        needsDisplay = true
    }

    func hideLoadingProgress() {
        loadingProgress = nil
        loadingMessage = ""
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard allowsPlacementInteraction, page != nil,
              let geometry = pageGeometry() else { return }
        addCursorRect(geometry.rect, cursor: .openHand)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        defer { drawLoadingOverlay() }

        guard let page else {
            let text = "Kéo ảnh TIFF, PNG hoặc JPG vào đây"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 17, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
            return
        }

        guard let geometry = pageGeometry() else { return }
        let pageRect = geometry.rect
        let scale = geometry.scale

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: 2)
        shadow.set()
        NSColor.white.setFill()
        pageRect.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: pageRect).addClip()

        var selectedMeasurement: (placement: Placement, rect: NSRect)?
        for (index, placement) in page.placements.enumerated() {
            let destination = NSRect(
                x: pageRect.minX + CGFloat(placement.x) * scale,
                y: pageRect.minY + CGFloat(placement.y) * scale,
                width: CGFloat(placement.width) * scale,
                height: CGFloat(placement.height) * scale
            )
            let cgImage = placement.piece.previewImage(rotation: placement.rotation)
            let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            image.draw(
                in: destination,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )

            if placement.piece.id == selectedPieceID {
                let selectionRect = destination.insetBy(dx: -2, dy: -2)
                let selection = NSBezierPath(roundedRect: selectionRect, xRadius: 5, yRadius: 5)
                selection.lineWidth = 2.5
                selection.setLineDash([6, 4], count: 2, phase: 0)
                NSColor.controlAccentColor.setStroke()
                selection.stroke()
                selectedMeasurement = (placement, destination)
            }

            if destination.width > 38 && destination.height > 28 {
                let badge = "\(index + 1)"
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: NSColor.white
                ]
                let badgeSize = badge.size(withAttributes: attributes)
                let badgeRect = NSRect(x: destination.minX + 5, y: destination.minY + 5, width: badgeSize.width + 10, height: 18)
                NSColor.systemBlue.withAlphaComponent(0.85).setFill()
                NSBezierPath(roundedRect: badgeRect, xRadius: 7, yRadius: 7).fill()
                badge.draw(at: NSPoint(x: badgeRect.minX + 5, y: badgeRect.minY + 2), withAttributes: attributes)
            }
        }

        if let selectedMeasurement {
            drawMeasurements(
                for: selectedMeasurement.placement,
                in: selectedMeasurement.rect
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        NSColor.separatorColor.setStroke()
        let border = NSBezierPath(rect: pageRect)
        border.lineWidth = 1
        border.stroke()

        let sourceNames = Set(page.placements.map { $0.piece.sourceURL.lastPathComponent }).sorted()
        if !sourceNames.isEmpty {
            let sourceText = "Tệp gốc: " + sourceNames.joined(separator: ", ")
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingMiddle
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor(calibratedWhite: 0.08, alpha: 1),
                .paragraphStyle: paragraph
            ]
            let labelRect = NSRect(
                x: pageRect.minX,
                y: pageRect.maxY + 9,
                width: pageRect.width,
                height: 22
            )
            sourceText.draw(in: labelRect, withAttributes: attributes)
        }
    }

    private func drawMeasurements(for placement: Placement, in rect: NSRect) {
        guard spec.dpi > 0, rect.width >= 28, rect.height >= 28 else { return }

        let color = NSColor.controlAccentColor.withAlphaComponent(0.62)
        let edgeOffset = min(16, max(8, min(rect.width, rect.height) * 0.08))
        let horizontalInset = min(18, max(7, rect.width * 0.06))
        let verticalInset = min(18, max(7, rect.height * 0.06))
        let horizontalY = rect.maxY - edgeOffset
        let verticalX = rect.maxX - edgeOffset

        let horizontalStart = NSPoint(x: rect.minX + horizontalInset, y: horizontalY)
        let horizontalEnd = NSPoint(x: rect.maxX - horizontalInset, y: horizontalY)
        drawDimensionArrow(from: horizontalStart, to: horizontalEnd, color: color)

        let verticalStart = NSPoint(x: verticalX, y: rect.minY + verticalInset)
        let verticalEnd = NSPoint(x: verticalX, y: rect.maxY - verticalInset)
        drawDimensionArrow(from: verticalStart, to: verticalEnd, color: color)

        let widthCM = CGFloat(placement.width) / spec.dpi * 2.54
        let heightCM = CGFloat(placement.height) / spec.dpi * 2.54
        drawMeasurementLabel(
            String(format: "%.1f cm", widthCM),
            at: NSPoint(x: (horizontalStart.x + horizontalEnd.x) / 2, y: horizontalY)
        )
        drawMeasurementLabel(
            String(format: "%.1f cm", heightCM),
            at: NSPoint(x: verticalX, y: (verticalStart.y + verticalEnd.y) / 2),
            rotationDegrees: -90
        )
    }

    private func drawDimensionArrow(from start: NSPoint, to end: NSPoint, color: NSColor) {
        let deltaX = end.x - start.x
        let deltaY = end.y - start.y
        let length = hypot(deltaX, deltaY)
        guard length > 8 else { return }

        let unitX = deltaX / length
        let unitY = deltaY / length
        let perpendicularX = -unitY
        let perpendicularY = unitX
        let headLength = min(7, max(4, length * 0.08))
        let headWidth = headLength * 0.58

        let path = NSBezierPath()
        path.move(to: start)
        path.line(to: end)
        path.move(to: start)
        path.line(to: NSPoint(
            x: start.x + unitX * headLength + perpendicularX * headWidth,
            y: start.y + unitY * headLength + perpendicularY * headWidth
        ))
        path.move(to: start)
        path.line(to: NSPoint(
            x: start.x + unitX * headLength - perpendicularX * headWidth,
            y: start.y + unitY * headLength - perpendicularY * headWidth
        ))
        path.move(to: end)
        path.line(to: NSPoint(
            x: end.x - unitX * headLength + perpendicularX * headWidth,
            y: end.y - unitY * headLength + perpendicularY * headWidth
        ))
        path.move(to: end)
        path.line(to: NSPoint(
            x: end.x - unitX * headLength - perpendicularX * headWidth,
            y: end.y - unitY * headLength - perpendicularY * headWidth
        ))
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }

    private func drawMeasurementLabel(
        _ text: String,
        at center: NSPoint,
        rotationDegrees: CGFloat = 0
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = text.size(withAttributes: attributes)
        let labelRect = NSRect(
            x: center.x - textSize.width / 2 - 5,
            y: center.y - textSize.height / 2 - 2,
            width: textSize.width + 10,
            height: textSize.height + 4
        )

        NSGraphicsContext.saveGraphicsState()
        if rotationDegrees != 0 {
            let transform = NSAffineTransform()
            transform.translateX(by: center.x, yBy: center.y)
            transform.rotate(byDegrees: rotationDegrees)
            transform.translateX(by: -center.x, yBy: -center.y)
            transform.concat()
        }
        NSColor.black.withAlphaComponent(0.58).setFill()
        NSBezierPath(roundedRect: labelRect, xRadius: 5, yRadius: 5).fill()
        text.draw(
            at: NSPoint(x: labelRect.minX + 5, y: labelRect.minY + 2),
            withAttributes: attributes
        )
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawLoadingOverlay() {
        guard let progress = loadingProgress else { return }

        NSGraphicsContext.saveGraphicsState()
        NSColor.windowBackgroundColor.withAlphaComponent(0.72).setFill()
        bounds.fill()

        let cardWidth = min(320, max(240, bounds.width - 28))
        let cardHeight: CGFloat = 230
        let cardRect = NSRect(
            x: bounds.midX - cardWidth / 2,
            y: bounds.midY - cardHeight / 2,
            width: cardWidth,
            height: cardHeight
        )

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: 5)
        shadow.set()
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: cardRect, xRadius: 16, yRadius: 16).fill()
        NSGraphicsContext.restoreGraphicsState()

        let ringDiameter: CGFloat = 116
        let ringRect = NSRect(
            x: cardRect.midX - ringDiameter / 2,
            y: cardRect.minY + 24,
            width: ringDiameter,
            height: ringDiameter
        ).insetBy(dx: 5, dy: 5)

        let track = NSBezierPath(ovalIn: ringRect)
        track.lineWidth = 10
        NSColor.quaternaryLabelColor.setStroke()
        track.stroke()

        if progress > 0 {
            let arc = NSBezierPath()
            arc.appendArc(
                withCenter: NSPoint(x: ringRect.midX, y: ringRect.midY),
                radius: ringRect.width / 2,
                startAngle: -90,
                endAngle: -90 + CGFloat(progress) * 3.6,
                clockwise: false
            )
            arc.lineWidth = 10
            arc.lineCapStyle = .round
            NSColor.controlAccentColor.setStroke()
            arc.stroke()
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let percentText = "\(progress)%"
        let percentAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 24, weight: .bold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        percentText.draw(
            in: NSRect(x: ringRect.minX, y: ringRect.midY - 17, width: ringRect.width, height: 34),
            withAttributes: percentAttributes
        )

        let messageAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]
        loadingMessage.draw(
            in: NSRect(
                x: cardRect.minX + 18,
                y: ringRect.maxY + 18,
                width: cardRect.width - 36,
                height: 58
            ),
            withAttributes: messageAttributes
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard allowsPlacementInteraction,
              let page,
              let point = pagePoint(for: event) else {
            super.mouseDown(with: event)
            return
        }

        var hit = page.placements.indices.reversed().first { index in
            let placement = page.placements[index]
            let localX = Int(point.x.rounded(.down)) - placement.x
            let localY = Int(point.y.rounded(.down)) - placement.y
            return placement.piece.containsForeground(
                layoutX: localX,
                layoutY: localY,
                rotation: placement.rotation,
                outputDPI: spec.dpi
            )
        }

        // Once a piece is selected from the list, its full crop rectangle is a
        // convenient drag handle even where the source image is transparent.
        if hit == nil, let selectedPieceID,
           let selectedIndex = page.placements.firstIndex(where: { $0.piece.id == selectedPieceID }) {
            let placement = page.placements[selectedIndex]
            let pageRect = NSRect(
                x: CGFloat(placement.x),
                y: CGFloat(placement.y),
                width: CGFloat(placement.width),
                height: CGFloat(placement.height)
            )
            if pageRect.contains(point) { hit = selectedIndex }
        }

        guard let hit else {
            selectedPieceID = nil
            draggedPieceID = nil
            onPieceSelected?(nil)
            return
        }

        let placement = page.placements[hit]
        selectedPieceID = placement.piece.id
        draggedPieceID = placement.piece.id
        dragOffset = NSPoint(
            x: point.x - CGFloat(placement.x),
            y: point.y - CGFloat(placement.y)
        )
        window?.makeFirstResponder(self)
        NSCursor.closedHand.set()
        onPieceSelected?(placement.piece.id)
    }

    override func mouseDragged(with event: NSEvent) {
        guard allowsPlacementInteraction,
              let draggedPieceID,
              var updatedPage = page,
              let point = pagePoint(for: event, mustBeInside: false) else { return }

        let requestedX = Int((point.x - dragOffset.x).rounded())
        let requestedY = Int((point.y - dragOffset.y).rounded())
        guard updatedPage.movePlacement(
            pieceID: draggedPieceID,
            toX: requestedX,
            y: requestedY,
            within: spec
        ) else { return }

        page = updatedPage
        onPageChanged?(updatedPage)
    }

    override func mouseUp(with event: NSEvent) {
        draggedPieceID = nil
        if allowsPlacementInteraction { NSCursor.openHand.set() }
    }

    private func pageGeometry() -> (rect: NSRect, scale: CGFloat)? {
        let sideInset: CGFloat = 28
        let topInset: CGFloat = 18
        let bottomInset: CGFloat = 52
        let availableWidth = bounds.width - sideInset * 2
        let availableHeight = bounds.height - topInset - bottomInset
        guard availableWidth > 0, availableHeight > 0,
              spec.pixelWidth > 0, spec.pixelHeight > 0 else { return nil }

        let scale = min(
            availableWidth / CGFloat(spec.pixelWidth),
            availableHeight / CGFloat(spec.pixelHeight)
        )
        let pageSize = NSSize(
            width: CGFloat(spec.pixelWidth) * scale,
            height: CGFloat(spec.pixelHeight) * scale
        )
        return (
            NSRect(
                x: (bounds.width - pageSize.width) / 2,
                y: topInset + (availableHeight - pageSize.height) / 2,
                width: pageSize.width,
                height: pageSize.height
            ),
            scale
        )
    }

    private func pagePoint(for event: NSEvent, mustBeInside: Bool = true) -> NSPoint? {
        guard let geometry = pageGeometry() else { return nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard !mustBeInside || geometry.rect.contains(viewPoint) else { return nil }
        return NSPoint(
            x: (viewPoint.x - geometry.rect.minX) / geometry.scale,
            y: (viewPoint.y - geometry.rect.minY) / geometry.scale
        )
    }
}

final class MainViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    private struct LayoutRequestKey: Equatable {
        let pieceIDs: [UUID]
        let spec: PageSpec
    }

    private final class PieceNode: NSObject {
        let piece: Piece

        init(piece: Piece) {
            self.piece = piece
        }
    }

    private final class PieceFileGroup: NSObject {
        let sourceURL: URL
        var children: [PieceNode] = []

        init(sourceURL: URL) {
            self.sourceURL = sourceURL
        }
    }

    private var pieces: [Piece] = []
    private var pieceGroups: [PieceFileGroup] = []
    private var pages: [LayoutPage] = []
    private var currentPage = 0
    private var displayedError: String?
    private var displayedSpec = PageSpec(landscape: false, dpi: 150, marginMM: 0, gapMM: 1, allowRotation: true)
    private var latestLayoutKey: LayoutRequestKey?
    private var layoutGeneration = 0
    private var layoutDebounceTimer: Timer?
    private var isLayoutUpdating = false
    private var isImporting = false
    private var importGeneration = 0
    private var hasManualAdjustments = false
    private var settingsPopover: NSPopover?
    private var isSynchronizingOutlineSelection = false
    private let layoutQueue = DispatchQueue(
        label: "vn.xepanha3.live-layout",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let imageQueue = DispatchQueue(
        label: "vn.xepanha3.image-processing",
        qos: .userInitiated
    )

    private let outlineView = NSOutlineView()
    private let preview = PagePreviewView(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "Chưa có ảnh")
    private let licenseInfoLabel = NSTextField(labelWithString: "")
    private let pageLabel = NSTextField(labelWithString: "Trang 0/0")
    private let dpiField = NSTextField(string: "150")
    private let marginField = NSTextField(string: "0")
    private let gapField = NSTextField(string: "1")
    private let paperSizeControl = NSSegmentedControl(labels: ["A3", "A4"], trackingMode: .selectOne, target: nil, action: nil)
    private let orientationControl = NSSegmentedControl(labels: ["Dọc", "Ngang"], trackingMode: .selectOne, target: nil, action: nil)
    private let rotationCheck = NSButton(checkboxWithTitle: "Cho phép xoay 90°", target: nil, action: nil)
    private let splitCheck = NSButton(checkboxWithTitle: "Tự tách vật thể khỏi nền", target: nil, action: nil)
    private let addButton = NSButton(title: "Thêm ảnh…", target: nil, action: nil)
    private let driveButton = NSButton(title: "Từ Google Drive…", target: nil, action: nil)
    private let removeButton = NSButton(title: "Xóa mục chọn", target: nil, action: nil)
    private let clearButton = NSButton(title: "Xóa tất cả", target: nil, action: nil)
    private let previousButton = NSButton(title: "‹ Trang trước", target: nil, action: nil)
    private let nextButton = NSButton(title: "Trang sau ›", target: nil, action: nil)
    private let printButton = NSButton(title: "In…", target: nil, action: nil)
    private let exportPDFButton = NSButton(title: "Xuất PDF", target: nil, action: nil)
    private let exportTIFFButton = NSButton(title: "Xuất TIFF", target: nil, action: nil)

    override func loadView() {
        view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        buildInterface()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nil)
    }

    private func buildInterface() {
        paperSizeControl.selectedSegment = 0
        paperSizeControl.target = self
        paperSizeControl.action = #selector(settingsChanged)
        paperSizeControl.toolTip = "Chọn khổ A3 (297 × 420 mm) hoặc A4 (210 × 297 mm)."

        orientationControl.selectedSegment = 0
        orientationControl.target = self
        orientationControl.action = #selector(settingsChanged)
        orientationControl.toolTip = "Chọn hướng giấy dọc hoặc ngang."

        rotationCheck.title = "Giữ đồng nhất chiều dọc/ngang (xoay 180°)"
        rotationCheck.state = .on
        rotationCheck.target = self
        rotationCheck.action = #selector(settingsChanged)
        rotationCheck.toolTip = "Cho phép xoay vật thể 180° để xếp gọn hơn, nhưng không đổi vật thể dọc thành ngang."

        splitCheck.state = .on
        splitCheck.toolTip = "Khi thêm ảnh mới, mỗi vùng hình lớn và liền nhau sẽ được nhận là một vật thể riêng."

        [dpiField, marginField, gapField].forEach {
            $0.alignment = .right
            $0.delegate = self
            $0.target = self
            $0.action = #selector(settingsChanged)
            $0.widthAnchor.constraint(equalToConstant: 72).isActive = true
        }
        dpiField.toolTip = "Độ phân giải của PDF/TIFF xuất ra. Kích thước thật của vật thể luôn giữ ở tỷ lệ 100%."
        marginField.toolTip = "Khoảng trắng từ mép giấy đến vùng có thể đặt vật thể."
        gapField.toolTip = "Khoảng cách thật giữa các vật thể; ứng dụng dùng đúng giá trị bạn nhập."

        addButton.target = self
        addButton.action = #selector(addImages)
        addButton.bezelStyle = .rounded
        addButton.keyEquivalent = "o"
        addButton.keyEquivalentModifierMask = [.command]

        driveButton.target = self
        driveButton.action = #selector(addImageFromGoogleDrive)
        driveButton.bezelStyle = .rounded
        driveButton.toolTip = "Tải một tệp ảnh từ link chia sẻ Google Drive"

        removeButton.target = self
        removeButton.action = #selector(removeSelected)
        clearButton.target = self
        clearButton.action = #selector(clearAll)

        printButton.target = self
        printButton.action = #selector(printLayout)
        printButton.bezelStyle = .rounded
        printButton.keyEquivalent = "p"
        printButton.keyEquivalentModifierMask = [.command]
        printButton.toolTip = "Mở bảng in macOS và phần thiết lập của driver Epson đã cài."

        exportPDFButton.target = self
        exportPDFButton.action = #selector(exportPDF)
        exportPDFButton.bezelStyle = .rounded
        exportPDFButton.keyEquivalent = "e"
        exportPDFButton.keyEquivalentModifierMask = [.command]

        exportTIFFButton.target = self
        exportTIFFButton.action = #selector(exportTIFF)
        exportTIFFButton.bezelStyle = .rounded

        let toolbar = NSStackView(views: [addButton, driveButton, removeButton, clearButton, flexibleSpace(), printButton, exportPDFButton, exportTIFFButton])
        toolbar.orientation = .horizontal
        toolbar.spacing = 8

        let settingsTitle = sectionTitle("THIẾT LẬP TRANG")
        let settingsInfoButton = NSButton(title: "ⓘ", target: self, action: #selector(showSettingsHelp(_:)))
        settingsInfoButton.isBordered = false
        settingsInfoButton.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        settingsInfoButton.contentTintColor = .secondaryLabelColor
        settingsInfoButton.toolTip = "Giải thích các thiết lập trang"
        settingsInfoButton.setAccessibilityLabel("Giải thích các thiết lập trang")
        let settingsHeader = NSStackView(views: [settingsTitle, settingsInfoButton])
        settingsHeader.orientation = .horizontal
        settingsHeader.alignment = .centerY
        settingsHeader.spacing = 5
        let settingsGrid = NSGridView(views: [
            [NSTextField(labelWithString: "Khổ giấy"), paperSizeControl],
            [NSTextField(labelWithString: "Hướng giấy"), orientationControl],
            [NSTextField(labelWithString: "Lề"), unitRow(field: marginField, unit: "mm")],
            [NSTextField(labelWithString: "Khoảng cách"), unitRow(field: gapField, unit: "mm")]
        ])
        settingsGrid.rowSpacing = 8
        settingsGrid.columnSpacing = 12
        settingsGrid.column(at: 0).xPlacement = .leading
        settingsGrid.column(at: 1).xPlacement = .trailing

        let sourceTitle = sectionTitle("TỆP VÀ VẬT THỂ")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("piece"))
        column.title = "Vật thể"
        column.width = 300
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.delegate = self
        outlineView.dataSource = self
        outlineView.rowHeight = 42
        outlineView.indentationPerLevel = 14
        outlineView.allowsMultipleSelection = true
        outlineView.usesAlternatingRowBackgroundColors = true

        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        let side = NSStackView(views: [settingsHeader, settingsGrid, rotationCheck, splitCheck, sourceTitle, scroll])
        side.orientation = .vertical
        side.alignment = .leading
        side.spacing = 10
        settingsGrid.widthAnchor.constraint(equalTo: side.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: side.widthAnchor).isActive = true
        side.widthAnchor.constraint(equalToConstant: 320).isActive = true

        preview.onFilesDropped = { [weak self] urls in self?.process(urls: urls) }
        preview.onPieceSelected = { [weak self] pieceID in
            self?.selectPieceFromPreview(pieceID)
        }
        preview.onPageChanged = { [weak self] page in
            guard let self, self.pages.indices.contains(self.currentPage) else { return }
            self.pages[self.currentPage] = page
            if !self.hasManualAdjustments {
                self.hasManualAdjustments = true
                self.updateStatusLabel()
            }
        }
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.widthAnchor.constraint(greaterThanOrEqualToConstant: 500).isActive = true
        preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 500).isActive = true

        previousButton.target = self
        previousButton.action = #selector(previousPage)
        nextButton.target = self
        nextButton.action = #selector(nextPage)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.alignment = .right

        licenseInfoLabel.textColor = .tertiaryLabelColor
        licenseInfoLabel.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        licenseInfoLabel.lineBreakMode = .byTruncatingMiddle
        licenseInfoLabel.alignment = .right

        let statusStack = NSStackView(views: [statusLabel, licenseInfoLabel])
        statusStack.orientation = .vertical
        statusStack.alignment = .trailing
        statusStack.spacing = 2

        let pageControls = NSStackView(views: [previousButton, pageLabel, nextButton, flexibleSpace(), statusStack])
        pageControls.orientation = .horizontal
        pageControls.alignment = .centerY
        pageControls.spacing = 10

        let previewColumn = NSStackView(views: [preview, pageControls])
        previewColumn.orientation = .vertical
        previewColumn.spacing = 10

        let content = NSStackView(views: [side, previewColumn])
        content.orientation = .horizontal
        content.alignment = .top
        content.spacing = 18
        previewColumn.heightAnchor.constraint(equalTo: side.heightAnchor).isActive = true

        let root = NSStackView(views: [toolbar, content])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 16
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
            toolbar.widthAnchor.constraint(equalTo: root.widthAnchor),
            content.widthAnchor.constraint(equalTo: root.widthAnchor),
            content.heightAnchor.constraint(equalTo: root.heightAnchor, constant: -48)
        ])

        updateControls()
    }

    func updateLicenseInfo(_ session: LicenseSession) {
        let expiration = Self.formatLicenseExpiration(session.record.expiresAt)
        let text = "Mã thiết bị: \(session.deviceID)  •  Hạn dùng: \(expiration)"
        licenseInfoLabel.stringValue = text
        licenseInfoLabel.toolTip = text
    }

    private static func formatLicenseExpiration(_ value: String?) -> String {
        guard let value else { return "Không xác định" }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        guard let date else { return "Không xác định" }

        let calendar = Calendar(identifier: .gregorian)
        if calendar.component(.year, from: date) >= 9999 {
            return "Không thời hạn"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter.string(from: date)
    }

    private func sectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func unitRow(field: NSTextField, unit: String) -> NSView {
        let unitLabel = NSTextField(labelWithString: unit)
        unitLabel.textColor = .secondaryLabelColor
        let row = NSStackView(views: [field, unitLabel])
        row.orientation = .horizontal
        row.spacing = 5
        return row
    }

    private func flexibleSpace() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return spacer
    }

    private func selectPieceFromPreview(_ pieceID: UUID?) {
        guard let pieceID,
              let group = pieceGroups.first(where: { group in
                  group.children.contains(where: { $0.piece.id == pieceID })
              }),
              let node = group.children.first(where: { $0.piece.id == pieceID }) else {
            outlineView.deselectAll(nil)
            return
        }

        outlineView.expandItem(group)
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        let selection = IndexSet(integer: row)
        if outlineView.selectedRowIndexes != selection {
            outlineView.selectRowIndexes(selection, byExtendingSelection: false)
        }
        outlineView.scrollRowToVisible(row)
    }

    @objc private func showSettingsHelp(_ sender: NSButton) {
        if settingsPopover?.isShown == true {
            settingsPopover?.close()
            settingsPopover = nil
            return
        }

        let heading = NSTextField(labelWithString: "Các thiết lập ảnh hưởng thế nào?")
        heading.font = NSFont.systemFont(ofSize: 14, weight: .semibold)

        let body = NSTextField(wrappingLabelWithString: """
        • Khổ giấy: chọn A3 297 × 420 mm hoặc A4 210 × 297 mm.

        • Hướng giấy: chọn dọc hoặc ngang; kích thước hai cạnh sẽ tự đổi chỗ.

        • Lề: khoảng trắng từ mép giấy đến vùng xếp ảnh. Lề lớn hơn làm vùng sử dụng nhỏ lại.

        • Khoảng cách: khoảng hở thật giữa các vật thể. Ứng dụng dùng đúng số milimét bạn nhập; nhập 1 mm để xếp rất sát.

        • Giữ đồng nhất chiều dọc/ngang: cho phép xoay 180° để xếp gọn hơn nhưng không đổi vật thể dọc thành ngang.

        • Tự tách vật thể khỏi nền: áp dụng khi thêm ảnh mới; mỗi vùng hình lớn, liền nhau được nhận là một vật thể riêng.

        • Sắp xếp thủ công: nhấp trực tiếp vào vật thể trong bản xem trước rồi kéo. Vị trí này được giữ khi xuất; thay đổi thiết lập trang sẽ xếp tự động lại.
        """)
        body.maximumNumberOfLines = 0
        body.preferredMaxLayoutWidth = 330

        let stack = NSStackView(views: [heading, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        let contentView = NSView()
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
            contentView.widthAnchor.constraint(equalToConstant: 362)
        ])

        let controller = NSViewController()
        controller.view = contentView
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = contentView.fittingSize
        settingsPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    private var currentSpec: PageSpec {
        let dpi = min(1_200, max(36, CGFloat(dpiField.doubleValue)))
        let margin = min(80, max(0, CGFloat(marginField.doubleValue)))
        let gap = min(80, max(0, CGFloat(gapField.doubleValue)))
        return PageSpec(
            paperSize: paperSizeControl.selectedSegment == 1 ? .a4 : .a3,
            landscape: orientationControl.selectedSegment == 1,
            dpi: dpi,
            marginMM: margin,
            gapMM: gap,
            allowRotation: rotationCheck.state == .on
        )
    }

    @objc private func addImages() {
        guard !isImporting else { return }
        let panel = NSOpenPanel()
        panel.title = "Chọn ảnh cần xếp lên \(currentSpec.paperName)"
        panel.prompt = "Thêm ảnh"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.tiff, .png, .jpeg, .bmp, .gif, .heic]
        if panel.runModal() == .OK { process(urls: panel.urls) }
    }

    @objc private func addImageFromGoogleDrive() {
        guard !isImporting else { return }
        let alert = NSAlert()
        alert.messageText = "Thêm ảnh từ Google Drive"
        alert.informativeText = "Dán link chia sẻ của một thư mục Google Drive chứa ảnh, hoặc link của một tệp ảnh. Thư mục/tệp cần bật quyền “Bất kỳ ai có đường liên kết”."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Tải ảnh")
        alert.addButton(withTitle: "Hủy")

        let linkField = NSTextField(frame: NSRect(x: 0, y: 0, width: 480, height: 26))
        linkField.placeholderString = "https://drive.google.com/drive/folders/..."
        linkField.lineBreakMode = .byTruncatingMiddle
        alert.accessoryView = linkField
        alert.window.initialFirstResponder = linkField

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let link = linkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else {
            showError(GoogleDriveDownloadError.invalidLink.localizedDescription)
            return
        }

        isImporting = true
        updateControls()
        showImportProgress(0, message: "Đang kết nối Google Drive…", status: "Đang tải ảnh từ Google Drive… 0%")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let downloadedURLs = try await GoogleDriveDownloader().downloadAll(from: link) { [weak self] value in
                    self?.showImportProgress(
                        value.percent,
                        message: value.message,
                        status: "Đang tải ảnh từ Google Drive… \(value.percent)%"
                    )
                }
                self.preview.hideLoadingProgress()
                self.isImporting = false
                self.process(urls: downloadedURLs)
            } catch {
                self.preview.hideLoadingProgress()
                self.isImporting = false
                self.updateControls()
                self.showError(error.localizedDescription)
            }
        }
    }

    func openFromMenu() {
        addImages()
    }

    func openGoogleDriveFromMenu() {
        addImageFromGoogleDrive()
    }

    func printFromMenu() {
        printLayout()
    }

    func importFiles(_ urls: [URL]) {
        process(urls: urls)
    }

    private func process(urls: [URL]) {
        guard !urls.isEmpty, !isImporting else { return }

        var skippedDuplicates: [String] = []
        var importedSources = Set(pieces.map { normalizedSourceURL($0.sourceURL) })
        var queuedURLs: [URL] = []
        for url in urls {
            let sourceURL = normalizedSourceURL(url)
            guard !importedSources.contains(sourceURL) else {
                skippedDuplicates.append(url.lastPathComponent)
                continue
            }
            importedSources.insert(sourceURL)
            queuedURLs.append(url)
        }

        guard !queuedURLs.isEmpty else {
            if !skippedDuplicates.isEmpty {
                statusLabel.stringValue = "Đã bỏ qua tệp đã có: \(skippedDuplicates.joined(separator: ", "))"
                statusLabel.textColor = .systemOrange
            }
            return
        }

        let wasEmpty = pieces.isEmpty
        let splitObjects = splitCheck.state == .on
        let totalFiles = queuedURLs.count
        importGeneration += 1
        let generation = importGeneration
        isImporting = true
        preview.showLoadingProgress(0, message: "Đang chuẩn bị ảnh…")
        updateControls()
        showImportProgress(0, message: "Đang chuẩn bị ảnh…")
        view.window?.displayIfNeeded()

        imageQueue.async { [weak self] in
            guard let self else { return }
            var loadedGroups: [[Piece]] = []
            var errors: [String] = []

            for (index, url) in queuedURLs.enumerated() {
                let fileName = url.lastPathComponent
                do {
                    let loaded = try ImageProcessor.loadPieces(
                        from: url,
                        splitObjects: splitObjects,
                        progress: { [weak self] value in
                            let overall = ((index * 100 + value.percent) * 85) /
                                max(100, totalFiles * 100)
                            DispatchQueue.main.async {
                                guard let self,
                                      self.isImporting,
                                      self.importGeneration == generation else { return }
                                self.showImportProgress(
                                    overall,
                                    message: "\(value.stage)\n\(fileName) • tệp \(index + 1)/\(totalFiles)"
                                )
                            }
                        }
                    )
                    loadedGroups.append(loaded)
                } catch {
                    errors.append(error.localizedDescription)
                }

                let completed = (index + 1) * 85 / max(1, totalFiles)
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.isImporting,
                          self.importGeneration == generation else { return }
                    self.showImportProgress(
                        completed,
                        message: "Đã xử lý \(index + 1)/\(totalFiles) tệp"
                    )
                }
            }

            DispatchQueue.main.async { [weak self] in
                self?.finishImageImport(
                    loadedGroups: loadedGroups,
                    errors: errors,
                    skippedDuplicates: skippedDuplicates,
                    wasEmpty: wasEmpty,
                    generation: generation
                )
            }
        }
    }

    private func finishImageImport(
        loadedGroups: [[Piece]],
        errors: [String],
        skippedDuplicates: [String],
        wasEmpty: Bool,
        generation: Int
    ) {
        guard isImporting, importGeneration == generation else { return }
        let loadedPieces = loadedGroups.flatMap { $0 }
        pieces.append(contentsOf: loadedPieces)
        if wasEmpty, let first = loadedPieces.first {
            dpiField.doubleValue = Double(first.dpiX)
        }
        reloadPieceOutline()

        guard !loadedPieces.isEmpty else {
            showImportProgress(100, message: "Hoàn tất", status: "Hoàn tất • 100%")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.completeImageImport(
                    errors: errors,
                    skippedDuplicates: skippedDuplicates,
                    generation: generation
                )
            }
            return
        }

        layoutDebounceTimer?.invalidate()
        layoutDebounceTimer = nil
        let spec = currentSpec
        let snapshot = pieces
        latestLayoutKey = LayoutRequestKey(pieceIDs: snapshot.map(\.id), spec: spec)
        layoutGeneration += 1
        let activeLayoutGeneration = layoutGeneration
        isLayoutUpdating = true
        hasManualAdjustments = false
        preview.allowsPlacementInteraction = false
        showImportProgress(
            88,
            message: "Đang sắp xếp vật thể lên trang \(spec.paperName)…",
            status: "Đang tạo bố cục \(spec.paperName)… 88%"
        )

        layoutQueue.async { [weak self] in
            guard let self else { return }
            let result: Result<[LayoutPage], Error>
            do {
                result = .success(try LayoutEngine.arrange(pieces: snapshot, spec: spec))
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.isImporting,
                      self.importGeneration == generation else { return }
                self.applyLayoutResult(result, spec: spec, generation: activeLayoutGeneration)
                self.showImportProgress(100, message: "Hoàn tất", status: "Hoàn tất • 100%")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.completeImageImport(
                        errors: errors,
                        skippedDuplicates: skippedDuplicates,
                        generation: generation
                    )
                }
            }
        }
    }

    private func showImportProgress(_ percent: Int, message: String, status: String? = nil) {
        preview.showLoadingProgress(percent, message: message)
        statusLabel.stringValue = status ?? "Đang phân tích ảnh… \(percent)%"
        statusLabel.textColor = .secondaryLabelColor
        view.window?.displayIfNeeded()
    }

    private func completeImageImport(
        errors: [String],
        skippedDuplicates: [String],
        generation: Int
    ) {
        guard isImporting, importGeneration == generation else { return }
        preview.hideLoadingProgress()
        isImporting = false
        updateControls()

        if !skippedDuplicates.isEmpty {
            statusLabel.stringValue = "Đã bỏ qua tệp đã có: \(skippedDuplicates.joined(separator: ", "))"
            statusLabel.textColor = .systemOrange
        }
        if !errors.isEmpty {
            showError(errors.joined(separator: "\n"))
        }
    }

    private func reloadPieceOutline(expandNewGroups: Bool = false) {
        let previouslyExpanded = Set(
            pieceGroups
                .filter { outlineView.isItemExpanded($0) }
                .map { normalizedSourceURL($0.sourceURL) }
        )
        let previousGroupURLs = Set(pieceGroups.map { normalizedSourceURL($0.sourceURL) })
        let selectedPieceIDs = Set(outlineView.selectedRowIndexes.compactMap { row -> UUID? in
            (outlineView.item(atRow: row) as? PieceNode)?.piece.id
        })
        let selectedGroupURLs = Set(outlineView.selectedRowIndexes.compactMap { row -> URL? in
            guard let group = outlineView.item(atRow: row) as? PieceFileGroup else { return nil }
            return normalizedSourceURL(group.sourceURL)
        })

        let existingGroups = Dictionary(
            uniqueKeysWithValues: pieceGroups.map { (normalizedSourceURL($0.sourceURL), $0) }
        )
        let existingNodes = Dictionary(
            uniqueKeysWithValues: pieceGroups
                .flatMap(\.children)
                .map { ($0.piece.id, $0) }
        )
        existingGroups.values.forEach { $0.children.removeAll(keepingCapacity: true) }

        var orderedGroups: [PieceFileGroup] = []
        var groupsByURL: [URL: PieceFileGroup] = [:]
        for piece in pieces {
            let sourceURL = normalizedSourceURL(piece.sourceURL)
            let group: PieceFileGroup
            if let current = groupsByURL[sourceURL] {
                group = current
            } else if let existing = existingGroups[sourceURL] {
                group = existing
                groupsByURL[sourceURL] = existing
                orderedGroups.append(existing)
            } else {
                let created = PieceFileGroup(sourceURL: sourceURL)
                group = created
                groupsByURL[sourceURL] = created
                orderedGroups.append(created)
            }
            group.children.append(existingNodes[piece.id] ?? PieceNode(piece: piece))
        }
        pieceGroups = orderedGroups
        outlineView.reloadData()

        for group in pieceGroups {
            let sourceURL = normalizedSourceURL(group.sourceURL)
            if previouslyExpanded.contains(sourceURL) ||
                (expandNewGroups && !previousGroupURLs.contains(sourceURL)) {
                outlineView.expandItem(group)
            }
        }

        var restoredRows = IndexSet()
        for group in pieceGroups {
            let sourceURL = normalizedSourceURL(group.sourceURL)
            if selectedGroupURLs.contains(sourceURL) {
                let row = outlineView.row(forItem: group)
                if row >= 0 { restoredRows.insert(row) }
            }
            for node in group.children where selectedPieceIDs.contains(node.piece.id) {
                outlineView.expandItem(group)
                let row = outlineView.row(forItem: node)
                if row >= 0 { restoredRows.insert(row) }
            }
        }
        if !restoredRows.isEmpty {
            outlineView.selectRowIndexes(restoredRows, byExtendingSelection: false)
        }
    }

    private func normalizedSourceURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    @objc private func removeSelected() {
        guard !isImporting else { return }
        var pieceIDs = Set<UUID>()
        for row in outlineView.selectedRowIndexes {
            if let group = outlineView.item(atRow: row) as? PieceFileGroup {
                pieceIDs.formUnion(group.children.map { $0.piece.id })
            } else if let node = outlineView.item(atRow: row) as? PieceNode {
                pieceIDs.insert(node.piece.id)
            }
        }
        guard !pieceIDs.isEmpty else { return }
        pieces.removeAll { pieceIDs.contains($0.id) }
        reloadPieceOutline(expandNewGroups: false)
        rebuildLayout(showAlert: false)
    }

    @objc private func clearAll() {
        guard !isImporting else { return }
        invalidatePendingLayout()
        pieces.removeAll()
        pages.removeAll()
        currentPage = 0
        displayedError = nil
        displayedSpec = currentSpec
        hasManualAdjustments = false
        latestLayoutKey = LayoutRequestKey(pieceIDs: [], spec: displayedSpec)
        reloadPieceOutline(expandNewGroups: false)
        updateControls()
    }

    @objc private func settingsChanged() {
        guard !isImporting else { return }
        rebuildLayout(showAlert: false)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard !isImporting else { return }
        requestLayoutRebuild(debounce: 0.07)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isImporting else { return }
        rebuildLayout(showAlert: false)
    }

    private func rebuildLayout(showAlert: Bool) {
        if showAlert {
            rebuildLayoutSynchronously(showAlert: true)
        } else {
            requestLayoutRebuild(debounce: 0)
        }
    }

    private func requestLayoutRebuild(debounce: TimeInterval) {
        let spec = currentSpec
        let snapshot = pieces
        let key = LayoutRequestKey(pieceIDs: snapshot.map(\.id), spec: spec)
        guard latestLayoutKey != key else { return }

        latestLayoutKey = key
        layoutGeneration += 1
        let generation = layoutGeneration
        hasManualAdjustments = false
        layoutDebounceTimer?.invalidate()
        layoutDebounceTimer = nil

        guard !snapshot.isEmpty else {
            pages = []
            currentPage = 0
            displayedSpec = spec
            displayedError = nil
            isLayoutUpdating = false
            updateControls()
            return
        }

        isLayoutUpdating = true
        preview.allowsPlacementInteraction = false
        printButton.isEnabled = false
        exportPDFButton.isEnabled = false
        exportTIFFButton.isEnabled = false
        statusLabel.stringValue = "Đang cập nhật bố cục…"
        statusLabel.textColor = .secondaryLabelColor

        let startWork = { [weak self] in
            guard let self else { return }
            self.layoutDebounceTimer = nil
            self.layoutQueue.async { [weak self] in
                guard let self else { return }
                let result: Result<[LayoutPage], Error>
                do {
                    result = .success(try LayoutEngine.arrange(pieces: snapshot, spec: spec))
                } catch {
                    result = .failure(error)
                }

                DispatchQueue.main.async { [weak self] in
                    self?.applyLayoutResult(result, spec: spec, generation: generation)
                }
            }
        }

        if debounce > 0 {
            let timer = Timer(timeInterval: debounce, repeats: false) { _ in startWork() }
            layoutDebounceTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            startWork()
        }
    }

    private func applyLayoutResult(
        _ result: Result<[LayoutPage], Error>,
        spec: PageSpec,
        generation: Int
    ) {
        guard generation == layoutGeneration else { return }
        isLayoutUpdating = false
        hasManualAdjustments = false
        displayedSpec = spec
        displayedError = nil

        switch result {
        case .success(let arrangedPages):
            pages = arrangedPages
            currentPage = min(currentPage, max(0, pages.count - 1))
        case .failure(let error):
            pages = []
            currentPage = 0
            displayedError = error.localizedDescription
        }
        updateControls()
    }

    private func rebuildLayoutSynchronously(showAlert: Bool) {
        invalidatePendingLayout()
        let spec = currentSpec
        latestLayoutKey = LayoutRequestKey(pieceIDs: pieces.map(\.id), spec: spec)
        displayedSpec = spec
        displayedError = nil
        hasManualAdjustments = false
        do {
            pages = try LayoutEngine.arrange(pieces: pieces, spec: spec)
            currentPage = min(currentPage, max(0, pages.count - 1))
        } catch {
            pages = []
            currentPage = 0
            displayedError = error.localizedDescription
            if showAlert { self.showError(error.localizedDescription) }
        }
        updateControls()
    }

    private func invalidatePendingLayout() {
        layoutDebounceTimer?.invalidate()
        layoutDebounceTimer = nil
        layoutGeneration += 1
        isLayoutUpdating = false
    }

    private func updateControls() {
        let hasPages = !pages.isEmpty
        let acceptsInput = !isImporting
        addButton.isEnabled = acceptsInput
        driveButton.isEnabled = acceptsInput
        removeButton.isEnabled = acceptsInput && !outlineView.selectedRowIndexes.isEmpty
        clearButton.isEnabled = acceptsInput && !pieces.isEmpty
        paperSizeControl.isEnabled = acceptsInput
        orientationControl.isEnabled = acceptsInput
        marginField.isEnabled = acceptsInput
        gapField.isEnabled = acceptsInput
        rotationCheck.isEnabled = acceptsInput
        splitCheck.isEnabled = acceptsInput
        outlineView.isEnabled = acceptsInput
        printButton.isEnabled = hasPages && !isLayoutUpdating && acceptsInput
        exportPDFButton.isEnabled = hasPages && !isLayoutUpdating && acceptsInput
        exportTIFFButton.isEnabled = hasPages && !isLayoutUpdating && acceptsInput
        previousButton.isEnabled = currentPage > 0 && acceptsInput
        nextButton.isEnabled = currentPage + 1 < pages.count && acceptsInput
        preview.page = hasPages ? pages[currentPage] : nil
        preview.spec = displayedSpec
        preview.allowsPlacementInteraction = hasPages && !isLayoutUpdating && acceptsInput
        let selectedNode = outlineView.selectedRow >= 0
            ? outlineView.item(atRow: outlineView.selectedRow) as? PieceNode
            : nil
        if hasPages,
           let selectedNode,
           pages[currentPage].placements.contains(where: { $0.piece.id == selectedNode.piece.id }) {
            preview.selectedPieceID = selectedNode.piece.id
        } else {
            preview.selectedPieceID = nil
        }
        pageLabel.stringValue = hasPages ? "Trang \(currentPage + 1)/\(pages.count)" : "Trang 0/0"

        updateStatusLabel()
    }

    private func updateStatusLabel() {
        if isImporting {
            return
        } else if isLayoutUpdating {
            statusLabel.stringValue = "Đang cập nhật bố cục…"
            statusLabel.textColor = .secondaryLabelColor
        } else if let displayedError {
            statusLabel.stringValue = displayedError
            statusLabel.textColor = .systemRed
        } else if pieces.isEmpty {
            statusLabel.stringValue = "Chưa có ảnh"
            statusLabel.textColor = .secondaryLabelColor
        } else {
            let spec = currentSpec
            let manualText = hasManualAdjustments ? " • đã chỉnh thủ công" : ""
            statusLabel.stringValue = String(
                format: "%d vật thể • %d trang • %.0f DPI • tỷ lệ 100%%%@",
                pieces.count,
                pages.count,
                spec.dpi,
                manualText
            )
            statusLabel.textColor = hasManualAdjustments ? .systemBlue : .systemGreen
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSynchronizingOutlineSelection else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let selectedItem = outlineView.item(atRow: row) else {
            updateControls()
            return
        }

        if let group = selectedItem as? PieceFileGroup {
            isSynchronizingOutlineSelection = true
            if !outlineView.isItemExpanded(group) {
                outlineView.expandItem(group)
            }
            let groupRow = outlineView.row(forItem: group)
            if groupRow >= 0 {
                outlineView.selectRowIndexes(IndexSet(integer: groupRow), byExtendingSelection: false)
                outlineView.scrollRowToVisible(groupRow)
            }
            isSynchronizingOutlineSelection = false

            let groupPieceIDs = Set(group.children.map { $0.piece.id })
            if let pageIndex = pages.firstIndex(where: { page in
                page.placements.contains(where: { groupPieceIDs.contains($0.piece.id) })
            }) {
                currentPage = pageIndex
            }
            updateControls()
            return
        }
        guard let node = selectedItem as? PieceNode else { return }
        let selectedID = node.piece.id
        guard let pageIndex = pages.firstIndex(where: { page in
            page.placements.contains(where: { $0.piece.id == selectedID })
        }) else {
            updateControls()
            return
        }

        currentPage = pageIndex
        updateControls()
    }

    @objc private func previousPage() {
        guard currentPage > 0 else { return }
        currentPage -= 1
        updateControls()
    }

    @objc private func nextPage() {
        guard currentPage + 1 < pages.count else { return }
        currentPage += 1
        updateControls()
    }

    @objc private func exportPDF() {
        guard !isImporting, !isLayoutUpdating, !pages.isEmpty else { return }
        let spec = currentSpec
        let panel = NSSavePanel()
        panel.title = "Xuất bố cục \(spec.paperName) dạng PDF"
        panel.nameFieldStringValue = "Bo-cuc-\(spec.paperName).pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Exporter.writePDF(pages: pages, spec: spec, to: url)
            showSuccess(url: url)
        } catch { showError(error.localizedDescription) }
    }

    @objc private func printLayout() {
        guard !isImporting, !isLayoutUpdating, !pages.isEmpty else { return }
        let spec = currentSpec
        let printView = LayoutPrintView(pages: pages, spec: spec)
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.paperSize = NSSize(
            width: spec.paperSize.portraitWidthMM / 25.4 * 72,
            height: spec.paperSize.portraitHeightMM / 25.4 * 72
        )
        printInfo.orientation = spec.landscape ? .landscape : .portrait
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false
        printInfo.horizontalPagination = .clip
        printInfo.verticalPagination = .clip
        printInfo.scalingFactor = 1

        let operation = NSPrintOperation(view: printView, printInfo: printInfo)
        operation.jobTitle = "Bố cục \(spec.paperName)"
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.run()
    }

    @objc private func exportTIFF() {
        guard !isImporting, !isLayoutUpdating, !pages.isEmpty else { return }
        let spec = currentSpec
        let panel = NSSavePanel()
        panel.title = "Xuất bố cục \(spec.paperName) dạng TIFF"
        panel.nameFieldStringValue = "Bo-cuc-\(spec.paperName).tif"
        panel.allowedContentTypes = [.tiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Exporter.writeTIFF(pages: pages, spec: spec, to: url)
            showSuccess(url: url)
        } catch { showError(error.localizedDescription) }
    }

    private func showSuccess(url: URL) {
        let alert = NSAlert()
        alert.messageText = "Đã xuất thành công"
        alert.informativeText = "Tệp được lưu tại:\n\(url.path)\n\nKhi in, chọn 100% / Actual Size và tắt “Fit to page”."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Không thể hoàn tất"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return pieceGroups.count }
        return (item as? PieceFileGroup)?.children.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let group = item as? PieceFileGroup {
            return group.children[index]
        }
        return pieceGroups[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is PieceFileGroup
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        return true
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let expandingGroup = notification.userInfo?["NSObject"] as? PieceFileGroup else { return }
        for group in pieceGroups where group !== expandingGroup && outlineView.isItemExpanded(group) {
            outlineView.collapseItem(group)
        }
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        viewFor tableColumn: NSTableColumn?,
        item: Any
    ) -> NSView? {
        let isGroup = item is PieceFileGroup
        let identifier = NSUserInterfaceItemIdentifier(isGroup ? "FileGroupCell" : "PieceCell")
        let cell: NSTableCellView

        if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 2
            cell.textField = label
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 7),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -7),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }

        if let group = item as? PieceFileGroup {
            cell.textField?.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            cell.textField?.stringValue = "\(group.sourceURL.lastPathComponent)\n\(group.children.count) vật thể"
        } else if let node = item as? PieceNode {
            let piece = node.piece
            let group = pieceGroups.first { group in
                group.children.contains(where: { $0 === node })
            }
            let childIndex = group?.children.firstIndex(where: { $0 === node }) ?? 0
            cell.textField?.font = NSFont.systemFont(ofSize: 13, weight: .regular)
            cell.textField?.stringValue = String(
                format: "Vật thể %d\n%.1f × %.1f mm  •  %.0f DPI",
                childIndex + 1,
                piece.widthMM,
                piece.heightMM,
                piece.dpiX
            )
        }
        return cell
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var mainController: MainViewController?
    private var licenseWindow: NSWindow?
    private var licenseController: LicenseActivationViewController?
    private var licenseRefreshTimer: Timer?
    private var pendingFiles: [URL] = []
    private var isCheckingLicense = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        guard LicenseManager.shared.storedLicenseKey != nil else {
            showLicenseWindow(requiresManualEntry: true)
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let session = try await LicenseManager.shared.verifyStoredLicense()
                self.acceptLicenseSession(session)
            } catch {
                if (error as? LicenseError)?.invalidatesStoredLicense == true {
                    LicenseManager.shared.clearStoredLicense()
                }
                self.showLicenseWindow(requiresManualEntry: true)
                self.showLicenseNotice(
                    title: "Không thể tự động xác thực key",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func showMainWindow(session: LicenseSession) {
        if let window {
            mainController?.updateLicenseInfo(session)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let controller = MainViewController()
        controller.updateLicenseInfo(session)
        mainController = controller
        let window = NSWindow(contentViewController: controller)
        window.title = "Xếp ảnh A3"
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.minSize = NSSize(width: 980, height: 680)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        if !pendingFiles.isEmpty {
            controller.importFiles(pendingFiles)
            pendingFiles.removeAll()
        }
    }

    private func showLicenseWindow(requiresManualEntry: Bool) {
        if let licenseWindow, licenseWindow.isVisible {
            licenseWindow.makeKeyAndOrderFront(nil)
            return
        }
        licenseWindow = nil
        licenseController = nil

        let controller = LicenseActivationViewController(
            requiresManualEntry: requiresManualEntry
        )
        controller.onActivated = { [weak self] session in
            self?.acceptLicenseSession(session)
        }

        let licenseWindow = NSWindow(contentViewController: controller)
        licenseWindow.title = requiresManualEntry ? "Đăng nhập Xếp ảnh A3" : "Giấy phép Xếp ảnh A3"
        licenseWindow.styleMask = [.titled, .closable]
        licenseWindow.isReleasedWhenClosed = false
        licenseWindow.setContentSize(NSSize(width: 540, height: 360))
        licenseWindow.center()
        licenseWindow.makeKeyAndOrderFront(nil)
        self.licenseController = controller
        self.licenseWindow = licenseWindow
    }

    private func acceptLicenseSession(_ session: LicenseSession) {
        showMainWindow(session: session)
        startLicenseRefreshTimer()
        licenseWindow?.close()
        licenseWindow = nil
        licenseController = nil
        if session.isOfflineGrace {
            showLicenseNotice(
                title: "Đang dùng giấy phép ngoại tuyến",
                message: "Phần mềm sẽ kiểm tra lại key khi có Internet. Thời gian gia hạn ngoại tuyến tối đa là 72 giờ."
            )
        }
    }

    private func startLicenseRefreshTimer() {
        licenseRefreshTimer?.invalidate()
        licenseRefreshTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.checkCurrentLicense()
        }
    }

    private func checkCurrentLicense() {
        guard mainController != nil, !isCheckingLicense else { return }
        isCheckingLicense = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCheckingLicense = false }
            do {
                let session = try await LicenseManager.shared.verifyStoredLicense(allowOfflineGrace: false)
                self.mainController?.updateLicenseInfo(session)
            } catch LicenseError.network {
                // Mất mạng tạm thời không đóng công việc đang thực hiện.
            } catch {
                self.requireLicenseAgain(
                    message: error.localizedDescription,
                    clearStoredLicense: (error as? LicenseError)?.invalidatesStoredLicense == true
                )
            }
        }
    }

    private func requireLicenseAgain(message: String, clearStoredLicense: Bool) {
        guard licenseWindow?.isVisible != true else { return }
        licenseRefreshTimer?.invalidate()
        licenseRefreshTimer = nil
        if clearStoredLicense {
            LicenseManager.shared.clearStoredLicense()
        }
        showLicenseWindow(requiresManualEntry: true)
        window?.orderOut(nil)
        window?.close()
        window = nil
        mainController = nil
        showLicenseNotice(title: "Giấy phép không còn hợp lệ", message: message)
    }

    private func showLicenseNotice(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        if let licenseWindow {
            alert.beginSheetModal(for: licenseWindow)
        } else {
            alert.runModal()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidBecomeActive(_ notification: Notification) {
        checkCurrentLicense()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map(URL.init(fileURLWithPath:))
        if let mainController {
            mainController.importFiles(urls)
        } else {
            pendingFiles.append(contentsOf: urls)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    @objc func openDocument(_ sender: Any?) {
        mainController?.openFromMenu()
    }

    @objc func openGoogleDrive(_ sender: Any?) {
        mainController?.openGoogleDriveFromMenu()
    }

    @objc func printDocument(_ sender: Any?) {
        mainController?.printFromMenu()
    }

    @objc func showLicenseManager(_ sender: Any?) {
        showLicenseWindow(requiresManualEntry: false)
    }

}

@main
enum XepAnhA3Application {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--license-self-test") {
            let valid = "XAA3-ABCD-EFGH-JKLM-NP23"
            let invalidProduct = "ABCD-EFGH-JKLM-NP23"
            guard LicenseManager.normalizeKey("  xaa3-abcd-efgh-jklm-np23  ") == valid,
                  LicenseManager.isProductKey(valid),
                  !LicenseManager.isProductKey(invalidProduct) else {
                FileHandle.standardError.write(Data("LICENSE_SELF_TEST_FAILED\n".utf8))
                return
            }
            print("LICENSE_SELF_TEST_OK prefix=\(LicenseManager.productPrefix)")
            return
        }
        #if DEBUG
        if let testIndex = arguments.firstIndex(of: "--self-test"), arguments.count >= testIndex + 4 {
            runSelfTest(
                input: arguments[testIndex + 1],
                pdf: arguments[testIndex + 2],
                tiff: arguments[testIndex + 3],
                dumpPieces: arguments.contains("--debug-pieces")
            )
            return
        }
        #endif

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        buildMenu(app: app, delegate: delegate)
        app.run()
    }

    private static func runSelfTest(input: String, pdf: String, tiff: String, dumpPieces: Bool) {
        do {
            let pieces = try ImageProcessor.loadPieces(from: URL(fileURLWithPath: input), splitObjects: true)
            let dpi = pieces.first?.dpiX ?? 150
            let spec = PageSpec(landscape: false, dpi: dpi, marginMM: 0, gapMM: 0, allowRotation: true)
            let pages = try LayoutEngine.arrange(pieces: pieces, spec: spec)
            if dumpPieces {
                for (index, piece) in pieces.enumerated() {
                    let representation = NSBitmapImageRep(cgImage: piece.transparentImage(rotation: .degrees0))
                    let debugURL = URL(fileURLWithPath: pdf + "-piece-\(index + 1).png")
                    try representation.representation(using: .png, properties: [:])?.write(to: debugURL)
                }
            }
            try Exporter.writePDF(pages: pages, spec: spec, to: URL(fileURLWithPath: pdf))
            try Exporter.writeTIFF(pages: pages, spec: spec, to: URL(fileURLWithPath: tiff))
            print("SELF_TEST_OK pieces=\(pieces.count) pages=\(pages.count) dpi=\(dpi)")
            for (pageIndex, page) in pages.enumerated() {
                for placement in page.placements {
                    print("PLACEMENT page=\(pageIndex + 1) name=\(placement.piece.name) rotation=\(placement.rotation.rawValue) x=\(placement.x) y=\(placement.y) w=\(placement.width) h=\(placement.height)")
                }
            }
        } catch {
            let message = "SELF_TEST_FAILED \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
    }

    private static func buildMenu(app: NSApplication, delegate: AppDelegate) {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Giới thiệu Xếp ảnh A3", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let licenseItem = NSMenuItem(title: "Quản lý giấy phép…", action: #selector(AppDelegate.showLicenseManager(_:)), keyEquivalent: "")
        licenseItem.target = delegate
        appMenu.addItem(licenseItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Thoát Xếp ảnh A3", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "Tệp")
        let openItem = NSMenuItem(title: "Thêm ảnh…", action: #selector(AppDelegate.openDocument(_:)), keyEquivalent: "o")
        openItem.target = delegate
        fileMenu.addItem(openItem)
        let driveItem = NSMenuItem(title: "Thêm ảnh từ Google Drive…", action: #selector(AppDelegate.openGoogleDrive(_:)), keyEquivalent: "")
        driveItem.target = delegate
        fileMenu.addItem(driveItem)
        fileMenu.addItem(.separator())
        let printItem = NSMenuItem(title: "In…", action: #selector(AppDelegate.printDocument(_:)), keyEquivalent: "p")
        printItem.target = delegate
        fileMenu.addItem(printItem)
        fileItem.submenu = fileMenu

        app.mainMenu = mainMenu
    }
}
