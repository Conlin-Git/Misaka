"""Knit the white cotton atlas of the short tee.

    python Tools/knit_jersey.py Resources/Clothing

Runs in Blender 4.5 Python (bpy and NumPy). Drawn from the pattern in tailor.py: the body
chart runs once around the chest, the two sleeve charts sit below it. The shade of each
fold comes from the same paths that finish_clothing.py sculpts, so both always agree.
Writes cotton.jpg and cotton-normal.png.
"""
from pathlib import Path
import sys

import numpy as np

from finish_clothing import drape, sleeve_folds
from weave_denim import Noise, blur, bump, ease, save

W, H = 4096, 2048
SPLIT = 1400          # first row of the sleeve charts


def stitches(d, s, pitch, width):
    """Coverage of one row of a coverstitch along d = 0."""
    run = (s/pitch) % 1
    return ease(width*.62, width*.38, np.abs(d))*ease(.02, .12, run)*ease(.98, .88, run)


def knit(x, y, wale=.92, course=.74):
    """Plain jersey: columns of V shaped loops. Height from -1 to 1."""
    a, b = x/wale, y/course
    column = a-np.floor(a)
    leg = np.abs(column-.5)*2                       # 1 between two wales, 0 along the middle
    loop = np.cos(2*np.pi*(b+.55*leg))
    return .60*np.cos(np.pi*leg)+.40*loop*np.sin(np.pi*np.clip(leg, 0, 1))**.6


def main(folder):
    noise = Noise(515)
    relief = np.zeros((H, W), 'f4')                 # mm, fine detail only
    shade = np.zeros((H, W), 'f4')                  # 0 lit cloth, 1 deep fold
    line = np.zeros((H, W), 'f4')                   # sewn lines and their thread
    px, py = np.arange(W, dtype='f4')+.5, np.arange(H, dtype='f4')+.5

    # ---- body
    u = (px/W)[None]
    h = (792+(py[:SPLIT]/2-24)*170/640)[:, None]
    degrees = ((u*360+180) % 360)-180
    girth = np.interp(h, [790, 860, 900, 925, 940, 952, 962], [462, 440, 436, 420, 372, 268, 224])
    # Wales run straight down the middle of the front and of the back and meet at the side seams.
    x = (u-np.round(u*2)/2)*girth
    body = np.s_[:SPLIT, :]
    fold = drape(degrees, h)
    # The mesh carries the folds, the atlas the light that does not reach into them. Every hollow
    # has a soft penumbra on the side away from the window, which stands to her front right.
    shade[body] = .62*ease(.2, 5.2, -fold)+.26*ease(0, 6.5, -drape(degrees-7, h))-.05*ease(0, 2.5, fold)
    shade[body] += .17*ease(28, 80, degrees)*ease(150, 110, degrees)*ease(935, 880, h)
    shade[body] += .10*ease(-175, -120, degrees)*ease(-60, -100, degrees)
    shade[body] += .05*ease(806, 791, h)
    relief[body] += .055*knit(x, h)
    for side in (.25, .75):
        d = (u-side)*girth
        seam = ease(872, 862, h)
        line[body] += seam*(.55*bump(d/.33)+.10*bump(d/1.6))
        relief[body] += seam*(.22*bump((np.abs(d)-1.1)/.8)-.30*bump(d/.4))
        ruck = noise.line(H, 26)[:SPLIT, None]
        relief[body] += seam*.12*ruck*np.exp(-np.abs(d)/3.2)
        top = ease(937, 941, h)*ease(952.4, 951.8, h)
        line[body] += top*.55*bump(d/.33)
        relief[body] += top*(.2*bump((np.abs(d)-1.0)/.7)-.28*bump(d/.4))
    # Neckline: a flat band of the same cloth, joined by one crisp line with a fine row under it.
    band = ease(952.0, 952.6, h)
    relief[body] += band*.40*ease(952.2, 953.6, h)-.34*bump((h-952.1)/.42)
    line[body] += .92*bump((h-951.9)/.38)
    # The yoke is steep at the shoulder, so the row sits closer to the seam on the chart there.
    level = 950.7-1.0*np.cos(2*np.pi*u)**2
    row = stitches(h-level, x, 2.1, .50)
    line[body] += .17*bump((h-level)/.45)*(1-row)
    relief[body] += .16*row-.08*bump((h-level)/.8)
    shade[body] += .10*band*bump((h-954)/1.4)
    # Hem: turned once and held by two rows.
    relief[body] += .34*ease(802.4, 801.2, h)-.20*bump((h-802.2)/.8)
    for level, weight in ((800.4, 1.), (802.6, .55)):
        row = stitches(h-level, x+level, 2.2, .50)
        line[body] += weight*(.42*bump((h-level)/.42)*(1-row)+.10*bump((h-level)/.9))
        relief[body] += weight*(.20*row-.12*bump((h-level)/.9))
    ruck = noise.field(42, 60, (SPLIT, W))
    relief[body] += .10*ruck*ease(803, 801, h)
    shade[body] += .05*np.clip(ruck, 0, 2)*ease(804, 801, h)*ease(791, 794, h)
    line[body] += .30*bump((h-790.8)/.8)

    # ---- sleeves
    for part, side in ((1, 1), (0, -1)):
        box = np.s_[SPLIT:, part*2048:(part+1)*2048]
        u = ((px[:2048]/2-16)/992)[None]
        t = ((py[SPLIT:]/2-736)*110/384)[:, None]
        x = u*218
        around = 2*np.pi*u
        relief[box] += .055*knit(x, t)
        # The seam into the armhole: a thin line, the allowance pressed towards the sleeve.
        # The first row of the sleeve is up to three times longer on the mesh than on the chart.
        relief[box] += .10*bump((t-1.5)/.8)-.09*bump((t-.35)/.28)
        line[box] += .60*bump((t-.35)/.15)
        shade[box] += .06*ease(9, 0, t)*ease(.2, -1, np.sin(around))
        ruck = noise.field(26, 40, (H-SPLIT, 2048))
        relief[box] += .10*ruck*bump((t-3.4)/2.6)
        d = ((u-.75+.5) % 1-.5)*218
        line[box] += .5*bump(d/.33)*ease(1, 3, t)
        relief[box] += .2*bump((np.abs(d)-1.0)/.7)-.26*bump(d/.4)
        turn, f = np.degrees(around), np.clip(t/79.2, 0, 1)
        shade[box] += .22*ease(.1, 2.3, -sleeve_folds(turn, f, 0., side))+.10*ease(0, 2.6, -sleeve_folds(turn-14, f, 0., side))
        shade[box] += .13*ease(100, 135, turn)*ease(262, 215, turn)+.16*ease(.2, -.9, np.sin(around))*ease(4, 26, t)
        # Raw edge: the cut rolls outward and the last courses open up.
        ragged = 1.1*noise.field(60, 400, (H-SPLIT, 2048))+.6*noise.field(14, 200, (H-SPLIT, 2048))
        edge = 78.6-t+.45*ragged
        shade[box] += .20*bump((edge-4.6)/2.0)
        relief[box] += .34*bump((edge-2.0)/1.5)
        pick = noise.field(2.2, 26, (H-SPLIT, 2048))
        line[box] += .30*np.clip(pick, 0, 1.6)*ease(2.6, .2, edge)
        relief[box] += .10*pick*ease(3.0, .3, edge)

    # Uneven yarn leaves faint level streaks. They are part of the cloth, not of the folds.
    streak = .55*noise.field(150, 3.2, (H, W))+.45*noise.field(46, 2.2, (H, W))
    cloudy = noise.field(420, 300, (H, W))
    fuzz = noise.field(1.3, 1.3, (H, W))
    shade = np.clip(blur(shade, 14), -.06, 1)
    light = 1+.0085*streak+.006*cloudy+.007*fuzz+.026*(relief-blur(relief, 6))/.1*.5
    lit, deep = np.array((249, 249, 251), 'f4'), np.array((196, 195, 206), 'f4')
    rgb = lit+(deep-lit)*shade[..., None]
    sewn = np.array((168, 164, 178), 'f4')
    rgb += (sewn-rgb)*np.clip(line, 0, .9)[..., None]*.80
    rgb = np.clip(rgb/255*light[..., None], 0, 1)
    save(rgb.astype('f4'), folder/'cotton.jpg', quality=94)

    r = relief.reshape(H//2, 2, W//2, 2).mean((1, 3))
    gy, gx = np.gradient(r)
    gx /= .226
    gy /= .270
    top = SPLIT//2
    gy[top-1:top+1] = 0
    gx[:, [0, -1]] = 0
    gx[top:, 1023:1025] = 0
    limit = np.sqrt(1+(gx*gx+gy*gy)/.42**2)
    # Same convention as bake_fabric.py: +Y points against the rows.
    n = np.stack([-gx/limit, gy/limit, np.ones_like(gx)], -1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True)
    save((n*.5+.5).astype('f4'), folder/'cotton-normal.png', data=True)
    print('jersey', (rgb.mean((0, 1))*255).round(1), 'tilt p95', np.degrees(np.arccos(np.percentile(n[..., 2], 5))).round(1))


if __name__ == '__main__':
    main(Path(sys.argv[1]))
