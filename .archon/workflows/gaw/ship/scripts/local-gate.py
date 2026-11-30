"""Run the repository's local checks at the checkout's HEAD and report one JSON verdict.

A failed check is a verdict (passed: false), not a crash. The script exits
non-zero only when the gate itself cannot run.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / ".shared"))
from tools import find_modern_bash  # noqa: E402

LEGACY = "tests/ansible_collections/legacy_collection"
NATIVE = "tests/ansible_collections/native_collection"

# (name, command, working directory relative to the repository root)
CHECKS = [
    ("uv-sync-legacy", ["uv", "sync", "--locked", "--dev"], LEGACY),
    ("uv-sync-native", ["uv", "sync", "--locked", "--dev"], NATIVE),
    ("pre-commit", ["pre-commit", "run", "-a"], "."),
    ("test-discover", ["tests/discover/test_discover.sh"], "."),
    ("test-lock", ["tests/lock/test_lock.sh"], "."),
]


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout


def tree_changes() -> str:
    """Return porcelain status of tracked and untracked, non-ignored files."""
    return git("status", "--porcelain", "--untracked-files=all")


def restore_tree() -> None:
    git("checkout", "--", ".")
    git("clean", "-fd")


def pr_head(pr_url: str) -> str:
    result = subprocess.run(
        ["gh", "pr", "view", pr_url, "--json", "headRefOid", "--jq", ".headRefOid"],
        capture_output=True, text=True,
    )
    return result.stdout.strip() if result.returncode == 0 else ""


def run_check(name: str, command: list[str], cwd: Path, env: dict, log_dir: Path) -> list[str]:
    """Run one check, log it, undo any file it changed; return the failures it caused."""
    log = log_dir / f"{name}.log"
    with log.open("w") as handle:
        result = subprocess.run(command, cwd=cwd, env=env, stdout=handle, stderr=subprocess.STDOUT)
    failures = [name] if result.returncode != 0 else []
    print(f"{name}: exit {result.returncode}", file=sys.stderr)

    changes = tree_changes()
    if changes:
        (log_dir / f"{name}.diff").write_text(changes + "\n" + git("diff"))
        restore_tree()
        failures.append(f"{name} modified files")
    return failures


def main() -> int:
    root = Path(git("rev-parse", "--show-toplevel").strip())
    os.chdir(root)
    log_dir = Path(os.environ["ARTIFACTS_DIR"]) / "local-gate"
    log_dir.mkdir(parents=True, exist_ok=True)
    head = git("rev-parse", "HEAD").strip()

    def verdict(failed: list[str], summary: str) -> int:
        print(json.dumps({"passed": not failed, "head": head, "failed": failed, "summary": summary}))
        return 0

    if tree_changes():
        # Uncommitted work is not on the PR; checking or restoring it would be wrong.
        return verdict(["clean-tree"], "The checkout has uncommitted changes; no check ran.")

    pr_url = os.environ.get("INPUTS_PR_URL", "").strip()
    if pr_url and pr_head(pr_url) != head:
        return verdict(["pr-head"], f"HEAD {head} is not the head of {pr_url}; no check ran.")

    bash = find_modern_bash()
    if bash is None:
        print("local-gate cannot run: no bash 4 or later found", file=sys.stderr)
        return 1
    env = dict(os.environ)
    env["PATH"] = f"{bash.parent}{os.pathsep}{env.get('PATH', '')}"
    env["PYTHON"] = str(root / LEGACY / ".venv/bin/python")

    failed: list[str] = []
    for name, command, cwd in CHECKS:
        failed += run_check(name, command, root / cwd, env, log_dir)

    if failed:
        summary = f"Local checks failed at {head}: {', '.join(failed)}. Logs: {log_dir}"
    else:
        summary = f"All local checks passed at {head}."
    return verdict(failed, summary)


if __name__ == "__main__":
    sys.exit(main())
