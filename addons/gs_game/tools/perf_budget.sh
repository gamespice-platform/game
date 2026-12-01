#!/usr/bin/env bash
# A game's tools/perf_budget.sh is a link to this file (ln -s ../addons/gs_game/tools/perf_budget.sh tools/perf_budget.sh), so the
# games carry no copies. It cds to the game's root (the link's own place, not this file's), stamps the commit, and runs the shared
# gs-game/tools/perf_budget.sh found through this file's real path: a worktree under ~/wt works as well as a checkout beside gs-game.
cd "$(dirname "$0")/.." || exit 2
# The GPU box gets the tree without .git: stamp the commit first.
addons/gs_profiler/tools/build_stamp.sh . >/dev/null 2>&1 || true
here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
exec "$here/../../../tools/perf_budget.sh" "$@"
