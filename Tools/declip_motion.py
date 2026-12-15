"""Measure and fix hands and forearms that pass through Otoha's body.

The retargeted Mixamo dances come from a Y-Bot with a slimmer torso and no
skirt, so the same arm angles push Otoha's hands into her chest, waist, skirt
or thighs. This pass works on the baked clip format (frames x bones x 10 floats:
position, quaternion xyzw, scale, local to the parent bone):

1. Body proxies. Every body vertex of the shaped character mesh is assigned to
   its dominant body bone (pelvis, spine, chest, neck, head, thighs, shins and
   skirt bones) and expressed in that bone's bind space. Each bone keeps a stack
   of elliptical slices along its principal axis, so a chest or a flared skirt
   is represented by its real cross-section rather than one capsule.
2. Detection. Sample the elbow, forearm, wrist, palm and fingertips of both arms,
   inflated by the arm's skin thickness, against every slice stack.
3. Correction. Move the hand out to the body surface with a two-bone IK solve
   (shoulder fixed, elbow keeps its bending plane, the hand keeps its world
   orientation); an elbow that enters the body turns the upper arm instead. A
   hand that touches the body therefore ends on the surface: the contact is kept
   and the penetration is removed.
4. Smoothing. Per-frame corrections are spread over neighbouring frames so the
   arm eases out and back in, then the clip is checked again.

Tools/figure.swift refits every clip to Otoha's figure during the build, so
this pass runs after it, on the clips inside the app (build.sh does this with a
cache; set OTOHA_SKIP_DECLIP=1 to skip). It is pure numpy, so the same module
also runs inside Blender's Python next to the baking scripts:

    python3 Tools/declip_motion.py report RESOURCES CLIP_DIR
    python3 Tools/declip_motion.py fix RESOURCES CLIP_DIR [OUTPUT_DIR] [--cache DIR]

RESOURCES is a built ShiomiOtoha.app/Contents/Resources (pet.json, character.figure,
character.weight, character.bone).
"""
import json
import sys
from pathlib import Path

import numpy as np

BODY = ["mixamorig:Hips", "mixamorig:Spine", "mixamorig:Spine1", "mixamorig:Spine2",
        "mixamorig:Neck", "mixamorig:Head",
        "mixamorig:LeftUpLeg", "mixamorig:RightUpLeg", "mixamorig:LeftLeg", "mixamorig:RightLeg"]
SKIRT_PREFIXES = ("SkirtFollow_", "SkirtBack_")
SLICE = 0.012          # metres between slices along a bone
MARGIN = 0.004         # clearance kept between the arm's skin and the body
MAX_CORRECTION = np.radians(35)  # per joint; larger fixes swing the arm visibly
MAX_STEP = np.radians(3)         # change of a correction per frame (~90 deg/s at 30 fps)
# Skin radius of the arm at each sample, metres.
ARM_SAMPLES = [("ForeArm", 0.0, 0.034), ("ForeArm", 0.5, 0.030), ("Hand", 0.0, 0.026),
               ("HandMiddle1", 0.0, 0.020), ("HandIndex4", 0.0, 0.008), ("HandMiddle4", 0.0, 0.008),
               ("HandPinky4", 0.0, 0.008), ("HandThumb4", 0.0, 0.009)]


def quat_to_matrix(q):
    x, y, z, w = q[..., 0], q[..., 1], q[..., 2], q[..., 3]
    m = np.empty(q.shape[:-1] + (3, 3), dtype=np.float64)
    m[..., 0, 0] = 1-2*(y*y+z*z); m[..., 0, 1] = 2*(x*y-z*w); m[..., 0, 2] = 2*(x*z+y*w)
    m[..., 1, 0] = 2*(x*y+z*w); m[..., 1, 1] = 1-2*(x*x+z*z); m[..., 1, 2] = 2*(y*z-x*w)
    m[..., 2, 0] = 2*(x*z-y*w); m[..., 2, 1] = 2*(y*z+x*w); m[..., 2, 2] = 1-2*(x*x+y*y)
    return m


def quat_mul(a, b):
    ax, ay, az, aw = np.moveaxis(a, -1, 0)
    bx, by, bz, bw = np.moveaxis(b, -1, 0)
    return np.stack([aw*bx+ax*bw+ay*bz-az*by, aw*by-ax*bz+ay*bw+az*bx,
                     aw*bz+ax*by-ay*bx+az*bw, aw*bw-ax*bx-ay*by-az*bz], -1)


def quat_inv(q):
    return q*np.array([-1, -1, -1, 1.0])


def quat_from_matrix(m):
    t = np.trace(m)
    if t > 0:
        s = np.sqrt(t+1)*2
        q = [(m[2, 1]-m[1, 2])/s, (m[0, 2]-m[2, 0])/s, (m[1, 0]-m[0, 1])/s, s/4]
    elif m[0, 0] > m[1, 1] and m[0, 0] > m[2, 2]:
        s = np.sqrt(1+m[0, 0]-m[1, 1]-m[2, 2])*2
        q = [s/4, (m[0, 1]+m[1, 0])/s, (m[0, 2]+m[2, 0])/s, (m[2, 1]-m[1, 2])/s]
    elif m[1, 1] > m[2, 2]:
        s = np.sqrt(1+m[1, 1]-m[0, 0]-m[2, 2])*2
        q = [(m[0, 1]+m[1, 0])/s, s/4, (m[1, 2]+m[2, 1])/s, (m[0, 2]-m[2, 0])/s]
    else:
        s = np.sqrt(1+m[2, 2]-m[0, 0]-m[1, 1])*2
        q = [(m[0, 2]+m[2, 0])/s, (m[1, 2]+m[2, 1])/s, s/4, (m[1, 0]-m[0, 1])/s]
    q = np.array(q)
    return q/np.linalg.norm(q)


def rotation_between(u, v):
    """Shortest-arc quaternion (xyzw) turning direction u onto v."""
    u = u/np.linalg.norm(u); v = v/np.linalg.norm(v)
    c = np.dot(u, v)
    if c < -0.999999:
        axis = np.cross(u, [1, 0, 0])
        if np.linalg.norm(axis) < 1e-6:
            axis = np.cross(u, [0, 1, 0])
        axis /= np.linalg.norm(axis)
        return np.array([*axis, 0.0])
    q = np.array([*np.cross(u, v), 1+c])
    return q/np.linalg.norm(q)


def quat_log(q):
    q = q if q[3] >= 0 else -q
    s = np.linalg.norm(q[:3])
    if s < 1e-9:
        return np.zeros(3)
    return q[:3]/s*2*np.arctan2(s, q[3])


def quat_exp(v):
    angle = np.linalg.norm(v)
    if angle < 1e-9:
        return np.array([0, 0, 0, 1.0])
    return np.array([*(v/angle*np.sin(angle/2)), np.cos(angle/2)])


class Rig:
    def __init__(self, resources):
        resources = Path(resources)
        meta = json.loads((resources/"pet.json").read_text())
        self.bones = meta["bones"]
        self.count = len(self.bones)
        self.parents = np.array([b["parent"] for b in self.bones])
        self.index = {b["name"]: i for i, b in enumerate(self.bones)}
        inverse = np.array([b["inverse"] for b in self.bones], dtype=np.float64).reshape(-1, 4, 4).transpose(0, 2, 1)
        # Bone matrices carry the FBX centimetre scale. Proxies live in an
        # unscaled bone frame (rotation and translation only), in metres.
        rest = np.array([b["rest"] for b in self.bones], dtype=np.float64)
        bind = self.world(rest)
        mesh = next(m for m in meta["meshes"] if m["name"] == "character")
        n = mesh["vertices"]
        shaped = np.fromfile(resources/"character.figure", "<f4").reshape(n, 8)[:, :3].astype(np.float64)
        weights = np.fromfile(resources/"character.weight", "<f4").reshape(n, 4)
        ids = np.fromfile(resources/"character.bone", "<u2").reshape(n, 4)
        dominant = ids[np.arange(n), np.argmax(weights, axis=1)]
        body = [self.index[name] for name in BODY if name in self.index]
        body += [i for i, b in enumerate(self.bones) if b["name"].startswith(SKIRT_PREFIXES)]
        self.proxies = []
        for bone in body:
            points = shaped[dominant == bone]
            if len(points) < 40:
                continue
            rotation, origin = self.frame(bind[bone])
            local = (points-origin) @ rotation
            self.proxies.append(self._slices(bone, local))
        self.sides = {}
        for side in ("Left", "Right"):
            name = lambda part: self.index["mixamorig:"+side+part]
            self.sides[side] = {"arm": name("Arm"), "fore": name("ForeArm"), "hand": name("Hand"),
                                "samples": [(name(part), t, r) for part, t, r in ARM_SAMPLES]}

    @staticmethod
    def _slices(bone, local):
        mean = local.mean(axis=0)
        _, _, axes = np.linalg.svd(local-mean, full_matrices=False)
        coords = (local-mean) @ axes.T
        low, high = coords[:, 0].min(), coords[:, 0].max()
        bins = max(1, int(np.ceil((high-low)/SLICE)))
        edges = np.linspace(low, high, bins+1)
        slices = []
        for k in range(bins):
            chosen = coords[(coords[:, 0] >= edges[k]) & (coords[:, 0] <= edges[k+1])]
            if len(chosen) < 6:
                continue
            u, v = chosen[:, 1], chosen[:, 2]
            cu, cv = (np.percentile(u, 2)+np.percentile(u, 98))/2, (np.percentile(v, 2)+np.percentile(v, 98))/2
            ru = max(0.006, np.percentile(np.abs(u-cu), 96))
            rv = max(0.006, np.percentile(np.abs(v-cv), 96))
            slices.append((edges[k], edges[k+1], cu, cv, ru, rv))
        return {"bone": bone, "mean": mean, "axes": axes, "slices": np.array(slices)}

    @staticmethod
    def frame(matrix):
        """Unscaled rotation and origin of a bone's world matrix."""
        basis = matrix[:3, :3]
        return basis/np.linalg.norm(basis, axis=0), matrix[:3, 3]

    def world(self, pose):
        """World 4x4 transforms of one pose (bones x 10)."""
        out = np.empty((self.count, 4, 4))
        rot = quat_to_matrix(pose[:, 3:7].astype(np.float64))
        for i in range(self.count):
            local = np.eye(4)
            local[:3, :3] = rot[i]*pose[i, 7:10]
            local[:3, 3] = pose[i, :3]
            p = self.parents[i]
            out[i] = out[p] @ local if p >= 0 else local
        return out

    def sample_point(self, world, bone, t):
        a = world[bone, :3, 3]
        if t == 0:
            return a
        children = np.where(self.parents == bone)[0]
        return a+(world[children[0], :3, 3]-a)*t

    def penetration(self, world, point, radius):
        """Deepest push-out vector (world) of a sphere against all body proxies."""
        best = np.zeros(3)
        for proxy in self.proxies:
            rotation, origin = self.frame(world[proxy["bone"]])
            c = ((point-origin) @ rotation-proxy["mean"]) @ proxy["axes"].T
            s = proxy["slices"]
            hit = s[(c[0] >= s[:, 0]-radius) & (c[0] <= s[:, 1]+radius)]
            for low, high, cu, cv, ru, rv in hit:
                du, dv = c[1]-cu, c[2]-cv
                eu, ev = ru+radius+MARGIN, rv+radius+MARGIN
                inside = (du/eu)**2+(dv/ev)**2
                if inside >= 1:
                    continue
                # Radial push to the inflated ellipse boundary in the slice plane.
                scale = 1/np.sqrt(max(inside, 1e-8))
                if inside < 1e-6:
                    # Exactly on the axis: leave along the slice's thinner side.
                    du, dv, scale = (0.0, ev, 2.0) if ev < eu else (eu, 0.0, 2.0)
                push_local = proxy["axes"][1]*du*(scale-1)+proxy["axes"][2]*dv*(scale-1)
                push = rotation @ push_local
                if np.dot(push, push) > np.dot(best, best):
                    best = push
        return best

    def worst(self, world, side):
        """(depth, point index, push) of the deepest arm sample on one side."""
        result = (0.0, -1, np.zeros(3))
        for k, (bone, t, radius) in enumerate(self.sides[side]["samples"]):
            push = self.penetration(world, self.sample_point(world, bone, t), radius)
            depth = float(np.linalg.norm(push))
            if depth > result[0]:
                result = (depth, k, push)
        return result


def solve_frame(rig, pose, side, iterations=6):
    """Push one arm out of the body for a single frame. Returns the new pose."""
    pose = pose.copy()
    info = rig.sides[side]
    arm, fore, hand = info["arm"], info["fore"], info["hand"]
    for _ in range(iterations):
        world = rig.world(pose)
        depth, sample, push = rig.worst(world, side)
        if depth < 0.0015:
            break
        push = push*1.08
        shoulder, elbow, wrist = (world[k, :3, 3] for k in (arm, fore, hand))
        hand_world = quat_from_matrix(world[hand, :3, :3]/np.linalg.norm(world[hand, :3, 0]))
        parent_world = quat_from_matrix(world[rig.parents[arm], :3, :3]/np.linalg.norm(world[rig.parents[arm], :3, 0]))
        upper_world = quat_from_matrix(world[arm, :3, :3]/np.linalg.norm(world[arm, :3, 0]))
        lower_world = quat_from_matrix(world[fore, :3, :3]/np.linalg.norm(world[fore, :3, 0]))
        if sample == 0:
            # The elbow itself is inside: swing the whole arm about the shoulder.
            turn = rotation_between(elbow-shoulder, elbow+push-shoulder)
            new_upper = quat_mul(turn, upper_world)
            new_lower = quat_mul(turn, lower_world)
        else:
            la, lb = np.linalg.norm(elbow-shoulder), np.linalg.norm(wrist-elbow)
            target = wrist+push
            direction = target-shoulder
            distance = np.clip(np.linalg.norm(direction), abs(la-lb)+1e-4, la+lb-1e-4)
            axis = direction/np.linalg.norm(direction)
            pole = elbow-shoulder
            pole = pole-axis*np.dot(axis, pole)
            if np.linalg.norm(pole) < 1e-6:
                pole = np.cross(axis, [0, 1, 0])
            pole /= np.linalg.norm(pole)
            along = (la*la-lb*lb+distance*distance)/(2*distance)
            new_elbow = shoulder+along*axis+pole*np.sqrt(max(0, la*la-along*along))
            new_wrist = shoulder+axis*distance
            new_upper = quat_mul(rotation_between(elbow-shoulder, new_elbow-shoulder), upper_world)
            new_lower = quat_mul(rotation_between(wrist-elbow, new_wrist-new_elbow), lower_world)
        pose[arm, 3:7] = quat_mul(quat_inv(parent_world), new_upper)
        pose[fore, 3:7] = quat_mul(quat_inv(new_upper), new_lower)
        pose[hand, 3:7] = quat_mul(quat_inv(new_lower), hand_world)
        for k in (arm, fore, hand):
            pose[k, 3:7] /= np.linalg.norm(pose[k, 3:7])
    return pose


def measure(rig, clip, stride=1):
    """Per frame deepest penetration (metres) for each side."""
    depth = np.zeros((len(clip), 2))
    for f in range(0, len(clip), stride):
        world = rig.world(clip[f])
        for s, side in enumerate(("Left", "Right")):
            depth[f, s] = rig.worst(world, side)[0]
    return depth


def smooth_deltas(original, corrected, rig, side, reach=5):
    """Spread the per-frame rotation offsets so corrections ease in and out."""
    info = rig.sides[side]
    joints = (info["arm"], info["fore"], info["hand"])
    frames = len(original)
    delta = np.zeros((frames, 3, 3))
    for f in range(frames):
        for j, k in enumerate(joints):
            delta[f, j] = quat_log(quat_mul(corrected[f, k, 3:7].astype(np.float64),
                                            quat_inv(original[f, k, 3:7].astype(np.float64))))
    size = np.linalg.norm(delta.reshape(frames, -1), axis=1)
    if size.max() == 0:
        return corrected
    kernel = np.exp(-0.5*(np.arange(-reach, reach+1)/(reach/2))**2)
    blurred = np.zeros_like(delta)
    weight = np.zeros(frames)
    for f in range(frames):
        lo, hi = max(0, f-reach), min(frames, f+reach+1)
        w = kernel[lo-f+reach:hi-f+reach]
        blurred[f] = np.tensordot(w, delta[lo:hi], axes=1)
        weight[f] = w.sum()
    blurred /= weight[:, None, None]
    # Keep at least the full correction wherever one was needed, and ramp it
    # down over `reach` frames on either side.
    envelope = np.zeros(frames)
    for f in range(frames):
        lo, hi = max(0, f-reach), min(frames, f+reach+1)
        ramp = 1-np.abs(np.arange(lo, hi)-f)/(reach+1)
        envelope[f] = np.max(size[lo:hi]*ramp)
    norm = np.linalg.norm(blurred.reshape(frames, -1), axis=1)
    scale = np.where(norm > 1e-9, envelope/np.maximum(norm, 1e-9), 0)
    final = blurred*scale[:, None, None]
    # Cap each joint's correction, then limit how fast it may change in both
    # directions, so a fix never becomes a visible snap of the arm.
    size = np.linalg.norm(final, axis=2, keepdims=True)
    final *= np.minimum(1, MAX_CORRECTION/np.maximum(size, 1e-9))
    for order in (range(1, frames), range(frames-2, -1, -1)):
        for f in order:
            prev = f-1 if order.step == 1 else f+1
            step = final[f]-final[prev]
            length = np.linalg.norm(step, axis=1, keepdims=True)
            final[f] = final[prev]+step*np.minimum(1, MAX_STEP/np.maximum(length, 1e-9))
    out = corrected.copy()  # Keep the other arm's corrections.
    for f in range(frames):
        for j, k in enumerate(joints):
            q = quat_mul(quat_exp(final[f, j]), original[f, k, 3:7].astype(np.float64))
            out[f, k, 3:7] = q/np.linalg.norm(q)
    return out


def declip(rig, clip, passes=4, threshold=0.002):
    """Return a copy of `clip` with arm/body penetrations resolved."""
    original = clip.astype(np.float64)
    current = original.copy()
    for p in range(passes):
        fixed = current.copy()
        changed = False
        for f in range(len(current)):
            world = rig.world(current[f])
            for side in ("Left", "Right"):
                if rig.worst(world, side)[0] > threshold:
                    fixed[f] = solve_frame(rig, fixed[f], side)
                    changed = True
        if not changed:
            break
        smoothed = fixed
        for side in ("Left", "Right"):
            smoothed = smooth_deltas(current, smoothed, rig, side, reach=5 if p == 0 else 3)
        current = smoothed
    return current.astype("<f4")


def load_clip(path, rig):
    return np.fromfile(path, "<f4").reshape(-1, rig.count, 10)


_worker_rig = None


def _init_worker(resources):
    global _worker_rig
    np.seterr(all="ignore")
    _worker_rig = Rig(resources)


def _process(task):
    """Measure one clip and, in fix mode, return its corrected bytes."""
    mode, path = task
    rig = _worker_rig
    clip = load_clip(path, rig)
    before = measure(rig, clip, stride=1 if mode == "fix" else 2)
    entry = {"clip": Path(path).stem, "frames": len(clip), "maxDepth": round(float(before.max()), 4),
             "clippedFrames": int((before.max(axis=1) > 0.004).sum())}
    data = None
    if mode == "fix" and entry["clippedFrames"]:
        fixed = declip(rig, clip)
        after = measure(rig, fixed)
        entry.update(afterMaxDepth=round(float(after.max()), 4),
                     afterClippedFrames=int((after.max(axis=1) > 0.004).sum()))
        data = fixed.tobytes()
    return entry, data


def main():
    import argparse
    import hashlib
    import os
    import shutil
    from concurrent.futures import ProcessPoolExecutor
    np.seterr(all="ignore")  # Accelerate reports spurious matmul warnings on macOS.
    parser = argparse.ArgumentParser(description="Measure or fix arm/body penetration in baked clips.")
    parser.add_argument("mode", choices=("report", "fix"))
    parser.add_argument("resources", type=Path, help="built ShiomiOtoha.app/Contents/Resources")
    parser.add_argument("folder", type=Path, help="directory of .clip files")
    parser.add_argument("output", type=Path, nargs="?", help="where fixed clips go (default: in place)")
    parser.add_argument("--only", help="comma-separated clip names")
    parser.add_argument("--only-manifest", type=Path, help="JSON list of {key:...} entries to process")
    parser.add_argument("--cache", type=Path, help="reuse results for unchanged clips")
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    args = parser.parse_args()
    output = args.output or args.folder
    only = set(args.only.split(",")) if args.only else None
    if args.only_manifest:
        mkeys = {item["key"] for item in json.loads(args.only_manifest.read_text())}
        only = mkeys if only is None else (only & mkeys)
    paths = [p for p in sorted(args.folder.glob("*.clip")) if not only or p.stem in only]
    # The result depends on this tool, the rig and the figure mesh as well as the clip.
    salt = hashlib.sha256(Path(__file__).read_bytes())
    for name in ("pet.json", "character.figure", "character.weight", "character.bone"):
        salt.update((args.resources/name).read_bytes())
    salt = salt.hexdigest()
    rows, pending, keys = [], [], {}
    if args.mode == "fix" and args.cache:
        args.cache.mkdir(parents=True, exist_ok=True)
    for path in paths:
        if args.mode == "fix" and args.cache:
            key = hashlib.sha256((salt+hashlib.sha256(path.read_bytes()).hexdigest()).encode()).hexdigest()
            keys[path] = key
            cached = args.cache/(key+".clip")
            if cached.is_file() and (args.cache/(key+".json")).is_file():
                if output != args.folder or not cached.samefile(path):
                    shutil.copyfile(cached, output/path.name)
                rows.append(json.loads((args.cache/(key+".json")).read_text()))
                continue
        pending.append(path)
    output.mkdir(parents=True, exist_ok=True)
    with ProcessPoolExecutor(max_workers=max(1, args.jobs), initializer=_init_worker,
                             initargs=(str(args.resources),)) as pool:
        for path, (entry, data) in zip(pending, pool.map(_process, [(args.mode, str(p)) for p in pending])):
            if args.mode == "fix":
                if data is not None:
                    (output/path.name).write_bytes(data)
                elif output != args.folder:
                    shutil.copyfile(path, output/path.name)
                if args.cache:
                    shutil.copyfile(output/path.name, args.cache/(keys[path]+".clip"))
                    (args.cache/(keys[path]+".json")).write_text(json.dumps(entry, ensure_ascii=False))
            rows.append(entry)
            print(json.dumps(entry, ensure_ascii=False), flush=True)
    rows.sort(key=lambda r: -r["clippedFrames"])
    summary = {"clips": len(rows), "withClipping": sum(r["clippedFrames"] > 0 for r in rows),
               "clippedFrames": sum(r["clippedFrames"] for r in rows), "cached": len(paths)-len(pending)}
    if args.mode == "fix":
        summary["remainingClips"] = sum(r.get("afterClippedFrames", 0) > 0 for r in rows)
        summary["remainingFrames"] = sum(r.get("afterClippedFrames", 0) for r in rows)
    summary["worst"] = rows[:10]
    print(json.dumps(summary, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
