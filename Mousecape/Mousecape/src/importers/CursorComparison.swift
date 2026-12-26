import SwiftUI
import ImageIO

struct CursorComparison: View {
    private let current: PreviewCursor?
    private let proposed: PreviewCursor?
    private let nearest: Bool
    private let onHotSpot: (CGPoint) -> Void

    init(current: [String: Any]?, proposed: [String: Any]?, nearest: Bool,
         onHotSpot: @escaping (CGPoint) -> Void) {
        self.current = current.flatMap(PreviewCursor.init)
        self.proposed = proposed.flatMap(PreviewCursor.init)
        self.nearest = nearest
        self.onHotSpot = onHotSpot
    }

    var body: some View {
        HStack(spacing: 12) {
            panel("Current", current, edit: nil)
            panel("Imported", proposed, edit: onHotSpot)
        }
    }

    private func panel(_ title: String, _ cursor: PreviewCursor?, edit: ((CGPoint) -> Void)?) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06))
                if let cursor = cursor {
                    CursorCanvas(cursor: cursor, nearest: nearest, edit: edit)
                        .id(cursor.source)
                } else {
                    Text("No preview").foregroundColor(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
            Text(cursor?.caption ?? " ").font(.caption).monospacedDigit()
                .foregroundColor(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }
}

private struct PreviewCursor {
    let source: StripSource
    let size: CGSize
    let hotSpot: CGPoint
    let duration: Double

    init?(_ values: [String: Any]) {
        func number(_ key: String, default fallback: Double = 0) -> Double {
            (values[key] as? NSNumber)?.doubleValue ?? fallback
        }
        let w = number("PointsWide"), h = number("PointsHigh")
        let count = number("FrameCount", default: 1)
        guard (1...65536).contains(w), (1...65536).contains(h),
              (1...4096).contains(count), count.rounded() == count,
              let reps = values["Representations"] as? [Data], (1...32).contains(reps.count)
        else { return nil }
        source = StripSource(reps: reps, count: Int(count))
        size = CGSize(width: w, height: h)
        let x = number("HotSpotX"), y = number("HotSpotY")
        hotSpot = CGPoint(x: x.isFinite ? min(w, max(0, x)) : 0,
                          y: y.isFinite ? min(h, max(0, y)) : 0)
        let seconds = number("FrameDuration")
        duration = count > 1 && seconds.isFinite && seconds > 0 ? seconds : 0
    }

    var caption: String {
        let dimensions = String(format: "%g × %g pt", size.width, size.height)
        let frames = source.count == 1 ? "1 frame" : "\(source.count) frames"
        let timing = duration > 0 ? String(format: ", %.3g s/frame", duration) : ""
        return "\(dimensions), \(frames)\(timing)"
    }

    func frame(at date: Date) -> Int {
        guard duration > 0 else { return 0 }
        let step = abs(date.timeIntervalSinceReferenceDate) / duration
        return step.isFinite ? Int(step.truncatingRemainder(dividingBy: Double(source.count))) : 0
    }

    func bounds(in canvas: CGSize) -> CGRect {
        let scale = max(0, min((canvas.width - 18) / size.width, (canvas.height - 18) / size.height))
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (canvas.width - w) / 2, y: (canvas.height - h) / 2, width: w, height: h)
    }

    func point(_ location: CGPoint, in rect: CGRect) -> CGPoint {
        // The renderer accepts fractional points and excludes the bottom and right edges.
        CGPoint(x: min(size.width.nextDown, max(0, (location.x - rect.minX) / rect.width * size.width)),
                y: min(size.height.nextDown, max(0, (location.y - rect.minY) / rect.height * size.height)))
    }
}

private struct StripSource: Hashable {
    let reps: [Data]
    let count: Int

    func decode() -> CGImage? {
        // Prefer a representation close to Retina preview size, regardless of file order.
        var candidates: [(Int, CGImageSource)] = []
        for data in reps where data.count <= 128 * 1024 * 1024 {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int,
                  let h = properties[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, h % count == 0, w <= 32 * 1024 * 1024 / h else { continue }
            let edge = max(w, h / count)
            candidates.append((edge >= 256 ? edge : 512 - edge, source))
        }
        for (_, source) in candidates.sorted(by: { $0.0 < $1.0 }) {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            if let image = CGImageSourceCreateImageAtIndex(source, 0, options) { return image }
        }
        return nil
    }
}

// Scoped to the strip identity so edits to timing or hotspot keep the decoded pixels.
private final class PreviewStrip: ObservableObject {
    let image: CGImage?
    init(_ source: StripSource) { image = source.decode() }
}

private struct CursorCanvas: View {
    @Environment(\.colorScheme) private var scheme
    @StateObject private var strip: PreviewStrip
    let cursor: PreviewCursor
    let nearest: Bool
    let edit: ((CGPoint) -> Void)?

    init(cursor: PreviewCursor, nearest: Bool, edit: ((CGPoint) -> Void)?) {
        self.cursor = cursor
        self.nearest = nearest
        self.edit = edit
        _strip = StateObject(wrappedValue: PreviewStrip(cursor.source))
    }

    var body: some View {
        if let image = strip.image {
            GeometryReader { geometry in
                let rect = cursor.bounds(in: geometry.size)
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: cursor.duration == 0)) { tick in
                    let index = cursor.frame(at: tick.date)
                    Canvas { context, size in
                        let height = image.height / cursor.source.count
                        let crop = CGRect(x: 0, y: index * height, width: image.width, height: height)
                        guard rect.width > 0, let frame = image.cropping(to: crop) else { return }
                        checkerboard(&context, rect)
                        let preview = Image(decorative: frame, scale: 1)
                            .interpolation(nearest ? .none : .high)
                        context.draw(preview, in: rect)
                        let x = rect.minX + cursor.hotSpot.x / cursor.size.width * rect.width
                        let y = rect.minY + cursor.hotSpot.y / cursor.size.height * rect.height
                        var mark = Path()
                        mark.move(to: CGPoint(x: x - 7, y: y))
                        mark.addLine(to: CGPoint(x: x + 7, y: y))
                        mark.move(to: CGPoint(x: x, y: y - 7))
                        mark.addLine(to: CGPoint(x: x, y: y + 7))
                        context.stroke(mark, with: .color(.white), lineWidth: 3)
                        context.stroke(mark, with: .color(.red), lineWidth: 1.5)
                    }
                }
                .overlay {
                    if let edit = edit {
                        Color.clear.contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                guard rect.contains(drag.startLocation) else { return }
                                edit(cursor.point(drag.location, in: rect))
                            })
                            .help("Click or drag on the imported cursor to set its hotspot.")
                    }
                }
            }
        } else {
            Text("No preview").foregroundColor(.secondary)
        }
    }

    private func checkerboard(_ context: inout GraphicsContext, _ rect: CGRect) {
        let base = scheme == .dark ? 0.23 : 0.95
        context.fill(Path(rect), with: .color(Color(white: base)))
        var tiles = Path()
        for row in 0..<Int(ceil(rect.height / 8)) {
            for col in stride(from: row % 2, to: Int(ceil(rect.width / 8)), by: 2) {
                let tile = CGRect(x: rect.minX + CGFloat(col * 8), y: rect.minY + CGFloat(row * 8),
                                  width: 8, height: 8)
                tiles.addRect(tile.intersection(rect))
            }
        }
        context.fill(tiles, with: .color(Color(white: base - 0.09)))
    }
}
