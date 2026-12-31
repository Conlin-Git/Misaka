"""Bake relief for the two lounge fabric atlases in Blender 4.5.

The short tee and the jeans bring their own relief from knit_jersey.py and weave_denim.py.
Run after the diffuse bakes of the lounge set:
    python3 Tools/bake_fabric.py Resources/Clothing
    python3 Tools/bake_fabric.py Resources/Clothing --check
Only *-normal.png is written. The inputs are the shipped diffuse atlases,
never a previously generated normal map or a local reference image.
"""
import argparse
from pathlib import Path

import bpy
import numpy as np
from bake_denim_detail import box_blur_2d as blur, smoothstep


def pixels(path):
    image = bpy.data.images.load(str(path.resolve()), check_existing=False)
    image.colorspace_settings.name = 'Non-Color'
    w, h = image.size
    rgba = np.empty((h, w, 4), 'f')
    image.pixels.foreach_get(rgba.ravel())
    bpy.data.images.remove(image)
    return rgba[::-1, :, :3]


def luminance(path):
    rgb = pixels(path)
    h, w = rgb.shape[:2]
    # Average 2x2 in the source chart, before taking slopes. A single fleck
    # in the weave or in the JPEG wash must not turn into a sharp dimple.
    y = rgb @ np.array([.25, .60, .15], 'f')
    return y.reshape(h//2, 2, w//2, 2).mean((1, 3))


def panels(name):
    # Atlas coordinates after 2:1 reduction. Keep derivatives inside each
    # pattern. The two short sleeves have 8 px gutters, the long tee shares
    # one sleeve chart. Pitch is in mm per texel, from the sewing patterns.
    if name == 'cotton':
        yield np.s_[:350, :], .45, .53125
        for x in (8, 520):
            yield np.s_[350:, x:x+496], .43, 110/192
    elif name == 'ivory':
        yield np.s_[:378, :], .50, 410/512
        yield np.s_[378:, :], .22, 410/512
    else:
        width = 2048 if name == 'denim' else 1024
        for x in (0, width//2):
            yield np.s_[:, x:x+width//2], 640/width, 635/width


def slopes(name, y, dx, dy, seated):
    # Separate stitched edges from folds. A fold is broader than a seam
    # and should hold its shape when the fine threads disappear in a mip.
    denim = name == 'denim'
    fine = blur(y, 1)
    cloth = blur(fine, 2 if denim else 1)
    mid = blur(cloth, 4)
    wide = blur(mid, 12)
    if denim:
        # The indigo wash and printed fibres already have strong contrast.
        # Avoid a second pocket imprint where the seated atlas is different.
        relief = .46*(fine-cloth) + 1.15*(cloth-mid) + 1.7*(mid-wide)
        shared = 1 - .72*smoothstep(.019, .086, blur(np.abs(y-seated), 6))
    else:
        # In the two jerseys and the fleece these gradients follow the
        # authored drape, embroidered emblem, cuff and pocket stitching.
        lift = 12 if name == 'cotton' else 7
        relief = .6*(y-fine) + 1.45*(fine-mid) + lift*(mid-wide)
        shared = 1.
    sy, sx = np.gradient(1.65*relief, dy, dx)
    # Fade to the smooth sculpt over a few texels at each UV cut. Keep the
    # signed height derivative in OpenGL tangent space (rows run down).
    h, w = y.shape
    v, u = np.ogrid[:h, :w]
    edge = np.minimum(np.minimum(u, w-1-u), np.minimum(v, h-1-v))
    weight = smoothstep(1, 6, edge) * shared
    # A thread can catch a highlight, but it shouldn't look like a knife
    # edge. Limit the length of the gradient without changing its azimuth.
    limit = .50 if denim else .36
    weight /= np.sqrt(1 + (sx*sx + sy*sy)/(limit*limit))
    return -sx*weight, sy*weight


def bake(folder, output, name, check):
    y = luminance(folder/(name + ('.jpg' if name == 'denim' else '.png')))
    seated = luminance(folder/'denim-seat.jpg') if name == 'denim' else None
    h, w = y.shape
    expected = {'cotton': (512,1024), 'ivory': (512,1024), 'fleece': (1024,1024), 'denim': (2048,2048)}
    if (h,w) != expected[name] or (seated is not None and seated.shape != y.shape):
        raise ValueError(f'{name}: UV layout changed, check the pattern cuts in panels()')
    rgba = np.ones((h, w, 4), 'f')
    rgba[:, :, :2] = 0
    for region, dx, dy in panels(name):
        sx, sy = slopes(name, y[region], dx, dy, seated[region] if seated is not None else None)
        rgba[region][..., 0] = sx
        rgba[region][..., 1] = sy
    normal = rgba[..., :3]
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    path = output/(name+'-normal.png')
    if check:
        actual = pixels(path)*2-1
        # Quantization tolerance for signed 8-bit channels.
        np.testing.assert_allclose(actual, normal, rtol=0, atol=1.01/255)
        for region, _, _ in panels(name):
            tile = actual[region]
            border = np.concatenate((tile[[0,-1]].reshape(-1,3), tile[:,[0,-1]].reshape(-1,3)))
            assert np.max(np.abs(border[:, :2])) < .004, f'{name}: relief at UV cut'
        angle = np.degrees(np.arctan2(np.linalg.norm(actual[..., :2], axis=-1), actual[..., 2]))
        assert 1 < np.percentile(angle, 95) and angle.max() < 27, f'{name}: check slope range'
        print(f'{name}: {w}x{h}, tilt p95 {np.percentile(angle,95):.2f}°, peak {angle.max():.2f}°')
        return
    normal *= .5
    normal += .5
    image = bpy.data.images.new(name+' relief', width=w, height=h, alpha=False)
    image.colorspace_settings.name = 'Non-Color'
    image.pixels.foreach_set(rgba[::-1].ravel())
    image.file_format = 'PNG'
    image.filepath_raw = str(path.resolve())
    image.save()
    bpy.data.images.remove(image)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path, nargs='?')
    parser.add_argument('--check', action='store_true', help='validate existing maps without writing files')
    args = parser.parse_args()
    target = args.output or args.source
    if not args.check:
        target.mkdir(parents=True, exist_ok=True)
    for finish in ('ivory', 'fleece'):
        bake(args.source, target, finish, args.check)
