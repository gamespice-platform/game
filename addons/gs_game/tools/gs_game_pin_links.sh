#!/usr/bin/env bash
# Pins a game checkout's addon links for a frozen bench: each addons/<name> link that points into a git repository is
# re-pointed at a detached worktree of that repository's committed HEAD under PINS_DIR, so other agents' uncommitted edits in
# the shared tree cannot change what the bench measures (gs_game_frozen_bench.sh refuses, exit 4, when they do). Run as the
# owner of the repositories (gamedev):
#   gs_game_pin_links.sh CHECKOUT PINS_DIR
# Relative links are resolved first. Left as they are: links outside git (a versioned native cache), and targets the repository
# does not track (fetched natives such as gs-sql's godot-sqlite). Content links (maps, worlds) are not touched. Re-running reuses
# the pins. Remove them with `git -C <repo> worktree remove PINS_DIR/<repo>` (or `git worktree prune` after deleting PINS_DIR).
set -euo pipefail
[[ $# -eq 2 ]] || { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
checkout=$(cd "$1" && pwd) pins=$2
mkdir -p "$pins"
pins=$(cd "$pins" && pwd)
cd "$checkout/addons"
for name in *; do
	[[ -L $name ]] || continue
	target=$(readlink -f "$name") || continue
	repo_dir=${target%/addons/*}
	[[ $repo_dir != "$target" ]] || { echo "KEEP $name (not under an addons/ dir)"; continue; }
	git -C "$repo_dir" rev-parse HEAD > /dev/null 2>&1 || { echo "KEEP $name (not in git)"; continue; }
	repo=$(basename "$(git -C "$repo_dir" rev-parse --show-toplevel)")
	pin=$pins/$repo
	if [[ ! -d $pin ]]; then
		rev=$(git -C "$repo_dir" rev-parse HEAD)
		git -C "$repo_dir" worktree add --detach "$pin" "$rev" > /dev/null 2>&1 || { echo "FAIL $name ($repo)"; continue; }
		echo "PIN $repo $rev"
	fi
	if [[ -e $pin/addons/$name ]]; then
		ln -sfn "$pin/addons/$name" "$name"
	else
		ln -sfn "$target" "$name"
		echo "KEEP $name (untracked in $repo)"
	fi
done
echo "gs_game_pin_links: $checkout pinned under $pins"
