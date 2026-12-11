"""Adapter "fc-art": checks that need a pack's weapon art table (procedural reloads have no GLB clips).

Source config: {"adapter": "fc-art", "addon": "<dir under the source root>"}. The addon holds aw_weapon_art.gd and
view/aw_view_model_core.gd; models are matched by file stem against the art table's "model" names. Without an art row the
model is skipped, so this adapter only adds checks and never changes what is listed. A source whose addon has no
aw_weapon_art.gd (a weapons pack that is not built on the FC art table, e.g. zee-gs-weapons) gets no context and no checks.
"""
import os
import re

ROUND_STYLES = {"bolt": "round_sniper", "tube": "round_shell", "revolver": "round_pistol", "launcher": ""}
# A row's own "round" prop for launcher styles (its glb sits beside the weapon models).
LAUNCHER_ROUNDS = {"rocket": "rocket_round"}
# Reload class per model (weapon-prod-gate-1 criterion D): these launchers must not use the shared break-open "launcher" style.
REQUIRED_STYLES = {
    "grenade_launcher": ("cylinder",),
    "rocket_launcher": ("rocket_muzzle",),
    "quad_rocket_launcher": ("rear_tube",),
}
MAG_STYLES = {"magazine", "pistol", "cell", "belt"}
CLIPS = ("fire", "reload", "draw", "reload_empty", "inspect", "holster")


def context(source):
    addon = os.path.join(source["root"], source.get("addon", ""))
    art_path = os.path.join(addon, "aw_weapon_art.gd")
    if not os.path.isfile(art_path):
        return None
    art = open(art_path, encoding="utf-8").read()
    rows = {}
    for m in re.finditer(r'^\t&"(\w+)": \{(?=.*?"model": "(\w+)")(.*)$', art, re.M):
        style = re.search(r'"reload": \{"style": "(\w+)"', m.group(3))
        mag = re.search(r'"mag_node": "(\w+)"', m.group(3))
        rnd = re.search(r'"reload": \{[^}]*?"round": "(\w+)"', m.group(3))
        rows[m.group(2)] = {"style": style.group(1) if style else "", "mag_node": mag.group(1) if mag else "",
                            "round": rnd.group(1) if rnd else ""}
    core = os.path.join(addon, "view", "aw_view_model_core.gd")
    boxes = set()
    if os.path.exists(core):
        mb = re.search(r"MAG_BOXES[^{]*\{(.*?)^\}", open(core, encoding="utf-8").read(), re.S | re.M)
        if mb:
            boxes = {k[:-4] for k in re.findall(r'"([\w\-]+\.glb)"', mb.group(1))}
    return {"rows": rows, "boxes": boxes, "evidence": _evidence(addon), "styles": _styles(addon)}


def _read(path):
    return open(path, encoding="utf-8", errors="replace").read() if os.path.isfile(path) else ""


def _styles(addon):
    """The reload styles aw_reload_sequence.gd can build (its STYLES const), minus the no-op generic."""
    m = re.search(r"const STYLES[^=]*=\s*\[(.*?)\]", _read(os.path.join(addon, "view", "aw_reload_sequence.gd")), re.S)
    return {s for s in re.findall(r'&"(\w+)"', m.group(1))} - {"generic"} if m else set()


def _evidence(addon):
    """Clips the pack really authors: a keyed table with rows, not a word that appears somewhere in a .gd file."""
    keys = _read(os.path.join(addon, "view", "aw_weapon_pose_keys.gd"))
    have = set()
    for clip, const in (("draw", "DRAW_KEYS"), ("holster", "DRAW_KEYS"), ("inspect", "INSPECT_KEYS")):
        m = re.search(r"const %s[^=]*=\s*\[(.*?)^\]" % const, keys, re.S | re.M)
        if m and len(re.findall(r"\[\s*[-\d.]+\s*,", m.group(1))) >= 2:
            have.add(clip)
    return have


def check(source, rec, glb, ctx, audit):
    if ctx is None:   # no art table in this pack: the adapter does not apply
        return
    stem = os.path.splitext(os.path.basename(glb))[0]
    row = ctx["rows"].get(stem)
    if row is None:
        return
    flags = rec["flags"]
    style = row["style"]
    if style and style not in MAG_STYLES and (stem in ctx["boxes"] or row["mag_node"]):
        flags.append({"code": "MAG_STATIC_RELOAD", "severity": "error", "msg": "model has a box magazine but reload style '%s' never removes it" % style})
    need = REQUIRED_STYLES.get(stem)
    if need and style not in need:
        flags.append({"code": "RELOAD_STYLE_MISMATCH", "severity": "error",
                      "msg": "reload style '%s' is the shared break-open; %s needs %s" % (style or "none", stem, " or ".join(need))})
    prop = ROUND_STYLES.get(style) or LAUNCHER_ROUNDS.get(row.get("round", ""))
    if prop:
        pp = os.path.join(os.path.dirname(glb), prop + ".glb")
        if os.path.exists(pp):
            pinst, _b, _bd = audit.mesh_stats(*audit.read_glb(pp))
            pt = sum(pm["tris"] for _n, pm in pinst)
            if pt < 200:
                flags.append({"code": "PRIMITIVE_AMMO", "severity": "error", "msg": "reload prop %s is %d tris" % (prop, pt)})
    # Clips this weapon really has: a reload style the sequence builder knows (reload and reload_empty come from one
    # builder), and the pose key tables for draw/holster/inspect. Nothing is credited by the word appearing in a source file.
    have = {a["name"].lower() for a in rec["animations"]}
    authored = set(ctx["evidence"])
    if style in ctx["styles"] and (need is None or style in need):
        authored |= {"reload", "reload_empty"}
    authored.add("fire")
    for clip in authored - have:
        rec["animations"].append({"name": clip, "length": None, "tracks": 0, "flags": ["procedural"], "mag_displacement": None})
    rec["reload_style"] = style
