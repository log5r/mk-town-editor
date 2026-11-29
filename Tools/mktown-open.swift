import AppKit
import Foundation

private let usage = """
Usage: mktown-open [OPTIONS] [FILE_OR_FILE_URL_OR_FOLDER ...]
       mktown-open [OPTIONS] --new
       command | mktown-open [OPTIONS]

  --line N       Go to a one-based line number.
  --column N     Go to a one-based column (line 1 if omitted).
  --wait         Wait for all requested windows to close.
  --new          Open an untitled document when no path is given.
  --create       Create missing file paths without overwriting existing files.
  --readonly     Open documents in read-only mode.
  --background   Open without activating MKTownEditor.
  -              Read standard input as an untitled document.
  --             Stop interpreting options.
"""

private struct CommandError: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}

private struct Options {
    private enum Flag: String {
        case wait = "--wait"
        case new = "--new"
        case create = "--create"
        case readOnly = "--readonly"
        case background = "--background"
        case line = "--line"
        case column = "--column"
    }

    private var flags: Set<Flag> = []
    private(set) var paths: [String] = []
    private(set) var line: Int?
    private(set) var column: Int?

    var wait: Bool { flags.contains(.wait) }
    var new: Bool { flags.contains(.new) }
    var create: Bool { flags.contains(.create) }
    var readOnly: Bool { flags.contains(.readOnly) }
    var background: Bool { flags.contains(.background) }

    init(arguments: [String]) throws {
        var arguments = arguments[...]
        while let argument = arguments.popFirst() {
            if argument == "--" {
                paths.append(contentsOf: arguments)
                break
            }
            if argument == "-" || !argument.hasPrefix("-") {
                paths.append(argument)
                continue
            }
            guard let flag = Flag(rawValue: argument) else {
                throw CommandError("unknown option \(argument); see --help")
            }
            guard flags.insert(flag).inserted else {
                throw CommandError("\(argument) can only be specified once")
            }
            switch flag {
            case .line, .column:
                guard let argument = arguments.popFirst(), let value = Int(argument), value > 0 else {
                    let unit = flag == .line ? "line" : "column"
                    throw CommandError("\(flag.rawValue) requires a positive \(unit) number")
                }
                if flag == .line { line = value } else { column = value }
            case .wait, .new, .create, .readOnly, .background:
                break
            }
        }
        if column != nil && line == nil { line = 1 }
        guard paths.filter({ $0 == "-" }).count <= 1 else {
            throw CommandError("standard input can only be specified once")
        }
        guard !create || paths.contains(where: { $0 != "-" }) else {
            throw CommandError("--create requires a file path")
        }
    }
}

private enum Destination {
    case folder(URL)
    case saved(URL, needsCreation: Bool)
    case untitled(Data?)

    init(path: String, create: Bool) throws {
        let url: URL
        if path.hasPrefix("file:") {
            guard let parsed = URL(string: path), parsed.isFileURL,
                  parsed.host == nil || parsed.host == "" || parsed.host == "localhost",
                  parsed.path.hasPrefix("/"), parsed.query == nil, parsed.fragment == nil else {
                throw CommandError("invalid local file URL: \(path)")
            }
            url = parsed.standardizedFileURL
        } else {
            guard !path.isEmpty else { throw CommandError("empty file path") }
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: directory)
                .standardizedFileURL
        }

        let normalized = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: normalized.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue {
                self = .folder(normalized)
            } else {
                try Self.validateDocument(normalized)
                try Self.requireRegularFile(normalized)
                self = .saved(normalized, needsCreation: false)
            }
        } else {
            guard create else {
                throw CommandError("file or folder does not exist: \(url.path); use --create to create a file")
            }
            guard !url.hasDirectoryPath else {
                throw CommandError("--create requires a file path: \(path)")
            }
            try Self.validateDocument(url)
            self = .saved(url, needsCreation: true)
        }
    }

    private static func validateDocument(_ url: URL) throws {
        guard ["", "md", "markdown", "mdown", "mkd", "txt"].contains(url.pathExtension.lowercased()) else {
            throw CommandError("choose a Markdown or text document: \(url.path)")
        }
    }

    private static func requireRegularFile(_ url: URL) throws {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CommandError("choose a regular file: \(url.path)")
        }
    }

    func prepareFile() throws -> URL? {
        if case let .folder(url) = self { return url }
        guard case let .saved(url, needsCreation) = self else { return nil }
        if needsCreation {
            let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
            if descriptor >= 0 {
                Darwin.close(descriptor)
            } else if errno == EEXIST {
                let resolved = url.resolvingSymlinksInPath()
                try Self.validateDocument(resolved)
                try Self.requireRegularFile(resolved)
            } else {
                let reason = String(cString: strerror(errno))
                throw CommandError("could not create \(url.path): \(reason)")
            }
        }
        return url.resolvingSymlinksInPath()
    }

    var input: Data? {
        if case let .untitled(contents) = self { return contents }
        return nil
    }

    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}

private struct Request {
    let url: URL
    let directory: URL
    let title: String

    var status: URL { directory.appendingPathComponent("status") }

    init(file: URL?, directory: URL, id: UUID, options: Options) {
        var components = URLComponents()
        components.scheme = "mktowneditor"
        components.host = file == nil ? "new" : "open"
        var items = [URLQueryItem(name: "request", value: id.uuidString)]
        if let file { items.append(URLQueryItem(name: "url", value: file.absoluteString)) }
        if let line = options.line { items.append(URLQueryItem(name: "line", value: String(line))) }
        if let column = options.column { items.append(URLQueryItem(name: "column", value: String(column))) }
        if options.readOnly { items.append(URLQueryItem(name: "readonly", value: "1")) }
        if options.background { items.append(URLQueryItem(name: "background", value: "1")) }
        if options.wait { items.append(URLQueryItem(name: "wait", value: "1")) }
        components.queryItems = items
        url = components.url!
        self.directory = directory
        title = file?.path ?? "untitled document"
    }
}

private struct Interruption: Error {
    let signalNumber: Int32
}

private final class ProcessEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var interruption: Interruption?
    private var launchResult: Result<NSRunningApplication, CommandError>?

    func interrupt(with signalNumber: Int32) {
        lock.withLock { interruption = Interruption(signalNumber: signalNumber) }
    }

    func checkInterruption() throws {
        if let interruption = lock.withLock({ interruption }) { throw interruption }
    }

    func reportLaunch(application: NSRunningApplication?, error: (any Error)?) {
        lock.withLock {
            if let error {
                launchResult = .failure(CommandError("could not open MKTownEditor: \(error.localizedDescription)"))
            } else if let application {
                launchResult = .success(application)
            } else {
                launchResult = .failure(CommandError("could not open MKTownEditor"))
            }
        }
    }

    func launchedApplication() throws -> NSRunningApplication? {
        try lock.withLock { try launchResult?.get() }
    }
}

private func stdinIsRedirected() -> Bool {
    var info = stat()
    guard fstat(STDIN_FILENO, &info) == 0 else { return false }
    let fileType = info.st_mode & S_IFMT
    return fileType == S_IFREG || fileType == S_IFIFO || fileType == S_IFSOCK
}

private func requestDirectory(id: UUID) -> URL {
    // The terminal and Launch Services can inherit different TMPDIR values.
    URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("mktown-open.\(id.uuidString)", isDirectory: true)
}

private func poll() {
    // NSRunningApplication updates its termination state on the main run loop.
    let next = Date(timeIntervalSinceNow: 0.05)
    RunLoop.current.run(mode: .default, before: next)
    Thread.sleep(until: next)
}

private func launch(_ requests: [Request], background: Bool,
                    executable: String, events: ProcessEvents) throws -> NSRunningApplication {
    let workspace = NSWorkspace.shared
    let executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: executable)
    let resolvedExecutable = executableURL.resolvingSymlinksInPath()
    let contents = resolvedExecutable.deletingLastPathComponent().deletingLastPathComponent()
    let bundle = contents.deletingLastPathComponent()
    let applicationURL = Bundle(url: bundle)?.bundleIdentifier == "com.mktown.editor"
        ? bundle : workspace.urlForApplication(toOpen: requests[0].url)
    guard let applicationURL else {
        throw CommandError("could not find MKTownEditor; launch the app once to register its URL scheme")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = !background
    workspace.open(requests.map(\.url), withApplicationAt: applicationURL, configuration: configuration) {
        events.reportLaunch(application: $0, error: $1)
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 30
    while ProcessInfo.processInfo.systemUptime < deadline {
        try events.checkInterruption()
        if let application = try events.launchedApplication() { return application }
        poll()
    }
    throw CommandError("timed out launching MKTownEditor")
}

private func waitForRequests(_ requests: [Request], close: Bool,
                             application: NSRunningApplication, events: ProcessEvents) throws {
    var pending = requests
    var opened: Set<URL> = []
    let deadline = ProcessInfo.processInfo.systemUptime + 30
    while !pending.isEmpty {
        try events.checkInterruption()
        // Once the app has exited, its last close acknowledgement is already on disk.
        let isTerminated = application.isTerminated
        pending = try pending.filter { request in
            let status: String
            do {
                status = try String(contentsOf: request.status, encoding: .utf8)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return true
            }
            switch status {
            case "opened":
                opened.insert(request.status)
                return close
            case "closed":
                return false
            default:
                if status.hasPrefix("error\n") {
                    throw CommandError("\(request.title): \(status.dropFirst("error\n".count))")
                }
                throw CommandError("invalid response from MKTownEditor for \(request.title)")
            }
        }
        if pending.isEmpty { return }
        if isTerminated {
            throw CommandError("MKTownEditor quit before completing the request")
        }
        if ProcessInfo.processInfo.systemUptime >= deadline,
           let request = pending.first(where: { !opened.contains($0.status) }) {
            throw CommandError("timed out opening \(request.title) in MKTownEditor")
        }
        poll()
    }
}

private func run(arguments: [String], executable: String) throws {
    if arguments == ["--help"] || arguments == ["-h"] {
        print(usage)
        return
    }
    let options = try Options(arguments: arguments)
    var destinations: [Destination] = []
    if options.paths.isEmpty {
        if stdinIsRedirected() {
            destinations.append(.untitled(try FileHandle.standardInput.readToEnd() ?? Data()))
        } else if options.new {
            destinations.append(.untitled(nil))
        } else {
            throw CommandError("specify a file or folder, pipe standard input, or use --new")
        }
    } else {
        for path in options.paths {
            if path == "-" {
                destinations.append(.untitled(try FileHandle.standardInput.readToEnd() ?? Data()))
            } else {
                destinations.append(try Destination(path: path, create: options.create))
            }
        }
    }
    let folders = destinations.filter(\.isFolder)
    guard folders.count <= 1 else { throw CommandError("specify one workspace folder per invocation") }
    destinations = folders + destinations.filter { !$0.isFolder }

    let events = ProcessEvents()
    let interruptSources = [SIGINT, SIGTERM].map { signalNumber in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
        source.setEventHandler { events.interrupt(with: signalNumber) }
        source.resume()
        return source
    }
    defer { interruptSources.forEach { $0.cancel() } }

    var directories: [URL] = []
    defer { directories.forEach { try? FileManager.default.removeItem(at: $0) } }
    let requests = try destinations.map { destination in
        try events.checkInterruption()
        let file = try destination.prepareFile()
        let id = UUID()
        let directory = requestDirectory(id: id)
        guard Darwin.mkdir(directory.path, 0o700) == 0 else {
            let reason = String(cString: strerror(errno))
            throw CommandError("could not prepare an open request: \(reason)")
        }
        directories.append(directory)
        if let input = destination.input {
            try input.write(to: directory.appendingPathComponent("input"), options: .withoutOverwriting)
        }
        return Request(file: file, directory: directory, id: id, options: options)
    }
    let application = try launch(requests, background: options.background,
                                 executable: executable, events: events)
    try waitForRequests(requests, close: options.wait, application: application, events: events)
}

private func runCommand() {
    do {
        try run(arguments: Array(CommandLine.arguments.dropFirst()), executable: CommandLine.arguments[0])
    } catch let interruption as Interruption {
        exit(128 + interruption.signalNumber)
    } catch {
        FileHandle.standardError.write(Data("mktown-open: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

#if MKTOWN_OPEN_XCODE
@main
private enum MKTownOpenCommand {
    static func main() { runCommand() }
}
#else
let _ = runCommand()
#endif
