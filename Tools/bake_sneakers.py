"""Fit the Hunyuan trainers to the existing ankle, foot and toe joints.

Requires the original sport GLB, NumPy, Blender 4.5 bpy and macOS sips.
All fitting is done in the character's standing pose, in millimetres.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import tempfile

import numpy as np


def components(faces, count):
    """Connected components, including triangles that meet on UV seams."""
    group = np.arange(count)
    while True:
        ids = group[faces]
        parent = ids.min(1)
        if np.all(ids.max(1) == parent):
            return group
        for col in ids.T:
            np.minimum.at(group, col, parent)
        while not np.array_equal(group[group], group):
            group = group[group]


def read_scan(path, atlas):
    source = path.read_bytes()
    # The collar cuts and embedded albedo refer to this scan only.
    if hashlib.sha256(source).hexdigest() != '2786818649602f4818befd2aa1e0756e61154c820c74d52f8d2ac9479674c059':
        raise ValueError('Expected the 1,999,438 triangle sport GLB')
    size = struct.unpack_from('<I', source, 12)[0]
    views = json.loads(source[20:20+size])['bufferViews']

    def data(i):
        start = 28+size+views[i]['byteOffset']
        return memoryview(source)[start:start+views[i]['byteLength']]

    faces = np.frombuffer(data(0), '<u4').reshape(-1, 3)
    points = np.frombuffer(data(1), '<f4').reshape(-1, 3)*1000
    uv = np.frombuffer(data(2), '<f4').reshape(-1, 2)
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)/'base.jpg'
        base.write_bytes(data(4))
        subprocess.run(['sips', '-Z', '4096', '-s', 'formatOptions', '94', str(base),
                        '--out', str(atlas)], check=True)
    return points, faces, uv


def decimate(p, t, uv, ratio):
    """Reduce welded geometry with independent per-corner texture coordinates."""
    import bpy
    print('Scan', len(p), len(t), flush=True)
    mesh = bpy.data.meshes.new('Scan')
    mesh.vertices.add(len(p))
    mesh.vertices.foreach_set('co', (p/1000).astype('f').ravel())
    mesh.loops.add(t.size)
    mesh.loops.foreach_set('vertex_index', t.astype('i').ravel())
    mesh.polygons.add(len(t))
    mesh.polygons.foreach_set('loop_start', np.arange(0, t.size, 3, dtype='i'))
    mesh.update(calc_edges=True)
    mesh.uv_layers.new(name='Atlas').data.foreach_set('uv', uv.ravel())
    obj = bpy.data.objects.new('Body', mesh)
    bpy.context.collection.objects.link(obj)
    bpy.context.view_layer.objects.active = obj
    mod = obj.modifiers.new('Runtime', 'DECIMATE')
    mod.ratio = ratio
    mod.use_collapse_triangulate = True
    bpy.ops.object.modifier_apply(modifier=mod.name)
    mesh = obj.data
    points = np.empty((len(mesh.vertices), 3), 'f')
    mesh.vertices.foreach_get('co', points.ravel())
    faces = np.empty((len(mesh.polygons), 3), 'i')
    mesh.loops.foreach_get('vertex_index', faces.ravel())
    uv = np.empty((len(mesh.loops), 2), 'f')
    mesh.uv_layers.active.data.foreach_get('uv', uv.ravel())
    print('Reduced', len(points), len(faces), flush=True)
    return dict(points=points.astype(float)*1000, faces=faces, uv=uv.reshape(-1, 3, 2))


def smooth(a, b, x):
    v = np.clip((x-a)/(b-a), 0., 1.)
    return v*v*(3-2*v)


def bind_palette(resources, names):
    """The lower skeleton of Character.standingPose is HairBrush at frame 0."""
    rig = json.loads((resources/'pet.json').read_bytes())
    start = next(clip['offset'] for clip in rig['clips'] if clip['name']=='HairBrush')
    bones = rig['bones']
    pose = np.fromfile(resources/'motion.bin', '<f4', count=10*len(bones),
                       offset=start*4).reshape(-1, 10).astype(float)
    world, skin = [], {}
    for bone, v in zip(bones, pose):
        x, y, z, w = v[3:7]
        k = np.array([[0,-z,y],[z,0,-x],[-y,x,0]])
        local = np.eye(4)
        local[:3, :3] = (np.eye(3)+2*(w*k+k@k))*v[7:]
        local[:3, 3] = v[:3]
        parent = bone['parent']
        world.append(local if parent<0 else world[parent]@local)
        matrix = world[-1]@np.asarray(bone['inverse']).reshape(4,4).T
        matrix[:3, 3] *= 1000
        skin[bone['name']] = matrix
    return np.stack([skin['mixamorig:'+n] for n in names])


def boundary(t):
    edges = np.vstack([t[:,[0,1]], t[:,[1,2]], t[:,[2,0]]])
    _, i, n = np.unique(np.sort(edges, axis=1), axis=0, return_index=True, return_counts=True)
    return edges[i[n == 1]]


def fabric_atlas(src, mesh, dest, *, background, lining, saturation):
    """Retain the first item's UV tiles with a mipmap margin."""
    import bpy
    data = plistlib.loads(mesh.read_bytes())
    uv = np.frombuffer(data['vertices'], '<f4').reshape(-1, 8)[:, 6:]
    indices = np.frombuffer(data['parts'][0]['indices'], '<u4').reshape(-1, 3)
    grid = np.clip(np.floor(uv[indices]*512).astype(int), 0, 511)
    tiles = np.zeros((512, 512), dtype=bool)
    for (x, y), (u, v) in zip(grid.min(1), grid.max(1)):
        tiles[max(0, y-1):v+2, max(0, x-1):u+2] = True
    image = bpy.data.images.load(str(src))
    pixels = np.empty((4096, 4096, 4), np.float32)
    image.pixels.foreach_get(pixels.ravel())
    if saturation != 1:
        # Retain the source shading while reducing reflected colour on whites.
        rgb = pixels[:, :, :3]
        grey = rgb @ np.array([.27, .60, .13], dtype='f')
        rgb *= saturation
        rgb += grey[..., None]*(1-saturation)
    pixels[::-1][~tiles.repeat(8, axis=0).repeat(8, axis=1)] = background
    pixels[::-1][:24, :24] = lining
    image.pixels.foreach_set(pixels.ravel())
    image.filepath_raw = str(dest.resolve())
    image.file_format = 'JPEG'
    image.save()
    bpy.data.images.remove(image)


def extract(glb, atlas):
    import bpy
    vertices, faces, uv = read_scan(glb, atlas)
    # Only weld the lower legs. Do not weld the UVs along the laces or tread.
    near = faces[(vertices[faces, 1] < 122).all(1)]
    p, first, remap = np.unique(vertices[near.ravel()], axis=0, return_index=True, return_inverse=True)
    t = remap.reshape(-1, 3)
    image = bpy.data.images.load(str(atlas))
    pixels = np.empty((4096, 4096, 4), 'f')
    image.pixels.foreach_get(pixels.ravel())
    u, v = np.clip(4096*uv[near.ravel()[first]], 0, 4095).astype(int).T
    colors = pixels[::-1][v, u, :3]
    bpy.data.images.remove(image)
    # The scan includes skin fused to both collars. Trace only warm regions
    # connected to the two ankles, preserving the shadows on the laces.
    y = p[:, 1]
    skin = (y > 48) & ((colors[:, 0]-colors[:, 1] > 25/255) | (y > 95))
    group = components(t[skin[t].all(1)], len(p))
    ankles = np.isin(group, np.argsort(np.bincount(group))[-2:])
    keep = ~ankles[t].any(1)
    group = components(t[keep], len(p))
    pair = np.argsort(np.bincount(group))[-2:]
    keep &= np.isin(group[t[:, 0]], pair)
    indices, remap = np.unique(t[keep], return_inverse=True)
    return decimate(p[indices], remap.reshape(-1, 3), uv[near[keep]], ratio=.13)


def fit(points, faces, uv):
    # Match the centre at the opening, preserving the source toe-out and
    # the sole roll. The two feet have different geometry in the scan.
    q = points.copy()
    q[:, 0] += .64
    side = np.sign(q[:, 0])
    q[:, 0] = side*61 + (q[:, 0]-side*41.2)*1.035
    q[:, 2] -= 2.6
    for sign in [-1, 1]:
        foot = side == sign
        q[foot, 1] -= q[foot, 1].min()
    # Give each collar an inner facing, turned in under the ankle. Do not
    # cap across the opening or paste the scan's original ankle into the shoe.
    rim = boundary(faces)
    ids, local = np.unique(rim, return_inverse=True)
    rings = components(rim[:, [0, 1, 1]], len(q))
    lip = q[ids]
    if len(np.unique(rings[ids])) != 2 or lip[:, 1].min() < 50 or lip[:, 1].max() > 81:
        raise ValueError('Unexpected collar boundary')
    if not np.all(np.bincount(local.ravel()) == 2):
        raise ValueError('Non-manifold shoe edge')
    a, b = local.reshape(-1, 2).T
    # The scan's cut follows individual texels. Ease the resulting zigzags
    # along each opening without touching the adjacent tongue and lace loops.
    for _ in range(6):
        neighbors = np.zeros_like(lip)
        np.add.at(neighbors, a, lip[b])
        np.add.at(neighbors, b, lip[a])
        lip = .5*lip + .25*neighbors
    q[ids] = lip
    center = np.column_stack((side[ids]*61, lip[:, 1], np.full(len(ids), -29.)))
    old = ids
    # A neutral shadow swatch from the unused corner of the shoe atlas.
    for radius, drop in [(.93, 1.0), (.78, 4.0), (.55, 10.)]:
        new = len(q)+np.arange(len(ids))
        q = np.vstack([q, center+radius*(lip-center)-[0, drop, 0]])
        faces = np.vstack([faces, np.stack([old[b], old[a], new[a]], axis=1),
                           np.stack([old[b], new[a], new[b]], axis=1)])
        uv = np.vstack([uv, np.full((2*len(rim), 3, 2), .002)])
        old = new
    return q, faces, uv


def bake(resources, output, points, faces, uv):
    shoes = Path(__file__).resolve().parents[1]/'Resources/Clothing/mary-janes.mesh'
    pattern = plistlib.loads(shoes.read_bytes())
    q, faces, uv = fit(points, faces, uv)
    x, y, z = q.T
    # Keep the sole firm, flex the toe at push-off, and let only the padded
    # collar follow the shin. The shoelaces stay with the tongue.
    toe = .32*smooth(35, 94, z)
    shin = .46*smooth(47, 80, y)*smooth(13, -13, z)
    weights = np.stack([1-toe-shin, toe, shin, np.zeros(len(q))], axis=1)
    joints = np.zeros(weights.shape, dtype='<u2')
    for prefix, mask in [('Left', x > 0), ('Right', x < 0)]:
        joints[mask, :3] = [pattern['bones'].index(prefix+n) for n in ('Foot', 'ToeBase', 'Leg')]
    matrices = bind_palette(resources, pattern['bones'])
    skin = np.einsum('ij,ijab->iab', weights, matrices[joints])
    bind = np.linalg.solve(skin[:, :3, :3], (q-skin[:, :3, 3])[:, :, None])[:, :, 0]
    normals = np.zeros_like(bind)
    a, b, c = bind[faces].transpose(1, 0, 2)
    area = np.cross(b-a, c-a)
    for col in faces.T:
        np.add.at(normals, col, area)
    normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1.e-10)
    chart, indices = np.unique(np.column_stack((faces.ravel(), uv.reshape(-1, 2))),
                               axis=0, return_inverse=True)
    use = chart[:, 0].astype(int)
    v = np.column_stack((bind[use]/1000, normals[use], chart[:, 1:]))
    if not np.isfinite(v).all() or not np.all(weights >= 0) or (np.ptp(np.sign(x[faces]), axis=1) > 0).any():
        raise ValueError('Invalid foot binding')
    # Retain the standard shoe replacement mask and the original bone order.
    pattern.update(vertices=v.astype('<f4').tobytes(), joints=joints[use].tobytes(),
                   weights=weights[use].astype('<f4').tobytes(),
                   parts=[dict(finish='sneakers', indices=indices.astype('<u4').tobytes())])
    output.write_bytes(plistlib.dumps(pattern, fmt=plistlib.FMT_BINARY))
    print('Sneakers', len(v), 'vertices', len(faces), 'triangles')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('glb', type=Path)
    parser.add_argument('resources', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        atlas = Path(tmp)/'source.jpg'
        scan = extract(args.glb, atlas)
        mesh = Path(tmp)/'sneakers.mesh'
        bake(args.resources, mesh, **scan)
        args.output.mkdir(parents=True, exist_ok=True)
        fabric_atlas(atlas, mesh, args.output/'sneakers.jpg',
                     background=(.87, .86, .86, 1), lining=(.58, .57, .56, 1), saturation=.3)
        (args.output/'sneakers.mesh').write_bytes(mesh.read_bytes())


if __name__ == '__main__':
    main()
