import Foundation
import zlib

struct WindowsSource {
    let url: URL
    let role: String
    let identifiers: [String]
}

enum WindowsCursorSource {
    private struct Role {
        let name: String
        let aliases: [String]
        let identifiers: [String]

        init(_ name: String, _ aliases: [String], _ numbers: [Int] = [], graphics: String? = nil) {
            self.name = name
            self.aliases = [name.lowercased()] + aliases
            identifiers = graphics.map { ["com.apple.coregraphics." + $0] }
                ?? numbers.map { "com.apple.cursor.\($0)" }
        }
    }

    // The order is part of the Windows registry's comma-separated scheme format.
    private static let roles = [
        Role("Arrow", ["pointer", "normal", "default", "normalselect"], graphics: "Arrow"),
        Role("Help", ["helpselect"], [40]),
        Role("AppStarting", ["working", "work", "workinginbackground"], [4]),
        Role("Wait", ["busy"], graphics: "Wait"),
        Role("Crosshair", ["precision", "cross", "precisionselect"], [7, 8, 41]),
        Role("IBeam", ["text", "textselect"], graphics: "IBeam"),
        Role("NWPen", ["handwriting", "pen"]),
        Role("No", ["unavailable", "unavail", "nodrop"], [3]),
        Role("SizeNS", ["vert", "vertical", "ns", "verticalresize"], [32, 21, 22, 23, 31, 36]),
        Role("SizeWE", ["horz", "horizontal", "we", "horizontalresize"], [28, 17, 18, 19, 27, 38]),
        Role("SizeNWSE", ["dgn1", "diagonal1", "nwse", "diag1", "diagonalresize1"], [34, 33, 35]),
        Role("SizeNESW", ["dgn2", "diagonal2", "nesw", "diag2", "diagonalresize2"], [30, 29, 37]),
        Role("SizeAll", ["move"], [39]),
        Role("UpArrow", ["alternate", "up", "alt", "alternateselect"], [2]),
        Role("Hand", ["link", "linkselect"], [13]),
        Role("Pin", ["pinselect", "locationselect"]),
        Role("Person", ["personselect"])
    ]

    private static func role(_ key: String) -> Role? {
        let normalized = key.lowercased().filter { $0.isLetter || $0.isNumber }
        return roles.first { $0.aliases.contains(normalized) }
    }

    private static func guess(_ filename: String) -> Role? {
        let stem = ((filename as NSString).lastPathComponent as NSString).deletingPathExtension
        if let exact = role(stem) { return exact }
        let words = stem.split { !$0.isLetter && !$0.isNumber }
        for count in (1...3).reversed() where count < words.count {
            if let match = role(words.suffix(count).joined()) ?? role(words.prefix(count).joined()) {
                return match
            }
        }
        return nil
    }

    static func identifiers(for filename: String) -> [String] {
        guess(filename)?.identifiers ?? []
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "Mousecape.WindowsCursorSource", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func isCursor(_ url: URL) -> Bool {
        ["cur", "ani"].contains(url.pathExtension.lowercased())
    }

    private static func within(_ url: URL, _ root: URL) -> Bool {
        url.pathComponents.starts(with: root.pathComponents)
    }

    static func discover(_ urls: [URL]) throws -> (sources: [WindowsSource], warnings: [String]) {
        let fm = FileManager.default
        var warnings = [String]()
        var manifests = [URL]()
        var files = [URL]()
        var sources = [WindowsSource]()
        var assigned = Set<URL>()

        func collect(_ file: URL, root: URL) {
            let inf = file.pathExtension.lowercased() == "inf"
            guard inf || isCursor(file) else { return }
            let target = file.resolvingSymlinksInPath()
            guard within(target, root), target.pathExtension.lowercased() == file.pathExtension.lowercased(),
                  (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                warnings.append("Skipped missing or unsafe file: \(file.lastPathComponent)")
                return
            }
            if inf { manifests.append(target) } else { files.append(target) }
        }

        for url in urls {
            var directory: ObjCBool = false
            guard url.isFileURL, fm.fileExists(atPath: url.path, isDirectory: &directory) else {
                warnings.append("Cannot open \(url.lastPathComponent).")
                continue
            }
            if !directory.boolValue {
                collect(url, root: url.deletingLastPathComponent().resolvingSymlinksInPath())
                continue
            }
            let root = url.resolvingSymlinksInPath()
            guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                              options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                              errorHandler: { path, problem in
                warnings.append("\(path.lastPathComponent): \(problem.localizedDescription)")
                return true
            }) else {
                warnings.append("Cannot read folder \(root.lastPathComponent).")
                continue
            }
            for case let file as URL in entries { collect(file, root: root) }
        }

        var seen = [String: Set<URL>]()
        func append(_ url: URL, _ mapping: Role?) {
            guard seen[mapping?.name ?? "", default: []].insert(url).inserted else { return }
            sources.append(WindowsSource(url: url, role: mapping?.name ?? "Unassigned",
                                         identifiers: mapping?.identifiers ?? []))
            assigned.insert(url)
        }

        for inf in Set(manifests).sorted(by: { $0.path < $1.path }) {
            do {
                let manifest = try Manifest(inf)
                let root = inf.deletingLastPathComponent()
                var emitted = Set<String>()
                for item in manifest.entries {
                    guard let file = resolve(item.path, in: root) else {
                        warnings.append("\(inf.lastPathComponent): missing or unsafe cursor \(item.path)")
                        continue
                    }
                    if let mapping = item.mapping {
                        if emitted.insert(mapping.name).inserted {
                            append(file, mapping)
                        }
                    } else {
                        files.append(file)
                    }
                }
                if emitted.isEmpty {
                    warnings.append("\(inf.lastPathComponent): no Windows cursor roles were resolved.")
                }
            } catch {
                warnings.append("\(inf.lastPathComponent): \(error.localizedDescription)")
            }
        }
        for file in Set(files).sorted(by: { $0.path < $1.path }) where !assigned.contains(file) {
            append(file, guess(file.lastPathComponent))
        }
        guard !sources.isEmpty else {
            throw error((["No Windows cursors found. Choose CUR, ANI, INF files or a cursor folder."] +
                         warnings.prefix(5)).joined(separator: "\n"))
        }
        return (sources, warnings)
    }

    // Resolve components against the INF directory, including on case-sensitive volumes.
    // Check every symlink before listing its destination.
    private static func resolve(_ path: String, in root: URL) -> URL? {
        let parts = path.split(separator: "/").map(String.init)
        guard !path.hasPrefix("/"), !path.contains(":"), !parts.contains(".."),
              !parts.isEmpty, parts.count <= 64 else { return nil }
        var current = root
        for part in parts where part != "." {
            let candidate = current.appendingPathComponent(part, isDirectory: false)
            if FileManager.default.fileExists(atPath: candidate.path) {
                current = candidate.resolvingSymlinksInPath()
            } else {
                guard let children = try? FileManager.default.contentsOfDirectory(at: current, includingPropertiesForKeys: nil),
                      let match = children.first(where: { $0.lastPathComponent.caseInsensitiveCompare(part) == .orderedSame }) else { return nil }
                current = match.resolvingSymlinksInPath()
            }
            guard within(current, root) else { return nil }
        }
        guard isCursor(current), (try? current.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return current
    }

    private struct Manifest {
        var entries: [(mapping: Role?, path: String)] = []

        private static func decode(_ url: URL) throws -> String {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let limit = 2 * 1024 * 1024
            let bytes = try handle.read(upToCount: limit + 1) ?? Data()
            guard bytes.count <= limit else { throw error("INF exceeds 2 MB.") }
            var encodings: [String.Encoding] = [.utf8]
            if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
                encodings = [.utf16]
            } else if bytes.prefix(64).contains(0) {
                encodings = [bytes.first == 0 ? .utf16BigEndian : .utf16LittleEndian]
            } else {
                let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
                encodings += [String.Encoding(rawValue: gb), .windowsCP1252, .isoLatin1]
            }
            for encoding in encodings {
                if let text = String(data: bytes, encoding: encoding) {
                    return text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
                }
            }
            throw error("Unable to decode INF text.")
        }

        // Semicolons introduce comments outside quotes. Empty CSV fields are significant.
        private static func fields(_ line: String, separator: Character?) -> [String] {
            var quoted = false
            var value = ""
            var result = [String]()
            for ch in line {
                if ch == "\"" { quoted.toggle() }
                if !quoted && ch == ";" { break }
                if !quoted && ch == separator {
                    result.append(value.trimmingCharacters(in: .whitespaces))
                    value = ""
                } else if ch != "\"" || separator == nil {
                    value.append(ch)
                }
            }
            result.append(value.trimmingCharacters(in: .whitespaces))
            return result
        }

        init(_ url: URL) throws {
            var section = ""
            var strings = [String: String]()
            var rows = [(String, String)]()
            var sections = Set<String>()
            var continuation = ""
            for raw in try Self.decode(url).split(whereSeparator: { $0.isNewline }) {
                let line = continuation + Self.fields(String(raw), separator: nil)[0]
                guard line.utf8.count <= 65536 else { throw error("INF line too long.") }
                continuation = ""
                if line.hasSuffix("\\") {
                    continuation = String(line.dropLast())
                    continue
                }
                if line.hasPrefix("["), line.hasSuffix("]") {
                    section = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).lowercased()
                } else if line.lowercased().hasPrefix("hk") && !section.hasPrefix("strings") {
                    rows.append((section, line))
                } else if let index = line.firstIndex(of: "=") {
                    let key = line[..<index].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = String(line[line.index(after: index)...]).trimmingCharacters(in: .whitespaces)
                    if section == "strings" || section.hasPrefix("strings.") {
                        if section == "strings" || strings[key] == nil {
                            strings[key] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                        }
                    } else if section.hasPrefix("defaultinstall"), key == "addreg" {
                        sections.formUnion(Self.fields(value.lowercased(), separator: ","))
                    }
                }
            }

            func expand(_ value: String) -> String {
                var text = value
                for _ in 0..<8 {
                    let pieces = text.components(separatedBy: "%")
                    guard pieces.count >= 3 else { break }
                    var expanded = ""
                    for (index, part) in pieces.enumerated() {
                        if index % 2 == 1 {
                            expanded += strings[part.lowercased()] ?? "%\(part)%"
                        } else {
                            expanded += part
                        }
                        if expanded.utf8.count > 65536 { return "" }
                    }
                    if expanded == text { break }
                    text = expanded
                }
                return text
            }

            func add(_ mapping: Role?, _ raw: String, installed: Bool) {
                var path = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
                // Registry values point at the installation directory. Keep the source
                // variable's relative subdirectory when it expands to a nested path.
                if installed, path.hasPrefix("%"), path.contains("/"), !path.split(separator: "/").contains("..") {
                    path = String(path.split(separator: "/").last ?? "")
                }
                path = expand(path).replacingOccurrences(of: "\\", with: "/")
                if path.lowercased().hasSuffix(".cur") || path.lowercased().hasSuffix(".ani") {
                    entries.append((mapping, path))
                } else if mapping != nil && !path.isEmpty && path.contains("%") {
                    entries.append((mapping, path))
                }
            }

            // Explicit AddReg assignments take precedence over filename aliases.
            for (name, line) in rows where sections.isEmpty || sections.contains(name) {
                let row = Self.fields(line, separator: ",")
                guard row.count >= 5 else { continue }
                let key = expand(row[1]).lowercased().replacingOccurrences(of: "\\", with: "/")
                if key.hasSuffix("/cursors/schemes") {
                    var scheme = row.dropFirst(4).joined(separator: ",")
                    if !scheme.contains(",") { scheme = expand(scheme) }
                    for (mapping, path) in zip(roles, scheme.components(separatedBy: ",")) {
                        add(mapping, path, installed: true)
                    }
                } else if key.hasSuffix("/cursors"), let mapping = role(expand(row[2])) {
                    add(mapping, row[4], installed: true)
                }
            }
            let keys = strings.keys.sorted()
            let grouped = Dictionary(grouping: keys) { role($0)?.name }
            for mapping in roles {
                for key in grouped[mapping.name] ?? [] {
                    add(mapping, strings[key]!, installed: false)
                }
            }
            for key in grouped[nil] ?? [] {
                add(nil, strings[key]!, installed: false)
            }
        }
    }
}

/// Reads standard single-volume ZIPs. Only regular cursor and INF files are
/// materialized, under a fresh directory owned by the importing batch.
enum WindowsCursorArchive {
    private static let mb = 1024 * 1024

    static func expand(_ urls: [URL], in directory: URL) throws -> [URL] {
        var remainingBytes = 256 * mb
        var remainingEntries = 4096
        return try urls.map { url in
            guard url.pathExtension.lowercased() == "zip" else { return url }
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let bytes = try handle.read(upToCount: 128 * mb + 1) ?? Data()
                guard bytes.count <= 128 * mb else { throw failure("ZIP exceeds 128 MB.") }
                let root = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                try Reader(data: bytes).extract(to: root, bytes: &remainingBytes, entries: &remainingEntries)
                return root
            } catch {
                throw failure("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Mousecape.WindowsCursorArchive", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private struct Reader {
        let data: Data

        // Offsets below are relative to the ZIP end record, central directory
        // entry, or local file header. Check each fixed header before reading it.
        func word(_ i: Int) -> Int { Int(data[i]) | Int(data[i + 1]) << 8 }
        func dword(_ i: Int) -> Int { word(i) | word(i + 2) << 16 }

        func extract(to root: URL, bytes: inout Int, entries: inout Int) throws {
            let malformed = failure("Invalid or unsupported ZIP directory.")
            guard data.count >= 22,
                  let end = stride(from: data.count - 22, through: max(0, data.count - 22 - 65535), by: -1)
                    .first(where: { dword($0) == 0x06054b50 && $0 + 22 + word($0 + 20) == data.count }),
                  dword(end + 4) == 0, word(end + 8) == word(end + 10) else { throw malformed }
            let count = word(end + 10)
            entries -= count
            guard entries >= 0 else { throw failure("Too many ZIP entries (maximum 4096).") }
            let central = dword(end + 16)
            guard central + dword(end + 12) == end else { throw malformed }
            var offset = central
            var names = Set<String>()
            for _ in 0..<count {
                let i = offset
                guard i + 46 <= end, dword(i) == 0x02014b50, word(i + 34) == 0 else { throw malformed }
                let nameSize = word(i + 28)
                let nameEnd = i + 46 + nameSize
                offset = nameEnd + word(i + 30) + word(i + 32)
                guard offset <= end else { throw malformed }
                let raw = data[(i + 46)..<nameEnd]
                let suffix = String(decoding: raw.suffix(4), as: UTF8.self).lowercased()
                guard [".cur", ".ani", ".inf"].contains(suffix) else { continue }
                guard nameSize <= 1024, let name = String(data: raw, encoding: .utf8) else {
                    throw failure("Unsupported filename in ZIP.")
                }
                let path = name.replacingOccurrences(of: "\\", with: "/")
                if path.hasPrefix("__MACOSX/") || path.split(separator: "/").last?.hasPrefix("._") == true { continue }
                let parts = path.components(separatedBy: "/")
                let type = word(i + 40) & 0xf000
                guard type == 0 || type == 0x8000, !path.contains(":"), !path.contains("\0"),
                      parts.count <= 32, !parts.contains(where: { ["", ".", ".."].contains($0) }),
                      names.insert(path.lowercased()).inserted else {
                    throw failure("Unsafe or duplicate cursor path in ZIP: \(name)")
                }

                let method = word(i + 10)
                let flags = word(i + 8)
                guard flags & ~0x080e == 0, method == 0 || method == 8 else {
                    throw failure("Encrypted or unsupported ZIP entry: \(name)")
                }
                let size = dword(i + 24)
                bytes -= size
                guard size <= 32 * mb, bytes >= 0 else {
                    throw failure("ZIP exceeds the extraction limit (32 MB per file, 256 MB total).")
                }
                let local = dword(i + 42)
                guard local + 30 <= central, dword(local) == 0x04034b50, word(local + 6) == flags,
                      word(local + 8) == method, word(local + 26) == nameSize else { throw malformed }
                let start = local + 30 + nameSize + word(local + 28)
                let stop = start + dword(i + 20)
                guard stop <= central, raw.elementsEqual(data[(local + 30)..<(local + 30 + nameSize)]),
                      method != 0 || stop - start == size else { throw malformed }
                let content = method == 0 ? data.subdata(in: start..<stop) : try decompress(start..<stop, size)
                let checksum = content.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(size)) }
                guard checksum == dword(i + 16) else { throw failure("ZIP checksum failed for \(name).") }

                let file = root.appendingPathComponent(path, isDirectory: false)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: file, options: .withoutOverwriting)
            }
            guard offset == end else { throw malformed }
            guard !names.isEmpty else { throw failure("No CUR, ANI or INF files in ZIP.") }
        }

        func decompress(_ range: Range<Int>, _ size: Int) throws -> Data {
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw failure("Cannot initialize ZIP decompression.")
            }
            defer { inflateEnd(&stream) }
            // One spare byte allows zlib to reach the end marker even for empty files.
            var output = Data(count: size + 1)
            let status = data.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { buffer -> Int32 in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress?.advanced(by: range.lowerBound))
                    stream.avail_in = uInt(range.count)
                    stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, stream.total_out == size, stream.avail_in == 0 else {
                throw failure("Corrupt ZIP data or incorrect uncompressed size.")
            }
            output.removeLast()
            return output
        }
    }
}
