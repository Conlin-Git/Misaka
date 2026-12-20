

"""Blender 4.5 Python. bake_body.py <master-source> <output-dir> <app-resources>
Draft in millimetres around the measured bind pose. Blender and runtime use metres.
"""
import hashlib
from pathlib import Path
import plistlib
import sys

import bpy
import bmesh
import numpy as np
from mathutils.bvhtree import BVHTree

AXIS = np.array(((1, 0, 0), (0, 0, -1), (0, 1, 0)), float)


def array(data, width=4, dtype='<f4'):
    return np.frombuffer(data, dtype).reshape(-1, width)


def read(path):
    return plistlib.loads(path.read_bytes())


def activate(obj):
    bpy.ops.object.select_all(action='DESELECT')
    bpy.context.view_layer.objects.active = obj
    obj.select_set(True)


def surface(name, collection, points, faces):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata((points @ AXIS.T).tolist(), [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    collection.objects.link(obj)
    return obj


def draft(collection, bind):
    points, faces = [], []

    def loft(rings):
        first, n = len(points), len(rings[0])
        for k, ring in enumerate(rings):
            base = len(points)
            if k:
                for i in range(n):
                    a, b = base+i, base+(i+1) % n
                    faces.append((a-n, b-n, b, a))
            points.extend(ring)
        faces.extend([list(range(first+n-1, first-1, -1)), list(range(base, base+n))])

    a = np.arange(48)*np.pi/24
    sn, cs = np.sin(a), np.cos(a)

    def vertical(profile, side=1):
        loft([np.column_stack((side*(x+rx*sn), np.full_like(a, y), z+rz*cs)) for y,x,rx,z,rz in profile])

    vertical([(h, 0, x, z, r) for h, x, r, z in [
        (630,19,18,-16), (644,55,42,-14), (661,77,54,-11), (681,85,58,-10),
        (703,80,56,-8), (731,76,52,-6), (747,71,50,-5), (759,67,47,-4),
        (775,63,45,-3), (792,61,42,-2), (806,59,40,-2), (821,56,37,-2),
        (843,59,41,-3), (870,66,46,-5), (893,69,46,-8), (914,74,41,-11),
        (929,75,36,-14), (942,65,30,-16), (951,42,24,-17), (963,24,21,-17),
        (979,22,20,-17), (998,23,21,-18), (1010,24,22,-18)]])
    # Head is a fitting volume. Render layers keep the original face and hair.
    vertical([(h, 0, x, z, r) for h, x, r, z in [
        (981,13,13,15), (989,29,31,6), (1006,48,52,-5), (1032,60,62,-14),
        (1065,65,69,-20), (1098,61,67,-22), (1123,52,57,-21), (1140,36,43,-20), (1152,12,15,-20)]])
    for sign, side in [(1, 'Left'), (-1, 'Right')]:
        vertical([
            (30,61,17,-21,19), (46,61,20,-23,23), (64,61,19,-27,21.5),
            (84,61,17.8,-29,20.2), (106,61,18,-30,20.6), (136,62,19.8,-31,22.4),
            (172,64,22.4,-33,25), (212,65,25.4,-34,27.8), (246,66,27.8,-36,29.8),
            (279,66,29.2,-37,31.2), (301,65,29,-35,30), (340,63,27.5,-29,28.5),
            (365,59,27,-23,28), (395,54,30,-16,33), (421,54,28,-15,30),
            (460,53,30,-12,31), (500,53,33,-10,34), (530,53,36,-9,37),
            (559,53,39,-10,40), (584,51,40.5,-12,41.5), (610,50,40.5,-13,41.5),
            (632,49,40,-14,42), (656,45,42,-13,46), (680,43,42,-12,46),
            (706,40,37,-10,40), (725,39,28,-8,34), (734,36,21,-8,26)], sign)
        # Round toes and a planar sole inside both shoe lasts.
        loft([np.column_stack((sign*(63+.05*z+rx*cs), floor+(top-floor)*((sn+1)*.5)**1.25,
                               np.full_like(a, z))) for z, rx, top, floor in [
            (-57,7,34,14), (-52,15,52,7), (-40,20,62,6), (-25,21,70,6), (-6,20,53,7),
            (15,21,39,8), (45,24,30,6), (65,23,27,7), (78,18,24,8), (85,7,19,10)]])
        rings = []
        for t, r, z, depth in [
            (-24,17,-21,19), (0,24,-21,24), (22,23,-20,22), (41,20,-18,19), (77,19,-15,18),
            (110,17,-14,16), (135,16.3,-13,15.5), (155,18.3,-12,17), (166,18.8,-10,17.6),
            (185,18,-8,17), (215,15,-4,14), (242,12.4,-.4,12), (259,11,2,10.5), (275,10,5,11),
            (292,10,7,16), (311,9,8,19), (323,7,8,18), (330,5,8,15)]:
            palm = np.clip((t-270)*.16, 0, 7)
            rings.append(np.column_stack((sign*(64+.83*t+.56*(r*sn+palm)), 925-.56*t+.83*(r*sn+palm), z+depth*cs)))
        loft(rings)
        for digit, radius in zip(['Thumb','Index','Middle','Ring','Pinky'], [5.5,4.5,4.6,4.2,3.9]):
            joints = np.array([bind[side+'Hand'+digit+str(i)] for i in range(1, 5)])
            # Separate the fitting fingers by a fraction of one voxel. The
            # original finger guides converge near the last knuckle.
            spread = dict(Thumb=0, Index=1.5, Middle=.5, Ring=-.5, Pinky=-1.5)
            joints[:, 2] += spread[digit]*np.array([0, 2, 3, 4])
            rings = []
            for i, point in enumerate(joints):
                d = joints[min(i+1, 3)]-joints[max(i-1, 0)]
                d /= np.linalg.norm(d)
                u = np.cross(d, [0, 1, 0])
                u /= np.linalg.norm(u)
                ring = u*cs[:, None]+np.cross(d, u)*sn[:, None]
                if not i:
                    rings.append(point-6*d+ring*radius)
                rings.append(point+ring*radius*(1-.08*i))
            rings.append(point+d*radius*.54+ring*radius*.5)
            rings.append(point+d*radius*.74+ring*radius*.2)
            loft(rings)
    obj = surface('Body Master', collection, np.array(points)*.001, faces)
    activate(obj)
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    bm.to_mesh(obj.data)
    bm.free()
    obj.data.remesh_voxel_size = .0026
    bpy.ops.object.voxel_remesh()
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    for _ in range(6):
        bmesh.ops.smooth_vert(bm, verts=bm.verts[:], factor=.58, use_axis_x=True, use_axis_y=True, use_axis_z=True)
    bm.to_mesh(obj.data)
    bm.free()
    return obj


def geometry(obj):
    mesh = obj.data
    mesh.update()
    mesh.calc_loop_triangles()
    p = np.empty((len(mesh.vertices), 3), 'f')
    n = np.empty_like(p)
    f = np.empty((len(mesh.loop_triangles), 3), '<i4')
    mesh.vertices.foreach_get('co', p.ravel())
    mesh.vertices.foreach_get('normal', n.ravel())
    mesh.loop_triangles.foreach_get('vertices', f.ravel())
    bm = bmesh.new()
    bm.from_mesh(mesh)
    print(obj.name, len(p), len(f), 'Euler', len(p)-len(bm.edges)+len(bm.faces),
          'open', sum(not e.is_manifold for e in bm.edges))
    assert len(p)-len(bm.edges)+len(bm.faces) == 2
    assert all(e.is_manifold and e.is_contiguous for e in bm.edges)
    assert bm.calc_volume(signed=True) > 0
    seen, stack = set(), [next(iter(bm.verts))]
    while stack:
        v = stack.pop()
        if v not in seen:
            seen.add(v)
            stack.extend(e.other_vert(v) for e in v.link_edges)
    assert len(seen) == len(p), (len(seen), len(p))
    bm.free()
    assert np.isfinite(n).all() and np.all(np.linalg.norm(n, axis=1) > .99)
    return p @ AXIS, n @ AXIS, f


def ramp(x, lo, hi):
    a = np.clip((x-lo)/(hi-lo), 0., 1.)
    return a*a*(3-2*a)


def weights(points, names, skin):
    x, y, z = (points*1000).T
    u = abs(x)
    table = np.zeros((len(x), len(names)), np.float32)

    def add(name, w):
        table[:, names.index('mixamorig:'+name)] += w

    # Use overlapping partitions rather than assigning the closest joint in
    # the crotch or armpit. Each leg goes to its own hip before the pelvis.
    t = (u-64)*.83-(y-925)*.56
    arm = ramp(u, 53, 87)*ramp(y, 680, 714)*(1-ramp(y, 937, 963))
    leg = (1-arm)*(1-ramp(y, 637, 731))*ramp(u+np.maximum(661-y, 0), 1, 24)
    body = 1-arm-leg
    spine = [ramp(y, *ab) for ab in [(707, 798), (770, 855), (828, 915), (943, 974), (972, 1006)]]
    for name, lower, upper in zip(['Hips','Spine','Spine1','Spine2','Neck','Head'],
                                  [1]+spine, spine+[0]):
        add(name, body*(lower-upper))
    for sign, side in [(1, 'Left'), (-1, 'Right')]:
        same = x*sign >= 0
        knee, ankle, toe = ramp(y, 354, 437), ramp(y, 44, 91), ramp(z, 24, 70)
        add(side+'UpLeg', same*leg*knee)
        add(side+'Leg', same*leg*(ankle-knee))
        add(side+'Foot', same*leg*(1-ankle)*(1-toe))
        add(side+'ToeBase', same*leg*(1-ankle)*toe)
        shoulder, elbow, wrist = ramp(t, -17, 46), ramp(t, 117, 214), ramp(t, 235, 287)
        add(side+'Shoulder', same*arm*(1-shoulder))
        add(side+'Arm', same*arm*(shoulder-elbow))
        add(side+'ForeArm', same*arm*(elbow-wrist))
        add(side+'Hand', same*arm*wrist)

    # Project the existing finger weights only distally. Keep hair, props
    # and every secondary clothing influence out of the fitting surface.
    surface = array(skin['positions'])[:, :3]
    f = array(skin['parts'][0]['faces'], 3, '<u4')
    f = f[np.min(abs(surface[f, 0]), axis=1) > .275]
    tree = BVHTree.FromPolygons(surface.tolist(), f.tolist(), all_triangles=True)
    joints, w = array(skin['joints'], 4, '<u2'), array(skin['weights'])
    for i in np.flatnonzero(u > 294):
        hit, _, face, _ = tree.find_nearest(points[i])
        a, b, c = surface[f[face]]
        uv = np.linalg.lstsq(np.stack((b-a, c-a), axis=1), np.array(hit)-a, rcond=None)[0]
        s = ramp(u[i], 294, 314)
        table[i] *= 1-s
        for vertex, v in zip(f[face], [1-sum(uv), *uv]):
            for j, k in zip(joints[vertex], w[vertex]):
                if 'Hand' in names[j]:
                    table[i, j] += k*max(0, v)*s
    ids = np.argsort(-table, axis=1, kind='stable')[:, :4].astype('<u2')
    values = np.take_along_axis(table, ids, axis=1)
    assert values.sum(1).min() > .85 and values.min() >= 0
    values /= values.sum(1)[:, None]
    ids[values == 0] = 0
    return ids, values


def bake(source, output, resources, fitted=None, squats=None):
    from master_scene import make_armature, bind_mesh, build_scene
    bpy.ops.wm.read_factory_settings(use_empty=True)
    output.mkdir(parents=True, exist_ok=True)
    rig = read(source/'rig.bin')
    names = rig['names']
    rest = np.linalg.inv(array(rig['inverse']).reshape(-1, 4, 4).transpose(0, 2, 1).astype(float))
    bind = {name.split(':')[-1]: m[:3, 3]*1000 for name, m in zip(names, rest)}
    collections = {}
    for name in ['Rig', 'Body Master', 'Body Render', 'Face', 'Hair', 'Collision',
                 'Tops', 'Bottoms', 'Socks', 'Shoes', 'CorrectiveShapes', 'Validation']:
        collections[name] = bpy.data.collections.new(name)
        bpy.context.scene.collection.children.link(collections[name])
    armature = make_armature(collections['Rig'], rig, rest)
    master = draft(collections['Body Master'], bind)
    proxy = bpy.data.objects.new('Body Collision', master.data.copy())
    collections['Collision'].objects.link(proxy)
    activate(proxy)
    reduction = proxy.modifiers.new('Collision simplification', 'DECIMATE')
    reduction.ratio = min(1., 4400/len(proxy.data.vertices))
    bpy.ops.object.modifier_apply(modifier=reduction.name)
    skin = read(source/'look0.bin')[0]
    package = dict(version=1, names=names, rig=hashlib.sha256((resources/'pet.json').read_bytes()).digest())
    for obj, key in [(master, 'master'), (proxy, 'collision')]:
        points, normals, triangles = geometry(obj)
        joints, values = weights(points, names, skin)
        bind_mesh(obj, armature, joints, values)
        obj.modifiers[-1].use_deform_preserve_volume = True
        package[key] = dict(positions=points.astype('<f4').tobytes(), normals=normals.astype('<f4').tobytes(),
                            triangles=triangles.tobytes(), joints=joints.tobytes(), weights=values.tobytes())
        obj.hide_render = True
        obj.hide_set(True)
    from body_motion import corrections
    package['corrections'] = corrections(source, output, full=True)
    package['patterns'] = hashlib.sha256(b''.join((resources/'Clothing'/path).read_bytes()
        for path in ['school-panels.bin', 'tee.mesh', 'lounge-tee.mesh', 'jeans.mesh', 'joggers.mesh',
                     'bare-legs.mesh', 'socks.mesh', 'mary-janes.mesh', 'school-waist.mesh'])).digest()
    payload = plistlib.dumps(package, fmt=plistlib.FMT_BINARY)
    (output/'body-master.bin').write_bytes(hashlib.sha256(payload).digest()+payload)
    build_scene(source, output, resources, collections, armature, rig, fitted or source, squats)


if __name__ == '__main__':
    bake(*(Path(arg).resolve() for arg in sys.argv[1:]))
