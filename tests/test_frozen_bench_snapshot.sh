#!/usr/bin/env bash
# gs_game_frozen_bench.sh runs on an immutable snapshot: an addon linked into the checkout that another agent edits, dirties or
# commits to while the bench runs neither refuses the run (exit 4) nor changes what it measures, and the ledger fingerprint
# names the repo@rev that was benched. Everything outside the script is faked (gpu.sh, natives pin, box "local").
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
bench=$here/addons/gs_game/tools/gs_game_frozen_bench.sh
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
check() { if eval "$2"; then echo "  ok    $1"; else echo "  FAIL  $1"; fail=1; fi; }
g() { git -C "$1" -c user.name=t -c user.email=t@t "${@:2}"; }

# the shared addon repo (arena-weapons style: the addon is a subfolder), its origin/main, and the game wired to it
mkdir -p "$tmp/origin" "$tmp/arena/addons/fc_weapons" "$tmp/root/game/addons" "$tmp/logs" "$tmp/cache"
g "$tmp/arena" init -q -b main
echo v1 > "$tmp/arena/addons/fc_weapons/w.txt"
g "$tmp/arena" add -A; g "$tmp/arena" commit -q -m one
g "$tmp/arena" update-ref refs/remotes/origin/main HEAD
rev1=$(g "$tmp/arena" rev-parse --short=12 HEAD)
g "$tmp/root/game" init -q -b main
echo game > "$tmp/root/game/g.txt"
ln -s "$tmp/arena/addons/fc_weapons" "$tmp/root/game/addons/fc_weapons"
mkdir -p "$tmp/natives"; echo bin > "$tmp/natives/lib.so"
ln -s "$tmp/natives" "$tmp/root/game/addons/nat"
printf '/addons/nat\n/addons/fc_weapons\n' > "$tmp/root/game/.gitignore"
g "$tmp/root/game" add -A; g "$tmp/root/game" commit -q -m init

printf 'tg quick game 1 2 7 res://x.tscn --bots 2\n' > "$tmp/presets"
# the fake box run: records what the addon holds when the bench runs it, then lets "another agent" edit the shared checkout
cat > "$tmp/gpu.sh" <<G
#!/usr/bin/env bash
cat "\$GODOT_ROOT/game/addons/fc_weapons/w.txt" >> "$tmp/seen"
echo "root=\$GODOT_ROOT project=\$2" >> "$tmp/seen"
echo dirty >> "$tmp/arena/addons/fc_weapons/w.txt"
echo uid > "$tmp/natives/new\$RANDOM.uid"   # Godot writes a .uid next to a gdextension through the link
[[ -e "$tmp/arena/second" ]] || { echo v2 > "$tmp/arena/addons/fc_weapons/other.txt"; g() { git -C "$tmp/arena" -c user.name=t -c user.email=t@t "\$@"; }; g add -A; g commit -q -m two; touch "$tmp/arena/second"; }
echo 'TICK_PROBE {"ticks": 100, "tick_hz": 60.0, "tick_ms": {"p50": 2.0, "p95": 3.0, "p99": 4.0, "mean": 2.1, "max": 9.0}, "script_ms": {"p50": 1.5}, "cpu_ms_per_tick": 5.0, "rss_mb": 300.0, "rss_peak_mb": 310.0}'
G
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/pin.sh"
chmod +x "$tmp/gpu.sh" "$tmp/pin.sh"
export FROZEN_BENCH_MAX_LOAD=100000  # the runs are fake, the load of this machine is not under test
export FROZEN_BENCH_PRESETS=$tmp/presets GPU_SH=$tmp/gpu.sh NATIVES_PIN_SH=$tmp/pin.sh FROZEN_BENCH_LOGS=$tmp/logs
export FROZEN_BENCH_SNAP_CACHE=$tmp/cache
run() { bash "$bench" tg quick -n 2 --box local --dir "$tmp/root/game" --label L "$@" > "$tmp/out" 2> "$tmp/err"; }

run; rc=$?
check "an addon dirtied and committed during the runs does not refuse them (rc $rc)" "[ $rc -eq 0 ] && grep -q '^FROZEN_BENCH ' '$tmp/out'"
check "both runs saw the pinned rev, not the edits" "[ \"\$(grep -c '^v1\$' '$tmp/seen')\" = 2 ] && ! grep -q 'dirty\|^v2' '$tmp/seen'"
check "the run is handed the snapshot, not the live checkout" "grep -q 'project=game' '$tmp/seen' && ! grep -q 'root=$tmp/root\$' '$tmp/seen'"
check "the fingerprint names the benched repo@rev" "grep -q '\"addons/fc_weapons\": \"arena@$rev1\"' '$tmp/out'"
check "the fingerprint keeps what was linked live" "grep -q 'live_links' '$tmp/out'"
check "a non-git link (natives) written during the runs does not refuse them, it is copied in" "grep -q 'copy:' '$tmp/out'"
check "the snapshot is removed afterwards" "[ -z \"\$(ls -A '$tmp/logs' | grep '^.snap')\" ]"
check "the live checkout is untouched (no staged probe)" "[ ! -e '$tmp/root/game/tools' ]"

# the edit is now committed on arena's local main, but origin/main is still rev1: a bench still sees rev1
echo v1 > "$tmp/arena/addons/fc_weapons/w.txt"
rm -f "$tmp/seen"; run; rc=$?
check "origin/main, not the local checkout, picks the rev (rc $rc)" "[ $rc -eq 0 ] && grep -q '^v1\$' '$tmp/seen'"

FROZEN_BENCH_SNAPSHOT=0 run; rc=$?
check "FROZEN_BENCH_SNAPSHOT=0 benches the live checkout and is refused when it moves (rc $rc)" "[ $rc -eq 4 ]"
exit $fail
