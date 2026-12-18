#!/usr/bin/env python3
"""gs_game_soak_curve: a flat run passes, a climbing one fails, a short one proves nothing."""
import importlib.util
import os
import unittest

_HERE = os.path.dirname(os.path.abspath(__file__))
_SPEC = importlib.util.spec_from_file_location("soak_curve", os.path.join(_HERE, "gs_game_soak_curve.py"))
soak = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(soak)


def _log(p50s):
    lines = []
    for i, v in enumerate(p50s):
        lines.append("SIM_HOST_TICK ms | p50 %.2f p95 %.2f max 20.0 over 0/330" % (v, v * 1.5))
        lines.append("SOAK_SAMPLE memory_mb=%d shot_ring=%d" % (100 + i, i * 10))
    return lines


def _run(p50s, **kw):
    rows = soak.bucket(soak.parse(_log(p50s)), 6)
    return soak.verdict(rows, 2, kw.get("g", 1.25), kw.get("ms", 1.0))[0], rows


class Curve(unittest.TestCase):
    def test_flat(self):
        self.assertEqual(_run([6.0] * 120)[0], 0)

    def test_grows(self):
        self.assertEqual(_run([6.0 + i * 0.1 for i in range(120)])[0], 1)

    def test_short(self):
        self.assertEqual(_run([6.0] * 30)[0], 2)

    def test_samples_follow_the_window(self):
        rows = _run([6.0] * 12)[1]
        self.assertEqual(rows[0]["shot_ring"], 50)


if __name__ == "__main__":
    unittest.main()
