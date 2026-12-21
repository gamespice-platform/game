#!/usr/bin/env bash
# visual_check.sh --post must send every FAIL line (render, frame, golden, compare) in summary.log, not only "map X: FAIL":
# they are the reasons on the panel's finding. No Godot: the render, the compare and ssh are stubs.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/shared" "$t/bin" "$t/game/tools" "$t/game/tests/golden" "$t/game/screenshots"
cp "$here/tools/visual_check.sh" "$t/shared/"
printf '#!/bin/sh\nexit 0\n' > "$t/shared/seq_to_mp4.sh"
cat > "$t/shared/visual_compare.py" <<'P'
import sys
name = sys.argv[1].split("/")[-1][:-4]
bad = name == "dm_box_eye"
print(("FAIL %s mean=19.7 changed=55.6%%" if bad else "ok %s") % name)
sys.exit(bad)
P
printf '#!/bin/sh\ntar -xOf - summary.log > "%s/posted.log"\n' "$t" > "$t/bin/ssh"
chmod +x "$t/shared/"* "$t/bin/ssh"
cat > "$t/game/tools/qa.conf" <<'C'
VISUAL_CASES="dm_ok dm_box dm_pit"
VISUAL_SHOTS="eye roof top"
visual_render() {
    [ "$1" = dm_pit ] && return 1
    echo "Compatibility - Using Device: Mesa - llvmpipe"
    for s in eye roof top; do [ "$1$s" = dm_boxroof ] || echo x > "screenshots/$1_$s.png"; done
}
C
for f in dm_ok_eye dm_ok_roof dm_ok_top dm_box_eye dm_box_roof; do echo x > "$t/game/tests/golden/$f.png"; done
(cd "$t/game" && PATH="$t/bin:$PATH" bash "$t/shared/visual_check.sh" --post) > "$t/out.log" 2>&1; rc=$?
bad=0
want() { grep -qE "$1" "$t/posted.log" || { echo "missing from summary.log: $1"; bad=1; }; }
[ "$rc" = 1 ] || { echo "exit $rc, wanted 1"; bad=1; }
want '^FAIL dm_box_eye mean=19\.7'
want '^FAIL dm_box roof: no frame written'
want '^FAIL dm_box top: no golden'
want '^FAIL dm_pit: render failed'
want '^map dm_box: FAIL$'
want '^map dm_pit: FAIL$'
want '^visual: 1/3 maps ok, 6 frames$'
grep -q '^map dm_ok: ok' "$t/out.log" || { echo "dm_ok did not pass"; bad=1; }
[ $bad -eq 0 ] && echo "PASS visual fail lines (8 checks)" || { cat "$t/out.log" "$t/posted.log" 2>/dev/null; exit 1; }
