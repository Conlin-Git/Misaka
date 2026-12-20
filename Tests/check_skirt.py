"""Measure actual fitted skirt triangles against the visible leg mesh in Blender."""
from pathlib import Path
import json
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'Tools'))
from check_contacts import Patch, read, records, array, BVHTree, np


def measure(folder, geometry, part, total, compare=True):
    _, poses, clips = records(folder)
    look = read(folder/'look0.bin')
    body = Patch(look[0], 0, upper=.645)
    panel = next(p for p in look if p['layer'] == 2 and p['source'] == 'school')
    skirt = Patch(panel, 2, upper=.670)
    count = len(panel['positions'])//16
    points = np.memmap(geometry, '<f4', 'r').reshape(-1, count, 4)
    assert len(points) == len(poses) and 0 <= part < total
    assert any(c['name'] == 'Chicken_Dance' and c['frames'] == 144 for c in clips)
    report = {}
    for clip in clips:
        controls = array(clip['controls'])
        frames = []
        for frame, q in enumerate(controls):
            i = clip['start']+frame
            if i % total != part:
                continue
            # A fully seated pose uses the hand-authored skinner. The Swift
            # capture checks visibility and writes a zero placeholder for it.
            if q[1]+q[2] >= 1:
                assert clip['name'] == 'SideSit' and not np.any(points[i, :, :3])
                continue
            pose = poses[i]
            leg = body.tree(pose, q)
            moved = points[i, skirt.indices, :3]
            assert np.isfinite(moved).all()
            fitted = BVHTree.FromPolygons(moved.tolist(), skirt.faces, all_triangles=True)
            after = len(leg.overlap(fitted))
            before = len(leg.overlap(skirt.tree(pose, q))) if compare or after else None
            frames.append([frame, before, after])
        if frames:
            report[clip['name']] = frames
    return report


if __name__ == '__main__':
    folder, geometry, output = map(Path, sys.argv[1:4])
    part, total = map(int, sys.argv[4:6]) if len(sys.argv) >= 6 else (0, 1)
    result = measure(folder, geometry, part, total, '--quick' not in sys.argv)
    output.write_text(json.dumps(result))
    errors = [(name, f, a, b) for name, rows in result.items() for f, a, b in rows if b]
    print('checked', sum(map(len, result.values())), 'overlap', len(errors), errors[:5])
    if errors or not result:
        raise SystemExit(1)
