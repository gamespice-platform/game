extends Node

## GSGameGpuMem: bytes to rounded MB, the key set, merge_into, and a live snapshot that carries the three keys as non-negative numbers.

var _passed := 0
var _failed := 0


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		print("  FAIL  %s" % what)


func _ready() -> void:
	var G := GSGameGpuMem
	var d := G.from_bytes(1048576 * 2027, 1048576 * 3, 1048576 * 2199)
	_check(d["texture_mb"] == 2027.0 and d["video_mb"] == 2199.0 and d["buffer_mb"] == 3.0, "whole megabytes pass through")
	_check(G.from_bytes(1572864, 0, 0)["texture_mb"] == 1.5, "1.5 MiB reads 1.5")
	_check(G.from_bytes(0, 0, 0)["video_mb"] == 0.0, "zero bytes read 0 (headless)")
	_check(d.size() == 3 and PackedStringArray(d.keys()) == G.KEYS, "exactly the three keys, in KEYS order")
	var s := G.snapshot()
	var ok := true
	for k in G.KEYS:
		ok = ok and s.has(k) and (s[k] is float) and float(s[k]) >= 0.0
	_check(ok, "a live snapshot has the three keys as non-negative numbers")
	var perf := {"p50_ms": 6.5, "texture_mb": -1.0}
	G.merge_into(perf)
	_check(perf["p50_ms"] == 6.5 and perf["texture_mb"] >= 0.0 and perf.has("video_mb"), "merge_into adds the keys, overwrites a stale one, keeps the rest")
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)
