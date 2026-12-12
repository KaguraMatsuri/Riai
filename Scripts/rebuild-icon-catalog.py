#!/usr/bin/env python3
"""Replace the bitmap renditions in the MT-Aigis icon catalog with Riai artwork."""

import argparse
import json
import shutil
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ICON_SIZES = {
    32: "icon_32x32.png",
    64: "icon_32x32@2x.png",
    128: "icon_128x128.png",
    256: "icon_256x256.png",
    512: "icon_512x512.png",
    1024: "icon_512x512@2x.png",
}


def transparent_png(width, height):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    pixels = bytes(height * (1 + width * 4))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def replace_artwork(catalog, iconset, character):
    manifest = json.loads((catalog / "manifest.json").read_text())
    foreground_count = atlas_count = preview_count = 0
    for rendition in manifest["renditions"]:
        name = rendition["name"]
        width, height = rendition["width"], rendition["height"]
        content = rendition["content"]
        kind = content["type"]
        if kind == "raw-payload" and name == "image.png" and (width, height) == (1024, 1024):
            shutil.copyfile(character, catalog / content["preview"])
            foreground_count += 1
        elif kind == "image" and name.startswith("ZZZZPackedAsset-"):
            # scar rebuilds this atlas by pasting in the updated small icon crops.
            (catalog / content["file"]).write_bytes(transparent_png(width, height))
            atlas_count += 1
        elif kind in ("image", "link") and name.startswith("Icon") and width == height:
            filename = content["preview"] if kind == "link" else content["file"]
            shutil.copyfile(iconset / ICON_SIZES[width], catalog / filename)
            preview_count += 1
        elif kind in ("image", "link", "raw-payload"):
            raise ValueError(f"Unexpected bitmap rendition: {name}")
    if (foreground_count, atlas_count, preview_count) != (1, 1, 7):
        raise ValueError("The input does not match the MT-Aigis icon catalog layout")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scar", type=Path, required=True)
    parser.add_argument("--template", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "Packaging/Assets.car")
    args = parser.parse_args()
    character = ROOT / "Packaging/Riai.icon/Assets/Character.png"

    with tempfile.TemporaryDirectory(prefix="riai-icon-") as work:
        work = Path(work)
        catalog = work / "catalog"
        iconset = work / "Riai.iconset"
        output = work / "Assets.car"
        subprocess.run([args.scar.resolve(), "decompile", args.template.resolve(), "--out", catalog], check=True)
        subprocess.run(["swift", ROOT / "Scripts/Icon.swift", character, iconset], check=True)
        replace_artwork(catalog, iconset, character)
        subprocess.run([args.scar.resolve(), "compile", catalog, "--out", output], check=True)
        info = json.loads(subprocess.check_output(["assetutil", "--info", output]))
        appearances = {row.get("Appearance") for row in info if row.get("AssetType") == "IconImageStack"}
        if appearances != {"NSAppearanceNameAqua", "NSAppearanceNameDarkAqua", "ISAppearanceTintable"}:
            raise ValueError("The compiled catalog is missing the expected icon appearances")
        shutil.copyfile(output, args.output)


if __name__ == "__main__":
    main()
