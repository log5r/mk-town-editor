"""Exercise mktown-open without asking Launch Services to open a window."""

import json
import os
from pathlib import Path
import plistlib
import select
import shutil
import signal
import subprocess
import tempfile
import unittest
from urllib.parse import parse_qs, unquote, urlsplit


class MKTownOpenTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        directory = Path(temporary.name).resolve()
        cls.executable = directory / "mktown-open"
        script = directory / "mktown-open.swift"
        source = Path(__file__).with_name("mktown-open.swift").read_text(encoding="utf-8")
        script.write_text(source + r'''

// Substitute the Launch Services boundary and expose the received requests to Python.
private struct NSRunningApplication: Sendable {
    let mode: String
    let statusFiles: [URL]

    var isTerminated: Bool {
        if mode == "close-on-exit" {
            for status in statusFiles {
                try! Data("closed".utf8).write(to: status, options: .atomic)
            }
            return true
        }
        return mode == "terminated"
    }
}

private struct NSWorkspace {
    static let shared = NSWorkspace()

    final class OpenConfiguration {
        var activates = true
    }

    func urlForApplication(toOpen url: URL) -> URL? {
        URL(fileURLWithPath: "/Applications/MKTownEditor.app", isDirectory: true)
    }

    func open(_ urls: [URL], withApplicationAt applicationURL: URL,
              configuration: OpenConfiguration,
              completionHandler: (NSRunningApplication?, (any Error)?) -> Void) {
        let mode = ProcessInfo.processInfo.environment["MKTOWN_TEST_STATUS"] ?? "opened"
        var requests: [[String: Any]] = []
        var statusFiles: [URL] = []
        for url in urls {
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "request" }!.value!
            let directory = requestDirectory(id: UUID(uuidString: id)!)
            let attributes = try! FileManager.default.attributesOfItem(atPath: directory.path)
            let input = try? Data(contentsOf: directory.appendingPathComponent("input"))
            var request: [String: Any] = [
                "url": url.absoluteString,
                "directory": directory.path,
                "permissions": attributes[.posixPermissions]!
            ]
            if let input { request["input"] = Array(input) }
            requests.append(request)
            let statusFile = directory.appendingPathComponent("status")
            statusFiles.append(statusFile)
            switch mode {
            case "error":
                try! Data("error\nCould not read this document".utf8).write(to: statusFile, options: .atomic)
            case "opened", "close-on-exit":
                try! Data("opened".utf8).write(to: statusFile, options: .atomic)
            case "closed":
                try! Data("closed".utf8).write(to: statusFile, options: .atomic)
            default:
                break
            }
        }
        let batch: [String: Any] = [
            "activates": configuration.activates,
            "application": applicationURL.path,
            "requests": requests
        ]
        var response = try! JSONSerialization.data(withJSONObject: batch)
        response.append(0x0a)
        FileHandle.standardOutput.write(response)

        if mode == "launch-error" {
            completionHandler(nil, CocoaError(.fileNoSuchFile))
        } else {
            completionHandler(.init(mode: mode, statusFiles: statusFiles), nil)
        }
    }
}
''', encoding="utf-8")
        subprocess.run(["swiftc", "-module-cache-path", str(directory / "module-cache"),
                        str(script), "-o", str(cls.executable)], check=True)

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name).resolve()
        self.file = self.directory / "記事 と図.md"
        self.file.write_text("# 原稿\n", encoding="utf-8")
        self.environment = dict(os.environ, TMPDIR=str(self.directory))

    def run_cli(self, *arguments, status="opened", data=None):
        input_options = {"stdin": subprocess.DEVNULL} if data is None else {"input": data}
        return subprocess.run([self.executable, *arguments], capture_output=True, timeout=5,
                              cwd=self.directory, env=dict(self.environment, MKTOWN_TEST_STATUS=status),
                              **input_options)

    def start_cli(self, *arguments):
        process = subprocess.Popen([self.executable, *arguments], cwd=self.directory,
                                   env=self.environment, stdin=subprocess.DEVNULL,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.reap_process, process)
        ready, _, _ = select.select([process.stdout], [], [], 5)
        self.assertTrue(ready, "no Launch Services request arrived")
        output = process.stdout.readline()
        self.assertTrue(output, "CLI exited without a Launch Services request")
        return process, json.loads(output)

    def reap_process(self, process):
        if process.poll() is None:
            process.terminate()
        try:
            process.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate(timeout=5)

    def assert_open_request(self, request, expected_path, expected_options, *, finished=True):
        url = urlsplit(request["url"])
        expected_host = "new" if expected_path is None else "open"
        self.assertEqual((url.scheme, url.netloc), ("mktowneditor", expected_host))
        query = parse_qs(url.query)
        request_id, = query.pop("request")
        self.assertEqual(request_id, request_id.upper())
        self.assertEqual(request["permissions"], 0o700)
        directory = Path(request["directory"])
        self.assertEqual(directory.name, f"mktown-open.{request_id}")
        self.assertEqual(directory.parent, Path("/private/tmp"))
        self.assertEqual(directory.exists(), not finished)
        if expected_path is not None:
            file_url, = query.pop("url")
            file = urlsplit(file_url)
            self.assertEqual(file.scheme, "file")
            self.assertEqual(Path(unquote(file.path)).resolve(), expected_path)
        self.assertEqual(query, expected_options)

    def successful_batch(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_read_only_and_line_can_be_combined_in_either_order(self):
        for options in (("--readonly", "--line", "42"), ("--line", "42", "--readonly")):
            with self.subTest(options=options):
                request, = self.successful_batch(self.run_cli(*options, str(self.file)))["requests"]
                self.assert_open_request(request, self.file, {"line": ["42"], "readonly": ["1"]})

    def test_read_only_without_line_and_existing_line_only_open(self):
        for options, query in ((["--readonly"], {"readonly": ["1"]}),
                               (["--line", "12"], {"line": ["12"]})):
            with self.subTest(options=options):
                request, = self.successful_batch(self.run_cli(*options, self.file.as_uri()))["requests"]
                self.assert_open_request(request, self.file, query)

    def test_batch_accepts_folder_before_files_with_column_and_background(self):
        folder = self.directory / "Folder other than the working directory"
        folder.mkdir()
        other = self.directory / "-notes.txt"
        other.touch()
        batch = self.successful_batch(self.run_cli(
            self.file.name, "--column", "8", str(folder), "--background", "--", other.name
        ))
        self.assertFalse(batch["activates"])
        self.assertEqual(len(batch["requests"]), 3)
        for request, path in zip(batch["requests"], (folder, self.file, other)):
            self.assert_open_request(request, path, {"line": ["1"], "column": ["8"], "background": ["1"]})

    def test_untitled_document_distinguishes_empty_new_and_piped_data(self):
        for options, data in ((["--new"], None), ([], "# 標準入力\n".encode()), ([], b"")):
            with self.subTest(options=options, data=data):
                batch = self.successful_batch(self.run_cli(*options, data=data))
                self.assertTrue(batch["activates"])
                request, = batch["requests"]
                self.assert_open_request(request, None, {})
                self.assertEqual(request.get("input"), None if data is None else list(data))

    def test_explicit_standard_input_can_be_combined_with_a_path(self):
        batch = self.successful_batch(self.run_cli(str(self.file), "-", data=b"piped"))
        saved, untitled = batch["requests"]
        self.assert_open_request(saved, self.file, {})
        self.assert_open_request(untitled, None, {})
        self.assertEqual(untitled["input"], list(b"piped"))

    def test_symlink_to_bundled_command_opens_its_containing_app(self):
        app = self.directory / "Named copy.app"
        executables = app / "Contents" / "MacOS"
        executables.mkdir(parents=True)
        (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "com.mktown.editor",
            "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "MKTownEditor",
        }))
        bundled = executables / "mktown-open"
        shutil.copy2(self.executable, bundled)
        shutil.copy2(self.executable, executables / "MKTownEditor")
        symlink = self.directory / "mktown-open"
        symlink.symlink_to(bundled)
        result = subprocess.run([symlink, self.file], capture_output=True, timeout=5,
                                cwd=self.directory, env=self.environment, stdin=subprocess.DEVNULL)
        self.assertEqual(Path(self.successful_batch(result)["application"]).resolve(), app)

    def test_new_path_requires_create_and_create_never_truncates(self):
        missing = self.directory / "COMMIT_EDITMSG"
        result = self.run_cli("--new", missing.name)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"use --create", result.stderr)
        self.assertFalse(missing.exists())

        request, = self.successful_batch(self.run_cli("--create", "--new", missing.name))["requests"]
        self.assert_open_request(request, missing, {})
        self.assertEqual(missing.read_bytes(), b"")

        original = self.file.read_bytes()
        request, = self.successful_batch(self.run_cli("--new", "--create", self.file.name))["requests"]
        self.assert_open_request(request, self.file, {})
        self.assertEqual(self.file.read_bytes(), original)

    def test_invalid_arguments_do_not_open_a_document(self):
        folder = self.directory / "other"
        folder.mkdir()
        for arguments, error in (
            (("--readonly", "--readonly", str(self.file)), b"--readonly can only be specified once"),
            (("--line", "0", str(self.file)), b"--line requires a positive line number"),
            (("--column", "-2", str(self.file)), b"--column requires a positive column number"),
            (("--column",), b"--column requires a positive column number"),
            (("--create",), b"--create requires a file path"),
            (("--unexpected", str(self.file)), b"unknown option"),
            ((str(self.directory), str(folder)), b"one workspace folder"),
            (("-", "-"), b"standard input can only be specified once"),
            (("file://remote-host/tmp/example.md",), b"invalid local file URL"),
        ):
            with self.subTest(arguments=arguments):
                result = self.run_cli(*arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(error, result.stderr)
                self.assertEqual(result.stdout, b"")

    def write_status(self, request, status):
        directory = Path(request["directory"])
        temporary = directory / "status.tmp"
        temporary.write_text(status, encoding="utf-8")
        temporary.replace(directory / "status")

    def test_wait_finishes_only_after_all_requested_documents_close(self):
        second = self.directory / ".gitignore"
        second.touch()
        process, batch = self.start_cli("--wait", self.file.name, second.name)
        first_request, second_request = batch["requests"]
        self.assert_open_request(first_request, self.file, {"wait": ["1"]}, finished=False)
        self.assert_open_request(second_request, second, {"wait": ["1"]}, finished=False)
        with self.assertRaises(subprocess.TimeoutExpired):
            process.wait(timeout=0.2)

        self.write_status(first_request, "closed")
        with self.assertRaises(subprocess.TimeoutExpired):
            process.wait(timeout=0.2)
        self.write_status(second_request, "closed")
        _, stderr = process.communicate(timeout=5)
        self.assertEqual(process.returncode, 0, stderr)
        self.assertFalse(Path(first_request["directory"]).exists())
        self.assertFalse(Path(second_request["directory"]).exists())

    def test_wait_accepts_close_before_open_acknowledgement_is_observed(self):
        request, = self.successful_batch(self.run_cli("--wait", self.file.name, status="closed"))["requests"]
        self.assert_open_request(request, self.file, {"wait": ["1"]})

    def test_wait_accepts_close_acknowledgement_when_app_quits(self):
        request, = self.successful_batch(self.run_cli(
            "--wait", self.file.name, status="close-on-exit"
        ))["requests"]
        self.assert_open_request(request, self.file, {"wait": ["1"]})

    def test_open_and_launch_errors_are_reported_and_request_directory_is_removed(self):
        for status, error in (
            ("error", b"Could not read this document"),
            ("launch-error", b"could not open MKTownEditor"),
            ("terminated", b"MKTownEditor quit before completing the request"),
        ):
            with self.subTest(status=status):
                result = self.run_cli("--wait", self.file.name, status=status)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(error, result.stderr)
                request, = json.loads(result.stdout)["requests"]
                self.assertFalse(Path(request["directory"]).exists())

    def test_interrupting_wait_removes_request_directory(self):
        process, batch = self.start_cli("--wait", self.file.name)
        request, = batch["requests"]
        process.send_signal(signal.SIGINT)
        self.assertEqual(process.wait(timeout=5), 128 + signal.SIGINT)
        self.assertFalse(Path(request["directory"]).exists())
