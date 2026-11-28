"""transcript_owners(): the owner is found without listing the parent directory (ACL traverse-only)."""
import glob
import importlib.util
import os
import tempfile
import unittest
from unittest import mock

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("gv", os.path.join(here, "../../addons/gs_game/tools/gs_game_visual_verdict.py"))
gv = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gv)


class Owners(unittest.TestCase):
    def test_empty_glob_still_finds_literal_parent_owner(self):
        with tempfile.TemporaryDirectory() as d:
            with mock.patch.object(glob, "glob", return_value=[]):
                self.assertEqual(gv.transcript_owners([d + "/.claude*/projects"]), [os.stat(d).st_uid])

    def test_literal_root_without_glob(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertIn(os.stat(d).st_uid, gv.transcript_owners([d]))

    def test_sudo_fallback_runs_for_foreign_owner(self):
        calls = []

        def fake_run(cmd, **kw):
            calls.append(cmd)
            return mock.Mock(returncode=0, stdout="/x/p/s.jsonl\t1234\nbody")
        sid = "12345678-1234-1234-1234-123456789abc"
        me = os.getuid()
        fake_pw = lambda uid: mock.Mock(pw_name="me" if uid == me else "other")
        with mock.patch.object(gv, "transcript_owners", return_value=[me + 1]), \
             mock.patch.object(gv.pwd, "getpwuid", side_effect=fake_pw), \
             mock.patch.object(gv.subprocess, "run", side_effect=fake_run), \
             mock.patch.dict(os.environ, {"VISUAL_JUDGE_TRANSCRIPTS": ""}):
            p, uid, text = gv.transcript(sid)
        self.assertEqual((p, uid, text), ("/x/p/s.jsonl", 1234, "body"))
        self.assertEqual(calls[0][:4], ["sudo", "-n", "-u", "other"])


if __name__ == "__main__":
    unittest.main()
