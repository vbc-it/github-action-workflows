"""Fail before any model spend when a tool the local checks need is missing."""

import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / ".shared"))
from tools import find_modern_bash, missing_tools  # noqa: E402


def main() -> int:
    problems = [f"{tool} is not on PATH" for tool in missing_tools()]
    if find_modern_bash() is None:
        problems.append("no bash 4 or later found on PATH or in /opt/homebrew/bin, /usr/local/bin, /opt/local/bin")
    if "gh is not on PATH" not in problems:
        auth = subprocess.run(["gh", "auth", "status"], capture_output=True, text=True)
        if auth.returncode != 0:
            problems.append("gh is not authenticated; run `gh auth login`")

    if problems:
        print("preflight failed:", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1
    print("preflight passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
