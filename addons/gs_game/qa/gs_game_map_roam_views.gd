extends RefCounted
## The map roam's view filter (gs_game_map_roam.gd, by path: no class_name, so no consumer needs a re-import): which stop
## views look past the map's rim or out of the sky, and are not worth a frame or a judge's look. Reads the roam's
## `_spin`, `_space`, `_cam` and `_eye_pos`, and writes its `_dropped`.

## Share of the fan of rays that may find nothing or sky before a view counts as void.
const VOID_SHARE := 0.34


## One shot per yaw of every stop; a spin stop gets `_spin` evenly spaced yaws. A view looking past the map's rim or from
## inside the sky ([method void_view]) is dropped (a walk stop first turns to a yaw that is not); the plan written holds
## only what was kept, so `<id>_orig` replays the same coordinates. Every shot is kept when the filter would drop them all.
static func stop_shots(roam: Object, stops: Array[Dictionary]) -> Array[Dictionary]:
	var shots: Array[Dictionary] = []
	var all: Array[Dictionary] = []
	var si := 0
	for stop: Dictionary in stops:
		var yaws: Array[float] = [stop.yaw]
		if stop.spin:
			yaws = []
			for k in int(roam._spin):
				yaws.append(float(stop.yaw) + TAU * k / maxf(1.0, float(roam._spin)))
		var eye: Vector3 = roam._eye_pos(stop.pos)
		for yaw in yaws:
			all.append({"pos": eye, "yaw": yaw, "kind": stop.kind, "stop": si})
			var use := yaw
			if void_view(roam, eye, yaw):
				use = NAN
				if not stop.spin:
					for off in [0.5, -0.5, 1.0, -1.0, 1.6, -1.6, PI]:
						if not void_view(roam, eye, yaw + off):
							use = yaw + off
							break
			if not is_nan(use):
				shots.append({"pos": eye, "yaw": use, "kind": stop.kind, "stop": si})
		si += 1
	roam._dropped = 0
	if shots.is_empty():
		return all
	roam._dropped = all.size() - shots.size()
	if shots.size() < all.size():
		print("ROAM: %d of %d views dropped as rim or sky" % [all.size() - shots.size(), all.size()])
	return shots


## Whether the camera at [param eye] facing [param yaw] sits inside a sky hull, or sees mostly void: of a fan of rays below
## the horizon across the frame, more than VOID_SHARE find nothing within the camera's far plane or end on a sky hull
## (gs-map's `hull_kind` meta). At and below the horizon only: an open map rightly shows sky above it, and at a rim the floor
## under the eye catches every ray pitched down, so the horizon row is what finds the void beyond.
static func void_view(roam: Object, eye: Vector3, yaw: float) -> bool:
	var space: PhysicsDirectSpaceState3D = roam._space
	var far: float = roam._cam.far
	var inside := PhysicsPointQueryParameters3D.new()
	inside.position = eye
	for hit: Dictionary in space.intersect_point(inside, 4):
		if is_sky(hit.get("collider")):
			return true
	var lost := 0
	var total := 0
	for dy in [-0.6, -0.3, 0.0, 0.3, 0.6]:
		for pitch in [0.0, -0.12, -0.3]:
			var dir := Basis.from_euler(Vector3(pitch, yaw + dy, 0)) * Vector3.FORWARD
			var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(eye, eye + dir * far))
			total += 1
			if hit.is_empty() or is_sky(hit.get("collider")):
				lost += 1
	return float(lost) / total > VOID_SHARE


static func is_sky(collider: Variant) -> bool:
	return collider is Object and is_instance_valid(collider) and str((collider as Object).get_meta(&"hull_kind", "")) == "sky"
