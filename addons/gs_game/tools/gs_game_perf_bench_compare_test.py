#!/usr/bin/env python3
"""A reference profile with Fatal Contact's legacy system prefix lines up with a run that has the FC one."""
import contextlib
import importlib.util
import io
import json
import os
import tempfile
import unittest

_HERE = os.path.dirname(os.path.abspath(__file__))
_SPEC = importlib.util.spec_from_file_location("perf_compare", os.path.join(_HERE, "gs_game_perf_bench_compare.py"))
compare = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(compare)


def _report(prefix):
    return {"frames": 10, "phases": {"physics": 50.0},
            "systems": [{"system": prefix + "physics", "ms": 20.0, "calls": 20},
                        {"system": prefix + "bot_brain", "ms": 8.0, "calls": 20}]}


class RenamedPrefix(unittest.TestCase):
    def _load(self, prefix):
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "r.json")
            with open(path, "w") as f:
                json.dump(_report(prefix), f)
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                rows = compare.load(path)[3]
        return rows, err.getvalue()

    def test_fc_prefix_is_read_as_is(self):
        rows, err = self._load("fc.")
        self.assertIn("fc.bot_brain", rows)
        self.assertIn("engine.physics_outside_game", rows)
        self.assertEqual(err, "")

    def test_legacy_prefix_is_read_as_fc_with_a_warning(self):
        legacy = next(iter(compare.RENAMED_PREFIXES))
        rows, err = self._load(legacy)
        self.assertIn("fc.bot_brain", rows)
        self.assertIn("fc.physics", rows)
        self.assertFalse(any(k.startswith(legacy) for k in rows))
        self.assertAlmostEqual(rows["engine.physics_outside_game"]["ms"], 3.0)
        self.assertIn("WRN", err)
        self.assertIn(repr(legacy), err)

    def test_another_game_keeps_its_prefix(self):
        rows, err = self._load("zz.")
        self.assertIn("zz.bot_brain", rows)
        self.assertEqual(err, "")


class CutReport(unittest.TestCase):
    def test_stderr_inside_the_report_line_is_rejoined(self):
        whole = json.dumps(_report("fc."))
        cut = len(whole) // 2
        log = "PERF_BENCH_REPORT " + whole[:cut] + "\nERROR: Texture leaked\n   at: ~Utilities\n" + whole[cut:] + "\n"
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "r.log")
            with open(path, "w") as f:
                f.write(log)
            rows = compare.load(path)[3]
        self.assertIn("fc.bot_brain", rows)

    def test_stderr_spliced_without_a_newline_is_dropped(self):
        # The exit-time PagedAllocator ERROR is written into the sidecar line with no newline before it;
        # its `at:` line and the rest of the JSON follow on their own lines (staging02 release logs, 2026-12-02).
        whole = json.dumps(_report("fc."))
        side = json.dumps({"nodes_added": 100, "nodes_added_per_tick": 1.0, "movers": 9, "window": [11.0, 52.0, 648.0]})
        cut = side.index("52.0")
        log = ("PERF_BENCH_REPORT " + whole + "\n"
               "PERF_BENCH_SIDECAR " + side[:cut] + "ERROR: Pages in use exist at exit in PagedAllocator: 25Versatile\n"
               "   at: ~PagedAllocator (./core/templates/paged_allocator.h:170)\n" + side[cut:] + "\n")
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "r.log")
            with open(path, "w") as f:
                f.write(log)
            got = compare.load(path)
        self.assertIn("fc.bot_brain", got[3])
        self.assertEqual(got[2]["nodes_added"], 100)
        self.assertEqual(got[2]["movers"], 9)

    def test_strip_spliced_stderr_keeps_a_clean_line(self):
        self.assertEqual(compare.strip_spliced_stderr('{"a":1}'), '{"a":1}')
        self.assertEqual(compare.strip_spliced_stderr('{"a":[1,WARNING: x'), '{"a":[1,')


def _log(d, load1, cores, binary="release"):
    rec = {"box": "staging02", "binary": binary,
           "before": {"load1": load1, "cores": cores, "godot_procs": 1, "heavy_procs": 0, "gpu_util": 5},
           "after": {"load1": load1, "cores": cores, "godot_procs": 1, "heavy_procs": 0, "gpu_util": 5}}
    path = os.path.join(d, "r%s.log" % load1)
    with open(path, "w") as f:
        f.write("PERF_BENCH_REPORT " + json.dumps(_report("fc.")) + "\n")
        f.write("PERF_BENCH_SIDECAR " + json.dumps({"nodes_added": 100, "nodes_added_per_tick": 1.0, "movers": 9}) + "\n")
        f.write("PERF_BENCH_LOAD " + json.dumps(rec) + "\n")
    return path


class BoxLoad(unittest.TestCase):
    def test_noisy_and_skew(self):
        with tempfile.TemporaryDirectory() as d:
            quiet, busy = _log(d, 0.5, 8), _log(d, 6.0, 8, "editor")
            self.assertTrue(compare.load_stats(compare.load(busy)[2]["load"])[3])
            self.assertFalse(compare.load_stats(compare.load(quiet)[2]["load"])[3])
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                compare.ab(["A=" + quiet, "B=" + busy], 5)
            self.assertIn("LOAD SKEW", out.getvalue())
            self.assertIn("BINARY DIFFERS", out.getvalue())
            self.assertIn("NOISY", out.getvalue())

    def test_unknown_and_missing(self):
        self.assertEqual(compare.load_stats(None)[0], None)
        self.assertIn("unknown", compare.load_stats({"box": "x", "before": "unknown", "after": "unknown"})[2])


if __name__ == "__main__":
    unittest.main()
