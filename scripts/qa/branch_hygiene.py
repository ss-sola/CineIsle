"""Remove only the remote feature head included in a merged development PR."""
import json
import os
from pathlib import Path
import re
import subprocess


DEVELOPMENT = "dev/master"


def git(*args, check=True):
    return subprocess.run(["git", *args], text=True, stdout=subprocess.PIPE, check=check)


def cleanup(event):
    pr = event["pull_request"]
    head, base = pr["head"], pr["base"]
    branch, sha = head["ref"], head["sha"]
    repo = event["repository"]["id"]
    if (event["action"] != "closed" or pr.get("merged") is not True
            or base["ref"] != DEVELOPMENT or base["repo"]["id"] != repo
            or (head.get("repo") or {}).get("id") != repo
            or not branch.startswith("feature/") or branch.casefold() == "feature/test"):
        return "Not a merged feature branch of this repository. Nothing to do."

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
    if os.environ["GITHUB_EVENT_NAME"] != "pull_request_target":
        raise SystemExit("Expected a pull_request_target event")
    print(cleanup(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text("utf8"))))
