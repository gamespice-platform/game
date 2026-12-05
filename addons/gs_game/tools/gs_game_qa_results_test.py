#!/usr/bin/env python3
"""The QA results tool reads VISUALQA lines, filters checks, writes the JSON document, exits by verdict and ingests."""
import contextlib
import importlib.util
import io
import json
import os
import tempfile
import unittest

_HERE = os.path.dirname(os.path.abspath(__file__))
_SPEC = importlib.util.spec_from_file_location("qa_results", os.path.join(_HERE, "gs_game_qa_results.py"))
qr = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(qr)


def line(item, clip, rows):
    return "VISUALQA " + json.dumps({"item": item, "clip": clip, "fps": 60, "frames": 120, "checks": rows})


def row(check, ok, skip=False):
    r = {"check": check, "pass": ok, "value": "1", "limit": "0", "note": "n"}
    if skip:
        r["skip"] = True
    return r


class QaResultsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def log(self, *lines):
        path = os.path.join(self.dir.name, "run.log")
        with open(path, "w") as f:
            f.write("noise\n" + "\n".join(lines) + "\nVISUALQA_DONE 2 clips, 0 errors\n")
        return path

    def run_main(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            code = qr.main(list(argv))
        return code, out.getvalue()

    def test_pass_writes_document(self):
        path = self.log(line("good", "turntable", [row("avatar_parts", True), row("foot_slide", True, skip=True)]))
        out = os.path.join(self.dir.name, "r.json")
        code, text = self.run_main(path, "--out", out, "--label", "demo")
        self.assertEqual(code, 0)
        doc = json.load(open(out))
        self.assertEqual(doc["schema"], "gs-qa-checks/1")
        self.assertTrue(doc["pass"])
        self.assertEqual(doc["by_check"]["foot_slide"], {"pass": 0, "fail": 0, "skip": 1})
        self.assertIn("visual QA demo: PASS, 1 clips", text)

    def test_fail_exits_one_and_names_clip(self):
        path = self.log(line("disc", "turntable", [row("avatar_parts", False)]), line("disc", "wave", [row("smooth_pop", True)]))
        code, text = self.run_main(path)
        self.assertEqual(code, 1)
        self.assertIn("FAIL disc/turntable: avatar_parts", text)

    def test_checks_filter_drops_other_rows(self):
        path = self.log(line("good", "wave", [row("framing", False), row("smooth_pop", True)]))
        self.assertEqual(self.run_main(path)[0], 1)
        self.assertEqual(self.run_main(path, "--checks", "smooth_,avatar_")[0], 0)

    def test_skipped_clip_fails(self):
        path = self.log("VISUALQA " + json.dumps({"item": "x", "clip": "idle", "status": "skip", "why": "no clip"}))
        code, text = self.run_main(path)
        self.assertEqual(code, 1)
        self.assertIn("SKIP x/idle: no clip", text)

    def test_no_lines_is_usage(self):
        self.assertEqual(self.run_main(self.log())[0], 2)
        self.assertEqual(self.run_main(os.path.join(self.dir.name, "missing.log"))[0], 2)

    def test_ingest_sends_note_on_stdin(self):
        got = os.path.join(self.dir.name, "note.txt")
        os.environ["GS_QA_NIGHTLY"] = "sh -c 'echo \"$@\" > %s.args; cat > %s' x" % (got, got)
        self.addCleanup(os.environ.pop, "GS_QA_NIGHTLY")
        path = self.log(line("good", "wave", [row("smooth_pop", True)]))
        self.assertEqual(self.run_main(path, "--ingest", "fc-test-scenes-all-1")[0], 0)
        self.assertIn("note fc-test-scenes-all-1 --by visual-qa", open(got + ".args").read())
        self.assertIn("PASS, 1 clips", open(got).read())

    def test_failed_ingest_exits_three(self):
        os.environ["GS_QA_NIGHTLY"] = "false"
        self.addCleanup(os.environ.pop, "GS_QA_NIGHTLY")
        path = self.log(line("good", "wave", [row("smooth_pop", True)]))
        self.assertEqual(self.run_main(path, "--ingest", "k")[0], 3)


if __name__ == "__main__":
    unittest.main()
