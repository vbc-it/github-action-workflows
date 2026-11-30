"""Join the delivery result and the local gate into the run's verdict."""

import json
import os
import sys


def binding(name: str):
    """Read an INPUTS_* binding; JSON when it parses, else the raw text; None when absent."""
    raw = os.environ.get(f"INPUTS_{name}", "")
    if raw in ("", "null"):
        return None
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        return raw


def main() -> int:
    delivered = binding("DELIVERED") is True
    ship_summary = binding("SHIP_SUMMARY") or ""
    pr_url = binding("PR_URL") or ""
    gate = binding("GATE")

    if not delivered:
        summary = f"No ready pull request was delivered, so the local checks did not run. {ship_summary}"
        verified = False
    elif not isinstance(gate, dict):
        summary = f"Delivered {pr_url}, but the local gate produced no verdict."
        verified = False
    else:
        verified = gate.get("passed") is True
        state = "verified" if verified else "NOT verified"
        summary = f"Delivered {pr_url}, {state} locally: {gate.get('summary', '')}"

    print(json.dumps({"verified": verified, "delivered": delivered, "summary": summary.strip()}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
