"""On a main push, reuse only a successful CI run for the same PR merge tree."""

import json
import os
from pathlib import Path
import re
import subprocess


# Run the new workflow on main and populate caches that other PRs can restore.
ALWAYS_CHECK = (
    ".github/workflows/ci.yml", "Tools/ci.sh", "Tools/ci_reuse.py", "Tools/test-live-text.sh",
    "Package.resolved", "MKTownEditor.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
)


def github(path):
    endpoint = f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"
    return json.loads(subprocess.check_output(["gh", "api", endpoint], timeout=20))


def verified_run(push, api):
    """Return the matching run ID, or None when the push needs its own checks."""
    if push["ref"] != "refs/heads/main" or push["forced"] or push["deleted"]:
        return None

    fields = subprocess.check_output(
        ["git", "show", "-s", "--format=%H %T %P", "HEAD"], text=True
    ).split()
    if len(fields) not in (3, 4):
        return None
    merge, tree, base, *second_parent = fields
    if push["after"] != merge or push["before"] != base:
        return None  # A batch push can introduce other, untested changes.
    if subprocess.run(["git", "diff", "--quiet", "--no-renames", base, merge, "--", *ALWAYS_CHECK]).returncode:
        return None

    # A local merge or a commit message mentioning a PR is not evidence of a merged PR.
    pulls = [pr for pr in api(f"commits/{merge}/pulls")
             if pr["merged_at"] and pr["merge_commit_sha"] == merge and pr["base"]["ref"] == "main"]
    if len(pulls) != 1:
        return None
    pr = pulls[0]
    # A squash merge has only one parent. GitHub still records the original PR tip.
    head = pr["head"]["sha"]
    if not re.fullmatch(r"[0-9a-f]{40}", head) or (second_parent and second_parent != [head]):
        return None

    # head_sha identifies the PR tip. ci.yml records the actual checkout SHA in run-name.
    runs = api(f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}&status=success")
    for run in runs["workflow_runs"]:
        if (run["event"] != "pull_request" or run["head_sha"] != head
                or run["path"] != ".github/workflows/ci.yml" or run["conclusion"] != "success"
                or run["status"] != "completed" or run["updated_at"] > pr["merged_at"]):
            continue
        match = re.fullmatch(r"PR #(\d+) merge ([0-9a-f]{40})", run["display_title"])
        if not match or int(match[1]) != pr["number"]:
            continue
        tested = api(f"git/commits/{match[2]}")
        if (tested["sha"] == match[2] and tested["tree"]["sha"] == tree
                and [parent["sha"] for parent in tested["parents"]] == [base, head]):
            return run["id"]
    return None


def main():
    try:
        push = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
        run_id = verified_run(push, github)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError) as error:
        print(f"::warning::Cannot verify PR checks ({type(error).__name__}). Running CI.")
        return
    if run_id:
        print(f"Reusing successful PR checks from run {run_id} for this merge tree.")
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            print("verified=true", file=output)
    else:
        print("No matching verified merge. Running CI.")


if __name__ == "__main__":
    main()
