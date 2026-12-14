import AppKit
import ScreenCaptureKit

struct Screenshot {
    let jpeg: Data
    let width: Int          // image pixels, the coordinate space Claude answers in
    let height: Int
    let screen: NSScreen
}

extension Screenshot {
    /// The screen as a coarse grey grid, to tell cheaply whether anything changed on it.
    var fingerprint: [UInt8] {
        let width = 96, height = 60
        var cells = [UInt8](repeating: 0, count: width * height)
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return cells }
        cells.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
            context?.interpolationQuality = .low
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return cells
    }

    /// Whether enough of the grid moved to be something the user did, not noise.
    static func changed(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        zip(old, new).filter { abs(Int($0) - Int($1)) > 14 }.count >= 10
    }


    /// Top left corner, in screen points, of the emptiest patch of the screen for a note of the
    /// given size: flat background with nothing drawn on it, away from the small marked controls.
    func quietSpot(for size: CGSize, avoiding marked: [CGRect]) -> CGPoint? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }

        // The screen as a coarse grey grid, one cell per 8 points.
        let cell: CGFloat = 8
        let cols = Int(screen.frame.width / cell), rows = Int(screen.frame.height / cell)
        var pixels = [UInt8](repeating: 0, count: cols * rows)
        guard let context = CGContext(
            data: &pixels, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: cols,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: rows))

        // How much each cell differs from its neighbours, as a summed-area table.
        var table = [Int](repeating: 0, count: (cols + 1) * (rows + 1))
        for row in 0..<rows {
            for col in 0..<cols {
                let value = Int(pixels[row * cols + col])
                let right = col + 1 < cols ? Int(pixels[row * cols + col + 1]) : value
                let down = row + 1 < rows ? Int(pixels[(row + 1) * cols + col]) : value
                let busy = abs(value - right) + abs(value - down)
                table[(row + 1) * (cols + 1) + col + 1] = busy
                    + table[row * (cols + 1) + col + 1] + table[(row + 1) * (cols + 1) + col]
                    - table[row * (cols + 1) + col]
            }
        }

        let width = Int(size.width / cell) + 2, height = Int(size.height / cell) + 2
        let small = marked
        var best: (score: Int, point: CGPoint)?
        // Below the menu bar, above the Dock.
        for row in 6..<max(7, rows - height - 10) {
            for col in 1..<max(2, cols - width - 1) {
                let busy = table[(row + height) * (cols + 1) + col + width] - table[row * (cols + 1) + col + width]
                    - table[(row + height) * (cols + 1) + col] + table[row * (cols + 1) + col]
                let point = CGPoint(x: CGFloat(col + 1) * cell, y: CGFloat(row + 1) * cell)
                let rect = CGRect(origin: point, size: size)
                // Between equally empty places, the one nearer a side of the screen wins.
                var score = busy + 3 * min(col, cols - col - width)
                if small.contains(where: rect.intersects) { score += 100_000 }
                if best == nil || score < best!.score { best = (score, point) }
            }
        }
        return best?.point
    }
}

enum ScreenCapture {
    /// Captures the screen under the mouse cursor, without tellyou's own overlay.
    static func captureCursorScreen() async throws -> Screenshot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main!
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw NSError(domain: "tellyou", code: 1, userInfo: [NSLocalizedDescriptionKey: t("No screen found")])
        }

        let ownWindows = content.windows.filter { $0.owningApplication?.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        // Send the image at exactly the size Claude would resize it to,
        // so the coordinates it returns need no correction for a hidden downscale.
        let scale = screen.backingScaleFactor
        let (width, height) = claudeImageSize(
            width: Int(screen.frame.width * scale),
            height: Int(screen.frame.height * scale)
        )

        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.showsCursor = true

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let jpeg = NSBitmapImageRep(cgImage: image)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw NSError(domain: "tellyou", code: 2, userInfo: [NSLocalizedDescriptionKey: t("Could not compress the screenshot")])
        }

        return Screenshot(jpeg: jpeg, width: image.width, height: image.height, screen: screen)
    }

    /// The size Claude's high-resolution tier resizes an image to:
    /// long edge up to 2576 px and at most 4784 visual tokens of 28x28 px.
    static func claudeImageSize(width: Int, height: Int) -> (Int, Int) {
        let maxEdge = 2576
        let maxTokens = 4784

        func tiles(_ value: Int) -> Int { (value + 27) / 28 }
        func fits(_ width: Int, _ height: Int) -> Bool {
            tiles(width) * 28 <= maxEdge && tiles(height) * 28 <= maxEdge
                && tiles(width) * tiles(height) <= maxTokens
        }

        if fits(width, height) { return (width, height) }
        if height > width {
            let (resizedHeight, resizedWidth) = claudeImageSize(width: height, height: width)
            return (resizedWidth, resizedHeight)
        }

        let aspect = Double(width) / Double(height)
        func heightFor(_ width: Int) -> Int {
            max(Int((Double(width) / aspect).rounded(.toNearestOrEven)), 1)
        }

        var low = 1          // always fits
        var high = width     // never fits
        while low + 1 < high {
            let middle = (low + high) / 2
            if fits(middle, heightFor(middle)) { low = middle } else { high = middle }
        }
        return (low, heightFor(low))
    }
}
