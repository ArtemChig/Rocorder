"""Build the Voxel Gun release files into dist/:

    rocorder_voxelgun.lua            the recorder, run it in the executor
    rocorder_importer-<version>.zip  the Blender add-on, installed as it is

The add-on zip carries MaterialBridge and ParticleBridge, so nothing else has to be on the
machine it is installed on. Bridge sources come from the sibling RO3D checkout, or from
--bridges <folder holding MaterialBridge/ and ParticleBridge/>.
"""
import argparse
import os
import re
import shutil
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BRIDGE_FILES = (
    "MaterialBridge/python/material_bridge.py",
    "MaterialBridge/python/rbx_textures.py",
    "ParticleBridge/python/pb_sim.py",
    "ParticleBridge/python/pb_blender.py",
)
VERSIONED = (
    ("blender_addon/rocorder_importer.py", r'^ROCORDER_VERSION = "([^"]+)"'),
    ("voxelgun/rocorder_voxelgun.lua", r'^local ROCORDER_VERSION\s*= "([^"]+)"'),
    ("rocorder.lua", r'^local ROCORDER_VERSION\s*= "([^"]+)"'),
    ("xeno_loader.lua", r'^local ROCORDER_LOADER_VERSION\s*= "([^"]+)"'),
)


def version():
    found = {}
    for rel, pat in VERSIONED:
        with open(os.path.join(ROOT, rel), encoding="utf-8") as fh:
            src = fh.read()
        found[rel] = re.search(pat, src, re.M).group(1)
        if rel.endswith(".py"):
            tup = re.search(r'"version": \((\d+), (\d+), (\d+)\)', src).groups()
            found["bl_info"] = ".".join(tup)
    if len({v.split("-")[0] for v in found.values()}) != 1:
        raise SystemExit("versions disagree: {}".format(found))
    return found["voxelgun/rocorder_voxelgun.lua"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bridges", default=os.path.join(os.path.dirname(ROOT), "RO3D"))
    ap.add_argument("--out", default=os.path.join(ROOT, "dist"))
    a = ap.parse_args()
    ver = version()
    os.makedirs(a.out, exist_ok=True)
    lua = os.path.join(a.out, "rocorder_voxelgun.lua")
    shutil.copyfile(os.path.join(ROOT, "voxelgun", "rocorder_voxelgun.lua"), lua)
    out = os.path.join(a.out, "rocorder_importer-{}.zip".format(ver))
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.write(os.path.join(ROOT, "blender_addon", "rocorder_importer.py"), "rocorder_importer/__init__.py")
        for rel in BRIDGE_FILES:
            z.write(os.path.join(a.bridges, *rel.split("/")), "rocorder_importer/" + rel)
    for p in (lua, out):
        print("{}  {:,} bytes".format(p, os.path.getsize(p)))


if __name__ == "__main__":
    main()
