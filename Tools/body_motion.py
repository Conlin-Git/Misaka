"""Fit small changes in two-joint skin weights against measured motion, offline.
No rig, animation, UV, topology or garment boundary changes are allowed here.
"""
from pathlib import Path
import json
import plistlib
import sys

import numpy as np


def array(b, n=4, dtype='<f4'):
    return np.frombuffer(b, dtype).reshape(-1, n)


def records(source):
    def load(name):
        return plistlib.loads((source/name).read_bytes())

    rig = load('rig.bin')
    pose = np.memmap(source/'poses.bin', '<f4', 'r').reshape(-1, len(rig['names']), 4, 4).swapaxes(2, 3)
    clips = load('clips.bin')
    assert sum(c['frames'] for c in clips) == len(pose) and np.isfinite(pose).all()
    return rig, pose, clips


def solve(positions, faces, joints, weights, rig, poses, side, role, samples, audit):
    """Damped diagonal Gauss-Newton on edge length residuals. Weld split normals
    by position, keep boundaries fixed and limit the worst-case skin displacement.
    """
    joint = rig['names'].index('mixamorig:'+side+role)
    parent = rig['parent'][joint]
    elbow = role == 'ForeArm'
    center = np.linalg.inv(array(rig['inverse']).reshape(-1, 4, 4)[joint].T)[:3, 3]
    support = np.linalg.norm(positions-center, axis=1) < (.056 if elbow else .072)
    keep = np.all(support[faces], axis=1)
    ids, remap = np.unique(faces[keep], return_inverse=True)
    if len(ids) == 0:
        return None
    p, first, weld = np.unique(positions[ids], axis=0, return_index=True, return_inverse=True)
    weld = weld.ravel()
    triangles = weld[remap.ravel()].reshape(-1, 3)
    edge = np.unique(np.sort(np.vstack([triangles[:, [a, b]] for a, b in [(0,1),(1,2),(2,0)]]), axis=1), axis=0)
    a, b = edge.T
    length = np.linalg.norm(p[a]-p[b], axis=1)
    valid = length > .00015
    a, b, length = a[valid], b[valid], length[valid]
    w = (weights[ids]*(joints[ids] == joint)).sum(1)
    pair = (weights[ids]*((joints[ids] == joint) | (joints[ids] == parent))).sum(1)
    fixed = np.zeros(len(p), bool)
    fixed[weld[(pair < .999999) | (abs(w-w[first][weld]) > .00001)]] = True
    w = w[first]
    # The bound follows from the distance between the two rotations of a
    # point around their shared pivot. Fade to zero before the patch border.
    radius = np.linalg.norm(p-center, axis=1)
    limit = .00065 if elbow else .001
    cap = np.minimum(.032, limit/np.maximum(2*radius, .0001))
    cap *= np.clip(((.050 if elbow else .064)-radius)/.018, 0, 1)
    cap[fixed | (w <= .001) | (w >= .999)] = 0
    if not cap.any():
        return None

    def skin(frames):
        def transform(index):
            m = poses[frames, index, :3]
            return (p @ m[:, :, :3].transpose(0, 2, 1))+m[:, None, :, 3]
        root = transform(parent)
        delta = transform(joint)-root
        return root+delta*w[:, None], delta

    def norm(x):
        return np.sqrt(np.einsum('...k,...k->...', x, x))

    base, d = skin(samples)
    base = base[:, a]-base[:, b]
    x = np.zeros(len(p))
    for _ in range(22):
        v = base+d[:, a]*x[a, None]-d[:, b]*x[b, None]
        r = np.maximum(1.e-9, norm(v))
        penalty = (1/np.maximum(.001, length))**2
        g, h = 1.5*x*len(samples), np.full(len(x), 1.5*len(samples))
        for end, sign in [(a, 1), (b, -1)]:
            slope = sign*np.einsum('fek,fek->fe', d[:, end], v)/r
            g += np.bincount(end, ((r-length)*slope*penalty).sum(0), minlength=len(x))
            h += np.bincount(end, (slope**2*penalty).sum(0), minlength=len(x))
        x = np.clip(x-.43*g/h, np.maximum(-cap, -w), np.minimum(cap, 1-w))
    old, new, worst = [], [], 0
    for block in np.array_split(audit, 1+len(audit)//128):
        original, delta = skin(block)
        move = delta*x.astype('f')[:, None]
        worst = max(worst, float(norm(move).max()))
        for result, mesh in [(old, original), (new, original+move)]:
            error = norm(mesh[:, a]-mesh[:, b])/length-1
            result.extend(np.mean(error**2, axis=1))
    rms = [float(np.sqrt(np.mean(e))) for e in (old, new)]
    assert rms[1] < rms[0] and worst <= limit+.00001
    stats = dict(before=rms[0], after=rms[1], maxMM=worst*1000,
                 frames=len(audit), edges=len(a), changed=int(np.count_nonzero(x)))
    return joint, parent, ids, x[weld], stats


def corrections(source, output, full=False):
    rig, poses, clips = records(source)
    samples = np.array([c['start']+c['frames']//2 for c in clips[::4]] +
                       [c['start']+int(f*c['frames']) for c in clips
                        if c['name'] in ('Air_Squat','Run','Roundhouse_Kick','Jump','SideSit','Twist_Dance')
                        for f in (.12,.35,.58,.81)])
    audit = np.arange(len(poses)) if full else np.array([c['start']+int(c['frames']*t)
                                                        for c in clips for t in (.1,.45,.8)])
    results, report = [], {}
    for look in [0, 3, 4]:
        pieces = plistlib.loads((source/f'look{look}.bin').read_bytes())
        for m in pieces:
            if m['layer'] or (look and not m['source'].endswith('-tee')):
                continue
            p = array(m['positions'])[:, :3]
            joints = array(m['joints'], 4, '<u2')
            weights = array(m['weights'])
            faces = np.vstack([array(group['faces'], 3, '<u4') for group in m['parts']])
            for side in ('Left', 'Right'):
                for role in (['ForeArm'] if look else ['Leg', 'ForeArm']):
                    fit = solve(p, faces, joints, weights, rig, poses, side, role, samples, audit)
                    if fit is None:
                        continue
                    joint, parent, ids, delta, stats = fit
                    use = abs(delta) > 1.e-7
                    # Use exact bind coordinates as keys. The pants path compacts and
                    # renumbers the school vertices, including the exposed forearm.
                    data = np.column_stack((p[ids[use]], delta[use])).astype('<f4')
                    data = np.unique(data, axis=0)
                    results.append(dict(source=m['source'], joint=joint, parent=parent, edits=data.tobytes()))
                    key = m['source']+'/'+side+role
                    report[key] = stats
                    print(key, stats, flush=True)
    (output/'motion.json').write_text(json.dumps(report, indent=2))
    return results


if __name__ == '__main__':
    corrections(Path(sys.argv[1]), Path(sys.argv[2]), True)
