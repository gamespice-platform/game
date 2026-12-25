extends RefCounted
## The map roam's view filter (gs_game_map_roam.gd, by path: no class_name, so no consumer needs a re-import): which stop
## views look past the map's rim or out of the sky, and are not worth a frame or a judge's look. Reads the roam's
## `_space` and `_cam`.

## Share of the fan of rays that may find nothing or sky before a view counts as void.
const VOID_SHARE := 0.34


## Whether the camera at [param eye] facing [param yaw] sits inside a sky hull, or sees mostly void: of a fan of rays below the horizon,
## more than VOID_SHARE find nothing within the far plane or end on a sky hull (gs-map's `hull_kind` meta). Below the horizon only:
## an open map rightly shows sky above it, and at a rim the downward rays are what find the void.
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
