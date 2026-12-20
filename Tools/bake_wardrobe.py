"""Compile independent school panels and rebind the seated thigh targets.
Usage: python Tools/bake_wardrobe.py <app resources> <Clothing> <SchoolSeat-pose.bin>
The input palette is exported by Tests/run.sh --school-seat-pose.
"""
import hashlib
import json
from pathlib import Path
import plistlib
import sys

import bpy
import numpy as np


def bake(resources, clothing, pose):
    def read(name):
        return plistlib.loads((clothing / name).read_bytes())

    bones = [b['name'] for b in json.loads((resources / 'pet.json').read_bytes())['bones']]
    base = np.fromfile(resources / 'character.figure', '<f4').reshape(-1, 8)
    faces = np.fromfile(resources / 'character.tri', '<u4').reshape(-1, 3)
    lining = np.fromfile(resources / 'character-lining.tri', '<u4').reshape(-1, 3)
    joints = np.fromfile(resources / 'character.bone', '<u2').reshape(-1, 4)
    weights = np.fromfile(resources / 'character.weight', '<f4').reshape(-1, 4)
    bend = read('school-bend.bin')
    thigh = np.frombuffer(bend['thigh'], '<u4').reshape(-1, 5)
    joints[thigh[:, 0]] = thigh[:, 1:]
    assert len(joints) == len(base) == bend['bodyCount']
    skirt = np.array([name.startswith('Skirt') for name in bones])

    def mask(name):
        mesh = read(name + '.mesh')
        assert mesh['faceCount'] == len(faces)
        return np.unpackbits(np.frombuffer(mesh['hidden'], 'u1'), bitorder='little')[:len(faces)] != 0

    # Persist face ownership once. The runtime never samples a user's tinted atlas.
    atlas = bpy.data.images.load(str((clothing / 'school.jpg').resolve()))
    width, height = atlas.size
    pixels = np.array(atlas.pixels[:], dtype=np.float32).reshape(height, width, 4)
    uv = base[faces, 6:8].mean(1)
    rgb = pixels[(uv[:, 1]*height).astype(int) % height, (uv[:, 0]*width).astype(int) % width, :3]
    bpy.data.images.remove(atlas)
    skin = (rgb[:, 0] > .68) & (rgb[:, 0]-rgb[:, 2] > .10)
    x, y, z = base[faces, :3].mean(1).T * 1000
    sleeve = (abs(x)-64)*.83 - (y-925)*.56
    exposed = skin & (((abs(x) > 110) & (sleeve > 81)) | (y > 942))
    shirt = mask('tee') & ~exposed
    # Keep the dark folded return and lining with the skirt. Calves and
    # the moving outer thighs go into the independent body surface.
    pleats = mask('jeans') & (y > 550) & ~skin
    socks, shoes = mask('bare-legs'), mask('mary-janes')
    owners = np.select([shoes, socks, pleats, shirt], [4, 3, 2, 1], default=0).astype('u1')
    assert set(np.unique(owners)) == set(range(5))
    assert not np.any(socks & shoes)
    # Every coincident copy on a cut must have the same weights, including
    # the concealed return. A waist seam follows the original parent bone.
    _, groups = np.unique(base[:, :3], axis=0, return_inverse=True)
    groups = groups.ravel()
    def members(ids):
        return np.isin(groups, groups[ids.ravel()])
    # The original model has skin-coloured stitches inside the facing.
    # Only the two components continuous with the calves are moving legs.
    # Classify by welded connectivity so atlas noise cannot create islands
    # of independently moving triangles in the middle of the skirt.
    region = np.flatnonzero((owners == 0) & mask('jeans') & (y > 490) & (y < 690))
    candidates = groups[faces[region]]
    reached = np.zeros(len(base), bool)
    reached[candidates[y[region] < 580]] = True
    while True:
        upcoming = candidates[reached[candidates].any(1)]
        if reached[upcoming].all():
            break
        reached[upcoming] = True
    facing = region[~reached[candidates].any(1)]
    owners[facing] = 2
    on_body = members(faces[owners == 0])
    on_vest = members(faces[owners == 1])
    # Fade thigh dominance into the original pelvis/leg mix along the
    # inner return, preserving the zero-influence boundary at the waistband.
    def ease(u):
        t = np.clip(u, 0, 1)
        return t*t*(3-2*t)

    cloth = np.vstack((faces[owners == 2], lining))
    edges = cloth[:, [[0, 1], [1, 2], [2, 0]]].reshape(-1, 2)
    a, b = edges.T
    length = np.linalg.norm(base[a, :3]-base[b, :3], axis=1)
    a, b = groups[a], groups[b]
    distance = np.full(groups.max()+1, 1.)
    distance[groups[on_body & (base[:, 1] < .66)]] = 0
    for _ in range(32):
        prev = distance.copy()
        np.minimum.at(distance, a, prev[b]+length)
        np.minimum.at(distance, b, prev[a]+length)
        if np.array_equal(prev, distance):
            break
    fade = 1-ease(distance[groups]/.014)
    fade[on_body | on_vest] = 1
    corrected = (fade > 0) & (skirt[joints] & (weights > 0)).any(1)
    ids = np.flatnonzero(corrected)
    leg = np.where(base[ids, 0] > 0, bones.index('mixamorig:LeftUpLeg'), bones.index('mixamorig:RightUpLeg'))
    parent = np.array([bones.index('mixamorig:'+n.split('_')[-1]) if n.startswith('Skirt')
                       else i for i, n in enumerate(bones)])
    n = len(ids)
    amount = fade[ids, None]*skirt[joints[ids]]
    thigh_share = 1-ease((base[ids, 1:2]-.620)/.042)
    influence = np.zeros((n, len(bones)))
    ix = np.arange(n)[:, None]
    np.add.at(influence, (ix, joints[ids]), weights[ids]*(1-amount))
    np.add.at(influence, (ix, parent[joints[ids]]), weights[ids]*amount*(1-thigh_share))
    influence[np.arange(n), leg] += (weights[ids]*amount*thigh_share).sum(1)
    new = np.argsort(-influence, axis=1, kind='stable')[:, :4]
    new_weights = influence[ix, new]
    new_weights /= new_weights.sum(1, keepdims=True)
    assert not skirt[new[fade[ids] == 1]].any()
    assert np.isin([51269, 51255, 51912, 51307, 11251, 11232, 11256, 11260], ids).all()
    # Reproject the two existing seat keys through the new skinning matrices.
    # This preserves chair contact without ever assigning a pleat to the thigh.
    palette = np.fromfile(pose, '<f4').reshape(len(bones), 4, 4).transpose(0, 2, 1).astype(float)
    def blend(indices, w):
        return (palette[indices]*w[:, :, None, None]).sum(1)
    transform = np.linalg.solve(blend(new, new_weights), blend(joints[ids], weights[ids]))
    rows = np.fromfile(clothing / 'school-seat.bin', '<f4')[3:].reshape(-1, 10)
    points = np.tile(base[:, :3], (1, 2))
    points[rows[:, 0].view('<u4')] = rows[:, 1:7]
    targets = points[ids].astype(float).reshape(-1, 2, 3)
    placed = targets @ transform[:, :3, :3].transpose(0, 2, 1) + transform[:, None, :3, 3]
    # Keep the lining, thigh and outer folds on the same rounded slope
    # between the raised knee and the waist. Evaluate in seated space so
    # coincident copies (including UV splits) receive the same offset.
    x, y, z = base[:, :3].astype(float).T * 1000
    region = (np.abs(x) < 110) & (y > 580) & (y < 684)
    lip = np.flatnonzero(region)
    matrix = blend(joints[lip], weights[lip])
    raw = points[lip].astype(float).reshape(-1, 2, 3)
    xx, yy, zz = (raw @ matrix[:, :3, :3].transpose(0, 2, 1) + matrix[:, None, :3, 3]).transpose(2, 0, 1)
    ramp = ease((.103-np.abs(xx))/.034)*ease((zz+.020)/.040)*ease((.080-zz)/.027)
    ramp *= ease((yy-.370)/.026)*ease((y[lip, None]-580)/28)*ease((684-y[lip, None])/10)
    gap = yy-(.375+zz*.77)
    travel = np.maximum(0, gap)*ramp*.94
    fix = np.zeros((len(base), 2, 3))
    fix[lip, :, 1] = -.46*travel
    fix[lip, :, 2] = .69*travel
    # Give the outer pleat on the raised side clearance over the thigh.
    # The contact zone is inside the silhouette, above the seat support.
    side = ease((xx-.030)/.023)*ease((.106-xx)/.036)
    side *= ease((yy-.385)/.032)*ease((.48-yy)/.030)
    side *= ease((zz-.032)/.030)*ease((.140-zz)/.035)
    side *= ease((y[lip, None]-585)/22)*ease((675-y[lip, None])/29)
    side *= ease((z[lip, None]-17)/10)
    side *= (members(faces[owners == 2]) & ~on_body & ~on_vest)[lip, None]
    fix[lip, :, 0] = .013*side
    changed = np.flatnonzero((fix != 0).any(axis=(1, 2)) & ~corrected)
    placed += fix[ids] @ np.linalg.inv(blend(new, new_weights)[:, :3, :3]).transpose(0, 2, 1)
    other = points[changed].astype(float).reshape(-1, 2, 3)
    other += fix[changed] @ np.linalg.inv(blend(joints[changed], weights[changed])[:, :3, :3]).transpose(0, 2, 1)
    assert np.isfinite(other).all() and travel.max() < .08
    assert np.isfinite(placed).all()
    assert (np.linalg.norm(placed-targets, axis=2) < .25).all()
    joints[ids] = new
    weights[ids] = new_weights
    assert not (skirt[joints[on_body | on_vest]] & (weights[on_body | on_vest] > 0)).any()
    digest = hashlib.sha256(faces.tobytes() + lining.tobytes() + base.tobytes()).digest()
    result = dict(version=3, weights=new_weights.astype('<f4').tobytes(), topology=digest, count=len(base), owners=owners.tobytes(),
                  vertices=ids.astype('<u4').tobytes(), joints=new.astype('<u2').tobytes(),
                  seat=placed.astype('<f4').tobytes())
    result['foldIDs'] = changed.astype('<u4').tobytes()
    result['foldKeys'] = other.astype('<f4').tobytes()
    inputs = hashlib.sha256()
    for name in ['character.bone', 'character.weight', 'pet.json']:
        inputs.update((resources / name).read_bytes())
    for name in ['school-bend.bin', 'school-seat.bin', 'school-run.bin', 'tee.mesh', 'jeans.mesh',
                 'mary-janes.mesh', 'bare-legs.mesh', 'school.jpg']:
        inputs.update((clothing / name).read_bytes())
    for key in ['owners', 'vertices', 'joints', 'weights', 'seat', 'foldIDs', 'foldKeys']:
        inputs.update(result[key])
    result['checksum'] = inputs.digest()
    (clothing / 'school-panels.bin').write_bytes(plistlib.dumps(result, fmt=plistlib.FMT_BINARY))
    print('Body / top / skirt / socks / shoes:', np.bincount(owners), 'lining:', len(lining),
          'rebound:', len(ids), 'largest seat adjustment (mm):', np.linalg.norm(placed-targets, axis=2).max()*1000)


if __name__ == '__main__':
    bake(*map(Path, sys.argv[1:]))
