#!/usr/bin/env python3
"""tmux-mobile scanner daemon.

Polls all tmux sessions every SCAN_INTERVAL_SECONDS, diffs each pane's capture
against the previous scan, appends new lines to per-session log files, and
atomically rewrites state.json.

Run via launchd (com.user.tmux-mobile.scanner.plist). KeepAlive=true means
launchd will restart this on crash.
"""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

# Allow imports from the script's own directory regardless of CWD.
sys.path.insert(0, str(Path(__file__).resolve().parent))

from common import (  # noqa: E402
    CAPTURE_LINES,
    DEDUP_LOOKBACK_LINES,
    GONE_PURGE_SECONDS,
    IDLE_THRESHOLD_SECONDS,
    PREVIEW_LINES,
    SCAN_INTERVAL_SECONDS,
    STATE_VERSION,
    SessionInfo,
    append_log_lines,
    atomic_write_json,
    compute_committable_lines,
    count_log_lines,
    data_dir,
    int_to_tmux_id,
    log_path,
    log_size_bytes,
    now_epoch,
    now_iso,
    parse_iso_epoch,
    read_log_tail,
    read_state,
    rotated_log_path,
    run_tmux,
    state_path,
    strip_trailing_empty,
    tmux_id_to_int,
    tmux_server_running,
)


# ---------------------------------------------------------------------------
# In-memory per-session scratch state (not persisted to state.json)
# Keyed by integer session id. Holds the previous capture so we can diff.

_last_captures: dict[int, list[str]] = {}


def tmux_list_sessions() -> list[SessionInfo]:
    """Return a list of currently alive sessions as SessionInfo (no scan-derived fields yet)."""
    if not tmux_server_running():
        return []
    try:
        r = run_tmux(
            [
                "list-sessions",
                "-F",
                "#{session_id}|#{session_name}|#{session_attached}|#{session_windows}",
            ],
            check=True,
            timeout=3.0,
        )
    except subprocess.CalledProcessError:
        return []
    except subprocess.TimeoutExpired:
        print("tmux list-sessions timed out", file=sys.stderr)
        return []

    out: list[SessionInfo] = []
    for line in r.stdout.splitlines():
        parts = line.split("|", 3)
        if len(parts) != 4:
            continue
        tmux_id, name, attached, windows = parts
        try:
            sid = tmux_id_to_int(tmux_id)
        except ValueError:
            continue
        out.append(
            SessionInfo(
                id=sid,
                name=name,
                attached=(attached == "1"),
                windows=int(windows) if windows.isdigit() else 0,
            )
        )
    return out


def tmux_capture_lines(session_id: int, lines: int = CAPTURE_LINES) -> list[str]:
    """Run `tmux capture-pane -p -t '$N' -S -<lines>` and return the lines.

    Captures the ACTIVE pane of the session (whatever the user has focused).
    Plain text — tmux strips ANSI by default unless -e is passed.
    """
    target = int_to_tmux_id(session_id)
    try:
        r = run_tmux(
            ["capture-pane", "-p", "-t", target, "-S", f"-{lines}"],
            check=False,
            timeout=3.0,
        )
    except subprocess.TimeoutExpired:
        return []
    if r.returncode != 0:
        return []
    # splitlines() drops the trailing newline, which is what we want.
    return r.stdout.splitlines()


def scan_once(prev_state: dict) -> dict:
    """One scan cycle. Returns the new state dict that gets written to disk."""
    sessions = tmux_list_sessions()
    prev_by_id: dict[int, dict] = {s["id"]: s for s in prev_state.get("sessions", [])}
    alive_ids: set[int] = set()
    new_sessions: list[dict] = []
    now_e = now_epoch()

    for sess in sessions:
        alive_ids.add(sess.id)
        capture = tmux_capture_lines(sess.id, CAPTURE_LINES)

        if not capture and sess.id not in _last_captures:
            # Session exists but capture failed — mark error this cycle.
            sess.status = "error"
            sess.error = "capture-pane returned empty"
            sess.preview = []
            sess.log_file = log_path(sess.id).name
            sess.log_total_lines = count_log_lines(sess.id)
            sess.log_size_bytes = log_size_bytes(sess.id)
            new_sessions.append(sess.to_json())
            continue

        last_capture = _last_captures.get(sess.id, [])
        try:
            recent_tail, _, _ = read_log_tail(sess.id, DEDUP_LOOKBACK_LINES)
            recent_set = {ln.rstrip() for ln in recent_tail if ln.strip()}
            new_lines = compute_committable_lines(capture, last_capture, recent_set)
        except Exception as e:
            print(f"diff error for s{sess.id}: {e}", file=sys.stderr)
            new_lines = []

        if new_lines:
            try:
                append_log_lines(sess.id, new_lines)
            except OSError as e:
                print(f"append failed for s{sess.id}: {e}", file=sys.stderr)

        # Preserve previous timestamp; only refresh on actual change.
        prev_entry = prev_by_id.get(sess.id)
        prev_last_change_at = prev_entry["last_change_at"] if prev_entry else now_iso()
        prev_status = prev_entry["status"] if prev_entry else "idle"

        if new_lines:
            sess.last_change_at = now_iso()
            sess.status = "outputting"
        else:
            sess.last_change_at = prev_last_change_at
            # Resolve transition: outputting -> idle after IDLE_THRESHOLD_SECONDS
            age = now_e - parse_iso_epoch(sess.last_change_at)
            if prev_status == "outputting" and age <= IDLE_THRESHOLD_SECONDS:
                sess.status = "outputting"  # still in hysteresis window
            else:
                sess.status = "idle"

        _last_captures[sess.id] = capture

        # Preview = last few non-empty lines of capture
        non_empty = strip_trailing_empty(capture)
        sess.preview = non_empty[-PREVIEW_LINES:] if non_empty else []
        sess.log_file = log_path(sess.id).name
        sess.log_total_lines = count_log_lines(sess.id)
        sess.log_size_bytes = log_size_bytes(sess.id)

        new_sessions.append(sess.to_json())

    # Handle sessions that disappeared since last scan.
    # First mark as "gone", then auto-purge from state.json after
    # GONE_PURGE_SECONDS so the iOS list doesn't accumulate ghosts that
    # the user can no longer act on.
    for sid, prev_sess in prev_by_id.items():
        if sid in alive_ids:
            continue
        prev_sess = dict(prev_sess)
        prev_status = prev_sess.get("status")
        prev_sess["status"] = "gone"
        # Stamp the gone timestamp once, then leave it alone.
        if "gone_at" not in prev_sess or prev_status != "gone":
            prev_sess["gone_at"] = now_iso()
        gone_age = now_e - parse_iso_epoch(prev_sess.get("gone_at"))
        if gone_age >= GONE_PURGE_SECONDS:
            # Purge: drop from state, delete log files, free scratch state.
            for p in (log_path(sid), rotated_log_path(sid)):
                try:
                    if p.exists():
                        p.unlink()
                except OSError as e:
                    print(f"failed to delete {p}: {e}", file=sys.stderr)
            _last_captures.pop(sid, None)
            continue
        prev_sess["log_total_lines"] = count_log_lines(sid)
        prev_sess["log_size_bytes"] = log_size_bytes(sid)
        new_sessions.append(prev_sess)
        _last_captures.pop(sid, None)

    return {
        "version": STATE_VERSION,
        "scanned_at": now_iso(),
        "scanner_pid": os.getpid(),
        "scan_interval_seconds": SCAN_INTERVAL_SECONDS,
        "sessions": new_sessions,
    }


_stop_requested = False


def _on_signal(signum, _frame):  # noqa: ARG001
    global _stop_requested
    _stop_requested = True


def main():
    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)

    data_dir().mkdir(parents=True, exist_ok=True)
    print(f"tmux-mobile scanner starting (pid {os.getpid()}, data_dir={data_dir()})", flush=True)

    state = read_state()

    while not _stop_requested:
        cycle_start = time.monotonic()
        try:
            state = scan_once(state)
            atomic_write_json(state_path(), state)
        except Exception as e:
            print(f"scan error: {type(e).__name__}: {e}", file=sys.stderr, flush=True)

        elapsed = time.monotonic() - cycle_start
        sleep_for = max(0.0, SCAN_INTERVAL_SECONDS - elapsed)
        # Sleep in small chunks so we react to signals quickly.
        end_at = time.monotonic() + sleep_for
        while time.monotonic() < end_at and not _stop_requested:
            time.sleep(min(0.2, end_at - time.monotonic()))

    print("tmux-mobile scanner stopping", flush=True)


if __name__ == "__main__":
    main()
