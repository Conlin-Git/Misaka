"""Bake the desktop props from Blender 4.5. Run with bpy from the project root.
Authoring coordinates are millimetres, Y up, +Z towards the viewer.
"""
from math import sin, cos, pi
from pathlib import Path
import plistlib
import struct
import bpy
from mathutils import Vector

bpy.ops.wm.read_factory_settings(use_empty=True)
props = {}
project = Path('Build/LifeProps.blend')
project.parent.mkdir(exist_ok=True)
cream, coral, teal, gold = "fff4da", "df5261", "237881", "fbb94a"


def finish(obj, color, radius=0):
    obj.name = group + '-' + color
    if radius:
        bevel = obj.modifiers.new('Rounded seams', 'BEVEL')
        bevel.width = radius
        bevel.segments = 4
        bevel.harden_normals = True
    mat = bpy.data.materials.get(color) or bpy.data.materials.new(color)
    mat.diffuse_color = [pow(i/255, 2.2) for i in bytes.fromhex(color)] + [1]
    obj.data.materials.append(mat)
    return obj


def box(p, dims, color, radius=1, roll=0):
    bpy.ops.mesh.primitive_cube_add(size=1, location=p)
    obj = bpy.context.object
    obj.dimensions = dims
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    obj.rotation_euler.z = roll
    return finish(obj, color, radius)


def oval(p, radii, color):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=14, ring_count=8, radius=1, location=p)
    obj = bpy.context.object
    obj.scale = radii
    for poly in obj.data.polygons:
        poly.use_smooth = True
    return finish(obj, color)


def stick(a, b, radius, color):
    delta = Vector(b) - Vector(a)
    bpy.ops.mesh.primitive_cylinder_add(vertices=8 if radius < 5 else 24, radius=radius, depth=delta.length,
        location=(Vector(a)+Vector(b))/2)
    obj = bpy.context.object
    obj.rotation_euler = delta.to_track_quat('Z', 'Y').to_euler()
    return finish(obj, color, 0 if radius < 5 else 1)


def torus(p, r, tube, color, vertical=False):
    bpy.ops.mesh.primitive_torus_add(major_radius=r, minor_radius=tube, major_segments=36,
        minor_segments=10, location=p, rotation=(0 if vertical else pi/2, 0, 0))
    obj = bpy.context.object
    for poly in obj.data.polygons:
        poly.use_smooth = True
    return finish(obj, color)


group = 'rain'
# Ten scalloped panels, a contrast border, spoke caps and a curved handle.
for k in range(10):
    verts = []
    for j in range(10):
        t = j/9
        for i in range(9):
            a = (k+i/8)*pi/5
            r = (336-12*sin(i*pi/8))*t
            verts.append((r*cos(a), 108*(1-t*t)+sin(i*pi/8)*t*12, r*sin(a)))
    faces = [(n, n+1, n+10, n+9) for n in range(81) if n % 9 != 8]
    mesh = bpy.data.meshes.new('canopy')
    mesh.from_pydata(verts, [], faces)
    obj = bpy.data.objects.new('panel', mesh)
    bpy.context.collection.objects.link(obj)
    finish(obj, '67bacd' if k%2 else 'a9e0dc')
    for face in mesh.polygons:
        face.use_smooth = True
    for i in range(8):
        stick(verts[81+i], verts[82+i], 2, cream)
    oval(verts[-1], (5, 5, 5), gold)
oval((0, 110, 0), (12, 14, 12), gold)
stick((-154, -391, 0), (0, 107, 0), 4, '526177')
# Continuous sweep, tangent to the stem. Round both ends of the J handle.
path = [Vector((-135,-328,0)), Vector((-158,-402,0))]
for i in range(1,33):
    a = -0.30-pi*i/32
    path.append(Vector((-158+20*(cos(a)-cos(-0.30)), -402+20*(sin(a)-sin(-0.30)), 0)))
verts, faces = [], []
for i, p in enumerate(path):
    tangent = (path[min(i+1,len(path)-1)]-path[max(0,i-1)]).normalized()
    u = Vector((-tangent.y,tangent.x,0))
    for k in range(20):
        a = k*pi/10
        verts.append(p+u*(8*cos(a))+Vector((0,0,8*sin(a))))
        if i:
            m = (i-1)*20+k
            n = (i-1)*20+(k+1)%20
            faces.append((m,n,n+20,m+20))
mesh = bpy.data.meshes.new('handle')
mesh.from_pydata(verts, [], faces)
obj = bpy.data.objects.new('grip', mesh)
bpy.context.collection.objects.link(obj)
finish(obj, gold)
for f in mesh.polygons:
    f.use_smooth = True
for p in (path[0],path[-1]):
    oval(p,(8,8,8),gold)
stick((-137,-334,0),(-138,-337,0),8.6,teal)
stick((-155,-392,0),(-156,-395,0),8.6,teal)

group = 'snow'
for i in range(3):
    torus((0, i*13, 0), 57-i*3, 15, coral if i != 1 else 'f47773').scale.z = 1.08
for j in range(2):
    x = 53+j*27
    box((x, -52+j*12, 58), (35, 130, 18), coral, 8, 0.23)
    for i in range(2):
        box((x+11, -99+i*10+j*12, 68), (34, 5, 3), cream, 1, 0.23)

group = 'read'
for side in [-1, 1]:
    box((48*side, 0, 8), (101, 118, 7), teal, 3).rotation_euler.y = -side*0.26
    box((48*side, 0, -1), (97, 111, 13), cream, 3).rotation_euler.y = -side*0.26
    box((47*side, 34, 13), (60, 5, 3), gold, 1).rotation_euler.y = -side*0.26
    oval((48*side, -3, 13), (14, 14, 4), gold)
stick((0, -59, -4), (0, 59, -4), 7, '134f62')
box((24, -59, -8), (13, 23, 3), coral)

group = 'lunch'
box((0, 0, 0), (164, 41, 93), coral, 12)
box((0, 16, 0), (166, 9, 95), '6e353c', 4)
box((0, 21, 0), (154, 6, 83), cream, 3)
oval((31, 24, 0), (42, 15, 39), 'fffafa')
oval((30, 38, 0), (11, 7, 11), coral)
for x in [-53, -29]:
    for z in [-21, 7, 25]:
        oval((x, 24, z), (16, 16, 13), '51a368' if z < 20 else gold)
# The origin of both utensils is the centre of the grip. The working end is +X.
silver = 'c6d7e6'
for group in ['knife', 'fork']:
    box((-7, 0, 0), (65, 12, 11), teal, 5)
    for x in [-29, 15]:
        box((x, 0, 0), (3, 13, 12), gold, 1)
    if group == 'knife':
        box((59, -3, 0), (72, 16, 4), silver, 2)
        box((60, -10, 0), (64, 3, 4.3), cream, 1)
        oval((94, -3, 0), (7, 8, 2), silver)
    else:
        stick((24, 0, 0), (68, 0, 0), 3.5, silver)
        box((71, 0, 0), (16, 19, 4), silver, 2)
        for i in [-7.5, -2.5, 2.5, 7.5]:
            box((89, i, 0), (24, 2.7, 3), silver, 1)
group = 'bite'
box((0, 0, 0), (18, 16, 17), gold, 5)

group = 'coffee'
stick((0, -33, 0), (0, 32, 0), 36, cream)
torus((0, 32, 0), 34, 3, gold)
torus((-39, 0, 0), 19, 6, cream, True)
stick((0, 32, 0), (0, 33, 0), 31, '804732')
oval((0, 0, 36), (13, 13, 3), coral)
group = 'sleep'
pillow = box((0, 0, 0), (201, 171, 89), 'ac98e9', 41)
sub = pillow.modifiers.new('Soft filling', 'SUBSURF')
sub.levels = 1
for x in [-72, 72]:
    oval((x, 68, 0), (27, 32, 24), 'ac98e9')
    oval((x, 68, 18), (16, 17, 8), 'ffd1dc')
    oval((x*.53, 9, 44), (6, 8, 3), '45395c')
    oval((x*.69, -6, 43), (11, 5, 3), 'f99bbc')
oval((0, -3, 44), (15, 11, 5), cream)
oval((0, 0, 49), (6, 4, 3), '45395c')

bpy.context.view_layer.update()
deps = bpy.context.evaluated_depsgraph_get()
for obj in bpy.context.scene.objects:
    group, color = obj.name.split('.')[0].split('-')
    buffers = props.setdefault(group, {})
    data = buffers.setdefault(color, bytearray())
    baked = obj.evaluated_get(deps)
    mesh = baked.to_mesh()
    mesh.calc_loop_triangles()
    transform = baked.matrix_world
    normal = transform.to_3x3().inverted().transposed()
    for tri in mesh.loop_triangles:
        for index in tri.loops:
            p = transform @ mesh.vertices[mesh.loops[index].vertex_index].co
            n = (normal @ mesh.corner_normals[index].vector).normalized()
            data.extend(struct.pack('<6f', *(p*.001), *n))
    baked.to_mesh_clear()
# Lay out a non-overlapping source sheet for later editing.
for obj in bpy.context.scene.objects:
    obj.location.x += list(props).index(obj.name.split('-')[0]) * 700
bpy.ops.wm.save_as_mainfile(filepath=str(project.resolve()))
Path('Resources/life-props.plist').write_bytes(plistlib.dumps(props, fmt=plistlib.FMT_BINARY))
