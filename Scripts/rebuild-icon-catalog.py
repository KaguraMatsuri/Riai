#!/usr/bin/env python3
"""Replace the bitmap renditions in the MT-Aigis icon catalog with Riai artwork."""

import argparse
import base64
import json
import plistlib
import shutil
import struct
import subprocess
import tempfile
import uuid
import zlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def transparent_png(width, height):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    pixels = bytes(height * (1 + width * 4))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def replace_artwork(catalog, character):
    manifest = json.loads((catalog / "manifest.json").read_text())
    foreground_count = atlas_count = 0
    previews = []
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
            # Leave the flat renditions empty until Icon Services renders the new stack.
            (catalog / filename).write_bytes(transparent_png(width, height))
            previews.append((width, catalog / filename))
        elif kind in ("image", "link", "raw-payload"):
            raise ValueError(f"Unexpected bitmap rendition: {name}")
        if name in ("IconGroup", "Icon.iconstack"):
            remove_foreground_glass(rendition)
    if (foreground_count, atlas_count, len(previews)) != (1, 1, 7):
        raise ValueError("The input does not match the MT-Aigis icon catalog layout")
    (catalog / "manifest.json").write_text(json.dumps(manifest))
    return previews


def remove_foreground_glass(rendition):
    # The template stores effect data per layer, with an 8-byte header.
    # The stack has the canvas gradient first, then the portrait group.
    effects = rendition["extra_tlvs"]
    lighting = bytearray(base64.b64decode(effects["0x3fc"], validate=True))
    material = bytearray(base64.b64decode(effects["0x3fd"], validate=True))
    is_stack = rendition["name"] == "Icon.iconstack"
    count = 2 if is_stack else 1
    if (len(lighting) != 8 + 13 * count or len(material) != 8 + 20 * count
            or struct.unpack_from("<I", lighting)[0] != count
            or struct.unpack_from("<I", material)[0] != count):
        raise ValueError("Unexpected layer effect layout in the icon template")

    # Clear lighting on the portrait and its group. In the material record,
    # clear specular and translucency while preserving the shadow underneath.
    start = 8 + 13 * (count - 1)
    lighting[start:start + 13] = bytes(13)
    if is_stack:
        group_material = 8 + 20
        material[group_material:group_material + 8] = bytes(8)
    effects["0x3fc"] = base64.b64encode(lighting).decode("ascii")
    effects["0x3fd"] = base64.b64encode(material).decode("ascii")


def render_previews(scar, catalog, work):
    contents = work / "Preview.app/Contents"
    executable = contents / "MacOS/Preview"
    executable.parent.mkdir(parents=True)
    resources = contents / "Resources"
    resources.mkdir()
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": f"local.riai.preview.{uuid.uuid4()}",
        "CFBundleExecutable": "Preview",
        "CFBundlePackageType": "APPL",
        "CFBundleIconName": "Icon",
        "CFBundleVersion": "1",
    }))
    subprocess.run([scar, "compile", catalog, "--out", resources / "Assets.car"], check=True)
    subprocess.run(["swiftc", ROOT / "Scripts/IconPreviews.swift", "-o", executable], check=True)
    subprocess.run([executable, work], check=True)


def preserve_mask_alpha(output):
    # scar 0.5.4 sets the opaque bit on re-encoded LZFSE bitmaps, even with
    # transparent corners. Match the template's four large icons and one atlas.
    data = output.read_bytes()
    for chunks, count in [(1, 3), (4, 2)]:
        opaque = struct.pack("<4sIII4s", b"MLEC", 3, 4, chunks, b"KCBC")
        transparent = struct.pack("<4sIII4s", b"MLEC", 1, 4, chunks, b"KCBC")
        if data.count(opaque) == count:
            data = data.replace(opaque, transparent)
    output.write_bytes(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scar", type=Path, required=True)
    parser.add_argument("--template", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "Packaging/Assets.car")
    args = parser.parse_args()
    character = ROOT / "Packaging/Riai.icon/Assets/Character.png"

    build = ROOT / ".build"
    build.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="riai-icon-", dir=build) as work:
        work = Path(work)
        catalog = work / "catalog"
        output = work / "Assets.car"
        scar = args.scar.resolve()
        subprocess.run([scar, "decompile", args.template.resolve(), "--out", catalog], check=True)
        previews = replace_artwork(catalog, character)
        render_previews(scar, catalog, work)
        for size, destination in previews:
            shutil.copyfile(work / f"{size}.png", destination)
        subprocess.run([scar, "compile", catalog, "--out", output], check=True)
        preserve_mask_alpha(output)
        info = json.loads(subprocess.check_output(["assetutil", "--info", output]))
        if any(row.get("Opaque") for row in info):
            raise ValueError("The compiled icon catalog lost mask transparency")
        appearances = {row.get("Appearance") for row in info if row.get("AssetType") == "IconImageStack"}
        if appearances != {"NSAppearanceNameAqua", "NSAppearanceNameDarkAqua", "ISAppearanceTintable"}:
            raise ValueError("The compiled catalog is missing the expected icon appearances")
        for row in info:
            for layer in row.get("Layers", []):
                if layer.get("Name") in {"Icon/Group", "Icon_Assets/foreground-1024"} and any(
                    layer.get(effect) for effect in (
                        "LayerHasLightingEffects", "LayerHasSpecular", "LayerTranslucency",
                    )
                ):
                    raise ValueError("The portrait still has a foreground glass effect")
        shutil.copyfile(output, args.output)


if __name__ == "__main__":
    main()
