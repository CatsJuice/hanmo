"""Render the desk tools from the checked-in Blender projects. See README.md."""

from pathlib import Path

import bpy

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/DeskTools"


def strip_render_metadata(path):
    """Discard Blender's local file paths and render times without re-encoding pixels."""
    png = path.read_bytes()
    clean = bytearray(png[:8])
    offset = 8
    while offset < len(png):
        # Each chunk contains its length, type, payload and CRC.
        size = int.from_bytes(png[offset : offset + 4], "big")
        end = offset + 12 + size
        if png[offset + 4 : offset + 8] not in (b"tEXt", b"iTXt", b"zTXt", b"eXIf"):
            clean.extend(png[offset:end])
        offset = end
    path.write_bytes(clean)


def render(scene, asset, layer=""):
    path = CATALOG / f"{asset}.imageset" / f"{asset}.png"
    if not (path.parent / "Contents.json").is_file():
        raise ValueError(f"Missing image set for {asset}")
    for view in scene.view_layers:
        view.use = not layer or view.name == layer
    scene.render.filepath = str(path)
    bpy.ops.render.render(scene=scene.name, layer=layer, write_still=True)
    strip_render_metadata(path)


bpy.ops.wm.open_mainfile(filepath=str(HERE / "brushes.blend"))
for kind in ("xiaokai", "zhongkai", "dakai", "dou"):
    brush = bpy.data.scenes[kind]
    render(brush, f"Brush-{kind}", "Dry")
    render(brush, f"Brush-{kind}-ink", "Ink")

bpy.ops.wm.open_mainfile(filepath=str(HERE / "eraser.blend"))
render(bpy.data.scenes["eraser"], "Eraser")
