#!/usr/bin/env python3
"""Immutable bench tree: builds a snapshot of a game checkout that no other agent's edit can change.

  gs_game_bench_snapshot.py CHECKOUT OUTDIR [--cache DIR] [--rev REV]

A frozen bench used to run on the live checkout, whose addon/content links point into shared checkouts that other agents
edit and move while the bench runs (2026-12-14: arena-weapons 0d3022 -> +dirty -> ca81f5 refused two FC and ZZ benches with
exit 4). The snapshot is made of
  * the game's committed tree (git archive HEAD of CHECKOUT; uncommitted edits are not benched, the manifest counts them),
  * every link the checkout is wired with (top level, .stores, addons/*) that resolves into a git checkout, replaced by that
    repo's REV (default origin/main, else HEAD) exported once into the shared cache (<cache>/<repo>-<rev12>-<sub>, never changed
    afterwards, so a later bench of the same rev costs nothing and the box's rsync sees the same files),
  * every link that resolves outside git, or to a path git does not track at REV (.stores), (a pinned native library dir from natives_pin.sh, which is immutable too) kept as is.
OUTDIR/<basename CHECKOUT> is the snapshot; the manifest (JSON, stdout) is the ledger provenance: game commit, per link
repo@rev (+ the live link's own state: what was linked at the time) and the snapshot's content hash.
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gs_game_perf_bench_compare as cmp  # noqa: E402


def git_rc(d, *a):
    r = subprocess.run(["git", "-c", "safe.directory=*", "-C", d] + list(a), capture_output=True)
    return r.returncode, r.stdout


def archive_into(repo, rev, sub, dest):
    """git archive REV[:sub] of repo, extracted into the fresh directory dest."""
    spec = rev if sub in ("", ".") else "%s:%s" % (rev, sub)
    os.makedirs(dest)
    arc = subprocess.Popen(["git", "-c", "safe.directory=*", "-C", repo, "archive", "--format=tar", spec], stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE)
    tar = subprocess.run(["tar", "-x", "-C", dest], stdin=arc.stdout, capture_output=True)
    arc.stdout.close()
    err = arc.stderr.read().decode(errors="replace").strip()
    if arc.wait() != 0 or tar.returncode != 0:
        raise RuntimeError("git archive %s of %s failed: %s %s" % (spec, repo, err, tar.stderr.decode(errors="replace").strip()))


def pick_rev(top, want):
    for cand in ([want] if want else []) + ["origin/main", "HEAD"]:
        rc, out = git_rc(top, "rev-parse", "--verify", "-q", cand + "^{commit}")
        if rc == 0:
            return cand, out.decode().strip()
    raise RuntimeError("no revision in %s" % top)


def export_link(target, cache, want_rev):
    """(cache dir, record) for a link target inside git, exported at the wanted rev; None for a target outside git."""
    d = target if os.path.isdir(target) else os.path.dirname(target)
    top = cmp.git(d, "rev-parse", "--show-toplevel")
    if not top:
        return None
    sub = os.path.relpath(os.path.realpath(target), os.path.realpath(top))
    name, sha = pick_rev(top, want_rev)
    if sub != "." and git_rc(top, "cat-file", "-e", "%s:%s" % (sha, sub))[0] != 0:
        return None  # not tracked at that rev (an untracked store dir, a generated folder): kept as a path, like a link outside git
    live = cmp.link_state(os.path.realpath(target))
    key = "%s-%s-%s" % (os.path.basename(top), sha[:12], hashlib.md5(sub.encode()).hexdigest()[:8])
    dest = os.path.join(cache, key)
    if not os.path.isdir(dest):
        os.makedirs(cache, exist_ok=True)
        tmp = tempfile.mkdtemp(prefix=".tmp-" + key + "-", dir=cache)
        try:
            archive_into(top, sha, sub, os.path.join(tmp, "x"))
            try:
                os.rename(os.path.join(tmp, "x"), dest)
            except OSError:  # a concurrent bench exported the same rev first: theirs is identical
                if not os.path.isdir(dest):
                    raise
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    return dest, {"repo": os.path.basename(top), "rev": sha[:12], "ref": name, "sub": sub, "state": "%s@%s" % (os.path.basename(top), sha[:12]),
                  "live": live}


COPY_MAX = int(os.environ.get("FROZEN_BENCH_COPY_MAX_MB", "400")) * 1024 * 1024


def dir_bytes(d):
    total = 0
    for root, _dirs, names in os.walk(d, followlinks=True):
        for n in names:
            try:
                total += os.stat(os.path.join(root, n)).st_size
            except OSError:
                pass
        if total > COPY_MAX:
            break
    return total


def build(checkout, outdir, cache, want_rev):
    checkout = os.path.realpath(checkout)
    snap = os.path.join(outdir, os.path.basename(checkout))
    if os.path.exists(snap):
        shutil.rmtree(snap)
    archive_into(checkout, "HEAD", "", snap)
    links = {}
    for n in cmp.link_entries(checkout):
        src = os.path.join(checkout, n)
        dst = os.path.join(snap, n)
        if os.path.lexists(dst):
            if os.path.isdir(dst) and not os.path.islink(dst):
                shutil.rmtree(dst)
            else:
                os.remove(dst)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        real = os.path.realpath(src)
        if not os.path.exists(real):
            links[n] = {"state": "dangling"}
            continue
        got = export_link(real, cache, want_rev)
        if got is None:
            # Not in git (a natives cache, a store dir): copied in, because a link keeps moving (Godot writes .uid files next
            # to a gdextension through it), and the fingerprint then changes mid-run. Too big to copy stays a live link.
            if os.path.isdir(real) and dir_bytes(real) <= COPY_MAX:
                shutil.copytree(real, dst, symlinks=False)
                links[n] = {"state": "copy:" + real}
            else:
                os.symlink(real, dst)
                links[n] = {"state": "path:" + real}
        else:
            os.symlink(got[0], dst)
            links[n] = got[1]
    content, files = cmp.content_hash(snap)
    env, _ = cmp.env_hash()
    dirty = [x for x in cmp.git(checkout, "status", "--porcelain", "-uno").splitlines() if x]
    return {"snapshot": snap, "commit": cmp.git(checkout, "rev-parse", "--short=12", "HEAD"), "game_dirty_not_benched": len(dirty),
            "links": links, "content": content, "files": files, "env": env}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("checkout")
    ap.add_argument("outdir")
    ap.add_argument("--cache", default=os.environ.get("FROZEN_BENCH_SNAP_CACHE", os.path.expanduser("~/.cache/gs-bench-snap")))
    ap.add_argument("--rev", default=os.environ.get("FROZEN_BENCH_ADDON_REV", ""))
    a = ap.parse_args()
    try:
        print(json.dumps(build(a.checkout, a.outdir, a.cache, a.rev), sort_keys=True))
    except (RuntimeError, OSError) as e:
        print("bench_snapshot: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
