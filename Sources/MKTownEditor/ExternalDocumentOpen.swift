import AppKit
import Foundation

struct ExternalEditorLocation: Equatable {
    let line: Int?
    let column: Int?
    let focusesEditor: Bool

    func utf16Offset(in text: String) -> Int? {
        guard let line else { return nil }
        let index = MarkdownLineIndex(text)
        let destination = index.destination(for: line)
        guard let column, column > 1 else { return destination.utf16Location }
        let start = String.Index(utf16Offset: destination.utf16Location, in: text)
        let nextLine = destination.resolvedLine < index.lineCount ? index.starts[destination.resolvedLine] : nil
        let end = nextLine.map { String.Index(utf16Offset: $0, in: text) } ?? text.endIndex
        // The index includes the line ending. The insertion point stops just before it.
        let limit = nextLine == nil ? end : text.index(before: end)
        let position = text.index(start, offsetBy: column - 1, limitedBy: limit) ?? limit
        return position.utf16Offset(in: text)
    }
}

/// A URL delivered through Launch Services; file contents remain owned by DocumentGroup.
struct ExternalDocumentOpenRequest: Equatable {
    enum Target: Equatable {
        case file(URL)
        case untitled
    }

    let target: Target
    let line: Int?
    let column: Int?
    let isReadOnly: Bool
    let isBackground: Bool
    let waitsForClose: Bool
    let requestID: UUID?

    var fileURL: URL? {
        if case .file(let url) = target { return url }
        return nil
    }

    init(fileURL: URL, line: Int? = nil, isReadOnly: Bool = false) {
        target = .file(fileURL.resolvingSymlinksInPath().standardizedFileURL)
        self.line = line
        column = nil
        self.isReadOnly = isReadOnly
        isBackground = false
        waitsForClose = false
        requestID = nil
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "mktowneditor",
              let action = components.host?.lowercased(), ["open", "new"].contains(action),
              components.path.isEmpty || components.path == "/",
              components.fragment == nil, components.user == nil, components.password == nil,
              components.port == nil else { return nil }

        let items = components.queryItems ?? []
        let names = ["url", "line", "column", "readonly", "background", "wait", "request"]
        var values: [String: String] = [:]
        for item in items {
            guard names.contains(item.name), values[item.name] == nil, let value = item.value else { return nil }
            values[item.name] = value
        }

        let requestID = values["request"].flatMap(UUID.init(uuidString:))
        guard values["request"] == nil || requestID != nil else { return nil }
        if action == "open" {
            guard let value = values["url"], let file = URL(string: value), file.isFileURL,
                  file.host == nil || file.host == "" || file.host == "localhost",
                  file.path.hasPrefix("/"), file.query == nil, file.fragment == nil else { return nil }
            let supported = ["md", "markdown", "mdown", "mkd", "txt"].contains(file.pathExtension.lowercased())
            guard supported || requestID != nil else { return nil }
            target = .file(file.resolvingSymlinksInPath().standardizedFileURL)
        } else {
            guard values["url"] == nil, requestID != nil else { return nil }
            target = .untitled
        }
        let line = values["line"].flatMap(Int.init)
        let column = values["column"].flatMap(Int.init)
        guard values["line"] == nil || (line ?? 0) > 0,
              values["column"] == nil || (column ?? 0) > 0,
              ["readonly", "background", "wait"].allSatisfy({ values[$0] == nil || values[$0] == "1" }),
              values["wait"] == nil || requestID != nil else { return nil }
        self.line = line
        self.column = column
        isReadOnly = values["readonly"] != nil
        isBackground = values["background"] != nil
        waitsForClose = values["wait"] != nil
        self.requestID = requestID
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = "mktowneditor"
        components.host = fileURL == nil ? "new" : "open"
        components.queryItems = []
        if let fileURL { components.queryItems?.append(URLQueryItem(name: "url", value: fileURL.absoluteString)) }
        if let line { components.queryItems?.append(URLQueryItem(name: "line", value: String(line))) }
        if let column { components.queryItems?.append(URLQueryItem(name: "column", value: String(column))) }
        if isReadOnly { components.queryItems?.append(URLQueryItem(name: "readonly", value: "1")) }
        if isBackground { components.queryItems?.append(URLQueryItem(name: "background", value: "1")) }
        if let requestID { components.queryItems?.append(URLQueryItem(name: "request", value: requestID.uuidString)) }
        if waitsForClose { components.queryItems?.append(URLQueryItem(name: "wait", value: "1")) }
        return components.url!
    }

    var editorLocation: ExternalEditorLocation? {
        guard line != nil || column != nil || (waitsForClose && !isReadOnly) else { return nil }
        return ExternalEditorLocation(line: line ?? column.map { _ in 1 }, column: column,
                                      focusesEditor: !isBackground)
    }

    @MainActor
    func open(in application: NSApplication, coordinator: WorkspaceWindowCoordinator? = nil,
              tracker: ExternalDocumentOpenTracker = .shared) {
        // CLI requests are valid only while the caller's private reply directory exists.
        let reply = requestID.flatMap(ExternalOpenReply.init(id:))
        guard requestID == nil || reply != nil else { return }

        func failed(_ error: Error) {
            if let reply { reply.write("error\n" + error.localizedDescription) }
            else { application.presentError(error) }
        }

        let controller = NSDocumentController.shared
        if let fileURL {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &directory) else {
                failed(CocoaError(.fileNoSuchFile))
                return
            }
            if directory.boolValue {
                guard let reply, let coordinator else {
                    failed(CocoaError(.fileReadUnsupportedScheme))
                    return
                }
                // The same folder opened from the menu and from the terminal shares one session.
                let session = coordinator.openFolder(at: fileURL, activates: !isBackground)
                tracker.finishOpening(session, reply: reply, waitsForClose: waitsForClose)
                return
            }

            let navigation = DocumentLinkNavigation.shared
            let locationRequest = editorLocation.map { navigation.requestExternalLocation($0, in: fileURL) }
            let readOnlyRequest = isReadOnly ? navigation.requestReadOnlyOpen(for: fileURL) : nil
            let completion: (NSDocument?, Error?) -> Void = { document, error in
                if let document {
                    tracker.show(document, background: isBackground)
                    tracker.finishOpening(document, reply: reply, waitsForClose: waitsForClose)
                } else {
                    if let locationRequest { navigation.cancelExternalLocation(for: fileURL, id: locationRequest) }
                    if let readOnlyRequest { navigation.cancelReadOnlyOpen(for: fileURL, id: readOnlyRequest) }
                    failed(error ?? CocoaError(.fileReadUnknown))
                }
            }
            if fileURL.pathExtension.isEmpty, reply != nil {
                do {
                    let document: NSDocument
                    if let existing = controller.document(for: fileURL) {
                        document = existing
                    } else {
                        document = try controller.makeDocument(withContentsOf: fileURL,
                            ofType: controller.defaultType ?? MarkdownDocument.markdownType.identifier)
                        controller.addDocument(document)
                        NSFileCoordinator.addFilePresenter(document)
                    }
                    completion(document, nil)
                } catch { completion(nil, error) }
            } else {
                controller.openDocument(withContentsOf: fileURL, display: false) { document, _, error in
                    completion(document, error)
                }
            }
        } else {
            do {
                let document: NSDocument
                if let input = try reply?.inputURL() {
                    document = try controller.makeDocument(for: nil, withContentsOf: input,
                        ofType: controller.defaultType ?? MarkdownDocument.markdownType.identifier)
                    document.autosavedContentsFileURL = nil
                    document.updateChangeCount(.changeDone)
                    controller.addDocument(document)
                    NSFileCoordinator.addFilePresenter(document)
                } else {
                    document = try controller.openUntitledDocumentAndDisplay(false)
                }
                tracker.configure(document, isReadOnly: isReadOnly, editorLocation: editorLocation)
                tracker.show(document, background: isBackground)
                tracker.finishOpening(document, reply: reply, waitsForClose: waitsForClose)
            } catch { failed(error) }
        }
    }
}

struct ExternalOpenReply {
    let directory: URL

    // A terminal's TMPDIR may differ from the app's. The per-request directory is private.
    static let temporaryDirectory = URL(fileURLWithPath: "/private/tmp", isDirectory: true)

    init?(id: UUID) {
        directory = Self.temporaryDirectory
            .appendingPathComponent("mktown-open." + id.uuidString, isDirectory: true)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { return nil }
    }

    func inputURL() throws -> URL? {
        let url = directory.appendingPathComponent("input")
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            return url
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        }
    }

    func write(_ status: String) {
        let url = directory.appendingPathComponent("status")
        // The caller can stop waiting and remove the directory at any time.
        try? Data(status.utf8).write(to: url, options: .atomic)
    }
}

@MainActor
final class ExternalDocumentOpenTracker: NSObject {
    static let shared = ExternalDocumentOpenTracker()

    struct Configuration: Equatable {
        let isReadOnly: Bool
        let editorLocation: ExternalEditorLocation?
    }

    private final class PendingConfiguration: NSObject {
        let value: Configuration

        init(_ value: Configuration) { self.value = value }
    }

    private let configurations = NSMapTable<NSDocument, PendingConfiguration>.weakToStrongObjects()
    private var waiters: [ObjectIdentifier: [ExternalOpenReply]] = [:]

    func configure(_ document: NSDocument, isReadOnly: Bool = false,
                   editorLocation: ExternalEditorLocation? = nil) {
        let configuration = Configuration(isReadOnly: isReadOnly, editorLocation: editorLocation)
        configurations.setObject(PendingConfiguration(configuration), forKey: document)
    }

    func takeConfiguration(for window: NSWindow) -> Configuration? {
        guard let document = window.windowController?.document as? NSDocument
            ?? NSDocumentController.shared.document(for: window) else { return nil }
        let configuration = configurations.object(forKey: document)?.value
        configurations.removeObject(forKey: document)
        return configuration
    }

    func show(_ document: NSDocument, background: Bool) {
        if document.windowControllers.isEmpty { document.makeWindowControllers() }
        if background {
            for window in document.windowControllers.compactMap(\.window) where !window.isVisible {
                window.orderBack(nil)
            }
        } else {
            document.showWindows()
        }
    }

    func finishOpening(_ document: NSDocument, reply: ExternalOpenReply?, waitsForClose: Bool) {
        guard let reply else { return }
        guard let window = document.windowControllers.first?.window else {
            configurations.removeObject(forKey: document)
            reply.write("error\n" + CocoaError(.fileReadUnknown).localizedDescription)
            return
        }
        if waitsForClose {
            let key = ObjectIdentifier(window)
            if waiters[key] == nil {
                NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                    name: NSWindow.willCloseNotification, object: window)
            }
            waiters[key, default: []].append(reply)
        }
        reply.write("opened")
    }

    /// Replies once the folder's first window is shown. A folder waits for the end of its
    /// session, not for one of its documents: closing the last document returns to the folder's
    /// window, which is still open.
    func finishOpening(_ session: WorkspaceFolderSession, reply: ExternalOpenReply, waitsForClose: Bool) {
        Task { @MainActor in
            await session.openingTask?.value
            reply.write("opened")
            // A session that already ended completes the wait at once.
            if waitsForClose { session.onEnd { reply.write("closed") } }
        }
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        for reply in waiters.removeValue(forKey: ObjectIdentifier(window)) ?? [] {
            reply.write("closed")
        }
    }
}

@MainActor
final class ExternalDocumentOpenAppDelegate: NSObject, NSApplicationDelegate {
    private let selectionService = MarkdownSelectionService()
    private let cameraMenu = ContinuityCameraMenu()
    private let activation = ApplicationActivation()
    private let application: () -> ActivationPolicyControlling

    /// `NSApplicationDelegateAdaptor` uses this initializer; the application is resolved lazily
    /// because `NSApp` may not exist yet when the delegate is created.
    override convenience init() {
        self.init(application: { NSApplication.shared })
    }

    init(application: @escaping () -> ActivationPolicyControlling) {
        self.application = application
    }

    /// フォルダのウインドウの組。CLI から書類ウインドウより先にフォルダを開くことがある。
    lazy var coordinator = WorkspaceWindowCoordinator(dependencies: .live(
        settingsStore: AppSharedObjects.settingsStore, navigation: .shared,
        layoutActivation: AppSharedObjects.layoutActivation))

    var repairedActivationPolicy: Bool { activation.repairedPolicy }

    func applicationWillFinishLaunching(_ notification: Notification) {
        activation.applicationWillFinishLaunching(application())
        cameraMenu.install(in: (notification.object as? NSApplication)?.mainMenu)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = selectionService
        activation.applicationDidFinishLaunching(application())
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            ExternalDocumentOpenRequest(url: url)?.open(in: application, coordinator: coordinator)
        }
    }
}
