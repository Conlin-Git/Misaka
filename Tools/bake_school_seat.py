"""Blender 4.5. Rebuild the local school SideSit shape key from the original clip.

python Tools/bake_school_seat.py <app resources> <clothing> <fitted pose> [SchoolSeat.blend]
"""
import json
import plistlib
import sys
from collections import deque
from pathlib import Path

import bpy
import numpy as np
from mathutils import Matrix, Quaternion, Vector
from mathutils.kdtree import KDTree

source, clothing = map(Path, sys.argv[1:3])
bpy.ops.wm.read_factory_settings(use_empty=True)
rig = json.loads((source / 'pet.json').read_bytes())['bones']
names = [b['name'] for b in rig]
clip = np.fromfile(source / 'SideSit-skirt.bin', '<f4').reshape(-1, len(rig), 10)
hips, seat = names.index('mixamorig:Hips'), names.index('Seat_Prop')
chair = np.fromfile(source/'chair.vertex', '<f4').reshape(-1, 8)


def sample(frame):
    world, skin = [], []
    for b, v in zip(rig, frame):
        local = Matrix.LocRotScale(Vector(v[:3]), Quaternion(v[[6, 3, 4, 5]]).normalized(), Vector(v[7:]))
        m = world[b['parent']] @ local if b['parent'] >= 0 else local
        world.append(m)
        skin.append(np.array(m) @ np.reshape(b['inverse'], (4, 4)).T)
    skin = np.array(skin)
    skin[:, :3, 3] *= 1000
    prop = skin[seat]
    placed = (chair[:, :3]*1000) @ prop[:3, :3].T+prop[:3, 3]
    up = chair[:, 3:6] @ prop[:3, :3].T
    level = np.max(placed[(up[:, 1] > .9) & (placed[:, 1] < world[hips].translation.y*1000), 1])
    return skin, level, placed


skin, level, placed = sample(clip[round(.60 * (len(clip)-1))])
# WardrobePose places the hands on the lap after sampling SideSit.
fitted = np.fromfile(sys.argv[3], '<f4').reshape(len(rig), 4, 4).transpose(0, 2, 1).astype(float)
fitted[:, :3, 3] *= 1000
arms = np.array([name.endswith(('Arm', 'Shoulder')) or 'Hand' in name for name in names])
skin[arms] = fitted[arms]
left, right = [names.index('mixamorig:'+s) for s in ('LeftUpLeg', 'RightUpLeg')]

body = np.fromfile(source / 'character.figure', '<f4').reshape(-1, 8)
faces = np.fromfile(source / 'character.tri', '<u4').reshape(-1, 3)


def ease(t):
    t = np.clip(t, 0, 1)
    return t*t*(3-2*t)


def unit(v):
    return v / np.maximum(1.e-10, np.linalg.norm(v, axis=-1, keepdims=True))


def blender(points):
    return points[:, [0, 2, 1]] * [1, -1, 1] * .001


def scene(points):
    return points[:, [0, 2, 1]] * [1, 1, -1]


lining = np.fromfile(source / 'character-lining.tri', '<u4').reshape(-1, 3)
weights = np.fromfile(source / 'character.weight', '<f4').reshape(-1, 4)
indices = np.fromfile(source / 'character.bone', '<u2').reshape(-1, 4)
patch = plistlib.loads((clothing / 'school-bend.bin').read_bytes())
thigh = np.frombuffer(patch['thigh'], '<u4').reshape(-1, 5)
indices[thigh[:, 0]] = thigh[:, 1:]

# Work in the actual crossed-leg pose on the original triangles. Keep the
# two material slots and every UV split. Nothing below the thigh is keyed.
p = body[:, :3].astype(float)*1000
x, y, z = p.T
# figure.swift limits knee shaping to 88 mm from the 396 mm knee.
region = (y > 540) & (y < 684) & (abs(x) < 125)
region |= (y > 505) & (y <= 540) & (x < 0) & (abs(x) < 100) & (z < -12)
tri = np.vstack((faces, lining))
local = tri[region[tri].any(1)]
ids = np.unique(local)
mix = (skin[indices]*weights[:, :, None, None]).sum(1)
q = (mix[:, :3, :3] @ p[:, :, None])[:, :, 0]+mix[:, :3, 3]
target = q.copy()
normals = body[:, 3:6].copy()
# Keep geometric neighbours, including the original lining, on the
# same falloff across the seam. The zone narrows before the waist.
radial = np.hypot((abs(x)-51)/41, (z+12)/42)
leg_mask = (1-ease((radial-1.007)/.125))*ease((abs(x)-3)/19)

leg = np.flatnonzero(region & (leg_mask > 0))
sign = np.sign(x[leg])
bone = np.where(sign > 0, left, right)
flex = skin[bone, :3, :3]
rigid = (flex @ p[leg, :, None])[:, :, 0]+skin[bone, :3, 3]
h = y[leg]
amount = ease((h-550)/35)*ease((681-h)/26)*leg_mask[leg]
tuck = ease((h-568)/92)
# Ease the stamped ridge at the original hem into the local radius.
rad = np.column_stack((x[leg]-sign*51, np.zeros_like(h), z[leg]+12))
smooth = unit(rad)
width = (41-6*tuck-np.linalg.norm(rad, axis=1))*ease((h-582)/40)*ease((radial[leg]-.5)/.4)
offset = smooth*width[:, None]
offset[:, 0] -= sign*tuck*(7+5*ease((h-610)/45))
offset[:, 1] += 6*tuck
offset[:, 2] += 3*tuck
rigid += (flex @ offset[:, :, None])[:, :, 0]
target[leg] += (rigid-q[leg])*amount[:, None]
inv = np.linalg.inv(mix[:, :3, :3])
ridge = ease((h-570)/48)*ease((radial[leg]-.4)/.37)
rounded = unit(normals[leg]+(smooth-normals[leg])*ridge[:, None])
n = (inv[leg] @ flex @ rounded[:, :, None])[:, :, 0]
normals[leg] = unit(normals[leg]+(n-normals[leg])*amount[:, None])

# Let the existing pleats drape over the crossing, with no extra fabric.
skirt = np.flatnonzero(region & (y > 575))
xx, yy, zz = q[skirt].T
# The raised thigh supports the right half in front view. Preserve
# the transverse span and the pleats. Drop the free edge on both sides.
reach = ease((684-y[skirt])/19)*ease((zz-43)/109)*(1-leg_mask[skirt])
sag = 6+50*ease((28-xx)/83)+6*ease((-60-xx)/50)+42*ease((xx-37)/75)
fall = reach*ease((yy-333)/108)
target[skirt, 1] -= sag*fall
# Keep the lower rim a continuous fold where the two supporting heights meet.
target[skirt, 1] -= 13*ease((zz-107)/45)*np.exp(-((xx+27)/25)**2)*fall
target[skirt, 2] += (2+8*ease((126-abs(xx))/46)+5*ease((xx-16)/45))*fall
# Guide the upper folds over the two supports with a soft height limit.
guide = 452+42*ease((xx+62)/92)-64*ease((-xx-55)/78)-80*ease((xx-26)/117)
high = target[skirt, 1]-guide
target[skirt, 1] -= .43*(high+np.hypot(high, 10))*ease((zz-24)/28)*ease((684-y[skirt])/12)
# Seat the pelvis, gently tapering to the unchanged knees and waistband.
xx, yy, zz = target.T.copy()
lower = ease((y-505)/146)*ease((-12-z)/32)*ease(-x/12)
lap = np.maximum(lower, ease((y-540)/130))*ease((684-y)/32)*ease((435-yy)/90)
settle = ease((232-zz)/212)*ease((zz+92)/40)
target[:, 1] -= 41*settle*lap

# Roll the loose side panels around the thighs. The outermost crease
# keeps its span while the lip turns inwards and forward at the seat.
sx, sy, sz = q.T
wing = ease((abs(sx)-78)/30)*ease((sz-14)/82)*ease((184-sz)/48)*(1-leg_mask)
fall = ease((457-sy)/79)*ease((684-y)/63)*wing
target[:, 1] -= 69*fall
curl = ease((sz-86)/54)*fall
target[:, 0] -= np.sign(xx)*33*curl
target[:, 2] += 14*curl
# Follow the seated thigh into the pelvis without an abrupt lip.
under = ease((y-575)/42)*ease((678-y)/38)*ease((-5-z)/43)*ease((97-abs(x))/18)
target[:, 1] += ease((x+8)/41)*under*8
target[:, 2] -= ease((x+8)/41)*under*18
# Quiet the lower part of the crossing leg beneath the edge of the cloth.
turn = ease((y-565)/48)*ease((668-y)/27)*ease((8-z)/38)*ease((98-abs(x))/13)
target[:, 0] -= np.sign(x)*6*turn
target[:, 1] += 8*turn*ease(x/33)
# Bound changes of displacement along short edges. The original lining
# contains sub-millimetre triangles cut across the UV seam.
pairs = np.stack((local.ravel(), np.roll(local, -1, axis=1).ravel()), axis=1)
edges, single, counts = np.unique(np.sort(pairs, axis=1), axis=0, return_index=True, return_counts=True)
i, k = edges.T
limit = np.linalg.norm(p[i]-p[k], axis=1)*2.4
shift = target-q
for _ in range(28):
    diff = shift[k]-shift[i]
    length = np.linalg.norm(diff, axis=1)
    use = length > limit+.0001
    correction = diff[use]*(1-limit[use]/length[use])[:, None]
    count = np.bincount(edges[use].ravel(), minlength=len(p))
    adjust = np.zeros_like(shift)
    np.add.at(adjust, i[use], correction)
    np.add.at(adjust, k[use], -correction)
    shift[ids] += .48*adjust[ids]/np.maximum(1, count[ids, None])
    shift[~region] = 0
target = q+shift

# Find opposite edges at split UVs in the rest mesh. Match both endpoints
# before moving them together, leaving triangles and texture islands intact.
boundary = pairs[single[counts == 1]]
boundary = boundary[region[boundary].all(1) & (y[boundary].min(1) > 510)]
tree = KDTree(len(boundary))
for index, (a, b) in enumerate(boundary):
    tree.insert(p[a], index)
tree.balance()
parents = np.arange(len(p))


def root(v):
    while parents[v] != v:
        v = parents[v]
    return v


for a, b in boundary:
    best, score = None, .6**2
    for _, index, dist in tree.find_range(p[b], .6):
        c, d = boundary[index]
        error = dist*dist+np.sum((p[a]-p[d])**2)
        if a != c and b != d and error < score:
            score, best = error, (c, d)
    if best is not None:
        c, d = best
        parents[root(a)] = root(d)
        parents[root(b)] = root(c)
group = np.array([root(v) for v in ids])
for dim in range(3):
    avg = np.bincount(group, weights=target[ids, dim])/np.maximum(1, np.bincount(group))
    target[ids, dim] = avg[group]
# Reconcile copies along split UVs and the edge shared with the lining.
_, copies = np.unique(p[ids], axis=0, return_inverse=True)
copies = copies.ravel()
for dim in range(3):
    avg = np.bincount(copies, weights=target[ids, dim])/np.bincount(copies)
    target[ids, dim] = avg[copies]
# Ease the tips of the pleats without changing the width or adding faces.
outer = ids[region[ids] & (y[ids] > 578) & (q[ids, 2] > 35) & (radial[ids] > 1.07)]
tree = KDTree(len(outer))
for index in outer:
    tree.insert(target[index], int(index))
tree.balance()
soft = target.copy()
for index in outer:
    local_ids = [j for _, j, _ in tree.find_range(target[index], 9)]
    soft[index] = np.mean(target[local_ids], axis=0)
strength = ease((y-577)/14)*ease((684-y)/11)*ease((radial-1.07)/.18)*ease((q[:, 2]-32)/26)
target[outer, 1:] += (soft-target)[outer, 1:]*strength[outer, None]*.8
# Keep a thin layer of the original pleats on top of the actual chair.
# Let the final few centimetres spread gently around the seated edge.
edge = ease((380-target[:, 1])/75)*ease((sz-85)/46)*ease((abs(sx)-81)/28)*(1-leg_mask)
target[:, 0] -= np.sign(xx)*20*edge
target[:, 2] += edge
# Round the turn from the hanging fold to the part resting on the chair.
lip = ease((370-target[:, 1])/46)*ease((sz-93)/38)*ease((abs(sx)-91)/17)*(1-leg_mask)
tree = KDTree(len(outer))
for index in outer:
    tree.insert(q[index], int(index))
tree.balance()
for index in outer[lip[outer] > 0]:
    neighbours = [j for _, j, _ in tree.find_range(q[index], 10)]
    soft[index] = target[neighbours].mean(0)
target[outer] += (soft-target)[outer]*lip[outer, None]*.86
# Continue the fold on the raised side under the load. Carry the
# material forward onto the seat, keeping the back pleats in place.
roll = ease((383-target[:, 1])/71)*ease((sz-87)/37)*ease((sx-72)/28)*(1-leg_mask)
target[:, 0] -= 23*roll
target[:, 2] += 8*roll
height = target[:, 1]-level
target[:, 1] += .5*(-height+np.hypot(height, 3))*ease((360-target[:, 1])/26)
# The two UV islands of the support leg have a T-junction: one edge
# corresponds to two opposite edges. Preserve the subdivision ratio.
a, b, middle = 19634, 19587, 19824
edge = p[b]-p[a]
t = np.dot(p[middle]-p[a], edge)/np.dot(edge, edge)
assert 0 < t < 1 and np.linalg.norm(p[a]+edge*t-p[middle]) < .2
target[middle] = (1-t)*target[a]+t*target[b]
target[~region] = q[~region]

# Work only on exposed skin past the cuff. Distances along the arm are
# measured on the original diagonal rest axis, in mm.
along = .83*(abs(x)-64)-.56*(y-925)
hand_mask = arms[indices[:, 0]] & (abs(x) > 125) & (along > 94)
hand = np.flatnonzero(hand_mask)
ids = np.union1d(ids, hand)
assert (y[hand] > 700).all()


def repair_hands():
    # A smooth variation of the bend across the elbow and wrist prevents
    # the radial pinches caused by sparse, irregular forearm weights.
    s = along[hand]
    side = (x[hand] < 0).astype(int)
    upper, lower, palm = [skin[[names.index('mixamorig:'+a+part) for a in ('Left', 'Right')]][side]
                          for part in ('Arm', 'ForeArm', 'Hand')]
    elbow = ease((s-119)/94)[:, None, None]
    wrist = ease((s-236)/55)[:, None, None]
    binding = upper+(lower-upper)*elbow+(palm-lower)*wrist
    curved = (binding[:, :3, :3] @ p[hand, :, None])[:, :, 0]+binding[:, :3, 3]
    fade = ease((s-94)/18)
    strength = fade*ease((295-s)/25)
    points = q[hand]+(curved-q[hand])*strength[:, None]

    # Group the copies along UV islands without changing topology or UVs.
    tree = KDTree(len(hand))
    for i in hand:
        tree.insert(p[i], int(i))
    tree.balance()
    for i in hand:
        for _, j, _ in tree.find_range(p[i], .53):
            if j < i:
                parents[root(i)] = root(j)
    unique, group = np.unique([root(i) for i in hand], return_inverse=True)
    group = group.ravel()

    def average(values):
        result = np.zeros((len(unique), 3))
        np.add.at(result, group, values)
        return result/np.bincount(group)[:, None]

    points = average(points)
    rest = average(p[hand])
    vertices = np.full(len(p), -1, dtype=int)
    vertices[hand] = group
    faces_arm = vertices[faces[hand_mask[faces].all(1)]]
    faces_arm = faces_arm[(faces_arm != np.roll(faces_arm, 1, axis=1)).all(1)]
    pairs = np.stack((faces_arm.ravel(), np.roll(faces_arm, -1, axis=1).ravel()), axis=1)
    edges, counts = np.unique(np.sort(pairs, axis=1), axis=0, return_counts=True)
    # Even out the long, folded triangles at the wrist by relaxing
    # tangentially to the local skin. Keep the knuckles and fingertips.
    ref = unit(average(unit((mix[hand, :3, :3] @ normals[hand, :, None])[:, :, 0])))
    start, end = np.vstack((edges, edges[:, ::-1])).T
    cost = 1/np.maximum(.8, np.linalg.norm(rest[start]-rest[end], axis=1))

    def mean(values, cost):
        result = np.zeros_like(points)
        np.add.at(result, start, values[end]*cost[:, None])
        return result/np.maximum(1e-8, np.bincount(start, cost, minlength=len(points)))[:, None]

    t = along[unique]
    strength = ease((t-210)/30)*ease((299-t)/23)
    relax = .16*ease((t-108)/25)*ease((249-t)/30)+.44*strength
    for _ in range(16):
        delta = mean(points, cost)-points
        delta -= .87*ref*(ref*delta).sum(1)[:, None]
        points += delta*relax[:, None]

    # UV chart boundaries have different sampling. Decompose their
    # shared borders into short loops, then align the two polylines.
    border = edges[counts == 1]
    links = {}
    for a, b in border:
        links.setdefault(a, set()).add(b)
        links.setdefault(b, set()).add(a)
    seams = []
    for a, b in border:
        if b not in links[a]:
            continue
        links[a].remove(b)
        links[b].remove(a)
        queue, seen = deque([[a]]), {a}
        while queue:
            path = queue.popleft()
            j = path[-1]
            if j == b:
                for i, k in zip(path, path[1:]):
                    links[i].remove(k)
                    links[k].remove(i)
                if along[unique[path]].min()>110:
                    seams.append(path)
                break
            for i in sorted(links[j]-seen):
                seen.add(i)
                queue.append(path+[i])
    interpolations = []
    for path in sorted(seams, key=len, reverse=True):
        loop = rest[path]
        dist = np.linalg.norm(loop[:, None]-loop[None, :], axis=2)
        i, j = np.unravel_index(np.argmax(dist), dist.shape)
        a, b = path[i], path[j]
        edge = rest[b]-rest[a]
        t = (loop-rest[a])@edge/(edge@edge)
        interpolations.append((path, a, b, t[:, None]))
        points[path] = points[a]+t[:, None]*(points[b]-points[a])
    target[hand] = points[group]

    # Smooth the shading across the joined edges using area-weighted
    # normals in the fitted pose. Follow mesh neighbours at the fingers.
    a, b, c = faces_arm.T
    face_n = np.cross(points[b]-points[a], points[c]-points[a])
    n = np.zeros_like(points)
    for j in (a, b, c):
        np.add.at(n, j, face_n)
    n = unit(n)
    n = unit(n*(1-strength[:, None])+ref*strength[:, None])
    missing = np.linalg.norm(n, axis=1) < .01
    n[missing] = ref[missing]
    cost = 1/np.maximum(1, np.linalg.norm(rest[start]-rest[end], axis=1))
    for _ in range(4):
        adjacent = np.zeros_like(n)
        np.add.at(adjacent, start, n[end]*cost[:, None])
        n = unit(n+.7*unit(adjacent))
    # For the long diagonals across each wrist, fit a smoothly varying
    # normal field to the surface in posed space. Constrain it to vary
    # linearly along the forearm to prevent radial streaks on bending.
    t = along[unique]
    for sign in (-1, 1):
        loc = np.flatnonzero((sign*rest[:, 0] > 0) & (t > 165) & (t < 311))
        local = points[loc]
        distances = np.linalg.norm(local[:, None]-local[None, :], axis=2)
        kernel = np.exp(-(distances/15)**2)
        soft = unit(kernel @ n[loc])
        # Fit a cylinder through the wrist, between the forearm and palm.
        axes = np.column_stack((local-local.mean(0), np.ones(len(local))))
        weight = np.exp(-((t[loc]-255)/28)**2)
        field = np.linalg.lstsq(axes*weight[:, None], soft*weight[:, None], rcond=None)[0]
        linear = unit(axes @ field)
        influence = ease((t[loc]-195)/34)*ease((301-t[loc])/19)
        n[loc] = unit(n[loc]+(linear-n[loc])*influence[:, None])
    for path, a, b, t in interpolations:
        n[path] = unit(n[a]+t*(n[b]-n[a]))
    adjusted = unit((inv[hand] @ n[group, :, None])[:, :, 0])
    normals[hand] = unit(normals[hand]+(adjusted-normals[hand])*fade[:, None])
    assert np.allclose(np.linalg.norm(normals[hand], axis=1), 1, atol=1e-4)
    print('Arm vertices:', len(hand), 'UV seams:', len(seams))


repair_hands()

mesh = bpy.data.meshes.new('School uniform')
mesh.from_pydata(blender(q), [], tri.tolist())
obj = bpy.data.objects.new('Original uniform', mesh)
bpy.context.collection.objects.link(obj)
obj.shape_key_add(name='Basis')
key = obj.shape_key_add(name='SideSit')
key.data.foreach_set('co', np.ascontiguousarray(blender(target), dtype='f').ravel())
key.value = 1
bpy.context.view_layer.update()
coords = np.empty((len(p), 3), dtype='<f4')
key.data.foreach_get('co', coords.ravel())
delta = scene(coords[ids])*1000-q[ids]
moved = (region[ids] & (np.linalg.norm(delta, axis=1) > .002)) | hand_mask[ids]
sel = ids[moved]
pose = p[sel]+(inv[sel] @ delta[moved, :, None])[:, :, 0]
assert np.isfinite(pose).all() and np.isfinite(normals[sel]).all()
# Check width and the height of the corresponding left and right pleats
# in the posed coordinates, in millimetres, before converting to bind space.
rim = region & (y > 580) & (y < 610) & (z > 30) & (q[:, 2] > 134) & (q[:, 1] > 445)
heights = [np.median(target[rim & (side*q[:, 0] > 32) & (side*q[:, 0] < 57), 1])
           for side in (1, -1)]
assert heights[0] > heights[1]
span = region & (y > 580)
assert abs(np.ptp(target[span, 0])-np.ptp(q[span, 0])) < .5
print('Skirt span (mm):', np.ptp(q[span, 0]), np.ptp(target[span, 0]), 'pleat heights:', heights)

# Breathing moves the hips by several millimetres. Solve the same support
# points at each end of that range. The app interpolates in hip height.
def grounded(frame):
    sample_skin, sample_level, _ = sample(frame)
    binding = (sample_skin[indices[sel]]*weights[sel, :, None, None]).sum(1)
    height = (binding[:, 1, :3]*pose).sum(1)+binding[:, 1, 3]
    load = region[sel]*ease((level+38-target[sel, 1])/30)
    correction = (target[sel, 1]-level+sample_level-height)*load
    return pose+np.linalg.inv(binding[:, :3, :3])[:, :, 1]*correction[:, None]


track = clip[:, hips, 1]
low, high = np.argmin(track), np.argmax(track)
assert track[high] > track[low]
# Header: vertex count, lower and upper hip heights. Per vertex: index,
# two positions in bind space, and the original or corrected normal.
header = np.array([0, track[low], track[high]], dtype='<f4')
header.view('<u4')[0] = len(body)
rows = np.empty((len(sel), 10), dtype='<f4')
rows.view('<u4')[:, 0] = sel
rows[:, 1:4] = grounded(clip[low])*.001
rows[:, 4:7] = grounded(clip[high])*.001
rows[:, 7:] = normals[sel]
assert np.isfinite(rows).all()
(clothing/'school-seat.bin').write_bytes(header.tobytes()+rows.tobytes())
print('Seat key:', len(sel), 'vertices. Chair surface (mm):', level)
if len(sys.argv) > 4:
    # Include the original prop as a reference for inspecting contact.
    prop_mesh = bpy.data.meshes.new('Chair')
    prop_faces = np.fromfile(source/'chair.tri', '<u4').reshape(-1, 3)
    prop_mesh.from_pydata(blender(placed), [], prop_faces.tolist())
    prop_obj = bpy.data.objects.new('Original chair', prop_mesh)
    bpy.context.collection.objects.link(prop_obj)
    wood = bpy.data.materials.new('Original wood')
    wood.diffuse_color = (.2234, .089, .0397, 1)
    prop_mesh.materials.append(wood)
    # Inspect the same two original surfaces in Blender at full key weight.
    atlas = np.fromfile(source/'character.vertex', '<f4').reshape(-1, 8)
    uv = mesh.uv_layers.new(name='Original')
    uv.data.foreach_set('uv', np.ascontiguousarray(atlas[tri.ravel(), 6:8]).ravel())
    material = bpy.data.materials.new('School uniform')
    material.use_nodes = True
    nodes = material.node_tree.nodes
    texture = nodes.new('ShaderNodeTexImage')
    texture.image = bpy.data.images.load(str((clothing/'school.jpg').resolve()))
    texture.image.pack()
    material.node_tree.links.new(texture.outputs['Color'], nodes.get('Principled BSDF').inputs['Base Color'])
    mesh.materials.append(material)
    inner = bpy.data.materials.new('Original lining')
    inner.diffuse_color = (1, 1, 1, 1)
    mesh.materials.append(inner)
    mesh.polygons.foreach_set('use_smooth', np.ones(len(tri), dtype=bool))
    mesh.polygons.foreach_set('material_index', (np.arange(len(tri)) >= len(faces)).astype('i'))
    obj.vertex_groups.new(name='SideSit correction').add(sel.tolist(), 1, 'REPLACE')
    obj.active_shape_key_index = 1
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    for area in bpy.context.screen.areas:
        if area.type == 'VIEW_3D':
            space = area.spaces.active
            space.region_3d.view_rotation = Quaternion((1, 1, 0, 0)).normalized()
            space.region_3d.view_perspective = 'ORTHO'
            space.region_3d.view_location = Vector((-.045, -.12, .43))
            space.region_3d.view_distance = 1.23
            space.shading.color_type = 'TEXTURE'
            space.overlay.show_overlays = False
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=str(Path(sys.argv[4]).resolve()))
