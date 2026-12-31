"""Fit one bare foot to the opening of every low shoe.

The same anatomical form is used throughout: malleoli, Achilles tendon, heel and
instep. For each shoe the script finds the rim of the opening, lets the skin meet
it all the way round, and binds the skin at the rim to the shoe, so the contact
holds when the ankle bends. Requires NumPy and the mathutils of Blender 4.5.

    python3 Tools/bake_feet.py APP_RESOURCES Resources/Clothing

Writes NAME-foot.mesh beside each NAME.mesh, and loafers-foot.mesh for the school
shoes that are part of the character. To support another low shoe, add it to SHOES
and run again. The app picks the file up by name. All units are millimetres in the
bind pose. The top ring lies exactly on a ring of bare-legs.mesh.
"""
import argparse
from pathlib import Path
import plistlib

import bpy  # noqa: F401, provides mathutils
from mathutils import Vector
from mathutils.bvhtree import BVHTree
import numpy as np

from bake_sneakers import smooth

AXIS = np.array([61., -29.])
TOP = 154.2
# lift: how far the foot stands above the insole of a flat shoe.
# depth: how far below the top edge the opening is narrowest.
# open: the instep shows in front of the ankle, up to a strap at `hold`.
# piping: bind the edge with a leather strip, where the shoe was cut from a scan.
SHOES = {
    'court-shoes': dict(lift=0, depth=6.),
    'sneakers': dict(lift=0, depth=0.),
    'loafers': dict(lift=-3, depth=3., piping=True),
    'mary-janes': dict(lift=10, depth=2., rim='piping', open=True, hold=92.),
}
DEPTHS = np.array([0., 5., 10., 15., 20.])
BONES = ['LeftFoot', 'LeftToeBase', 'LeftLeg', 'RightFoot', 'RightToeBase', 'RightLeg']


def load(path):
    data = plistlib.loads(path.read_bytes())
    v = np.frombuffer(data['vertices'], '<f4').reshape(-1, 8).astype(float).copy()
    v[:, :3] *= 1000
    joints = np.frombuffer(data['joints'], '<u2').reshape(-1, 4)
    weights = np.frombuffer(data['weights'], '<f4').reshape(-1, 4)
    bones = np.array([BONES.index(b) if b in BONES else -1 for b in data['bones']])
    full = np.zeros((len(v), len(BONES)))
    for k in range(4):
        use = bones[joints[:, k]] >= 0
        np.add.at(full, (np.flatnonzero(use), bones[joints[use, k]]), weights[use, k])
    parts = {}
    for p in data['parts']:
        parts.setdefault(p['finish'], []).append(np.frombuffer(p['indices'], '<u4').reshape(-1, 3))
    return data, v, full, {k: np.vstack(t) for k, t in parts.items()}


def loafers(resources, clothing):
    """The school shoes, cut from the character with the shipped panel ownership."""
    import json
    v = np.fromfile(resources/'character.figure', '<f4').reshape(-1, 8).astype(float)
    v[:, :3] *= 1000
    faces = np.fromfile(resources/'character.tri', '<u4').reshape(-1, 3)
    owners = np.frombuffer(plistlib.loads((clothing/'school-panels.bin').read_bytes())['owners'], 'u1')
    names = [b['name'].split(':')[-1] for b in json.loads((resources/'pet.json').read_bytes())['bones']]
    ids = np.fromfile(resources/'character.bone', '<u2').reshape(len(v), 4)
    w = np.fromfile(resources/'character.weight', '<f4').reshape(len(v), 4)
    full = np.zeros((len(v), len(BONES)))
    for k, bone in enumerate(BONES):
        full[:, k] = (w*(ids == names.index(bone))).sum(1)
    return v, full, {'shoe': faces[:len(owners)][owners == 4]}


# ---------------------------------------------------------------- the opening

def ring(values, spread):
    """Smooth a value sampled once per degree, all the way round."""
    k = np.arange(-3*spread, 3*spread+1)
    g = np.exp(-.5*(k/spread)**2)
    return np.convolve(np.pad(values, 3*spread, mode='wrap'), g/g.sum(), mode='valid')


def opening(spec, v, full, parts):
    """Height, inner radius and bone weights of the rim for every degree, and its unfiltered radius."""
    deg = np.arange(360)
    if 'rim' in spec:
        # An open vamp has a strap above it. Follow the piping instead.
        q = v[np.unique(parts[spec['rim']])][:, :3]
        q = q[q[:, 0] > 0]
        a = np.degrees(np.arctan2(q[:, 0]-AXIS[0], q[:, 2]-AXIS[1])) % 360
        r = np.hypot(q[:, 0]-AXIS[0], q[:, 2]-AXIS[1])
        height, radius = np.empty(360), np.empty(360)
        for d in deg:
            gap = np.abs((a-d+180) % 360-180)
            near = np.argsort(gap)[:18]
            height[d], radius[d] = q[near, 1].mean(), r[near].min()
        edge = radius
    else:
        faces = np.vstack([t for k, t in parts.items() if k not in ('instep', 'laceTag')])
        faces = faces[v[faces, 0].min(1) > 0]
        tree = BVHTree.FromPolygons(v[:, :3].tolist(), faces.tolist())
        steps = np.arange(104, 42, -.5)
        height, radius = np.full(360, np.nan), np.full(360, np.nan)
        for d in deg:
            way = Vector((np.sin(np.radians(d)), 0, np.cos(np.radians(d))))
            hits = [tree.ray_cast(Vector((AXIS[0], h, AXIS[1])), way, 46.)[3] for h in steps]
            found = [i for i, h in enumerate(hits) if h is not None]
            # A loose thread of the scan is not the rim: it has to carry on below.
            for i in found:
                run = [x for x in hits[i:i+9] if x is not None]
                if len(run) >= 7:
                    height[d] = steps[i]
                    radius[d] = min(run[:int(spec['depth']/.5)+1])
                    break
        known = np.isfinite(height)
        for value in (height, radius):
            value[~known] = np.interp(deg[~known], deg[known], value[known], period=360)
        # Do not follow the slots on both sides of a tongue. Stay close to the collar behind.
        wide = np.min([np.roll(radius, k) for k in range(-9, 10)], axis=0)
        close = np.min([np.roll(radius, k) for k in (-1, 0, 1)], axis=0)
        front = smooth(100, 70, np.abs((deg+180) % 360-180))
        edge = ring(close, 4)
        radius = close+(wide-close)*front
    height, radius = ring(height, 7), ring(radius, 5)
    a = np.radians(deg)
    # The skin moves with whatever part of the shoe it touches, down to the insole.
    used = np.unique(np.vstack([t for k, t in parts.items() if k != 'instep']))
    left = used[(v[used, 0] > 0) & (full[used].sum(1) > .99)]
    bind = np.empty((360, len(DEPTHS), 3))
    for k, depth in enumerate(DEPTHS):
        rim = np.column_stack((AXIS[0]+(radius+1)*np.sin(a), height-depth, AXIS[1]+(radius+1)*np.cos(a)))
        for d in deg:
            near = left[np.argsort(((v[left, :3]-rim[d])**2).sum(1))[:12]]
            bind[d, k] = full[near, :3].mean(0)
        for b in range(3):
            bind[:, k, b] = ring(bind[:, k, b], 6)
    return height, radius, bind/bind.sum(2, keepdims=True), edge


# ---------------------------------------------------------------- the foot

class Foot:
    def __init__(self, legs):
        v = legs[1]
        v = v[v[:, 0] > 0]
        level = np.round(v[:, 1], 1)
        order = np.arange(1, 7)
        self.terms = lambda a: np.concatenate([np.ones(np.shape(a)+(1,)), np.cos(np.asarray(a)[..., None]*order),
                                               np.sin(np.asarray(a)[..., None]*order)], -1)
        rows = []
        for h in np.unique(level):
            q = v[level == h]
            if h < 200 and len(q) > 50:
                a = np.arctan2(q[:, 0]-AXIS[0], q[:, 2]-AXIS[1])
                r = np.hypot(q[:, 0]-AXIS[0], q[:, 2]-AXIS[1])
                rows.append(np.concatenate([[q[:, 1].mean()], np.linalg.lstsq(self.terms(a), r, rcond=None)[0]]))
        rows = np.array(rows)
        self.h, self.k = rows[:, 0], rows[:, 1:]
        self.grade = np.gradient(self.k, self.h, axis=0)
        # The ring of the plain leg on which the ankle is grafted.
        q = v[np.abs(v[:, 1]-TOP) < .1]
        q = q[np.argsort(q[:, 6], kind='stable')]
        self.graft = q
        a = np.unwrap(np.arctan2(q[:, 0]-AXIS[0], q[:, 2]-AXIS[1]))
        self.columns = a
        self.rest = np.hypot(q[:, 0]-AXIS[0], q[:, 2]-AXIS[1])-self.shin(a, np.full(len(a), q[0, 1]))

    def shin(self, a, h):
        """The plain leg, as a radius round the vertical axis."""
        i = np.clip(np.searchsorted(self.h, h)-1, 0, len(self.h)-2)
        span = self.h[i+1]-self.h[i]
        t = np.clip((h-self.h[i])/span, 0, 1)[..., None]
        k = (self.k[i]*(2*t**3-3*t*t+1)+self.k[i+1]*(3*t*t-2*t**3)
             + span[..., None]*(self.grade[i]*(t**3-2*t*t+t)+self.grade[i+1]*(t**3-t*t)))
        return (self.terms(a)*k).sum(-1)

    @staticmethod
    def instep(a, h):
        """The top of the foot as horizontal ellipses, narrowing towards the shin."""
        rows = np.array([(40, 24.4, 67.5), (48, 24.4, 66), (56, 23.8, 63.5), (61, 23, 60.5), (65, 22.2, 55.5), (69, 21.6, 47.5),
                         (74, 21, 37), (81, 20, 24), (87, 18.6, 13.5), (92, 17, 5.6), (97, 14.6, -1.6), (103, 11, -7.6),
                         (110, 7, -11.6), (120, 3, -16)])
        w = np.interp(h, rows[:, 0], rows[:, 1])
        front = np.interp(h, rows[:, 0], rows[:, 2])
        back = -34.
        middle, length = (front+back)/2, (front-back)/2
        # Toe-out, as on the lasts. Solve the ray against the sheared ellipse.
        s, c = np.sin(a), np.cos(a)
        ax, az = s-.065*c, c
        bx, bz = .065, AXIS[1]-middle
        A = (ax/w)**2+(az/length)**2
        B = ax*bx/w**2+az*bz/length**2
        C = (bx/w)**2+(bz/length)**2-1
        root = B*B-A*C
        return np.where(root > 0, (-B+np.sqrt(np.maximum(root, 0)))/A, 0.)

    def form(self, a, h, lift):
        deg = np.degrees(a) % 360
        y = h-lift

        def lump(centre, width, high, above, below, power=2.):
            """Rounded in angle, with a longer slope on one side in height."""
            x = np.abs((deg-centre+180) % 360-180)/width
            t = np.where(y > high, (y-high)/above, (high-y)/below)
            return np.exp(-(x*x+t*t)**(power/2))

        r = self.shin(a, h)
        # The shin tapers into the narrowest part of the ankle, above the bones.
        r = r-.9*np.exp(-((y-103)/17)**2)*(1-.6*np.maximum(0, np.cos(a)))
        # Outer malleolus: lower and further back. Each runs up into its bone.
        r = r+3.3*lump(103, 28, 77, 13, 12, 2.2)+.9*lump(99, 18, 97, 26, 18)
        r = r+3.4*lump(280, 31, 83, 14, 13, 2.2)+.7*lump(284, 22, 102, 22, 16)
        # Achilles tendon with a hollow on either side.
        for side in (139, 221):
            r = r-1.8*lump(side, 19, 88, 28, 22)
        r = r+.9*lump(180, 12, 97, 28, 26)
        # Two tendons cross the front of the ankle.
        r = r+.4*lump(347, 14, 88, 22, 20)-.25*lump(18, 15, 90, 19, 18)
        # The heel stands out behind the tendon.
        r = r+9.5*smooth(98, 50, y)*np.maximum(0, -np.cos(a))**1.5
        top = self.instep(a, h-lift+10)
        # Join the two with a fillet, not a crease.
        k = 9.
        return np.maximum(r, top)+np.maximum(k-np.abs(r-top), 0)**2/(4*k)

    def fit(self, spec, rim):
        """The form inside one shoe: radius(a, h), and how far the shin moves it."""
        height, radius, bind, _ = rim
        lift = spec['lift']
        circle = np.arange(361)

        def at(values, a):
            return np.interp(np.degrees(a) % 360, circle, np.append(values, values[0]))

        a = np.radians(np.arange(360))
        # Press very slightly into the padding instead of leaving a dark line.
        spare = radius+.1-self.form(a, height, lift)
        spare = np.clip(spare, -14, 14)
        spare = ring(spare, 4)

        def shape(a, h):
            need, edge = at(spare, a), at(height, a)
            x = h-edge
            # Reach further up the leg the more there is to fill.
            reach = np.where(need > 0, 12+2.1*need, 9.)
            fade = np.where(x > 0, np.exp(-(np.maximum(x, 0)/reach)**2), 1.)
            r = self.form(a, h, lift)+need*fade
            if not spec.get('open'):
                # Out of sight, stay inside the shoe whatever the instep would do.
                r = np.where(x < 0, np.minimum(r, at(radius, a)+.25+.12*-x), r)
            plain = self.shin(a, h)
            return plain+(r-plain)*(1-smooth(128, TOP, h))

        def bound(a, h):
            depth = np.clip((at(height, a)-h)/(DEPTHS[1]-DEPTHS[0]), 0, len(DEPTHS)-1.001)
            layer = depth.astype(int)
            part = (depth-layer)[..., None]
            levels = np.stack([np.stack([at(bind[:, k, b], a) for b in range(3)], -1) for k in range(len(DEPTHS))])
            w = (np.take_along_axis(levels, layer[None, ..., None], 0)[0]*(1-part)
                 + np.take_along_axis(levels, layer[None, ..., None]+1, 0)[0]*part)
            hold = at(height, a)
            if 'hold' in spec:
                deg = np.abs((np.degrees(a)+180) % 360-180)
                hold = hold+np.maximum(0, spec['hold']-hold)*smooth(75, 45, deg)
            go = smooth(-1, 36, h-hold)
            shin = np.zeros(w.shape)
            shin[..., 2] = 1
            w = w*(1-go[..., None])+shin*go[..., None]
            return w/w.sum(-1, keepdims=True)

        return shape, bound


def piping(rim):
    """A rounded strip over the edge, from one side of the tongue round the heel to the other."""
    height, _, bind, radius = rim
    height = height.copy()
    # Carry the line of the side on past the tongue instead of climbing it.
    for start, step in ((68, -1), (292, 1)):
        slope = np.clip((height[start]-height[start-step*14])/14, -.12, .12)
        height[(start+step*np.arange(34)) % 360] = height[start]+slope*np.arange(34)
    deg = np.linspace(37, 323, 144)
    a = np.radians(deg)
    circle = np.arange(361)

    def at(values):
        return np.interp(deg, circle, np.append(values, values[0]))
    # Both ends slip in under the tongue.
    dive = np.maximum(smooth(44, 37, deg), smooth(316, 323, deg))
    centre = np.column_stack((AXIS[0]+(at(radius)+.9)*np.sin(a), at(height)-1.3-3.5*dive, AXIS[1]+(at(radius)+.9)*np.cos(a)))
    t = np.gradient(centre, axis=0)
    t /= np.linalg.norm(t, axis=1)[:, None]
    out = np.column_stack((np.sin(a), 0*a, np.cos(a)))
    out -= (out*t).sum(1)[:, None]*t
    out /= np.linalg.norm(out, axis=1)[:, None]
    up = np.cross(t, out)
    up *= np.sign(up[:, 1:2])
    around = np.linspace(0, 2*np.pi, 13)
    c, s = np.cos(around), np.sin(around)
    thin, tall = 1.15*(1-.4*dive), 2.5*(1-.4*dive)
    p = centre[:, None]+out[:, None]*(thin[:, None]*c)[..., None]+up[:, None]*(tall[:, None]*s)[..., None]
    n = out[:, None]*(c*2.5)[None, :, None]+up[:, None]*(s*1.15)[None, :, None]
    n /= np.linalg.norm(n, axis=-1, keepdims=True)
    uv = np.stack(np.broadcast_arrays(np.linspace(0, 1, len(deg))[:, None], (around/(2*np.pi))[None]), -1)
    w = np.stack([at(bind[:, 0, k]) for k in range(3)], -1)
    return p, n, uv, np.broadcast_to(w[:, None], p.shape[:2]+(3,))


def bake(foot, spec, rim, pattern, path):
    shape, bound = foot.fit(spec, rim)
    lowest = 42. if spec.get('open') else max(42., rim[0].min()-13)
    top = foot.graft[0, 1]
    rows = np.concatenate([np.arange(lowest, 112, 1.9), np.arange(112, 145, 4.), [147., 150.5, top]])
    # Closer together along the instep, where the rings are long.
    gather = .55 if spec.get('open') else .28
    a0, h = np.meshgrid(foot.columns, rows, indexing='ij')
    a = a0-gather*np.sin(a0)*smooth(150, 100, h)

    def point(a, h):
        r = shape(a, h)
        return np.stack((AXIS[0]+r*np.sin(a), h, AXIS[1]+r*np.cos(a)), -1)

    p = point(a, h)
    fade = smooth(132, top, h)
    p[..., 0] += foot.rest[:, None]*fade*np.sin(a)
    p[..., 2] += foot.rest[:, None]*fade*np.cos(a)
    e = 2e-3
    facing = np.cross(point(a, h+e)-point(a, h-e), point(a+e, h)-point(a-e, h))
    facing /= np.linalg.norm(facing, axis=-1, keepdims=True)
    facing *= np.sign((facing[..., 0]*np.sin(a)+facing[..., 2]*np.cos(a)).mean())
    # Share the last ring with the plain leg, normals included, so no seam shows.
    p[:, -1] = foot.graft[:, :3]
    blend = smooth(138, top, h)[..., None]
    facing = facing*(1-blend)+foot.graft[:, None, 3:6]*blend
    facing /= np.linalg.norm(facing, axis=-1, keepdims=True)
    p[-1], facing[-1] = p[0], facing[0]
    # u runs once round like the ribbed sock. v is measured from the bones of the
    # ankle, so the skin shader finds them at the same place in every shoe.
    uv = np.stack(((a-a[:1])/(2*np.pi)+(a[:1] % (2*np.pi))/(2*np.pi), (h-spec['lift']-32)/116), -1)
    w = bound(a, h)
    vertices, joints, weights, parts, start = [], [], [], [], 0
    for finish, (q, facing, uv, w) in [('ankle', (p, facing, uv, w))]+([('topline', piping(rim))] if spec.get('piping') else []):
        n, m = q.shape[:2]
        i, j = np.meshgrid(np.arange(n-1), np.arange(m-1), indexing='ij')
        quads = np.stack((i*m+j, (i+1)*m+j, (i+1)*m+j+1, i*m+j+1), 2).reshape(-1, 4)
        tris = np.vstack([quads[:, [0, 1, 2]], quads[:, [0, 2, 3]]])
        flat = q.reshape(-1, 3)
        face = np.cross(flat[tris[:, 1]]-flat[tris[:, 0]], flat[tris[:, 2]]-flat[tris[:, 0]])
        if (face*facing.reshape(-1, 3)[tris[:, 0]]).sum() < 0:
            tris = tris[:, ::-1]
        indices = []
        for side in (1, -1):
            flip = np.array([side, 1, 1])
            vertices.append(np.column_stack((flat*flip/1000, facing.reshape(-1, 3)*flip, uv.reshape(-1, 2))))
            weights.append(np.column_stack((w.reshape(-1, 3), np.zeros(n*m))))
            ids = np.zeros((n*m, 4), '<u2')
            ids[:, :3] = np.arange(3)+(0 if side > 0 else 3)
            joints.append(ids)
            indices.append((tris if side > 0 else tris[:, ::-1])+start)
            start += n*m
        parts.append(dict(finish=finish, indices=np.vstack(indices).astype('<u4').tobytes()))
    vertices = np.vstack(vertices).astype('<f4')
    if not np.isfinite(vertices).all() or np.vstack(weights).min() < 0:
        raise ValueError('Invalid foot for '+path.name)
    path.write_bytes(plistlib.dumps(dict(
        vertices=vertices.tobytes(), joints=np.vstack(joints).tobytes(), weights=np.vstack(weights).astype('<f4').tobytes(),
        bones=BONES, faceCount=pattern['faceCount'], hidden=bytes(len(pattern['hidden'])),
        parts=parts), fmt=plistlib.FMT_BINARY))
    deg = np.arange(0, 360, 45)
    print(f'{path.name:24} rim', rim[0][deg].round(0).astype(int).tolist(), 'radius', rim[1][deg].round(1).tolist())


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('resources', type=Path)
    parser.add_argument('clothing', type=Path)
    parser.add_argument('--shoes', type=Path, help='folder with newer shoe meshes, if not the clothing folder')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    foot = Foot(load(args.clothing/'bare-legs.mesh'))
    pattern = plistlib.loads((args.clothing/'mary-janes.mesh').read_bytes())
    output = args.output or args.clothing
    output.mkdir(parents=True, exist_ok=True)
    for name, spec in SHOES.items():
        if name == 'loafers':
            shoe = loafers(args.resources, args.clothing)
        else:
            newer = args.shoes/(name+'.mesh') if args.shoes else args.clothing/(name+'.mesh')
            shoe = load(newer if newer.exists() else args.clothing/(name+'.mesh'))[1:]
        bake(foot, spec, opening(spec, *shoe), pattern, output/(name+'-foot.mesh'))


if __name__ == '__main__':
    main()
