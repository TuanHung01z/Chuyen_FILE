import Cocoa
import ImageIO
import UniformTypeIdentifiers

enum Exporter {
    static func writePDF(pages: [LayoutPage], spec: PageSpec, to url: URL) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL) else {
            throw AppError.cannotCreateOutput
        }

        var mediaBox = CGRect(
            x: 0,
            y: 0,
            width: spec.widthMM / 25.4 * 72,
            height: spec.heightMM / 25.4 * 72
        )
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw AppError.cannotCreateOutput
        }

        for page in pages {
            context.beginPDFPage(nil)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(mediaBox)
            context.interpolationQuality = .high

            for placement in page.placements {
                let image = placement.piece.transparentImage(rotation: placement.rotation)
                let x = CGFloat(placement.x) / spec.dpi * 72
                let width = CGFloat(placement.width) / spec.dpi * 72
                let height = CGFloat(placement.height) / spec.dpi * 72
                let yFromTop = CGFloat(placement.y) / spec.dpi * 72
                let y = mediaBox.height - yFromTop - height
                let destination = CGRect(x: x, y: y, width: width, height: height)
                context.draw(image, in: destination)
            }

            context.endPDFPage()
        }
        context.closePDF()
    }

    static func writeTIFF(pages: [LayoutPage], spec: PageSpec, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.tiff.identifier as CFString,
            pages.count,
            nil
        ) else {
            throw AppError.cannotCreateOutput
        }

        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: spec.dpi,
            kCGImagePropertyDPIHeight: spec.dpi,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFXResolution: spec.dpi,
                kCGImagePropertyTIFFYResolution: spec.dpi,
                kCGImagePropertyTIFFResolutionUnit: 2,
                kCGImagePropertyTIFFCompression: 5
            ] as [CFString: Any]
        ]

        for page in pages {
            guard let image = renderPage(page, spec: spec) else {
                throw AppError.cannotCreateOutput
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            throw AppError.cannotWriteOutput
        }
    }

    private static func renderPage(_ page: LayoutPage, spec: PageSpec) -> CGImage? {
        let allSourcesAreCMYK = !page.placements.isEmpty && page.placements.allSatisfy {
            $0.piece.image.colorSpace?.model == .cmyk
        }
        let colorSpace = allSourcesAreCMYK ? CGColorSpaceCreateDeviceCMYK() : CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = allSourcesAreCMYK
            ? CGImageAlphaInfo.none.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: spec.pixelWidth,
            height: spec.pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: spec.pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        if allSourcesAreCMYK {
            context.setFillColor([0, 0, 0, 0])
        } else {
            context.setFillColor(NSColor.white.cgColor)
        }
        context.fill(CGRect(x: 0, y: 0, width: spec.pixelWidth, height: spec.pixelHeight))
        context.interpolationQuality = .high

        for placement in page.placements {
            let image = placement.piece.transparentImage(rotation: placement.rotation)
            let y = spec.pixelHeight - placement.y - placement.height
            let destination = CGRect(
                x: placement.x,
                y: y,
                width: placement.width,
                height: placement.height
            )
            context.draw(image, in: destination)
        }

        return context.makeImage()
    }
}
