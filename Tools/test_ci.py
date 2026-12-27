"""Verify CI failure propagation without compiling or launching the app."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class WorkflowConfigurationTests(unittest.TestCase):
    def workflow(self, name):
        # Use macOS's built-in YAML parser so CI needs no third-party Python modules.
        path = Path(__file__).resolve().parents[1] / ".github" / "workflows" / name
        result = subprocess.run(
            ["/usr/bin/ruby", "-rjson", "-ryaml", "-e",
             "puts JSON.generate(YAML.load_file(ARGV.fetch(0)))", str(path)],
            capture_output=True, text=True, check=True)
        return json.loads(result.stdout)

    def test_runner_context_is_not_used_in_workflow_or_job_environment(self):
        for name in ("ci.yml", "release.yml"):
            workflow = self.workflow(name)
            environments = [workflow.get("env", {})]
            environments.extend(job.get("env", {}) for job in workflow["jobs"].values())
            for environment in environments:
                for key, value in environment.items():
                    with self.subTest(workflow=name, variable=key):
                        self.assertNotRegex(str(value), r"\$\{\{[^}]*\brunner\s*\.")

    def test_release_build_publish_and_diagnostics_share_the_output_directory(self):
        job = self.workflow("release.yml")["jobs"]["release"]
        output = "${{ runner.temp }}/release-output"
        for command in ("bash Tools/build-release.sh", "bash Tools/publish-release.sh"):
            step = next(step for step in job["steps"] if step.get("run") == command)
            self.assertEqual(step["env"]["RELEASE_OUTPUT_DIR"], output)
        upload = next(step for step in job["steps"]
                      if step.get("uses", "").startswith("actions/upload-artifact@"))
        self.assertTrue(upload["with"]["path"].startswith(output + "/notarization-"))
        self.assertEqual(upload["if"], "${{ always() }}")

    def test_ios_compilation_uses_the_shared_project_and_mobile_scheme(self):
        steps = self.workflow("ci.yml")["jobs"]["script-tests"]["steps"]
        command = next(step["run"] for step in steps if step.get("name") == "Compile iOS app and unit tests")
        self.assertIn("-project MKTownEditor.xcodeproj -scheme MKTownEditorMobile", command)
        self.assertIn("build-for-testing", command)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)

    def test_scripts_and_ios_share_one_runner_and_keep_both_results(self):
        jobs = self.workflow("ci.yml")["jobs"]
        self.assertNotIn("ios-build", jobs)
        job = jobs["script-tests"]
        steps = job["steps"]
        scripts = next(step for step in steps if "Tools/ci.sh python" in step.get("run", ""))
        ios = next(step for step in steps if "xcodebuild -project" in step.get("run", ""))
        self.assertLess(steps.index(scripts), steps.index(ios))
        self.assertEqual(scripts["id"], "scripts")
        self.assertEqual(ios["if"], "${{ !cancelled() && (steps.scripts.outcome == 'success' || "
                                    "steps.scripts.outcome == 'failure') }}")
        # Explicit bash includes pipefail so a successful tee cannot hide either failure.
        self.assertEqual(job["defaults"]["run"]["shell"], "bash")
        upload = next(step for step in steps if step.get("uses", "").startswith("actions/upload-artifact@"))
        self.assertLess(steps.index(ios), steps.index(upload))
        for step, filename in ((scripts, "script-tests.log"), (ios, "mobile-build.log")):
            self.assertNotIn("continue-on-error", step)
            self.assertEqual(step["env"]["CI_ARTIFACTS_DIR"], upload["with"]["path"].rstrip("/"))
            self.assertIn(f'2>&1 | tee "$CI_ARTIFACTS_DIR/{filename}"', step["run"])

    def test_only_main_push_checks_for_a_verified_pr_merge(self):
        ci = self.workflow("ci.yml")
        # Ruby's YAML 1.1 parser reads the unquoted key "on" as true.
        triggers = ci.get("on", ci.get("true"))
        self.assertEqual(triggers, {"push": {"branches": ["main"]}, "pull_request": None,
                                    "workflow_dispatch": None})
        self.assertEqual(ci["run-name"], "${{ github.event_name == 'pull_request' && "
                         "format('PR #{0} merge {1}', github.event.number, github.sha) || '' }}")
        reuse = ci["jobs"]["reuse"]
        self.assertEqual(reuse["if"], "github.event_name == 'push'")
        self.assertEqual(reuse["runs-on"], "ubuntu-latest")
        self.assertEqual(reuse["permissions"], {"contents": "read", "actions": "read", "pull-requests": "read"})
        checkout = next(step for step in reuse["steps"] if step.get("uses", "").startswith("actions/checkout@"))
        self.assertEqual(checkout["with"]["fetch-depth"], 2)
        self.assertFalse(checkout["with"]["persist-credentials"])
        check = next(step for step in reuse["steps"] if step.get("id") == "check")
        self.assertEqual(check["run"], "python3 Tools/ci_reuse.py")
        self.assertEqual(check["env"]["GH_TOKEN"], "${{ github.token }}")
        self.assertEqual(reuse["outputs"]["verified"], "${{ steps.check.outputs.verified }}")

    def test_three_parallel_jobs_run_unless_reuse_is_explicitly_verified(self):
        jobs = self.workflow("ci.yml")["jobs"]
        stages = {"script-tests": "python", "unit-tests": "test", "release-build": "release"}
        self.assertEqual(set(jobs), set(stages) | {"reuse", "live-text"})
        for name, stage in stages.items():
            with self.subTest(job=name):
                job = jobs[name]
                self.assertEqual(job["runs-on"], "xcode-27")
                self.assertEqual(job["needs"], "reuse")
                # !cancelled() overrides the default success() when reuse was skipped or failed.
                self.assertEqual(job["if"], "${{ !cancelled() && needs.reuse.outputs.verified != 'true' }}")
                commands = [step["run"] for step in job["steps"] if "bash Tools/ci.sh" in step.get("run", "")]
                self.assertEqual(len(commands), 1)
                self.assertRegex(commands[0], rf"bash Tools/ci\.sh {stage} 2>&1 \| tee ")

    def test_swiftpm_jobs_share_one_dependency_cache_restored_before_building(self):
        jobs = self.workflow("ci.yml")["jobs"]
        caches = {}
        for name in ("unit-tests", "release-build", "script-tests"):
            steps = jobs[name]["steps"]
            index = next((i for i, step in enumerate(steps)
                          if step.get("uses", "").startswith("actions/cache@")), None)
            with self.subTest(job=name):
                self.assertIsNotNone(index)
                build = next(i for i, step in enumerate(steps)
                             if "bash Tools/ci.sh" in step.get("run", "") or "xcodebuild -project" in step.get("run", ""))
                self.assertLess(index, build)
                caches[name] = steps[index]["with"]
        self.assertEqual(len({json.dumps(cache, sort_keys=True) for cache in caches.values()}), 1)
        cache = next(iter(caches.values()))
        # swift and xcodebuild both clone dependencies through this shared cache.
        self.assertEqual(cache["path"], "~/Library/Caches/org.swift.swiftpm")
        self.assertIn("hashFiles('Package.resolved'", cache["key"])
        self.assertIn("MKTownEditor.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", cache["key"])
        self.assertNotIn("restore-keys", cache)

    def test_uploaded_log_artifacts_have_a_distinct_name_per_job(self):
        jobs = self.workflow("ci.yml")["jobs"]
        names = []
        for name, job in jobs.items():
            if name == "reuse":
                continue
            upload = next(step for step in job["steps"]
                          if step.get("uses", "").startswith("actions/upload-artifact@"))
            with self.subTest(job=name):
                self.assertEqual(upload["if"], "${{ always() }}")
                self.assertEqual(upload["with"]["name"], f"ci-results-{name}")
            names.append(upload["with"]["name"])
        self.assertEqual(len(names), len(set(names)))

    def test_real_image_recognition_is_required_on_a_separate_runner(self):
        jobs = self.workflow("ci.yml")["jobs"]
        live = jobs["live-text"]
        self.assertNotEqual(live["runs-on"], jobs["unit-tests"]["runs-on"])
        self.assertEqual(live["env"]["MKTOWN_REQUIRE_LIVE_TEXT"], "1")
        self.assertTrue(any("bash Tools/test-live-text.sh" in step.get("run", "") for step in live["steps"]))

    def test_manual_or_unknown_changes_do_not_skip_live_text(self):
        jobs = self.workflow("ci.yml")["jobs"]
        scripts = jobs["script-tests"]
        checkout = next(step for step in scripts["steps"] if step.get("uses", "").startswith("actions/checkout@"))
        self.assertEqual(checkout["with"]["fetch-depth"], 2)
        changes = next(step for step in scripts["steps"] if step.get("id") == "changes")
        self.assertEqual(changes["if"], "github.event_name != 'workflow_dispatch'")
        self.assertEqual(changes["env"]["BASE_SHA"], "${{ github.event.pull_request.base.sha || github.event.before }}")
        self.assertEqual(scripts["outputs"]["skip-live-text"], "${{ steps.changes.outputs.skip-live-text }}")
        live = jobs["live-text"]
        self.assertEqual(set(live["needs"]), {"reuse", "script-tests"})
        self.assertEqual(live["if"], "${{ !cancelled() && needs.reuse.outputs.verified != 'true' && "
                         "needs.script-tests.outputs.skip-live-text != 'true' }}")

    def test_live_text_diff_skips_only_known_unrelated_changes(self):
        steps = self.workflow("ci.yml")["jobs"]["script-tests"]["steps"]
        command = next(step["run"] for step in steps if step.get("id") == "changes")
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        repo = root / "repository"
        repo.mkdir()
        env = {"PATH": os.environ["PATH"], "HOME": str(root), "GIT_CONFIG_NOSYSTEM": "1"}

        def git(*args):
            result = subprocess.run(["git", *args], cwd=repo, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout.strip()

        def commit():
            git("add", "-A")
            git("-c", "user.name=CI", "-c", "user.email=ci@example.com", "commit", "-qm", "test")
            return git("rev-parse", "HEAD")

        def check(base, head, skip=False):
            output = root / "step output"
            output.write_text("")
            result = subprocess.run(["/bin/bash", "-eo", "pipefail", "-c", command],
                                    cwd=repo, capture_output=True, text=True,
                                    env=dict(env, BASE_SHA=base, GITHUB_SHA=head, GITHUB_OUTPUT=str(output)))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(output.read_text(), "skip-live-text=true\n" if skip else "")

        git("init", "-q")
        source = repo / "Sources/MKTownEditor/ImageTextRecognizer.swift"
        source.parent.mkdir(parents=True)
        source.write_text("original")
        base = commit()
        (repo / "README.md").write_text("docs")
        head = commit()
        check(base, head, skip=True)
        check("0" * 40, head)  # The previous push may be outside the shallow checkout.
        for path in (source, repo / "Tests/MKTownEditorTests/ImageTextRecognizerTests.swift",
                     repo / "Tools/test-live-text.sh", repo / "Tools/ci.sh", repo / "Tools/ci_reuse.py",
                     repo / ".github/workflows/ci.yml"):
            with self.subTest(path=path):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("changed")
                base, head = head, commit()
                check(base, head)
        source.rename(repo / "renamed.swift")
        base, head = head, commit()
        check(base, head)
        (repo / "Tools/test-live-text.sh").unlink()
        check(head, commit())


class CIScriptTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.project = self.root / "project with spaces"
        tools = self.project / "Tools"
        tools.mkdir(parents=True)
        self.script = tools / "ci.sh"
        shutil.copy2(Path(__file__).with_name("ci.sh"), self.script)
        self.log = self.root / "calls.log"
        binaries = self.root / "bin"
        binaries.mkdir()
        for name in ("python3", "swift"):
            binary = binaries / name
            binary.write_text(
                '#!/bin/bash\n'
                'printf "%s|%s|%s\\n" "$PWD" "${0##*/}" "$*" >> "$CALL_LOG"\n'
                'if [[ "${0##*/}" == "python3" ]]; then\n'
                '    exit "$PYTHON_STATUS"\n'
                'elif [[ "$1" == "test" ]]; then\n'
                '    exit "$TEST_STATUS"\n'
                'fi\n'
                'exit "$BUILD_STATUS"\n'
            )
            binary.chmod(0o755)
        self.environment = {
            **os.environ,
            "PATH": f"{binaries}:/usr/bin:/bin",
            "CALL_LOG": str(self.log),
            "PYTHON_STATUS": "0",
            "TEST_STATUS": "0",
            "BUILD_STATUS": "0",
        }

    def run_script(self, *stages, pipeline=False):
        if pipeline:
            command = ["/bin/bash", "--noprofile", "--norc", "-e", "-o", "pipefail",
                       "-c", 'bash "$1" 2>&1 | tee "$2"', "ci-test",
                       str(self.script), str(self.root / "ci.log")]
        else:
            command = ["/bin/bash", str(self.script), *stages]
        return subprocess.run(command, cwd=self.root, env=self.environment,
                              capture_output=True, text=True)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_success_runs_all_test_suites_and_release_build_from_project_root(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        prefix = f"{self.project}|"
        self.assertEqual(self.calls(), [
            prefix + "python3|-B -m unittest discover -s Tools -p test_*.py -v",
            prefix + "swift|test --force-resolved-versions",
            prefix + "swift|build --configuration release --force-resolved-versions",
        ])

    def test_each_stage_runs_only_its_own_command(self):
        prefix = f"{self.project}|"
        expected = {
            "python": "python3|-B -m unittest discover -s Tools -p test_*.py -v",
            "test": "swift|test --force-resolved-versions",
            "release": "swift|build --configuration release --force-resolved-versions",
        }
        for stage, call in expected.items():
            with self.subTest(stage=stage):
                self.log.unlink(missing_ok=True)
                result = self.run_script(stage)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.calls(), [prefix + call])

    def test_stage_failure_is_reported_by_the_single_stage_run(self):
        self.environment["BUILD_STATUS"] = "31"
        self.assertEqual(self.run_script("release").returncode, 31)
        self.assertEqual(len(self.calls()), 1)

    def test_unknown_stage_fails_before_running_anything(self):
        result = self.run_script("python", "relase")
        self.assertEqual(result.returncode, 64)
        self.assertIn("Unknown CI stage: relase", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_python_failure_stops_before_swift(self):
        self.environment["PYTHON_STATUS"] = "17"
        self.assertEqual(self.run_script().returncode, 17)
        self.assertEqual(len(self.calls()), 1)

    def test_unit_test_failure_stops_before_release_build(self):
        self.environment["TEST_STATUS"] = "23"
        self.assertEqual(self.run_script().returncode, 23)
        self.assertEqual(len(self.calls()), 2)

    def test_release_build_failure_fails_ci(self):
        self.environment["BUILD_STATUS"] = "31"
        self.assertEqual(self.run_script().returncode, 31)
        self.assertEqual(len(self.calls()), 3)

    def test_log_pipeline_preserves_test_failure(self):
        self.environment["TEST_STATUS"] = "23"
        self.assertEqual(self.run_script(pipeline=True).returncode, 23)
        self.assertTrue((self.root / "ci.log").is_file())

if __name__ == "__main__":
    unittest.main()
