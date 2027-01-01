# View model captures

First person weapon footage recorded in the real game: the player's camera and lens, the game's own view model, arms,
materials and lighting, and the weapon's own sounds. One `.mp4` per weapon per clip. Nightly shows them as an asset's
"View model" view and judges from them.

## Files

| File | Where | Does |
| --- | --- | --- |
| `tools/gs_game_viewmodel_capture.sh` | this addon | entry point: sends the shot to a GPU box, writes `manifest.json` |
| `tools/gs_game_viewmodel_shot.sh` | this addon | on the GPU box: Movie Maker recording, cut into clips with `ffmpeg` |
| `tools/gs_game_viewmodel_manifest.py` | this addon | folds the capture log into the manifest |
| `tools/viewmodel_capture.gd` | the game | plays each weapon's clips in a real match and marks where each starts |
| `tools/viewmodel_capture_shot.sh`, `tools/viewmodel_capture.sh` | the game | thin presets: capture script, shard count, clip list, game id |

## Run

From a game checkout or worktree, as `gamedev`:

```sh
bash tools/viewmodel_capture.sh                 # every weapon
bash tools/viewmodel_capture.sh --only ak47     # some; the others' clips and entries are kept
```

Output is `screenshots/viewmodel/`: `<weapon>/<clip>.mp4`, `manifest.json`, `capture.log`. A clip the weapon cannot play
is listed under `skipped` with the reason. `peakDb` near -90 means the clip recorded no sound.
`build` is the game version and gs-sim release the weapon was recorded from; Nightly shows it.

GameSpice Audio plays into the movie only from the version whose `GSAudioSink.device_present()` counts a movie as a device;
older ones leave out shots, swings, footsteps and ambience.

The run needs a GPU box (it fails with exit 76 rather than record on software rendering).

## Adding a game

The game's `viewmodel_capture.gd` prints `VMCLIP <weapon> <clip> <first frame> <frame count>` for each clip it records and
`VMSKIP <weapon> <clip> <status>: <why>` for each it cannot. For a weapon drawn with a model of another name it also prints
`VMMODEL <weapon> <model file without extension>`, so the capture is found from that model's asset. Copy nothing else: add the two preset scripts with the game's
id. A weapon pack is captured in the game that plays it.

A game that draws its view model with zee's rig needs no capture script: run `tools/gs_game_viewmodel_lab.gd` with
`--client=res://game/<client>.tscn` (it takes `--items`, `--only` and `--shard`).

## Into Nightly

`scripts/assets-captures.sh <game> <checkout>` in the Nightly repo records what is missing or changed, copies the clips to
the panel and attaches them. `scripts/assets-captures-release.sh` does the same
from a game's latest release build, so a broken main does not stop a recapture.
