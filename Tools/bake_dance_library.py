"""Bake downloaded dance FBX files to Otoha's private skeletal motion format.

Usage with Blender Python: bake_dance_library.py manifest.json source pristine_resources output
Keep the downloaded FBX files outside the application bundle.
"""
import hashlib
import importlib.util
import json
from pathlib import Path
import sys


manifest, sources, base, output = map(Path, sys.argv[1:5])
output.mkdir(parents=True, exist_ok=True)
sys.argv[1:4] = map(str, (sources, base, output))
spec = importlib.util.spec_from_file_location("apply_selection", Path(__file__).with_name("apply_selection.py"))
retarget = importlib.util.module_from_spec(spec)
spec.loader.exec_module(retarget)
np = retarget.np
body = [i for i, bone in enumerate(retarget.bones) if bone["name"].startswith("mixamorig:")]
hips = retarget.idx("Hips")
existing = json.loads((Path(__file__).resolve().parents[1]/"Assets/catalog.json").read_text())


def fingerprint(poses):
    # A quaternion's sign represents the same rotation. Ignore the reference
    # starting position and sub-degree differences introduced by FBX rounding.
    rotations = poses[:, body, 3:7]
    pivot = np.argmax(np.abs(rotations), axis=-1)[..., None]
    sign = np.where(np.take_along_axis(rotations, pivot, axis=-1) < 0, -1, 1)
    canonical = np.rint(rotations * sign * 1000).astype("<i2")
    positions = poses[:, hips, :3] - poses[0, hips, :3]
    translation = np.rint(positions * 1000).astype("<i4")
    return hashlib.sha256(canonical.tobytes() + translation.tobytes()).hexdigest()


def comparison_track(poses):
    positions = np.linspace(0, len(poses) - 1, 32).round().astype(int)
    rotations = poses[positions][:, body, 3:7]
    rotations = rotations / np.linalg.norm(rotations, axis=-1, keepdims=True)
    height = poses[positions, hips, 1] - poses[0, hips, 1]
    return len(poses), rotations, height


def same_motion(track, other):
    frames, rotations, height = track
    other_frames, other_rotations, other_height = other
    if abs(frames - other_frames) > 1 or np.max(np.abs(height - other_height)) > 0.012:
        return False
    dot = np.abs((rotations * other_rotations).sum(axis=-1)).clip(0, 1)
    return np.min(dot) > 0.997 and np.mean(dot) > 0.9999


clips = {}
fingerprints = {}
comparisons = {}
duplicate = {}
included = []
missing = []
failures = {}
cache = output/".cache"
cache.mkdir(exist_ok=True)
cache_version = hashlib.sha256(Path(spec.origin).read_bytes() + (base/"pet.json").read_bytes()).hexdigest()
motions = json.loads(manifest.read_text())
seen = {motion["id"]: motion["key"] for motion in motions if motion["key"] in existing}
for key in existing:
    path = base/"Motions"/(key+".clip")
    if path.is_file():
        data = np.fromfile(path, "<f4").reshape(-1, len(retarget.bones), 10)
        fingerprints[fingerprint(data)] = key
        comparisons[key] = comparison_track(data)

for motion in motions:
    key = motion["key"]
    if key in existing:
        included.append(key)
        continue
    if motion["id"] in seen:
        duplicate[key] = seen[motion["id"]]
        continue
    path = sources/(key+".fbx")
    if not path.is_file():
        missing.append(key)
        continue
    try:
        cached = cache/(key+".clip")
        stamp = cached.with_suffix(".source")
        source_hash = hashlib.sha256(path.read_bytes()).hexdigest()
        cache_key = cache_version + source_hash
        if stamp.is_file() and stamp.read_text() == cache_key and cached.is_file():
            data = np.fromfile(cached, "<f4").reshape(-1, len(retarget.bones), 10)
        else:
            data = retarget.retarget(key, key, dance=True).astype("<f4")
            if len(data) < 2 or not np.isfinite(data).all():
                raise ValueError("invalid animation samples")
            temp = cached.with_suffix(".part")
            temp.write_bytes(data.tobytes())
            temp.replace(cached)
            stamp.write_text(cache_key)
        seen[motion["id"]] = key
        digest = fingerprint(data)
        if digest in fingerprints:
            duplicate[key] = fingerprints[digest]
            continue
        track = comparison_track(data)
        match = next((name for name, other in comparisons.items() if same_motion(track, other)), None)
        if match:
            duplicate[key] = match
            continue
        fingerprints[digest] = key
        comparisons[key] = track
        clips[key] = motion["label"]
        (output/(key+".clip")).write_bytes(data.tobytes())
    except Exception as error:
        failures[key] = str(error)
        print(f"{key}: {error}", file=sys.stderr, flush=True)

for path in output.glob("*.clip"):
    if path.stem not in clips:
        path.unlink()
(output/"dance-catalog.json").write_text(json.dumps(clips, ensure_ascii=False, indent=2)+"\n")
report = {"new":len(clips), "alreadyIncluded":included, "duplicates":duplicate, "missing":missing, "failed":failures}
(output/"report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n")
print(json.dumps(report,ensure_ascii=False),flush=True)
