"""Compare the exposed leg and outer skirt triangles in two app captures.
Run in Blender Python with directories from Tests/run.sh --master-source.
This is a local intersection check, not a visibility or full-scene guarantee.
"""
import json
from pathlib import Path
import sys

import bpy
from mathutils.bvhtree import BVHTree
import numpy as np

from body_motion import array, records
from bake_body import read


class Patch:
    def __init__(self, piece, layer, *, upper=None):
        self.points = array(piece['positions'])[:, :3]
        f = array(piece['parts'][0]['faces'], 3, '<u4')
        # Restrict to the exposed thigh and the outer hem. Exclude the return,
        # the sewn waistband, lining, concealed leg caps and intentional seams.
        p = self.points[f]
        lo = .320 if layer == 0 else .575
        hi = upper if upper is not None else (.605 if layer == 0 else .650)
        keep = (p[:, :, 1].min(1) > lo) & (p[:, :, 1].max(1) < hi)
        self.indices, local = np.unique(f[keep], return_inverse=True)
        self.faces = local.reshape(-1, 3).tolist()
        self.points = self.points[self.indices]
        self.channels = []
        for key in ['bend','seat']:
            if key in piece:
                for target in array(piece[key]).reshape(-1, len(piece['positions'])//16, 4):
                    self.channels.append(target[self.indices, :3]-self.points)
            else:
                self.channels.extend([np.zeros_like(self.points)]*(1 if key == 'bend' else 2))
        self.palette = []
        for ids, weights in [('joints','weights'), ('runJoints','runWeights')]:
            if ids in piece:
                j = array(piece[ids], 4, '<u2')[self.indices]
                w = array(piece[weights])[self.indices]
                self.palette.append((j, w))

    def tree(self, pose, controls):
        coords = self.points
        for key, w in zip(self.channels, controls):
            if w > 0:
                coords = coords+key*w
        j, w = self.palette[-1 if controls[3] else 0]
        matrix = np.einsum('ij,ijkl->ikl', w, pose[j, :3])
        moved = np.einsum('ijk,ik->ij', matrix[:, :, :3], coords)+matrix[:, :, 3]
        assert np.isfinite(moved).all()
        return BVHTree.FromPolygons(moved.tolist(), self.faces, all_triangles=True)


def measure(directory):
    rig, poses, clips = records(directory)
    look = read(directory/'look0.bin')
    body = Patch(look[0], 0)
    skirt = Patch(look[2], 2)
    print(directory.name, len(body.faces), len(skirt.faces), flush=True)
    counts = {}
    for clip in clips:
        name = clip['name']
        controls = array(clip['controls'])
        if name in ['Air_Squat','Crouch_Idle_02_Looking_Around','SideSit','Run',
                    'Jump','Roundhouse_Kick','VendingKick','Twist_Dance','Breakdance_1990']:
            frames = range(clip['frames'])
        else:
            frames = [int((clip['frames']-1)*t) for t in (.1,.45,.8)]
        hits = []
        for k in frames:
            pose = poses[clip['start']+k]
            a = body.tree(pose, controls[k])
            b = skirt.tree(pose, controls[k])
            hits.append(len(a.overlap(b)))
        counts[name] = hits
    return counts


if __name__ == '__main__':
    old, new = (measure(Path(d)) for d in sys.argv[1:3])
    assert old.keys() == new.keys()
    report = {}
    for name in old:
        a, b = np.array(old[name]), np.array(new[name])
        report[name] = dict(frames=len(a), old=int(a.sum()), new=int(b.sum()),
                            oldFrames=int((a>0).sum()), newFrames=int((b>0).sum()),
                            entered=np.flatnonzero((a == 0) & (b > 0)).tolist(),
                            exited=np.flatnonzero((b == 0) & (a > 0)).tolist())
        if (a != b).any():
            print(name, report[name], flush=True)
    Path(sys.argv[3]).write_text(json.dumps(report, indent=2))
