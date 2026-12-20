#!/usr/bin/env python3
"""A stand-in for `claude -p` in the visual judge self-test (VISUAL_JUDGE_CLAUDE="python3 stub_judge.py").

Runs in the pack dir like the real judge: Reads every image, Writes verdict.json, prints stream-json on stdout and
writes the session's transcript under $VISUAL_JUDGE_TRANSCRIPTS/<project>/<session>.jsonl, the way Claude does.
STUB_MODE: clean (default), defect (one minor defect when the pack path contains $STUB_DEFECT, else clean),
edit (Edits verdict.json after the Write, as a judge with the Edit tool did), errwrite (a second Write that the tool refused), skipread (never Reads the first image), badwrite (the transcript records other content than the file),
badtypes (defects is a string), hang (sleeps forever), notranscript (writes no transcript).
"""
import hashlib
import json
import os
import sys
import time
import uuid

mode = os.environ.get("STUB_MODE", "clean")
if os.environ.get("STUB_ARGV_LOG"):
    with open(os.environ["STUB_ARGV_LOG"], "a") as f:
        f.write(" ".join(sys.argv[1:]) + "\n")
if mode == "hang" and os.environ.get("STUB_HANG", "") in os.getcwd():  # STUB_HANG=/pistol/fire hangs one clip only
    time.sleep(3600)
cwd = os.getcwd()
sid = str(uuid.uuid4())
imgs = sorted(f for f in os.listdir(cwd) if f.endswith((".jpg", ".png")))
defect = mode == "defect" and os.environ.get("STUB_DEFECT", "") in cwd
frames = [{"file": f, "camera": "all", "findings": "hands stay on the grip, the magazine seats, nothing pops"} for f in imgs]
verdict = {"looked_at": imgs, "frames": frames, "categories_clean": {}, "production_ready": not defect,
           "justification": "Every category was checked frame by frame across all three cameras for this clip."}
verdict["defects"] = [{"id": "D1", "category": "hands", "severity": "minor", "camera": "first person", "frames": ["still_02"],
                       "what": "the left hand floats a few pixels off the handguard", "fix_hint": "move the IK target", "nightly": ""}] if defect else []
if mode == "badtypes":
    verdict["defects"] = "none"
content = json.dumps(verdict, indent=2)
entries = [{"type": "tool_use", "name": "Read", "input": {"file_path": os.path.join(cwd, f)}} for f in imgs[(1 if mode == "skipread" else 0):]]
entries.append({"type": "tool_use", "id": "w1", "name": "Write", "input": {"file_path": os.path.join(cwd, "verdict.json"),
                                                               "content": content + (" " if mode == "badwrite" else "")}})
if mode == "errwrite":  # a second Write the tool refused: the file stays what the first one wrote
    entries.append({"type": "tool_use", "id": "w2", "name": "Write", "input": {"file_path": os.path.join(cwd, "verdict.json"), "content": content + "{}"}})
if mode == "edit":  # the judge patches its own file: a changed category, as the real one did
    entries.append({"type": "tool_use", "id": "e1", "name": "Edit", "input": {"file_path": os.path.join(cwd, "verdict.json"),
                                                                              "old_string": "hands", "new_string": "grip"}})
with open(os.path.join(cwd, "verdict.json"), "w") as f:
    f.write(content.replace("Every category", "Every   category") if mode == "edit" else content)
lines = [{"type": "system", "subtype": "init", "session_id": sid, "cwd": cwd}]
lines += [{"type": "assistant", "session_id": sid, "message": {"content": [e]}} for e in entries]
if mode == "errwrite":
    lines.append({"type": "user", "session_id": sid, "message": {"content": [{"type": "tool_result", "tool_use_id": "w2", "is_error": True, "content": "File has not been read yet"}]}})
lines.append({"type": "result", "session_id": sid, "result": "done"})
for l in lines:
    print(json.dumps(l))
root = os.environ.get("VISUAL_JUDGE_TRANSCRIPTS", "").split(":")[0]
if root and mode != "notranscript":
    proj = os.path.join(root, cwd.replace("/", "-"))
    os.makedirs(proj, exist_ok=True)
    with open(os.path.join(proj, sid + ".jsonl"), "w") as f:
        for e in entries:
            f.write(json.dumps({"type": "assistant", "cwd": cwd, "sessionId": sid, "message": {"content": [e]}}) + "\n")
        if mode == "errwrite":
            f.write(json.dumps({"type": "user", "cwd": cwd, "sessionId": sid, "message": {"content": [{"type": "tool_result", "tool_use_id": "w2", "is_error": True, "content": "refused"}]}}) + "\n")
sys.exit(0)
