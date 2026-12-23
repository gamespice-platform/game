#!/usr/bin/env bash
# The visual judge loop's self-test: one regression per defect fixed in the judge, the gate and the post tool
# (vjudge-solid, vjudge-evidence-anchor-1). A stub judge (stub_judge.py) stands in for claude -p and writes test
# transcripts under VISUAL_JUDGE_TRANSCRIPTS; a stub nightly (stub_nightly.sh) stands in for the nightly CLI.
# Needs ffmpeg, flock, timeout; no GPU and no Claude account. Run from anywhere:
#   bash tests/visual_judge/selftest.sh        exit 0 when every case holds
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
export VISUAL_JUDGE_REPOS=game  # stubs file under vj-game; a real run names its repo or origin
judge=$repo/addons/gs_game/tools/gs_game_visual_judge.sh
gate=$repo/addons/gs_game/tools/gs_game_visual_verdict.py
post=$repo/addons/gs_game/tools/gs_game_visual_qa_post.sh
t=$(mktemp -d /tmp/vjudge-selftest.XXXXXX)
trap 'rm -rf "$t"' EXIT
export VISUAL_JUDGE_TRANSCRIPTS=$t/transcripts VISUAL_JUDGE_CLAUDE="python3 $here/stub_judge.py"
export VISUAL_JUDGE_FILED=$t/filed.tsv
export NIGHTLY=$here/stub_nightly.sh STUB_NIGHTLY_DIR=$t/nightly VISUAL_JUDGE_PEAKS=2 VISUAL_JUDGE_STRIP=8
export VISUAL_JUDGE_ARMS=0  # the clips below are test patterns with no first-person layer; section 12 turns the gate back on
mkdir -p "$VISUAL_JUDGE_TRANSCRIPTS"
fails=0 n=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n - $1"; [[ -z ${2:-} ]] || sed 's/^/    /' <<< "$2" | tail -8; }
# expect RC NAME [GREP] -- CMD...: CMD exits RC (and its output matches GREP), and never prints a Python traceback.
expect() {
  local want=$1 name=$2 pat=$3; shift 4
  local o rc
  o=$("$@" 2>&1); rc=$?
  if [[ $rc != "$want" ]]; then bad "$name (exit $rc, want $want)" "$o"
  elif [[ -n $pat ]] && ! grep -qiE -- "$pat" <<< "$o"; then bad "$name (no /$pat/)" "$o"
  elif grep -q Traceback <<< "$o"; then bad "$name (traceback)" "$o"
  else ok "$name"; fi
}
mkclip() { mkdir -p "$(dirname "$1")"; ffmpeg -v error -y -f lavfi -i "testsrc=size=240x80:rate=30:duration=${2:-1}" -pix_fmt yuv420p "$1"; }
gpu_log() { echo "gpu.sh: the laptop (staging) takes this frame" > "$1/capture.log"; }
c=$t/clips
mkclip "$c/rifle/fire.mp4" 1; mkclip "$c/rifle/reload.mp4" 2; mkclip "$c/pistol/fire.mp4" 1.5
gpu_log "$c"
run() { bash "$judge" --clips "$c" "$@"; }

# 1. three clean fresh passes: exit 0, the audit says sound, the gate posts the very clip judged and no other.
expect 0 "clean run is production ready after 3 passes" "PRODUCTION READY" -- run --out "$t/o1"
expect 0 "audit of a clean run is sound" "sound: PRODUCTION READY" -- python3 "$gate" --audit "$t/o1/verdict.json"
expect 0 "gate posts the judged clip as good" "^OK	good" -- python3 "$gate" "$t/o1/verdict.json" rifle fire --mp4 "$c/rifle/fire.mp4"
expect 1 "gate refuses another mp4 on that verdict (--mp4)" "not the clip the judge saw" -- python3 "$gate" "$t/o1/verdict.json" rifle fire --mp4 "$c/rifle/reload.mp4"
expect 0 "every pack has a distinct session and its variant" "" -- python3 -c '
import json,sys
s=[json.load(open(sys.argv[1]+"/pass%d/rifle/fire/evidence.json"%k)) for k in (1,2,3)]
assert len({e["judge_session"] for e in s})==3 and [e["variant"] for e in s]==[0,1,2] and all(e["renderer"] for e in s)' "$t/o1"

# 2. forging: an edited verdict, a hand-made pack, a pack copied into another clip, a hand-set production_ready.
run --out "$t/f1" > /dev/null 2>&1; sed -i 's/"production_ready": true/"production_ready": false/' "$t/f1/pass3/rifle/fire/verdict.json"
expect 1 "an edited pack verdict is refused" "differs from what the judge wrote" -- python3 "$gate" "$t/f1/verdict.json" rifle fire
run --out "$t/f2" > /dev/null 2>&1; python3 - "$t/f2/pass2/rifle/fire/evidence.json" << 'PY'
import json, sys, uuid
p = sys.argv[1]; e = json.load(open(p)); e["judge_session"] = str(uuid.uuid4()); json.dump(e, open(p, "w"))
PY
sed -i "s/\"session_id\": \"[^\"]*\"/\"session_id\": \"$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["judge_session"])' "$t/f2/pass2/rifle/fire/evidence.json")\"/" "$t/f2/pass2/rifle/fire/judge.jsonl"
expect 1 "a pack with a made-up session (no transcript) is refused" "no transcript" -- python3 "$gate" --audit "$t/f2/verdict.json"
run --out "$t/f3" > /dev/null 2>&1; rm -rf "$t/f3/pass1/pistol/fire"; cp -r "$t/f3/pass1/rifle/fire" "$t/f3/pass1/pistol/fire"
expect 1 "a pack copied from another clip is refused" "not in this pack|judged rifle fire" -- python3 "$gate" "$t/f3/verdict.json" pistol fire
run --out "$t/f4" > /dev/null 2>&1; rm -rf "$t/f4/pass3"
python3 -c 'import json,sys; p=sys.argv[1]; j=json.load(open(p)); j["production_ready"]=True; json.dump(j,open(p,"w"))' "$t/f4/verdict.json"
expect 1 "a hand-set production_ready with only 2 passes is not ready" "NOT production ready" -- python3 "$gate" --audit "$t/f4/verdict.json"
expect 1 "the gate will not post it as good either" "clean passes and no defects" -- python3 "$gate" "$t/f4/verdict.json" rifle fire
run --out "$t/f5" > /dev/null 2>&1; rm -f "$t/f5/pass2/rifle/reload/still_00"*
expect 1 "a deleted pack image is refused" "changed since the judge saw it" -- python3 "$gate" "$t/f5/verdict.json" rifle reload
run --out "$t/f6" > /dev/null 2>&1; python3 -c 'import json,sys; p=sys.argv[1]; e=json.load(open(p)); e["renderer"]="llvmpipe (LLVM 15.0.6, 256 bits)"; json.dump(e,open(p,"w"))' "$t/f6/pass1/rifle/fire/evidence.json"
expect 1 "a pack recorded on llvmpipe is refused" "never llvmpipe" -- python3 "$gate" "$t/f6/verdict.json" rifle fire

# 3. judges that do not do the work.
expect 5 "a judge that skips an image is invalid" "never Read" -- env STUB_MODE=skipread bash "$judge" --clips "$c" --out "$t/o3" --only pistol
expect 5 "a transcript whose Write differs is invalid" "not the file the judge wrote|did not write this verdict" -- env STUB_MODE=badwrite bash "$judge" --clips "$c" --out "$t/o3" --only pistol
expect 0 "a refused second Write leaves the first as the judge's file" "" -- env STUB_MODE=errwrite bash "$judge" --clips "$c" --out "$t/o4" --only pistol
# The abort builders hit (medieval-weapons dagger block): the judge Wrote verdict.json, then patched it with Edit, so the
# file was no longer its Write. The integrity check stays; the cause is fixed by giving the judge only Read and Write.
expect 5 "a verdict patched after the Write is still refused, and the reason names Edit" "not the file the judge wrote.*changed it with Edit" -- env STUB_MODE=edit bash "$judge" --clips "$c" --out "$t/o5" --only pistol
STUB_ARGV_LOG=$t/argv.log run --out "$t/o6" --only pistol > /dev/null 2>&1
expect 0 "the judge is started with only the Read and Write tools" "" -- bash -c 'grep -q -- "--tools Read,Write --allowedTools" "$1"' _ "$t/argv.log"
expect 5 "a judge with no transcript is invalid" "no transcript" -- env STUB_MODE=notranscript bash "$judge" --clips "$c" --out "$t/o3" --only pistol
expect 5 "odd verdict types are invalid, not a crash" "defects is not a list" -- env STUB_MODE=badtypes bash "$judge" --clips "$c" --out "$t/o3" --only pistol
expect 5 "a hung judge is killed at the timeout" "killed" -- env STUB_MODE=hang VISUAL_JUDGE_TIMEOUT=2 bash "$judge" --clips "$c" --out "$t/o3" --only pistol

# 4. a defect: exit 1, refused until filed; --give-up files one stable key per game (category at the head of the note) naming the session; refiling reuses it.
expect 1 "a defective clip is not ready" "NOT production ready" -- env STUB_MODE=defect STUB_DEFECT=/rifle/fire bash "$judge" --clips "$c" --out "$t/o4"
expect 1 "an unfiled defect is refused" "not filed" -- python3 "$gate" "$t/o4/verdict.json" rifle fire
expect 3 "--give-up files the defect" "filed vj-game" -- env STUB_MODE=defect STUB_DEFECT=/rifle/fire bash "$judge" --clips "$c" --out "$t/o4" --give-up
expect 0 "a filed defect posts as wrong" "^OK	wrong.*vj-game" -- python3 "$gate" "$t/o4/verdict.json" rifle fire
expect 1 "a clean clip of a failed round is not good" "clean passes and no defects" -- python3 "$gate" "$t/o4/verdict.json" pistol fire
sed -i 's/^status: .*/status: done/' "$STUB_NIGHTLY_DIR/vj-game"
expect 3 "a done defect item is reopened, same key" "filed vj-game" -- env STUB_MODE=defect STUB_DEFECT=/rifle/fire bash "$judge" --clips "$c" --out "$t/o4" --give-up
expect 0 "the reopened item is queued again" "" -- grep -q '^status: queue' "$STUB_NIGHTLY_DIR/vj-game"
cp "$t/o4/verdict.json" "$t/o4/verdict.keep"; python3 -c '
import json,sys; p=sys.argv[1]; j=json.load(open(p))
for it in j["items"]:
    for d in it.get("defects") or []: d["nightly"]="vj-made-up"
json.dump(j,open(p,"w"))' "$t/o4/verdict.json"
expect 1 "a made-up nightly key is refused" "does not exist or does not name" -- python3 "$gate" "$t/o4/verdict.json" rifle fire
mv "$t/o4/verdict.keep" "$t/o4/verdict.json"
expect 0 "a defect filed before is not listed again (one short note, key kept)" "" -- grep -q '0 new defect' "$STUB_NIGHTLY_DIR/vj-game"
expect 0 "one clip without a verdict is unjudged and the run carries on" "UNJUDGED" -- env STUB_MODE=hang STUB_HANG=/pistol/fire VISUAL_JUDGE_TIMEOUT=2 bash "$judge" --clips "$c" --out "$t/o6"
expect 0 "the unjudged clip is listed, the others are judged" "" -- bash -c 'grep -q "^pistol.fire" "$1/unjudged.tsv" && [ -d "$1/pass3/rifle/fire" ] && python3 -c "import json,sys;assert all(i[\"item\"]!=\"pistol\" for i in json.load(open(sys.argv[1]))[\"items\"])" "$1/verdict.json"' _ "$t/o6"
expect 1 "a filing failure is reported and fails the run, not hidden" "could not be filed" -- env STUB_MODE=defect STUB_DEFECT=/rifle/fire NIGHTLY=/bin/false bash "$judge" --clips "$c" --out "$t/o5" --give-up

# 5. a later round never inherits an earlier round's passes (stale verdict and packs are cleared).
expect 0 "clean run first" "" -- run --out "$t/o6"
expect 1 "then a failing round" "" -- env STUB_MODE=defect STUB_DEFECT=/rifle/fire bash "$judge" --clips "$c" --out "$t/o6"
expect 0 "its old pass2/pass3 are gone" "" -- test ! -e "$t/o6/pass2"
expect 1 "and the gate does not call the other clips good" "clean passes and no defects" -- python3 "$gate" "$t/o6/verdict.json" pistol fire

# 6. clips and GPU proof.
expect 4 "a requested item with no clip exits 4" "--only shotgun" -- run --out "$t/o7" --only rifle,shotgun
expect 4 "a requested clip name with no clip exits 4" "--anims inspect" -- run --out "$t/o7" --anims fire,inspect
mkdir -p "$t/c2/rifle"; head -c 4096 /dev/urandom > "$t/c2/rifle/fire.mp4"; gpu_log "$t/c2"
expect 4 "an unpackable clip exits 4 (never skipped)" "could not build the judge pack|no frames" -- bash "$judge" --clips "$t/c2" --out "$t/o8"
mkdir -p "$t/c3"; cp -r "$c/rifle" "$t/c3/"
expect 4 "no capture log exits 4" "no capture log" -- bash "$judge" --clips "$t/c3" --out "$t/o9"
echo "Vulkan 1.3 - Forward+ - Using Device #0: Mesa - llvmpipe (LLVM 15.0.6, 256 bits)" > "$t/c3/capture.log"
expect 4 "an llvmpipe log exits 4" "software" -- bash "$judge" --clips "$t/c3" --out "$t/o9"
echo "godot: starting" > "$t/c3/capture.log"
expect 4 "a log with no GPU line exits 4" "no GPU line" -- bash "$judge" --clips "$t/c3" --out "$t/o9"
echo "Vulkan 1.3.255 - Forward+ - Using Device #0: NVIDIA - NVIDIA GeForce RTX 3060" > "$t/c3/capture.log"
expect 0 "Godot's Using Device line for a GPU is proof" "PRODUCTION READY" -- bash "$judge" --clips "$t/c3" --out "$t/o9"
expect 4 "a capture that writes no new clip exits 4 (stale clip)" "stale clip" -- run --out "$t/o10" --only pistol --capture "echo 'gpu.sh: the laptop (staging) takes this frame'"
expect 0 "a capture that rewrites the clip is judged" "PRODUCTION READY" -- run --out "$t/o10" --only pistol --capture "echo 'gpu.sh: the laptop (staging) takes this frame'; ffmpeg -v error -y -f lavfi -i testsrc=size=240x80:rate=30:duration=1 -pix_fmt yuv420p $c/pistol/fire.mp4"

# 7. one run per --out (the lock).
(flock 9; sleep 5) 9> "$t/o1/.lock" &
sleep 1
expect 2 "a second run on the same --out is refused" "holds .*lock" -- run --out "$t/o1"
wait

# 8. the gate and audit never crash on garbage.
mkdir -p "$t/g"; echo '{"items": [1, {"item": null}], "production_ready": "yes"' > "$t/g/verdict.json"
expect 1 "audit of garbled JSON says not ready" "UNSOUND" -- python3 "$gate" --audit "$t/g/verdict.json"
echo '[]' > "$t/g/verdict.json"
expect 1 "audit of a non-object says not ready" "UNSOUND" -- python3 "$gate" --audit "$t/g/verdict.json"
echo '{"items": [{"item": "a", "clip": "b"}]}' > "$t/g/verdict.json"; mkdir -p "$t/g/pass1/a/b"; echo '{"judge_session": null, "images": 3}' > "$t/g/pass1/a/b/evidence.json"
expect 1 "audit of a pack with a null session says not ready" "UNSOUND" -- python3 "$gate" --audit "$t/g/verdict.json"
expect 2 "the gate's usage" "" -- python3 "$gate" only-one-arg

# 9. the post tool: the report's metric column no longer clobbers the verdict path, and it never trusts test transcripts.
g=$t/game; mkdir -p "$g/addons/gs_game/tools" "$g/screenshots/visual_qa"
cp "$repo/addons/gs_game/tools/"gs_game_visual_{qa_post.sh,verdict.py} "$g/addons/gs_game/tools/"
cp -r "$c/rifle" "$g/screenshots/visual_qa/"; cp -r "$t/o1" "$g/screenshots/visual_qa/judge"
printf 'fps: 30\n| item | clip | verdict | why |\n| rifle | fire | PASS | ok |\n' > "$g/screenshots/visual_qa/report.md"
expect 1 "the post tool refuses test transcripts (production lookup)" "refusing rifle fire.*Claude transcript" -- bash "$g/addons/gs_game/tools/gs_game_visual_qa_post.sh" test-key
o=$(bash "$g/addons/gs_game/tools/gs_game_visual_qa_post.sh" test-key 2>&1)
grep -q "verdict at PASS" <<< "$o" && bad "the post tool passed the metric as the verdict path" "$o" || ok "the post tool keeps the verdict path"

# 10. the capture falls back to software rendering loudly (nightly #11234: a user without the box key got llvmpipe silently).
q=$t/qa; mkdir -p "$q/repo/addons/gs_game/tools" "$q/repo/tools" "$q/bin"
cp "$repo/addons/gs_game/tools/gs_game_visual_qa.sh" "$q/repo/addons/gs_game/tools/"
printf '#!/bin/sh\nexit 0\n' > "$q/repo/tools/shot.sh"; printf '#!/bin/sh\nshift\nexec "$@"\n' > "$q/bin/heavy"
printf '#!/bin/sh\nexit 75\n' > "$q/gpu.sh"; chmod +x "$q/repo/tools/shot.sh" "$q/bin/heavy" "$q/gpu.sh"
qa() { (cd "$q/repo" && PATH=$q/bin:$PATH bash addons/gs_game/tools/gs_game_visual_qa.sh --shot tools/shot.sh --no-report --out "$q/out" "$@"); }
expect 0 "no GPU box (gpu.sh exit 75): the fallback to llvmpipe warns on stderr" "WARNING: rendering on SOFTWARE.*no GPU box" -- qa
grep -q "WARNING: rendering on SOFTWARE" "$q/out/capture.log" && ok "the warning is also in capture.log" || bad "no warning in capture.log"
expect 0 "--soft warns too" "WARNING: rendering on SOFTWARE.*--soft" -- qa --soft
rm "$q/gpu.sh"
expect 0 "no gpu.sh at all warns" "WARNING: rendering on SOFTWARE.*no executable gpu.sh" -- qa
printf '#!/bin/sh\nexit 0\n' > "$q/gpu.sh"; chmod +x "$q/gpu.sh"
o=$(qa 2>&1); grep -q "SOFTWARE" <<< "$o" && bad "a GPU box that took the shot still warned" "$o" || ok "no warning when a GPU box takes the shot"

# 9. sheets (visual-judge-ak-1): a clip with aim_*_sheet.png must list the sheet in pack.txt, and its verdict must cover it.
mkclip "$c/ak/aim.mp4" 1
ffmpeg -v error -y -f lavfi -i "testsrc=size=120x60:rate=1:duration=1" -frames:v 1 "$c/ak/aim_a_sheet.png"
expect 0 "a clip with a sheet gets a verdict that covers it" "PRODUCTION READY" -- bash "$judge" --clips "$c" --out "$t/sh1"
grep -q "aim_a_sheet.png" "$t/sh1/pass1/ak/aim/pack.txt" && ok "pack.txt lists the sheet the judge must Read" || bad "pack.txt does not list aim_a_sheet.png"
python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); assert "aim_a_sheet.png" in j["looked_at"]' "$t/sh1/pass1/ak/aim/verdict.json" && ok "verdict looked_at has the sheet" || bad "verdict misses the sheet"

# 10a. the game layout is 960 first person + 480 behind + 480 opponent: the crops follow it, not an equal third.
mkdir -p "$c/wide/idle"; ffmpeg -v error -y -f lavfi -i "testsrc=size=1920x540:rate=30:duration=1" -pix_fmt yuv420p "$c/wide/idle.mp4"; rmdir "$c/wide/idle"
expect 0 "a 1920x540 three-camera clip gets a verdict" "PRODUCTION READY" -- bash "$judge" --clips "$c" --out "$t/wd1" --only wide
width() { ffprobe -v error -select_streams v:0 -show_entries stream=width -of csv=p=0 "$(ls "$@" | head -1)"; }
[[ $(width "$t"/wd1/pass1/wide/idle/fp_*.jpg) == 960 ]] && ok "the first-person still is the whole 960 px view" || bad "first-person still is cropped"
[[ $(width "$t"/wd1/pass3/wide/idle/focus_cam1_*.jpg) == 960 ]] && ok "the behind-right close-up is its 480 px view, doubled" || bad "behind-right close-up width"
rm -rf "$c/wide"

# 10b. peak stills (gs-judge-peak-still-names): the table says peak2.3, the file is still_05_peak2_f94.jpg. pack.txt must
# list the exact name of every still, burst and sheet, and the prompt must send the judge to that list.
mkclip "$c/zombie/crouch.mp4" 4
expect 0 "a clip with peak stills gets a verdict" "PRODUCTION READY" -- bash "$judge" --clips "$c" --out "$t/pk1"
pk=$t/pk1/pass1/zombie/crouch/pack.txt
python3 - "$pk" "$(dirname "$pk")" <<'PY' && ok "pack.txt lists every image file by its exact name (stills incl. peak, bursts, strip)" || bad "pack.txt misses an image name"
import os, sys
pack, d = sys.argv[1], sys.argv[2]
txt = open(pack).read()
tail = txt.split("files to read", 1)[1]
listed = [l.strip() for l in tail.splitlines()[1:] if l.strip()]
imgs = sorted(f for f in os.listdir(d) if f.endswith((".jpg", ".png")))
assert any(f.startswith("still_") and "_peak" in f for f in imgs), "no peak still in the clip"
assert any(f.startswith("burst_") for f in imgs), "no burst"
assert sorted(listed) == imgs, (listed, imgs)
assert not any("." in f.split("_f")[0] for f in imgs if f.startswith("still_")), "dotted still name"
PY
grep -q 'peak[0-9]*\.[0-9]' "$pk" && ok "the table keeps the dotted label while files carry the undotted name" || bad "no dotted label in the table"

# 11. the real match is the default capture (rsi-real-match-default-1), lab scenes the fallback.
expect 0 "--asset-pack names every clip's asset and dates the verdict" "PRODUCTION READY" -- run --out "$t/as1" --only rifle --anims fire --asset-pack fc-weapons
python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); assert j["assets"]==["fc-weapons/fire"] and j["at"] and j["production_ready"] is True' "$t/as1/verdict.json" && ok "verdict.json carries assets and at (Nightly ingests it)" || bad "verdict.json lacks assets/at"
expect 0 "--asset PACK/ID is written as asset" "" -- run --out "$t/as2" --only rifle --anims fire --asset fc-weapons/rifle
python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); assert j["asset"]=="fc-weapons/rifle" and "assets" not in j' "$t/as2/verdict.json" && ok "--asset wins over --asset-pack" || bad "no asset in verdict.json"
rmg=$t/rmgame; mkdir -p "$rmg/addons/gs_game/tools" "$rmg/tools" "$rmg/docs"
cp "$repo/docs/visual-judge-rubric.md" "$rmg/docs/"
cp "$repo/addons/gs_game/tools/"gs_game_{visual_judge.sh,visual_verdict.py,arms_gate.py} "$rmg/addons/gs_game/tools/"
printf '#!/usr/bin/env bash\necho "REAL_MATCH_RAN $* active=${GS_REAL_MATCH_ACTIVE:-} passes=${VISUAL_JUDGE_PASSES:-}"\nexit 0\n' > "$rmg/tools/real_match.sh"
rmj() { bash "$rmg/addons/gs_game/tools/gs_game_visual_judge.sh" "$@"; }
expect 0 "a game with tools/real_match.sh: no --clips runs the real match" "REAL_MATCH_RAN --weapons rifle,pistol --review k1 active=1 passes=3" -- rmj --anims rifle,pistol --review k1
expect 0 "--only names the real match's weapons; --anims does not override it" "REAL_MATCH_RAN --weapons rifle active=1" -- rmj --only rifle --anims idle
expect 0 "a lab --capture is replaced by the real match" "ignoring --capture" -- rmj --clips "$c" --capture 'false' --only rifle
expect 2 "--lab keeps the lab contract (--clips required)" "--clips DIR is required" -- rmj --lab
expect 1 "real_match.sh's nested judge call (GS_REAL_MATCH_ACTIVE, --clips) judges the clips" "packs only" -- env GS_REAL_MATCH_ACTIVE=1 bash "$rmg/addons/gs_game/tools/gs_game_visual_judge.sh" --clips "$c" --no-judge --only rifle
o=$(rmj --clips "$c" --no-judge --only rifle 2>&1); grep -q REAL_MATCH_RAN <<< "$o" && bad "--clips without --capture was redirected" "$o" || ok "--clips alone judges those clips as before"
# the post tool: real-match layout needs no report.md, takes the verdict beside each weapon, refuses a missing one.
cp "$repo/addons/gs_game/tools/gs_game_visual_qa_post.sh" "$rmg/addons/gs_game/tools/"
mkdir -p "$rmg/screenshots/real_match/map1"; cp "$c/rifle/fire.mp4" "$rmg/screenshots/real_match/map1/rifle.mp4"
expect 1 "post (real match): no report.md needed, a weapon without its own verdict is refused" "refusing map1 rifle: no judge verdict .*map1/rifle/judge/verdict.json" -- bash "$rmg/addons/gs_game/tools/gs_game_visual_qa_post.sh" k1
mkdir -p "$rmg/screenshots/real_match/map1/rifle"; cp -r "$t/o1" "$rmg/screenshots/real_match/map1/rifle/judge"
expect 1 "post (real match): a verdict without its judge packs is still refused" "refusing map1 rifle: verdict .*not backed by fresh judges" -- bash "$rmg/addons/gs_game/tools/gs_game_visual_qa_post.sh" k1
expect 2 "post --lab wants report.md again" "no screenshots/visual_qa/report.md" -- bash "$rmg/addons/gs_game/tools/gs_game_visual_qa_post.sh" k1 --lab

# 12. the arms gate (docs/real-match.md "Arms gate"): fixed limits on the first-person layer, before any judge.
ag=$repo/addons/gs_game/tools/gs_game_arms_gate.py
unset VISUAL_JUDGE_ARMS
arm() { # arm ITEM CLIP FRAME SLOT WEAPON COVERAGE DRIFT OK WHY
  printf 'REALMATCH_ARMS {"item":"%s","clip":"%s","frame":%s,"slot":"%s","weapon":"%s","how":"settled","coverage":%s,"near":0.0,"drift":%s,"visible":true,"ok":%s,"why":"%s"}\n' "$@"
}
ca=$t/arms; mkdir -p "$ca"; cp -r "$c"/. "$ca"/
{ arm rifle fire 0 1 rifle 0.2 0.0 true ""; arm rifle fire 1 2 derringer 0.71 0.62 false "slot 2 derringer: view model covers 71% of the view (max 35%)"; } >> "$ca/capture.log"
expect 2 "no real game name (origin gives game) dies, files nothing" "no real game name" -- env VISUAL_JUDGE_REPOS= bash "$judge" --clips "$ca" --out "$t/ag0" --only rifle --anims fire
expect 3 "an arms frame over a limit files a defect before any judge" "filed vj-game-arms-gate" -- bash "$judge" --clips "$ca" --out "$t/ag1" --only rifle --anims fire
python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); d=j["items"][0]["defects"][0]; assert j["arms_gate"] and not j["production_ready"] and "slot 2 derringer" in d["what"] and "71%" in d["what"] and d["category"]=="arms-gate", j' "$t/ag1/verdict.json" \
  && ok "the arms verdict names the slot, weapon and measured coverage" || bad "arms verdict.json lacks slot/weapon/value"
[[ -z $(ls "$t/ag1"/pass* 2> /dev/null) ]] && ok "no judge pack was built after the arms gate failed" || bad "a pack was built after the arms gate failed"
expect 1 "VISUAL_JUDGE_ARMS_FILE=0 fails without filing" "not filed" -- env VISUAL_JUDGE_ARMS_FILE=0 bash "$judge" --clips "$ca" --out "$t/ag2" --only rifle --anims fire
expect 0 "a failing arms frame of another clip does not fail this one" "PRODUCTION READY" -- env VISUAL_JUDGE_ARMS=0 bash "$judge" --clips "$ca" --out "$t/ag3" --only rifle --anims reload
cb=$t/arms_ok; mkdir -p "$cb"; cp -r "$c"/. "$cb"/; arm rifle fire 0 1 rifle 0.2 0.0 true "" >> "$cb/capture.log"
expect 0 "--arms-only on clean arms frames stops after the gate" "arms gate clean" -- bash "$judge" --clips "$cb" --out "$t/ag4" --only rifle --anims fire --arms-only
expect 3 "--arms-only still files a failing gate" "filed vj-game-arms-gate" -- bash "$judge" --clips "$ca" --out "$t/ag5" --only rifle --anims fire --arms-only
for k in $(seq 0 4); do arm m1 swap_soak "$k" 1 rifle 0.2 0.0 true ""; done > "$t/soak.log"
expect 1 "the soak needs its swaps measured (--soak-min)" "swap_soak measured 5 swaps .need 20." -- python3 "$ag" --soak-min 20 "$t/soak.log"
expect 1 "no soak frames at all fail --soak-min" "no swap_soak frames" -- python3 "$ag" --soak-min 20 "$cb/capture.log"
expect 0 "enough clean soak swaps pass" "5 frames measured, 0 over" -- python3 "$ag" --soak-min 5 "$t/soak.log" "$t/soak.log"

# 13. nothing is judged from a capture that was not set up (dm_box bodies, 2026-12-23: a half import, 0 arms frames, judged).
expect 4 "no arms frame measured fails the gate" "nothing was measured for rifle / reload" -- python3 "$ag" --only ,rifle, --anims ,reload, "$ca/capture.log"
expect 0 "--allow-none is the opt-out" "0 frames measured" -- python3 "$ag" --allow-none "$c/capture.log"
rm -f "$STUB_NIGHTLY_DIR"/vj-game-arms-gate*
expect 4 "the judge refuses clips with no arms frame" "measured no first-person frame" -- bash "$judge" --clips "$c" --out "$t/na1" --only rifle --anims fire
[[ ! -e $t/na1/verdict.json && ! -e $t/na1/pass1 && -z $(ls "$STUB_NIGHTLY_DIR" | grep arms-gate) ]] && ok "and writes no verdict, builds no pack, files nothing" || bad "a set-up failure left a verdict, a pack or an item"
expect 0 "--no-arms judges a capture with no first-person layer" "PRODUCTION READY" -- bash "$judge" --clips "$c" --out "$t/na2" --only rifle --anims fire --no-arms
expect 4 "a capture that died before VISUALQA_DONE is not judged" "never finished" -- bash "$judge" --clips "$c" --out "$t/na3" --only pistol --no-arms --capture "echo 'gpu.sh: the laptop (staging) takes this frame'; exit 3"
expect 4 "a finished capture with errors goes on to its clips" "finished with errors.*" -- bash "$judge" --clips "$c" --out "$t/na4" --only pistol --no-arms --capture "echo 'gpu.sh: the laptop (staging) takes this frame'; echo 'VISUALQA_DONE 1 clips, 1 errors'; exit 1"
# real_match.sh itself, with a stub capture that writes $RM_LOG as its log.
rmr=$t/rmr; mkdir -p "$rmr/addons/gs_game/tools" "$rmr/tools"
cp "$repo/addons/gs_game/tools/"gs_game_{real_match.sh,arms_gate.py} "$rmr/addons/gs_game/tools/"
printf '#!/usr/bin/env bash\nmkdir -p screenshots/real_match/m1; : > screenshots/real_match/m1/play.mp4; cp "$RM_LOG" screenshots/real_match/capture.log; exit "${RM_RC:-0}"\n' > "$rmr/addons/gs_game/tools/gs_game_visual_qa.sh"
printf '#!/usr/bin/env bash\necho JUDGE_RAN\n' > "$rmr/addons/gs_game/tools/gs_game_visual_judge.sh"
rmrun() { env "$@" bash "$rmr/addons/gs_game/tools/gs_game_real_match.sh" --burst-clips none; }
echo 'VISUALQA_SETUP_FAILED import incomplete: 585 sources' > "$t/rm_setup.log"
{ arm m1 play 0 1 rifle 0.2 0.0 true ""; echo 'VISUALQA_DONE 1 clips, 0 errors'; } > "$t/rm_ok.log"; echo 'VISUALQA_DONE 1 clips, 0 errors' > "$t/rm_none.log"
expect 1 "real_match.sh stops on a capture that never finished" "never finished" -- rmrun RM_LOG="$t/rm_setup.log" RM_RC=3
grep -q JUDGE_RAN <<< "$(rmrun RM_LOG="$t/rm_setup.log" RM_RC=3 2>&1)" && bad "the judge ran on an unfinished capture" || ok "and runs no judge"
expect 0 "real_match.sh passes a finished, measured capture" "JUDGE_RAN" -- rmrun RM_LOG="$t/rm_ok.log"
expect 1 "real_match.sh fails with no arms frame" "nothing was measured" -- rmrun RM_LOG="$t/rm_none.log"
echo 'REAL_MATCH_ARMS=0' > "$rmr/tools/real_match.conf"
expect 0 "REAL_MATCH_ARMS=0 is a game with no view model" "JUDGE_RAN" -- rmrun RM_LOG="$t/rm_none.log"

# The on-box import check has its own test: tests/test_import_ready.sh.
echo "$((n - fails))/$n passed"
((fails == 0))
