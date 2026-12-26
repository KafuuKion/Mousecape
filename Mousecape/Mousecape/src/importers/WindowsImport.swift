import AppKit
import SwiftUI
import UniformTypeIdentifiers

typealias CursorProperties = [String: Any]

struct ImportRow: Identifiable {
    let id = UUID()
    let source: WindowsSource
    let frames: [WindowsFrame]
    var identifier: String
    var included: Bool
    // Store a relative position so a later resize keeps the click point on the same pixel.
    var relativeHotSpot: CGPoint?

    func options(_ settings: WindowsRenderOptions, proportional: Bool) -> WindowsRenderOptions {
        var result = settings
        if proportional, let image = frames.first?.image, let size = settings.size {
            result.size?.height = max(1, (size.width * CGFloat(image.height) / CGFloat(image.width)).rounded())
        }
        if let point = relativeHotSpot, let image = frames.first?.image {
            let size = result.size ?? CGSize(width: image.width, height: image.height)
            result.hotSpot = CGPoint(x: point.x * size.width, y: point.y * size.height)
        }
        return result
    }
}

enum ImportMode: String, CaseIterable {
    case new = "New cape"
    case partial = "Replace selected"
    case whole = "Replace entire cape"
}

struct ImportFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct ImportBatch {
    var rows: [ImportRow] = []
    var warnings: [String] = []

    static func read(_ urls: [URL], preferred: String?) throws -> ImportBatch {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let expanded = try WindowsCursorArchive.expand(urls, in: directory)
        let discovered = try WindowsCursorSource.discover(expanded)
        var batch = ImportBatch(warnings: discovered.warnings)
        var decoded: [URL: [WindowsFrame]] = [:]
        var pixels = 0
        var assigned = Set<String>()
        for source in discovered.sources {
            do {
                let frames: [WindowsFrame]
                if let cached = decoded[source.url] {
                    frames = cached
                } else {
                    frames = try autoreleasepool { try WindowsCursorDecoder.decode(source.url) }
                    pixels += frames.reduce(0) { $0 + $1.image.width * $1.image.height }
                    if pixels > 48 * 1024 * 1024 { break }
                    decoded[source.url] = frames
                }
                var targets = source.identifiers
                if discovered.sources.count == 1, let preferred {
                    targets = [preferred]
                }
                if targets.isEmpty { targets = [""] }
                for target in targets {
                    let include = !target.isEmpty && assigned.insert(target).inserted
                    if !include && !target.isEmpty {
                        batch.warnings.append("\(source.url.lastPathComponent) also maps to \(target). Select which file to use.")
                    }
                    batch.rows.append(ImportRow(source: source, frames: frames, identifier: target, included: include))
                }
            } catch {
                batch.warnings.append("\(source.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if pixels > 48 * 1024 * 1024 {
            throw ImportFailure("This selection is too large. Import fewer files at a time.")
        }
        guard !batch.rows.isEmpty else {
            let details = batch.warnings.prefix(4).joined(separator: "\n")
            throw ImportFailure(details.isEmpty ? "No readable CUR or ANI files were found." : details)
        }
        return batch
    }

    static func convert(_ rows: [ImportRow], settings: WindowsRenderOptions,
                        proportional: Bool) throws -> [String: CursorProperties] {
        var converted: [String: CursorProperties] = [:]
        var outputPixels = 0
        for row in rows where row.included {
            guard !row.identifier.isEmpty, converted[row.identifier] == nil else {
                throw ImportFailure("Choose a unique Mac cursor for each selected row.")
            }
            let options = row.options(settings, proportional: proportional)
            do {
                let cursor = try autoreleasepool { try WindowsCursorRenderer.render(row.frames, options: options) }
                let width = (cursor["PointsWide"] as? NSNumber)?.intValue ?? 0
                let height = (cursor["PointsHigh"] as? NSNumber)?.intValue ?? 0
                let count = cursor["FrameCount"] as? Int ?? 0
                outputPixels += width * height * count * options.scales.reduce(0) { $0 + $1 * $1 }
                guard outputPixels <= 96 * 1024 * 1024 else {
                    throw ImportFailure("Reduce the output size, number of scales or frames for this batch.")
                }
                converted[row.identifier] = cursor
            } catch {
                throw ImportFailure("\(row.source.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        guard !converted.isEmpty else { throw ImportFailure("Select at least one cursor to import.") }
        return converted
    }
}

final class WindowsImportModel: ObservableObject {
    let library: MCLibraryController
    let capes: [MCCursorLibrary]
    let editing: Bool
    let preferred: String?
    let sources: [URL]
    weak var sheet: NSWindow?

    @Published var rows: [ImportRow] = []
    @Published var selected: UUID?
    @Published var warnings: [String] = []
    @Published var busy = true
    @Published var error: String?
    @Published var targetID: String
    @Published var mode: ImportMode
    @Published var name: String
    @Published var author = NSUserName()
    @Published var version = "1.0"
    @Published var settings = WindowsRenderOptions()
    @Published var proportional = true
    @Published var applyAfterImport = false
    @Published var preview: CursorProperties?
    @Published var current: CursorProperties?
    @Published var previewError: String?

    private let worker = DispatchQueue(label: "Mousecape.windowsImport", qos: .userInitiated)
    private var previewRequest: DispatchWorkItem?
    private weak var previewedCursor: MCCursor?

    init(library: MCLibraryController, target: MCCursorLibrary?, cursor: MCCursor?, urls: [URL], editing: Bool) {
        self.library = library
        self.editing = editing
        preferred = cursor?.identifier
        sources = urls
        capes = (library.capes as? Set<MCCursorLibrary> ?? []).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        targetID = target?.identifier ?? capes.first?.identifier ?? ""
        mode = target == nil ? .new : .partial
        let first = urls[0]
        let base = urls.count > 1 || first.pathExtension.lowercased() == "inf" ? first.deletingLastPathComponent() : first
        name = base.hasDirectoryPath ? base.lastPathComponent : base.deletingPathExtension().lastPathComponent
    }

    var target: MCCursorLibrary? {
        mode == .new ? nil : capes.first { $0.identifier == targetID }
    }

    var currentIDs: Set<String> {
        let cursors = target?.cursors as? Set<MCCursor> ?? []
        return Set(cursors.compactMap { $0.identifier })
    }

    var removals: [String] {
        guard mode == .whole else { return [] }
        return currentIDs.subtracting(rows.filter(\.included).map(\.identifier)).sorted()
    }

    var issue: String? {
        if mode == .new {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a cape name." }
            guard let number = Double(version), number.isFinite, number > 0 else { return "Enter a positive version number." }
        } else if target == nil {
            return "Choose an existing cape."
        }
        if settings.scales.isEmpty { return "Choose at least one image scale." }
        let ids = rows.filter(\.included).map(\.identifier)
        if ids.isEmpty { return "Select at least one cursor." }
        if ids.contains("") { return "Assign a Mac cursor to every selected file." }
        if Set(ids).count != ids.count { return "Two selected rows use the same Mac cursor." }
        return nil
    }

    func read() {
        let urls = sources, preferred = preferred
        worker.async { [weak self] in
            let result = Result { try ImportBatch.read(urls, preferred: preferred) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                switch result {
                case let .success(batch):
                    self.rows = batch.rows
                    self.warnings = batch.warnings
                    self.selected = batch.rows.first?.id
                    self.refreshPreview()
                case let .failure(error): self.error = error.localizedDescription
                }
            }
        }
    }

    func refreshPreview() {
        previewRequest?.cancel()
        guard let row = rows.first(where: { $0.id == selected }) else {
            previewedCursor = nil
            current = nil
            preview = nil
            previewError = nil
            return
        }
        let existing = target?.cursors(withIdentifier: row.identifier).first as? MCCursor
        if existing !== previewedCursor {
            current = existing?.dictionaryRepresentation() as? CursorProperties
            previewedCursor = existing
        }
        var options = row.options(settings, proportional: proportional)
        options.scales = [1]
        let request = DispatchWorkItem { [weak self] in
            let result = Result { try WindowsCursorRenderer.render(row.frames, options: options) }
            DispatchQueue.main.async {
                guard let self = self, self.selected == row.id else { return }
                self.preview = try? result.get()
                self.previewError = nil
                if case let .failure(error) = result { self.previewError = error.localizedDescription }
            }
        }
        previewRequest = request
        worker.asyncAfter(deadline: .now() + 0.04, execute: request)
    }

    func candidate(with imported: [String: CursorProperties]) throws -> MCCursorLibrary {
        let candidate = MCCursorLibrary()
        candidate.undoManager.disableUndoRegistration()
        defer { candidate.undoManager.enableUndoRegistration() }
        if let target = target {
            guard library.capes.contains(target) else { throw ImportFailure("The selected cape is no longer installed.") }
            candidate.identifier = target.identifier
            candidate.author = target.author
            candidate.name = target.name
            candidate.version = target.version
            candidate.isInCloud = target.isInCloud
            if mode == .partial {
                for case let cursor as MCCursor in target.cursors where imported[cursor.identifier] == nil {
                    guard let copy = cursor.copy() as? MCCursor else { throw ImportFailure("Could not copy an existing cursor.") }
                    candidate.addCursor(copy)
                }
            }
        } else {
            guard mode == .new, let number = Double(version) else { throw ImportFailure("Missing cape details.") }
            candidate.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            candidate.author = author
            candidate.version = NSNumber(value: number)
            candidate.identifier = "local.mousecape." + UUID().uuidString
        }
        candidate.isHiDPI = settings.scales.contains(where: { $0 > 1 }) || (mode == .partial && target?.isHiDPI == true)
        for (key, properties) in imported {
            guard let cursor = MCCursor(cursorDictionary: properties, ofVersion: 2),
                  cursor.representations.count == settings.scales.count else {
                throw ImportFailure("Could not load all image scales for \(key).")
            }
            cursor.identifier = key
            candidate.addCursor(cursor)
        }
        return candidate
    }

    func finish(exportURL: URL? = nil) {
        guard !busy, issue == nil else { return }
        busy = true
        error = nil
        let rows = rows, options = settings, proportional = proportional
        worker.async { [weak self] in
            let result = Result { try ImportBatch.convert(rows, settings: options, proportional: proportional) }
            DispatchQueue.main.async {
                guard let self = self, self.sheet?.sheetParent != nil else { return }
                defer { self.busy = false }
                do {
                    let candidate = try self.candidate(with: result.get())
                    if let url = exportURL {
                        guard url.deletingLastPathComponent().resolvingSymlinksInPath() != self.library.libraryURL.resolvingSymlinksInPath() else {
                            throw ImportFailure("Use Import to update an installed cape. Choose another folder for the export.")
                        }
                        guard let properties = candidate.dictionaryRepresentation() else {
                            throw ImportFailure("Could not encode this cape.")
                        }
                        let data = try PropertyListSerialization.data(fromPropertyList: properties,
                                                                      format: .xml, options: 0)
                        try data.write(to: url, options: .atomic)
                    } else {
                        try self.library.installImportedCape(candidate, replacingCape: self.target, deferSave: self.editing)
                        if self.applyAfterImport && !self.editing { self.library.applyCape(self.target ?? candidate) }
                    }
                    self.close()
                } catch {
                    self.error = (error as NSError).localizedFailureReason ?? error.localizedDescription
                }
            }
        }
    }

    func close() {
        previewRequest?.cancel()
        if let sheet = sheet { sheet.sheetParent?.endSheet(sheet) }
    }
}

@objc(MCWindowsImport)
final class WindowsImport: NSObject {
    @objc(presentForWindow:library:target:cursor:urls:editing:)
    static func present(for window: NSWindow, library: MCLibraryController, target: MCCursorLibrary?,
                        cursor: MCCursor?, urls: [URL]?, editing: Bool) {
        guard window.attachedSheet == nil else { return }
        func show(_ urls: [URL]) {
            guard !urls.isEmpty else { return }
            let model = WindowsImportModel(library: library, target: target, cursor: cursor, urls: urls, editing: editing)
            let controller = NSHostingController(rootView: WindowsImportView(model: model))
            let sheet = NSWindow(contentViewController: controller)
            sheet.title = "Import Windows Cursors"
            sheet.styleMask = [.titled, .resizable]
            sheet.setContentSize(NSSize(width: 870, height: 628))
            sheet.isReleasedWhenClosed = false
            model.sheet = sheet
            window.beginSheet(sheet)
            model.read()
        }
        if let urls = urls, !urls.isEmpty { show(urls); return }
        let panel = NSOpenPanel()
        panel.title = "Import Windows Cursors"
        panel.message = "Choose a ZIP, cursor folder, INF scheme, or CUR and ANI files."
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.zip] + ["inf", "cur", "ani"].compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { response in
            if response == .OK { show(panel.urls) }
        }
    }
}
