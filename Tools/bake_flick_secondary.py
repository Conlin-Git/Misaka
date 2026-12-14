"""Bake Blender pose curves for the hair and skirt of the standing flick.

Run with Blender's Python (`bpy` 4.5) and pass the output JSON path.
The optional second path saves the editable Blender controls.
"""
import json
import math
from pathlib import Path
import sys

import bpy


RELEASE = 43
FRAME_COUNT = 78
# Euler angles around the character's model axes, in degrees.
CURVES = {
    "Fringe_R": [
        (0, (0, 0, 0)), (21, (1, -1, -2)), (36, (2, -4, -4)),
        (43, (2, -4, -3)), (47, (-8, 8, 14)), (52, (5, -5, -8)),
        (58, (-2, 2, 4)), (65, (0, 0, -1)), (72, (0, 0, 0)),
    ],
    "SkirtFront": [
        (0, (0, 0, 0)), (24, (1, -2, 0)), (39, (-1, -3, 0)),
        (43, (0, -2, 1)), (48, (-6, 6, 7)), (54, (2, -3, -4)),
        (61, (-1, 1, 2)), (70, (0, 0, 0)),
    ],
    "SkirtBack": [
        (0, (0, 0, 0)), (24, (0, -1, 0)), (43, (0, -1, 0)),
        (50, (4, 5, 6)), (56, (-2, -3, -3)), (63, (1, 1, 1)),
        (72, (0, 0, 0)),
    ],
}
CONTROLS = {
    "Fringe_R": (-0.057, 1.10, 0.001),
    "SkirtFront": (0, 0.7258, 0.025),
    "SkirtBack": (0, 0.7258, -0.05),
}


def bake(output, project=None):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.fps = 30
    scene.frame_start, scene.frame_end = 0, FRAME_COUNT-1
    scene.timeline_markers.new("Release", frame=RELEASE)
    rig = bpy.data.armatures.new("Otoha - hair and pleat controls")
    control = bpy.data.objects.new(rig.name, rig)
    scene.collection.objects.link(control)
    bpy.context.view_layer.objects.active = control
    control.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT")
    for name, (x, y, z) in CONTROLS.items():
        bone = rig.edit_bones.new(name)
        bone.head = (x, y, z)
        bone.tail = (x, y+0.065, z)
    bpy.ops.object.mode_set(mode="POSE")
    for name, keys in CURVES.items():
        bone = control.pose.bones[name]
        bone.rotation_mode = "XYZ"
        for frame, angles in keys:
            bone.rotation_euler = tuple(math.radians(value) for value in angles)
            bone.keyframe_insert("rotation_euler", frame=frame, group=name)
    action = control.animation_data.action
    action.name = "Coin flick - secondary motion"
    for layer in action.layers:
        for strip in layer.strips:
            for bag in strip.channelbags:
                for curve in bag.fcurves:
                    for key in curve.keyframe_points:
                        key.handle_left_type = "AUTO_CLAMPED"
                        key.handle_right_type = "AUTO_CLAMPED"

    frames = []
    for frame in range(FRAME_COUNT):
        scene.frame_set(frame)
        frames.append([
            [round(value, 6) for value in control.pose.bones[name].rotation_euler]
            for name in CURVES
        ])
    output.write_text(json.dumps({"releaseFrame": RELEASE, "frames": frames}, separators=(",", ":"))+"\n")
    if project:
        scene.frame_set(RELEASE+5)
        bpy.ops.wm.save_as_mainfile(filepath=str(project.resolve()))


if __name__ == "__main__":
    args = sys.argv[sys.argv.index("--")+1:] if "--" in sys.argv else sys.argv[1:]
    bake(*(Path(arg) for arg in args))
