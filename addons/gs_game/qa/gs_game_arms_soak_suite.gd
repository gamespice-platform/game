extends GSGameCheckSuite
## A game's headless arms-gate suite (docs/real-match.md, "Arms gate"): runs the game's own real-match capture, tools/real_match.gd, headless
## with only the weapon-swap soak clip, so its real client, its real loadout and its real swap path (the _swap_to the game overrides) are
## what is measured. Every swap's REALMATCH_ARMS line must be ok (geometry coverage, near plane, drift from the weapon's first draw, held
## weapon on screen), and at least [member min_swaps] must have been measured.
##
## A game's suite is examples/headless_arms_soak.tscn with this script as its root, listed in game.sh SUITES. The swap count is
## REAL_MATCH_SOAK from tools/real_match.conf (the GPU capture's count, so both soak the same); user args after `--` go to the capture
## (`-- --soak-seed=7` replays an order, `--maps=x` picks a map).
##
## The capture runs in a second process because GSGameRealMatch is a SceneTree: it cannot run inside this suite's tree. Headless it saves
## no frames and measures no pixels, only geometry.

## The game's capture script.
@export var capture_script := "res://tools/real_match.gd"
## Fewest measured swaps that pass (the GPU capture's gs_game_arms_gate.py --soak-min).
@export var min_swaps := 20
## Seconds the capture may take before it is killed.
@export var seconds := 600

const CONF := "res://tools/real_match.conf"


func _ready() -> void:
	var soak := _conf_int("REAL_MATCH_SOAK")
	if not _check(soak >= min_swaps, "tools/real_match.conf sets REAL_MATCH_SOAK >= %d" % min_swaps, "it is %d" % soak):
		_report()
		return
	var args := PackedStringArray(["--clips=swap_soak", "--soak=%d" % soak, "--map-count=1", "--out=%s" % _out_dir()])
	args.append_array(OS.get_cmdline_user_args())
	var run: Array = await _capture(args)
	var code: int = run[0]
	var text: String = run[1]
	var measured := 0
	var bad := PackedStringArray()
	for line in text.split("\n"):
		if not line.begins_with("REALMATCH_ARMS "):
			continue
		var s: Variant = JSON.parse_string(line.trim_prefix("REALMATCH_ARMS "))
		if not s is Dictionary or str(s.get("clip", "")) != "swap_soak":
			continue
		measured += 1
		if not bool(s.get("ok", false)):
			bad.append("%s swap %d %s slot %s (%s, %s%s): %s" % [str(s.get("item", "")), int(s.get("frame", -1)), str(s.get("weapon", "")), str(s.get("slot", "")),
				str(s.get("how", "")), str(s.get("stance", "")), ", aiming" if bool(s.get("ads", false)) else "", str(s.get("why", ""))])
	for line in text.split("\n"):
		if line.contains("swap_soak") and (line.contains("--soak-seed") or line.contains("could not") or line.contains("not ready")):
			print("  capture: " + line.strip_edges())
	for b in bad:
		print("  over a limit: " + b)
	# An arms failure is what makes the capture exit 1; any other exit is its own failure, shown by the capture's last lines.
	if bad.is_empty():
		_check(code == 0, "the capture exits 0", "exit %d; its last lines:\n%s" % [code, _last_lines(text, 20)])
	_check(measured >= min_swaps, "the soak measured %d swaps or more" % min_swaps, "it measured %d" % measured)
	_check(bad.is_empty(), "every soak swap is within the arms gate's limits", "%d of %d swaps are over a limit (listed above)" % [bad.size(), measured])
	print("arms soak: %d swaps measured, %d over a limit" % [measured, bad.size()])
	_report(4)


func _conf_int(key: String) -> int:
	var f := FileAccess.open(CONF, FileAccess.READ)
	if f == null:
		return 0
	var value := 0
	for line in f.get_as_text().split("\n"):
		var l := line.strip_edges()
		if l.begins_with(key + "="):
			value = l.trim_prefix(key + "=").trim_prefix("\"").trim_suffix("\"").to_int()
	return value


func _out_dir() -> String:
	return ProjectSettings.globalize_path("user://arms_soak")


## Runs the capture in a fresh headless process: [exit code, stdout + stderr]. Output is drained while it runs (a full pipe blocks the
## child); coreutils timeout and this loop's own deadline both bound it.
func _capture(args: PackedStringArray) -> Array:
	var exe := OS.get_executable_path()
	var cmd := PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), "-s", capture_script, "--"])
	cmd.append_array(args)
	for wrapper: String in ["/usr/bin/timeout", "/bin/timeout"]:
		if FileAccess.file_exists(wrapper):
			var outer := PackedStringArray(["--kill-after=10", str(seconds), exe])
			outer.append_array(cmd)
			exe = wrapper
			cmd = outer
			break
	print("arms soak: %s %s" % [capture_script, " ".join(args)])
	var proc := OS.execute_with_pipe(exe, cmd, false)
	if proc.is_empty():
		return [-1, "could not start %s" % exe]
	var pid: int = proc["pid"]
	var pipes: Array[FileAccess] = [proc["stdio"], proc["stderr"]]
	var bytes: Array[PackedByteArray] = [PackedByteArray(), PackedByteArray()]
	var deadline := Time.get_ticks_msec() + (seconds + 30) * 1000
	var hung := false
	while OS.is_process_running(pid):
		_drain(pipes, bytes)
		if Time.get_ticks_msec() > deadline:
			OS.kill(pid)
			hung = true
			break
		await get_tree().create_timer(0.1).timeout
	_drain(pipes, bytes)
	var code := -1 if hung else OS.get_process_exit_code(pid)
	return [code, bytes[0].get_string_from_utf8() + "\n" + bytes[1].get_string_from_utf8()]


func _drain(pipes: Array[FileAccess], bytes: Array[PackedByteArray]) -> void:
	for i in pipes.size():
		while true:
			var chunk := pipes[i].get_buffer(65536)
			if chunk.is_empty():
				break
			bytes[i].append_array(chunk)


func _last_lines(text: String, n: int) -> String:
	var lines := text.strip_edges().split("\n")
	return "\n".join(lines.slice(maxi(0, lines.size() - n)))
