"""Tool lookups shared by the gaw pack's scripts."""

import os
import shutil
import subprocess
from pathlib import Path

# Homebrew and MacPorts locations, for macOS where /bin/bash is 3.2.
EXTRA_BASH_DIRS = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]

# Tools the local checks call, besides bash.
REQUIRED_TOOLS = ["git", "gh", "jq", "curl", "uv", "pre-commit"]


def bash_major(bash: Path) -> int:
    """Return the major version of a bash binary, or 0 when it cannot be run."""
    try:
        result = subprocess.run(
            [str(bash), "-c", "echo ${BASH_VERSINFO[0]}"],
            capture_output=True, text=True, timeout=10, check=True,
        )
        return int(result.stdout.strip())
    except (OSError, subprocess.SubprocessError, ValueError):
        return 0


def find_modern_bash() -> Path | None:
    """Return the first bash 4+ on PATH or in a known install directory."""
    dirs = os.environ.get("PATH", "").split(os.pathsep) + EXTRA_BASH_DIRS
    for directory in dirs:
        candidate = Path(directory) / "bash"
        if candidate.is_file() and os.access(candidate, os.X_OK) and bash_major(candidate) >= 4:
            return candidate
    return None


def missing_tools() -> list[str]:
    """Return the required tools that are not on PATH."""
    return [tool for tool in REQUIRED_TOOLS if shutil.which(tool) is None]
