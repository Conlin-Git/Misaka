"""Trim the legs of the straight jeans and bake the seat and thighs of both trouser cuts.

    clang++ -O3 -std=c++17 Tools/hip_solver.cpp -framework Accelerate -o Build/hip-solver
    python Tools/bake_hips.py shape Resources/Clothing
    ./Tests/run.sh --hip-poses Build/hip-poses
    python Tools/bake_hips.py bake Build/hip-poses Resources/Clothing --solver Build/hip-solver
    python Tools/bake_hips.py seated Build/hip-poses Build/seat.f4

Needs NumPy only. `shape` widens the lower legs of jeans.mesh a little and rounds the join
between them, without touching the waist, the seat or the thighs. jeans-seat.bin
follows. Order, texture coordinates and weights stay, and a second run changes nothing.
`bake` reads the panels and the hip rotations of every action sampled by the test app, solves
the soft tissue under the cloth for the most different poses, fits a smooth pose space and
writes jeans-hips.bin and joggers-hips.bin for Sources/HipShape.swift. Poses that took no
part in the fit are solved as well, and the bake stops if the error there is too large.
`seated` writes the posed panels of the side sit in millimetres for weave_denim.py --seat.
"""
import argparse
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import tempfile

import numpy as np


def ease(a, b, x):
    t = np.clip((x-a)/(b-a), 0, 1)
    return t*t*(3-2*t)


# ------------------------------------------------------------------ pattern chart

def chart_of(uv):
    """Height in mm, leg (0 left, 1 right) and column 0..64 from the texture coordinates."""
    h = np.rint(750-635*uv[:, 1]).astype(int)
    side = (uv[:, 0] < .5).astype(int)
    col = np.rint(((uv[:, 0]*1024) % 512-.5)*64/511).astype(int)
    return h, side, col


def welds(points, ids):
    """First vertex at each position, so both sides of a seam or UV cut move together."""
    weld = np.arange(len(points))
    seen = {}
    for i in ids:
        weld[i] = seen.setdefault(tuple(np.rint(points[i]*1000).astype(int)), i)
    return weld


# ------------------------------------------------------------------ cut of the legs

# Height, then millimetres added behind and in front of the lower leg. The waist, the seat and
# the thigh keep the shape of the original pattern.
LEG = np.array([(480, 0, 0), (440, 1.4, .4), (394, 4.2, 1.4), (340, 6.2, 2.0), (280, 6.6, 1.8), (200, 6.6, 1.6), (115, 6.6, 1.8)], float)


def recut(points, h, col):
    """New positions in mm for grid rows. Works on the left leg, x outwards."""
    out = points.copy()
    a = col*np.pi/32
    back, front = [np.interp(h, LEG[::-1, 0], v) for v in LEG[::-1, 1:].T]
    # An ellipse that grows by `back` behind and `front` ahead of its centre.
    out[:, 2] += (back+front)/2*np.cos(a)-(back-front)/2
    # A small round arch between the legs instead of a point.
    inside = ease(.55, 1., -np.sin(a))*(h < 615)
    out[:, 0] += np.interp(h, [520, 547, 565, 574, 583, 592, 601, 610, 615], [0, .1, .3, .6, 1.0, 1.6, 2.1, 1.6, 0])*inside
    out[:, 1] += np.interp(h, [574, 583, 592, 601, 610, 615], [0, .8, 2.0, 3.2, 2.6, 0])*inside
    # The inside of the hem gains a little cloth.
    out[:, 0] -= np.interp(h, [115, 200, 330, 420], [2.6, 2.0, .8, 0])*ease(.2, 1, -np.sin(a))
    return out


def seat_offset(points, cloth):
    """The offset BuiltinClothing.liftSeat adds to the original pattern when the app loads it.
    The solve has to start from the same cloth."""
    x, y, z = points.T
    # Single precision like the app: many rows lie exactly on the edge of a band.
    band = np.floor((y*.001).astype('f4')*np.float32(1000)/np.float32(10)+np.float32(.5)).astype(int)
    near, far = {}, {}
    for b, d in zip(band[cloth], z[cloth]):
        near[b], far[b] = min(near.get(b, d), d), max(far.get(b, d), d)
    lo = np.array([near.get(b, 0.) for b in band])
    hi = np.array([far.get(b, 0.) for b in band])
    ok = (y > 540) & (y < 745) & (hi-lo > 1)
    centre = (lo+hi)/2
    rear = ease(.15, 1, (centre-z)/np.where(ok, centre-lo, 1))
    # Fullest over each cheek, still rounded across the centre seam, none at the side seams.
    cheek = np.maximum(0, .62+.38*ease(0, 40, np.abs(x))-ease(62, 98, np.abs(x)))
    swell = ease(605, 655, y)*(1-ease(690, 742, y))
    tuck = ease(548, 590, y)*(1-ease(608, 636, y))
    return np.stack([x*0, 3*tuck, -10*swell], 1)*(rear*rear*cheek*ok)[:, None]


def smooth_leg(points, grid, side):
    """Take the wobble out of the knee: a low pass along each warp between hem and thigh."""
    rows = sorted({k[1] for k in grid if k[0] == side and k[1] <= 610})
    table = np.array([[points[grid[(side, r, c)]] for c in range(64)] for r in rows])
    rows = np.array(rows, float)
    fair = table.copy()
    for i, r in enumerate(rows):
        w = np.exp(-.5*((rows-r)/30)**2)*np.gradient(rows)
        # Local line fit, so the ends keep their slope.
        t = rows-r
        s0, s1, s2 = w.sum(), (w*t).sum(), (w*t*t).sum()
        k = (w*(s2-s1*t))/(s0*s2-s1*s1)
        fair[i, :, 0] = (k[:, None]*table[:, :, 0]).sum(0)
        fair[i, :, 2] = (k[:, None]*table[:, :, 2]).sum(0)
    keep = (ease(142, 178, rows)*ease(480, 430, rows))[:, None, None]
    return {(int(r), c): (fair[i, c]-table[i, c])*keep[i, 0] for i, r in enumerate(rows) for c in range(64)}


def shape(folder):
    path = folder/'jeans.mesh'
    src = plistlib.loads(path.read_bytes())
    if src.get('recut') == 1:
        print('jeans.mesh already has this cut')
        return
    vert = np.frombuffer(src['vertices'], '<f4').reshape(-1, 8).copy()
    points = vert[:, :3].astype(float)*1000
    faces = np.frombuffer(next(p['indices'] for p in src['parts'] if p['finish'] == 'denim'), '<u4').reshape(-1, 3).astype(int)
    ids = np.unique(faces)
    h, side, col = chart_of(vert[:, 6:].astype(float))
    weld = welds(points, ids)
    grid = {}
    for i in ids:
        grid.setdefault((side[i], h[i], col[i]), i)
    moved = points.copy()
    fair = [smooth_leg(points, grid, s) for s in (0, 1)]
    for s in (0, 1):
        sel = np.array([i for i in ids if side[i] == s and h[i] <= 615])
        p = points[sel]*[1-2*s, 1, 1]
        p += np.array([fair[s].get((h[i], col[i] % 64), np.zeros(3)) for i in sel])*[1-2*s, 1, 1]
        moved[sel] = recut(p, h[sel], col[sel])*[1-2*s, 1, 1]
    moved[ids] = moved[weld[ids]]
    centre = ids[(np.abs(points[ids, 0]) < 1e-3)]
    moved[centre, 0] = points[centre, 0]
    delta = moved-points

    def normals(p):
        n = np.zeros_like(p)
        t = weld[faces]
        f = np.cross(p[t[:, 1]]-p[t[:, 0]], p[t[:, 2]]-p[t[:, 0]])
        for k in range(3):
            np.add.at(n, t[:, k], f)
        n[ids] = n[weld[ids]]
        return n/np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)
    turn = normals(moved)-normals(points)
    fresh = vert[:, 3:6]+turn
    fresh /= np.linalg.norm(fresh, axis=1, keepdims=True)
    # Seated, the same cloth moves with the same bones. Under the thigh and the seat it is
    # already pressed against the chair, and the crossed knees have no room to spare.
    seat = np.frombuffer((folder/'jeans-seat.bin').read_bytes(), '<f4').reshape(-1, 6).copy()
    a = col*np.pi/32
    press = ease(470, 520, h)*ease(-.1, -.6, np.cos(a))
    lap = ease(300, 340, h)*ease(480, 430, h)
    give = (1-press)*(1-.75*lap)
    seat[:, :3] += (delta*give[:, None]*.001).astype('f4')
    bent = seat[:, 3:6]+turn*give[:, None]
    seat[:, 3:6] = bent/np.linalg.norm(bent, axis=1, keepdims=True)
    vert[:, :3] = moved*.001
    vert[:, 3:6] = fresh
    untouched = np.setdiff1d(np.arange(len(vert)), ids)
    assert not delta[untouched].any() and np.isfinite(vert).all() and np.abs(delta).max() < 20
    src['vertices'] = vert.astype('<f4').tobytes()
    src['recut'] = 1
    path.write_bytes(plistlib.dumps(src, fmt=plistlib.FMT_BINARY))
    (folder/'jeans-seat.bin').write_bytes(seat.astype('<f4').tobytes())
    print('jeans recut: largest move %.1f mm, mean %.1f mm' % (np.linalg.norm(delta, axis=1).max(),
                                                                   np.linalg.norm(delta[ids], axis=1).mean()))


# ------------------------------------------------------------------ poses and panels

class Rig:
    """Bone names, bind matrices and the sampled hip poses. Lengths in mm."""

    def __init__(self, folder):
        info = json.loads((folder/'hips.json').read_text())
        self.names = [n.split(':')[-1] for n in info['bones']]
        self.actions = info['actions']

        def matrices(name):
            m = np.fromfile(folder/name, '<f4').reshape(-1, 4, 4).transpose(0, 2, 1).astype(float)
            m[:, :3, 3] *= 1000
            return m
        self.seated = matrices('seated.f4')
        self.bind = np.linalg.inv(matrices('inverse.f4'))
        self.poses = matrices('hips.f4').reshape(-1, 2, 4, 4)
        # Only the rotation varies. Rebuild an exact turn about each hip joint.
        for k, name in enumerate(('LeftUpLeg', 'RightUpLeg')):
            u, _, w = np.linalg.svd(self.poses[:, k, :3, :3])
            turn = u@w
            hip = self.joint(name)
            self.poses[:, k, :3, :3] = turn
            self.poses[:, k, :3, 3] = hip-turn@hip

    def joint(self, name):
        return self.bind[self.names.index(name)][:3, 3]


def rotation_vector(r):
    angle = np.arccos(np.clip((np.trace(r, axis1=-2, axis2=-1)-1)/2, -1, 1))
    axis = np.stack([r[..., 2, 1]-r[..., 1, 2], r[..., 0, 2]-r[..., 2, 0], r[..., 1, 0]-r[..., 0, 1]], -1)
    return axis*(angle/np.maximum(2*np.sin(angle), 1e-6))[..., None]


def key(poses):
    """Six numbers per pose. The right hip is mirrored, as in HipShape.pose."""
    v = rotation_vector(poses[..., :3, :3])
    return np.concatenate([v[:, 0], v[:, 1]*[1, -1, -1]], 1)


def spread(x, count):
    """Farthest point sampling, starting next to the bind pose."""
    chosen = [int(np.argmin((x**2).sum(1)))]
    d = ((x-x[chosen[0]])**2).sum(1)
    for _ in range(count-1):
        chosen.append(int(d.argmax()))
        d = np.minimum(d, ((x-x[chosen[-1]])**2).sum(1))
    return np.array(chosen)


class Cut:
    """Panels of one trouser pattern, 64 columns around each leg."""

    def __init__(self, folder, name, rig):
        src = plistlib.loads((folder/(name+'.mesh')).read_bytes())
        fabric = 'denim' if name == 'jeans' else 'fleece'
        vert = np.frombuffer(src['vertices'], '<f4').reshape(-1, 8).astype(float)
        self.points = vert[:, :3]*1000
        self.faces = np.frombuffer(next(p['indices'] for p in src['parts'] if p['finish'] == fabric), '<u4').reshape(-1, 3).astype(int)
        self.ids = np.unique(self.faces)
        if name == 'jeans':
            self.points += seat_offset(self.points, self.ids)
        self.h, self.side, self.col = chart_of(vert[:, 6:])
        self.weld = welds(self.points, self.ids)
        self.grid = {}
        for i in self.ids:
            self.grid.setdefault((self.side[i], self.h[i], self.col[i]), i)
        self.rows = sorted({k[1] for k in self.grid if k[1] <= 722 and all(
            (s, k[1], c) in self.grid for s in (0, 1) for c in range(33 if k[1] > 615 else 64))})
        self.joints = np.frombuffer(src['joints'], '<u2').reshape(-1, 4)
        self.weights = np.frombuffer(src['weights'], '<f4').reshape(-1, 4).astype(float)
        self.bones = np.array([rig.names.index(b.split(':')[-1]) for b in src['bones']])
        self.rig = rig
        share = [np.where(self.bones[self.joints] == rig.names.index(b), self.weights, 0).sum(1)
                 for b in ('Hips', 'LeftUpLeg', 'RightUpLeg')]
        # The knee is corrected in the app. Here the leg below it goes with its own thigh.
        share[1] = np.where(self.side == 0, 1-share[0]-share[2], share[1])
        share[2] = np.where(self.side == 1, 1-share[0]-share[1], share[2])
        self.share = np.array(share)[..., None]
        t = self.weld[self.faces]
        e = np.sort(np.concatenate([t[:, [0, 1]], t[:, [1, 2]], t[:, [2, 0]]]), 1)
        self.edges = np.unique(e, axis=0)
        n = len(self.points)
        self.degree = np.maximum(np.bincount(self.edges.ravel(), minlength=n), 1)[:, None]
        # Distance to the seam between the legs, where the cloth is drawn taut.
        arc = np.array([self.points[self.at(0, 615, c)] for c in [*range(32, 64), 0]])
        d = np.full(n, 1e3)
        d[self.ids] = np.linalg.norm(self.points[self.ids][:, None]-arc[None], axis=2).min(1)
        self.near = d
        self.seam = np.array(sorted((p[2], p[1]) for p in arc))

    def at(self, side, h, c):
        return self.weld[self.grid[(side, h, c % 64 if h <= 615 else c)]]

    def skinned(self, pose):
        p = np.c_[self.points, np.ones(len(self.points))]
        return (self.share[0]*self.points+self.share[1]*(p@pose[0].T)[:, :3]+self.share[2]*(p@pose[1].T)[:, :3])

    def average(self, v):
        """Mean of the neighbours of each welded vertex."""
        a, b = self.edges.T
        return np.stack([np.bincount(a, v[b, k], len(v))+np.bincount(b, v[a, k], len(v)) for k in range(v.shape[1])], 1)/self.degree

    def fair(self, p, pose, passes=8, taut=36, reach=(52, 16), back=.35, keep=.62):
        """Even out what is finer than the lattice: first the crotch, then the field as a whole.
        The second step pushes back as far as it pulls, so the cloth keeps its depth."""
        # Alternate a pull towards the neighbours with a slightly longer push back. That takes
        # the ripple out of the cloth between the legs without drawing the crotch down.
        crotch = (ease(*reach, self.near)*ease(722, 700, self.h))[:, None]
        swing = max(np.arccos(np.clip(m[1, 1], -1, 1)) for m in pose)
        q = p.copy()
        for _ in range(taut):
            q += (self.average(q)-q)*.6*crotch
            q -= (self.average(q)-q)*back*crotch
        p = p+(q-p)*ease(.12, .8, swing)
        homogeneous = np.c_[self.points, np.ones(len(p))]
        left, right = [(homogeneous@m.T)[:, :3] for m in pose]
        x, t = ease(-40, 40, self.points[:, 0])[:, None], ease(712, 582, self.points[:, 1])[:, None]
        base = self.points*(1-t)+(left*x+right*(1-x))*t
        u = p-base
        free = (ease(452, 490, self.h)*ease(722, 704, self.h))[:, None]
        for _ in range(passes):
            u += (self.average(u)-u)*.6*free
            u -= (self.average(u)-u)*keep*free
        out = base+u
        # The seat is never deeper than it is standing up.
        limit = -self.points[self.ids][self.h[self.ids] >= 635][:, 2].min()
        over = -out[:, 2]-limit+2
        held = np.where(over > 0, -limit+2-2*np.tanh(over/2), out[:, 2])
        out[:, 2] += (held-out[:, 2])*ease(622, 645, self.h)*ease(722, 712, self.h)
        # Nor wider at any height, unless the leg itself swings out.
        for h in self.rows:
            if h >= 574:
                row = self.h == h
                wide = np.maximum(np.abs(self.points[row, 0]).max(), np.abs(base[row, 0]))
                over = np.abs(out[row, 0])-wide+2
                out[row, 0] = np.where(over > 0, np.sign(out[row, 0])*(wide-2+2*np.tanh(over/2)), out[row, 0])
        out[self.ids] = out[self.weld[self.ids]]
        return out

    def closed(self):
        """The panels from the knee to the waist, capped, for the inside test of the lattice."""
        points, faces = list(self.points), []

        def strip(a, b, flip):
            for i in range(len(a)):
                j = (i+1) % len(a)
                for t in ((a[i], a[j], b[j]), (a[i], b[j], b[i])):
                    faces.append(t[::-1] if flip else t)
        rows = [h for h in self.rows if h >= 421]
        leg = [h for h in rows if h <= 615]
        for s in (0, 1):
            rings = [[self.at(s, h, c) for c in range(64)] for h in leg]
            for a, b in zip(rings, rings[1:]):
                strip(a, b, s == 1)
            points.append(np.mean([self.points[i] for i in rings[0]], 0))
            for i in range(64):
                t = (rings[0][(i+1) % 64], rings[0][i], len(points)-1)
                faces.append(t[::-1] if s == 1 else t)
        around = [(0, c) for c in range(33)]+[(1, c) for c in range(31, 0, -1)]
        rings = [[self.at(s, h, c) for s, c in around] for h in rows if h >= 615]
        for a, b in zip(rings, rings[1:]):
            strip(a, b, False)
        first = len(points)
        for i in rings[-1]:
            points.append(self.points[i]*[1, 0, 1]+[0, 775, 0])
        lid = list(range(first, first+len(rings[-1])))
        strip(rings[-1], lid, False)
        points.append(np.array([0, 775, -8.]))
        faces += [(lid[i], lid[(i+1) % len(lid)], len(points)-1) for i in range(len(lid))]
        return np.array(points), np.array(faces)

    def hoops(self):
        """Edges with a length limit: across the grain (kind 0) and along it in front (kind 1)."""
        out = set()
        for (s, h, c), i in self.grid.items():
            if not 520 <= h <= 718 or h not in self.rows or (h >= 615 and c >= 32) or (h < 690 and 27 <= c <= 36) or c == 64:
                continue
            a, b = self.weld[i], self.at(s, h, c+1)
            if a != b:
                out.add((min(a, b), max(a, b), 0))
        rows = [h for h in self.rows if 556 <= h <= 722]
        for s in (0, 1):
            for a, b in zip(rows, rows[1:]):
                for c in range(3, 24):
                    i, j = self.at(s, a, c), self.at(s, b, c)
                    out.add((min(i, j), max(i, j), 1))
        return np.array(sorted(out))

    def turns(self):
        """Neighbouring triples along (0) and across (1) the grain that resist a sharp bend."""
        out = []
        rows = [h for h in self.rows if 484 <= h <= 722]
        for s in (0, 1):
            for a, b, c in zip(rows, rows[1:], rows[2:]):
                for col in range(33 if c > 615 else 64):
                    i = self.at(s, b, col)
                    if (s == 1 and i != self.grid[(1, b, col)]) or (b >= 615 and col > 32):
                        continue
                    out.append([self.at(s, a, col), i, self.at(s, c, col), 0])
            for h in rows[1:-1]:
                n = 33 if h >= 615 else 64
                for col in range(n):
                    if (n == 33 and col in (0, 32)) or (27 <= col <= 37 and h < 700):
                        continue
                    t = [self.at(s, h, (col+d) % 64) for d in (-1, 0, 1)]
                    if len(set(t)) == 3:
                        out.append(t+[1])
        return np.array(out)


# ------------------------------------------------------------------ volume solve

# Lattice spacing, limits of the soft part, volume weight, the firm belly in front of the hip
# crease, the pelvis core, the femur, then limits for the cloth and the bones one sits on. The
# pull on the join between the legs keeps it from hanging below the thighs. All of it is set so
# that a bent hip is as deep as a standing one, no more: `bake` reports the difference.
SOLVER = dict(S=8., bottom=440., waist=715., volume=1.5, floorY=718., bellyX=87., bellyZ=63., bellyCZ=-6.,
              coreX=44., coreY=58., coreZ=32., coreTop=700., femurR=13., femurTop=676., coreCZ=-20.,
              hoop=10., hoopSlack=1.02, cleftX=15., cleftTop=634., cleftLift=62., sitX=36., sitY=638., sitZ=-32.,
              sitR=13., bend=4., warpTurn=.012, hoopTurn=.026, cleftHold=20., cleftDepth=0.,
              sitX1=62., sitY1=650., sitZ1=-32., warp=30., warpLow=.9, flexFrom=.10, flexTo=.95)


def solve(cut, poses, solver, threads, iterations=120, **change):
    cfg = {**SOLVER, **change}
    points, faces = cut.closed()
    n, total = len(cut.points), len(points)
    soft = np.zeros(total, bool)
    soft[cut.ids] = True
    soft[:n] &= (cut.h >= 448) & (cut.h <= 741) & (cut.points[:, 1] > cfg['bottom'])
    hoops, turns = cut.hoops(), cut.turns()
    joints = [cut.rig.joint(b) for b in ('LeftUpLeg', 'LeftLeg', 'RightUpLeg', 'RightLeg')]
    with tempfile.TemporaryDirectory() as tmp:
        job, result = Path(tmp)/'job.bin', Path(tmp)/'out.bin'
        with job.open('wb') as f:
            f.write(struct.pack('<7i', total, len(faces), len(cut.seam), len(poses), iterations, len(hoops), len(turns)))
            values = list(cfg.values())
            f.write(np.array(values+[0]*(36-len(values)), '<f4').tobytes())
            for a, kind in ((points, '<f4'), (np.r_[cut.side, np.zeros(total-n)], '<i4'), (soft, '<i4'), (hoops, '<i4'),
                            (turns, '<i4'), (faces, '<i4'), (cut.seam, '<f4'), (np.array(joints), '<f4'),
                            (np.asarray(poses)[:, :, :3], '<f4')):
                f.write(np.ascontiguousarray(a).astype(kind).tobytes())
        subprocess.run([str(solver), str(job), str(result), str(threads)], check=True)
        raw = np.fromfile(result, '<f4').astype(float)
    count = len(poses)
    out = raw[:count*total*3].reshape(count, total, 3)[:, :n].copy()
    p = np.c_[cut.points, np.ones(n)]
    for i, pose in enumerate(poses):
        for s in (0, 1):
            below = ~soft[:n] & (cut.h < 600) & (cut.side == s)
            out[i, below] = (p[below]@pose[s].T)[:, :3]
    return out, raw[count*total*3:].reshape(count, 3)


# ------------------------------------------------------------------ pose space

SQUATS = {'Air_Squat': 1, 'Crouch_Idle_02_Looking_Around': 8, 'Thriller_Part_4': 9, 'Warming_Up': 12}


class PoseSpace:
    """Principal components of the offset to linear skinning, driven by Gaussians over the poses."""

    def __init__(self, cut, poses, solved, components=56, sigma=.6, ridge=2e-3, rest=.35):
        self.cut, self.sigma, self.rest = cut, sigma, rest
        self.use = np.array([i for i in cut.ids if cut.weld[i] == i and 448 <= cut.h[i] <= 722])
        at = {i: k for k, i in enumerate(self.use)}
        mirror = np.array([at[cut.at(1-cut.side[i], cut.h[i], cut.col[i])] for i in self.use])
        offset = np.stack([(cut.fair(p, t)-cut.skinned(t))[self.use] for p, t in zip(solved, poses)])
        offset *= ease(448, 475, cut.h[self.use])[None, :, None]
        x = key(poses)
        # Both legs learn from every pose.
        offset = np.concatenate([offset, offset[:, mirror]*[-1, 1, 1]])
        self.centres = np.concatenate([x, x[:, [3, 4, 5, 0, 1, 2]]])
        flat = offset.reshape(len(offset), -1)
        value, vector = np.linalg.eigh(flat@flat.T)
        keep = np.argsort(value)[::-1][:components]
        value, vector = value[keep], vector[:, keep]
        self.basis = (flat.T@vector/np.sqrt(value)).T
        k = self.kernel(self.centres)
        k[np.diag_indices(len(k))] += ridge
        self.weights = np.linalg.solve(k, vector*np.sqrt(value))
        self.still = self.kernel(np.zeros((1, 6)))@self.weights

    def kernel(self, x):
        return np.exp(-((x[:, None]-self.centres[None])**2).sum(-1)/(2*self.sigma**2))

    def __call__(self, pose):
        x = key(pose[None])
        amount = self.kernel(x)@self.weights-self.still*np.exp(-(x**2).sum()/(2*self.rest**2))
        out = self.cut.skinned(pose)
        out[self.use] += (amount@self.basis).reshape(-1, 3)
        out[self.cut.ids] = out[self.cut.weld[self.cut.ids]]
        return out

    def save(self, path):
        """Layout read by HipShape.init: header, chart, centres, weights, rest, scales, basis."""
        n, k = self.weights.shape
        v = len(self.use)
        basis = self.basis.reshape(k, v, 3)/1000
        scale = np.abs(basis).max((1, 2))/32767
        chart = np.zeros((v, 4), 'u1')
        cut = self.cut
        chart[:, 0], chart[:, 1], chart[:, 2], chart[:, 3] = (
            cut.side[self.use], cut.h[self.use] & 255, cut.h[self.use] >> 8, cut.col[self.use])
        path.write_bytes(struct.pack('<4i2f', 0x31504948, n, k, v, self.sigma, self.rest)+chart.tobytes()
                         + b''.join(a.astype('<f4').tobytes() for a in (self.centres, self.weights, self.still, scale))
                         + np.rint(basis/scale[:, None, None]).astype('<i2').tobytes())


def bake(args):
    rig = Rig(args.poses)
    x = key(rig.poses)
    # The rest of the training set is every other frame of the squats, which people look at longest.
    squats = [i for a in rig.actions if a['name'] in SQUATS for i in range(a['start'], a['start']+a['count'], SQUATS[a['name']])]
    train = np.unique(np.r_[spread(x, args.train-len(squats)), squats])
    rng = np.random.default_rng(4)
    test = rng.choice(np.setdiff1d(np.arange(len(x)), train), args.test, replace=False)
    for name in args.cut:
        cut = Cut(args.folder, name, rig)
        saved = args.keep/(name+'-hips.npz') if args.keep else None
        if args.reuse:
            kept = np.load(saved)
            assert np.array_equal(kept['train'], train) and np.array_equal(kept['test'], test)
            assert np.array_equal(kept['points'], cut.points), 'the pattern changed, solve again'
            solved, quality = kept['solved'].astype(float), kept['quality']
        else:
            solved, quality = solve(cut, rig.poses[np.r_[train, test]], args.solver, args.threads)
            if saved:
                np.savez(saved, train=train, test=test, solved=solved.astype('f4'), quality=quality, points=cut.points)
        space = PoseSpace(cut, rig.poses[train], solved[:len(train)])
        error, before = [], []
        for pose, p in zip(rig.poses[test], solved[len(train):]):
            goal = cut.fair(p, pose)[space.use]
            error.append(np.linalg.norm(space(pose)[space.use]-goal, axis=1))
            before.append(np.linalg.norm(cut.skinned(pose)[space.use]-goal, axis=1))
        error, before = np.array(error), np.array(before)
        rear = [i for i in cut.ids if 635 <= cut.h[i] <= 712]
        depth = [-p[rear, 2].min()+cut.points[rear, 2].min() for p in (cut.fair(p, t) for p, t in zip(solved, rig.poses[np.r_[train, test]]))]
        report = dict(rearDepthMedian=float(np.median(depth)), rearDepthP95=float(np.percentile(depth, 95)), cut=name, poses=len(train), heldOut=len(test), rms=np.sqrt((error**2).mean()), p99=np.percentile(error, 99),
                      worst=error.max(), linearRms=np.sqrt((before**2).mean()), linearWorst=before.max(), settle=quality[:, 0].max())
        print(json.dumps({k: round(v, 2) if isinstance(v, float) else v for k, v in report.items()}))
        assert report['rms'] < 2 and report['p99'] < 7 and report['worst'] < 20, 'pose space does not generalise'
        space.save(args.folder/(name+'-hips.bin'))


def seated(args):
    """Settled side sit: the seated target of every jeans vertex under the sampled palette."""
    rig = Rig(args.poses)
    cut = Cut(args.folder, 'jeans', rig)
    target = np.fromfile(args.folder/'jeans-seat.bin', '<f4').reshape(-1, 6)[:, :3].astype(float)*1000
    m = np.einsum('ij,ijkl->ikl', cut.weights, rig.seated[cut.bones[cut.joints]])
    p = np.einsum('ikl,il->ik', m, np.c_[target, np.ones(len(target))])[:, :3]
    args.output.write_bytes(p.astype('<f4').tobytes())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='step', required=True)
    p = sub.add_parser('shape')
    p.add_argument('folder', type=Path)
    p = sub.add_parser('bake')
    p.add_argument('poses', type=Path)
    p.add_argument('folder', type=Path)
    p.add_argument('--solver', type=Path, default=Path('Build/hip-solver'))
    p.add_argument('--cut', nargs='*', default=['jeans', 'joggers'])
    p.add_argument('--train', type=int, default=500)
    p.add_argument('--test', type=int, default=48)
    p.add_argument('--threads', type=int, default=10)
    p.add_argument('--keep', type=Path, help='existing folder for the solved poses')
    p.add_argument('--reuse', action='store_true', help='fit again to the solved poses in --keep')
    p = sub.add_parser('seated')
    p.add_argument('poses', type=Path)
    p.add_argument('output', type=Path)
    p.add_argument('--folder', type=Path, default=Path(__file__).resolve().parents[1]/'Resources'/'Clothing')
    args = parser.parse_args()
    if args.step == 'shape':
        shape(args.folder)
    else:
        dict(bake=bake, seated=seated)[args.step](args)
