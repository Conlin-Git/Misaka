"""Fit the Hunyuan trainers to the existing ankle, foot and toe joints.

Uses the same source GLB, NumPy and Blender 4.5 environment as bake_yoga.py.
All fitting is done in the character's standing pose, in millimetres.
"""
import argparse
from pathlib import Path
import plistlib
import tempfile

import numpy as np

from bake_yoga import bind_palette, boundary, components, decimate, fabric_atlas, read_scan, smooth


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
