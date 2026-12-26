import SwiftUI
import UniformTypeIdentifiers

struct WindowsImportView: View {
    @ObservedObject var model: WindowsImportModel
    @State private var showWarnings = false
    @State private var confirmReplacement = false

    private static let names = cursorMap() ?? [:]
    private var identifiers: [String] {
        Set(Self.names.keys).union(model.currentIDs).sorted { name($0) < name($1) }
    }

    private func name(_ identifier: String) -> String {
        Self.names[identifier] ?? identifier
    }

    var body: some View {
        VStack(spacing: 0) {
            destination.padding(16)
            Divider()
            HStack(spacing: 0) {
                mappingList
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        comparison
                        Divider()
                        output
                    }
                    .padding(16)
                }
                .frame(width: 434)
            }
            Divider()
            footer.padding(14)
        }
        .frame(minWidth: 796, idealWidth: 870, minHeight: 520, idealHeight: 628)
        .disabled(model.busy)
        .overlay {
            if model.busy {
                ProgressView(model.rows.isEmpty ? "Reading cursors…" : "Converting cursors…")
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onChange(of: model.selected) { _ in model.refreshPreview() }
        .onChange(of: model.targetID) { _ in model.refreshPreview() }
        .onChange(of: model.mode) { _ in model.refreshPreview() }
        .onChange(of: model.settings) { _ in model.refreshPreview() }
        .onChange(of: model.proportional) { _ in model.refreshPreview() }
        .alert("Replace all cursors in “\(model.target?.name ?? "")”?", isPresented: $confirmReplacement) {
            Button("Cancel", role: .cancel) {}
            Button("Replace", role: .destructive) { model.finish() }
        } message: {
            Text(model.removals.isEmpty ? "All existing cursors will be replaced." :
                    "These cursors will be removed: " + model.removals.map(name).joined(separator: ", "))
        }
        .alert("Couldn’t import cursors", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) {
            Button("OK") { if model.rows.isEmpty { model.close() } }
        } message: { Text(model.error ?? "") }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Import Windows Cursors").font(.title2.bold())
                Spacer()
                if !model.capes.isEmpty {
                    Picker("Mode", selection: $model.mode) {
                        if !model.editing { Text(ImportMode.new.rawValue).tag(ImportMode.new) }
                        Text(ImportMode.partial.rawValue).tag(ImportMode.partial)
                        Text(ImportMode.whole.rawValue).tag(ImportMode.whole)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
            }
            if model.mode == .new {
                HStack {
                    Text("Name")
                    TextField("Cape name", text: $model.name)
                    Text("Author")
                    TextField("Author", text: $model.author)
                    Text("Version")
                    TextField("1.0", text: $model.version).frame(width: 65)
                }
            } else {
                HStack {
                    Picker("Cape", selection: $model.targetID) {
                        ForEach(model.capes, id: \.identifier) { cape in
                            Text(cape.name ?? "Unnamed").tag(cape.identifier ?? "")
                        }
                    }.disabled(model.editing)
                    if model.mode == .whole {
                        Text("\(model.removals.count) to remove").foregroundStyle(.orange)
                    } else {
                        Text("Other cursors will be kept.").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var mappingList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Windows file").fontWeight(.medium)
                Spacer()
                Text("Mac cursor").fontWeight(.medium)
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 9)
            Divider()
            List(selection: $model.selected) {
                ForEach($model.rows) { $row in
                    HStack(spacing: 8) {
                        Toggle("Include", isOn: $row.included).labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Text(row.source.role).font(.caption).foregroundStyle(.secondary)
                        }.help(row.source.url.lastPathComponent)
                        Spacer(minLength: 0)
                        Picker("Mac cursor", selection: $row.identifier) {
                            Text("Unassigned").tag("")
                            ForEach(identifiers, id: \.self) { key in Text(name(key)).tag(key) }
                        }
                        .labelsHidden().frame(width: 146)
                        .onChange(of: row.identifier) { value in
                            row.included = !value.isEmpty
                            model.selected = row.id
                            model.refreshPreview()
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .tag(row.id)
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Button("Select all") {
                    for index in model.rows.indices { model.rows[index].included = !model.rows[index].identifier.isEmpty }
                }
                Button("None") {
                    for index in model.rows.indices { model.rows[index].included = false }
                }
                Spacer()
                Button {
                    guard let row = model.rows.first(where: { $0.id == model.selected }) else { return }
                    let extra = ImportRow(source: row.source, frames: row.frames, identifier: "", included: false)
                    model.rows.append(extra)
                    model.selected = extra.id
                } label: { Label("Add mapping", systemImage: "plus") }
                    .disabled(model.selected == nil)
                    .help("Use this file for another Mac cursor")
            }
            .controlSize(.small).padding(10)
        }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 8) {
            CursorComparison(current: model.current, proposed: model.preview, nearest: model.settings.nearest) { point in
                setHotSpot(point)
            }
            .frame(height: 184)
            if let message = model.previewError {
                Text(message).foregroundColor(.red).font(.callout)
            }
            HStack {
                Text("Hotspot")
                if let preview = model.preview {
                    let x = (preview["HotSpotX"] as? NSNumber)?.doubleValue ?? 0
                    let y = (preview["HotSpotY"] as? NSNumber)?.doubleValue ?? 0
                    Text(String(format: "X %.1f   Y %.1f", x, y)).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset hotspot") { setHotSpot(nil) }.controlSize(.small)
            }
        }
    }

    private func setHotSpot(_ point: CGPoint?) {
        guard let index = model.rows.firstIndex(where: { $0.id == model.selected }) else { return }
        if let point = point,
           let width = (model.preview?["PointsWide"] as? NSNumber)?.doubleValue,
           let height = (model.preview?["PointsHigh"] as? NSNumber)?.doubleValue {
            model.rows[index].relativeHotSpot = CGPoint(x: point.x / width, y: point.y / height)
        } else {
            model.rows[index].relativeHotSpot = nil
        }
        model.refreshPreview()
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Output settings").font(.headline)
            HStack {
                Toggle("Custom size", isOn: Binding(
                    get: { model.settings.size != nil },
                    set: { enabled in
                        let image = model.rows.first { $0.id == model.selected }?.frames.first?.image
                        model.settings.size = enabled ? CGSize(width: image?.width ?? 32, height: image?.height ?? 32) : nil
                    }))
                if let size = model.settings.size {
                    dimension("Width", value: size.width) { model.settings.size?.width = $0 }
                    Text("×")
                    let height = model.proportional ? (model.preview?["PointsHigh"] as? NSNumber)?.doubleValue : nil
                    dimension("Height", value: height ?? size.height) { model.settings.size?.height = $0 }
                        .disabled(model.proportional)
                    Text("pt")
                    Toggle("Lock ratio", isOn: $model.proportional)
                }
            }
            HStack {
                Text("Scales")
                ForEach([1, 2, 5, 10], id: \.self) { scale in
                    Toggle("\(scale)x", isOn: Binding(
                        get: { model.settings.scales.contains(scale) },
                        set: { enabled in
                            if enabled { model.settings.scales.append(scale) }
                            else { model.settings.scales.removeAll { $0 == scale } }
                        }))
                }
                Spacer()
                Picker("Scaling", selection: $model.settings.nearest) {
                    Text("Pixel art").tag(true)
                    Text("Smooth").tag(false)
                }.labelsHidden().frame(width: 106)
            }
            HStack {
                Picker("Timing", selection: Binding(
                    get: { model.settings.duration != nil },
                    set: { model.settings.duration = $0 ? 0.1 : nil })) {
                        Text("Speed").tag(false)
                        Text("Frame time").tag(true)
                    }.labelsHidden().frame(width: 112)
                if let duration = model.settings.duration {
                    TextField("ms", value: Binding(get: { duration * 1000 },
                        set: { model.settings.duration = $0 / 1000 }), format: .number)
                        .frame(width: 58)
                    Text("ms")
                } else {
                    Picker("Speed", selection: $model.settings.speed) {
                        ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { speed in
                            Text("\(speed.formatted())x").tag(speed)
                        }
                    }.labelsHidden().frame(width: 85)
                }
                Spacer()
                Stepper("Max \(model.settings.maxFrames) frames", value: $model.settings.maxFrames, in: 1...24)
            }
        }
    }

    private func dimension(_ label: String, value: CGFloat, change: @escaping (CGFloat) -> Void) -> some View {
        TextField(label, value: Binding(get: { Double(value) }, set: { change(CGFloat($0.rounded())) }), format: .number)
            .frame(width: 50)
    }

    private var footer: some View {
        HStack {
            if !model.warnings.isEmpty {
                Button { showWarnings.toggle() } label: {
                    Label("\(model.warnings.count) warnings", systemImage: "exclamationmark.triangle")
                }
                .popover(isPresented: $showWarnings) {
                    ScrollView {
                        Text(model.warnings.joined(separator: "\n\n")).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                    }.frame(width: 370, height: 230)
                }
            }
            if let issue = model.issue, !model.busy {
                Text(issue).foregroundStyle(.secondary).font(.callout)
            } else if !model.editing {
                Toggle("Apply after import", isOn: $model.applyAfterImport)
            } else {
                Text("Changes are saved with the cape.").foregroundStyle(.secondary)
            }
            Spacer()
            if model.issue == nil && !model.busy {
                Text("\(model.rows.filter(\.included).count) selected").foregroundStyle(.secondary).font(.callout)
            }
            Button("Export…") { export() }.disabled(model.issue != nil)
            Button("Cancel") { model.close() }.keyboardShortcut(.cancelAction)
            Button(model.mode == .new ? "Import" : "Replace") {
                if model.mode == .whole { confirmReplacement = true }
                else { model.finish() }
            }.keyboardShortcut(.defaultAction).disabled(model.issue != nil)
        }
    }

    private func export() {
        guard let sheet = model.sheet else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cape") ?? .data]
        panel.nameFieldStringValue = (model.target?.name ?? model.name) + ".cape"
        panel.beginSheetModal(for: sheet) { response in
            if response == .OK, let url = panel.url { model.finish(exportURL: url) }
        }
    }
}
