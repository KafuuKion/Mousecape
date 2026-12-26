// From the Mousecape repository root (bash or zsh):
// swiftc Mousecape/Mousecape/src/importers/WindowsCursor{Decoder,Renderer,Source}.swift Tests/WindowsCursorImportTests.swift -o /tmp/WindowsCursorTests && /tmp/WindowsCursorTests
import Foundation
import CoreGraphics
import ImageIO

@main
enum WindowsCursorImportTests {
    static func words(_ values: [UInt32]) -> Data {
        values.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
    }

    // 2x2, bottom-up BGRA. The legacy variant has no alpha and uses an AND mask.
    static func cursor(legacy: Bool) -> Data {
        let header = words([40, 2, 4, 0x200001, 0, 0, 0, 0, 0, 0])
        let pixels = legacy
            ? Data([255,0,0,0, 0,0,0,0, 0,0,255,0, 0,0,0,0])
            : Data([0,0,255,255, 0,0,0,0, 0,255,0,128, 0,0,0,0])
        let bitmap = header + pixels + Data([64,0,0,0, 64,0,0,0])
        return Data([0,0,2,0,1,0, 2,2,0,0, 1,0,0,0]) + words([UInt32(bitmap.count),22]) + bitmap
    }

    static func animation(first: UInt32 = 1) -> Data {
        func chunk(_ tag: String, _ body: Data) -> Data {
            Data(tag.utf8) + words([UInt32(body.count)]) + body + Data(count: body.count % 2)
        }
        var data = Data("ACON".utf8) + chunk("JUNK", Data([0]))
        data += chunk("anih", words([36,2,3,0,0,0,0,6,3]))
        let icons = chunk("icon", cursor(legacy: true)) + chunk("icon", cursor(legacy: false))
        data += chunk("LIST", Data("fram".utf8) + icons)
        data += chunk("seq ", words([first,0,1])) + chunk("rate", words([3,0,3]))
        return chunk("RIFF", data)
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 4 * width, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Array(UnsafeRawBufferPointer(start: context.data, count: 4 * width * height))
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pack = root.appendingPathComponent("Pack")
        let folder = pack.appendingPathComponent("Files")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let cur = folder.appendingPathComponent("X.cur")
        let ani = folder.appendingPathComponent("Y.ani")
        let inf = pack.appendingPathComponent("Setup.inf")
        try cursor(legacy: true).write(to: cur)
        try cursor(legacy: true).write(to: root.appendingPathComponent("outside.cur"))
        try animation().write(to: ani)
        try #"""
        [DefaultInstall]
        AddReg=Scheme
        [Scheme]
        HKCU,"Control Panel\Cursors\Schemes","Demo",,"%pointerFile%,,%work%"
        [Strings]
        pointerFile="files\X.CUR"
        WORK="Files\Y.ani"
        Help="..\outside.cur"
        """#.write(to: inf, atomically: true, encoding: .utf16)
        let batch = try WindowsCursorSource.discover([inf])
        precondition(batch.sources.map { $0.role } == ["Arrow", "AppStarting"])
        precondition(batch.sources.map { $0.identifiers } == [["com.apple.coregraphics.Arrow"], ["com.apple.cursor.4"]])
        precondition(batch.warnings.contains { $0.contains("outside.cur") })
        precondition(WindowsCursorSource.identifiers(for: "Blue Vertical Resize.cur").count == 6)

        let still = try WindowsCursorDecoder.decode(batch.sources[0].url)
        precondition(still.count == 1 && still[0].hotSpot == CGPoint(x: 1, y: 0))
        let rgba = pixels(still[0].image)
        precondition(rgba[0] > 240 && rgba[3] == 255 && rgba[7] == 0 && rgba[10] > 240)
        let frames = try WindowsCursorDecoder.decode(batch.sources[1].url)
        precondition(frames.map { $0.duration } == [0.05, 0.1, 0.05])
        precondition(pixels(frames[0].image)[3] == 128 && pixels(frames[1].image) == rgba)

        let options = WindowsRenderOptions(size: CGSize(width: 4, height: 4), scales: [2,1], speed: 2)
        let result = try WindowsCursorRenderer.render(frames, options: options)
        precondition(result["HotSpotX"] as? CGFloat == 2 && result["HotSpotY"] as? CGFloat == 0)
        precondition(result["FrameCount"] as? Int == 4 && result["FrameDuration"] as? Double == 0.025)
        let strips = result["Representations"] as! [Data]
        precondition(strips.count == 2)
        for (index, data) in strips.enumerated() {
            let source = CGImageSourceCreateWithData(data as CFData, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            let w = 4 * (index + 1)
            precondition(image.width == w && image.height == 4 * w)
            let bytes = pixels(image)
            // Left edge from top to bottom: translucent green/red, red/blue twice, green/red.
            let alpha = (0..<8).map { bytes[$0 * (w / 2) * w * 4 + 3] }
            precondition(alpha == [128,255,255,255,255,255,128,255])
            precondition(bytes[1] > 115 && bytes[w*w*4] > 240 && bytes[w*w*6+2] > 240)
        }

        let long = Array(repeating: frames[0], count: 25)
        let limited = try WindowsCursorRenderer.render(long, options: WindowsRenderOptions(scales: [1], maxFrames: 25))
        precondition(limited["FrameCount"] as? Int == 24)
        for bad in [WindowsRenderOptions(scales: [3]), WindowsRenderOptions(speed: 0),
                    WindowsRenderOptions(hotSpot: CGPoint(x: 2, y: 0)),
                    WindowsRenderOptions(size: CGSize(width: 4096, height: 4096), scales: [2])] {
            precondition((try? WindowsCursorRenderer.render(frames, options: bad)) == nil)
        }
        var invalidHotspot = cursor(legacy: true)
        invalidHotspot[10] = 2
        for bad in [invalidHotspot, animation(first: 2), animation().prefix(6), animation().dropLast(),
                    cursor(legacy: true).dropLast()] {
            try bad.write(to: ani)
            precondition((try? WindowsCursorDecoder.decode(ani)) == nil)
        }
        print("Windows cursor import tests passed.")
    }
}
