extends Node

## The avatar, animation and view-model checks (docs/visual-qa.md) on synthetic cases: smooth, spiked, stepped, fast, looping and
## broken pose tracks; the demo figure sampled through its AnimationPlayer; textured, flat-blue, bare, disc-helmet and mis-sized
## avatars; a held rifle against a hand off the grip, an oversized stock, a turned barrel, a second weapon and a floating part.

const SMOOTH := preload("res://addons/gs_game/qa/gs_game_anim_smoothness.gd")
const AVATAR := preload("res://addons/gs_game/qa/gs_game_avatar_check.gd")
const VIEWMODEL := preload("res://addons/gs_game/qa/gs_game_viewmodel_check.gd")
const DEMO := preload("res://examples/avatar_qa_demo.gd")
const CHECKS := 42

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
	await get_tree().process_frame
	_smoothness()
	_sampled()
	await _avatars()
	await _viewmodel()
	_check(_passed + _failed == CHECKS - 1, "ran %d checks" % CHECKS)
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


static func row(rows: Array[Dictionary], check: String) -> Dictionary:
	for r in rows:
		if r["check"] == check:
			return r
	return {}


func _failing(rows: Array[Dictionary], check: String) -> bool:
	var r := row(rows, check)
	return not r.is_empty() and not bool(r["pass"])


func _passing(rows: Array[Dictionary], check: String) -> bool:
	var r := row(rows, check)
	return not r.is_empty() and bool(r["pass"]) and not r.get("skip", false)


# One bone ("arm") turning about Z through [param degrees], one frame each.
static func track(degrees: Array) -> Array:
	var out: Array = []
	for d: Variant in degrees:
		out.append([Quaternion(Vector3.BACK, deg_to_rad(float(d)))])
	return out


static func ramp(frames: int, step: float) -> Array:
	var out: Array = []
	for i in frames:
		out.append(step * i)
	return out


func _smoothness() -> void:
	var names := PackedStringArray(["arm"])
	var rows := SMOOTH.evaluate(track(ramp(60, 3.0)), names, 60.0, {})
	_check(_passing(rows, "smooth_pop") and _passing(rows, "smooth_snap") and _passing(rows, "smooth_bones"), "steady 3 deg/frame turn passes")
	_check(_passing(SMOOTH.evaluate(track(ramp(60, 15.0)), names, 60.0, {}), "smooth_pop"), "fast but steady 15 deg/frame is no pop")
	var spike := ramp(60, 1.0)
	spike[30] = 50.0
	rows = SMOOTH.evaluate(track(spike), names, 60.0, {})
	_check(_failing(rows, "smooth_pop") and "frame 30" in str(row(rows, "smooth_pop")["note"]), "one-frame spike pops at frame 30")
	var step := ramp(60, 0.5)
	for i in range(31, 60):
		step[i] = float(step[i]) + 25.0
	rows = SMOOTH.evaluate(track(step), names, 60.0, {})
	_check(_failing(rows, "smooth_snap") and "frame 31" in str(row(rows, "smooth_snap")["note"]), "25 deg step in a slow turn snaps into frame 31")
	_check(_passing(SMOOTH.evaluate(track(spike), names, 60.0, {"fast": true}), "smooth_pop"), "the 20 deg spike passes on a fast clip (tolerance 2)")
	var big := ramp(60, 1.0)
	big[30] = 60.0
	_check(_failing(SMOOTH.evaluate(track(big), names, 60.0, {"fast": true}), "smooth_pop"), "a 30 deg spike still pops on a fast clip")
	_check(row(SMOOTH.evaluate(track(spike), names, 60.0, {"smooth_pop_deg": 0}), "smooth_pop").get("skip", false), "smooth_pop_deg 0 is off")
	_check(_passing(SMOOTH.evaluate(track(spike), names, 60.0, {"smooth_pops_allowed": 2}), "smooth_pop"), "smooth_pops_allowed lets planted frames through")
	rows = SMOOTH.evaluate(track(ramp(60, 3.0)), names, 60.0, {"smooth_max_dps": 120})
	_check(_failing(rows, "smooth_speed"), "180 deg/s over a 120 deg/s cap fails")
	_check(_passing(SMOOTH.evaluate(track(ramp(30, 2.0)), names, 60.0, {"loop": false}), "smooth_snap"), "an open 0..58 deg clip has no seam")
	_check(_failing(SMOOTH.evaluate(track(ramp(30, 2.0)), names, 60.0, {"loop": true}), "smooth_snap"), "the same clip looping snaps at its seam")
	var start: Array = [0.0]
	for i in 30:
		start.append(10.0 + i)
	_check(_failing(SMOOTH.evaluate(track(start), names, 60.0, {"loop": false}), "smooth_snap"), "a 10 deg step into frame 1 with no lead snaps")
	var lead: Array = track([-10.0])[0]
	_check(_passing(SMOOTH.evaluate(track(start), names, 60.0, {"loop": false}, PackedStringArray(), lead), "smooth_snap"), "the same step after a 10 deg lead step is the motion going on")
	_check(_failing(SMOOTH.evaluate(track(start), names, 60.0, {"loop": false}, PackedStringArray(), track([0.0])[0]), "smooth_snap"), "a still lead keeps the snap")
	rows = SMOOTH.evaluate(track(ramp(10, 1.0)), names, 60.0, {"bones": ["arm", "tail"]}, PackedStringArray(["wing"]))
	_check(_failing(rows, "smooth_bones") and "tail" in str(row(rows, "smooth_bones")["note"]) and "wing" in str(row(rows, "smooth_bones")["note"]), "missing named and track bones fail")
	var broken := track(ramp(10, 1.0))
	broken[4] = [Quaternion(0, 0, 0, 2)]
	_check(_failing(SMOOTH.evaluate(broken, names, 60.0, {"smooth_pop_deg": 0}), "smooth_bones"), "an unnormalized rotation is a broken frame")


func _sampled() -> void:
	var figure := DEMO.build()
	add_child(figure)
	var player := figure.get_node("AnimationPlayer") as AnimationPlayer
	var sk := figure.get_node("Skeleton3D") as Skeleton3D
	var names := PackedStringArray()
	for b in sk.get_bone_count():
		names.append(sk.get_bone_name(b))
	var idle := SMOOTH.sample(player, "idle", sk, 60.0)
	_check(idle.size() == 121, "idle samples 121 frames (got %d)" % idle.size())
	_check(_passing(SMOOTH.evaluate(idle, names, 60.0, {"loop": true}), "smooth_pop"), "the demo idle is smooth")
	var wave := SMOOTH.evaluate(SMOOTH.sample(player, "wave", sk, 60.0), names, 60.0, {})
	_check(_failing(wave, "smooth_pop") and "arm_r" in str(row(wave, "smooth_pop")["note"]), "the demo wave pops on arm_r")
	_check(SMOOTH.track_bones(player.get_animation("renamed"), sk) == PackedStringArray(["arm_right"]), "renamed drives arm_right, which the rig lacks")
	figure.free()


func _avatars() -> void:
	var want := {"height_m": 1.95, "parts": ["Helmet", "Body_*"]}
	var good := DEMO.build()
	add_child(good)
	await _settle()
	var rows := AVATAR.inspect(good, want)
	var bad := PackedStringArray()
	for r in rows:
		if not r["pass"]:
			bad.append("%s %s" % [r["check"], r["note"]])
	_check(bad.is_empty() and _passing(rows, "avatar_height"), "the textured figure passes every avatar row %s" % str(bad))
	var body := good.find_child("Body_spine", true, false) as MeshInstance3D
	var blue := StandardMaterial3D.new()
	blue.albedo_color = Color(0.1, 0.2, 0.9)
	body.material_override = blue
	rows = AVATAR.inspect(good, want)
	_check(_failing(rows, "avatar_placeholder") and "Body_spine" in str(row(rows, "avatar_placeholder")["note"]), "a flat blue body is a placeholder")
	_check(_failing(rows, "avatar_parts"), "the flat blue part fails avatar_parts")
	_check(_passing(AVATAR.inspect(good, {"flat_ok": ["Body_spine"]}), "avatar_placeholder"), "flat_ok allows a flat-shaded part")
	var named := DEMO.checker().duplicate() as StandardMaterial3D
	named.resource_name = "02___Default"
	body.material_override = named
	_check(_passing(AVATAR.inspect(good, want), "avatar_placeholder"), "a textured material an exporter named Default is not a placeholder")
	blue.resource_name = "02___Default"
	body.material_override = blue
	_check(_failing(AVATAR.inspect(good, want), "avatar_placeholder"), "an untextured material named Default still fails")
	body.material_override = null
	_check(_failing(AVATAR.inspect(good, want), "avatar_materials"), "a surface without material fails")
	body.material_override = DEMO.checker()
	_check(_failing(AVATAR.inspect(good, {"height_m": 1.2}), "avatar_height"), "1.93 m against an expected 1.2 m fails")
	good.scale = Vector3.ONE * 1.3
	await _settle()
	_check(_failing(AVATAR.inspect(good, {}), "avatar_scale"), "scale 1.3 fails")
	_check(row(AVATAR.inspect(good, {"scale_tolerance": 0}), "avatar_scale").get("skip", false), "scale_tolerance 0 is off")
	good.free()
	var disc := DEMO.build(true)
	add_child(disc)
	await _settle()
	rows = AVATAR.inspect(disc, want)
	_check(_failing(rows, "avatar_parts") and "Helmet flat" in str(row(rows, "avatar_parts")["note"]), "a white disc helmet is flat")
	_check(_failing(rows, "avatar_placeholder") and "#ffffff" in str(row(rows, "avatar_placeholder")["note"]), "the white disc is untextured")
	disc.free()
	var empty := Node3D.new()
	add_child(empty)
	_check(_failing(AVATAR.inspect(empty, {}), "avatar_meshes"), "an avatar with no meshes fails")
	empty.free()


# Bone attachments follow their skeleton one frame late.
func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame


# A rifle held 0.6 m ahead, the right hand bone on its grip.
func _rifle(cam: Camera3D, id := "Rifle") -> Node3D:
	var gun := Node3D.new()
	gun.name = id
	cam.add_child(gun)
	gun.position = Vector3(0.18, -0.2, -0.6)
	var body := MeshInstance3D.new()
	body.name = "Body"
	body.mesh = DEMO._box(Vector3(0.05, 0.09, 0.6))
	gun.add_child(body)
	var mag := MeshInstance3D.new()
	mag.name = "Mag"
	mag.mesh = DEMO._box(Vector3(0.04, 0.12, 0.06))
	mag.position = Vector3(0, -0.1, 0)
	gun.add_child(mag)
	return gun


func _viewmodel() -> void:
	var cam := Camera3D.new()
	cam.fov = 75.0
	add_child(cam)
	cam.make_current()
	var gun := _rifle(cam)
	var arms := Node3D.new()
	arms.name = "Arms"
	cam.add_child(arms)
	var sk := Skeleton3D.new()
	arms.add_child(sk)
	sk.add_bone("hand_r")
	sk.set_bone_pose_position(0, gun.position + Vector3(0, -0.06, 0.05))
	await get_tree().process_frame
	var lim := {"hand_bones": ["hand_r"]}
	var rows := VIEWMODEL.inspect(cam, [gun] as Array[Node3D], arms, lim)
	var bad := PackedStringArray()
	for r in rows:
		if not r["pass"]:
			bad.append("%s %s" % [r["check"], r["note"]])
	_check(bad.is_empty() and _passing(rows, "vm_grip") and _passing(rows, "vm_screen") and _passing(rows, "vm_aim"), "the held rifle passes %s" % str(bad))
	sk.set_bone_pose_position(0, gun.position + Vector3(0.3, 0, 0))
	_check(_failing(VIEWMODEL.inspect(cam, [gun] as Array[Node3D], arms, lim), "vm_grip"), "a hand 0.3 m off the rifle fails the grip")
	sk.set_bone_pose_position(0, gun.position + Vector3(0, -0.06, 0.05))
	var stock := MeshInstance3D.new()
	stock.mesh = DEMO._box(Vector3(0.8, 0.8, 0.3))
	stock.position = Vector3(0, 0, 0.2)
	gun.add_child(stock)
	_check(_failing(VIEWMODEL.inspect(cam, [gun] as Array[Node3D], arms, lim), "vm_screen"), "an oversized stock covers too much of the view")
	stock.free()
	gun.rotation.y = deg_to_rad(90.0)
	_check(_failing(VIEWMODEL.inspect(cam, [gun] as Array[Node3D], arms, lim), "vm_aim"), "a barrel turned 90 deg fails the aim range")
	gun.rotation.y = 0.0
	var spare := _rifle(cam, "Spare")
	_check(_failing(VIEWMODEL.inspect(cam, [gun, spare] as Array[Node3D], arms, lim), "vm_weapons"), "a second drawn weapon fails")
	spare.visible = false
	_check(_passing(VIEWMODEL.inspect(cam, [gun, spare] as Array[Node3D], arms, lim), "vm_weapons"), "a hidden spare does not count")
	var scope := MeshInstance3D.new()
	scope.name = "Scope"
	scope.mesh = DEMO._box(Vector3(0.04, 0.04, 0.1))
	scope.position = Vector3(0, 0.6, 0)
	gun.add_child(scope)
	rows = VIEWMODEL.inspect(cam, [gun] as Array[Node3D], arms, lim)
	_check(_failing(rows, "vm_float") and "Scope" in str(row(rows, "vm_float")["note"]), "a scope 0.6 m above the rifle floats")
	_check(row(VIEWMODEL.inspect(cam, [gun] as Array[Node3D], arms, {"float_m": 0}), "vm_float").get("skip", false), "float_m 0 is off")
	cam.free()
