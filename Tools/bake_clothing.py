"""Bake the built-in wardrobe artwork from the fitted character's UV atlas.
Usage: python3 Tools/bake_clothing.py Build/ShiomiOtoha.app/Contents/Resources Resources/Clothing
Requires Pillow and NumPy only when re-authoring the bundled textures.
"""
import sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw

source, out = map(Path, sys.argv[1:])
out.mkdir(parents=True, exist_ok=True)
verts = np.fromfile(source / 'character.figure', '<f4').reshape(-1, 8)
faces = np.fromfile(source / 'character.tri', '<u4').reshape(-1, 3)
atlas = np.array(Image.open(source / 'uniform.jpg').convert('RGB'))
height, width = atlas.shape[:2]
uv = verts[:, 6:].copy()
uv[:, 1] = 1 - uv[:, 1]
uv *= (width, height)

# Locate each texel on the 3D garment so weave and hems continue across UV islands.
ids = Image.new('I', (width, height), -1)
draw = ImageDraw.Draw(ids)
for index, corners in enumerate(uv[faces]):
    draw.polygon([tuple(point) for point in corners], fill=index)
ids = np.array(ids)
shirt = np.zeros((height, width), dtype=bool)
weave = np.full((height, width), 255, dtype='uint8')


def ramp(value, low, high):
    t = np.clip((value - low) / (high - low), 0, 1)
    return t*t*(3-2*t)


for start in range(0, height, 64):
    rows = slice(start, start+64)
    row, col = np.indices(ids[rows].shape, dtype='f4')
    tris = faces[ids[rows]]
    a, b, c = np.moveaxis(uv[tris], 2, 0)
    p = np.stack((col+0.5, row+start+0.5), axis=-1) - a

    def cross(u, v):
        return u[..., 0]*v[..., 1] - u[..., 1]*v[..., 0]

    det = cross(b-a, c-a)
    det[abs(det)<1e-5] = 1
    wb = np.clip(cross(p, c-a)/det, 0, 1)
    wc = np.clip(cross(b-a, p)/det, 0, 1-wb)
    xyz = verts[tris[:, :, 0], :3]*(1-wb-wc)[..., None]
    xyz += verts[tris[:, :, 1], :3]*wb[..., None] + verts[tris[:, :, 2], :3]*wc[..., None]
    x, y, z = np.moveaxis(xyz, -1, 0)
    r, g, b = np.moveaxis(atlas[rows].astype('f4'), -1, 0)
    live = ids[rows] >= 0
    # Sleeve and neckline borders use the original cloth/skin colour transition.
    body = (y > .684) & (y < .987) & (abs(x) < .163)
    skin = (r-g > 20) & (g-b > 12) & (r > 204)
    hair = (r > g*1.37) & (g < 108) & (y > .945) & ((z < -.043) | (abs(x) > .034))
    top = body & ~hair & (~skin | ((abs(x)<.090) & (y<.953))) & live
    top &= ~((y<.721) & (g<92))  # pleats at the hip
    skirt = (y>.585) & (y<.725) & (abs(x)<.126) & (g<97) & live
    socks = (y>.075) & (y<.272) & (abs(r-b)<25) & (g>140) & live
    # Project the weave round the body and modulate the yarn spacing slightly.
    around = np.arctan2(x, z+.012)
    warp = around*105 + .6*np.sin(y*120)
    weft = y*1600 + .4*np.sin(around*19)
    knit = .5 + .5*np.cos(warp)*np.cos(weft+.9*np.cos(warp))
    twill = .5 + .5*np.cos(warp*.72+weft*.82)
    shade = np.where(top, 4+13*knit, np.where(skirt, 3+12*twill, np.where(socks, 3+9*knit, 0)))
    weave[rows] = np.uint8(255-shade)

    shirt[rows] = top

Image.fromarray(weave).save(out/'uniform-weave.png', optimize=True)

# One influence mask in mesh vertex order. Hair colour rejects cheek and neck,
# garment coverage rejects the skirt just below the pullover's ribbed hem.
col, row = np.clip(uv.astype(int), 0, [width-1,height-1]).T
x, y, z = verts[:, :3].T
r, g, b = atlas[row, col].astype('f4').T
hair = ramp(r-g, 16, 30)*(1-ramp(g, 78, 125))
hair[(z>.024) & (abs(x)<.055) & (y>1.02) & (y<1.08)] = 0
outer = np.maximum(ramp(abs(x), .039, .060), 1-ramp(z, -.061, -.035))
ends = ramp(y,.93,.966)*(1-ramp(y,1.018,1.121))
hem = ramp(y,.685,.705)*(1-ramp(y,.718,.772))*shirt[row,col]
influence = np.maximum(hair*outer*ends*.84, hem*.66)
# Coincident copies on opposite UV island edges must stay sewn when animated.
_, groups = np.unique(verts[:,:3].round(6), axis=0, return_inverse=True)
mean = np.bincount(groups,weights=influence)/np.bincount(groups)
np.rint(mean[groups]*255).astype('uint8').tofile(out/'secondary.weights')
