"""Blender 4.5. Bake a sparse, run-only skin for the original uniform.

python Tools/bake_school_run.py <app resources> <clothing dir>
"""
import json
import plistlib
import sys
from pathlib import Path

import bpy
import numpy as np


def ease(t):
    t = np.clip(t, 0, 1)
    return t*t*(3-2*t)


source, clothing = map(Path, sys.argv[1:3])
names = [b['name'] for b in json.loads((source/'pet.json').read_bytes())['bones']]
skirt = np.array([name.startswith('Skirt') for name in names])
left, right = [names.index('mixamorig:'+side+'UpLeg') for side in ('Left', 'Right')]
body = np.fromfile(source/'character.figure', '<f4').reshape(-1, 8)
faces = np.fromfile(source/'character.tri', '<u4').reshape(-1, 3)
lining = np.fromfile(source/'character-lining.tri', '<u4').reshape(-1, 3)
joints = np.fromfile(source/'character.bone', '<u2').reshape(-1, 4)
weights = np.fromfile(source/'character.weight', '<f4').reshape(-1, 4)
# Start with the same back-of-thigh corrections as Character.schoolSkin.
bend = plistlib.loads((clothing/'school-bend.bin').read_bytes())
patch = np.frombuffer(bend['thigh'], '<u4').reshape(-1, 5)
joints[patch[:, 0]] = patch[:, 1:]
original_joints, original_weights = joints.copy(), weights.copy()

# The model has one textured surface for both the skin and the pleats.
# Sample triangle interiors in Blender. Handle all UV copies of each
# position together, excluding mixed points at the sewn boundary.
atlas = bpy.data.images.load(str((clothing/'school.jpg').resolve()))
width, height = atlas.size
pixels = np.array(atlas.pixels[:], dtype=np.float32).reshape(height, width, 4)
uv = body[faces, 6:8].mean(1)
rgb = pixels[(uv[:, 1]*height).astype(int) % height, (uv[:, 0]*width).astype(int) % width, :3]
bpy.data.images.remove(atlas)
skin = (rgb[:, 0] > .68) & (rgb[:, 0]-rgb[:, 2] > .10)
cloth = rgb[:, 0] < .46
p = body[:, :3]*1000
x, y, z = p.T
_, group = np.unique(p, axis=0, return_inverse=True)
group = group.ravel()


def members(triangles):
    return np.isin(group, group[triangles.ravel()])


leg = members(faces[skin])
fabric = members(faces[cloth])
bone = np.where(x > 0, left, right)
# Let the outer thigh follow the femur throughout the stride. The hip
# and inner leg bindings stay intact. Fade out under the waistband.
amount = ease((643-y)/23)
thigh = leg & ~fabric & (abs(x) < 125) & (y > 552) & (amount > 0)
for i in np.flatnonzero(thigh & skirt[joints].any(1)):
    slots = skirt[joints[i]]
    existing = np.flatnonzero(joints[i] == bone[i])
    if amount[i] == 1 or not existing.size:
        joints[i, slots] = bone[i]
    else:
        weights[i, existing[0]] += weights[i, slots].sum()*amount[i]
        weights[i, slots] *= 1-amount[i]

# Support the two front folds during knee lift, leaving the rear and
# centre free to swing. Transfer influences only on the cloth side.
panel = (fabric | members(lining)) & ~leg & (abs(x) < 125) & (y > 565)
support = .86*ease((abs(x)-20)/50)*ease((z+57)/52)*ease((682-y)/75)*ease((72-z)/39)
for i in np.flatnonzero(panel & (support > 0)):
    existing = np.flatnonzero(joints[i] == bone[i])
    slot = existing[0] if existing.size else np.argmin(weights[i])
    if not existing.size and support[i] < weights[i, slot]:
        continue
    joints[i, slot] = bone[i]
    weights[i] *= 1-support[i]
    weights[i, slot] += support[i]

changed = np.any((joints != original_joints) | (weights != original_weights), axis=1)
assert np.allclose(weights[changed].sum(1), 1, atol=1e-6)
assert not (skirt[joints[thigh & (y <= 620)]] & (weights[thigh & (y <= 620)] > 0)).any()
assert not (changed & ((y <= 552) | (y >= 682) | (leg & fabric))).any()
data = dict(count=len(p), vertices=np.flatnonzero(changed).astype('<u4').tobytes(),
            joints=joints[changed].tobytes(), weights=weights[changed].tobytes())
(clothing/'school-run.bin').write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
print('Run skin:', (changed & thigh).sum(), 'thigh vertices,', (changed & panel).sum(), 'pleat vertices')
