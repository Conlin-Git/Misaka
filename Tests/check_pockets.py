"""Check both stitched back panels from a --squat-scan at 30 fps."""
from pathlib import Path
import sys

import numpy as np

from check_squat import sample


def cross(a,b):
    return a[...,0]*b[...,1]-a[...,1]*b[...,0]


def paths(p, st, queries):
    # Invert the actual piecewise-linear UV map. A measurement in the
    # camera plane would confuse foreshortening with a change in fabric.
    a, b, c = st.transpose(1,0,2)
    v, w = b-a, c-a
    d = queries[:,None]-a
    area = cross(v,w)
    i, j = cross(d,w)/area, cross(v,d)/area
    margin = np.minimum(np.minimum(i,j),1-i-j)
    face = margin.argmax(axis=1)
    sel = np.arange(len(face)),face
    assert margin[sel].min() > -1e-4, 'Pocket stitch outside UV chart'
    x,y,z = p[face].transpose(1,0,2)
    return x+(y-x)*i[sel][:,None]+(z-x)*j[sel][:,None]


def check_outseam(folder, pattern):
    # In the wide crouch, follow the outer seam in pelvis space. Measure
    # the maximum drop below the chord from mid-thigh to the hip. This
    # avoids dependence on camera yaw or the rotation of the pelvis.
    key = pattern+'-Crouch_Idle_02_Looking_Around'
    p,h,col,side,basis = sample(folder,pattern,'Crouch_Idle_02_Looking_Around')
    ids,uv = charts(folder,pattern,key,len(p))
    up = basis[:,:3,1]
    up /= np.linalg.norm(up,axis=1,keepdims=True)
    line = np.array([[16,y] for y in range(475,691,10)])
    for left in (False,True):
        faces = ids[((h>=466)&(h<=716)&(col>=11)&(col<=21)&(side==left))[ids].all(axis=1)]
        seam = np.stack([paths(x[faces],st[faces],line) for x,st in zip(p,uv)])
        level = (seam*up[:,None]).sum(axis=-1)
        chord = level[:,:1]+(level[:,-1:]-level[:,:1])*np.linspace(0,1,len(line))
        drop = (chord-level).max(axis=1)
        print(pattern,'L' if left else 'R','seam drop (median / max mm)',
              np.median(drop).round(1),drop.max().round(1))
        assert drop.max() < 21


def charts(folder,name,key,count):
    faces = np.fromfile(folder/(name+'.tri'),'<u4').reshape(-1,3)
    uv = np.fromfile(folder/(key+'.uv'),'<f4').reshape(count,-1,2)
    assert np.isfinite(uv).all()
    uv[:,:,0] = ((uv[:,:,0]*1024)%512-.5)*64/511
    uv[:,:,1] = 750-635*uv[:,:,1]
    return faces,uv


def inspect(folder, action):
    name = 'otoha-straight-jeans'
    p,h,col,side,basis = sample(folder,name,action)
    faces,uv = charts(folder,name,name+'-'+action,len(p))
    # Trace three warp lines from the corners' level to the mouth, plus
    # the width just below the opening. Avoid the taper of the bottom V.
    tracks = [np.linspace([x,620],[x,682],17) for x in (19,24,28)]
    tracks.append(np.linspace([18.6,678],[28.1,678],17))
    queries = np.vstack(tracks)
    results = []
    for left in (False,True):
        ids = faces[((h>=583)&(h<=712)&(col>=14)&(col<=32)&(side==left))[faces].all(axis=1)]
        a,b,c = np.column_stack((col,h))[ids].transpose(1,0,2)
        base = cross(b-a,c-a)
        a,b,c = uv[:,ids].transpose(2,0,1,3)
        ratio = cross(b-a,c-a)/base
        assert ratio.min() > 0, 'UV triangle folded over'
        lengths = []
        for vertices, coords in zip(p,uv):
            lines = paths(vertices[ids],coords[ids],queries).reshape(len(tracks),-1,3)
            lengths.append(np.linalg.norm(np.diff(lines,axis=1),axis=2).sum(axis=1))
        lengths = np.array(lengths)
        low = basis[:,1,3]<.42
        print(action, 'L' if left else 'R', 'mm (outer, centre, inner, width)',
              np.median(lengths[low],axis=0).round(1),'peak step',
              round(abs(np.diff(lengths,axis=0)).max(),2))
        results.append(lengths)
    return np.array(results)


if __name__ == '__main__':
    folder = Path(sys.argv[1])
    for pattern in ('otoha-straight-jeans','otoha-blue-joggers'):
        check_outseam(folder,pattern)
    squat = inspect(folder,'Air_Squat')
    crouch = inspect(folder,'Crouch_Idle_02_Looking_Around')
    rest = squat[:,0:1]
    for length in (squat,crouch):
        ratio = length/rest
        assert ratio.min() > .72 and ratio.max() < 1.35
        assert np.abs(np.diff(length,axis=1)).max() < 8
