import Foundation
import CoreGraphics
import ImageIO

struct WindowsFrame {
    let image: CGImage
    let hotSpot: CGPoint   // Pixels from the upper left
    let duration: Double   // Seconds
}

enum WindowsCursorDecoder {
    private enum Failure: LocalizedError {
        case invalid, unsupported, limit

        var errorDescription: String? {
            switch self {
            case .invalid: return "The Windows cursor is incomplete or malformed."
            case .unsupported: return "Unsupported Windows cursor image format."
            case .limit: return "The Windows cursor exceeds the import size or frame limit."
            }
        }
    }

    // All offsets are relative to the enclosing chunk, including nested RIFF lists.
    private struct Bytes {
        let data: Data
        var count: Int { data.count }

        func slice(_ offset: Int, _ length: Int) throws -> Bytes {
            guard offset >= 0, length >= 0, offset <= count - length else { throw Failure.invalid }
            let start = data.startIndex + offset
            return Bytes(data: data[start..<(start + length)])
        }

        // Read only after validating the complete header or pixel plane.
        subscript(_ offset: Int) -> Int { Int(data[data.startIndex + offset]) }
        func word(_ offset: Int) -> Int { self[offset] | (self[offset + 1] << 8) }
        func dword(_ offset: Int) -> Int { word(offset) | (word(offset + 2) << 16) }

        func chunks(from start: Int, _ visit: (Int, Bytes) throws -> Void) throws {
            var offset = start
            var entries = 0
            while offset < count {
                guard count - offset >= 8 else { throw Failure.invalid }
                entries += 1
                guard entries <= 16384 else { throw Failure.limit }
                let size = dword(offset + 4)
                try visit(dword(offset), slice(offset + 8, size))
                offset += 8 + size + (size & 1)
                guard offset <= count else { throw Failure.invalid }
            }
        }
    }

    static func decode(_ url: URL) throws -> [WindowsFrame] {
        let limit = 64 * 1024 * 1024
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw Failure.invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try file.seekToEnd() <= limit else { throw Failure.limit }
        try file.seek(toOffset: 0)
        guard let data = try file.read(upToCount: limit + 1), data.count >= 6 else { throw Failure.invalid }
        guard data.count <= limit else { throw Failure.limit }
        let bytes = Bytes(data: data)
        if bytes.dword(0) == 0x46464952 { // RIFF
            guard bytes.count >= 8 else { throw Failure.invalid }
            let riff = try bytes.slice(8, bytes.dword(4))
            guard riff.count >= 4, riff.dword(0) == 0x4e4f4341 else { throw Failure.invalid } // ACON
            return try animation(riff)
        }
        return [try cursor(bytes, allowIcon: false)]
    }

    private static func animation(_ riff: Bytes) throws -> [WindowsFrame] {
        var header: Bytes?, sequence: Bytes?, rates: Bytes?, frames: Bytes?
        try riff.chunks(from: 4) { tag, payload in
            switch tag {
            case 0x68696e61: header = payload // anih
            case 0x20716573: sequence = payload // seq
            case 0x65746172: rates = payload // rate
            case 0x5453494c where payload.count >= 4 && payload.dword(0) == 0x6d617266:
                frames = payload // LIST fram
            default: break
            }
        }
        guard let info = header, info.count >= 36, let list = frames else { throw Failure.invalid }
        let count = info.dword(4), steps = info.dword(8), flags = info.dword(32)
        guard flags & 1 != 0 else { throw Failure.unsupported }
        guard count > 0, steps > 0 else { throw Failure.invalid }
        guard count <= 4096, steps <= 4096 else { throw Failure.limit }
        if flags & 2 != 0 && sequence == nil { throw Failure.invalid }
        if let order = sequence, order.count < steps * 4 { throw Failure.invalid }
        if let times = rates, times.count < steps * 4 { throw Failure.invalid }

        var icons = [Bytes]()
        try list.chunks(from: 4) { tag, payload in
            if tag == 0x6e6f6369 { icons.append(payload) } // icon
        }
        guard icons.count == count else { throw Failure.invalid }
        var cache = [Int: WindowsFrame]()
        var result = [WindowsFrame]()
        var pixels = 0
        for step in 0..<steps {
            let index = sequence?.dword(step * 4) ?? step
            guard index < count else { throw Failure.invalid }
            let frame = try cache[index] ?? cursor(icons[index], allowIcon: true)
            cache[index] = frame
            pixels += frame.image.width * frame.image.height
            guard pixels <= 16 * 1024 * 1024 else { throw Failure.limit }
            let rate = rates?.dword(step * 4) ?? 0
            let ticks = rate > 0 ? rate : info.dword(28)
            result.append(WindowsFrame(image: frame.image, hotSpot: frame.hotSpot,
                                       duration: ticks > 0 ? Double(ticks) / 60 : 0.1))
        }
        return result
    }

    private static func cursor(_ bytes: Bytes, allowIcon: Bool) throws -> WindowsFrame {
        guard bytes.count >= 6, bytes.word(0) == 0 else { throw Failure.invalid }
        let type = bytes.word(2), count = bytes.word(4)
        guard type == 2 || (allowIcon && type == 1), count > 0,
              bytes.count >= 6 + count * 16 else { throw Failure.invalid }
        guard count <= 256 else { throw Failure.limit }
        var best = 6, width = 0, height = 0
        for index in 0..<count {
            let entry = 6 + index * 16
            let w = bytes[entry] == 0 ? 256 : bytes[entry]
            let h = bytes[entry + 1] == 0 ? 256 : bytes[entry + 1]
            if w * h > width * height {
                best = entry
                width = w
                height = h
            }
        }
        let x = type == 2 ? bytes.word(best + 4) : 0
        let y = type == 2 ? bytes.word(best + 6) : 0
        let offset = bytes.dword(best + 12)
        guard x < width, y < height, offset >= 6 + count * 16 else { throw Failure.invalid }
        let body = try bytes.slice(offset, bytes.dword(best + 8))
        let image: CGImage
        if body.data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
            guard body.count >= 33, body.dword(12) == 0x52444849,
                  UInt32(body.dword(16)).bigEndian == width, UInt32(body.dword(20)).bigEndian == height,
                  let source = CGImageSourceCreateWithData(body.data as CFData, nil),
                  let png = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  png.width == width, png.height == height,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.invalid }
            image = png
        } else {
            image = try bitmap(body, width: width, height: height)
        }
        return WindowsFrame(image: image, hotSpot: CGPoint(x: x, y: y), duration: 0.1)
    }

    private static func bitmap(_ body: Bytes, width: Int, height: Int) throws -> CGImage {
        guard body.count >= 40 else { throw Failure.invalid }
        let header = body.dword(0), depth = body.word(14), compression = body.dword(16)
        let rows = Int(Int32(bitPattern: UInt32(body.dword(8))))
        guard [40, 52, 56, 108, 124].contains(header), header <= body.count,
              [1, 4, 8, 16, 24, 32].contains(depth) else { throw Failure.unsupported }
        guard body.dword(4) == width, abs(rows) == 2 * height, body.word(12) == 1
        else { throw Failure.invalid }

        var offset = header
        var masks = depth == 16 ? [0x7c00, 0x03e0, 0x001f, 0] : [0xff0000, 0xff00, 0xff, 0xff000000]
        if compression == 3 || compression == 6 { // BI_BITFIELDS, BI_ALPHABITFIELDS
            guard depth == 16 || depth == 32 else { throw Failure.unsupported }
            let fields = header >= 56 || compression == 6 ? 4 : 3
            if header == 40 { offset += fields * 4 }
            guard offset >= 40 + fields * 4, offset <= body.count else { throw Failure.invalid }
            var used = 0
            for i in 0..<fields {
                let mask = body.dword(40 + 4 * i)
                let value = mask >> mask.trailingZeroBitCount
                guard (mask != 0 || i == 3), mask < (1 << depth), mask & used == 0,
                      value & (value + 1) == 0 else { throw Failure.invalid }
                used |= mask
                masks[i] = mask
            }
            if fields == 3 { masks[3] = 0 }
        } else if compression != 0 {
            throw Failure.unsupported
        }

        let colors = body.dword(32)
        let entries = depth <= 8 && colors == 0 ? 1 << depth : colors
        guard entries <= 1 << depth else { throw Failure.invalid }
        let palette = try body.slice(offset, entries * 4)
        offset += palette.count
        let stride = ((width * depth + 31) / 32) * 4
        let maskStride = ((width + 31) / 32) * 4
        let xor = try body.slice(offset, stride * height)
        offset += xor.count
        let and: Bytes?
        if offset == body.count && depth == 32 {
            and = nil
        } else {
            and = try body.slice(offset, maskStride * height)
        }

        func channel(_ pixel: Int, _ mask: Int) -> UInt8 {
            guard mask != 0 else { return 0 }
            return UInt8(((pixel & mask) * 255 + mask / 2) / mask)
        }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var hasAlpha = false
        for y in 0..<height {
            let row = (rows > 0 ? height - y - 1 : y) * stride
            for x in 0..<width {
                let src = row + x * depth / 8
                let dst = (y * width + x) * 4
                if depth == 16 || depth == 32 {
                    let pixel = depth == 16 ? xor.word(src) : xor.dword(src)
                    for i in 0..<4 { rgba[dst + i] = channel(pixel, masks[i]) }
                    if rgba[dst + 3] > 0 { hasAlpha = true }
                } else {
                    let color: Bytes
                    let start: Int
                    if depth == 24 {
                        color = xor
                        start = src
                    } else {
                        let shift = 8 - depth - (x * depth % 8)
                        let index = (xor[src] >> shift) & ((1 << depth) - 1)
                        guard index < entries else { throw Failure.invalid }
                        color = palette
                        start = index * 4
                    }
                    for i in 0..<3 { rgba[dst + i] = UInt8(color[start + 2 - i]) }
                }
            }
        }

        // Legacy 32-bit cursors leave the alpha byte zero. Only then does
        // the monochrome AND plane determine opacity, as for lower depths.
        if !hasAlpha, let plane = and {
            for y in 0..<height {
                let row = (rows > 0 ? height - y - 1 : y) * maskStride
                for x in 0..<width {
                    let clear = plane[row + x / 8] & (0x80 >> (x % 8)) != 0
                    rgba[(y * width + x) * 4 + 3] = clear ? 0 : 255
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { throw Failure.invalid }
        return image
    }
}
