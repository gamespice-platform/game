class_name GSGameGpuMem
extends RefCounted

## The GPU memory a bench reports next to its frame times: what the renderer holds for textures, buffers and the total, in MB.
## A bench's `PERF` line (and a sidecar) merges [method snapshot] in, so `tools/perf_budget.sh` shows `texture_mb`, `buffer_mb` and
## `video_mb` per case without budgeting them (they are not in `PERF_METRICS` unless a game adds them), which is how a texture
## compression change is priced (fc-weapons: 2 GB of texture memory). Headless has no renderer, so every value reads 0 there.
## [method from_bytes] takes the raw byte counts as parameters so the selftest can feed it.

const KEYS: PackedStringArray = ["texture_mb", "buffer_mb", "video_mb"]
const MB := 1048576.0


## The renderer's texture, buffer and total video memory now, in MB.
static func snapshot() -> Dictionary:
	return from_bytes(
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED))


## The three byte counts as {texture_mb, buffer_mb, video_mb}, rounded to 0.1 MB.
static func from_bytes(texture_bytes: int, buffer_bytes: int, video_bytes: int) -> Dictionary:
	return {
		"texture_mb": snappedf(texture_bytes / MB, 0.1),
		"buffer_mb": snappedf(buffer_bytes / MB, 0.1),
		"video_mb": snappedf(video_bytes / MB, 0.1),
	}


## Adds the snapshot's keys to [param d] (a PERF dictionary) and returns it.
static func merge_into(d: Dictionary) -> Dictionary:
	d.merge(snapshot(), true)
	return d
