import Darwin
import Foundation

struct UserScriptResult: Sendable {
    enum Outcome: Sendable { case exited, timedOut, cancelled, invalidOutput, outputTooLarge }

    let stdout: String
    let stderr: String
    let status: Int32
    let outcome: Outcome

    var succeeded: Bool { outcome == .exited && status == 0 }
}

enum UserScriptRunner {
    /// Pass only paths to osascript. The text can exceed ARG_MAX and must not appear in ps.
    private static let appleScript = """
        on run argv
            set sourceText to read (POSIX file (item 1 of argv)) as «class utf8»
            set inputFile to POSIX file (item 2 of argv)
            set inputText to ""
            if (get eof inputFile) > 0 then set inputText to read inputFile as «class utf8»
            run script sourceText with parameters {inputText}
        end run
        """

    static func run(source: Data, filename: String, isAppleScript: Bool, input: String,
                    timeout: Duration = .seconds(30)) async throws -> UserScriptResult {
        try Task.checkCancellation()
        guard !["", ".", ".."].contains(filename), !filename.contains("/"), !filename.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("mktown-script-\(UUID())")
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }

        // Execute the exact bytes reviewed by the user, even if the menu item has since changed.
        let script = directory.appendingPathComponent(filename)
        let inputFile = directory.appendingPathComponent(UUID().uuidString)
        try source.write(to: script, options: .withoutOverwriting)
        try Data(input.utf8).write(to: inputFile, options: .withoutOverwriting)
        let process = Process()
        process.currentDirectoryURL = directory
        if isAppleScript {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", appleScript, script.path, inputFile.path]
            process.standardInput = FileHandle.nullDevice
        } else {
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            process.executableURL = script
            process.standardInput = try FileHandle(forReadingFrom: inputFile)
        }
        var output = try Capture(limit: 32 * 1024 * 1024)
        var errors = try Capture(limit: 1024 * 1024)
        process.standardOutput = output.pipe
        process.standardError = errors.pipe
        try Task.checkCancellation()
        try process.run()
        defer { stopIfRunning(process) }

        let deadline = ContinuousClock.now.advanced(by: timeout)
        var outcome = UserScriptResult.Outcome.exited
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            // Drain both pipes concurrently with execution. Don't wait for EOF from descendants
            // that inherited the descriptors after the main script has exited.
            let running = process.isRunning
            let readOutput = try output.read(into: &buffer)
            let readErrors = try errors.read(into: &buffer)
            if output.overflow || errors.overflow {
                outcome = .outputTooLarge
                stopIfRunning(process)
                break
            }
            if !running && !readOutput && !readErrors { break }
            if Task.isCancelled || ContinuousClock.now >= deadline {
                outcome = Task.isCancelled ? .cancelled : .timedOut
                stopIfRunning(process)
                break
            }
            if !readOutput && !readErrors {
                try? await Task.sleep(until: min(deadline, .now.advanced(by: .milliseconds(10))),
                                      clock: .continuous)
            }
        }
        if Task.isCancelled { outcome = .cancelled }
        // osascript adds a single LF after printing the result, even if it already ended in LF.
        if isAppleScript && output.data.last == 10 { output.data.removeLast() }
        let text = String(data: output.data, encoding: .utf8)
        if outcome == .exited && process.terminationStatus == 0 && text == nil { outcome = .invalidOutput }
        return UserScriptResult(stdout: text ?? "", stderr: String(decoding: errors.data, as: UTF8.self),
                                status: process.terminationStatus, outcome: outcome)
    }

    private static func stopIfRunning(_ process: Process) {
        let pid = process.processIdentifier
        guard pid > 1, process.isRunning else { return }
        // A shell may still be waiting for a child, or have installed a SIGTERM trap.
        _ = Darwin.kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
        process.waitUntilExit()
    }

    private struct Capture {
        let pipe = Pipe()
        let limit: Int
        var data = Data()
        private(set) var overflow = false

        init(limit: Int) throws {
            self.limit = limit
            guard fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        mutating func read(into buffer: inout [UInt8]) throws -> Bool {
            var count: Int
            repeat {
                count = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            } while count == -1 && errno == EINTR
            if count == -1 {
                if errno == EAGAIN { return false }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let available = limit - data.count
            overflow = count > available
            data.append(contentsOf: buffer.prefix(min(count, available)))
            return count > 0
        }
    }
}
