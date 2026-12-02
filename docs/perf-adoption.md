# Performance adoption across Zee's Games

Which of Fatal Contact's performance techniques each game uses, where each technique lives, and what is left. FC (game-fatal-contact) is the reference. Survey of every repository's origin/main on 2026-11-29, after the perf-adoption landing (gs-sim pin, gs-ci tag, check-gd-perf, perf.sh); pins, runtime switches and shader warm updated 2026-11-30. game-g2gfast is a second checkout of game-airdrift, mg-deathrun of game-deathrun and mg-prop-hunt of game-prop-hunt, so each is one row.

## Build and gate

| Game | gs-sim pin | gs-ci | check-gd-perf | tools/perf.sh | perf_bench | PH suite budgets |
|---|---|---|---|---|---|---|
| FC (reference) | v0.2.35 | v1.4.3 | no hot list yet | yes | own bench | MIN_TIMEOUTS imported, bots, hitreg_far; perf_gate |
| game-airdrift | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | MIN_TIMEOUTS imported, mechanics |
| game-deathrun | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | defaults |
| game-hide-n-seek | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | SUITE_TIMEOUTS bots, maps |
| game-hungario | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | defaults |
| game-murder-mystery | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | MIN_TIMEOUTS run=1800 (#12656); maps sharded |
| game-playlot | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | MIN_TIMEOUTS playlot=1800 (#12656); perf_gate |
| game-prop-hunt | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | suite shards |
| game-zombie-zone | v0.2.44 | v1.4.6 | game/*.gd | yes | own bench | MIN_TIMEOUTS nav=3300, nav_holds/nav_waves=1800 (#12656); shards; perf_gate |
| mg-buses-from-hell | v0.2.44 | v1.4.6 | game/*.gd | yes (soak) | generic | defaults |
| mg-dangerous-delivery | v0.2.44 | v1.4.6 | game/*.gd | yes (soak) | generic | MIN_TIMEOUTS handling=1200 (#12656) |
| mg-smash-copter | v0.2.44 | v1.4.6 | game/*.gd | yes (soak) | generic | defaults |
| mg-wipeout | v0.2.44 | v1.4.6 | game/*.gd | yes (soak) | generic | MIN_TIMEOUTS routes=1800 (#12656) |
| mg-look-at-me | v0.2.44 | v1.4.6 | game/*.gd | yes (soak) | generic | defaults |

- gs-sim pin: the `# bootstrap-natives: gs-sim vX` line in `.gitignore` (gs-bootstrap natives_pin.sh). hv links the whole release addon for that version (scripts and library) into `addons/gs_sim`. FC and game-arena (FC's fork) stay on v0.2.35 until FC's own agents move them; v0.2.44 carries the contacts table fix. smash-copter and zombie-zone moved to v0.2.44 on 2026-11-30 (gs-sim-v0-2-44): the reported v0.2.44 regressions did not reproduce on PH. zombie-zone passes all 68 shards on v0.2.44, headless_nav_stall included. smash-copter's dedicated suite passes, orphan check included. smash-copter's headless_net check 'moves by an even step on every frame' (jerk ~0.022 vs 0.0115) fails on PH on v0.2.41, v0.2.43 and v0.2.44 alike, even with every addon rolled back to the last passing baseline (08:46), so it is environmental and not caused by gs-sim; it is tracked on that item.
- gs-ci: check-gd-perf is in validate.yml from v1.4.6. The floating `v1` tag predates it, so a game on `@v1` never ran it.
- check-gd-perf: `ci/efficiency/gd-perf-hot.txt` lists `game/*.gd` with a `cold+:` line for setup functions; `ci/efficiency/gd-perf.tsv` is the shrink-only baseline from `--init`; `tools/gd_perf_lint.py` is the launcher, and game.sh runs it before the parse pass (the template's gd_perf_lint feature turns on by itself). Fix a site, then `tools/gd_perf_lint.py --update`.
- perf.sh: the Nightly Performance tab contract (gs_game_perf.sh). The minigames have no bench of their own, so their tools/perf_bench.sh runs gs-game's `qa/gs_game_perf_bench_any.tscn` with `--scene` set to the client scene. `tools/perf.sh ... --functions` adds a separate `-d` run and merges its top GDScript functions into the report as `functions` (native only; see gs_game_perf.sh).

## Runtime techniques

| Game | Native paths (default on in addons) | Fallback cvars | Shader warm | Script warm list | IndexedDB cache | Loading cover |
|---|---|---|---|---|---|---|
| FC (reference) | bots, motor, ragdoll, hull, PVS, posture | bot_native*, motor_native*, ragdoll_native, fc_*_native | GSMapSurfaces.warm_shaders_async + FC prewarm | no warm.txt (measured 4 s slower); tools/record_warm_list.sh | GSWeb | GSLoadGate / GSLoadingCover |
| game-zombie-zone | addon bots, motor, npc nav/avoid; zz crowd, threat, senses, brains, pacing | shared (GSGameModule) + zz_native_* tunables | GSGameClient world warm + own prewarm | none | via GSGameClient | GSGameClient |
| game-hide-n-seek | addon bots, motor; native sight | shared + `hs_native_sight` | GSGameClient world warm | none | via GSGameClient | GSGameClient |
| game-prop-hunt | addon bots, motor; native seek | shared + `ph_native_seek` | none (own materials, no gs-map surfaces) | none | via GSGameClient | GSGameClient |
| game-playlot | addon motor | shared + `cl_fx_pool` (gs-fx scene and mesh pools) | GSGameClient world warm + own prewarm | none | via GSGameClient | GSGameClient |
| game-airdrift, mg-wipeout, mg-look-at-me | addon bots, motor | shared | GSGameClient world warm | none | via GSGameClient | GSGameClient |
| game-arena (FC fork) | as FC | as FC | `GSGameShaderWarm.warm_world_async`, FC style | none | via GSGameClient | GSGameClient |
| every other game and minigame | addon bots, motor | shared | none (no gs-map surfaces drawn) | none | via GSGameClient | GSGameClient |

- The addon native paths (gs-bot `GSBotWorld.native_enabled` and friends, gs-player-controller `GSFpsPhysicsBody.native_enabled`, `GSFpsMotor.native_full`) default on, so every game already runs them when the gs-sim library is present. "shared" above is gs-game's `GSGameNativeCvars` (API 64): `GSGameModule` binds `bot_native*`, `motor_native*`, `npc_native_*` and the rest for every game on it, so any game can switch them off at runtime.
- NPC nav build and avoidance (gs-npc `GSNpcNavBuilder.native_nav`, API 8; gs-npc-ai `GSNpcAiAvoidance.native_avoid`, API 6) are shared `GSGameNativeCvars` switches since gs-game API 65 (`npc_native_nav`, `npc_native_avoid`), bound for every game on `GSGameModule`; zombie-zone's `zz_native_nav` / `zz_native_avoid` moved onto them.
- The native client interpolation (gs-net `GSNetConfig.sim_interp_tracks_only`, default on since gs-net API 31) is shared by every game; `net_interp_tracks_only 0` (gs-game API 66, `GSGameNativeCvars`) or FC's `cl_interp_script_tracks 1` keeps the GDScript tracks.
- IndexedDB cache and the loading cover come with GSGameClient (gs-game runtime, gs-cloud mounter, gs-core GSWeb and GSLoadGate), which every game uses.
- Game-only native switches go through the same binder: a game declares `[cvar, script path, static, help]` rows beside its bool static and its module calls `GSGameNativeCvars.register_one` for each, looked up by path behind `GSAddonApi.build_level("gs_game") >= 64` so no floor is needed (hide-n-seek `hs_native_sight`, prop-hunt `ph_native_seek`; each game's headless_native_* suite checks the cvar flips the static).
- World shader warm (`GSGameClient.use_world_shader_warm`, gs-game API 64) compiles gs-map `GSMapSurfaces` and `GSMapBspMesh` shaders under the loading cover, so it only helps a game that draws them. murder-mystery, prop-hunt and deathrun draw converted maps with their own materials, and the minigames other than wipeout and look-at-me draw none, so they leave it off.
- Shader group arm (gs-core `GSShaderGroupArm`, API 51) is armed by `GSGameClient.arm_shader_group` (gs-game API 63, default on) in its gate, so every game on GSGameClient with a gate has it; hungario's presentation client runs without a gate and draws no converted map. game-arena reads the platform's arm in its setup.
- Script warm list (gs-cloud `warm.txt`, API 32) is a per-pack choice; FC measured it slower and ships none, so no game should add one without its own measurement.
- Map doc cache (gs-map `GSMapDocCache`, API 35): a catalogue keeps each parsed map or course document keyed by path, size and modification time (salted with the doc kind and limits) and hands out deep copies, so a rescan or a second listing does not parse the same files again. Converted deathrun courses reach 350 KB each. Used by murder-mystery, hide-n-seek, prop-hunt, deathrun and wipeout catalogues.
- Map shape chunks (gs-map `GSMapShapeChunks`, API 36): a static map body holds at most 256 shapes; the rest go on `ShapePart` child bodies with the root's layers, metadata and groups. Godot frees one body's shapes one at a time against all the others, so a single 65,000-box body took minutes to free. murder-mystery headless_maps.m2 fell from about 1770 s to about 100-120 s (catalogue cache and linear frees together). Used by murder-mystery, hide-n-seek and prop-hunt map solids and zombie-zone WorldCollision hulls and solid props (WorldClip stays one body: its tools label colliders by node name). Call `sync_parts` after changing the root's layers.
- Net pull native (sv_net_pull_native and the weapon/content variants) is not on FC main; it lives on FC branches only.

## Client render and frame techniques

What each client does per frame to draw less, and where that lives. "Own copy" marks a game carrying its own version of something an addon has (or should have).

| Technique | Shared in | Games on the shared code | Own copies | Off switch |
|---|---|---|---|---|
| Render quality / web presets (MSAA, shadows, SSAO, scale) | gs-fx `GSFxRenderQuality`, `GSFxGraphics`; gs-game `GSGameRenderQuality` via `GSGameClient.use_render_quality` | every game on GSGameClient | none | menu keys |
| Sun shadow size and splits cap | gs-game `r_sun_shadow_size`, `r_sun_shadow_splits` | every game on GSGameClient | none | cvars |
| Sun cascade count (a game default, applied to every sun added) | gs-game `GSGameShadowRules.apply_splits` (API 68) | zombie-zone (`sun_shadow_splits` setting feeds it); hide-n-seek, murder-mystery, prop-hunt (2, in their `*_map.gd`); playlot (2, `PlaylotLighting`, and the world pack's own sun) | none | `cl_shadow_splits 0` (sun keeps its mode) |
| Small props cast no sun shadow | gs-game `GSGameShadowRules.trim_props` (API 68) | zombie-zone (`prop_shadow_min` 1.2 m: zs_verystill 3006 to 1782 draws); hide-n-seek, murder-mystery, prop-hunt (1.0 m on the drawn props and door handles, prop-hunt's disguise too; with 2 cascades, sun casters x cascades: hs_apartment 320 to 76, mm_deco_mansion 2048 to 760, ph_abandoned_hotel 452 to 138); FC (0.5 m on a converted world's drawn props, trimmed before its own GSMapPropShadow fold; 1 cascade kept by `r_sun_shadow_splits`: welcometomexicov6 1696 to 1303, dm-industrial-gamma 2013 to 1452); playlot (1.0 m on the world pack's props: pgc_balkans 2660 to 1050, pgc_deadcity 1776 to 852) | none | `cl_prop_shadow_min 0` |
| Sun shadow max distance per light profile | gs-lighting `GSLightProfile.sun_shadow_distance` + `bind_cvars` (API 10) | zombie-zone (60 m); hide-n-seek, murder-mystery, prop-hunt through `GSMapBoxWorld` (map value, else cvar) | none | 0 keeps the renderer's |
| Sun shadow blur per light profile | gs-lighting `GSLightProfile.sun_shadow_blur`, applied by `GSLightRig.apply` (API 11); gs-map `GSMapBoxWorld` reads it (API 43) | airdrift and g2gfast (1.5, `AirdriftLighting.builtin`, the built-in maps), deathrun (`DrCourseWorld.light_profile`), playlot (`PlaylotLighting.profile`), zombie-zone (`ZzMapLight.light_profile`); hide-n-seek, murder-mystery, prop-hunt through `GSMapBoxWorld.box_light_profile` | none | the profile value (1.0 is Godot's) |
| Box-map building (batched boxes by material, tint and cell, contact shade, lighting) | gs-map `GSMapBoxWorld` (API 42) | hide-n-seek, murder-mystery, prop-hunt (each keeps only its hooks) | none | map `environment.sun_shadow_distance`, `<game>_sun_shadow_distance` cvar |
| Humanoid distance / off-screen anim throttle, shadow, draw and LOD range | gs-player-char `GSHumanoidFigure` | 13 games, each through a near-identical `*_figure` wrapper; hungario has no humanoids | the wrappers (thin) | figure exports |
| Crowd LOD for NPC views (clip rate by distance and frustum, shadow and draw range, gs-sim batch classify) | gs-game `GSGameCrowdLod` (API 67) | zombie-zone (`ZzZombieLod` is now a thin extend holding only its view batch) | FC `present_lod` (FC-owned, bot presentation) | `cl_crowd_lod 0` |
| FX budget, caps, distance and quality cull, decal ring | gs-fx `GSFxManager`, `GSFxConfig` | every game spawning fx | FC `AwFxPool` (FC-owned) | config |
| FX scene pooling (reuse instead of free + instantiate) | gs-fx `GSFxDef.pooled`, `GSFxConfig.pool_per_scene` (API 13) | zombie-zone bullet_hole; FC muzzle_flash, impact_spark, stomp_puff, grenade smoke and fire clouds (fc-weapons API 54); playlot prop_spawn puff, blast flash spheres (`GSFxMeshPool`); deathrun and wipeout have no scene defs to pool (checked 2026-12-01: only SHAKE and SCREEN defs; shots draw through zee-gs-weapons `ZeeShotFx`, prop breaks through gs-fx `GSFxBreak`); break bursts in every game using `GSFxBreak` (gs-fx API 14: parked roots re-armed); wipeout lightning column and flash (`GSFxMeshPool`, `GSFxLightPool`) | none | `--fx-pool-per-scene 0`; FC and playlot `cl_fx_pool 0`; `--break-pool 0`; wipeout `--wo-bolt-pool=false` |
| Client net interpolation (native tracks) | gs-net | every networked game | none | `net_interp_tracks_only 0` |
| Frame-sliced work | gs-core `GSFrameSlice` | loading only | none | |
| Weapon views: only the held weapon's view is built before the load gate; the rest are read on threads in play and built at first equip | zee-gs-weapons `ZeeWeaponViewWarm.start_split` (API 13; `play_build` builds in play instead) | zombie-zone, smash-copter, wipeout, prop-hunt, playlot (PH: gate open 6.4 s to 3.9 s on staging02) | none | `cl_weapon_views_deferred 0` |
| Physics interpolation | engine | no game turns it on | | |

- Pooling is opt-in per def: a caller that keeps a spawned node (Playlot's tool beam checks `is_instance_valid` on it) would see it come back as another effect. A def is safe when its scene has no script and nobody holds the node past spawn; scripted scenes are never kept. FC's bullet_hole stays unpooled: `FcHoleSizes.fit` sizes only the shot's own hole, so a reused hole from a penetration decal would keep another weapon's size.
- `GSGameCrowdLod` presets (low/normal/high) follow the `crowd_detail` setting (`detail_key`); `cl_crowd_lod 0` makes every member advance every frame, cast shadows and draw without a range limit.

## Needs addon extraction

Techniques that exist only inside FC. Do not copy them into games; move them into an addon first, then wire the games.

| Technique | FC file | Target addon | Why |
|---|---|---|---|
| Native fallback cvars (bot_native*, motor_native*, ragdoll_native, net_pack_native) | game/fc_engine_cvars.gd | gs-game `GSGameNativeCvars` (API 64) | Done: GSGameModule binds them for every game on it; FC binds them from its own module and keeps its FC-only switches. |
| Weapon and model prewarm | game/fc_client_prewarm.gd, fc_client_model_warm.gd | gs-game client (with gs-weapon) | Left: FC's warm walks its own model cache, weapon art table, kill screens and fx pool; zombie-zone and playlot warm their own content. Only a generic sliced loader under a gate hold would move. |
| Map shader warm call | game/fc_client_level.gd (GSMapSurfaces.warm_shaders_async) | gs-game `GSGameShaderWarm` (API 64) | Done: `GSGameClient.use_world_shader_warm` for a game drawing converted maps; FC awaits `warm_world_async` while its map builds. |
| Net pull native | game/fc_net_pull_native.gd | gs-player-controller | Stays in FC: the generic native pack is already `GSFpsNetSync.native_pack`; FC's pull mirrors it plus FC's sub-quantum hold. |
| Shader group arm wiring | game/fc_client_setup.gd | gs-game client | Done in API 63 (`GSGameClient.arm_shader_group`); FC drops its own arm. |

## Addon pins

FC is the only game with exact pins: `requires.pins.json` (core=50, game=62, net=26, bot=50, player_controller=48) beside `requires.floor.json` and `requires.uses.json`. Every other game links the tip of each gs-* checkout and declares minimum API levels in `requires.floor.json` (hide-n-seek, hungario, buses-from-hell and look-at-me have none; such a game asks for the level it was built with), checked in CI by check-floor-uses. Linking the tips means one addon commit can break every game at once: on 2026-11-29 gs-npc 2a5e515 passed a typed `Array[Node]` to `GSSimSenses.perceive`, which takes a plain Array, and every zombie-zone suite logged script errors until gs-npc ebb05d2 fixed it. Content packs are pinned in `content.lock.json` (every game but airdrift, hungario and zombie-zone).

## Left

- Shrink each game's gd-perf.tsv: fix the sites check-gd-perf lists (`tools/gd_perf_lint.py --by-file`) in the tick scripts first.
- FC and game-arena: add a gd-perf hot list and move to gs-sim v0.2.44 and gs-ci v1.4.6 (FC's own agents).
- The extractions above, then wire each game.
- Map shape chunks in FC: `fc_local_maps.build_collision` and `FcBspMap.build_collision` put every hull on one ImportedSolid body. Splitting it changes the collider a ray reports, and hit-reg and sky/glass/clip checks compare colliders (`headless_cp_orange.gd` checks `up.collider != world_body`), so it waits for those checks to resolve parts to their root (`GSMapShapeChunks.META_PART`).
- Map shape chunks in airdrift, playlot, deathrun and wipeout course builders; doc cache in zombie-zone's catalogue (it has its own disk cache) and airdrift's sidecar parse: not yet evaluated.
- Five catalogues carry the same `_load_doc` wrapper around GSMapDocCache; a shared loader in gs-map would remove the copies.
- Nightly perf-tab-game-scripts: every game now has tools/perf.sh; the Performance tab can list them.
- `GSGameShadowRules`: the box maps, playlot and FC are done. FC trims before folding because gs-map's drawn world folds props in `_add_props` with no hook before the fold; a pre-fold trim option there would let FC drop its own fold.
- `*_figure` wrappers: 13 near-identical thin wrappers over `GSHumanoidFigure`; a default figure in gs-player-char would let most games drop theirs.
- More pooled fx: FC bullet_hole once `FcHoleSizes` also fits penetration and ricochet decals (or resets the size).
- FC `present_lod` onto `GSGameCrowdLod` and `AwFxPool` onto gs-fx pooling (FC-owned code, for an FC agent).
