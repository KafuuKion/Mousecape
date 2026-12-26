import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct WindowsRenderOptions: Equatable {
    var size: CGSize? = nil
    var scales: [Int] = [1, 2, 5, 10]
    var nearest = true
    var speed: Double = 1
    var duration: Double? = nil
    var maxFrames: Int = 24
    var hotSpot: CGPoint? = nil
}

enum WindowsCursorRenderer {
    private struct RenderError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func render(_ frames: [WindowsFrame], options: WindowsRenderOptions) throws -> [String: Any] {
        guard let first = frames.first else { throw RenderError("This cursor has no frames.") }
        let size = options.size ?? CGSize(width: first.image.width, height: first.image.height)
        guard [size.width, size.height].allSatisfy({ (1...4096).contains($0) && $0.rounded() == $0 }) else {
            throw RenderError("Use whole cursor dimensions between 1 and 4096 points.")
        }
        let scales = Set(options.scales)
        guard !scales.isEmpty, scales.isSubset(of: [1, 2, 5, 10]) else {
            throw RenderError("Choose at least one of the supported scales (1x, 2x, 5x, 10x).")
        }
        guard options.maxFrames > 0, options.speed.isFinite, options.speed > 0 else {
            throw RenderError("The frame limit and playback speed must be positive.")
        }
        func scaledHotSpot(_ frame: WindowsFrame) -> CGPoint {
            CGPoint(x: frame.hotSpot.x * size.width / CGFloat(frame.image.width),
                    y: frame.hotSpot.y * size.height / CGFloat(frame.image.height))
        }
        let reference = scaledHotSpot(first)
        let hotSpot = options.hotSpot ?? reference
        guard CGRect(origin: .zero, size: size).contains(hotSpot) else {
            throw RenderError("Place the hotspot inside the cursor.")
        }

        let limit = min(options.maxFrames, 24)
        var indices: [Int]
        let duration: Double
        if frames.count == 1 {
            indices = [0]
            duration = 1
        } else if let fixed = options.duration {
            // Explicit timing gives each selected frame the same duration.
            let count = min(frames.count, limit)
            indices = (0..<count).map { $0 * frames.count / count }
            duration = fixed
        } else {
            guard frames.allSatisfy({ $0.duration.isFinite && $0.duration > 0 }) else {
                throw RenderError("The source has an invalid frame duration.")
            }
            let cycle = frames.reduce(0.0) { $0 + $1.duration }
            guard cycle.isFinite else { throw RenderError("The animation is too long.") }
            indices = timeline(frames, cycle: cycle, limit: limit)
            duration = cycle / Double(indices.count) / options.speed
        }
        guard duration > 0, duration.isFinite else {
            throw RenderError("Use a positive, finite duration per frame.")
        }
        let pixels = Int(size.width) * Int(size.height) * indices.count
        guard pixels * scales.reduce(0, { $0 + $1 * $1 }) <= 32 * 1024 * 1024 else {
            throw RenderError("This cursor exceeds 32 megapixels. Reduce its size, scales or frame limit.")
        }

        // Mousecape stores one hotspot for the entire strip. Align the artwork
        // before applying a user override, which changes only the click point.
        let offsets = indices.map { index -> CGPoint in
            let point = scaledHotSpot(frames[index])
            return CGPoint(x: reference.x - point.x, y: reference.y - point.y)
        }
        let strips = try scales.sorted().map { scale in
            try autoreleasepool {
                try strip(indices.map { frames[$0].image }, offsets: offsets, size: size,
                          scale: scale, nearest: options.nearest)
            }
        }
        return ["FrameCount": indices.count, "FrameDuration": duration,
                "HotSpotX": hotSpot.x, "HotSpotY": hotSpot.y,
                "PointsWide": size.width, "PointsHigh": size.height, "Representations": strips]
    }

    // Choose the smallest strip with the least total transition-time error.
    // Reserve a slot per source step whenever all steps fit.
    private static func timeline(_ frames: [WindowsFrame], cycle: Double, limit: Int) -> [Int] {
        var best = [Int]()
        var bestError = Double.infinity
        for count in min(frames.count, limit)...limit {
            var result = [Int]()
            var elapsed = 0.0
            var error = 0.0
            for (i, frame) in frames.enumerated() {
                elapsed += frame.duration
                let fraction = elapsed / cycle
                let reserve = frames.count <= count ? frames.count - i - 1 : 0
                let minimum = result.count + ((frames.count <= count || i == 0) ? 1 : 0)
                let end = min(count - reserve, max(minimum, Int((fraction * Double(count)).rounded())))
                result.append(contentsOf: repeatElement(i, count: end - result.count))
                error += abs(Double(end) / Double(count) - fraction)
            }
            if error < bestError - 1e-10 {
                best = result
                bestError = error
            }
            if bestError < 1e-10 { break }
        }
        return best
    }

    private static func strip(_ images: [CGImage], offsets: [CGPoint], size: CGSize,
                              scale: Int, nearest: Bool) throws -> Data {
        let w = Int(size.width) * scale
        let h = Int(size.height) * scale
        let height = h * images.count
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: height, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw RenderError("Could not allocate the cursor strip.")
        }
        context.interpolationQuality = nearest ? .none : .high
        for (i, image) in images.enumerated() {
            let cell = CGRect(x: 0, y: height - (i + 1) * h, width: w, height: h)
            let dx = (offsets[i].x * CGFloat(scale)).rounded()
            let dy = (offsets[i].y * CGFloat(scale)).rounded()
            context.saveGState()
            context.clip(to: cell)
            context.draw(image, in: cell.offsetBy(dx: dx, dy: -dy))
            context.restoreGState()
        }

        let png = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            throw RenderError("Could not create the cursor PNG.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError("Could not encode the cursor PNG.") }
        return png as Data
    }
}
