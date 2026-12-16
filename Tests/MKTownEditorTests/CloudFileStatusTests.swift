import Foundation
import XCTest
@testable import MKTownEditor

final class CloudFileStatusTests: XCTestCase {
    private final class Version: CloudConflictVersion {
        let persistentIdentifier: any NSCoding
        var isResolved = false
        private(set) var removals = 0

        init(_ id: String) { persistentIdentifier = id as NSString }
        init(identifier: any NSCoding) { persistentIdentifier = identifier }

        func remove() throws {
            XCTAssertTrue(isResolved)
            removals += 1
        }
    }

    func testLocalDocumentReportsNoCloudDownloadAndReadsCoordinatedText() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appendingPathComponent("note.md")
        try "Local\n日本語".write(to: document, atomically: true, encoding: .utf8)
        let status = try CloudFileStatus.read(at: document)
        XCTAssertFalse(status.isUbiquitous)
        XCTAssertFalse(status.needsDownload)
        XCTAssertFalse(status.hasUnresolvedConflicts)
        XCTAssertNotNil(status.modificationDate)
        XCTAssertEqual(try CloudFileVersions.readCurrent(at: document), "Local\n日本語")
        XCTAssertTrue(CloudFileVersions.unresolved(at: document).isEmpty)
        XCTAssertThrowsError(try CloudFileVersions.requestDownload(at: document))
        let comparison = try CloudConflictSnapshot([])
        XCTAssertThrowsError(try CloudFileVersions.resolve(at: document, compared: comparison,
                                                          selectedText: "Local\n日本語")) {
            XCTAssertEqual($0 as? CloudFileError, .noConflicts)
        }
        try XCTUnwrap("本文\r\n日本語".data(using: .shiftJIS)).write(to: document)
        XCTAssertEqual(try CloudFileVersions.readCurrent(at: document), "本文\n日本語")
    }

    func testChangedConflictsAbortBeforeResolvingOrRemovingAnyVersion() throws {
        let document = try temporaryDocument("本文")
        defer { try? FileManager.default.removeItem(at: document) }
        let reviewed = [Version("A"), Version("B")]
        let comparison = try CloudConflictSnapshot(reviewed)
        for ids in [["A", "B", "C"], ["B"], [], ["A", "C"], ["B", "B"]] {
            let current = ids.map(Version.init)
            XCTAssertThrowsError(try CloudFileVersions.resolve(
                at: document, compared: comparison, selectedText: "本文", unresolved: { _ in current }
            )) {
                XCTAssertEqual($0 as? CloudFileError, .conflictsChanged, "\(ids)")
            }
            for version in reviewed + current {
                XCTAssertFalse(version.isResolved, "\(ids)")
                XCTAssertEqual(version.removals, 0, "\(ids)")
            }
        }
    }

    func testComparisonFreezesIdentifiersAndRejectsDuplicates() throws {
        let id = NSMutableString(string: "A")
        let comparison = try CloudConflictSnapshot([Version(identifier: id)])
        id.setString("B")
        XCTAssertEqual(comparison, try CloudConflictSnapshot([Version("A")]))
        XCTAssertNotEqual(comparison, try CloudConflictSnapshot([Version("B")]))
        XCTAssertThrowsError(try CloudConflictSnapshot([Version("A"), Version("A")]))
    }

    func testReorderedConflictsResolveOnlyTheMatchingCurrentVersions() throws {
        let document = try temporaryDocument("本文\r\n")
        defer { try? FileManager.default.removeItem(at: document) }
        let reviewed = [Version("A"), Version("B")]
        let current = [Version("B"), Version("A")]
        let comparison = try CloudConflictSnapshot(reviewed)
        try CloudFileVersions.resolve(at: document, compared: comparison, selectedText: "本文\n",
                                      unresolved: { _ in current })
        for version in current {
            XCTAssertTrue(version.isResolved)
            XCTAssertEqual(version.removals, 1)
        }
        for version in reviewed {
            XCTAssertFalse(version.isResolved)
            XCTAssertEqual(version.removals, 0)
        }
    }

    func testResolutionRequiresExactSavedUnicodeEvenWhenStringsCompareEqual() throws {
        let saved = "が", selected = "か\u{3099}"
        XCTAssertEqual(saved, selected)
        let document = try temporaryDocument(saved)
        defer { try? FileManager.default.removeItem(at: document) }
        let comparison = try CloudConflictSnapshot([Version("A")])
        let version = Version("A")
        XCTAssertThrowsError(try CloudFileVersions.resolve(
            at: document, compared: comparison, selectedText: selected, unresolved: { _ in [version] }
        )) {
            XCTAssertEqual($0 as? CloudFileError, .saveNotFinished)
        }
        XCTAssertFalse(version.isResolved)
        XCTAssertEqual(version.removals, 0)

        try selected.write(to: document, atomically: true, encoding: .utf8)
        try CloudFileVersions.resolve(at: document, compared: comparison, selectedText: selected,
                                      unresolved: { _ in [version] })
        XCTAssertTrue(version.isResolved)
        XCTAssertEqual(version.removals, 1)
    }

    private func temporaryDocument(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testMissingFileDoesNotReturnAUsableStatus() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        XCTAssertThrowsError(try CloudFileStatus.read(at: missing))
        XCTAssertThrowsError(try CloudFileVersions.readCurrent(at: missing))
    }

    @MainActor
    func testDelayedReadCannotPublishAfterReselectionOrDismissal() async {
        for reselect in [true, false] {
            let load = CloudFileLoad()
            let (started, signal) = AsyncStream<Void>.makeStream()
            let release = DispatchSemaphore(value: 0)
            var displayed: [String] = []
            let first = load.start({
                XCTAssertFalse(Thread.isMainThread)
                signal.finish()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                if reselect { throw CloudFileError.contentsUnavailable }
                return "old"
            }) { result in
                displayed.append((try? result.get()) ?? "error")
            }
            for await _ in started {}
            XCTAssertTrue(load.isLoading)
            if reselect {
                await load.start({ "new" }) { result in
                    displayed.append((try? result.get()) ?? "error")
                }.value
            } else {
                load.cancel()
            }
            release.signal()
            await first.value
            XCTAssertFalse(load.isLoading)
            XCTAssertEqual(displayed, reselect ? ["new"] : [])
        }
    }

    func testComparisonStopsAtFirstExcessByteEvenWithShortReads() throws {
        var bytesRead = 0
        XCTAssertThrowsError(try CloudFileVersions.readText { count in
            let size = min(count, 30_000)
            bytesRead += size
            return Data(repeating: 65, count: size)
        }) {
            XCTAssertEqual($0 as? CloudFileError, .tooLarge)
        }
        XCTAssertEqual(bytesRead, 4_000_001)

        let document = try temporaryDocument(String(repeating: "a", count: 4_000_000))
        defer { try? FileManager.default.removeItem(at: document) }
        XCTAssertEqual(try CloudFileComparison(at: document).diskText.text.utf8.count, 4_000_000)
        let version = Version("A")
        let snapshot = try CloudConflictSnapshot([version])
        try Data(repeating: 65, count: 4_000_001).write(to: document)
        XCTAssertThrowsError(try CloudFileVersions.resolve(
            at: document, compared: snapshot, selectedText: "", unresolved: { _ in [version] }
        )) {
            XCTAssertEqual($0 as? CloudFileError, .tooLarge)
        }
        XCTAssertFalse(version.isResolved)
        XCTAssertEqual(version.removals, 0)
    }
}
