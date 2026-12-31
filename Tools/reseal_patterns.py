"""Refresh the digests that tie the school panels and the fitting form to the garment patterns.

    python3 Tools/reseal_patterns.py <App.app/Contents/Resources> Resources/Clothing

Only for a change that leaves the school uniform, the bare skin and the rig alone, such as
a new silhouette or texture of the short tee. bake_wardrobe.py and bake_body.py write the
same digests when the panels or the form themselves are rebuilt.
"""
import hashlib
from pathlib import Path
import plistlib
import sys


def digest(blocks):
    h = hashlib.sha256()
    for block in blocks:
        h.update(block)
    return h.digest()


resources, clothing = map(Path, sys.argv[1:])
path = clothing/'school-panels.bin'
panels = plistlib.loads(path.read_bytes())
files = [resources/n for n in ('character.bone', 'character.weight', 'pet.json')]
files += [clothing/n for n in ('school-bend.bin', 'school-seat.bin', 'school-run.bin', 'tee.mesh', 'jeans.mesh',
                               'mary-janes.mesh', 'bare-legs.mesh', 'school.jpg')]
panels['checksum'] = digest([f.read_bytes() for f in files] + [panels[k] for k in (
    'owners', 'vertices', 'joints', 'weights', 'seat', 'foldIDs', 'foldKeys')])
path.write_bytes(plistlib.dumps(panels, fmt=plistlib.FMT_BINARY))
path = clothing/'body-master.bin'
raw = path.read_bytes()
assert digest([raw[32:]]) == raw[:32], 'body-master.bin is damaged'
form = plistlib.loads(raw[32:])
form['patterns'] = digest([(clothing/n).read_bytes() for n in (
    'school-panels.bin', 'tee.mesh', 'lounge-tee.mesh', 'jeans.mesh', 'joggers.mesh', 'bare-legs.mesh',
    'socks.mesh', 'mary-janes.mesh', 'school-waist.mesh')])
payload = plistlib.dumps(form, fmt=plistlib.FMT_BINARY)
path.write_bytes(digest([payload])+payload)
print('resealed', *(p.name for p in (clothing/'school-panels.bin', path)))
