"""Model the white low court shoes in Blender and bind them to the existing feet.

Requires Blender 4.5 bpy and NumPy. Nothing is traced from a photo: panels,
stitches, perforations, embroidery and tread are displaced geometry on a last
that is drawn below, in the character's standing pose and in millimetres.

    python3 Tools/bake_court_shoes.py APP_RESOURCES Resources/Clothing
    python3 Tools/bake_court_shoes.py APP_RESOURCES OUT --draft --preview DIR
    ... --project Court.blend   keep the high and low resolution scene
    ... --plain                 leave out the brand marks
"""
import argparse
import math
from pathlib import Path
import plistlib

import bpy
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree
import numpy as np

from bake_sneakers import bind_palette, smooth

ATLAS = 4096
SPAN = 490.                 # Millimetres across the atlas, the same scale on both shoes.
HEEL, TOE = -73., 113.


# ---------------------------------------------------------------- curves

def periodic(keys, values, x):
    """Closed C2 cubic through values at keys in [0, 1)."""
    k, y = np.asarray(keys, float), np.asarray(values, float)
    y = y.reshape(len(k), -1)
    n = len(k)
    h = np.diff(np.append(k, k[0]+1))
    slope = (np.roll(y, -1, 0)-y)/h[:, None]
    a = np.zeros((n, n))
    for i in range(n):
        a[i, i-1] += h[i-1]
        a[i, i] += 2*(h[i-1]+h[i])
        a[i, (i+1) % n] += h[i]
    m = np.linalg.solve(a, 6*(slope-np.roll(slope, 1, 0)))
    x = (np.asarray(x, float)-k[0]) % 1 + k[0]
    i = np.clip(np.searchsorted(k, x, side='right')-1, 0, n-1)
    j = (i+1) % n
    s, r = (x-k[i])[:, None], h[i][:, None]
    q = r-s
    return (m[i]*q**3+m[j]*s**3)/(6*r) + (y[i]/r-m[i]*r/6)*q + (y[j]/r-m[j]*r/6)*s


def curve(points, count=80):
    """Open centripetal curve through a handful of 2D or 3D points."""
    p = np.asarray(points, float)
    p = np.vstack([2*p[0]-p[1], p, 2*p[-1]-p[-2]])
    out = []
    for i in range(1, len(p)-2):
        t = np.linspace(0, 1, count//(len(p)-3)+1)[:-1, None]
        a, b, c, d = p[i-1:i+3]
        out.append(.5*(2*b+(c-a)*t+(2*a-5*b+4*c-d)*t**2+(3*b-a-3*c+d)*t**3))
    return np.vstack(out+[p[-2:-1]])


def bezier_path(commands, steps=14):
    """Polygon from absolute cubic segments."""
    out = [np.asarray(commands[0], float)]
    for seg in commands[1:]:
        seg = np.asarray(seg, float).reshape(-1, 2)
        if len(seg) == 1:
            out.append(seg[0])
            continue
        a, (b, c, d) = out[-1], seg
        for t in np.linspace(0, 1, steps+1)[1:]:
            q = 1-t
            out.append(q**3*a+3*q*q*t*b+3*q*t*t*c+t**3*d)
    return np.array(out)


def distance(p, line, closed=False):
    """Distance and run length along a polyline. Negative inside if closed, which is
    judged on the first two coordinates."""
    line = np.asarray(line, float)
    if closed:
        line = np.vstack([line, line[:1]])
    best = np.full(len(p), np.inf)
    run = np.zeros(len(p))
    inside = np.zeros(len(p), bool)
    start = 0.
    for a, b in zip(line, line[1:]):
        ab = b-a
        length = np.linalg.norm(ab)
        if length < 1e-9:
            continue
        t = np.clip(((p-a)@ab)/length**2, 0, 1)
        d = np.linalg.norm(p-a-t[:, None]*ab, axis=1)
        near = d < best
        best[near] = d[near]
        run[near] = start+t[near]*length
        start += length
        if closed:
            cross = (a[1] > p[:, 1]) != (b[1] > p[:, 1])
            with np.errstate(divide='ignore', invalid='ignore'):
                inside ^= cross & (p[:, 0] < ab[0]*(p[:, 1]-a[1])/ab[1]+a[0])
    return np.where(inside, -best, best) if closed else best, run


def beyond(p, line):
    """Signed distance to an open line, positive on its left. Ends are extended."""
    line = np.asarray(line, float)
    ends = np.vstack([line[0]+60*(line[0]-line[1])/np.hypot(*(line[0]-line[1])), line,
                      line[-1]+60*(line[-1]-line[-2])/np.hypot(*(line[-1]-line[-2]))])
    best, sign, run, start = np.full(len(p), np.inf), np.ones(len(p)), np.zeros(len(p)), 0.
    for a, b in zip(ends, ends[1:]):
        ab = b-a
        length = np.hypot(*ab)
        t = np.clip(((p-a)@ab)/length**2, 0, 1)
        off = p-a-t[:, None]*ab
        d = np.hypot(*off.T)
        near = d < best
        best[near] = d[near]
        sign[near] = np.sign(ab[0]*off[near, 1]-ab[1]*off[near, 0])
        run[near] = start+t[near]*length
        start += length
    return best*sign, run


# ---------------------------------------------------------------- marks

STROKES = {
    'N': [[(0, 0), (0, 1), (.62, 0), (.62, 1)]],
    'I': [[(0, 0), (0, 1)]],
    'K': [[(0, 0), (0, 1)], [(.6, 1), (.03, .46)], [(.22, .62), (.62, 0)]],
    'E': [[(.52, 1), (0, 1), (0, 0), (.52, 0)], [(0, .52), (.44, .52)]],
    'A': [[(0, 0), (.33, 1), (.66, 0)], [(.13, .34), (.53, .34)]],
    'R': [[(0, 0), (0, 1), (.4, 1), (.54, .9), (.54, .62), (.4, .5), (0, .5)], [(.3, .5), (.58, 0)]],
    'F': [[(.5, 1), (0, 1), (0, 0)], [(0, .52), (.42, .52)]],
    '1': [[(0, .8), (.2, 1), (.2, 0)]],
    '-': [[(0, .48), (.3, .48)]],
}
WIDTH = {'I': 0., 'N': .62, 'K': .62, 'E': .52, 'A': .66, 'R': .58, 'F': .5, '1': .2, '-': .3}

SWOOSH = bezier_path([(24, 7.8), [(6.442, 15.276)], [(4.986, 15.892), (3.763, 16.201), (2.774, 16.201)],
                      [(1.654, 16.201), (.841, 15.809), (.337, 15.024)], [(.02, 14.52), (-.073, 13.881), (.057, 13.106)],
                      [(.187, 12.331), (.533, 11.506), (1.093, 10.628)], [(1.56, 9.918), (2.325, 8.985), (3.39, 7.828)],
                      [(3.02, 8.42), (2.75, 9.03), (2.606, 9.676)], [(2.326, 10.871), (2.578, 11.748), (3.362, 12.308)],
                      [(3.735, 12.569), (4.248, 12.7), (4.902, 12.7)], [(5.424, 12.7), (6.012, 12.616), (6.666, 12.448)]])
SWOOSH = (SWOOSH-[12, 12])*[1, -1]/24     # Unit length, centred, y up, tail to the right.

# On the flanks it is longer and flatter, drawn as (z, y) with the toe to the right.
FLANK = np.vstack([
    curve([(7.4, 58.2), (9.5, 54.5), (10.4, 50.7), (9.4, 47.4), (6.6, 45.0), (2.4, 43.8), (-3, 43.6), (-12.1, 44.9), (-22, 46.8),
           (-32.4, 48.9), (-43, 51.4), (-52.7, 53.9), (-66, 57.4)], 120),
    curve([(-66, 53.0), (-60.5, 50.7), (-50, 46.8), (-41.1, 43.7), (-31, 41.2), (-20.8, 39.0), (-12, 36.7), (-3.5, 34.8), (5, 33.6),
           (13, 33.5), (18.8, 35.2), (22.2, 38.2), (23.4, 41.8), (22.7, 45.4), (20.8, 49.2), (17.2, 53), (12.8, 55.9), (7.4, 58.2)], 160)])


def lettering(p, text, centre, height, slant=0., gap=.3, stretch=1.):
    """Distance to the strokes of a word laid along +x."""
    total = sum(WIDTH[c] for c in text)+gap*(len(text)-1)
    x, best = -total/2, np.full(len(p), np.inf)
    q = (p-centre)/height
    q = np.column_stack(((q[:, 0]-slant*q[:, 1])/stretch, q[:, 1]+.5))
    near = (np.abs(q[:, 0]) < total/2+.6) & (np.abs(q[:, 1]-.5) < 1.1)
    if not near.any():
        return best
    local = np.full(int(near.sum()), np.inf)
    for c in text:
        for stroke in STROKES[c]:
            local = np.minimum(local, distance(q[near]-[x, 0], stroke)[0])
        x += WIDTH[c]+gap
    best[near] = local*height
    return best


# ---------------------------------------------------------------- relief

class Relief:
    """Height in mm over a surface. `form` is panel thickness and `fine` is thread and
    grain. The runtime mesh follows `soft`, and takes the edges from its normal map."""

    def __init__(self, points, tint):
        self.p = points
        self.form = np.zeros(len(points))
        self.soft = np.zeros(len(points))
        self.fine = np.zeros(len(points))
        self.tone = np.ones(len(points))
        self.color = np.tile(np.asarray(tint, float), (len(points), 1))

    def panel(self, d, thickness, edge=.42, shade=.13):
        """A turned leather edge, d > 0 inside. Darken the crease at its foot."""
        self.form += thickness*smooth(-edge*.35, edge, d)
        self.soft += thickness*smooth(-3.2, 3.2, d)
        self.tone *= 1-shade*np.exp(-((d+.16)/.24)**2)
        self.tone *= 1+.028*np.exp(-((d-.42)/.26)**2)
        return d

    def cover(self, d):
        """Hide the seams below the next panel, leaving just their soft step."""
        over = smooth(-.1, .25, d)
        self.form += (self.soft-self.form)*over
        self.fine *= 1-over
        self.tone += (1-self.tone)*over

    def groove(self, d, width, depth, shade=.2, form=False):
        g = np.exp(-(d/width)**2*2.2)
        if form:
            self.form -= depth*g
        else:
            self.fine -= depth*g
        self.tone *= 1-shade*g

    def stitch(self, d, run, where=1., pitch=2.05, width=.25):
        """A lockstitch sunk in its channel. Each stitch has rounded ends."""
        phase = (run/pitch) % 1
        body = np.clip(1-((phase-.5)/.40)**4, 0, 1)
        across = np.clip(1-(d/width)**2, 0, 1)**.5
        channel = np.exp(-(d/.42)**2)
        hole = np.exp(-(d/.2)**2)*np.exp(-(np.minimum(phase, 1-phase)*pitch/.17)**2)
        self.fine += where*(.20*across*body-.14*channel-.18*hole)
        self.tone *= 1-where*(.10*channel*(1-across*body)+.26*hole)

    def pit(self, centre, radius, depth, shade):
        d = np.sqrt(((self.p-centre)**2).sum(1))
        g = 1-smooth(radius*.72, radius*1.12, d)
        self.fine -= depth*g
        self.fine += .07*np.exp(-((d-radius*1.35)/.25)**2)
        self.tone *= 1-shade*g


def value_noise(p, cell, seed=0):
    q = p/cell
    base = np.floor(q).astype(np.int64)
    f = q-base
    f = f*f*(3-2*f)
    out = np.zeros(len(p))
    for c in np.ndindex(2, 2, 2):
        i = base+c
        n = (i[:, 0]*73856093) ^ (i[:, 1]*19349663) ^ (i[:, 2]*83492791) ^ (seed*7919+11)
        n = (n ^ (n >> 13))*1274126177 & 0x7fffffff
        w = np.prod(np.where(np.array(c) == 1, f, 1-f), axis=1)
        out += w*((n % 65537)/65536)
    return out*2-1


# ---------------------------------------------------------------- the last

class Last:
    """One left shoe. x is lateral, y up, z towards the toe."""
    PLAN = [(0, -73), (15.3, -70.2), (25.4, -60.5), (29.8, -44), (31.0, -23), (33, 0), (35.4, 24), (36.2, 46), (34.9, 62),
            (31.9, 75), (27.4, 87.4), (21.4, 98.6), (13.2, 107.6), (4.2, 112.3), (-4.6, 113), (-13.8, 108.6), (-21.4, 99),
            (-26.5, 87), (-29.8, 73), (-31.6, 56), (-31.8, 36), (-30, 15), (-28.4, -5), (-28.6, -26), (-29.4, -44),
            (-25.6, -60.5), (-14.9, -70.2)]

    def __init__(self):
        p = np.array(self.PLAN, float)
        chord = np.hypot(*(np.roll(p, -1, 0)-p).T)
        keys = np.insert(np.cumsum(chord)[:-1], 0, 0)/chord.sum()
        fine = periodic(keys, p, np.linspace(0, 1, 8001))
        step = np.insert(np.cumsum(np.hypot(*np.diff(fine, axis=0).T)), 0, 0)
        self.girth = step[-1]
        u = np.linspace(0, 1, 4001)
        self.u = u
        self.xz = np.column_stack([np.interp(u*self.girth, step, fine[:, k]) for k in (0, 1)])
        self.tip = u[self.xz[:, 1].argmax()]

    def outline(self, u):
        u = np.asarray(u) % 1
        q = np.column_stack([np.interp(u, self.u, self.xz[:, k]) for k in (0, 1)])
        e = 1.5e-3
        a, b = (np.column_stack([np.interp((u+d) % 1, self.u, self.xz[:, k]) for k in (0, 1)]) for d in (-e, e))
        t = b-a
        n = np.column_stack((t[:, 1], -t[:, 0]))
        return q, n/np.hypot(*n.T)[:, None]

    def at(self, z, lateral):
        """Outline parameter at a z on either side."""
        half = (self.u <= self.tip) if lateral else (self.u >= self.tip)
        order = np.argsort(self.xz[half, 1])
        return float(np.interp(z, self.xz[half, 1][order], self.u[half][order]))

    @staticmethod
    def floor(z):
        return 5.2*np.clip((z-50)/63, 0, 1)**1.4 + .9*np.clip((-60-z)/13, 0, 1)**2

    @staticmethod
    def rim(z):
        """Height of the cup sole's top edge."""
        return np.interp(z, [-73, -50, -27, -8, 11, 28, 43, 57, 72, 86, 101, 113],
                         [26.2, 25.4, 24.5, 23.2, 20.8, 18.4, 17.3, 17.2, 18.0, 19.1, 21.0, 22.9])

    def keyed(self, table, u):
        """Values given at z on the lateral side, mirrored to the medial side."""
        rows = []
        for z, value in table:
            value = np.atleast_1d(np.asarray(value, float))
            if z <= HEEL or z >= TOE:
                rows.append((0. if z <= HEEL else self.tip, value))
                continue
            rows.append((self.at(z, True), value))
            flip = value.copy()
            if len(flip) == 3:
                flip[0] *= -1
            rows.append((self.at(z, False), flip))
        rows.sort(key=lambda r: r[0])
        return periodic([r[0] for r in rows], [r[1] for r in rows], u)


# Per station round the sole: the topline point, and handles leaving the sole
# (outwards, up) and the topline (x, y, z). The last value draws the loft towards its
# handles: 1 is a plain cubic, more stands the toe up off the sole before it levels out.
STATIONS = [
    (HEEL, (0, 74.6, -59.6), (1.4, 18), (0, -16, -8.0), 1),
    (-61, (12.6, 68.6, -56.6), (1.4, 16.5), (4.4, -14.5, -6.4), 1),
    (-48, (20.6, 59.6, -48.6), (1.0, 13), (5.4, -11, -3.4), 1),
    (-28, (24.8, 55.0, -33.6), (.4, 11.5), (4.2, -10.5, 0), 1),
    (-8, (24.6, 60.6, -17.0), (.2, 13.5), (4.8, -12.5, 0), 1),
    (6, (21.6, 73.0, -5.6), (.2, 18.5), (7.2, -16.5, 0), 1),
    (17, (17.4, 75.0, 3.8), (.2, 20.5), (10.4, -17, 4.0), .85),
    (30, (14.6, 66.4, 17.1), (0.2, 16.1), (10.3, -12.0, 2.4), 0.73),
    (47, (12.6, 57.7, 31.8), (-0.4, 10.7), (12.6, -12.4, 0.3), 0.65),
    (66, (11.0, 50.4, 44.8), (-0.0, 6.9), (13.1, -14.1, 3.1), 1.12),
    (88, (7.8, 47.2, 53.8), (5.6, 11.4), (6.4, -14.6, 18.1), 2.39),
    (TOE, (0.2, 44.8, 57.0), (-2.8, 15.4), (-0.6, -12.7, 38.8), 3.15),
]
PERFORATIONS = [(0, (68.2, 73.0, 77.9, 83.0, 88.0, 93.0)), (1, ((6.0, 68.1), (6.9, 72.9), (7.7, 77.6), (8.6, 81.9), (9.6, 86.8))),
                (2, ((12.4, 67.0), (13.4, 70.4), (14.3, 74.8), (15.3, 79.6))), (3, ((17.2, 63.6), (17.9, 66.6), (18.6, 70.2))),
                (4, ((19.2, 57.4), (20.0, 60.6)))]
ROWS = 8


def even_section(n, a, b, px, py):
    """A flattened superellipse with its points evenly spaced along the edge."""
    t = np.linspace(0, 2*np.pi, 8001)
    c, s = np.cos(t), np.sin(t)
    x, y = np.sign(c)*np.abs(c)**px, np.sign(s)*np.abs(s)**py
    d = np.insert(np.cumsum(np.hypot(np.diff(x*a), np.diff(y*b))), 0, 0)
    at = np.arange(n)/n*d[-1]
    return np.interp(at, d, x), np.interp(at, d, y)


class Shoe:
    def __init__(self, side, step, marks):
        self.side, self.step, self.marks = side, step, marks
        self.last = Last()
        self.parts = []
        self.upper()
        self.lining()
        self.insole()
        self.tongue()
        self.wall()
        self.tread()
        self.laces()

    # ------------------------------------------------ surface plumbing

    def add(self, name, base, normal, relief, chart, *, wrap=False, size=(0, 0), weld=None, grain=0.):
        """Displace a (columns, rows) grid. chart is x, y, w, h in atlas millimetres."""
        n, m = base.shape[:2]
        if grain:
            p = base.reshape(-1, 3)
            relief.fine += grain*(.65*value_noise(p, .95)+.35*value_noise(p, .48, 3))
        def surface(h):
            q = base+normal*h.reshape(n, m, 1)
            return weld(q) if weld else q
        form, fine = surface(relief.form), surface(relief.form+relief.fine)
        plain = base+normal*relief.soft.reshape(n, m, 1)
        color = np.clip(relief.color*relief.tone[:, None], 0, 1).reshape(n, m, 3)
        x, y, w, h = chart
        u = np.linspace(0, 1, n+1 if wrap else n)
        v = np.linspace(0, 1, m)
        # The grid may run either way round. Its winding has to follow the relief.
        flip = float((self.normals(base, wrap)*normal).sum(2).mean()) < 0
        self.parts.append(dict(name=name, flip=flip, plain=plain, form=form, fine=fine, color=color, wrap=wrap, size=size,
                               u=(x+u*w)/SPAN, v=(y+v*h)/SPAN))
        return form

    @staticmethod
    def normals(p, wrap):
        if wrap:
            du = np.roll(p, -1, 0)-np.roll(p, 1, 0)
        else:
            du = np.gradient(p, axis=0)
        n = np.cross(du, np.gradient(p, axis=1))
        return n/np.maximum(np.linalg.norm(n, axis=2, keepdims=True), 1e-9)

    def text(self, right):
        """Lettering must read left to right on both feet. The right shoe is mirrored later."""
        return right*self.side

    # ------------------------------------------------ upper

    def upper(self):
        last = self.last
        n = int(last.girth/self.step)//2*2
        u = np.arange(n)/n
        self.u = u
        plan, out = last.outline(u)
        z = plan[:, 1]
        start = np.column_stack((plan[:, 0]-2.9*out[:, 0], last.rim(z)-2.6, plan[:, 1]-2.9*out[:, 1]))
        top = last.keyed([(s[0], s[1]) for s in STATIONS], u)
        rise = last.keyed([(s[0], s[2]) for s in STATIONS], u)
        leave = last.keyed([(s[0], s[3]) for s in STATIONS], u)
        a = start+np.column_stack((out[:, 0]*rise[:, 0], rise[:, 1], out[:, 1]*rise[:, 0]))
        b = top+leave
        t = np.linspace(0, 1, 241)[:, None, None]
        q = 1-t
        w = last.keyed([(s[0], s[4]) for s in STATIONS], u)
        w0, w1, w2, w3 = q**3, 3*q*q*t*w, 3*q*t*t*w, t**3
        loft = ((w0*start+w1*a+w2*b+w3*top)/(w0+w1+w2+w3)).transpose(1, 0, 2)
        # Even rows by distance, so the relief is the same size everywhere.
        along = np.concatenate([np.zeros((n, 1)), np.cumsum(np.linalg.norm(np.diff(loft, axis=1), axis=2), axis=1)], 1)
        length = along[:, -1]
        m = int(66/self.step)
        s = np.linspace(0, 1, m)
        base = np.empty((n, m, 3))
        for i in range(n):
            for k in range(3):
                base[i, :, k] = np.interp(s*length[i], along[i], loft[i, :, k])
        normal = -self.normals(base, True)
        self.top = top
        p = base.reshape(-1, 3)
        x, y, zz = p.T
        S = (s[None]*length[:, None]).ravel()
        D = ((1-s[None])*length[:, None]).ravel()
        col = np.repeat(np.arange(n), m)
        top_run = np.insert(np.cumsum(np.linalg.norm(np.diff(top, axis=0), axis=1)), 0, 0)
        run_top = top_run[col]
        from_throat = np.abs(top_run-np.interp(last.tip*n, np.arange(n), top_run))
        # The eyelets start beside the throat and climb to the ankle.
        rows = {}
        for sign in (1, -1):
            for row in range(ROWS):
                cols = np.flatnonzero((np.where(u < last.tip, 1, -1) == sign) & (z > 4))
                rows[sign, row] = cols[np.abs(top[cols, 2]-(51.8-row*6.7)).argmin()]
        run_low = (u*last.girth)[col]
        lane = lambda table: last.keyed(table, u)[:, 0][col]
        r = Relief(p, (.922, .920, .920))
        side = np.column_stack((zz, y))

        # Padding round the ankle, and the soft roll at the edge itself.
        self.collar = 1-smooth(-6, 8, z)
        collar = self.collar[col]
        r.form += collar*1.5*np.exp(-((D-5.0)/3.6)**2)
        r.form += .06*value_noise(p, 15., 5)*smooth(3, 12, S)
        r.soft += r.form
        # The spacer mesh is turned over the edge and shows as a narrow binding.
        bound = collar*(1-smooth(1.8, 2.1, D))
        knit = np.cos(run_top*2*np.pi/1.25+np.pi*np.floor(D/.62))*np.cos(D*2*np.pi/1.24)
        r.fine += bound*.10*knit
        r.tone *= 1-bound*(.05+.09*(knit < -.2))
        r.groove(np.where(collar > .5, D-2.25, 9), .5, .30, .20)

        # The perforated toe box sits lowest. The mudguard round it runs level along
        # the side, then turns up to the lace stay. Drawn from above, laid on the last.
        half = curve([(0, 103.7), (4.4, 103.0), (8.5, 100.9), (12.0, 97.2), (14.8, 92.0), (16.9, 85.8), (18.6, 79.4), (20.2, 73),
                      (21.6, 67), (22.6, 61.6), (22.7, 57.4), (21.6, 54), (19.2, 51.7), (15.4, 50.5), (8, 50.2)], 150)
        loop = np.vstack([half, (half*[-1, 1])[::-1]])
        loop[:, 0] += np.interp(loop[:, 1], [55, 113], [.2, -.8])
        ahead = np.flatnonzero(zz > 36)
        above = np.column_stack((x, zz, y))[ahead]
        lift = np.array([above[np.hypot(*(above[:, :2]-q).T).argmin(), 2] for q in loop])
        lift = np.convolve(np.pad(lift, 3, mode='wrap'), np.ones(7)/7, mode='valid')
        guard, along_g = np.full(len(p), 9.), np.zeros(len(p))
        guard[ahead], along_g[ahead] = distance(above, np.column_stack((loop, lift)), True)
        r.panel(guard, .75)
        r.stitch(guard-1.2, along_g)
        r.stitch(guard-2.6, along_g)

        # Quarter, its front edge running back down to the sole.
        d, run = beyond(side, curve([(22, 12), (22.3, 20), (23.4, 24.6), (27.3, 30.4), (32.9, 36.4), (39.6, 44), (47, 54)]))
        quarter = np.where(zz > 62, -9, d)
        r.cover(quarter)
        r.panel(quarter, .62)
        r.stitch(quarter-1.2, run)
        r.stitch(quarter-2.7, run)

        # Heel panel: a single seam from the lace stay to the sole. The swoosh lies across it.
        d, run = beyond(side, curve([(-24.4, 12), (-23.7, 24), (-18.8, 36.4), (-14.2, 42), (-9, 48.4), (-3, 57), (1.4, 66), (4, 75), (5, 86)]))
        heel = np.where(zz > 14, -9, d)
        r.cover(heel*(D > 2.6))
        r.panel(np.where(D > 2.4, heel, -9), .6)
        r.stitch(heel-1.2, run, (D > 3)*1.)
        r.stitch(heel-2.7, run, (D > 3)*1.)

        # Lace stay. Its lower edge steps round the staggered eyelets, and
        # climbs to meet the collar behind the last pair.
        stay_width = lane([(HEEL, -30), (-30, -30), (-14, -16), (-6, -3), (2, 6.4), (10, 11.2), (20, 11.6), (32, 10.8), (46, 9.6),
                           (60, 9.0), (76, 8.4), (90, 8.2), (TOE, 8.4)])
        pace = from_throat[[rows[1, k] for k in range(ROWS)]]
        reach = from_throat[col]
        wave = .75*np.cos(np.interp(reach, pace, np.arange(ROWS))*np.pi)
        wave *= smooth(pace[0]-8, pace[0]-1, reach)*(1-smooth(pace[-1], pace[-1]+8, reach))
        stay = stay_width+wave-D
        r.cover(stay)
        r.panel(stay, .85)
        r.stitch(stay-1.2, run_top)
        r.stitch(D-1.4, run_top, 1-smooth(pace[-1]+2, pace[-1]+7, reach))

        below = r.soft.copy()
        if self.marks:
            # Long tail to the heel on both flanks, the hook behind the toe.
            shape = FLANK
            near = np.flatnonzero((zz > -75) & (zz < 36) & (np.abs(x) > 5) & (y > 20) & (y < 82))
            d, run = distance(side[near], shape, True)
            inside = np.full(len(p), -9.)
            along_s = np.zeros(len(p))
            inside[near], along_s[near] = -d, run
            r.cover(inside)
            r.panel(inside, .8, shade=.17)
            r.stitch(inside-1.05, along_s, inside > 0)

        # Back tab, drawn square on from behind.
        rear = np.flatnonzero((zz < -34) & (y > 34))
        back = np.column_stack((x, y))
        tab_line = [(12.4, 84), (15.8, 74), (19.6, 65), (22.6, 58.6), (22.9, 56.6), (21.4, 55.0), (18.6, 52.6), (15.2, 48.6),
                    (11.4, 45.0), (6.0, 42.9), (0, 42.4)]
        tab_line = curve(tab_line+[(-a, b) for a, b in tab_line[-2::-1]], 360)
        tab = np.full(len(p), -9.)
        along_t = np.zeros(len(p))
        d, run = distance(back[rear], tab_line, True)
        tab[rear], along_t[rear] = -d, run
        # The tail of the swoosh is skived away beneath it.
        r.soft += (below-r.soft)*smooth(.5, 4, tab)
        r.cover(tab)
        r.panel(tab, .85, shade=.18)
        r.stitch(tab-1.35, along_t, (D > 4)*1.)
        # Two rows close the back seam under the tab, on a slightly raised strip.
        strip = np.where((zz < -50) & (tab < 0), 5.9-np.abs(x), -9)
        r.panel(strip, .32, shade=.08)
        r.stitch(strip-1.2, y, tab < -.6)
        # Corded edge along the top of the tab.
        cord = smooth(-.6, 1.6, tab)*(zz < -36)
        rim = np.linalg.norm(np.roll(top, -1, 0)-top, axis=1).sum()
        twist = np.cos((run_top+D*.9)*2*np.pi*round(rim/1.5)/rim)
        r.form += cord*.75*np.exp(-((D-.9)/.85)**2)
        r.fine += cord*.14*twist*np.exp(-((D-.8)/.9)**2)
        r.tone *= 1-cord*(.22*np.exp(-((D-2.5)/.4)**2)+.07*(twist < -.4)*(D < 1.8))
        if self.marks:
            read = np.column_stack((self.text(-x), y))
            d = np.full(len(p), 9.)
            d[rear] = lettering(read[rear], 'NIKE', (-1.5, 64.8), 5.6, .24, .30, .84)
            self.thread(r, .40-d, read)
            d[rear] = distance(read[rear], SWOOSH*[20.4, 20.4]@np.array([[1, .05], [-.05, 1]])+[1.0, 59.1], True)[0]
            self.thread(r, -d, read)
            # The lower word is only stitched round its outline.
            d[rear] = lettering(read[rear], 'AIR', (0, 51.2), 4.3, 0, .78, 1.2)
            self.thread(r, .24-np.abs(d-.52), read, .19)

        # Vent holes: a fan over the toes, and two on each flank.
        fan = [(0, dz) for dz in PERFORATIONS[0][1]]+[q for _, group in PERFORATIONS[1:] for q in group]
        forward = np.flatnonzero((zz > 44) & (y > 34))
        for dx, dz in fan:
            for sign in ((1, -1) if dx else (1,)):
                hx = np.interp(dz, [55, 113], [.2, -.8])+sign*dx
                i = forward[((p[forward, 0]-hx)**2+(p[forward, 2]-dz)**2).argmin()]
                r.pit(p[i], .72, .8, .62)
        for sign in (1, -1):
            flank = np.flatnonzero(np.sign(x) == sign)
            for hz, hy in [(13.2, 27.6), (-13.6, 30.4)]:
                i = flank[((p[flank, 2]-hz)**2+(p[flank, 1]-hy)**2).argmin()]
                r.pit(p[i], .62, .7, .5)

        # Eyelets step in and out along the stay, a pair to each row.
        self.eyelets = {}
        for sign in (1, -1):
            for row in range(ROWS):
                c = rows[sign, row]
                k = np.abs((1-s)*length[c]-(5.9 if row % 2 == 0 else 4.1)).argmin()
                q = base[c, k]+normal[c, k]*r.form.reshape(n, m)[c, k]
                self.eyelets[sign, row] = (q, normal[c, k])
                r.pit(base[c, k], 1.35, 1.5, .62)
        self.skin = self.add('upper', base, normal, r, (4, 4, 480, 64), wrap=True, size=(264, 23), grain=.034)
        self.fringe_form = self.skin[:, -1]

    @staticmethod
    def thread(r, d, p, shade=.30):
        """Satin stitch: a domed ridge with diagonal threads."""
        dome = np.clip(d/.5, 0, 1)
        weave = np.sin((p[:, 0]*.8+p[:, 1])*2*np.pi/.62)
        r.form += .30*smooth(-.1, .35, d)
        r.fine += (.18*np.sqrt(dome)+.05*weave)*(d > 0)
        r.tone *= 1-shade*np.exp(-((d+.12)/.2)**2)
        r.tone *= 1+(.03+.02*weave)*(d > 0)

    def lining(self):
        """Roll the padded collar over and take it down to the insole."""
        n = len(self.u)
        tangent = np.roll(self.top, -3, 0)-np.roll(self.top, 3, 0)
        inward = np.column_stack((-tangent[:, 2], np.zeros(n), tangent[:, 0]))
        inward /= np.linalg.norm(inward, axis=1)[:, None]
        c = self.collar[:, None]
        # Inward, down, for the collar and for the thin edge of the lace stay.
        soft = np.array([(0, 0), (.9, .75), (2.3, .95), (3.9, .3), (4.9, -1.4), (5.3, -4), (5.0, -8), (4.2, -14), (3.6, -22),
                         (3.5, -31), (3.5, -40)])
        thin = np.array([(0, 0), (.3, .12), (.7, .1), (1.0, -.2), (1.1, -.6), (1.05, -1.0), (.9, -1.4), (.7, -1.8),
                         (.5, -2.3), (.3, -2.8), (.1, -3.3)])
        m = int(40/self.step/1.6)
        fine = np.linspace(0, 1, m)
        soft, thin = (curve(q, 400) for q in (soft, thin))
        def even(q):
            d = np.insert(np.cumsum(np.hypot(*np.diff(q, axis=0).T)), 0, 0)
            return np.column_stack([np.interp(fine*d[-1], d, q[:, i]) for i in (0, 1)])
        soft, thin = even(soft), even(thin)
        go = c[:, None]*soft[None]+(1-c[:, None])*thin[None]
        base = self.fringe_form[:, None]+inward[:, None]*go[..., :1]
        # Stop at the insole, however low the collar dips.
        fall = np.minimum(1, (self.fringe_form[:, 1]-33.6)/40)[:, None]
        base[..., 1] += np.where(go[..., 1] < 0, go[..., 1]*(1+(fall-1)*c), go[..., 1])
        normal = -self.normals(base, True)
        p = base.reshape(-1, 3)
        r = Relief(p, (.905, .905, .908))
        lane = np.repeat(np.arange(n), m)
        run = np.insert(np.cumsum(np.linalg.norm(np.diff(self.top, axis=0), axis=1)), 0, 0)[lane]
        down = np.tile(fine*48, n)
        soft_part = self.collar[lane]*smooth(.05, .12, np.tile(fine, n))
        # Spacer mesh on the collar: offset rows of small cells.
        row = np.floor(down/1.25)
        cell = ((run/1.45+.5*(row % 2)) % 1-.5)*1.45
        d = np.hypot(cell, (down % 1.25)-.62)
        dot = np.exp(-(d/.36)**2)*soft_part
        r.fine -= .22*dot
        r.tone *= 1-.24*dot
        r.tone *= 1-.45*np.tile(smooth(.35, .95, fine), n)
        self.add('lining', base, normal, r, (290, 108, 194, 32), wrap=True, size=(264, 7),
                 weld=lambda q: np.concatenate([self.fringe_form[:, None], q[:, 1:]], 1))

    def insole(self):
        plan, out = self.last.outline(np.arange(1440)/1440)
        rim = (plan-6.4*out)[plan[:, 1] < 34]
        rim = np.roll(rim, -int(np.argmax(np.hypot(*np.diff(rim, axis=0).T)))-1, axis=0)
        rim = np.vstack([rim, rim[-1]+(rim[0]-rim[-1])*np.linspace(0, 1, 60)[1:-1, None]])
        k = np.linspace(1, 1e-4, 90)[None, :, None]
        flat = rim[:, None]*k+np.array([1., -22.])*(1-k)
        base = np.stack((flat[..., 0], np.full(flat.shape[:2], 34.), flat[..., 1]), 2)
        normal = np.zeros_like(base)
        normal[..., 1] = 1
        r = Relief(base.reshape(-1, 3), (.80, .80, .81))
        self.add('insole', base, normal, r, (290, 143, 50, 50), wrap=True, size=(40, 3))

    # ------------------------------------------------ tongue

    def tongue(self):
        spine = curve([(63, 37.4), (54, 41.6), (45, 47.0), (33, 54.4), (20, 63.4), (11.5, 69.8), (4.4, 75.8), (-1.2, 81.4), (-5.6, 87.0)], 400)
        d = np.insert(np.cumsum(np.hypot(*np.diff(spine, axis=0).T)), 0, 0)
        self.reach = d[-1]
        m = int(self.reach/self.step/1.1)
        b = np.linspace(0, 1, m)
        mid = np.column_stack([np.interp(b*d[-1], d, spine[:, k]) for k in (0, 1)])
        t = np.gradient(mid, axis=0)
        t /= np.hypot(*t.T)[:, None]
        up = np.column_stack((t[:, 1], -t[:, 0]))         # (z, y), out of the foot.
        up *= np.sign(up[:, 1:2]+1e-9)
        half = np.interp(b, [0, .15, .5, .75, .9, 1], [13.5, 15.5, 17.4, 19.0, 19.4, 18.6])
        thick = np.interp(b, [0, .5, .72, .9, 1], [1.5, 1.7, 2.3, 2.5, 2.2])
        bow = np.interp(b, [0, .35, .7, 1], [.006, .007, .018, .030])
        # Round off the free end.
        cap = np.sqrt(np.clip(1-np.clip((b*self.reach-(self.reach-5))/5, 0, 1)**2, 0, 1))
        half = half-5*(1-cap)
        thick = thick*np.maximum(cap, .002)
        n = int(76/self.step/1.1)//2*2
        sx, sy = even_section(n, 17, 2, .55, .62)
        across = sx[:, None]*half[None]
        lift = sy[:, None]*thick[None]-bow[None]*across**2
        base = np.stack((across, mid[None, :, 1]+lift*up[None, :, 1], mid[None, :, 0]+lift*up[None, :, 0]), 2)
        normal = self.normals(base, True)
        flip = np.sign((normal*(base-base.mean(0, keepdims=True))).sum(2).mean())
        normal *= flip
        p = base.reshape(-1, 3)
        r = Relief(p, (.918, .917, .918))
        along = np.tile(b*self.reach, n)
        ax = across.ravel()
        face = (np.repeat(sy, m) > .05)
        # Mesh over foam, seen between the laces and above them.
        weave = np.sin(ax*2*np.pi/1.15)*np.sin(along*2*np.pi/1.15)
        r.fine += .06*weave
        r.tone *= 1-.045*(weave < -.3)
        end = self.reach-along
        r.stitch(end-3.0, ax, face*1.)
        r.form += .35*np.exp(-((end-1.2)/1.3)**2)
        # Woven label, stitched down on all four sides.
        lx, ly = ax, end-10.4
        box = np.minimum(9.6-np.abs(lx), 5.7-np.abs(ly))
        box = np.where(face, box, -9)
        r.panel(box, .42, .3, .2)
        r.color[box > 0] = (.845, .868, .905)
        r.stitch(box-.8, lx+ly, box > 0, 1.5, .17)
        if self.marks:
            read = np.column_stack((self.text(lx), -ly))
            word = np.minimum(lettering(read, 'NIKE', (0, 2.1), 3.0, .22, .34, 1.1), lettering(read, 'AIR', (0, -3.0), 2.3, 0, .5, 1.1))
            ink = np.maximum(.30-word, -distance(read, SWOOSH*[11.5, 9.5]+[.4, -.4], True)[0])
            on = smooth(-.08, .08, ink)*(box > .5)
            r.color = r.color*(1-on[:, None])+np.array([.97, .97, .975])*on[:, None]
            r.fine += .12*on
            r.tone *= 1-.16*np.exp(-((ink+.12)/.14)**2)*(box > .5)
        # Close the free end, where the two faces meet.
        seal = smooth(0, 1.4, end)
        r.form *= seal
        r.fine *= seal
        self.pad = self.add('tongue', base, normal, r, (200, 108, 84, 62), wrap=True, size=(40, 20))

    # ------------------------------------------------ cup sole

    def wall(self):
        last = self.last
        n = int(last.girth/self.step)//2*2
        u = np.arange(n)/n
        plan, out = last.outline(u)
        z = plan[:, 1]
        low, high = last.floor(z), last.rim(z)
        H = high-low
        # Offset from the plan against height. Undercut at the ground, a soft
        # shoulder and then the lip turned in behind the upper.
        prof = np.array([(-5.2, 0), (-3.4, 0), (-2.5, .012), (-1.9, .05), (-1.25, .16), (-.5, .38), (-.05, .62), (0, .80),
                         (-.12, .90), (-.6, .965), (-1.35, .995), (-2.2, 1.0), (-3.2, .985), (-4.2, .93)])
        fine = curve(prof*[1, 23], 900)
        d = np.insert(np.cumsum(np.hypot(*np.diff(fine, axis=0).T)), 0, 0)
        m = int(34/self.step)
        v = np.linspace(0, 1, m)*d[-1]
        off, frac = (np.interp(v, d, fine[:, k]) for k in (0, 1))
        frac = frac/23
        under = np.interp(z, [-73, -40, 10, 80, 100, 113], [1.25, 1.05, .8, .9, 1.3, 1.7])
        o = np.where(frac < .62, off[None]*under[:, None], off[None])
        # Follow the toe spring under the shoe as well, to meet the tread.
        ground = last.floor(plan[:, 1:]+out[:, 1:]*o)
        base = np.stack((plan[:, :1]+out[:, :1]*o, ground+(high[:, None]-ground)*frac[None], plan[:, 1:]+out[:, 1:]*o), 2)
        normal = -self.normals(base, True)
        p = base.reshape(-1, 3)
        col = np.repeat(np.arange(n), m)
        f = np.tile(frac, n)
        shell = np.tile((v > 4.2) & (v < d[-1]-3.4), n)          # The visible face only.
        h = f*H[col]
        run = (u*last.girth)[col]
        r = Relief(p, (.908, .904, .897))
        from_toe = np.abs(((u-last.tip+.5) % 1-.5)*last.girth)[col]
        from_heel = np.abs(((u+.5) % 1-.5)*last.girth)[col]
        # Stitched channel under the lip.
        gap = (1-f)*H[col]-3.0
        r.groove(np.where(shell, gap, 9), .62, .42, .16, form=True)
        r.stitch(np.where(shell, gap, 9), run, shell*1., last.girth/round(last.girth/2.6), .27)
        # A ledge steps in round the heel, level with the lettering.
        heel_cap = 1-smooth(35.5, 37, from_heel)
        r.form -= (1-smooth(26, 37, from_heel))*shell*.45*(1-smooth(.405, .425, f))
        r.tone *= 1-heel_cap*shell*.20*np.exp(-((f-.40)*H[col]/.35)**2)

        def bumper(away, crest, count, end):
            """Beaded contour lines, highest at the tip and falling towards the ground."""
            level = h/crest
            zone = (level < 1)*smooth(.5, 1.1, h)*(1-smooth(end-.25, end+.25, away))*shell
            phase = level*count
            cut = np.exp(-(((phase+.5) % 1-.5)*crest/count/.24)**2)
            r.fine -= zone*.32*cut
            r.tone *= 1-zone*.17*cut
            dots = np.cos(away*2*np.pi/1.7+np.pi*(np.floor(phase) % 2))
            r.fine += zone*.17*dots*(1-cut)
            r.tone *= 1-zone*.09*(dots < -.35)
            r.groove(np.where((h < crest+.5) & shell, away-end, 9), .45, .3, .18)

        bumper(from_toe, np.interp(from_toe, [0, 12, 22, 30, 38, 60], [10.2, 9.3, 7.7, 6.2, 5.3, 5.2]), 7, 40)
        bumper(from_heel, np.interp(from_heel, [0, 14, 28, 38, 60], [8.4, 7.7, 6.0, 5.2, 5.2]), 6, 38)
        # Upright grip along the ground between them, below a fine line.
        between = shell*smooth(41, 41.6, from_toe)*smooth(39, 39.6, from_heel)
        tooth = np.clip(1.7*np.cos(run*2*np.pi*round(last.girth/2.9)/last.girth), -1, 1)
        grip = between*smooth(.4, .9, h)*(1-smooth(4.3, 4.7, h))
        r.fine += grip*.30*tooth
        r.tone *= 1-grip*.14*(tooth < -.2)
        r.groove(np.where(between > .5, h-5.4, 9), .38, .22, .13)
        if self.marks:
            # Outlined letters moulded into both flanks behind the arch.
            for lateral in (True, False):
                centre = last.at(-46.4, lateral)*last.girth
                near = np.flatnonzero((np.abs(run-centre) < 32) & shell)
                read = np.column_stack((self.text(centre-run[near]), h[near]))
                mid = 11.6
                a = lettering(read, 'AIR', (0, mid), 5.4, .30, .44, 1.0)
                r.form[near] += .34*smooth(-.1, .2, .70-a)
                r.fine[near] -= .26*smooth(-.08, .1, .28-a)
                r.tone[near] *= 1-.18*np.exp(-((a-.82)/.16)**2)-.10*smooth(-.08, .1, .28-a)
                # The rule that leads into the word from the arch.
                ahead = (run[near]-centre)*(1 if lateral else -1)
                rule = np.exp(-((h[near]-mid+1.2)/.36)**2)*smooth(8.2, 8.9, ahead)*(1-smooth(22, 24.5, ahead))
                r.fine[near] -= .28*rule
                r.tone[near] *= 1-.16*rule
        self.add('wall', base, normal, r, (4, 71, 480, 34), wrap=True, size=(200, 13))

    def tread(self):
        last = self.last
        inset = 4.4
        plan, out = last.outline(np.linspace(0, 1, 6001))
        plan = plan-out*inset
        z0, z1 = plan[:, 1].min()+.05, plan[:, 1].max()-.05
        m = int((z1-z0)/self.step)
        zs = (z0+z1)/2-(z1-z0)/2*np.cos(np.linspace(0, np.pi, m))
        tip, heel = plan[:, 1].argmax(), 0
        lat, med = plan[heel:tip+1], plan[tip:]
        right = np.interp(zs, lat[:, 1], lat[:, 0])
        left = np.interp(zs, med[::-1, 1], med[::-1, 0])
        n = int(80/self.step)
        a = np.linspace(0, 1, n)
        x = right[:, None]+(left-right)[:, None]*a[None]
        zz = np.broadcast_to(zs[:, None], x.shape)
        base = np.stack((x, last.floor(zz)+.02, zz), 2)
        normal = np.zeros_like(base)
        normal[..., 1] = -1
        p = base.reshape(-1, 3)
        r = Relief(p, (.895, .891, .884))
        px, pz = p[:, 0], p[:, 2]
        edge = np.minimum(np.minimum(px-np.repeat(left, n), np.repeat(right, n)-px), np.minimum(pz-z0, z1-pz)*1.6)
        cut = np.zeros(len(p))
        free = np.ones(len(p))
        # Pivot rings under the ball of the foot and the heel.
        for (cx, cz), radius in (((2.4, 60), 27), ((1.4, -45), 19.5)):
            d = np.hypot(px-cx, pz-cz)
            inside = 1-smooth(radius-.3, radius+.3, d)
            ring = smooth(.10, .32, np.cos(d*2*np.pi/3.9))
            cut = np.maximum(cut, inside*ring*(d > 2.4))
            free *= 1-(1-smooth(radius+1, radius+1.6, d))
            cut = np.maximum(cut, np.exp(-((d-radius-.7)/.55)**2))
        diamond = np.minimum(np.abs(((px+pz)/6.2) % 1-.5), np.abs(((px-pz)/6.2) % 1-.5))*6.2
        cut = np.maximum(cut, free*(1-smooth(.35, .65, diamond)))
        cut *= smooth(1.4, 2.2, edge)
        r.fine -= .9*cut
        r.tone *= 1-.15*cut
        self.add('tread', base, normal, r, (4, 108, 192, 88), size=(48, 8))

    # ------------------------------------------------ laces

    def laces(self):
        def tree(*grids):
            verts, faces, start = [], [], 0
            for g in grids:
                g = g[::4, ::4]
                n, m = g.shape[:2]
                i, j = np.meshgrid(np.arange(n), np.arange(m-1), indexing='ij')
                k = (i+1) % n
                quads = np.stack((i*m+j, k*m+j, k*m+j+1, i*m+j+1), 2).reshape(-1, 4)+start
                verts += g.reshape(-1, 3).tolist()
                faces += quads.tolist()
                start += n*m
            return BVHTree.FromPolygons(verts, faces)
        under, over = tree(self.pad), tree(self.skin, self.pad)
        count, around = int(46/self.step/1.2), int(12.5/self.step/1.2)//2*2
        strands = [(0, 1, 0, True)]
        for row in range(ROWS-1):
            first = 1 if row % 2 else -1
            strands += [(row, first, row+1, False), (row, -first, row+1, False)]
        axis, along = np.array([0., .84, .54]), np.array([0., .54, -.84])
        for index, (row, sign, goal, bar) in enumerate(strands):
            (a, na), (b, nb) = self.eyelets[sign, row], self.eyelets[-sign, goal]
            if not bar:
                a = a-na*2.6
            w = np.linspace(0, 1, 400)
            line = a+(b-a)*w[:, None]
            span = np.linalg.norm(b-a)
            height = np.zeros(len(w))
            for i, q in enumerate(line):
                hit = (over if bar or w[i] > .46 else under).ray_cast(Vector(q+axis*30), Vector(-axis))
                height[i] = 30-hit[3] if hit[0] is not None else 0.
            # Pull a taut envelope over the contact points.
            reach = int(1.7/span*len(w))
            grown = np.array([height[max(0, i-reach):i+reach+1].max() for i in range(len(w))])
            kernel = np.exp(-(np.arange(-2*reach, 2*reach+1)/reach)**2)
            grown = np.convolve(np.pad(grown, 2*reach, mode='edge'), kernel/kernel.sum(), mode='valid')
            rise = np.maximum(grown, height)+.74
            if not bar and (index-1) % 2 == 1:
                rise = rise+(1.15 if row else .8)*np.exp(-((w-.5)/.19)**2)
            if not bar:
                # Clear the turned edge of the stay on the way to the far eyelet.
                rise = rise+.55*smooth(.56, .76, w)
            path = line+axis*rise[:, None]
            if bar:
                # The plate lies parallel to the leather in front of the throat, clear of
                # the turned edge that it rests on. The lace runs under it, up through
                # the slots and out over the crossbars.
                level, slope = np.array([0, .92, .39]), np.array([0, .39, -.92])
                plate = (a+b)/2+along*.5
                lift = 0.
                for x in np.linspace(-10.4, 10.4, 15):
                    for y in np.linspace(-3.2, 3.2, 9):
                        hit = over.ray_cast(Vector(plate+[x, 0, 0]+slope*y+level*20), Vector(-level))
                        if hit[0] is not None:
                            lift = max(lift, 20-hit[3])
                plate = plate+level*(lift-.55)
                x = np.abs(line[:, 0]-plate[0])
                goal = 1.45-1.95+2.75*smooth(6.3, 7.9, x)
                path += level*((goal-(path-plate)@level)*(1-smooth(11.4, 13.2, x)))[:, None]
                path -= slope*((path-plate)@slope*(1-smooth(10.4, 13.6, x)))[:, None]
            # Turn down into the eyelet, round its rim.
            def dive(end, n):
                return [end+n*.95, end+n*.2, end-n*1.2, end-n*3.0]
            keep = w*span
            body = path[(keep > (1.5 if bar else 0)) & (keep < span-1.5)]
            path = np.vstack([dive(a, na)[::-1] if bar else body[:0], body, dive(b, nb)])
            def resample(q, m):
                d = np.insert(np.cumsum(np.linalg.norm(np.diff(q, axis=0), axis=1)), 0, 0)
                return np.column_stack([np.interp(np.linspace(0, d[-1], m), d, q[:, k]) for k in range(3)]), d[-1]
            path, run = resample(path, 600)
            sigma = .75/run*600
            kernel = np.exp(-.5*(np.arange(-int(3*sigma), int(3*sigma)+1)/sigma)**2)
            pad = len(kernel)//2
            path = np.column_stack([np.convolve(np.pad(path[:, k], pad, mode='reflect', reflect_type='odd'), kernel/kernel.sum(), mode='valid')
                                    for k in range(3)])
            path, run = resample(path, count)
            w = np.linspace(0, 1, count)
            t = np.gradient(path, axis=0)
            t /= np.linalg.norm(t, axis=1)[:, None]
            across = along-(t@along)[:, None]*t
            across /= np.linalg.norm(across, axis=1)[:, None]
            facing = np.cross(across, t)
            facing *= np.sign(facing[count//2]@axis)
            sx, sy = even_section(around, 2.2, .66, .72, .80)
            near = np.minimum(1-w, w if bar else 1)*run
            slim = 2.25*(1-.46*(1-smooth(1.2, 4.6, near)))
            if bar:
                across_x = np.abs(path[:, 0]-plate[0])
                slim = slim*(1-.12*smooth(5, 6, across_x)*(1-smooth(9.5, 11, across_x)))
            plump = .66*(1+.25*(1-smooth(1.2, 4.6, near)))
            base = path[None]+across[None]*(sx[:, None]*slim[None])[..., None]+facing[None]*(sy[:, None]*plump[None])[..., None]
            normal = self.normals(base, True)
            normal *= np.sign((normal*(base-path[None])).sum(2).mean())
            r = Relief(base.reshape(-1, 3), (.940, .938, .938))
            length = np.tile(w*run, around)
            wide = np.repeat(sx*2.25, count)
            # Flat cotton braid: two bands of yarn meeting down the middle.
            yarn = np.cos((length+np.abs(wide)*.9)*2*np.pi/1.05)
            r.fine += .055*yarn-.06*np.exp(-(wide/.2)**2)
            r.tone *= 1-.05*(yarn < -.35)-.05*np.exp(-(wide/.22)**2)
            r.tone *= 1-.30*np.tile(1-smooth(.6, 3.2, np.minimum(1-w, w if bar else 1)*run), around)
            self.add(f'lace{index:02}', base, normal, r, (4+12.7*index, 199, 11.4, 43), wrap=True, size=(10, 18))
            if bar:
                self.tag(plate, np.array([1., 0, 0]), level)

    def tag(self, centre, right, facing):
        """The metal lace tag: a middle plate and two rails, open at both ends."""
        up = np.cross(facing, right)
        up *= np.sign(up[1])
        half, tall, corner, step = 10.4, 3.15, .8, min(self.step, .3)/2
        a = np.linspace(-half-.5, half+.5, int(2*half/step))
        b = np.linspace(-tall-.5, tall+.5, int(2*tall/step))
        q = np.stack(np.broadcast_arrays(a[:, None], b[None]), 2).astype(float).reshape(-1, 2)
        # Pull the margin back to the rounded outline, where it forms the sides.
        core = np.clip(q, [corner-half, corner-tall], [half-corner, tall-corner])
        off = q-core
        reach = np.linalg.norm(off, axis=1)
        flat = core+off*np.minimum(1, corner/np.maximum(reach, 1e-9))[:, None]
        base = centre+right*flat[:, :1]+up*flat[:, 1:]+facing*1.45
        normal = np.broadcast_to(facing, base.shape).copy()
        r = Relief(base, (.50, .47, .455))
        r.form -= .22*smooth(corner-.35, corner, reach)+2.3*smooth(corner+.02, corner+.2, reach)
        # The lace leaves through a slot at each end, over the crossbar.
        slot = np.minimum(np.abs(flat[:, 0])-7.2, 2.35-np.abs(flat[:, 1]))
        r.form -= 2.1*smooth(-.10, .10, slot)*(reach < corner+.02)
        r.tone *= 1-.4*smooth(-.1, .1, slot)
        inner = np.minimum(6.45-np.abs(flat[:, 0]), tall-.75-np.abs(flat[:, 1]))
        r.form -= .28*smooth(0, .3, inner)
        r.tone *= 1-.24*smooth(0, .3, inner)
        r.tone *= 1+.035*np.sin(flat[:, 1]*2*np.pi/.42)*(inner > .3)
        if self.marks:
            d = lettering(np.column_stack((self.text(flat[:, 0]), flat[:, 1])), 'AF-1', (0, 0), 2.6, .12, .34, 1.35)
            r.form += .26*smooth(-.08, .12, .30-d)
            r.tone *= 1+.62*smooth(-.06, .08, .28-d)
        shape = (len(a), len(b), 3)
        def lines(axis, marks):
            marks = sorted({sign*k for k in marks for sign in (1, -1)})
            return np.unique([int(np.abs(axis-k).argmin()) for k in marks])
        cut = (lines(a, (half+.5, half+.2, half, half-.2, half-.4, half-.8, 7.35, 7.05, 6.8, 6.4, 3.2, 0)),
               lines(b, (tall+.5, tall+.2, tall, tall-.2, tall-.4, 2.5, 2.2, 1.1, 0)))
        self.add('tag', base.reshape(shape), normal.reshape(shape), r, (344, 143, 84, 27), size=cut)


# ---------------------------------------------------------------- Blender

def make(name, part, key, side):
    """Weld the grid along its length, with the atlas stored on corners."""
    p = part[key]
    n, m = p.shape[:2]
    cols = n if part['wrap'] else n-1
    i, j = np.meshgrid(np.arange(cols), np.arange(m-1), indexing='ij')
    k = (i+1) % n
    quads = np.stack((i*m+j, k*m+j, k*m+j+1, i*m+j+1), 2).reshape(-1, 4)
    us, vs = part['u'], part['v']
    uv = np.stack((np.stack((us[i], us[i+1], us[i+1], us[i]), 2), np.stack((vs[j], vs[j], vs[j+1], vs[j+1]), 2)), 3).reshape(-1, 4, 2)
    pts = p.reshape(-1, 3).copy()
    pts[:, 0] = side*(61+.065*(pts[:, 2]+28)+pts[:, 0])
    # Keep the winding outwards on both feet, and every chart right-handed.
    if part['flip'] != (side < 0):
        quads, uv = quads[:, ::-1], uv[:, ::-1]
    if side < 0:
        uv = uv.copy()
        lo, hi = us.min(), us.max()
        uv[..., 0] = lo+hi-uv[..., 0]
    if part['flip']:
        lo, hi = vs.min(), vs.max()
        uv = uv.copy()
        uv[..., 1] = lo+hi-uv[..., 1]
    uv[..., 1] += 0 if side > 0 else .5
    mesh = bpy.data.meshes.new(name)
    mesh.vertices.add(len(pts))
    mesh.vertices.foreach_set('co', pts.astype('f').ravel())
    mesh.loops.add(quads.size)
    mesh.loops.foreach_set('vertex_index', quads.astype('i').ravel())
    mesh.polygons.add(len(quads))
    mesh.polygons.foreach_set('loop_start', np.arange(0, quads.size, 4, dtype='i'))
    mesh.update(calc_edges=True)
    mesh.uv_layers.new(name='Atlas').data.foreach_set('uv', uv.astype('f').ravel())
    mesh.shade_smooth()
    if key == 'fine':
        layer = mesh.color_attributes.new('Albedo', 'FLOAT_COLOR', 'POINT')
        rgba = np.ones((len(pts), 4), 'f')
        rgba[:, :3] = part['color'].reshape(-1, 3)
        layer.data.foreach_set('color', rgba.ravel())
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    return obj


def stations(p, count, wrap):
    """Pick grid lines along the first axis, closer together where the surface turns."""
    if wrap:
        p = np.concatenate([p, p[:1]])
    d = np.diff(p, axis=0)
    step = np.linalg.norm(d, axis=2)
    t = d/np.maximum(step, 1e-9)[..., None]
    turn = np.arccos(np.clip((t[1:]*t[:-1]).sum(2), -1, 1)).mean(1)
    turn = np.concatenate([turn[:1], turn, turn[-1:]])
    turn = np.minimum(turn, np.percentile(turn, 97))
    width = max(3, len(turn)//count)
    turn = np.convolve(np.pad(turn, width, mode='edge'), np.ones(2*width+1)/(2*width+1), mode='valid')
    step = step.mean(1)
    density = step/step.sum()+1.1*(turn[1:]+turn[:-1])/max((turn[1:]+turn[:-1]).sum(), 1e-9)
    run = np.insert(np.cumsum(density), 0, 0)
    lines = count+1 if wrap else count
    pick = np.unique(np.round(np.interp(np.linspace(0, run[-1], lines), run, np.arange(len(run)))).astype(int))
    return pick[:-1] if wrap else pick


def surface_material():
    mat = bpy.data.materials.new('Court')
    mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    nodes.clear()
    attr = nodes.new('ShaderNodeVertexColor')
    attr.layer_name = 'Albedo'
    emit = nodes.new('ShaderNodeEmission')
    bsdf = nodes.new('ShaderNodeBsdfPrincipled')
    bsdf.inputs['Roughness'].default_value = .52
    gamma = nodes.new('ShaderNodeGamma')
    gamma.inputs[1].default_value = 2.2
    out = nodes.new('ShaderNodeOutputMaterial')
    links.new(attr.outputs[0], emit.inputs[0])
    links.new(attr.outputs[0], gamma.inputs[0])
    links.new(gamma.outputs[0], bsdf.inputs['Base Color'])
    links.new(bsdf.outputs[0], out.inputs[0])
    return mat, emit, bsdf, out


def engine(samples):
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'
    scene.cycles.device = 'CPU'
    scene.cycles.samples = samples
    scene.cycles.use_denoising = False
    scene.cycles.use_adaptive_sampling = False
    return scene


def look_at(cam, target):
    cam.rotation_euler = (Vector(target)-cam.location).to_track_quat('-Z', 'Y').to_euler()


def preview(objects, folder, size=1100, views=None):
    """Match the three product angles, then look closer."""
    folder.mkdir(parents=True, exist_ok=True)
    scene = engine(40)
    scene.cycles.use_denoising = True
    scene.render.resolution_x, scene.render.resolution_y = size, int(size*.86)
    scene.view_settings.view_transform = 'Standard'
    if scene.world is None:
        scene.world = bpy.data.worlds.new('Studio')
    scene.world.use_nodes = True
    scene.world.node_tree.nodes['Background'].inputs[0].default_value = (1, 1, 1, 1)
    scene.world.node_tree.nodes['Background'].inputs[1].default_value = .55
    lamps = []
    for loc, power, width in [((-260, 420, 260), 1.05e6, 260), ((330, 260, -240), 4.2e5, 300)]:
        light = bpy.data.lights.new('Softbox', 'AREA')
        light.energy, light.size = power, width
        lamp = bpy.data.objects.new('Softbox', light)
        lamp.location = loc
        bpy.context.collection.objects.link(lamp)
        look_at(lamp, (0, 40, 20))
        lamps.append(lamp)
    cam = bpy.data.objects.new('Camera', bpy.data.cameras.new('Camera'))
    cam.data.clip_end = 5000
    bpy.context.collection.objects.link(cam)
    scene.camera = cam
    shots = {'back': ((0, 90, -720), (0, 42, 0), 95), 'three-quarter': ((560, 210, 470), (20, 34, 15), 88),
             'top': ((0, 800, 24), (0, 30, 18), 100), 'side': ((760, 60, 18), (60, 45, 18), 105),
             'toe': ((190, 210, 330), (62, 42, 62), 105), 'laces': ((120, 330, 190), (62, 66, 30), 130),
             'heel': ((120, 130, -330), (62, 56, -50), 120), 'sole': ((60, -620, 60), (62, 0, 18), 95)}
    for name in views or shots:
        eye, target, lens = shots[name]
        cam.location = eye
        cam.data.lens = lens
        if name in ('top', 'sole'):
            direction = Vector(target)-Vector(eye)
            z = -direction.normalized()
            x = Vector((1, 0, 0))
            y = z.cross(x)
            cam.rotation_euler = Matrix((x, y, z)).transposed().to_euler()
        else:
            # The scene is y up, unlike Blender's own tracking.
            z = (Vector(eye)-Vector(target)).normalized()
            x = Vector((0, 1, 0)).cross(z).normalized()
            y = z.cross(x)
            cam.rotation_euler = Matrix((x, y, z)).transposed().to_euler()
        scene.render.filepath = str((folder/f'{name}.png').resolve())
        bpy.ops.render.render(write_still=True)
    for lamp in lamps:
        bpy.data.objects.remove(lamp)


def build(draft, marks, sides=(1, -1)):
    """The displaced shoes, part by part."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    nodes = surface_material()
    parts = []
    for side in sides:
        shoe = Shoe(side, .5 if draft else .22, marks)
        foot = 'Left' if side > 0 else 'Right'
        for part in shoe.parts:
            fine = make(f'{foot} {part["name"]}', part, 'fine', side)
            fine.data.materials.append(nodes[0])
            parts.append((part, side, fine))
        print(foot, sum(len(f.data.polygons) for _, s, f in parts if s == side), 'quads', flush=True)
    return parts, nodes


def runtime(parts):
    """Low resolution copies on a subset of the same grid lines, so the charts match exactly."""
    low, rim = [], {}
    for part, side, _ in parts:
        grid, name = part['plain'], part['name']
        foot = 'Left' if side > 0 else 'Right'
        if name == 'tag':
            # Hard edges: follow the plate, its bevel and both slots exactly.
            grid = part['form']
            cols, rows = part['size']
        else:
            cols = rim[side][0] if name == 'lining' else stations(grid, part['size'][0], part['wrap'])
            rows = stations(grid.transpose(1, 0, 2), part['size'][1], False)
        us = part['u'][np.append(cols, len(grid))] if part['wrap'] else part['u'][cols]
        grid = grid[cols][:, rows].copy()
        if name == 'upper':
            rim[side] = cols, grid[:, -1]
        elif name == 'lining':
            # Sew the lining to the simplified edge of the upper.
            fade = np.linspace(1, 0, len(rows))[None, :, None]**2
            grid += (rim[side][1]-grid[:, 0])[:, None]*fade
        obj = make(f'{foot} {name} runtime', dict(part, plain=grid, u=us, v=part['v'][rows]), 'plain', side)
        low.append((name, side, obj))
    return low


def join(objects, name):
    """One evaluated copy for the bake, so the renderer syncs a single mesh."""
    copies = [o.copy() for o in objects]
    for c in copies:
        c.data = c.data.copy()
        bpy.context.collection.objects.link(c)
    bpy.ops.object.select_all(action='DESELECT')
    for c in copies:
        c.select_set(True)
    bpy.context.view_layer.objects.active = copies[0]
    bpy.ops.object.join()
    copies[0].name = name
    return copies[0]


def bake_maps(parts, low, nodes, output, samples):
    """Everything lives in one parametric atlas, so the detailed shoes bake straight
    to it. Tangent normals are then solved against the reduced shading frame."""
    mat, emit, bsdf, out = nodes
    tree = mat.node_tree
    scene = engine(1)
    scene.render.bake.margin = 14
    scene.render.bake.use_selected_to_active = False
    if scene.world is None:
        scene.world = bpy.data.worlds.new('Studio')
    scene.world.light_settings.distance = 11
    size = ATLAS

    def bake(obj, kind, count=1, **options):
        for other in bpy.context.scene.objects:
            other.hide_render = other != obj
            other.select_set(other == obj)
        bpy.context.view_layer.objects.active = obj
        image = bpy.data.images.new(kind, size, size, float_buffer=True, is_data=True)
        image.generated_color = (0, 0, 0, 0)
        node = tree.nodes.new('ShaderNodeTexImage')
        node.image = image
        tree.nodes.active = node
        scene.cycles.samples = count
        bpy.ops.object.bake(type=kind, **options)
        px = np.empty(size*size*4, 'f')
        image.pixels.foreach_get(px)
        tree.nodes.remove(node)
        bpy.data.images.remove(image)
        print('Baked', kind, obj.name, flush=True)
        return px.reshape(size, size, 4)[::-1, :, :3]

    fine = join([o for _, _, o in parts], 'Detailed shoes')
    tree.links.new(emit.outputs[0], out.inputs[0])
    albedo = bake(fine, 'EMIT', 4)
    tree.links.new(bsdf.outputs[0], out.inputs[0])
    normal = bake(fine, 'NORMAL', 4, normal_space='OBJECT')*2-1
    ao = bake(fine, 'AO', samples)[..., 0]
    bpy.data.objects.remove(fine)

    for _, _, obj in low:
        obj.data.materials.clear()
        obj.data.materials.append(mat)
    base = join([o for _, _, o in low], 'Runtime shoes')
    frame = bake(base, 'NORMAL', 1, normal_space='OBJECT')*2-1
    tangent = tree.nodes.new('ShaderNodeTangent')
    tangent.direction_type = 'UV_MAP'
    tangent.uv_map = 'Atlas'
    shift = tree.nodes.new('ShaderNodeVectorMath')
    shift.operation = 'MULTIPLY_ADD'
    shift.inputs[1].default_value = shift.inputs[2].default_value = (.5, .5, .5)
    tree.links.new(tangent.outputs[0], shift.inputs[0])
    tree.links.new(shift.outputs[0], emit.inputs[0])
    tree.links.new(emit.outputs[0], out.inputs[0])
    along = bake(base, 'EMIT')*2-1
    bpy.data.objects.remove(base)

    covered = albedo.max(2) > .02
    def unit(v):
        return v/np.maximum(np.linalg.norm(v, axis=2, keepdims=True), 1e-6)
    n = unit(frame)
    t = unit(along-n*(along*n).sum(2, keepdims=True))
    b = np.cross(n, t)
    local = np.stack([(normal*axis).sum(2) for axis in (t, b, n)], 2)
    # A fold in the reduced mesh may turn away from the detailed surface.
    local[..., 2] = np.maximum(local[..., 2], .25)
    local = unit(local)
    solid = covered & (np.linalg.norm(frame, axis=2) > .5)
    local[~solid] = (0, 0, 1)
    half = local.reshape(size//2, 2, size//2, 2, 3).mean((1, 3))
    save(output/'court-shoes-normal.png', unit(half)*.5+.5)

    # Average the sampling noise. The crisp creases are already in the albedo.
    for axis in (0, 1):
        ao = (np.roll(ao, 2, axis)+4*np.roll(ao, 1, axis)+6*ao+4*np.roll(ao, -1, axis)+np.roll(ao, -2, axis))/16
    shade = 1-.58*(1-np.clip(ao, 0, 1))**1.15
    color = albedo*shade[..., None]
    # Contact shadows on white leather lean very slightly cool.
    color[..., 2] *= 1+.012*(1-shade)
    color[~covered] = (.87, .87, .87)
    save(output/'court-shoes.jpg', color)


def save(path, rgb):
    h, w = rgb.shape[:2]
    image = bpy.data.images.new(path.stem, w, h, alpha=False, is_data=path.suffix == '.png')
    rgba = np.ones((h, w, 4), 'f')
    rgba[..., :3] = np.clip(rgb, 0, 1)[::-1]
    image.pixels.foreach_set(rgba.ravel())
    image.file_format = 'PNG' if path.suffix == '.png' else 'JPEG'
    image.filepath_raw = str(path.resolve())
    image.save(quality=93)
    bpy.data.images.remove(image)


def bind(low, resources, path):
    """Solve the bind pose from the standing pose, as for the other trainers."""
    pattern = plistlib.loads((Path(__file__).resolve().parents[1]/'Resources/Clothing/mary-janes.mesh').read_bytes())
    matrices = bind_palette(resources, pattern['bones'])
    vertices, joints, weights, streams, start = [], [], [], {}, 0
    for key, side, obj in low:
        mesh = obj.data
        count = len(mesh.vertices)
        q = np.empty(count*3, 'f')
        mesh.vertices.foreach_get('co', q)
        q = q.reshape(-1, 3).astype(float)
        facing = np.empty(count*3, 'f')
        mesh.vertex_normals.foreach_get('vector', facing)
        facing = facing.reshape(-1, 3).astype(float)
        mesh.calc_loop_triangles()
        corners = np.empty(len(mesh.loop_triangles)*3, 'i')
        mesh.loop_triangles.foreach_get('loops', corners)
        faces = np.empty(len(mesh.loops), 'i')
        mesh.loops.foreach_get('vertex_index', faces)
        uv = np.empty(len(mesh.loops)*2, 'f')
        mesh.uv_layers.active.data.foreach_get('uv', uv)
        faces, uv = faces[corners], uv.reshape(-1, 2)[corners]
        uv[:, 1] = 1-uv[:, 1]
        # The sole stays firm and flexes at the toe. The low collar stays with the
        # foot and only gives a little, while the free end of the tongue follows the shin.
        x, y, z = q.T
        toe = .32*smooth(35, 94, z)
        shin = smooth(54, 88, y)*np.interp(z, [-62, -45, -20, -8, 2, 14], [.30, .35, .45, .62, .62, 0])
        w = np.stack([1-toe-shin, toe, shin, np.zeros(count)], 1)
        j = np.zeros((count, 4), '<u2')
        prefix = 'Left' if side > 0 else 'Right'
        j[:, :3] = [pattern['bones'].index(prefix+n) for n in ('Foot', 'ToeBase', 'Leg')]
        skin = np.einsum('ij,ijab->iab', w, matrices[j])
        rest = np.linalg.solve(skin[:, :3, :3], (q-skin[:, :3, 3])[..., None])[..., 0]
        facing = np.einsum('iba,ib->ia', skin[:, :3, :3], facing)
        facing /= np.linalg.norm(facing, axis=1, keepdims=True)
        chart, indices = np.unique(np.column_stack((faces, uv)), axis=0, return_inverse=True)
        use = chart[:, 0].astype(int)
        if (x*side).min() < 0 or not np.isfinite(rest).all() or w.min() < 0:
            raise ValueError('Invalid foot binding in '+obj.name)
        vertices.append(np.column_stack((rest[use]/1000, facing[use], chart[:, 1:])))
        joints.append(j[use])
        weights.append(w[use])
        streams.setdefault('laceTag' if key == 'tag' else 'court', []).append(indices.ravel()+start)
        start += len(use)
        print(f'{obj.name:24}', len(faces)//3, 'triangles, lowest', round(float(y.min()), 3))
    pattern.update(vertices=np.vstack(vertices).astype('<f4').tobytes(), joints=np.vstack(joints).tobytes(),
                   weights=np.vstack(weights).astype('<f4').tobytes(),
                   parts=[dict(finish=k, indices=np.concatenate(v).astype('<u4').tobytes()) for k, v in streams.items()])
    path.write_bytes(plistlib.dumps(pattern, fmt=plistlib.FMT_BINARY))
    print('Court shoes', start, 'vertices', sum(len(np.concatenate(v))//3 for v in streams.values()), 'triangles')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('resources', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--project', type=Path)
    parser.add_argument('--preview', type=Path)
    parser.add_argument('--views', nargs='*')
    parser.add_argument('--draft', action='store_true')
    parser.add_argument('--left', action='store_true', help='model one shoe only, for close-ups')
    parser.add_argument('--plain', action='store_true')
    args = parser.parse_args()
    parts, nodes = build(args.draft, not args.plain, (1,) if args.left else (1, -1))
    if args.preview:
        preview([o for _, _, o in parts], args.preview, views=args.views)
    if args.left:
        return
    args.output.mkdir(parents=True, exist_ok=True)
    low = runtime(parts)
    bind(low, args.resources, args.output/'court-shoes.mesh')
    bake_maps(parts, low, nodes, args.output, 16 if args.draft else 56)
    if args.project:
        for _, _, obj in low:
            obj.hide_set(True)
        bpy.ops.wm.save_as_mainfile(filepath=str(args.project.resolve()), compress=True)


if __name__ == '__main__':
    main()
