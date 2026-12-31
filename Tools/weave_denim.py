"""Weave the washed denim atlas of the straight jeans.

    python Tools/weave_denim.py Resources/Clothing [--seat seat.f4]

Runs in Blender 4.5 Python (bpy and NumPy). Everything is drawn from the pattern, no
photograph is read: a steep right-hand twill, fine pale yarns, the fades of a long wear,
soft creases, and each sewn edge with its rope stitches, worn rim, rungs and relief. Lengths
are millimetres on the cloth, measured on jeans.mesh, so a stitch has the same size at the
waist and at the hem. Fades and creases are placed by where the cloth lies on the body.
Writes denim.jpg and denim-normal.png. With the posed seat from bake_hips.py it also
writes denim-seat.jpg, the same cloth after it slid over the chair.
"""
import argparse
from pathlib import Path
import plistlib

import bpy
import numpy as np

N = 4096
HALF = N//2


def ease(a, b, x):
    t = np.clip((x-a)/(b-a), 0, 1)
    return t*t*(3-2*t)


def bump(x):
    return np.exp(-x*x)


class Chart:
    """Millimetre coordinates for every texel of one leg (0 left, 1 right)."""

    def __init__(self, root):
        with (root/'jeans.mesh').open('rb') as f:
            src = plistlib.load(f)
        vert = np.frombuffer(src['vertices'], '<f4').reshape(-1, 8)
        ids = np.unique(np.frombuffer(next(p['indices'] for p in src['parts'] if p['finish'] == 'denim'), '<u4'))
        self.points = vert[:, :3].astype(float)*1000
        uv = vert[:, 6:]
        self.h = np.rint(750-635*uv[:, 1]).astype(int)
        self.side = (uv[:, 0] < .5).astype(int)
        self.col = np.rint(((uv[:, 0]*1024) % 512-.5)*64/511).astype(int)
        self.grid = {}
        for i in ids:
            self.grid.setdefault((self.side[i], self.h[i], self.col[i]), i)
        rows = [h for h in range(115, 751) if all((0, h, c) in self.grid for c in range(33 if h > 615 else 64))
                and h not in (742,)]
        self.rows = np.array(rows)
        p = np.zeros((len(rows), 65, 3))
        for r, h in enumerate(rows):
            for c in range(65):
                p[r, c] = self.points[self.grid[(0, h, c % 64 if h <= 615 else min(c, 64-c))]]
        self.place = p
        step = np.linalg.norm(np.diff(p, axis=1), axis=2)
        self.arc = np.concatenate([np.zeros((len(rows), 1)), np.cumsum(step, 1)], 1)
        down = np.linalg.norm(np.diff(p, axis=0), axis=2)
        drop = np.concatenate([np.zeros((1, 65)), np.cumsum(down, 0)])
        belt = rows.index(729)
        self.drop = drop[belt]-drop          # millimetres below the seam of the waistband

    def body(self, k=8):
        """Where every k-th texel lies: outwards from the middle, height and depth in mm."""
        r = np.interp(750-635*(np.arange(N//k)+.5)/(N//k), self.rows, np.arange(len(self.rows)))
        c = np.clip(((np.arange(HALF//k)+.5)*k/4-.5)*64/511, 0, 64)
        r0, c0 = np.minimum(r.astype(int), len(self.rows)-2), np.minimum(c.astype(int), 63)
        fr, fc = (r-r0)[:, None, None], (c-c0)[None, :, None]
        a = self.place
        p = ((a[r0][:, c0]*(1-fc)+a[r0][:, c0+1]*fc)*(1-fr)+(a[r0+1][:, c0]*(1-fc)+a[r0+1][:, c0+1]*fc)*fr)
        return p[..., 0], p[..., 1], np.broadcast_to(c, p.shape[:2])

    def texels(self):
        x = (np.arange(HALF, dtype='f4')+.5)/4
        c = np.clip((x-.5)*64/511, 0, 64)
        h = 750-635*(np.arange(N, dtype='f4')+.5)/N
        r = np.clip(np.interp(h, self.rows, np.arange(len(self.rows))), 0, len(self.rows)-1.001)
        r0, c0 = r.astype(int), np.minimum(c.astype(int), 63)
        fr, fc = (r-r0)[:, None], (c-c0)[None]

        def sample(a):
            top = a[r0][:, c0]*(1-fc)+a[r0][:, c0+1]*fc
            low = a[r0+1][:, c0]*(1-fc)+a[r0+1][:, c0+1]*fc
            return (top*(1-fr)+low*fr).astype('f4')
        s = sample(self.arc)
        at = {k: np.interp(r, np.arange(len(self.rows)), self.arc[:, k])[:, None].astype('f4') for k in (16, 32, 48, 64)}
        return h[:, None].astype('f4'), c[None].astype('f4'), s, at, sample(self.drop)


class Noise:
    def __init__(self, seed):
        self.rng = np.random.default_rng(seed)

    def field(self, sx, sy, shape=(N, HALF)):
        """Unit noise with a correlation length in texels. Wraps around the leg."""
        ny, nx = shape
        fy = np.fft.fftfreq(ny)[:, None]
        fx = np.fft.rfftfreq(nx)[None]
        keep_x, keep_y = min(nx//2+1, int(nx/sx)+4), min(ny//2, int(ny/sy)+4)
        spec = np.zeros((ny, nx//2+1), 'c8')
        for part in (slice(0, keep_y), slice(ny-keep_y, ny)):
            g = np.exp(-2*((fx[:, :keep_x]*sx)**2+(fy[part]*sy)**2))
            spec[part, :keep_x] = g*(self.rng.normal(size=g.shape)+1j*self.rng.normal(size=g.shape))
        a = np.fft.irfft2(spec, s=shape).astype('f4')
        return a/a.std()

    def line(self, n, scale):
        x = self.rng.normal(size=n)
        f = np.fft.rfftfreq(n)
        a = np.fft.irfft(np.fft.rfft(x)*np.exp(-2*(f*scale)**2), n)
        return (a/a.std()).astype('f4')


class Bolt:
    """Cloth before it is cut. Every leg panel keeps the warp parallel to the side seam."""
    SCALE = 6.4

    def __init__(self, noise, u, v):
        self.noise = noise
        self.shape = (4480, 2688)
        self.x = np.clip((u+205)*self.SCALE, 0, self.shape[1]-1.01).astype('f4')
        self.y = np.clip((v+35)*self.SCALE, 0, self.shape[0]-1.01).astype('f4')

    def field(self, sx, sy):
        """Noise with a correlation length in millimetres across and along the warp."""
        a = self.noise.field(sx*self.SCALE, sy*self.SCALE, self.shape)
        x0, y0 = self.x.astype(np.int32), self.y.astype(np.int32)
        fx, fy = self.x-x0, self.y-y0
        i = y0*self.shape[1]+x0
        a = a.ravel()
        return (a[i]*(1-fx)+a[i+1]*fx)*(1-fy)+(a[i+self.shape[1]]*(1-fx)+a[i+self.shape[1]+1]*fx)*fy


class Cloth:
    """One leg: wash (0 raw indigo, 1 white weft), relief in mm, shade and thread."""

    def __init__(self, shape):
        self.wash = np.zeros(shape, 'f4')
        self.relief = np.zeros(shape, 'f4')
        self.shade = np.ones(shape, 'f4')
        self.thread = np.zeros(shape, 'f4')      # coverage
        self.gold = np.zeros(shape, 'f4')        # new thread is yellow, worn thread is brown
        self.tone = np.zeros(shape, 'f4')        # light and dark side of a thread
        self.metal = np.zeros(shape, 'f4')
        self.leather = np.zeros(shape, 'f4')
        self.red = np.zeros(shape, 'f4')
        self.white = np.zeros(shape, 'f4')

    def edge(self, d, box, lift=.45, wear=.40, dark=.34, mask=1., rim=1.0):
        """The folded edge of a laid-on piece. d grows into the piece. Its rim is rubbed
        almost white and the cloth just outside keeps its dye."""
        self.relief[box] += lift*ease(-.35, .55, d)*mask*ease(12, 5, d)
        self.wash[box] += (wear*ease(-.25, .25, d)*ease(rim+.75, rim-.35, d)-.16*bump((d+1.6)/1.5)*(d < 0))*mask
        self.shade[box] *= 1-dark*np.where(d < 0, np.exp(np.minimum(d, 0)/.85), 0)*mask

    def stitch(self, d, s, box, mask=1., pitch=2.15, width=.60, weight=1., gold=.45):
        """A row of rope stitches along d = 0 with s running along the seam."""
        run = (s/pitch) % 1
        # Each stitch is a short lens lying slightly across the row, almost touching the next.
        lean = d-(run-.5)*.20
        half = width*.5*np.sqrt(np.maximum(.10, 1-(2*run-1)**4))
        across = np.abs(lean)/half
        body = np.sqrt(np.maximum(0, 1-across**2))
        cover = ease(1.14, .82, across)*mask*weight*(1-.72*bump(np.minimum(run, 1-run)/.045))
        better = cover > self.thread[box]
        self.thread[box] = np.maximum(self.thread[box], cover)
        ply = np.sin((s/pitch*2.0+lean/width*1.2)*2*np.pi)
        self.tone[box] = np.where(better, (body-.70)*.85-.55*lean/width+.13*ply, self.tone[box])
        self.gold[box] = np.where(better, gold, self.gold[box])
        self.relief[box] += (-.20*bump(d/.95)+.34*body*cover)*mask*weight
        self.shade[box] *= 1-.30*bump((np.abs(d)-width*.62)/.34)*mask*weight*(1-cover)

    def rungs(self, d, wave, box, lo, hi, mask=1., wash=.21, depth=.16):
        """Between two rows the layers shrink into ridges: worn crowns, dark hollows."""
        inside = ease(lo-.5, lo+.35, d)*ease(hi+.9, hi-.25, d)
        over = np.exp(-np.maximum(d-hi, 0)/1.5)*(d > hi)*.55
        level = np.tanh(1.25*wave)
        self.wash[box] += wash*level*(inside+over)*mask
        self.relief[box] += depth*level*(inside+over)*mask

    def bartack(self, d, s, length, box, mask=1., wide=1.15, gold=.95):
        """Satin stitch: threads side by side across the bar."""
        inside = ease(length/2+.25, length/2-.15, np.abs(s))*ease(wide*.5+.22, wide*.5-.10, np.abs(d))*mask
        zig = np.sin(s*2*np.pi/.46+d*1.6)
        self.thread[box] = np.maximum(self.thread[box], inside)
        self.tone[box] = np.where(inside > .1, .20*zig+.16*(1-(2*d/wide)**2)-.10, self.tone[box])
        self.gold[box] = np.where(inside > .1, gold, self.gold[box])
        self.relief[box] += inside*(.34+.08*zig)
        self.shade[box] *= 1-.32*bump((np.abs(d)-wide*.5-.35)/.4)*ease(length/2+.6, length/2, np.abs(s))*(1-inside)*mask

    def rivet(self, x, y, box, radius=2.7):
        r = np.hypot(x, y)
        disc = ease(radius+.18, radius-.18, r)
        self.metal[box] = np.maximum(self.metal[box], disc)
        light = (-x-1.2*y)/radius
        self.tone[box] = np.where(disc > .1, .30*light*bump((r-radius*.80)/(radius*.22))-.42*bump((r-radius*.56)/(radius*.10))
                                  - .34*bump((r-radius*.30)/(radius*.09))+.34*light*bump(r/(radius*.24))+.06, self.tone[box])
        self.relief[box] += disc*(.35+.30*bump(r/(radius*.34)))
        self.shade[box] *= 1-.44*bump((r-radius-.4)/.65)*(1-disc)


def polyline(x, y, pts, closed=False):
    """Distance to a polyline, positive on its left, and the length along it."""
    pts = np.asarray(pts, 'f4')
    if closed:
        pts = np.concatenate([pts, pts[:1]])
    best = np.full(x.shape, 1e6, 'f4')
    run = np.zeros(x.shape, 'f4')
    sign = np.ones(x.shape, 'f4')
    total = 0.
    for a, b in zip(pts, pts[1:]):
        v = b-a
        L = float(np.hypot(*v))
        px, py = x-a[0], y-a[1]
        t = np.clip((px*v[0]+py*v[1])/(L*L), 0, 1)
        d = np.hypot(px-v[0]*t, py-v[1]*t)
        hit = d < best
        best = np.where(hit, d, best)
        run = np.where(hit, total+t*L, run)
        if not closed:
            sign = np.where(hit, np.where(v[0]*py-v[1]*px < 0, -1, 1), sign)
        total += L
    if closed:
        inside = np.zeros(x.shape, bool)
        for a, b in zip(pts, pts[1:]):
            cross = (a[1] > y) != (b[1] > y)
            inside ^= cross & (x < (b[0]-a[0])*(y-a[1])/(b[1]-a[1]+1e-9)+a[0])
        sign = np.where(inside, 1, -1)
    return best*sign, run


def spline(pts, steps=9):
    """A smooth curve through the points."""
    p = np.asarray(pts, float)
    p = np.concatenate([[2*p[0]-p[1]], p, [2*p[-1]-p[-2]]])
    out = []
    for a, b, c, d in zip(p, p[1:], p[2:], p[3:]):
        for t in np.linspace(0, 1, steps, endpoint=False):
            out.append(.5*(2*b+(c-a)*t+(2*a-5*b+4*c-d)*t*t+(3*b-a-3*c+d)*t**3))
    return np.array(out+[p[-2]])


def rounded(pts, radius, steps=7):
    pts = np.asarray(pts, float)
    out = []
    for i in range(len(pts)):
        a, p, b = pts[i-1], pts[i], pts[(i+1) % len(pts)]
        u, v = (a-p)/np.linalg.norm(a-p), (b-p)/np.linalg.norm(b-p)
        for t in np.linspace(0, 1, steps):
            out.append((p+u*radius)*(1-t)**2+2*p*t*(1-t)+(p+v*radius)*t*t)
    return np.array(out)


def row(h):
    return int(np.clip(round((750-h)/635*N), 0, N))


def scratches(noise, shape, scale, count, lean, seed_len, width, box=(0, 1)):
    """Fine pale cracks along the warp, drawn as short wandering strokes that taper at both ends."""
    rng = noise.rng
    ny, nx = shape
    canvas = np.zeros(ny*nx, 'f4')
    steps = 150
    length = np.exp(rng.normal(np.log(seed_len), .55, count))*scale
    step = (length/steps)[:, None]
    # Strokes gather in patches, as the cloth creases where it was squeezed.
    x0 = rng.uniform(0, nx, count)
    y0 = rng.uniform(box[0]*ny, box[1]*ny, count)
    angle = rng.normal(lean, .24, count)[:, None]+np.cumsum(rng.normal(0, .022, (count, steps)), 1)
    x = x0[:, None]+np.cumsum(np.sin(angle)*step, 1)
    y = y0[:, None]+np.cumsum(np.cos(angle)*step, 1)
    t = np.linspace(-1, 1, steps)[None]
    ink = (1-t*t)*(rng.beta(1.3, 2.4, count)[:, None])*(.75+.25*np.sin(t*9+rng.uniform(0, 6, count)[:, None]))
    w = width*scale*rng.uniform(.6, 1.35, count)[:, None]
    reach = int(np.ceil(width*scale*2.4))
    for off in range(-reach, reach+1):
        xi = np.floor(x).astype(np.int64)+off
        fall = np.exp(-((xi+.5-x)/w)**2)*ink
        ok = (xi >= 0) & (xi < nx) & (y >= 0) & (y < ny)
        np.maximum.at(canvas, (y[ok].astype(np.int64)*nx+xi[ok]), fall[ok].astype('f4'))
    return canvas.reshape(ny, nx)


GLYPHS = {   # strokes on a 4 x 6 grid, y down
    'A': ['0,6 2,0 4,6', '.8,4 3.2,4'], 'C': ['4,1 3,0 1,0 0,1 0,5 1,6 3,6 4,5'], 'D': ['0,0 0,6 2.6,6 4,4.6 4,1.4 2.6,0 0,0'],
    'E': ['4,0 0,0 0,6 4,6', '0,3 3,3'], 'F': ['4,0 0,0 0,6', '0,3 3,3'], 'G': ['4,1 3,0 1,0 0,1 0,5 1,6 3,6 4,5 4,3 2.5,3'],
    'H': ['0,0 0,6', '4,0 4,6', '0,3 4,3'], 'I': ['2,0 2,6'], 'K': ['0,0 0,6', '4,0 0,3.4', '1.4,2.4 4,6'], 'L': ['0,0 0,6 4,6'],
    'M': ['0,6 0,0 2,3.4 4,0 4,6'], 'N': ['0,6 0,0 4,6 4,0'], 'O': ['1,0 3,0 4,1 4,5 3,6 1,6 0,5 0,1 1,0'],
    'P': ['0,6 0,0 3,0 4,1 4,2.4 3,3.4 0,3.4'], 'Q': ['1,0 3,0 4,1 4,5 3,6 1,6 0,5 0,1 1,0', '2.4,4.2 4.2,6.4'],
    'R': ['0,6 0,0 3,0 4,1 4,2.2 3,3.2 0,3.2', '2,3.2 4,6'], 'S': ['4,1 3,0 1,0 0,1 0,2 1,3 3,3 4,4 4,5 3,6 1,6 0,5'],
    '0': ['1,0 3,0 4,1 4,5 3,6 1,6 0,5 0,1 1,0'], '1': ['1,1 2,0 2,6'], '2': ['0,1 1,0 3,0 4,1 4,2.4 0,6 4,6'],
    '3': ['0,.6 1,0 3,0 4,1 4,2.2 3,3 1.6,3', '3,3 4,4 4,5 3,6 1,6 0,5.4'], '7': ['0,0 4,0 1.6,6'],
    '8': ['1,3 0,2 0,1 1,0 3,0 4,1 4,2 3,3 1,3 0,4 0,5 1,6 3,6 4,5 4,4 3,3'], ',': ['2,5.4 1.6,6.8'],
    'T': ['0,0 4,0', '2,0 2,6'], 'U': ['0,0 0,5 1,6 3,6 4,5 4,0'], 'V': ['0,0 2,6 4,0'], 'Y': ['0,0 2,3 4,0', '2,3 2,6'],
    '&': ['4,6 .8,1.6 1,.5 2,0 3,.6 2.8,1.8 .4,3.8 .2,5.2 1.4,6 3,5.4 4.2,3.4'], '.': ['1.8,5.8 2.2,5.8'], "'": ['2,0 1.8,1.6']}


def lettering(x, y, text, cx, cy, height, width=None, spacing=1.45, line=None):
    """Distance to a row of capitals centred on (cx, cy). `width` condenses it to a length and
    `line` bends its base: a function of x that returns a rise in mm."""
    k = height/6
    advance = [2.2 if c in ".,' I" else 4 for c in text]
    total = sum(a+spacing for a in advance)-spacing
    kx = width/total if width else k
    best = np.full(x.shape, 99., 'f4')
    pen = -total/2
    for c, a in zip(text, advance):
        shift = -1 if a < 4 else 0
        for stroke in GLYPHS.get(c, []):
            path = []
            for q in stroke.split():
                px, py = map(float, q.split(','))
                at = cx+(pen+px+shift)*kx
                path.append((at, cy+(py-3)*k+(line(at) if line else 0)))
            best = np.minimum(best, np.abs(polyline(x, y, path)[0]))
        pen += a+spacing
    return best


def enlarge(a, k=8):
    """Bilinear, for the slow layers that are painted on every k-th texel."""
    for axis in (0, 1):
        n = a.shape[axis]
        t = np.clip((np.arange(n*k)+.5)/k-.5, 0, n-1.001)
        i = t.astype(int)
        f = (t-i).astype('f4').reshape((-1, 1) if axis == 0 else (1, -1))
        a = np.take(a, i, axis)*(1-f)+np.take(a, i+1, axis)*f
    return a.astype('f4')


def crease(x, y, pts, width, fade=.3):
    """A soft fold along a curve: -1 in the hollow, a lower rounded crown on either side."""
    d, run = polyline(x, y, spline(pts, 6))
    length = np.linalg.norm(np.diff(spline(pts, 6), axis=0), axis=1).sum()
    ends = ease(0, fade, run/length)*ease(0, fade, 1-run/length)
    q = np.abs(d)/width
    return (-np.exp(-q*q)+.55*np.exp(-((q-2.0)/1.05)**2))*ends


def patch_art(x, y):
    """The pressed picture on the leather patch, 39 x 30 mm around its centre. Returns the
    depth of the stamp, 0 to 1. Outlines are on a 1/40 mm grid from the upper left corner."""
    u, v = x*40+780, y*40+600

    def solid(pts, soft=7.):
        return ease(soft, -soft, -polyline(u, v, pts, closed=True)[0])

    def line(pts, half=5., soft=6.):
        return ease(half+soft, half-soft*.4, np.abs(polyline(u, v, pts)[0]))
    flip = lambda pts: [(1610-a, b) for a, b in pts]
    art = np.zeros(x.shape, 'f4')

    def press(a, amount=1.):
        nonlocal art
        art = np.maximum(art, a*amount)

    def write(text, cx, cy, height, width, rise=None, stroke=.15):
        return ease(stroke+.13, stroke-.06, lettering(x, y, text, cx, cy, height, width, line=rise))
    press(write('LEVI STRAUSS & CO.', .6, -9.1, 2.35, 29.4, lambda t: .0022*t*t, .19))
    press(write('SAN FRANCISCO,CAL.', .5, -6.5, .95, 13.2, None, .07), .85)
    dip = lambda t: .9*np.exp(-(t/6.0)**2)
    press(write('GENUINE', -10.95, -.75, 1.95, 8.9, None, .15))
    press(write('QUALITY', -.25, -.75, 1.75, 9.4, dip, .15))
    press(write('CLOTHING', 10.8, -.75, 1.95, 9.7, None, .15))
    press(write('TRADE', -12.9, 3.65, .95, 4.6, None, .08), .9)
    press(write('MARK', 13.55, 3.75, .95, 4.1, None, .08), .9)
    # The ribbon: a sunken band with raised letters.
    ribbon = [(250, 500), (290, 396), (480, 391), (640, 409), (740, 436), (787, 424), (832, 434), (950, 402), (1120, 391),
              (1300, 412), (1326, 505), (1180, 490), (1010, 490), (890, 507), (786, 546), (680, 510), (540, 490), (400, 488)]
    wave = lambda t: np.interp(t, [-13, -9, -5, -1, 0, 1, 5, 9, 13.6], [.1, -.15, 0, .75, .9, .75, 0, -.1, .35])
    words = np.maximum(write('ORIGINAL', -6.35, -4.0, 1.05, 11.2, wave, .10), write('RIVETED', 7.0, -4.0, 1.05, 11.0, wave, .10))
    press(solid(ribbon)*(1-.85*words), .8)
    press(line(ribbon+ribbon[:1], 3))
    # A horse with collar and harness, its driver behind it, both pulling away from the trousers.
    horse = [(378, 634), (396, 652), (440, 682), (500, 706), (566, 716), (640, 722), (688, 738), (704, 772), (694, 800),
             (668, 812), (680, 846), (698, 882), (672, 884), (652, 850), (640, 818), (616, 806), (596, 838), (606, 882), (580, 884),
             (572, 846), (572, 806), (520, 802), (508, 830), (512, 880), (486, 882), (484, 836), (470, 800), (446, 800),
             (424, 822), (426, 850), (410, 882), (388, 880), (404, 846), (396, 814), (416, 784), (418, 746), (428, 722),
             (412, 704), (388, 700), (362, 712), (350, 700), (366, 676), (372, 650)]
    driver = [(592, 660), (604, 650), (622, 652), (628, 668), (622, 686), (644, 706), (640, 768), (652, 820), (664, 882), (640, 882),
              (626, 832), (612, 806), (600, 840), (590, 882), (566, 882), (578, 826), (582, 768), (574, 716), (598, 688)]
    for turn in (lambda p: p, flip):
        press(solid(turn(horse)), .82)
        press(line(turn([(430, 726), (452, 762), (446, 798)]), 3))
        press(line(turn([(446, 742), (560, 752), (690, 760)]), 2.5))
        rim = line(turn(driver+driver[:1]), 2.5, 5)
        art = art*(1-.55*rim)
        press(solid(turn(driver)))
        press(line(turn([(580, 656), (636, 652)]), 4))
        press(line(turn([(636, 700), (676, 676), (740, 672), (786, 664)]), 3))
        # Legs of the trousers, split by a pale gap.
        press(solid(turn([(716, 716), (804, 716), (804, 784), (792, 800), (786, 950), (738, 952), (744, 840), (734, 766)])), .8)
        press(line(turn([(716, 716), (734, 766), (744, 840), (738, 952), (786, 950)]), 3))
        for step in range(770, 940, 22):
            press(line(turn([(748, step), (784, step+3)]), 1.5, 4), .95)
        bar = [(238, 897), (738, 886), (694, 958), (268, 960)]
        press(solid(turn(bar)), .75)
        press(line(turn(bar+bar[:1]), 3))
        press(line(turn([(136, 916), (196, 898), (250, 872), (300, 852), (340, 856), (350, 878), (330, 896)]), 4))
        press(line(turn([(136, 916), (190, 930), (236, 922), (300, 884), (330, 876)]), 3))
    for text, cx, width in (('PATENTED', -7.6, 8.6), ('MAY 20 1873', 8.1, 8.9)):
        art = art*(1-.8*write(text, cx, 8.15, .85, width, None, .08))
    return art


def leg(chart, side, marks=True):
    noise = Noise(8100+side)
    h, c, s, at, y = chart.texels()
    k = Cloth(s.shape)
    # Distance from the side seam, forwards or backwards, up to the inseam.
    k.u = np.where(c <= 48, s, s-at[64])-at[16]
    # Rows of the mesh differ a little in girth. Even that out, or the weave would zigzag.
    k.u = blur(blur(k.u, 90, (0,)), 60, (0,))
    # Along the warp measure down the side seam. The way over the seat is longer in the middle
    # and would turn the twill on the inside of the leg.
    k.v = y[:, 512:513]*np.ones_like(y)
    bolt = k.bolt = Bolt(noise, k.u, k.v)
    out = s-at[16]                    # from the side seam, positive towards the back
    back = at[32]-s                   # from the centre back
    inner = s-at[48]
    ring = np.where(c < 32, s, s-at[64])   # from the centre front

    # ---- fades and creases, painted on every eighth texel from where the cloth lies.
    # x runs outwards from the middle of the body, z up, both as seen from the front or behind.
    x, z, col = chart.body()
    turn = np.cos(col*np.pi/32)
    front, rear = ease(-.35, .45, turn), ease(.35, -.45, turn)
    leg_row = z < 600
    mid = np.interp(z, [115, 300, 400, 520, 600, 660], [60.5, 58, 53.5, 52, 54, 58])
    slow = Noise(8200+side)
    grain = slow.field(9, 70, x.shape)
    tone = np.full(x.shape, .222, 'f4')+.085*rear+.065*bump((turn-.45)/.38)      # the back and the sides are seen in less light

    def patch(cx, cz, wx, up, down, p=2.6):
        """A flat-topped fade: half width wx, height up and down from its middle."""
        dz = (z-cz)/np.where(z > cz, up, down)
        return np.exp(-np.abs((x-cx)/wx)**p-np.abs(dz)**p)
    # Front: rubbed from below the pockets to under the knee.
    tone += ease(-.60, .30, turn)*(.37*patch(mid+3, 492, 39, 100, 104)+.29*patch(mid+1, 380, 31, 66, 58))+front*.050*patch(mid, 606, 60, 90, 60)
    tone += front*.075*patch(60, 668, 70, 60, 60)
    # Behind: a broad patch down the middle of the thigh. The seat itself keeps one even tone.
    tone += rear*(.27*patch(56, 512, 38, 66, 88)+.085*ease(570, 640, z))
    # Dye stays beside the seams, where nothing rubs.
    tone -= .055*bump((col-16)/3.6)*ease(700, 600, z)+.060*bump((col-48)/4.5)*(z < 612)
    tone += .016*grain*(1+.8*front*patch(mid, 460, 40, 130, 130))

    folds = np.zeros(x.shape, 'f4')

    def fold(pts, width, tint, side_of=front, depth=None):
        q = crease(x, z, pts, width)*side_of
        folds[:] += q*(tint*4.2 if depth is None else depth)
        return 2.3*tint*q
    lean = 1 if side == 0 else -1
    # Front of the hip: a few broad pulls from the side seam down towards the fly.
    for pts, width, tint in (([(98, 664), (66, 656), (30, 645), (10, 638)], 5.2, .056),
                             ([(101, 640), (74, 634), (44, 624), (16, 612)], 7.0, .080),
                             ([(96, 618), (66, 617), (36, 612), (8, 604)], 6.0, .064),
                             ([(74, 596), (48, 598), (24, 598), (6, 594)], 6.2, .052)):
        tone += fold([(a, b+1.6*lean*np.sin(a/19)) for a, b in pts], width, tint)
    for pts, width, tint in (([(104, 676), (76, 672), (46, 664)], 2.6, .024), ([(103, 653), (72, 646), (40, 635)], 2.4, .026),
                             ([(100, 629), (76, 626), (52, 620)], 2.6, .024)):
        tone += fold(pts, width, tint)
    # Knee: two slack pulls in front, crossed folds in the hollow behind.
    tone += fold([(mid_x, 1.*b) for mid_x, b in ((30, 338+5*lean), (48, 326), (66, 311), (86, 300-4*lean))], 6.0, .046+.014*lean)
    tone += fold([(82, 432), (68, 412), (56, 388)], 4.2, .026)
    tone += fold([(34, 402), (46, 384), (58, 372)], 3.6, .020)
    for pts, width, tint in (([(19, 452), (34, 434), (50, 414)], 5.2, .038), ([(88, 456), (72, 436), (56, 414)], 5.2, .042),
                             ([(26, 390), (40, 399), (54, 402), (70, 398), (84, 388)], 4.4, .062),
                             ([(17, 384), (32, 368), (50, 350)], 5.6, .038), ([(92, 384), (74, 366), (58, 349)], 5.6, .042)):
        tone += fold(pts, width, tint, rear)
    # The cloth breaks over the shoe.
    tone += fold([(34, 139), (47, 149), (61, 152), (76, 149), (90, 140)], 5.0, .050)
    tone += fold([(30, 168), (46, 160), (58, 158)], 4.0, .020)+fold([(92, 172), (78, 164), (64, 160)], 4.0, .022)
    tone += fold([(36, 137), (58, 145), (82, 138)], 4.2, .022, rear)
    k.wash += enlarge(tone)
    k.relief += enlarge(folds)
    # Yarn by yarn the dye takes unevenly. The streaks run along the warp and stay fine.
    # Both halves of the front come off the same part of the cloth, so they match across the fly.
    even = 1-.8*ease(44, 12, np.abs(ring))*ease(585, 618, h)
    k.wash += even*(.014*bolt.field(.8, 60)+.018*bolt.field(.45, 22)+.010*bolt.field(3.2, 30))+.032*bolt.field(.65, 1.6)
    del x, z, col, front, rear

    mm = N/635

    def ripple(spacing, seed):
        """Uneven ridges along a seam."""
        n = Noise(seed+side)
        a = n.line(N, spacing*mm*.36)-n.line(N, spacing*mm*.9)*.4
        return (a/a.std())[:, None]

    # ---- side seam. Pressed open: a sharp line, a pale track on each side, soft ridges
    b = np.s_[row(729):, 330:710]
    d, yy, hh = out[b], y[b], h[b[0]]
    k.relief[b] += -.30*bump(d/.55)+.14*bump((np.abs(d)-1.5)/1.3)
    k.shade[b] *= 1-.32*bump(d/.42)
    k.wash[b] += .20*bump((d+.9)/.55)+.05*bump((d-1.0)/.6)
    wave = .85*ripple(4.6, 21)[b[0]]+.35*noise.field(16, 14)[b]
    k.rungs(d, wave, b, .9, 4.6, wash=.14, depth=.13)
    k.rungs(-d, wave, b, 1.2, 3.4, wash=.035, depth=.06)
    top = ease(52, 49, yy)
    k.stitch(d-2.0, yy, b, mask=top)
    k.bartack(d-2.0, yy-51, 5, b, wide=1.0)

    # ---- inseam: felled, one brown row beside the rubbed edge
    b = np.s_[row(612):, 1330:1730]
    d, yy, hh = inner[b], y[b], h[b[0]]
    fade = ease(612, 604, hh)
    k.edge(d, b, lift=.34, wear=.17, dark=.28, mask=fade)
    k.rungs(d, ripple(4.0, 31)[b[0]], b, 1.4, 5.8, mask=fade, wash=.10, depth=.13)
    k.stitch(d-1.7, yy, b, mask=fade, gold=.05)
    k.stitch(d-6.0, yy+1.1, b, mask=fade, gold=.05)

    # ---- hem: turned twice, one brown row, ridges, the fold rubbed pale
    b = np.s_[row(136):, :]
    up = (h[b[0]]-114.4)*np.ones_like(s[b])
    k.rungs(up, noise.field(17, 200)[b]+.35*noise.field(9, 9)[b], b, .8, 8.2, wash=.19, depth=.20)
    k.edge(10.6-up, b, lift=.38, wear=.15, dark=.26, rim=.7)
    k.stitch(up-8.9, s[b], b, gold=.05, width=.54)
    k.wash[b] += .22*ease(1.9, .5, up+.5*noise.field(6, 6)[b])

    # ---- waistband: cut along the grain, a little marbled, a row at either edge
    b = np.s_[:row(727), :]
    band = -y[b]
    k.wash[b] += .035+.026*noise.field(60, 9)[b]+.016*noise.field(14, 6)[b]
    k.edge(band-.1, b, lift=.50, wear=.36, dark=.46, rim=.8)
    k.rungs(band, noise.field(18, 60)[b], b, 1.4, 5.4, wash=.17, depth=.14)
    k.stitch(band-1.5, s[b], b, gold=.1)
    k.stitch(band-18.0, s[b], b, gold=.1)
    k.wash[b] += .17*ease(18.9, 20.2, band)

    # ---- back: yoke, pocket, centre seam. The yoke dips to a V in the middle
    b = np.s_[row(729):row(630), 512:1072]
    d = y[b]-(45-.250*back[b]+.0006*back[b]**2)
    on = ease(-3, 1, out[b])*ease(-2, .4, back[b])
    k.edge(-d, b, lift=.40, wear=.36, dark=.40, mask=on)
    k.rungs(-d, noise.field(17, 60)[b], b, 1.4, 7.0, mask=on, wash=.24)
    k.stitch(d+1.6, back[b], b, mask=on)
    k.stitch(d+7.2, back[b]+1.0, b, mask=on)

    # Below the join the last column no longer runs along the middle of the body.
    b = np.s_[row(702):row(560), 480:1024]
    shift = np.interp(h[b[0]][:, 0], chart.rows, np.maximum(0, chart.place[:, 32, 0]))[:, None].astype('f4')
    # Even out the girth from row to row, or a straight pocket edge would wander.
    px, py = blur(back[b]+shift, 58, (0,)), y[b]
    shape = rounded([(19.5, 50.8), (102, 50.2), (103, 108), (69, 126.5), (37, 111)], 1.6)
    mouth = py-50.5
    d, run = polyline(px, py, shape, closed=True)
    fray = np.clip(noise.field(20, 7)[b]*.9+.5*noise.field(5, 5)[b]-.35, 0, 1.4)
    k.edge(d, b, lift=.62, wear=.42, dark=.50)
    # The mouth is folded over and rubbed through in places.
    k.wash[b] += ease(-.4, .4, d)*.26*fray*ease(2.2, .2, mouth)*ease(-1.2, -.2, mouth)
    side_edge = np.where(mouth > d+.3, 1, 0)*ease(-.4, .4, d)
    low = ease(98, 103, py)
    k.rungs(d, noise.field(60, 17)[b]*(1-low)+noise.field(17, 40)[b]*low, b, 1.5, 7.0, mask=side_edge*ease(2, 6, mouth), wash=.24)
    k.rungs(mouth, noise.field(17, 60)[b], b, 2.4, 7.6, mask=ease(1, 2, d), wash=.23)
    k.stitch(d-1.6, run, b, mask=ease(1.8, 2.6, mouth))
    k.stitch(d-7.2, run+.9, b, mask=ease(7.6, 8.4, mouth))
    k.stitch(mouth-2.4, px, b, mask=ease(1.0, 1.7, d))
    k.stitch(mouth-8.0, px+1, b, mask=ease(1.0, 1.7, d))
    for x0, x1 in ((21.6, 27.8), (94.2, 100.4)):
        k.bartack(mouth-2.4, px-(x0+x1)/2, x1-x0, b, wide=1.5, gold=.6)
    if marks:
        # Two rows of arcs: up from the middle in a steep V, over a round crown, down to the seams.
        wing = [(0, 0), (6.4, -8.0), (14.2, -15.0), (21.5, -18.8), (28.5, -19.6), (36, -17.6), (44, -13.2)]
        for turn in (-1, 1):
            for off in (0, 4.5):
                e, r = polyline(px, py, spline([(67+turn*a, 95.0+q) for a, q in wing])+[0, off])
                k.stitch(e, r, b, mask=ease(1.0, 1.6, d), gold=.3, width=.66)
    if marks and side == 1:
        # A folded woven label caught in the inner edge of the right pocket.
        ty = py-69
        tx = px-(25.0+.296*ty)          # along the slant of the pocket edge
        cloth = np.maximum(np.abs(tx+3.1)-3.3, np.abs(ty-.05*tx)-7.2)
        flag = ease(.14, -.14, cloth)*(d < .25)
        k.shade[b] *= 1-.45*bump(np.maximum(cloth, 0)/.8)*(1-flag)*(d < .25)
        k.red[b] = flag
        k.thread[b] *= 1-flag
        k.relief[b] = k.relief[b]*(1-flag)+.35*flag
        word = np.full(px.shape, 99., 'f4')
        for letter, cx, cy, tall, across in (('L', -3.2, -5.3, 1.75, 2.9), ('E', -3.2, -2.75, 1.75, 2.9), ('V', -3.2, -.2, 1.75, 3.1),
                                             ('I', -3.2, 2.35, 1.75, 1.6), ("'", -1.7, 1.9, 1.7, 1.6), ('S', -3.2, 4.95, 1.85, 2.9)):
            word = np.minimum(word, lettering(tx, ty, letter, cx, cy, tall, across))
        k.white[b] = flag*ease(.36, .16, word)
        k.tone[b] = np.where(flag > .5, .05*np.sin(ty*2*np.pi/.42)-.14*ease(1.9, 3.3, np.abs(tx+3.1)), k.tone[b])

    b = np.s_[row(729):row(596), 900:1150]
    d, yy = back[b]*np.where(c[:, 900:1150] <= 32, 1, -1), y[b]
    on = ease(604, 612, h[b[0]])*(c[:, 900:1150] <= 32.2)
    if side == 0:
        k.edge(d-.1, b, lift=.40, wear=.34, dark=0, mask=on)
        k.rungs(d, ripple(4.2, 41)[b[0]], b, 1.5, 6.4, mask=on, wash=.24)
        k.stitch(d-1.6, yy, b, mask=on)
        k.stitch(d-6.4, yy+1.1, b, mask=on)
    else:
        k.shade[b] *= 1-.36*bump(d/.8)*on
        k.wash[b] -= .05*bump((d-2)/2.0)*on
    # The same seam runs on between the legs, along the join of both charts.
    b = np.s_[row(626):row(600), 1000:]
    d = 615-h[b[0]]*np.ones_like(s[b])
    on = ease(-.6, .2, d)
    if side == 0:
        k.edge(d, b, lift=.3, wear=.16, dark=0, mask=on)
        k.stitch(d-1.6, s[b], b, mask=on)
        k.stitch(d-6.0, s[b]+1.2, b, mask=on)

    # ---- front: scoop pocket, watch pocket, fly
    b = np.s_[row(729):row(662), :620]
    x, yy, hip = ring[b], y[b], -out[b]
    wide, deep = 67., 39.
    f = (np.abs(hip/wide)**2.7+np.abs(yy/deep)**2.7)**(1/2.7)
    gx = (np.abs(hip/wide)+1e-3)**1.7/wide
    gy = (np.abs(yy/deep)+1e-3)**1.7/deep
    d = (f-1)/np.maximum(np.hypot(gx, gy)*np.maximum(f, .2)**-1.7, 1/90)
    run = np.arctan2(yy/deep, np.maximum(hip, 0)/wide)*56
    on = ease(-2.5, .5, hip)
    k.edge(d, b, lift=.52, wear=.46, dark=.48, mask=on, rim=1.1)
    k.wash[b] += .030*ease(0, -7, d)*on
    k.rungs(d, noise.field(16, 16)[b], b, 1.6, 6.2, mask=on, wash=.21)
    k.stitch(d-1.7, run, b, mask=on)
    k.stitch(d-6.2, run+1.0, b, mask=on)
    if side == 1:
        coin = yy-(11.5+.02*hip)
        inside = ease(-.6, -1.6, d)*ease(1, 0, hip-52)*on
        torn = np.clip(noise.field(16, 7)[b]*.8+.5*noise.field(5, 5)[b]-.2, 0, 1.4)
        k.edge(coin, b, lift=.36, wear=.34, dark=.34, mask=inside)
        k.wash[b] += .20*torn*ease(2.0, .2, coin)*ease(-1, 0, coin)*inside
        k.rungs(coin, noise.field(15, 60)[b], b, 1.4, 5.2, mask=inside, wash=.12)
        k.stitch(coin-1.5, hip, b, mask=inside)
        k.stitch(coin-5.6, hip+1, b, mask=inside)
        k.edge(52-hip, b, lift=.30, wear=.18, dark=.2, mask=ease(-.6, -1.6, d)*ease(-.4, .4, coin))
        k.stitch(50.2-hip, yy, b, mask=ease(-.6, -1.6, d)*ease(4, 5, coin))
        k.rivet(hip-48.4, coin-3.6, b, radius=2.4)
        k.rivet(hip-4.0, coin-3.6, b, radius=2.4)
    k.rivet(hip-65.8, yy-6.2, b)
    k.rivet(hip-4.6, yy-42.4, b)

    b = np.s_[row(729):row(600), :340]
    x, yy = ring[b], y[b]
    rise = ease(604, 612, h[b[0]])
    if side == 0:
        # The button fly: a rubbed edge and a wide placket. The buttons behind it only show
        # as three soft level creases.
        k.edge(x+.25, b, lift=.16, wear=.15, dark=0, mask=ease(92, 84, yy), rim=.55)
        k.rungs(x, ripple(4.0, 61)[b[0]], b, 1.4, 4.4, mask=ease(90, 82, yy), wash=.07, depth=.10)
        k.stitch(x-1.7, yy, b, mask=ease(92, 90, yy))
        for off, shift in ((0, 0), (3.4, 1.0)):
            path = [(21-off, -2), (21-off, 74)]+[(21-off-(19-off)*(1-np.cos(t)), 74+(13-off)*np.sin(t)) for t in np.linspace(.15, 1.5, 9)]
            d, run = polyline(x, yy, path)
            k.stitch(d, run+shift, b, mask=ease(-1.5, .3, yy))
        # Rows and ridges darken the placket. Lift it to the tone of the cloth beside it.
        k.wash[b] += .045*ease(.3, 1.2, x)*ease(21, 17, x)*ease(90, 82, yy)
        for y0 in (22, 43, 64):
            level = ease(2.5, 6, x)*ease(17.5, 13, x)
            k.wash[b] += level*(.055*bump((yy-y0-.04*x)/1.5)-.045*bump((yy-y0-3.0-.04*x)/1.7))
            k.relief[b] += level*.10*bump((yy-y0)/2.0)
        k.bartack(x-2.6, yy-88, 5.4, b, wide=1.1)
        low = ease(88, 92, yy)*rise
        k.edge(x+.2, b, lift=.30, wear=.15, dark=0, mask=low, rim=.55)
        k.rungs(x, ripple(3.8, 51)[b[0]], b, 1.5, 6.0, mask=low, wash=.10)
        k.stitch(x-1.6, yy, b, mask=low)
        k.stitch(x-6.0, yy+1.2, b, mask=low)
    else:
        k.shade[b] *= 1-.36*np.exp(-x/.7)*ease(92, 84, yy)
        k.wash[b] -= .05*bump((x-1.0)/1.8)
        k.shade[b] *= 1-.36*bump(x/.8)*ease(84, 92, yy)*rise
    if side == 0:
        b = np.s_[:row(727), :220]
        x, up = ring[b], -y[b]-10.0
        k.edge(x+.25, b, lift=.16, wear=.15, dark=0, rim=.55)
        k.stitch(x-2.2, up, b, mask=ease(-8.5, -7.5, up)*ease(9, 8, up))
        slot = np.hypot(np.maximum(np.abs(x-10.0)-4.6, 0), up)
        k.shade[b] *= 1-.70*bump(slot/.55)
        k.wash[b] -= .22*bump((slot-1.0)/.8)
        k.relief[b] += .22*bump((slot-1.1)/.6)
    else:
        b = np.s_[:row(727), :60]
        k.shade[b] *= 1-.36*np.exp(-ring[b]/.7)

    # ---- belt loops sample this strip, 8 x 31 mm. Rubbed edges, two rows, a tack at each end
    x0 = 176 if side == 1 else 148
    b = np.s_[:212, x0-24:x0+24]
    lx = (np.arange(x0-24, x0+24)[None]+.5-x0)/4.12*np.ones((212, 1))
    ly = (np.arange(212)[:, None]+.5-104)/6.45*np.ones((1, 48))
    clear = ease(4.5, 4.2, np.abs(lx))*ease(15.9, 15.6, np.abs(ly))
    for field, value in ((k.relief, 0), (k.shade, 1), (k.thread, 0), (k.tone, 0), (k.metal, 0)):
        field[b] = field[b]*(1-clear)+value*clear
    k.wash[b] = k.wash[b]*(1-clear)+clear*(.31+.03*noise.field(9, 24)[b])
    k.wash[b] += clear*(.13*ease(3.1, 3.8, np.abs(lx))+.14*ease(14.3, 15.6, np.abs(ly))-.05*bump(lx/1.0))
    k.relief[b] += clear*.25*bump((np.abs(lx)-3.0)/.7)
    k.stitch(np.abs(lx)-2.05, ly, b, mask=clear*ease(13.4, 13.0, np.abs(ly)), width=.62, gold=.15)
    for end in (-13.9, 13.9):
        k.bartack(ly-end, lx, 6.4, b, mask=clear, wide=1.0, gold=.55)

    # ---- the leather patch on the right back of the waistband
    if side == 1:
        b = np.s_[:row(704), 500:960]
        px, py = back[b]-55, y[b]+5.2       # +x to the right as seen from behind
        q = np.hypot(np.maximum(np.abs(px)-18.8, 0), np.maximum(np.abs(py)-14.3, 0))-.7
        q = np.where(q > -.6, q, np.maximum(np.abs(px)-19.5, np.abs(py)-15))
        patch = ease(.25, -.25, q)
        for field, value in ((k.relief, .9), (k.shade, 1), (k.thread, 0), (k.tone, 0), (k.metal, 0)):
            field[b] = field[b]*(1-patch)+value*patch
        k.leather[b] = patch
        grain = .6*noise.field(5, 5)[b]+.6*noise.field(11, 9)[b]
        k.relief[b] += patch*(.035*grain-.30*ease(-1.4, 0, q))
        k.tone[b] += patch*(.020*grain+.050*noise.field(90, 70)[b]-.26*ease(-1.0, 0, q)-.12*bump((q+2.9)/.35))
        k.shade[b] *= 1-.46*np.where(q > 0, np.exp(-np.maximum(q, 0)/1.1), 0)*(1-patch)
        turn = np.where(np.abs(px)-19.5 < np.abs(py)-15, px, py)
        k.stitch(q+2.0, turn, b, mask=patch, pitch=2.4, width=.60, gold=1.)
        k.gold[b] = np.where(patch > .5, 1, k.gold[b])
        if marks:
            # Sampled twice across and down, so the small capitals stay clean.
            fine = np.stack([np.interp(np.arange(px.shape[1]*2)/2-.25, np.arange(px.shape[1]), r) for r in px]).astype('f4').repeat(2, 0)
            tall = (py.repeat(2, 1)).repeat(2, 0)
            tall = tall+np.tile([-.25, .25], tall.shape[0]//2)[:, None]*(635/N)
            stamp = patch_art(fine, tall.astype('f4'))
            stamp = stamp.reshape(px.shape[0], 2, px.shape[1], 2).mean((1, 3))*patch
            k.tone[b] -= .40*stamp
            k.relief[b] -= .22*stamp
    return k, noise, h


def weave(k, noise, side):
    """Steep right-hand twill. Broken dark warp lines, pale weft in between, washed-out cracks."""
    hand = 1 if side == 0 else -1
    show = 1-np.clip(k.leather+k.metal+k.red, 0, 1)
    scale = Bolt.SCALE
    shape = k.bolt.shape
    cracks = scratches(noise, shape, scale, 15000, .05*hand, 7.5, .21)
    x0, y0 = k.bolt.x.astype(np.int32), k.bolt.y.astype(np.int32)
    fx, fy = k.bolt.x-x0, k.bolt.y-y0
    index = y0*shape[1]+x0

    def lay(a):
        a = a.ravel()
        return (a[index]*(1-fx)+a[index+1]*fx)*(1-fy)+(a[index+shape[1]]*(1-fx)+a[index+shape[1]+1]*fx)*fy
    veins = lay(cracks)
    # Each twill line is a chain of short floats that catch the light differently.
    seg = noise.rng.normal(size=(1024, 4096)).astype('f4')
    ux, vy = np.gradient(k.u, axis=1), np.gradient(k.v, axis=0)
    ux = np.where(np.abs(ux) > 1, 0, ux)
    # Yarn spacing drifts. Perfectly even lines would beat against the pixels at a distance.
    wobble = .04*k.bolt.field(1.4, 5)+.42*k.bolt.field(9, 17)+.8*k.bolt.field(40, 60)
    total = np.zeros_like(k.wash)
    relief = np.zeros_like(k.wash)
    for dx in (-.375, -.125, .125, .375):
        for dy in (-.375, -.125, .125, .375):
            u, v = hand*(k.u+ux*dx), k.v+vy*dy
            p = (u*.915+v*.403)/1.02+wobble+400
            q = (-u*.403+v*.915)/1.55+200
            i = np.floor(p).astype(np.int32)
            q = q+.37*i
            j = np.floor(q).astype(np.int32)
            a, b = p-i, q-j
            t = b*b*(3-2*b)
            glint = seg[i % 1024, j % 4096]*(1-t)+seg[i % 1024, (j+1) % 4096]*t
            ridge = .5-.5*np.cos(2*np.pi*a)
            total += (ridge-.5)*(.100+.085*glint)+.036*glint
            relief += ridge
    body = .55+.9*np.clip(k.wash, 0, 1)*(1.25-np.clip(k.wash, 0, 1))*1.6
    grain = .022*noise.field(1.2, 1.2)+.020*k.bolt.field(.30, 1.2)
    k.relief += show*(.045*relief/16+.05*veins)
    lit = k.wash+(total/16*body+grain+.15*veins)*show
    return np.clip(lit, 0, 1)


# From the hollow of a ridge to a rim rubbed white, read off washed mid-blue denim.
RAMP = np.array([(0, 32, 47, 79), (.15, 44, 64, 102), (.30, 65, 91, 132), (.42, 88, 113, 152),
                 (.55, 117, 137, 171), (.70, 148, 163, 189), (.85, 181, 192, 211), (1, 214, 221, 231)], float)


def colour(k, lit):
    rgb = np.stack([np.interp(lit, RAMP[:, 0], RAMP[:, c]/255) for c in (1, 2, 3)], -1).astype('f4')

    def lay(cover, base, tone):
        nonlocal rgb
        paint = np.clip(np.asarray(base, 'f4')/255*(1+tone[..., None]), 0, 1)
        rgb += (paint-rgb)*cover[..., None]
    lay(k.leather, (184, 116, 56), k.tone)
    brown, yellow = np.array((122, 88, 68), 'f4'), np.array((190, 134, 66), 'f4')
    lay(k.thread, brown+(yellow-brown)*k.gold[..., None], k.tone)
    lay(k.metal, (186, 122, 84), k.tone)
    lay(k.red, (176, 28, 38), k.tone)
    lay(k.white, (240, 236, 232), k.tone*.3)
    small = k.relief-blur(k.relief, 5)
    rgb *= (k.shade*(1+np.clip(small, -.35, .35)*.36))[..., None]
    return np.clip(rgb, 0, 1)


def blur(a, r, axes=(0, 1)):
    n = 2*r+1
    for axis in axes:
        pad = [(0, 0), (0, 0)]
        pad[axis] = (r+1, r)
        c = np.cumsum(np.pad(a, pad, 'edge'), axis, dtype='f8')
        hi, lo = [slice(None)]*2, [slice(None)]*2
        hi[axis], lo[axis] = slice(n, None), slice(0, -n)
        a = ((c[tuple(hi)]-c[tuple(lo)])/n).astype('f4')
    return a


def normals(relief, s):
    """Half size tangent space map. Rows run down the leg, so +Y is up."""
    r = relief.reshape(HALF, 2, HALF//2, 2).mean((1, 3))
    wide = np.gradient(s.reshape(HALF, 2, HALF//2, 2).mean((1, 3)), axis=1)
    gy, gx = np.gradient(r)
    gx = gx/np.maximum(wide, .12)
    gy = gy/(635/HALF)
    gx[:, :1] = gx[:, -1:] = 0
    limit = np.sqrt(1+(gx*gx+gy*gy)/.62**2)
    n = np.stack([-gx/limit, gy/limit, np.ones_like(gx)], -1)
    return n/np.linalg.norm(n, axis=-1, keepdims=True)


def save(array, path, quality=None, data=False):
    h, w, _ = array.shape
    rgba = np.ones((h, w, 4), 'f4')
    rgba[..., :3] = array[::-1]
    image = bpy.data.images.new(path.name, w, h, alpha=False)
    image.colorspace_settings.name = 'Non-Color' if data else 'sRGB'
    image.pixels.foreach_set(rgba.ravel())
    image.filepath_raw = str(path)
    image.file_format = 'PNG' if data else 'JPEG'
    if data:
        image.save()
    else:
        image.save(quality=quality)
    bpy.data.images.remove(image)


def slide(chart, posed):
    """Chart height that lies at each texel once the cloth has slid in the given pose."""
    rows = np.array([h for h in chart.rows if 394 <= h <= 722][::-1])
    table = np.zeros((2, 65, len(rows)))
    r = np.linspace(0, 600, 2401)
    for side in (0, 1):
        for c in range(33):
            ids = [chart.grid[(side, h, c)] for h in rows]
            s = np.r_[0, np.cumsum(np.linalg.norm(np.diff(posed[ids], axis=0), axis=1))]
            q = np.r_[0, np.cumsum(np.linalg.norm(np.diff(chart.points[ids], axis=0), axis=1))]
            rear = ease(9, 20, c)
            give = (ease(118, 178, r)*rear+ease(46, 105, r)*(1-rear))*ease(0, 60, q[-1]-r)
            rate = np.clip((s[-1]-q[-1])/(give.sum()*(r[1]-r[0])), -.6, 1.5)
            reach = np.r_[0, np.cumsum((1+rate*give)[1:]*np.diff(r))]
            table[side, c] = np.interp(np.interp(s, reach, r), q, rows)-rows
        for c in range(33, 65):
            t = (c-32)/32
            table[side, c] = table[side, 32]*(1-t)+table[side, 0]*t
            room = np.maximum(0, 602-rows)*.8
            table[side, c] += (np.minimum(table[side, c], room)-table[side, c])*ease(0, 6, min(c-32, 64-c))
            table[side, c, rows > 615] = table[side, c, list(rows).index(615)]
    return rows, table


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--seat', type=Path, help='float32 xyz in mm of every jeans vertex, seated')
    parser.add_argument('--out', type=Path)
    parser.add_argument('--plain', action='store_true', help='leave out the label, the arcs and the lettering')
    args = parser.parse_args()
    out = (args.out or args.folder).resolve()
    out.mkdir(parents=True, exist_ok=True)
    chart = Chart(args.folder)
    s = chart.texels()[2]
    atlas = np.zeros((N, N, 3), 'f4')
    bumps = np.zeros((HALF, HALF, 3), 'f4')
    for side in (0, 1):
        at = np.s_[:, HALF:] if side == 0 else np.s_[:, :HALF]
        k, noise, h = leg(chart, side, not args.plain)
        atlas[at] = colour(k, weave(k, noise, side))
        half = np.s_[:, HALF//2:] if side == 0 else np.s_[:, :HALF//2]
        bumps[half] = normals(k.relief, s)
    save(atlas, out/'denim.jpg', quality=91)
    save(bumps*.5+.5, out/'denim-normal.png', data=True)
    print('mean colour', (atlas.mean((0, 1))*255).round(1), 'tilt p95',
          np.degrees(np.arccos(np.percentile(bumps[..., 2], 5))).round(1))
    if args.seat:
        posed = np.fromfile(args.seat, '<f4').reshape(-1, 3).astype(float)
        rows, table = slide(chart, posed)
        seated = np.empty_like(atlas)
        h = 750-635*(np.arange(N)+.5)/N
        col = np.clip(((np.arange(HALF)+.5)/4-.5)*64/511, 0, 64)
        order = np.argsort(rows)
        for side in (0, 1):
            t = np.stack([np.interp(h, rows[order], table[side, c][order], left=0, right=0) for c in range(65)], 1)
            c0 = np.minimum(col.astype(int), 63)
            f = (col-c0)[None]
            shift = t[:, c0]*(1-f)+t[:, c0+1]*f
            y = np.clip((750-(h[:, None]+shift))/635*N-.5, 0, N-1.001)
            y0 = y.astype(int)
            f = (y-y0)[..., None].astype('f4')
            tile = atlas[:, HALF:] if side == 0 else atlas[:, :HALF]
            x = np.arange(HALF)[None]
            seated[:, HALF*(1-side):HALF*(2-side)] = tile[y0, x]*(1-f)+tile[y0+1, x]*f
        save(seated, out/'denim-seat.jpg', quality=91)
