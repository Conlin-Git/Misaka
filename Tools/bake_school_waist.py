"""Blender 4.5: fit the cropped tee to the sewn skirt without changing tee.mesh.

Usage: python Tools/bake_school_waist.py <app resources> <clothing dir> [project.blend]
"""
import json
import plistlib
import sys
from pathlib import Path

import bpy
import bmesh
import numpy as np

source, clothing = map(Path, sys.argv[1:3])
bpy.ops.wm.read_factory_settings(use_empty=True)
rig = json.loads((source / 'pet.json').read_bytes())
bones = [j['name'] for j in rig['bones']]
hips = bones.index('mixamorig:Hips')
body = np.fromfile(source / 'character.figure', '<f4').reshape(-1, 8)
faces = np.fromfile(source / 'character.tri', '<u4').reshape(-1, 3)
weights = np.fromfile(source / 'character.weight', '<f4').reshape(-1, 4)
indices = np.fromfile(source / 'character.bone', '<u2').reshape(-1, 4)
tee = plistlib.loads((clothing / 'tee.mesh').read_bytes())
assert tee['faceCount'] == len(faces)
cut = np.unpackbits(np.frombuffer(tee['hidden'], 'u1'), bitorder='little')[:len(faces)].astype(bool)

# Recover the triangles just above the tee's cut. Keep their lower edge and
# all four influences bit-for-bit, including the duplicate vertices of UV seams.
centres = body[faces, :3].mean(1)
selection = cut & (centres[:, 1] < .734) & (abs(centres[:, 0]) < .125)
ids, triangles = np.unique(faces[selection], return_inverse=True)
triangles = triangles.reshape(-1, 3)
p = body[ids, :3].copy()
fixed = np.isin(ids, faces[~cut])
assert fixed.sum() > 100 and p[fixed, 1].max() < .710
w, j = weights[ids].copy(), indices[ids].copy()

# Turn the top in under the midriff. The lower part follows the pleats,
# the upper part shares the rigid hips transform of the tee's first row.
def smoothstep(t):
    t = np.clip(t, 0, 1)
    return t*t*(3-2*t)


x, y, z = p.T.copy()
angle = np.arctan2(x / .086, (z+.010) / .064)
mix = smoothstep((y-.696)/.018)
mix[fixed] = 0
lip = smoothstep((y-.704)/.010)
radius_x = .082 - .009*lip
radius_z = .058 - .008*lip
target = np.column_stack((np.sin(angle)*radius_x, .711+(y-.716)*.35, np.cos(angle)*radius_z-.007))
p += (target-p)*mix[:, None]
for k in np.flatnonzero(mix > 0):
    values = {int(b): float(a)*(1-mix[k]) for b, a in zip(j[k], w[k]) if a > 0}
    values[hips] = values.get(hips, 0) + mix[k]
    ranked = sorted(values.items(), key=lambda v: -v[1])[:4]
    j[k] = 0
    w[k] = 0
    for slot, (bone, value) in enumerate(ranked):
        j[k, slot], w[k, slot] = bone, value
    w[k] /= w[k].sum()

# Rounded facing over the irregular cut. Tuck both edges inward and
# interpolate the nearby skirt weights into the lower rows of the band.
columns = 128
rings = [(684, -5.0, 1), (684, 0.8, 1), (685, 1.5, .94), (691, 1.6, .7),
         (699, 1.3, .23), (707, 1.2, 0), (713, .7, 0), (714, 0, 0), (714, -4.5, 0)]
a = np.arange(columns)*2*np.pi/columns
sn, cs = np.sin(a), np.cos(a)
# Sample the outer envelope of the original folds around the hem.
base = np.column_stack((sn*.093, np.full(columns, .685), cs*.068-.013))
samples = np.unique(faces[(~cut) & (centres[:, 1] > .673) & (centres[:, 1] < .696) &
                          (abs(centres[:, 0]) < .125)])
bind = np.zeros((columns, len(bones)))
for col, point in enumerate(base):
    distance = np.linalg.norm(body[samples, :3]-point, axis=1)
    local = np.exp(-.5*(distance/.008)**2)
    np.add.at(bind[col], indices[samples], weights[samples]*local[:, None])
bind /= bind.sum(1)[:, None]
rows, uvs, iw, ij, facing = [], [], [], [], []
for row, (h, offset, follow) in enumerate(rings):
    t = (714-h)/30
    # The rear fold roots extend up to 7 mm past the ellipse. Follow the
    # fullness around the back, leaving 2 mm ease before turning in.
    rear = smoothstep((-cs+.09)/.68) * smoothstep((714-h)/14)
    rows.append(np.column_stack((sn*(81+13*t+offset+7*rear), h+2*t*np.maximum(-cs, 0),
                                 cs*(57+12*t+offset+8*rear)-7-6*t-2*rear))/1000)
    uvs.append(np.column_stack((a/(2*np.pi), np.full(columns, (h-684)/30))))
    influence = bind*follow
    influence[:, hips] += 1-follow
    palette = np.argsort(-influence, axis=1)[:, :4]
    share = np.take_along_axis(influence, palette, axis=1)
    iw.append(share/share.sum(1)[:, None])
    ij.append(palette)
    if row:
        for col in range(columns):
            start = len(ids)+(row-1)*columns
            l, r = start+col, start+(col+1)%columns
            facing.extend([(l, r, r+columns), (l, r+columns, l+columns)])
p = np.vstack([p]+rows)
uv = np.vstack([body[ids, 6:]]+uvs)
j = np.vstack([j]+ij).astype('<u2')
w = np.vstack([w]+iw).astype('<f4')
triangles = np.vstack((triangles, facing))
fixed = np.flatnonzero(fixed)

# Smooth only the interior. Preserve the cut and the UV boundaries. Keep
# the source order when exporting so the skirt edge never needs remapping.
mesh = bpy.data.meshes.new('School waist')
mesh.from_pydata(p[:, [0, 2, 1]] * [1, -1, 1], [], triangles.tolist())
bm = bmesh.new()
bm.from_mesh(mesh)
interior = [v for v in bm.verts if v.index < len(ids) and not v.is_boundary and .1 < mix[v.index] < .98]
for _ in range(3):
    bmesh.ops.smooth_vert(bm, verts=interior, factor=.28, use_axis_x=True, use_axis_y=True, use_axis_z=True)
bm.to_mesh(mesh)
bm.free()
mesh.update()
points = np.array([v.co for v in mesh.vertices], dtype='<f4')[:, [0, 2, 1]] * [1, 1, -1]
normals = np.array([v.normal for v in mesh.vertices])[:, [0, 2, 1]] * [1, 1, -1]
assert np.array_equal(points[fixed], body[ids[fixed], :3])
assert np.array_equal(w[fixed], weights[ids[fixed]]) and np.array_equal(j[fixed], indices[ids[fixed]])
assert np.allclose(w.sum(1), 1) and np.isfinite(points).all()
data = np.column_stack((points, normals, uv)).astype('<f4')
parts = [dict(finish='waistband', indices=triangles.astype('<u4').tobytes())]
pattern = dict(vertices=data.tobytes(), joints=j.tobytes(), weights=w.tobytes(), bones=bones, parts=parts,
               hidden=bytes(len(tee['hidden'])), faceCount=len(faces))
(clothing / 'school-waist.mesh').write_bytes(plistlib.dumps(pattern, fmt=plistlib.FMT_BINARY))
print('School waist:', len(points), 'vertices,', len(triangles), 'faces,', len(fixed), 'sewn vertices')
if len(sys.argv) > 3:
    obj = bpy.data.objects.new('Cropped tee / original skirt', mesh)
    bpy.context.collection.objects.link(obj)
    groups = [obj.vertex_groups.new(name=name) for name in bones]
    for i, (bones4, weights4) in enumerate(zip(j, w)):
        for bone, value in zip(bones4, weights4):
            if value > 0:
                groups[bone].add([i], float(value), 'REPLACE')
    obj.hide_set(True)

# A second shape for the bottom of a squat. The skirt and tee are separate
# draws, so evaluate the same falloff in bind space on both sides of the cut.
# Keep the top of the band above the roots of the flexed thighs, and ease
# the extra height out through the ribs. Never move the feet or knee chains.
def raised(points):
    x, y, z = points.T
    rise = (.035 + .205*(z+.010)) * smoothstep((y-.605)/.081)
    rise *= 1-smoothstep((y-.716)/.106)
    rise *= 1-smoothstep((abs(x)-.112)/.025)
    return np.column_stack((np.zeros(len(x)), rise, .085*rise))


def shape(name, base, faces, delta):
    used = np.flatnonzero((delta != 0).any(1))
    chosen = faces[np.isin(faces, used).any(1)]
    ids, local = np.unique(chosen, return_inverse=True)
    # Export only vertices touched by this key. Keep even unreferenced
    # vertices in the runtime buffers in their original index order.
    data = bpy.data.meshes.new(name)
    data.from_pydata(base[ids][:, [0, 2, 1]] * [1, -1, 1], [], local.reshape(-1, 3).tolist())
    obj = bpy.data.objects.new(name, data)
    bpy.context.collection.objects.link(obj)
    obj.shape_key_add(name='Basis')
    key = obj.shape_key_add(name='Squat')
    target = (base[ids]+delta[ids])[:, [0, 2, 1]] * [1, -1, 1]
    key.data.foreach_set('co', np.ascontiguousarray(target, dtype='<f4').ravel())
    key.value = 1
    coords = np.empty((len(ids), 3), dtype='<f4')
    key.data.foreach_get('co', coords.ravel())
    result = coords[:, [0, 2, 1]] * [1, 1, -1]
    keep = np.isin(ids, used)
    rows = np.column_stack((ids[keep], result[keep])).astype('<f4')
    assert np.isfinite(rows).all()
    print(name, len(rows), 'corrected vertices')
    return rows.tobytes()


base = body[:, :3]
delta = raised(base)
# The original back-of-thigh vertices carry some skirt weights. Detach
# those influences below the lining so a hanging pleat cannot tug on skin.
# Only transfer influences on entirely skin-coloured triangles. Leave the
# sewn curve and its duplicate UV vertices intact.
atlas = bpy.data.images.load(str((clothing / 'school.jpg').resolve()))
width, height = atlas.size
pixels = np.array(atlas.pixels[:], dtype=np.float32).reshape(height, width, 4)
uv = body[faces, 6:8].mean(1)
rgb = pixels[(uv[:, 1]*height).astype(int) % height, (uv[:, 0]*width).astype(int) % width, :3]
bpy.data.images.remove(atlas)
skin = (rgb[:, 0] > .68) & (rgb[:, 0]-rgb[:, 2] > .10)
thigh = np.setdiff1d(np.unique(faces[skin]), np.unique(faces[~skin]))
thigh = thigh[(base[thigh, 1] > .55) & (base[thigh, 1] < .637) & (base[thigh, 2] < -.021)]
skirt_bones = [i for i, n in enumerate(bones) if n.startswith('SkirtBack_') and n.endswith('UpLeg')]
influences = np.isin(indices[thigh], skirt_bones)
affected = thigh[influences.any(1)]
legs = np.where(base[affected, 0] > 0, bones.index('mixamorig:LeftUpLeg'), bones.index('mixamorig:RightUpLeg'))
new_ids = np.where(np.isin(indices[affected], skirt_bones), legs[:, None], indices[affected])
patch = np.column_stack((affected, new_ids)).astype('<u4')
assert not np.intersect1d(affected, ids[fixed]).size
# Keep the covered thigh inside the pleat roots during flexion. Taper
# radially across the leg opening so the exposed profile stays unchanged.
under = np.unique(faces[skin & (centres[:, 1] > .555) & (centres[:, 1] < .670)])
ux, uy, uz = base[under].T
taper = smoothstep((uy-.581)/.051)*(1-smoothstep((uy-.633)/.034))
delta[under, 0] -= (ux-np.sign(ux)*.053)*.29*taper
delta[under, 2] -= np.maximum(0, uz+.012)*.18*taper
delta[under, 1] *= 1-taper

# Let the front folds round over the lap instead of cutting through it.
cloth = np.unique(faces[(rgb[:, 0] < .46) & (centres[:, 1] > .575) & (centres[:, 1] < .680)])
xx, yy, zz = base[cloth].T
front = smoothstep((zz-.011)/.022)*smoothstep((.681-yy)/.030)
# Flare the outer pleats at the open side of a staggered squat.
side = smoothstep((abs(xx)-.088)/.010)*(1-smoothstep((yy-.616)/.044))
delta[cloth, 0] += .011*np.sign(xx)*side
delta[cloth, 2] += .009*front*smoothstep((yy-.587)/.037)
delta[cloth, 1] -= .008*front*smoothstep((.645-yy)/.046)*(1-smoothstep((abs(xx)-.025)/.06))

# UV islands and lining-only triangles duplicate positions. A corrective
# must move every copy or a narrow gap opens at the edge of a pleat.
sewn = np.flatnonzero((base[:, 1] > .55) & (base[:, 1] < .715))
_, copies = np.unique(base[sewn], axis=0, return_inverse=True)
copies = copies.ravel()
for axis in range(3):
    mean = np.bincount(copies, weights=delta[sewn, axis])/np.bincount(copies)
    delta[sewn, axis] = mean[copies]
lining = np.fromfile(source / 'character-lining.tri', '<u4').reshape(-1, 3)

tee_points = np.frombuffer(tee['vertices'], '<f4').reshape(-1, 8)[:, :3]
tee_faces = np.concatenate([np.frombuffer(part['indices'], '<u4').reshape(-1, 3) for part in tee['parts']
                            if part['finish'] != 'waistband'])
top = np.vstack((tee_points, points)).astype('<f4')
top_faces = np.vstack((tee_faces, triangles+len(tee_points)))
tee_delta = raised(top)
# Carry the same curvature across the 731 mm material boundary. Stopping
# the tuck at that ring leaves a ridge halfway between the tee and the band.
extension = np.unique(np.concatenate([np.frombuffer(part['indices'], '<u4') for part in tee['parts']
                                      if part['finish'] in ('waistExtension', 'midriff')]))
edge = top[extension]
tuck = smoothstep((.763-edge[:, 1])/.066)
front_tuck = smoothstep((edge[:, 2]+.018)/.056)*tuck
tee_delta[extension, 0] -= edge[:, 0]*(.038*tuck+.070*front_tuck)
tee_delta[extension, 2] -= (edge[:, 2]+.008)*.033*tuck + .010*front_tuck
# The inner lip must stay below the visible facing even when the pelvis
# is pitched forward. Keep the original seam entirely fixed.
lip_drop = smoothstep((points[:len(ids), 1]-.696)/.014)
lip_drop[fixed] = 0
tee_delta[len(tee_points):len(tee_points)+len(ids), 1] -= lip_drop*.010
# Sink the lining into the inside of the facing, never into the outer folds.
cuff = np.arange(len(top)-columns*len(rings), len(top))
front_cuff = smoothstep((top[cuff, 2]+.018)/.051)
tee_delta[cuff, 1] -= front_cuff*smoothstep((.714-top[cuff, 1])/.024)*.012
assert np.array_equal(delta[ids[fixed]], tee_delta[len(tee_points)+fixed])
keys = dict(thigh=patch.tobytes(), body=shape('School uniform', base, np.vstack((faces, lining)), delta),
            tee=shape('Tee and waist', top, top_faces, tee_delta),
            bodyCount=len(base), teeCount=len(top))
(clothing / 'school-bend.bin').write_bytes(plistlib.dumps(keys, fmt=plistlib.FMT_BINARY))
if len(sys.argv) > 3:
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=str(Path(sys.argv[3]).resolve()))
