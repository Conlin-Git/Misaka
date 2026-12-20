"""Compare two --squat-scan folders in the character's root frame."""
import json
from pathlib import Path
import sys

import numpy as np


def sample(folder, pattern, action):
    uv = np.fromfile(folder/(pattern+'.uv'), '<f4').reshape(-1, 2)
    raw = np.fromfile(folder/(pattern+'-'+action+'.bin'), '<f4').reshape(-1, len(uv)+4, 4)
    basis = raw[:, :4].transpose(0, 2, 1)
    p = (raw[:, 4:, :3]-basis[:, None, :3, 3])*1000
    height = np.rint(750-635*uv[:, 1]).astype(int)
    col = np.rint(((uv[:, 0]*1024) % 512-.5)*64/511).astype(int)
    assert np.isfinite(p).all()
    return p, height, col, uv[:, 0] >= .5, basis


def turns(points, height, col, left):
    # Angle change between consecutive sections of the rear cloth, in 3D.
    rails = []
    for side in (False, True):
        for j in range(22, 31):
            # Hardware and cords reuse the fabric atlas. The first chart
            # is the continuous panel in both patterns.
            rows = [592,601,610,615,625,635,645,655,667,680,688,694,700,706]
            k = [np.flatnonzero((left == side) & (col == j) & (height == h))[0] for h in rows]
            assert len(k) >= 10 and (np.diff(height[k]) > 0).all()
            edges = np.diff(points[:, k], axis=1)
            length = np.linalg.norm(edges, axis=2)
            assert length.min() > .1
            unit = edges/length[:, :, None]
            angle = np.sum(unit[:, :-1]*unit[:, 1:], axis=2)
            rails.append(np.degrees(np.arccos(np.clip(angle, -1, 1))))
    return np.concatenate(rails, axis=1)


def compare(original, revised):
    metrics = {}
    for pattern in ['otoha-straight-jeans','otoha-blue-joggers','school']:
        for action in ['Air_Squat','Crouch_Idle_02_Looking_Around']:
            old, h, col, side, basis = sample(original, pattern, action)
            new, new_h, new_col, new_side, frame = sample(revised, pattern, action)
            assert all(np.array_equal(a,b) for a,b in zip([h,col,side],[new_h,new_col,new_side]))
            assert np.max(abs(basis-frame)) < 1.e-5
            motion = new-old
            change = np.linalg.norm(motion, axis=2)
            info = dict(frames=len(old), maxChangeMM=float(change.max()),
                        maxStepMM=float(np.linalg.norm(np.diff(motion, axis=0), axis=2).max()))
            if pattern != 'school':
                low = basis[:,1,3] < .42
                assert low.any()
                before = turns(old[low],h,col,side)
                after = turns(new[low],h,col,side)
                info.update(oldP95=float(np.percentile(before,95)),newP95=float(np.percentile(after,95)),
                            oldMax=float(before.max()),newMax=float(after.max()),
                            rimChangeMM=float(change[:,h >= 722].max()))
            metrics[pattern+'/'+action] = info
    return metrics


if __name__ == '__main__':
    summary = compare(*map(Path, sys.argv[1:]))
    print(json.dumps(summary, indent=2))
    for key, info in summary.items():
        assert info['maxStepMM'] < 7 and info['maxChangeMM'] < 21, key
        if 'oldP95' in info:
            assert info['newP95'] < info['oldP95'] and info['newMax'] < info['oldMax'], key
            assert info['rimChangeMM'] < .01, key
