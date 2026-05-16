"""Shared utilities for tmux-mobile scanner and CLI."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field, asdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Constants

SCAN_INTERVAL_SECONDS = 2
IDLE_THRESHOLD_SECONDS = 5
GONE_PURGE_SECONDS = 30      # remove a "gone" session from state.json after this many seconds
CAPTURE_LINES = 500          # tmux capture-pane -S -N (N lines of scrollback + visible)
ANCHOR_SIZE = 20             # lines used to align previous and current captures
PREVIEW_LINES = 3            # lines included in state.json per session for list-page preview
LOG_ROTATE_BYTES = 100 * 1024 * 1024   # 100 MB
STATE_VERSION = 1


# ---------------------------------------------------------------------------
# Paths

def data_dir() -> Path:
    """Where state/logs/scripts live. ~/.tmux-mobile by default; override with TMUX_MOBILE_DIR."""
    override = os.environ.get("TMUX_MOBILE_DIR")
    if override:
        return Path(override).expanduser()
    return Path.home() / ".tmux-mobile"


def state_path() -> Path:
    return data_dir() / "state.json"


def log_path(session_id: int) -> Path:
    return data_dir() / f"s{session_id}.log"


def rotated_log_path(session_id: int) -> Path:
    return data_dir() / f"s{session_id}.log.1"


# ---------------------------------------------------------------------------
# Time

def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.") + f"{datetime.now(timezone.utc).microsecond // 1000:03d}Z"


def now_epoch() -> float:
    return datetime.now(timezone.utc).timestamp()


def parse_iso_epoch(s: str | None) -> float:
    """Parse ISO 8601 string back to epoch seconds. Returns 0 on failure."""
    if not s:
        return 0.0
    try:
        # Handle trailing Z
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        return datetime.fromisoformat(s).timestamp()
    except (ValueError, TypeError):
        return 0.0


# ---------------------------------------------------------------------------
# Session ID translation
# tmux uses "$N" format; phone API uses plain integer N.

_SESSION_ID_RE = re.compile(r"^\$(\d+)$")


def tmux_id_to_int(tmux_id: str) -> int:
    """Convert "$0" -> 0. Raises ValueError on malformed input."""
    m = _SESSION_ID_RE.match(tmux_id)
    if not m:
        raise ValueError(f"malformed tmux session id: {tmux_id!r}")
    return int(m.group(1))


def int_to_tmux_id(n: int) -> str:
    """Convert 0 -> "$0"."""
    return f"${n}"


# ---------------------------------------------------------------------------
# Atomic JSON write

def atomic_write_json(path: Path, data: Any) -> None:
    """Write JSON to path atomically by writing to tmpfile in same dir then renaming."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmpname = tempfile.mkstemp(dir=str(path.parent), prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False)
        os.replace(tmpname, path)
    except Exception:
        try:
            os.unlink(tmpname)
        except OSError:
            pass
        raise


def read_state() -> dict:
    """Read state.json. Returns empty skeleton if missing/unreadable."""
    p = state_path()
    if not p.exists():
        return {
            "version": STATE_VERSION,
            "scanned_at": None,
            "scanner_pid": None,
            "scan_interval_seconds": SCAN_INTERVAL_SECONDS,
            "sessions": [],
        }
    try:
        with p.open("r", encoding="utf-8") as f:
            return json.load(f)
    except (json.JSONDecodeError, OSError):
        return {
            "version": STATE_VERSION,
            "scanned_at": None,
            "scanner_pid": None,
            "scan_interval_seconds": SCAN_INTERVAL_SECONDS,
            "sessions": [],
            "error": "state file unreadable",
        }


# ---------------------------------------------------------------------------
# tmux invocation

def run_tmux(args: list[str], check: bool = True, timeout: float = 5.0) -> subprocess.CompletedProcess:
    """Invoke tmux. Captures stdout/stderr. Returns CompletedProcess."""
    return subprocess.run(
        ["tmux"] + args,
        capture_output=True,
        text=True,
        check=check,
        timeout=timeout,
    )


def tmux_server_running() -> bool:
    """Check if any tmux server is reachable."""
    try:
        r = subprocess.run(
            ["tmux", "list-sessions"],
            capture_output=True,
            text=True,
            timeout=2.0,
        )
        return r.returncode == 0
    except (subprocess.TimeoutExpired, FileNotFoundError):
        return False


# ---------------------------------------------------------------------------
# Pane content helpers

def strip_trailing_empty(lines: list[str]) -> list[str]:
    """Trim trailing empty / whitespace-only lines from a list of strings."""
    out = list(lines)
    while out and not out[-1].strip():
        out.pop()
    return out


VISIBLE_REGION_GUESS = 60   # rough upper bound of pane visible-height; we anchor above this


def compute_new_lines(current: list[str], last_capture: list[str]) -> list[str]:
    """Find lines emitted to the pane between `last_capture` and `current`.

    Uses an anchor from the SCROLLBACK portion of last_capture (lines that have
    already scrolled out of the visible region and therefore don't change when a
    TUI app repaints). The visible region itself can change every frame (spinner
    animations, status bar updates) so anchoring on it produces millions of
    false "new line" events.

    Algorithm: anchor in scrollback (above visible) → find in current → return
    everything beyond what was known last time. Short-buffer fallback anchors
    at the tail and accepts TUI false positives (the append-time stability
    filter — see `compute_committable_lines` — catches them downstream).
    """
    current = strip_trailing_empty(current)
    last_capture = strip_trailing_empty(last_capture)

    if not last_capture:
        return current
    if not current:
        return []

    if len(last_capture) < VISIBLE_REGION_GUESS + ANCHOR_SIZE:
        anchor_size = min(ANCHOR_SIZE, len(last_capture))
        anchor = last_capture[-anchor_size:]
        for i in range(len(current) - anchor_size, -1, -1):
            if current[i : i + anchor_size] == anchor:
                return current[i + anchor_size :]
        return current

    anchor_end = len(last_capture) - VISIBLE_REGION_GUESS
    anchor_start = anchor_end - ANCHOR_SIZE
    anchor = last_capture[anchor_start:anchor_end]
    prev_after_anchor = len(last_capture) - anchor_end

    found_at = -1
    for i in range(len(current) - ANCHOR_SIZE, -1, -1):
        if current[i : i + ANCHOR_SIZE] == anchor:
            found_at = i
            break

    if found_at == -1:
        return current

    after_in_current = current[found_at + ANCHOR_SIZE :]
    if prev_after_anchor <= len(after_in_current):
        return after_in_current[prev_after_anchor:]
    return []


def compute_committable_lines(
    current: list[str],
    last_capture: list[str],
    recent_log_set: set[str],
) -> list[str]:
    """Return lines that are safe to commit to the log this scan cycle.

    The "stability" rule: a line is committable only if it appears in BOTH the
    current capture and the previous one (i.e. it stayed put for at least one
    scan interval). This is the core TUI-noise defense:

      • A spinner row like `✶ Garnishing… (46s)` becomes `(52s)` next scan.
        Neither variant appears in both captures → never committed.
      • A status bar that updates every second (`X% · 1.9k tokens`) is volatile
        for the same reason.
      • Real emitted output (a finished line of a Claude response, a shell
        command result, a print() line) lands and stays — it shows up in two
        consecutive captures and gets committed on the second scan, with one
        scan-interval (2s default) of latency.

    Layered with `recent_log_set` so we never re-commit lines already logged.
    Preserves order from `current`. Skips empty lines and dedupes within the
    batch.

    Trade-offs:
      • A line printed and overwritten within a single 2-second window will be
        lost (we never see it twice). Acceptable for AI-agent monitoring.
      • A sustained burst exceeding the capture window (~500 lines per scan)
        loses anything that scrolled past entirely. Same as before.
    """
    current = strip_trailing_empty(current)
    last_capture = strip_trailing_empty(last_capture)
    if not current:
        return []
    previous_set = {ln.rstrip() for ln in last_capture if ln.strip()}

    out: list[str] = []
    seen: set[str] = set()
    for raw in current:
        stripped = raw.rstrip()
        if not stripped:
            continue
        if stripped in seen:
            continue
        if stripped in recent_log_set:
            continue
        if stripped not in previous_set:
            # Line is in current but not previous → volatile (just appeared, may
            # be the cursor row mid-write or a spinner frame). Wait one more
            # scan to see if it sticks.
            continue
        out.append(raw)
        seen.add(stripped)
    return out


# ---------------------------------------------------------------------------
# Log file operations

DEDUP_LOOKBACK_LINES = 200   # how far back in the log to scan when deduping new appends


def append_log_lines(session_id: int, lines: list[str]) -> None:
    """Append lines to ~/.tmux-mobile/s<id>.log, with rotation + content dedup.

    Dedup: if a candidate line is identical to a line in the last
    DEDUP_LOOKBACK_LINES of the log, it's dropped. This filters out TUI redraw
    noise (spinners, status bars, repeated prompt lines) that the diff
    algorithm can't disambiguate on short buffers. Trade-off: a user who
    legitimately runs `echo hello` twice will only see one "hello" in the log.
    For the AI-agent monitoring use case this is acceptable.
    """
    if not lines:
        return
    p = log_path(session_id)
    p.parent.mkdir(parents=True, exist_ok=True)

    # Rotate if log exceeds size cap.
    try:
        if p.exists() and p.stat().st_size > LOG_ROTATE_BYTES:
            rotated = rotated_log_path(session_id)
            if rotated.exists():
                rotated.unlink()
            p.rename(rotated)
    except OSError as e:
        print(f"log rotation failed for s{session_id}: {e}", file=sys.stderr)

    # Dedup against the last N lines of the existing log.
    # Trims TUI redraw noise (spinners, prompts, status bars) plus duplicates
    # inside the candidate batch itself. Trade-off: a user who legitimately
    # runs `echo hello` twice will see one "hello" in the log. Acceptable for
    # the AI-agent monitoring use case.
    if p.exists():
        recent_tail, _, _ = read_log_tail(session_id, DEDUP_LOOKBACK_LINES)
        recent_set = {ln.rstrip() for ln in recent_tail if ln.strip()}
    else:
        recent_set = set()
    filtered: list[str] = []
    for line in lines:
        stripped = line.rstrip()
        if not stripped:
            continue  # drop empty lines from the log
        if stripped in recent_set:
            continue
        filtered.append(line)
        recent_set.add(stripped)  # in-batch dedup too
    lines = filtered

    if not lines:
        return

    with p.open("a", encoding="utf-8") as f:
        for line in lines:
            f.write(line)
            if not line.endswith("\n"):
                f.write("\n")


def count_log_lines(session_id: int) -> int:
    """Count total lines in s<id>.log. Returns 0 if file missing."""
    p = log_path(session_id)
    if not p.exists():
        return 0
    n = 0
    with p.open("rb") as f:
        for _ in f:
            n += 1
    return n


def log_size_bytes(session_id: int) -> int:
    p = log_path(session_id)
    return p.stat().st_size if p.exists() else 0


def read_log_lines_since(session_id: int, since: int) -> tuple[list[str], int]:
    """Read lines from s<id>.log starting at the (since)th line (0-indexed: skip first `since`).
    Returns (lines_after, total_lines_in_file)."""
    p = log_path(session_id)
    if not p.exists():
        return [], 0

    lines: list[str] = []
    total = 0
    with p.open("r", encoding="utf-8", errors="replace") as f:
        for i, line in enumerate(f):
            total += 1
            if i >= since:
                lines.append(line.rstrip("\n"))
    return lines, total


def read_log_tail(session_id: int, tail: int) -> tuple[list[str], int, bool]:
    """Read the last `tail` lines of s<id>.log.
    Returns (lines, total_lines_in_file, truncated_flag)."""
    p = log_path(session_id)
    if not p.exists():
        return [], 0, False

    # Read all then slice — fine for files up to LOG_ROTATE_BYTES (100MB).
    # For typical usage (sessions running hours, not weeks), this is ~tens of MB at most.
    with p.open("r", encoding="utf-8", errors="replace") as f:
        all_lines = [line.rstrip("\n") for line in f]
    total = len(all_lines)
    if total <= tail:
        return all_lines, total, False
    return all_lines[-tail:], total, True


# ---------------------------------------------------------------------------
# Data classes

@dataclass
class SessionInfo:
    id: int                                     # integer (stripped from "$N")
    name: str
    attached: bool
    windows: int
    status: str = "idle"                        # outputting | idle | gone | error
    last_change_at: str = field(default_factory=now_iso)
    preview: list[str] = field(default_factory=list)
    log_file: str = ""
    log_total_lines: int = 0
    log_size_bytes: int = 0
    error: str | None = None

    def to_json(self) -> dict:
        d = asdict(self)
        if d.get("error") is None:
            d.pop("error", None)
        return d
