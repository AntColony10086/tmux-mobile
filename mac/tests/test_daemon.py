"""Tests for the tmux-mobile scanner & CLI.

Run with: python3 -m pytest tests/ (from /Users/ant/apple/mac/)
or directly: python3 tests/test_daemon.py
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

# Make scanner/common importable
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import common  # noqa: E402
from common import (  # noqa: E402
    ANCHOR_SIZE,
    compute_committable_lines,
    compute_new_lines,
    int_to_tmux_id,
    strip_trailing_empty,
    tmux_id_to_int,
)


class TestSessionIdConversion(unittest.TestCase):
    def test_roundtrip(self):
        for n in [0, 1, 7, 42, 999]:
            self.assertEqual(tmux_id_to_int(int_to_tmux_id(n)), n)

    def test_invalid(self):
        for bad in ["", "0", "$", "$abc", "abc$0"]:
            with self.assertRaises(ValueError):
                tmux_id_to_int(bad)


class TestStripTrailingEmpty(unittest.TestCase):
    def test_no_trailing(self):
        self.assertEqual(strip_trailing_empty(["a", "b", "c"]), ["a", "b", "c"])

    def test_trailing_empty(self):
        self.assertEqual(strip_trailing_empty(["a", "b", "", "", ""]), ["a", "b"])

    def test_trailing_whitespace(self):
        self.assertEqual(strip_trailing_empty(["a", "  ", "\t"]), ["a"])

    def test_all_empty(self):
        self.assertEqual(strip_trailing_empty(["", "", ""]), [])

    def test_empty_list(self):
        self.assertEqual(strip_trailing_empty([]), [])


class TestComputeNewLines(unittest.TestCase):
    def test_first_capture(self):
        self.assertEqual(
            compute_new_lines(["a", "b", "c"], []),
            ["a", "b", "c"],
        )

    def test_no_new(self):
        self.assertEqual(
            compute_new_lines(["a", "b", "c"], ["a", "b", "c"]),
            [],
        )

    def test_simple_append(self):
        self.assertEqual(
            compute_new_lines(["a", "b", "c", "d", "e"], ["a", "b", "c"]),
            ["d", "e"],
        )

    def test_scrolled_window(self):
        # Previous fits entirely; new ones are appended
        prev = [f"line{i}" for i in range(30)]
        cur = prev + ["new1", "new2"]
        self.assertEqual(compute_new_lines(cur, prev), ["new1", "new2"])

    def test_anchor_match_with_scrollback(self):
        # Older lines scrolled out of the capture window, but anchor still matches
        prev = [f"old{i}" for i in range(40)]
        # current capture starts from somewhere in the middle and continues
        cur = prev[20:] + ["new_a", "new_b"]
        new = compute_new_lines(cur, prev)
        self.assertEqual(new, ["new_a", "new_b"])

    def test_no_anchor_match(self):
        # Pane was cleared or output scrolled past entirely
        prev = ["entirely", "different", "content", "here", "with", "anchor"]
        cur = ["totally", "fresh", "stuff"]
        # Should take all current
        self.assertEqual(compute_new_lines(cur, prev), ["totally", "fresh", "stuff"])

    def test_clear_screen(self):
        prev = [f"line{i}" for i in range(50)]
        cur = ["$ "]  # blank prompt after clear
        self.assertEqual(compute_new_lines(cur, prev), ["$ "])

    def test_empty_current(self):
        prev = ["a", "b", "c"]
        self.assertEqual(compute_new_lines([], prev), [])

    def test_trailing_empty_ignored(self):
        # tmux capture includes trailing blank lines (the cursor space)
        prev = ["a", "b", "c", "", "", ""]
        cur = ["a", "b", "c", "d", "", "", ""]
        self.assertEqual(compute_new_lines(cur, prev), ["d"])

    def test_anchor_size_default(self):
        # Anchor is exactly ANCHOR_SIZE lines
        prev = [f"l{i}" for i in range(ANCHOR_SIZE + 5)]
        cur = prev + ["new"]
        self.assertEqual(compute_new_lines(cur, prev), ["new"])

    def test_tui_redraw_no_new_lines(self):
        # TUI app repaints the visible region every frame; scrollback is stable.
        # Capture is 200 lines, with visible region being the last 30 lines
        # constantly changing (spinner animation).
        scrollback = [f"stable line {i}" for i in range(170)]
        prev_visible = [f"frame_A_{i}" for i in range(30)]
        cur_visible = [f"frame_B_{i}" for i in range(30)]   # different frame
        prev = scrollback + prev_visible
        cur = scrollback + cur_visible
        # Even though 30 lines "changed", they're all in the visible region;
        # nothing was actually emitted (just a repaint). New algorithm should
        # report nothing new because the anchor lives in scrollback.
        self.assertEqual(compute_new_lines(cur, prev), [])

    def test_tui_with_real_new_line(self):
        # Buffer + 1 actual new emitted line, plus a redrawn visible region.
        scrollback = [f"stable {i}" for i in range(170)]
        prev_visible = [f"frame_A_{i}" for i in range(30)]
        cur_visible = [f"frame_B_{i}" for i in range(30)]
        prev = scrollback + prev_visible
        cur = scrollback + cur_visible + ["genuinely new line"]
        self.assertEqual(compute_new_lines(cur, prev), ["genuinely new line"])

    def test_scrolling_into_scrollback(self):
        # New output scrolled the top of previous-visible into scrollback.
        # 200-line buffer; 1 new line emitted → top line of prev moved up.
        prev = [f"line {i}" for i in range(200)]
        cur = [f"line {i}" for i in range(201)]
        self.assertEqual(compute_new_lines(cur, prev), ["line 200"])

    def test_many_new_lines_with_tui(self):
        # Heavy output (50 new lines) plus visible-region redraw.
        scrollback = [f"old {i}" for i in range(170)]
        prev_visible = [f"frame_A_{i}" for i in range(30)]
        cur_visible = [f"frame_B_{i}" for i in range(30)]
        prev = scrollback + prev_visible
        new_emitted = [f"emit {i}" for i in range(50)]
        cur = scrollback + cur_visible + new_emitted
        self.assertEqual(compute_new_lines(cur, prev), new_emitted)


class TestComputeCommittableLines(unittest.TestCase):
    """The 'line settles for 2 scans' algorithm — defends against TUI redraws."""

    def test_first_scan_commits_nothing(self):
        # No previous capture → no line is "stable yet" → nothing commits.
        self.assertEqual(compute_committable_lines(["a", "b", "c"], [], set()), [])

    def test_lines_present_in_both_commit(self):
        prev = ["a", "b", "c"]
        cur = ["a", "b", "c"]
        self.assertEqual(compute_committable_lines(cur, prev, set()), ["a", "b", "c"])

    def test_volatile_line_excluded(self):
        # spinner: "tick 5s" → "tick 6s" — neither appears in both captures.
        prev = ["intro", "tick 5s"]
        cur = ["intro", "tick 6s"]
        self.assertEqual(compute_committable_lines(cur, prev, set()), ["intro"])

    def test_real_new_line_settles_on_second_scan(self):
        # Scan 1: line "new" appears for the first time → not stable yet → skipped.
        # Scan 2: line "new" is still there → committed.
        prev_t1 = ["a", "b"]
        cur_t1 = ["a", "b", "new"]
        result_t1 = compute_committable_lines(cur_t1, prev_t1, set())
        self.assertEqual(result_t1, ["a", "b"])  # "new" not yet stable
        # Now simulate scan 2 with the same "new" line still visible.
        prev_t2 = cur_t1
        cur_t2 = ["a", "b", "new"]
        recent_set = {"a", "b"}  # we just logged these
        result_t2 = compute_committable_lines(cur_t2, prev_t2, recent_set)
        self.assertEqual(result_t2, ["new"])

    def test_recent_log_filters_already_committed(self):
        prev = ["a", "b", "c"]
        cur = ["a", "b", "c", "d"]
        recent_set = {"a", "b", "c"}
        # d is not stable (no prev counterpart), a/b/c are filtered.
        self.assertEqual(compute_committable_lines(cur, prev, recent_set), [])

    def test_empty_lines_skipped(self):
        prev = ["", "  ", "alpha", "beta"]
        cur = ["", "  ", "alpha", "beta"]
        self.assertEqual(compute_committable_lines(cur, prev, set()), ["alpha", "beta"])

    def test_in_batch_dedup(self):
        prev = ["x", "x"]   # `x` is in prev
        cur = ["x", "x", "x"]
        self.assertEqual(compute_committable_lines(cur, prev, set()), ["x"])

    def test_claude_spinner_pattern_filtered(self):
        # Simulated Claude Code TUI: stable conversation rows + changing spinner.
        scrollback = ["> Hello", "Claude: hi there"]
        prev_visible = [
            "✶ Garnishing… (46s · ↑ 1.9k tokens)",
            "  ⏵⏵ bypass permissions",
        ]
        cur_visible = [
            "✶ Garnishing… (52s · ↑ 2.3k tokens)",   # spinner advanced
            "  ⏵⏵ bypass permissions",                # this row stayed
        ]
        prev = scrollback + prev_visible
        cur = scrollback + cur_visible
        result = compute_committable_lines(cur, prev, set())
        # Stable rows (scrollback + the unchanged status row) commit;
        # the spinner row is volatile and is dropped.
        self.assertEqual(result, [
            "> Hello",
            "Claude: hi there",
            "  ⏵⏵ bypass permissions",
        ])

    def test_trailing_empty_lines_ignored(self):
        prev = ["a", "b", "", "", ""]
        cur = ["a", "b", "", "", ""]
        self.assertEqual(compute_committable_lines(cur, prev, set()), ["a", "b"])


class TestLogIO(unittest.TestCase):
    """Use a tmp data dir to avoid contaminating ~/.tmux-mobile/."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="tmux-mobile-test-")
        os.environ["TMUX_MOBILE_DIR"] = self.tmp

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)
        os.environ.pop("TMUX_MOBILE_DIR", None)

    def test_append_and_count(self):
        common.append_log_lines(7, ["alpha", "beta", "gamma"])
        self.assertEqual(common.count_log_lines(7), 3)

    def test_append_with_existing_newlines(self):
        common.append_log_lines(7, ["alpha\n", "beta", "gamma\n"])
        self.assertEqual(common.count_log_lines(7), 3)
        lines, total = common.read_log_lines_since(7, 0)
        self.assertEqual(lines, ["alpha", "beta", "gamma"])
        self.assertEqual(total, 3)

    def test_empty_append_noop(self):
        common.append_log_lines(7, [])
        self.assertEqual(common.count_log_lines(7), 0)

    def test_append_dedups_recent(self):
        # Append the same content twice — dedup should keep just one copy.
        common.append_log_lines(11, ["first", "second", "third"])
        common.append_log_lines(11, ["first", "second", "third"])
        lines, total = common.read_log_lines_since(11, 0)
        self.assertEqual(lines, ["first", "second", "third"])
        self.assertEqual(total, 3)

    def test_append_dedups_internal_duplicates(self):
        # Within a single append, duplicates are also collapsed.
        common.append_log_lines(11, ["x", "x", "y", "x"])
        lines, total = common.read_log_lines_since(11, 0)
        self.assertEqual(lines, ["x", "y"])
        self.assertEqual(total, 2)

    def test_append_drops_empty_lines(self):
        common.append_log_lines(11, ["", "  ", "alpha", "", "beta"])
        lines, total = common.read_log_lines_since(11, 0)
        self.assertEqual(lines, ["alpha", "beta"])
        self.assertEqual(total, 2)

    def test_append_keeps_new_after_seen(self):
        common.append_log_lines(11, ["a", "b", "c"])
        common.append_log_lines(11, ["b", "c", "d"])  # 'd' is new
        lines, total = common.read_log_lines_since(11, 0)
        self.assertEqual(lines, ["a", "b", "c", "d"])
        self.assertEqual(total, 4)

    def test_read_since(self):
        common.append_log_lines(8, ["one", "two", "three", "four"])
        lines, total = common.read_log_lines_since(8, 2)
        self.assertEqual(lines, ["three", "four"])
        self.assertEqual(total, 4)

    def test_read_tail(self):
        common.append_log_lines(9, [f"line{i}" for i in range(10)])
        lines, total, truncated = common.read_log_tail(9, 3)
        self.assertEqual(lines, ["line7", "line8", "line9"])
        self.assertEqual(total, 10)
        self.assertTrue(truncated)

    def test_read_tail_not_truncated(self):
        common.append_log_lines(9, ["a", "b"])
        lines, total, truncated = common.read_log_tail(9, 5)
        self.assertEqual(lines, ["a", "b"])
        self.assertEqual(total, 2)
        self.assertFalse(truncated)

    def test_read_missing_file(self):
        self.assertEqual(common.read_log_lines_since(99, 0), ([], 0))
        self.assertEqual(common.read_log_tail(99, 10), ([], 0, False))

    def test_atomic_write_json(self):
        p = Path(self.tmp) / "x.json"
        common.atomic_write_json(p, {"a": 1, "b": [1, 2, 3]})
        with p.open() as f:
            d = json.load(f)
        self.assertEqual(d, {"a": 1, "b": [1, 2, 3]})


class TestCLI(unittest.TestCase):
    """Smoke test of tmux-mobile CLI via subprocess, using a fake state."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="tmux-mobile-test-")
        os.environ["TMUX_MOBILE_DIR"] = self.tmp
        # Write a fake state
        state = {
            "version": 1,
            "scanned_at": "2026-05-16T10:00:00Z",
            "scanner_pid": 1,
            "scan_interval_seconds": 2,
            "sessions": [
                {
                    "id": 0,
                    "name": "fake",
                    "attached": False,
                    "windows": 1,
                    "status": "idle",
                    "last_change_at": "2026-05-16T09:59:50Z",
                    "preview": ["$"],
                    "log_file": "s0.log",
                    "log_total_lines": 0,
                    "log_size_bytes": 0,
                }
            ],
        }
        common.atomic_write_json(common.state_path(), state)
        common.append_log_lines(0, ["one", "two", "three", "four", "five"])
        self.cli = str(Path(__file__).resolve().parent.parent / "tmux-mobile")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)
        os.environ.pop("TMUX_MOBILE_DIR", None)

    def _run(self, *args) -> tuple[int, dict]:
        env = os.environ.copy()
        env["TMUX_MOBILE_DIR"] = self.tmp
        r = subprocess.run(
            [self.cli] + list(args),
            capture_output=True,
            text=True,
            env=env,
            timeout=5.0,
        )
        out = r.stdout.strip()
        try:
            d = json.loads(out)
        except json.JSONDecodeError:
            d = {"_raw": out, "_stderr": r.stderr}
        return r.returncode, d

    def test_get(self):
        code, data = self._run("get")
        self.assertEqual(code, 0, f"unexpected exit code; stderr: {data}")
        self.assertEqual(data["version"], 1)
        self.assertEqual(len(data["sessions"]), 1)

    def test_history_tail(self):
        code, data = self._run("history", "0", "--tail", "3")
        self.assertEqual(code, 0)
        self.assertEqual(data["lines"], ["three", "four", "five"])
        self.assertEqual(data["total"], 5)
        self.assertTrue(data["truncated"])

    def test_history_since(self):
        code, data = self._run("history", "0", "--since", "2")
        self.assertEqual(code, 0)
        self.assertEqual(data["lines"], ["three", "four", "five"])
        self.assertEqual(data["total"], 5)
        self.assertEqual(data["since"], 5)

    def test_history_since_at_end(self):
        code, data = self._run("history", "0", "--since", "5")
        self.assertEqual(code, 0)
        self.assertEqual(data["lines"], [])
        self.assertEqual(data["total"], 5)

    def test_history_missing_session(self):
        code, data = self._run("history", "42", "--tail", "10")
        self.assertEqual(code, 0)
        self.assertEqual(data["lines"], [])
        self.assertEqual(data["total"], 0)

    def test_send_nonexistent_session(self):
        # Tries to send to tmux session $42, which doesn't exist.
        # Reports the failure as JSON. Exit code stays 0 so Citadel's
        # CommandFailed doesn't swallow the response on the iOS side.
        code, data = self._run("send", "42", "hello")
        self.assertEqual(code, 0)
        self.assertFalse(data["ok"])
        self.assertIn("not found", data["error"])

    def test_kill_nonexistent_session(self):
        code, data = self._run("kill", "9999")
        self.assertEqual(code, 0)
        self.assertFalse(data["ok"])
        self.assertIn("not found", data["error"])

    def test_rename_nonexistent_session(self):
        code, data = self._run("rename", "9999", "newname")
        self.assertEqual(code, 0)
        self.assertFalse(data["ok"])
        self.assertIn("not found", data["error"])

    def test_create_rejects_bad_chars(self):
        code, data = self._run("create", "foo:bar")
        self.assertEqual(code, 0)
        self.assertFalse(data["ok"])

    def test_rename_rejects_empty(self):
        code, data = self._run("rename", "9999", "   ")
        self.assertEqual(code, 0)
        self.assertFalse(data["ok"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
