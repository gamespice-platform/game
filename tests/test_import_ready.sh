#!/usr/bin/env bash
# gs_game_import_ready.py: a cut-short import is resumed, linked from a matching copy, or refused (77), and the shot tool never
# renders on it. No Godot: a stub "imports" a few files per run.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export HOME=$t/home; mkdir -p "$HOME" "$t/bin"
tools=$here/addons/gs_game/tools
bad=0
check() { if eval "$2"; then echo "ok $1"; else echo "FAIL $1"; bad=1; fi; }
sum() { md5sum | cut -c1-32; }
# game <dir>: a project of three sources with .import files and no outputs.
game() {
  mkdir -p "$1/addons/gs_game" "$1/tools" "$1/.godot/imported" "$1/assets"; cp -r "$tools" "$1/addons/gs_game/tools"
  echo 'config/name="Stub"' > "$1/project.godot"; echo x > "$1/tools/cap.gd"
  touch "$1/.godot/global_script_class_cache.cfg"
  local n h
  for n in a b c; do
    echo "model $n" > "$1/assets/$n.glb"
    h=$(printf 'res://assets/%s.glb' $n | sum)
    printf '[remap]\nimporter="scene"\n[deps]\ndest_files=["res://.godot/imported/%s.glb-%s.scn"]\n[params]\nscale=1\n' $n "$h" > "$1/assets/$n.glb.import"
  done
}
# The stub godot: imports $STUB_N missing sources, exits $STUB_RC; a run without --import is a capture.
cat > "$t/bin/godot" <<'G'
#!/usr/bin/env bash
[[ " $* " == *" --import "* ]] || { echo capture >> "$STUB_LOG"; exit 0; }
echo import >> "$STUB_LOG"; n=${STUB_N:-9}
for f in assets/*.glb; do
  h=$(printf 'res://%s' "$f" | md5sum | cut -c1-32); o=.godot/imported/${f##*/}-$h
  [[ ! -e $o.scn ]] && ((n-- > 0)) || continue
  echo "out $f" > "$o.scn"
  printf 'source_md5="%s"\ndest_md5="%s"\n' "$(md5sum < "$f" | cut -c1-32)" "$(md5sum < "$o.scn" | cut -c1-32)" > "$o.md5"
done
exit "${STUB_RC:-0}"
G
printf '#!/bin/sh\necho xvfb >> "$STUB_LOG"\n' > "$t/bin/xvfb-run"
# gs_game_visual_qa.sh refuses to run without the fleet's heavy queue, which a CI runner does not have.
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$t/bin/heavy"
chmod +x "$t/bin/"*
export PATH=$t/bin:$PATH STUB_LOG=$t/calls
ready() { : > "$STUB_LOG"; (cd "$1" && shift && python3 -I addons/gs_game/tools/gs_game_import_ready.py "$@") > "$t/out" 2>&1; rc=$?; }
shot() { : > "$STUB_LOG"; (cd "$1" && bash addons/gs_game/tools/gs_game_visual_qa_shot.sh --script tools/cap.gd) > "$t/out" 2>&1; rc=$?; }
runs() { grep -c "$1" "$STUB_LOG"; }

game "$t/one/g"
ready "$t/one/g" --check
check "--check counts and imports nothing" '[[ $rc == 77 && $(runs import) == 0 ]] && grep -q "3 sources lack" "$t/out"'
STUB_N=1 STUB_RC=124 ready "$t/one/g"
check "outputs complete but no clean import is refused" '[[ $rc == 77 ]] && grep -q "finished cleanly" "$t/out"'
STUB_N=0 ready "$t/one/g"
check "the next run finishes it" '[[ $rc == 0 && $(runs import) == 1 ]]'
ready "$t/one/g"
check "a complete import is reused" '[[ $rc == 0 && $(runs import) == 0 ]]'
ready "$t/one/g" --force
check "--force imports once" '[[ $rc == 0 && $(runs import) == 1 ]]'

game "$t/one/h"; echo changed > "$t/one/h/assets/b.glb"; sed -i s/scale=1/scale=2/ "$t/one/h/assets/c.glb.import"
STUB_N=0 ready "$t/one/h"
check "links only the matching source" '[[ $rc == 77 ]] && grep -q "linked 1 of them from 1 other" "$t/out" && grep -q "not imported: assets/b.glb" "$t/out" && ! grep -q "not imported: assets/a.glb" "$t/out"'
echo cut > "$(ls "$t"/one/g/.godot/imported/a.glb-*.scn)"; game "$t/one/i"; rm "$t"/one/h/.godot/imported/*
STUB_N=0 ready "$t/one/i"
check "a damaged copy is not linked" 'grep -q "linked 2 of them" "$t/out" && grep -q "not imported: assets/a.glb" "$t/out"'

game "$t/one/j"; j=$t/one/j; mkdir -p "$j/assets/skip" "$j/assets/nested"
echo x > "$j/assets/skip/x.glb"; : > "$j/assets/skip/.gdignore"; echo x > "$j/assets/nested/x.glb"; : > "$j/assets/nested/project.godot"
echo x > "$j/assets/bad.glb"; printf '[remap]\nvalid=false\n[deps]\ndest_files=["res://.godot/imported/bad.scn"]\n' > "$j/assets/bad.glb.import"
echo x > "$j/assets/new.glb"
ready "$j" --check
check "a model with no import file counts; ignored, nested and refused ones do not" '[[ $rc == 77 ]] && grep -q "4 sources lack" "$t/out" && grep -q "^VISUALQA_SETUP_FAILED import incomplete: 4 sources" "$t/out"'
rm "$j/assets/new.glb" "$j/.godot/global_script_class_cache.cfg"
ready "$j"
check "no class cache is refused, though every output is there" '[[ $rc == 77 ]] && grep -q "^VISUALQA_SETUP_FAILED .*class cache absent" "$t/out"'
touch "$j/.godot/global_script_class_cache.cfg"; ready "$j"
check "and passes once an import leaves one" '[[ $rc == 0 ]] && ! grep -q SETUP_FAILED "$t/out"'

game "$t/two/g"
STUB_N=0 shot "$t/two/g"
check "the shot tool refuses before rendering" '[[ $rc == 77 && $(runs xvfb) == 0 ]] && grep -q "nothing was captured" "$t/out"'
shot "$t/two/g"
check "the shot tool renders once complete" '[[ $(runs xvfb) == 1 ]]'

game "$t/three/g"; ln -s ../addons/gs_game/tools/gs_game_visual_qa_shot.sh "$t/three/g/tools/real_match_shot.sh"
printf '#!/bin/sh\necho "gs_game_import_ready.py: ERROR: REFUSED, stub"\nexit 77\n' > "$t/three/gpu.sh"; chmod +x "$t/three/gpu.sh"
(cd "$t/three/g" && bash addons/gs_game/tools/gs_game_real_match.sh --no-judge) > "$t/out" 2>&1; rc=$?
check "real_match.sh stops at a refusal" '[[ $rc == 77 ]] && grep -q "real_match.sh: REFUSED" "$t/out" && grep -q "REFUSED, stub" "$t/out" && ! grep -qi "arms gate" "$t/out"'
exit $bad
