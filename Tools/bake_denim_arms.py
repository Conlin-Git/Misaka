"""Bake or verify joint-local arm offsets from a dressed SceneKit pose dump.

    python3 Tools/bake_denim_arms.py Build/denim-refine/all-mid --verify Resources/Clothing/arms.bin
    python3 Tools/bake_denim_arms.py Build/denim-refine/skirt-mid --skirt --uniform --only "Clap Run"

Capture 30 Hz <clip>#<index>.bin after the leg and waist adjustments, with arm
adjustments disabled. axes/ holds 80 skin matrices (4x4 float columns), frames/
holds optional deformed jeans positions (SIMD3, stride 16), and hem/ holds the
optional secondary spring matrix. Use the matching skirt or jeans capture.

The default bake creates candidate curves in the work directory. The bundled
curves include extra tuning for difficult dance clips. Verify any replacement
with the matching clothing options before publishing it via --out.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

import numpy as np


CLOTHING = Path('Resources/Clothing')


def smooth(a, b, t):
    k = np.clip((t - a) / (b - a), 0, 1)
    return k * k * (3 - 2 * k)


def garment(name, bones):
    data = plistlib.loads((CLOTHING / (name + '.mesh')).read_bytes())
    vertices = np.frombuffer(data['vertices'], '<f4').reshape(-1, 8)
    mapping = np.array([bones.get(k, 80) for k in data['bones']])
    joints = mapping[np.frombuffer(data['joints'], '<u2').reshape(-1, 4)]
    weights = np.frombuffer(data['weights'], '<f4').reshape(-1, 4)
    return data, vertices, joints, weights


def parts(data, *names):
    return np.vstack([
        np.frombuffer(g['indices'], '<u4').reshape(-1, 3)
        for g in data['parts'] if g['finish'] in names
    ]).astype(int)


def bind_arms(pts, ids, weights, bones):
    # Match the runtime's elbow and wrist weight blending on the base model.
    for side, sign in [('Left', 1), ('Right', -1)]:
        x = sign * pts[:, 0] * 1000 - 64
        y = pts[:, 1] * 1000 - 925
        s = .83 * x - .56 * y
        r = np.hypot(.56 * x + .83 * y, pts[:, 2] * 1000 + 14 - .157 * np.maximum(0, s - 149))
        for i in np.flatnonzero((s > 83) & (s < 286) & (x > 45) & (r < 23) & (r > 4)):
            blend = smooth(83, 112, s[i]) * (1 - smooth(249, 286, s[i]))
            elbow = smooth(117, 214, s[i])
            wrist = smooth(235, 287, s[i])
            p = [bones[side + k] for k in ['Arm', 'ForeArm', 'Hand']] + [0]
            q = np.array([1 - elbow, elbow - wrist, wrist, 0]) * blend
            for k in range(4):
                if weights[i, k] <= 0:
                    continue
                slot = p.index(ids[i, k]) if ids[i, k] in p[:3] else 3
                if slot == 3:
                    if q[3] == 0:
                        p[3] = ids[i, k]
                    elif wrist > 0 and q[0] == 0:
                        p[0] = ids[i, k]
                        slot = 0
                    else:
                        slot = 2 if wrist > 0 else 0
                q[slot] += weights[i, k] * (1 - blend)
            ids[i], weights[i] = p, q


def bind_uniform(pts, ids, weights, rig, skirt):
    # Keep the pullover over the jeans as in BuiltinClothing.separateBody.
    art = np.fromfile(CLOTHING / 'secondary.weights', 'u1') / 255.
    for i in np.flatnonzero((art > 0) & (pts[:, 1] < .9)):
        influences = list(zip(weights[i] * (1 - art[i]), ids[i])) + [(art[i], 80)]
        influences.sort(reverse=True)
        weights[i], ids[i] = zip(*influences[:4])
        weights[i] /= sum(weights[i])
    if skirt:
        return
    ids[np.isin(ids, [i for i, q in enumerate(rig['bones']) if q['name'].startswith('Skirt')])] = 0
    for i in np.flatnonzero((pts[:, 1] > .675) & (pts[:, 1] < .801) & (abs(pts[:, 0]) < .125)):
        x, y, z = pts[i]
        amount = smooth(.762, .801, y)
        r = np.hypot(x / .084, (z + .006) / .061)
        fit = .95 + .08 * smooth(.740, .751, y) + .36 * (r - .93)
        k = 1 + (fit / max(.1, r) - 1) * (1 - amount)
        pts[i] = [x * k, y, (z + .006) * k - .006]
        weights[i] *= amount
        slot = np.flatnonzero(ids[i] == 0)
        index = slot[0] if len(slot) else weights[i].argmin()
        ids[i, index] = 0
        weights[i, index] += 1 - amount
        weights[i] /= sum(weights[i])


def hem():
    # Match the ribbed knit over the belt, including both turned edges.
    a = np.linspace(0, 2*np.pi, 129)
    x, z = np.sin(a), np.cos(a)
    front = np.maximum(z, 0)
    wave = 1.3*np.sin(3*a + .8) + .75*np.cos(5*a)
    bottom = 721 + 15*front + wave
    top = 747 + 5*front + wave
    rings = []
    for t, allowance in [(.94,-1.95),(1,-1.6),(1,0),(.96,1.4),(.91,1.6),(.84,1.1),(.76,1),
                         (.28,.8),(.12,1.05),(.05,1.1),(0,.25),(.02,-1.1),(.12,-1.7)]:
        dr = allowance + .5*np.sin(8*a) + .38*np.cos(11*a)
        rings.append(np.stack([x*(91 - 5.1*t + dr), bottom + (top-bottom)*t,
                               -7.2 + 1.5*t + z*(67.5 - 4.8*t + dr)], axis=-1))
    i = np.arange(129*len(rings)).reshape(-1,129)[1:,1:].ravel()
    j = i-129
    faces = np.vstack([np.stack([j-1,i-1,i],axis=1),np.stack([j-1,i,j],axis=1)])
    return np.vstack(rings)*.001, faces


def write_mesh(stream, pts, joints, weights, tris, seat=None):
    # Keep original indices for the per-frame deformed jeans vertex stream.
    selected, inverse = np.unique(tris, return_inverse=True)
    np.asarray([len(selected), len(tris), int(seat is not None)], '<i4').tofile(stream)
    pts[selected, :3].astype('<f4').tofile(stream)
    joints[selected].astype('<i4').tofile(stream)
    weights[selected].astype('<f4').tofile(stream)
    inverse.astype('<i4').tofile(stream)
    selected.astype('<i4').tofile(stream)
    if seat is not None:
        seat[selected].astype('<f4').tofile(stream)


def prepare(args, stream):
    root = args.root
    rig = json.loads((root / 'pet.json').read_bytes())
    bones = {j['name'].split(':')[-1]: i for i, j in enumerate(rig['bones'])}
    arms = [bones[s + k] for s in ['Left', 'Right'] for k in ['Arm', 'ForeArm', 'Hand']]
    if len(bones) != 80 or arms != [9, 10, 11, 33, 34, 35]:
        raise ValueError('Unexpected arm skeleton')
    rest = np.linalg.inv(np.array([j['inverse'] for j in rig['bones']]).reshape(-1, 4, 4).transpose(0, 2, 1))
    pts = np.fromfile(root / 'character.figure', '<f4').reshape(-1, 8)[:, :3]
    ids = np.fromfile(root / 'character.bone', '<u2').reshape(-1, 4)
    w = np.fromfile(root / 'character.weight', '<f4').reshape(-1, 4)
    faces = np.fromfile(root / 'character.tri', '<u4').reshape(-1, 3)
    jeans, j, ij, wj = garment('jeans', bones)
    tee, t, it, wt = garment('tee', bones)
    if args.skirt and not args.uniform:
        # Match BuiltinClothing.layer's raised waist over the cut skirt pleats.
        t = t.copy()
        for i in np.unique(parts(tee, 'waistband', 'waistExtension')):
            x, y, z = t[i, :3]
            level = round(y * 1000)
            if level == 682:
                t[i, :3] = x * 1.10, .683, (z + .010) * 1.17 - .016
            elif level == 694:
                t[i, :3] = x * 1.045, .705, (z + .009) * 1.085 - .012
            elif level == 708:
                t[i, 1] = .711
    mask = np.zeros(len(faces), np.uint8)
    for pattern, enabled in ((jeans, not args.skirt), (tee, not args.uniform)):
        if enabled:
            mask |= np.unpackbits(np.frombuffer(pattern['hidden'], np.uint8), bitorder='little')[:len(faces)]
    faces = faces[mask == 0]
    bind_arms(pts, ids, w, bones)
    centers = pts[faces].mean(axis=1) * 1000
    along = (abs(centers[:, 0]) - 64) * .83 - (centers[:, 1] - 925) * .56

    # Mesh order for the solver: lower garment, shirt, waist, left arm, right arm.
    if args.skirt:
        lower = (np.abs(centers[:, 0]) < 130) & (centers[:, 1] < 738)
        write_mesh(stream, pts, ids, w, faces[lower])
    else:
        seat = np.fromfile(CLOTHING / 'jeans-seat.bin', '<f4').reshape(-1, 6)[:, :3]
        if len(j) != 13707 or len(seat) != len(j):
            raise ValueError('Unexpected jeans vertex count')
        write_mesh(stream, j, ij, wj, parts(jeans, 'denim', 'loops', 'buttonEdge', 'button'), seat)
    if args.uniform:
        pts = pts.copy()
        bind_uniform(pts, ids, w, rig, args.skirt)
        body = (centers[:, 1] >= 738) & (centers[:, 1] < 960) & (along < 87) & (abs(centers[:, 0]) < 154)
        write_mesh(stream, pts, ids, w, faces[body & (centers[:, 1] >= 805)])
        waist = faces[body & (centers[:, 1] < 805)]
        if args.skirt:
            write_mesh(stream, pts, ids, w, waist)
        else:
            band, rim = hem()
            write_mesh(stream, np.vstack([pts,band]), np.vstack([ids,np.zeros((len(band),4),int)]),
                       np.vstack([w,np.tile([1,0,0,0],(len(band),1))]), np.vstack([waist,rim+len(pts)]))
    else:
        write_mesh(stream, t, it, wt, parts(tee, 'cotton', 'binding', 'thread', 'armhole'))
        panels = ['midriff'] + (['waistband', 'waistExtension'] if args.skirt else [])
        write_mesh(stream, t, it, wt, parts(tee, *panels))
    for s in (1, -1):
        if args.uniform:
            tr = faces[(along > 140) & (centers[:, 0] * s > 130) & (centers[:, 1] > 690)]
            write_mesh(stream, pts, ids, w, tr)
        else:
            tr = faces[(pts[faces, 0] * s > .23).all(1)]
            skin = parts(tee, 'skin')
            ts = (t[:, 0] * s * 1000 - 64) * .83 - (t[:, 1] * 1000 - 925) * .56
            arm = skin[((t[skin, 0] * s > .05) & (ts[skin] > 87)).all(1)]
            write_mesh(stream, np.vstack([pts, t[:, :3]]), np.vstack([ids, it]),
                       np.vstack([w, wt]), np.vstack([tr, arm + len(pts)]))
    rest.transpose(0, 2, 1).astype('<f4').tofile(stream)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('poses', type=Path)
    parser.add_argument('--root', type=Path, default=Path('Build/ShiomiOtoha.app/Contents/Resources'))
    parser.add_argument('--work', type=Path, default=Path('Build/denim-refine/contact-check/bake'))
    parser.add_argument('--jobs', type=int, default=3)
    parser.add_argument('--only', default='', help='Space-separated action names')
    parser.add_argument('--skirt', action='store_true')
    parser.add_argument('--uniform', action='store_true')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--out', type=Path, help='Write the candidate tracks here (default: WORK/arms.bin)')
    mode.add_argument('--verify', type=Path, help='Check a baked file, printing residual contacts')
    args = parser.parse_args()
    tag = ('skirt/' if args.skirt else 'jeans/') + ('uniform/' if args.uniform else 'tee/')
    names = {p.stem.rsplit('#', 1)[0] for p in (args.poses / 'axes').glob('*#*.bin')}
    selected = set(args.only.split()) or names
    if not selected or selected - names:
        parser.error(f'No matching pose dump for {sorted(selected - names) or args.poses}')
    work = args.work
    work.mkdir(parents=True, exist_ok=True)
    data = work / 'data.bin'
    with data.open('wb') as stream:
        prepare(args, stream)
    exe = work / 'bake'
    source = Path(__file__).with_name('denim_arms.cpp')
    subprocess.run(['clang++', '-O3', '-std=c++17', str(source), '-o', str(exe)], check=True)

    def run(worker):
        path = work / f'arm-{worker}.txt'
        cmd = [str(exe), str(args.poses), str(data), str(args.jobs), str(worker), ' '.join(args.only.split())]
        if args.verify:
            cmd.append(track_dir)
        with path.open('w') as stream:
            subprocess.run(cmd, stdout=stream, check=True)
        return path.read_text().splitlines()

    with tempfile.TemporaryDirectory(dir=work) as track_dir:
        if args.verify:
            saved = plistlib.loads(args.verify.read_bytes())
            for name in selected:
                if tag + name in saved:
                    (Path(track_dir) / (name + '.bin')).write_bytes(saved[tag + name])
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            rows = [row for group in pool.map(run, range(args.jobs)) for row in group]
    if args.verify:
        for row in rows:
            print(row)
        print(tag, len(selected), 'clips,', len(rows), 'contacts')
        return int(bool(rows))

    out = args.out or work / 'arms.bin'
    payload = plistlib.loads(out.read_bytes()) if out.exists() else {}
    clips = {}
    for row in rows:
        name, frame, *values = row.split()
        clips.setdefault(name, []).append(np.array(values, dtype='<i2'))
    for name, values in clips.items():
        if np.any(values):
            payload[tag + name] = np.array(values, dtype='<i2').tobytes()
        else:
            payload.pop(tag + name, None)
    out.write_bytes(plistlib.dumps(payload, fmt=plistlib.FMT_BINARY))
    print(tag, len(clips), 'clips,', len(rows), 'frames written to', out)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
