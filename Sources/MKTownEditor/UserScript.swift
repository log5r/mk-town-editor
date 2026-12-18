import CryptoKit
import Darwin
import Foundation
import SwiftUI

struct UserScript: Sendable {
    enum Input: String, CaseIterable, Sendable { case selection, document, none }
    enum Output: String, CaseIterable, Sendable { case replace, insert, append, newDocument, discard }
    enum Event: String, Sendable { case open, save }

    enum Item: Identifiable, Sendable {
        case script(UserScript)
        case folder(title: String, url: URL, items: [Item])

        var id: URL {
            switch self {
            case .script(let script): script.url
            case .folder(_, let url, _): url
            }
        }
    }

    private enum ScriptError: LocalizedError {
        case unreadable, invalidDirective

        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "スクリプトの場所、実行権限、ファイル形式を確認してください。")
            case .invalidDirective: String(localized: "スクリプトの @input、@output、@event の指定を確認してください。")
            }
        }
    }

    /// The confirmation, directives and executable all refer to this one immutable copy.
    struct Source: Sendable {
        let data: Data
        let text: String
        let input: Input
        let output: Output
        let event: Event?
        private let path: String
        private let digest: Data

        fileprivate init(url: URL, data: Data, text: String) throws {
            self.data = data
            self.text = text
            path = url.path
            digest = Data(SHA256.hash(data: data))
            var input: Input?
            var output: Output?
            var event: Event?
            let header = text.drop(while: { $0 == "\u{FEFF}" })
            for line in header.lazy.split(whereSeparator: \.isNewline) {
                let trimmed = Substring(line).drop(while: \.isWhitespace)
                if trimmed.isEmpty { continue }
                guard trimmed.hasPrefix("#") || trimmed.hasPrefix("--") else { break }
                let fields = trimmed.dropFirst(trimmed.hasPrefix("#") ? 1 : 2)
                    .split(whereSeparator: \.isWhitespace)
                switch fields.first {
                case "@input":
                    guard input == nil, fields.count == 2, let value = Input(rawValue: String(fields[1]))
                    else { throw ScriptError.invalidDirective }
                    input = value
                case "@output":
                    guard output == nil, fields.count == 2, let value = Output(rawValue: String(fields[1]))
                    else { throw ScriptError.invalidDirective }
                    output = value
                case "@event":
                    guard event == nil, fields.count == 2, let value = Event(rawValue: String(fields[1]))
                    else { throw ScriptError.invalidDirective }
                    event = value
                default: continue
                }
            }
            guard event == nil || output == .discard else { throw ScriptError.invalidDirective }
            self.input = input ?? .selection
            self.output = output ?? .replace
            self.event = event
        }

        func isApproved(in defaults: UserDefaults = .standard) -> Bool {
            defaults.data(forKey: approvalKey(path)) == digest
        }

        func approve(in defaults: UserDefaults = .standard) {
            defaults.set(digest, forKey: approvalKey(path))
            var automatic = automaticApprovals(in: defaults)
            if automatic.removeValue(forKey: path) != nil {
                defaults.set(automatic, forKey: automaticKey)
            }
        }

        func isAutomaticallyApproved(in defaults: UserDefaults = .standard) -> Bool {
            event != nil && isApproved(in: defaults) && automaticApprovals(in: defaults)[path] == digest
        }

        func approveAutomaticExecution(in defaults: UserDefaults = .standard) {
            guard event != nil, isApproved(in: defaults) else { return }
            var automatic = automaticApprovals(in: defaults)
            automatic[path] = digest
            defaults.set(automatic, forKey: automaticKey)
        }
    }

    private static func approvalKey(_ path: String) -> String { "MKTownEditor.approvedUserScript.v1." + path }
    private static let automaticKey = "MKTownEditor.automaticUserScripts.v1"

    private static func automaticApprovals(in defaults: UserDefaults) -> [String: Data] {
        defaults.dictionary(forKey: automaticKey) as? [String: Data] ?? [:]
    }

    static func automaticallyApprovedPaths(in defaults: UserDefaults = .standard) -> Set<String> {
        Set(automaticApprovals(in: defaults).keys)
    }

    static func disableAutomaticExecution(in defaults: UserDefaults = .standard) {
        // Ask again on the next manual run, leaving ordinary scripts' confirmations intact.
        for path in automaticallyApprovedPaths(in: defaults) {
            defaults.removeObject(forKey: approvalKey(path))
        }
        defaults.removeObject(forKey: automaticKey)
    }

    let url: URL
    let title: String
    private let chord: ShortcutChord?

    var isAppleScript: Bool { ["applescript", "scpt"].contains(url.pathExtension.lowercased()) }
    var shortcut: KeyboardShortcut? {
        guard let chord, let key = chord.keyEquivalent else { return nil }
        return KeyboardShortcut(key, modifiers: chord.modifiers)
    }

    static func discover(in directory: URL, overrides: [String: ShortcutChord] = [:]) throws -> [Item] {
        var assigned = EditorShortcutRegistry.reserved
        assigned.formUnion(EditorShortcutRegistry.commands.compactMap {
            EditorShortcutRegistry.shortcut(for: $0, overrides: overrides)
        })
        // Resolve system aliases such as /var, but never resolve Scripts or its descendants.
        let root = directory.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return [] }
        return try items(in: root, assigned: &assigned)
    }

    private static func items(in directory: URL, assigned: inout Set<ShortcutChord>) throws -> [Item] {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey]
        let children = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        var items: [Item] = []
        let sorted = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for url in sorted {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink == false else { continue }
            if values.isDirectory == true {
                guard values.isPackage != true, let nested = try? Self.items(in: url, assigned: &assigned),
                      !nested.isEmpty else { continue }
                items.append(.folder(title: title(url.lastPathComponent), url: url, items: nested))
            } else if values.isRegularFile == true {
                let name = title(url.deletingPathExtension().lastPathComponent)
                let (title, shortcut) = parseShortcut(name)
                let chord = shortcut.flatMap { assigned.contains($0) ? nil : $0 }
                let script = UserScript(url: url, title: title, chord: chord)
                guard (try? script.read()) != nil else { continue }
                if let chord { assigned.insert(chord) }
                items.append(.script(script))
            }
        }
        return items
    }

    /// "02) Uppercase [ctrl+opt+u].sh" sorts by filename and appears as "Uppercase".
    private static func title(_ name: String) -> String {
        let suffix = name.drop(while: \.isNumber)
        guard suffix.count < name.count, suffix.first == ")" else { return name }
        let title = suffix.dropFirst().drop(while: \.isWhitespace)
        return title.isEmpty ? name : String(title)
    }

    private static func parseShortcut(_ name: String) -> (String, ShortcutChord?) {
        guard name.hasSuffix("]"), let start = name.range(of: " [", options: .backwards),
              start.lowerBound > name.startIndex else { return (name, nil) }
        let parts = name[start.upperBound...].dropLast().lowercased().split(separator: "+", omittingEmptySubsequences: false)
        let modifiers = Set(parts.dropLast())
        guard let key = parts.last, key.count == 1, let character = key.first,
              character.isASCII, character.isLetter || character.isNumber,
              modifiers.count == parts.count - 1, modifiers.isSubset(of: ["cmd", "ctrl", "opt", "shift"]),
              modifiers.contains("cmd") || modifiers.contains("ctrl") else { return (name, nil) }
        return (String(name[..<start.lowerBound]), ShortcutChord(key: String(key), command: modifiers.contains("cmd"),
            option: modifiers.contains("opt"), shift: modifiers.contains("shift"), control: modifiers.contains("ctrl")))
    }

    func load() throws -> Source {
        let (data, text) = try read()
        return try Source(url: url, data: data, text: text)
    }

    private func read() throws -> (Data, String) {
        // A file or an entire subfolder may have been replaced since the menu was built.
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw ScriptError.unreadable }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? reader.close() }
        var info = stat()
        let limit = 1_048_576
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(UF_HIDDEN) == 0, info.st_uid == geteuid(),
              isAppleScript || info.st_mode & S_IXUSR != 0,
              info.st_size > 0, info.st_size <= limit,
              let data = try reader.read(upToCount: limit + 1), data.count == info.st_size,
              !data.contains(0), let text = String(data: data, encoding: .utf8)
        else { throw ScriptError.unreadable }
        return (data, text)
    }
}
