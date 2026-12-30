<p align="right"><a href="../README.md">← Back to README</a></p>

# Visual QA: does it look like a real game?

The family's loop for weapons, avatars and NPCs: one test scene per item, a first-person camera and two outside cameras (a teammate behind-right, an opponent in front), every frame captured at 60 fps, contact sheets, a clip per animation that plays every frame in the nightly viewer, a numeric pre-filter per clip, and a fresh judge (below) whose verdict is the only thing that says a clip is done. Findings go to nightly notes and items; re-capture until the judge says production_ready. FC (Fatal Contact) ran the pilot (game-fatal-contact `docs/anim-review.md`) and now runs on this harness.

Nothing here ships in a pack, so none of it bumps the API level.

## The pieces

| File | What |
| --- | --- |
| `addons/gs_game/qa/gs_game_visual_qa_capture.gd` | `GSGameVisualQaCapture`, a `SceneTree` script: the capture scene contract. A game extends it and overrides the hooks |
| `addons/gs_game/qa/gs_game_visual_qa_views.gd` | `GSGameVisualQaViews`: the behind-right and opponent cameras as SubViewports of the game's world, `place(feet, yaw)`, `save(dir, i, first_person)` (f/t/o jpgs), `tag_layers` |
| `addons/gs_game/tools/gs_game_visual_qa_shot.sh` | the on-box half: runs the capture under xvfb at `--fixed-fps`, makes the sheets and the side-by-side clip (into `--clip-dir`, default `--out`), drops the frames |
| `addons/gs_game/tools/gs_game_visual_qa.sh` | the driver: routes the shot tool to a GPU box (`gpu.sh shot --route --pull`), falls back to `heavy`, files the clips, writes `report.md` |
| `addons/gs_game/tools/gs_game_visual_qa_post.sh` | posts clips (with `fps`, frames and verdict in `--metrics`) and first-person sheets to a nightly review item |
| `examples/visual_qa_demo.gd` | a runnable capture (a capsule with a nose turning and walking a circle, plus a clip that skips): copy it to start |
| `examples/headless_visual_qa.tscn` | the suite for the plan filter, the plan lines, the verdict, the T-pose distance and the camera placement |
| `addons/gs_game/tools/gs_game_scene_matrix{.sh,.py}` | the scene matrix gate: every avatar, weapon and NPC clip a game uses against the pairs its capture scenes plan ([below](#the-scene-matrix)); `gs_game_scene_matrix_test.py` is its unit test |
| `addons/gs_game/qa/gs_game_avatar_qa_capture.gd` | the avatar capture: a turntable and each clip per avatar, with the avatar and smoothness rows ([below](#avatar-animation-and-view-model-checks)); `examples/avatar_qa_demo.gd` runs it |
| `addons/gs_game/qa/gs_game_{avatar_check,anim_smoothness,viewmodel_check}.gd` | the avatar, non-smooth animation and first-person view-model rows; `examples/headless_avatar_qa.tscn` is their suite |
| `addons/gs_game/tools/gs_game_qa_results.py`, `gs_game_qa_nightly.sh` | the checks' JSON results, exit code and Nightly note; the scheduled run (`gs_game_qa_results_test.py` is the unit test) |

## Adopting it in a game (a few minutes)

1. `tools/visual_qa.gd`:

```gdscript
extends GSGameVisualQaCapture

var _avatar: Node3D

func _items() -> PackedStringArray:
	return PackedStringArray(["soldier"])

func _clips(_item: String) -> PackedStringArray:
	return PackedStringArray(["idle", "walk", "run", "jump"])

func _stage(item: String, clip: String) -> GSResult:
	if _avatar == null:
		_avatar = (load("res://avatars/%s.tscn" % item) as PackedScene).instantiate()
		root.add_child(_avatar)
	var player := _avatar.find_child("AnimationPlayer") as AnimationPlayer
	if not player.has_animation(clip):
		return GSResult.fail(GSError.CODE_INVALID, "no %s clip" % clip)
	player.play(clip)
	player.pause()
	return GSResult.success(clip)

func _subject(_item: String) -> Node3D:
	return _avatar

func _drive(_item: String, _clip: String, t: float, _frame: int) -> void:
	(_avatar.find_child("AnimationPlayer") as AnimationPlayer).seek(t, true)
```

2. `tools/visual_qa_shot.sh` (gpu.sh runs only a game's `tools/*.sh`):

```bash
#!/usr/bin/env bash
exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_visual_qa_shot.sh" --script tools/visual_qa.gd -- "$@"
```

3. Run it as gamedev from the checkout or a `~/wt` worktree, in the background (one item and clip takes a minute or two on a box). A worktree lacks the gitignored addon links of the checkout (`addons/gs_core` and the rest, "Could not resolve class" in the capture), so link them from `/home/gamedev/projects/godot/<repo>/addons/<name>` first; the shot tool completes the import itself ([below](#a-complete-import-first)). Make sure `screenshots/` belongs to gamedev, or gpu.sh's copy back fails on chgrp. The tool's own end-to-end proof is `tools/visual_judge_proof_shot.sh` (clip `pop` has a planted teleport and floating face box, clip `turn` has none):

```bash
sudo -u gamedev bash addons/gs_game/tools/gs_game_visual_qa.sh --shot tools/visual_qa_shot.sh --fresh soldier -- --only soldier --clips walk
```

4. Read `screenshots/visual_qa/report.md`, then the sheets (below), then post: `nightly review new "<Game> visual QA <date>" --key <game>-visual-qa-<date>` once, and `bash addons/gs_game/tools/gs_game_visual_qa_post.sh <key> [--fails] [--variant before|after]`.

Add `screenshots/` to `.gitignore` if it is not there.

## A complete import first

The shot tool renders only a project whose import is complete. Godot writes its class cache long before the last output, so an import that was cut short looks finished, and the capture then films a match with no weapon models. `gs_game_import_ready.py` therefore checks that every output named by an `*.import` file exists, that every `.glb` has an `.import` file, and that the class cache is there. If some are missing, it hard-links those another copy of the same game on the box already has (same source md5, import settings and output md5), then runs the import until none is missing. The copy keeps its `.godot/`, so the next capture starts at once.

If the import cannot be completed, nothing is rendered: the tool prints `VISUALQA_SETUP_FAILED import incomplete: N sources ...`, names the first missing files and exits 77, and `gs_game_real_match.sh` stops there without running a gate or a judge. Run it again to resume. `python3 addons/gs_game/tools/gs_game_import_ready.py --check` in a project folder only counts.

## The capture scene contract

`GSGameVisualQaCapture` builds on the first frame (`_initialize` runs before the tree is ready), then for each (item, clip) after `--only` and `--clips`: `watch_cameras` (the three views count as cameras for gs-player-char's figure level of detail, `GSHumanoidFrames.watchers`, so a figure only the behind or opponent view sees is not stepped as off-screen and caught up at a multiplied turn cap; a no-op without gs-player-char), `_stage`, `_warmup_frames` frames, one staged draw so the outside views have caught up, then `round(_seconds * fps)` frames. Each frame: `_drive(item, clip, t, frame)`, then just before the draw `_before_draw`, `_place_first_person` and the outside cameras' `place` at the subject's feet and yaw, a `GSClipMetrics` pose sample of `_skeleton` and the T-pose count; after the draw all three views are saved to `<out>/<item>/_frames/<clip>/{f,t,o}_NNN.jpg`. Then one line per clip:

`VISUALQA {"item","clip","fps","frames","pass","fail":["check value (limit x) note"],"worst":{check: value},"checks":[rows]}`, or `VISUALQA {"item","clip","status":"skip","why"}` when `_stage` fails (shown as N/A). `VISUALQA_DONE` ends the run; exit 1 if a frame could not be saved.

| Hook | Default | Override when |
| --- | --- | --- |
| `_items()`, `_clips(item)` | none | always |
| `_build()` | `build_stage()`: a 40 m grid floor at y 0, a sun with shadows, a plain sky, a current first-person `Camera3D` | the game's own client or map must stand around the subject (FC builds its offline client) |
| `_stage(item, clip) -> GSResult` | fails (unsupported) | always: spawn or reuse the subject, ready the clip; fail with the reason when the item has no such clip |
| `_subject(item) -> Node3D` | null | always: its position is the feet, its Y rotation the facing (-Z forward) |
| `_skeleton(item)` | the first `Skeleton3D` under the subject | several skeletons (pick the body, not the arms) |
| `_seconds`, `_warmup_frames` | 2.0 s, 2 frames | per clip length, streaming assets |
| `_drive(item, clip, t, frame)` | nothing | always: seek (`AnimationPlayer.seek(t, true)`), never let it play on its own, so reruns draw the same frames; or press the real input actions for movement clips |
| `_grounded(item, clip, t)` | true | jumps (the floor check skips airborne frames) |
| `_before_draw(item, clip, frame)` | nothing | hide your own body from the first-person camera |
| `_place_first_person(item)` | eyes at 1.6 m, looking down-forward | the game has its own player camera |
| `_checks(item, clip, rows)` | rows unchanged | add the game's own rows: grip distance, muzzle offset, held-item offset |

Args after `--`: `--out DIR` (default `screenshots/visual_qa`), `--fps N` (60), `--only a,b`, `--clips a,b` (`--anims` too), `--limits res://x.json` (a `GSClipMetrics.limits_for` file; add `"tpose_frames"` to allow some rest-pose frames), `--list` (print the plan as `VISUALQA_PLAN {"scene","item","clip"}` lines and quit: no stage, no frames, so `_items` and `_clips` must name things without loading them). Layers: the outside cameras draw everything but layers 18 and 20 (bits 17 and 19); put the first-person arms there with `GSGameVisualQaViews.tag_layers(arms, 1 << 17)`, and your own body on another layer the first-person camera culls.

A game that already has its own capture scene (FC's `tools/anim_review.gd`) can skip the class and use only `GSGameVisualQaViews` and the shot tool: anything that writes `<out>/<item>/_frames/<clip>/{f,t,o}_NNN.jpg` (or `fp_<clip>` folders) gets the sheets and clips. Its own log lines survive the shot tool's filter with `--keep REGEX`, and the driver's `--no-report` leaves `report.md` to it.

## The scene matrix

`tools/scene_matrix.preset.json` in a game lists what the game uses and which scenes capture it; `bash addons/gs_game/tools/gs_game_scene_matrix.sh` from the game root runs each scene with `--list` (through `heavy --lane check`), crosses the plans with the inventory, writes `tools/scene_matrix.json` (inventory, every pair with the scenes that cover it, waivers, evidence, per-category summary) and `.godot/scene_matrix/report.md`, and prints one `SCENEMATRIX {json}` line. Exit 0 when every used pair has a scene or a waiver, 1 when one has neither, 2 on a bad preset, 3 when a scene's `--list` failed.

```json
{"game": "fc",
 "categories": {
  "avatar": {"items": [{"from": "gd_const", "file": "game/fc_avatars.gd", "name": "BODIES"}],
             "clips": [{"from": "literal", "values": ["idle", "walk", "run"]}], "scene_item": "avatar_{id}"},
  "weapon": {"items": [{"from": "glob", "glob": "addons/fc_weapons/weapons/*.tres", "exclude": ["fists"]}],
             "clips": [{"from": "godot_animations", "glob": "addons/fc_weapons/anims/{id}.tres"}], "clip_map": {"fire_semi": "fire"}}},
 "scenes": [{"script": "tools/visual_qa.gd"},
            {"script": "tools/anim_review.gd", "list": false, "logs": ".godot/anim_review/*.log", "prefix": "ANIMREVIEW", "item_key": "weapon", "clip_key": "anim"}],
 "waive": [{"category": "weapon", "item": "knife", "clip": "reload", "why": "a knife has no reload"}]}
```

A scene may carry `"forbid": {"played": false}` (any verdict key and value). A row of that scene holding a forbidden value, such as a capture that fell back to idle instead of playing the clip, covers nothing, is listed under "Forbidden verdicts" and fails the gate (exit 1). The shell runner imports the project once before the `--list` runs, so none of them imports the tree itself.

Sources: `literal` (`values`), `glob` (file stems), `gd_const` (a GDScript const: array strings or dictionary keys), `json` (`file`, dotted `path` with `*`, optional `field`), `gltf_animations` (animation names in `.glb`/`.gltf`), `godot_animations` (`Animation` sub-resources in `.tscn`/`.tres`), `grep` (`glob`, a regex `pattern` whose first group is the name, `"case": "lower"`; an enum a brain sets, `Anim\.([A-Z_]+)`). Each takes `strip_prefix`, `strip_suffix`, `exclude`; `{id}` in a clip source makes the clips per item. A source that finds nothing fails the preset unless it says `"optional": true`, so a moved file cannot pass as zero required pairs. `scene_item` maps an inventory id to the scene's item name and `clip_map` a clip name to the scene's. A scene with `"list": false` is read from its `logs` (any line with its `prefix`); rows with `"status": "skip"` do not count. A waiver needs a `why`. `--evidence DIR` (on the python, after `--`) attaches `DIR/<item>/<clip>.*` files, such as judged clips, to each pair.

## Avatar, animation and view-model checks

Numeric rows for the faults a sheet shows but `GSClipMetrics` does not catch. They have the same row shape (`{check, pass, value, limit, note}`), so they land in the same `VISUALQA` line, `report.md` and judge input. Every limit is configurable, and 0 (or an empty list) turns a check off. The game owns its preset: which avatars, which clips, what each should look like.

**Avatar capture.** `gs_game_avatar_qa_capture.gd` extends `GSGameVisualQaCapture`. A preset extends it by path and overrides `_avatars()`, `_avatar_clips(id)` (names only: `--list` calls it), `_spawn(id)` (a fresh instance, feet at the origin, facing -Z) and `_expect(id)`. `_player(id)` and `_turntable_clip(id)` are optional. Per avatar it plans a `turntable` clip: the avatar spins once in `turntable_seconds` (default 4, 0 = no turntable) inside a fixed pivot, playing its idle. Then it plans each clip; the shot tool's sheets of those clips are the pose strip. On the turntable, `foot_slide` is skipped because the spin slides the feet on purpose, and the avatar rows are added. On every other clip, the smoothness rows are added.

| Row | Fails when | Keys in `_expect` (default) |
| --- | --- | --- |
| `avatar_meshes` | fewer visible meshes than expected (a missing body) | `min_meshes` (1) |
| `avatar_materials` | a surface has no material at all (drawn engine grey) | none |
| `avatar_placeholder` | an untextured material (a flat colour such as plain blue) or a material or mesh named like a placeholder, on any mesh not in `flat_ok` | `flat_ok` (globs of mesh names allowed flat, such as eyes), `placeholder_names` (`*placeholder*`, `*missing*`, `*dummy*`; a textured material named `Default` by its exporter is fine, an untextured one fails as flat) |
| `avatar_parts` | a named part is missing, untextured, or flatter than `min_part_depth` of its largest side (a white disc where a helmet should be) | `parts` (globs of mesh names, such as `["Helmet", "Body_*"]`), `min_part_depth` (0.15) |
| `avatar_height` | the world bounding box height is off the expected height | `height_m` (0 = off), `height_tolerance` (0.1, a fraction) |
| `avatar_scale` | the avatar's global scale is off the expected scale (a model imported at 100x or 0.01x) | `scale` (1), `scale_tolerance` (0.05) |

T-pose stays on `GSClipMetrics`'s `tpose_frames` count, which every clip gets.

**Non-smooth animation.** `gs_game_anim_smoothness.gd` reads each frame's bone pose rotations, which the capture records in `poses`. You can also sample a clip directly with `sample(player, clip, skeleton, fps)`. `evaluate(poses, bone_names, fps, limits, untracked)` returns four rows:

- `smooth_pop`: a frame off the path its neighbours draw by more than `smooth_pop_deg` (12). `smooth_pops_allowed` (0) of them may pass.
- `smooth_snap`: one step more than `smooth_snap_ratio` (5) times both neighbouring steps and at least `smooth_snap_min_deg` (6).
- `smooth_speed`: a bone turning faster than `smooth_max_dps` (0 = off).
- `smooth_bones`: a track names a bone the skeleton lacks (a rig rename), or a bone named in `bones` is missing.

`ignore_bones` drops bones from every row. A looping clip's last-to-first step counts too: the avatar capture reads this from the clip's loop mode. Put the limits in the `--limits` file, globally or per clip. For a clip that is quick on purpose (a swing, a recoil kick), set `"fast": true`; the degree limits are then multiplied by `smooth_fast_tolerance` (2).

**First-person view-model.** `gs_game_viewmodel_check.gd` checks one frame: `inspect(cam, weapons, arms, limits)`, called from a game's `_checks` or its own capture. `weapons` lists every node that could be a drawn weapon, with the held one first. The checks next to it are coverage, near plane and drift, which stay in `gs_game_arms_gate.gd`.

| Row | Fails when | Limits (default) |
| --- | --- | --- |
| `vm_weapons` | more weapons drawn than allowed (a second weapon in view) | `max_weapons` (1) |
| `vm_grip` | a hand bone is farther than `grip_m` from the held weapon's meshes, or from its grip markers when `grip_nodes` names them | `hand_bones` (empty = off), `grip_nodes`, `grip_m` (0.08) |
| `vm_screen` | the held weapon's screen box covers more of the view than allowed (an oversized stock) | `max_screen` (0.45 of the area), `max_screen_w`, `max_screen_h` (fractions, 0 = off) |
| `vm_aim` | the barrel axis is more than `max_aim_deg` off the camera's forward, or rolled more than `max_roll_deg` | `forward` (`-z`, the weapon's barrel axis), `max_aim_deg` (25), `max_roll_deg` (0 = off) |
| `vm_float` | a mesh is more than `float_m` from every other mesh of its weapon or arms (a sight or magazine left floating) | `float_m` (0.1) |

**Results and Nightly.** `python3 addons/gs_game/tools/gs_game_qa_results.py LOG... [--out results.json] [--checks avatar_,smooth_,vm_] [--label T] [--ingest ITEM]` reads the `VISUALQA` lines of capture logs and writes one `gs-qa-checks/1` document. It holds each clip's rows and verdict, the failing and skipped clips, and pass, fail and skip counts per check. It prints a short summary, and `--ingest` posts that summary as a note on the Nightly item. Exit codes:

- 0: every kept row passed.
- 1: a row failed or a clip was skipped.
- 2: there were no verdict lines.
- 3: the note failed.

`bash addons/gs_game/tools/gs_game_qa_nightly.sh --shot tools/avatar_qa_shot.sh --item ITEM` runs the whole thing from a game checkout: the capture through `gs_game_visual_qa.sh`, then `<out>/qa_checks.json` (default out `screenshots/avatar_qa`) and the note. It exits 75 (skipped) while the game has no such shot tool. The Nightly job `avatar-qa.sh` (schedule "Avatar QA") runs it for each game in its `REPOS` and notes the results on `fc-test-scenes-all-1`.

**Shards (a game whose pass is long).** One capture of ZZ's whole pass is ~570 clips, past the 3500 s capture timeout and heavy's 45 minute cap, and once the GPU boxes were busy it fell to llvmpipe and exited 1. A game that has `tools/avatar_qa_shards.sh` (one line per shard: a name, then its capture arguments) is run in shards by `avatar-qa.sh`: `gs_game_qa_nightly.sh --reset`, then `--shard NAME -- args` for each line (each its own `hv ... local` job), then `--aggregate --expect N`, which judges every shard's `VISUALQA` lines together, writes `qa_checks.json` and posts one note. Shards never render on the CPU: `gs_game_visual_qa.sh --require-gpu` tries `staging02`, then `staging` (`GPU_SHOT_BOXES`), waits `GPU_SHOT_WAIT` and exits 76 with a message when no box takes it. A shard exits 0, 1 (clips failed), 3 (no verdict lines, or a timeout: the clips are unjudged) or 76; the schedule exits 1 only for failing or skipped clips, and any other code is infrastructure. ZZ's shards: four weapon quarters, `avatar` (locomotion, states, skins), one per infected kind, and `zombie-packs` (every pack monster, `--zombies packs`).

The suite is `examples/headless_avatar_qa.tscn`. `examples/avatar_qa_demo.gd` is a runnable preset: a box figure with a good helmet and a flat-disc one, a smooth idle, a wave with a planted pop, and a clip on a renamed bone.

## Output and cost

Per clip: `<item>/<clip>_fp_sheet.png`, `_tp_sheet.png`, `_op_sheet.png` (15 cells a second, every fourth frame at 60 fps, eight to a row, 240 px cells labelled `#frame seconds`; `--sheet-rate`, `--cell`, `--cols` on the shot tool) and `<item>/<clip>.mp4`: the three views side by side at the window height, every frame, at the capture rate, frame index burnt in. The frames are deleted. `report.md` has one row per clip: verdict, why, the sheet and clip paths, and an `fps:` line.

The metric verdict in `report.md` is a pre-filter: it catches foot slide, pops and T-poses cheaply, and says nothing about whether the clip looks shipped. Never close, post or report a clip as done on it.

## The judge loop

A game that ships `tools/real_match.sh` is judged in the real match by default; `--lab` keeps the lab scene ([visual-judge-rubric.md](visual-judge-rubric.md#the-real-match-is-the-default)).

A visual change is done only when **3 or more consecutive fresh judges** each find zero defects, every one on a new variant (see below). The author never judges their own frames: it took a weeks-long run of metric PASSes on a magazine three times the gun's size to learn that ([visual-qa-root-cause.md](visual-qa-root-cause.md)).

```bash
bash addons/gs_game/tools/gs_game_visual_judge.sh --clips screenshots/visual_qa [--capture '<GPU capture cmd>'] \
     [--only item,item] [--anims clip,clip] [--out DIR] [--passes N] [--give-up] [--fix-cmd CMD]
```

- It refuses software frames and unproven ones: the capture log (`<clips>/capture.log`, or `<out>/capture.log` with `--capture`) must exist and name a GPU (`gpu.sh: the <box> takes this frame`, or Godot's `Using Device` line for a hardware device); a log naming llvmpipe, softpipe, lavapipe or SwiftShader, or no log, exits 4. The renderer line goes into every pack's `evidence.json`. Capture on staging02/staging (gpu.sh) only.
- It exits 4, never skips, when a requested `--only` item or `--anims` clip has no mp4, when a pack cannot be built from a clip, or when `--capture` did not rewrite a clip (a stale mp4 would be judged as new).
- One run per `--out`: a second run on the same directory exits 2 (flock on `<out>/.lock`). Each round starts clean: the previous round's `verdict.json`, `results.tsv` and `pass*/` packs are removed, so a later round never inherits an earlier round's passes.
- Per clip it builds a pack: full-resolution stills (start, quarter, mid, three-quarter, end and the top motion peaks, every camera side by side), two motion bursts (five consecutive frames around a peak, so pops and teleports show frame to frame), a frame-delta strip and the clip's sheets. It has no metrics and no author notes.
- Passes: `--passes N` (`VISUAL_JUDGE_PASSES`, default 3, refused below 3). Pass k is a new fresh judge on variant k-1: the quarter stills shift, the bursts move to other peaks, passes 2+ add a doubled close-up of one camera (first person, then behind-right, then opponent), and with `--capture` the clips are recaptured with `SHOT_VQA_VARIANT=k-1` (gpu.sh carries `SHOT_*` to the box; `GSGameVisualQaViews` moves both outside cameras and turns and dims or brightens every `DirectionalLight3D`, and logs a `VISUALQA variant` line). The first pass with any defect, minor included, ends the round. `verdict.json` holds the streak (`passes_clean`, `passes_required`, each pass's variant, judge sessions and image counts) and the source state it judged (HEAD, uncommitted diff and capture command).
- Evidence: the judge runs with `--output-format stream-json`; `judge.jsonl` is its transcript and `evidence.json` its session id, every image it Read, the images' sha256 and the sha256 of the `verdict.json` it wrote. `evidence.json` also records the item, clip, the judged mp4 and its sha256, pass, variant, round and renderer. A judge that skipped an image, or a verdict file that differs from what it wrote, is invalid and judged again (two judges per pack, then exit 5). Each judge is killed after `--timeout`/`VISUAL_JUDGE_TIMEOUT` seconds (default 1800), and a timeout counts as an invalid judge.
- Anchor: the gate does not trust `judge.jsonl` alone, since whoever writes the pack could write it too. It looks up the judge's own Claude transcript (`<session>.jsonl` under christian's `~/.claude*/projects/`, owned by christian, not by the pack's author) and checks that the session ran in this pack directory, Read every image and that its last Write of `verdict.json` has the exact content on disk. A pack with no such transcript is unsound. Limit: root can forge anything; the anchor stops an agent working as gamedev or core. `VISUAL_JUDGE_TRANSCRIPTS` overrides the lookup for the self-test only; the post tools unset it.
- Before any judge, and before the GPU check, it runs the arms gate on the capture log's `REALMATCH_ARMS` lines ([real-match](real-match.md#arms-gate)): view-model coverage, near plane, arm drift across swaps, weapon visible. A frame over a limit files `vj-<game>-arms-gate` and exits 3 (with `VISUAL_JUDGE_ARMS_FILE=0`, exits 1). No LLM judge can pass a run the gate fails. With no measured frame at all it exits 4 and files nothing; a capture with no first-person layer passes `--no-arms` (`--lab` implies it). A `--capture` that failed without reaching `VISUALQA_DONE` also exits 4.
- It runs a fresh `claude -p` judge (`VISUAL_JUDGE_MODEL`, default opus; haiku, sonnet or opus, never Fable) on the pack with [visual-judge-rubric.md](visual-judge-rubric.md). The judge writes `verdict.json`: per-frame findings, defects (category, severity, camera, frames, what, fix hint), `production_ready` and a justification. An invalid verdict (an image not Read or not in `looked_at`, a frame without findings, true with any defect, a thin justification) is rejected and judged again.
- Exit 0 means production ready, and only after `gs_game_visual_verdict.py --audit` agrees with the run (otherwise exit 5). Exit 1 means fix the defects at their source and run it again. With `--capture` and `--fix-cmd` it loops by itself. There is no round cap unless `VISUAL_JUDGE_MAX_ROUNDS` is set (0 = unlimited).
- To stop with defects open, run `--give-up` (or hit the round cap): it files one nightly item per game and defect category under a stable key (`vj-<game>-<category>`; a done, dropped or wontfix item is reopened to queue) with each open defect (any severity), its clip, frames, fix hint, pack, round and judge session as a note, writes the keys into `verdict.json` after each one and exits 3. If any defect cannot be filed it exits 1 and says which. It fails loudly; it never passes. The gate accepts a filed defect only when its nightly item exists and names that judge session.
- The post tools (`gs_game_visual_qa_post.sh`, the games' wrappers, `tools/capture_reviews.sh`) read `verdict.json` through `gs_game_visual_verdict.py`. They pass the clip's own mp4 (`--mp4`) and refuse it unless it is the very file the judge saw (sha256), and unless the run is production ready with a sound streak, or every defect has a filed nightly key (a `--variant before` post needs only a verdict); every one needs judge evidence that still matches the files. `gs_game_visual_verdict.py --audit <out>/verdict.json` checks a whole run (`--pack DIR` one pack) and prints `sound: PRODUCTION READY` or the reasons it is not; it never trusts the run's own `production_ready` field. Self-test: `bash tests/visual_judge/selftest.sh` (stub judge and nightly, no GPU). The post's look text is the verdict and its defects, and the item's review verdict is the judge's.

The snippet for briefs, nightly prompts and CLAUDE.md files is [visual-judge-brief.md](visual-judge-brief.md).

## 60 fps in the nightly viewer

The review viewer already plays clips at their own rate: it reads the file's frame rate (ffprobe `r_frame_rate`), steps one frame per 1/fps, and has a playback-rate control. `gs_game_visual_qa_post.sh` also posts the rate as the `fps` metric, from the file itself, and the repo's `tools/capture_reviews.sh` does the same. A browser shows at most the display's refresh rate, so a 60 fps clip plays fully on a 60 Hz or faster screen; step frame by frame for anything finer. A sheet shows 15 frames a second, so a one-frame pop can fall between cells: that is what the clip and the numbers are for.

## The checklist

The numbers catch some of it (`foot_slide`, `floor_contact`, `framing`, `bone_pop` from `GSClipMetrics`, `tpose` from the capture, plus the game's own rows); the eye catches the rest. Read the first-person sheet left to right as a flip book, then behind-right, then opponent, and ask whether it looks like a real game:

- **Floor clipping:** feet or body sinking into the floor, or hovering over it while grounded (`floor_contact`).
- **T-pose:** arms straight out, a body in its rest pose, a frame with no animation applied (`tpose`).
- **Grip:** a hand off the grip or magazine it should hold, fingers through the grip or open in the air, the trigger finger away from the trigger, hands on the wrong sides.
- **Floating items:** a gun, magazine or prop not attached to a hand, left in the air after a reload or a swap, held at the knee in third person.
- **Texture resolution:** a blurry or stretched texture next to sharp ones, a seam, a face with no texture, a plain white or magenta material.
- **Muzzle flash location:** the flash or tracer starting behind the barrel's end, inside or beside the gun, or (opponent view) from the body instead of the gun.
- **Foot slide:** feet skating over the grid while planted (`foot_slide`), legs not moving while the body moves.
- Pops: a cell that does not follow from its neighbours, a loop that snaps where it wraps (`bone_pop`).
- Framing: the subject or a hand cut off at the edge of the screen, an arm through the camera (`framing`).
- Clipping: a forearm through the gun, an arm through the body.

Frame 0 of an outside sheet can show the scene a frame before the camera moved; ignore it.

## Recording findings

Each finding is a nightly note on the item you work (`nightly note <key> "soldier walk #34-40: left foot slides 10 cm"`), with item, clip, frame numbers and the sheet. Post the clips you judged with `--variant before` before the fix and `--variant after --only <item> --clips <clip>` after it, so the owner sees the pair. File a nightly item per subject for anything left. Never leave a finding only in a doc or a commit message.

## Where it runs

run GPU captures as gamedev: christian has no gpu-laptop key; check `gpu.sh queue` first

The driver hands the game's shot wrapper to a GPU box (staging or staging02) with `gpu.sh shot --route --pull <clips dir>`, which needs gamedev's box key; when no box takes it (exit 75) it runs through `heavy` here. gpu.sh may say it could not copy the frames back: they are deleted on purpose, and the sheets still arrive. `--soft` stays here on llvmpipe, which can crash (signal 11) on big scenes. If rsync cannot write `screenshots/`, make it writable for gamedev (`chmod -R a+rwX screenshots`). The log is `<out>/capture.log`.

## Filmstrip, the other capture

`addons/gs_game/tools/gs_game_filmstrip.sh` plays scripted scenarios (`tools/filmstrip_scenarios.json`) through the game's real client with `--write-movie`: one camera, a whole level or interaction, for gameplay feel. Visual QA is per subject, three cameras, every frame judged. Use the filmstrip for "does the match play right", visual QA for "does this weapon, avatar or NPC look right".
