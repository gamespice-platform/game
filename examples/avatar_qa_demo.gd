extends "res://addons/gs_game/qa/gs_game_avatar_qa_capture.gd"

## The avatar QA demo (docs/visual-qa.md): a box figure, "good" (textured helmet) and "disc" (a flat white disc for one), each with a
## smooth idle, a wave with a planted pop and a clip driving a bone the rig lacks. Expected: good turntable passes, disc fails
## avatar_parts and avatar_placeholder, wave fails smooth_pop, renamed fails smooth_bones. The selftest builds the same figure.

const BONES := [["hips", -1, Vector3(0, 0.95, 0)], ["spine", 0, Vector3(0, 0.3, 0)], ["head", 1, Vector3(0, 0.4, 0)],
	["arm_l", 1, Vector3(-0.25, 0.3, 0)], ["arm_r", 1, Vector3(0.25, 0.3, 0)], ["leg_l", 0, Vector3(-0.12, 0, 0)], ["leg_r", 0, Vector3(0.12, 0, 0)]]
const PARTS := {"hips": [Vector3(0.36, 0.2, 0.2), Vector3(0, 0, 0)], "spine": [Vector3(0.42, 0.45, 0.22), Vector3(0, 0.2, 0)],
	"arm_l": [Vector3(0.1, 0.6, 0.1), Vector3(0, -0.25, 0)], "arm_r": [Vector3(0.1, 0.6, 0.1), Vector3(0, -0.25, 0)],
	"leg_l": [Vector3(0.14, 0.9, 0.14), Vector3(0, -0.48, 0)], "leg_r": [Vector3(0.14, 0.9, 0.14), Vector3(0, -0.48, 0)]}


func _avatars() -> PackedStringArray:
	return PackedStringArray(["good", "disc"])


func _avatar_clips(_id: String) -> PackedStringArray:
	return PackedStringArray(["idle", "wave", "renamed"])


func _spawn(id: String) -> Node3D:
	return build(id == "disc")


func _expect(_id: String) -> Dictionary:
	return {"height_m": 1.95, "parts": ["Helmet", "Body_*"]}


## The figure: a Skeleton3D, one textured box per bone (Body_<bone>), a helmet (a textured sphere, or a flat untextured white disc
## when [param flat_helmet]) and an AnimationPlayer with idle, wave and renamed.
static func build(flat_helmet := false) -> Node3D:
	var figure := Node3D.new()
	figure.name = "Figure"
	var sk := Skeleton3D.new()
	sk.name = "Skeleton3D"
	figure.add_child(sk)
	for b: Array in BONES:
		var i := sk.add_bone(b[0])
		sk.set_bone_parent(i, b[1])
		# Rest is a T-pose (arms out, as in real rigs); the figure stands posed with its arms down, so only an unposed rig is at rest.
		var arm := -90.0 if b[0] == "arm_l" else (90.0 if b[0] == "arm_r" else 0.0)
		sk.set_bone_rest(i, Transform3D(Basis(Vector3.BACK, deg_to_rad(arm)), b[2]))
		sk.set_bone_pose_position(i, b[2])
		sk.set_bone_pose_rotation(i, Quaternion.IDENTITY)
	var skin := checker()
	for bone: String in PARTS:
		_part(sk, bone, "Body_" + bone, _box(PARTS[bone][0]), PARTS[bone][1], skin)
	var helmet: Mesh
	var helmet_mat := skin
	if flat_helmet:
		var disc := CylinderMesh.new()
		disc.top_radius = 0.16
		disc.bottom_radius = 0.16
		disc.height = 0.01
		helmet = disc
		helmet_mat = StandardMaterial3D.new()
		helmet_mat.albedo_color = Color.WHITE
	else:
		var ball := SphereMesh.new()
		ball.radius = 0.15
		ball.height = 0.3
		helmet = ball
	_part(sk, "head", "Helmet", helmet, Vector3(0, 0.15, 0), helmet_mat)
	var player := AnimationPlayer.new()
	player.name = "AnimationPlayer"
	figure.add_child(player)
	var lib := AnimationLibrary.new()
	lib.add_animation("idle", _clip("spine", [[0.0, 0.0], [0.5, 8.0], [1.0, 0.0], [1.5, -8.0], [2.0, 0.0]], Animation.LOOP_LINEAR))
	lib.add_animation("wave", _clip("arm_r", [[0.0, 0.0], [0.5, 60.0], [31.0 / 60.0, 100.0], [32.0 / 60.0, 61.0], [1.0, 120.0]]))
	lib.add_animation("renamed", _clip("arm_right", [[0.0, 0.0], [1.0, 30.0]]))
	player.add_animation_library("", lib)
	return figure


## A grey checker texture material, so a part counts as textured.
static func checker() -> StandardMaterial3D:
	var image := Image.create(8, 8, false, Image.FORMAT_RGB8)
	for x in 8:
		for y in 8:
			image.set_pixel(x, y, Color(0.7, 0.6, 0.5) if (x + y) % 2 == 0 else Color(0.35, 0.3, 0.25))
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = ImageTexture.create_from_image(image)
	return mat


static func _box(size: Vector3) -> BoxMesh:
	var box := BoxMesh.new()
	box.size = size
	return box


static func _part(sk: Skeleton3D, bone: String, part: String, mesh: Mesh, at: Vector3, mat: Material) -> void:
	var attach := BoneAttachment3D.new()
	attach.bone_name = bone
	sk.add_child(attach)
	var mi := MeshInstance3D.new()
	mi.name = part
	mi.mesh = mesh
	mi.position = at
	mi.material_override = mat
	attach.add_child(mi)


# A rotation track about Z on [param bone], keys [seconds, degrees], linear.
static func _clip(bone: String, keys: Array, loop := Animation.LOOP_NONE) -> Animation:
	var anim := Animation.new()
	var t := anim.add_track(Animation.TYPE_ROTATION_3D)
	anim.track_set_path(t, NodePath("Skeleton3D:" + bone))
	for k: Array in keys:
		anim.rotation_track_insert_key(t, float(k[0]), Quaternion(Vector3.BACK, deg_to_rad(float(k[1]))))
	anim.length = float(keys[-1][0])
	anim.loop_mode = loop
	return anim
