"""Remove only the remote feature head included in a merged development PR."""
import json
import os
from pathlib import Path
import re
import subprocess


DEVELOPMENT = "dev/master"


def git(*args, check=True):
    return subprocess.run(["git", *args], text=True, stdout=subprocess.PIPE, check=check)


def read_pr(event, trigger, run_ref):
    if run_ref != f"refs/heads/{DEVELOPMENT}":
        raise ValueError("Cleanup must run on dev/master")
    if trigger == "pull_request" and event.get("action") == "closed":
        return event["pull_request"]
    if trigger != "workflow_dispatch":
        raise ValueError("Unexpected cleanup event")

    number = event["inputs"]["pr_number"]
    if not re.fullmatch("[1-9][0-9]*", number):
        raise ValueError("Expected a positive PR number")
    repo = event["repository"]["full_name"]
    pr = json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/pulls/{number}"]))
    if pr["number"] != int(number):
        raise ValueError("Unexpected PR returned by GitHub")
    return pr


def cleanup(event, trigger, run_ref):
    pr = read_pr(event, trigger, run_ref)
    head, base = pr["head"], pr["base"]
    branch, sha = head["ref"], head["sha"]
    repo = event["repository"]["id"]
    if (pr["state"] != "closed" or pr.get("merged") is not True
            or base["ref"] != DEVELOPMENT or base["repo"]["id"] != repo
            or (head.get("repo") or {}).get("id") != repo
            or not branch.startswith("feature/") or branch.casefold() == "feature/test"):
        return "Protected or ineligible branch. Nothing to do."

    ref = f"refs/heads/{branch}"
    git("check-ref-format", ref)
    if not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("Invalid PR head SHA")
    listing = git("ls-remote", "--refs", "origin", ref).stdout.splitlines()
    if not listing:
        return "Remote branch already removed."
    if listing != [f"{sha}\t{ref}"]:
        return "::warning::Remote head changed after the PR. Keeping the branch."

    git("fetch", "--no-tags", "origin", f"refs/heads/{DEVELOPMENT}")
    ancestry = git("merge-base", "--is-ancestor", sha, "FETCH_HEAD", check=False)
    if ancestry.returncode == 1:
        return "::warning::Original head is not contained in dev/master. Keeping the branch."
    ancestry.check_returncode()

    # The server must reject the deletion if another push wins the race.
    git("push", f"--force-with-lease={ref}:{sha}", "origin", f":{ref}")
    return "Deleted the merged remote feature branch."


if __name__ == "__main__":
    payload = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text("utf8"))
    print(cleanup(payload, os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"]))
